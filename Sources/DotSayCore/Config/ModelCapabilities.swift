import Foundation

public enum ASRTransport: String, Codable, Sendable { case doubaoWS, bailianRealtimeWS, bailianInferenceWS, bailianNativeHTTP, bailianCompatibleHTTP, deepseekHTTP, openAIWhisperHTTP
    public var isStreaming: Bool { switch self { case .doubaoWS, .bailianRealtimeWS, .bailianInferenceWS: true; default: false } }
}
public struct BailianResolvedEndpoint: Equatable, Sendable { public let transport: ASRTransport; public let url: URL; public init(transport: ASRTransport, url: URL) { self.transport = transport; self.url = url } }
public enum BailianEndpointResolver {
    public static func resolve(baseURL: String, model: String) -> BailianResolvedEndpoint? {
        let raw = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = raw.isEmpty ? "https://dashscope.aliyuncs.com" : raw
        guard var components = URLComponents(string: candidate), let host = components.host, host.hasSuffix("aliyuncs.com") else { return nil }
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let transport: ASRTransport; let path: String
        if model.hasPrefix("qwen3-asr-flash-realtime") { transport = .bailianRealtimeWS; path = "/api-ws/v1/realtime"; components.queryItems = [URLQueryItem(name: "model", value: model)] }
        else if (model.hasPrefix("qwen-audio-") && model.contains("-streaming")) || model.hasPrefix("fun-asr-realtime") || model.hasPrefix("paraformer-realtime") { transport = .bailianInferenceWS; path = "/api-ws/v1/inference"; components.queryItems = nil }
        else if model.hasPrefix("qwen-audio-") || model.hasPrefix("fun-asr-flash-") { transport = .bailianNativeHTTP; path = "/api/v1/services/aigc/multimodal-generation/generation"; components.queryItems = nil }
        else { transport = .bailianCompatibleHTTP; path = "/compatible-mode/v1/chat/completions"; components.queryItems = nil }
        components.scheme = transport.isStreaming ? "wss" : "https"; components.path = path
        guard let url = components.url else { return nil }; return BailianResolvedEndpoint(transport: transport, url: url)
    }
}
public enum CredentialScope: String, Sendable { case bailian, deepseek, volcSpeech, volcArk, custom }
public enum ModelCapabilities {
    public static func credentialScope(asrVendor: ASRVendor) -> CredentialScope { switch asrVendor { case .bailian: .bailian; case .deepseek: .deepseek; case .volcengine: .volcSpeech; default: .custom } }
    public static func credentialScope(llmPreset: LLMPreset) -> CredentialScope { switch llmPreset { case .bailian: .bailian; case .deepseek: .deepseek; case .volcArk: .volcArk; default: .custom } }
}

public enum CredentialReuseHelper {
    public static func prefillASR(_ target: ASRProfile, from source: ASRProfile) -> ASRProfile {
        var result = target
        switch ModelCapabilities.credentialScope(asrVendor: target.vendor) {
        case .bailian, .deepseek, .custom:
            result.apiKey = source.apiKey
            if !source.baseURL.isEmpty { result.baseURL = source.baseURL }
        case .volcSpeech:
            result.doubaoAuthMode = source.doubaoAuthMode
            result.doubaoApiKey = source.doubaoApiKey
            result.doubaoAppId = source.doubaoAppId
            result.doubaoAccessToken = source.doubaoAccessToken
        case .volcArk:
            break
        }
        return result
    }
}
