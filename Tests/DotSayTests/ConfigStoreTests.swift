import Foundation
import Testing
@testable import DotSayCore

@Suite("ConfigStore")
struct ConfigStoreTests {
    @Test func saveLoadV2AndPosix0600Permissions() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DotSayTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configURL = tempDir.appendingPathComponent("config.json", isDirectory: false)
        let store = ConfigStore(fileURL: configURL)

        #expect(store.config.version == 3)
        #expect(store.config.trigger.hotkey == .fnKey)
        #expect(store.config.trigger.mouseButton == .back)
        #expect(store.config.trigger.holdThresholdSeconds == 0.35)
        #expect(store.config.trigger.debounceSeconds == 0.0)
        #expect(store.config.behavior.audioDucking == .off)
        #expect(store.config.asrProfiles.count == 1)
        #expect(store.config.asrProfiles[0].kind == .doubaoStreaming)
        #expect(store.config.llmPipeline.profiles.count == 1)
        #expect(store.config.llmPipeline.profiles[0].thinkingMode == .auto)

        store.update { cfg in
            cfg.trigger.holdThresholdSeconds = 0.45
            cfg.behavior.audioDucking = .duck20
            cfg.asrProfiles[0].doubaoAuthMode = .appAndAccessToken
            cfg.asrProfiles[0].doubaoAppId = "dummy-app-id"
            var backupASR = ASRProfile.bailianDefault()
            backupASR.apiKey = "dummy-bailian-asr-key"
            cfg.asrProfiles.append(backupASR)
            cfg.llmPipeline.profiles[0].apiKey = "dummy-llm-key"
        }

        let attrs = try FileManager.default.attributesOfItem(atPath: configURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)

