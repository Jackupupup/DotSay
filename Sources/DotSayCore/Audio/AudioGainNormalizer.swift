import Foundation

/// Lightweight, real-time-safe adaptive gain controller (AGC) + soft peak limiter
/// for 16 kHz 16-bit mono PCM speech streams.
///
/// Rescues quiet microphone input (for example, when macOS system input gain drops
/// to 15-25%) without amplifying room silence or hard-clipping loud transients.
public struct AudioGainNormalizer: Sendable {
    public let targetRMS: Double
    public let speechFloorRMS: Double
    public let maxGain: Double
    public let minGain: Double
    public let attackAlpha: Double
    public let releaseAlpha: Double
    public let silenceDecayAlpha: Double

    public private(set) var currentGain: Double = 1.0

    public init(
        targetRMS: Double = 0.14,
        speechFloorRMS: Double = 0.018,
        maxGain: Double = 4.0,
        minGain: Double = 1.0,
        attackAlpha: Double = 0.70,
        releaseAlpha: Double = 0.25,
        silenceDecayAlpha: Double = 0.15
    ) {
        self.targetRMS = targetRMS
        self.speechFloorRMS = speechFloorRMS
        self.maxGain = max(minGain, maxGain)
        self.minGain = minGain
        self.attackAlpha = attackAlpha
        self.releaseAlpha = releaseAlpha
        self.silenceDecayAlpha = silenceDecayAlpha
    }

    public mutating func reset() {
        currentGain = 1.0
    }

    /// Processes Int16 PCM samples in-place and returns normalized audio level in [0, 1].
    @discardableResult
    public mutating func processInPlace(_ samples: UnsafeMutablePointer<Int16>, count: Int) -> Float {
        guard count > 0 else { return 0 }

        var sumSq: Double = 0
        var peak: Double = 0
        for i in 0..<count {
            let s = Double(samples[i]) / 32768.0
            sumSq += s * s
            let a = abs(s)
            if a > peak { peak = a }
        }

        let rms = sqrt(sumSq / Double(count))
        let startGain = currentGain

        if rms >= speechFloorRMS {
            let desired = min(maxGain, max(minGain, targetRMS / rms))
            let alpha = desired < currentGain ? attackAlpha : releaseAlpha
            currentGain += (desired - currentGain) * alpha
        } else {
            // Do not pump background noise during silence; gently relax back to unity gain.
            currentGain += (minGain - currentGain) * silenceDecayAlpha
        }

        // Prevent block peak from clipping before applying smooth ramp across the block.
        let peakSafeMaxGain: Double = peak > 1e-6 ? min(maxGain, 0.94 / peak) : maxGain
        let endGain = min(currentGain, peakSafeMaxGain)
        currentGain = endGain

        let appliedStartGain = min(startGain, peakSafeMaxGain)
        let invCount = count > 1 ? 1.0 / Double(count - 1) : 0.0

        var outSumSq: Double = 0
        for i in 0..<count {
            let t = Double(i) * invCount
            let gain = appliedStartGain + (endGain - appliedStartGain) * t
            var scaled = (Double(samples[i]) / 32768.0) * gain
            scaled = Self.softLimit(scaled)
            outSumSq += scaled * scaled

            let quantized = max(-32768.0, min(32767.0, (scaled * 32768.0).rounded()))
            samples[i] = Int16(quantized)
        }

        let outRMS = sqrt(outSumSq / Double(count))
        return Float(min(1.0, max(0.0, outRMS * 5.0)))
    }

    /// Convenience helper operating on a Swift array (useful for tests).
    @discardableResult
    public mutating func process(_ samples: inout [Int16]) -> Float {
        let count = samples.count
        guard count > 0 else { return 0 }
        return samples.withUnsafeMutableBufferPointer { buf in
            guard let base = buf.baseAddress else { return 0 }
            return processInPlace(base, count: count)
        }
    }

    /// Linear below 0.90, smooth tanh knee between 0.90 and 0.985 to eliminate hard clipping.
    private static func softLimit(_ x: Double) -> Double {
        let threshold = 0.90
        let absX = abs(x)
        guard absX > threshold else { return x }
        let headroom = 0.085
        let excess = (absX - threshold) / headroom
        let limited = threshold + headroom * tanh(excess)
        return x >= 0 ? limited : -limited
    }
}
