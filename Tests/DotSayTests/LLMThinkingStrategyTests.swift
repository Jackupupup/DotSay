import Foundation
import Testing
@testable import DotSayCore

private final class HostScopedMockURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

    private static let lock = NSLock()
    private static var handlers: [String: Handler] = [:]

    static func register(host: String, handler: @escaping Handler) {
        lock.lock()
        handlers[host] = handler
        lock.unlock()
    }

    static func unregister(host: String) {
        lock.lock()
        handlers.removeValue(forKey: host)
        lock.unlock()
    }

    static func handler(for host: String) -> Handler? {
        lock.lock()
        defer { lock.unlock() }
        return handlers[host]
    }

    override class func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host else { return false }
        return handler(for: host) != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let host = request.url?.host,
              let handler = Self.handler(for: host) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class RecordedRequestsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var payloads: [[String: Any]] = []

    func append(_ payload: [String: Any]) {
        lock.lock()
        payloads.append(payload)
        lock.unlock()
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return payloads.count
    }

    var snapshot: [[String: Any]] {
        lock.lock()
        defer { lock.unlock() }
        return payloads
    }
}

private func makeMockSession(host: String, handler: @escaping HostScopedMockURLProtocol.Handler) -> URLSession {
    HostScopedMockURLProtocol.register(host: host, handler: handler)
    let cfg = URLSessionConfiguration.ephemeral
    cfg.urlCache = nil
    cfg.httpCookieStorage = nil
    cfg.httpShouldSetCookies = false
    cfg.protocolClasses = [HostScopedMockURLProtocol.self]
    return URLSession(configuration: cfg)
}

private func readRequestJSON(from request: URLRequest) -> [String: Any] {
    var data = request.httpBody ?? Data()
    if data.isEmpty, let stream = request.httpBodyStream {
        stream.open()
        defer { stream.close() }
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read > 0 {
                data.append(buffer, count: read)
            } else {
                break
            }
        }
    }
    return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
}

private func makeHTTPResponse(url: URL, statusCode: Int) -> HTTPURLResponse {
    HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: "HTTP/1.1", headerFields: nil)!
}

@Suite("LLMThinkingStrategy")
struct LLMThinkingStrategyTests {
    @Test func payloadBuildersEncodeThinkingStrategiesAndOmitRestrictedTemperature() {
        let baseCfg = LLMConfig(
            enabled: true,
            preset: .deepseek,
            baseURL: "https://api.deepseek.com/v1",
            apiKey: "dummy",
            model: "deepseek-flash",
            thinkingMode: .auto,
            systemPrompt: "prompt"
        )

        let disabled = LLMCorrector.buildOpenAICompatiblePayload(text: "hi", systemPrompt: "p", config: baseCfg, strategy: .thinkingDisabled)
        #expect((disabled["thinking"] as? [String: String])?["type"] == "disabled")
        #expect(disabled["temperature"] as? Double == 0.1)

        let effortNone = LLMCorrector.buildOpenAICompatiblePayload(text: "hi", systemPrompt: "p", config: baseCfg, strategy: .reasoningEffortNone)
        #expect(effortNone["reasoning_effort"] as? String == "none")

        let enableFalse = LLMCorrector.buildOpenAICompatiblePayload(text: "hi", systemPrompt: "p", config: baseCfg, strategy: .enableThinkingFalse)
        #expect(enableFalse["enable_thinking"] as? Bool == false)

        var o3Cfg = baseCfg
        o3Cfg.preset = .openai
        o3Cfg.model = "o3-mini"
        let o3Low = LLMCorrector.buildOpenAICompatiblePayload(text: "hi", systemPrompt: "p", config: o3Cfg, strategy: .reasoningEffortLow)
        #expect(o3Low["reasoning_effort"] as? String == "low")
        #expect(o3Low["temperature"] == nil)

        var haiku55 = baseCfg
        haiku55.preset = .claude
        haiku55.model = "claude-haiku-5-5"
        let haikuPayload = LLMCorrector.buildAnthropicPayload(text: "hi", systemPrompt: "p", config: haiku55, strategy: .anthropicEffortLow)
        #expect((haikuPayload["output_config"] as? [String: String])?["effort"] == "low")
        #expect(haikuPayload["thinking"] == nil)
        #expect(haikuPayload["temperature"] == nil)

        var sonnet55 = haiku55
        sonnet55.model = "claude-sonnet-5-5"
        let sonnetPayload = LLMCorrector.buildAnthropicPayload(text: "hi", systemPrompt: "p", config: sonnet55, strategy: .anthropicBetweenToolsLow)
        #expect((sonnetPayload["thinking"] as? [String: String])?["type"] == "between_tools")
        #expect((sonnetPayload["output_config"] as? [String: String])?["effort"] == "low")
        #expect(sonnetPayload["temperature"] == nil)

        var claude35 = haiku55
        claude35.model = "claude-3-5-sonnet-latest"
        let legacyPayload = LLMCorrector.buildAnthropicPayload(text: "hi", systemPrompt: "p", config: claude35, strategy: .none)
        #expect(legacyPayload["temperature"] as? Double == 0.1)
        #expect(legacyPayload["output_config"] == nil)
    }

