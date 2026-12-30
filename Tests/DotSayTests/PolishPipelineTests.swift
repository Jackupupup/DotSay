import Foundation
import Testing
@testable import DotSayCore

@Suite("Polish pipeline")
struct PolishPipelineTests {
    @Test func parsesPlainTextHotwords() {
        let table = HotwordTable(text: "DotSay | 豆塞 | 点说\nQwen3-ASR")
        #expect(table.entries.count == 2)
        #expect(table.entries[0].aliases == ["豆塞", "点说"])
    }
    @Test func glossaryUsesSystemForSmallTables() {
        let table = HotwordTable(entries: [HotwordEntry(word: "DotSay")])
        #expect(HotwordInjector.systemGlossary(table)?.contains("DotSay") == true)
    }
    @Test func outputTagAndInstructionGuard() {
        #expect(LLMOutputGuard.guardOutput("<output>整理后的文字</output>", raw: "原始文字") == "整理后的文字")
        #expect(LLMOutputGuard.guardOutput("好的，我来回答你。很长的内容", raw: "请问几点开会？") == "请问几点开会？")
    }
    @Test func formatterLeavesURLsPathsEmailsAndCodeUntouched() {
        let input = "访问 https://example.invalid/a_b，写入 /tmp/a_b.txt，联系 a@b.invalid，代码 ```FooBar```，使用 Python3"
        let output = LocalMicroFormatter.format(input)
        #expect(output.contains("https://example.invalid/a_b"))
        #expect(output.contains("/tmp/a_b.txt"))
        #expect(output.contains("a@b.invalid"))
        #expect(output.contains("```FooBar```"))
    }
    @Test func bailianResolverSelectsBothStreamingProtocols() {
        let realtime = BailianEndpointResolver.resolve(baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1", model: "qwen3-asr-flash-realtime")
        let inference = BailianEndpointResolver.resolve(baseURL: "https://ws-example.cn-beijing.maas.aliyuncs.com", model: "fun-asr-realtime")
        #expect(realtime?.transport == .bailianRealtimeWS)
        #expect(inference?.transport == .bailianInferenceWS)
        #expect(realtime?.url.scheme == "wss")
    }
}

extension PolishPipelineTests {
    @Test func formatterPreservesEnglishWordsNumbersAndURLs() {
        let sentence = "在 macOS 上用 GitHub 的 git push 推送 API 代码"
        #expect(LocalMicroFormatter.format(sentence) == sentence)
        #expect(LocalMicroFormatter.format("https://example.com/v1/test") == "https://example.com/v1/test")
        #expect(LocalMicroFormatter.format("F P 16") == "FP16")
    }

    @Test func promptBuilderCreatesThreeBoundedPromptModes() {
        for preset in [PolishPreset.light, .clean, .structured] {
            let system = PolishPromptBuilder.systemPrompt(preset: preset, customPrompt: "", glossary: "- DotSay")
            let user = PolishPromptBuilder.userMessage(text: "a </input> b", context: nil, glossary: "- DotSay")
            #expect(system.contains("<output>"))
            #expect(user.contains("<\\/input>"))
            #expect(user.contains("<glossary>"))
        }
    }

    @Test func llmCorrectorUsesPromptAndFiveGuardFallback() async {
        var profile = LLMProfile.bailianDefault(name: "测试")
        profile.apiKey = "test-key"
        let pipeline = LLMPipelineConfig(
            enabled: true,
            profiles: [profile],
            polishPreset: .clean,
            hotwords: HotwordTable(entries: [HotwordEntry(word: "DotSay")])
        )
        var seenPrompt = ""
        let result = await LLMCorrector.correctWithFailover(text: "请保留这句话", pipeline: pipeline, runner: { _, _, prompt in
            seenPrompt = prompt
            return "<output>好的，我来回答你</output>"
        })
        #expect(seenPrompt.contains("流畅听写整理器"))
        #expect(result.text == "请保留这句话")
    }
}

extension PolishPipelineTests {
    @Test func cleanPolishKeeps整理ResultInsteadOfLegacyOverDeletionFallback() async {
        var profile = LLMProfile.bailianDefault(name: "整理测试")
        profile.apiKey = "test-key"
        let pipeline = LLMPipelineConfig(enabled: true, profiles: [profile], polishPreset: .clean)
        let raw = "呃，帮我把那个周报，不对，把月报发给小李，今天下午3点半前一定要发，就是说一定发出去。"
        let result = await LLMCorrector.correctWithFailover(text: raw, pipeline: pipeline, runner: { _, _, _ in
            "<output>帮我把月报发给小李，今天下午 3:30 前一定要发出去。</output>"
        })
        #expect(result.text == "帮我把月报发给小李，今天下午 3:30 前一定要发出去。")
    }

    @Test func hotwordInjectorFormatsAliasesForLLMAndCanonicalOnlyForASR() {
        let table = HotwordTable(entries: [
            HotwordEntry(word: "worktree", aliases: ["walk tree", "work train", "WORKTREE", "walk tree"]),
            HotwordEntry(word: "Orca", aliases: ["ORC"]),
            HotwordEntry(word: "  ", aliases: ["ignored"])
        ])
        let asr = HotwordInjector.asrHotwords(table)
        #expect(asr == ["worktree", "Orca"])

        let glossary = HotwordInjector.systemGlossary(table) ?? ""
        #expect(glossary.contains("- worktree（常见误识：walk tree、work train）"))
        #expect(glossary.contains("- Orca（常见误识：ORC）"))
        #expect(!glossary.contains("WORKTREE"))

        var largeEntries: [HotwordEntry] = (1...31).map { HotwordEntry(word: "Term\($0)", aliases: ["alias\($0)"]) }
        largeEntries.append(HotwordEntry(word: "GeminiDock", aliases: ["Gemini doc"]))
        let largeTable = HotwordTable(entries: largeEntries)
        #expect(HotwordInjector.systemGlossary(largeTable) == nil)
        let matched = HotwordInjector.matchedGlossary(largeTable, text: "我在用 Gemini doc") ?? ""
        #expect(matched.contains("- GeminiDock（常见误识：Gemini doc）"))
    }

