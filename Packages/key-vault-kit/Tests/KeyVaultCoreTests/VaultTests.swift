import Foundation
import Testing
@testable import KeyVaultCore

struct VaultTests {
    let early = Date(timeIntervalSince1970: 1_800_000_000)
    let later = Date(timeIntervalSince1970: 1_800_000_600)

    @Test func savingAddsThenReplacesKeepingCreatedAt() throws {
        let entry = SecretEntry(name: "work", envName: "", value: Fake.openai, createdAt: early)
        let vault = try SecretVault().saving(entry)
        #expect(vault.entries.count == 1)

        var edited = try #require(vault.entries.first)
        edited.name = "work (rotated)"
        let next = try vault.saving(edited, now: later)
        #expect(next.entries.count == 1)
        #expect(next.entries[0].name == "work (rotated)")
        #expect(next.entries[0].createdAt == early)
        #expect(next.entries[0].updatedAt == later)
        #expect(vault.entries[0].name == "work", "the original vault is unchanged")
    }

    @Test func duplicateValueIsRefused() throws {
        let vault = try SecretVault().saving(SecretEntry(name: "first", envName: "", value: Fake.github))
        #expect(throws: SecretVault.Failure.duplicateValue(existing: "first")) {
            try vault.saving(SecretEntry(name: "second", envName: "", value: Fake.github))
        }
    }

    @Test func addingSkipsKnownAndInvalid() throws {
        let vault = try SecretVault().saving(SecretEntry(name: "a", envName: "", value: Fake.github))
        let result = vault.adding([
            SecretEntry(name: "b", envName: "", value: Fake.github),
            SecretEntry(name: "c", envName: "", value: Fake.gitlab),
            SecretEntry(name: "", envName: "", value: Fake.aws),
        ])
        #expect(result.added == 1)
        #expect(result.skipped == 2)
        #expect(result.vault.entries.map(\.name) == ["a", "c"])
    }

    @Test func encodeDecodeRoundTrip() throws {
        let vault = try SecretVault().saving(SecretEntry(name: "a", envName: "", value: Fake.aws, tags: ["work"],
                                                         createdAt: early))
        #expect(try SecretVault.decode(vault.encoded()) == vault)
    }

    @Test func newerVaultVersionIsRefused() throws {
        let data = Data(#"{"version": 99, "entries": []}"#.utf8)
        #expect(throws: SecretVault.Failure.unsupportedVersion) { try SecretVault.decode(data) }
    }

    @Test func archiveRoundTripAndWrongPassword() throws {
        let entries = [SecretEntry(name: "a", envName: "", value: Fake.anthropic, createdAt: early)]
        let data = try VaultArchive.seal(entries, password: "correct horse", iterations: 1_000)
        #expect(VaultArchive.isArchive(data))
        #expect(!String(decoding: data, as: UTF8.self).contains(Fake.anthropic))
        #expect(try VaultArchive.open(data, password: "correct horse") == entries)
        #expect(throws: VaultArchive.Failure.wrongPassword) { try VaultArchive.open(data, password: "wrong") }
        #expect(throws: VaultArchive.Failure.notAnArchive) { try VaultArchive.open(Data("{}".utf8), password: "x") }
        #expect(throws: VaultArchive.Failure.emptyPassword) { try VaultArchive.seal(entries, password: "") }
    }

    @Test func dotenvQuotesOnlyWhenNeeded() {
        let plain = SecretEntry(name: "a", envName: "A_KEY", value: Fake.github)
        let odd = SecretEntry(name: "b", envName: "B_KEY", value: "it's $ecret")
        #expect(DotenvExport.text(for: [plain, odd]) == "# a\nA_KEY=\(Fake.github)\n# b\nB_KEY='it'\\''s $ecret'\n")
        #expect(DotenvExport.exportLine(for: plain) == "export A_KEY=\(Fake.github)")
    }
}
