import Foundation

/// What a new session is handed to deal with issues: the task, each issue in full, and
/// how to report back. Written as a file in the task's folder, so the prompt typed into
/// the terminal stays one short line however long the issues are.
public enum IssueBrief {
    static let briefsFolderName = "briefs"
    /// The heading the session's last reply puts each issue's outcome under.
    static func outcomeHeading(_ number: Int) -> String { "### 问题 \(TaskArchive.paddedNumber(number))" }

    public static func render(task: DevTask, issues: [TaskIssue], taskFolder: URL,
                              directory: String, branch: String?) -> String {
        let issuesFolder = TaskArchive.issuesFolder(in: taskFolder)
        var lines = ["# 处理问题：\(task.title)", ""]
        lines.append("这份说明由 AgentBell 生成。任务的记录在 `\(taskFolder.path)`，可以直接读。")
        lines.append("")
        lines.append("## 任务")
        lines.append("")
        lines.append("- 工作目录：`\(directory)`" + (branch.map { "，分支 `\($0)`" } ?? ""))
        if !task.nextStep.isEmpty { lines.append("- 下一步：\(task.nextStep)") }
        if !task.note.isEmpty {
            lines += ["", "说明：", "", task.note]
        }
        lines += ["", "## 要处理的问题", ""]
        for issue in issues {
            lines.append("### 问题 \(TaskArchive.paddedNumber(issue.number))：\(issue.title)")
            lines.append("")
            lines.append("- 来源：\(issue.source.rawValue)")
            for link in issue.links { lines.append("- 链接：\(link)") }
            for name in issue.attachments {
                lines.append("- 附件：`\(issuesFolder.appendingPathComponent(name).path)`")
            }
            if !issue.detail.isEmpty { lines += ["", issue.detail] }
            if !issue.resolution.isEmpty { lines += ["", "之前的处理：", "", issue.resolution] }
            lines.append("")
        }
        lines += [
            "## 怎么做",
            "",
            "1. 逐条处理上面的问题。附件是截图或日志时，直接读那个文件。有拿不准、需要我确认的，先问我。",
            "2. 改完后跑相关的测试。",
            "3. 不要修改任务文件夹里的文件，处理结果由 AgentBell 回填。",
            "4. 全部处理完后，最后一条回复按下面的格式写处理结果，每条问题一节：改了哪里、为什么这么改；没改的写原因。",
            "",
            "```",
        ]
        for issue in issues {
            lines += [outcomeHeading(issue.number), "……", ""]
        }
        lines.removeLast()
        lines += ["```", ""]
        return lines.joined(separator: "\n")
    }

    /// The one line typed into the terminal.
    public static func prompt(briefPath: String) -> String {
        "请先读 \(briefPath)，按里面的说明处理。"
    }

    /// claude's arguments: the prompt first, since `--add-dir` takes every argument after
    /// it. The task folder is added so reading the brief and the attachments asks nothing.
    public static func arguments(prompt: String, sessionID: String, taskFolder: URL) -> [String] {
        [prompt, "--session-id", sessionID, "--add-dir", taskFolder.path]
    }

    /// The part of the session's reply about one issue: its `### 问题 03` section, or the
    /// whole reply when it has none.
    public static func outcome(for number: Int, in reply: String) -> String {
        let lines = reply.components(separatedBy: "\n")
        let headings = [outcomeHeading(number), "### 问题 \(number)"]
        guard let start = lines.firstIndex(where: { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return headings.contains { trimmed == $0 || trimmed.hasPrefix($0 + "：") || trimmed.hasPrefix($0 + " ") }
        }) else {
            return reply.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let end = lines[(start + 1)...].firstIndex { $0.hasPrefix("### ") || $0.hasPrefix("## ") } ?? lines.endIndex
        return lines[(start + 1)..<end].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension TaskArchive {
    /// Saves a brief in the task's `briefs/` folder, named by when it was made.
    public func writeBrief(_ text: String, numbers: [Int], in folder: URL, at date: Date) throws -> URL {
        let directory = folder.appendingPathComponent(IssueBrief.briefsFolderName, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let which = numbers.map(Self.paddedNumber).joined(separator: "、")
        for name in Self.candidates("\(formatter.string(from: date)) 处理问题 \(which)", ext: ".md") {
            let url = directory.appendingPathComponent(name)
            do {
                try Data(text.utf8).write(to: url, options: .withoutOverwriting)
                return url
            } catch CocoaError.fileWriteFileExists {
                continue
            }
        }
        throw TaskArchiveError.noFreeName("处理问题")
    }
}

/// What to point out before a session starts working in a directory.
public enum StartCheck {
    /// Empty when the directory is on the task's branch with nothing uncommitted.
    public static func warnings(expectedBranch: String?, currentBranch: String?, changedFiles: Int) -> [String] {
        var warnings: [String] = []
        if let expectedBranch, expectedBranch != currentBranch {
            warnings.append("当前分支是 \(currentBranch ?? "（不在分支上）")，任务记录的是 \(expectedBranch)。")
        }
        if changedFiles > 0 {
            warnings.append("工作区有 \(changedFiles) 个未提交的改动。")
        }
        return warnings
    }
}