    @Test func retryClassificationGuardsStatusCodesAndKeywords() {
        #expect(LLMCorrector.shouldRetryWithoutThinkingParams(statusCode: 400, responseBody: #"{"error":"unknown parameter: thinking"}"#) == true)
        #expect(LLMCorrector.shouldRetryWithoutThinkingParams(statusCode: 422, responseBody: #"{"error":"reasoning_effort is unsupported"}"#) == true)
        #expect(LLMCorrector.shouldRetryWithoutThinkingParams(statusCode: 400, responseBody: #"{"error":"INVALID_ARGUMENT"}"#) == true)
        #expect(LLMCorrector.shouldRetryWithoutThinkingParams(statusCode: 400, responseBody: #"{"error":"context length exceeded"}"#) == false)
        #expect(LLMCorrector.shouldRetryWithoutThinkingParams(statusCode: 401, responseBody: "thinking") == false)
        #expect(LLMCorrector.shouldRetryWithoutThinkingParams(statusCode: 403, responseBody: "unsupported") == false)
        #expect(LLMCorrector.shouldRetryWithoutThinkingParams(statusCode: 429, responseBody: "reasoning") == false)
        #expect(LLMCorrector.shouldRetryWithoutThinkingParams(statusCode: 500, responseBody: "thinking") == false)

        #expect(LLMCorrector.shouldRetryWithoutTemperature(statusCode: 400, responseBody: "temperature is not supported") == true)
        #expect(LLMCorrector.shouldRetryWithoutTemperature(statusCode: 422, responseBody: "unexpected field temperature") == true)
        #expect(LLMCorrector.shouldRetryWithoutTemperature(statusCode: 401, responseBody: "temperature") == false)
    }

