import Foundation
import AVFoundation
import CoreAudio
import AudioToolbox

public enum AudioCaptureError: LocalizedError, Equatable {
    case microphoneOccupied
    case microphoneMuted
    case noAudioInput
    case invalidInputFormat
    case converterCreationFailed
    case engineStartFailed(String)
    case configurationInterrupted

    public var errorDescription: String? {
        switch self {
        case .microphoneOccupied: return "麦克风正被占用"
        case .microphoneMuted: return "麦克风已静音"
        case .noAudioInput: return "无法获取麦克风声音"
        case .invalidInputFormat: return "未检测到可用麦克风"
        case .converterCreationFailed: return "音频初始化失败"
        case .engineStartFailed: return "麦克风启动失败"
        case .configurationInterrupted: return "麦克风切换中断，请重试"
        }
    }

    public static func classifySilentCapture(
        hadAudioFrames: Bool,
        hadNonZeroAudio: Bool,
        inputMuted: Bool,
        occupied: Bool
    ) -> AudioCaptureError? {
        if hadAudioFrames && hadNonZeroAudio {
            return nil
        }
        if !hadAudioFrames {
            return occupied ? .microphoneOccupied : (inputMuted ? .microphoneMuted : .noAudioInput)
        }
        return inputMuted ? .microphoneMuted : (occupied ? .microphoneOccupied : .noAudioInput)
    }

    public static func classifyStartFailure(
        osStatus: OSStatus?,
        otherAppUsingMic: Bool,
        deviceHogged: Bool,
        fallbackDescription: String
    ) -> AudioCaptureError {
        if deviceHogged || otherAppUsingMic {
            return .microphoneOccupied
        }
        if let status = osStatus, isOccupancyOSStatus(status) {
            return .microphoneOccupied
        }
        return .engineStartFailed(fallbackDescription)
    }

    fileprivate static func isOccupancyOSStatus(_ status: OSStatus) -> Bool {
        status == kAudioHardwareIllegalOperationError || status == kAudioUnitErr_CannotDoInCurrentContext
    }
}

public final class AudioCaptureEngine {
    private let targetSampleRate: Double = 16000
    private let targetChunkBytes = 3200 // 100ms of 16kHz 16-bit mono PCM

    // Strict lock ordering: engineLock -> bufferQueue.
    // Never acquire engineLock inside the audio tap callback, and never hold bufferQueue
    // across removeTap / engine.stop() / engine.reset().
    private let engineLock = NSLock()
    private let bufferQueue = DispatchQueue(label: "com.dotsay.audio.buffer")
    private let lifecycleQueue = DispatchQueue(label: "com.dotsay.audio.lifecycle")

    private var engine: AVAudioEngine?
    private var converter: AVAudioConverter?
    private var captureGeneration: UInt64 = 0
    private var configObserver: NSObjectProtocol?
    private var isReconfiguring = false
    private var watchdogWorkItem: DispatchWorkItem?
    private var recoveryWorkItem: DispatchWorkItem?

    private var activePreferredDeviceUID: String?
    private var activeOtherAppUsingMic = false
    private var activeOnPCMChunk: ((Data) -> Void)?
    private var activeOnAudioLevel: ((Float) -> Void)?
    private var activeOnCaptureInterrupted: ((AudioCaptureError) -> Void)?

    private var pendingPCM = Data()
    private var isCapturing = false
    private var hasReceivedAudioFrames = false
    private var hasReceivedNonZeroAudio = false
    private var gainNormalizer = AudioGainNormalizer()
    private var remainingInitialMuteSamples = 0

    public var receivedAnyAudioFrames: Bool {
        bufferQueue.sync { hasReceivedAudioFrames }
    }

    public var receivedNonZeroAudio: Bool {
        bufferQueue.sync { hasReceivedNonZeroAudio }
    }

