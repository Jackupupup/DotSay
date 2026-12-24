import Foundation
import Testing
@testable import DotSayCore

@Suite("ProviderCatalog")
struct ProviderCatalogTests {
    @Test func curatedCloudVendorsRegisteredAndNoLocalModels() {
        #expect(ASRVendor.allCases.count == 5)
        #expect(LLMPreset.allCases.count == 4)
        #expect(ASRVendor.allCases.contains(.local))
        #expect(ASRVendor.allCases.contains(.deepseek))

        let localMeta = ProviderCatalog.meta(for: .local)
        #expect(localMeta.group == .local)
        #expect(localMeta.defaultKind == .localSenseVoice)
        #expect(localMeta.recommendedModels.first?.modelID == LocalASRModelID.senseVoiceSmall)
        #expect(ASRProviderKind.localSenseVoice.supportsCloudHotwords == false)

        for vendor in ASRVendor.allCases {
            let meta = ProviderCatalog.meta(for: vendor)
            #expect(meta.vendor == vendor)
            #expect(!meta.title.isEmpty)
            #expect(!meta.shortBadge.isEmpty)
            #expect(!meta.title.lowercased().contains("ollama"))
            #expect(!meta.title.lowercased().contains("lm studio"))
        }
        for preset in LLMPreset.allCases {
            let meta = ProviderCatalog.meta(for: preset)
            #expect(meta.preset == preset)
            #expect(!meta.title.isEmpty)
            #expect(!meta.shortBadge.isEmpty)
            #expect(!meta.title.lowercased().contains("ollama"))
            #expect(!meta.title.lowercased().contains("lm studio"))
        }
    }

