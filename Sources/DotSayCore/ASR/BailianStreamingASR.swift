import Foundation

public enum BailianRealtimeEvent: Equatable, Sendable {
    case started
    case delta(String)
    case partial(String)
    case final(String)
    case finished
    case failed(String)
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

    public static func realtimeSessionUpdate(model _: String, hotwords _: HotwordTable) -> Data {
        let session: [String: Any] = [
            "modalities": ["text"],
            "input_audio_format": "pcm",
            "sample_rate": 16000,
            "turn_detection": NSNull()
        ]
        return json(["event_id": eventID(), "type": "session.update", "session": session])
    }

    public static func realtimeAudioAppend(_ pcm: Data) -> Data {
        json(["event_id": eventID(), "type": "input_audio_buffer.append", "audio": pcm.base64EncodedString()])
    }

    public static func realtimeCommit() -> Data {
        json(["event_id": eventID(), "type": "input_audio_buffer.commit"])
    }

    public static func realtimeFinish() -> Data {
        json(["event_id": eventID(), "type": "session.finish"])
    }

    public static func inferenceTaskStart(taskID: String, model: String, hotwords: HotwordTable) -> Data {
        var parameters: [String: Any] = ["format": "pcm", "sample_rate": 16000]
        let words = HotwordInjector.asrHotwords(hotwords)
        if !words.isEmpty {
            parameters["vocabulary"] = Dictionary(uniqueKeysWithValues: words.map { ($0, 5) })
        }
        return json([
            "header": ["action": "run-task", "task_id": taskID, "streaming": "duplex"],
            "payload": [
                "task_group": "audio",
                "task": "asr",
                "function": "recognition",
                "model": model,
                "parameters": parameters,
                "input": [:]
            ]
        ])
    }

    public static func inferenceFinish(taskID: String) -> Data {
        json([
            "header": ["action": "finish-task", "task_id": taskID, "streaming": "duplex"],
            "payload": ["input": [:]]
        ])
    }