    @Test func responseParsersDetectThinkingTracesAndStripLeadingThinkBlocks() throws {
        let reasoningContentJSON = Data(#"{"choices":[{"message":{"role":"assistant","content":"你好","reasoning_content":"先分析一下"}}]}"#.utf8)
        let diag1 = try LLMCorrector.parseOpenAICompatibleResponse(reasoningContentJSON, appliedStrategy: .none, didFallback: false)
        #expect(diag1.text == "你好")
        #expect(diag1.detectedThinking == true)

        let reasoningTokensJSON = Data(#"{"choices":[{"message":{"role":"assistant","content":"测试"}}],"usage":{"completion_tokens_details":{"reasoning_tokens":128}}}"#.utf8)
        let diag2 = try LLMCorrector.parseOpenAICompatibleResponse(reasoningTokensJSON, appliedStrategy: .reasoningEffortLow, didFallback: false)
        #expect(diag2.text == "测试")
        #expect(diag2.detectedThinking == true)
        #expect(diag2.reasoningTokens == 128)

        let thinkTagJSON = Data(#"{"choices":[{"message":{"role":"assistant","content":"<think>\n思考过程\n</think>\n润色后的文本"}}]}"#.utf8)
        let diag3 = try LLMCorrector.parseOpenAICompatibleResponse(thinkTagJSON, appliedStrategy: .thinkingDisabled, didFallback: false)
        #expect(diag3.text == "润色后的文本")
        #expect(diag3.detectedThinking == true)

        let cleanJSON = Data(#"{"choices":[{"message":{"role":"assistant","content":"干净输出"}}],"usage":{"completion_tokens_details":{"reasoning_tokens":0}}}"#.utf8)
        let diag4 = try LLMCorrector.parseOpenAICompatibleResponse(cleanJSON, appliedStrategy: .thinkingDisabled, didFallback: false)
        #expect(diag4.text == "干净输出")
        #expect(diag4.detectedThinking == false)

        let emptyAfterStrip = Data(#"{"choices":[{"message":{"role":"assistant","content":"<think>只有思考</think>   "}}]}"#.utf8)
        #expect(throws: LLMError.self) {
            _ = try LLMCorrector.parseOpenAICompatibleResponse(emptyAfterStrip, appliedStrategy: .none, didFallback: false)
        }

        let anthropicThinking = Data(#"{"content":[{"type":"thinking","thinking":"hmm"},{"type":"text","text":"最终结果"}]}"#.utf8)
        let anth1 = try LLMCorrector.parseAnthropicResponse(anthropicThinking, appliedStrategy: .anthropicEffortLow, didFallback: false)
        #expect(anth1.text == "最终结果")
        #expect(anth1.detectedThinking == true)

        let anthropicRedacted = Data(#"{"content":[{"type":"redacted_thinking","data":"abc"},{"type":"text","text":"结果"}]}"#.utf8)
        let anth2 = try LLMCorrector.parseAnthropicResponse(anthropicRedacted, appliedStrategy: .anthropicBetweenToolsLow, didFallback: false)
        #expect(anth2.text == "结果")
        #expect(anth2.detectedThinking == true)

        let anthropicClean = Data(#"{"content":[{"type":"text","text":"干净"}]}"#.utf8)
        let anth3 = try LLMCorrector.parseAnthropicResponse(anthropicClean, appliedStrategy: .anthropicEffortLow, didFallback: false)
        #expect(anth3.text == "干净")
        #expect(anth3.detectedThinking == false)
    }

    @Test func deepSeekAutoSendsThinkingDisabledOverHTTP() async throws {
        let host = "mock-\(UUID().uuidString.lowercased()).example.com"
        defer { HostScopedMockURLProtocol.unregister(host: host) }
        let recorded = RecordedRequestsBox()

        let session = makeMockSession(host: host) { request in
            recorded.append(readRequestJSON(from: request))
            let body = Data(#"{"choices":[{"message":{"role":"assistant","content":"已校对文本"}}]}"#.utf8)
            return (makeHTTPResponse(url: request.url!, statusCode: 200), body)
        }

        let corrector = LLMCorrector(session: session)
        let profile = LLMProfile(
            name: "DeepSeek",
            preset: .deepseek,
            baseURL: "https://\(host)/v1",
            apiKey: "dummy-key",
            model: "deepseek-flash",
            thinkingMode: .auto
        )
        let result = try await corrector.correctDetailed(text: "呃测试一下", profile: profile, systemPrompt: "p")
        #expect(result.text == "已校对文本")
        #expect(result.appliedStrategy == .thinkingDisabled)
        #expect(result.didFallbackFromUnsupportedParam == false)
        #expect(recorded.count == 1)
        #expect((recorded.snapshot[0]["thinking"] as? [String: String])?["type"] == "disabled")
    }

    @Test func autoModeRetriesOnceOnUnsupportedThinkingParam() async throws {
        let host = "mock-\(UUID().uuidString.lowercased()).example.com"
        defer { HostScopedMockURLProtocol.unregister(host: host) }
        let recorded = RecordedRequestsBox()

        let session = makeMockSession(host: host) { request in
            let payload = readRequestJSON(from: request)
            recorded.append(payload)
            if recorded.count == 1 {
                let errBody = Data(#"{"error":{"message":"unknown parameter: thinking"}}"#.utf8)
                return (makeHTTPResponse(url: request.url!, statusCode: 400), errBody)
            }
            let okBody = Data(#"{"choices":[{"message":{"role":"assistant","content":"回退成功"}}]}"#.utf8)
            return (makeHTTPResponse(url: request.url!, statusCode: 200), okBody)
        }

        let corrector = LLMCorrector(session: session)
        let profile = LLMProfile(
            name: "DeepSeek Relay",
            preset: .deepseek,
            baseURL: "https://\(host)/v1",
            apiKey: "dummy-key",
            model: "deepseek-flash",
            thinkingMode: .auto
        )
        let result = try await corrector.correctDetailed(text: "测试", profile: profile, systemPrompt: "p")
        #expect(result.text == "回退成功")
        #expect(result.appliedStrategy == .none)
        #expect(result.didFallbackFromUnsupportedParam == true)
        #expect(recorded.count == 2)
        #expect(recorded.snapshot[0]["thinking"] != nil)
        #expect(recorded.snapshot[1]["thinking"] == nil)
    }

    @Test func manualModeDoesNotSilentlySwallowHTTP400() async {
        let host = "mock-\(UUID().uuidString.lowercased()).example.com"
        defer { HostScopedMockURLProtocol.unregister(host: host) }
        let recorded = RecordedRequestsBox()

        let session = makeMockSession(host: host) { request in
            recorded.append(readRequestJSON(from: request))
            let errBody = Data(#"{"error":{"message":"unknown parameter: thinking"}}"#.utf8)
            return (makeHTTPResponse(url: request.url!, statusCode: 400), errBody)
        }

        let corrector = LLMCorrector(session: session)
        let profile = LLMProfile(
            name: "Manual",
            preset: .deepseek,
            baseURL: "https://\(host)/v1",
            apiKey: "dummy-key",
            model: "deepseek-flash",
            thinkingMode: .thinkingDisabled
        )

        do {
            _ = try await corrector.correctDetailed(text: "测试", profile: profile, systemPrompt: "p")
            Issue.record("Expected HTTP 400 error to propagate in manual mode")
        } catch let error as LLMError {
            if case .httpError(let code, _) = error {
                #expect(code == 400)
            } else {
                Issue.record("Expected LLMError.httpError(400), got \(error)")
            }
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(recorded.count == 1)
    }

    @Test func autoModeRetriesOnceWithoutTemperatureOnHTTP400() async throws {
        let host = "mock-\(UUID().uuidString.lowercased()).example.com"
        defer { HostScopedMockURLProtocol.unregister(host: host) }
        let recorded = RecordedRequestsBox()

        let session = makeMockSession(host: host) { request in
            recorded.append(readRequestJSON(from: request))
            if recorded.count == 1 {
                let errBody = Data(#"{"error":{"message":"temperature is not supported for this model"}}"#.utf8)
                return (makeHTTPResponse(url: request.url!, statusCode: 400), errBody)
            }
            let okBody = Data(#"{"choices":[{"message":{"role":"assistant","content":"已去掉温度参数"}}]}"#.utf8)
            return (makeHTTPResponse(url: request.url!, statusCode: 200), okBody)
        }

        let corrector = LLMCorrector(session: session)
        let profile = LLMProfile(
            name: "OpenAI",
            preset: .openai,
            baseURL: "https://\(host)/v1",
            apiKey: "dummy-key",
            model: "gpt-5.4-mini",
            thinkingMode: .auto
        )
        let result = try await corrector.correctDetailed(text: "测试", profile: profile, systemPrompt: "p")
        #expect(result.text == "已去掉温度参数")
        #expect(result.appliedStrategy == .reasoningEffortNone)
        #expect(result.didFallbackFromUnsupportedParam == true)
        #expect(recorded.count == 2)
        #expect(recorded.snapshot[0]["temperature"] != nil)
        #expect(recorded.snapshot[1]["temperature"] == nil)
        #expect(recorded.snapshot[1]["reasoning_effort"] as? String == "none")
    }

    @Test func anthropicClaude55AutoSendsEffortLowWithoutTemperature() async throws {
        let host = "mock-\(UUID().uuidString.lowercased()).example.com"
        defer { HostScopedMockURLProtocol.unregister(host: host) }
        let recorded = RecordedRequestsBox()

        let session = makeMockSession(host: host) { request in
            recorded.append(readRequestJSON(from: request))
            let body = Data(#"{"content":[{"type":"text","text":"Claude 校对"}]}"#.utf8)
            return (makeHTTPResponse(url: request.url!, statusCode: 200), body)
        }

        let corrector = LLMCorrector(session: session)
        let haiku = LLMProfile(
            name: "Haiku 5.5",
            preset: .claude,
            baseURL: "https://\(host)/v1",
            apiKey: "dummy-key",
            model: "claude-haiku-5-5",
            thinkingMode: .auto
        )
        let r1 = try await corrector.correctDetailed(text: "测试", profile: haiku, systemPrompt: "p")
        #expect(r1.text == "Claude 校对")
        #expect(r1.appliedStrategy == .anthropicEffortLow)
        #expect((recorded.snapshot[0]["output_config"] as? [String: String])?["effort"] == "low")
        #expect(recorded.snapshot[0]["temperature"] == nil)

        let sonnet = LLMProfile(
            name: "Sonnet 5.5",
            preset: .claude,
            baseURL: "https://\(host)/v1",
            apiKey: "dummy-key",
            model: "claude-sonnet-5-5",
            thinkingMode: .auto
        )
        let r2 = try await corrector.correctDetailed(text: "测试", profile: sonnet, systemPrompt: "p")
        #expect(r2.text == "Claude 校对")
        #expect(r2.appliedStrategy == .anthropicBetweenToolsLow)
        #expect((recorded.snapshot[1]["thinking"] as? [String: String])?["type"] == "between_tools")
        #expect((recorded.snapshot[1]["output_config"] as? [String: String])?["effort"] == "low")
        #expect(recorded.snapshot[1]["temperature"] == nil)
    }

    @Test func rawPromptOmitsMaxTokensForStrictReasoningModelsAndRetriesWhenRejected() async throws {
        let gpt5Config = LLMConfig(
            enabled: true,
            preset: .openai,
            baseURL: "https://api.openai.com/v1",
            apiKey: "dummy-key",
            model: "gpt-5-mini",
            thinkingMode: .auto
        )
        let gpt5Payload = LLMCorrector.buildOpenAICompatiblePayload(
            text: "hi",
            systemPrompt: "p",
            config: gpt5Config,
            strategy: .reasoningEffortNone,
            maxTokens: 240
        )
        #expect(gpt5Payload["max_tokens"] == nil)

        var o3Config = gpt5Config
        o3Config.model = "o3-mini"
        let o3Payload = LLMCorrector.buildOpenAICompatiblePayload(
            text: "hi",
            systemPrompt: "p",
            config: o3Config,
            strategy: .reasoningEffortLow,
            maxTokens: 240
        )
        #expect(o3Payload["max_tokens"] == nil)

        var gpt4oConfig = gpt5Config
        gpt4oConfig.model = "gpt-4o-mini"
        let gpt4oPayload = LLMCorrector.buildOpenAICompatiblePayload(
            text: "hi",
            systemPrompt: "p",
            config: gpt4oConfig,
            strategy: .none,
            maxTokens: 240
        )
        #expect(gpt4oPayload["max_tokens"] as? Int == 240)

        #expect(LLMCorrector.shouldRetryWithoutMaxTokens(statusCode: 400, responseBody: #"{"error":"unsupported parameter: max_tokens"}"#) == true)
        #expect(LLMCorrector.shouldRetryWithoutMaxTokens(statusCode: 422, responseBody: "use max_completion_tokens instead of max_tokens") == true)
        #expect(LLMCorrector.shouldRetryWithoutMaxTokens(statusCode: 401, responseBody: "max_tokens") == false)
        #expect(LLMCorrector.shouldRetryWithoutMaxTokens(statusCode: 500, responseBody: "max_tokens") == false)
        #expect(LLMCorrector.shouldRetryWithoutMaxTokens(statusCode: 400, responseBody: "context length exceeded") == false)

        let host = "mock-\(UUID().uuidString.lowercased()).example.com"
        defer { HostScopedMockURLProtocol.unregister(host: host) }
        let recorded = RecordedRequestsBox()

        let session = makeMockSession(host: host) { request in
            let index = recorded.count
            recorded.append(readRequestJSON(from: request))
            if index == 0 {
                let err = Data(#"{"error":{"message":"unsupported parameter: max_tokens"}}"#.utf8)
                return (makeHTTPResponse(url: request.url!, statusCode: 400), err)
            }
            let ok = Data(#"{"choices":[{"message":{"role":"assistant","content":"{\"items\":[]}"}}]}"#.utf8)
            return (makeHTTPResponse(url: request.url!, statusCode: 200), ok)
        }

        let corrector = LLMCorrector(session: session)
        let profile = LLMProfile(
            name: "Custom",
            preset: .custom,
            baseURL: "https://\(host)/v1",
            apiKey: "dummy-key",
            model: "custom-reasoning-model",
            thinkingMode: .auto
        )
        let text = try await corrector.completeRawPrompt(
            userMessage: "test",
            systemPrompt: "judge",
            profile: profile,
            maxTokens: 240
        )
        #expect(text == #"{"items":[]}"#)
        #expect(recorded.count == 2)
        #expect(recorded.snapshot[0]["max_tokens"] as? Int == 240)
        #expect(recorded.snapshot[1]["max_tokens"] == nil)
    }
}
