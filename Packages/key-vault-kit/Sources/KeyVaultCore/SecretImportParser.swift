import Foundation

/// A key found in an imported file, before the user picks what to keep.
public struct ImportCandidate: Identifiable, Equatable, Sendable {
    public enum Confidence: Sendable {
        /// Both the name and the value look like a key: checked by default.
        case high
        /// Only one of them does: listed but unchecked.
        case low
    }

    public let id = UUID()
    /// The variable or JSON key it was under.
    public let sourceName: String
    /// Where in the file, for the preview: "第 3 行" or "env.ANTHROPIC_API_KEY".
    public let location: String
    public let envName: String
    public let value: String
    public let provider: String?
    public let confidence: Confidence

    public var masked: String { SecretDetector.mask(value) }
    public var fingerprint: String { SecretEntry.fingerprint(of: value) }

    public func entry(now: Date = Date()) -> SecretEntry {
        SecretEntry(name: sourceName, envName: envName, value: value, provider: provider, createdAt: now)
    }
}

/// Finds keys in .env files, shell profiles, JSON, TOML and simple YAML.
/// Nothing here logs or keeps the text it reads.
public enum SecretImportParser {
    public static func parse(_ text: String) -> [ImportCandidate] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var found: [ImportCandidate]
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("["),
           let json = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)) {
            found = []
            walk(json, path: [], into: &found)
        } else {
            found = parseLines(text)
        }
        var seen = Set<String>()
        return found.filter { seen.insert($0.value).inserted }
    }

    private static func walk(_ node: Any, path: [String], into found: inout [ImportCandidate]) {
        if let object = node as? [String: Any] {
            for key in object.keys.sorted() {
                walk(object[key]!, path: path + [key], into: &found)
            }
        } else if let array = node as? [Any] {
            for (index, item) in array.enumerated() {
                walk(item, path: path + ["\(index)"], into: &found)
            }
        } else if let value = node as? String, let name = path.last(where: { Int($0) == nil }) {
            if let candidate = candidate(name: name, value: value, location: path.joined(separator: ".")) {
                found.append(candidate)
            }
        }
    }

    /// `export KEY=value`, `KEY="value"`, `key = "value"`, `key: value`.
    private static let linePattern = #"^(?:export\s+)?["']?([A-Za-z_][A-Za-z0-9_.\-]*)["']?\s*[=:]\s*(.*)$"#

    private static func parseLines(_ text: String) -> [ImportCandidate] {
        let regex = try! NSRegularExpression(pattern: linePattern)
        var found: [ImportCandidate] = []
        for (index, rawLine) in text.components(separatedBy: .newlines).enumerated() {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || ["#", "//", ";", "["].contains(where: line.hasPrefix) { continue }
            let range = NSRange(line.startIndex..., in: line)
            guard let match = regex.firstMatch(in: line, range: range),
                  let nameRange = Range(match.range(at: 1), in: line),
                  let valueRange = Range(match.range(at: 2), in: line) else { continue }
            let key = String(line[nameRange])
            let name = key.split(separator: ".").last.map(String.init) ?? key
            let value = unquote(String(line[valueRange]))
            if let candidate = candidate(name: name, value: value, location: "第 \(index + 1) 行") {
                found.append(candidate)
            }
        }
        return found
    }

    /// The value without its quotes, trailing comma or trailing comment.
    static func unquote(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespaces)
        if let quote = value.first, quote == "\"" || quote == "'" {
            let rest = value.dropFirst()
            if let end = rest.firstIndex(of: quote) { return String(rest[..<end]) }
            return String(rest)
        }
        if let comment = value.range(of: " #") { value = String(value[..<comment.lowerBound]) }
        if value.hasSuffix(",") { value.removeLast() }
        return value.trimmingCharacters(in: .whitespaces)
    }

    static func candidate(name: String, value rawValue: String, location: String) -> ImportCandidate? {
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SecretDetector.isKeyShaped(value), !SecretDetector.isPlaceholder(value) else { return nil }
        let byValue = SecretProvider.detect(value: value)
        let byName = SecretDetector.isSecretName(name)
        guard byValue != nil || byName else { return nil }
        let provider = byValue ?? SecretProvider.detect(name: name)
        return ImportCandidate(
            sourceName: name,
            location: location,
            envName: envName(for: name, provider: provider),
            value: value,
            provider: provider?.id,
            confidence: byValue != nil && byName ? .high : .low
        )
    }

    /// The name itself when it is already an upper-case variable, else the provider's
    /// usual one, else the name's words joined: `apiKey` gives API_KEY.
    private static func envName(for name: String, provider: SecretProvider?) -> String {
        if SecretDetector.isEnvName(name), name == name.uppercased() { return name }
        if let provider { return provider.envName }
        let joined = SecretDetector.words(in: name).joined(separator: "_")
        return SecretDetector.isEnvName(joined) ? joined : "API_KEY"
    }
}
