import Foundation
import Testing
@testable import KeyVaultCore

struct ImportParserTests {
    @Test func dotenvAndShellLines() throws {
        let text = """
        # comment line
        export ANTHROPIC_API_KEY="\(Fake.anthropic)"
        OPENAI_API_KEY='\(Fake.openai)'
        GITHUB_TOKEN=\(Fake.github) # trailing comment
        BASE_URL=https://api.example.com
        DEBUG=true
        EMPTY_KEY=
        TEMPLATE_KEY=${OTHER_KEY}
        """
        let found = SecretImportParser.parse(text)
        #expect(found.map(\.sourceName) == ["ANTHROPIC_API_KEY", "OPENAI_API_KEY", "GITHUB_TOKEN"])
        #expect(found.map(\.value) == [Fake.anthropic, Fake.openai, Fake.github])
        #expect(found.allSatisfy { $0.confidence == .high })
        #expect(found[0].location == "第 2 行")
        #expect(found[2].envName == "GITHUB_TOKEN")
    }

    @Test func oneSignalIsLowConfidence() {
        let text = """
        INTERNAL_SERVICE_TOKEN=\(Fake.opaque)
        something=\(Fake.gitlab)
        """
        let found = SecretImportParser.parse(text)
        #expect(found.count == 2)
        #expect(found.allSatisfy { $0.confidence == .low })
        #expect(found[0].provider == nil)
        #expect(found[0].envName == "INTERNAL_SERVICE_TOKEN")
        #expect(found[1].provider == "gitlab")
        #expect(found[1].envName == "GITLAB_TOKEN")
    }

    @Test func jsonNestedLikeClaudeSettings() {
        let text = """
        {
          "env": { "ANTHROPIC_AUTH_TOKEN": "\(Fake.anthropic)", "ANTHROPIC_BASE_URL": "https://proxy.example.com" },
          "providers": [ { "name": "deepseek", "apiKey": "\(Fake.opaque)" } ],
          "theme": "dark"
        }
        """
        let found = SecretImportParser.parse(text)
        #expect(found.map(\.location) == ["env.ANTHROPIC_AUTH_TOKEN", "providers.0.apiKey"])
        #expect(found[0].confidence == .high)
        #expect(found[1].confidence == .low)
        #expect(found[1].envName == "API_KEY")
    }

    @Test func tomlAndYaml() {
        let toml = """
        [model_providers.example]
        api_key = "\(Fake.openai)"
        base_url = "https://api.example.com"
        """
        #expect(SecretImportParser.parse(toml).map(\.value) == [Fake.openai])
        #expect(SecretImportParser.parse(toml).first?.envName == "OPENAI_API_KEY")

        let yaml = """
        services:
          github:
            token: \(Fake.github)
            user: zhangsan
        """
        #expect(SecretImportParser.parse(yaml).map(\.value) == [Fake.github])
    }

    @Test func sameValueTwiceIsListedOnce() {
        let text = "A_KEY=\(Fake.opaque)\nB_KEY=\(Fake.opaque)"
        #expect(SecretImportParser.parse(text).map(\.sourceName) == ["A_KEY"])
    }

    @Test func candidateBecomesEntry() throws {
        let candidate = try #require(SecretImportParser.parse("OPENAI_API_KEY=\(Fake.openai)").first)
        let entry = try #require(candidate.entry().validated)
        #expect(entry.envName == "OPENAI_API_KEY")
        #expect(entry.provider == "openai")
    }
}