    /// Downmixes multi-channel (or mono) PCM input into a 1-channel non-interleaved Float32 buffer
    /// using energy-weighted summing with polarity alignment so macOS discrete multi-channel arrays
    /// (such as BuiltInMicrophoneDSPDevice 3ch mode during VoIP calls) never collapse to silence.
    public static func downmixToMonoFloat32(
        from buffer: AVAudioPCMBuffer,
        into monoFormat: AVAudioFormat
    ) -> (buffer: AVAudioPCMBuffer, hasNonZeroSignal: Bool)? {
        let frameLength = Int(buffer.frameLength)
        let channelCount = Int(buffer.format.channelCount)
        guard frameLength > 0,
              channelCount > 0,
              let outBuffer = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: buffer.frameLength),
              let dst = outBuffer.floatChannelData?[0] else {
            return nil
        }
        outBuffer.frameLength = buffer.frameLength

        let commonFormat = buffer.format.commonFormat
        let isInterleaved = buffer.format.isInterleaved

        let readSample: (Int, Int) -> Float
        switch commonFormat {
        case .pcmFormatFloat32:
            guard let channels = buffer.floatChannelData else { return nil }
            if isInterleaved {
                let base = channels[0]
                readSample = { ch, frame in base[frame * channelCount + ch] }
            } else {
                readSample = { ch, frame in channels[ch][frame] }
            }
        case .pcmFormatInt16:
            guard let channels = buffer.int16ChannelData else { return nil }
            let scale: Float = 1.0 / 32768.0
            if isInterleaved {
                let base = channels[0]
                readSample = { ch, frame in Float(base[frame * channelCount + ch]) * scale }
            } else {
                readSample = { ch, frame in Float(channels[ch][frame]) * scale }
            }
        case .pcmFormatInt32:
            guard let channels = buffer.int32ChannelData else { return nil }
            let scale = 1.0 / 2147483648.0
            if isInterleaved {
                let base = channels[0]
                readSample = { ch, frame in Float(Double(base[frame * channelCount + ch]) * scale) }
            } else {
                readSample = { ch, frame in Float(Double(channels[ch][frame]) * scale) }
            }
        default:
            return nil
        }

        var energies = [Double](repeating: 0.0, count: channelCount)
        var totalEnergy = 0.0
        for ch in 0..<channelCount {
            var sumSq = 0.0
            for i in 0..<frameLength {
                let s = Double(readSample(ch, i))
                sumSq += s * s
            }
            energies[ch] = sumSq
            totalEnergy += sumSq
        }

        guard totalEnergy > 1e-18 else {
            for i in 0..<frameLength {
                dst[i] = 0
            }
            return (outBuffer, false)
        }

        var dominantCh = 0
        var dominantEnergy = energies[0]
        for ch in 1..<channelCount where energies[ch] > dominantEnergy {
            dominantEnergy = energies[ch]
            dominantCh = ch
        }

        var weights = [Float](repeating: 0.0, count: channelCount)
        for ch in 0..<channelCount {
            let weight = Float(energies[ch] / totalEnergy)
            var sign: Float = 1.0
            if ch != dominantCh && energies[ch] > 0 && dominantEnergy > 0 {
                var dot = 0.0
                for i in 0..<frameLength {
                    dot += Double(readSample(ch, i)) * Double(readSample(dominantCh, i))
                }
                if dot < -0.5 * sqrt(energies[ch] * dominantEnergy) {
                    sign = -1.0
                }
            }
            weights[ch] = sign * weight
        }

        for i in 0..<frameLength {
            var mixed: Float = 0
            for ch in 0..<channelCount {
                mixed += weights[ch] * readSample(ch, i)
            }
            dst[i] = max(-1.0, min(1.0, mixed))
        }

