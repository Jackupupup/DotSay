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
        #expect(update.contains("\"input_audio_format\":\"pcm\""))
        #expect(update.contains("\"turn_detection\":null"))
        let append = try #require(String(data: BailianProtocol.realtimeAudioAppend(Data([1, 2, 3])), encoding: .utf8))
        #expect(append.contains("input_audio_buffer.append"))
        #expect(append.contains("AQID"))
        #expect(String(data: BailianProtocol.realtimeCommit(), encoding: .utf8)?.contains("input_audio_buffer.commit") == true)
        #expect(String(data: BailianProtocol.realtimeFinish(), encoding: .utf8)?.contains("session.finish") == true)
    }

    @Test func inferenceFramesUseRunTaskAndFinishTask() throws {
        let table = HotwordTable(entries: [HotwordEntry(word: "worktree", aliases: ["walk tree"])])
        let start = try #require(String(data: BailianProtocol.inferenceTaskStart(taskID: "task", model: "fun-asr-realtime", hotwords: table), encoding: .utf8))
        #expect(start.contains("run-task"))
        #expect(start.contains("fun-asr-realtime"))
        #expect(start.contains("\"streaming\":\"duplex\""))
        #expect(start.contains("\"task_group\":\"audio\""))
        #expect(start.contains("\"task\":\"asr\""))
        #expect(start.contains("\"function\":\"recognition\""))
        #expect(start.contains("\"vocabulary\":{\"worktree\":5}"))
        let finish = try #require(String(data: BailianProtocol.inferenceFinish(taskID: "task"), encoding: .utf8))
        #expect(finish.contains("finish-task"))
        #expect(finish.contains("\"input\":{}"))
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
        let preview = Data(#"{"type":"conversation.item.input_audio_transcription.text","text":"已确认","stash":"草稿"}"#.utf8)
        #expect(BailianProtocol.parseRealtimeEvent(preview) == .partial("已确认草稿"))
        let started = Data(#"{"header":{"event":"task-started"}}"#.utf8)
        #expect(BailianProtocol.parseInferenceEvent(started) == .started)
    }

    @Test func nestedInferenceResultsAndFailuresAreParsed() {
        let result = Data(#"{"header":{"event":"result-generated"},"payload":{"output":{"sentence":{"text":"嵌套结果"}}}}"#.utf8)
        #expect(BailianProtocol.parseInferenceEvent(result) == .partial("嵌套结果"))
        let failed = Data(#"{"header":{"event":"task-failed"},"payload":{"error":{"code":"InvalidTask","message":"bad request"}}}"#.utf8)
        #expect(BailianProtocol.parseInferenceEvent(failed) == .failed("bad request"))
        let realtimeFailed = Data(#"{"type":"error","error":{"message":"invalid session"}}"#.utf8)
        #expect(BailianProtocol.parseRealtimeEvent(realtimeFailed) == .failed("invalid session"))
        let empty = Data(#"{"type":"session.finished"}"#.utf8)
        #expect(BailianProtocol.parseRealtimeEvent(empty) == .finished)
    }

    @Test func allBailianStreamingModelsResolveToTheirDocumentedTransport() {
        let realtime = BailianEndpointResolver.resolve(
            baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1",
            model: "qwen3-asr-flash-realtime"
        )
        #expect(realtime?.transport == .bailianRealtimeWS)
        #expect(realtime?.url.absoluteString == "wss://dashscope.aliyuncs.com/api-ws/v1/realtime?model=qwen3-asr-flash-realtime")

        for model in [
            "qwen-audio-3.1-asr-flash-streaming",
            "fun-asr-realtime",
            "qwen-audio-4-asr-streaming",
            "paraformer-realtime-v2"
        ] {
            let endpoint = BailianEndpointResolver.resolve(
                baseURL: "https://workspace.cn-beijing.maas.aliyuncs.com",
                model: model
            )
            #expect(endpoint?.transport == .bailianInferenceWS)
            #expect(endpoint?.url.absoluteString == "wss://workspace.cn-beijing.maas.aliyuncs.com/api-ws/v1/inference")
        }
    }
}
