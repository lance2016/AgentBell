import Testing
@testable import QuickLinksFeature

struct QuickLinkProblemTests {
    private func link(_ destinations: [(String, String)]) -> QuickLink {
        var link = QuickLink()
        link.name = "Logs"
        link.destinations = destinations.map { QuickLink.Destination(environment: $0.0, address: $0.1) }
        return link
    }

    @Test func blankAddressIsLeftUnsaid() {
        let blank = link([("", "")])
        #expect(blank.problem(with: blank.destinations[0]) == nil)
        #expect(blank.validated == nil)
    }

    @Test func addressWithoutSchemeOrHostIsNamed() {
        let wrong = link([("", "example.test")])
        #expect(wrong.problem(with: wrong.destinations[0]) != nil)
        #expect(wrong.validated == nil)
        let right = link([("", "https://example.test")])
        #expect(right.problem(with: right.destinations[0]) == nil)
        #expect(right.validated != nil)
    }

    @Test func severalAddressesNeedDistinctEnvironmentNames() {
        let unnamed = link([("测试", "https://test.example.test"), ("", "https://prod.example.test")])
        #expect(unnamed.problem(with: unnamed.destinations[0]) == nil)
        #expect(unnamed.problem(with: unnamed.destinations[1]) != nil)
        #expect(unnamed.validated == nil)

        let repeated = link([("Test", "https://a.example.test"), ("test ", "https://b.example.test")])
        #expect(repeated.destinations.allSatisfy { repeated.problem(with: $0) != nil })
        #expect(repeated.validated == nil)

        let fine = link([("测试", "https://test.example.test"), ("正式", "https://prod.example.test")])
        #expect(fine.destinations.allSatisfy { fine.problem(with: $0) == nil })
        #expect(fine.validated != nil)
    }
}