    public static func parseRealtimeEvent(_ data: Data) -> BailianRealtimeEvent {
        guard let json = object(data) else { return .ignored }
        let type = json["type"] as? String ?? ""
        if type == "error" || type.hasSuffix(".failed") {
            return .failed(errorMessage(in: json))
        }
        if type == "session.finished" { return .finished }
        if type.contains("transcription.text") {
            let confirmed = json["text"] as? String ?? ""
            let stash = json["stash"] as? String ?? ""
            return .partial(confirmed + stash)
        }
        let text = (json["transcript"] as? String)
            ?? (json["delta"] as? String)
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
        if event == "task-failed" || event == "error" {
            return .failed(errorMessage(in: json))
        }
        let payload = json["payload"] as? [String: Any] ?? [:]
        let output = payload["output"] as? [String: Any] ?? json["output"] as? [String: Any] ?? [:]
        let sentence = output["sentence"] as? [String: Any] ?? [:]
        let text = (sentence["text"] as? String)
            ?? (output["text"] as? String)
            ?? (output["transcription"] as? String)
            ?? (payload["text"] as? String)
            ?? (payload["transcription"] as? String)
            ?? ""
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

    private static func eventID() -> String {
        "event_\(UUID().uuidString.lowercased())"
    }

    private static func errorMessage(in json: [String: Any]) -> String {
        let error = json["error"] as? [String: Any]
        let payload = json["payload"] as? [String: Any]
        let payloadError = payload?["error"] as? [String: Any]
        let header = json["header"] as? [String: Any]
        let message = (error?["message"] as? String)
            ?? (payloadError?["message"] as? String)
            ?? (json["message"] as? String)
            ?? (header?["message"] as? String)
            ?? (error?["code"] as? String)
            ?? (payloadError?["code"] as? String)
            ?? "百炼 WebSocket 请求失败"
        let sanitized = LogSanitizer.redactSecrets(in: String(message.prefix(240)))
        return sanitized.isEmpty ? "百炼 WebSocket 请求失败" : sanitized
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
    private var audioSent = false
    private var inferenceStarted = false
    private var pendingAudio: [Data] = []
    private var finishWaiter: CheckedContinuation<Result<String, Error>, Never>?
    private var startWaiter: CheckedContinuation<Result<Void, Error>, Never>?
    private var failure: ASRError?

    public init(profile: ASRProfile, hotwords: HotwordTable = HotwordTable()) {
        self.profile = profile
        self.hotwords = hotwords
    }

    public func start(onPartialText: @escaping (String) -> Void) {
        callback = onPartialText
        guard let endpoint = BailianEndpointResolver.resolve(baseURL: profile.baseURL, model: profile.model) else {
            fail(with: .invalidEndpoint(Self.sanitizedEndpoint(profile.baseURL)))
            return
        }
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
        audioSent = true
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
        let state = currentState()
        if let failure = state.failure { throw failure }
        guard let endpoint = BailianEndpointResolver.resolve(baseURL: profile.baseURL, model: profile.model) else {
            throw ASRError.invalidEndpoint(Self.sanitizedEndpoint(profile.baseURL))
        }
        guard state.hasTask else { throw ASRError.connectionFailed("WebSocket 未建立") }
        if endpoint.transport == .bailianInferenceWS {
            try await waitForInferenceStart(timeoutNanoseconds: 5_000_000_000)
        }
        if endpoint.transport == .bailianRealtimeWS {
            if state.hasAudio { sendJSON(BailianProtocol.realtimeCommit()) }
            sendJSON(BailianProtocol.realtimeFinish())
        } else {
            sendJSON(BailianProtocol.inferenceFinish(taskID: taskID))
        }
        let result = try await waitForFinal(timeoutNanoseconds: 5_000_000_000)
        close()
        return result
    }

    public func cancel() {
        lock.lock()
        closed = true
        let waiter = finishWaiter
        finishWaiter = nil
        let startWaiter = startWaiter
        self.startWaiter = nil
        let terminalError = failure ?? ASRError.cancelled
        if failure == nil { failure = terminalError }
        let socket = task
        task = nil
        lock.unlock()
        waiter?.resume(returning: .failure(terminalError))
        startWaiter?.resume(returning: .failure(terminalError))
        socket?.cancel(with: .goingAway, reason: nil)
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

    private func waitForFinal(timeoutNanoseconds: UInt64) async throws -> String {
        let result = await withTaskGroup(of: Result<String, Error>.self) { group in
            group.addTask { [weak self] in
                guard let self else { return .failure(ASRError.connectionFailed("WebSocket 会话已释放")) }
                return await withCheckedContinuation { continuation in
                    self.lock.lock()
                    if let failure = self.failure {
                        self.lock.unlock()
                        continuation.resume(returning: .failure(failure))
                    } else if self.closed {
                        let value = self.transcript
                        self.lock.unlock()
                        continuation.resume(returning: .success(value))
                    } else {
                        self.finishWaiter = continuation
                        self.lock.unlock()
                    }
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                return .failure(ASRError.timeout)
            }
            let value = await group.next() ?? .failure(ASRError.timeout)
            group.cancelAll()
            return value
        }
        if case .failure(let error) = result, let asrError = error as? ASRError {
            if case .timeout = asrError {
                fail(with: asrError)
            }
        }
        return try result.get()
    }

    private func waitForInferenceStart(timeoutNanoseconds: UInt64) async throws {
        let state = currentState()
        if let failure = state.failure { throw failure }
        if inferenceHasStarted() { return }

        let result = await withTaskGroup(of: Result<Void, Error>.self) { group in
            group.addTask { [weak self] in
                guard let self else { return .failure(ASRError.connectionFailed("WebSocket 会话已释放")) }
                return await withCheckedContinuation { continuation in
                    self.lock.lock()
                    if let failure = self.failure {
                        self.lock.unlock()
                        continuation.resume(returning: .failure(failure))
                    } else if self.inferenceStarted {
                        self.lock.unlock()
                        continuation.resume(returning: .success(()))
                    } else {
                        self.startWaiter = continuation
                        self.lock.unlock()
                    }
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                return .failure(ASRError.timeout)
            }
            let value = await group.next() ?? .failure(ASRError.timeout)
            group.cancelAll()
            return value
        }
        if case .failure(let error) = result, let asrError = error as? ASRError {
            if case .timeout = asrError { fail(with: asrError) }
        }
        try result.get()
    }

    private func resumeWaiter(with result: Result<String, Error>) {
        lock.lock()
        let waiter = finishWaiter
        finishWaiter = nil
        lock.unlock()
        waiter?.resume(returning: result)
    }

    private func currentState() -> (failure: ASRError?, hasTask: Bool, hasAudio: Bool) {
        lock.lock()
        let result = (failure, task != nil, audioSent)
        lock.unlock()
        return result
    }

    private func inferenceHasStarted() -> Bool {
        lock.lock()
        let started = inferenceStarted
        lock.unlock()
        return started
    }

    private func fail(with error: ASRError) {
        lock.lock()
        let terminalError = failure ?? error
        if failure == nil { failure = terminalError }
        closed = true
        let waiter = finishWaiter
        finishWaiter = nil
        let startWaiter = startWaiter
        self.startWaiter = nil
        let socket = task
        task = nil
        lock.unlock()
        waiter?.resume(returning: .failure(terminalError))
        startWaiter?.resume(returning: .failure(terminalError))
        socket?.cancel(with: .goingAway, reason: nil)
    }

    private func sendAudio(_ pcmData: Data, transport: ASRTransport) {
        if transport == .bailianRealtimeWS {
            sendJSON(BailianProtocol.realtimeAudioAppend(pcmData))
        } else {
            task?.send(.data(pcmData)) { [weak self] error in
                if let error { self?.fail(with: Self.connectionError(error)) }
            }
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
        let socket = task
        task = nil
        lock.unlock()
        waiter?.resume(returning: .success(transcript))
        socket?.cancel(with: .goingAway, reason: nil)
    }

    private func sendJSON(_ data: Data) {
        guard let text = String(data: data, encoding: .utf8) else {
            fail(with: .connectionFailed("无法编码百炼 WebSocket 请求"))
            return
        }
        task?.send(.string(text)) { [weak self] error in
            if let error { self?.fail(with: Self.connectionError(error)) }
        }
    }

    private func receive(transport: ASRTransport) {
        task?.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(.string(let text)):
                guard let data = text.data(using: .utf8) else {
                    self.fail(with: .connectionFailed("无法解析百炼 WebSocket 响应"))
                    return
                }
                let event = transport == .bailianRealtimeWS
                    ? BailianProtocol.parseRealtimeEvent(data)
                    : BailianProtocol.parseInferenceEvent(data)
                switch event {
                case .started:
                    self.lock.lock()
                    self.inferenceStarted = true
                    let startWaiter = self.startWaiter
                    self.startWaiter = nil
                    self.lock.unlock()
                    self.flushPendingAudio()
                    startWaiter?.resume(returning: .success(()))
                case .delta(let value):
                    if !value.isEmpty { self.transcript += value; self.callback?(self.transcript) }
                case .partial(let value):
                    if !value.isEmpty { self.transcript = value; self.callback?(value) }
                case .final(let value):
                    if !value.isEmpty { self.transcript = value; self.callback?(value) }
                    if transport == .bailianInferenceWS {
                        self.resumeWaiter(with: .success(self.transcript))
                    }
                case .finished:
                    self.resumeWaiter(with: .success(self.transcript))
                case .failed(let message):
                    self.fail(with: .connectionFailed(message))
                case .ignored: break
                }
            case .success(.data):
                break
            case .success:
                break
            case .failure(let error):
                self.fail(with: Self.connectionError(error))
            }
            self.lock.lock()
            let shouldContinue = !self.closed
            self.lock.unlock()
            if shouldContinue { self.receive(transport: transport) }
        }
    }

    private static func connectionError(_ error: Error) -> ASRError {
        let message = LogSanitizer.redactSecrets(in: String(error.localizedDescription.prefix(240)))
        return .connectionFailed(message.isEmpty ? "WebSocket 连接失败" : message)
    }

    private static func sanitizedEndpoint(_ value: String) -> String {
        LogSanitizer.redactSecrets(in: String(value.prefix(240)))
    }
}
