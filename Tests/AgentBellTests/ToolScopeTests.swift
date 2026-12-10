import BellCore
import BellUI
import Foundation
import Testing
@testable import AgentBell
@testable import QuickLinksFeature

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

    @Test func exportWritesOnlyThePickedKindsOfOneScope() throws {
        var general = QuickLink()
        general.name = "General"
        general.destinations = [.init(address: "https://general.example.test")]
        var scoped = general
        scoped.name = "Scoped"
        scoped.project = "/Users/someone/project-a"
        var command = CommandTemplate()
        command.name = "Echo"
        command.source = "echo hello"
        command.project = "/Users/someone/project-a"
        let toolbox = try ToolboxConfig.decode(Data(#"{"workerLogs": {"environments": [{"name": "a", "console": "https://x.example.test/?p={path}"}]}}"#.utf8))

        let all = ToolSettingsArchive.selection(links: [general, scoped], commands: [command], toolbox: toolbox,
                                                project: nil, includeLinks: true, includeCommands: true, includeToolbox: true)
        #expect(all.links?.count == 1, "only the general link")
        #expect(all.commands == nil, "the only command belongs to a project")
        #expect(all.toolbox != nil)

        let project = ToolSettingsArchive.selection(links: [general, scoped], commands: [command], toolbox: toolbox,
                                                    project: "/Users/someone/project-a", includeLinks: false,
                                                    includeCommands: true, includeToolbox: true)
        #expect(project.links == nil, "unpicked")
        #expect(project.commands?.count == 1)
        #expect(project.toolbox == nil, "session log settings are general only")
        let text = String(decoding: try ArchiveJSON.data(for: project), as: UTF8.self)
        #expect(!text.contains("/Users/someone"), "no local path leaves the computer")

        let nothing = ToolSettingsArchive.selection(links: [], commands: [], toolbox: nil, project: nil,
                                                    includeLinks: true, includeCommands: true, includeToolbox: true)
        #expect(nothing.isEmpty)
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
