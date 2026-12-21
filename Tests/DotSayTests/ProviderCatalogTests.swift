import Foundation
import Testing
@testable import DotSayCore

@Suite("ProviderCatalogAndReuse")
struct ProviderCatalogTests {
    @Test func curatedCloudVendorsRegisteredAndNoLocalModels() {
        #expect(ASRVendor.allCases.count == 7)
        #expect(LLMPreset.allCases.count == 13)
        #expect(ASRVendor.allCases.contains(.deepseek))
        #expect(LLMPreset.allCases.contains(.kimi))
        #expect(LLMPreset.allCases.contains(.siliconflow))
        #expect(LLMPreset.allCases.contains(.xai))
        #expect(ASRVendor.allCases.contains(.siliconflow))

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

    @Test func reusesSameVendorCredentialsAndCrossReusesCloudPairs() {
        var bailianLLM = LLMProfile.bailianDefault(name: "百炼主力")
        bailianLLM.baseURL = "https://ws-example.cn-beijing.maas.aliyuncs.com/compatible-mode/v1"
        bailianLLM.apiKey = "dummy-bailian-key"

        var arkLLM = LLMProfile.volcArkDefault(name: "方舟主力")
        arkLLM.apiKey = "dummy-ark-key"

        var dsLLM = LLMProfile(
            name: "DeepSeek 官方",
            preset: .deepseek,
            baseURL: "https://api.deepseek.com/v1",
            apiKey: "dummy-ds-key",
            model: "deepseek-flash",
            thinkingMode: .none
        )
        dsLLM.enabled = true

        var doubaoASR = ASRProfile.doubaoDefault(name: "豆包主力")
        doubaoASR.doubaoApiKey = "dummy-doubao-speech-key"

        var sfASR = ASRProfile(
            name: "硅基听写",
            vendor: .siliconflow,
            kind: .openAIWhisper,
            baseURL: "https://api.siliconflow.cn/v1",
            model: "FunAudioLLM/SenseVoiceSmall",
            apiKey: "dummy-sf-key"
        )
        sfASR.enabled = true

        let cfg = AppConfig(
            asrProfiles: [doubaoASR, sfASR],
            llmPipeline: LLMPipelineConfig(enabled: true, systemPrompt: "p", profiles: [bailianLLM, arkLLM, dsLLM])
        )

        let arkReuse = CredentialReuseHelper.prefilledLLMProfile(for: .volcArk, from: cfg)
        #expect(arkReuse.reusedFrom == "方舟主力")
        #expect(arkReuse.profile.apiKey == "dummy-ark-key")

        let doubaoReuse = CredentialReuseHelper.prefilledASRProfile(for: .volcengine, from: cfg)
        #expect(doubaoReuse.reusedFrom == "豆包主力")
        #expect(doubaoReuse.profile.doubaoApiKey == "dummy-doubao-speech-key")

        let bailianASRReuse = CredentialReuseHelper.prefilledASRProfile(for: .bailian, from: cfg)
        #expect(bailianASRReuse.reusedFrom == "百炼主力")
        #expect(bailianASRReuse.profile.apiKey == "dummy-bailian-key")
        #expect(bailianASRReuse.profile.baseURL == "https://ws-example.cn-beijing.maas.aliyuncs.com/compatible-mode/v1")

        let dsASRReuse = CredentialReuseHelper.prefilledASRProfile(for: .deepseek, from: cfg)
        #expect(dsASRReuse.reusedFrom == "DeepSeek 官方")
        #expect(dsASRReuse.profile.apiKey == "dummy-ds-key")

        let sfLLMReuse = CredentialReuseHelper.prefilledLLMProfile(for: .siliconflow, from: cfg)
        #expect(sfLLMReuse.reusedFrom == "硅基听写")
        #expect(sfLLMReuse.profile.apiKey == "dummy-sf-key")

        let groqReuse = CredentialReuseHelper.prefilledLLMProfile(for: .groq, from: cfg)
        #expect(groqReuse.reusedFrom == nil)
        #expect(groqReuse.profile.apiKey.isEmpty)
    }

    @Test func endpointURLNormalizationForAnthropicDeepSeekAndModels() {
        #expect(HTTPASRClient.deepseekASRURL(from: "https://api.deepseek.com/v1")?.absoluteString == "https://api.deepseek.com/v1/tools/asr")
        #expect(HTTPASRClient.deepseekASRURL(from: "https://api.deepseek.com/v1/tools/asr/")?.absoluteString == "https://api.deepseek.com/v1/tools/asr")

        #expect(LLMCorrector.anthropicMessagesURL(from: "https://api.anthropic.com/v1")?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(LLMCorrector.anthropicMessagesURL(from: "https://api.anthropic.com/v1/messages/")?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(LLMCorrector.isAnthropicRequest(preset: .claude, baseURL: "https://proxy.example.com/v1") == true)
        #expect(LLMCorrector.isAnthropicRequest(preset: .custom, baseURL: "https://api.anthropic.com/v1") == true)
        #expect(LLMCorrector.isAnthropicRequest(preset: .openai, baseURL: "https://api.openai.com/v1") == false)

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
        #expect(LLMPreset.openai.defaultModel == "gpt-5.4-mini")
        #expect(ProviderCatalog.meta(for: LLMPreset.openai).recommendedModels.first?.modelID == "gpt-5.4-mini")
        #expect(ProviderCatalog.meta(for: LLMPreset.deepseek).recommendedModels.first?.modelID == "deepseek-flash")
        #expect(ProviderCatalog.meta(for: LLMPreset.kimi).recommendedModels.first?.modelID == "kimi-k3.1-pro")
        #expect(ProviderCatalog.meta(for: LLMPreset.kimi).recommendedModels.contains { $0.modelID == "kimi-k3.1-pro-highspeed" })

        let auto = LLMThinkingMode.auto
        #expect(auto.resolvedStrategy(preset: .deepseek, model: "deepseek-flash", baseURL: LLMPreset.deepseek.defaultBaseURL) == .thinkingDisabled)
        #expect(auto.resolvedStrategy(preset: .deepseek, model: "deepseek-chat", baseURL: LLMPreset.deepseek.defaultBaseURL) == .thinkingDisabled)
        #expect(auto.resolvedStrategy(preset: .bailian, model: "qwen3.8-flash", baseURL: LLMPreset.bailian.defaultBaseURL) == .reasoningEffortNone)
        #expect(auto.resolvedStrategy(preset: .bailian, model: "deepseek-v4.1-flash", baseURL: LLMPreset.bailian.defaultBaseURL) == .enableThinkingFalse)
        #expect(auto.resolvedStrategy(preset: .bailian, model: "qwen2.5-7b-instruct", baseURL: LLMPreset.bailian.defaultBaseURL) == .none)
        #expect(auto.resolvedStrategy(preset: .volcArk, model: "deepseek-v4-1-flash-261214", baseURL: LLMPreset.volcArk.defaultBaseURL) == .reasoningEffortNone)
        #expect(auto.resolvedStrategy(preset: .zhipu, model: "glm-5.3-flash", baseURL: LLMPreset.zhipu.defaultBaseURL) == .reasoningEffortLow)
        #expect(auto.resolvedStrategy(preset: .zhipu, model: "glm-4.5-flash", baseURL: LLMPreset.zhipu.defaultBaseURL) == .thinkingDisabled)
        #expect(auto.resolvedStrategy(preset: .zhipu, model: "glm-4-flash", baseURL: LLMPreset.zhipu.defaultBaseURL) == .none)
        #expect(auto.resolvedStrategy(preset: .kimi, model: "kimi-k3.1-pro", baseURL: LLMPreset.kimi.defaultBaseURL) == .reasoningEffortLow)
        #expect(auto.resolvedStrategy(preset: .kimi, model: "kimi-k2.6", baseURL: LLMPreset.kimi.defaultBaseURL) == .thinkingDisabled)
        #expect(auto.resolvedStrategy(preset: .siliconflow, model: "deepseek-ai/DeepSeek-V4-Flash", baseURL: LLMPreset.siliconflow.defaultBaseURL) == .enableThinkingFalse)
        #expect(auto.resolvedStrategy(preset: .siliconflow, model: "Qwen/Qwen2.5-7B-Instruct", baseURL: LLMPreset.siliconflow.defaultBaseURL) == .none)
        #expect(auto.resolvedStrategy(preset: .openai, model: "gpt-5.4-mini", baseURL: LLMPreset.openai.defaultBaseURL) == .reasoningEffortNone)
        #expect(auto.resolvedStrategy(preset: .openai, model: "gpt-5.6-luna", baseURL: LLMPreset.openai.defaultBaseURL) == .reasoningEffortNone)
        #expect(auto.resolvedStrategy(preset: .openai, model: "gpt-4o-mini", baseURL: LLMPreset.openai.defaultBaseURL) == .none)
        #expect(auto.resolvedStrategy(preset: .openai, model: "o3-mini", baseURL: LLMPreset.openai.defaultBaseURL) == .reasoningEffortLow)
        #expect(auto.resolvedStrategy(preset: .gemini, model: "gemini-3.8-flash", baseURL: LLMPreset.gemini.defaultBaseURL) == .reasoningEffortLow)
        #expect(auto.resolvedStrategy(preset: .gemini, model: "gemini-2.5-flash-lite", baseURL: LLMPreset.gemini.defaultBaseURL) == .reasoningEffortNone)
        #expect(auto.resolvedStrategy(preset: .gemini, model: "gemini-2.5-pro", baseURL: LLMPreset.gemini.defaultBaseURL) == .reasoningEffortLow)
        #expect(auto.resolvedStrategy(preset: .claude, model: "claude-haiku-5-5", baseURL: LLMPreset.claude.defaultBaseURL) == .anthropicEffortLow)
        #expect(auto.resolvedStrategy(preset: .claude, model: "claude-sonnet-5-5", baseURL: LLMPreset.claude.defaultBaseURL) == .anthropicBetweenToolsLow)
        #expect(auto.resolvedStrategy(preset: .claude, model: "claude-3-5-sonnet-latest", baseURL: LLMPreset.claude.defaultBaseURL) == .none)
        #expect(auto.resolvedStrategy(preset: .xai, model: "grok-4.7", baseURL: LLMPreset.xai.defaultBaseURL) == .reasoningEffortLow)
        #expect(auto.resolvedStrategy(preset: .xai, model: "grok-4-fast-non-reasoning", baseURL: LLMPreset.xai.defaultBaseURL) == .none)
        #expect(auto.resolvedStrategy(preset: .groq, model: "llama-3.1-8b-instant", baseURL: LLMPreset.groq.defaultBaseURL) == .none)
        #expect(auto.resolvedStrategy(preset: .groq, model: "qwen/qwen3.8-27b", baseURL: LLMPreset.groq.defaultBaseURL) == .reasoningEffortNone)
        #expect(auto.resolvedStrategy(preset: .openrouter, model: "google/gemini-2.5-flash-lite", baseURL: LLMPreset.openrouter.defaultBaseURL) == .reasoningEffortNone)
        #expect(auto.resolvedStrategy(preset: .openrouter, model: "zhipu/glm-5.3-flash", baseURL: LLMPreset.openrouter.defaultBaseURL) == .reasoningEffortLow)
        #expect(auto.resolvedStrategy(preset: .openrouter, model: "openai/gpt-4o-mini", baseURL: LLMPreset.openrouter.defaultBaseURL) == .none)
        #expect(auto.resolvedStrategy(preset: .custom, model: "deepseek-flash", baseURL: "https://relay.example.com/v1") == .thinkingDisabled)
        #expect(auto.resolvedStrategy(preset: .custom, model: "gemini-3.8-flash", baseURL: "https://relay.example.com/v1") == .reasoningEffortLow)
        #expect(auto.resolvedStrategy(preset: .custom, model: "gpt-4o-mini", baseURL: "https://relay.example.com/v1") == .none)

        // Manual overrides remain respected (and map cleanly for Anthropic)
        #expect(LLMThinkingMode.none.resolvedStrategy(preset: .deepseek, model: "deepseek-flash", baseURL: LLMPreset.deepseek.defaultBaseURL) == .none)
        #expect(LLMThinkingMode.reasoningEffortNone.resolvedStrategy(preset: .claude, model: "claude-haiku-5-5", baseURL: LLMPreset.claude.defaultBaseURL) == .anthropicEffortLow)
    }
}
