import Foundation

public enum DoubaoServerFrame: Equatable, Sendable {
    case fullResponse(text: String, sequence: Int32?, isFinal: Bool)
    case error(code: UInt32, message: String)
    case ignored
}

public enum DoubaoProtocolError: Error, Equatable {
    case frameTooShort
    case invalidPayloadLength
    case invalidJSON
}

public enum DoubaoProtocol {
    public static let protocolVersion: UInt8 = 0x1
    public static let headerSizeWords: UInt8 = 0x1 // 4 bytes

    // Message types (high nibble of byte 1)
    public static let msgFullClientRequest: UInt8 = 0x1
    public static let msgAudioOnlyRequest: UInt8 = 0x2
    public static let msgFullServerResponse: UInt8 = 0x9
    public static let msgServerErrorResponse: UInt8 = 0xF

    // Serialization (high nibble of byte 2)
    public static let serializationNone: UInt8 = 0x0
    public static let serializationJSON: UInt8 = 0x1

    // Compression (low nibble of byte 2)
    public static let compressionNone: UInt8 = 0x0
    public static let compressionGzip: UInt8 = 0x1

    public static func supportsNonstream(endpoint: String) -> Bool {
        let trimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let path = URL(string: trimmed)?.path.lowercased() else {
            return false
        }
        return path.contains("bigmodel_async")
    }

    public static func makeFullClientRequest(
        uid: String = "dotsay",
        modelName: String = "bigmodel",
        enableITN: Bool = true,
        enablePunctuation: Bool = true,
        showUtterances: Bool = true,
        resultType: String = "full",
        enableNonstream: Bool = true,
        hotwords: [String] = [],
        contextTexts: [String] = [],
        useGzip: Bool = false
    ) throws -> Data {
        var requestBody: [String: Any] = [
            "model_name": modelName,
            "enable_itn": enableITN,
            "enable_punc": enablePunctuation,
            "enable_nonstream": enableNonstream,
            "show_utterances": showUtterances,
            "result_type": resultType
        ]

        let sanitizedHotwords = sanitizeHotwords(hotwords)
        let sanitizedContextTexts = sanitizeContextTexts(contextTexts)
        if !sanitizedHotwords.isEmpty || !sanitizedContextTexts.isEmpty {
            var contextObj: [String: Any] = [:]
            if !sanitizedHotwords.isEmpty {
                contextObj["hotwords"] = sanitizedHotwords.map { ["word": $0] }
            }
            if !sanitizedContextTexts.isEmpty {
                contextObj["context_type"] = "dialog_ctx"
                contextObj["context_data"] = sanitizedContextTexts.map { ["text": $0] }
            }
            if let contextData = try? JSONSerialization.data(withJSONObject: contextObj, options: [.sortedKeys]),
               let contextString = String(data: contextData, encoding: .utf8) {
                requestBody["corpus"] = ["context": contextString]
            }
        }

        let body: [String: Any] = [
            "user": ["uid": uid],
            "audio": [
                "format": "pcm",
                "rate": 16000,
                "bits": 16,
                "channel": 1
            ],
            "request": requestBody
        ]

        let rawJSON = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        let payload: Data
        let compressionByte: UInt8
        if useGzip {
            payload = try GzipCodec.compress(rawJSON)
            compressionByte = compressionGzip
        } else {
            payload = rawJSON
            compressionByte = compressionNone
        }

        var frame = Data()
        frame.append((protocolVersion << 4) | headerSizeWords)
        frame.append((msgFullClientRequest << 4) | 0x0)
        frame.append((serializationJSON << 4) | compressionByte)
        frame.append(0x00)
        appendUInt32BE(&frame, UInt32(payload.count))
        frame.append(payload)
        return frame
    }

    public static func makeAudioFrame(pcmData: Data, isFinal: Bool) -> Data {
        let flags: UInt8 = isFinal ? 0x2 : 0x0
        var frame = Data(capacity: 8 + pcmData.count)
        frame.append((protocolVersion << 4) | headerSizeWords)
        frame.append((msgAudioOnlyRequest << 4) | flags)
        frame.append((serializationNone << 4) | compressionNone)
        frame.append(0x00)
        appendUInt32BE(&frame, UInt32(pcmData.count))
        frame.append(pcmData)
        return frame
    }

