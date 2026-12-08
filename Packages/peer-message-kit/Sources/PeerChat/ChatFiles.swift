import CoreServices
import Foundation
import PeerRuntime
import PeerWire
import UniformTypeIdentifiers

/// Any file sent as it is, such as a log or an archive: kept by its digest like a picture,
/// with its name travelling beside it.
public enum ChatFiles {
    public static let maxBytes = 100 << 20
    public static let maxName = 200

    public enum Failure: LocalizedError, Equatable {
        case folder
        case empty
        case tooLarge(Int)
        case unreadable

        public var errorDescription: String? {
            switch self {
            case .folder: "文件夹不能直接发，先压缩成一个文件"
            case .empty: "这个文件是空的"
            case .tooLarge(let size): "文件有 \(ChatImages.Failure.size(size))，最多 \(ChatImages.Failure.size(ChatFiles.maxBytes))"
            case .unreadable: "文件读不出来"
            }
        }
    }

    /// The name as it may be shown and saved under: one path component, no control
    /// characters, not hidden. Nil when nothing usable is left.
    public static func safeName(_ name: String) -> String? {
        let cleaned = String(name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let visible = String(cleaned.drop { $0 == "." })
        guard !visible.isEmpty else { return nil }
        return String(visible.prefix(maxName))
    }

    /// From the name's extension; anything unknown is plain bytes.
    public static func mime(forName name: String) -> String {
        let ext = (name as NSString).pathExtension
        return UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
    }

    /// Copies the file among the attachments and describes it. Slow for a large file:
    /// call it off the main actor.
    public static func keep(_ url: URL, in blobs: PeerBlobStore) throws -> (attachment: PeerAttachment, name: String) {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
        if values?.isDirectory == true { throw Failure.folder }
        guard let size = values?.fileSize else { throw Failure.unreadable }
        guard size > 0 else { throw Failure.empty }
        guard size <= maxBytes else { throw Failure.tooLarge(size) }
        let name = safeName(url.lastPathComponent) ?? "文件"
        let sha256: String
        do {
            sha256 = try blobs.put(contentsOf: url)
        } catch {
            throw Failure.unreadable
        }
        return (PeerAttachment(sha256: sha256, size: size, mime: mime(forName: name), role: ChatContent.Kind.file.rawValue),
                name)
    }

    /// Copies a received file to `destination`, marked as downloaded, so the system checks
    /// it before it runs or opens as an app.
    public static func export(_ file: URL, to destination: URL, from app: String) throws {
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.copyItem(at: file, to: destination)
        var target = destination
        var values = URLResourceValues()
        values.quarantineProperties = [
            kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String,
            kLSQuarantineAgentNameKey as String: app,
        ]
        try target.setResourceValues(values)
    }
}
