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

    public init() {}

    deinit {
        stop()
    }

    public func start(
        preferredDeviceUID: String? = nil,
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

        bufferQueue.sync {
            self.pendingPCM.removeAll(keepingCapacity: true)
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
            var sumSq: Double = 0
            for i in 0..<frameLength {
                let s = Double(samples[i]) / 32768.0
                sumSq += s * s
            }
            let rms = sqrt(sumSq / Double(frameLength))
            let normalizedLevel = Float(min(1.0, max(0.0, rms * 5.0)))
            onAudioLevel(normalizedLevel)

            let byteCount = frameLength * MemoryLayout<Int16>.size
            let chunkData = Data(bytes: samples, count: byteCount)

            var chunksToEmit: [Data] = []
            self.bufferQueue.sync {
                guard self.isCapturing else { return }
                self.pendingPCM.append(chunkData)
                while self.pendingPCM.count >= self.targetChunkBytes {
                    let chunk = Data(self.pendingPCM.prefix(self.targetChunkBytes))
                    self.pendingPCM.removeFirst(self.targetChunkBytes)
                    chunksToEmit.append(chunk)
                }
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
