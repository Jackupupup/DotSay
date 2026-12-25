import Foundation
import Testing
@testable import DotSayCore

private final class SpeculativeCallRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var texts: [String] = []
    private var pipelines: [LLMPipelineConfig] = []
    private var cancelledCount = 0

    func record(text: String, pipeline: LLMPipelineConfig) {
        lock.withLock {
            texts.append(text)
            pipelines.append(pipeline)
        }
    }

    func recordCancellation() {
        lock.withLock {
            cancelledCount += 1
        }
    }

    var callCount: Int { lock.withLock { texts.count } }
    var recordedTexts: [String] { lock.withLock { texts } }
    var recordedPipelines: [LLMPipelineConfig] { lock.withLock { pipelines } }
    var cancellations: Int { lock.withLock { cancelledCount } }
}

private final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date = Date(timeIntervalSince1970: 1_000_000)) {
        self.current = start
    }

    func now() -> Date {
        lock.withLock { current }
    }

    func advance(by seconds: TimeInterval) {
        lock.withLock { current = current.addingTimeInterval(seconds) }
    }
}

private func makePipeline(
    systemPrompt: String = LLMConfig.defaultSystemPrompt,
    includeBackup: Bool = false,
    speculativePrePolish: Bool = true
) -> LLMPipelineConfig {
    var primary = LLMProfile.bailianDefault(name: "主力百炼")
    primary.apiKey = "dummy-primary-key"
    var profiles = [primary]
    if includeBackup {
        var backup = LLMProfile.volcArkDefault(name: "备用方舟")
        backup.apiKey = "dummy-backup-key"
        profiles.append(backup)
    }
    return LLMPipelineConfig(
        enabled: true,
        systemPrompt: systemPrompt,
        profiles: profiles,
        speculativePrePolish: speculativePrePolish
    )
}

@MainActor
private func waitForPrePolish(_ condition: () -> Bool) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now + .seconds(2)
    while !condition() && clock.now < deadline {
        try await clock.sleep(for: .milliseconds(5))
    }
    try #require(condition())
}

