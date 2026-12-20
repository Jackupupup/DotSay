import Foundation
import AppKit
import AVFoundation

public enum SoundFeedback {
    private static let sampleRate: Double = 44_100
    private static let defaultAttackDuration: Double = 0.008
    private static let defaultTailFadeDuration: Double = 0.012
    private static let defaultDecayRate: Double = 5.5

    private struct ToneSpec {
        let frequency: Double
        let startTime: Double
        let duration: Double
        let amplitude: Double
    }

    /// Gentle rising two-note chime (E5 -> A5, 170 ms).
    public static let startSoundData: Data = synthesizeChime(
        totalDuration: 0.170,
        tones: [
            ToneSpec(frequency: 659.25, startTime: 0.000, duration: 0.110, amplitude: 0.58),
            ToneSpec(frequency: 880.00, startTime: 0.052, duration: 0.118, amplitude: 0.58)
        ],
        targetRMS: 0.22
    )

    /// Gentle falling two-note confirmation (G5 -> D5, 155 ms).
    public static let stopSoundData: Data = synthesizeChime(
        totalDuration: 0.155,
        tones: [
            ToneSpec(frequency: 783.99, startTime: 0.000, duration: 0.100, amplitude: 0.58),
            ToneSpec(frequency: 587.33, startTime: 0.048, duration: 0.107, amplitude: 0.58)
        ],
        targetRMS: 0.22
    )

    /// Soft low downward glide (420 Hz -> 320 Hz, 95 ms).
    public static let cancelSoundData: Data = synthesizeGlide(
        totalDuration: 0.095,
        startFrequency: 420.0,
        endFrequency: 320.0,
        amplitude: 0.45,
        curveExponent: 1.0,
        attackDuration: defaultAttackDuration,
        decayRate: defaultDecayRate,
        tailFadeDuration: defaultTailFadeDuration,
        targetRMS: 0.20
    )

    private static let dropletSoundData: Data = synthesizeGlide(
        totalDuration: 0.085,
        startFrequency: 520.0,
        endFrequency: 760.0,
        amplitude: 0.60,
        curveExponent: 0.75,
        attackDuration: 0.005,
        decayRate: 5.0,
        tailFadeDuration: 0.010,
        targetRMS: 0.22
    )

    private static let softPopSoundData: Data = synthesizeGlide(
        totalDuration: 0.065,
        startFrequency: 260.0,
        endFrequency: 540.0,
        amplitude: 0.62,
        curveExponent: 1.0,
        attackDuration: 0.004,
        decayRate: 6.0,
        tailFadeDuration: 0.010,
        targetRMS: 0.24
    )

    private static let marimbaSoundData: Data = synthesizeMarimba(
        totalDuration: 0.115,
        frequency: 587.33,
        amplitude: 0.65,
        attackDuration: 0.003,
        decayRate: 6.5,
        tailFadeDuration: 0.010,
        targetRMS: 0.22
    )

    private static let crystalSoundData: Data = synthesizeCrystal(
        totalDuration: 0.135,
        frequency: 1046.50,
        amplitude: 0.48,
        attackDuration: 0.006,
        decayRate: 5.0,
        tailFadeDuration: 0.014,
        targetRMS: 0.19
    )

    private static let presetCache: [SoundEffectPreset: Data] = {
        var cache: [SoundEffectPreset: Data] = [
            .chimeRise: startSoundData,
            .chimeFall: stopSoundData,
            .droplet: dropletSoundData,
            .softPop: softPopSoundData,
            .marimba: marimbaSoundData,
            .crystal: crystalSoundData
        ]
        if let pop = loadSystemSoundWAV(named: "Pop", targetRMS: 0.22) {
            cache[.systemPop] = pop
        }
        if let tink = loadSystemSoundWAV(named: "Tink", targetRMS: 0.18) {
            cache[.systemTink] = tink
        }
        return cache
    }()

    public static func wavData(for preset: SoundEffectPreset) -> Data? {
        guard preset != .none else { return nil }
        return presetCache[preset]
    }

