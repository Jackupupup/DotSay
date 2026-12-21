import Foundation
import Testing
@testable import DotSayCore

@Suite("FailoverAndWAV")
struct FailoverTests {
    @Test func wavEncoderWritesValidHeader() {
        let pcm = Data(repeating: 0x01, count: 3200)
        let wav = WAVEncoder.encodePCM16kMono(pcm)
        #expect(wav.count == 44 + 3200)
        #expect(String(data: wav.subdata(in: 0..<4), encoding: .ascii) == "RIFF")
        #expect(String(data: wav.subdata(in: 8..<12), encoding: .ascii) == "WAVE")
        #expect(String(data: wav.subdata(in: 12..<16), encoding: .ascii) == "fmt ")
        #expect(String(data: wav.subdata(in: 36..<40), encoding: .ascii) == "data")
    }

    @Test func asrFailoverSwitchesToBackup() async throws {
        var p1 = ASRProfile.doubaoDefault(name: "主力豆包")
        p1.doubaoApiKey = "dummy-1"
        var p2 = ASRProfile.bailianDefault(name: "备用百炼")
        p2.apiKey = "dummy-2"

        var switchedTo: [String] = []
        let result = try await ASRFailoverExecutor.execute(
            profiles: [p1, p2],
            fullPCM: Data([1, 2, 3, 4]),
            remainingPCM: Data(),
            primaryStreamingSession: nil,
            onSwitchingProvider: { name in
                switchedTo.append(name)
            },
            bufferedRunner: { profile, _ in
                if profile.id == p1.id {
                    throw ASRError.timeout
                }
                return "备用识别成功"
            }
        )

        #expect(result.text == "备用识别成功")
        #expect(result.providerName == "备用百炼")
        #expect(result.didFallback == true)
        #expect(switchedTo == ["备用百炼"])
    }

    @Test func asrFailoverThrowsWhenAllFail() async {
        var p1 = ASRProfile.doubaoDefault(name: "主力")
        p1.doubaoApiKey = "dummy-1"
        var p2 = ASRProfile.bailianDefault(name: "备用")
        p2.apiKey = "dummy-2"

        do {
            _ = try await ASRFailoverExecutor.execute(
                profiles: [p1, p2],
                fullPCM: Data([1, 2]),
                remainingPCM: Data(),
                primaryStreamingSession: nil,
                bufferedRunner: { _, _ in
                    throw ASRError.connectionFailed("down")
                }
            )
            Issue.record("Expected error when all ASR providers fail")
        } catch {
            #expect(error is ASRError)
        }
    }

    @Test func llmFailoverSwitchesAndFallsBackToRawText() async {
        var m1 = LLMProfile.bailianDefault(name: "主力百炼")
        m1.apiKey = "dummy-1"
        var m2 = LLMProfile.volcArkDefault(name: "备用方舟")
        m2.apiKey = "dummy-2"
        let pipeline = LLMPipelineConfig(enabled: true, systemPrompt: "p", profiles: [m1, m2])

        let fallbackOK = await LLMCorrector.correctWithFailover(
            text: "原始文本",
            pipeline: pipeline,
            runner: { _, profile, _ in
                if profile.id == m1.id {
                    throw LLMError.httpError(statusCode: 403, message: "quota")
                }
                return "润色后的文本"
            }
        )
        #expect(fallbackOK.text == "润色后的文本")
        #expect(fallbackOK.providerName == "备用方舟")
        #expect(fallbackOK.didFallback == true)
        #expect(fallbackOK.allFailed == false)

        let allDown = await LLMCorrector.correctWithFailover(
            text: "原始文本",
            pipeline: pipeline,
            runner: { _, _, _ in
                throw LLMError.httpError(statusCode: 429, message: "rate")
            }
        )
        #expect(allDown.text == "原始文本")
        #expect(allDown.allFailed == true)

        let rawWithInstruction = "我是不是本地还有一次修改没有同步到云端，只读告诉我。"
        let conservativePipeline = LLMPipelineConfig(
            enabled: true,
            systemPrompt: LLMConfig.defaultSystemPrompt,
            profiles: [m1, m2]
        )
        let overDeleted = await LLMCorrector.correctWithFailover(
            text: rawWithInstruction,
            pipeline: conservativePipeline,
            runner: { _, _, _ in
                return "我是不是本地还有一次修改没有同步到云端？"
            }
        )
        #expect(overDeleted.text == rawWithInstruction)
        #expect(overDeleted.allFailed == false)

        // User-authored custom prompt (e.g., translation/summarization) must be respected without over-deletion rejection
        let customPipeline = LLMPipelineConfig(
            enabled: true,
            systemPrompt: "请把用户说的话翻译成简洁英文",
            profiles: [m1]
        )
        let translated = await LLMCorrector.correctWithFailover(
            text: "今天天气真好我们去公园玩吧",
            pipeline: customPipeline,
            runner: { _, _, _ in
                return "Nice weather today, let's go to the park."
            }
        )
        #expect(translated.text == "Nice weather today, let's go to the park.")
        #expect(translated.providerName == "主力百炼")
        #expect(translated.allFailed == false)
    }

