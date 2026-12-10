import BellCore
import Foundation
import Testing
@testable import AgentBell
@testable import QuickLinksFeature

struct QuickLinkCatalogArchiveTests {
    private let fixture = Data("""
    {"title":"Example Team","portal":"https://portal.example.test","groups":[
      {"title":"Applications","entries":[
        {"name":"Dashboard","description":"Service portal","symbol":"chart.bar","urls":{
          "dev":"https://dev.example.test","test":"https://test.example.test",
          "pre":"https://pre.example.test","prod":"https://prod.example.test"
        }}]},
      {"title":"Shared","entries":[
        {"name":"Docs","symbol":"book","urls":{"general":"https://docs.example.test"}}
      ]}
    ]}
    """.utf8)

    @Test func teamArchivePreservesGroupsAndEveryEnvironment() throws {
        let original = try JSONDecoder().decode(QuickLinkCatalog.self, from: fixture)
        let exported = try ArchiveJSON.data(for: QuickLinkCatalogArchive(catalog: original))
        let archive = try #require(try QuickLinkCatalogArchive.readIfCatalog(exported))
        #expect(archive.catalog == original)
        #expect(archive.catalog.groups.map(\.title) == ["Applications", "Shared"])
        #expect(archive.catalog.entryCount == 2)

        let environments = QuickLinkCatalog.Environment.allCases
        let entry = archive.catalog.groups[0].entries[0]
        #expect(environments.compactMap { entry.url(in: $0)?.host } ==
                ["dev.example.test", "test.example.test", "pre.example.test", "prod.example.test"])
        let shared = archive.catalog.groups[1].entries[0]
        #expect(shared.destination(in: .prod)?.environment == nil)
        #expect(shared.url(in: .prod)?.host == "docs.example.test")
        #expect(throws: TemplateArchiveError.self) { try ToolSettingsArchive.read(exported) }
    }

    @Test @MainActor func importedCatalogPersistsWithoutOverwritingBuiltInCopy() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let builtInFile = directory.appending(path: "Quick Link Catalog.json")
        try fixture.write(to: builtInFile)
        let store = QuickLinkCatalogStore(bundle: Bundle(for: FixtureMarker.self), directory: directory)
        let builtIn = try #require(store.catalog)
        let incoming = QuickLinkCatalog(title: "Another Team", portal: builtIn.portal, groups: builtIn.groups)
        try store.install(.init(catalog: incoming))
        #expect(store.catalog == incoming)
        #expect(try Data(contentsOf: builtInFile) == fixture)
        let reopened = QuickLinkCatalogStore(bundle: Bundle(for: FixtureMarker.self), directory: directory)
        #expect(reopened.catalog == incoming)
    }

    @Test func legacyConfigurationIsNotMistakenForTeamData() throws {
        let withoutHeader = try QuickLinkCatalogArchive.readIfCatalog(fixture)
        #expect(withoutHeader == nil)
        let versioned = Data("""
            {"kind":"agentbell.quick-link-catalog","version":99}
            """.utf8)
        #expect(throws: TemplateArchiveError.self) { try QuickLinkCatalogArchive.readIfCatalog(versioned) }
    }
}

private final class FixtureMarker {}