    private static func fallbackSystemSoundName(for preset: SoundEffectPreset) -> String? {
        switch preset {
        case .systemPop: return "Pop"
        case .systemTink: return "Tink"
        default: return nil
        }
    }

    @MainActor
    private static var activeSounds: [NSSound] = []

    @MainActor
    public static func playStart(behavior: BehaviorConfig) {
        guard behavior.playSoundEffects else { return }
        play(preset: behavior.startSound, volume: effectiveGain(for: behavior.soundVolume))
    }

    @MainActor
    public static func playStop(behavior: BehaviorConfig) {
        guard behavior.playSoundEffects else { return }
        play(preset: behavior.stopSound, volume: effectiveGain(for: behavior.soundVolume))
    }

    @MainActor
    public static func playCancel(behavior: BehaviorConfig) {
        guard behavior.playSoundEffects else { return }
        play(data: cancelSoundData, volume: effectiveGain(for: behavior.soundVolume, scale: 0.90))
    }

    @MainActor
    public static func preview(preset: SoundEffectPreset, volume: Double) {
        play(preset: preset, volume: effectiveGain(for: volume))
    }

    @MainActor
    private static func play(preset: SoundEffectPreset, volume: Float) {
        guard preset != .none, volume > 0 else { return }
        if let data = wavData(for: preset) {
            play(data: data, volume: volume)
        } else if let name = fallbackSystemSoundName(for: preset),
                  let named = NSSound(named: NSSound.Name(name)) {
            let copy = (named.copy() as? NSSound) ?? named
            retainAndPlay(copy, volume: volume)
        }
    }

    private static func effectiveGain(for volume: Double, scale: Double = 1.0) -> Float {
        let clamped = min(1.0, max(0.0, volume))
        guard clamped > 0.001 else { return 0 }
        let curved = pow(clamped, 1.25) * scale
        return Float(min(1.0, max(0.0, curved)))
    }

    @MainActor
    private static func play(data: Data, volume: Float) {
        guard volume > 0, let sound = NSSound(data: data) else { return }
        retainAndPlay(sound, volume: volume)
    }

