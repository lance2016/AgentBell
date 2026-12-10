import BellUI
import Foundation
import Testing
@testable import AgentBell

struct FeatureRegistryTests {
    /// The ids are what Settings › 工具 stored for pages and cards turned off, before the
    /// pages were features: a changed id would bring a card back that someone turned off.
    @Test func featureIdsMatchWhatSettingsStored() {
        // Pages kept on this machine follow the built-in ones, when this build has them.
        #expect(Features.pages.prefix(5).map(\.id) == ["links", "commands", "toolbox", "secrets", "network"])
        #expect(Features.page("toolbox")?.cards.map(\.id) == ["workerLog", "idConverter", "timestamp", "jwt"])
        #expect(Features.page("network")?.cards.map(\.id)
            == ["localNetwork", "connectivity", "dnsCompare", "devSites", "proxy", "speedTest", "ports"])
        let cardIDs = Features.pages.flatMap(\.cards).map(\.id)
        #expect(Set(cardIDs).count == cardIDs.count)
    }

    @MainActor
    @Test func featuresKeepTheirPlacesAndShortcuts() {
        let ids = PanelController.shortcutPages.prefix(6).map(\.id)
        #expect(ids == ["messages", "links", "commands", "toolbox", "secrets", "network"])
        #expect(ToolPage.feature("network").title == "网络")
        #expect(ToolPage.feature("toolbox").isTool)
        // ⌘F goes to the page's own search, and its projects join the project picker.
        #expect(Features.pages.filter(\.searchable).map(\.id) == ["links", "commands"])
        #expect(Features.pages.filter { $0.storedProjects != nil }.map(\.id) == ["links", "commands"])
    }

    @MainActor
    @Test func turningOffAPageOrCardIsStoredById() throws {
        let suite = "FeatureRegistryTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["jwt"], forKey: "tools.hiddenCards")
        defaults.set(["network"], forKey: "tools.hiddenPages")

        let visibility = ToolVisibility(defaults: defaults)
        #expect(!visibility.isShown(card: "jwt"))
        #expect(!visibility.isShown(.feature("network")))
        #expect(visibility.isShown(.feature("toolbox")))

        visibility.set(card: "ports", shown: false)
        visibility.set(.feature("network"), shown: true)
        #expect(defaults.stringArray(forKey: "tools.hiddenCards") == ["jwt", "ports"])
        #expect(defaults.stringArray(forKey: "tools.hiddenPages") == [])
    }
}
