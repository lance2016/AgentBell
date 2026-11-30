import Foundation

/// A task's `task.md`: the parts people write (title, next step, note) as plain Markdown,
/// so the file reads well in any editor and can be changed there.
///
///     # 照片分享
///
///     ## 时间节点
///
///     - 提测：2026-12-05
///
///     ## 下一步
///
///     后端接口已通，前端还差失败提示
///
///     ## 说明
///
///     背景、链接……
public enum TaskDocument {
    static let milestonesHeading = "## 时间节点"
    static let nextStepHeading = "## 下一步"
    static let noteHeading = "## 说明"

    public struct Parts: Sendable, Equatable {
        /// Nil when the file has no `# ` heading.
        public let title: String?
        public let nextStep: String
        public let note: String
        public var milestones: [TaskMilestone] = []
    }

    public static func render(_ task: DevTask) -> String {
        let title = task.title.replacingOccurrences(of: "\n", with: " ")
        var blocks = ["# \(title)"]
        if !task.milestones.isEmpty {
            blocks.append(milestonesHeading)
            blocks.append(task.milestones.map(\.line).joined(separator: "\n"))
        }
        blocks.append(nextStepHeading)
        if !task.nextStep.isEmpty { blocks.append(task.nextStep) }
        blocks.append(noteHeading)
        if !task.note.isEmpty { blocks.append(task.note) }
        return blocks.joined(separator: "\n\n") + "\n"
    }

    /// Lenient, since the file may have been edited by hand: the first `# ` line is the
    /// title, the `## 下一步` section is the next step, the dated items of `## 时间节点` are
    /// milestones, and everything else is the note. Nothing written in the file is dropped:
    /// a line in 时间节点 that is not a date ends up in the note.
    public static func parse(_ text: String) -> Parts {
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")

        var title: String?
        if let index = lines.firstIndex(where: { $0.hasPrefix("# ") }) {
            title = String(lines[index].dropFirst(2)).trimmingCharacters(in: .whitespaces)
            removeLine(at: index, from: &lines)
        }

        var milestones: [TaskMilestone] = []
        var unread: [String] = []
        if let start = lines.firstIndex(where: { isHeading($0, milestonesHeading) }) {
            let end = lines[(start + 1)...].firstIndex { $0.hasPrefix("## ") || $0.hasPrefix("# ") } ?? lines.endIndex
            for line in lines[(start + 1)..<end] where !line.trimmingCharacters(in: .whitespaces).isEmpty {
                if let milestone = TaskMilestone.parse(line) { milestones.append(milestone) } else { unread.append(line) }
            }
            lines.removeSubrange(start..<end)
        }

        var nextStep = ""
        if let start = lines.firstIndex(where: { isHeading($0, nextStepHeading) }) {
            let end = lines[(start + 1)...].firstIndex { $0.hasPrefix("## ") } ?? lines.endIndex
            nextStep = joined(lines[(start + 1)..<end])
            lines.removeSubrange(start..<end)
        }

        if let index = lines.firstIndex(where: { isHeading($0, noteHeading) }) {
            removeLine(at: index, from: &lines)
        }
        let note = joined(lines[...])
        let kept = unread.joined(separator: "\n")
        return Parts(title: title, nextStep: nextStep,
                     note: kept.isEmpty ? note : note.isEmpty ? kept : note + "\n\n" + kept,
                     milestones: milestones)
    }

    /// With the blank line after it, so no gap is left behind.
    private static func removeLine(at index: Int, from lines: inout [String]) {
        let end = index + 1 < lines.count && lines[index + 1].trimmingCharacters(in: .whitespaces).isEmpty
            ? index + 2 : index + 1
        lines.removeSubrange(index..<end)
    }

    private static func isHeading(_ line: String, _ heading: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces) == heading
    }

    private static func joined(_ lines: ArraySlice<String>) -> String {
        lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