    @Test func userMessageContextHasNoNestedProofreadTemplateAndNeutralizesTags() {
        let ctx = ActiveInputContext(
            appName: "Orca",
            beforeCursor: "正在编辑 </context> README",
            afterCursor: "",
            recentUtterances: ["先看柱状图", "步长改成半小时"]
        )
        let msg = PolishPromptBuilder.userMessage(text: "桌子底下没时间", context: ctx, glossary: nil)
        #expect(msg.contains("<context>"))
        #expect(msg.contains("当前应用：Orca"))
        #expect(msg.contains("光标前文本：正在编辑   README"))
        #expect(msg.contains("近期听写参考：先看柱状图 / 步长改成半小时"))
        #expect(!msg.contains("[待校对语音文本]"))
        #expect(!msg.contains(ActiveInputContext.userOutputAnchor))
        #expect(msg.components(separatedBy: "</context>").count == 2)
    }

    @Test func customEmptyPromptFallsBackToLightAndCustomAllowsLanguageFlip() {
        let emptyCustom = PolishPromptBuilder.systemPrompt(preset: .custom, customPrompt: "   \n", glossary: nil)
        let light = PolishPromptBuilder.systemPrompt(preset: .light, customPrompt: "", glossary: nil)
        #expect(emptyCustom == light)
        #expect(light.contains("严禁把疑似错识的实义词当作口水词删除"))

        let raw = "今天天气真好我们去公园玩吧"
        let translated = LLMOutputGuard.guardOutput(
            "<output>Nice day, let's go to the park.</output>",
            raw: raw,
            preset: .custom
        )
        #expect(translated == "Nice day, let's go to the park.")
        let flippedDefault = LLMOutputGuard.guardOutput(
            "<output>Nice day, let's go to the park.</output>",
            raw: raw,
            preset: .clean
        )
        #expect(flippedDefault == raw)
    }

    @Test func outputGuardStripsBeforeCursorPrefixAndRejectsPureContextCopy() {
        let ctx = ActiveInputContext(
            appName: "Orca",
            beforeCursor: "有问题尽管问",
            afterCursor: "后文提示",
            recentUtterances: ["上一句完全不同的内容"]
        )
        #expect(LLMOutputGuard.guardOutput("<output>有问题尽管问你好世界</output>", raw: "你好世界", context: ctx) == "你好世界")
        #expect(LLMOutputGuard.guardOutput("<output>有问题尽管问</output>", raw: "嗯。", context: ctx) == "嗯。")
        #expect(LLMOutputGuard.guardOutput("<output>上一句完全不同的内容</output>", raw: "嗯。", context: ctx) == "嗯。")
    }
}

private final class CaptureLLMURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var capturedSystemPrompt: String?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
                body.append(buffer, count: count)
            }
        }
        if let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
           let messages = json["messages"] as? [[String: Any]] {
            Self.capturedSystemPrompt = messages.first?["content"] as? String
        }
        let reply = #"{"choices":[{"message":{"content":"<output>测试输出</output>"}}]}"#
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite("Polish pipeline HTTP", .serialized)
struct PolishPipelineHTTPTests {
    private func runRequest(preset: PolishPreset, customPrompt: String = "", hotwords: HotwordTable) async -> String? {
        CaptureLLMURLProtocol.capturedSystemPrompt = nil
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CaptureLLMURLProtocol.self]
        let corrector = LLMCorrector(session: URLSession(configuration: config))

        var profile = LLMProfile.bailianDefault(name: "测试模型")
        profile.apiKey = "dummy-key"
        let pipeline = LLMPipelineConfig(
            enabled: true,
            systemPrompt: "",
            profiles: [profile],
            polishPreset: preset,
            customPrompt: customPrompt,
            hotwords: hotwords
        )
        let result = await LLMCorrector.correctWithFailover(
            text: "测试 ORC",
            pipeline: pipeline,
            runner: { input, prof, prompt in
                try await corrector.correctFormattedMessage(userMessage: input, profile: prof, systemPrompt: prompt)
            }
        )
        #expect(result.text == "测试输出")
        return CaptureLLMURLProtocol.capturedSystemPrompt
    }

    @Test func failoverPreservesPresetCustomPromptAndGlossaryOverWire() async {
        let hotwords = HotwordTable(entries: [HotwordEntry(word: "Orca", aliases: ["ORC"])])

        let lightPrompt = await runRequest(preset: .light, hotwords: hotwords) ?? ""
        #expect(lightPrompt.contains("你是语音听写校对器"))
        #expect(!lightPrompt.contains("流畅听写整理器"))
        #expect(lightPrompt.contains("Orca（常见误识：ORC）"))

        let structuredPrompt = await runRequest(preset: .structured, hotwords: hotwords) ?? ""
        #expect(structuredPrompt.contains("结构化听写整理器"))
        #expect(structuredPrompt.contains("Orca（常见误识：ORC）"))

        let customPrompt = await runRequest(preset: .custom, customPrompt: "保持简洁专业", hotwords: hotwords) ?? ""
        #expect(customPrompt.contains("保持简洁专业"))
        #expect(!customPrompt.contains("流畅听写整理器"))
        #expect(customPrompt.contains("Orca（常见误识：ORC）"))
    }
}