        let reloaded = ConfigStore(fileURL: configURL)
        #expect(reloaded.config.version == 3)
        #expect(reloaded.config.trigger.holdThresholdSeconds == 0.45)
        #expect(reloaded.config.behavior.audioDucking == .duck20)
        #expect(reloaded.config.asrProfiles.count == 2)
        #expect(reloaded.config.asrProfiles[0].doubaoAppId == "dummy-app-id")
        #expect(reloaded.config.asrProfiles[1].kind == .bailianMultimodal)
        #expect(reloaded.config.asrProfiles[1].apiKey == "dummy-bailian-asr-key")
        #expect(reloaded.config.llmPipeline.profiles[0].apiKey == "dummy-llm-key")
    }

    @Test func migratesLegacyV1ConfigAutomatically() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DotSayTests-V1-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let configURL = tempDir.appendingPathComponent("config.json", isDirectory: false)
        let legacyJSON = """
        {
          "version": 1,
          "trigger": {
            "keyboardEnabled": true,
            "hotkey": {"keyCode": 63, "modifiers": 8388608, "isSingleModifier": true, "displayLabel": "Fn"},
            "mouseEnabled": true,
            "mouseButton": "back",
            "mouseExcludedBundleIDs": [],
            "holdThresholdSeconds": 0.3,
            "debounceSeconds": 0.04
          },
          "behavior": {
            "audioDucking": "off",
            "playSoundEffects": true,
            "removeTrailingPeriod": true,
            "showElapsedTime": true,
            "pasteRestoreDelayMs": 200
          },
          "asr": {
            "doubaoEndpoint": "wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_async",
            "doubaoResourceId": "volc.seedasr.sauc.duration",
            "doubaoAuthMode": "apiKey",
            "doubaoApiKey": "dummy-doubao-v1-key",
            "doubaoAppId": "",
            "doubaoAccessToken": ""
          },
          "llm": {
            "enabled": true,
            "preset": "volcArk",
            "baseURL": "https://ark.cn-beijing.volces.com/api/v3",
            "apiKey": "dummy-ark-v1-key",
            "model": "deepseek-v4-1-flash-261214",
            "thinkingMode": "reasoningEffortNone",
            "timeoutSeconds": 6.0,
            "systemPrompt": "test prompt"
          }
        }
        """
        try Data(legacyJSON.utf8).write(to: configURL)

        let store = ConfigStore(fileURL: configURL)
        #expect(store.config.version == 3)
        #expect(store.config.asrProfiles.count == 1)
        #expect(store.config.asrProfiles[0].doubaoApiKey == "dummy-doubao-v1-key")
        #expect(store.config.llmPipeline.enabled == true)
        #expect(store.config.llmPipeline.systemPrompt == "test prompt")
        #expect(store.config.llmPipeline.profiles.count == 1)
        #expect(store.config.llmPipeline.profiles[0].preset == .volcArk)
        #expect(store.config.llmPipeline.profiles[0].model == "deepseek-v4-1-flash-261214")
        #expect(store.config.llmPipeline.profiles[0].apiKey == "dummy-ark-v1-key")
        #expect(store.config.llmPipeline.profiles[0].thinkingMode == .auto)
    }

    @Test func audioDuckingDisplayNameIsSimplified() {
        #expect(AudioDuckingMode.duck20.displayName == "降低音量")
    }

    @Test func newBehaviorFieldsPersistAndDefaultCleanly() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DotSayTests-Behavior-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configURL = tempDir.appendingPathComponent("config.json", isDirectory: false)
        let store = ConfigStore(fileURL: configURL)
        store.update { cfg in
            cfg.behavior.selectedInputDeviceUID = "BuiltInMicDevice"
            cfg.behavior.includeAppContext = false
            cfg.behavior.includeCursorContext = true
        }

        let reloaded = ConfigStore(fileURL: configURL)
        #expect(reloaded.config.behavior.selectedInputDeviceUID == "BuiltInMicDevice")
        #expect(reloaded.config.behavior.includeAppContext == false)
        #expect(reloaded.config.behavior.includeCursorContext == true)
    }

    @Test func mouseTriggerButtonRoundTripNormalizationAndSafety() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        let cases: [(MouseTriggerButton, String)] = [
            (.back, "\"back\""),
            (.forward, "\"forward\""),
            (.middle, "\"middle\""),
            (.customButton(5), "\"button:5\""),
            (.logitechControl(0x00C3), "\"logi:0x00c3\"")
        ]
        for (btn, expectedJSON) in cases {
            let encoded = try String(data: encoder.encode(btn), encoding: .utf8)
            #expect(encoded == expectedJSON)
            let decoded = try decoder.decode(MouseTriggerButton.self, from: Data(expectedJSON.utf8))
            #expect(decoded == btn)
        }

        // Normalization from numeric/hex strings to canonical cases
        #expect(try decoder.decode(MouseTriggerButton.self, from: Data("\"button:3\"".utf8)) == .back)
        #expect(try decoder.decode(MouseTriggerButton.self, from: Data("\"button:4\"".utf8)) == .forward)
        #expect(try decoder.decode(MouseTriggerButton.self, from: Data("\"button:2\"".utf8)) == .middle)
        #expect(try decoder.decode(MouseTriggerButton.self, from: Data("\"logi:0x0053\"".utf8)) == .back)

        // Left / Right click MUST never be bindable
        #expect(MouseTriggerButton.fromButtonNumber(0) == nil)
        #expect(MouseTriggerButton.fromButtonNumber(1) == nil)
        #expect(MouseTriggerButton.fromLogitechCID(0x0000) == nil)
        #expect(MouseTriggerButton.fromLogitechCID(0x0050) == nil)
        #expect(MouseTriggerButton.fromLogitechCID(0x0051) == nil)
        #expect(try decoder.decode(MouseTriggerButton.self, from: Data("\"button:0\"".utf8)) == .back)
    }

    @Test func hasCompletedOnboardingDefaultsFalsePersistsAndMigratesExistingUsers() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DotSayTests-Onboarding-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let freshURL = tempDir.appendingPathComponent("fresh.json", isDirectory: false)
        let freshStore = ConfigStore(fileURL: freshURL)
        #expect(freshStore.config.hasCompletedOnboarding == false)

        freshStore.update { $0.hasCompletedOnboarding = true }
        let reloaded = ConfigStore(fileURL: freshURL)
        #expect(reloaded.config.hasCompletedOnboarding == true)

        // Legacy v2 config without hasCompletedOnboarding but WITH valid ASR credentials -> treated as completed
        let existingURL = tempDir.appendingPathComponent("existing.json", isDirectory: false)
        let existingJSON = """
        {
          "version": 2,
          "asrProfiles": [
            {
              "id": "11111111-1111-1111-1111-111111111111",
              "name": "豆包流式 2.0",
              "enabled": true,
              "kind": "doubaoStreaming",
              "doubaoAuthMode": "apiKey",
              "doubaoApiKey": "dummy-existing-key"
            }
          ]
        }
        """
        try Data(existingJSON.utf8).write(to: existingURL)
        let migrated = ConfigStore(fileURL: existingURL)
        #expect(migrated.config.hasCompletedOnboarding == true)
    }

    @Test func behaviorSoundSettingsDefaultRoundTripAndClampVolume() throws {
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()

        // Legacy JSON missing soundVolume -> default 0.40
        let legacyJSON = """
        {
          "audioDucking": "off",
          "playSoundEffects": true
        }
        """
        let legacy = try decoder.decode(BehaviorConfig.self, from: Data(legacyJSON.utf8))
        #expect(abs(legacy.soundVolume - 0.40) < 0.0001)

        // Legacy JSON containing obsolete startSound/stopSound decodes cleanly and drops them on re-encode
        let legacyWithPresetsJSON = """
        {
          "audioDucking": "off",
          "playSoundEffects": true,
          "startSound": "droplet",
          "stopSound": "softPop",
          "soundVolume": 0.55
        }
        """
        let migrated = try decoder.decode(BehaviorConfig.self, from: Data(legacyWithPresetsJSON.utf8))
        #expect(abs(migrated.soundVolume - 0.55) < 0.0001)
        let migratedEncoded = try encoder.encode(migrated)
        let migratedJSON = String(decoding: migratedEncoded, as: UTF8.self)
        #expect(!migratedJSON.contains("\"startSound\""))
        #expect(!migratedJSON.contains("\"stopSound\""))

        // Custom round-trip
        var custom = legacy
        custom.soundVolume = 0.65
        let encoded = try encoder.encode(custom)
        let decoded = try decoder.decode(BehaviorConfig.self, from: encoded)
        #expect(abs(decoded.soundVolume - 0.65) < 0.0001)

        // Clamping out-of-range volume
        let highJSON = """
        { "soundVolume": 1.8 }
        """
        let high = try decoder.decode(BehaviorConfig.self, from: Data(highJSON.utf8))
        #expect(high.soundVolume == 1.0)

        let lowJSON = """
        { "soundVolume": -0.2 }
        """
        let low = try decoder.decode(BehaviorConfig.self, from: Data(lowJSON.utf8))
        #expect(low.soundVolume == 0.0)
    }

    @Test func copyToClipboardWhenNoTextInputDefaultsTrueAndRoundTrips() throws {
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()

        let legacy = try decoder.decode(BehaviorConfig.self, from: Data("{}".utf8))
        #expect(legacy.copyToClipboardWhenNoTextInput == true)

        var updated = legacy
        updated.copyToClipboardWhenNoTextInput = false
        let encoded = try encoder.encode(updated)
        let decoded = try decoder.decode(BehaviorConfig.self, from: encoded)
        #expect(decoded.copyToClipboardWhenNoTextInput == false)
    }

    @Test func obsoleteRemoveTrailingPeriodDecodesAndNeverReencodes() throws {
        let legacyJSON = """
        {
          "audioDucking": "off",
          "removeTrailingPeriod": true,
          "showElapsedTime": true
        }
        """
        let decoded = try JSONDecoder().decode(BehaviorConfig.self, from: Data(legacyJSON.utf8))
        let encoded = try JSONEncoder().encode(decoded)
        let encodedString = String(data: encoded, encoding: .utf8) ?? ""
        #expect(!encodedString.contains("removeTrailingPeriod"))
        #expect(decoded.showElapsedTime == true)
    }

    @MainActor
    @Test func historyStoreMigratesCapsDeletesAndPreservesPermissions() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DotSayTests-History-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        // Legacy [String] migration
        let legacyURL = tempDir.appendingPathComponent("legacy_history.json", isDirectory: false)
        try JSONEncoder().encode(["第一句", "第二句"]).write(to: legacyURL)
        let migrated = HistoryStore(fileURL: legacyURL)
        #expect(migrated.entries.count == 2)
        #expect(migrated.entries[0].finalText == "第一句")
        #expect(migrated.entries[0].hasAIChange == false)

        // hasAIChange semantics
        let unchanged = HistoryEntry(finalText: "你好", rawASRText: "你好")
        let emptyRaw = HistoryEntry(finalText: "你好", rawASRText: "")
        let changed = HistoryEntry(finalText: "你好！", rawASRText: "你好")
        #expect(unchanged.hasAIChange == false)
        #expect(emptyRaw.hasAIChange == false)
        #expect(changed.hasAIChange == true)

        // Cap at 500 entries + POSIX 0600 + delete + clear
        let url = tempDir.appendingPathComponent("history.json", isDirectory: false)
        let store = HistoryStore(fileURL: url)
        for i in 1...505 {
            store.record(HistoryEntry(finalText: "条目 \(i)", rawASRText: "原文 \(i)"))
        }
        #expect(store.entries.count == 500)
        #expect(store.entries.first?.finalText == "条目 505")
        #expect(store.entries.last?.finalText == "条目 6")

        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)

        let idToDelete = store.entries[0].id
        store.delete(id: idToDelete)
        let reloadedAfterDelete = HistoryStore(fileURL: url)
        #expect(reloadedAfterDelete.entries.count == 499)
        #expect(reloadedAfterDelete.entries.first?.finalText == "条目 504")

        reloadedAfterDelete.clear()
        let reloadedAfterClear = HistoryStore(fileURL: url)
        #expect(reloadedAfterClear.entries.isEmpty)
    }

    @Test func friendlyChineseErrorDescriptionsForCommonHTTPStatuses() {
        #expect(ASRError.serverError(code: 401, message: "unauthorized").errorDescription == "401 密钥无效或无权限")
        #expect(ASRError.serverError(code: 403, message: "AllocationQuota.FreeTierOnly").errorDescription == "403 免费额度已用尽")
        #expect(ASRError.serverError(code: 403, message: "forbidden").errorDescription == "403 额度不足或无权限")
        #expect(ASRError.serverError(code: 404, message: "not found").errorDescription == "404 模型或接口地址不存在")
        #expect(ASRError.serverError(code: 429, message: "too many").errorDescription == "429 请求过于频繁或额度不足")

        #expect(LLMError.httpError(statusCode: 401, message: "bad key").errorDescription == "401 密钥无效或无权限")
        #expect(LLMError.httpError(statusCode: 403, message: "FreeTierOnly").errorDescription == "403 免费额度已用尽")
        #expect(LLMError.httpError(statusCode: 403, message: "denied").errorDescription == "403 额度已用尽或无权限")
        #expect(LLMError.httpError(statusCode: 404, message: "missing").errorDescription == "404 模型或接口地址不存在")
        #expect(LLMError.httpError(statusCode: 429, message: "rate").errorDescription == "429 请求触发限流或额度不足")
        #expect(LLMError.timeout.errorDescription == "AI 请求超时")
    }

    @Test func migratesLegacyBuiltInDefaultPromptsWhilePreservingEmptyAndCustomPrompt() throws {
        #expect(!LLMConfig.defaultSystemPrompt.isEmpty)
        #expect(LLMCorrector.builtInSpeechKernel.contains("语音错听"))
        #expect(LLMCorrector.builtInSpeechKernel.contains("保留原有标点"))
        #expect(LLMCorrector.builtInSpeechKernel.contains("问号、感叹号必须保留"))
        #expect(LLMCorrector.builtInSpeechKernel.contains("不得删除或改成句号"))
        #expect(LLMCorrector.builtInSpeechKernel.contains("多句文本保留句末标点"))
        #expect(LLMCorrector.builtInSpeechKernel.contains("单句陈述句"))
        #expect(LLMCorrector.builtInSpeechKernel.contains("忠于原意"))
        #expect(!LLMConfig.defaultSystemPrompt.contains("语音错听"))
        #expect(LLMConfig.defaultSystemPrompt == "去除无义语气词（嗯、呃、啊等）与明显口吃重复。")
        #expect(!LLMConfig.defaultSystemPrompt.contains("标点"))
        #expect(!LLMConfig.defaultSystemPrompt.contains("句末句号"))
        #expect(LLMConfig.legacyDefaultSystemPrompts.contains("去除无义语气词（嗯、呃、啊等）与明显口吃重复；单句省略句末句号。"))
        #expect(LLMPipelineConfig().hasEffectivePrompt == true)
        #expect(!LLMConfig.defaultSystemPrompt.contains("[参考上下文"))
        #expect(!LLMConfig.defaultSystemPrompt.contains("[待校对语音文本]"))
        #expect(LLMConfig.isBuiltInConservativePrompt(LLMConfig.defaultSystemPrompt) == true)
        #expect(LLMConfig.isBuiltInConservativePrompt("") == false)
        #expect(LLMConfig.isBuiltInConservativePrompt("翻译成英文") == false)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DotSayTests-PromptMig-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        for (idx, legacyPrompt) in LLMConfig.legacyDefaultSystemPrompts.enumerated() {
            var cfg = AppConfig()
            cfg.llmPipeline.systemPrompt = legacyPrompt
            let url = tempDir.appendingPathComponent("legacy-\(idx).json", isDirectory: false)
            let data = try JSONEncoder().encode(cfg)
            try data.write(to: url)

            let reloaded = ConfigStore(fileURL: url)
            #expect(reloaded.config.llmPipeline.systemPrompt == LLMConfig.defaultSystemPrompt)
        }

        // Empty prompt must stay empty across save/reload (verbatim pass-through)
        var emptyCfg = AppConfig()
        emptyCfg.llmPipeline.systemPrompt = ""
        let emptyURL = tempDir.appendingPathComponent("empty.json", isDirectory: false)
        try JSONEncoder().encode(emptyCfg).write(to: emptyURL)
        let reloadedEmpty = ConfigStore(fileURL: emptyURL)
        #expect(reloadedEmpty.config.llmPipeline.systemPrompt == "")
        #expect(reloadedEmpty.config.llmPipeline.hasEffectivePrompt == false)

        // Custom user prompt must NEVER be overwritten
        var customCfg = AppConfig()
        customCfg.llmPipeline.systemPrompt = "我的自定义校对提示词"
        let customURL = tempDir.appendingPathComponent("custom.json", isDirectory: false)
        try JSONEncoder().encode(customCfg).write(to: customURL)
        let reloadedCustom = ConfigStore(fileURL: customURL)
        #expect(reloadedCustom.config.llmPipeline.systemPrompt == "我的自定义校对提示词")
    }

    @Test func migratesV2LegacyDefaultThinkingModesToAutoAndPreservesManualOverrides() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DotSayTests-ThinkingMig-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let v2JSON = """
        {
          "version": 2,
          "llmPipeline": {
            "enabled": true,
            "systemPrompt": "test",
            "profiles": [
              {"id":"00000000-0000-0000-0000-000000000001","name":"DS","enabled":true,"preset":"deepseek","baseURL":"https://api.deepseek.com/v1","apiKey":"k","model":"deepseek-flash","thinkingMode":"none","timeoutSeconds":6},
              {"id":"00000000-0000-0000-0000-000000000002","name":"Zhipu","enabled":true,"preset":"zhipu","baseURL":"https://open.bigmodel.cn/api/paas/v4","apiKey":"k","model":"glm-5.3-flash","thinkingMode":"thinkingDisabled","timeoutSeconds":6},
              {"id":"00000000-0000-0000-0000-000000000003","name":"Gemini","enabled":true,"preset":"gemini","baseURL":"https://generativelanguage.googleapis.com/v1beta/openai","apiKey":"k","model":"gemini-3.8-flash","thinkingMode":"reasoningEffortNone","timeoutSeconds":6},
              {"id":"00000000-0000-0000-0000-000000000004","name":"OpenAI","enabled":true,"preset":"openai","baseURL":"https://api.openai.com/v1","apiKey":"k","model":"gpt-5.4-mini","thinkingMode":"none","timeoutSeconds":6},
              {"id":"00000000-0000-0000-0000-000000000005","name":"Kimi","enabled":true,"preset":"kimi","baseURL":"https://api.moonshot.cn/v1","apiKey":"k","model":"kimi-k3.1-pro","thinkingMode":"none","timeoutSeconds":6},
              {"id":"00000000-0000-0000-0000-000000000006","name":"Claude","enabled":true,"preset":"claude","baseURL":"https://api.anthropic.com/v1","apiKey":"k","model":"claude-haiku-5-5","thinkingMode":"none","timeoutSeconds":6},
              {"id":"00000000-0000-0000-0000-000000000007","name":"BailianManual","enabled":true,"preset":"bailian","baseURL":"https://dashscope.aliyuncs.com/compatible-mode/v1","apiKey":"k","model":"qwen3.8-flash","thinkingMode":"none","timeoutSeconds":6},
              {"id":"00000000-0000-0000-0000-000000000008","name":"DSManual","enabled":true,"preset":"deepseek","baseURL":"https://api.deepseek.com/v1","apiKey":"k","model":"deepseek-flash","thinkingMode":"reasoningEffortNone","timeoutSeconds":6}
            ]
          }
        }
        """
        let v2URL = tempDir.appendingPathComponent("v2.json", isDirectory: false)
        try Data(v2JSON.utf8).write(to: v2URL)

        let store = ConfigStore(fileURL: v2URL)
        #expect(store.config.version == 3)
        let byName = Dictionary(uniqueKeysWithValues: store.config.llmPipeline.profiles.map { ($0.name, $0.thinkingMode) })
        #expect(byName["DS"] == .auto)
        // Zhipu and Gemini are no longer presets, so their old per-vendor default is not recognised
        // and the saved mode is kept. Only pre-v3 files are affected.
        #expect(byName["Zhipu"] == .thinkingDisabled)
        #expect(byName["Gemini"] == .reasoningEffortNone)
        #expect(byName["OpenAI"] == .auto)
        #expect(byName["Kimi"] == .auto)
        #expect(byName["Claude"] == .auto)
        #expect(byName["BailianManual"] == LLMThinkingMode.none)
        #expect(byName["DSManual"] == .reasoningEffortNone)

        // Already-v3 configs must NOT overwrite explicit user choices matching old v2 defaults
        let v3JSON = """
        {
          "version": 3,
          "llmPipeline": {
            "enabled": true,
            "systemPrompt": "test",
            "profiles": [
              {"id":"00000000-0000-0000-0000-000000000001","name":"DSKeep","enabled":true,"preset":"deepseek","baseURL":"https://api.deepseek.com/v1","apiKey":"k","model":"deepseek-flash","thinkingMode":"none","timeoutSeconds":6}
            ]
          }
        }
        """
        let v3URL = tempDir.appendingPathComponent("v3.json", isDirectory: false)
        try Data(v3JSON.utf8).write(to: v3URL)
        let v3Store = ConfigStore(fileURL: v3URL)
        #expect(v3Store.config.version == 3)
        #expect(v3Store.config.llmPipeline.profiles[0].thinkingMode == .none)

        // Unknown raw thinkingMode value falls back to .auto without failing decode
        let unknownMode = try JSONDecoder().decode(LLMThinkingMode.self, from: Data(#""futureMode""#.utf8))
        #expect(unknownMode == .auto)
    }

    @MainActor
    @Test func historyEntryPersistsSegmentedElapsedTimesAndDecodesLegacyAsNil() throws {
        let legacyJSON = """
        {
          "finalText": "你好",
          "rawASRText": "你好",
          "elapsedSeconds": 1.8
        }
        """
        let legacy = try JSONDecoder().decode(HistoryEntry.self, from: Data(legacyJSON.utf8))
        #expect(legacy.elapsedSeconds == 1.8)
        #expect(legacy.asrElapsedSeconds == nil)
        #expect(legacy.llmElapsedSeconds == nil)

        let entry = HistoryEntry(
            finalText: "你好。",
            rawASRText: "你好",
            elapsedSeconds: 2.3,
            asrElapsedSeconds: 0.9,
            llmElapsedSeconds: 1.4
        )
        let encoded = try JSONEncoder().encode(entry)
        let decoded = try JSONDecoder().decode(HistoryEntry.self, from: encoded)
        #expect(decoded.elapsedSeconds == 2.3)
        #expect(decoded.asrElapsedSeconds == 0.9)
        #expect(decoded.llmElapsedSeconds == 1.4)
    }
}

