import Foundation

public struct CommandTemplate: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case terminal
        case query
    }

    public struct Variable: Codable, Equatable, Sendable {
        public var label = ""
        public var defaultValue = ""
        public var pattern = ""
        public var hint = ""

        public init() {}

        public func accepts(_ value: String) -> Bool {
            guard !value.isEmpty, value.rangeOfCharacter(from: .controlCharacters) == nil,
                  value.rangeOfCharacter(from: .newlines) == nil else { return false }
            guard !pattern.isEmpty else { return true }
            guard let regex else { return false }
            return regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
        }

        private var regex: NSRegularExpression? {
            try? NSRegularExpression(pattern: "\\A(?:\(pattern))\\z")
        }

        fileprivate var isValid: Bool {
            (pattern.isEmpty || regex != nil) && (defaultValue.isEmpty || accepts(defaultValue))
        }
    }

    public var id = UUID()
    public var name = ""
    public var kind = Kind.terminal
    public var source = ""
    public var project: String?
    public var variables: [String: Variable] = [:]

    public init() {}

    private var placeholders: [Regex<(Substring, Substring)>.Match] {
        source.matches(of: /\{\{([a-zA-Z_][a-zA-Z0-9_]*)\}\}/)
    }

    public var variableNames: [String] {
        var seen: Set<String> = []
        return placeholders.map { String($0.1) }.filter { seen.insert($0).inserted }
    }

    public var validated: Self? {
        var template = self
        template.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        template.source = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let names = Set(variableNames)
        template.variables = variables.filter { names.contains($0.key) }
        guard !template.name.isEmpty, !template.source.isEmpty,
              template.variables.values.allSatisfy(\.isValid) else { return nil }
        return template
    }

    public func fill(_ values: [String: String]) -> String? {
        var result = ""
        var cursor = source.startIndex
        for match in placeholders {
            let key = String(match.1)
            let variable = variables[key, default: Variable()]
            let value = (values[key] ?? variable.defaultValue).trimmingCharacters(in: .whitespacesAndNewlines)
            guard variable.accepts(value) else { return nil }
            result += source[cursor..<match.range.lowerBound]
            result += kind == .terminal ? Self.shellArgument(value) : value
            cursor = match.range.upperBound
        }
        result += source[cursor...]
        return result
    }

    private static func shellArgument(_ value: String) -> String {
        if value.wholeMatch(of: /[a-zA-Z0-9_@%+=:,\.\/-]+/) != nil { return value }
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
