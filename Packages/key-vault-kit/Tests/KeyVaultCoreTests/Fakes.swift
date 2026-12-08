import Foundation

/// Made-up keys, put together at run time so no full key shape sits in the source:
/// the repository is public and secret scanners read it.
enum Fake {
    static func key(_ parts: String..., length: Int = 40) -> String {
        let alphabet = Array("abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        let body = (0..<length).map { alphabet[($0 * 7 + 3) % alphabet.count] }
        return parts.joined() + String(body)
    }

    static let anthropic = key("sk-", "ant-", "api03-")
    static let openai = key("sk-", "proj-")
    static let github = key("gh", "p_", length: 36)
    static let gitlab = key("gl", "pat-", length: 20)
    static let aws = "AK" + "IA" + "QWERTYUPASDFGHJK"
    static let opaque = key("", length: 32)
}
