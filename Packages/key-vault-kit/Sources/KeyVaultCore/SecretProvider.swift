import Foundation

/// A service whose keys can be told apart by their shape.
public struct SecretProvider: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    /// The variable its tools read.
    public let envName: String
    /// Matched against the whole value; nil when the key has no telling shape.
    let pattern: String?
    /// Words in a variable name that point to this provider, upper-cased.
    let nameHints: [String]

    /// Most specific first: an Anthropic key also starts with `sk-`.
    public static let all: [SecretProvider] = [
        SecretProvider(id: "anthropic", name: "Anthropic", envName: "ANTHROPIC_API_KEY",
                       pattern: #"sk-ant-[A-Za-z0-9_\-]{20,}"#, nameHints: ["ANTHROPIC", "CLAUDE"]),
        SecretProvider(id: "openrouter", name: "OpenRouter", envName: "OPENROUTER_API_KEY",
                       pattern: #"sk-or-[A-Za-z0-9_\-]{20,}"#, nameHints: ["OPENROUTER"]),
        SecretProvider(id: "openai", name: "OpenAI", envName: "OPENAI_API_KEY",
                       pattern: #"sk-(proj-|svcacct-|admin-)?[A-Za-z0-9_\-]{20,}"#, nameHints: ["OPENAI", "CODEX"]),
        SecretProvider(id: "github", name: "GitHub", envName: "GITHUB_TOKEN",
                       pattern: #"(gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{40,})"#, nameHints: ["GITHUB", "GH"]),
        SecretProvider(id: "gitlab", name: "GitLab", envName: "GITLAB_TOKEN",
                       pattern: #"glpat-[A-Za-z0-9_\-]{20,}"#, nameHints: ["GITLAB", "GLAB"]),
        SecretProvider(id: "aws", name: "AWS", envName: "AWS_ACCESS_KEY_ID",
                       pattern: #"(AKIA|ASIA)[0-9A-Z]{16}"#, nameHints: ["AWS"]),
        SecretProvider(id: "google", name: "Google", envName: "GOOGLE_API_KEY",
                       pattern: #"AIza[0-9A-Za-z_\-]{35}"#, nameHints: ["GOOGLE", "GEMINI"]),
        SecretProvider(id: "huggingface", name: "Hugging Face", envName: "HF_TOKEN",
                       pattern: #"hf_[A-Za-z0-9]{30,}"#, nameHints: ["HF", "HUGGINGFACE"]),
        SecretProvider(id: "slack", name: "Slack", envName: "SLACK_TOKEN",
                       pattern: #"xox[abposr]-[A-Za-z0-9\-]{10,}"#, nameHints: ["SLACK"]),
        SecretProvider(id: "deepseek", name: "DeepSeek", envName: "DEEPSEEK_API_KEY",
                       pattern: nil, nameHints: ["DEEPSEEK"]),
    ]

    public static func find(_ id: String?) -> SecretProvider? {
        all.first { $0.id == id }
    }

    /// The provider whose key format the value has.
    public static func detect(value: String) -> SecretProvider? {
        all.first { $0.matches(value) }
    }

    /// The provider a variable name mentions, e.g. DEEPSEEK_API_KEY.
    public static func detect(name: String) -> SecretProvider? {
        let words = Set(SecretDetector.words(in: name))
        return all.first { !words.isDisjoint(with: $0.nameHints) }
    }

    func matches(_ value: String) -> Bool {
        guard let pattern else { return false }
        return value.range(of: "^\(pattern)$", options: .regularExpression) != nil
    }
}
