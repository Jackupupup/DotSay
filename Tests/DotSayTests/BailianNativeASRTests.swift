import Foundation
import Testing
@testable import DotSayCore

/// Records every request and replies with a fixed response. Only used through its own URLSession.
private final class RecordingURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var reply: (status: Int, body: String) = (200, "{}")
    nonisolated(unsafe) static var requests: [(url: URL, headers: [String: String], json: [String: Any])] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var body = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
                body.append(buffer, count: count)
            }
        }
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        Self.requests.append((request.url!, request.allHTTPHeaderFields ?? [:], json))
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.reply.status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.reply.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite("BailianNativeASR", .serialized)
struct BailianNativeASRTests {
    private static let officialURL = "https://dashscope.aliyuncs.com/compatible-mode/v1"
    private static let nativePath = "/api/v1/services/aigc/multimodal-generation/generation"
    private static let nativeReply = #"{"output":{"text":" 明天下午2点半开会。 "}}"#
    private static let compatibleReply = #"{"choices":[{"message":{"content":"好的"}}]}"#

    private func transcribe(
        model: String,
        baseURL: String = officialURL,
        status: Int = 200,
        reply: String
    ) async throws -> String {
        RecordingURLProtocol.reply = (status, reply)
        RecordingURLProtocol.requests = []
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RecordingURLProtocol.self]
        var profile = ASRProfile.bailianDefault()
        profile.model = model
        profile.baseURL = baseURL
        profile.apiKey = "dummy-key"
        return try await HTTPASRClient(session: URLSession(configuration: config))
            .transcribe(pcmData: Data(count: 3200), profile: profile)
    }

    @Test func newModelsUseNativeEndpointWithOneRequest() async throws {
        for model in ["qwen-audio-4-asr", "qwen-audio-3.1-asr-flash", " qwen-audio-3.0-asr-flash ", "fun-asr-flash-2026-06-15"] {
            #expect(try await transcribe(model: model, reply: Self.nativeReply) == "明天下午2点半开会。")
            #expect(RecordingURLProtocol.requests.count == 1)
            let request = try #require(RecordingURLProtocol.requests.first)
            #expect(request.url.absoluteString == "https://dashscope.aliyuncs.com" + Self.nativePath)
            #expect(request.headers["Authorization"] == "Bearer dummy-key")
            #expect(request.json["model"] as? String == model.trimmingCharacters(in: .whitespaces))
            #expect(request.json["parameters"] as? [String: String] == ["format": "wav", "sample_rate": "16000"])
            let input = request.json["input"] as? [String: Any]
            let message = (input?["messages"] as? [[String: Any]])?.first
            let audio = (message?["content"] as? [[String: Any]])?.first?["input_audio"] as? [String: String]
            #expect(audio?["data"]?.hasPrefix("data:audio/wav;base64,") == true)
        }
    }

    @Test func workspaceHostIsKept() async throws {
        let host = "https://ws-x.cn-beijing.maas.aliyuncs.com"
        _ = try await transcribe(model: "qwen-audio-3.1-asr-flash", baseURL: host + "/compatible-mode/v1/", reply: Self.nativeReply)
        #expect(RecordingURLProtocol.requests.first?.url.absoluteString == host + Self.nativePath)
    }

    @Test func otherModelsAndRelaysKeepCompatibleEndpoint() async throws {
        let cases = [
            ("qwen3-asr-flash", Self.officialURL),
            ("some-future-model", Self.officialURL),
            ("qwen-audio-3.1-asr-flash-filetrans", Self.officialURL),
            ("qwen-audio-3.1-asr-flash", "https://relay.example.com/v1"),
            ("qwen-audio-3.1-asr-flash", "https://aliyuncs.com.example.com/v1")
        ]
        for (model, baseURL) in cases {
            #expect(try await transcribe(model: model, baseURL: baseURL, reply: Self.compatibleReply) == "好的")
            #expect(RecordingURLProtocol.requests.map(\.url.absoluteString) == [baseURL + "/chat/completions"])
            // qwen3-asr-flash's ITN garbles Chinese times (下午两点半 → 2:30p.m.), so it must stay off.
            #expect(RecordingURLProtocol.requests.first?.json["asr_options"] == nil)
        }
    }

    @Test func resultWithoutTextMeansNoSpeech() async throws {
        #expect(try await transcribe(model: "qwen-audio-3.1-asr-flash", reply: #"{"output":{"text":null}}"#) == "")
        #expect(try await transcribe(model: "qwen-audio-3.1-asr-flash", reply: #"{"output":{}}"#) == "")
    }

    /// Silence is the connection test's input, so this must not look like a failure.
    @Test func silenceReportedAsNoWordsIsEmptyNotAnError() async throws {
        let reply = #"{"request_id":"x","code":"CLIENT_ERROR","message":"ASR_RESPONSE_HAVE_NO_WORDS"}"#
        #expect(try await transcribe(model: "qwen-audio-3.1-asr-flash", status: 400, reply: reply) == "")
        #expect(RecordingURLProtocol.requests.count == 1)
    }

    @Test func otherClientErrorsStillFail() async {
        await #expect(throws: ASRError.self) {
            try await transcribe(model: "qwen-audio-3.1-asr-flash", status: 400, reply: #"{"code":"CLIENT_ERROR","message":"bad audio"}"#)
        }
    }

    @Test func failuresAreReportedWithoutRetry() async {
        await #expect(throws: ASRError.self) {
            try await transcribe(model: "qwen-audio-3.1-asr-flash", status: 400, reply: #"{"code":"Arrearage"}"#)
        }
        #expect(RecordingURLProtocol.requests.count == 1)
        await #expect(throws: ASRError.self) {
            try await transcribe(model: "qwen-audio-3.1-asr-flash", reply: #"{"request_id":"x"}"#)
        }
    }

    /// Guards new catalog entries: an unsupported protocol or a harmful ITN default only shows up at runtime.
    /// Before adding a model here, check in the vendor docs which endpoint it needs and how it handles ITN.
    @Test func everyCatalogASRModelHasBeenReviewed() {
        let reviewed: Set<String> = [
            "volc.seedasr.sauc.duration", "volc.bigasr.sauc.duration", // enable_itn on
            "qwen-audio-4-asr", "qwen-audio-3.1-asr-flash", // native endpoint, written form by default
            "qwen-audio-3.1-asr-flash-streaming", "qwen3-asr-flash-realtime", "fun-asr-realtime",
            "qwen-audio-4-asr-streaming", "paraformer-realtime-v2",
            "qwen3-asr-flash", // compatible endpoint, ITN left off
            "deepseek-asr" // no ITN parameter
        ]
        let offered = Set(ProviderCatalog.asrVendors.flatMap { $0.recommendedModels.map(\.modelID) })
        #expect(offered == reviewed)
    }

    @Test func doubaoRequestKeepsITNOn() throws {
        // Uncompressed frame: the JSON body is readable after the binary header.
        let frame = try DoubaoProtocol.makeFullClientRequest()
        #expect(String(decoding: frame, as: UTF8.self).contains("\"enable_itn\":true"))
    }

    @Test func nativePayloadPrependsSystemContextWithoutExtraParameters() {
        let table = HotwordTable(entries: [HotwordEntry(word: "DotSay", aliases: ["豆塞"])])
        let payload = BailianNativeASR.makePayload(
            wavData: WAVEncoder.encodePCM16kMono(Data(count: 320)),
            model: "qwen-audio-3.1-asr-flash",
            hotwords: table,
            contextTexts: ["正在修改语音识别"]
        )
        #expect(payload["parameters"] as? [String: String] == ["format": "wav", "sample_rate": "16000"])
        let input = payload["input"] as? [String: Any]
        let messages = input?["messages"] as? [[String: Any]] ?? []
        #expect(messages.count == 2)
        #expect(messages[0]["role"] as? String == "system")
        let content = messages[0]["content"] as? [[String: String]] ?? []
        let text = content.first?["text"] ?? ""
        #expect(text.contains("DotSay"))
        #expect(text.contains("正在修改语音识别"))
        #expect(!text.contains("常见误识"))
        #expect(messages[1]["role"] as? String == "user")
    }
}
