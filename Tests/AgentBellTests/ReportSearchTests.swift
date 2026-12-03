import Testing
@testable import AgentBell

struct ReportSearchTests {
    private let rows = [
        "a": ["agent-bell", "feature/search → main", "Opus"],
        "b": ["robot", "fix/login → develop", "Sonnet"],
        "c": ["2026 年第 48 周周报", "Opus"],
    ]

    private func search(_ query: String) -> [String] {
        ReportSearch.filter(["a", "b", "c"], query: query) { rows[$0] ?? [] }
    }

    @Test func blankQueryKeepsEveryRowInOrder() {
        #expect(search("") == ["a", "b", "c"])
        #expect(search("   ") == ["a", "b", "c"])
    }

    @Test func matchesAnyShownTextIgnoringCase() {
        #expect(search("ROBOT") == ["b"])
        #expect(search("main") == ["a"])
        #expect(search("opus") == ["a", "c"])
        #expect(search("48 周") == ["c"])
    }

    @Test func everyWordMustMatchInAnyOrder() {
        #expect(search("opus agent") == ["a"])
        #expect(search("agent sonnet").isEmpty)
    }
}
