import BellCore
import Foundation
import Testing
@testable import AgentBell

struct ToolScopeTests {
    @Test func catalogBadgeFollowsTheActualDestination() throws {
        let entry = QuickLinkCatalog.Entry(name: "Example", description: nil, symbol: "link", urls: [
            "prod": "https://prod.example.test", "general": "https://shared.example.test"
        ])
        let production = try #require(entry.destination(in: .prod))
        let fallback = try #require(entry.destination(in: .test))
        #expect(production.environment == .prod)
        #expect(production.url.host == "prod.example.test")
        #expect(fallback.environment == nil)
        #expect(fallback.url.host == "shared.example.test")
        let broken = QuickLinkCatalog.Entry(name: "Broken", description: nil, symbol: "link", urls: [
            "prod": "invalid", "general": "https://shared.example.test"
        ])
        #expect(broken.destination(in: .prod) == nil)
        #expect(ToolEnvironment.isProduction(" PROD "))
        #expect(ToolEnvironment.isProduction("生产环境"))
        #expect(!ToolEnvironment.isProduction("预发布"))
    }

    @Test func portableLinksImportIntoTheExplicitlySelectedScope() throws {
        var link = QuickLink()
        link.name = "Example"
        link.destinations = [.init(address: "https://example.test")]
        var projectLink = link
        projectLink.project = "/different-computer/worktree"
        projectLink.name = "Project example"
        let archive = TemplateArchive(items: [link, projectLink])
        let project = "/my-project"
        let imported = try archive.merge(with: [link], project: project)
        #expect(imported.result.added == 2)
        #expect(imported.items.map(\.project) == [nil, project, project])
        #expect(imported.items.map(\.id).count == Set(imported.items.map(\.id)).count)
        let general = try archive.merge(with: [], project: nil)
        #expect(general.items.allSatisfy { $0.project == nil })
        #expect(general.result.projectItemsMovedToGeneral == 1)
    }

    @Test func commandImportUsesTheSamePreviewedScope() throws {
        var template = CommandTemplate()
        template.name = "Echo"
        template.source = "echo hello"
        let archive = TemplateArchive(items: [template])
        let imported = try archive.merge(with: [], project: "/my-project")
        #expect(imported.items.first?.project == "/my-project")
    }
}
