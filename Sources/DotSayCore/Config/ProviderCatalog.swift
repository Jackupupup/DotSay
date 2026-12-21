import Foundation

public enum VendorRegionGroup: String, CaseIterable, Identifiable, Sendable {
    case domestic = "国内主流"
    case global = "海外主流"
    case custom = "自定义"

    public var id: String { rawValue }
}

public struct PresetModelOption: Identifiable, Equatable, Sendable {
    public let id: String
    public let modelID: String
    public let displayName: String
    public let badge: String?
    public let doubaoEndpoint: String?

    public init(
        modelID: String,
        displayName: String,
        badge: String? = nil,
        doubaoEndpoint: String? = nil
    ) {
        self.id = "\(modelID)|\(doubaoEndpoint ?? "")"
        self.modelID = modelID
        self.displayName = displayName
        self.badge = badge
        self.doubaoEndpoint = doubaoEndpoint
    }
}

public struct ASRVendorMeta: Identifiable, Equatable, Sendable {
    public var id: String { vendor.rawValue }
    public let vendor: ASRVendor
    public let group: VendorRegionGroup
    public let title: String
    public let shortBadge: String
    public let subtitle: String
    public let sfSymbol: String
    public let defaultKind: ASRProviderKind
    public let defaultBaseURL: String
    public let hint: String
    public let recommendedModels: [PresetModelOption]
}

public struct LLMVendorMeta: Identifiable, Equatable, Sendable {
    public var id: String { preset.rawValue }
    public let preset: LLMPreset
    public let group: VendorRegionGroup
    public let title: String
    public let shortBadge: String
    public let subtitle: String
    public let sfSymbol: String
    public let defaultBaseURL: String
    public let defaultThinkingMode: LLMThinkingMode
    public let hint: String
    public let recommendedModels: [PresetModelOption]
    public let isAnthropicNative: Bool

    public init(
        preset: LLMPreset,
        group: VendorRegionGroup,
        title: String,
        shortBadge: String,
        subtitle: String,
        sfSymbol: String,
        defaultBaseURL: String,
        defaultThinkingMode: LLMThinkingMode,
        hint: String,
        recommendedModels: [PresetModelOption],
        isAnthropicNative: Bool = false
    ) {
        self.preset = preset
        self.group = group
        self.title = title
        self.shortBadge = shortBadge
        self.subtitle = subtitle
        self.sfSymbol = sfSymbol
        self.defaultBaseURL = defaultBaseURL
        self.defaultThinkingMode = defaultThinkingMode
        self.hint = hint
        self.recommendedModels = recommendedModels
        self.isAnthropicNative = isAnthropicNative
    }
}

