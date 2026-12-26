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
}
