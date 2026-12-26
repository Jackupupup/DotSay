import Foundation
import Testing
@testable import DotSayCore

@Suite("Refactor integration")
struct RefactorIntegrationTests {
    @Test func v3DictionaryVocabularyMigratesWithoutLoss() throws {
        let json = #"{"version":3,"dictionary":{"vocabulary":[{"word":"DotSay","aliases":["豆塞","点说"]},{"correct":"Qwen3-ASR","aliases":["千问三"]}]}}"#
        let config = try JSONDecoder().decode(AppConfig.self, from: Data(json.utf8))
        #expect(config.polishPreset == .clean)
        #expect(config.hotwords.entries.count == 2)
        #expect(config.hotwords.entries[0].aliases == ["豆塞", "点说"])
        #expect(config.hotwords.entries[1].word == "Qwen3-ASR")
    }

    @Test func sameCredentialScopePrefillsBailianASR() {
        var source = ASRProfile.bailianDefault()
        source.apiKey = "test-key"
        source.baseURL = "https://ws-example.cn-beijing.maas.aliyuncs.com/compatible-mode/v1"
        let target = ProviderCatalog.defaultASRProfile(for: .bailian)
        let result = CredentialReuseHelper.prefillASR(target, from: source)
        #expect(result.apiKey == "test-key")
        #expect(result.baseURL == source.baseURL)
    }

    @Test func catalogSidebarContainsNoLocalVendor() {
        #expect(!ProviderCatalog.groupedASRVendors().flatMap(\.items).contains { $0.vendor == .local })
    }
}