    public static func parseServerFrame(_ data: Data) throws -> DoubaoServerFrame {
        guard data.count >= 4 else {
            throw DoubaoProtocolError.frameTooShort
        }

        let headerSize = Int(data[0] & 0x0F) * 4
        guard headerSize >= 4, data.count >= headerSize else {
            throw DoubaoProtocolError.frameTooShort
        }

        let messageType = data[1] >> 4
        let flags = data[1] & 0x0F
        let serialization = data[2] >> 4
        let compression = data[2] & 0x0F

        var offset = headerSize

        if messageType == msgServerErrorResponse {
            guard data.count >= offset + 8 else {
                throw DoubaoProtocolError.frameTooShort
            }
            let errorCode = readUInt32BE(data, at: offset)
            offset += 4
            let msgLen = Int(readUInt32BE(data, at: offset))
            offset += 4
            guard data.count >= offset + msgLen else {
                throw DoubaoProtocolError.invalidPayloadLength
            }
            var msgBytes = data.subdata(in: offset..<(offset + msgLen))
            if compression == compressionGzip {
                msgBytes = (try? GzipCodec.decompress(msgBytes)) ?? msgBytes
            }
            let message = String(data: msgBytes, encoding: .utf8) ?? "Unknown server error"
            return .error(code: errorCode, message: message)
        }

        guard messageType == msgFullServerResponse else {
            return .ignored
        }

        var sequence: Int32?
        if (flags & 0x01) != 0 {
            guard data.count >= offset + 4 else {
                throw DoubaoProtocolError.frameTooShort
            }
            sequence = Int32(bitPattern: readUInt32BE(data, at: offset))
            offset += 4
        }

        let isFinal = (flags & 0x02) != 0 || ((sequence ?? 0) < 0)

        guard data.count >= offset + 4 else {
            throw DoubaoProtocolError.frameTooShort
        }
        let payloadLen = Int(readUInt32BE(data, at: offset))
        offset += 4

        guard data.count >= offset + payloadLen else {
            throw DoubaoProtocolError.invalidPayloadLength
        }

        var payload = data.subdata(in: offset..<(offset + payloadLen))
        if compression == compressionGzip {
            payload = try GzipCodec.decompress(payload)
        }

        guard serialization == serializationJSON || serialization == serializationNone else {
            return .fullResponse(text: "", sequence: sequence, isFinal: isFinal)
        }

        if payload.isEmpty {
            return .fullResponse(text: "", sequence: sequence, isFinal: isFinal)
        }

        guard let obj = try? JSONSerialization.jsonObject(with: payload) as? [String: Any] else {
            throw DoubaoProtocolError.invalidJSON
        }

        let text = extractTranscript(from: obj)
        return .fullResponse(text: text, sequence: sequence, isFinal: isFinal)
    }

    private static func sanitizeHotwords(_ words: [String], limit: Int = 50) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in words {
            let word = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !word.isEmpty, word.count <= 40 else { continue }
            if seen.insert(word.lowercased()).inserted {
                result.append(word)
                if result.count >= limit { break }
            }
        }
        return result
    }

    private static func sanitizeContextTexts(_ texts: [String], maxItems: Int = 3, maxTotalChars: Int = 300) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        var remaining = maxTotalChars
        for raw in texts {
            guard result.count < maxItems, remaining > 0 else { break }
            let cleaned = ActiveContextReader.sanitizeContextText(raw, maxLength: remaining)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty, seen.insert(cleaned.lowercased()).inserted else { continue }
            result.append(cleaned)
            remaining -= cleaned.count
        }
        return result
    }

    private static func extractTranscript(from root: [String: Any]) -> String {
        if let result = root["result"] as? [String: Any] {
            if let text = result["text"] as? String, !text.isEmpty {
                return text
            }
            if let utterances = result["utterances"] as? [[String: Any]] {
                let joined = utterances.compactMap { $0["text"] as? String }.joined()
                if !joined.isEmpty {
                    return joined
                }
            }
        }
        if let resultList = root["result"] as? [[String: Any]] {
            let joined = resultList.compactMap { $0["text"] as? String }.joined()
            if !joined.isEmpty {
                return joined
            }
        }
        return ""
    }

    private static func appendUInt32BE(_ data: inout Data, _ value: UInt32) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { bytes in
            data.append(contentsOf: bytes)
        }
    }

    private static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
        let b0 = UInt32(data[data.startIndex + offset])
        let b1 = UInt32(data[data.startIndex + offset + 1])
        let b2 = UInt32(data[data.startIndex + offset + 2])
        let b3 = UInt32(data[data.startIndex + offset + 3])
        return (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
    }
}

