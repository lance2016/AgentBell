import Foundation
import PeerWire

/// A message waiting for its receiver: already signed, so it goes as it was written,
/// under the same id, whenever the device comes back.
public struct PeerQueued: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let deviceID: String
    public let kind: PeerKindName
    /// The lowest protocol level the receiver must speak.
    public let level: Int
    public let attachments: [PeerAttachment]
    public let queuedAt: Date
    /// The message as it goes over the wire.
    let envelope: Data
}

/// How `Messenger.post` went.
public enum PeerPostOutcome: Sendable, Equatable {
    /// The receiver kept it.
    case delivered
    /// The receiver is away: it goes once they are back, and the kind's `onSettled` hears how.
    case queued
}

/// The waiting messages, one JSON file each, named by message id.
struct PeerOutbox: Sendable {
    let root: URL

    /// Files that do not read are skipped.
    func load() -> [PeerQueued] {
        let files = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                                   options: [.skipsHiddenFiles])) ?? []
        let decoder = PeerJSON.decoder
        return files.filter { $0.pathExtension == "json" }
            .compactMap { (try? Data(contentsOf: $0)).flatMap { try? decoder.decode(PeerQueued.self, from: $0) } }
            .sorted { $0.queuedAt < $1.queuedAt }
    }

    func save(_ queued: PeerQueued) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try PeerJSON.encoder.encode(queued).write(to: try url(for: queued.id), options: .atomic)
    }

    func remove(_ id: String) {
        guard let url = try? url(for: id) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private func url(for id: String) throws -> URL {
        guard UUID(uuidString: id) != nil else { throw PeerError.invalid }
        return root.appendingPathComponent(id.lowercased() + ".json")
    }
}
