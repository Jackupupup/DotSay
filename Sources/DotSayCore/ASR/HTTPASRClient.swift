import Foundation

public final class HTTPASRClient {
    private static let sharedRedirectDelegate = SecureRedirectDelegate()
    static let sharedSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 30
        cfg.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: cfg, delegate: sharedRedirectDelegate, delegateQueue: nil)
    }()

    let session: URLSession

    public init(session: URLSession? = nil) {
        self.session = session ?? Self.sharedSession
    }

    public static func testConnection(profile: ASRProfile) async throws -> Int {
        if profile.kind == .localSenseVoice {
            let modelID = profile.model.isEmpty ? LocalASRModelID.senseVoiceSmall : profile.model
            return try await LocalSenseVoiceEngine.shared.warmUpAndTest(
                modelID: modelID,
                language: profile.localLanguage
            )
        }
        guard profile.hasValidCredentials else {
            throw ASRError.missingCredentials
        }
        let silentPCM = Data(count: 9600) // 0.3s of 16kHz 16-bit mono silence
        let start = Date()
        let client = HTTPASRClient()
        _ = try await client.transcribe(pcmData: silentPCM, profile: profile)
        return Int(Date().timeIntervalSince(start) * 1000)
    }

    public func transcribe(pcmData: Data, profile: ASRProfile, hotwords: [String] = []) async throws -> String {
        if profile.kind == .localSenseVoice {
            let modelID = profile.model.isEmpty ? LocalASRModelID.senseVoiceSmall : profile.model
            return try await LocalSenseVoiceEngine.shared.transcribe(
                pcmData: pcmData,
                modelID: modelID,
                language: profile.localLanguage
            )
        }
        guard profile.hasValidCredentials else {
            throw ASRError.missingCredentials
        }
        guard !pcmData.isEmpty else {
            return ""
        }

        let wavData = WAVEncoder.encodePCM16kMono(pcmData)
        let sanitizedHotwords = DoubaoProtocol.sanitizeHotwords(hotwords)

        switch profile.kind {
        case .localSenseVoice:
            let modelID = profile.model.isEmpty ? LocalASRModelID.senseVoiceSmall : profile.model
            return try await LocalSenseVoiceEngine.shared.transcribe(
                pcmData: pcmData,
                modelID: modelID,
                language: profile.localLanguage
            )
        case .bailianMultimodal:
            return try await transcribeBailianMultimodal(wavData: wavData, profile: profile, hotwords: sanitizedHotwords)
        case .deepseekASR:
            return try await transcribeDeepSeekASR(wavData: wavData, profile: profile)
        case .openAIWhisper:
            let whisperHotwords = ASRFailoverExecutor.hasAudibleSpeech(pcmData) ? sanitizedHotwords : []
            return try await transcribeOpenAIWhisper(wavData: wavData, profile: profile, hotwords: whisperHotwords)
        case .doubaoStreaming:
            return try await DoubaoStreamingASRSession.transcribeBufferedPCM(pcmData, profile: profile, hotwords: sanitizedHotwords)
        }
    }

    public static func makeBailianMultimodalPayload(
        wavData: Data,
        model: String,
        hotwords: [String] = []
    ) -> [String: Any] {
        let dataURI = "data:audio/wav;base64,\(wavData.base64EncodedString())"
        let sanitized = DoubaoProtocol.sanitizeHotwords(hotwords)
        var messages: [[String: Any]] = []
        if !sanitized.isEmpty {
            messages.append([
                "role": "system",
                "content": sanitized.joined(separator: "、")
            ])
        }
        messages.append([
            "role": "user",
            "content": [
                [
                    "type": "input_audio",
                    "input_audio": ["data": dataURI]
                ]
            ]
        ])
        return [
            "model": model.trimmingCharacters(in: .whitespacesAndNewlines),
            "stream": false,
            "messages": messages
        ]
    }

    public static func whisperHotwordPrompt(from hotwords: [String]) -> String? {
        let sanitized = DoubaoProtocol.sanitizeHotwords(hotwords)
        guard !sanitized.isEmpty else { return nil }
        return sanitized.joined(separator: ", ")
    }

    public static func sanitizeWhisperPromptEcho(text: String, hotwords: [String], prompt: String?) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let prompt = prompt, hotwords.count >= 2 else { return trimmed }
        if trimmed.caseInsensitiveCompare(prompt) == .orderedSame {
            return ""
        }
        return trimmed
    }

    public static func deepseekASRURL(from baseURL: String) -> URL? {
        EndpointValidator.validatedHTTPSURL(from: baseURL, appendingSuffixIfNeeded: "/tools/asr")
    }

    private func transcribeDeepSeekASR(wavData: Data, profile: ASRProfile) async throws -> String {
        guard let url = Self.deepseekASRURL(from: profile.baseURL) else {
            throw ASRError.invalidEndpoint(profile.baseURL)
        }

        let boundary = "DotSay-\(UUID().uuidString)"
        var body = Data()
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\n".utf8))
        body.append(Data("Content-Type: audio/wav\r\n\r\n".utf8))
        body.append(wavData)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = max(5.0, profile.timeoutSeconds)
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(profile.apiKey.trimmingCharacters(in: .whitespacesAndNewlines))", forHTTPHeaderField: "Authorization")
        request.httpBody = body

        let (data, response) = try await perform(request)
        guard (200...299).contains(response.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? ""
            let brief = LogSanitizer.redactSecrets(in: String(msg.prefix(180)))
            throw ASRError.serverError(code: UInt32(response.statusCode), message: brief)
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = json["text"] as? String else {
            throw ASRError.connectionFailed("未解析到识别文本")
        }

        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func transcribeBailianMultimodal(wavData: Data, profile: ASRProfile, hotwords: [String] = []) async throws -> String {
        let nativeURL = BailianNativeASR.endpointURL(model: profile.model, baseURL: profile.baseURL)
        guard let url = nativeURL ?? normalizedEndpointURL(base: profile.baseURL, suffix: "/chat/completions") else {
            throw ASRError.invalidEndpoint(profile.baseURL)
        }

        let payload = nativeURL != nil
            ? BailianNativeASR.makePayload(wavData: wavData, model: profile.model)
            : Self.makeBailianMultimodalPayload(wavData: wavData, model: profile.model, hotwords: hotwords)

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = max(5.0, profile.timeoutSeconds)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(profile.apiKey.trimmingCharacters(in: .whitespacesAndNewlines))", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [])

        let (data, response) = try await perform(request)
        if nativeURL != nil, BailianNativeASR.isNoSpeechResponse(statusCode: response.statusCode, data: data) {
            return ""
        }
        guard (200...299).contains(response.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? ""
            let brief = LogSanitizer.redactSecrets(in: String(msg.prefix(180)))
            throw ASRError.serverError(code: UInt32(response.statusCode), message: brief)
        }

        if nativeURL != nil {
            guard let text = BailianNativeASR.parseText(from: data) else {
                throw ASRError.connectionFailed("未解析到识别文本")
            }
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw ASRError.connectionFailed("未解析到识别文本")
        }

        return content.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func transcribeOpenAIWhisper(wavData: Data, profile: ASRProfile, hotwords: [String] = []) async throws -> String {
        guard let url = normalizedEndpointURL(base: profile.baseURL, suffix: "/audio/transcriptions") else {
            throw ASRError.invalidEndpoint(profile.baseURL)
        }

        let boundary = "DotSay-\(UUID().uuidString)"
        var body = Data()

        func appendField(_ name: String, value: String) {
            body.append(Data("--\(boundary)\r\n".utf8))
            body.append(Data("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
            body.append(Data("\(value)\r\n".utf8))
        }

        appendField("model", value: profile.model.trimmingCharacters(in: .whitespacesAndNewlines))
        appendField("response_format", value: "json")
        let hotwordPrompt = Self.whisperHotwordPrompt(from: hotwords)
        if let prompt = hotwordPrompt {
            appendField("prompt", value: prompt)
        }

        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\n".utf8))
        body.append(Data("Content-Type: audio/wav\r\n\r\n".utf8))
        body.append(wavData)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = max(5.0, profile.timeoutSeconds)
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(profile.apiKey.trimmingCharacters(in: .whitespacesAndNewlines))", forHTTPHeaderField: "Authorization")
        request.httpBody = body

        let (data, response) = try await perform(request)
        guard (200...299).contains(response.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? ""
            let brief = LogSanitizer.redactSecrets(in: String(msg.prefix(180)))
            throw ASRError.serverError(code: UInt32(response.statusCode), message: brief)
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = json["text"] as? String else {
            throw ASRError.connectionFailed("未解析到识别文本")
        }

        return Self.sanitizeWhisperPromptEcho(text: text, hotwords: hotwords, prompt: hotwordPrompt)
    }

    private func normalizedEndpointURL(base: String, suffix: String) -> URL? {
        EndpointValidator.validatedHTTPSURL(from: base, appendingSuffixIfNeeded: suffix)
    }

    private func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw ASRError.connectionFailed(LogSanitizer.redactSecrets(in: error.localizedDescription))
        }
        guard let http = response as? HTTPURLResponse else {
            throw ASRError.connectionFailed("无效的 HTTP 响应")
        }
        return (data, http)
    }
}
