import Foundation

public enum LLMError: LocalizedError {
    case missingCredentials
    case invalidBaseURL(String)
    case httpError(statusCode: Int, message: String)
    case emptyResponse
    case networkError(String)
    case timeout

    public var errorDescription: String? {
        switch self {
        case .missingCredentials: return "尚未配置 AI 纠错 API 凭据"
        case .invalidBaseURL(let url): return "无效或非 HTTPS 的 Base URL：\(url)"
        case .httpError(let status, let msg):
            let lower = msg.lowercased()
            if let hint = ProviderErrorHint.hint(for: msg) {
                return "\(hint)（HTTP \(status)）"
            }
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
        case .timeout: return "AI 请求超时"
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

public struct LLMResponseDiagnostics: Equatable, Sendable {
    public let text: String
    public let detectedThinking: Bool
    public let reasoningTokens: Int?
    public let appliedStrategy: LLMThinkingStrategy
    public let didFallbackFromUnsupportedParam: Bool

    public init(
        text: String,
        detectedThinking: Bool,
        reasoningTokens: Int?,
        appliedStrategy: LLMThinkingStrategy,
        didFallbackFromUnsupportedParam: Bool
    ) {
        self.text = text
        self.detectedThinking = detectedThinking
        self.reasoningTokens = reasoningTokens
        self.appliedStrategy = appliedStrategy
        self.didFallbackFromUnsupportedParam = didFallbackFromUnsupportedParam
    }
}

public final class LLMCorrector {
    private static let sharedRedirectDelegate = SecureRedirectDelegate()
    static let sharedSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 180
        cfg.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: cfg, delegate: sharedRedirectDelegate, delegateQueue: nil)
    }()

    let session: URLSession

    public init(session: URLSession? = nil) {
        self.session = session ?? Self.sharedSession
    }

    public static func completionsURL(from baseURL: String) -> URL? {
        EndpointValidator.validatedHTTPSURL(from: baseURL, appendingSuffixIfNeeded: "/chat/completions")
    }


    public static func modelsListURL(from baseURL: String) -> URL? {
        EndpointValidator.validatedHTTPSURL(
            from: baseURL,
            appendingSuffixIfNeeded: "/models",
            stripSuffixesBeforeAppend: ["/chat/completions", "/audio/transcriptions"]
        )
    }


    public static func fetchAvailableModels(
        baseURL: String,
        apiKey: String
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
        request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await Self.sharedSession.data(for: request)
        } catch {
            throw LLMError.networkError(LogSanitizer.redactSecrets(in: error.localizedDescription))
        }

        guard let http = response as? HTTPURLResponse else {
            throw LLMError.networkError("无效的响应类型")
        }
        guard (200...299).contains(http.statusCode) else {
            let bodyText = String(data: data, encoding: .utf8) ?? ""
            let brief = LogSanitizer.redactSecrets(in: String(bodyText.prefix(160)))
            throw LLMError.httpError(statusCode: http.statusCode, message: brief)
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
        try await correctDetailed(
            text: text,
            profile: profile,
            systemPrompt: systemPrompt,
            context: context
        ).text
    }

    public func correctDetailed(
        text: String,
        profile: LLMProfile,
        systemPrompt: String,
        context: ActiveInputContext? = nil
    ) async throws -> LLMResponseDiagnostics {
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
        return try await correctDetailed(text: text, config: cfg, context: context)
    }

    /// Adapts the per-request timeout to the amount of dictated text. Short utterances keep the
    /// user-configured timeout; long dictations get extra time so a slow but healthy model is not
    /// cut off before it finishes.
    public static func adaptiveTimeoutSeconds(baseTimeout: Double, textLength: Int) -> Double {
        let base = max(2.0, baseTimeout)
        let estimated = 4.0 + Double(max(0, textLength)) * 0.02
        return min(60.0, max(base, estimated))
    }

    /// Bounds the total time spent across all sequential LLM candidates so a hung primary plus a
    /// hung backup cannot wait indefinitely. Long inputs still get a proportionally larger budget.
    public static func pipelineTotalBudgetSeconds(
        textLength: Int,
        baseTimeouts: [Double]
    ) -> Double {
        let maxBase = baseTimeouts.max() ?? 6.0
        let adaptive = adaptiveTimeoutSeconds(baseTimeout: maxBase, textLength: textLength)
        let baseTotal = baseTimeouts.reduce(0, +)
        return min(120.0, max(12.0, max(adaptive * 1.5, baseTotal)))
    }

    public static func formatUserMessage(
        for text: String,
        context: ActiveInputContext?
    ) -> String {
        return context?.formatUserMessage(for: text) ?? ActiveInputContext.proofreadMessage(for: text)
    }

    public static func correctWithFailover(
        text: String,
        pipeline: LLMPipelineConfig,
        context: ActiveInputContext? = nil,
        onSwitchingProvider: (@Sendable (String) -> Void)? = nil,
        runner: (String, LLMProfile, String) async throws -> String = { input, profile, prompt in
            let corrector = LLMCorrector()
            return try await corrector.correctFormattedMessage(
                userMessage: input,
                profile: profile,
                systemPrompt: prompt
            )
        }
    ) async -> LLMCorrectionResult {
        guard pipeline.enabled else {
            return LLMCorrectionResult(text: text, providerName: nil, didFallback: false, allFailed: false)
        }

        let candidates = pipeline.profiles.filter { $0.enabled && $0.hasValidCredentials }
        guard !candidates.isEmpty else {
            return LLMCorrectionResult(text: text, providerName: nil, didFallback: false, allFailed: false)
        }

        let systemGlossary = HotwordInjector.systemGlossary(pipeline.hotwords)
        let userGlossary = HotwordInjector.matchedGlossary(pipeline.hotwords, text: text)
        let effectivePrompt = PolishPromptBuilder.systemPrompt(
            preset: pipeline.polishPreset,
            customPrompt: pipeline.effectiveCustomPrompt,
            glossary: systemGlossary
        )
        let userMessage = PolishPromptBuilder.userMessage(
            text: text,
            context: context,
            glossary: userGlossary
        )
        let totalBudget = pipelineTotalBudgetSeconds(
            textLength: text.count,
            baseTimeouts: candidates.map(\.timeoutSeconds)
        )
        let deadline = Date().addingTimeInterval(totalBudget)
        for (index, profile) in candidates.enumerated() {
            if Task.isCancelled { break }
            let remaining = deadline.timeIntervalSinceNow
            guard index == 0 || remaining > 2.0 else {
                NSLog("[DotSay] LLM pipeline budget exhausted before profile '%@'; stopping failover.", profile.name)
                break
            }
            if index > 0 {
                onSwitchingProvider?(profile.name)
            }
            var effectiveProfile = profile
            effectiveProfile.timeoutSeconds = min(
                adaptiveTimeoutSeconds(baseTimeout: profile.timeoutSeconds, textLength: text.count),
                remaining
            )
            do {
                let output = try await runner(userMessage, effectiveProfile, effectivePrompt)
                let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    let guarded = LLMOutputGuard.guardOutput(
                        output,
                        raw: text,
                        systemPrompt: effectivePrompt,
                        context: context,
                        preset: pipeline.polishPreset
                    )
                    return LLMCorrectionResult(
                        text: guarded,
                        providerName: effectiveProfile.name,
                        didFallback: index > 0,
                        allFailed: false
                    )
                }
            } catch {
                if Task.isCancelled { break }
                NSLog("[DotSay] LLM profile '%@' failed: %@", profile.name, LogSanitizer.safeErrorSummary(error))
            }
        }

        return LLMCorrectionResult(text: text, providerName: nil, didFallback: false, allFailed: true)
    }

