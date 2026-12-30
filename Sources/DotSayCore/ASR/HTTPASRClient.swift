import Foundation

public final class HTTPASRClient {
    private static let sharedRedirectDelegate = SecureRedirectDelegate()
    static let sharedSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 240
        cfg.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: cfg, delegate: sharedRedirectDelegate, delegateQueue: nil)
    }()

    let session: URLSession

    public init(session: URLSession? = nil) {
        self.session = session ?? Self.sharedSession
    }

    public static func testConnection(profile: ASRProfile) async throws -> Int {
        guard profile.hasValidCredentials else {
            throw ASRError.missingCredentials
        }
        let silentPCM = Data(count: 9600) // 0.3s of 16kHz 16-bit mono silence
        let start = Date()
        let client = HTTPASRClient()
        _ = try await client.transcribe(pcmData: silentPCM, profile: profile)
        return Int(Date().timeIntervalSince(start) * 1000)
    }

    public func transcribe(
        pcmData: Data,
        profile: ASRProfile,
        hotwords: HotwordTable = HotwordTable(),
        contextTexts: [String] = []
    ) async throws -> String {
        var effectiveProfile = profile
        effectiveProfile.timeoutSeconds = Self.adaptiveTimeoutSeconds(
            baseTimeout: profile.timeoutSeconds,
            pcmByteCount: pcmData.count
        )
        guard profile.hasValidCredentials else {
            throw ASRError.missingCredentials
        }
        guard !pcmData.isEmpty else {
            return ""
        }

        let wavData = WAVEncoder.encodePCM16kMono(pcmData)

        switch profile.kind {
        case .localSenseVoice:
            throw ASRError.localInferenceFailed("local inference removed")
        case .bailianRealtimeWS, .bailianInferenceWS:
            return try await BailianStreamingASRSession.transcribeBufferedPCM(pcmData, profile: effectiveProfile, hotwords: hotwords)
        case .bailianMultimodal:
            return try await transcribeBailianMultimodal(wavData: wavData, profile: effectiveProfile, hotwords: hotwords, contextTexts: contextTexts)
        case .deepseekASR:
            return try await transcribeDeepSeekASR(wavData: wavData, profile: effectiveProfile)
        case .openAIWhisper:
            return try await transcribeOpenAIWhisper(wavData: wavData, profile: effectiveProfile)
        case .doubaoStreaming:
            return try await DoubaoStreamingASRSession.transcribeBufferedPCM(pcmData, profile: effectiveProfile, hotwords: hotwords, contextTexts: contextTexts)
        }
    }

    /// Scales the HTTP ASR timeout with audio duration so long recordings sent to a fallback
    /// provider are not cut off by the short timeout that suits brief dictations.
    public static func adaptiveTimeoutSeconds(baseTimeout: Double, pcmByteCount: Int) -> Double {
        let durationSeconds = Double(max(0, pcmByteCount)) / 32_000.0
        let adaptive = min(180.0, 10.0 + durationSeconds * 0.5)
        return max(max(5.0, baseTimeout), adaptive)
    }

    public static func makeBailianContextText(
        hotwords: HotwordTable,
        contextTexts: [String],
        maxTotalChars: Int = 300
    ) -> String? {
        guard maxTotalChars > 0 else { return nil }
        var parts: [String] = []
        let words = HotwordInjector.asrHotwords(hotwords)
        if !words.isEmpty {
            parts.append(words.joined(separator: "、"))
        }
        let cleanedContext = contextTexts
            .map { ActiveContextReader.sanitizeContextText($0, maxLength: 150).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !cleanedContext.isEmpty {
            parts.append(cleanedContext.joined(separator: " "))
        }
        guard !parts.isEmpty else { return nil }
        let combined = String(parts.joined(separator: "\n").prefix(maxTotalChars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return combined.isEmpty ? nil : combined
    }

    public static func makeBailianMultimodalPayload(
        wavData: Data,
        model: String,
        hotwords: HotwordTable = HotwordTable(),
        contextTexts: [String] = []
    ) -> [String: Any] {
        let dataURI = "data:audio/wav;base64,\(wavData.base64EncodedString())"
        var messages: [[String: Any]] = []
        if let contextText = makeBailianContextText(hotwords: hotwords, contextTexts: contextTexts) {
            messages.append([
                "role": "system",
                "content": contextText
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

    private func transcribeBailianMultimodal(
        wavData: Data,
        profile: ASRProfile,
        hotwords: HotwordTable,
        contextTexts: [String]
    ) async throws -> String {
        let nativeURL = BailianNativeASR.endpointURL(model: profile.model, baseURL: profile.baseURL)
        guard let url = nativeURL ?? normalizedEndpointURL(base: profile.baseURL, suffix: "/chat/completions") else {
            throw ASRError.invalidEndpoint(profile.baseURL)
        }

        let payload = nativeURL != nil
            ? BailianNativeASR.makePayload(wavData: wavData, model: profile.model, hotwords: hotwords, contextTexts: contextTexts)
            : Self.makeBailianMultimodalPayload(wavData: wavData, model: profile.model, hotwords: hotwords, contextTexts: contextTexts)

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

    private func transcribeOpenAIWhisper(wavData: Data, profile: ASRProfile) async throws -> String {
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