@Suite("ProviderErrorHint")
struct ProviderErrorHintTests {
    @Test func unactivatedModelSaysKeyIsFineAndModelNeedsActivation() {
        let message = #"{"code":"invalid_parameter_error","message":"The product is not activated, please confirm that you have activated products"}"#
        let text = ASRError.serverError(code: 400, message: message).errorDescription ?? ""
        #expect(text.contains("API Key 可以用"))
        #expect(text.contains("还没开通"))
        #expect(text.hasSuffix("（HTTP 400）"))
        #expect(LLMError.httpError(statusCode: 403, message: "Model.AccessDenied").errorDescription?.contains("还没开通") == true)
        #expect(ASRError.serverError(code: 404, message: "ModelNotOpen").errorDescription?.contains("还没开通") == true)
        #expect(LLMError.httpError(statusCode: 403, message: "Access denied by API-Key restrictions").errorDescription?.contains("权限改为") == true)
    }

    @Test func arrearageSaysAccountOwesMoney() {
        let message = "Access denied, please make sure your account is in good standing."
        #expect(ASRError.serverError(code: 400, message: message).errorDescription?.contains("账户欠费") == true)
        #expect(LLMError.httpError(statusCode: 400, message: message).errorDescription?.contains("账户欠费") == true)
    }

    @Test func wrongModelNameAndUsageCapAreExplained() {
        #expect(LLMError.httpError(statusCode: 404, message: "model_not_found").errorDescription?.contains("模型名称不存在") == true)
        #expect(ASRError.serverError(code: 429, message: "SetLimitExceeded").errorDescription?.contains("用量上限") == true)
    }

    @Test func unknownErrorsKeepTheGenericMessage() {
        #expect(ASRError.serverError(code: 404, message: "not found").errorDescription == "404 模型或接口地址不存在")
        #expect(ASRError.serverError(code: 403, message: "FreeTierOnly").errorDescription == "403 免费额度已用尽")
    }
}
