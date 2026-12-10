import BellCore
import BellSupport
import Foundation
import KeyVaultStore

/// The bots: finding the one an id belongs to, adding and removing them, and moving the
/// single bot of 2.46 and before into the list.
extension FeishuChannel {
    enum BotProblem: LocalizedError, Equatable {
        case noAppID, noSecret, duplicate

        var errorDescription: String? {
            switch self {
            case .noAppID: "先填 App ID"
            case .noSecret: "先填 App Secret"
            case .duplicate: "这个 App ID 已经加过了"
            }
        }
    }

    func bot(_ appID: String) -> FeishuBot? {
        bots.first { $0.appID == appID }
    }

    /// The bot a person on the list talks to.
    func bot(for openID: String) -> FeishuBot? {
        people.first { $0.id == openID }.flatMap { bot($0.bot) }
    }

    /// The bot that can reach a destination: a person's own, or the one that heard the group.
    func sender(for destination: Destination) -> FeishuBot? {
        switch destination {
        case .person(let id): bot(for: id)
        case .group(let id): groups.first { $0.id == id }?.bot.flatMap { bot($0) }
        }
    }

    func people(of appID: String) -> [Person] {
        people.filter { $0.bot == appID }
    }

    /// Adds a bot and connects it. Nothing is kept when the secret cannot be stored.
    @discardableResult
    func addBot(appID: String, label: String, secret: String) throws -> FeishuBot {
        let appID = appID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !appID.isEmpty else { throw BotProblem.noAppID }
        guard bot(appID) == nil else { throw BotProblem.duplicate }
        guard !secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw BotProblem.noSecret }
        let bot = makeBot(FeishuBot.Config(appID: appID, label: label.trimmingCharacters(in: .whitespacesAndNewlines), enabled: true))
        try bot.saveSecret(secret)
        bots.append(bot)
        saveBots()
        log.info("bot \(appID) added")
        return bot
    }

    /// Disconnects a bot and forgets everything that only means something inside it: its
    /// secret, its members and their document grants, its requests and groups.
    func removeBot(_ appID: String) {
        guard let bot = bot(appID) else { return }
        bot.disconnect()
        bot.forgetSecret()
        bots.removeAll { $0.appID == appID }
        saveBots()
        for person in people(of: appID) { remove(person.id) }
        access.forget(bot: appID)
        groups.removeAll { $0.bot == appID }
        saveGroups()
        log.info("bot \(appID) removed with its members, requests and groups")
    }

    func makeBot(_ config: FeishuBot.Config) -> FeishuBot {
        let bot = FeishuBot(config)
        bot.onEvent = { [weak self] bot, payload in self?.receive(payload, from: bot) }
        bot.onConnected = { [weak self] bot in
            guard let self, groups.contains(where: { $0.bot == bot.appID && ($0.name ?? "").isEmpty }) else { return }
            Task { await self.fillGroupNames(for: bot) }
        }
        bot.onChange = { [weak self] in self?.saveBots() }
        return bot
    }

    func saveBots() {
        if let data = try? JSONEncoder().encode(bots.map(\.config)) { UserDefaults.standard.set(data, forKey: Key.bots) }
    }

    static func loadBots() -> [FeishuBot.Config] {
        UserDefaults.standard.data(forKey: Key.bots).flatMap { try? JSONDecoder().decode([FeishuBot.Config].self, from: $0) } ?? []
    }

    /// Up to 2.46 there was one bot: its App ID and switch in defaults, its secret in the
    /// `<bundle>.feishu` Keychain item, and nobody marked with a bot. Run once, before the
    /// people and groups are read: it becomes the first bot and everyone is its.
    static func moveToBots(defaults: UserDefaults = .standard) {
        guard defaults.data(forKey: Key.bots) == nil else { return }
        let appID = (defaults.string(forKey: Key.legacyAppID) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var configs: [FeishuBot.Config] = []
        if !appID.isEmpty {
            configs.append(FeishuBot.Config(appID: appID, label: "", enabled: defaults.bool(forKey: Key.legacyEnabled)))
            // The secret moves first: when the Keychain refuses, nothing is marked as moved,
            // so the next launch tries again instead of leaving the bot without its secret.
            let old = KeychainBackend(service: "\(Bundle.main.bundleIdentifier ?? "agent-bell").feishu", label: "")
            do {
                if let secret = try old.load() {
                    try FeishuBot.secretStore(for: appID).save(secret)
                    try? old.delete()
                }
            } catch {
                AppLog("feishu").error("moving the secret of app \(appID) failed, will try at next launch: \(describe(error))")
                return
            }
            if let data = defaults.data(forKey: Key.people),
               let people = try? JSONDecoder().decode([Person].self, from: data) {
                let tagged = people.map { person in
                    var person = person
                    if person.bot.isEmpty { person.bot = appID }
                    return person
                }
                if let data = try? JSONEncoder().encode(tagged) { defaults.set(data, forKey: Key.people) }
            }
            if let data = defaults.data(forKey: Key.chats),
               let chats = try? JSONDecoder().decode([KnownChat].self, from: data) {
                let tagged = chats.map { chat in
                    var chat = chat
                    if chat.bot == nil { chat.bot = appID }
                    return chat
                }
                if let data = try? JSONEncoder().encode(tagged) { defaults.set(data, forKey: Key.chats) }
            }
        }
        if let data = try? JSONEncoder().encode(configs) { defaults.set(data, forKey: Key.bots) }
        defaults.removeObject(forKey: Key.legacyAppID)
        defaults.removeObject(forKey: Key.legacyEnabled)
    }
}
