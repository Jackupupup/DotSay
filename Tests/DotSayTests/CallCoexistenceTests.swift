import Foundation
import AVFoundation
import CoreAudio
import AudioToolbox
import Testing
@testable import DotSayCore

@Suite("CallCoexistenceAndMicOccupation")
struct CallCoexistenceTests {
    @Test func callCoexistenceDecisionDisablesDuckingAndChimesWithoutAborting() {
        let muteDecision = CallCoexistenceDecision.resolve(
            otherAppUsingMic: true,
            targetDeviceHogged: false,
            configuredDucking: .mute,
            configuredPlaySounds: true
        )
        #expect(muteDecision.isCallCoexistence == true)
        #expect(muteDecision.shouldAbortAsOccupied == false)
        #expect(muteDecision.effectiveDucking == .off)
        #expect(muteDecision.shouldPlayChimes == false)

        let duckDecision = CallCoexistenceDecision.resolve(
            otherAppUsingMic: true,
            targetDeviceHogged: false,
            configuredDucking: .duck20,
            configuredPlaySounds: true
        )
        #expect(duckDecision.isCallCoexistence == true)
        #expect(duckDecision.shouldAbortAsOccupied == false)
        #expect(duckDecision.effectiveDucking == .off)
        #expect(duckDecision.shouldPlayChimes == false)
    }

    @Test func callCoexistenceDecisionPreservesUserSettingsWhenIdle() {
        let muteDecision = CallCoexistenceDecision.resolve(
            otherAppUsingMic: false,
            targetDeviceHogged: false,
            configuredDucking: .mute,
            configuredPlaySounds: true
        )
        #expect(muteDecision.isCallCoexistence == false)
        #expect(muteDecision.shouldAbortAsOccupied == false)
        #expect(muteDecision.effectiveDucking == .mute)
        #expect(muteDecision.shouldPlayChimes == true)

        let duckDecision = CallCoexistenceDecision.resolve(
            otherAppUsingMic: false,
            targetDeviceHogged: false,
            configuredDucking: .duck20,
            configuredPlaySounds: false
        )
        #expect(duckDecision.isCallCoexistence == false)
        #expect(duckDecision.shouldAbortAsOccupied == false)
        #expect(duckDecision.effectiveDucking == .duck20)
        #expect(duckDecision.shouldPlayChimes == false)
    }

    @Test func callCoexistenceDecisionAbortsWhenTargetDeviceHogged() {
        let hoggedDecision = CallCoexistenceDecision.resolve(
            otherAppUsingMic: true,
            targetDeviceHogged: true,
            configuredDucking: .mute,
            configuredPlaySounds: true
        )
        #expect(hoggedDecision.shouldAbortAsOccupied == true)
        #expect(hoggedDecision.effectiveDucking == .off)
        #expect(hoggedDecision.shouldPlayChimes == false)
    }

