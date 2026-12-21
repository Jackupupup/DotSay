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

    public static func makeFullClientRequest(
        uid: String = "dotsay",
        modelName: String = "bigmodel",
        enableITN: Bool = true,
        enablePunctuation: Bool = true,
        showUtterances: Bool = true,
        resultType: String = "full",
        useGzip: Bool = false
    ) throws -> Data {
        let body: [String: Any] = [
            "user": ["uid": uid],
            "audio": [
                "format": "pcm",
                "rate": 16000,
                "bits": 16,
                "channel": 1
            ],
            "request": [
                "model_name": modelName,
                "enable_itn": enableITN,
                "enable_punc": enablePunctuation,
                "show_utterances": showUtterances,
                "result_type": resultType
            ]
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

public final class DoubaoStreamingASRSession: StreamingASRSession, @unchecked Sendable {
    private let config: ASRConfig
    private let finishTimeoutNanoseconds: UInt64
    private let redirectDelegate = SecureRedirectDelegate()
    private let session: URLSession
    private var task: URLSessionWebSocketTask?

    private let lock = NSLock()
    private var pendingChunks: [Data] = []
    private var isConfigSent = false
    private var isClosed = false
    private var isFinished = false
    private var latestText = ""
    private var lastError: Error?
    private var onPartialText: ((String) -> Void)?
    private var finishContinuation: CheckedContinuation<String, Error>?

    public convenience init(profile: ASRProfile) {
        self.init(config: profile.toLegacyASRConfig())
    }

    /// Replays already-recorded 16kHz PCM audio through Doubao streaming ASR (used for fallback backups).
    public static func transcribeBufferedPCM(_ pcmData: Data, profile: ASRProfile) async throws -> String {
        guard !pcmData.isEmpty else { return "" }
        let session = DoubaoStreamingASRSession(profile: profile)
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

    public init(config: ASRConfig, finishTimeoutNanoseconds: UInt64 = 6_000_000_000) {
        self.config = config
        self.finishTimeoutNanoseconds = finishTimeoutNanoseconds
        let urlConfig = URLSessionConfiguration.ephemeral
        urlConfig.timeoutIntervalForRequest = 10
        urlConfig.timeoutIntervalForResource = 120
        self.session = URLSession(configuration: urlConfig, delegate: redirectDelegate, delegateQueue: nil)
    }

    deinit {
        cancel()
        session.invalidateAndCancel()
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

        let wsTask = session.webSocketTask(with: request)
        self.task = wsTask
        wsTask.resume()

        // Start receive loop
        receiveNext()

        // Send initial configuration frame
        do {
            let initFrame = try DoubaoProtocol.makeFullClientRequest()
            wsTask.send(.data(initFrame)) { [weak self] error in
                guard let self = self else { return }
                if let error = error {
                    self.fail(with: ASRError.connectionFailed(error.localizedDescription))
                    return
                }
                self.lock.lock()
                self.isConfigSent = true
                let toFlush = self.pendingChunks
                self.pendingChunks.removeAll()
                let alreadyFinished = self.isFinished
                self.lock.unlock()

                for chunk in toFlush {
                    let frame = DoubaoProtocol.makeAudioFrame(pcmData: chunk, isFinal: false)
                    self.task?.send(.data(frame)) { _ in }
                }

                if alreadyFinished {
                    let finalFrame = DoubaoProtocol.makeAudioFrame(pcmData: Data(), isFinal: true)
                    self.task?.send(.data(finalFrame)) { _ in }
                }
            }
        } catch {
            fail(with: ASRError.connectionFailed(error.localizedDescription))
        }
    }

    public func sendAudioChunk(_ pcmData: Data) {
        guard !pcmData.isEmpty else { return }
        lock.lock()
        if isClosed || isFinished {
            lock.unlock()
            return
        }
        if !isConfigSent {
            pendingChunks.append(pcmData)
            lock.unlock()
            return
        }
        lock.unlock()

        let frame = DoubaoProtocol.makeAudioFrame(pcmData: pcmData, isFinal: false)
        task?.send(.data(frame)) { _ in }
    }

    public func finish(finalPCM: Data) async throws -> String {
        let preflightError: Error? = lock.withLock {
            if let err = lastError, latestText.isEmpty {
                return err
            }
            return nil
        }
        if let err = preflightError {
            throw err
        }

        let (alreadyClosed, existingText, readyToSend): (Bool, String, Bool) = lock.withLock {
            if isClosed {
                return (true, latestText, false)
            }
            isFinished = true
            let ready = isConfigSent
            if !ready && !finalPCM.isEmpty {
                pendingChunks.append(finalPCM)
            }
            return (false, latestText, ready)
        }
        if alreadyClosed {
            return existingText
        }

        if readyToSend {
            let finalFrame = DoubaoProtocol.makeAudioFrame(pcmData: finalPCM, isFinal: true)
            task?.send(.data(finalFrame)) { [weak self] error in
                if let error = error {
                    self?.fail(with: ASRError.connectionFailed(error.localizedDescription))
                }
            }
        }

        // Wait for final server response with timeout
        return try await withThrowingTaskGroup(of: String.self) { group in
            defer {
                group.cancelAll()
                self.cleanupSocket()
            }

            group.addTask {
                try await withTaskCancellationHandler(
                    operation: {
                        try await withCheckedThrowingContinuation { continuation in
                            enum ImmediateOutcome {
                                case returnText(String)
                                case throwError(Error)
                                case wait
                            }
                            let outcome: ImmediateOutcome = self.lock.withLock {
                                if self.isClosed {
                                    if let err = self.lastError, self.latestText.isEmpty {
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
            }
            group.addTask {
                try await Task.sleep(nanoseconds: self.finishTimeoutNanoseconds)
                let text = self.lock.withLock { self.latestText }
                if !text.isEmpty {
                    return text
                }
                throw ASRError.timeout
            }
            return try await group.next() ?? ""
        }
    }

    private func cancelPendingContinuationIfNeeded() {
        let cont: CheckedContinuation<String, Error>? = lock.withLock {
            isClosed = true
            let c = finishContinuation
            finishContinuation = nil
            return c
        }
        cont?.resume(throwing: ASRError.cancelled)
    }

    public func cancel() {
        lock.lock()
        isClosed = true
        pendingChunks.removeAll()
        let cont = finishContinuation
        finishContinuation = nil
        lock.unlock()

        cont?.resume(throwing: ASRError.cancelled)
        cleanupSocket()
    }

    private func receiveNext() {
        task?.receive { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .failure(let error):
                self.lock.lock()
                let text = self.latestText
                let finished = self.isFinished
                self.lock.unlock()
                if finished && !text.isEmpty {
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

    private func updateText(_ text: String, isFinal: Bool) {
        lock.lock()
        latestText = text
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

    private func fail(with error: Error) {
        lock.lock()
        if isClosed {
            lock.unlock()
            return
        }
        isClosed = true
        lastError = error
        let text = latestText
        let cont = finishContinuation
        finishContinuation = nil
        lock.unlock()

        if !text.isEmpty {
            cont?.resume(returning: text)
        } else {
            cont?.resume(throwing: error)
        }
        cleanupSocket()
    }

    private func cleanupSocket() {
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
    }
}
