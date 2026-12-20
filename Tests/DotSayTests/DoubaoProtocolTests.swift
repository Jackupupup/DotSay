import Foundation
import Testing
@testable import DotSayCore

@Suite("DoubaoProtocol")
struct DoubaoProtocolTests {
    @Test func fullClientRequestEncoding() throws {
        let frame = try DoubaoProtocol.makeFullClientRequest(uid: "test-uid")
        #expect(frame.count > 8)
        #expect(frame[0] == 0x11)
        #expect(frame[1] == 0x10)
        #expect(frame[2] == 0x10)
        #expect(frame[3] == 0x00)

        let payloadLen = Int(UInt32(frame[4]) << 24 | UInt32(frame[5]) << 16 | UInt32(frame[6]) << 8 | UInt32(frame[7]))
        #expect(frame.count == 8 + payloadLen)

        let json = try JSONSerialization.jsonObject(with: frame.subdata(in: 8..<frame.count)) as? [String: Any]
        let audio = json?["audio"] as? [String: Any]
        #expect(audio?["format"] as? String == "pcm")
        #expect(audio?["rate"] as? Int == 16000)
        #expect(audio?["bits"] as? Int == 16)
        #expect(audio?["channel"] as? Int == 1)
    }

    @Test func audioFrameEncoding() {
        let pcm = Data([0x01, 0x02, 0x03, 0x04])
        let midFrame = DoubaoProtocol.makeAudioFrame(pcmData: pcm, isFinal: false)
        #expect(Array(midFrame.prefix(4)) == [0x11, 0x20, 0x00, 0x00])
        #expect(Array(midFrame[4..<8]) == [0x00, 0x00, 0x00, 0x04])
        #expect(midFrame.subdata(in: 8..<midFrame.count) == pcm)

        let endFrame = DoubaoProtocol.makeAudioFrame(pcmData: Data(), isFinal: true)
        #expect(Array(endFrame.prefix(4)) == [0x11, 0x22, 0x00, 0x00])
        #expect(Array(endFrame[4..<8]) == [0x00, 0x00, 0x00, 0x00])
    }

    @Test func gzipRoundTrip() throws {
        let original = Data("你好，DotSay 语音输入测试。Hello Swift!".utf8)
        let compressed = try GzipCodec.compress(original)
        #expect(compressed != original)
        #expect(compressed[0] == 0x1F)
        #expect(compressed[1] == 0x8B)
        let decompressed = try GzipCodec.decompress(compressed)
        #expect(decompressed == original)
    }

    @Test func parseUncompressedServerResponse() throws {
        let payload = Data(#"{"result":{"text":"测试识别结果"}}"#.utf8)
        var frame = Data([0x11, 0x90, 0x10, 0x00])
        appendUInt32BE(&frame, UInt32(payload.count))
        frame.append(payload)

        let parsed = try DoubaoProtocol.parseServerFrame(frame)
        #expect(parsed == .fullResponse(text: "测试识别结果", sequence: nil, isFinal: false))
    }

    @Test func parseGzippedFinalSequencedResponse() throws {
        let raw = Data(#"{"result":{"utterances":[{"text":"第一句"},{"text":"第二句"}]}}"#.utf8)
        let gz = try GzipCodec.compress(raw)

        var frame = Data([0x11, 0x93, 0x11, 0x00])
        let seq: Int32 = -5
        appendUInt32BE(&frame, UInt32(bitPattern: seq))
        appendUInt32BE(&frame, UInt32(gz.count))
        frame.append(gz)

        let parsed = try DoubaoProtocol.parseServerFrame(frame)
        #expect(parsed == .fullResponse(text: "第一句第二句", sequence: -5, isFinal: true))
    }

    @Test func parseServerErrorFrame() throws {
        let msg = Data("invalid credential".utf8)
        var frame = Data([0x11, 0xF0, 0x00, 0x00])
        appendUInt32BE(&frame, 45000010)
        appendUInt32BE(&frame, UInt32(msg.count))
        frame.append(msg)

        let parsed = try DoubaoProtocol.parseServerFrame(frame)
        #expect(parsed == .error(code: 45000010, message: "invalid credential"))
    }

    @Test func finishTimesOutPromptlyWithoutHangingTaskGroup() async {
        let session = DoubaoStreamingASRSession(
            config: ASRConfig(doubaoApiKey: "dummy"),
            finishTimeoutNanoseconds: 150_000_000
        )
        let startedAt = Date()
        do {
            _ = try await session.finish(finalPCM: Data())
            Issue.record("Expected ASRError.timeout")
        } catch ASRError.timeout {
            let elapsed = Date().timeIntervalSince(startedAt)
            #expect(elapsed < 2.0, "Timeout hung longer than expected: \(elapsed)s")
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func gzipDecompressRejectsTruncatedStreamWithoutLooping() {
        let validGzip = try! GzipCodec.compress(Data("hello world hello world hello world".utf8))
        let truncated = validGzip.prefix(max(1, validGzip.count / 2))
        do {
            _ = try GzipCodec.decompress(Data(truncated))
            Issue.record("Expected GzipError.decompressionFailed for truncated stream")
        } catch GzipError.decompressionFailed {
            // Expected clean failure
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    private func appendUInt32BE(_ data: inout Data, _ value: UInt32) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }
}