    @Test func emptyPromptSkipsLLMCompletelyAndPreservesRawTextVerbatim() async {
        var profile = LLMProfile.bailianDefault(name: "主力百炼")
        profile.apiKey = "dummy-1"
        let ctx = ActiveInputContext(appName: "Orca", beforeCursor: "原本输入框里的内容", afterCursor: "")

        for emptyPrompt in ["", "   \n\t  "] {
            let pipeline = LLMPipelineConfig(enabled: true, systemPrompt: emptyPrompt, profiles: [profile])
            var invoked = false
            let raw = "呃今天把每一个字都原封不动录下来。"
            let result = await LLMCorrector.correctWithFailover(
                text: raw,
                pipeline: pipeline,
                context: ctx,
                runner: { _, _, _ in
                    invoked = true
                    return "被修改过的内容"
                }
            )
            #expect(invoked == false)
            #expect(result.text == raw)
            #expect(result.providerName == nil)
            #expect(result.didFallback == false)
            #expect(result.allFailed == false)
        }
    }

    @Test func httpASRHotwordsEncodeForBailianMultimodalAndWhisperSafely() {
        let wav = WAVEncoder.encodePCM16kMono(Data(count: 320))
        let payloadNoHotwords = HTTPASRClient.makeBailianMultimodalPayload(
            wavData: wav,
            model: "qwen3-asr-flash",
            hotwords: []
        )
        let msgsNoHotwords = payloadNoHotwords["messages"] as? [[String: Any]] ?? []
        #expect(msgsNoHotwords.count == 1)
        #expect(msgsNoHotwords[0]["role"] as? String == "user")

        let payloadWithHotwords = HTTPASRClient.makeBailianMultimodalPayload(
            wavData: wav,
            model: "qwen3-asr-flash",
            hotwords: ["  DotSay ", "dotsay", "Antigravity"]
        )
        let msgsWithHotwords = payloadWithHotwords["messages"] as? [[String: Any]] ?? []
        #expect(msgsWithHotwords.count == 2)
        #expect(msgsWithHotwords[0]["role"] as? String == "system")
        #expect(msgsWithHotwords[0]["content"] as? String == "DotSay、Antigravity")
        #expect(msgsWithHotwords[1]["role"] as? String == "user")

        #expect(HTTPASRClient.whisperHotwordPrompt(from: []) == nil)
        let whisperPrompt = HTTPASRClient.whisperHotwordPrompt(from: ["DotSay", "Antigravity", "dotsay"])
        #expect(whisperPrompt == "DotSay, Antigravity")
        #expect(HTTPASRClient.sanitizeWhisperPromptEcho(text: "DotSay, Antigravity", hotwords: ["DotSay", "Antigravity"], prompt: whisperPrompt) == "")
        #expect(HTTPASRClient.sanitizeWhisperPromptEcho(text: "DotSay 很好用", hotwords: ["DotSay", "Antigravity"], prompt: whisperPrompt) == "DotSay 很好用")
        #expect(HTTPASRClient.sanitizeWhisperPromptEcho(text: "  Hello DotSay \n", hotwords: [], prompt: nil) == "Hello DotSay")

        #expect(ASRProviderKind.doubaoStreaming.supportsCloudHotwords == true)
        #expect(ASRProviderKind.bailianMultimodal.supportsCloudHotwords == true)
        #expect(ASRProviderKind.openAIWhisper.supportsCloudHotwords == true)
        #expect(ASRProviderKind.deepseekASR.supportsCloudHotwords == false)
    }

