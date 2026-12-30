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
        let request = json?["request"] as? [String: Any]
        #expect(request?["enable_nonstream"] as? Bool == true)
        #expect(request?["corpus"] == nil)
    }

    @Test func supportsNonstreamOnlyForAsyncEndpoint() {
        #expect(DoubaoProtocol.supportsNonstream(endpoint: "wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_async") == true)
        #expect(DoubaoProtocol.supportsNonstream(endpoint: "wss://openspeech.bytedance.com/api/v3/sauc/BIGMODEL_ASYNC") == true)
        #expect(DoubaoProtocol.supportsNonstream(endpoint: "wss://openspeech.bytedance.com/api/v3/sauc/bigmodel") == false)
        #expect(DoubaoProtocol.supportsNonstream(endpoint: "wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_nostream") == false)
    }

    @Test func fullClientRequestEncodesCorpusHotwordsAndDialogContext() throws {
        let hotwordsOnly = try DoubaoProtocol.makeFullClientRequest(
            uid: "test-uid",
            hotwords: ["  Orca ", "orca", "", "worktree"]
        )
        let hwJSON = try JSONSerialization.jsonObject(with: hotwordsOnly.subdata(in: 8..<hotwordsOnly.count)) as? [String: Any]
        let hwReq = try #require(hwJSON?["request"] as? [String: Any])
        let hwCorpus = try #require(hwReq["corpus"] as? [String: Any])
        let hwCtxStr = try #require(hwCorpus["context"] as? String)
        let hwCtx = try #require(JSONSerialization.jsonObject(with: Data(hwCtxStr.utf8)) as? [String: Any])
        let hwList = try #require(hwCtx["hotwords"] as? [[String: String]])
        #expect(hwList.map { $0["word"] ?? "" } == ["Orca", "worktree"])
        #expect(hwCtx["context_type"] == nil)

        let contextOnly = try DoubaoProtocol.makeFullClientRequest(
            uid: "test-uid",
            contextTexts: ["步长改成半小时", "柱状图显示有问题", "步长改成半小时"]
        )
        let ctxJSON = try JSONSerialization.jsonObject(with: contextOnly.subdata(in: 8..<contextOnly.count)) as? [String: Any]
        let ctxReq = try #require(ctxJSON?["request"] as? [String: Any])
        let ctxCorpus = try #require(ctxReq["corpus"] as? [String: Any])
        let ctxStr = try #require(ctxCorpus["context"] as? String)
        let ctxObj = try #require(JSONSerialization.jsonObject(with: Data(ctxStr.utf8)) as? [String: Any])
        #expect(ctxObj["hotwords"] == nil)
        #expect(ctxObj["context_type"] as? String == "dialog_ctx")
        let ctxData = try #require(ctxObj["context_data"] as? [[String: String]])
        #expect(ctxData.map { $0["text"] ?? "" } == ["步长改成半小时", "柱状图显示有问题"])

        let both = try DoubaoProtocol.makeFullClientRequest(
            uid: "test-uid",
            enableNonstream: false,
            hotwords: ["DotSay", "Orca"],
            contextTexts: ["刚才在修语音识别"]
        )
        let bothJSON = try JSONSerialization.jsonObject(with: both.subdata(in: 8..<both.count)) as? [String: Any]
        let bothReq = try #require(bothJSON?["request"] as? [String: Any])
        #expect(bothReq["enable_nonstream"] as? Bool == false)
        let bothCorpus = try #require(bothReq["corpus"] as? [String: Any])
        let bothCtxStr = try #require(bothCorpus["context"] as? String)
        let bothCtx = try #require(JSONSerialization.jsonObject(with: Data(bothCtxStr.utf8)) as? [String: Any])
        #expect((bothCtx["hotwords"] as? [[String: String]])?.map { $0["word"] ?? "" } == ["DotSay", "Orca"])
        #expect(bothCtx["context_type"] as? String == "dialog_ctx")
        #expect((bothCtx["context_data"] as? [[String: String]])?.map { $0["text"] ?? "" } == ["刚才在修语音识别"])
    }

    private final class MockTransportBox: @unchecked Sendable {
        let lock = NSLock()
        var received: [Data] = []
        var pendingCompletions: [@Sendable (Error?) -> Void] = []
        var inFlight = 0
        var maxInFlight = 0
        var sentCount = 0
        var reportedErrors = 0
    }

    @Test func serialFrameSenderPreservesStrictFIFOOrderAndRejectsPostFinal() {
        let sender = DoubaoSerialFrameSender()
        let box = MockTransportBox()

        let f0 = Data("init".utf8)
        let f1 = Data("chunk1".utf8)
        let f2 = Data("chunk2".utf8)
        let fFinal = Data("final".utf8)
        let fLate = Data("late".utf8)

        sender.enqueue(f0)
        sender.attach(
            transportSend: { frame, completion in
                box.lock.lock()
                box.inFlight += 1
                box.maxInFlight = max(box.maxInFlight, box.inFlight)
                box.received.append(frame)
                box.pendingCompletions.append(completion)
                box.lock.unlock()
            },
            onError: { err in
                Issue.record("Unexpected send error: \(err)")
            }
        )

        // While f0 is still in-flight, enqueue chunks and final frame, plus a stray post-final frame.
        sender.enqueue(f1)
        sender.enqueue(f2)
        sender.enqueueFinal(fFinal)
        sender.enqueue(fLate)

        // Only f0 should have been dispatched so far.
        #expect(box.lock.withLock { box.received } == [f0])

        while true {
            let nextCompletion: (@Sendable (Error?) -> Void)? = box.lock.withLock {
                guard !box.pendingCompletions.isEmpty else { return nil }
                box.inFlight -= 1
                return box.pendingCompletions.removeFirst()
            }
            guard let complete = nextCompletion else { break }
            complete(nil)
        }

        #expect(box.lock.withLock { box.maxInFlight } == 1)
        #expect(box.lock.withLock { box.received } == [f0, f1, f2, fFinal])
    }

    @Test func serialFrameSenderStopsAndReportsTransportErrors() {
        enum SampleError: Error { case brokenPipe }
        let sender = DoubaoSerialFrameSender()
        let box = MockTransportBox()

        sender.enqueue(Data([1]))
        sender.enqueue(Data([2]))
        sender.attach(
            transportSend: { _, completion in
                box.lock.withLock { box.sentCount += 1 }
                completion(SampleError.brokenPipe)
            },
            onError: { _ in
                box.lock.withLock { box.reportedErrors += 1 }
            }
        )

        #expect(box.lock.withLock { box.sentCount } == 1)
        #expect(box.lock.withLock { box.reportedErrors } == 1)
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

    @Test func streamingSessionUsesProfileTimeoutAndFailsPartialTextOnError() async {
        var profile = ASRProfile.doubaoDefault(name: "豆包")
        profile.doubaoApiKey = "dummy"
        profile.timeoutSeconds = 9.0
        let session = DoubaoStreamingASRSession(profile: profile)
        #expect(session.finishTimeoutNanoseconds == 9_000_000_000)

        session.updateText("一半文字", isFinal: false)
        session.fail(with: ASRError.connectionFailed("dropped"))
        do {
            _ = try await session.finish(finalPCM: Data())
            Issue.record("Partial text after a connection error must not be returned as success")
        } catch ASRError.connectionFailed {
            // Expected: the failover executor can now try the backup ASR.
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func streamingSessionReturnsFinalTextAfterServerFinalFrame() async {
        var profile = ASRProfile.doubaoDefault(name: "豆包")
        profile.doubaoApiKey = "dummy"
        let session = DoubaoStreamingASRSession(profile: profile)
        session.updateText("最终文本", isFinal: true)
        let text = try? await session.finish(finalPCM: Data())
        #expect(text == "最终文本")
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
