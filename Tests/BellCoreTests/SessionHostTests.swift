import Foundation
import Testing
@testable import BellCore

@Suite struct SessionHostTests {
    @Test func namesTerminalsVSCodeAndTheRest() {
        #expect(SessionHost(bundleID: "com.mitchellh.ghostty") == .terminal)
        #expect(SessionHost(bundleID: "com.googlecode.iterm2") == .terminal)
        #expect(SessionHost(bundleID: "com.apple.Terminal") == .terminal)
        #expect(SessionHost(bundleID: "com.microsoft.VSCode") == .vscode)
        #expect(SessionHost(bundleID: "com.todesktop.230313mzl4w4u92") == .other)
        #expect(SessionHost(bundleID: nil) == .other)
    }

    @Test func oneWindowOpensTheExtensionsTab() {
        let windows = [IDEWindow(pid: 1, workspaceFolders: ["/w/robot"])]
        #expect(IDEJump.plan(hasTTY: false, cwd: "/w/robot", windows: windows) == .openSession)
        // Only one extension host, so even a folder outside it cannot land elsewhere.
        #expect(IDEJump.plan(hasTTY: false, cwd: "/elsewhere", windows: windows) == .openSession)
    }

    @Test func oneWindowWithTheIntegratedTerminalOnlyComesForward() {
        let windows = [IDEWindow(pid: 1, workspaceFolders: ["/w/robot"])]
        #expect(IDEJump.plan(hasTTY: true, cwd: "/w/robot", windows: windows) == .activate)
    }

    @Test func severalWindowsBringTheOneHoldingTheFolderForward() {
        let windows = [IDEWindow(pid: 1, workspaceFolders: ["/w/robot"]),
                       IDEWindow(pid: 1, workspaceFolders: ["/w/bell"])]
        #expect(IDEJump.plan(hasTTY: false, cwd: "/w/robot/src", windows: windows) == .openFolder("/w/robot"))
        #expect(IDEJump.plan(hasTTY: true, cwd: "/w/bell", windows: windows) == .openFolder("/w/bell"))
    }

    @Test func anythingShortOfOneWindowIsUnsure() {
        let same = [IDEWindow(pid: 1, workspaceFolders: ["/w/robot"]),
                    IDEWindow(pid: 1, workspaceFolders: ["/w/robot"])]
        #expect(IDEJump.plan(hasTTY: false, cwd: "/w/robot", windows: same) == .unsure)
        let nested = [IDEWindow(pid: 1, workspaceFolders: ["/w"]),
                      IDEWindow(pid: 1, workspaceFolders: ["/w/robot"])]
        #expect(IDEJump.plan(hasTTY: false, cwd: "/w/robot", windows: nested) == .unsure)
        let multiRoot = [IDEWindow(pid: 1, workspaceFolders: ["/w/robot", "/w/bell"]),
                         IDEWindow(pid: 1, workspaceFolders: ["/w/other"])]
        #expect(IDEJump.plan(hasTTY: false, cwd: "/w/robot", windows: multiRoot) == .unsure)
        #expect(IDEJump.plan(hasTTY: false, cwd: "/w/robot", windows: []) == .unsure)
        // A sibling whose name only starts the same is not inside.
        let sibling = [IDEWindow(pid: 1, workspaceFolders: ["/w/robot"]),
                       IDEWindow(pid: 1, workspaceFolders: ["/w/bell"])]
        #expect(IDEJump.plan(hasTTY: false, cwd: "/w/robot-2", windows: sibling) == .unsure)
    }

    @Test func readsOnlyTheLocksOfTheGivenApp() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try #"{"pid":7,"workspaceFolders":["/w/robot"],"ideName":"Visual Studio Code","authToken":"x"}"#
            .write(to: directory.appendingPathComponent("1.lock"), atomically: true, encoding: .utf8)
        try #"{"pid":8,"workspaceFolders":["/w/bell"]}"#
            .write(to: directory.appendingPathComponent("2.lock"), atomically: true, encoding: .utf8)
        try "not json".write(to: directory.appendingPathComponent("3.lock"), atomically: true, encoding: .utf8)
        #expect(IDEWindow.load(pid: 7, from: directory) == [IDEWindow(pid: 7, workspaceFolders: ["/w/robot"])])
    }

    @Test func buildsTheExtensionsLink() {
        #expect(IDEJump.sessionURL("ac7e8a10-488f-4e38-9dde-03b5a8c7dd2b")?.absoluteString
                == "vscode://anthropic.claude-code/open?session=ac7e8a10-488f-4e38-9dde-03b5a8c7dd2b")
    }
}
