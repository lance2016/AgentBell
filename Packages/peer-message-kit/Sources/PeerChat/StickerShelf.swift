import Foundation
import Observation
import PeerRuntime
import PeerWire

/// One sticker: an attachment kept by its digest, so the same picture saved from a chat
/// or sent again is one file.
public struct Sticker: Codable, Equatable, Identifiable, Sendable {
    public let sha256: String
    public let size: Int
    public let mime: String
    public let width: Int
    public let height: Int
    public let addedAt: Date

    public var id: String { sha256 }

    public var attachment: PeerAttachment {
        PeerAttachment(sha256: sha256, size: size, mime: mime, role: ChatContent.Kind.sticker.rawValue,
                       width: width, height: height)
    }
}

/// The user's stickers, newest first, listed in one small file beside the attachments
/// they name.
@MainActor
@Observable
public final class StickerShelf {
    public private(set) var stickers: [Sticker] = []

    @ObservationIgnored private let index: URL
    @ObservationIgnored private let blobs: PeerBlobStore
    /// Something went wrong that the app may want to log.
    @ObservationIgnored public var log: (String) -> Void = { _ in }

    public init(root: URL, blobs: PeerBlobStore) {
        index = root.appendingPathComponent("index.json")
        self.blobs = blobs
    }

    /// Stickers whose file is gone are left out.
    public func load() {
        guard let data = try? Data(contentsOf: index),
              let saved = try? PeerJSON.decoder.decode([Sticker].self, from: data) else { return }
        stickers = saved.filter { blobs.contains($0.sha256) }
    }

    public func contains(_ sha256: String) -> Bool { stickers.contains { $0.sha256 == sha256 } }

    /// The digests the shelf keeps, so tidying leaves them.
    public var inUse: Set<String> { Set(stickers.map(\.sha256)) }

    /// A picture from a file or the pasteboard, made a sticker: brought down to the
    /// sticker size, or kept as it is when it already fits.
    @discardableResult
    public func add(_ data: Data) async throws -> Sticker {
        let prepared = try await Task.detached(priority: .userInitiated) { try ChatImages.prepareSticker(data) }.value
        let sha256 = try blobs.put(prepared.data)
        return try put(Sticker(sha256: sha256, size: prepared.data.count, mime: prepared.mime, width: prepared.width,
                               height: prepared.height, addedAt: Date()))
    }

    /// A picture or sticker from a conversation. A sticker that fits is kept as it is,
    /// sharing its file; anything larger is made a sticker first.
    @discardableResult
    public func add(_ attachment: PeerAttachment) async throws -> Sticker {
        if let saved = stickers.first(where: { $0.sha256 == attachment.sha256 }) { return saved }
        if attachment.role == ChatContent.Kind.sticker.rawValue, attachment.size <= ChatImages.maxStickerBytes,
           let width = attachment.width, let height = attachment.height, blobs.contains(attachment.sha256) {
            return try put(Sticker(sha256: attachment.sha256, size: attachment.size, mime: attachment.mime,
                                   width: width, height: height, addedAt: Date()))
        }
        guard let file = blobs.url(for: attachment.sha256) else { throw ChatImages.Failure.unreadable }
        let data = try await Task.detached(priority: .userInitiated) { try Data(contentsOf: file) }.value
        return try await add(data)
    }

    public func remove(_ sha256: String) {
        stickers.removeAll { $0.sha256 == sha256 }
        save()
    }

    /// Newest first; the same picture again moves to the front.
    private func put(_ sticker: Sticker) throws -> Sticker {
        stickers = [sticker] + stickers.filter { $0.sha256 != sticker.sha256 }
        save()
        return sticker
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: index.deletingLastPathComponent(), withIntermediateDirectories: true)
            try PeerJSON.encoder.encode(stickers).write(to: index, options: .atomic)
        } catch {
            log("saving stickers failed: \(error.localizedDescription)")
        }
    }
}
