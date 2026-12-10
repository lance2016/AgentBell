import Foundation
import Testing
@testable import BellCore
@testable import BellSupport

struct SessionBranchTests {
    private func output(_ exitCode: Int32, json: String = "", stderr: String = "") -> ProcessOutput {
        ProcessOutput(exitCode: exitCode, standardOutput: Data(json.utf8), standardError: stderr)
    }

    private func failure(_ output: ProcessOutput) -> String? {
        do {
            _ = try SessionBranch.branchID(from: output)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    @Test func cutsAfterTheReplyWithoutAskingTheModel() {
        let arguments = SessionBranch.arguments(sessionID: "s1", replyUUID: "r2", name: "修登录 · 分支")
        #expect(arguments.starts(with: ["-p", "--output-format", "json"]))
        #expect(arguments.contains(BackgroundClaude.isolationArguments[0]))
        #expect(Array(arguments.suffix(6)) == ["--resume", "s1", "--fork-session", "--resume-session-at", "r2", "/rename 修登录 · 分支"])
    }

    @Test func namesTheBranchAfterTheSessionOnOneLine() {
        #expect(SessionBranch.name(for: "修登录") == "修登录 · 分支")
        #expect(SessionBranch.name(for: "  第一行\n第二行 ") == "第一行 · 分支")
        #expect(SessionBranch.name(for: String(repeating: "长", count: 100)).count == SessionBranch.maxTitleChars + " · 分支".count)
    }

    @Test func readsTheNewSession() throws {
        let json = #"{"type":"result","subtype":"success","is_error":false,"result":"Session renamed to: x","session_id":"n1","num_turns":0}"#
        #expect(try SessionBranch.branchID(from: output(0, json: json)) == "n1")
    }

    @Test func saysWhyNoBranchWasMade() {
        #expect(failure(output(1, stderr: "No message found with message.uuid of: r2\n"))?.contains("找不到这一轮") == true)
        #expect(failure(output(1, stderr: "\nNo conversation found with session ID: s1\n"))?.contains("No conversation found") == true)
        let error = #"{"type":"result","subtype":"error_during_execution","is_error":true,"result":"boom","session_id":"n1"}"#
        #expect(failure(output(1, json: error))?.contains("boom") == true)
        #expect(failure(output(2))?.contains("退出码 2") == true)
    }

    /// A stand-in for `claude` that prints `json` and writes `transcript` as the new session's file.
    private func fakeClaude(in root: URL, cwd: URL, projects: URL, json: String, transcript: String) throws -> URL {
        let folder = projects.appendingPathComponent(Transcript.slug(cwd.path))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let transcriptFile = root.appendingPathComponent("transcript.jsonl")
        try transcript.write(to: transcriptFile, atomically: true, encoding: .utf8)
        let script = root.appendingPathComponent("claude")
        try """
        #!/bin/sh
        cp '\(transcriptFile.path)' '\(folder.path)/n1.jsonl'
        printf '%s' '\(json)'
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script
    }

    private func create(transcript: String) async throws -> String {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cwd = root.appendingPathComponent("repo")
        let projects = root.appendingPathComponent("projects")
        try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
        let json = #"{"is_error":false,"session_id":"n1"}"#
        let claude = try fakeClaude(in: root, cwd: cwd, projects: projects, json: json, transcript: transcript)
        return try await SessionBranch.create(claude: claude, sessionID: "s1", replyUUID: "r1", name: "x · 分支",
                                              in: cwd.path, projects: projects)
    }

    @Test func acceptsABranchThatEndsAtTheRound() async throws {
        let transcript = """
        {"type":"user","uuid":"u1","message":{"content":"第一轮"}}
        {"type":"assistant","uuid":"r1","message":{"content":[{"type":"text","text":"好"}]}}
        {"type":"user","message":{"content":"<command-name>/rename</command-name>"}}
        """
        #expect(try await create(transcript: transcript) == "n1")
    }

    @Test func refusesABranchThatRunsPastTheRound() async {
        let transcript = """
        {"type":"user","uuid":"u1","message":{"content":"第一轮"}}
        {"type":"assistant","uuid":"r1","message":{"content":[{"type":"text","text":"好"}]}}
        {"type":"user","uuid":"u2","message":{"content":"第二轮"}}
        {"type":"assistant","uuid":"r2","message":{"content":[{"type":"text","text":"也好"}]}}
        """
        await #expect(throws: UserFacingError.self) { try await create(transcript: transcript) }
    }
}
