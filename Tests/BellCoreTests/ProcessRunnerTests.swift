import Foundation
import Testing
@testable import BellCore

struct ProcessRunnerTests {
    private let shell = URL(fileURLWithPath: "/bin/sh")

    @Test func returnsTheOutputAndExitCode() async throws {
        let output = try await ProcessRunner.run(shell, arguments: ["-c", "echo out; echo err >&2; exit 3"])
        #expect(String(decoding: output.standardOutput, as: UTF8.self) == "out\n")
        #expect(output.standardError == "err\n")
        #expect(output.exitCode == 3)
    }

    /// A git hook or login shell may leave a background process holding the pipes: the
    /// run ends when the child does, not when the pipes close.
    @Test func aBackgroundProcessHoldingThePipesDoesNotHoldTheCaller() async throws {
        let started = Date()
        let output = try await ProcessRunner.run(shell, arguments: ["-c", "echo done; sleep 20 &"], timeout: 10)
        #expect(Date().timeIntervalSince(started) < 5)
        #expect(output.exitCode == 0)
        #expect(String(decoding: output.standardOutput, as: UTF8.self) == "done\n")
    }
}
