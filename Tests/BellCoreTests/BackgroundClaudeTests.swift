import Foundation
import Testing
@testable import BellCore
@testable import BellSupport

struct BackgroundClaudeTests {
    private func failure(exitCode: Int32, json: String = "", stderr: String = "") -> String? {
        let output = ProcessOutput(exitCode: exitCode, standardOutput: Data(json.utf8), standardError: stderr)
        do {
            _ = try BackgroundClaude.answer(from: output)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    @Test func returnsTheAnswerAndSession() throws {
        let json = #"{"type":"result","subtype":"success","is_error":false,"result":" 报告 \n","session_id":"s1"}"#
        let answer = try BackgroundClaude.answer(from: ProcessOutput(exitCode: 0, standardOutput: Data(json.utf8), standardError: ""))
        #expect(answer.text == "报告")
        #expect(answer.sessionID == "s1")
    }

    @Test func saysWhatClaudeReportedAsTheError() {
        let json = #"{"type":"result","subtype":"success","is_error":true,"result":"Prompt is too long","session_id":"s1"}"#
        let message = failure(exitCode: 1, json: json)
        #expect(message?.contains("Prompt is too long") == true)
    }

    @Test func namesAnErrorWithoutText() {
        let json = #"{"type":"result","subtype":"error_max_turns","is_error":true,"session_id":"s1"}"#
        #expect(failure(exitCode: 1, json: json)?.contains("轮数") == true)
        let other = #"{"type":"result","subtype":"error_during_execution","is_error":true}"#
        #expect(failure(exitCode: 1, json: other)?.contains("error_during_execution") == true)
    }

    @Test func saysWhenTheAnswerIsEmpty() {
        let json = #"{"type":"result","subtype":"success","is_error":false,"result":"  ","session_id":"s1"}"#
        #expect(failure(exitCode: 0, json: json)?.contains("没有写出") == true)
    }

    @Test func showsTheLastLineOfStandardErrorWithoutJSON() {
        let message = failure(exitCode: 1, stderr: "warming up\nError: Invalid API key · Please run /login\n\n")
        #expect(message?.contains("Invalid API key · Please run /login") == true)
        #expect(message?.contains("warming up") == false)
        #expect(failure(exitCode: 137)?.contains("137") == true)
    }

    @Test func blamesTheCLIVersionForOutputItCannotRead() {
        #expect(failure(exitCode: 0, json: "not json")?.contains("CLI 版本") == true)
    }
}
