import Foundation

/// Rules for telling a key from the other values in a config file.
public enum SecretDetector {
    /// Name words that mean the value is a credential.
    static let secretWords: Set<String> = ["KEY", "APIKEY", "TOKEN", "SECRET", "PASSWORD", "PASSWD", "PAT", "CREDENTIAL", "CREDENTIALS"]

    /// Words in a variable or JSON key name, upper-cased: `openaiApiKey` and
    /// `OPENAI_API_KEY` both give OPENAI, API, KEY.
    public static func words(in name: String) -> [String] {
        var words: [String] = []
        var current = ""
        var previous: Character?
        for character in name {
            if !character.isLetter && !character.isNumber {
                if !current.isEmpty { words.append(current) }
                current = ""
            } else {
                if character.isUppercase, let previous, previous.isLowercase, !current.isEmpty {
                    words.append(current)
                    current = ""
                }
                current.append(character)
            }
            previous = character
        }
        if !current.isEmpty { words.append(current) }
        return words.map { $0.uppercased() }
    }

    /// The name says it holds a credential.
    public static func isSecretName(_ name: String) -> Bool {
        let words = words(in: name)
        return words.contains(where: secretWords.contains)
    }

    /// Values in examples and templates that are not real keys.
    public static func isPlaceholder(_ value: String) -> Bool {
        let lowered = value.lowercased()
        if lowered.isEmpty || lowered.count < 8 { return true }
        if lowered.hasPrefix("${") || lowered.hasPrefix("$(") || lowered.hasPrefix("<") || lowered.hasPrefix("{{") { return true }
        if lowered.hasPrefix("$") && isEnvName(String(lowered.dropFirst()).uppercased()) { return true }
        let markers = ["your-", "your_", "yourkey", "xxxx", "****", "changeme", "placeholder", "example", "replace-me", "replace_me"]
        if markers.contains(where: lowered.contains) { return true }
        if Set(lowered).count <= 2 { return true }
        return false
    }

    /// A value worth offering as a key: no spaces, not a URL or a path.
    static func isKeyShaped(_ value: String) -> Bool {
        guard !value.contains(where: \.isWhitespace) else { return false }
        if value.contains("://") || value.hasPrefix("/") || value.hasPrefix("~/") { return false }
        if ["true", "false", "null"].contains(value.lowercased()) || Double(value) != nil { return false }
        return true
    }

    public static func isEnvName(_ name: String) -> Bool {
        name.range(of: #"^[A-Za-z_][A-Za-z0-9_]*$"#, options: .regularExpression) != nil
    }

    /// The first characters up to the provider prefix plus the last four: `sk-ant-…a1B2`.
    public static func mask(_ value: String) -> String {
        guard value.count > 12 else { return String(repeating: "•", count: max(value.count, 4)) }
        let head: Substring
        if let dash = value.prefix(8).lastIndex(where: { $0 == "-" || $0 == "_" }) {
            head = value[...dash]
        } else {
            head = value.prefix(4)
        }
        return "\(head)…\(value.suffix(4))"
    }
}
