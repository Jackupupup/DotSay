import Foundation

public enum BailianRealtimeEvent: Equatable, Sendable {
    case started
    case delta(String)
    case partial(String)
    case final(String)
    case ignored
}

public enum BailianProtocol {
    public static func authorizedRequest(url: URL, apiKey: String, realtime: Bool) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        if realtime {
            request.setValue("realtime=v1", forHTTPHeaderField: "OpenAI-Beta")
        }
        return request
    }

    public static func realtimeSessionUpdate(model: String, hotwords: HotwordTable) -> Data {
        var session: [String: Any] = ["modalities": ["text"], "input_audio_format": "pcm16", "sample_rate": 16000]
        let words = HotwordInjector.asrHotwords(hotwords)
        if !words.isEmpty { session["vocabulary"] = words.joined(separator: "\n") }
        return json(["type": "session.update", "session": session])
    }

    public static func realtimeAudioAppend(_ pcm: Data) -> Data {
        json(["type": "input_audio_buffer.append", "audio": pcm.base64EncodedString()])
    }

    public static func realtimeCommit() -> Data {
        json(["type": "input_audio_buffer.commit"])
    }

    public static func inferenceTaskStart(taskID: String, model: String, hotwords: HotwordTable) -> Data {
        var parameters: [String: Any] = ["format": "pcm", "sample_rate": 16000]
        let words = HotwordInjector.asrHotwords(hotwords)
        if !words.isEmpty { parameters["vocabulary"] = words.joined(separator: "\n") }
        return json(["header": ["action": "run-task", "task_id": taskID], "payload": ["model": model, "parameters": parameters]])
    }

    public static func inferenceFinish(taskID: String) -> Data {
        json(["header": ["action": "finish-task", "task_id": taskID]])
    }

    public static func parseRealtimeEvent(_ data: Data) -> BailianRealtimeEvent {
        guard let json = object(data) else { return .ignored }
        let type = json["type"] as? String ?? ""
        let text = (json["transcript"] as? String)
            ?? ((json["delta"] as? [String: Any])?["text"] as? String)
            ?? ((json["response"] as? [String: Any])?["text"] as? String)
            ?? ""
        if type.contains("transcript") && type.contains("delta") { return .delta(text) }
        if type.contains("transcript") && (type.contains("done") || type.contains("completed")) { return .final(text) }
        return .ignored
    }

    public static func parseInferenceEvent(_ data: Data) -> BailianRealtimeEvent {
        guard let json = object(data) else { return .ignored }
        let header = json["header"] as? [String: Any] ?? [:]
        let event = (header["event"] as? String) ?? (json["event"] as? String) ?? ""
        let output = json["payload"] as? [String: Any] ?? json["output"] as? [String: Any] ?? [:]
        let text = (output["text"] as? String) ?? (output["transcription"] as? String) ?? ""
        if event == "task-started" { return .started }
        if event == "result-generated" || event == "result" { return .partial(text) }
        if event == "task-finished" { return .final(text) }
        return .ignored
    }

    private static func json(_ value: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])) ?? Data()
    }

    private static func object(_ data: Data) -> [String: Any]? {
        try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}

public final class BailianStreamingASRSession: StreamingASRSession {
    private let profile: ASRProfile
    private let hotwords: HotwordTable
    private var task: URLSessionWebSocketTask?
    private var taskID = UUID().uuidString.lowercased()
    private var transcript = ""
    private var callback: ((String) -> Void)?
    private let lock = NSLock()
    private var closed = false
    private var commitSent = false
    private var inferenceStarted = false
    private var pendingAudio: [Data] = []
    private var finishWaiter: CheckedContinuation<String, Never>?

    public init(profile: ASRProfile, hotwords: HotwordTable = HotwordTable()) {
        self.profile = profile
        self.hotwords = hotwords
    }

    public func start(onPartialText: @escaping (String) -> Void) {
        callback = onPartialText
        guard let endpoint = BailianEndpointResolver.resolve(baseURL: profile.baseURL, model: profile.model) else { return }
        let request = BailianProtocol.authorizedRequest(
            url: endpoint.url,
            apiKey: profile.apiKey,
            realtime: endpoint.transport == .bailianRealtimeWS
        )
        task = URLSession.shared.webSocketTask(with: request)
        task?.resume()
        if endpoint.transport == .bailianRealtimeWS {
            sendJSON(BailianProtocol.realtimeSessionUpdate(model: profile.model, hotwords: hotwords))
            inferenceStarted = true
        } else {
            sendJSON(BailianProtocol.inferenceTaskStart(taskID: taskID, model: profile.model, hotwords: hotwords))
        }
        receive(transport: endpoint.transport)
    }