    @Test func llmContextIsolationAddendumIsAttachedOnlyWhenContextExists() async {
        let basePrompt = LLMConfig.defaultSystemPrompt
        #expect(LLMCorrector.effectiveSystemPrompt(basePrompt: basePrompt, context: nil) == basePrompt)

        let emptyContext = ActiveInputContext(appName: nil, beforeCursor: "   ", afterCursor: "")
        #expect(LLMCorrector.effectiveSystemPrompt(basePrompt: basePrompt, context: emptyContext) == basePrompt)

        let strippedOnlyContext = ActiveInputContext(appName: nil, beforeCursor: "[待校对语音文本]", afterCursor: "")
        #expect(strippedOnlyContext.hasFormattedContext == false)
        #expect(LLMCorrector.effectiveSystemPrompt(basePrompt: basePrompt, context: strippedOnlyContext) == basePrompt)

        let realContext = ActiveInputContext(appName: "Cursor", beforeCursor: "hello ", afterCursor: "")
        let augmented = LLMCorrector.effectiveSystemPrompt(basePrompt: basePrompt, context: realContext)
        #expect(augmented.hasPrefix(basePrompt))
        #expect(augmented.contains(LLMCorrector.contextIsolationSystemAddendum))

        var profile = LLMProfile.bailianDefault(name: "主力")
        profile.apiKey = "dummy-1"
        let pipeline = LLMPipelineConfig(enabled: true, systemPrompt: basePrompt, profiles: [profile])

        var seenPromptWithoutContext = ""
        _ = await LLMCorrector.correctWithFailover(
            text: "测试一下",
            pipeline: pipeline,
            context: nil,
            runner: { input, _, prompt in
                seenPromptWithoutContext = prompt
                return input
            }
        )
        #expect(seenPromptWithoutContext == basePrompt)

        var seenPromptWithContext = ""
        _ = await LLMCorrector.correctWithFailover(
            text: "测试一下",
            pipeline: pipeline,
            context: realContext,
            runner: { _, _, prompt in
                seenPromptWithContext = prompt
                return "测试一下"
            }
        )
        #expect(seenPromptWithContext.contains(LLMCorrector.contextIsolationSystemAddendum))
    }

