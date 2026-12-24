import Foundation
import Testing
@testable import DotSayCore

@Suite("WordReplacementAndAutoLearn")
struct WordReplacementTests {
    @Test func asciiWordBoundaryAndCaseInsensitiveReplacement() {
        let rules = [
            WordReplacementRule(source: "dsay", target: "DotSay"),
            WordReplacementRule(source: "api", target: "API")
        ]
        #expect(WordReplacementEngine.apply(to: "把这个 api 写入 DSay 吧", rules: rules) == "把这个 API 写入 DotSay 吧")
        #expect(WordReplacementEngine.apply(to: "rapidapi stays intact", rules: rules) == "rapidapi stays intact")
    }

    @Test func cjkLongerRulePrecedenceAndDisabledSkipped() {
        let rules = [
            WordReplacementRule(source: "山电", target: "闪电"),
            WordReplacementRule(source: "山电说", target: "闪电说APP"),
            WordReplacementRule(source: "禁用词", target: "不应该替换", enabled: false)
        ]
        #expect(WordReplacementEngine.apply(to: "我用山电说测试禁用词", rules: rules) == "我用闪电说APP测试禁用词")
    }

    @Test func escapesDollarSignInReplacementTemplate() {
        let rules = [
            WordReplacementRule(source: "price", target: "$100")
        ]
        #expect(WordReplacementEngine.apply(to: "total price now", rules: rules) == "total $100 now")
    }

    @Test func singlePassReplacementPreventsCascadingDoubleRewrite() {
        let rules = [
            WordReplacementRule(source: "百练", target: "阿里云百炼"),
            WordReplacementRule(source: "百炼", target: "百炼平台"),
            WordReplacementRule(source: "dsay", target: "DotSay"),
            WordReplacementRule(source: "DotSay", target: "DotSay App")
        ]
        #expect(WordReplacementEngine.apply(to: "我在百练测试 dsay", rules: rules) == "我在阿里云百炼测试 DotSay")
    }

    @Test func diffExtractsWholeEnglishWordReplacement() {
        let learned = PostPasteEditDiff.extractReplacement(
            original: "把这个 API 写入 dsay 吧",
            edited: "把这个 API 写入 DotSay 吧"
        )
        #expect(learned?.source == "dsay")
        #expect(learned?.target == "DotSay")
    }

    @Test func diffExtractsGymToGemini() {
        let learned = PostPasteEditDiff.extractReplacement(
            original: "Antigravity 还有 gym",
            edited: "Antigravity 还有 gemini "
        )
        #expect(learned?.source == "gym")
        #expect(learned?.target == "gemini")
    }

    @Test func diffExtractsCJKReplacement() {
        let learned = PostPasteEditDiff.extractReplacement(
            original: "我用扇点说来听写",
            edited: "我用闪电说来听写"
        )
        #expect(learned?.source == "扇点")
        #expect(learned?.target == "闪电")
    }

