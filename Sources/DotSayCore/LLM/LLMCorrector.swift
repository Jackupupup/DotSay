import Foundation

public enum LLMError: LocalizedError {
    case missingCredentials
    case invalidBaseURL(String)
    case httpError(statusCode: Int, message: String)
    case emptyResponse
    case networkError(String)

    public var errorDescription: String? {
        switch self {
        case .missingCredentials: return "尚未配置 AI 纠错 API 凭据"
        case .invalidBaseURL(let url): return "无效的 Base URL：\(url)"
        case .httpError(let status, let msg):
            let lower = msg.lowercased()
            switch status {
            case 401:
                return "401 密钥无效或无权限"
            case 403:
                if lower.contains("freetieronly") || lower.contains("quota") {
                    return "403 免费额度已用尽"
                }
                return "403 额度已用尽或无权限"
            case 404:
                return "404 模型或接口地址不存在"
            case 429:
                return "429 请求触发限流或额度不足"
            default:
                return "HTTP \(status)：\(msg)"
            }
        case .emptyResponse: return "模型返回空内容"
        case .networkError(let msg): return "网络错误：\(msg)"
        }
    }
}

public struct LLMCorrectionResult: Equatable, Sendable {
    public let text: String
    public let providerName: String?
    public let didFallback: Bool
    public let allFailed: Bool

    public init(text: String, providerName: String?, didFallback: Bool, allFailed: Bool) {
        self.text = text
        self.providerName = providerName
        self.didFallback = didFallback
        self.allFailed = allFailed
    }
}

public final class LLMCorrector {
    private let session: URLSession

