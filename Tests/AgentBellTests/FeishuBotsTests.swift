import BellCore
import Foundation
import Testing
@testable import AgentBell

@MainActor
struct FeishuBotsTests {
    private func defaults() -> UserDefaults {
        let name = "FeishuBotsTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func theOneBotOfBeforeBecomesTheFirstAndEveryoneIsIts() throws {
        let defaults = defaults()
        defaults.set("cli_old", forKey: FeishuChannel.Key.legacyAppID)
        defaults.set(true, forKey: FeishuChannel.Key.legacyEnabled)
        let people = [FeishuChannel.Person(id: "ou_a", name: "甲", capabilities: [.chat], isAdmin: true)]
        defaults.set(try JSONEncoder().encode(people), forKey: FeishuChannel.Key.people)
        let groups = [FeishuChannel.KnownChat(id: "oc_g", kind: .group, lastSeen: Date(timeIntervalSince1970: 0))]
        defaults.set(try JSONEncoder().encode(groups), forKey: FeishuChannel.Key.chats)

        FeishuChannel.moveToBots(defaults: defaults)

        let bots = try JSONDecoder().decode([FeishuBot.Config].self, from: #require(defaults.data(forKey: FeishuChannel.Key.bots)))
        #expect(bots == [FeishuBot.Config(appID: "cli_old", label: "", enabled: true)])
        let moved = try JSONDecoder().decode([FeishuChannel.Person].self, from: #require(defaults.data(forKey: FeishuChannel.Key.people)))
        #expect(moved.map(\.bot) == ["cli_old"])
        #expect(moved.first?.isAdmin == true)
        let chats = try JSONDecoder().decode([FeishuChannel.KnownChat].self, from: #require(defaults.data(forKey: FeishuChannel.Key.chats)))
        #expect(chats.map(\.bot) == ["cli_old"])
        #expect(defaults.string(forKey: FeishuChannel.Key.legacyAppID) == nil)
        #expect(defaults.object(forKey: FeishuChannel.Key.legacyEnabled) == nil)
    }

    @Test func movingRunsOnce() throws {
        let defaults = defaults()
        let configs = [FeishuBot.Config(appID: "cli_new", label: "新公司", enabled: true)]
        defaults.set(try JSONEncoder().encode(configs), forKey: FeishuChannel.Key.bots)
        defaults.set("cli_old", forKey: FeishuChannel.Key.legacyAppID)
        FeishuChannel.moveToBots(defaults: defaults)
        let bots = try JSONDecoder().decode([FeishuBot.Config].self, from: #require(defaults.data(forKey: FeishuChannel.Key.bots)))
        #expect(bots == configs)
    }

    @Test func nothingConfiguredMovesToNoBots() throws {
        let defaults = defaults()
        FeishuChannel.moveToBots(defaults: defaults)
        let bots = try JSONDecoder().decode([FeishuBot.Config].self, from: #require(defaults.data(forKey: FeishuChannel.Key.bots)))
        #expect(bots.isEmpty)
    }

    @Test func aBotIsNamedByTheUserThenByFeishu() {
        #expect(FeishuBot(.init(appID: "cli_x", label: "新公司", enabled: true)).title == "新公司")
        #expect(FeishuBot(.init(appID: "cli_x", label: "", enabled: true)).title == "cli_x")
    }

    @Test func peopleWithoutABotDecodeEmpty() throws {
        let json = #"[{"id":"ou_a","name":"甲","capabilities":["chat"],"isAdmin":false}]"#
        let people = try JSONDecoder().decode([FeishuChannel.Person].self, from: Data(json.utf8))
        #expect(people.first?.bot == "")
    }
}