/// Serializes WebSocket frame sends in strict FIFO order so audio chunks and final frames
/// can never overtake the initial config frame or earlier buffered audio chunks.
public final class DoubaoSerialFrameSender: @unchecked Sendable {
    public typealias TransportSend = @Sendable (Data, @escaping @Sendable (Error?) -> Void) -> Void

    private let lock = NSLock()
    private var transportSend: TransportSend?
    private var queue: [Data] = []
    private var isSending = false
    private var isStopped = false
    private var isFinalized = false
    private var onError: (@Sendable (Error) -> Void)?

    public init() {}

    public func attach(
        transportSend: @escaping TransportSend,
        onError: @escaping @Sendable (Error) -> Void
    ) {
        lock.lock()
        guard !isStopped else {
            lock.unlock()
            return
        }
        self.transportSend = transportSend
        self.onError = onError
        let next = dequeueNextIfIdleLocked()
        lock.unlock()
        if let frame = next {
            dispatchLoop(initialFrame: frame)
        }
    }

    public func enqueue(_ frame: Data) {
        lock.lock()
        guard !isStopped, !isFinalized else {
            lock.unlock()
            return
        }
        queue.append(frame)
        let next = dequeueNextIfIdleLocked()
        lock.unlock()
        if let frame = next {
            dispatchLoop(initialFrame: frame)
        }
    }

    /// Atomically enqueues the final frame and rejects any subsequent non-final enqueues.
    public func enqueueFinal(_ frame: Data) {
        lock.lock()
        guard !isStopped, !isFinalized else {
            lock.unlock()
            return
        }
        isFinalized = true
        queue.append(frame)
        let next = dequeueNextIfIdleLocked()
        lock.unlock()
        if let frame = next {
            dispatchLoop(initialFrame: frame)
        }
    }

    public func stop() {
        lock.lock()
        isStopped = true
        queue.removeAll()
        isSending = false
        transportSend = nil
        onError = nil
        lock.unlock()
    }

    private func dequeueNextIfIdleLocked() -> Data? {
        guard !isStopped, !isSending, transportSend != nil, !queue.isEmpty else {
            return nil
        }
        isSending = true
        return queue.removeFirst()
    }

    private final class DispatchStepState: @unchecked Sendable {
        let lock = NSLock()
        var finishedSynchronously = false
        var syncNextFrame: Data?
        var didReturnFromSend = false
    }

    private func dispatchLoop(initialFrame: Data) {
        var currentFrame: Data? = initialFrame
        while let frame = currentFrame {
            currentFrame = nil
            let sendFn: TransportSend? = lock.withLock {
                isStopped ? nil : transportSend
            }
            guard let sendFn else { return }

            let stepState = DispatchStepState()

            sendFn(frame) { [weak self] error in
                guard let self else { return }
                if let error {
                    let errHandler: (@Sendable (Error) -> Void)? = self.lock.withLock {
                        guard !self.isStopped else { return nil }
                        self.isStopped = true
                        self.isSending = false
                        self.queue.removeAll()
                        let h = self.onError
                        self.transportSend = nil
                        self.onError = nil
                        return h
                    }
                    errHandler?(error)
                    return
                }

                let next: Data? = self.lock.withLock {
                    self.isSending = false
                    return self.dequeueNextIfIdleLocked()
                }
                guard let nextFrame = next else { return }

                let shouldContinueAsync: Bool = stepState.lock.withLock {
                    if stepState.didReturnFromSend {
                        return true
                    } else {
                        stepState.finishedSynchronously = true
                        stepState.syncNextFrame = nextFrame
                        return false
                    }
                }
                if shouldContinueAsync {
                    self.dispatchLoop(initialFrame: nextFrame)
                }
            }

            let nextSync: Data? = stepState.lock.withLock {
                stepState.didReturnFromSend = true
                return stepState.finishedSynchronously ? stepState.syncNextFrame : nil
            }
            currentFrame = nextSync
        }
    }
}

public final class DoubaoStreamingASRSession: StreamingASRSession, @unchecked Sendable {
    private static let sharedRedirectDelegate = SecureRedirectDelegate()
    private static let sharedSession: URLSession = {
        let urlConfig = URLSessionConfiguration.ephemeral
        urlConfig.urlCache = nil
        urlConfig.httpCookieStorage = nil
        urlConfig.httpShouldSetCookies = false
        urlConfig.timeoutIntervalForRequest = 30
        urlConfig.timeoutIntervalForResource = 240
        return URLSession(configuration: urlConfig, delegate: sharedRedirectDelegate, delegateQueue: nil)
    }()