public enum ProviderCatalog {
    public static let asrVendors: [ASRVendorMeta] = [
        // 国内主流
        ASRVendorMeta(
            vendor: .volcengine,
            group: .domestic,
            title: "火山引擎（豆包语音）",
            shortBadge: "火山引擎",
            subtitle: "真流式 · 中英混排极佳",
            sfSymbol: "flame.fill",
            defaultKind: .doubaoStreaming,
            defaultBaseURL: "",
            hint: "",
            recommendedModels: [
                PresetModelOption(modelID: "volc.seedasr.sauc.duration", displayName: "豆包流式语音识别 2.0", badge: "推荐"),
                PresetModelOption(modelID: "volc.bigasr.sauc.duration", displayName: "豆包流式语音识别 1.0")
            ]
        ),
        ASRVendorMeta(
            vendor: .bailian,
            group: .domestic,
            title: "阿里云百炼（通义千问）",
            shortBadge: "阿里云百炼",
            subtitle: "通义千问 ASR · 备用首选",
            sfSymbol: "cloud.fill",
            defaultKind: .bailianMultimodal,
            defaultBaseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1",
            hint: "",
            recommendedModels: [
                PresetModelOption(modelID: "qwen3-asr-flash", displayName: "Qwen3-ASR-Flash", badge: "推荐")
            ]
        ),
        ASRVendorMeta(
            vendor: .deepseek,
            group: .domestic,
            title: "DeepSeek 官方语音",
            shortBadge: "DeepSeek",
            subtitle: "deepseek-asr · 多语自动检测",
            sfSymbol: "cpu",
            defaultKind: .deepseekASR,
            defaultBaseURL: "https://api.deepseek.com/v1",
            hint: "",
            recommendedModels: [
                PresetModelOption(modelID: "deepseek-asr", displayName: "DeepSeek ASR", badge: "推荐")
            ]
        ),
        ASRVendorMeta(
            vendor: .siliconflow,
            group: .domestic,
            title: "硅基流动",
            shortBadge: "硅基流动",
            subtitle: "SenseVoice · 国内直连",
            sfSymbol: "waveform.badge.mic",
            defaultKind: .openAIWhisper,
            defaultBaseURL: "https://api.siliconflow.cn/v1",
            hint: "",
            recommendedModels: [
                PresetModelOption(modelID: "FunAudioLLM/SenseVoiceSmall", displayName: "SenseVoice Small", badge: "推荐"),
                PresetModelOption(modelID: "TeleAI/TeleSpeechASR", displayName: "TeleSpeech ASR")
            ]
        ),
        // 海外主流
        ASRVendorMeta(
            vendor: .openai,
            group: .global,
            title: "OpenAI",
            shortBadge: "OpenAI",
            subtitle: "Whisper / GPT-4o 转写",
            sfSymbol: "sparkles",
            defaultKind: .openAIWhisper,
            defaultBaseURL: "https://api.openai.com/v1",
            hint: "",
            recommendedModels: [
                PresetModelOption(modelID: "gpt-4o-mini-transcribe", displayName: "GPT-4o Mini Transcribe", badge: "推荐"),
                PresetModelOption(modelID: "gpt-4o-transcribe", displayName: "GPT-4o Transcribe"),
                PresetModelOption(modelID: "whisper-1", displayName: "Whisper-1")
            ]
        ),
        ASRVendorMeta(
            vendor: .groq,
            group: .global,
            title: "Groq",
            shortBadge: "Groq",
            subtitle: "海外超低延迟 Whisper",
            sfSymbol: "bolt.fill",
            defaultKind: .openAIWhisper,
            defaultBaseURL: "https://api.groq.com/openai/v1",
            hint: "",
            recommendedModels: [
                PresetModelOption(modelID: "whisper-large-v3-turbo", displayName: "Whisper v3 Turbo", badge: "推荐"),
                PresetModelOption(modelID: "whisper-large-v3", displayName: "Whisper Large v3")
            ]
        ),
        // 自定义
        ASRVendorMeta(
            vendor: .custom,
            group: .custom,
            title: "自定义云端 API",
            shortBadge: "自定义",
            subtitle: "第三方兼容 / 中转接口",
            sfSymbol: "slider.horizontal.3",
            defaultKind: .openAIWhisper,
            defaultBaseURL: "",
            hint: "填入兼容接口地址、API Key 与模型 ID。",
            recommendedModels: []
        )
    ]

