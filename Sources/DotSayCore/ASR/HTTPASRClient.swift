import Foundation

public final class HTTPASRClient {
    static let sharedSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 30
        cfg.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: cfg)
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

    public func transcribe(pcmData: Data, profile: ASRProfile, hotwords: [String] = []) async throws -> String {
        guard profile.hasValidCredentials else {
            throw ASRError.missingCredentials
        }
        guard !pcmData.isEmpty else {
            return ""
        }

        let wavData = WAVEncoder.encodePCM16kMono(pcmData)

        switch profile.kind {
        case .bailianMultimodal:
            return try await transcribeBailianMultimodal(wavData: wavData, profile: profile)
        case .deepseekASR:
            return try await transcribeDeepSeekASR(wavData: wavData, profile: profile)
        case .openAIWhisper:
            return try await transcribeOpenAIWhisper(wavData: wavData, profile: profile)
        case .doubaoStreaming:
            return try await DoubaoStreamingASRSession.transcribeBufferedPCM(pcmData, profile: profile, hotwords: hotwords)
        }
    }

    public static func deepseekASRURL(from baseURL: String) -> URL? {
        var trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasSuffix("/tools/asr") {
            return URL(string: trimmed)
        }
        return URL(string: trimmed + "/tools/asr")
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
            throw ASRError.serverError(code: UInt32(response.statusCode), message: String(msg.prefix(180)))
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = json["text"] as? String else {
            throw ASRError.connectionFailed("未解析到识别文本")
        }

        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func transcribeBailianMultimodal(wavData: Data, profile: ASRProfile) async throws -> String {
        guard let url = normalizedEndpointURL(base: profile.baseURL, suffix: "/chat/completions") else {
            throw ASRError.invalidEndpoint(profile.baseURL)
        }

        let dataURI = "data:audio/wav;base64,\(wavData.base64EncodedString())"
        let payload: [String: Any] = [
            "model": profile.model.trimmingCharacters(in: .whitespacesAndNewlines),
            "stream": false,
            "messages": [
                [
                    "role": "user",
                    "content": [
                        [
                            "type": "input_audio",
                            "input_audio": ["data": dataURI]
                        ]
                    ]
                ]
            ]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = max(5.0, profile.timeoutSeconds)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(profile.apiKey.trimmingCharacters(in: .whitespacesAndNewlines))", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [])

        let (data, response) = try await perform(request)
        guard (200...299).contains(response.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? ""
            throw ASRError.serverError(code: UInt32(response.statusCode), message: String(msg.prefix(180)))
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
            throw ASRError.serverError(code: UInt32(response.statusCode), message: String(msg.prefix(180)))
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = json["text"] as? String else {
            throw ASRError.connectionFailed("未解析到识别文本")
        }

        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func normalizedEndpointURL(base: String, suffix: String) -> URL? {
        var trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasSuffix(suffix) {
            return URL(string: trimmed)
        }
        return URL(string: trimmed + suffix)
    }

    private func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw ASRError.connectionFailed(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw ASRError.connectionFailed("无效的 HTTP 响应")
        }
        return (data, http)
    }
}
