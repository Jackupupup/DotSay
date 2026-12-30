import Foundation

public struct ASRTranscriptionResult: Equatable, Sendable {
    public let text: String
    public let providerName: String
    public let didFallback: Bool

    public init(text: String, providerName: String, didFallback: Bool) {
        self.text = text
        self.providerName = providerName
        self.didFallback = didFallback
    }
}

public enum ASRFailoverExecutor {
    /// Returns true if 16 kHz 16-bit mono PCM contains at least 80 ms (4 x 20 ms frames)
    /// of genuine speech-level energy (frame RMS >= -32.4 dBFS and peak >= 1000).
    /// Prevents ambient room noise or brief clicks from falsely triggering ASR failover.
    public static func hasAudibleSpeech(_ pcmData: Data) -> Bool {
        let frameSamples = 320 // 20 ms at 16 kHz
        let frameBytes = frameSamples * 2
        guard pcmData.count >= 3200 else { return false }

        let frameCount = pcmData.count / frameBytes
        guard frameCount >= 4 else { return false }

        let minFrameRMS = 0.024
        let minFramePeak = 1000
        let requiredActiveFrames = 4

        return pcmData.withUnsafeBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            var activeFrames = 0

            for frameIdx in 0..<frameCount {
                let base = frameIdx * frameBytes
                var sumSq: Double = 0
                var peak = 0

                for i in 0..<frameSamples {
                    let offset = base + i * 2
                    let lo = UInt16(bytes[offset])
                    let hi = UInt16(bytes[offset + 1])
                    let sample = Int(Int16(bitPattern: lo | (hi << 8)))
                    let absSample = abs(sample)
                    if absSample > peak { peak = absSample }
                    let norm = Double(sample) / 32768.0
                    sumSq += norm * norm
                }

                let rms = sqrt(sumSq / Double(frameSamples))
                if rms >= minFrameRMS && peak >= minFramePeak {
                    activeFrames += 1
                    if activeFrames >= requiredActiveFrames {
                        return true
                    }
                }
            }
            return false
        }
    }

    public static func execute(
        profiles: [ASRProfile],
        fullPCM: Data,
        remainingPCM: Data,
        primaryStreamingSession: StreamingASRSession?,
        hotwords: HotwordTable = HotwordTable(),
        contextTexts: [String] = [],
        onSwitchingProvider: (@Sendable (String) -> Void)? = nil,
        streamFinisher: (StreamingASRSession, Data) async throws -> String = { session, tail in
            try await session.finish(finalPCM: tail)
        },
        bufferedRunner: ((ASRProfile, Data) async throws -> String)? = nil
    ) async throws -> ASRTranscriptionResult {
        let candidates = profiles.filter { $0.enabled && $0.hasValidCredentials }
        guard !candidates.isEmpty else {
            throw ASRError.missingCredentials
        }

        let runBuffered: (ASRProfile, Data) async throws -> String = bufferedRunner ?? { profile, pcm in
            let client = HTTPASRClient()
            return try await client.transcribe(
                pcmData: pcm,
                profile: profile,
                hotwords: hotwords,
                contextTexts: contextTexts
            )
        }

        var lastError: Error = ASRError.missingCredentials

        for (index, profile) in candidates.enumerated() {
            if index > 0 {
                onSwitchingProvider?(profile.name)
            }

            do {
                let rawText: String
                if index == 0, let session = primaryStreamingSession {
                    rawText = try await streamFinisher(session, remainingPCM)
                } else {
                    rawText = try await runBuffered(profile, fullPCM)
                }
                let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty && hasAudibleSpeech(fullPCM) {
                    if index + 1 < candidates.count {
                        NSLog("[DotSay] ASR profile '%@' returned empty text for audible speech; failing over to next candidate.", profile.name)
                        continue
                    } else if index == 0, primaryStreamingSession != nil {
                        NSLog("[DotSay] Single streaming ASR '%@' returned empty text for audible speech; replaying full PCM once.", profile.name)
                        let replayed = try await runBuffered(profile, fullPCM).trimmingCharacters(in: .whitespacesAndNewlines)
                        return ASRTranscriptionResult(
                            text: replayed,
                            providerName: profile.name,
                            didFallback: false
                        )
                    }
                }
                return ASRTranscriptionResult(
                    text: trimmed,
                    providerName: profile.name,
                    didFallback: index > 0
                )
            } catch ASRError.cancelled {
                throw ASRError.cancelled
            } catch {
                NSLog("[DotSay] ASR profile '%@' failed: %@", profile.name, LogSanitizer.safeErrorSummary(error))
                lastError = error
            }
        }

        throw lastError
    }
}
