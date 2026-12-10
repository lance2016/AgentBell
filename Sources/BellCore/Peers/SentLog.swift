import BellSupport
import Foundation

/// Whom a review was sent to, and when.
public struct SentNote: Sendable, Equatable, Codable {
    public let name: String
    public let at: Date

    public init(name: String, at: Date) {
        self.name = name
        self.at = at
    }
}

/// The reviews sent to colleagues, by review id, in one small file beside the inbox.
public struct SentLog: Sendable {
    public let file: URL

    public static var defaultFile: URL {
        BellPaths.supportDirectory.appendingPathComponent("Sent Reviews.json")
    }

    public init(file: URL = SentLog.defaultFile) {
        self.file = file
    }

    /// Oldest first for each review; empty when nothing was sent or the file is unreadable.
    public func load() -> [String: [SentNote]] {
        guard let data = try? Data(contentsOf: file),
              let notes = try? PeerCoding.decoder.decode([String: [SentNote]].self, from: data) else { return [:] }
        return notes
    }

    /// Returns the notes with this one added.
    @discardableResult
    public func add(_ note: SentNote, for reviewID: String) throws -> [String: [SentNote]] {
        var notes = load()
        notes[reviewID, default: []].append(note)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PeerCoding.encoder.encode(notes).write(to: file, options: .atomic)
        return notes
    }
}
