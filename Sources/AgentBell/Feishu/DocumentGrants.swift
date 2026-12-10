import BellCore
import BellSupport
import BellUI
import Foundation
import KeyVaultStore
import Observation

/// The people who let the bot read documents as them, and their tokens, kept together in
/// one Keychain item. A token is only ever used for its own person's questions.
@MainActor
@Observable
final class DocumentGrants {
    /// When each person agreed, by open_id: what Settings shows.
    private(set) var grantedAt: [String: Date] = [:]

    @ObservationIgnored private var grants: [String: FeishuUserAuth.Grant] = [:]
    /// People with a link out, so a second question does not send another.
    @ObservationIgnored private var waiting: Set<String> = []
    @ObservationIgnored private let log = AppLog("feishu")
    @ObservationIgnored private let store = KeychainBackend(
        service: "\(Bundle.main.bundleIdentifier ?? "agent-bell").feishu.user-tokens",
        label: "\(AppBrand.displayName) · 飞书文档授权"
    )

    init() {
        do {
            if let data = try store.load() {
                grants = try JSONDecoder().decode([String: FeishuUserAuth.Grant].self, from: data)
            }
        } catch {
            log.error("document grants unreadable: \(error.localizedDescription)")
        }
        grantedAt = grants.mapValues(\.grantedAt)
    }

    /// A usable token of this person, refreshed when it has lapsed; nil when they never
    /// agreed or the grant ran out.
    func token(for openID: String, client: FeishuClient) async -> String? {
        guard let grant = grants[openID] else { return nil }
        if grant.isUsable() { return grant.accessToken }
        guard grant.canRefresh() else {
            log.info("document grant of \(openID) ran out")
            remove(openID)
            return nil
        }
        do {
            switch try await client.refreshUserToken(grant.refreshToken) {
            case .granted(var fresh):
                fresh.grantedAt = grant.grantedAt
                save(fresh, for: openID)
                return fresh.accessToken
            case .pending, .failed:
                log.warning("document grant of \(openID) could not be refreshed")
                remove(openID)
                return nil
            case .unavailable(let reason):
                // Feishu failing for a while: the grant may still be good later.
                log.warning("refreshing the document grant of \(openID) failed for now: \(reason)")
                return nil
            }
        } catch {
            // Offline: the grant may still be good later.
            log.warning("refreshing the document grant of \(openID) failed: \(FeishuChannel.describe(error))")
            return nil
        }
    }

    /// Sends this person a link to agree, then waits for them in the background and tells
    /// them how it went. Returns false when a link is out already.
    func ask(_ openID: String, client: FeishuClient, tell: @escaping (FeishuCard) async -> Void) async throws -> Bool {
        guard !waiting.contains(openID) else { return false }
        let code = try await client.deviceAuthorization()
        waiting.insert(openID)
        log.info("audit: asked \(openID) to let the bot read documents as them")
        await tell(DocumentGrantCards.request(url: code.url, minutes: max(code.expiresIn / 60, 1)))
        Task {
            let outcome = await wait(for: code, of: openID, client: client)
            waiting.remove(openID)
            await tell(outcome)
        }
        return true
    }

    func remove(_ openID: String) {
        guard grants.removeValue(forKey: openID) != nil else { return }
        grantedAt[openID] = nil
        persist()
        log.info("document grant of \(openID) removed")
    }

    /// Polls until the person agrees, refuses or the link lapses. A token that turns out to
    /// be someone else's, from a forwarded link, is thrown away.
    private func wait(for code: FeishuUserAuth.DeviceCode, of openID: String, client: FeishuClient) async -> FeishuCard {
        var interval = code.interval
        let deadline = Date().addingTimeInterval(TimeInterval(code.expiresIn))
        while Date() < deadline {
            try? await Task.sleep(for: .seconds(interval))
            let reply: FeishuUserAuth.TokenReply
            do {
                reply = try await client.pollDeviceToken(code.deviceCode)
            } catch {
                interval = min(interval + 1, 60)
                continue
            }
            switch reply {
            case .pending(let slowDown):
                if slowDown { interval = min(interval + 5, 60) }
            case .unavailable:
                interval = min(interval + 1, 60)
            case .failed(let reason):
                log.info("document grant of \(openID) not given: \(reason)")
                return DocumentGrantCards.failed(reason)
            case .granted(let grant):
                do {
                    let owner = try await client.openID(ofUserToken: grant.accessToken)
                    guard owner == openID else {
                        log.warning("audit: \(owner) agreed on a link sent to \(openID); token discarded")
                        return DocumentGrantCards.failed("授权的人不是你本人，这次授权没有保存")
                    }
                } catch {
                    log.error("checking whose document grant it is failed: \(FeishuChannel.describe(error))")
                    return DocumentGrantCards.failed("没能确认是谁授权的")
                }
                save(grant, for: openID)
                log.info("audit: \(openID) let the bot read documents as them")
                return DocumentGrantCards.granted
            }
        }
        return DocumentGrantCards.failed("授权链接过期了")
    }

    private func save(_ grant: FeishuUserAuth.Grant, for openID: String) {
        grants[openID] = grant
        grantedAt[openID] = grant.grantedAt
        persist()
    }

    private func persist() {
        do {
            try store.save(try JSONEncoder().encode(grants))
        } catch {
            log.error("saving document grants failed: \(error.localizedDescription)")
        }
    }
}
