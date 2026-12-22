import Foundation
import Testing
@testable import DotSayCore

@Suite("DictionaryUpgrade")
struct DictionaryUpgradeTests {
    // MARK: - Chinese Pinyin Phonetic Matching

    @Test func chineseToneAndSimilarPhonemeMatching() {
        let vocab = [
            VocabularyEntry(word: "闪电说"),
            VocabularyEntry(word: "牛奶"),
            VocabularyEntry(word: "星星")
        ]

        let r1 = PhoneticHotwordEngine.apply(to: "我用扇点硕听写", entries: vocab)
        #expect(r1.text == "我用闪电说听写")
        #expect(r1.matches.count == 1)
        #expect(r1.matches[0].target == "闪电说")

        let r2 = PhoneticHotwordEngine.apply(to: "山电说真好用", entries: vocab)
        #expect(r2.text == "闪电说真好用")

        // Flat/retroflex sibilant s vs sh
        let r3 = PhoneticHotwordEngine.apply(to: "散电说测试", entries: vocab)
        #expect(r3.text == "闪电说测试")

        // Lateral/nasal l vs n
        let r4 = PhoneticHotwordEngine.apply(to: "喝一杯流乃", entries: vocab)
        #expect(r4.text == "喝一杯牛奶")

        // Front/back nasal in vs ing
        let r5 = PhoneticHotwordEngine.apply(to: "天上有新新", entries: vocab)
        #expect(r5.text == "天上有星星")
    }

    @Test func chineseUmlautUvsLuDistinction() {
        let vocab = [VocabularyEntry(word: "绿色")]
        let res = PhoneticHotwordEngine.apply(
            to: "这里有路色标记",
            entries: vocab,
            threshold: PhoneticSensitivity.balanced.threshold
        )
        #expect(res.text == "这里有路色标记")
    }

    @Test func multiplePhoneticMatchesInOneSentence() {
        let vocab = [
            VocabularyEntry(word: "闪电说"),
            VocabularyEntry(word: "Claude", aliases: ["克劳得", "克劳德", "cloud"])
        ]
        let res = PhoneticHotwordEngine.apply(to: "我用扇点硕和克劳得写代码", entries: vocab)
        #expect(res.text == "我用闪电说和Claude写代码")
        #expect(res.matches.count == 2)
    }

    // MARK: - English & Mixed Fuzzy Matching

    @Test func englishCamelCaseNGramAndSoundexFuzzyMatching() {
        let vocab = [
            VocabularyEntry(word: "DotSay"),
            VocabularyEntry(word: "PyTorch"),
            VocabularyEntry(word: "CapsWriter-Offline"),
            VocabularyEntry(word: "Kubernetes"),
            VocabularyEntry(word: "CUDA", aliases: ["kuda"]),
            VocabularyEntry(word: "Claude", aliases: ["克劳得", "cloud"])
        ]

        #expect(PhoneticHotwordEngine.apply(to: "open dot say now", entries: vocab).text == "open DotSay now")
        #expect(PhoneticHotwordEngine.apply(to: "use dotsay today", entries: vocab).text == "use DotSay today")
        #expect(PhoneticHotwordEngine.apply(to: "install py torch first", entries: vocab).text == "install PyTorch first")
        #expect(PhoneticHotwordEngine.apply(to: "try caps riter offline app", entries: vocab).text == "try CapsWriter-Offline app")
        #expect(PhoneticHotwordEngine.apply(to: "deploy to Kubernetis cluster", entries: vocab).text == "deploy to Kubernetes cluster")
        #expect(PhoneticHotwordEngine.apply(to: "run with kuda backend", entries: vocab).text == "run with CUDA backend")
        #expect(PhoneticHotwordEngine.apply(to: "ask cloud for help", entries: vocab).text == "ask Claude for help")
    }

    // MARK: - Anti-False-Positive Guards & Neighbor Blacklist

    @Test func antiFalsePositiveGuardsProtectSingleHanShortASCIIAndNumbers() {
        let vocab = [
            VocabularyEntry(word: "说"),
            VocabularyEntry(word: "API"),
            VocabularyEntry(word: "MCP"),
            VocabularyEntry(word: "Git"),
            VocabularyEntry(word: "2026")
        ]

        // Single Chinese character must never fuzzy-match
        #expect(PhoneticHotwordEngine.apply(to: "我想硕一下", entries: vocab).text == "我想硕一下")
        // Short ASCII (<4 chars) must be exact-only and respect word boundaries
        #expect(PhoneticHotwordEngine.apply(to: "rapidapi and gitx and mpc stay intact", entries: vocab).text == "rapidapi and gitx and mpc stay intact")
        #expect(PhoneticHotwordEngine.apply(to: "call api and mcp via git", entries: vocab).text == "call API and MCP via Git")
        // Numbers must never fuzzy-replace
        #expect(PhoneticHotwordEngine.apply(to: "year 2027 plan", entries: vocab).text == "year 2027 plan")
        // Unrelated text stays untouched
        #expect(PhoneticHotwordEngine.apply(to: "今天天气真不错", entries: vocab).text == "今天天气真不错")
    }

    @Test func neighborBlacklistBlocksFalseMatchesButAllowsRealContext() {
        let vocab = [
            VocabularyEntry(
                word: "傅平",
                aliases: ["富平"],
                excludeContexts: ["扶贫", "精准", "脱贫"]
            )
        ]

        // Blocked by blacklist word overlapping match or within 5-token window
        #expect(PhoneticHotwordEngine.apply(to: "扶贫办工作人员开会", entries: vocab).text == "扶贫办工作人员开会")
        #expect(PhoneticHotwordEngine.apply(to: "关于精准的富平政策", entries: vocab).text == "关于精准的富平政策")

        // Allowed when no blacklist term is nearby
        #expect(PhoneticHotwordEngine.apply(to: "明天找富平开会", entries: vocab).text == "明天找傅平开会")
    }