    public static let llmVendors: [LLMVendorMeta] = [
        // 国内主流
        LLMVendorMeta(
            preset: .bailian,
            group: .domestic,
            title: "阿里云百炼（通义千问）",
            shortBadge: "阿里云百炼",
            subtitle: "通义千问 Qwen3.8 · 首选",
            sfSymbol: "cloud.fill",
            defaultBaseURL: LLMPreset.bailian.defaultBaseURL,
            defaultThinkingMode: .auto,
            hint: "",
            recommendedModels: [
                PresetModelOption(modelID: "qwen3.8-flash", displayName: "Qwen3.8-Flash", badge: "推荐"),
                PresetModelOption(modelID: "deepseek-v4.1-flash", displayName: "DeepSeek-V4.1-Flash")
            ]
        ),
        LLMVendorMeta(
            preset: .volcArk,
            group: .domestic,
            title: "火山引擎（方舟）",
            shortBadge: "火山引擎",
            subtitle: "DeepSeek / Doubao 托管",
            sfSymbol: "flame.fill",
            defaultBaseURL: LLMPreset.volcArk.defaultBaseURL,
            defaultThinkingMode: .auto,
            hint: "",
            recommendedModels: [
                PresetModelOption(modelID: "deepseek-v4-1-flash-261214", displayName: "DeepSeek-V4.1-Flash", badge: "推荐"),
                PresetModelOption(modelID: "doubao-seed-2-2-turbo-261215", displayName: "Doubao-Seed-2.2-Turbo"),
                PresetModelOption(modelID: "doubao-seed-2-1-lite-260915", displayName: "Doubao-Seed-2.1-Lite")
            ]
        ),
        LLMVendorMeta(
            preset: .deepseek,
            group: .domestic,
            title: "DeepSeek",
            shortBadge: "DeepSeek",
            subtitle: "官方直连 API",
            sfSymbol: "cpu",
            defaultBaseURL: LLMPreset.deepseek.defaultBaseURL,
            defaultThinkingMode: .auto,
            hint: "",
            recommendedModels: [
                PresetModelOption(modelID: "deepseek-flash", displayName: "DeepSeek Flash", badge: "推荐"),
                PresetModelOption(modelID: "deepseek-chat", displayName: "DeepSeek Chat"),
                PresetModelOption(modelID: "deepseek-v4-pro", displayName: "DeepSeek V4 Pro")
            ]
        ),
        LLMVendorMeta(
            preset: .zhipu,
            group: .domestic,
            title: "智谱 AI",
            shortBadge: "智谱 AI",
            subtitle: "GLM Flash 系列",
            sfSymbol: "bolt.shield.fill",
            defaultBaseURL: LLMPreset.zhipu.defaultBaseURL,
            defaultThinkingMode: .auto,
            hint: "",
            recommendedModels: [
                PresetModelOption(modelID: "glm-5.3-flash", displayName: "GLM-5.3-Flash", badge: "推荐"),
                PresetModelOption(modelID: "glm-4.5-flash", displayName: "GLM-4.5-Flash")
            ]
        ),
        LLMVendorMeta(
            preset: .kimi,
            group: .domestic,
            title: "Kimi（月之暗面）",
            shortBadge: "Kimi",
            subtitle: "Moonshot 官方 API",
            sfSymbol: "moon.stars.fill",
            defaultBaseURL: LLMPreset.kimi.defaultBaseURL,
            defaultThinkingMode: .auto,
            hint: "",
            recommendedModels: [
                PresetModelOption(modelID: "kimi-k3.1-pro", displayName: "Kimi K3.1 Pro", badge: "推荐"),
                PresetModelOption(modelID: "kimi-k3.1-pro-highspeed", displayName: "Kimi K3.1 Pro Highspeed")
            ]
        ),
        LLMVendorMeta(
            preset: .siliconflow,
            group: .domestic,
            title: "硅基流动",
            shortBadge: "硅基流动",
            subtitle: "国内开源模型聚合",
            sfSymbol: "rectangle.stack.fill",
            defaultBaseURL: LLMPreset.siliconflow.defaultBaseURL,
            defaultThinkingMode: .auto,
            hint: "",
            recommendedModels: [
                PresetModelOption(modelID: "deepseek-ai/DeepSeek-V4-Flash", displayName: "DeepSeek-V4-Flash", badge: "推荐"),
                PresetModelOption(modelID: "Qwen/Qwen2.5-7B-Instruct", displayName: "Qwen2.5-7B-Instruct")
            ]
        ),
        // 海外主流
        LLMVendorMeta(
            preset: .openai,
            group: .global,
            title: "OpenAI",
            shortBadge: "OpenAI",
            subtitle: "GPT-5 / 4o-mini",
            sfSymbol: "sparkles",
            defaultBaseURL: LLMPreset.openai.defaultBaseURL,
            defaultThinkingMode: .auto,
            hint: "",
            recommendedModels: [
                PresetModelOption(modelID: "gpt-5.4-mini", displayName: "GPT-5.4 Mini", badge: "推荐"),
                PresetModelOption(modelID: "gpt-5.4-nano", displayName: "GPT-5.4 Nano"),
                PresetModelOption(modelID: "gpt-5.6-luna", displayName: "GPT-5.6 Luna"),
                PresetModelOption(modelID: "gpt-4o-mini", displayName: "GPT-4o Mini")
            ]
        ),
        LLMVendorMeta(
            preset: .gemini,
            group: .global,
            title: "Google Gemini",
            shortBadge: "Gemini",
            subtitle: "OpenAI 兼容端点",
            sfSymbol: "diamond.fill",
            defaultBaseURL: LLMPreset.gemini.defaultBaseURL,
            defaultThinkingMode: .auto,
            hint: "",
            recommendedModels: [
                PresetModelOption(modelID: "gemini-3.8-flash", displayName: "Gemini 3.8 Flash", badge: "推荐"),
                PresetModelOption(modelID: "gemini-flash-lite-latest", displayName: "Gemini Flash-Lite"),
                PresetModelOption(modelID: "gemini-flash-latest", displayName: "Gemini Flash Latest")
            ]
        ),
        LLMVendorMeta(
            preset: .claude,
            group: .global,
            title: "Anthropic Claude",
            shortBadge: "Claude",
            subtitle: "原生 Messages API",
            sfSymbol: "a.circle.fill",
            defaultBaseURL: LLMPreset.claude.defaultBaseURL,
            defaultThinkingMode: .auto,
            hint: "",
            recommendedModels: [
                PresetModelOption(modelID: "claude-haiku-5-5", displayName: "Claude Haiku 5.5", badge: "推荐"),
                PresetModelOption(modelID: "claude-sonnet-5-5", displayName: "Claude Sonnet 5.5")
            ],
            isAnthropicNative: true
        ),
        LLMVendorMeta(
            preset: .xai,
            group: .global,
            title: "xAI（Grok）",
            shortBadge: "xAI",
            subtitle: "Grok 官方 API",
            sfSymbol: "bolt.circle.fill",
            defaultBaseURL: LLMPreset.xai.defaultBaseURL,
            defaultThinkingMode: .auto,
            hint: "",
            recommendedModels: [
                PresetModelOption(modelID: "grok-4.7", displayName: "Grok 4.7", badge: "推荐"),
                PresetModelOption(modelID: "grok-3-mini", displayName: "Grok 3 Mini")
            ]
        ),
        LLMVendorMeta(
            preset: .groq,
            group: .global,
            title: "Groq",
            shortBadge: "Groq",
            subtitle: "海外极速 LPU 推理",
            sfSymbol: "bolt.fill",
            defaultBaseURL: LLMPreset.groq.defaultBaseURL,
            defaultThinkingMode: .auto,
            hint: "",
            recommendedModels: [
                PresetModelOption(modelID: "llama-3.1-8b-instant", displayName: "Llama 3.1 8B Instant", badge: "推荐"),
                PresetModelOption(modelID: "llama-3.3-70b-versatile", displayName: "Llama 3.3 70B")
            ]
        ),
        LLMVendorMeta(
            preset: .openrouter,
            group: .global,
            title: "OpenRouter",
            shortBadge: "OpenRouter",
            subtitle: "多模型统一路由",
            sfSymbol: "arrow.triangle.branch",
            defaultBaseURL: LLMPreset.openrouter.defaultBaseURL,
            defaultThinkingMode: .auto,
            hint: "",
            recommendedModels: [
                PresetModelOption(modelID: "google/gemini-2.5-flash-lite", displayName: "Gemini 2.5 Flash-Lite", badge: "推荐"),
                PresetModelOption(modelID: "openai/gpt-4o-mini", displayName: "GPT-4o Mini")
            ]
        ),
        // 自定义
        LLMVendorMeta(
            preset: .custom,
            group: .custom,
            title: "自定义云端 API",
            shortBadge: "自定义",
            subtitle: "OneAPI / 中转站",
            sfSymbol: "slider.horizontal.3",
            defaultBaseURL: "",
            defaultThinkingMode: .auto,
            hint: "填入 OpenAI 兼容接口地址、API Key 与模型 ID。",
            recommendedModels: []
        )
    ]

