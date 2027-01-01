import Foundation

/// Alibaba Cloud's newer short-audio ASR models are not served by the OpenAI-compatible endpoint that
/// `qwen3-asr-flash` uses. They need the native endpoint on the same host, with the same API key.
///
/// The choice is made locally from the model ID and host before the request is built, so it never costs
/// an extra round trip. Unlisted models and third-party relays keep using the compatible endpoint.
///
/// These models write spoken numbers and dates in written form by default, so no ITN field is sent.
/// https://help.aliyun.com/zh/model-studio/qwen-audio-asr-http-api
enum BailianNativeASR {
    /// Synchronous short-audio models only. `-filetrans` and `-streaming` variants use other protocols.
    private static let models: Set<String> = [
        "qwen-audio-4-asr",
        "qwen-audio-3.1-asr-flash",
        "qwen-audio-3.0-asr-flash",
        "fun-asr-flash-2026-06-15"
    ]

    /// The native endpoint, or `nil` when the compatible endpoint should be used.
    static func endpointURL(model: String, baseURL: String) -> URL? {
        guard models.contains(model.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = EndpointValidator.validatedHTTPSURL(from: baseURL)?.host?.lowercased(),
              host.hasSuffix(".aliyuncs.com") else {
            return nil
        }
        return URL(string: "https://\(host)/api/v1/services/aigc/multimodal-generation/generation")
    }

    static func makePayload(
        wavData: Data,
        model: String,
        hotwords: HotwordTable = HotwordTable(),
        contextTexts: [String] = []
    ) -> [String: Any] {
        var messages: [[String: Any]] = []
        if let contextText = HTTPASRClient.makeBailianContextText(hotwords: hotwords, contextTexts: contextTexts) {
            messages.append([
                "role": "system",
                "content": [["text": contextText]]
            ])
        }
        messages.append([
            "role": "user",
            "content": [
                [
                    "type": "input_audio",
                    "input_audio": ["data": "data:audio/wav;base64,\(wavData.base64EncodedString())"]
                ]
            ]
        ])
        return [
            "model": model.trimmingCharacters(in: .whitespacesAndNewlines),
            "input": ["messages": messages],
            "parameters": ["format": "wav", "sample_rate": "16000"]
        ]
    }

    /// The native endpoint answers silence or inaudible audio with HTTP 400 `ASR_RESPONSE_HAVE_NO_WORDS`.
    /// That means "no speech", not a failure, so the caller treats it as empty text.
    static func isNoSpeechResponse(statusCode: Int, data: Data) -> Bool {
        guard statusCode == 400 else { return false }
        return String(decoding: data, as: UTF8.self).contains("ASR_RESPONSE_HAVE_NO_WORDS")
    }

    /// `nil` means the response is not a recognition result. A result without text is treated as no speech;
    /// `ASRFailoverExecutor` still moves to the next provider if the recording had audible speech.
    static func parseText(from data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let output = json["output"] as? [String: Any] else {
            return nil
        }
        return output["text"] as? String ?? ""
    }
}