    @Test func diffRejectsNoiseAndFullRewrite() {
        // Single-character change rejected
        #expect(PostPasteEditDiff.extractReplacement(original: "我的东西", edited: "我得东西") == nil)
        // Pure deletion rejected
        #expect(PostPasteEditDiff.extractReplacement(original: "你好世界", edited: "你好") == nil)
        // Full sentence rewrite rejected
        #expect(PostPasteEditDiff.extractReplacement(
            original: "今天天气真不错我们出去玩吧",
            edited: "明天要开会记得提前准备材料"
        ) == nil)
    }

    @Test func activeContextFormatsUserMessage() {
        let ctx = ActiveInputContext(appName: "Cursor", beforeCursor: "let app = ", afterCursor: ";")
        let formatted = ctx.formatUserMessage(for: "dsay")
        #expect(formatted.contains("当前应用：Cursor"))
        #expect(formatted.contains("光标前文本：let app = "))
        #expect(formatted.contains("光标后文本：;"))
        #expect(formatted.contains("[待校对语音文本]\ndsay"))
    }

    /// Without any context the utterance must still be wrapped as data, or the model may answer it.
    @Test func utteranceWithoutContextIsStillWrappedAsData() {
        let empty = ActiveInputContext(appName: nil, beforeCursor: "", afterCursor: "")
        for message in [empty.formatUserMessage(for: "帮我写一首关于春天的诗"), ActiveInputContext.proofreadMessage(for: "帮我写一首关于春天的诗")] {
            #expect(message.hasPrefix("[待校对语音文本]\n帮我写一首关于春天的诗"))
            #expect(message.contains(ActiveInputContext.userOutputAnchor))
            #expect(!message.contains("[参考上下文"))
        }
    }

    @Test func smartAutoLearnAcceptsPhoneticAndBrandTermsAndDefersUnrelatedEdits() {
        // Immediate learn: CJK exact/close homophones
        #expect(PostPasteEditDiff.shouldLearnImmediately(source: "闪电硕", target: "闪电说") == true)
        #expect(PostPasteEditDiff.shouldLearnImmediately(source: "百练", target: "百炼") == true)
        #expect(PostPasteEditDiff.shouldLearnImmediately(source: "胶南", target: "胶囊") == true)

        // Immediate learn: genuine CJK→ASCII phonetic transliterations & close ASCII spelling/casing fixes
        #expect(PostPasteEditDiff.shouldLearnImmediately(source: "欧卡", target: "Orca") == true)
        #expect(PostPasteEditDiff.shouldLearnImmediately(source: "杰米尼", target: "Gemini") == true)
        #expect(PostPasteEditDiff.shouldLearnImmediately(source: "克劳德", target: "Claude") == true)
        #expect(PostPasteEditDiff.shouldLearnImmediately(source: "dsay", target: "DotSay") == true)
        #expect(PostPasteEditDiff.shouldLearnImmediately(source: "antigravity", target: "Antigravity") == true)

        // Deferred (must NOT learn immediately): semantic/wording swaps & low-similarity edits
        #expect(PostPasteEditDiff.shouldLearnImmediately(source: "分支", target: "main") == false)
        #expect(PostPasteEditDiff.shouldLearnImmediately(source: "语音软件", target: "DotSay") == false)
        #expect(PostPasteEditDiff.shouldLearnImmediately(source: "bot", target: "bug") == false)
        #expect(PostPasteEditDiff.shouldLearnImmediately(source: "master", target: "main") == false)
        #expect(PostPasteEditDiff.shouldLearnImmediately(source: "键盘", target: "胶囊") == false)
        #expect(PostPasteEditDiff.shouldLearnImmediately(source: "前面", target: "胶囊") == false)
        #expect(PostPasteEditDiff.shouldLearnImmediately(source: "hello", target: "world") == false)
    }

    @Test func diffExtractsTypoToDotSayAndLearnsImmediately() {
        let extracted = PostPasteEditDiff.extractReplacement(
            original: "打开引导那边，欢迎使用 dsay 下面那个系统权限一直有蓝色的方框",
            edited: "打开引导那边，欢迎使用 dotsay 下面那个系统权限一直有蓝色的方框"
        )
        #expect(extracted?.source == "dsay")
        #expect(extracted?.target == "dotsay")
        #expect(PostPasteEditDiff.shouldLearnImmediately(source: "dsay", target: "dotsay") == true)
    }

    @Test func diffRejectsPlaceholderAndUnrelatedFullReplacementButAllowsPhoneticWholeWordFix() {
        // Placeholder appearing after user deletes pasted text MUST be rejected
        #expect(PostPasteEditDiff.extractReplacement(
            original: "Thank you",
            edited: "有问题尽管问，@ 或 /"
        ) == nil)
        // Unrelated full replacement on short text MUST be rejected
        #expect(PostPasteEditDiff.extractReplacement(
            original: "Thank you",
            edited: "你好世界"
        ) == nil)
        // Genuine whole-word phonetic/brand fix still works
        let brandFix = PostPasteEditDiff.extractReplacement(original: "Antigua", edited: "Antigravity")
        #expect(brandFix?.source == "Antigua")
        #expect(brandFix?.target == "Antigravity")

        let homophoneFix = PostPasteEditDiff.extractReplacement(original: "清亮", edited: "轻量")
        #expect(homophoneFix?.source == "清亮")
        #expect(homophoneFix?.target == "轻量")
    }

    @Test func llmSanitizeContextLeakBlocksCopiedPlaceholderAndPreservesValidCorrections() {
        let ctx = ActiveInputContext(appName: "Orca", beforeCursor: "有问题尽管问，@ 或 /", afterCursor: "")
        // Leaked placeholder copied when raw ASR was filler "嗯。" -> blocked
        #expect(LLMCorrector.sanitizeContextLeak(output: "有问题尽管问", rawText: "嗯。", context: ctx) == "嗯。")
        #expect(LLMCorrector.sanitizeContextLeak(output: "有问题尽管问，@ 或 /", rawText: "啊。", context: ctx) == "啊。")
        // Leaked beforeCursor prepended to valid output -> stripped cleanly
        #expect(LLMCorrector.sanitizeContextLeak(output: "有问题尽管问，@ 或 / 测试一下", rawText: "测试一下。", context: ctx) == "测试一下")
        // Normal correction not leaked from context -> preserved
        #expect(LLMCorrector.sanitizeContextLeak(output: "识别率下降了", rawText: "识别人就下降了。", context: ctx) == "识别率下降了")
    }

    @Test func llmSanitizeOverDeletionBlocksSwallowedClausesAndAllowsConservativeProofreading() {
        // Real swallowed-tail incidents MUST fall back to raw ASR text
        let raw1 = "我是不是本地还有一次修改没有同步到云端，只读告诉我。"
        #expect(LLMCorrector.sanitizeOverDeletion(output: "我是不是本地还有一次修改没有同步到云端？", rawText: raw1) == raw1)

        let raw2 = "我是不是本地还有一次修改没有同步到云端制度，告诉我。"
        #expect(LLMCorrector.sanitizeOverDeletion(output: "我是不是本地还有一次修改没有同步到云端？", rawText: raw2) == raw2)

        // Swallowed tail combined with an adjacent typo fix MUST still be caught
        let raw3 = "我是不是本地还有一次修改没有同步到云段，只读告诉我。"
        #expect(LLMCorrector.sanitizeOverDeletion(output: "我是不是本地还有一次修改没有同步到云端？", rawText: raw3) == raw3)

        let raw4 = "行吧，我知道了，我现在。和你的。"
        #expect(LLMCorrector.sanitizeOverDeletion(output: "行吧，我知道了。", rawText: raw4) == raw4)

        // Mixed CJK + English trailing instruction swallowed
        let raw5 = "把 main 合并一下，不要 push"
        #expect(LLMCorrector.sanitizeOverDeletion(output: "把 main 合并一下", rawText: raw5) == raw5)

        // Leading or middle clause swallowed
        let raw6 = "只读模式检查一下，我是不是有未同步的修改"
        #expect(LLMCorrector.sanitizeOverDeletion(output: "我是不是有未同步的修改", rawText: raw6) == raw6)

        let raw7 = "你帮我查一下日志，只读不要改文件，然后告诉我结果"
        #expect(LLMCorrector.sanitizeOverDeletion(output: "你帮我查一下日志，然后告诉我结果", rawText: raw7) == raw7)

        // Wiping substantive speech down to filler
        let raw8 = "帮我查一下"
        #expect(LLMCorrector.sanitizeOverDeletion(output: "嗯。", rawText: raw8) == raw8)

        // Valid conservative proofreading: pure interjections & punctuation cleanup MUST be preserved
        #expect(LLMCorrector.sanitizeOverDeletion(output: "帮我查一下日志", rawText: "嗯，呃，帮我查一下日志。") == "帮我查一下日志")
        #expect(LLMCorrector.sanitizeOverDeletion(output: "没事了", rawText: "没事了啊。") == "没事了")
        #expect(LLMCorrector.sanitizeOverDeletion(output: "就取关掉了，想不到", rawText: "就取关掉了，哎，想不到。") == "就取关掉了，想不到")
        #expect(LLMCorrector.sanitizeOverDeletion(output: "Please open Cursor", rawText: "Um, uh, please open Cursor.") == "Please open Cursor")

        // Valid homophone & CJK<->English tech-term fixes MUST be preserved
        #expect(LLMCorrector.sanitizeOverDeletion(output: "选带核显的处理器", rawText: "选带和弦的处理器") == "选带核显的处理器")
        #expect(LLMCorrector.sanitizeOverDeletion(output: "帮我打开Antigravity", rawText: "帮我打开安提格拉维提") == "帮我打开Antigravity")
        #expect(LLMCorrector.sanitizeOverDeletion(output: "调用API接口", rawText: "调用艾皮艾接口") == "调用API接口")
        #expect(LLMCorrector.sanitizeOverDeletion(
            output: "包括这段话，你看也有 Orca 的对话框文字",
            rawText: "包括这段话，你看也有 Oracle 的对话框文字。"
        ) == "包括这段话，你看也有 Orca 的对话框文字")
        #expect(LLMCorrector.sanitizeOverDeletion(
            output: "然后我的 README 里面要写上优势",
            rawText: "然后我的 reading read me 里面要写上优势。"
        ) == "然后我的 README 里面要写上优势")

        // Valid numeral normalization & exact stutter deduplication MUST be preserved
        #expect(LLMCorrector.sanitizeOverDeletion(output: "一共25%", rawText: "一共百分之二十五。") == "一共25%")
        #expect(LLMCorrector.sanitizeOverDeletion(output: "2026年12月21号", rawText: "二零二六年十二月二十一号") == "2026年12月21号")
        #expect(LLMCorrector.sanitizeOverDeletion(output: "我想去北京", rawText: "我我我想去北京。") == "我想去北京")
        #expect(LLMCorrector.sanitizeOverDeletion(output: "这个文件帮我打开", rawText: "这个这个文件帮我打开。") == "这个文件帮我打开")
    }
}
