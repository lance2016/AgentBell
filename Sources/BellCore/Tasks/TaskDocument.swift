import Foundation

/// A task's `task.md`: the parts people write (title, next step, note) as plain Markdown,
/// so the file reads well in any editor and can be changed there.
///
///     # 照片分享
///
///     ## 下一步
///
///     后端接口已通，前端还差失败提示
///
///     ## 说明
///
///     背景、链接……
public enum TaskDocument {
    static let nextStepHeading = "## 下一步"
    static let noteHeading = "## 说明"

    public struct Parts: Sendable, Equatable {
        /// Nil when the file has no `# ` heading.
        public let title: String?
        public let nextStep: String
        public let note: String
    }

    public static func render(_ task: DevTask) -> String {
        let title = task.title.replacingOccurrences(of: "\n", with: " ")
        var blocks = ["# \(title)", nextStepHeading]
        if !task.nextStep.isEmpty { blocks.append(task.nextStep) }
        blocks.append(noteHeading)
        if !task.note.isEmpty { blocks.append(task.note) }
        return blocks.joined(separator: "\n\n") + "\n"
    }

    /// Lenient, since the file may have been edited by hand: the first `# ` line is the
    /// title, the `## 下一步` section is the next step, and everything else is the note.
    /// Nothing written in the file is dropped.
    public static func parse(_ text: String) -> Parts {
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")

        var title: String?
        if let index = lines.firstIndex(where: { $0.hasPrefix("# ") }) {
            title = String(lines[index].dropFirst(2)).trimmingCharacters(in: .whitespaces)
            removeLine(at: index, from: &lines)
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
        return Parts(title: title, nextStep: nextStep, note: joined(lines[...]))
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
