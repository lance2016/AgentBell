import BellCore
import BellSupport
import BellUI
import Foundation
import KeyVaultStore
import Observation

/// One Feishu bot: an app in one company's Feishu, with its own credentials, switch and long
/// connection. The channel holds any number of them; what comes in through one is answered
/// through the same one, since an open_id only means something inside its own app.
@MainActor
@Observable
final class FeishuBot: Identifiable {
    /// What Settings shows: 未配置、未连接、连接中、已连接、异常.
    enum Status: Equatable {
        case notConfigured
        case disconnected
        case connecting(attempt: Int, lastError: String?, retryAt: Date?)
        case connected(since: Date)
        case failed(String)
    }

    /// As kept in defaults, one per bot, in `FeishuChannel.Key.bots`.
    struct Config: Codable, Equatable {
        let appID: String
        /// The user's name for it, such as the company; empty means Feishu's bot name.
        var label: String
        /// Connects at launch when on.
        var enabled: Bool
    }

    nonisolated let appID: String
    nonisolated var id: String { appID }
    private(set) var config: Config
    private(set) var status: Status = .notConfigured
    private(set) var hasSecret = false
    /// The bot's own name and open_id, from Feishu once connected.
    private(set) var info: FeishuAPI.BotInfo?

    /// An event off the long connection; returns what its acknowledgement carries.
    @ObservationIgnored var onEvent: ((FeishuBot, Data) -> Data?)?
    /// Connected (again): a moment to fill in what needs this bot's client.
    @ObservationIgnored var onConnected: ((FeishuBot) -> Void)?
    /// The config changed and should be saved.
    @ObservationIgnored var onChange: (() -> Void)?
    /// Feishu refused a reaction for good, such as without the permission: no more tries
    /// until the next connection.
    @ObservationIgnored var reactionsRefused = false

    @ObservationIgnored private var connection: FeishuConnection?
    @ObservationIgnored private var liveClient: FeishuClient?
    @ObservationIgnored private let log = AppLog("feishu")
    @ObservationIgnored private let secretStore: KeychainBackend

    init(_ config: Config) {
        self.config = config
        appID = config.appID
        secretStore = Self.secretStore(for: config.appID)
    }

    /// Each bot's App Secret in its own login-Keychain item.
    static func secretStore(for appID: String) -> KeychainBackend {
        KeychainBackend(service: "\(Bundle.main.bundleIdentifier ?? "agent-bell").feishu.\(appID)",
                        label: "\(AppBrand.displayName) · 飞书 App Secret（\(appID)）")
    }

    /// The user's name for it, else Feishu's, else the App ID.
    var title: String {
        if !config.label.isEmpty { return config.label }
        if let name = info?.name, !name.isEmpty { return name }
        return appID
    }

    var isEnabled: Bool { config.enabled }
    var isConfigured: Bool { hasSecret }
    var isConnected: Bool {
        if case .connected = status { return true }
        return false
    }

    /// At launch: connects when switched on and configured.
    func start() {
        hasSecret = (try? secretStore.load()).flatMap { $0 } != nil
        if isEnabled && isConfigured { connect() } else { refreshIdleStatus() }
    }

    func setEnabled(_ on: Bool) {
        config.enabled = on
        onChange?()
        if on && isConfigured { connect() } else if !on { disconnect() }
    }

    func rename(_ label: String) {
        config.label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        onChange?()
    }

    /// Saves a new secret and reconnects when switched on; an empty one keeps the saved one.
    func saveSecret(_ secret: String) throws {
        let secret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !secret.isEmpty else { return }
        try secretStore.save(Data(secret.utf8))
        hasSecret = true
        log.info("secret saved for app \(appID)")
        disconnect()
        if isEnabled { connect() }
    }

    /// Gone with the bot.
    func forgetSecret() {
        do {
            try secretStore.delete()
        } catch {
            log.error("could not remove the secret of app \(appID): \(FeishuChannel.describe(error))")
        }
    }

    /// The connection's client, or one for the saved credentials: sending needs no long
    /// connection. Nil without a secret.
    var client: FeishuClient? {
        if let liveClient { return liveClient }
        guard let secret = try? secretStore.load().flatMap({ String(data: $0, encoding: .utf8) }) else { return nil }
        return FeishuClient(appID: appID, appSecret: secret)
    }

    func connect() {
        guard connection == nil else { return }
        guard let client else {
            refreshIdleStatus()
            return
        }
        let connection = FeishuConnection(client: client)
        connection.onState = { [weak self] state in self?.connectionChanged(state) }
        connection.onEvent = { [weak self] payload in
            guard let self else { return nil }
            return self.onEvent?(self, payload)
        }
        liveClient = client
        self.connection = connection
        connection.start()
    }

    func disconnect() {
        connection?.stop()
        connection = nil
        liveClient = nil
        refreshIdleStatus()
    }

    /// On quit: closes the socket so Feishu stops routing events here.
    func stop() {
        connection?.stop()
        connection = nil
    }

    private func connectionChanged(_ state: FeishuConnection.State) {
        switch state {
        case .stopped:
            refreshIdleStatus()
        case .connecting(let attempt):
            status = .connecting(attempt: attempt, lastError: nil, retryAt: nil)
        case .retrying(let at, let attempt, let reason):
            status = .connecting(attempt: attempt, lastError: reason, retryAt: at)
        case .failed(let reason):
            status = .failed(reason)
            connection = nil
            liveClient = nil
        case .connected(let since):
            status = .connected(since: since)
            reactionsRefused = false
            if info == nil { Task { await loadInfo() } }
            onConnected?(self)
        }
    }

    /// The bot's open_id tells a mention of it from a mention of someone else.
    private func loadInfo() async {
        guard let client = liveClient else { return }
        do {
            let info = try await client.botInfo()
            // Reconnected meanwhile: this answer is for an older client.
            guard liveClient === client else { return }
            self.info = info
        } catch {
            log.warning("bot info of app \(appID) unavailable: \(FeishuChannel.describe(error)); any mention in a group counts")
        }
    }

    private func refreshIdleStatus() {
        status = isConfigured ? .disconnected : .notConfigured
    }
}
