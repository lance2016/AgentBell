import AppKit
import Foundation
import KeyVaultCore
import Observation

/// The vault as the UI sees it. Every rule that keeps keys safe lives here, so an app's
/// pages cannot skip one:
/// - nothing is read from the Keychain before the owner unlocks;
/// - locking forgets every key held in memory;
/// - it locks after `idleTimeout` without activity, and when the screen locks or the Mac sleeps;
/// - each export asks again, even while unlocked;
/// - only one prompt runs at a time (a second one would cancel the first);
/// - a lock while the unlock prompt is open wins: the prompt's success opens nothing.
@MainActor @Observable
public final class VaultSession {
    public enum State: Equatable, Sendable {
        case locked
        case unlocking
        case unlocked
    }

    public enum Failure: LocalizedError, Equatable {
        case locked
        case busy

        public var errorDescription: String? {
            switch self {
            case .locked: "密钥库已上锁，请先解锁"
            case .busy: "正在验证身份，请先完成当前的验证"
            }
        }
    }

    /// Completes the system's sentence "“App” is trying to …", so it names the password
    /// the prompt wants: the Mac's login password, not the Apple Account's.
    static let unlockReason = "查看已保存的密钥（需要这台 Mac 的登录密码）"
    static let exportReason = "导出密钥（需要这台 Mac 的登录密码）"

    public private(set) var state: State = .locked
    /// Empty while locked.
    public private(set) var entries: [SecretEntry] = []
    public private(set) var isAuthenticating = false

    public let idleTimeout: TimeInterval
    @ObservationIgnored private var vault = SecretVault()
    @ObservationIgnored private var lastActivity = Date.distantPast
    @ObservationIgnored private var idleTask: Task<Void, Never>?
    /// Bumped by every lock, so a prompt that started before it can tell.
    @ObservationIgnored private var lockCount = 0
    @ObservationIgnored private let backend: VaultBackend
    @ObservationIgnored private let authenticator: Authenticator
    @ObservationIgnored private let now: @Sendable () -> Date

    /// The real thing: one Keychain item under `service`, Touch ID or password, and
    /// locking with the screen.
    public convenience init(service: String, label: String) {
        self.init(backend: KeychainBackend(service: service, label: label), authenticator: LocalAuthenticator())
        observeSystemLock()
    }

    public init(backend: VaultBackend, authenticator: Authenticator, idleTimeout: TimeInterval = 300,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.backend = backend
        self.authenticator = authenticator
        self.idleTimeout = idleTimeout
        self.now = now
    }

    // MARK: - Lock

    public func unlock() async throws {
        guard state == .locked else { return }
        try beginPrompt()
        state = .unlocking
        let locksBefore = lockCount
        defer { isAuthenticating = false }
        do {
            try await authenticator.authenticate(reason: Self.unlockReason)
            // Left the page or locked the screen while the prompt was open.
            guard lockCount == locksBefore else { throw AuthFailure.canceled }
            let data = try backend.load()
            vault = try data.map(SecretVault.decode) ?? SecretVault()
        } catch {
            state = .locked
            throw error
        }
        entries = vault.entries
        state = .unlocked
        touch()
        startIdleTimer()
    }

    public func lock() {
        lockCount &+= 1
        idleTask?.cancel()
        idleTask = nil
        vault = SecretVault()
        entries = []
        state = .locked
    }

    /// Call on anything the user does in the page, so the idle timer starts over.
    public func touch() {
        lastActivity = now()
    }

    /// Locks when idle too long; the timer calls it, tests call it directly.
    public func checkIdle() {
        if state == .unlocked, now().timeIntervalSince(lastActivity) >= idleTimeout { lock() }
    }

    // MARK: - Changes

    public func save(_ entry: SecretEntry) throws {
        try persist(try unlockedVault().saving(entry, now: now()))
    }

    public func remove(_ ids: Set<UUID>) throws {
        try persist(try unlockedVault().removing(ids))
    }

    /// Adds the entries whose values are not saved yet.
    @discardableResult
    public func add(_ new: [SecretEntry]) throws -> (added: Int, skipped: Int) {
        let result = try unlockedVault().adding(new)
        try persist(result.vault)
        return (result.added, result.skipped)
    }

    /// Whether a value with this fingerprint is already saved, for the import preview.
    public func isSaved(fingerprint: String) -> Bool {
        vault.entry(withFingerprint: fingerprint) != nil
    }

    // MARK: - Export

    public func exportArchive(_ ids: Set<UUID>, password: String) async throws -> Data {
        guard !password.isEmpty else { throw VaultArchive.Failure.emptyPassword }
        let chosen = try await confirmExport(ids)
        return try VaultArchive.seal(chosen, password: password)
    }

    public func exportDotenv(_ ids: Set<UUID>) async throws -> String {
        DotenvExport.text(for: try await confirmExport(ids))
    }

    private func confirmExport(_ ids: Set<UUID>) async throws -> [SecretEntry] {
        _ = try unlockedVault()
        try beginPrompt()
        defer { isAuthenticating = false }
        try await authenticator.authenticate(reason: Self.exportReason)
        // The vault may have locked while the prompt was open.
        let vault = try unlockedVault()
        touch()
        return vault.entries.filter { ids.contains($0.id) }
    }

    // MARK: - Helpers

    private func beginPrompt() throws {
        guard !isAuthenticating else { throw Failure.busy }
        isAuthenticating = true
    }

    private func unlockedVault() throws -> SecretVault {
        guard state == .unlocked else { throw Failure.locked }
        return vault
    }

    /// Writes first, so memory never shows a change the Keychain refused.
    private func persist(_ next: SecretVault) throws {
        try backend.save(next.encoded())
        vault = next
        entries = next.entries
        touch()
    }

    private func startIdleTimer() {
        idleTask?.cancel()
        let interval = min(15, idleTimeout)
        idleTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard let self, !Task.isCancelled else { return }
                self.checkIdle()
            }
        }
    }

    private func observeSystemLock() {
        let lockNow: @Sendable (Notification) -> Void = { [weak self] _ in
            Task { @MainActor in self?.lock() }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            workspace.addObserver(forName: name, object: nil, queue: .main, using: lockNow)
        }
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main, using: lockNow)
    }
}