    @Test func unknownVendorStringsFallbackToCustom() throws {
        let decodedASR = try JSONDecoder().decode(ASRVendor.self, from: Data(#""removedVendor""#.utf8))
        let decodedLLM = try JSONDecoder().decode(LLMPreset.self, from: Data(#""removedPreset""#.utf8))
        #expect(decodedASR == .custom)
        #expect(decodedLLM == .custom)
    }

    @Test func defaultProfilesStartWithBlankCredentialsAndRecommendedDefaults() {
        for vendor in ASRVendor.allCases {
            let meta = ProviderCatalog.meta(for: vendor)
            let profile = ProviderCatalog.defaultASRProfile(for: vendor)
            #expect(profile.vendor == vendor)
            #expect(profile.apiKey.isEmpty)
            #expect(profile.doubaoApiKey.isEmpty)
            #expect(profile.doubaoAccessToken.isEmpty)
            if vendor == .local {
                #expect(profile.kind == .localSenseVoice)
                #expect(profile.model == LocalASRModelID.senseVoiceSmall)
                #expect(profile.isReady(localAssetCheck: { _ in false }) == false)
                #expect(profile.isReady(localAssetCheck: { _ in true }) == true)
            } else {
                #expect(!profile.hasValidCredentials)
            }
            #expect(profile.baseURL == meta.defaultBaseURL)
            if meta.defaultKind != .doubaoStreaming {
                #expect(profile.model == (meta.recommendedModels.first?.modelID ?? ""))
            }
        }

        for preset in LLMPreset.allCases {
            let meta = ProviderCatalog.meta(for: preset)
            let profile = ProviderCatalog.defaultLLMProfile(for: preset)
            #expect(profile.preset == preset)
            #expect(profile.apiKey.isEmpty)
            #expect(!profile.hasValidCredentials)
            #expect(profile.baseURL == meta.defaultBaseURL)
            #expect(profile.thinkingMode == .auto)
            #expect(profile.model == (meta.recommendedModels.first?.modelID ?? ""))
        }
    }

    @Test func endpointURLNormalizationForAnthropicDeepSeekAndModels() {
        #expect(HTTPASRClient.deepseekASRURL(from: "https://api.deepseek.com/v1")?.absoluteString == "https://api.deepseek.com/v1/tools/asr")
        #expect(HTTPASRClient.deepseekASRURL(from: "https://api.deepseek.com/v1/tools/asr/")?.absoluteString == "https://api.deepseek.com/v1/tools/asr")

        #expect(LLMCorrector.anthropicMessagesURL(from: "https://api.anthropic.com/v1")?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(LLMCorrector.anthropicMessagesURL(from: "https://api.anthropic.com/v1/messages/")?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(LLMCorrector.isAnthropicRequest(preset: .custom, baseURL: "https://api.anthropic.com/v1") == true)
        #expect(LLMCorrector.isAnthropicRequest(preset: .custom, baseURL: "https://api.openai.com/v1") == false)

        #expect(LLMCorrector.modelsListURL(from: "https://api.openai.com/v1")?.absoluteString == "https://api.openai.com/v1/models")
        #expect(LLMCorrector.modelsListURL(from: "https://ws-demo.cn-beijing.maas.aliyuncs.com/compatible-mode/v1/chat/completions")?.absoluteString == "https://ws-demo.cn-beijing.maas.aliyuncs.com/compatible-mode/v1/models")
        #expect(LLMCorrector.modelsListURL(from: "https://api.anthropic.com/v1/messages")?.absoluteString == "https://api.anthropic.com/v1/models")
    }

    @Test func legacyV2ASRProfileWithoutVendorFieldInfersVendor() throws {
        let json = """
        {
          "name": "老版本百炼 ASR",
          "enabled": true,
          "kind": "bailianMultimodal",
          "baseURL": "https://dashscope.aliyuncs.com/compatible-mode/v1",
          "model": "qwen-audio-3.1-asr-flash",
          "apiKey": "dummy-key",
          "timeoutSeconds": 15
        }
        """
        let decoded = try JSONDecoder().decode(ASRProfile.self, from: Data(json.utf8))
        #expect(decoded.vendor == .bailian)
        #expect(decoded.apiKey == "dummy-key")
    }

    @Test func allPresetsDefaultToAutoAndResolveModelAwareStrategies() {
        for preset in LLMPreset.allCases {
            #expect(preset.defaultThinkingMode == .auto)
        }
        for meta in ProviderCatalog.llmVendors {
            #expect(meta.defaultThinkingMode == .auto)
        }
        #expect(ProviderCatalog.meta(for: LLMPreset.deepseek).recommendedModels.first?.modelID == "deepseek-flash")

        let auto = LLMThinkingMode.auto
        #expect(auto.resolvedStrategy(preset: .deepseek, model: "deepseek-flash", baseURL: LLMPreset.deepseek.defaultBaseURL) == .thinkingDisabled)
        #expect(auto.resolvedStrategy(preset: .deepseek, model: "deepseek-chat", baseURL: LLMPreset.deepseek.defaultBaseURL) == .thinkingDisabled)
        #expect(auto.resolvedStrategy(preset: .bailian, model: "qwen3.8-flash", baseURL: LLMPreset.bailian.defaultBaseURL) == .reasoningEffortNone)
        #expect(auto.resolvedStrategy(preset: .bailian, model: "deepseek-v4.1-flash", baseURL: LLMPreset.bailian.defaultBaseURL) == .enableThinkingFalse)
        #expect(auto.resolvedStrategy(preset: .bailian, model: "qwen2.5-7b-instruct", baseURL: LLMPreset.bailian.defaultBaseURL) == .none)
        #expect(auto.resolvedStrategy(preset: .volcArk, model: "deepseek-v4-1-flash-261214", baseURL: LLMPreset.volcArk.defaultBaseURL) == .reasoningEffortNone)
        #expect(auto.resolvedStrategy(preset: .custom, model: "glm-5.3-flash", baseURL: "https://open.bigmodel.cn/api/paas/v4") == .reasoningEffortLow)
        #expect(auto.resolvedStrategy(preset: .custom, model: "glm-4.5-flash", baseURL: "https://open.bigmodel.cn/api/paas/v4") == .thinkingDisabled)
        #expect(auto.resolvedStrategy(preset: .custom, model: "glm-4-flash", baseURL: "https://open.bigmodel.cn/api/paas/v4") == .none)
        #expect(auto.resolvedStrategy(preset: .custom, model: "kimi-k3.1-pro", baseURL: "https://api.moonshot.cn/v1") == .reasoningEffortLow)
        #expect(auto.resolvedStrategy(preset: .custom, model: "kimi-k2.6", baseURL: "https://api.moonshot.cn/v1") == .thinkingDisabled)
        #expect(auto.resolvedStrategy(preset: .custom, model: "deepseek-ai/DeepSeek-V4-Flash", baseURL: "https://api.siliconflow.cn/v1") == .enableThinkingFalse)
        #expect(auto.resolvedStrategy(preset: .custom, model: "Qwen/Qwen2.5-7B-Instruct", baseURL: "https://api.siliconflow.cn/v1") == .none)
        #expect(auto.resolvedStrategy(preset: .custom, model: "gpt-5.4-mini", baseURL: "https://api.openai.com/v1") == .reasoningEffortNone)
        #expect(auto.resolvedStrategy(preset: .custom, model: "gpt-5.6-luna", baseURL: "https://api.openai.com/v1") == .reasoningEffortNone)
        #expect(auto.resolvedStrategy(preset: .custom, model: "gpt-4o-mini", baseURL: "https://api.openai.com/v1") == .none)
        #expect(auto.resolvedStrategy(preset: .custom, model: "o3-mini", baseURL: "https://api.openai.com/v1") == .reasoningEffortLow)
        #expect(auto.resolvedStrategy(preset: .custom, model: "gemini-3.8-flash", baseURL: "https://generativelanguage.googleapis.com/v1beta/openai") == .reasoningEffortLow)
        #expect(auto.resolvedStrategy(preset: .custom, model: "gemini-2.5-flash-lite", baseURL: "https://generativelanguage.googleapis.com/v1beta/openai") == .reasoningEffortNone)
        #expect(auto.resolvedStrategy(preset: .custom, model: "gemini-2.5-pro", baseURL: "https://generativelanguage.googleapis.com/v1beta/openai") == .reasoningEffortLow)
        #expect(auto.resolvedStrategy(preset: .custom, model: "claude-haiku-5-5", baseURL: "https://api.anthropic.com/v1") == .anthropicEffortLow)
        #expect(auto.resolvedStrategy(preset: .custom, model: "claude-sonnet-5-5", baseURL: "https://api.anthropic.com/v1") == .anthropicBetweenToolsLow)
        #expect(auto.resolvedStrategy(preset: .custom, model: "claude-3-5-sonnet-latest", baseURL: "https://api.anthropic.com/v1") == .none)
        #expect(auto.resolvedStrategy(preset: .custom, model: "grok-4.7", baseURL: "https://api.x.ai/v1") == .reasoningEffortLow)
        #expect(auto.resolvedStrategy(preset: .custom, model: "grok-4-fast-non-reasoning", baseURL: "https://api.x.ai/v1") == .none)
        #expect(auto.resolvedStrategy(preset: .custom, model: "llama-3.1-8b-instant", baseURL: "https://api.groq.com/openai/v1") == .none)
        #expect(auto.resolvedStrategy(preset: .custom, model: "qwen/qwen3.8-27b", baseURL: "https://api.groq.com/openai/v1") == .reasoningEffortNone)
        #expect(auto.resolvedStrategy(preset: .custom, model: "google/gemini-2.5-flash-lite", baseURL: "https://openrouter.ai/api/v1") == .reasoningEffortNone)
        #expect(auto.resolvedStrategy(preset: .custom, model: "zhipu/glm-5.3-flash", baseURL: "https://openrouter.ai/api/v1") == .reasoningEffortLow)
        #expect(auto.resolvedStrategy(preset: .custom, model: "openai/gpt-4o-mini", baseURL: "https://openrouter.ai/api/v1") == .none)
        #expect(auto.resolvedStrategy(preset: .custom, model: "deepseek-flash", baseURL: "https://relay.example.com/v1") == .thinkingDisabled)
        #expect(auto.resolvedStrategy(preset: .custom, model: "gemini-3.8-flash", baseURL: "https://relay.example.com/v1") == .reasoningEffortLow)
        #expect(auto.resolvedStrategy(preset: .custom, model: "gpt-4o-mini", baseURL: "https://relay.example.com/v1") == .none)

        // Manual overrides remain respected (and map cleanly for Anthropic)
        #expect(LLMThinkingMode.none.resolvedStrategy(preset: .deepseek, model: "deepseek-flash", baseURL: LLMPreset.deepseek.defaultBaseURL) == .none)
        #expect(LLMThinkingMode.reasoningEffortNone.resolvedStrategy(preset: .custom, model: "claude-haiku-5-5", baseURL: "https://api.anthropic.com/v1") == .anthropicEffortLow)
    }

    /// Only Alibaba Cloud, ByteDance and DeepSeek are maintained, plus offline and custom.
    @Test func onlyMaintainedVendorsAreOffered() {
        #expect(ProviderCatalog.asrVendors.map(\.vendor) == [.local, .volcengine, .bailian, .deepseek, .custom])
        #expect(ProviderCatalog.llmVendors.map(\.preset) == [.bailian, .volcArk, .deepseek, .custom])
        #expect(!ProviderCatalog.meta(for: LLMPreset.deepseek).recommendedModels.contains { $0.modelID == "deepseek-chat" })
    }

    /// Profiles saved for a vendor that is no longer listed must keep their URL, key and model.
    @Test func profilesOfRemovedVendorsBecomeCustomAndKeepTheirSettings() throws {
        let llm = #"{"id":"00000000-0000-0000-0000-000000000001","enabled":true,"name":"旧","preset":"openai","baseURL":"https://api.openai.com/v1","apiKey":"k","model":"gpt-5.4-mini","thinkingMode":"auto","timeoutSeconds":6}"#
        let decodedLLM = try JSONDecoder().decode(LLMProfile.self, from: Data(llm.utf8))
        #expect(decodedLLM.preset == .custom)
        #expect(decodedLLM.baseURL == "https://api.openai.com/v1")
        #expect(decodedLLM.apiKey == "k")
        #expect(decodedLLM.model == "gpt-5.4-mini")

        let asr = #"{"id":"00000000-0000-0000-0000-000000000002","enabled":true,"name":"旧","vendor":"groq","kind":"openAIWhisper","baseURL":"https://api.groq.com/openai/v1","apiKey":"k","model":"whisper-large-v3"}"#
        let decodedASR = try JSONDecoder().decode(ASRProfile.self, from: Data(asr.utf8))
        #expect(decodedASR.vendor == .custom)
        #expect(decodedASR.kind == .openAIWhisper)
        #expect(decodedASR.model == "whisper-large-v3")
    }

    @Test func presetDefaultModelMatchesFirstRecommendation() {
        for preset in LLMPreset.allCases where preset != .custom {
            #expect(preset.defaultModel == ProviderCatalog.meta(for: preset).recommendedModels.first?.modelID)
        }
        #expect(ASRProfile.bailianDefault().model == ProviderCatalog.meta(for: ASRVendor.bailian).recommendedModels.first?.modelID)
    }

    @Test func recommendedVendorsMarkedCorrectly() {
        #expect(ProviderCatalog.asrVendors.filter(\.isRecommended).map(\.vendor) == [.volcengine, .bailian])
        #expect(ProviderCatalog.llmVendors.filter(\.isRecommended).map(\.preset) == [.bailian, .volcArk, .deepseek])
    }
}
