import CoreGraphics
import Foundation
import ImageIO
import PeerWire
import UniformTypeIdentifiers

/// Pictures going out and coming in. Going out, the format is read from the bytes, the
/// metadata (where it was taken, on what) is dropped, and a large picture is made smaller
/// unless the original is asked for. Coming in, a picture must be what it says and small
/// enough to open, so a crafted file cannot fill memory.
public enum ChatImages {
    /// The largest picture sent or taken.
    public static let maxImageBytes = 20 << 20
    /// The largest sticker.
    public static let maxStickerBytes = 2 << 20
    /// Pictures larger than this are made smaller unless the original is asked for.
    public static let reducedEdge = 4096
    public static let reducedBytes = 5 << 20
    /// A sticker's longer side.
    public static let stickerEdge = 512
    /// Pixels a picture may have; more would take too much memory to open.
    public static let maxPixels = 50_000_000
    public static let maxFrames = 500

    public enum Failure: LocalizedError, Equatable {
        case notAnImage
        case tooLarge(Int, limit: Int)
        case unreadable

        public var errorDescription: String? {
            switch self {
            case .notAnImage: "这不是一张能识别的图片"
            case .tooLarge(let size, let limit): "图片有 \(Self.size(size))，最多 \(Self.size(limit))"
            case .unreadable: "图片读不出来"
            }
        }

        static func size(_ bytes: Int) -> String {
            ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        }
    }

    /// A picture ready to keep and send.
    public struct Prepared: Sendable, Equatable {
        public let data: Data
        public let mime: String
        public let width: Int
        public let height: Int
    }

    // MARK: - What it is

    /// The format by its first bytes: PNG, JPEG, GIF, WebP or HEIC; nil for anything else.
    public static func mime(of data: Data) -> String? {
        let bytes = [UInt8](data.prefix(16))
        func at(_ offset: Int, _ ascii: String) -> Bool {
            let expected = Array(ascii.utf8)
            return bytes.count >= offset + expected.count && Array(bytes[offset..<offset + expected.count]) == expected
        }
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if at(0, "GIF8") { return "image/gif" }
        if at(0, "RIFF") && at(8, "WEBP") { return "image/webp" }
        if at(4, "ftyp") && ["heic", "heix", "hevc", "mif1", "msf1"].contains(where: { at(8, $0) }) { return "image/heic" }
        return nil
    }

    private struct Facts {
        let width: Int
        let height: Int
        let frames: Int
        let hasAlpha: Bool
    }

    /// Size and frames from the header alone, without decoding the pixels.
    private static func facts(_ source: CGImageSource) -> Facts? {
        guard CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0
        else { return nil }
        let oriented = (properties[kCGImagePropertyOrientation] as? Int).map { $0 >= 5 } ?? false
        return Facts(width: oriented ? height : width, height: oriented ? width : height,
                     frames: CGImageSourceGetCount(source),
                     hasAlpha: properties[kCGImagePropertyHasAlpha] as? Bool ?? false)
    }

    // MARK: - Going out

    /// A picture to send: GIFs that move stay as they are; the rest are written again
    /// without metadata, and made smaller when large unless `original`.
    public static func prepare(_ data: Data, original: Bool = false) throws -> Prepared {
        guard let mime = mime(of: data),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let facts = facts(source) else { throw Failure.notAnImage }
        guard facts.width * facts.height <= maxPixels, facts.frames <= maxFrames else {
            throw Failure.tooLarge(data.count, limit: maxImageBytes)
        }
        if facts.frames > 1 && mime == "image/gif" {
            guard data.count <= maxImageBytes else { throw Failure.tooLarge(data.count, limit: maxImageBytes) }
            return Prepared(data: data, mime: mime, width: facts.width, height: facts.height)
        }
        let longEdge = max(facts.width, facts.height)
        let reduce = !original && (longEdge > reducedEdge || data.count > reducedBytes)
        let edge = reduce ? min(longEdge, reducedEdge) : longEdge
        let opaque = !facts.hasAlpha
        // A photo made smaller goes as JPEG; a screenshot or anything see-through as PNG.
        let type: UTType = mime == "image/jpeg" || (reduce && opaque) ? .jpeg : mime == "image/heic" ? .heic : .png
        let quality = reduce ? 0.85 : 0.92
        // Not every Mac writes HEIC; JPEG then.
        let written = try (try? write(source, edge: edge, as: type, quality: quality))
            ?? write(source, edge: edge, as: .jpeg, quality: quality)
        guard written.data.count <= maxImageBytes else { throw Failure.tooLarge(written.data.count, limit: maxImageBytes) }
        return written
    }

    /// A sticker: small and square-ish pictures as they are, larger ones brought down to
    /// `stickerEdge`; a GIF that moves stays as it is within the sticker limit.
    public static func prepareSticker(_ data: Data) throws -> Prepared {
        guard let mime = mime(of: data),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let facts = facts(source) else { throw Failure.notAnImage }
        guard facts.width * facts.height <= maxPixels, facts.frames <= maxFrames else {
            throw Failure.tooLarge(data.count, limit: maxStickerBytes)
        }
        if facts.frames > 1 && mime == "image/gif" {
            guard data.count <= maxStickerBytes else { throw Failure.tooLarge(data.count, limit: maxStickerBytes) }
            return Prepared(data: data, mime: mime, width: facts.width, height: facts.height)
        }
        let written = try write(source, edge: min(max(facts.width, facts.height), stickerEdge), as: .png, quality: 1)
        guard written.data.count <= maxStickerBytes else {
            throw Failure.tooLarge(written.data.count, limit: maxStickerBytes)
        }
        return written
    }

    /// Draws the first frame upright at `edge` on its longer side and writes it with no
    /// metadata at all.
    private static func write(_ source: CGImageSource, edge: Int, as type: UTType, quality: Double) throws -> Prepared {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: edge,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw Failure.unreadable
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else {
            throw Failure.unreadable
        }
        let properties: [CFString: Any] = type == .png ? [:] : [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw Failure.unreadable }
        return Prepared(data: output as Data, mime: type.preferredMIMEType ?? "image/png",
                        width: image.width, height: image.height)
    }

    // MARK: - Coming in

    /// Whether an arrived file is the picture its attachment says: a format read from its
    /// bytes, of the declared type, small enough to open.
    public static func check(_ file: URL, as attachment: PeerAttachment) throws {
        let limit = attachment.role == ChatContent.Kind.sticker.rawValue ? maxStickerBytes : maxImageBytes
        guard attachment.size <= limit else { throw Failure.tooLarge(attachment.size, limit: limit) }
        guard let head = try? FileHandle(forReadingFrom: file).read(upToCount: 16),
              let mime = mime(of: head), mime == attachment.mime,
              let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let facts = facts(source),
              facts.width * facts.height <= maxPixels, facts.frames <= maxFrames
        else { throw Failure.notAnImage }
    }

    /// A smaller copy to show, `edge` pixels on its longer side.
    public static func thumbnail(_ file: URL, edge: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: edge,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// The file name extension for a format, for a copy opened in another app.
    public static func fileExtension(_ mime: String) -> String {
        UTType(mimeType: mime)?.preferredFilenameExtension ?? "png"
    }
}
