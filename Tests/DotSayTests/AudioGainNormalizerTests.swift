import Foundation
import Testing
@testable import DotSayCore

@Suite("AudioGainNormalizer")
struct AudioGainNormalizerTests {
    private func makeSineBlock(sampleCount: Int = 1600, amplitude: Double) -> [Int16] {
        (0..<sampleCount).map { i in
            let phase = 2.0 * Double.pi * 440.0 * Double(i) / 16_000.0
            let v = max(-32768.0, min(32767.0, (amplitude * sin(phase)).rounded()))
            return Int16(v)
        }
    }

    private func rms(_ samples: [Int16]) -> Double {
        guard !samples.isEmpty else { return 0 }
        let sumSq = samples.reduce(0.0) { acc, s in
            let norm = Double(s) / 32768.0
            return acc + norm * norm
        }
        return sqrt(sumSq / Double(samples.count))
    }

    @Test func silenceAndAmbientRoomNoiseAreNotBoosted() {
        var agc = AudioGainNormalizer()
        // Ambient room noise at normal 50-75% mic volume (~ -41 dBFS, amplitude ~400, RMS ~0.0086)
        var block = makeSineBlock(amplitude: 400)
        let inputRMS = rms(block)
        for _ in 0..<6 {
            block = makeSineBlock(amplitude: 400)
            _ = agc.process(&block)
        }
        let outputRMS = rms(block)

        #expect(agc.currentGain <= 1.01)
        #expect(outputRMS <= inputRMS * 1.05)
    }

    @Test func quietSpeechIsBoostedWithoutClipping() {
        var agc = AudioGainNormalizer()
        let rawBlock = makeSineBlock(amplitude: 1400) // ~ -30 dBFS (quiet speech at ~19% macOS mic volume)
        let inputRMS = rms(rawBlock)

        var lastBlock = rawBlock
        for _ in 0..<8 {
            lastBlock = rawBlock
            _ = agc.process(&lastBlock)
        }

        let outputRMS = rms(lastBlock)
        #expect(agc.currentGain > 2.5)
        #expect(outputRMS > inputRMS * 2.5)

        let maxSample = lastBlock.map { abs(Int($0)) }.max() ?? 0
        #expect(maxSample < 32700, "Boosted quiet speech must not hard-clip")
    }

    @Test func suddenLoudTransientDoesNotClipAfterBoost() {
        var agc = AudioGainNormalizer()
        // Prime high gain with quiet speech
        for _ in 0..<8 {
            var quiet = makeSineBlock(amplitude: 1400)
            _ = agc.process(&quiet)
        }
        #expect(agc.currentGain > 2.5)

        // Sudden loud syllable (amplitude 26000)
        var loud = makeSineBlock(amplitude: 26_000)
        _ = agc.process(&loud)

        let maxSample = loud.map { abs(Int($0)) }.max() ?? 0
        #expect(maxSample <= 32500, "Soft limiter must prevent Int16 clipping")
        #expect(agc.currentGain <= 1.25, "Fast attack must pull gain back down on loud audio")
    }

    @Test func resetRestoresUnityGain() {
        var agc = AudioGainNormalizer()
        for _ in 0..<6 {
            var quiet = makeSineBlock(amplitude: 1400)
            _ = agc.process(&quiet)
        }
        #expect(agc.currentGain > 2.0)
        agc.reset()
        #expect(agc.currentGain == 1.0)
    }
}
