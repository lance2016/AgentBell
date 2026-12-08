import CryptoKit
import Foundation
import PeerWire

extension PeerProfile {
    /// What a copy advertises for a GitLab username: enough to recognise someone whose
    /// username is already known, without spelling it out to the whole network.
    public static func digest(gitLabUsername username: String) -> String {
        let normalized = "agentbell-gitlab:" + username.trimmingCharacters(in: .whitespaces).lowercased()
        return SHA256.hash(data: Data(normalized.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}
