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

        #expect(store.config.version == 2)
        #expect(store.config.trigger.hotkey == .fnKey)
        #expect(store.config.trigger.mouseButton == .back)
        #expect(store.config.trigger.holdThresholdSeconds == 0.35)
        #expect(store.config.trigger.debounceSeconds == 0.0)
        #expect(store.config.behavior.audioDucking == .off)
        #expect(store.config.asrProfiles.count == 1)
        #expect(store.config.asrProfiles[0].kind == .doubaoStreaming)
        #expect(store.config.llmPipeline.profiles.count == 1)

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
        #expect(reloaded.config.version == 2)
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
        #expect(store.config.version == 2)
        #expect(store.config.asrProfiles.count == 1)
        #expect(store.config.asrProfiles[0].doubaoApiKey == "dummy-doubao-v1-key")
        #expect(store.config.llmPipeline.enabled == true)
        #expect(store.config.llmPipeline.systemPrompt == "test prompt")
        #expect(store.config.llmPipeline.profiles.count == 1)
        #expect(store.config.llmPipeline.profiles[0].preset == .volcArk)
        #expect(store.config.llmPipeline.profiles[0].model == "deepseek-v4-1-flash-261214")
        #expect(store.config.llmPipeline.profiles[0].apiKey == "dummy-ark-v1-key")
    }

    @Test func audioDuckingDisplayNameIsSimplified() {
        #expect(AudioDuckingMode.duck20.displayName == "降低音量")
    }

    @Test func newBehaviorAndDictionaryFieldsPersistAndDefaultCleanly() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DotSayTests-Dict-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configURL = tempDir.appendingPathComponent("config.json", isDirectory: false)
        let store = ConfigStore(fileURL: configURL)
        store.update { cfg in
            cfg.behavior.selectedInputDeviceUID = "BuiltInMicDevice"
            cfg.behavior.includeAppContext = false
            cfg.behavior.includeCursorContext = true
            cfg.dictionary.autoLearnEnabled = true
            cfg.dictionary.rules = [
                WordReplacementRule(source: "dsay", target: "DotSay", enabled: true, autoLearned: true)
            ]
        }

        let reloaded = ConfigStore(fileURL: configURL)
        #expect(reloaded.config.behavior.selectedInputDeviceUID == "BuiltInMicDevice")
        #expect(reloaded.config.behavior.includeAppContext == false)
        #expect(reloaded.config.behavior.includeCursorContext == true)
        #expect(reloaded.config.dictionary.autoLearnEnabled == true)
        #expect(reloaded.config.dictionary.rules.count == 1)
        #expect(reloaded.config.dictionary.rules[0].source == "dsay")
        #expect(reloaded.config.dictionary.rules[0].target == "DotSay")
        #expect(reloaded.config.dictionary.rules[0].autoLearned == true)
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

        // Legacy JSON missing startSound, stopSound, soundVolume -> defaults
        let legacyJSON = """
        {
          "audioDucking": "off",
          "playSoundEffects": true
        }
        """
        let legacy = try decoder.decode(BehaviorConfig.self, from: Data(legacyJSON.utf8))
        #expect(legacy.startSound == .marimba)
        #expect(legacy.stopSound == .systemPop)
        #expect(abs(legacy.soundVolume - 0.40) < 0.0001)

        // Custom round-trip
        var custom = legacy
        custom.startSound = .droplet
        custom.stopSound = .softPop
        custom.soundVolume = 0.65
        let encoded = try encoder.encode(custom)
        let decoded = try decoder.decode(BehaviorConfig.self, from: encoded)
        #expect(decoded.startSound == .droplet)
        #expect(decoded.stopSound == .softPop)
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
    }

    @Test func migratesLegacyBuiltInDefaultPromptsWhilePreservingEmptyAndCustomPrompt() throws {
        #expect(!LLMConfig.defaultSystemPrompt.isEmpty)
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
}
