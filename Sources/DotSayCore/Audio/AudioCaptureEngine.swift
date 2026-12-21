import Foundation
import AVFoundation
import CoreAudio
import AudioToolbox

public enum AudioCaptureError: LocalizedError {
    case invalidInputFormat
    case converterCreationFailed
    case engineStartFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidInputFormat: return "未检测到可用的麦克风输入格式"
        case .converterCreationFailed: return "无法初始化 16kHz 音频转换器"
        case .engineStartFailed(let msg): return "录音引擎启动失败：\(msg)"
        }
    }
}

public final class AudioCaptureEngine {
    private let targetSampleRate: Double = 16000
    private let targetChunkBytes = 3200 // 100ms of 16kHz 16-bit mono PCM

    private var engine: AVAudioEngine?
    private var converter: AVAudioConverter?
    private let bufferQueue = DispatchQueue(label: "com.dotsay.audio.buffer")
    private var pendingPCM = Data()
    private var isCapturing = false
    private var gainNormalizer = AudioGainNormalizer()
    private var remainingInitialMuteSamples = 0

    public init() {}

    deinit {
        stop()
    }

    public func start(
        preferredDeviceUID: String? = nil,
        initialMuteDurationMs: Int = 0,
        onPCMChunk: @escaping (Data) -> Void,
        onAudioLevel: @escaping (Float) -> Void
    ) throws {
        stop()

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode

        if let uid = preferredDeviceUID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !uid.isEmpty,
           let targetDeviceID = AudioDeviceManager.deviceID(forUID: uid),
           let audioUnit = inputNode.audioUnit {
            var mutableID = targetDeviceID
            let status = AudioUnitSetProperty(
                audioUnit,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &mutableID,
                UInt32(MemoryLayout<AudioDeviceID>.size)
            )
            if status != noErr {
                NSLog("[DotSay] Failed to bind preferred mic UID '%@' (OSStatus %d), falling back to system default.", uid, status)
            }
        }

        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw AudioCaptureError.invalidInputFormat
        }

        guard let outputFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: targetSampleRate,
            channels: 1,
            interleaved: true
        ) else {
            throw AudioCaptureError.converterCreationFailed
        }

        guard let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else {
            throw AudioCaptureError.converterCreationFailed
        }
        converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue

        let muteSamples = Int((targetSampleRate * Double(max(0, initialMuteDurationMs)) / 1000.0).rounded())
        bufferQueue.sync {
            self.pendingPCM.removeAll(keepingCapacity: true)
            self.gainNormalizer.reset()
            self.remainingInitialMuteSamples = muteSamples
            self.isCapturing = true
        }

        self.engine = engine
        self.converter = converter

        let ratio = targetSampleRate / inputFormat.sampleRate
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            guard let self = self else { return }

            let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up) + 32)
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
                return buffer
            }

            if status == .error || convError != nil {
                return
            }

            let frameLength = Int(converted.frameLength)
            guard frameLength > 0, let channelData = converted.int16ChannelData else { return }

            let samples = channelData[0]
            var chunksToEmit: [Data] = []
            var normalizedLevel: Float?

            self.bufferQueue.sync {
                guard self.isCapturing else { return }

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

        engine.prepare()
        do {
            try engine.start()
        } catch {
            stop()
            throw AudioCaptureError.engineStartFailed(error.localizedDescription)
        }
    }

    /// Stops capture and releases all audio hardware resources immediately (0 idle streams).
    /// Returns any trailing PCM bytes smaller than one full chunk.
    @discardableResult
    public func stop() -> Data {
        var remaining = Data()
        bufferQueue.sync {
            isCapturing = false
            remaining = pendingPCM
            pendingPCM.removeAll(keepingCapacity: false)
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
}
