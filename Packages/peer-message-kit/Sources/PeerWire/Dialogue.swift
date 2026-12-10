import CryptoKit
import Foundation

/// Where attachments are kept, by their SHA-256.
public protocol PeerBlobStoring: Sendable {
    func contains(_ sha256: String) -> Bool
    /// A new, empty file to write an arriving attachment into.
    func scratchFile() throws -> URL
    /// Takes a file whose content was checked to hash to `sha256`.
    func adopt(_ file: URL, as sha256: String) throws
    func remove(_ sha256: String)
}

/// What the receiving end decides.
public protocol PeerReceiving: Sendable {
    func knows(_ kind: PeerKindName) -> Bool
    /// Where attachments go; nil when this copy takes none.
    var blobs: PeerBlobStoring? { get }
    /// Before any attachment is fetched: throws to turn it down, or answers at once, as
    /// for a message already kept; nil goes on.
    func admit(_ envelope: PeerEnvelope) async throws -> PeerReply?
    /// Once its attachments are held: keeps it and says so, or throws.
    func keep(_ envelope: PeerEnvelope) async throws -> PeerReply
}

/// One exchange on one connection. The sender writes the message. The receiver answers,
/// or first lists the attachments it lacks (`need`); the sender then writes each of them
/// in `PeerFrame.chunkSize` pieces, in that order, and the receiver answers. A copy from
/// before attachments only ever answers once, and never sees a piece.
public enum PeerDialogue {
    /// Returns the receiver's final answer once it kept the message; throws why it did not.
    /// `files` holds each attachment's file by its SHA-256.
    public static func send(_ envelope: PeerEnvelope, files: [String: URL] = [:], over channel: PeerFrameChannel,
                            progress: (@Sendable (_ sent: Int64, _ total: Int64) -> Void)? = nil) async throws -> PeerReply {
        try await channel.writeFrame(envelope.data)
        var reply = try PeerReply.decode(await channel.readFrame())
        if let need = reply.need, reply.error == nil {
            let manifest = Dictionary((envelope.header.attachments ?? []).map { ($0.sha256, $0) }) { first, _ in first }
            guard Set(need).count == need.count else { throw PeerError.invalid }
            let wanted = try need.map { sha256 -> (PeerAttachment, URL) in
                guard let attachment = manifest[sha256], let file = files[sha256] else { throw PeerError.invalid }
                return (attachment, file)
            }
            let total = wanted.reduce(Int64(0)) { $0 + Int64($1.0.size) }
            var sent = Int64(0)
            progress?(0, total)
            for (attachment, file) in wanted {
                try await stream(file, size: attachment.size, over: channel) { count in
                    sent += Int64(count)
                    progress?(sent, total)
                }
            }
            reply = try PeerReply.decode(await channel.readFrame())
        }
        if let error = reply.error { throw PeerError.refused(error, code: reply.refusal) }
        return reply
    }

    /// Reads one message, fetches what it lacks, and answers.
    public static func receive(over channel: PeerFrameChannel, with receiver: PeerReceiving) async {
        let reply: PeerReply
        do {
            let envelope = try PeerEnvelope.read(await channel.readFrame(), knows: receiver.knows)
            if let answer = try await receiver.admit(envelope) {
                if let data = try? answer.encoded() { try? await channel.writeFrame(data) }
                return
            }
            var seen: Set<String> = []
            let manifest = (envelope.header.attachments ?? []).filter { seen.insert($0.sha256).inserted }
            // What this exchange brought in goes again if the message is not kept, so
            // a copy sending what is turned down cannot fill the disk.
            var fetched: [String] = []
            do {
                if !manifest.isEmpty {
                    guard let blobs = receiver.blobs else { throw PeerError.unsupportedKind }
                    let missing = manifest.filter { !blobs.contains($0.sha256) }
                    if !missing.isEmpty {
                        try await channel.writeFrame(PeerReply(error: nil, code: nil, need: missing.map(\.sha256)).encoded())
                        for attachment in missing {
                            try await fetch(attachment, over: channel, into: blobs)
                            fetched.append(attachment.sha256)
                        }
                    }
                }
                reply = try await receiver.keep(envelope)
            } catch {
                for sha256 in fetched { receiver.blobs?.remove(sha256) }
                throw error
            }
        } catch let failure as PeerError {
            reply = PeerReply(failure)
        } catch {
            reply = PeerReply(error: error.localizedDescription, code: nil)
        }
        if let data = try? reply.encoded() { try? await channel.writeFrame(data) }
    }

    private static func stream(_ file: URL, size: Int, over channel: PeerFrameChannel,
                               sent: (Int) -> Void) async throws {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: file)
        } catch {
            throw PeerError.connection("附件读不出来：\(file.lastPathComponent)")
        }
        defer { try? handle.close() }
        var remaining = size
        while remaining > 0 {
            guard let chunk = try handle.read(upToCount: min(PeerFrame.chunkSize, remaining)), !chunk.isEmpty else {
                throw PeerError.connection("附件在发送时变了")
            }
            try await channel.writeFrame(chunk)
            remaining -= chunk.count
            sent(chunk.count)
        }
    }

    private static func fetch(_ attachment: PeerAttachment, over channel: PeerFrameChannel,
                              into blobs: PeerBlobStoring) async throws {
        let scratch = try blobs.scratchFile()
        var adopted = false
        defer { if !adopted { try? FileManager.default.removeItem(at: scratch) } }
        let handle = try FileHandle(forWritingTo: scratch)
        var hasher = SHA256()
        var remaining = attachment.size
        do {
            while remaining > 0 {
                let chunk = try await channel.readFrame()
                guard chunk.count <= remaining else { throw PeerError.invalid }
                try handle.write(contentsOf: chunk)
                hasher.update(data: chunk)
                remaining -= chunk.count
            }
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }
        guard hexDigest(hasher.finalize()) == attachment.sha256 else {
            throw PeerError.refused("附件内容和清单对不上", code: .invalid)
        }
        do {
            try blobs.adopt(scratch, as: attachment.sha256)
        } catch {
            throw PeerError.refused("对方的电脑没能保存附件", code: .notSaved)
        }
        adopted = true
    }

    public static func hexDigest(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    /// The SHA-256 of a file, read in pieces.
    public static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: PeerFrame.chunkSize), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hexDigest(hasher.finalize())
    }
}