    /// Runs a correction request whose `userMessage` has already been formatted by
    /// `correctWithFailover`. Uses `profile.timeoutSeconds` verbatim so the caller can enforce an
    /// overall failover budget.
    public func correctFormattedMessage(
        userMessage: String,
        profile: LLMProfile,
        systemPrompt: String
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
        return try await correctDetailed(
            userMessage: userMessage,
            systemPrompt: systemPrompt,
            config: cfg
        ).text
    }

    private static func isStrictReasoningTempModel(_ model: String) -> Bool {
        let m = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = m.split(separator: "/").last.map(String.init) ?? m
        return base.hasPrefix("o1") || base.hasPrefix("o3") || base.hasPrefix("o4") || base.hasPrefix("gpt-5")
    }

    public static func buildOpenAICompatiblePayload(
        text: String,
        systemPrompt: String,
        config: LLMConfig,
        strategy: LLMThinkingStrategy,
        omitTemperature: Bool = false,
        maxTokens: Int? = nil,
        omitMaxTokens: Bool = false
    ) -> [String: Any] {
        var payload: [String: Any] = [
            "model": config.model.trimmingCharacters(in: .whitespacesAndNewlines),
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": text]
            ]
        ]

        if let maxTokens = maxTokens, !omitMaxTokens, !isStrictReasoningTempModel(config.model) {
            payload["max_tokens"] = maxTokens
        }

