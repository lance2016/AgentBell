import CryptoKit
import Foundation
import Testing
@testable import PeerWire

/// Attachments kept in a folder of their own, for one test.
final class FolderBlobs: PeerBlobStoring, @unchecked Sendable {
    let root: URL
    private let lock = NSLock()

    init() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("blobs-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func contains(_ sha256: String) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent(sha256).path)
    }

    func remove(_ sha256: String) {
        try? FileManager.default.removeItem(at: root.appendingPathComponent(sha256))
    }

    func scratchFile() throws -> URL {
        let url = root.appendingPathComponent("scratch-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        return url
    }

    func adopt(_ file: URL, as sha256: String) throws {
        try lock.withLock {
            let target = root.appendingPathComponent(sha256)
            if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: file) }
            else { try FileManager.default.moveItem(at: file, to: target) }
        }
    }

    func data(_ sha256: String) -> Data? { try? Data(contentsOf: root.appendingPathComponent(sha256)) }

    /// Writes `data` beside the store and describes it.
    func file(_ data: Data, role: String = "image") throws -> (PeerAttachment, URL) {
        let sha = PeerDialogue.hexDigest(SHA256.hash(data: data))
        let url = root.appendingPathComponent("outgoing-\(UUID().uuidString)")
        try data.write(to: url)
        return (PeerAttachment(sha256: sha, size: data.count, mime: "application/octet-stream", role: role), url)
    }
}

/// A receiver that keeps what it is sent, or refuses with a fixed error.
final class Keeper: PeerReceiving, @unchecked Sendable {
    let blobs: PeerBlobStoring?
    var refuseAtAdmit: PeerError?
    var capabilities: PeerCapabilities?
    private let lock = NSLock()
    private var kept: [PeerEnvelope] = []
    var all: [PeerEnvelope] { lock.withLock { kept } }

    init(blobs: PeerBlobStoring?) {
        self.blobs = blobs
    }

    func knows(_ kind: PeerKindName) -> Bool { kind == Note.kind || kind == Picture.kind || kind == .hello }

    func admit(_ envelope: PeerEnvelope) async throws -> PeerReply? {
        if let refuseAtAdmit { throw refuseAtAdmit }
        return nil
    }

    func keep(_ envelope: PeerEnvelope) async throws -> PeerReply {
        if envelope.header.kind == .hello { return PeerReply(error: nil, code: nil, capabilities: capabilities) }
        lock.withLock { kept.append(envelope) }
        return .ok
    }
}

struct DialogueTests {
    private func exchange(_ envelope: PeerEnvelope, files: [String: URL] = [:], to keeper: Keeper,
                          progress: (@Sendable (Int64, Int64) -> Void)? = nil) async throws -> PeerReply {
        let (sender, receiver) = PeerPipe.pair()
        async let served: Void = PeerDialogue.receive(over: receiver, with: keeper)
        do {
            let reply = try await PeerDialogue.send(envelope, files: files, over: sender, progress: progress)
            await served
            return reply
        } catch {
            await served
            throw error
        }
    }

    @Test func aMessageWithoutAttachmentsIsAnsweredOnce() async throws {
        let keeper = Keeper(blobs: nil)
        let envelope = try PeerEnvelope.make(Note(text: "hi"), header: PeerHeader(kind: Note.kind, sender: "a"))
        #expect(try await exchange(envelope, to: keeper) == .ok)
        #expect(try keeper.all.map { try $0.payload(Note.self) } == [Note(text: "hi")])
    }

    @Test func aRefusalComesBackWithItsCode() async throws {
        let keeper = Keeper(blobs: nil)
        keeper.refuseAtAdmit = .refused("不收", code: .blocked)
        let envelope = try PeerEnvelope.make(Note(text: "hi"), header: PeerHeader(kind: Note.kind, sender: "a"))
        await #expect(throws: PeerError.refused("不收", code: .blocked)) { try await exchange(envelope, to: keeper) }
        #expect(keeper.all.isEmpty)
    }

