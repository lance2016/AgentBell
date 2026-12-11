import CryptoKit
import Foundation
import PeerWire

/// Attachments, one file each, named by their SHA-256 under a folder of its first two
/// characters. Only a digest names a file, so nothing from the network reaches outside.
public struct PeerBlobStore: Sendable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// Where the file is when held, else nil.
    public func url(for sha256: String) -> URL? {
        guard let url = location(sha256), FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    public func contains(_ sha256: String) -> Bool { url(for: sha256) != nil }

    public func scratchFile() throws -> URL {
        let folder = root.appendingPathComponent(".scratch", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(UUID().uuidString)
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        return url
    }

    public func adopt(_ file: URL, as sha256: String) throws {
        guard let target = location(sha256) else { throw PeerError.invalid }
        if FileManager.default.fileExists(atPath: target.path) {
            try FileManager.default.removeItem(at: file)
            return
        }
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: file, to: target)
    }

    /// Keeps `data` and returns its digest.
    @discardableResult
    public func put(_ data: Data) throws -> String {
        let scratch = try scratchFile()
        try data.write(to: scratch, options: .atomic)
        let sha256 = try Self.sha256(of: scratch)
        try adopt(scratch, as: sha256)
        return sha256
    }

    /// Keeps a copy of `file` and returns its digest.
    @discardableResult
    public func put(contentsOf file: URL) throws -> String {
        let scratch = try scratchFile()
        try FileManager.default.removeItem(at: scratch)
        try FileManager.default.copyItem(at: file, to: scratch)
        // A copy keeps the original's date: made new, so tidying leaves it while it is
        // hashed and until a message names it.
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: scratch.path)
        let sha256 = try Self.sha256(of: scratch)
        try adopt(scratch, as: sha256)
        return sha256
    }

    /// The SHA-256 of a file, read in pieces, as hex.
    static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 256 << 10), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public func remove(_ sha256: String) {
        if let url = url(for: sha256) { try? FileManager.default.removeItem(at: url) }
    }

    /// Removes every file but those in `keeping`, and anything left half written. Only
    /// files untouched since `before` go: one that just arrived may not be listed anywhere
    /// yet, and one being written is still in use. Returns how many bytes went.
    @discardableResult
    public func collect(keeping: Set<String>, before: Date = Date().addingTimeInterval(-600)) -> Int64 {
        var freed = Int64(0)
        for (sha256, url, size) in files() where !keeping.contains(sha256) && Self.modified(url) < before {
            if (try? FileManager.default.removeItem(at: url)) != nil { freed += size }
        }
        let scratch = root.appendingPathComponent(".scratch", isDirectory: true)
        for url in (try? FileManager.default.contentsOfDirectory(at: scratch, includingPropertiesForKeys: nil)) ?? []
        where Self.modified(url) < before {
            try? FileManager.default.removeItem(at: url)
        }
        return freed
    }

    private static func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    /// Bytes held.
    public func size() -> Int64 {
        files().reduce(0) { $0 + $1.2 }
    }

    private func files() -> [(String, URL, Int64)] {
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey],
                                                               options: [.skipsHiddenFiles]) else { return [] }
        return enumerator.compactMap { item -> (String, URL, Int64)? in
            guard let url = item as? URL, PeerAttachment.isDigest(url.lastPathComponent) else { return nil }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 } ?? 0
            return (url.lastPathComponent, url, Int64(size))
        }
    }

    private func location(_ sha256: String) -> URL? {
        guard PeerAttachment.isDigest(sha256) else { return nil }
        return root.appendingPathComponent(String(sha256.prefix(2)), isDirectory: true).appendingPathComponent(sha256)
    }
}
