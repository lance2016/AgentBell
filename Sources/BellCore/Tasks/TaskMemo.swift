import Foundation

/// Something kept for reference while working on a task, such as a SQL statement or a
/// command: a title and the text, with no status. Not an issue, so it is never counted
/// as open, handed to a session or listed in the weekly report.
public struct TaskMemo: Sendable, Equatable, Hashable {
    public var title: String
    public var body: String
    /// The repository it is about, when the task spans several; nil for the whole task.
    public var repository: String?

    public init(title: String, body: String, repository: String? = nil) {
        self.title = title
        self.body = body
        self.repository = repository
    }

    /// The first line is the title, the rest the body, as when an issue is recorded.
    public init(text: String, repository: String? = nil) {
        let lines = text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines)
        title = (lines.first ?? "").trimmingCharacters(in: .whitespaces)
        body = lines.dropFirst().joined(separator: "\n").trimmingCharacters(in: .newlines)
        self.repository = repository
    }

    // MARK: - memos.md

    /// Beside `task.md`, one `## ` section per memo.
    public static let fileName = "memos.md"

    ///     ## 更新使用的 sql
    ///
    ///     UPDATE skill_packs SET …
    ///
    /// Memos about one of `repositories` go under its `# 仓库名` heading. One about a
    /// repository the task no longer has goes with the whole task's: a heading for it
    /// would not be read back as one.
    static func render(_ memos: [TaskMemo], repositories order: [String] = []) -> String {
        let grouped = { (memo: TaskMemo) in memo.repository.map(order.contains) ?? false }
        let sections = order.map { name in
            RepositorySections.Section(repository: name, text: renderMemos(memos.filter { $0.repository == name }))
        }
        return RepositorySections.join(common: renderMemos(memos.filter { !grouped($0) }),
                                       sections: sections) + "\n"
    }

    private static func renderMemos(_ memos: [TaskMemo]) -> String {
        memos.map { memo in
            let title = memo.title.replacingOccurrences(of: "\n", with: " ")
            let heading = title.isEmpty ? "##" : "## \(title)"
            return memo.body.isEmpty ? heading : heading + "\n\n" + memo.body
        }
        .joined(separator: "\n\n")
    }

    /// Lenient, since the file may have been edited by hand: a `## ` line outside a code
    /// fence starts a memo. Text before the first one becomes a memo with no title, so
    /// nothing written in the file is dropped. Memos under a `# 仓库名` heading, for one of
    /// `repositories`, are that repository's.
    static func parse(_ text: String, repositories: Set<String> = []) -> [TaskMemo] {
        let (common, sections) = RepositorySections.split(text, repositories: repositories)
        return parseMemos(common, repository: nil)
            + sections.flatMap { parseMemos($0.text, repository: $0.repository) }
    }

    private static func parseMemos(_ text: String, repository: String?) -> [TaskMemo] {
        var memos: [TaskMemo] = []
        var title: String?
        var lines: [String] = []
        var inFence = false

        func finish() {
            let body = lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if title != nil || !body.trimmingCharacters(in: .whitespaces).isEmpty {
                memos.append(TaskMemo(title: title ?? "", body: body, repository: repository))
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
