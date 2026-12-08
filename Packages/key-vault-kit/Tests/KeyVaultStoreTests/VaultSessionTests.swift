import Foundation
import KeyVaultCore
import Testing
@testable import KeyVaultStore

/// Holds the vault bytes in memory and counts reads.
final class MemoryBackend: VaultBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    private var readCount = 0
    var failsToSave = false

    init(_ vault: SecretVault? = nil) { data = try? vault?.encoded() }

    var reads: Int { lock.withLock { readCount } }
    var saved: SecretVault? { lock.withLock { data.flatMap { try? SecretVault.decode($0) } } }

    func load() throws -> Data? { lock.withLock { readCount += 1; return data } }

    func save(_ data: Data) throws {
        try lock.withLock {
            if failsToSave { throw KeychainBackend.Failure(status: errSecNotAvailable) }
            self.data = data
        }
    }
}

/// Answers prompts from a script; `hold` keeps the next prompt open until released.
final class ScriptedAuthenticator: Authenticator, @unchecked Sendable {
    private let lock = NSLock()
    private var outcomes: [AuthFailure?]
    private var count = 0
    private var asked: [String] = []
    private var held: CheckedContinuation<Void, Never>?
    var hold = false

    init(_ outcomes: [AuthFailure?] = []) { self.outcomes = outcomes }

    var prompts: Int { lock.withLock { count } }
    var reasons: [String] { lock.withLock { asked } }

    func authenticate(reason: String) async throws {
        let (outcome, shouldHold) = lock.withLock { () -> (AuthFailure?, Bool) in
            count += 1
            asked.append(reason)
            return (outcomes.isEmpty ? nil : outcomes.removeFirst(), hold)
        }
        if shouldHold {
            await withCheckedContinuation { continuation in lock.withLock { held = continuation } }
        }
        if let outcome { throw outcome }
    }

    func release() {
        lock.withLock { held?.resume(); held = nil; hold = false }
    }
}

final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_800_000_000)
    var now: Date { lock.withLock { current } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current += seconds } }
}

@MainActor
struct VaultSessionTests {
    static let key = "sk-" + "proj-" + String(repeating: "Ab3", count: 12)
    let stored = SecretVault(entries: [SecretEntry(name: "work", envName: "OPENAI_API_KEY", value: key)])