    private let config: ASRConfig
    private let hotwords: HotwordTable
    private let contextTexts: [String]
    let finishTimeoutNanoseconds: UInt64
    private let usesAdaptiveFinishTimeout: Bool
    private let session: URLSession
    private var task: URLSessionWebSocketTask?
    private let frameSender = DoubaoSerialFrameSender()

    private let lock = NSLock()
    private var isClosed = false
    private var isFinished = false
    private var hasFinalResponse = false
    private var audioBytesReceived = 0
    private var latestText = ""
    private var lastError: Error?
    private var onPartialText: ((String) -> Void)?
    private var finishContinuation: CheckedContinuation<String, Error>?

    public convenience init(
        profile: ASRProfile,
        hotwords: HotwordTable = HotwordTable(),
        contextTexts: [String] = []
    ) {
        let timeoutSeconds = min(max(0.1, profile.timeoutSeconds), 600.0)
        self.init(
            config: profile.toLegacyASRConfig(),
            finishTimeoutNanoseconds: UInt64(timeoutSeconds * 1_000_000_000),
            usesAdaptiveFinishTimeout: true,
            hotwords: hotwords,
            contextTexts: contextTexts
        )
    }

    /// Replays already-recorded 16kHz PCM audio through Doubao streaming ASR (used for fallback backups).
    public static func transcribeBufferedPCM(
        _ pcmData: Data,
        profile: ASRProfile,
        hotwords: HotwordTable = HotwordTable(),
        contextTexts: [String] = []
    ) async throws -> String {
        guard !pcmData.isEmpty else { return "" }
        let durationSeconds = Double(pcmData.count) / 32_000.0
        let timeoutSeconds = max(profile.timeoutSeconds, min(180.0, 10.0 + durationSeconds * 0.5))
        let session = DoubaoStreamingASRSession(
            config: profile.toLegacyASRConfig(),
            finishTimeoutNanoseconds: UInt64(timeoutSeconds * 1_000_000_000),
            usesAdaptiveFinishTimeout: false,
            hotwords: hotwords,
            contextTexts: contextTexts
        )
        session.start(onPartialText: { _ in })

        let chunkSize = 6400 // 200ms slices
        var offset = 0
        while offset + chunkSize < pcmData.count {
            let slice = pcmData.subdata(in: offset..<(offset + chunkSize))
            session.sendAudioChunk(slice)
            offset += chunkSize
        }
        let tail = pcmData.subdata(in: offset..<pcmData.count)
        return try await session.finish(finalPCM: tail)
    }

    public init(
        config: ASRConfig,
        finishTimeoutNanoseconds: UInt64 = 6_000_000_000,
        usesAdaptiveFinishTimeout: Bool = false,
        hotwords: HotwordTable = HotwordTable(),
        contextTexts: [String] = []
    ) {
        self.config = config
        self.finishTimeoutNanoseconds = finishTimeoutNanoseconds
        self.usesAdaptiveFinishTimeout = usesAdaptiveFinishTimeout
        self.hotwords = hotwords
        self.contextTexts = contextTexts
        self.session = Self.sharedSession
    }

    deinit {
        cancel()
    }

