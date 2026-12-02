import Foundation

/// Something kept for reference while working on a task, such as a SQL statement or a
/// command: a title and the text, with no status. Not an issue, so it is never counted
/// as open, handed to a session or listed in the weekly report.
public struct TaskMemo: Sendable, Equatable, Hashable {
    public var title: String
    public var body: String

    public init(title: String, body: String) {
        self.title = title
        self.body = body
    }

    /// The first line is the title, the rest the body, as when an issue is recorded.
    public init(text: String) {
        let lines = text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines)
        title = (lines.first ?? "").trimmingCharacters(in: .whitespaces)
        body = lines.dropFirst().joined(separator: "\n").trimmingCharacters(in: .newlines)
    }

    // MARK: - memos.md

    /// Beside `task.md`, one `## ` section per memo.
    public static let fileName = "memos.md"

    ///     ## 更新使用的 sql
    ///
    ///     UPDATE skill_packs SET …
    static func render(_ memos: [TaskMemo]) -> String {
        memos.map { memo in
            let title = memo.title.replacingOccurrences(of: "\n", with: " ")
            let heading = title.isEmpty ? "##" : "## \(title)"
            return memo.body.isEmpty ? heading : heading + "\n\n" + memo.body
        }
        .joined(separator: "\n\n") + "\n"
    }

    /// Lenient, since the file may have been edited by hand: a `## ` line outside a code
    /// fence starts a memo. Text before the first one becomes a memo with no title, so
    /// nothing written in the file is dropped.
    static func parse(_ text: String) -> [TaskMemo] {
        var memos: [TaskMemo] = []
        var title: String?
        var lines: [String] = []
        var inFence = false

        func finish() {
            let body = lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if title != nil || !body.trimmingCharacters(in: .whitespaces).isEmpty {
                memos.append(TaskMemo(title: title ?? "", body: body))
            }
            lines = []
        }

        for line in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { inFence.toggle() }
            if !inFence && (trimmed == "##" || line.hasPrefix("## ")) {
                finish()
                title = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            } else {
                lines.append(line)
            }
        }
        finish()
        return memos
    }
}
