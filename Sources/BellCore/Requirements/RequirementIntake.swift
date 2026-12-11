import BellSupport
import Foundation

/// 整理成需求: a few words, often with Feishu links, handed to Claude in the background.
/// LUMO reads the documents itself with `lark-cli`, as the user, then Claude, with no tools,
/// writes one requirement from the words and the documents, in `RequirementDraft`'s JSON.
public enum RequirementIntake {
    /// A Feishu document read for the requirement.
    public struct Document: Equatable, Sendable {
        public let url: String
        /// The first `# ` heading, when the document starts with one.
        public let title: String?
        public let text: String

        public init(url: String, title: String?, text: String) {
            self.url = url
            self.title = title
            self.text = text
        }
    }

    static let timeout: TimeInterval = 300
    static let fetchTimeout: TimeInterval = 60

    /// Runs live here while Claude writes, one folder each.
    public static var workRoot: URL {
        BellPaths.supportDirectory.appendingPathComponent("Intakes", isDirectory: true)
    }

    // MARK: Feishu documents

    static func fetchArguments(_ url: String) -> [String] {
        ["docs", "+fetch", "--doc", url, "--doc-format", "markdown", "--as", "user"]
    }

    /// Where `lark-cli` is on the login shell's PATH, nil when it is not installed.
    public static func locateLarkCLI() async -> URL? {
        let path = await LoginShell.environment()["PATH"] ?? ""
        return path.split(separator: ":")
            .map { URL(fileURLWithPath: String($0)).appendingPathComponent("lark-cli") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// Reads one document as the user. Throws `UserFacingError` saying which and why.
    public static func read(_ url: String, larkCLI: URL) async throws -> Document {
        let output: ProcessOutput
        do {
            output = try await ProcessRunner.run(larkCLI, arguments: fetchArguments(url),
                                                 environment: await LoginShell.environment(), timeout: fetchTimeout)
        } catch ProcessRunnerError.timedOut {
            throw UserFacingError("读飞书文档 \(url) 超过 \(Int(fetchTimeout)) 秒，没有读完")
        }
        return try document(url: url, fromFetch: output.standardOutput, standardError: output.standardError)
    }

    /// The document in `lark-cli docs +fetch`'s JSON, or why there is none.
    /// A refusal comes on stderr instead, as JSON of the same shape.
    static func document(url: String, fromFetch output: Data, standardError: String) throws -> Document {
        let object = (try? JSONSerialization.jsonObject(with: output)) as? [String: Any]
            ?? (try? JSONSerialization.jsonObject(with: Data(standardError.utf8))) as? [String: Any]
        guard let object, object["ok"] as? Bool == true else {
            let error = object?["error"] as? [String: Any]
            let reason = error?["message"] as? String
                ?? standardError.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.last { !$0.isEmpty }
                ?? "lark-cli 没有说原因"
            throw UserFacingError("读不了飞书文档 \(url)：\(reason)")
        }
        let content = ((object["data"] as? [String: Any])?["document"] as? [String: Any])?["content"] as? String ?? ""
        let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw UserFacingError("飞书文档 \(url) 是空的") }
        let firstLine = text.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
        let title = firstLine.hasPrefix("# ") ? String(firstLine.dropFirst(2)).trimmingCharacters(in: .whitespaces) : nil
        return Document(url: url, title: title?.isEmpty == true ? nil : title, text: text)
    }

    /// The title a requirement has until Claude writes it up: the first line without its links.
    public static func provisionalTitle(_ words: String) -> String {
        let firstLine = words.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
        let bare = firstLine.replacingOccurrences(of: #"\s*https?://\S+"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return bare.isEmpty ? "未命名需求" : String(bare.prefix(RequirementDraft.titleLimit))
    }

    // MARK: Claude

    /// What Claude reads on stdin: the rules, the words, then each document, cut at the
    /// limit the small-talk model has too.
    static func input(words: String, documents: [Document]) -> String {
        var parts = [RequirementDraft.systemPrompt(many: false),
                     "## 我说的\n\n" + words.trimmingCharacters(in: .whitespacesAndNewlines)]
        for document in documents {
            parts.append("## 飞书文档：\(document.title ?? "无标题")（\(document.url)）\n\n"
                         + String(document.text.prefix(FeishuDocument.textLimit)))
        }
        return parts.joined(separator: "\n\n")
    }

    /// One requirement from the words and the documents. Claude gets no tools: all it needs
    /// is in its input.
    public static func tidy(words: String, documents: [Document], claude: URL, root: URL = workRoot) async throws -> RequirementDraft {
        let folder = try BackgroundClaude.makeWorkspace(in: root)
        defer { BackgroundClaude.discardWorkspace(folder, root: root) }
        let answer = try await BackgroundClaude.run(
            purpose: "requirement intake", claude: claude, input: Data(input(words: words, documents: documents).utf8),
            inputFile: folder.appendingPathComponent("intake-input.txt"), in: folder, tools: [],
            model: .recommended, timeout: timeout,
            timeoutMessage: "Claude Code 整理需求超过 \(Int(timeout / 60)) 分钟，没有写完。"
        )
        guard let draft = RequirementDraft.parse(modelAnswer: answer.text)?.first else {
            throw UserFacingError("Claude 的回答里没有整理好的需求。可以重试一次")
        }
        return draft
    }
}