@Suite("SpeculativePrePolish")
struct SpeculativePrePolishTests {
    @Test func reconcileExactMatchForBuiltInAndCustomPrompts() {
        #expect(
            SpeculativeTextReconciler.reconcile(
                specRaw: "今天天气不错。",
                specPolished: "今天天气不错",
                finalRaw: "今天天气不错。",
                isConservativePrompt: true
            ) == "今天天气不错"
        )
        #expect(
            SpeculativeTextReconciler.reconcile(
                specRaw: "今天天气不错。",
                specPolished: "The weather is nice today.",
                finalRaw: "今天天气不错。",
                isConservativePrompt: false
            ) == "The weather is nice today."
        )
        #expect(
            SpeculativeTextReconciler.reconcile(
                specRaw: "",
                specPolished: "x",
                finalRaw: "x",
                isConservativePrompt: true
            ) == nil
        )
    }

    @Test func reconcileNeutralPunctuationAndWhitespaceDiffs() {
        // Added comma / whitespace difference
        #expect(
            SpeculativeTextReconciler.reconcile(
                specRaw: "我觉得可以",
                specPolished: "我觉得可以",
                finalRaw: "我觉得， 可以。",
                isConservativePrompt: true
            ) == "我觉得可以"
        )

        // Trailing pause comma stripped when finalized with period
        #expect(
            SpeculativeTextReconciler.reconcile(
                specRaw: "我觉得可以，",
                specPolished: "我觉得可以，",
                finalRaw: "我觉得可以。",
                isConservativePrompt: true
            ) == "我觉得可以"
        )

        // Multi-sentence trailing period restored when finalized with period
        #expect(
            SpeculativeTextReconciler.reconcile(
                specRaw: "你好。今天天气不错，",
                specPolished: "你好。今天天气不错，",
                finalRaw: "你好。今天天气不错。",
                isConservativePrompt: true
            ) == "你好。今天天气不错。"
        )

        // Neutral diff under custom prompt returns polished output verbatim
        #expect(
            SpeculativeTextReconciler.reconcile(
                specRaw: "今天天气不错",
                specPolished: "Nice weather today.",
                finalRaw: "今天天气不错。",
                isConservativePrompt: false
            ) == "Nice weather today."
        )
    }

    @Test func reconcileTerminalStrongPunctuationOnlyForConservativePrompt() {
        // Added question mark
        #expect(
            SpeculativeTextReconciler.reconcile(
                specRaw: "你觉得怎么样",
                specPolished: "你觉得怎么样。",
                finalRaw: "你觉得怎么样？",
                isConservativePrompt: true
            ) == "你觉得怎么样？"
        )
        // Updated exclamation -> question
        #expect(
            SpeculativeTextReconciler.reconcile(
                specRaw: "太好了！",
                specPolished: "太好了！",
                finalRaw: "太好了？",
                isConservativePrompt: true
            ) == "太好了？"
        )
        // Removed terminal question mark on multi-sentence text finalized with period
        #expect(
            SpeculativeTextReconciler.reconcile(
                specRaw: "先这样。你觉得呢？",
                specPolished: "先这样。你觉得呢？",
                finalRaw: "先这样。你觉得呢。",
                isConservativePrompt: true
            ) == "先这样。你觉得呢。"
        )
        // Removed terminal question mark on single-sentence text finalized with period
        #expect(
            SpeculativeTextReconciler.reconcile(
                specRaw: "你觉得呢？",
                specPolished: "你觉得呢？",
                finalRaw: "你觉得呢。",
                isConservativePrompt: true
            ) == "你觉得呢"
        )
        // Custom prompt MUST reject terminal strong punctuation mismatch
        #expect(
            SpeculativeTextReconciler.reconcile(
                specRaw: "你觉得怎么样",
                specPolished: "What do you think",
                finalRaw: "你觉得怎么样？",
                isConservativePrompt: false
            ) == nil
        )
        #expect(
            SpeculativeTextReconciler.reconcile(
                specRaw: "你觉得怎么样？",
                specPolished: "What do you think?",
                finalRaw: "你觉得怎么样。",
                isConservativePrompt: false
            ) == nil
        )
    }

    @Test func reconcileRejectsInternalStrongPunctuationWordsAndDecimalDots() {
        // Internal question mark changed
        #expect(
            SpeculativeTextReconciler.reconcile(
                specRaw: "行吗？我们走。",
                specPolished: "行吗？我们走。",
                finalRaw: "行吗，我们走。",
                isConservativePrompt: true
            ) == nil
        )
        // Word addition / self-correction
        #expect(
            SpeculativeTextReconciler.reconcile(
                specRaw: "五点前发给 Tom",
                specPolished: "五点前发给 Tom",
                finalRaw: "五点前发给 Tom，哦不对，发给 Anna",
                isConservativePrompt: true
            ) == nil
        )
        // Interior decimal/version dots must NEVER be stripped
        #expect(SpeculativeTextReconciler.neutralCore("qwen3.8") == "qwen3.8")
        #expect(SpeculativeTextReconciler.neutralCore("qwen38") == "qwen38")
        #expect(SpeculativeTextReconciler.neutralCore("v0.1.8.") == "v0.1.8")
        #expect(
            SpeculativeTextReconciler.reconcile(
                specRaw: "用 qwen3.8 模型",
                specPolished: "用 qwen3.8 模型",
                finalRaw: "用 qwen38 模型",
                isConservativePrompt: true
            ) == nil
        )
        #expect(
            SpeculativeTextReconciler.reconcile(
                specRaw: "圆周率是 3.14",
                specPolished: "圆周率是 3.14",
                finalRaw: "圆周率是 314",
                isConservativePrompt: true
            ) == nil
        )
        // Interior dot preserved even when sentence-ending dot differs
        #expect(
            SpeculativeTextReconciler.reconcile(
                specRaw: "version v0.1.8",
                specPolished: "version v0.1.8",
                finalRaw: "version v0.1.8.",
                isConservativePrompt: true
            ) == "version v0.1.8"
        )
    }

    @Test func reconcileEnforcesOverDeletionGuardForConservativePrompt() {
        let rawFinal = "我是不是本地还有一次修改没有同步到云端，只读告诉我。"
        let overDeleted = "我是不是本地还有一次修改没有同步到云端？"
        let reconciled = SpeculativeTextReconciler.reconcile(
            specRaw: "我是不是本地还有一次修改没有同步到云端只读告诉我",
            specPolished: overDeleted,
            finalRaw: rawFinal,
            isConservativePrompt: true
        )
        #expect(reconciled == rawFinal)
    }

    @MainActor
    @Test func pauseDebounceCachesResultAndDuplicatesDoNotResetTimer() async {
        let pipeline = makePipeline()
        let recorder = SpeculativeCallRecorder()
        let polisher = SpeculativeLLMPrePolisher(
            pipeline: pipeline,
            context: nil,
            config: SpeculativePrePolishConfig(pauseDelayNs: 45_000_000),
            runner: { text, cfg, _ in
                recorder.record(text: text, pipeline: cfg)
                return LLMCorrectionResult(text: "润色：\(text)", providerName: cfg.profiles.first?.name, didFallback: false, allFailed: false)
            }
        )

        polisher.updatePartialText("测试一下停顿预润色")
        try? await Task.sleep(nanoseconds: 25_000_000)
        // Repeated identical frame must NOT reset the timer
        polisher.updatePartialText("测试一下停顿预润色")
        try? await Task.sleep(nanoseconds: 25_000_000)
        polisher.updatePartialText("测试一下停顿预润色")
        try? await Task.sleep(nanoseconds: 35_000_000)

        #expect(recorder.callCount == 1)
        #expect(polisher.speculativeCallsMade == 1)
        #expect(polisher.hasReadyResult(for: "测试一下停顿预润色。", currentPipeline: pipeline) == true)

        let resolved = await polisher.resolve(finalASRText: "测试一下停顿预润色。", currentPipeline: pipeline)
        #expect(resolved?.hitKind == .cached)
        #expect(resolved?.correction.text == "润色：测试一下停顿预润色")
        #expect(recorder.callCount == 1)
    }

    @MainActor
    @Test func newWordsCancelIncompatibleInFlightAndRelaunchAfterPause() async throws {
        let pipeline = makePipeline()
        let recorder = SpeculativeCallRecorder()
        let polisher = SpeculativeLLMPrePolisher(
            pipeline: pipeline,
            context: nil,
            config: SpeculativePrePolishConfig(pauseDelayNs: 25_000_000),
            runner: { text, cfg, _ in
                recorder.record(text: text, pipeline: cfg)
                if text == "前半句" {
                    do {
                        try await Task.sleep(for: .seconds(5))
                    } catch {
                        recorder.recordCancellation()
                        return LLMCorrectionResult(text: text, providerName: nil, didFallback: false, allFailed: true)
                    }
                }
                return LLMCorrectionResult(text: "完成：\(text)", providerName: cfg.profiles.first?.name, didFallback: false, allFailed: false)
            }
        )
        defer { polisher.cancel() }

        polisher.updatePartialText("前半句")
        try await waitForPrePolish { recorder.callCount == 1 }

        // New words arrive -> cancels in-flight "前半句" and reschedules debounce
        polisher.updatePartialText("前半句加上后半句")
        try await waitForPrePolish {
            recorder.cancellations == 1
                && polisher.hasReadyResult(for: "前半句加上后半句。", currentPipeline: pipeline)
        }

        #expect(recorder.cancellations == 1)
        #expect(recorder.recordedTexts == ["前半句", "前半句加上后半句"])

        let resolved = await polisher.resolve(finalASRText: "前半句加上后半句。", currentPipeline: pipeline)
        #expect(resolved?.hitKind == .cached)
        #expect(resolved?.correction.text == "完成：前半句加上后半句")
    }

    @MainActor
    @Test func punctuationOnlyPartialKeepsCompatibleInFlightWithoutRestarting() async throws {
        let pipeline = makePipeline()
        let recorder = SpeculativeCallRecorder()
        let completion = AsyncStream<Void>.makeStream()
        defer { completion.continuation.finish() }
        let polisher = SpeculativeLLMPrePolisher(
            pipeline: pipeline,
            context: nil,
            config: SpeculativePrePolishConfig(pauseDelayNs: 25_000_000),
            runner: { text, cfg, _ in
                recorder.record(text: text, pipeline: cfg)
                for await _ in completion.stream {}
                return LLMCorrectionResult(text: "润色好了", providerName: cfg.profiles.first?.name, didFallback: false, allFailed: false)
            }
        )
        defer { polisher.cancel() }

        polisher.updatePartialText("今天真开心")
        try await waitForPrePolish { recorder.callCount == 1 }

        // Punctuation-only update keeps the in-flight request running and returns .inFlight on resolve
        polisher.updatePartialText("今天真开心，")
        // Let resolve reach its first suspension before letting the runner return.
        Task { @MainActor in completion.continuation.finish() }
        let resolved = await polisher.resolve(finalASRText: "今天真开心。", currentPipeline: pipeline)
        #expect(resolved?.hitKind == .inFlight)
        #expect(resolved?.correction.text == "润色好了")
        #expect(recorder.callCount == 1)
    }

    @MainActor
    @Test func notifyRecordingFinishingRespectsStabilityThreshold() async {
        let clock = MutableClock()
        let pipeline = makePipeline()
        let recorder = SpeculativeCallRecorder()

        // Case 1: not yet stable long enough -> does NOT launch
        let unstable = SpeculativeLLMPrePolisher(
            pipeline: pipeline,
            context: nil,
            config: SpeculativePrePolishConfig(pauseDelayNs: 5_000_000_000, releaseHeadStartMinStability: 0.20),
            now: { clock.now() },
            runner: { text, cfg, _ in
                recorder.record(text: text, pipeline: cfg)
                return LLMCorrectionResult(text: text, providerName: "主力百炼", didFallback: false, allFailed: false)
            }
        )
        unstable.updatePartialText("刚说完这句话")
        clock.advance(by: 0.10)
        unstable.notifyRecordingFinishing()
        try? await Task.sleep(nanoseconds: 30_000_000)
        #expect(recorder.callCount == 0)
        unstable.cancel()

        // Case 2: stable >= threshold -> launches immediately on release
        let stable = SpeculativeLLMPrePolisher(
            pipeline: pipeline,
            context: nil,
            config: SpeculativePrePolishConfig(pauseDelayNs: 5_000_000_000, releaseHeadStartMinStability: 0.20),
            now: { clock.now() },
            runner: { text, cfg, _ in
                recorder.record(text: text, pipeline: cfg)
                return LLMCorrectionResult(text: "提前完成：\(text)", providerName: "主力百炼", didFallback: false, allFailed: false)
            }
        )
        stable.updatePartialText("稳定等待松手")
        clock.advance(by: 0.25)
        stable.notifyRecordingFinishing()
        try? await Task.sleep(nanoseconds: 30_000_000)
        #expect(recorder.callCount == 1)
        let resolved = await stable.resolve(finalASRText: "稳定等待松手。", currentPipeline: pipeline)
        #expect(resolved?.hitKind == .cached)
        #expect(resolved?.correction.text == "提前完成：稳定等待松手")
    }

    @MainActor
    @Test func enforcesBudgetMinLengthMaxLengthAndPrimaryOnlyProfile() async {
        let pipeline = makePipeline(includeBackup: true)
        let recorder = SpeculativeCallRecorder()
        let polisher = SpeculativeLLMPrePolisher(
            pipeline: pipeline,
            context: nil,
            config: SpeculativePrePolishConfig(
                pauseDelayNs: 15_000_000,
                minContentLength: 2,
                maxSpeculativeCalls: 2,
                maxTextLength: 10
            ),
            runner: { text, cfg, _ in
                recorder.record(text: text, pipeline: cfg)
                return LLMCorrectionResult(text: text, providerName: cfg.profiles.first?.name, didFallback: false, allFailed: false)
            }
        )

        // Too short (1 content char)
        polisher.updatePartialText("嗯。")
        try? await Task.sleep(nanoseconds: 35_000_000)
        #expect(recorder.callCount == 0)

        // Too long (> 10 chars)
        polisher.updatePartialText("这是一段超过十个字符的长句子")
        try? await Task.sleep(nanoseconds: 35_000_000)
        #expect(recorder.callCount == 0)

        // Two valid calls hit maxSpeculativeCalls = 2
        polisher.updatePartialText("第一段")
        try? await Task.sleep(nanoseconds: 35_000_000)
        polisher.updatePartialText("第二段")
        try? await Task.sleep(nanoseconds: 35_000_000)
        polisher.updatePartialText("第三段")
        try? await Task.sleep(nanoseconds: 35_000_000)

        #expect(recorder.callCount == 2)
        #expect(polisher.speculativeCallsMade == 2)
        // Must only ever pass the primary profile to the speculative runner
        for capturedPipeline in recorder.recordedPipelines {
            #expect(capturedPipeline.profiles.count == 1)
            #expect(capturedPipeline.profiles[0].name == "主力百炼")
        }
        polisher.cancel()
    }

    @MainActor
    @Test func pipelineChangeFailureAndCancelInvalidateResult() async {
        let pipeline = makePipeline()

        // 1. Mid-recording pipeline change invalidates cache
        let changedPolisher = SpeculativeLLMPrePolisher(
            pipeline: pipeline,
            context: nil,
            config: SpeculativePrePolishConfig(pauseDelayNs: 15_000_000),
            runner: { text, _, _ in
                LLMCorrectionResult(text: "旧结果", providerName: "主力百炼", didFallback: false, allFailed: false)
            }
        )
        changedPolisher.updatePartialText("同一句话")
        try? await Task.sleep(nanoseconds: 40_000_000)
        var modifiedPipeline = pipeline
        modifiedPipeline.systemPrompt = "翻译成英文"
        #expect(changedPolisher.hasReadyResult(for: "同一句话", currentPipeline: modifiedPipeline) == false)
        let invalidated = await changedPolisher.resolve(finalASRText: "同一句话", currentPipeline: modifiedPipeline)
        #expect(invalidated == nil)

        // 2. Speculative failure (allFailed == true) is never cached
        let failingPolisher = SpeculativeLLMPrePolisher(
            pipeline: pipeline,
            context: nil,
            config: SpeculativePrePolishConfig(pauseDelayNs: 15_000_000),
            runner: { text, _, _ in
                LLMCorrectionResult(text: text, providerName: nil, didFallback: false, allFailed: true)
            }
        )
        failingPolisher.updatePartialText("会失败的请求")
        try? await Task.sleep(nanoseconds: 40_000_000)
        #expect(failingPolisher.hasReadyResult(for: "会失败的请求", currentPipeline: pipeline) == false)
        let failedResolved = await failingPolisher.resolve(finalASRText: "会失败的请求", currentPipeline: pipeline)
        #expect(failedResolved == nil)

        // 3. Cancel stops timer and in-flight task
        let recorder = SpeculativeCallRecorder()
        let cancelledPolisher = SpeculativeLLMPrePolisher(
            pipeline: pipeline,
            context: nil,
            config: SpeculativePrePolishConfig(pauseDelayNs: 15_000_000),
            runner: { text, cfg, _ in
                recorder.record(text: text, pipeline: cfg)
                do {
                    try await Task.sleep(nanoseconds: 500_000_000)
                } catch {
                    recorder.recordCancellation()
                }
                return LLMCorrectionResult(text: "不应返回", providerName: "主力百炼", didFallback: false, allFailed: false)
            }
        )
        cancelledPolisher.updatePartialText("取消测试")
        try? await Task.sleep(nanoseconds: 40_000_000)
        cancelledPolisher.cancel()
        try? await Task.sleep(nanoseconds: 25_000_000)
        #expect(recorder.cancellations == 1)
        let afterCancel = await cancelledPolisher.resolve(finalASRText: "取消测试", currentPipeline: pipeline)
        #expect(afterCancel == nil)
    }

    @Test func speculativePrePolishConfigDefaultsTrueForLegacyJSONAndRoundTripsFalse() throws {
        let legacyJSON = """
        {
          "enabled": true,
          "systemPrompt": "去除无义语气词。",
          "profiles": []
        }
        """
        let decodedLegacy = try JSONDecoder().decode(LLMPipelineConfig.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.speculativePrePolish == true)

        var disabled = decodedLegacy
        disabled.speculativePrePolish = false
        let encoded = try JSONEncoder().encode(disabled)
        let decodedDisabled = try JSONDecoder().decode(LLMPipelineConfig.self, from: encoded)
        #expect(decodedDisabled.speculativePrePolish == false)
    }
}
