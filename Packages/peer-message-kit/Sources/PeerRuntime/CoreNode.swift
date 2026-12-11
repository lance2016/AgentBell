import PeerCore
import Foundation
import PeerWire

/// What the Rust core reports, on the core's own threads.
final class CoreBridge: @unchecked Sendable {
    private let lock = NSLock()
    private var kinds: [PeerKindName: CoreRegistration] = [:]
    /// Gets each event as the core wrote it, JSON text.
    private var onEvent: @Sendable (String) -> Void = { _ in }
    /// Told how far each message being sent got, by id; called on the core's thread.
    private var progress: [String: @Sendable (Int64, Int64) -> Void] = [:]
    let identity: PeerIdentity
    let blobs: PeerBlobStore

    init(identity: PeerIdentity, blobs: PeerBlobStore) {
        self.identity = identity
        self.blobs = blobs
    }

    var registry: [PeerKindName: CoreRegistration] {
        get { lock.withLock { kinds } }
        set { lock.withLock { kinds = newValue } }
    }

    func listen(_ handler: @escaping @Sendable (String) -> Void) {
        lock.withLock { onEvent = handler }
    }

    func event(_ json: String) {
        if let object = CoreNode.object(json), object["event"] as? String == "progress" {
            guard let id = object["id"] as? String, let sent = object["sent"] as? Int64,
                  let total = object["total"] as? Int64 else { return }
            lock.withLock { progress[id] }?(sent, total)
            return
        }
        lock.withLock { onEvent }(json)
    }

    func watch(_ id: String, _ handler: @escaping @Sendable (Int64, Int64) -> Void) {
        lock.withLock { progress[id] = handler }
    }

    func unwatch(_ id: String) {
        lock.withLock { progress[id] = nil }
    }

    /// Nil to take the message, else why not, as the core passes it on to the sender.
    func inbound(_ object: [String: Any]) -> [String: String]? {
        do {
            try take(object)
            return nil
        } catch let failure as PeerError {
            let reply = PeerReply(failure)
            return ["code": reply.code ?? PeerRefusal.invalid.rawValue, "error": reply.error ?? ""]
        } catch {
            return ["code": PeerRefusal.notSaved.rawValue, "error": error.localizedDescription]
        }
    }

    /// Checks the message before its attachments come, or hands it to its kind once they
    /// are in the blob store.
    private func take(_ object: [String: Any]) throws {
        guard let from = object["from"] as? [String: Any], let device = from["id"] as? String,
              let envelope = object["envelope"] as? [String: Any], let kind = envelope["kind"] as? String
        else { throw PeerError.invalid }
        guard let registration = registry[PeerKindName(rawValue: kind)] else { throw PeerError.unsupportedKind }
        if identity.blocked.contains(device) {
            throw PeerError.refused("对方不接收你的消息", code: .blocked)
        }
        let header = try Self.header(envelope, from: device, key: from["signKey"] as? String, to: identity.deviceID)
        guard (header.attachments ?? []).count <= registration.maxAttachments else { throw PeerError.invalid }
        let body = try JSONSerialization.data(withJSONObject: envelope["body"] as? [String: Any] ?? [:])
        if object["phase"] as? String == "check" {
            try registration.check(body)
        } else {
            let blobs = blobs
            try Self.wait { try await registration.handle(header, body, blobs) }
        }
    }

    /// The header LUMO's kinds read, from the core's envelope and who it says sent it.
    static func header(_ envelope: [String: Any], from device: String, key: String?, to: String) throws -> PeerHeader {
        guard let id = envelope["id"] as? String, let kind = envelope["kind"] as? String,
              let sender = envelope["sender"] as? String,
              let sentAt = (envelope["sentAt"] as? String).flatMap(ISO8601DateFormatter().date(from:))
        else { throw PeerError.invalid }
        let attachments = (envelope["attachments"] as? [[String: Any]] ?? []).compactMap(attachment)
        return PeerHeader(kind: PeerKindName(rawValue: kind), sender: sender, avatar: envelope["avatar"] as? String,
                          senderID: device, key: key, to: to, id: id, sentAt: sentAt, attachments: attachments)
    }

    static func attachment(_ fields: [String: Any]) -> PeerAttachment? {
        guard let sha256 = fields["sha256"] as? String, let size = fields["size"] as? Int,
              let mime = fields["mime"] as? String else { return nil }
        return PeerAttachment(sha256: sha256, size: size, mime: mime, role: fields["role"] as? String ?? "file",
                              width: fields["width"] as? Int, height: fields["height"] as? Int)
    }

    static func fields(_ attachment: PeerAttachment) -> [String: Any] {
        var fields: [String: Any] = ["sha256": attachment.sha256, "size": attachment.size, "mime": attachment.mime,
                                     "role": attachment.role]
        fields["width"] = attachment.width
        fields["height"] = attachment.height
        return fields
    }