    public init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 10
        cfg.timeoutIntervalForResource = 15
        self.session = URLSession(configuration: cfg)
    }

    deinit {
        session.invalidateAndCancel()
    }

    public static func completionsURL(from baseURL: String) -> URL? {
        var trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasSuffix("/chat/completions") {
            return URL(string: trimmed)
        }
        return URL(string: trimmed + "/chat/completions")
    }

    public static func anthropicMessagesURL(from baseURL: String) -> URL? {
        var trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasSuffix("/messages") {
            return URL(string: trimmed)
        }
        return URL(string: trimmed + "/messages")
    }

    public static func modelsListURL(from baseURL: String) -> URL? {
        var trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        if trimmed.hasSuffix("/chat/completions") {
            trimmed = String(trimmed.dropLast("/chat/completions".count))
        } else if trimmed.hasSuffix("/messages") {
            trimmed = String(trimmed.dropLast("/messages".count))
        } else if trimmed.hasSuffix("/audio/transcriptions") {
            trimmed = String(trimmed.dropLast("/audio/transcriptions".count))
        }
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasSuffix("/models") {
            return URL(string: trimmed)
        }
        return URL(string: trimmed + "/models")
    }

    public static func isAnthropicRequest(preset: LLMPreset, baseURL: String) -> Bool {
        if preset == .claude { return true }
        let lower = baseURL.lowercased()
        return lower.contains("api.anthropic.com") && !lower.contains("/chat/completions")
    }

    public static func fetchAvailableModels(
        baseURL: String,
        apiKey: String,
        isAnthropic: Bool = false
    ) async throws -> [String] {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw LLMError.missingCredentials
        }
        guard let url = modelsListURL(from: baseURL) else {
            throw LLMError.invalidBaseURL(baseURL)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 10
        if isAnthropic {
            request.setValue(trimmedKey, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        } else {
            request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 10
        let tempSession = URLSession(configuration: cfg)
        defer { tempSession.invalidateAndCancel() }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await tempSession.data(for: request)
        } catch {
            throw LLMError.networkError(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw LLMError.networkError("无效的响应类型")
        }
        guard (200...299).contains(http.statusCode) else {
            let bodyText = String(data: data, encoding: .utf8) ?? ""
            throw LLMError.httpError(statusCode: http.statusCode, message: String(bodyText.prefix(160)))
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["data"] as? [[String: Any]] else {
            throw LLMError.emptyResponse
        }

        var unique = Set<String>()
        var ids: [String] = []
        for item in list {
            if let id = item["id"] as? String {
                let cleaned = id.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty && unique.insert(cleaned).inserted {
                    ids.append(cleaned)
                }
            }
        }
        return Array(ids.sorted().prefix(200))
    }

    public func correct(
        text: String,
        profile: LLMProfile,
        systemPrompt: String,
        context: ActiveInputContext? = nil
    ) async throws -> String {
        let cfg = LLMConfig(
            enabled: profile.enabled,
            preset: profile.preset,
            baseURL: profile.baseURL,
            apiKey: profile.apiKey,
            model: profile.model,
            thinkingMode: profile.thinkingMode,
            timeoutSeconds: profile.timeoutSeconds,
            systemPrompt: systemPrompt
        )
        return try await correct(text: text, config: cfg, context: context)
    }

    public static func correctWithFailover(
        text: String,
        pipeline: LLMPipelineConfig,
        context: ActiveInputContext? = nil,
        onSwitchingProvider: (@Sendable (String) -> Void)? = nil,
        runner: (String, LLMProfile, String) async throws -> String = { input, profile, prompt in
            let corrector = LLMCorrector()
            return try await corrector.correct(text: input, profile: profile, systemPrompt: prompt)
        }
    ) async -> LLMCorrectionResult {
        guard pipeline.enabled else {
            return LLMCorrectionResult(text: text, providerName: nil, didFallback: false, allFailed: false)
        }

        let candidates = pipeline.profiles.filter { $0.enabled && $0.hasValidCredentials }
        guard !candidates.isEmpty else {
            return LLMCorrectionResult(text: text, providerName: nil, didFallback: false, allFailed: false)
        }

        let userMessage = context?.formatUserMessage(for: text) ?? text
        for (index, profile) in candidates.enumerated() {
            if index > 0 {
                onSwitchingProvider?(profile.name)
            }
            do {
                let output = try await runner(userMessage, profile, pipeline.systemPrompt)
                let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return LLMCorrectionResult(
                        text: trimmed,
                        providerName: profile.name,
                        didFallback: index > 0,
                        allFailed: false
                    )
                }
            } catch {
                NSLog("[DotSay] LLM profile '%@' failed: %@", profile.name, String(describing: error))
            }
        }

        return LLMCorrectionResult(text: text, providerName: nil, didFallback: false, allFailed: true)
    }

    public func correct(
        text: String,
        config: LLMConfig,
        context: ActiveInputContext? = nil
    ) async throws -> String {
        guard config.hasValidCredentials else {
            throw LLMError.missingCredentials
        }

        let userMessage = context?.formatUserMessage(for: text) ?? text

        if Self.isAnthropicRequest(preset: config.preset, baseURL: config.baseURL) {
            return try await correctAnthropic(text: userMessage, config: config)
        }

        guard let url = Self.completionsURL(from: config.baseURL) else {
            throw LLMError.invalidBaseURL(config.baseURL)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = max(2.0, config.timeoutSeconds)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines))", forHTTPHeaderField: "Authorization")

        var payload: [String: Any] = [
            "model": config.model.trimmingCharacters(in: .whitespacesAndNewlines),
            "temperature": 0.1,
            "messages": [
                ["role": "system", "content": config.systemPrompt],
                ["role": "user", "content": userMessage]
            ]
        ]

        switch config.thinkingMode {
        case .reasoningEffortNone:
            payload["reasoning_effort"] = "none"
        case .thinkingDisabled:
            payload["thinking"] = ["type": "disabled"]
        case .none:
            break
        }

        request.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [])

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw LLMError.networkError(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw LLMError.networkError("无效的响应类型")
        }

        guard (200...299).contains(http.statusCode) else {
            let bodyText = String(data: data, encoding: .utf8) ?? ""
            let brief = String(bodyText.prefix(200))
            throw LLMError.httpError(statusCode: http.statusCode, message: brief)
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw LLMError.emptyResponse
        }

        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LLMError.emptyResponse
        }
        return trimmed
    }

    private func correctAnthropic(text: String, config: LLMConfig) async throws -> String {
        guard let url = Self.anthropicMessagesURL(from: config.baseURL) else {
            throw LLMError.invalidBaseURL(config.baseURL)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = max(2.0, config.timeoutSeconds)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")

        let payload: [String: Any] = [
            "model": config.model.trimmingCharacters(in: .whitespacesAndNewlines),
            "max_tokens": 1024,
            "temperature": 0.1,
            "system": config.systemPrompt,
            "messages": [
                ["role": "user", "content": text]
            ]
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [])

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw LLMError.networkError(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw LLMError.networkError("无效的响应类型")
        }
        guard (200...299).contains(http.statusCode) else {
            let bodyText = String(data: data, encoding: .utf8) ?? ""
            throw LLMError.httpError(statusCode: http.statusCode, message: String(bodyText.prefix(200)))
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let blocks = json["content"] as? [[String: Any]] else {
            throw LLMError.emptyResponse
        }

        let joined = blocks
            .filter { ($0["type"] as? String) == "text" }
            .compactMap { $0["text"] as? String }
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !joined.isEmpty else {
            throw LLMError.emptyResponse
        }
        return joined
    }
}