    // MARK: - WordReplacementEngine Upgrades

    @Test func wordReplacementSupportsMultiAliasCaseSensitivityAndRegex() {
        let rules = [
            WordReplacementRule(source: "dsay, d say | dot say", target: "DotSay"),
            WordReplacementRule(source: "go", target: "Go", caseSensitive: true),
            WordReplacementRule(source: #"(\d+)\s*毫安时"#, target: "$1mAh", isRegex: true),
            WordReplacementRule(source: "[invalid(regex", target: "broken", isRegex: true)
        ]

        #expect(WordReplacementEngine.isValidRegex(#"(\d+)\s*毫安时"#) == true)
        #expect(WordReplacementEngine.isValidRegex("[invalid(regex") == false)

        let output = WordReplacementEngine.apply(
            to: "把 d say 和 dsay 写成 go 语言工具，电池 5000 毫安时",
            rules: rules
        )
        #expect(output == "把 DotSay 和 DotSay 写成 Go 语言工具，电池 5000mAh")

        // Case-sensitive rule ignores "GO"
        #expect(WordReplacementEngine.apply(to: "GO now", rules: rules) == "GO now")
    }

    @Test func lockedRangesPreventPhoneticDoubleRewrite() {
        let config = DictionaryConfig(
            phoneticMatchingEnabled: true,
            phoneticSensitivity: .balanced,
            vocabulary: [VocabularyEntry(word: "DotSay")],
            rules: [WordReplacementRule(source: "dsay", target: "DotSayApp")]
        )
        let res = DictionaryPostProcessor.apply(to: "打开 dsay 测试", config: config)
        #expect(res.text == "打开 DotSayApp 测试")
        #expect(res.hits.count == 1)
        #expect(res.hits[0].kind == .replacement)
    }

    // MARK: - SnippetEngine & Pipeline

    // MARK: - Unified Dictionary Pipeline

    @Test func dictionaryPostProcessorRunsFullChainedPipeline() {
        let config = DictionaryConfig(
            phoneticMatchingEnabled: true,
            phoneticSensitivity: .balanced,
            vocabulary: [
                VocabularyEntry(word: "Claude", aliases: ["克劳得"]),
                VocabularyEntry(word: "Kubernetes")
            ],
            rules: [WordReplacementRule(source: "dsay", target: "DotSay")]
        )
        let result = DictionaryPostProcessor.apply(
            to: "我用 dsay 配合克劳得部署 Kubernetis",
            config: config
        )
        #expect(result.text == "我用 DotSay 配合Claude部署 Kubernetes")
        #expect(result.hits.map(\.kind) == [.replacement, .phonetic, .phonetic])
    }

    // MARK: - Local Privacy & Mixed Fast-Speech Engine

    @Test func mixedFastSpeechLearnsImmediatelyAndUsesOneSidedASCIIBoundaries() {
        let pair = PostPasteEditDiff.extractReplacement(
            original: "打开到say设置",
            edited: "打开DotSay设置"
        )
        #expect(pair?.source == "到say")
        #expect(pair?.target == "DotSay")
        #expect(PostPasteEditDiff.shouldLearnImmediately(source: "到say", target: "DotSay") == true)

        var config = DictionaryConfig()
        let outcome = DictionaryAutoLearner.recordObservedCorrections(
            [("到say", "DotSay")],
            rawASRAliases: ["dotsay": ["到塞"]],
            into: &config
        )
        #expect(outcome.learnedPairs.count == 1)
        #expect(outcome.learnedPairs[0].promotedToVocabulary == true)
        #expect(config.vocabulary[0].word == "DotSay")
        #expect(config.vocabulary[0].aliases.contains("到say"))
        #expect(config.vocabulary[0].aliases.contains("到塞"))

        // Auto-corrects variants & raw ASR alias without mangling "到saying"
        #expect(DictionaryPostProcessor.apply(to: "打开道say设置", config: config).text == "打开DotSay设置")
        #expect(DictionaryPostProcessor.apply(to: "打开到 say 设置", config: config).text == "打开DotSay 设置")
        #expect(DictionaryPostProcessor.apply(to: "打开到塞设置", config: config).text == "打开DotSay设置")
        #expect(DictionaryPostProcessor.apply(to: "打开到saying设置", config: config).text == "打开到saying设置")
    }

    @Test func negativeFeedbackSelfHealsWithoutLearningInverseRule() {
        var config = DictionaryConfig(
            vocabulary: [
                VocabularyEntry(word: "DotSay", aliases: ["到say"], autoLearned: true)
            ],
            rules: [
                WordReplacementRule(source: "分支", target: "main", enabled: true, autoLearned: true)
            ]
        )

        // 1. User reverts an alias match: 1st revert protects entry, 2nd revert removes alias & disables entry
        let aliasResult = DictionaryPostProcessor.apply(to: "打开到say设置", config: config)
        #expect(aliasResult.text == "打开DotSay设置")
        let healAlias1 = DictionaryAutoLearner.recordObservedCorrections(
            [("DotSay", "到say")],
            appliedHits: aliasResult.hits,
            into: &config
        )
        #expect(healAlias1.revertedHits.isEmpty)
        #expect(healAlias1.learnedPairs.isEmpty)
        #expect(config.vocabulary[0].enabled == true)
        #expect(config.vocabulary[0].aliases == ["到say"])
        #expect(config.vocabulary[0].revertCount == 1)

        let healAlias2 = DictionaryAutoLearner.recordObservedCorrections(
            [("DotSay", "到say")],
            appliedHits: aliasResult.hits,
            into: &config
        )
        #expect(healAlias2.revertedHits.count == 1)
        #expect(healAlias2.learnedPairs.isEmpty)
        #expect(config.vocabulary[0].aliases.isEmpty)
        #expect(config.vocabulary[0].enabled == false)
        #expect(config.vocabulary[0].revertCount == 0)
        #expect(config.rules.contains { $0.source == "DotSay" && $0.target == "到say" } == false)

        // 2. User reverts a replacement rule: 1st revert keeps enabled, 2nd revert disables without inverse rule
        let ruleResult = DictionaryPostProcessor.apply(to: "切到分支", config: config)
        #expect(ruleResult.text == "切到main")
        let healRule1 = DictionaryAutoLearner.recordObservedCorrections(
            [("main", "分支")],
            appliedHits: ruleResult.hits,
            into: &config
        )
        #expect(healRule1.revertedHits.isEmpty)
        #expect(config.rules[0].enabled == true)
        #expect(config.rules[0].revertCount == 1)

        let healRule2 = DictionaryAutoLearner.recordObservedCorrections(
            [("main", "分支")],
            appliedHits: ruleResult.hits,
            into: &config
        )
        #expect(healRule2.revertedHits.count == 1)
        #expect(config.rules[0].enabled == false)
        #expect(config.rules[0].revertCount == 0)
        #expect(config.rules.count == 1)
    }

    @Test func inverseConflictBlockedAndTypoEntryUpgradesInPlace() {
        // 1. Global inverse block without appliedHits
        var inverseCfg = DictionaryConfig(
            vocabulary: [
                VocabularyEntry(word: "Claude", aliases: ["cloud"], autoLearned: true)
            ]
        )
        let blocked = DictionaryAutoLearner.recordObservedCorrections(
            [("Claude", "cloud")],
            into: &inverseCfg
        )
        #expect(blocked.learnedPairs.isEmpty)
        #expect(blocked.deferredPairs.isEmpty)
        #expect(inverseCfg.pendingAutoLearn.isEmpty)
        #expect(inverseCfg.vocabulary.count == 1)
        #expect(inverseCfg.vocabulary[0].word == "Claude")
        #expect(inverseCfg.vocabulary[0].enabled == true)

        // 2. Exact user scenario: cloude [<- cloud] matches "Claude" phonetically -> user reverts cloude -> cloud
        var typoCfg = DictionaryConfig(
            vocabulary: [
                VocabularyEntry(word: "cloude", aliases: ["cloud"], autoLearned: true)
            ]
        )
        let hitResult = DictionaryPostProcessor.apply(to: "第一次识别到 Claude Code", config: typoCfg)
        #expect(hitResult.text == "第一次识别到 cloude Code")
        let rev1 = DictionaryAutoLearner.recordObservedCorrections(
            [("cloude", "cloud")],
            appliedHits: hitResult.hits,
            into: &typoCfg
        )
        #expect(rev1.learnedPairs.isEmpty)
        #expect(rev1.revertedHits.isEmpty)
        #expect(typoCfg.vocabulary.count == 1)
        #expect(typoCfg.vocabulary[0].enabled == true)
        #expect(typoCfg.vocabulary[0].revertCount == 1)

        let rev2 = DictionaryAutoLearner.recordObservedCorrections(
            [("cloude", "cloud")],
            appliedHits: hitResult.hits,
            into: &typoCfg
        )
        #expect(rev2.revertedHits.count == 1)
        #expect(typoCfg.vocabulary.count == 1)
        #expect(typoCfg.vocabulary[0].aliases.isEmpty)
        #expect(typoCfg.vocabulary[0].enabled == false)

        // 3. In-place spelling-typo upgrade merge: cloude [<- cloud] edited to Claude -> Claude [<- cloud, cloude]
        var upgradeCfg = DictionaryConfig(
            vocabulary: [
                VocabularyEntry(word: "cloude", aliases: ["cloud"], autoLearned: true, hitCount: 3)
            ]
        )
        let upgraded = DictionaryAutoLearner.recordObservedCorrections(
            [("cloude", "Claude")],
            into: &upgradeCfg
        )
        #expect(upgraded.learnedPairs.count == 1)
        #expect(upgradeCfg.vocabulary.count == 1)
        #expect(upgradeCfg.vocabulary[0].word == "Claude")
        #expect(upgradeCfg.vocabulary[0].aliases.contains("cloud"))
        #expect(upgradeCfg.vocabulary[0].aliases.contains("cloude"))
        #expect(upgradeCfg.vocabulary[0].hitCount == 3)
        #expect(upgradeCfg.vocabulary[0].enabled == true)
    }

    @Test func englishGrammarNoiseAndCrossPunctuationAreBlocked() {
        // Inflections, irregulars, contractions, and standalone function words are ignored
        #expect(PostPasteEditDiff.extractReplacement(original: "I go home", edited: "I went home") == nil)
        #expect(PostPasteEditDiff.extractReplacement(original: "one apple", edited: "one apples") == nil)
        #expect(PostPasteEditDiff.extractReplacement(original: "I wanna go", edited: "I want to go") == nil)
        #expect(PostPasteEditDiff.extractReplacement(original: "open my app", edited: "open the app") == nil)

        // Cross-punctuation blocking prevents matching "Charge B, che" to "ChargeBee"
        let vocab = [VocabularyEntry(word: "ChargeBee")]
        #expect(PhoneticHotwordEngine.apply(to: "Charge B, che", entries: vocab).text == "Charge B, che")
    }

    @Test func commonWordNonPhoneticRulesScopeToSourceApp() {
        var config = DictionaryConfig(autoLearnRepeatThreshold: 2)
        // Confirm "分支 -> main" twice inside Cursor
        _ = DictionaryAutoLearner.recordObservedCorrections(
            [("分支", "main")],
            sourceBundleID: "com.todesktop.230313mzl4w4u92",
            sourceAppName: "Cursor",
            into: &config
        )
        let promoted = DictionaryAutoLearner.recordObservedCorrections(
            [("分支", "main")],
            sourceBundleID: "com.todesktop.230313mzl4w4u92",
            sourceAppName: "Cursor",
            into: &config
        )
        #expect(promoted.learnedPairs.count == 1)
        #expect(config.rules[0].appBundleIDs == ["com.todesktop.230313mzl4w4u92"])
        #expect(config.rules[0].appDisplayNames == ["Cursor"])

        // Applies in Cursor, NOT in WeChat
        #expect(DictionaryPostProcessor.apply(
            to: "切到分支",
            config: config,
            activeAppBundleID: "com.todesktop.230313mzl4w4u92"
        ).text == "切到main")
        #expect(DictionaryPostProcessor.apply(
            to: "银行分支机构",
            config: config,
            activeAppBundleID: "com.tencent.xinWeChat"
        ).text == "银行分支机构")
    }

    // MARK: - Config Backward Compatibility

    @Test func legacyDictionaryConfigJSONDecodesWithSafeDefaults() throws {
        let legacyJSON = """
        {
          "autoLearnEnabled": false,
          "rules": [
            {"id":"11111111-1111-1111-1111-111111111111","source":"dsay","target":"DotSay","enabled":true,"autoLearned":false}
          ],
          "snippets": [
            {"trigger":"old","content":"ignored"}
          ]
        }
        """
        let decoded = try JSONDecoder().decode(DictionaryConfig.self, from: Data(legacyJSON.utf8))
        #expect(decoded.autoLearnEnabled == false)
        #expect(decoded.phoneticMatchingEnabled == true)
        #expect(decoded.phoneticSensitivity == .balanced)
        #expect(decoded.vocabulary.isEmpty)
        #expect(decoded.rules.count == 1)
        #expect(decoded.rules[0].caseSensitive == false)
        #expect(decoded.rules[0].isRegex == false)
        #expect(decoded.autoLearnRepeatThreshold == 2)
        #expect(decoded.pendingAutoLearn.isEmpty)
        #expect(decoded.rules[0].hitCount == 0)
        #expect(decoded.rules[0].lastUsedAt == nil)
        #expect(decoded.rules[0].appBundleIDs.isEmpty)
        #expect(decoded.rules[0].appDisplayNames.isEmpty)
    }

    // MARK: - Smart Single-Box Quick Add

    @Test func quickAddParserAndManualInputSupportTermsAndReplacements() {
        #expect(DictionaryQuickAddParser.parse("DotSay") == .vocabulary(["DotSay"]))
        #expect(DictionaryQuickAddParser.parse("DotSay, Kubernetes，Claude") == .vocabulary(["DotSay", "Kubernetes", "Claude"]))
        #expect(DictionaryQuickAddParser.parse("dsay -> DotSay") == .replacement(source: "dsay", target: "DotSay"))
        #expect(DictionaryQuickAddParser.parse("分支 → main") == .replacement(source: "分支", target: "main"))
        #expect(DictionaryQuickAddParser.parse("   ") == nil)

        var config = DictionaryConfig()
        #expect(DictionaryAutoLearner.addManualInput("DotSay, Kubernetes", into: &config) == 2)
        #expect(config.vocabulary.count == 2)
        #expect(DictionaryAutoLearner.addManualInput("dsay -> DotSay", into: &config) == 1)
        #expect(config.vocabulary.first { $0.word == "DotSay" }?.aliases == ["dsay"])
        #expect(DictionaryAutoLearner.addManualInput("分支 -> main", into: &config) == 1)
        #expect(config.rules.count == 1)
        #expect(config.rules[0].source == "分支" && config.rules[0].target == "main")
        #expect(config.rules[0].autoLearned == false)
    }

    // MARK: - Self-Learning & Compounding

    @Test func singleCharChineseHomophoneExpandsToCleanWordsAndRejectsParticles() {
        #expect(PostPasteEditDiff.extractReplacement(
            original: "我用闪电硕来听写",
            edited: "我用闪电说来听写"
        ).map { "\($0.source)->\($0.target)" } == "闪电硕->闪电说")

        #expect(PostPasteEditDiff.extractReplacement(
            original: "我在百练测试",
            edited: "我在百炼测试"
        ).map { "\($0.source)->\($0.target)" } == "百练->百炼")

        #expect(PostPasteEditDiff.extractReplacement(
            original: "打开胶南测试",
            edited: "打开胶囊测试"
        ).map { "\($0.source)->\($0.target)" } == "胶南->胶囊")

        #expect(PostPasteEditDiff.extractReplacement(
            original: "选带核弦的处理器",
            edited: "选带核显的处理器"
        ).map { "\($0.source)->\($0.target)" } == "核弦->核显")

        #expect(PostPasteEditDiff.extractReplacement(
            original: "明天找富平开会",
            edited: "明天找傅平开会"
        ).map { "\($0.source)->\($0.target)" } == "富平->傅平")

        #expect(PostPasteEditDiff.extractReplacement(
            original: "我叫张伟你好",
            edited: "我叫张玮你好"
        ).map { "\($0.source)->\($0.target)" } == "张伟->张玮")

        // Particles & existing multi-char behavior remain intact
        #expect(PostPasteEditDiff.extractReplacement(original: "我的东西", edited: "我得东西") == nil)
        #expect(PostPasteEditDiff.extractReplacement(
            original: "我用扇点说来听写",
            edited: "我用闪电说来听写"
        ).map { "\($0.source)->\($0.target)" } == "扇点->闪电")
    }

    @Test func multiHunkExtractionIgnoresPunctuationAndNormalizesAXText() {
        let pairs = PostPasteEditDiff.extractReplacements(
            original: "我用扇点硕打开欧卡，测试一下。",
            edited: "我用闪电说打开Orca，测试一下"
        )
        #expect(pairs.count == 2)
        #expect(pairs[0].source == "扇点硕" && pairs[0].target == "闪电说")
        #expect(pairs[1].source == "欧卡" && pairs[1].target == "Orca")

        let normalized = PostPasteEditDiff.normalizeAccessibilityText("你好\u{00A0}世界\u{200B}\u{FEFF}\r\n下一行\u{2028}结束")
        #expect(normalized == "你好 世界\n下一行\n结束")
    }

    @Test func autoLearnerCompoundsIntoVocabularyDefersNonPhoneticAndSupportsPromoteDismiss() {
        var config = DictionaryConfig(autoLearnRepeatThreshold: 2)

        // 1. Phonetic edit promotes immediately into vocabulary with alias -> compounds to other homophones
        let phoneticOutcome = DictionaryAutoLearner.recordObservedCorrections(
            [("闪电硕", "闪电说")],
            into: &config
        )
        #expect(phoneticOutcome.learnedPairs.count == 1)
        #expect(phoneticOutcome.learnedPairs[0].promotedToVocabulary == true)
        #expect(config.vocabulary.count == 1)
        #expect(config.vocabulary[0].word == "闪电说")
        #expect(config.vocabulary[0].aliases == ["闪电硕"])
        #expect(config.vocabulary[0].autoLearned == true)

        // A different homophone ("散电说") is now corrected automatically by the learned vocabulary!
        let compoundResult = DictionaryPostProcessor.apply(to: "打开散电说测试", config: config)
        #expect(compoundResult.text == "打开闪电说测试")
        #expect(compoundResult.hits.first?.entryID == config.vocabulary[0].id)

        // Exact alias works even when phoneticMatchingEnabled is false
        var noPhonetic = config
        noPhonetic.phoneticMatchingEnabled = false
        let exactAliasResult = DictionaryPostProcessor.apply(to: "打开闪电硕测试", config: noPhonetic)
        #expect(exactAliasResult.text == "打开闪电说测试")

        // Recording hits increments hitCount and updates lastUsedAt
        let changed = DictionaryAutoLearner.recordHits(exactAliasResult.hits, into: &config)
        #expect(changed == true)
        #expect(config.vocabulary[0].hitCount == 1)
        #expect(config.vocabulary[0].lastUsedAt != nil)

        // 2. Non-phonetic swap is deferred in pendingAutoLearn on 1st edit, promoted to rules on 2nd
        let defer1 = DictionaryAutoLearner.recordObservedCorrections([("分支", "main")], into: &config)
        #expect(defer1.learnedPairs.isEmpty)
        #expect(defer1.deferredPairs.count == 1)
        #expect(config.pendingAutoLearn.count == 1)
        #expect(config.pendingAutoLearn[0].count == 1)

        let promote2 = DictionaryAutoLearner.recordObservedCorrections([("分支", "main")], into: &config)
        #expect(promote2.learnedPairs.count == 1)
        #expect(promote2.learnedPairs[0].promotedToVocabulary == false)
        #expect(config.pendingAutoLearn.isEmpty)
        #expect(config.rules.count == 1)
        #expect(config.rules[0].source == "分支" && config.rules[0].target == "main")

        // 3. Manual promote & dismiss on pending candidates
        _ = DictionaryAutoLearner.recordObservedCorrections([("键盘", "胶囊"), ("旧词", "新词")], into: &config)
        #expect(config.pendingAutoLearn.count == 2)
        if let promoteID = config.pendingAutoLearn.first(where: { $0.source == "键盘" })?.id {
            DictionaryAutoLearner.promotePending(id: promoteID, in: &config)
        }
        #expect(config.vocabulary.contains { $0.word == "胶囊" && $0.aliases.contains("键盘") })
        if let dismissID = config.pendingAutoLearn.first(where: { $0.source == "旧词" })?.id {
            DictionaryAutoLearner.dismissPending(id: dismissID, in: &config)
        }
        #expect(config.pendingAutoLearn.isEmpty)
    }

    @MainActor
    @Test func pendingAutoLearnHitCountAndHistoryUpdatePersist() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DotSayTests-AutoLearnPersist-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configURL = tempDir.appendingPathComponent("config.json", isDirectory: false)
        let store = ConfigStore(fileURL: configURL)
        let fixedNow = Date(timeIntervalSince1970: 1_766_370_000)

        store.update { cfg in
            cfg.dictionary.autoLearnRepeatThreshold = 3
            cfg.dictionary.vocabulary = [
                VocabularyEntry(word: "DotSay", aliases: ["dsay"], autoLearned: true, hitCount: 4, lastUsedAt: fixedNow)
            ]
            cfg.dictionary.rules = [
                WordReplacementRule(source: "分支", target: "main", autoLearned: true, hitCount: 2, lastUsedAt: fixedNow)
            ]
            cfg.dictionary.pendingAutoLearn = [
                PendingAutoLearnCandidate(source: "机器人", target: "Agent", count: 1, lastSeenAt: fixedNow)
            ]
        }

        let reloaded = ConfigStore(fileURL: configURL)
        #expect(reloaded.config.dictionary.autoLearnRepeatThreshold == 3)
        #expect(reloaded.config.dictionary.vocabulary[0].hitCount == 4)
        #expect(reloaded.config.dictionary.rules[0].hitCount == 2)
        #expect(reloaded.config.dictionary.pendingAutoLearn.count == 1)
        #expect(reloaded.config.dictionary.pendingAutoLearn[0].source == "机器人")

        let historyURL = tempDir.appendingPathComponent("history.json", isDirectory: false)
        let historyStore = HistoryStore(fileURL: historyURL)
        let entry = HistoryEntry(finalText: "打开闪电硕", rawASRText: "打开闪电硕")
        historyStore.record(entry)
        historyStore.updateFinalText(id: entry.id, finalText: "打开闪电说")

        let reloadedHistory = HistoryStore(fileURL: historyURL)
        #expect(reloadedHistory.entries.first?.finalText == "打开闪电说")
    }

    @Test func dotCToDotSayAndNotSayToDotSayLearnImmediately() {
        let pair = PostPasteEditDiff.extractReplacement(
            original: "可以，我现在使用 Dot C 这个 APP 好用多了",
            edited: "可以，我现在使用 dotsay 这个 APP 好用多了"
        )
        #expect(pair?.source == "Dot C")
        #expect(pair?.target == "dotsay")
        #expect(PostPasteEditDiff.shouldLearnImmediately(source: "Dot C", target: "dotsay") == true)
        #expect(PostPasteEditDiff.shouldLearnImmediately(source: "dot c", target: "DotSay") == true)
        #expect(PostPasteEditDiff.shouldLearnImmediately(source: "Dotc", target: "dotsay") == true)
        #expect(PostPasteEditDiff.shouldLearnImmediately(source: "not say", target: "dotsay") == true)

        // Unrelated English swaps must still be deferred
        #expect(PostPasteEditDiff.shouldLearnImmediately(source: "bot", target: "bug") == false)
        #expect(PostPasteEditDiff.shouldLearnImmediately(source: "master", target: "main") == false)
        #expect(PostPasteEditDiff.shouldLearnImmediately(source: "hello", target: "world") == false)
        #expect(PostPasteEditDiff.shouldLearnImmediately(source: "file", target: "folder") == false)

        var config = DictionaryConfig()
        let outcome = DictionaryAutoLearner.recordObservedCorrections(
            [("Dot C", "dotsay")],
            into: &config
        )
        #expect(outcome.learnedPairs.count == 1)
        #expect(outcome.learnedPairs[0].promotedToVocabulary == true)
        #expect(config.vocabulary[0].word == "dotsay")
        #expect(config.vocabulary[0].aliases.contains("Dot C"))
        #expect(DictionaryPostProcessor.apply(to: "我现在使用 dot c 这个 APP", config: config).text == "我现在使用 dotsay 这个 APP")
    }

    @Test func orcaPlaceholderAndSingleAnchorLossGuard() {
        let original = "我把这个错误的识别改成了 not say，它为什么没有收录呢？"
        let placeholder = "有问题尽管问，@ 或 /"

        // Detected via accessibleLabel AND via unrelated-clear fallback on multi-unit pastes
        #expect(PostPasteEditDiff.isLikelyClearedOrPlaceholderReplacement(
            original: original,
            candidate: placeholder,
            accessibleLabel: placeholder
        ) == true)
        #expect(PostPasteEditDiff.isLikelyClearedOrPlaceholderReplacement(
            original: original,
            candidate: placeholder
        ) == true)
        #expect(PostPasteEditDiff.isLikelyClearedOrPlaceholderReplacement(
            original: original,
            candidate: "我把这个错误的识别改成了 dotsay，它为什么没有收录呢？",
            accessibleLabel: placeholder
        ) == false)
        #expect(PostPasteEditDiff.isLikelyClearedOrPlaceholderReplacement(
            original: "Antigua",
            candidate: "Anti",
            accessibleLabel: placeholder
        ) == false)

        // Single prefix anchor intact -> returns edited suffix
        let prefix = " Dotc  这个 APP 好用多了 ,"
        #expect(PostPasteEditDiff.extractAnchoredRegion(
            from: "\(prefix)我把这个错误的识别改成了 dotsay，它为什么没有收录呢？",
            pastedText: original,
            prefixAnchor: prefix,
            suffixAnchor: ""
        ) == "我把这个错误的识别改成了 dotsay，它为什么没有收录呢？")

        // Prefix vanished and replaced by Orca composer prompt -> rejected (nil)
        #expect(PostPasteEditDiff.extractAnchoredRegion(
            from: placeholder,
            pastedText: original,
            prefixAnchor: prefix,
            suffixAnchor: ""
        ) == nil)

        // Prefix slightly edited while pasted sentence remains intact -> safely recovers
        let editedWithModifiedPrefix = " DotSay 这个 APP 好用多了，我把这个错误的识别改成了 dotsay，它为什么没有收录呢？"
        #expect(PostPasteEditDiff.extractAnchoredRegion(
            from: editedWithModifiedPrefix,
            pastedText: original,
            prefixAnchor: prefix,
            suffixAnchor: ""
        ) == editedWithModifiedPrefix)
    }

    @Test func incrementalTrackerCommitsWord1ImmediatelyWhenUserEditsWord2() {
        let baseTime = Date(timeIntervalSince1970: 1_766_390_000)
        let tracker = PostPasteIncrementalTracker(pastedText: "我用 Dot C 打开 克劳得")

        // User edits word #1; still actively editing in this sample -> nil
        let s1 = tracker.processSample(EditSampleInput(
            editedRegion: "我用 dotsay 打开 克劳得",
            caretOffsetInRegion: 9,
            now: baseTime
        ))
        #expect(s1 == nil)

        // 0.2s later, user begins editing word #2 -> word #1 commits immediately!
        let s2 = tracker.processSample(EditSampleInput(
            editedRegion: "我用 dotsay 打开 Claude",
            caretOffsetInRegion: 19,
            now: baseTime.addingTimeInterval(0.2)
        ))
        #expect(s2?.newlyCommittedPairs == [ReplacementPair(source: "Dot C", target: "dotsay")])
        #expect(s2?.supersededPrevious == false)

        // 1.2s after finishing word #2, word #2 commits in the same session!
        let s3 = tracker.processSample(EditSampleInput(
            editedRegion: "我用 dotsay 打开 Claude",
            caretOffsetInRegion: 19,
            now: baseTime.addingTimeInterval(1.4)
        ))
        #expect(s3?.newlyCommittedPairs == [ReplacementPair(source: "克劳得", target: "Claude")])
        #expect(s3?.allCommittedPairs == [
            ReplacementPair(source: "Dot C", target: "dotsay"),
            ReplacementPair(source: "克劳得", target: "Claude")
        ])
    }

    @Test func incrementalTrackerCommitsImmediatelyOnCursorLeaveAndPunctuation() {
        let baseTime = Date(timeIntervalSince1970: 1_766_390_100)
        let trackerCursor = PostPasteIncrementalTracker(pastedText: "可以，我现在使用 Dot C 这个 APP 好用多了")

        #expect(trackerCursor.processSample(EditSampleInput(
            editedRegion: "可以，我现在使用 dotsay 这个 APP 好用多了",
            caretOffsetInRegion: 15,
            now: baseTime
        )) == nil)

        // Immediately moving the cursor away commits at 0ms
        let moved = trackerCursor.processSample(EditSampleInput(
            editedRegion: "可以，我现在使用 dotsay 这个 APP 好用多了",
            caretOffsetInRegion: 2,
            cursorMovedExplicitly: true,
            now: baseTime.addingTimeInterval(0.05)
        ))
        #expect(moved?.newlyCommittedPairs == [ReplacementPair(source: "Dot C", target: "dotsay")])

        // Typing boundary punctuation right after the edited word also commits immediately
        let trackerPunct = PostPasteIncrementalTracker(pastedText: "可以，我现在使用 Dot C")
        #expect(trackerPunct.processSample(EditSampleInput(
            editedRegion: "可以，我现在使用 dotsay",
            caretOffsetInRegion: 15,
            now: baseTime
        )) == nil)
        let afterPunct = trackerPunct.processSample(EditSampleInput(
            editedRegion: "可以，我现在使用 dotsay，",
            caretOffsetInRegion: 16,
            now: baseTime.addingTimeInterval(0.1)
        ))
        #expect(afterPunct?.newlyCommittedPairs == [ReplacementPair(source: "Dot C", target: "dotsay")])
    }

    @Test func incrementalTrackerShortIdleSettleAndSupersedeReplacesHalfTypedWord() {
        let baseTime = Date(timeIntervalSince1970: 1_766_390_200)
        let tracker = PostPasteIncrementalTracker(pastedText: "可以，我现在使用 Dot C 这个 APP 好用多了")

        #expect(tracker.processSample(EditSampleInput(
            editedRegion: "可以，我现在使用 dot 这个 APP 好用多了",
            caretOffsetInRegion: 12,
            now: baseTime
        )) == nil)

        // Settles via short idle (~1.3s), well below the old 6s delay
        let partial = tracker.processSample(EditSampleInput(
            editedRegion: "可以，我现在使用 dot 这个 APP 好用多了",
            caretOffsetInRegion: 12,
            now: baseTime.addingTimeInterval(1.3)
        ))
        #expect(partial?.newlyCommittedPairs == [ReplacementPair(source: "Dot C", target: "dot")])
        #expect(partial?.supersededPrevious == false)

        // Apply partial to a base dictionary
        let baseDict = DictionaryConfig()
        var workingDict = baseDict
        _ = DictionaryAutoLearner.recordObservedCorrections([("Dot C", "dot")], into: &workingDict)
        #expect(workingDict.pendingAutoLearn.count == 1 || workingDict.vocabulary.contains { $0.word == "dot" })

        // User finishes typing "say" -> becomes "dotsay"
        #expect(tracker.processSample(EditSampleInput(
            editedRegion: "可以，我现在使用 dotsay 这个 APP 好用多了",
            caretOffsetInRegion: 15,
            now: baseTime.addingTimeInterval(2.0)
        )) == nil)

        let superseded = tracker.processSample(EditSampleInput(
            editedRegion: "可以，我现在使用 dotsay 这个 APP 好用多了",
            caretOffsetInRegion: 15,
            now: baseTime.addingTimeInterval(3.3)
        ))
        #expect(superseded?.supersededPrevious == true)
        #expect(superseded?.allCommittedPairs == [ReplacementPair(source: "Dot C", target: "dotsay")])

        // Replaying on baseDict removes stale "dot" completely
        workingDict = baseDict
        _ = DictionaryAutoLearner.recordObservedCorrections(
            superseded!.allCommittedPairs.map { ($0.source, $0.target) },
            into: &workingDict
        )
        #expect(workingDict.vocabulary.contains { $0.word == "dotsay" && $0.aliases.contains("Dot C") })
        #expect(workingDict.vocabulary.contains { $0.word == "dot" } == false)
        #expect(workingDict.pendingAutoLearn.contains { $0.target == "dot" } == false)
        #expect(workingDict.rules.contains { $0.target == "dot" } == false)
    }

    @Test func incrementalTrackerBlocksIMECompositionUntilCommitted() {
        let baseTime = Date(timeIntervalSince1970: 1_766_390_300)
        let tracker = PostPasteIncrementalTracker(pastedText: "我用扇点硕听写")

        // Marked text active -> never commit
        #expect(tracker.processSample(EditSampleInput(
            editedRegion: "我用shan'dian'shuo听写",
            caretOffsetInRegion: 16,
            hasMarkedText: true,
            now: baseTime
        )) == nil)
        #expect(tracker.processSample(EditSampleInput(
            editedRegion: "我用shan'dian'shuo听写",
            caretOffsetInRegion: 16,
            hasMarkedText: true,
            now: baseTime.addingTimeInterval(2.0)
        )) == nil)

        // Even without AXMarkedTextRange, raw pinyin matching source is held
        #expect(PostPasteEditDiff.isLikelyIMEComposingCandidate(source: "扇点硕", target: "shandianshuo") == true)
        #expect(PostPasteEditDiff.isLikelyIMEComposingCandidate(source: "欧卡", target: "orca") == false)
        #expect(tracker.processSample(EditSampleInput(
            editedRegion: "我用shandianshuo听写",
            caretOffsetInRegion: 14,
            hasMarkedText: false,
            now: baseTime.addingTimeInterval(2.5)
        )) == nil)
        #expect(tracker.processSample(EditSampleInput(
            editedRegion: "我用shandianshuo听写",
            caretOffsetInRegion: 14,
            hasMarkedText: false,
            now: baseTime.addingTimeInterval(5.0)
        )) == nil)

        // User picks Han characters -> atomic CJK jump commits in 0.6s
        #expect(tracker.processSample(EditSampleInput(
            editedRegion: "我用闪电说听写",
            caretOffsetInRegion: 5,
            hasMarkedText: false,
            now: baseTime.addingTimeInterval(5.1)
        )) == nil)
        let committed = tracker.processSample(EditSampleInput(
            editedRegion: "我用闪电说听写",
            caretOffsetInRegion: 5,
            hasMarkedText: false,
            now: baseTime.addingTimeInterval(5.7)
        ))
        #expect(committed?.newlyCommittedPairs == [ReplacementPair(source: "扇点硕", target: "闪电说")])
    }

    @Test func commonWordAliasSkipsBlindLocalReplaceAndRetrievesLLMHint() {
        let cfg = DictionaryConfig(
            vocabulary: [
                VocabularyEntry(word: "spokenly", aliases: ["spoken", "spoken live"], autoLearned: true),
                VocabularyEntry(word: "DotSay", aliases: ["Dot C"], autoLearned: true)
            ]
        )

        // Single common-word alias ("spoken") MUST NOT be blindly overwritten locally
        #expect(DictionaryPostProcessor.apply(to: "speak 的过去式是 spoken", config: cfg).text == "speak 的过去式是 spoken")

        // Non-common / multi-word aliases STILL replace deterministically locally
        #expect(DictionaryPostProcessor.apply(to: "试试 spoken live 和 Dot C", config: cfg).text == "试试 spokenly 和 DotSay")

        // Local candidate retrieval sends 0 hints for unrelated sentences and only matched hint when relevant
        #expect(DictionaryPostProcessor.retrieveLLMCandidateHints(for: "今天天气真好", config: cfg).isEmpty)
        let hints = DictionaryPostProcessor.retrieveLLMCandidateHints(for: "我之前用的闪电说和 spoken", config: cfg)
        #expect(hints.count == 1)
        #expect(hints[0].word == "spokenly")
        #expect(hints[0].matchedAliases == ["spoken"])

        // Semantic hit detection logs LLM adoption for hitCount & future revert protection
        let semanticHits = DictionaryPostProcessor.detectSemanticHits(
            rawText: "我之前用的闪电说和 spoken",
            correctedText: "我之前用的闪电说和 spokenly",
            hints: hints
        )
        #expect(semanticHits.count == 1)
        #expect(semanticHits[0].original == "spoken")
        #expect(semanticHits[0].replacement == "spokenly")
        #expect(semanticHits[0].matchedViaAlias == true)
    }

    @Test func majorRewriteAbortsAndRollsBackAndFiltersFragmentsAndSoundexMismatch() {
        // Soundex length guard rejects spokenly Live -> spoken
        #expect(PostPasteEditDiff.shouldLearnImmediately(source: "spokenly Live", target: "spoken") == false)
        // English -> Chinese clause fragment blocked
        #expect(PostPasteEditDiff.extractReplacement(original: "测试 Live 结束", edited: "测试 他就收录了 结束") == nil)
        // Non-phonetic spoken-particle Chinese clause blocked
        #expect(PostPasteEditDiff.extractReplacement(original: "这个听到的吧可以", edited: "这个停顿6s可以") == nil)

        // Substring revert guard: spokenly Live -> spoken blocked when spoken -> spokenly hit this turn
        var cfg = DictionaryConfig(
            vocabulary: [VocabularyEntry(word: "spokenly", aliases: ["spoken"], autoLearned: true)]
        )
        let hit = DictionaryHit(
            kind: .phonetic,
            original: "spoken",
            replacement: "spokenly",
            score: 1.0,
            entryID: cfg.vocabulary[0].id,
            matchedViaAlias: true
        )
        let outcome = DictionaryAutoLearner.recordObservedCorrections(
            [("spokenly Live", "spoken")],
            appliedHits: [hit],
            into: &cfg
        )
        #expect(outcome.learnedPairs.isEmpty)
        #expect(cfg.vocabulary.count == 1)
        #expect(cfg.vocabulary[0].word == "spokenly")

        // Major rewrite aborts & triggers rollback after a prior mid-session commit
        let t0 = Date(timeIntervalSince1970: 1_766_391_000)
        let original = "我刚刚又发现一个问题，今天调试 dot c 和其他工具的时候确实好用多了，准备再测试一下。"
        let tracker = PostPasteIncrementalTracker(pastedText: original)
        let step1 = tracker.evaluateSample(EditSampleInput(
            editedRegion: "我刚刚又发现一个问题，今天调试 dotsay 和其他工具的时候确实好用多了，准备再测试一下。",
            caretOffsetInRegion: 21,
            now: t0
        ))
        #expect(step1 == .noChange)

        let step2 = tracker.evaluateSample(EditSampleInput(
            editedRegion: "我刚刚又发现一个问题，今天调试 dotsay 和其他工具的时候确实好用多了，准备再测试一下。",
            caretOffsetInRegion: 2,
            cursorMovedExplicitly: true,
            now: t0.addingTimeInterval(0.1)
        ))
        if case .commit(let decision) = step2 {
            #expect(decision.newlyCommittedPairs == [ReplacementPair(source: "dot c", target: "dotsay")])
        } else {
            Issue.record("Expected initial isolated fix to commit before rewrite")
        }

        let step3 = tracker.evaluateSample(EditSampleInput(
            editedRegion: "其实我现在换了一个全新的想法，把整句话完全重新写掉，测试大幅重写熔断和回滚机制是否正常。",
            caretOffsetInRegion: 40,
            now: t0.addingTimeInterval(0.5)
        ))
        #expect(step3 == .abortAndRollback)
        #expect(tracker.flushAll(editedRegion: "其实我现在换了一个全新的想法，把整句话完全重新写掉。") == nil)
    }
}