    public static func meta(for vendor: ASRVendor) -> ASRVendorMeta {
        asrVendors.first { $0.vendor == vendor } ?? asrVendors[0]
    }

    public static func meta(for preset: LLMPreset) -> LLMVendorMeta {
        llmVendors.first { $0.preset == preset } ?? llmVendors[llmVendors.count - 1]
    }

    public static func groupedASRVendors() -> [(group: VendorRegionGroup, items: [ASRVendorMeta])] {
        VendorRegionGroup.allCases.compactMap { group in
            let items = asrVendors.filter { $0.group == group }
            return items.isEmpty ? nil : (group, items)
        }
    }

    public static func groupedLLMVendors() -> [(group: VendorRegionGroup, items: [LLMVendorMeta])] {
        VendorRegionGroup.allCases.compactMap { group in
            let items = llmVendors.filter { $0.group == group }
            return items.isEmpty ? nil : (group, items)
        }
    }
}

public enum CredentialReuseHelper {
    private static func matchingLLMPreset(for vendor: ASRVendor) -> LLMPreset? {
        switch vendor {
        case .bailian: return .bailian
        case .deepseek: return .deepseek
        case .siliconflow: return .siliconflow
        case .openai: return .openai
        case .groq: return .groq
        case .volcengine, .custom: return nil // Volcengine Speech and Ark use separate API keys
        }
    }

