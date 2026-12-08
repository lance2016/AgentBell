import Foundation

/// The `kind` of a message, such as "message" or "review". Apps add their own.
public struct PeerKindName: RawRepresentable, Hashable, Sendable, Codable, ExpressibleByStringLiteral,
    CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(stringLiteral value: String) {
        rawValue = value
    }

    public init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var description: String { rawValue }

    /// Asks a copy what it takes; answered with `PeerReply.capabilities`.
    public static let hello: PeerKindName = "hello"
}

/// What one kind of message carries besides the header. Its fields sit flat in the same
/// JSON object as the header's, so they must not reuse a header key.
public protocol PeerPayload: Codable, Sendable {
    static var kind: PeerKindName { get }
    /// The lowest protocol level a receiver must advertise to read it: 1 for the kinds
    /// every copy knows, 2 for those that came with attachments and `hello`.
    static var level: Int { get }
    /// What a sender does when the way to the receiver fails.
    static var delivery: PeerDelivery { get }
    /// Checks beyond decoding; throws `PeerError.invalid`.
    func validate() throws
}

extension PeerPayload {
    public static var level: Int { 1 }
    public static var delivery: PeerDelivery { .retry }
    public func validate() throws {}
}

/// Whether a message is tried again after trouble on the way. Receivers keep a message
/// once by its id, so a second try never doubles it.
public enum PeerDelivery: Sendable {
    /// Once: worth nothing later, such as a reminder.
    case once
    /// A couple more times within seconds, while the colleague may still be there.
    case retry
}

/// A file that travels with a message, named by its content. The receiver asks only for
/// those it does not already hold, so the same picture is sent once.
public struct PeerAttachment: Sendable, Hashable, Codable {
    /// Lowercase hex.
    public let sha256: String
    public let size: Int
    public let mime: String
    /// What the app makes of it, such as "image" or "sticker".
    public let role: String
    /// Pixels, for an image, so a placeholder of the right shape shows before it arrives.
    public let width: Int?
    public let height: Int?

    public init(sha256: String, size: Int, mime: String, role: String, width: Int? = nil, height: Int? = nil) {
        self.sha256 = sha256
        self.size = size
        self.mime = mime
        self.role = role
        self.width = width
        self.height = height
    }

    public static func isDigest(_ text: String) -> Bool {
        text.count == 64 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    var isValid: Bool {
        Self.isDigest(sha256) && size > 0 && !mime.isEmpty && mime.count <= 100 && !role.isEmpty && role.count <= 40
            && mime.unicodeScalars.allSatisfy(\.isASCII) && (width ?? 1) > 0 && (height ?? 1) > 0
    }
}

/// The fields every message carries, whatever its kind.
public struct PeerHeader: Sendable, Equatable, Codable {
    /// Bumped only when an older copy could no longer read what a newer one sends. New
    /// kinds and fields leave it alone: see `PeerPayload.level`.
    public static let protocolVersion = 1
    public static let maxSender = 100
    public static let maxAttachments = 16

    public let version: Int
    /// A UUID: receivers name files by it.
    public let id: String
    public let kind: PeerKindName
    /// The sender's display name and avatar emoji.
    public let sender: String
    public let avatar: String?
    /// The sender's device, a UUID: the `id` its Bonjour record advertises. Nil from
    /// copies that came before it, which are matched by name instead.
    public let senderID: String?
    /// The public half of the sender device's signing key, base64; the message's `sig`
    /// is made with it. Nil only on messages nobody signed, which receivers turn down.
    public let key: String?
    /// The receiving device, signed with the rest, so a message caught on the network
    /// cannot be played to someone else.
    public let to: String?
    public let sentAt: Date
    public let attachments: [PeerAttachment]?

    public init(kind: PeerKindName, sender: String, avatar: String? = nil, senderID: String? = nil, key: String? = nil,
                to: String? = nil, id: String = UUID().uuidString, sentAt: Date = Date(),
                attachments: [PeerAttachment]? = nil) {
        version = Self.protocolVersion
        self.id = id
        self.kind = kind
        self.sender = sender
        self.avatar = avatar
        self.senderID = senderID
        self.key = key
        self.to = to
        self.sentAt = sentAt
        self.attachments = attachments?.isEmpty == true ? nil : attachments
    }

    /// A UUID written the one way `UUID.uuidString` writes it, so one device has one id.
    public static func isDeviceID(_ text: String) -> Bool { UUID(uuidString: text)?.uuidString == text }

    /// The avatar, then the name.
    public var from: String { [avatar, sender].compactMap { $0 }.joined(separator: " ") }