        let shouldOmitTemperature = omitTemperature
            || (strategy == .reasoningEffortLow && isStrictReasoningTempModel(config.model))
        if !shouldOmitTemperature {
            payload["temperature"] = 0.1
        }

        switch strategy {
        case .thinkingDisabled:
            payload["thinking"] = ["type": "disabled"]
        case .reasoningEffortNone:
            payload["reasoning_effort"] = "none"
        case .reasoningEffortLow:
            payload["reasoning_effort"] = "low"
        case .enableThinkingFalse:
            payload["enable_thinking"] = false
        case .none:
            break
        }

        return payload
    }

    public static func shouldRetryWithoutThinkingParams(statusCode: Int, responseBody: String) -> Bool {
        guard statusCode == 400 || statusCode == 422 else { return false }
        let lower = responseBody.lowercased()
        let keywords = [
            "thinking",
            "reasoning_effort",
            "reasoning",
            "enable_thinking",
            "output_config",
            "extra_body",
            "unknown parameter",
            "unrecognized",
            "invalid_parameter",
            "unsupported",
            "unexpected",
            "additional properties",
            "invalid_argument"
        ]
        return keywords.contains { lower.contains($0) }
    }

    public static func shouldRetryWithoutTemperature(statusCode: Int, responseBody: String) -> Bool {
        guard statusCode == 400 || statusCode == 422 else { return false }
        return responseBody.lowercased().contains("temperature")
    }

    public static func shouldRetryWithoutMaxTokens(statusCode: Int, responseBody: String) -> Bool {
        guard statusCode == 400 || statusCode == 422 else { return false }
        return responseBody.lowercased().contains("max_tokens")
    }

    public static func stripLeadingThinkBlock(from text: String) -> (cleaned: String, hadThinkBlock: Bool) {
        let pattern = #"^\s*<think>[\s\S]*?</think>\s*"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return (text.trimmingCharacters(in: .whitespacesAndNewlines), false)
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        if let match = regex.firstMatch(in: text, options: [], range: range),
           let swiftRange = Range(match.range, in: text) {
            let remainder = String(text[swiftRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            return (remainder, true)
        }
        return (text.trimmingCharacters(in: .whitespacesAndNewlines), false)
    }

    public static func parseOpenAICompatibleResponse(
        _ data: Data,
        appliedStrategy: LLMThinkingStrategy,
        didFallback: Bool
    ) throws -> LLMResponseDiagnostics {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw LLMError.emptyResponse
        }

        let (cleaned, hadThinkBlock) = stripLeadingThinkBlock(from: content)
        guard !cleaned.isEmpty else {
            throw LLMError.emptyResponse
        }

        var reasoningTokens: Int?
        if let usage = json["usage"] as? [String: Any] {
            if let details = usage["completion_tokens_details"] as? [String: Any],
               let tokens = details["reasoning_tokens"] as? Int {
                reasoningTokens = tokens
            } else if let tokens = usage["reasoning_tokens"] as? Int {
                reasoningTokens = tokens
            }
        }

        let hasReasoningContent = ((message["reasoning_content"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
        let hasReasoningField = ((message["reasoning"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
        let detectedThinking = hadThinkBlock
            || hasReasoningContent
            || hasReasoningField
            || (reasoningTokens ?? 0) > 0

        return LLMResponseDiagnostics(
            text: cleaned,
            detectedThinking: detectedThinking,
            reasoningTokens: reasoningTokens,
            appliedStrategy: appliedStrategy,
            didFallbackFromUnsupportedParam: didFallback
        )
    }

    /// Sends the assembled system prompt verbatim for structured
    /// background tasks such as structured classification.
    public func completeRawPrompt(
        userMessage: String,
        systemPrompt: String,
        profile: LLMProfile,
        maxTokens: Int = 240,
        timeoutOverride: Double? = nil
    ) async throws -> String {
        let baseTimeout = timeoutOverride ?? profile.timeoutSeconds
        let effectiveTimeout = timeoutOverride != nil
            ? max(2.0, baseTimeout)
            : Self.adaptiveTimeoutSeconds(baseTimeout: baseTimeout, textLength: userMessage.count)
        let cfg = LLMConfig(
            enabled: profile.enabled,
            preset: profile.preset,
            baseURL: profile.baseURL,
            apiKey: profile.apiKey,
            model: profile.model,
            thinkingMode: profile.thinkingMode,
            timeoutSeconds: effectiveTimeout,
            systemPrompt: systemPrompt
        )
        guard cfg.hasValidCredentials else {
            throw LLMError.missingCredentials
        }

        let strategy = cfg.thinkingMode.resolvedStrategy(
            preset: cfg.preset,
            model: cfg.model,
            baseURL: cfg.baseURL
        )

        return try await correctOpenAICompatible(
            text: userMessage,
            systemPrompt: systemPrompt,
            config: cfg,
            strategy: strategy,
            maxTokens: maxTokens
        ).text
    }

    public func correctDetailed(
        text: String,
        config: LLMConfig,
        context: ActiveInputContext? = nil
    ) async throws -> LLMResponseDiagnostics {
        let trimmedPrompt = config.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectivePrompt: String
        if trimmedPrompt.isEmpty {
            effectivePrompt = PolishPromptBuilder.systemPrompt(preset: .clean, customPrompt: "", glossary: nil)
        } else if trimmedPrompt.localizedCaseInsensitiveContains("<output>") {
            effectivePrompt = trimmedPrompt
        } else {
            effectivePrompt = PolishPromptBuilder.systemPrompt(preset: .custom, customPrompt: trimmedPrompt, glossary: nil)
        }
        let userMessage = PolishPromptBuilder.userMessage(text: text, context: context, glossary: nil)
        var effectiveConfig = config
        effectiveConfig.timeoutSeconds = Self.adaptiveTimeoutSeconds(
            baseTimeout: config.timeoutSeconds,
            textLength: text.count
        )
        let diagnostics = try await correctDetailed(
            userMessage: userMessage,
            systemPrompt: effectivePrompt,
            config: effectiveConfig
        )
        let extracted = LLMOutputGuard.extractOutput(diagnostics.text).trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedText = extracted.isEmpty ? diagnostics.text : extracted
        return LLMResponseDiagnostics(
            text: cleanedText,
            detectedThinking: diagnostics.detectedThinking,
            reasoningTokens: diagnostics.reasoningTokens,
            appliedStrategy: diagnostics.appliedStrategy,
            didFallbackFromUnsupportedParam: diagnostics.didFallbackFromUnsupportedParam
        )
    }

    private func correctDetailed(
        userMessage: String,
        systemPrompt effectivePrompt: String,
        config: LLMConfig
    ) async throws -> LLMResponseDiagnostics {
        guard config.hasValidCredentials else {
            throw LLMError.missingCredentials
        }

        let strategy = config.thinkingMode.resolvedStrategy(
            preset: config.preset,
            model: config.model,
            baseURL: config.baseURL
        )

        return try await correctOpenAICompatible(
            text: userMessage,
            systemPrompt: effectivePrompt,
            config: config,
            strategy: strategy,
            maxTokens: nil
        )
    }

    private func correctOpenAICompatible(
        text userMessage: String,
        systemPrompt effectivePrompt: String,
        config: LLMConfig,
        strategy: LLMThinkingStrategy,
        maxTokens: Int?
    ) async throws -> LLMResponseDiagnostics {
        guard let url = Self.completionsURL(from: config.baseURL) else {
            throw LLMError.invalidBaseURL(config.baseURL)
        }

        let apiKey = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        func makeRequest(with payload: [String: Any]) throws -> URLRequest {
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = max(2.0, config.timeoutSeconds)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            request.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [])
            return request
        }

        let initialPayload = Self.buildOpenAICompatiblePayload(
            text: userMessage,
            systemPrompt: effectivePrompt,
            config: config,
            strategy: strategy,
            omitTemperature: false,
            maxTokens: maxTokens
        )
        let initialResult = try await executeHTTP(makeRequest(with: initialPayload))
        if (200...299).contains(initialResult.response.statusCode) {
            return try Self.parseOpenAICompatibleResponse(
                initialResult.data,
                appliedStrategy: strategy,
                didFallback: false
            )
        }

        let bodyText = String(data: initialResult.data, encoding: .utf8) ?? ""
        let allowThinkingFallback = (config.thinkingMode == .auto)
            && strategy.sendsExtraParameter
            && Self.shouldRetryWithoutThinkingParams(statusCode: initialResult.response.statusCode, responseBody: bodyText)
        let allowTempFallback = (initialPayload["temperature"] != nil)
            && Self.shouldRetryWithoutTemperature(statusCode: initialResult.response.statusCode, responseBody: bodyText)
        let allowMaxTokensFallback = (initialPayload["max_tokens"] != nil)
            && Self.shouldRetryWithoutMaxTokens(statusCode: initialResult.response.statusCode, responseBody: bodyText)

        if allowThinkingFallback || allowTempFallback || allowMaxTokensFallback {
            let fallbackStrategy: LLMThinkingStrategy = allowThinkingFallback ? .none : strategy
            NSLog(
                "[DotSay] LLM HTTP %d for model '%@'; retrying once with fallback strategy=%@, omitTemp=%d, omitMaxTokens=%d.",
                initialResult.response.statusCode,
                config.model,
                String(describing: fallbackStrategy),
                allowTempFallback ? 1 : 0,
                allowMaxTokensFallback ? 1 : 0
            )
            let retryPayload = Self.buildOpenAICompatiblePayload(
                text: userMessage,
                systemPrompt: effectivePrompt,
                config: config,
                strategy: fallbackStrategy,
                omitTemperature: allowTempFallback,
                maxTokens: maxTokens,
                omitMaxTokens: allowMaxTokensFallback
            )
            let retryResult = try await executeHTTP(makeRequest(with: retryPayload))
            guard (200...299).contains(retryResult.response.statusCode) else {
                let retryBody = String(data: retryResult.data, encoding: .utf8) ?? ""
                let brief = LogSanitizer.redactSecrets(in: String(retryBody.prefix(200)))
                throw LLMError.httpError(statusCode: retryResult.response.statusCode, message: brief)
            }
            return try Self.parseOpenAICompatibleResponse(
                retryResult.data,
                appliedStrategy: fallbackStrategy,
                didFallback: true
            )
        }

        let brief = LogSanitizer.redactSecrets(in: String(bodyText.prefix(200)))
        throw LLMError.httpError(statusCode: initialResult.response.statusCode, message: brief)
    }

    private func executeHTTP(_ request: URLRequest) async throws -> (data: Data, response: HTTPURLResponse) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            if let urlError = error as? URLError, urlError.code == .timedOut {
                throw LLMError.timeout
            }
            throw LLMError.networkError(LogSanitizer.redactSecrets(in: error.localizedDescription))
        }

        guard let http = response as? HTTPURLResponse else {
            throw LLMError.networkError("无效的响应类型")
        }
        return (data, http)
    }
}
