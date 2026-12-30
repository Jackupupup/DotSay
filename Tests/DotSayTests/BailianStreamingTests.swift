import Foundation
import Testing
@testable import DotSayCore

@Suite("Bailian streaming protocols")
struct BailianStreamingTests {
    @Test func websocketRequestsCarryBearerHeaders() throws {
        let request = BailianProtocol.authorizedRequest(url: URL(string: "wss://dashscope.aliyuncs.com/api-ws/v1/realtime")!, apiKey: "test-key", realtime: true)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-key")
        #expect(request.value(forHTTPHeaderField: "OpenAI-Beta") == "realtime=v1")
    }

    @Test func realtimeFramesContainRequiredEventsAndAudio() throws {
        let table = HotwordTable(entries: [HotwordEntry(word: "DotSay", aliases: ["豆塞"]), HotwordEntry(word: "Orca", aliases: ["ORC"])])
        let update = try #require(String(data: BailianProtocol.realtimeSessionUpdate(model: "qwen3-asr-flash-realtime", hotwords: table), encoding: .utf8))
        #expect(update.contains("session.update"))
        #expect(update.contains("DotSay\\nOrca"))
        #expect(!update.contains("常见误识"))
        let append = try #require(String(data: BailianProtocol.realtimeAudioAppend(Data([1, 2, 3])), encoding: .utf8))
        #expect(append.contains("input_audio_buffer.append"))
        #expect(append.contains("AQID"))
        #expect(String(data: BailianProtocol.realtimeCommit(), encoding: .utf8)?.contains("input_audio_buffer.commit") == true)
    }

    @Test func inferenceFramesUseRunTaskAndFinishTask() throws {
        let table = HotwordTable(entries: [HotwordEntry(word: "worktree", aliases: ["walk tree"])])
        let start = try #require(String(data: BailianProtocol.inferenceTaskStart(taskID: "task", model: "fun-asr-realtime", hotwords: table), encoding: .utf8))
        #expect(start.contains("run-task"))
        #expect(start.contains("fun-asr-realtime"))
        #expect(start.contains("\"vocabulary\":\"worktree\""))
        #expect(!start.contains("常见误识"))
        let finish = try #require(String(data: BailianProtocol.inferenceFinish(taskID: "task"), encoding: .utf8))
        #expect(finish.contains("finish-task"))
    }

    @Test func realtimeAndInferenceEventsParsePartialAndFinalText() {
        let realtime = Data(#"{"type":"conversation.item.input_audio_transcription.completed","transcript":"完成"}"#.utf8)
        #expect(BailianProtocol.parseRealtimeEvent(realtime) == .final("完成"))
        let inference = Data(#"{"header":{"event":"task-finished"},"payload":{"text":"结果"}}"#.utf8)
        #expect(BailianProtocol.parseInferenceEvent(inference) == .final("结果"))
    }
}

extension BailianStreamingTests {
    @Test func realtimeDeltaAndInferenceStartedEventsAreDistinct() {
        let delta = Data(#"{"type":"conversation.item.input_audio_transcription.delta","delta":{"text":"月报"}}"#.utf8)
        #expect(BailianProtocol.parseRealtimeEvent(delta) == .delta("月报"))
        let started = Data(#"{"header":{"event":"task-started"}}"#.utf8)
        #expect(BailianProtocol.parseInferenceEvent(started) == .started)
    }
}
