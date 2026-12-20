import Foundation

public enum WAVEncoder {
    /// Prepends a standard 44-byte RIFF/WAVE header for 16kHz, 16-bit, mono PCM audio.
    public static func encodePCM16kMono(_ pcmData: Data, sampleRate: UInt32 = 16000) -> Data {
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate: UInt32 = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign: UInt16 = channels * (bitsPerSample / 8)
        let dataSize = UInt32(pcmData.count)
        let riffChunkSize = 36 + dataSize

        var wav = Data(capacity: 44 + pcmData.count)
        wav.append(contentsOf: Array("RIFF".utf8))
        appendUInt32LE(&wav, riffChunkSize)
        wav.append(contentsOf: Array("WAVE".utf8))

        wav.append(contentsOf: Array("fmt ".utf8))
        appendUInt32LE(&wav, 16) // PCM subchunk size
        appendUInt16LE(&wav, 1)  // PCM format
        appendUInt16LE(&wav, channels)
        appendUInt32LE(&wav, sampleRate)
        appendUInt32LE(&wav, byteRate)
        appendUInt16LE(&wav, blockAlign)
        appendUInt16LE(&wav, bitsPerSample)

        wav.append(contentsOf: Array("data".utf8))
        appendUInt32LE(&wav, dataSize)
        wav.append(pcmData)
        return wav
    }

    private static func appendUInt16LE(_ data: inout Data, _ value: UInt16) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func appendUInt32LE(_ data: inout Data, _ value: UInt32) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}
