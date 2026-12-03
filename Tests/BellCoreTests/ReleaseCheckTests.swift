import Foundation
import Testing
@testable import BellCore

struct ReleaseCheckTests {
    @Test func readsTagAndPageFromGitHub() throws {
        let json = """
        {"tag_name": "v0.2.0", "html_url": "https://github.com/lance2016/AgentBell/releases/tag/v0.2.0",
         "name": "0.2.0", "draft": false, "prerelease": false}
        """
        let release = try #require(ReleaseCheck.decode(Data(json.utf8)))
        #expect(release.version == "0.2.0")
        #expect(release.page.absoluteString == "https://github.com/lance2016/AgentBell/releases/tag/v0.2.0")
    }

    @Test func tagWithoutPrefixIsKept() throws {
        let json = #"{"tag_name": "1.0", "html_url": "https://example.com/r"}"#
        #expect(try #require(ReleaseCheck.decode(Data(json.utf8))).version == "1.0")
    }

    @Test func brokenResponseGivesNothing() {
        #expect(ReleaseCheck.decode(Data("not json".utf8)) == nil)
        #expect(ReleaseCheck.decode(Data(#"{"message": "Not Found"}"#.utf8)) == nil)
    }

    @Test func findsTheSignedArchiveAmongAssets() throws {
        let json = """
        {"tag_name": "v1.2.1", "html_url": "https://github.com/lance2016/AgentBell/releases/tag/v1.2.1",
         "assets": [
           {"name": "AgentBell-1.2.1-macOS-AppleSilicon.dmg", "browser_download_url": "https://example.com/a.dmg"},
           {"name": "AgentBell-1.2.1-macOS-AppleSilicon.zip.sig", "browser_download_url": "https://example.com/a.zip.sig"},
           {"name": "AgentBell-1.2.1-macOS-AppleSilicon.zip", "browser_download_url": "https://example.com/a.zip"}
         ]}
        """
        let release = try #require(ReleaseCheck.decode(Data(json.utf8)))
        #expect(release.archive?.absoluteString == "https://example.com/a.zip")
        #expect(release.signature?.absoluteString == "https://example.com/a.zip.sig")
    }

    @Test func prefersRenamedSignedArchiveWithoutBreakingTheDeployedParser() throws {
        let legacy = "AgentBell-2.15.0-macOS-AppleSilicon.zip"
        let modern = "CodeMarten-2.15.0-macOS-AppleSilicon-v2.zip"
        for ordered in [[legacy, legacy + ".sig", modern, modern + ".sig"],
                        [modern, modern + ".sig", legacy, legacy + ".sig"]] {
            let assets = ordered.map { ["name": $0, "browser_download_url": "https://example.com/" + $0] }
            let json = try JSONSerialization.data(withJSONObject: [
                "tag_name": "v2.15.0", "html_url": "https://example.com/release", "assets": assets,
            ])
            let release = try #require(ReleaseCheck.decode(json))
            #expect(ReleaseCheck.isNewer(release.version, than: "2.14.0"))
            // Match what the deployed client does; asset order must not affect selection.
            #expect(ordered.first(where: { $0.hasSuffix("-macOS-AppleSilicon.zip") }) == legacy)
            #expect(release.archive?.lastPathComponent == modern)
            #expect(release.signature?.lastPathComponent == modern + ".sig")
        }
    }

    @Test func fallsBackToLegacyWhenModernSignatureIsMissing() throws {
        let json = """
        {"tag_name": "v2.15.0", "html_url": "https://example.com/r", "assets": [
          {"name": "CodeMarten-2.15.0-macOS-AppleSilicon-v2.zip", "browser_download_url": "https://example.com/new.zip"},
          {"name": "AgentBell-2.15.0-macOS-AppleSilicon.zip", "browser_download_url": "https://example.com/old.zip"},
          {"name": "AgentBell-2.15.0-macOS-AppleSilicon.zip.sig", "browser_download_url": "https://example.com/old.zip.sig"}
        ]}
        """
        let release = try #require(ReleaseCheck.decode(Data(json.utf8)))
        #expect(release.archive?.lastPathComponent == "old.zip")
        #expect(release.signature?.lastPathComponent == "old.zip.sig")
    }

    @Test func archiveWithoutSignatureCannotBeInstalled() throws {
        let json = """
        {"tag_name": "v1.2.0", "html_url": "https://example.com/r",
         "assets": [{"name": "AgentBell-1.2.0-macOS-AppleSilicon.dmg", "browser_download_url": "https://example.com/a.dmg"},
                    {"name": "AgentBell-1.2.0-macOS-AppleSilicon.zip", "browser_download_url": "https://example.com/a.zip"}]}
        """
        let release = try #require(ReleaseCheck.decode(Data(json.utf8)))
        #expect(release.archive == nil)
        #expect(release.signature == nil)
    }

    @Test func comparesVersionsByNumber() {
        #expect(ReleaseCheck.isNewer("0.2.0", than: "0.1.0"))
        #expect(ReleaseCheck.isNewer("0.10.0", than: "0.9.3"))
        #expect(ReleaseCheck.isNewer("1.0.1", than: "1.0"))
        #expect(!ReleaseCheck.isNewer("0.1.0", than: "0.1.0"))
        #expect(!ReleaseCheck.isNewer("1.0", than: "1.0.0"))
        #expect(!ReleaseCheck.isNewer("0.1.0", than: "0.2.0"))
    }

    @Test func ignoresPrefixAndSuffix() {
        #expect(ReleaseCheck.isNewer("v0.2.0", than: "0.1.0"))
        #expect(!ReleaseCheck.isNewer("0.1.0-beta", than: "0.1.0"))
    }

    @Test func remindsOfAVersionOnceADay() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let hour: TimeInterval = 60 * 60
        // Never reminded, or reminded of an older version.
        #expect(ReleaseCheck.shouldRemind("2.13.0", lastVersion: nil, lastAt: nil, now: now))
        #expect(ReleaseCheck.shouldRemind("2.13.0", lastVersion: "2.12.3", lastAt: now, now: now))
        // The same version stays quiet for a day.
        #expect(!ReleaseCheck.shouldRemind("2.13.0", lastVersion: "2.13.0", lastAt: now - 23 * hour, now: now))
        #expect(ReleaseCheck.shouldRemind("2.13.0", lastVersion: "2.13.0", lastAt: now - 24 * hour, now: now))
    }
}
