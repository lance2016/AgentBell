import Foundation

/// The models Claude Code can run on when LUMO starts it in the background (reviews,
/// weekly reports, summaries), as Claude Code's `/model` offers them.
public enum ClaudeModel: String, CaseIterable, Sendable, Codable {
    /// Claude Code's own default: no `--model`, as "Default (recommended)" in `/model`.
    case recommended = ""
    case fable
    case opus

    public var title: String {
        switch self {
        case .recommended: "默认（推荐）"
        case .fable: "Fable"
        case .opus: "Opus"
        }
    }

    var arguments: [String] { self == .recommended ? [] : ["--model", rawValue] }
}