    public func sendAudioChunk(_ pcmData: Data) {
        guard !pcmData.isEmpty else { return }
        guard let endpoint = BailianEndpointResolver.resolve(baseURL: profile.baseURL, model: profile.model) else { return }
        lock.lock()
        let shouldBuffer = endpoint.transport == .bailianInferenceWS && !inferenceStarted
        if closed { lock.unlock(); return }
        if shouldBuffer {
            pendingAudio.append(pcmData)
            lock.unlock()
            return
        }
        lock.unlock()
        sendAudio(pcmData, transport: endpoint.transport)
    }

    public func finish(finalPCM: Data) async throws -> String {
        sendAudioChunk(finalPCM)
        guard let endpoint = BailianEndpointResolver.resolve(baseURL: profile.baseURL, model: profile.model), task != nil else {
            return transcript
        }
        markCommitSent()
        if endpoint.transport == .bailianRealtimeWS {
            sendJSON(BailianProtocol.realtimeCommit())
        } else {
            sendJSON(BailianProtocol.inferenceFinish(taskID: taskID))
        }
        let result = await waitForFinal(timeoutNanoseconds: 5_000_000_000)
        close()
        return result
    }

    public func cancel() {
        lock.lock()
        closed = true
        let waiter = finishWaiter
        finishWaiter = nil
        lock.unlock()
        waiter?.resume(returning: transcript)
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
    }

    public static func transcribeBufferedPCM(
        _ pcm: Data,
        profile: ASRProfile,
        hotwords: HotwordTable = HotwordTable()
    ) async throws -> String {
        let session = BailianStreamingASRSession(profile: profile, hotwords: hotwords)
        session.start(onPartialText: { _ in })
        return try await session.finish(finalPCM: pcm)
    }

    private func waitForFinal(timeoutNanoseconds: UInt64) async -> String {
        await withTaskGroup(of: String.self) { group in
            group.addTask { [weak self] in
                guard let self else { return "" }
                return await withCheckedContinuation { continuation in
                    self.lock.lock()
                    if self.closed {
                        let value = self.transcript
                        self.lock.unlock()
                        continuation.resume(returning: value)
                    } else {
                        self.finishWaiter = continuation
                        self.lock.unlock()
                    }
                }
            }
            group.addTask { [weak self] in
                try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                guard let self else { return "" }
                self.resumeWaiterWithTranscript()
                return self.transcript
            }
            let value = await group.next() ?? transcript
            group.cancelAll()
            return value
        }
    }

    private func resumeWaiterWithTranscript() {
        lock.lock()
        let waiter = finishWaiter
        finishWaiter = nil
        lock.unlock()
        waiter?.resume(returning: transcript)
    }

    private func markCommitSent() {
        lock.lock()
        commitSent = true
        lock.unlock()
    }

    private func sendAudio(_ pcmData: Data, transport: ASRTransport) {
        if transport == .bailianRealtimeWS {
            sendJSON(BailianProtocol.realtimeAudioAppend(pcmData))
        } else {
            task?.send(.data(pcmData)) { _ in }
        }
    }

    private func flushPendingAudio() {
        lock.lock()
        let buffered = pendingAudio
        pendingAudio.removeAll()
        lock.unlock()
        for chunk in buffered { sendAudio(chunk, transport: .bailianInferenceWS) }
    }

    private func close() {
        lock.lock()
        closed = true
        let waiter = finishWaiter
        finishWaiter = nil
        lock.unlock()
        waiter?.resume(returning: transcript)
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
    }

    private func sendJSON(_ data: Data) {
        guard let text = String(data: data, encoding: .utf8) else { return }
        task?.send(.string(text)) { _ in }
    }

    private func receive(transport: ASRTransport) {
        task?.receive { [weak self] result in
            guard let self else { return }
            if case .success(.string(let text)) = result, let data = text.data(using: .utf8) {
                let event = transport == .bailianRealtimeWS
                    ? BailianProtocol.parseRealtimeEvent(data)
                    : BailianProtocol.parseInferenceEvent(data)
                switch event {
                case .started:
                    self.lock.lock()
                    self.inferenceStarted = true
                    self.lock.unlock()
                    self.flushPendingAudio()
                case .delta(let value):
                    if !value.isEmpty { self.transcript += value; self.callback?(self.transcript) }
                case .partial(let value):
                    if !value.isEmpty { self.transcript = value; self.callback?(value) }
                case .final(let value):
                    if !value.isEmpty { self.transcript = value; self.callback?(value) }
                    self.resumeWaiterWithTranscript()
                case .ignored: break
                }
            }
            self.lock.lock()
            let shouldContinue = !self.closed
            self.lock.unlock()
            if shouldContinue { self.receive(transport: transport) }
        }
    }
}
