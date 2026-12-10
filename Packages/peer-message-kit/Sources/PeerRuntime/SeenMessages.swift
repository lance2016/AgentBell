import Foundation
import PeerWire

/// The messages kept lately, by sender and id, for `retention`: one caught on the network
/// and sent again, or retried after its answer was lost, is not taken twice. Kept in
/// `file` across launches; nil keeps them only while running.
final class SeenMessages: @unchecked Sendable {
    let retention: TimeInterval
    private let file: URL?
    private let lock = NSLock()
    private var seen: [String: Date]

    init(file: URL?, retention: TimeInterval) {
        self.file = file
        self.retention = retention
        seen = file.flatMap { try? JSONDecoder().decode([String: Date].self, from: Data(contentsOf: $0)) } ?? [:]
    }

    func contains(_ header: PeerHeader) -> Bool {
        lock.withLock { seen[Self.key(header)] != nil }
    }

    func add(_ header: PeerHeader, at date: Date = Date()) {
        lock.withLock {
            seen = seen.filter { date.timeIntervalSince($0.value) < retention }
            seen[Self.key(header)] = date
            guard let file else { return }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder().encode(seen).write(to: file, options: .atomic)
        }
    }

    private static func key(_ header: PeerHeader) -> String { "\(header.senderID ?? header.sender)/\(header.id)" }
}