    public func start(onPartialText: @escaping (String) -> Void) {
        guard config.hasValidCredentials else {
            lock.lock()
            lastError = ASRError.missingCredentials
            isClosed = true
            lock.unlock()
            return
        }

        let endpointString = config.doubaoEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = EndpointValidator.validatedWSSURL(from: endpointString) else {
            lock.lock()
            lastError = ASRError.invalidEndpoint(endpointString)
            isClosed = true
            lock.unlock()
            return
        }

        let initFrame: Data
        do {
            initFrame = try DoubaoProtocol.makeFullClientRequest(
                enableNonstream: DoubaoProtocol.supportsNonstream(endpoint: endpointString),
                hotwords: HotwordInjector.asrHotwords(hotwords),
                contextTexts: contextTexts
            )
        } catch {
            fail(with: ASRError.connectionFailed(error.localizedDescription))
            return
        }

        var request = URLRequest(url: url)
        request.setValue(config.doubaoResourceId.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "X-Api-Resource-Id")
        request.setValue(UUID().uuidString.lowercased(), forHTTPHeaderField: "X-Api-Connect-Id")

        switch config.doubaoAuthMode {
        case .apiKey:
            request.setValue(config.doubaoApiKey.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "X-Api-Key")
        case .appAndAccessToken:
            request.setValue(config.doubaoAppId.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "X-Api-App-Key")
            request.setValue(config.doubaoAccessToken.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "X-Api-Access-Key")
        }

        lock.lock()
        self.onPartialText = onPartialText
        lock.unlock()

        // Enqueue the initial config frame BEFORE attaching transport so any subsequent
        // sendAudioChunk / finish calls are strictly serialized behind it.
        frameSender.enqueue(initFrame)

        let wsTask = session.webSocketTask(with: request)
        self.task = wsTask
        wsTask.resume()

        // Start receive loop
        receiveNext()

        frameSender.attach(
            transportSend: { frame, completion in
                wsTask.send(.data(frame), completionHandler: completion)
            },
            onError: { [weak self] error in
                self?.fail(with: ASRError.connectionFailed(error.localizedDescription))
            }
        )
    }

    public func sendAudioChunk(_ pcmData: Data) {
        guard !pcmData.isEmpty else { return }
        let frame = DoubaoProtocol.makeAudioFrame(pcmData: pcmData, isFinal: false)
        let shouldEnqueue: Bool = lock.withLock {
            guard !isClosed && !isFinished else { return false }
            audioBytesReceived += pcmData.count
            return true
        }
        guard shouldEnqueue else { return }
        frameSender.enqueue(frame)
    }

    public func finish(finalPCM: Data) async throws -> String {
        let preflightError: Error? = lock.withLock {
            if let err = lastError {
                return err
            }
            return nil
        }
        if let err = preflightError {
            throw err
        }

        let (alreadyClosed, existingText, closedError, finalTextReceived): (Bool, String, Error?, Bool) = lock.withLock {
            if isClosed {
                return (true, latestText, lastError, hasFinalResponse)
            }
            isFinished = true
            return (false, latestText, nil, hasFinalResponse)
        }
        if alreadyClosed {
            if let err = closedError {
                throw err
            }
            return existingText
        }
        if finalTextReceived {
            complete(with: existingText)
            return existingText
        }

        let effectiveFinishTimeout: UInt64
        if usesAdaptiveFinishTimeout {
            let durationSeconds = lock.withLock {
                Double(audioBytesReceived + finalPCM.count) / 32_000.0
            }
            let adaptiveSeconds = min(180.0, 10.0 + durationSeconds * 0.5)
            effectiveFinishTimeout = max(
                finishTimeoutNanoseconds,
                UInt64(adaptiveSeconds * 1_000_000_000)
            )
        } else {
            effectiveFinishTimeout = finishTimeoutNanoseconds
        }

        let finalFrame = DoubaoProtocol.makeAudioFrame(pcmData: finalPCM, isFinal: true)
        frameSender.enqueueFinal(finalFrame)

        enum FinishRaceResult {
            case text(String)
            case timeout
            case abandoned
        }

        // Wait for final server response with timeout
        return try await withThrowingTaskGroup(of: FinishRaceResult.self) { group in
            defer {
                group.cancelAll()
                self.cleanupSocket()
            }

            group.addTask {
                let text = try await withTaskCancellationHandler(
                    operation: {
                        try await withCheckedThrowingContinuation { continuation in
                            enum ImmediateOutcome {
                                case returnText(String)
                                case throwError(Error)
                                case wait
                            }
                            let outcome: ImmediateOutcome = self.lock.withLock {
                                if self.isClosed {
                                    if let err = self.lastError {
                                        return .throwError(err)
                                    }
                                    return .returnText(self.latestText)
                                }
                                self.finishContinuation = continuation
                                return .wait
                            }
                            switch outcome {
                            case .returnText(let text):
                                continuation.resume(returning: text)
                            case .throwError(let err):
                                continuation.resume(throwing: err)
                            case .wait:
                                break
                            }
                        }
                    },
                    onCancel: {
                        self.cancelPendingContinuationIfNeeded()
                    }
                )
                return .text(text)
            }
            group.addTask {
                do {
                    try await Task.sleep(nanoseconds: effectiveFinishTimeout)
                } catch {
                    return .abandoned
                }
                let outcome: (didTimeOut: Bool, continuation: CheckedContinuation<String, Error>?) = self.lock.withLock {
                    guard !self.isClosed else { return (false, nil) }
                    self.isClosed = true
                    self.lastError = ASRError.timeout
                    let cont = self.finishContinuation
                    self.finishContinuation = nil
                    return (true, cont)
                }
                guard outcome.didTimeOut else {
                    // Another path closed the session concurrently. Wait cooperatively so the
                    // result task can deliver its text or error.
                    while !Task.isCancelled {
                        do {
                            try await Task.sleep(nanoseconds: 60_000_000_000)
                        } catch {
                            break
                        }
                    }
                    return .abandoned
                }
                outcome.continuation?.resume(throwing: ASRError.timeout)
                self.cleanupSocket()
                return .timeout
            }
            while let result = try await group.next() {
                switch result {
                case .text(let text):
                    return text
                case .timeout:
                    throw ASRError.timeout
                case .abandoned:
                    continue
                }
            }
            throw ASRError.timeout
        }
    }

