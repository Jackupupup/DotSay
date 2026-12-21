import Foundation
import Testing
@testable import DotSayCore

@Suite("SoundFeedback synthesized WAV chimes")
struct SoundFeedbackTests {
    private func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        let b0 = UInt32(data[offset])
        let b1 = UInt32(data[offset + 1]) << 8
        let b2 = UInt32(data[offset + 2]) << 16
        let b3 = UInt32(data[offset + 3]) << 24
        return b0 | b1 | b2 | b3
    }

    private func readInt16LE(_ data: Data, at offset: Int) -> Int16 {
        let raw = UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
        return Int16(bitPattern: raw)
    }

    @Test("None preset returns nil WAV data")
    func nonePresetReturnsNil() {
        #expect(SoundFeedback.wavData(for: .none) == nil)
    }

    @Test("All audible presets and cancel tone are valid PCM WAVs with non-zero signal and clean tail")
    func validPresetPayloads() {
        var payloads: [(String, Data)] = []
        for preset in SoundEffectPreset.allCases where preset != .none {
            let wav = SoundFeedback.wavData(for: preset)
            #expect(wav != nil, "\(preset.rawValue) should provide WAV data")
            if let wav {
                payloads.append((preset.rawValue, wav))
            }
        }
        payloads.append(("cancel", SoundFeedback.cancelSoundData))

        for (label, data) in payloads {
            #expect(data.count > 44, "\(label) WAV must exceed 44-byte header")

            let riff = String(decoding: data[0..<4], as: UTF8.self)
            let wave = String(decoding: data[8..<12], as: UTF8.self)
            let dataTag = String(decoding: data[36..<40], as: UTF8.self)

            #expect(riff == "RIFF", "\(label) missing RIFF header")
            #expect(wave == "WAVE", "\(label) missing WAVE header")
            #expect(dataTag == "data", "\(label) missing data chunk")

            let riffSize = readUInt32LE(data, at: 4)
            let dataSize = readUInt32LE(data, at: 40)
            #expect(Int(riffSize) == data.count - 8, "\(label) RIFF size mismatch")
            #expect(Int(dataSize) == data.count - 44, "\(label) data size mismatch")
            #expect(dataSize % 2 == 0, "\(label) PCM byte length must be even")

            let sampleCount = Int(dataSize) / 2
            var maxAbs: Int = 0
            for i in 0..<sampleCount {
                let sample = abs(Int(readInt16LE(data, at: 44 + i * 2)))
                if sample > maxAbs { maxAbs = sample }
            }
            #expect(maxAbs > 1_000, "\(label) should contain audible non-zero samples")

            let lastSample = abs(Int(readInt16LE(data, at: 44 + (sampleCount - 1) * 2)))
            #expect(lastSample <= 50, "\(label) tail should fade cleanly to near zero")
        }
    }

    private func activeWindowRMS(of data: Data) -> Double {
        let dataSize = Int(readUInt32LE(data, at: 40))
        let sampleCount = dataSize / 2
        var samples = [Double]()
        samples.reserveCapacity(sampleCount)
        var peak = 0.0
        for i in 0..<sampleCount {
            let v = Double(readInt16LE(data, at: 44 + i * 2)) / 32_767.0
            samples.append(v)
            let a = abs(v)
            if a > peak { peak = a }
        }
        guard peak > 0 else { return 0 }
        let threshold = peak * 0.05
        var sumSq = 0.0
        var count = 0
        for s in samples where abs(s) >= threshold {
            sumSq += s * s
            count += 1
        }
        return count > 0 ? sqrt(sumSq / Double(count)) : 0
    }

    @Test("Start and stop default chimes match RMS loudness and all presets are normalized")
    func loudnessNormalizedAcrossPresets() {
        let startRMS = activeWindowRMS(of: SoundFeedback.startSoundData)
        let stopRMS = activeWindowRMS(of: SoundFeedback.stopSoundData)
        let relativeDiff = abs(startRMS - stopRMS) / max(startRMS, stopRMS)
        #expect(relativeDiff <= 0.05, "start/stop RMS mismatch: start=\(startRMS), stop=\(stopRMS)")

        if let popWAV = SoundFeedback.wavData(for: .systemPop) {
            let popRMS = activeWindowRMS(of: popWAV)
            let popDiff = abs(popRMS - startRMS) / max(popRMS, startRMS)
            #expect(popDiff <= 0.10, "systemPop/chimeRise RMS mismatch: pop=\(popRMS), start=\(startRMS)")
        } else {
            Issue.record("systemPop missing WAV data")
        }

        for preset in SoundEffectPreset.allCases where preset != .none {
            guard let wav = SoundFeedback.wavData(for: preset) else {
                Issue.record("\(preset.rawValue) missing WAV data")
                continue
            }
            let rms = activeWindowRMS(of: wav)
            #expect(rms >= 0.16 && rms <= 0.27, "\(preset.rawValue) RMS \(rms) out of normalized range [0.16, 0.27]")
        }
    }

    @Test("Start and stop sound picker lists place defaults first and include every preset")
    func pickerListsPlaceDefaultsFirst() {
        let allSet = Set(SoundEffectPreset.allCases)
        #expect(SoundEffectPreset.startSoundOptions.first == BehaviorConfig().startSound)
        #expect(SoundEffectPreset.startSoundOptions.first == .marimba)
        #expect(SoundEffectPreset.startSoundOptions.last == SoundEffectPreset.none)
        #expect(Set(SoundEffectPreset.startSoundOptions) == allSet)
        #expect(SoundEffectPreset.startSoundOptions.count == SoundEffectPreset.allCases.count)

        #expect(SoundEffectPreset.stopSoundOptions.first == BehaviorConfig().stopSound)
        #expect(SoundEffectPreset.stopSoundOptions.first == .systemPop)
        #expect(SoundEffectPreset.stopSoundOptions.last == SoundEffectPreset.none)
        #expect(Set(SoundEffectPreset.stopSoundOptions) == allSet)
        #expect(SoundEffectPreset.stopSoundOptions.count == SoundEffectPreset.allCases.count)
    }
}