    @Test func nothingIsReadBeforeUnlock() throws {
        let backend = MemoryBackend(stored)
        let session = VaultSession(backend: backend, authenticator: ScriptedAuthenticator())
        #expect(session.state == .locked)
        #expect(session.entries.isEmpty)
        #expect(backend.reads == 0)
        #expect(throws: VaultSession.Failure.locked) {
            try session.save(SecretEntry(name: "x", envName: "", value: Self.key + "x"))
        }
    }

    @Test func unlockLoadsAndLockForgets() async throws {
        let backend = MemoryBackend(stored)
        let session = VaultSession(backend: backend, authenticator: ScriptedAuthenticator())
        try await session.unlock()
        #expect(session.state == .unlocked)
        #expect(session.entries.map(\.name) == ["work"])
        session.lock()
        #expect(session.state == .locked)
        #expect(session.entries.isEmpty)
        #expect(!session.isSaved(fingerprint: SecretEntry.fingerprint(of: Self.key)))
    }

    @Test func canceledPromptStaysLockedWithoutReading() async {
        let backend = MemoryBackend(stored)
        let session = VaultSession(backend: backend, authenticator: ScriptedAuthenticator([.canceled]))
        await #expect(throws: AuthFailure.canceled) { try await session.unlock() }
        #expect(session.state == .locked)
        #expect(!session.isAuthenticating)
        #expect(backend.reads == 0)
    }

    @Test func emptyKeychainUnlocksToEmptyVault() async throws {
        let session = VaultSession(backend: MemoryBackend(), authenticator: ScriptedAuthenticator())
        try await session.unlock()
        #expect(session.state == .unlocked)
        #expect(session.entries.isEmpty)
    }

    @Test func changesAreWrittenBeforeShown() async throws {
        let backend = MemoryBackend(stored)
        let session = VaultSession(backend: backend, authenticator: ScriptedAuthenticator())
        try await session.unlock()

        let other = SecretEntry(name: "gitlab", envName: "", value: "gl" + "pat-" + String(repeating: "Zx9", count: 8))
        try session.save(other)
        #expect(backend.saved?.entries.map(\.name) == ["work", "gitlab"])
        #expect(session.entries.map(\.name) == ["work", "gitlab"])

        backend.failsToSave = true
        #expect(throws: KeychainBackend.Failure.self) { try session.remove([other.id]) }
        #expect(session.entries.map(\.name) == ["work", "gitlab"], "a refused write leaves memory as it was")
    }

    @Test func importAddsOnlyNewValues() async throws {
        let session = VaultSession(backend: MemoryBackend(stored), authenticator: ScriptedAuthenticator())
        try await session.unlock()
        #expect(session.isSaved(fingerprint: SecretEntry.fingerprint(of: Self.key)))
        let result = try session.add([
            SecretEntry(name: "again", envName: "", value: Self.key),
            SecretEntry(name: "new", envName: "", value: "hf_" + String(repeating: "Qw7", count: 12)),
        ])
        #expect(result.added == 1)
        #expect(result.skipped == 1)
    }

    @Test func everyExportAsksAgain() async throws {
        let auth = ScriptedAuthenticator()
        let session = VaultSession(backend: MemoryBackend(stored), authenticator: auth)
        try await session.unlock()
        let id = try #require(session.entries.first?.id)

        let dotenv = try await session.exportDotenv([id])
        #expect(dotenv.contains("OPENAI_API_KEY=\(Self.key)"))
        let archive = try await session.exportArchive([id], password: "pw")
        #expect(VaultArchive.isArchive(archive))
        #expect(auth.prompts == 3)
        #expect(auth.reasons.allSatisfy { $0.contains("登录密码") }, "every prompt names the login password")
    }

    @Test func canceledExportGivesNothing() async throws {
        let auth = ScriptedAuthenticator([nil, .canceled])
        let session = VaultSession(backend: MemoryBackend(stored), authenticator: auth)
        try await session.unlock()
        await #expect(throws: AuthFailure.canceled) { try await session.exportDotenv([]) }
        #expect(session.state == .unlocked)
    }

    @Test func secondPromptWhileOneIsOpenIsRefused() async throws {
        let auth = ScriptedAuthenticator()
        let session = VaultSession(backend: MemoryBackend(stored), authenticator: auth)
        try await session.unlock()
        auth.hold = true
        let first = Task { try await session.exportDotenv([]) }
        while !session.isAuthenticating { await Task.yield() }
        await #expect(throws: VaultSession.Failure.busy) { try await session.exportDotenv([]) }
        auth.release()
        _ = try await first.value
        #expect(!session.isAuthenticating)
        #expect(auth.prompts == 2)
    }

    @Test func lockingDuringExportPromptGivesNothing() async throws {
        let auth = ScriptedAuthenticator()
        let session = VaultSession(backend: MemoryBackend(stored), authenticator: auth)
        try await session.unlock()
        let id = try #require(session.entries.first?.id)
        auth.hold = true
        let export = Task { try await session.exportDotenv([id]) }
        while !session.isAuthenticating { await Task.yield() }
        session.lock()
        auth.release()
        await #expect(throws: VaultSession.Failure.locked) { try await export.value }
    }

    @Test func lockDuringUnlockPromptWins() async throws {
        let auth = ScriptedAuthenticator()
        let backend = MemoryBackend(stored)
        let session = VaultSession(backend: backend, authenticator: auth)
        auth.hold = true
        let unlock = Task { try await session.unlock() }
        while !session.isAuthenticating { await Task.yield() }
        session.lock()
        auth.release()
        await #expect(throws: AuthFailure.canceled) { try await unlock.value }
        #expect(session.state == .locked)
        #expect(session.entries.isEmpty)
        #expect(backend.reads == 0)
    }

    @Test func locksAfterIdleTimeout() async throws {
        let clock = Clock()
        let session = VaultSession(backend: MemoryBackend(stored), authenticator: ScriptedAuthenticator(),
                                   idleTimeout: 300, now: { clock.now })
        try await session.unlock()
        clock.advance(200)
        session.checkIdle()
        #expect(session.state == .unlocked)
        session.touch()
        clock.advance(200)
        session.checkIdle()
        #expect(session.state == .unlocked, "activity restarts the timer")
        clock.advance(100)
        session.checkIdle()
        #expect(session.state == .locked)
        #expect(session.entries.isEmpty)
    }
}