    func validate() throws {
        guard UUID(uuidString: id) != nil,
              senderID.map(Self.isDeviceID) ?? true,
              to.map(Self.isDeviceID) ?? true,
              key.map(PeerSigner.isPublicKey) ?? true,
              !sender.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              sender.count <= Self.maxSender,
              avatar.map({ PeerProfile.avatar($0) != nil }) ?? true,
              (attachments ?? []).count <= Self.maxAttachments,
              (attachments ?? []).allSatisfy(\.isValid)
        else { throw PeerError.invalid }
    }
}

/// One message as it goes over the wire: the header, and the whole JSON object, from
/// which the kind's own fields are read.
public struct PeerEnvelope: Sendable {
    /// Header keys; a payload may not use them.
    public static let headerKeys: Set<String> = ["version", "id", "kind", "sender", "avatar", "senderID", "key", "to",
                                                 "sentAt", "attachments", signatureKey]
    /// The signature over the rest of the object, written as `canonical` writes it.
    public static let signatureKey = "sig"

    public let header: PeerHeader
    /// The JSON object, as sent.
    public let data: Data

    /// `compatibility` holds fields every message carries for copies that require them,
    /// such as an empty `report`; a payload's own field of the same name wins. With
    /// `signer`, whose public key the header must carry, the message is signed.
    public static func make<P: PeerPayload>(_ payload: P, header: PeerHeader, compatibility: [String: String] = [:],
                                            signer: PeerSigner? = nil) throws -> PeerEnvelope {
        precondition(header.kind == P.kind, "a \(P.kind) payload under a \(header.kind) header")
        return try make(fields: payload, header: header, compatibility: compatibility, signer: signer)
    }

    /// For a type that carries several kinds' fields at once.
    public static func make(fields: some Encodable, header: PeerHeader, compatibility: [String: String] = [:],
                            signer: PeerSigner? = nil) throws -> PeerEnvelope {
        let encoder = PeerJSON.encoder
        guard var object = try JSONSerialization.jsonObject(with: encoder.encode(header)) as? [String: Any],
              let own = try JSONSerialization.jsonObject(with: encoder.encode(fields)) as? [String: Any]
        else { throw PeerError.invalid }
        precondition(Self.headerKeys.isDisjoint(with: own.keys), "a payload reuses a header key")
        for (key, value) in compatibility where own[key] == nil { object[key] = value }
        object.merge(own) { _, payload in payload }
        if let signer {
            precondition(header.key == signer.publicKey, "a header without the signer's key")
            object[signatureKey] = try signer.signature(for: canonical(object))
        }
        return PeerEnvelope(header: header, data: try canonical(object))
    }

    /// How an object is written, both to send it and to check its signature: the same
    /// object always gives the same bytes.
    static func canonical(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    }

    /// The header's key, once the signature is found to be made with it; throws when the
    /// message is unsigned or the signature does not match.
    public func verifiedKey() throws -> String {
        guard let key = header.key, var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let signature = object.removeValue(forKey: Self.signatureKey) as? String,
              PeerSigner.isValid(signature, of: try Self.canonical(object), by: key)
        else { throw PeerError.refused("消息没有签名或签名不对", code: .unverified) }
        return key
    }

    /// Reads the header and checks it. `knows` says whether this copy takes the kind:
    /// a version it cannot read, then a kind it does not know, are named as such.
    public static func read(_ data: Data, knows: (PeerKindName) -> Bool) throws -> PeerEnvelope {
        struct Opening: Decodable {
            let version: Int
            let kind: PeerKindName
        }
        guard let opening = try? PeerJSON.decoder.decode(Opening.self, from: data) else { throw PeerError.invalid }
        guard opening.version == PeerHeader.protocolVersion else { throw PeerError.versionMismatch }
        guard knows(opening.kind) else { throw PeerError.unsupportedKind }
        guard let header = try? PeerJSON.decoder.decode(PeerHeader.self, from: data) else { throw PeerError.invalid }
        try header.validate()
        return PeerEnvelope(header: header, data: data)
    }

    /// The kind's own fields, checked.
    public func payload<P: PeerPayload>(_ type: P.Type) throws -> P {
        guard header.kind == P.kind, let payload = try? PeerJSON.decoder.decode(P.self, from: data) else {
            throw PeerError.invalid
        }
        try payload.validate()
        return payload
    }

    /// For a type that carries several kinds' fields at once.
    public func fields<T: Decodable>(_ type: T.Type) throws -> T {
        guard let fields = try? PeerJSON.decoder.decode(T.self, from: data) else { throw PeerError.invalid }
        return fields
    }
}
