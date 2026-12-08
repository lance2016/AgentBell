import Foundation
import Testing
@testable import KeyVaultCore

struct DetectionTests {
    @Test func providersAreToldApartByShape() {
        #expect(SecretProvider.detect(value: Fake.anthropic)?.id == "anthropic")
        #expect(SecretProvider.detect(value: Fake.openai)?.id == "openai")
        #expect(SecretProvider.detect(value: Fake.github)?.id == "github")
        #expect(SecretProvider.detect(value: Fake.gitlab)?.id == "gitlab")
        #expect(SecretProvider.detect(value: Fake.aws)?.id == "aws")
        #expect(SecretProvider.detect(value: Fake.opaque) == nil)
    }

    @Test func providerFromNameWhenTheValueHasNoShape() {
        #expect(SecretProvider.detect(name: "DEEPSEEK_API_KEY")?.id == "deepseek")
        #expect(SecretProvider.detect(name: "openaiApiKey")?.id == "openai")
        #expect(SecretProvider.detect(name: "DATABASE_URL") == nil)
    }

    @Test func nameWordsSplitOnCaseAndSeparators() {
        #expect(SecretDetector.words(in: "openaiApiKey") == ["OPENAI", "API", "KEY"])
        #expect(SecretDetector.words(in: "OPENAI_API_KEY") == ["OPENAI", "API", "KEY"])
        #expect(SecretDetector.words(in: "x-api-token") == ["X", "API", "TOKEN"])
    }

    @Test func secretNames() {
        #expect(SecretDetector.isSecretName("GITHUB_TOKEN"))
        #expect(SecretDetector.isSecretName("apiKey"))
        #expect(SecretDetector.isSecretName("db.password"))
        #expect(!SecretDetector.isSecretName("MONKEY_COUNT"))
        #expect(!SecretDetector.isSecretName("AUTHOR"))
        #expect(!SecretDetector.isSecretName("BASE_URL"))
    }

    @Test func placeholdersAreNotKeys() {
        for value in ["your-api-key-here", "${OPENAI_API_KEY}", "$OPENAI_API_KEY", "<token>", "{{ secret }}",
                      "xxxxxxxxxxxx", "changeme123", "sk-example-not-a-real-key", "short"] {
            #expect(SecretDetector.isPlaceholder(value), "\(value)")
        }
        #expect(!SecretDetector.isPlaceholder(Fake.anthropic))
        #expect(!SecretDetector.isPlaceholder(Fake.opaque))
    }

    @Test func maskKeepsPrefixAndLastFour() {
        #expect(SecretDetector.mask(Fake.anthropic) == "sk-ant-…" + Fake.anthropic.suffix(4))
        #expect(SecretDetector.mask(Fake.github) == "ghp_…" + Fake.github.suffix(4))
        #expect(SecretDetector.mask(Fake.aws) == "AKIA…" + Fake.aws.suffix(4))
        #expect(SecretDetector.mask("short") == "•••••")
    }

    @Test func entryValidationFillsDefaults() throws {
        let entry = try #require(SecretEntry(name: "  personal ", envName: "", value: " \(Fake.anthropic)\n").validated)
        #expect(entry.name == "personal")
        #expect(entry.value == Fake.anthropic)
        #expect(entry.provider == "anthropic")
        #expect(entry.envName == "ANTHROPIC_API_KEY")

        #expect(SecretEntry(name: "", envName: "", value: Fake.opaque).validated == nil)
        #expect(SecretEntry(name: "a", envName: "", value: "  ").validated == nil)
        #expect(SecretEntry(name: "a", envName: "9BAD", value: Fake.opaque).validated == nil)
        #expect(SecretEntry(name: "a", envName: "", value: Fake.opaque).validated?.envName == "API_KEY")
    }
}