    /// Runs `work` and waits for it: the core's thread is not one of Swift's, so waiting
    /// here holds no task back.
    private static func wait(_ work: @escaping @Sendable () async throws -> Void) throws {
        let done = DispatchSemaphore(value: 0)
        let outcome = Outcome()
        Task.detached {
            do { try await work() } catch { outcome.failure = error }
            done.signal()
        }
        done.wait()
        if let failure = outcome.failure { throw failure }
    }

    private final class Outcome: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Error?
        var failure: Error? {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }
}

/// One kind the messenger takes: decoded and checked before its attachments come, handed
/// to the app once they have.
struct CoreRegistration: Sendable {
    let level: Int
    let maxAttachments: Int
    let check: @Sendable (Data) throws -> Void
    let handle: @Sendable (PeerHeader, Data, PeerBlobStore) async throws -> Void

    init<P: PeerPayload>(_ type: P.Type, maxAttachments: Int,
                         handler: @escaping @Sendable (PeerIncoming<P>) async throws -> Void) {
        level = P.level
        self.maxAttachments = maxAttachments
        check = { _ = try Self.decode(P.self, $0) }
        handle = { header, body, blobs in
            try await handler(PeerIncoming(header: header, payload: Self.decode(P.self, body), blobs: blobs))
        }
    }

    private static func decode<P: PeerPayload>(_ type: P.Type, _ body: Data) throws -> P {
        guard let payload = try? PeerJSON.decoder.decode(P.self, from: body) else { throw PeerError.invalid }
        try payload.validate()
        return payload
    }
}

/// One Rust node, through the C interface in PeerCore. Calls block while they send, so
/// make them off the main actor. Once the last reference goes, the node is closed on a
/// queue of its own: closing waits for callbacks that may be waiting for the main actor.
final class CoreNode: @unchecked Sendable {
    private let handle: OpaquePointer
    private let context: Unmanaged<CoreBridge>

    init(config: [String: Any], bridge: CoreBridge) throws {
        let retained = Unmanaged.passRetained(bridge)
        var callbacks = PeerCallbacks()
        callbacks.context = retained.toOpaque()
        callbacks.event = { context, json in
            guard let context, let json else { return }
            Unmanaged<CoreBridge>.fromOpaque(context).takeUnretainedValue().event(String(cString: json))
        }
        callbacks.inbound = { context, json in
            guard let context, let object = CoreNode.object(json) else { return nil }
            let bridge = Unmanaged<CoreBridge>.fromOpaque(context).takeUnretainedValue()
            guard let refusal = bridge.inbound(object) else { return nil }
            return strdup(CoreNode.text(refusal))
        }
        callbacks.free_string = { _, string in free(string) }
        var error: UnsafeMutablePointer<CChar>?
        guard let handle = peer_node_open(Self.text(config), callbacks, &error) else {
            let reason = error.map { String(cString: $0) } ?? "打不开"
            if let error { peer_string_free(error) }
            retained.release()
            throw PeerError.unreachable(reason)
        }
        self.handle = handle
        context = retained
    }

    deinit {
        // Raw pointers, so the closure carries nothing that is not Sendable.
        let handle = UInt(bitPattern: handle)
        let bridge = UInt(bitPattern: context.toOpaque())
        DispatchQueue.global(qos: .utility).async {
            peer_node_close(OpaquePointer(bitPattern: handle))
            if let context = UnsafeMutableRawPointer(bitPattern: bridge) {
                Unmanaged<CoreBridge>.fromOpaque(context).release()
            }
        }
    }

    /// One request; what the core answers, or its failure as a `PeerError`.
    @discardableResult
    func call(_ request: [String: Any]) throws -> Any? {
        guard let answer = peer_node_call(handle, Self.text(request)) else { throw PeerError.invalid }
        defer { peer_string_free(answer) }
        guard let object = Self.object(answer) else { throw PeerError.invalid }
        if let failure = object["error"] as? [String: Any] { throw Self.failure(failure) }
        return object["ok"].flatMap { $0 is NSNull ? nil : $0 }
    }

    /// The same, off the caller's actor; the request as JSON text, from `text`.
    func send(_ request: String) async throws -> Any? {
        try await Task.detached { [self] in
            Answer(value: try call(Self.object(request) ?? [:]))
        }.value.value
    }

    /// JSON as `JSONSerialization` reads it: plain values, safe to hand across.
    private struct Answer: @unchecked Sendable {
        let value: Any?
    }

    static func failure(_ fields: [String: Any]) -> PeerError {
        let reason = fields["reason"] as? String ?? fields["message"] as? String ?? ""
        switch fields["kind"] as? String {
        case "outdated": return .outdatedReceiver
        case "refused": return .refused(reason, code: (fields["code"] as? String).map(PeerRefusal.init(rawValue:)))
        case "keyChanged": return .refused(reason, code: .unverified)
        case "invalid": return .refused(reason, code: .invalid)
        default:
            let prefix = "连不上对方："
            return .unreachable(reason.hasPrefix(prefix) ? String(reason.dropFirst(prefix.count)) : reason)
        }
    }

    static func text(_ object: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    static func object(_ text: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }

    static func object(_ text: UnsafePointer<CChar>?) -> [String: Any]? {
        text.flatMap { object(String(cString: $0)) }
    }
}
