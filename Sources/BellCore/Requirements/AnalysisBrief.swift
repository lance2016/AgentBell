import Foundation

/// What a session started from a requirement is handed: the requirement, where its words
/// are kept, and what to write into `plan.md`. A feature gets a technical plan, a bug gets
/// looked into; neither changes code. Written as a file in the requirement's folder, so
/// the line typed into the terminal stays short.
public enum AnalysisBrief {
    static let briefsFolder = "briefs"

    public static func render(_ requirement: Requirement, folder: URL, directory: String, branch: String?,
                              feedback: String? = nil) -> String {
        let bug = requirement.kind == .bug
        let plan = folder.appendingPathComponent(RequirementArchive.planName).path
        var lines = ["# \(bug ? "排查" : "技术方案")：\(requirement.title)", ""]
        lines.append("这份说明是自动生成的。需求的记录在 `\(folder.path)`：`requirement.md` 是需求正文，`sources/` 里是提出人的原话。")
        lines.append("")
        lines.append("- 需求编号：\(requirement.code)")
        lines.append("- 工作目录：`\(directory)`" + (branch.map { "，分支 `\($0)`" } ?? ""))
        if let reporter = requirement.reporter, !reporter.name.isEmpty { lines.append("- 提出人：\(reporter.name)") }
        lines += ["", "## 需求", "", requirement.body.labeledText.isEmpty ? "（只有标题）" : requirement.body.labeledText, ""]
        if let feedback, !feedback.isEmpty {
            lines += ["## 上一版的意见", "", feedback, ""]
        }
        lines += ["## 怎么做", ""]
        if bug {
            lines += [
                "1. 先读需求和原话，再在工作目录里定位原因。能复现就先复现。有拿不准、需要我确认的，先问我。",
                "2. 这一步只查原因，不要修改代码，也不要提交。",
                "3. 把结论写到 `\(plan)`，按下面的结构。写完告诉我，我在 LUMO 里看。之后我让你改，就直接改这个文件。",
                "4. 不要修改 `requirement.md` 和 `requirement.json`。",
                "",
            ] + outline(requirement)
        } else {
            lines += [
                "1. 先读需求和原话，再在工作目录里看相关代码。需求有不清楚、需要我确认的，先问我。",
                "2. 这一步只出方案，不要修改代码，也不要提交。",
                "3. 把技术方案写到 `\(plan)`，按下面的结构。写完告诉我，我在 LUMO 里看。之后我让你改，就直接改这个文件。",
                "4. 不要修改 `requirement.md` 和 `requirement.json`。",
                "",
            ] + outline(requirement)
        }
        lines.append("")
        return lines.joined(separator: "\n")
    }

    /// What `plan.md` looks like, in a fenced block: a feature's technical plan or a bug's
    /// findings, with `## 拆分` holding one task a line.
    static func outline(_ requirement: Requirement) -> [String] {
        let sections = requirement.kind == .bug ? [
            "# 排查：\(requirement.title)",
            "## 结论",
            "一两句话：原因是什么，要不要改代码",
            "## 现象和复现",
            "## 原因",
            "相关代码的位置和逻辑",
            "## 修复建议",
            "改哪里、怎么改；不用改代码就写为什么",
            "## 拆分",
            "要改代码时，每个修复任务一行：- 任务标题：范围",
            "## 影响范围",
        ] : [
            "# 技术方案：\(requirement.title)",
            "## 结论",
            "一两句话：怎么做，改动大不大",
            "## 现状",
            "相关代码在哪，现在怎么工作",
            "## 改动",
            "按模块列出改哪些文件、怎么改",
            "## 风险和待确认",
            "## 拆分",
            "每个开发任务一行：- 任务标题：范围。一个任务就写一行",
            "## 验证",
            "怎么测",
        ]
        return ["```"] + sections + ["```"]
    }

    /// The one line typed into the terminal.
    public static func prompt(briefPath: String) -> String {
        "请先读 \(briefPath)，按里面的说明做。"
    }

    /// claude's arguments: the prompt first, since `--add-dir` takes every argument after
    /// it. The requirement's folder is added so reading it and writing the plan asks nothing.
    public static func arguments(prompt: String, sessionID: String, folder: URL) -> [String] {
        [prompt, "--session-id", sessionID, "--add-dir", folder.path]
    }
}

extension RequirementArchive {
    /// Saves a brief in the requirement's `briefs/` folder, named by when it was made.
    public func writeBrief(_ text: String, in folder: URL, at date: Date) throws -> URL {
        let directory = folder.appendingPathComponent(AnalysisBrief.briefsFolder, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let url = directory.appendingPathComponent("\(formatter.string(from: date)).md")
        try Data(text.utf8).write(to: url, options: .atomic)
        return url
    }
}
