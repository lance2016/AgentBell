import Foundation

/// What a Claude session is handed to write a requirement up: from a few words typed in
/// LUMO, from the conversation it already had, or, joined to a requirement already written,
/// only its plan. It reads the Feishu documents named with `lark-cli` and keeps their text
/// in the requirement's `sources/`, writes `requirement.md`, then talks the plan over and
/// writes `plan.md` once agreed. It never changes code or `requirement.json`.
public enum IntakeBrief {
    public enum Origin: Sendable, Equatable {
        /// Typed in LUMO: a new session starts from these words.
        case words(String)
        /// A session turned into this requirement: written up from what was said in it.
        case conversation
        /// A session joined to a requirement already written: only the plan comes from it.
        case joined
    }

    /// A Feishu document to read, and the file in `sources/` its text is kept in.
    public struct Document: Sendable, Equatable {
        public let url: String
        public let file: String

        public init(url: String, file: String) {
            self.url = url
            self.file = file
        }
    }

    public static func render(_ requirement: Requirement, folder: URL, origin: Origin, documents: [Document]) -> String {
        let bug = requirement.kind == .bug
        let path = { (name: String) in "`" + folder.appendingPathComponent(name).path + "`" }
        let plan = path(RequirementArchive.planName)
        let planWord = bug ? "排查结果" : "技术方案"
        let writes = origin != .joined
        var lines = [writes ? "# 整理需求：\(requirement.title)" : "# \(bug ? "排查" : "技术方案")：\(requirement.title)", ""]
        lines.append("这份说明是自动生成的。需求 \(requirement.code) 记在 `\(folder.path)`。")
        lines.append("")
        if case .words(let words) = origin {
            lines += ["## 我说的", "", words.trimmingCharacters(in: .whitespacesAndNewlines), ""]
        }
        if !documents.isEmpty {
            lines += [
                "## 飞书文档", "",
                "用飞书 CLI 读下面的文档：`lark-cli docs +fetch --doc <链接> --doc-format markdown`。"
                    + "每篇的正文原样存到箭头后的文件里，第一行写 `# 文档标题`。对话里读过的也再读一次，存下原文。"
                    + "读不了的（没有权限、不是文档）跳过，告诉我是哪篇。",
                "",
            ]
            lines += documents.map { "- \($0.url) → " + path(RequirementArchive.sourcesFolder + "/" + $0.file) }
            lines.append("")
        }
        lines += ["## 怎么做", ""]
        switch origin {
        case .words:
            lines.append("1. 读我说的话\(documents.isEmpty ? "" : "和上面的文档")，需要的话看工作目录里的代码。有不清楚的先问我。")
        case .conversation:
            lines.append("1. 根据我们前面的对话整理这条需求。有不清楚的先问我。")
        case .joined:
            lines.append("1. 这次对话并到需求 \(requirement.code) 上。先读 \(path(RequirementArchive.documentName)) 了解需求。")
        }
        if writes {
            lines += [
                "2. 把需求整理好，改写 \(path(RequirementArchive.documentName))。只用下面这几个标题，没有内容的部分不写：",
                "",
                "```",
                "# 一句话标题",
            ] + RequirementBody.Field.allCases.map { "## \($0.rawValue)" } + ["```", ""]
            lines.append("3. 整理完告诉我要点，再和我讨论\(planWord)。前面已经讨论清楚的，直接进下一步。这一步不要修改代码，也不要提交。")
        } else {
            lines.append("2. 根据我们前面的讨论写\(planWord)。\(plan) 已经有内容的，在它的基础上改。还没讨论清楚的先问我。不要修改代码，也不要提交。")
            lines.append("3. 不要修改 `requirement.md` 和 `requirement.json`。")
        }
        lines.append("4. 我说可以了，再把\(planWord)写到 \(plan)，按下面的结构。写完告诉我，我在 LUMO 里看。之后我让你改，就直接改这个文件。")
        if writes { lines.append("5. 不要修改 `requirement.json`。") }
        lines.append("")
        lines += AnalysisBrief.outline(requirement)
        lines.append("")
        return lines.joined(separator: "\n")
    }
}