    @Test func evaluateOtherProcessInputUsageIgnoresSelfAndOutputOnlyProcesses() {
        let selfPID: pid_t = 4242
        #expect(AudioDeviceManager.evaluateOtherProcessInputUsage(
            processes: [
                ProcessInputUsage(pid: selfPID, isRunningInput: true),
                ProcessInputUsage(pid: 1001, isRunningInput: false),
                ProcessInputUsage(pid: 1002, isRunningInput: false)
            ],
            currentPID: selfPID
        ) == false)

        #expect(AudioDeviceManager.evaluateOtherProcessInputUsage(
            processes: [
                ProcessInputUsage(pid: selfPID, isRunningInput: false),
                ProcessInputUsage(pid: 2002, isRunningInput: true)
            ],
            currentPID: selfPID
        ) == true)
    }

    @Test func evaluateOtherProcessInputUsageIgnoresSystemVoiceDaemon() {
        let selfPID: pid_t = 4242
        // corespeechd (Hey Siri listener) keeps mic input open permanently; it must not count as a call.
        #expect(AudioDeviceManager.evaluateOtherProcessInputUsage(
            processes: [
                ProcessInputUsage(pid: 732, isRunningInput: true, bundleID: "com.apple.CoreSpeech")
            ],
            currentPID: selfPID
        ) == false)

        // A real third-party app recording from the mic still counts.
        #expect(AudioDeviceManager.evaluateOtherProcessInputUsage(
            processes: [
                ProcessInputUsage(pid: 732, isRunningInput: true, bundleID: "com.apple.CoreSpeech"),
                ProcessInputUsage(pid: 2002, isRunningInput: true, bundleID: "us.zoom.xos")
            ],
            currentPID: selfPID
        ) == true)
    }

    @Test func evaluateFallbackInputUsageAvoidsDuplexPlaybackFalsePositives() {
        // Duplex device (e.g. AirPods playing music) must not trigger false call coexistence.
        #expect(AudioDeviceManager.evaluateFallbackInputUsage(
            devices: [
                FallbackInputDeviceState(isHoggedByOther: false, hasOutputChannels: true, isRunningSomewhere: true)
            ]
        ) == false)

        // Input-only device running somewhere means another app is capturing mic input.
        #expect(AudioDeviceManager.evaluateFallbackInputUsage(
            devices: [
                FallbackInputDeviceState(isHoggedByOther: false, hasOutputChannels: false, isRunningSomewhere: true)
            ]
        ) == true)

        // Any hogged device is occupied regardless of output channels or running flag.
        #expect(AudioDeviceManager.evaluateFallbackInputUsage(
            devices: [
                FallbackInputDeviceState(isHoggedByOther: true, hasOutputChannels: true, isRunningSomewhere: false)
            ]
        ) == true)
    }

    @Test func classifyStartFailureReturnsFriendlyOccupancyErrors() {
        let hoggedErr = AudioCaptureError.classifyStartFailure(
            osStatus: nil,
            otherAppUsingMic: false,
            deviceHogged: true,
            fallbackDescription: "raw failure"
        )
        #expect(hoggedErr == .microphoneOccupied)
        #expect(hoggedErr.localizedDescription == "麦克风正被占用")

        let inCallErr = AudioCaptureError.classifyStartFailure(
            osStatus: -50,
            otherAppUsingMic: true,
            deviceHogged: false,
            fallbackDescription: "raw failure"
        )
        #expect(inCallErr == .microphoneOccupied)

        let illegalOpErr = AudioCaptureError.classifyStartFailure(
            osStatus: kAudioHardwareIllegalOperationError,
            otherAppUsingMic: false,
            deviceHogged: false,
            fallbackDescription: "raw failure"
        )
        #expect(illegalOpErr == .microphoneOccupied)

        let cannotDoErr = AudioCaptureError.classifyStartFailure(
            osStatus: kAudioUnitErr_CannotDoInCurrentContext,
            otherAppUsingMic: false,
            deviceHogged: false,
            fallbackDescription: "raw failure"
        )
        #expect(cannotDoErr == .microphoneOccupied)

        let genericErr = AudioCaptureError.classifyStartFailure(
            osStatus: -1,
            otherAppUsingMic: false,
            deviceHogged: false,
            fallbackDescription: "detail"
        )
        #expect(genericErr == .engineStartFailed("detail"))
        #expect(genericErr.localizedDescription == "麦克风启动失败")
        #expect(AudioCaptureError.noAudioInput.localizedDescription == "无法获取麦克风声音")
        #expect(AudioCaptureError.configurationInterrupted.localizedDescription == "麦克风切换中断，请重试")
    }

    @Test func classifySilentCaptureDistinguishesMutedOccupiedAndNoInput() {
        #expect(AudioCaptureError.classifySilentCapture(
            hadAudioFrames: true,
            hadNonZeroAudio: false,
            inputMuted: true,
            occupied: true
        ) == .microphoneMuted)
        #expect(AudioCaptureError.microphoneMuted.localizedDescription == "麦克风已静音")

        #expect(AudioCaptureError.classifySilentCapture(
            hadAudioFrames: true,
            hadNonZeroAudio: false,
            inputMuted: false,
            occupied: true
        ) == .microphoneOccupied)

        #expect(AudioCaptureError.classifySilentCapture(
            hadAudioFrames: true,
            hadNonZeroAudio: false,
            inputMuted: false,
            occupied: false
        ) == .noAudioInput)

        #expect(AudioCaptureError.classifySilentCapture(
            hadAudioFrames: false,
            hadNonZeroAudio: false,
            inputMuted: true,
            occupied: true
        ) == .microphoneOccupied)

        #expect(AudioCaptureError.classifySilentCapture(
            hadAudioFrames: false,
            hadNonZeroAudio: false,
            inputMuted: true,
            occupied: false
        ) == .microphoneMuted)

        #expect(AudioCaptureError.classifySilentCapture(
            hadAudioFrames: true,
            hadNonZeroAudio: true,
            inputMuted: true,
            occupied: true
        ) == nil)
    }

    @Test func slowWakeupTransportAndWatchdogTimeoutsMatchExpectations() {
        #expect(AudioDeviceManager.isSlowWakeupTransport(kAudioDeviceTransportTypeBuiltIn) == false)
        #expect(AudioDeviceManager.isSlowWakeupTransport(kAudioDeviceTransportTypeUSB) == false)
        #expect(AudioDeviceManager.isSlowWakeupTransport(nil) == false)
        #expect(AudioDeviceManager.isSlowWakeupTransport(kAudioDeviceTransportTypeBluetooth) == true)
        #expect(AudioDeviceManager.isSlowWakeupTransport(kAudioDeviceTransportTypeBluetoothLE) == true)
        #expect(AudioDeviceManager.isSlowWakeupTransport(kAudioDeviceTransportTypeContinuityCaptureWireless) == true)
        #expect(AudioDeviceManager.isSlowWakeupTransport(kAudioDeviceTransportTypeAirPlay) == true)

        #expect(AudioDeviceManager.recommendedNoAudioWatchdogSeconds(
            transportType: kAudioDeviceTransportTypeBuiltIn,
            otherAppUsingMic: false
        ) == 1.5)
        #expect(AudioDeviceManager.recommendedNoAudioWatchdogSeconds(
            transportType: kAudioDeviceTransportTypeUSB,
            otherAppUsingMic: true
        ) == 1.5)
        #expect(AudioDeviceManager.recommendedNoAudioWatchdogSeconds(
            transportType: kAudioDeviceTransportTypeBluetooth,
            otherAppUsingMic: false
        ) == 3.0)
        #expect(AudioDeviceManager.recommendedNoAudioWatchdogSeconds(
            transportType: kAudioDeviceTransportTypeBluetooth,
            otherAppUsingMic: true
        ) == 2.0)
        #expect(AudioDeviceManager.recommendedNoAudioWatchdogSeconds(
            transportType: kAudioDeviceTransportTypeContinuityCaptureWireless,
            otherAppUsingMic: false
        ) == 3.0)
        #expect(AudioDeviceManager.recommendedNoAudioWatchdogSeconds(
            transportType: kAudioDeviceTransportTypeAirPlay,
            otherAppUsingMic: true
        ) == 2.0)
    }

    @Test func coreAudioReadOnlyQueriesCompleteSafely() {
        _ = AudioDeviceManager.targetInputDeviceID(forUID: "")
        _ = AudioDeviceManager.isTargetInputDeviceHogged(forUID: "")
        _ = AudioDeviceManager.isAnotherProcessUsingMicrophone()
        _ = AudioDeviceManager.isInputMuted(forUID: "")
        _ = AudioDeviceManager.inputDeviceTransportType(forUID: "")
    }

    private func convertMono48kToInt16_16k(_ monoBuffer: AVAudioPCMBuffer) throws -> [Int16] {
        let outFormat = try #require(AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 16_000,
            channels: 1,
            interleaved: true
        ))
        let converter = try #require(AVAudioConverter(from: monoBuffer.format, to: outFormat))
        converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
        let capacity = AVAudioFrameCount((Double(monoBuffer.frameLength) * (16_000.0 / monoBuffer.format.sampleRate)).rounded(.up) + 32)
        let outBuffer = try #require(AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity))
        var provided = false
        var err: NSError?
        let status = converter.convert(to: outBuffer, error: &err) { _, outStatus in
            if provided {
                outStatus.pointee = .noDataNow
                return nil
            }
            provided = true
            outStatus.pointee = .haveData
            return monoBuffer
        }
        #expect(status != .error)
        #expect(err == nil)
        let count = Int(outBuffer.frameLength)
        guard count > 0, let ptr = outBuffer.int16ChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: ptr, count: count))
    }

    private func maxAbsInt16(_ samples: [Int16]) -> Int {
        samples.map { abs(Int($0)) }.max() ?? 0
    }

    @Test func threeChannelDiscreteInputPreservesEveryActiveChannel() throws {
        let layout = try #require(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 3))
        let inFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000,
            interleaved: false,
            channelLayout: layout
        )
        let monoFormat = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000,
            channels: 1,
            interleaved: false
        ))

        for activeCh in 0..<3 {
            let buf = try #require(AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: 1024))
            buf.frameLength = 1024
            for ch in 0..<3 {
                let ptr = try #require(buf.floatChannelData?[ch])
                for i in 0..<1024 {
                    ptr[i] = (ch == activeCh)
                        ? Float(sin(2.0 * Double.pi * 440.0 * Double(i) / 48_000.0) * 0.5)
                        : 0.0
                }
            }

            let downmixed = try #require(AudioCaptureEngine.downmixToMonoFloat32(from: buf, into: monoFormat))
            #expect(downmixed.hasNonZeroSignal == true)
            let pcm16 = try convertMono48kToInt16_16k(downmixed.buffer)
            #expect(maxAbsInt16(pcm16) > 10_000)
        }
    }

    @Test func threeChannelEqualDominantAntiPhaseAndSilenceDownmixProperly() throws {
        let layout = try #require(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 3))
        let inFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000,
            interleaved: false,
            channelLayout: layout
        )
        let monoFormat = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000,
            channels: 1,
            interleaved: false
        ))

        // Equal in-phase signal on all 3 channels.
        let equalBuf = try #require(AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: 1024))
        equalBuf.frameLength = 1024
        for ch in 0..<3 {
            let ptr = try #require(equalBuf.floatChannelData?[ch])
            for i in 0..<1024 {
                ptr[i] = Float(sin(2.0 * Double.pi * 440.0 * Double(i) / 48_000.0) * 0.5)
            }
        }
        let equalOut = try #require(AudioCaptureEngine.downmixToMonoFloat32(from: equalBuf, into: monoFormat))
        #expect(equalOut.hasNonZeroSignal == true)
        let equalPeak = maxAbsInt16(try convertMono48kToInt16_16k(equalOut.buffer))
        #expect(equalPeak > 10_000 && equalPeak <= 32_767)

        // Signal on ch1 with low noise floor on ch0 and ch2.
        let domBuf = try #require(AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: 1024))
        domBuf.frameLength = 1024
        for ch in 0..<3 {
            let ptr = try #require(domBuf.floatChannelData?[ch])
            for i in 0..<1024 {
                let amp = (ch == 1) ? 0.5 : 0.005
                ptr[i] = Float(sin(2.0 * Double.pi * 440.0 * Double(i) / 48_000.0) * amp)
            }
        }
        let domOut = try #require(AudioCaptureEngine.downmixToMonoFloat32(from: domBuf, into: monoFormat))
        #expect(domOut.hasNonZeroSignal == true)
        #expect(maxAbsInt16(try convertMono48kToInt16_16k(domOut.buffer)) > 10_000)

        // Anti-phase pair (ch1 = -ch0, ch2 = 0) must not cancel to silence.
        let antiBuf = try #require(AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: 1024))
        antiBuf.frameLength = 1024
        for ch in 0..<3 {
            let ptr = try #require(antiBuf.floatChannelData?[ch])
            for i in 0..<1024 {
                let s = Float(sin(2.0 * Double.pi * 440.0 * Double(i) / 48_000.0) * 0.5)
                ptr[i] = ch == 0 ? s : (ch == 1 ? -s : 0.0)
            }
        }
        let antiOut = try #require(AudioCaptureEngine.downmixToMonoFloat32(from: antiBuf, into: monoFormat))
        #expect(antiOut.hasNonZeroSignal == true)
        #expect(maxAbsInt16(try convertMono48kToInt16_16k(antiOut.buffer)) > 10_000)

        // All-zero digital silence must report hasNonZeroSignal == false and output zeros.
        let zeroBuf = try #require(AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: 1024))
        zeroBuf.frameLength = 1024
        for ch in 0..<3 {
            let ptr = try #require(zeroBuf.floatChannelData?[ch])
            for i in 0..<1024 { ptr[i] = 0.0 }
        }
        let zeroOut = try #require(AudioCaptureEngine.downmixToMonoFloat32(from: zeroBuf, into: monoFormat))
        #expect(zeroOut.hasNonZeroSignal == false)
        #expect(maxAbsInt16(try convertMono48kToInt16_16k(zeroOut.buffer)) == 0)
    }

    @Test func interleavedFloat32AndInt16BuffersDownmixProperly() throws {
        let monoFormat = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000,
            channels: 1,
            interleaved: false
        ))

        let floatLayout = try #require(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 3))
        let floatInterleaved = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000,
            interleaved: true,
            channelLayout: floatLayout
        )
        let fBuf = try #require(AVAudioPCMBuffer(pcmFormat: floatInterleaved, frameCapacity: 1024))
        fBuf.frameLength = 1024
        let fPtr = try #require(fBuf.floatChannelData?[0])
        for i in 0..<1024 {
            fPtr[i * 3 + 0] = 0.0
            fPtr[i * 3 + 1] = Float(sin(2.0 * Double.pi * 440.0 * Double(i) / 48_000.0) * 0.5)
            fPtr[i * 3 + 2] = 0.0
        }
        let fOut = try #require(AudioCaptureEngine.downmixToMonoFloat32(from: fBuf, into: monoFormat))
        #expect(fOut.hasNonZeroSignal == true)
        #expect(maxAbsInt16(try convertMono48kToInt16_16k(fOut.buffer)) > 10_000)

        let int16Format = try #require(AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 48_000,
            channels: 2,
            interleaved: true
        ))
        let iBuf = try #require(AVAudioPCMBuffer(pcmFormat: int16Format, frameCapacity: 1024))
        iBuf.frameLength = 1024
        let iPtr = try #require(iBuf.int16ChannelData?[0])
        for i in 0..<1024 {
            iPtr[i * 2 + 0] = 0
            iPtr[i * 2 + 1] = Int16((sin(2.0 * Double.pi * 440.0 * Double(i) / 48_000.0) * 16_000.0).rounded())
        }
        let iOut = try #require(AudioCaptureEngine.downmixToMonoFloat32(from: iBuf, into: monoFormat))
        #expect(iOut.hasNonZeroSignal == true)
        #expect(maxAbsInt16(try convertMono48kToInt16_16k(iOut.buffer)) > 10_000)
    }
}
