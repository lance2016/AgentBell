import BellSupport
import Foundation

/// A new session holding a saved one's conversation up to the end of a round; the saved
/// one is only read. Claude Code makes the copy itself: `--fork-session` gives it a new
/// id, and `--resume-session-at` cuts it after the round's reply. That flag is not in
/// `--help` and is honoured with `-p` only, so the copy is made without a terminal, by a
/// `/rename` that runs locally and sends nothing to the model. The branch is then
/// resumed in a terminal like any other session.
public enum SessionBranch {
    static let timeout: TimeInterval = 60
    static let maxTitleChars = 40

    static func arguments(sessionID: String, replyUUID: String, name: String) -> [String] {
        ["-p", "--output-format", "json"] + BackgroundClaude.isolationArguments
            + ["--resume", sessionID, "--fork-session", "--resume-session-at", replyUUID, "/rename \(name)"]
    }

    /// The session's title marked as a branch, on one line, to tell the two apart.
    public static func name(for title: String) -> String {
        let line = title.split(whereSeparator: \.isNewline).first
            .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        return String(line.prefix(maxTitleChars)) + " · 分支"
    }

    /// Makes the branch in `directory`, where the session ran, and returns its id once its
    /// transcript is seen to end at that reply: should Claude Code start ignoring the flag,
    /// a whole copy is not passed off as the branch.
    public static func create(
        claude: URL, sessionID: String, replyUUID: String, name: String, in directory: String,
        projects: URL = Transcript.projectsDirectory
    ) async throws -> String {
        let output: ProcessOutput
        let proxy = await ClaudeProxy.resolve()
        do {
            output = try await ProcessRunner.run(
                claude, arguments: arguments(sessionID: sessionID, replyUUID: replyUUID, name: name),
                environment: ClaudeProxy.environment(for: claude, proxy: proxy), timeout: timeout,
                currentDirectory: URL(fileURLWithPath: directory)
            )
        } catch ProcessRunnerError.timedOut {
            throw UserFacingError("Claude Code 一分钟内没有建好分支。")
        }
        let id = try branchID(from: output)
        guard let url = Transcript.locate(sessionID: id, cwd: directory, in: projects),
              Transcript.conversation(url).last?.replyUUID == replyUUID
        else { throw UserFacingError("Claude Code 建出的会话没有停在这一轮，可能是 CLI 版本变了。") }
        return id
    }

    /// The new session's id, or a failure that says what Claude Code reported. A missing
    /// session or message prints no JSON, only a line on stderr.
    static func branchID(from output: ProcessOutput) throws -> String {
        if let response = try? JSONDecoder().decode(Result.self, from: output.standardOutput) {
            if !response.is_error, let id = response.session_id { return id }
            throw BackgroundClaude.failure(reporting: response.result ?? "原因不明")
        }
        let reason = output.standardError.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }.last { !$0.isEmpty }
        if let reason, reason.hasPrefix("No message found") {
            throw UserFacingError("对话记录里找不到这一轮了。")
        }
        if let reason { throw BackgroundClaude.failure(reporting: reason) }
        throw UserFacingError("Claude Code 没有建出分支（退出码 \(output.exitCode)）。")
    }

    private struct Result: Decodable {
        let result: String?
        let is_error: Bool
        let session_id: String?
    }
}
