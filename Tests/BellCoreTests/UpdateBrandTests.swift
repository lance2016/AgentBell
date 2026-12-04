import Foundation
import Testing
@testable import BellCore

struct UpdateBrandTests {
    private func make(_ canonical: String, _ previous: [String]) -> UpdateBrand? {
        UpdateBrand(info: [UpdateBrand.basenameKey: canonical, UpdateBrand.previousNamesKey: previous])
    }

    @Test func renamesAcrossMultipleSkippedVersionsButPreservesCustomNames() throws {
        let brand = try #require(make("New Workbench.app", ["AgentBell.app", "CodeMarten.app", "Older Workbench.app"]))
        for name in brand.previous {
            let installed = URL(fileURLWithPath: "/Applications").appendingPathComponent(name)
            #expect(brand.destination(for: installed).path == "/Applications/New Workbench.app")
        }
        for name in ["Local Custom.app", "New Workbench.app"] {
            let installed = URL(fileURLWithPath: "/Applications").appendingPathComponent(name)
            #expect(brand.destination(for: installed) == installed)
        }
    }

    @Test func rejectsPathTraversalAndMalformedMetadata() {
        for name in ["../A.app", "/A.app", "Dir/A.app", "Dir\\A.app", "A:B.app", ".A.app", ".app",
                     "A", "A\u{0000}.app", String(repeating: "a", count: 252) + ".app"] {
            #expect(make(name, []) == nil)
            #expect(make("Current.app", [name]) == nil)
        }
        #expect(UpdateBrand(info: [:]) == nil)
        #expect(make("面包台.app", ["AgentBell.app"]) != nil)
    }
}
