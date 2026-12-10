import BellCore
import BellSupport
import Testing

struct InheritedEnvironmentTests {
    @Test func picksTheVariablesAnAgentShellLeavesBehind() {
        let environment = [
            "NO_COLOR": "1", "TERM": "dumb", "COLORTERM": "", "PAGER": "cat", "GIT_PAGER": "cat", "GH_PAGER": "cat",
            "CODEX_CI": "1", "CODEX_THREAD_ID": "6b10d9d0", "CLAUDECODE": "1",
            "HOME": "/Users/me", "PATH": "/usr/bin", "SHELL": "/bin/zsh", "LANG": "zh_CN.UTF-8",
        ]
        #expect(Set(InheritedEnvironment.strayKeys(in: environment)) == [
            "NO_COLOR", "TERM", "COLORTERM", "PAGER", "GIT_PAGER", "GH_PAGER", "CODEX_CI", "CODEX_THREAD_ID", "CLAUDECODE",
        ])
    }

    @Test func aFinderLaunchHasNothingToRemove() {
        let environment = ["HOME": "/Users/me", "PATH": "/usr/bin", "SHELL": "/bin/zsh", "__CFBundleIdentifier": "com.agentbell.AgentBell"]
        #expect(InheritedEnvironment.strayKeys(in: environment).isEmpty)
    }
}