    @MainActor
    private static func retainAndPlay(_ sound: NSSound, volume: Float) {
        activeSounds.removeAll { !$0.isPlaying }
        sound.volume = volume
        activeSounds.append(sound)
        sound.play()

        let soundID = ObjectIdentifier(sound)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            MainActor.assumeIsolated {
                activeSounds.removeAll { !$0.isPlaying || ObjectIdentifier($0) == soundID }
            }
        }
    }

    // MARK: - System Sound Loading

    private static func loadSystemSoundWAV(named name: String, targetRMS: Double) -> Data? {
        let path = "/System/Library/Sounds/\(name).aiff"
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let url = URL(fileURLWithPath: path)
        do {
            let file = try AVAudioFile(forReading: url)
            let format = file.processingFormat
            let frameCount = AVAudioFrameCount(file.length)
            guard frameCount > 0,
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
                return nil
            }
            try file.read(into: buffer)
            let count = Int(buffer.frameLength)
            let channels = Int(format.channelCount)
            guard count > 0, channels > 0, let channelData = buffer.floatChannelData else {
                return nil
            }

            var samples = [Double](repeating: 0.0, count: count)
            let invChannels = 1.0 / Double(channels)
            var peak = 0.0
            for i in 0..<count {
                var sum = 0.0
                for ch in 0..<channels {
                    sum += Double(channelData[ch][i])
                }
                let value = sum * invChannels
                samples[i] = value
                let a = abs(value)
                if a > peak { peak = a }
            }
            guard peak > 1e-6 else { return nil }

            let activeThreshold = peak * 0.005
            var lastActiveIndex = count - 1
            while lastActiveIndex > 0 && abs(samples[lastActiveIndex]) < activeThreshold {
                lastActiveIndex -= 1
            }

            let nativeRate = format.sampleRate
            let tailPad = Int((0.030 * nativeRate).rounded())
            let trimmedCount = min(count, lastActiveIndex + 1 + tailPad)
            var trimmed = Array(samples.prefix(trimmedCount))

            let fadeSamples = min(trimmed.count, Int((0.008 * nativeRate).rounded()))
            if fadeSamples > 0 {
                let startFade = trimmed.count - fadeSamples
                for i in 0..<fadeSamples {
                    let remaining = Double(fadeSamples - 1 - i)
                    let gain = 0.5 * (1.0 - cos(Double.pi * remaining / Double(fadeSamples)))
                    trimmed[startFade + i] *= gain
                }
            }

            return encodeWAV(samples: trimmed, sampleRate: nativeRate, targetRMS: targetRMS)
        } catch {
            NSLog("[DotSay] Failed to load system sound '%@': %@", name, String(describing: error))
            return nil
        }
    }

    // MARK: - Synthesis

    private static func synthesizeChime(totalDuration: Double, tones: [ToneSpec], targetRMS: Double) -> Data {
        let totalSamples = Int((totalDuration * sampleRate).rounded())
        var buffer = [Double](repeating: 0.0, count: totalSamples)

        for tone in tones {
            let startIndex = max(0, Int((tone.startTime * sampleRate).rounded()))
            let toneSamples = Int((tone.duration * sampleRate).rounded())
            let omega = 2.0 * Double.pi * tone.frequency

            for i in 0..<toneSamples {
                let index = startIndex + i
                if index >= totalSamples { break }

                let t = Double(i) / sampleRate
                let env = envelope(
                    t: t,
                    duration: tone.duration,
                    attackDuration: defaultAttackDuration,
                    decayRate: defaultDecayRate,
                    tailFadeDuration: defaultTailFadeDuration
                )
                let phase = omega * t
                let wave = (sin(phase) + 0.12 * sin(2.0 * phase)) / 1.12
                buffer[index] += tone.amplitude * env * wave
            }
        }

        return encodeWAV(samples: buffer, targetRMS: targetRMS)
    }

    private static func synthesizeGlide(
        totalDuration: Double,
        startFrequency: Double,
        endFrequency: Double,
        amplitude: Double,
        curveExponent: Double,
        attackDuration: Double,
        decayRate: Double,
        tailFadeDuration: Double,
        targetRMS: Double
    ) -> Data {
        let totalSamples = Int((totalDuration * sampleRate).rounded())
        var buffer = [Double](repeating: 0.0, count: totalSamples)
        var phase = 0.0

        for i in 0..<totalSamples {
            let t = Double(i) / sampleRate
            let progress = min(1.0, max(0.0, t / totalDuration))
            let curved = curveExponent == 1.0 ? progress : pow(progress, curveExponent)
            let frequency = startFrequency + (endFrequency - startFrequency) * curved
            phase += 2.0 * Double.pi * frequency / sampleRate

            let env = envelope(
                t: t,
                duration: totalDuration,
                attackDuration: attackDuration,
                decayRate: decayRate,
                tailFadeDuration: tailFadeDuration
            )
            buffer[i] = amplitude * env * sin(phase)
        }

        return encodeWAV(samples: buffer, targetRMS: targetRMS)
    }

    private static func synthesizeMarimba(
        totalDuration: Double,
        frequency: Double,
        amplitude: Double,
        attackDuration: Double,
        decayRate: Double,
        tailFadeDuration: Double,
        targetRMS: Double
    ) -> Data {
        let totalSamples = Int((totalDuration * sampleRate).rounded())
        var buffer = [Double](repeating: 0.0, count: totalSamples)
        let omega = 2.0 * Double.pi * frequency

        for i in 0..<totalSamples {
            let t = Double(i) / sampleRate
            let phase = omega * t
            let env = envelope(
                t: t,
                duration: totalDuration,
                attackDuration: attackDuration,
                decayRate: decayRate,
                tailFadeDuration: tailFadeDuration
            )
            let overtone = 0.18 * exp(-28.0 * t) * sin(4.0 * phase)
            let wave = (sin(phase) + overtone) / 1.18
            buffer[i] = amplitude * env * wave
        }

        return encodeWAV(samples: buffer, targetRMS: targetRMS)
    }

    private static func synthesizeCrystal(
        totalDuration: Double,
        frequency: Double,
        amplitude: Double,
        attackDuration: Double,
        decayRate: Double,
        tailFadeDuration: Double,
        targetRMS: Double
    ) -> Data {
        let totalSamples = Int((totalDuration * sampleRate).rounded())
        var buffer = [Double](repeating: 0.0, count: totalSamples)
        let omega = 2.0 * Double.pi * frequency

        for i in 0..<totalSamples {
            let t = Double(i) / sampleRate
            let phase = omega * t
            let env = envelope(
                t: t,
                duration: totalDuration,
                attackDuration: attackDuration,
                decayRate: decayRate,
                tailFadeDuration: tailFadeDuration
            )
            let wave = (sin(phase) + 0.15 * sin(2.0 * phase) + 0.06 * sin(3.0 * phase)) / 1.21
            buffer[i] = amplitude * env * wave
        }

        return encodeWAV(samples: buffer, targetRMS: targetRMS)
    }

    private static func envelope(
        t: Double,
        duration: Double,
        attackDuration: Double,
        decayRate: Double,
        tailFadeDuration: Double
    ) -> Double {
        let attack: Double
        if t < attackDuration {
            attack = 0.5 * (1.0 - cos(Double.pi * t / attackDuration))
        } else {
            attack = 1.0
        }

        let decay = exp(-decayRate * (t / duration))

        let remaining = duration - t
        let release: Double
        if remaining < tailFadeDuration {
            release = max(0.0, 0.5 * (1.0 - cos(Double.pi * remaining / tailFadeDuration)))
        } else {
            release = 1.0
        }

        return attack * decay * release
    }

    private static func normalizeLoudness(_ samples: [Double], targetRMS: Double) -> [Double] {
        let peak = samples.reduce(0.0) { max($0, abs($1)) }
        guard peak > 1e-6 else { return samples }

        let threshold = peak * 0.05
        var sumSq = 0.0
        var activeCount = 0
        for s in samples where abs(s) >= threshold {
            sumSq += s * s
            activeCount += 1
        }
        guard activeCount > 0 else { return samples }

        let activeRMS = sqrt(sumSq / Double(activeCount))
        guard activeRMS > 1e-6 else { return samples }

        let scale = min(targetRMS / activeRMS, 0.90 / peak)
        return samples.map { $0 * scale }
    }

    private static func encodeWAV(
        samples: [Double],
        sampleRate: Double = SoundFeedback.sampleRate,
        targetRMS: Double
    ) -> Data {
        let normalized = normalizeLoudness(samples, targetRMS: targetRMS)
        let sampleCount = normalized.count
        let dataSize = UInt32(sampleCount * 2)
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let rate = UInt32(sampleRate.rounded())
        let blockAlign: UInt16 = channels * (bitsPerSample / 8)
        let byteRate: UInt32 = rate * UInt32(blockAlign)

        var wav = Data(capacity: 44 + Int(dataSize))
        wav.append(contentsOf: "RIFF".utf8)
        appendLE(UInt32(36) + dataSize, to: &wav)
        wav.append(contentsOf: "WAVE".utf8)

        wav.append(contentsOf: "fmt ".utf8)
        appendLE(UInt32(16), to: &wav)          // PCM subchunk size
        appendLE(UInt16(1), to: &wav)           // Audio format: PCM
        appendLE(channels, to: &wav)
        appendLE(rate, to: &wav)
        appendLE(byteRate, to: &wav)
        appendLE(blockAlign, to: &wav)
        appendLE(bitsPerSample, to: &wav)

        wav.append(contentsOf: "data".utf8)
        appendLE(dataSize, to: &wav)

        for sample in normalized {
            let clamped = max(-0.95, min(0.95, sample))
            let pcm = Int16((clamped * 32_767.0).rounded())
            appendLE(pcm, to: &wav)
        }

        return wav
    }

    private static func appendLE<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { bytes in
            data.append(contentsOf: bytes)
        }
    }
}
