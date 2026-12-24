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

    @Test func llmPreservesQuestionAndExclamationMarksFromASR() async {
        var profile = LLMProfile.bailianDefault(name: "主力百炼")
        profile.apiKey = "dummy-1"
        let pipeline = LLMPipelineConfig(
            enabled: true,
            systemPrompt: LLMConfig.defaultSystemPrompt,
            profiles: [profile]
        )

        let questionResult = await LLMCorrector.correctWithFailover(
            text: "是不是最契合的？",
            pipeline: pipeline,
            runner: { _, _, prompt in
                #expect(prompt.hasPrefix(LLMCorrector.builtInSpeechKernel))
                #expect(!prompt.contains("单句省略句末句号"))
                return "是不是最契合的？"
            }
        )
        #expect(questionResult.text == "是不是最契合的？")

        let exclamationResult = await LLMCorrector.correctWithFailover(
            text: "千万别删掉这个！",
            pipeline: pipeline,
            runner: { _, _, _ in
                return "千万别删掉这个！"
            }
        )
        #expect(exclamationResult.text == "千万别删掉这个！")

        let multiSentenceResult = await LLMCorrector.correctWithFailover(
            text: "有两个问题。第一个是配置问题。",
            pipeline: pipeline,
            runner: { _, _, _ in
                return "有两个问题。第一个是配置问题。"
            }
        )
        #expect(multiSentenceResult.text == "有两个问题。第一个是配置问题。")
    }

    @Test func llmFailoverPassesFormattedMessageWithoutDoubleWrapping() async {
        var profile = LLMProfile.bailianDefault(name: "主力百炼")
        profile.apiKey = "dummy-1"
        let pipeline = LLMPipelineConfig(
            enabled: true,
            systemPrompt: LLMConfig.defaultSystemPrompt,
            profiles: [profile]
        )

        var seenInput = ""
        let result = await LLMCorrector.correctWithFailover(
            text: "测试消息包装",
            pipeline: pipeline,
            runner: { input, _, _ in
                seenInput = input
                return "测试消息包装"
            }
        )
        #expect(result.text == "测试消息包装")
        #expect(seenInput == ActiveInputContext.proofreadMessage(for: "测试消息包装"))
        #expect(seenInput.components(separatedBy: "[待校对语音文本]").count == 2)
    }

    @Test func adaptiveTimeoutsScaleForLongDictationAndBudgetCapsFailover() async {
        #expect(LLMCorrector.adaptiveTimeoutSeconds(baseTimeout: 6, textLength: 10) == 6)
        #expect(LLMCorrector.adaptiveTimeoutSeconds(baseTimeout: 6, textLength: 500) == 14)
        #expect(LLMCorrector.adaptiveTimeoutSeconds(baseTimeout: 6, textLength: 100_000) == 60)
        #expect(LLMCorrector.pipelineTotalBudgetSeconds(textLength: 10, baseTimeouts: [6, 6]) == 12)
        #expect(LLMCorrector.pipelineTotalBudgetSeconds(textLength: 500, baseTimeouts: [6, 6]) == 21)
        #expect(LLMCorrector.pipelineTotalBudgetSeconds(textLength: 100_000, baseTimeouts: [6, 6]) == 90)

        #expect(HTTPASRClient.adaptiveTimeoutSeconds(baseTimeout: 15, pcmByteCount: 32_000 * 10) == 15)
        #expect(HTTPASRClient.adaptiveTimeoutSeconds(baseTimeout: 15, pcmByteCount: 32_000 * 120) == 70)
        #expect(HTTPASRClient.adaptiveTimeoutSeconds(baseTimeout: 15, pcmByteCount: 32_000 * 10_000) == 180)

        var primary = LLMProfile.bailianDefault(name: "主模型")
        primary.apiKey = "dummy-1"
        primary.timeoutSeconds = 6
        var backup = LLMProfile.volcArkDefault(name: "备用模型")
        backup.apiKey = "dummy-2"
        backup.timeoutSeconds = 6
        let pipeline = LLMPipelineConfig(enabled: true, systemPrompt: "p", profiles: [primary, backup])

        var attempted: [String] = []
        let result = await LLMCorrector.correctWithFailover(
            text: "测试预算",
            pipeline: pipeline,
            runner: { _, profile, _ in
                attempted.append(profile.name)
                if profile.id == primary.id {
                    throw LLMError.timeout
                }
                return "备用成功"
            }
        )
        #expect(result.text == "备用成功")
        #expect(result.didFallback == true)
        #expect(attempted == ["主模型", "备用模型"])
    }

    @Test func disabledPipelineSkipsLLMAndEmptyStyleUsesBuiltInKernelOnly() async {
        var profile = LLMProfile.bailianDefault(name: "主力百炼")
        profile.apiKey = "dummy-1"
        let ctx = ActiveInputContext(appName: "Orca", beforeCursor: "原本输入框里的内容", afterCursor: "")

        let disabledPipeline = LLMPipelineConfig(enabled: false, systemPrompt: LLMConfig.defaultSystemPrompt, profiles: [profile])
        var disabledInvoked = false
        let rawDisabled = "呃今天把每一个字都原封不动录下来。"
        let disabledResult = await LLMCorrector.correctWithFailover(
            text: rawDisabled,
            pipeline: disabledPipeline,
            context: ctx,
            runner: { _, _, _ in
                disabledInvoked = true
                return "被修改过的内容"
            }
        )
        #expect(disabledInvoked == false)
        #expect(disabledResult.text == rawDisabled)
        #expect(disabledResult.providerName == nil)
        #expect(disabledResult.didFallback == false)
        #expect(disabledResult.allFailed == false)

        for emptyPrompt in ["", "   \n\t  "] {
            let pipeline = LLMPipelineConfig(enabled: true, systemPrompt: emptyPrompt, profiles: [profile])
            var invoked = false
            var seenPrompt = ""
            let raw = "呃今天帮我打包婴儿本地。"
            let result = await LLMCorrector.correctWithFailover(
                text: raw,
                pipeline: pipeline,
                context: ctx,
                runner: { _, _, prompt in
                    invoked = true
                    seenPrompt = prompt
                    return "呃今天帮我打包到应用本地。"
                }
            )
            #expect(invoked == true)
            #expect(seenPrompt == LLMCorrector.builtInSpeechKernel)
            #expect(result.text == "呃今天帮我打包到应用本地。")
            #expect(result.providerName == "主力百炼")
            #expect(result.allFailed == false)

            // Kernel-only mode must still guard against over-deletion
            let rawWithTail = "我是不是本地还有一次修改没有同步到云端，只读告诉我。"
            let guarded = await LLMCorrector.correctWithFailover(
                text: rawWithTail,
                pipeline: pipeline,
                runner: { _, _, _ in
                    return "我是不是本地还有一次修改没有同步到云端？"
                }
            )
            #expect(guarded.text == rawWithTail)
        }
    }

    @Test func bailianMultimodalPayloadCarriesOnlyAudioAndNoHotwordPrompt() {
        let wav = WAVEncoder.encodePCM16kMono(Data(count: 320))
        let payload = HTTPASRClient.makeBailianMultimodalPayload(
            wavData: wav,
            model: "qwen3-asr-flash"
        )
        let msgs = payload["messages"] as? [[String: Any]] ?? []
        #expect(msgs.count == 1)
        #expect(msgs[0]["role"] as? String == "user")
        #expect(msgs[0]["content"] is [[String: Any]])
    }

    @Test func llmStaticSystemPromptStaysIdenticalAcrossContextForPrefixCache() async {
        let basePrompt = LLMConfig.defaultSystemPrompt
        #expect(LLMCorrector.effectiveSystemPrompt(basePrompt: "", context: nil) == LLMCorrector.builtInSpeechKernel)
        #expect(LLMCorrector.effectiveSystemPrompt(basePrompt: "   ", context: nil) == LLMCorrector.builtInSpeechKernel)
        #expect(LLMCorrector.effectiveSystemPrompt(basePrompt: LLMCorrector.builtInSpeechKernel, context: nil) == LLMCorrector.builtInSpeechKernel)

        let realContext = ActiveInputContext(appName: "Cursor", beforeCursor: "hello ", afterCursor: "")

        let promptNone = LLMCorrector.effectiveSystemPrompt(basePrompt: basePrompt, context: nil)
        let promptContextOnly = LLMCorrector.effectiveSystemPrompt(basePrompt: basePrompt, context: realContext)

        // Byte-for-byte identical for KV prefix cache stability
        #expect(promptNone == promptContextOnly)
        #expect(promptNone.hasPrefix(LLMCorrector.builtInSpeechKernel))
        #expect(promptNone.contains("用户风格要求：\(basePrompt)"))

        // Custom style prompt still gets byte-0 kernel prefix and is idempotent
        let customStyle = "整理为简洁的英文邮件"
        let customEffective = LLMCorrector.effectiveSystemPrompt(basePrompt: customStyle, context: realContext)
        #expect(customEffective.hasPrefix(LLMCorrector.builtInSpeechKernel))
        #expect(customEffective.contains("用户风格要求：\(customStyle)"))
        #expect(LLMCorrector.effectiveSystemPrompt(basePrompt: customEffective, context: nil) == customEffective)

        // Idempotent: calling effectiveSystemPrompt again (e.g. correctWithFailover -> correctDetailed) must not double-wrap
        #expect(LLMCorrector.effectiveSystemPrompt(basePrompt: promptNone, context: realContext) == promptNone)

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

        #expect(seenPromptWithoutContext == seenPromptWithContext)
        #expect(seenPromptWithContext.hasPrefix(LLMCorrector.builtInSpeechKernel))
        #expect(seenPromptWithContext.contains("用户风格要求：\(basePrompt)"))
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