    private func cancelPendingContinuationIfNeeded() {
        let cont: CheckedContinuation<String, Error>? = lock.withLock {
            isClosed = true
            if lastError == nil {
                lastError = ASRError.cancelled
            }
            let c = finishContinuation
            finishContinuation = nil
            return c
        }
        cont?.resume(throwing: ASRError.cancelled)
    }

    public func cancel() {
        lock.lock()
        isClosed = true
        if lastError == nil {
            lastError = ASRError.cancelled
        }
        let cont = finishContinuation
        finishContinuation = nil
        lock.unlock()

        frameSender.stop()
        cont?.resume(throwing: ASRError.cancelled)
        cleanupSocket()
    }

    private func receiveNext() {
        task?.receive { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .failure(let error):
                self.lock.lock()
                let alreadyClosed = self.isClosed
                let finalTextReceived = self.hasFinalResponse
                let text = self.latestText
                self.lock.unlock()
                if alreadyClosed {
                    break
                }
                if finalTextReceived {
                    self.complete(with: text)
                } else {
                    self.fail(with: ASRError.connectionFailed(error.localizedDescription))
                }
            case .success(let message):
                switch message {
                case .data(let data):
                    self.handleServerData(data)
                case .string(let str):
                    if let data = str.data(using: .utf8),
                       let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let result = obj["result"] as? [String: Any],
                       let text = result["text"] as? String,
                       !text.isEmpty {
                        self.updateText(text, isFinal: false)
                    }
                @unknown default:
                    break
                }

                self.lock.lock()
                let shouldContinue = !self.isClosed
                self.lock.unlock()
                if shouldContinue {
                    self.receiveNext()
                }
            }
        }
    }

    private func handleServerData(_ data: Data) {
        do {
            let parsed = try DoubaoProtocol.parseServerFrame(data)
            switch parsed {
            case .fullResponse(let text, _, let isFinal):
                if !text.isEmpty {
                    updateText(text, isFinal: isFinal)
                } else if isFinal {
                    lock.lock()
                    let currentText = latestText
                    let finished = isFinished
                    hasFinalResponse = true
                    lock.unlock()
                    if finished {
                        complete(with: currentText)
                    }
                }
            case .error(let code, let message):
                fail(with: ASRError.serverError(code: code, message: LogSanitizer.redactSecrets(in: message)))
            case .ignored:
                break
            }
        } catch {
            // Keep listening on minor parse glitch; timeout handles stalls.
            NSLog("[DotSay] Doubao frame parse warning: %@", LogSanitizer.safeErrorSummary(error))
        }
    }

    func updateText(_ text: String, isFinal: Bool) {
        lock.lock()
        latestText = text
        if isFinal {
            hasFinalResponse = true
        }
        let callback = onPartialText
        let finished = isFinished
        lock.unlock()

        DispatchQueue.main.async {
            callback?(text)
        }

        if isFinal && finished {
            complete(with: text)
        }
    }

    private func complete(with text: String) {
        lock.lock()
        isClosed = true
        let cont = finishContinuation
        finishContinuation = nil
        lock.unlock()

        cont?.resume(returning: text)
        cleanupSocket()
    }

    func fail(with error: Error) {
        lock.lock()
        if isClosed {
            lock.unlock()
            return
        }
        isClosed = true
        lastError = error
        let cont = finishContinuation
        finishContinuation = nil
        lock.unlock()

        cont?.resume(throwing: error)
        cleanupSocket()
    }

    private func cleanupSocket() {
        frameSender.stop()
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
    }
}