    @Test func anUnknownKindIsNamedAsSuch() async throws {
        struct Other: PeerPayload { static let kind: PeerKindName = "other" }
        let envelope = try PeerEnvelope.make(Other(), header: PeerHeader(kind: Other.kind, sender: "a"))
        await #expect(throws: PeerError.refused(PeerError.unsupportedKind.localizedDescription, code: .unsupportedKind)) {
            try await exchange(envelope, to: Keeper(blobs: nil))
        }
    }

    @Test func onlyMissingAttachmentsAreSentAndTheyArriveWhole() async throws {
        let blobs = FolderBlobs()
        let outgoing = FolderBlobs()
        // Three pieces and a bit.
        let big = Data((0..<(PeerFrame.chunkSize * 3 + 17)).map { UInt8($0 % 251) })
        let (first, firstFile) = try outgoing.file(big)
        let (second, secondFile) = try outgoing.file(Data("small".utf8), role: "sticker")
        let header = PeerHeader(kind: Picture.kind, sender: "a", attachments: [first, second, first])
        let envelope = try PeerEnvelope.make(Picture(caption: nil), header: header)
        let files = [first.sha256: firstFile, second.sha256: secondFile]
        let keeper = Keeper(blobs: blobs)
        let seen = Steps()
        _ = try await exchange(envelope, files: files, to: keeper) { sent, total in seen.add(sent, total) }
        #expect(blobs.data(first.sha256) == big)
        #expect(blobs.data(second.sha256) == Data("small".utf8))
        #expect(seen.last?.0 == Int64(big.count + 5) && seen.last?.1 == Int64(big.count + 5))
        // Again: both are held, so nothing goes but the message.
        let again = Steps()
        _ = try await exchange(envelope, files: files, to: keeper) { sent, total in again.add(sent, total) }
        #expect(again.count == 0)
        #expect(keeper.all.count == 2)
    }

    @Test func anAttachmentThatDoesNotMatchItsDigestIsRefused() async throws {
        let blobs = FolderBlobs()
        let outgoing = FolderBlobs()
        let (attachment, file) = try outgoing.file(Data("one".utf8))
        try Data("two".utf8).write(to: file)
        let header = PeerHeader(kind: Picture.kind, sender: "a", attachments: [attachment])
        let envelope = try PeerEnvelope.make(Picture(caption: "x"), header: header)
        let keeper = Keeper(blobs: blobs)
        await #expect(throws: PeerError.refused("附件内容和清单对不上", code: .invalid)) {
            try await exchange(envelope, files: [attachment.sha256: file], to: keeper)
        }
        #expect(!blobs.contains(attachment.sha256))
        #expect(keeper.all.isEmpty)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: blobs.root.path)
        #expect(leftovers.isEmpty)
    }

    @Test func aCopyThatTakesNoAttachmentsSaysSo() async throws {
        let outgoing = FolderBlobs()
        let (attachment, file) = try outgoing.file(Data("one".utf8))
        let header = PeerHeader(kind: Picture.kind, sender: "a", attachments: [attachment])
        let envelope = try PeerEnvelope.make(Picture(caption: nil), header: header)
        await #expect(throws: PeerError.refused(PeerError.unsupportedKind.localizedDescription, code: .unsupportedKind)) {
            try await exchange(envelope, files: [attachment.sha256: file], to: Keeper(blobs: nil))
        }
    }

    @Test func helloIsAnsweredWithWhatTheCopyTakes() async throws {
        struct Hello: PeerPayload { static let kind = PeerKindName.hello }
        let keeper = Keeper(blobs: nil)
        let capabilities = PeerCapabilities(level: 2, kinds: [Note.kind, Picture.kind], maxAttachment: 1 << 20)
        keeper.capabilities = capabilities
        let envelope = try PeerEnvelope.make(Hello(), header: PeerHeader(kind: .hello, sender: "a"))
        #expect(try await exchange(envelope, to: keeper).capabilities == capabilities)
    }
}

final class Steps: @unchecked Sendable {
    private let lock = NSLock()
    private var steps: [(Int64, Int64)] = []
    func add(_ sent: Int64, _ total: Int64) { lock.withLock { steps.append((sent, total)) } }
    var last: (Int64, Int64)? { lock.withLock { steps.last } }
    var count: Int { lock.withLock { steps.count } }
}