    private func makeTonePCM(sampleCount: Int, amplitude: Int16 = 4000) -> Data {
        var data = Data(capacity: sampleCount * 2)
        for i in 0..<sampleCount {
            let phase = 2.0 * Double.pi * 440.0 * Double(i) / 16_000.0
            let sample = Int16(Double(amplitude) * sin(phase))
            var le = sample.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        return data
    }

    @Test func hasAudibleSpeechDistinguishesSilenceAndSpeech() {
        #expect(ASRFailoverExecutor.hasAudibleSpeech(Data()) == false)
        #expect(ASRFailoverExecutor.hasAudibleSpeech(Data(count: 1600)) == false)
        #expect(ASRFailoverExecutor.hasAudibleSpeech(Data(count: 6400)) == false)
        // Low ambient room noise (~ -38 dBFS) must NOT trigger audible-speech failover
        #expect(ASRFailoverExecutor.hasAudibleSpeech(makeTonePCM(sampleCount: 6400, amplitude: 550)) == false)
        // Brief 20 ms click padded with silence must NOT trigger failover
        var briefClick = makeTonePCM(sampleCount: 320, amplitude: 3000)
        briefClick.append(Data(count: 6400))
        #expect(ASRFailoverExecutor.hasAudibleSpeech(briefClick) == false)
        // Genuine speech energy passes
        #expect(ASRFailoverExecutor.hasAudibleSpeech(makeTonePCM(sampleCount: 3200, amplitude: 2000)) == true)
    }

    @Test func emptyTranscriptOnAudibleSpeechFailsOverToBackup() async throws {
        var p1 = ASRProfile.doubaoDefault(name: "主力豆包")
        p1.doubaoApiKey = "dummy-1"
        var p2 = ASRProfile.bailianDefault(name: "备用百炼")
        p2.apiKey = "dummy-2"

        let audiblePCM = makeTonePCM(sampleCount: 4800, amplitude: 3000)
        let result = try await ASRFailoverExecutor.execute(
            profiles: [p1, p2],
            fullPCM: audiblePCM,
            remainingPCM: Data(),
            primaryStreamingSession: nil,
            bufferedRunner: { profile, _ in
                if profile.id == p1.id {
                    return "   "
                }
                return "Antigravity"
            }
        )
        #expect(result.text == "Antigravity")
        #expect(result.providerName == "备用百炼")
        #expect(result.didFallback == true)
    }

    @Test func emptyTranscriptOnSilenceDoesNotInvokeBackup() async throws {
        var p1 = ASRProfile.doubaoDefault(name: "主力豆包")
        p1.doubaoApiKey = "dummy-1"
        var p2 = ASRProfile.bailianDefault(name: "备用百炼")
        p2.apiKey = "dummy-2"

        let silentPCM = Data(count: 6400)
        let result = try await ASRFailoverExecutor.execute(
            profiles: [p1, p2],
            fullPCM: silentPCM,
            remainingPCM: Data(),
            primaryStreamingSession: nil,
            bufferedRunner: { profile, _ in
                if profile.id == p1.id {
                    return ""
                }
                Issue.record("Backup ASR should not be called on silent PCM")
                return "ShouldNotRun"
            }
        )
        #expect(result.text == "")
        #expect(result.didFallback == false)
    }

    private final class StubStreamingSession: StreamingASRSession {
        func start(onPartialText: @escaping (String) -> Void) {}
        func sendAudioChunk(_ pcmData: Data) {}
        func finish(finalPCM: Data) async throws -> String { "" }
        func cancel() {}
    }

    @Test func singleStreamingEmptyOnAudibleSpeechReplaysBufferedOnce() async throws {
        var single = ASRProfile.doubaoDefault(name: "单主力豆包")
        single.doubaoApiKey = "dummy-1"

        // Audible speech -> replays buffered PCM once
        let audibleResult = try await ASRFailoverExecutor.execute(
            profiles: [single],
            fullPCM: makeTonePCM(sampleCount: 4800, amplitude: 3000),
            remainingPCM: Data(),
            primaryStreamingSession: StubStreamingSession(),
            streamFinisher: { _, _ in "" },
            bufferedRunner: { _, _ in "Antigravity" }
        )
        #expect(audibleResult.text == "Antigravity")
        #expect(audibleResult.providerName == "单主力豆包")
        #expect(audibleResult.didFallback == false)

        // Silence -> does NOT replay buffered PCM
        let silentResult = try await ASRFailoverExecutor.execute(
            profiles: [single],
            fullPCM: Data(count: 6400),
            remainingPCM: Data(),
            primaryStreamingSession: StubStreamingSession(),
            streamFinisher: { _, _ in "" },
            bufferedRunner: { _, _ in
                Issue.record("Should not replay buffered PCM on silent audio")
                return "ShouldNotRun"
            }
        )
        #expect(silentResult.text == "")
        #expect(silentResult.didFallback == false)
    }

    @Test func httpClientsReuseSharedEphemeralSessionWithoutDiskCacheOrCookies() {
        var transientLLM: LLMCorrector? = LLMCorrector()
        let firstLLMSession = transientLLM?.session
        transientLLM = nil // Deallocating one instance must NOT tear down the shared pool

        let secondLLM = LLMCorrector()
        #expect(firstLLMSession === secondLLM.session)
        #expect(secondLLM.session === LLMCorrector.sharedSession)
        #expect(secondLLM.session.configuration.urlCache == nil)
        #expect(secondLLM.session.configuration.httpCookieStorage == nil)
        #expect(secondLLM.session.configuration.httpShouldSetCookies == false)

        var transientASR: HTTPASRClient? = HTTPASRClient()
        let firstASRSession = transientASR?.session
        transientASR = nil

        let secondASR = HTTPASRClient()
        #expect(firstASRSession === secondASR.session)
        #expect(secondASR.session === HTTPASRClient.sharedSession)
        #expect(secondASR.session.configuration.urlCache == nil)
        #expect(secondASR.session.configuration.httpCookieStorage == nil)
        #expect(secondASR.session.configuration.httpShouldSetCookies == false)
    }
}