    private static func matchingASRVendor(for preset: LLMPreset) -> ASRVendor? {
        switch preset {
        case .bailian: return .bailian
        case .deepseek: return .deepseek
        case .siliconflow: return .siliconflow
        case .openai: return .openai
        case .groq: return .groq
        case .volcArk, .zhipu, .kimi, .gemini, .claude, .xai, .openrouter, .custom:
            return nil
        }
    }

    public static func hasReusableASRCredentials(for vendor: ASRVendor, in config: AppConfig) -> Bool {
        prefilledASRProfile(for: vendor, from: config).reusedFrom != nil
    }

    public static func hasReusableLLMCredentials(for preset: LLMPreset, in config: AppConfig) -> Bool {
        prefilledLLMProfile(for: preset, from: config).reusedFrom != nil
    }

    public static func prefilledASRProfile(for vendor: ASRVendor, from config: AppConfig) -> (profile: ASRProfile, reusedFrom: String?) {
        let meta = ProviderCatalog.meta(for: vendor)
        let firstModel = meta.recommendedModels.first
        var profile = ASRProfile(
            name: vendor == .volcengine ? "豆包流式 2.0" : (firstModel?.displayName ?? meta.title),
            enabled: true,
            vendor: vendor,
            kind: meta.defaultKind,
            doubaoEndpoint: firstModel?.doubaoEndpoint ?? "wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_async",
            baseURL: meta.defaultBaseURL,
            model: meta.defaultKind == .doubaoStreaming ? "" : (firstModel?.modelID ?? ""),
            timeoutSeconds: 15.0
        )

        if let existing = config.asrProfiles.first(where: { $0.vendor == vendor && $0.hasValidCredentials }) {
            if vendor == .volcengine {
                profile.doubaoAuthMode = existing.doubaoAuthMode
                profile.doubaoApiKey = existing.doubaoApiKey
                profile.doubaoAppId = existing.doubaoAppId
                profile.doubaoAccessToken = existing.doubaoAccessToken
                profile.doubaoResourceId = existing.doubaoResourceId
            } else {
                profile.apiKey = existing.apiKey
                if !existing.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    profile.baseURL = existing.baseURL
                }
            }
            return (profile, existing.name)
        }

        if let preset = matchingLLMPreset(for: vendor),
           let existingLLM = config.llmPipeline.profiles.first(where: { $0.preset == preset && $0.hasValidCredentials }) {
            profile.apiKey = existingLLM.apiKey
            if !existingLLM.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                profile.baseURL = existingLLM.baseURL
            }
            return (profile, existingLLM.name)
        }

        return (profile, nil)
    }

    public static func prefilledLLMProfile(for preset: LLMPreset, from config: AppConfig) -> (profile: LLMProfile, reusedFrom: String?) {
        let meta = ProviderCatalog.meta(for: preset)
        let firstModel = meta.recommendedModels.first
        var profile = LLMProfile(
            name: firstModel?.displayName ?? meta.title,
            enabled: true,
            preset: preset,
            baseURL: meta.defaultBaseURL,
            apiKey: "",
            model: firstModel?.modelID ?? "",
            thinkingMode: meta.defaultThinkingMode,
            timeoutSeconds: 6.0
        )

        if let existing = config.llmPipeline.profiles.first(where: { $0.preset == preset && $0.hasValidCredentials }) {
            profile.apiKey = existing.apiKey
            if !existing.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                profile.baseURL = existing.baseURL
            }
            return (profile, existing.name)
        }

        if let vendor = matchingASRVendor(for: preset),
           let existingASR = config.asrProfiles.first(where: { $0.vendor == vendor && $0.hasValidCredentials && $0.kind != .doubaoStreaming }) {
            profile.apiKey = existingASR.apiKey
            if !existingASR.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                profile.baseURL = existingASR.baseURL
            }
            return (profile, existingASR.name)
        }

        return (profile, nil)
    }
}
