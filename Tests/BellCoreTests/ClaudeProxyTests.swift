import Foundation
import Testing
@testable import BellCore
@testable import BellSupport

struct ClaudeProxyTests {
    private let shell = ["https_proxy": "http://127.0.0.1:7890", "all_proxy": "socks5://127.0.0.1:7891"]

    @Test func aTypedAddressWinsOverTheShell() {
        let resolved = ClaudeProxy.resolve(typed: " 127.0.0.1:1080 ", shell: shell, app: [:])
        #expect(resolved.source == .settings)
        #expect(resolved.address == "http://127.0.0.1:1080")
        #expect(resolved.variables["HTTPS_PROXY"] == "http://127.0.0.1:1080")
    }

    @Test func fallsBackToTheShellThenTheApp() {
        let fromShell = ClaudeProxy.resolve(typed: "", shell: shell, app: ["http_proxy": "http://a:1"])
        #expect(fromShell.source == .loginShell)
        #expect(fromShell.variables == shell)
        let fromApp = ClaudeProxy.resolve(typed: "", shell: [:], app: ["http_proxy": "http://a:1", "HOME": "/x"])
        #expect(fromApp.source == .app)
        #expect(fromApp.variables == ["http_proxy": "http://a:1"])
        let none = ClaudeProxy.resolve(typed: "", shell: ["no_proxy": "localhost"], app: [:])
        #expect(none.source == nil)
        #expect(none.address == nil)
    }

    @Test func passesOverAnAddressThatIsNotAProxy() {
        #expect(ClaudeProxy.normalized("127.0.0.1") == nil)
        #expect(ClaudeProxy.normalized("socks5://127.0.0.1:7891") == "socks5://127.0.0.1:7891")
        #expect(ClaudeProxy.resolve(typed: "not a proxy", shell: shell, app: [:]).source == .loginShell)
    }

    @Test func savesOnlyAProxyOrNothing() {
        #expect(ClaudeProxy.storable("  127.0.0.1:7890 ") == "127.0.0.1:7890")
        #expect(ClaudeProxy.storable(" \n") == "")
        #expect(ClaudeProxy.storable("127.0.0.1") == nil)
        #expect(ClaudeProxy.storable("not a proxy") == nil)
    }

    @Test func replacesTheAppsOwnProxyVariables() {
        let proxy = ClaudeProxy.resolve(typed: "127.0.0.1:1080", shell: [:], app: [:])
        let environment = ClaudeProxy.environment(for: URL(fileURLWithPath: "/usr/local/bin/claude"), proxy: proxy)
        #expect(environment["https_proxy"] == "http://127.0.0.1:1080")
        #expect(environment["all_proxy"] == nil)
        #expect(environment["PATH"]?.hasPrefix("/usr/local/bin:") == true)
    }

    @Test func readsTheVariablesBetweenTheMarkers() {
        let printed = "motd\n__AGENTBELL_PATH__https_proxy=http://h:1\nno_proxy=a=b\n__AGENTBELL_PATH__tail"
        #expect(LoginShell.variables(in: printed) == ["https_proxy": "http://h:1", "no_proxy": "a=b"])
        #expect(LoginShell.variables(in: "no markers").isEmpty)
    }

    @Test func explainsARegionBlockInChinese() {
        let json = #"{"type":"result","is_error":true,"result":"API Error: Request blocked before it reached Anthropic's API (HTTP 403) · the network"}"#
        let output = ProcessOutput(exitCode: 1, standardOutput: Data(json.utf8), standardError: "")
        var message = ""
        do { _ = try BackgroundClaude.answer(from: output) } catch { message = error.localizedDescription }
        #expect(message.contains("设置 › 工作流"))
        #expect(!message.contains("AgentBell"))
        #expect(!message.contains("HTTP 403"))
        #expect(BackgroundClaude.failure(reporting: "Invalid API key").message.contains("Invalid API key"))
    }
}
