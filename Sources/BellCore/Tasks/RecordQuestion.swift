import Foundation

/// 在开发记录里问 Claude: a Claude session in the folder the tasks are kept in, with the
/// weekly reports and review reports added, asked what was typed in the panel's search,
/// such as "上次导出超时是怎么解决的".
public enum RecordQuestion {
    /// The first message: what the folders hold, how to answer, then the question.
    public static func prompt(question: String, taskRoot: URL, others: [URL]) -> String {
        var lines = [
            "当前目录是我的开发记录，每个子文件夹是一个开发任务：task.md 是标题、时间节点、下一步和说明，issues/ 里一条问题一个文件（「怎么解决的」一节是解决办法），reviews/ 是评审报告和处置，summary.md 是小结，memos.md 是开发中记下备查的 SQL、命令等备忘。",
        ]
        if !others.isEmpty {
            lines.append("另外可以读这些目录：" + others.map { "`\($0.path)`" }.joined(separator: "、") + "（周报和审查报告）。")
        }
        lines.append("下面问的是以前做过的事。回答时先用 Grep 和 Read 查记录，引用具体的任务文件夹和问题文件路径；记录里没有的直接说没有，不要猜。不要修改任何文件。")
        lines.append("我的问题：" + question)
        return lines.joined(separator: "\n")
    }

    /// claude's arguments: the prompt first, since `--add-dir` takes every argument after it.
    public static func arguments(question: String, taskRoot: URL, others: [URL]) -> [String] {
        [prompt(question: question, taskRoot: taskRoot, others: others)] + others.flatMap { ["--add-dir", $0.path] }
    }
}
