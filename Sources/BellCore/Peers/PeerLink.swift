import Foundation
import Network
import PeerTransport
import PeerWire

/// AgentBell's Bonjour service, as listed in the app's `NSBonjourServices`.
public enum PeerBonjour {
    public static let type = "_agentbell._tcp"
    /// The TXT key for digests of the user's GitLab usernames (`PeerProfile.digest`),
    /// comma separated, so an MR's people can be found whatever display name they chose.
    public static let gitlabKey = "gitlab"
}

extension PeerEndpoint {
    /// Digests of their GitLab usernames, once their copy has asked GitLab.
    public var gitlabDigests: [String] {
        (extras[PeerBonjour.gitlabKey] ?? "").split(separator: ",").map(String.init)
    }

    /// Whether this colleague is a person written the way report headers write an MR's
    /// author, `name（username）` or `username`: by their GitLab username, else by their
    /// display name.
    public func isPerson(_ author: String?) -> Bool {
        guard let author else { return false }
        var names = [author]
        if author.hasSuffix("）"), let open = author.range(of: "（") {
            names = [String(author[..<open.lowerBound]), String(author[open.upperBound...].dropLast())]
        }
        let wanted = Set(names.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty })
        if wanted.contains(name.trimmingCharacters(in: .whitespaces).lowercased()) { return true }
        let digests = Set(wanted.map { PeerProfile.digest(gitLabUsername: $0) })
        return gitlabDigests.contains(where: digests.contains)
    }
}

extension PeerMessage {
    /// Returns once the receiver has kept it; throws why it did not.
    public func send(to endpoint: NWEndpoint, timeout: TimeInterval = 10) async throws {
        let connection = PeerConnection(to: endpoint, idleTimeout: timeout)
        defer { connection.cancel() }
        _ = try await PeerDialogue.send(envelope(), over: connection)
    }

    /// Serves a connection: reads one message, hands it to `handler`, and answers with
    /// whether it was kept.
    public static func receiving(_ handler: @escaping @Sendable (PeerMessage) async throws -> Void) -> PeerListener.Handler {
        let receiver = Receiver(handler: handler)
        return { connection in await PeerDialogue.receive(over: connection, with: receiver) }
    }

    private struct Receiver: PeerReceiving {
        let handler: @Sendable (PeerMessage) async throws -> Void
        var blobs: PeerBlobStoring? { nil }

        func knows(_ kind: PeerKindName) -> Bool { Kind(rawValue: kind.rawValue) != nil }

        func admit(_ envelope: PeerEnvelope) async throws {}

        func keep(_ envelope: PeerEnvelope) async throws -> PeerReply {
            try await handler(PeerMessage(envelope))
            return .ok
        }
    }
}