        return (outBuffer, true)
    }

    private func makeConverterPipeline(
        from inputFormat: AVAudioFormat,
        to outputFormat: AVAudioFormat
    ) throws -> (converter: AVAudioConverter, monoIntermediateFormat: AVAudioFormat?) {
        if inputFormat.channelCount > 1 {
            guard let monoFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: inputFormat.sampleRate,
                channels: 1,
                interleaved: false
            ), let converter = AVAudioConverter(from: monoFormat, to: outputFormat) else {
                throw AudioCaptureError.converterCreationFailed
            }
            converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
            return (converter, monoFormat)
        }

        guard let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else {
            throw AudioCaptureError.converterCreationFailed
        }
        converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
        return (converter, nil)
    }

    public init() {}

    deinit {
        stop()
    }

    public func start(
        preferredDeviceUID: String? = nil,
        initialMuteDurationMs: Int = 0,
        otherAppUsingMic: Bool = false,
        noAudioWatchdogSeconds: TimeInterval? = nil,
        onPCMChunk: @escaping (Data) -> Void,
        onAudioLevel: @escaping (Float) -> Void,
        onCaptureInterrupted: ((AudioCaptureError) -> Void)? = nil
    ) throws {
        engineLock.lock()
        defer { engineLock.unlock() }

        _ = stopLocked(resetFrameFlag: false)

        let trimmedUID = preferredDeviceUID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedUID = (trimmedUID?.isEmpty == false) ? trimmedUID : nil
        let preferredID = normalizedUID.flatMap { AudioDeviceManager.deviceID(forUID: $0) }
        let defaultID = AudioDeviceManager.defaultInputDeviceID()
        let resolvedID = preferredID ?? defaultID

        // Check exclusive hog mode before instantiating AVAudioEngine or touching inputNode.
        if let resolvedID = resolvedID, AudioDeviceManager.isDeviceHoggedByAnotherProcess(resolvedID) {
            throw AudioCaptureError.microphoneOccupied
        }

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode

        try bindPreferredDeviceIfNeeded(
            inputNode: inputNode,
            preferredUID: normalizedUID,
            preferredID: preferredID,
            defaultID: defaultID
        )

        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw otherAppUsingMic ? AudioCaptureError.microphoneOccupied : AudioCaptureError.invalidInputFormat
        }

        guard let outputFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: targetSampleRate,
            channels: 1,
            interleaved: true
        ) else {
            throw AudioCaptureError.converterCreationFailed
        }

        let (converter, monoIntermediateFormat) = try makeConverterPipeline(
            from: inputFormat,
            to: outputFormat
        )

        captureGeneration &+= 1
        let generation = captureGeneration

        let muteSamples = Int((targetSampleRate * Double(max(0, initialMuteDurationMs)) / 1000.0).rounded())
        bufferQueue.sync {
            self.pendingPCM.removeAll(keepingCapacity: true)
            self.gainNormalizer.reset()
            self.remainingInitialMuteSamples = muteSamples
            self.hasReceivedAudioFrames = false
            self.hasReceivedNonZeroAudio = false
            self.isCapturing = true
        }

        self.engine = engine
        self.converter = converter
        self.activePreferredDeviceUID = normalizedUID
        self.activeOtherAppUsingMic = otherAppUsingMic
        self.activeOnPCMChunk = onPCMChunk
        self.activeOnAudioLevel = onAudioLevel
        self.activeOnCaptureInterrupted = onCaptureInterrupted

        installInputTap(
            on: inputNode,
            inputFormat: inputFormat,
            outputFormat: outputFormat,
            converter: converter,
            monoIntermediateFormat: monoIntermediateFormat,
            onPCMChunk: onPCMChunk,
            onAudioLevel: onAudioLevel
        )

        engine.prepare()
        do {
            try engine.start()
        } catch {
            let nsError = error as NSError
            let osStatus = OSStatus(exactly: nsError.code)
            let deviceHogged = AudioDeviceManager.isTargetInputDeviceHogged(forUID: normalizedUID)
            NSLog("[DotSay] Audio engine start failed (code=%d): %@", nsError.code, error.localizedDescription)
            _ = stopLocked(resetFrameFlag: false)
            throw AudioCaptureError.classifyStartFailure(
                osStatus: osStatus,
                otherAppUsingMic: otherAppUsingMic,
                deviceHogged: deviceHogged,
                fallbackDescription: error.localizedDescription
            )
        }

        NSLog(
            "[DotSay] Audio capture started: %uch %.0fHz (downmix=%@) otherAppUsingMic=%@",
            inputFormat.channelCount,
            inputFormat.sampleRate,
            monoIntermediateFormat != nil ? "yes" : "no",
            otherAppUsingMic ? "yes" : "no"
        )

        let effectiveWatchdog = noAudioWatchdogSeconds ?? AudioDeviceManager.recommendedNoAudioWatchdogSeconds(
            transportType: AudioDeviceManager.inputDeviceTransportType(forUID: normalizedUID),
            otherAppUsingMic: otherAppUsingMic
        )
        registerConfigChangeObserverLocked(for: engine, generation: generation)
        scheduleNoAudioWatchdogLocked(
            generation: generation,
            timeout: effectiveWatchdog,
            preferredUID: normalizedUID,
            otherAppUsingMic: otherAppUsingMic
        )
    }

    /// Stops capture and releases all audio hardware resources immediately (0 idle streams).
    /// Returns any trailing PCM bytes smaller than one full chunk.
    /// Does not clear `receivedAnyAudioFrames` so callers can inspect it right after stopping.
    @discardableResult
    public func stop() -> Data {
        engineLock.lock()
        defer { engineLock.unlock() }
        return stopLocked(resetFrameFlag: false)
    }

    @discardableResult
    private func stopLocked(resetFrameFlag: Bool) -> Data {
        captureGeneration &+= 1
        watchdogWorkItem?.cancel()
        watchdogWorkItem = nil
        recoveryWorkItem?.cancel()
        recoveryWorkItem = nil
        if let observer = configObserver {
            NotificationCenter.default.removeObserver(observer)
            configObserver = nil
        }
        isReconfiguring = false
        activePreferredDeviceUID = nil
        activeOtherAppUsingMic = false
        activeOnPCMChunk = nil
        activeOnAudioLevel = nil
        activeOnCaptureInterrupted = nil

        var remaining = Data()
        bufferQueue.sync {
            isCapturing = false
            remaining = pendingPCM
            pendingPCM.removeAll(keepingCapacity: false)
            if resetFrameFlag {
                hasReceivedAudioFrames = false
                hasReceivedNonZeroAudio = false
            }
        }

        if let engine = engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            engine.reset()
        }
        engine = nil
        converter = nil
        return remaining
    }

    private func bindPreferredDeviceIfNeeded(
        inputNode: AVAudioInputNode,
        preferredUID: String?,
        preferredID: AudioDeviceID?,
        defaultID: AudioDeviceID?
    ) throws {
        guard let preferredUID = preferredUID,
              let preferredID = preferredID,
              preferredID != defaultID,
              let audioUnit = inputNode.audioUnit else {
            return
        }

        var mutableID = preferredID
        let status = AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &mutableID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        if status != noErr {
            if AudioCaptureError.isOccupancyOSStatus(status)
                || AudioDeviceManager.isDeviceHoggedByAnotherProcess(preferredID) {
                throw AudioCaptureError.microphoneOccupied
            }
            NSLog(
                "[DotSay] Failed to bind preferred mic UID '%@' (OSStatus %d), falling back to system default.",
                preferredUID,
                status
            )
        }
    }

    private func installInputTap(
        on inputNode: AVAudioInputNode,
        inputFormat: AVAudioFormat,
        outputFormat: AVAudioFormat,
        converter: AVAudioConverter,
        monoIntermediateFormat: AVAudioFormat?,
        onPCMChunk: @escaping (Data) -> Void,
        onAudioLevel: @escaping (Float) -> Void
    ) {
        let ratio = targetSampleRate / inputFormat.sampleRate
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            guard let self = self else { return }

            if buffer.frameLength > 0 {
                self.bufferQueue.sync {
                    if self.isCapturing && !self.hasReceivedAudioFrames {
                        self.hasReceivedAudioFrames = true
                    }
                }
            }

            let conversionInput: AVAudioPCMBuffer
            if let monoFormat = monoIntermediateFormat {
                guard let downmixed = Self.downmixToMonoFloat32(from: buffer, into: monoFormat) else {
                    return
                }
                if downmixed.hasNonZeroSignal {
                    self.bufferQueue.sync {
                        if self.isCapturing && !self.hasReceivedNonZeroAudio {
                            self.hasReceivedNonZeroAudio = true
                        }
                    }
                }
                conversionInput = downmixed.buffer
            } else {
                conversionInput = buffer
            }

            let capacity = AVAudioFrameCount((Double(conversionInput.frameLength) * ratio).rounded(.up) + 32)
            guard let converted = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else {
                return
            }

            var providedInput = false
            var convError: NSError?
            let status = converter.convert(to: converted, error: &convError) { _, outStatus in
                if providedInput {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                providedInput = true
                outStatus.pointee = .haveData
                return conversionInput
            }

            if status == .error || convError != nil {
                return
            }

            let frameLength = Int(converted.frameLength)
            guard frameLength > 0, let channelData = converted.int16ChannelData else { return }

            let samples = channelData[0]
            var detectedMonoSignal = false
            if monoIntermediateFormat == nil {
                for i in 0..<frameLength where samples[i] != 0 {
                    detectedMonoSignal = true
                    break
                }
            }
            var chunksToEmit: [Data] = []
            var normalizedLevel: Float?

            self.bufferQueue.sync {
                guard self.isCapturing else { return }
                if detectedMonoSignal && !self.hasReceivedNonZeroAudio {
                    self.hasReceivedNonZeroAudio = true
                }

                // Skip initial capture window when guarding against built-in speaker start chime bleed.
                let skipCount = min(frameLength, self.remainingInitialMuteSamples)
                if skipCount > 0 {
                    self.remainingInitialMuteSamples -= skipCount
                }

                let activeCount = frameLength - skipCount
                guard activeCount > 0 else { return }

                let activePtr = samples.advanced(by: skipCount)
                normalizedLevel = self.gainNormalizer.processInPlace(activePtr, count: activeCount)

                let byteCount = activeCount * MemoryLayout<Int16>.size
                let chunkData = Data(bytes: activePtr, count: byteCount)
                self.pendingPCM.append(chunkData)
                while self.pendingPCM.count >= self.targetChunkBytes {
                    let chunk = Data(self.pendingPCM.prefix(self.targetChunkBytes))
                    self.pendingPCM.removeFirst(self.targetChunkBytes)
                    chunksToEmit.append(chunk)
                }
            }

            if let level = normalizedLevel {
                onAudioLevel(level)
            }

            for chunk in chunksToEmit {
                onPCMChunk(chunk)
            }
        }
    }

    private func registerConfigChangeObserverLocked(for engine: AVAudioEngine, generation: UInt64) {
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            guard let self = self else { return }
            self.scheduleConfigurationRecovery(generation: generation, delay: 0.08, isRetry: false)
        }
    }

    private func scheduleConfigurationRecovery(generation: UInt64, delay: TimeInterval, isRetry: Bool) {
        engineLock.lock()
        guard captureGeneration == generation,
              activeOnPCMChunk != nil,
              activeOnAudioLevel != nil else {
            engineLock.unlock()
            return
        }
        if !isRetry && isReconfiguring {
            engineLock.unlock()
            return
        }
        recoveryWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.attemptConfigurationRecovery(generation: generation, isRetry: isRetry)
        }
        recoveryWorkItem = work
        engineLock.unlock()

        lifecycleQueue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func attemptConfigurationRecovery(generation: UInt64, isRetry: Bool) {
        var interruptedCallback: ((AudioCaptureError) -> Void)?
        var interruptedError: AudioCaptureError?
        var shouldScheduleRetry = false

        engineLock.lock()
        guard captureGeneration == generation,
              let onPCMChunk = activeOnPCMChunk,
              let onAudioLevel = activeOnAudioLevel else {
            engineLock.unlock()
            return
        }

        isReconfiguring = true
        let preferredUID = activePreferredDeviceUID
        let otherAppUsingMic = activeOtherAppUsingMic
        if let observer = configObserver {
            NotificationCenter.default.removeObserver(observer)
            configObserver = nil
        }
        if let oldEngine = self.engine {
            oldEngine.inputNode.removeTap(onBus: 0)
            oldEngine.stop()
            oldEngine.reset()
        }
        self.engine = nil
        self.converter = nil

        let preferredID = preferredUID.flatMap { AudioDeviceManager.deviceID(forUID: $0) }
        let defaultID = AudioDeviceManager.defaultInputDeviceID()
        let resolvedID = preferredID ?? defaultID

        var candidateEngine: AVAudioEngine?
        do {
            if let resolvedID = resolvedID, AudioDeviceManager.isDeviceHoggedByAnotherProcess(resolvedID) {
                throw AudioCaptureError.microphoneOccupied
            }

            let newEngine = AVAudioEngine()
            candidateEngine = newEngine
            let inputNode = newEngine.inputNode

            try bindPreferredDeviceIfNeeded(
                inputNode: inputNode,
                preferredUID: preferredUID,
                preferredID: preferredID,
                defaultID: defaultID
            )

            let inputFormat = inputNode.outputFormat(forBus: 0)
            guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
                throw otherAppUsingMic ? AudioCaptureError.microphoneOccupied : AudioCaptureError.invalidInputFormat
            }
            guard let outputFormat = AVAudioFormat(
                commonFormat: .pcmFormatInt16,
                sampleRate: targetSampleRate,
                channels: 1,
                interleaved: true
            ) else {
                throw AudioCaptureError.converterCreationFailed
            }
            let (newConverter, monoIntermediateFormat) = try makeConverterPipeline(
                from: inputFormat,
                to: outputFormat
            )

            installInputTap(
                on: inputNode,
                inputFormat: inputFormat,
                outputFormat: outputFormat,
                converter: newConverter,
                monoIntermediateFormat: monoIntermediateFormat,
                onPCMChunk: onPCMChunk,
                onAudioLevel: onAudioLevel
            )
            newEngine.prepare()
            try newEngine.start()

            self.engine = newEngine
            self.converter = newConverter
            candidateEngine = nil
            registerConfigChangeObserverLocked(for: newEngine, generation: generation)
            isReconfiguring = false
            recoveryWorkItem = nil
            NSLog(
                "[DotSay] Audio capture started: %uch %.0fHz (downmix=%@) otherAppUsingMic=%@ (recovery retry=%d)",
                inputFormat.channelCount,
                inputFormat.sampleRate,
                monoIntermediateFormat != nil ? "yes" : "no",
                otherAppUsingMic ? "yes" : "no",
                isRetry ? 1 : 0
            )
        } catch {
            if let failedEngine = candidateEngine {
                failedEngine.inputNode.removeTap(onBus: 0)
                failedEngine.stop()
                failedEngine.reset()
            }
            self.engine = nil
            self.converter = nil
            NSLog(
                "[DotSay] Audio engine recovery failed (retry=%d): %@",
                isRetry ? 1 : 0,
                error.localizedDescription
            )
            if !isRetry {
                isReconfiguring = false
                shouldScheduleRetry = true
            } else {
                let occupied = otherAppUsingMic
                    || AudioDeviceManager.isTargetInputDeviceHogged(forUID: preferredUID)
                    || AudioDeviceManager.isAnotherProcessUsingMicrophone()
                interruptedCallback = activeOnCaptureInterrupted
                interruptedError = occupied ? .microphoneOccupied : .configurationInterrupted
                _ = stopLocked(resetFrameFlag: false)
            }
        }
        engineLock.unlock()

        if shouldScheduleRetry {
            scheduleConfigurationRecovery(generation: generation, delay: 0.25, isRetry: true)
        } else if let err = interruptedError {
            interruptedCallback?(err)
        }
    }

    private func scheduleNoAudioWatchdogLocked(
        generation: UInt64,
        timeout: TimeInterval,
        preferredUID: String?,
        otherAppUsingMic: Bool
    ) {
        watchdogWorkItem?.cancel()
        guard timeout > 0 else {
            watchdogWorkItem = nil
            return
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            var callback: ((AudioCaptureError) -> Void)?
            var errorToReport: AudioCaptureError?

            self.engineLock.lock()
            guard self.captureGeneration == generation else {
                self.engineLock.unlock()
                return
            }
            let gotFrames = self.bufferQueue.sync { self.hasReceivedAudioFrames }
            if !gotFrames {
                let occupied = otherAppUsingMic
                    || AudioDeviceManager.isTargetInputDeviceHogged(forUID: preferredUID)
                    || AudioDeviceManager.isAnotherProcessUsingMicrophone()
                let inputMuted = AudioDeviceManager.isInputMuted(forUID: preferredUID)
                callback = self.activeOnCaptureInterrupted
                errorToReport = AudioCaptureError.classifySilentCapture(
                    hadAudioFrames: false,
                    hadNonZeroAudio: false,
                    inputMuted: inputMuted,
                    occupied: occupied
                ) ?? .noAudioInput
                _ = self.stopLocked(resetFrameFlag: false)
            }
            self.engineLock.unlock()

            if let err = errorToReport {
                callback?(err)
            }
        }
        watchdogWorkItem = work
        lifecycleQueue.asyncAfter(deadline: .now() + timeout, execute: work)
    }
}
