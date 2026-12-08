import Foundation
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
