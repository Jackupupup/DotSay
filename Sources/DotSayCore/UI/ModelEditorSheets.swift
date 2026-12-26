import SwiftUI

private let customModelTag = "__dotsay_custom_model__"

// MARK: - Unified Model Picker Row (Preset + Fetched + Inline Custom)

private struct UnifiedModelPickerRow: View {
    let presetModels: [PresetModelOption]
    let fetchedModels: [String]
    @Binding var modelID: String
    let isCustomMode: Bool
    let onSelectTag: (String) -> Void
    let canFetch: Bool
    let isFetching: Bool
    let fetchStatus: String
    let onFetch: () -> Void

    private var mergedOptions: [(id: String, label: String)] {
        var seen = Set<String>()
        var result: [(String, String)] = []
        for (idx, preset) in presetModels.enumerated() {
            if seen.insert(preset.modelID).inserted {
                let suffix = (idx == 0 && preset.badge != nil) ? "（推荐）" : ""
                result.append((preset.modelID, "\(preset.modelID)\(suffix)"))
            }
        }
        for fetched in fetchedModels {
            if seen.insert(fetched).inserted {
                result.append((fetched, fetched))
            }
        }
        return result
    }

    private var pickerTag: String {
        if isCustomMode {
            return customModelTag
        }
        if mergedOptions.contains(where: { $0.id == modelID }) {
            return modelID
        }
        return modelID.isEmpty ? (mergedOptions.first?.id ?? customModelTag) : customModelTag
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Picker("", selection: Binding(
                    get: { pickerTag },
                    set: { onSelectTag($0) }
                )) {
                    ForEach(mergedOptions, id: \.id) { opt in
                        Text(opt.label).tag(opt.id)
                    }
                    if !mergedOptions.isEmpty {
                        Divider()
                    }
                    Text("自定义模型 ID…").tag(customModelTag)
                }
                .labelsHidden()
                .frame(maxWidth: .infinity)

                Button(isFetching ? "拉取中…" : "拉取列表", action: onFetch)
                    .controlSize(.small)
                    .disabled(!canFetch || isFetching)
            }

            if pickerTag == customModelTag {
                TextField("手动输入模型 ID", text: $modelID)
                    .textFieldStyle(.roundedBorder)
            }

            if !fetchStatus.isEmpty {
                Text(fetchStatus)
                    .font(.caption)
                    .foregroundStyle(fetchStatus.hasPrefix("已拉取") ? .green : .orange)
                    .lineLimit(1)
            }
        }
    }
}

// MARK: - Two-Column ASR Catalog & Editor Sheet

@MainActor
private final class ASREditorModel: ObservableObject {
    @Published var draft: ASRProfile
    @Published var selectedVendor: ASRVendor
    @Published var showAdvanced: Bool
    @Published var useCustomModelInput: Bool
    @Published var fetchedModels: [String] = []
    @Published var isFetching = false
    @Published var fetchStatus = ""
    @Published var testing = false
    @Published var testResult = ""
    @Published var credentialReuseMessage = ""

    private let originalID: UUID
    private let existingProfiles: [ASRProfile]
    private var vendorDrafts: [ASRVendor: ASRProfile] = [:]

    init(profile: ASRProfile, isNew: Bool, existingProfiles: [ASRProfile]) {
        self.originalID = profile.id
        self.existingProfiles = existingProfiles
        let initialVendor: ASRVendor = profile.vendor == .local ? .volcengine : profile.vendor
        if isNew || profile.vendor == .local {
            self.draft = ProviderCatalog.defaultASRProfile(for: initialVendor)
            self.selectedVendor = initialVendor
            self.showAdvanced = initialVendor == .custom
            self.useCustomModelInput = initialVendor == .custom
        } else {
            self.draft = profile
            self.selectedVendor = initialVendor
            self.showAdvanced = initialVendor == .custom
                || (initialVendor == .volcengine && profile.doubaoAuthMode == .appAndAccessToken)
            let meta = ProviderCatalog.meta(for: initialVendor)
            if initialVendor == .volcengine {
                self.useCustomModelInput = !profile.doubaoResourceId.isEmpty
                    && !meta.recommendedModels.contains { $0.modelID == profile.doubaoResourceId }
            } else {
                self.useCustomModelInput = initialVendor == .custom
                    || (!profile.model.isEmpty && !meta.recommendedModels.contains { $0.modelID == profile.model })
            }
        }
        self.vendorDrafts[self.selectedVendor] = self.draft
    }

    func selectDoubaoResourceTag(_ tag: String) {
        testResult = ""
        if tag == customModelTag {
            useCustomModelInput = true
        } else {
            useCustomModelInput = false
            draft.doubaoResourceId = tag
            switch tag {
            case "volc.seedasr.sauc.duration":
                draft.name = "豆包流式语音识别 2.0"
            case "volc.bigasr.sauc.duration":
                draft.name = "豆包流式语音识别 1.0"
            default:
                draft.name = tag
            }
        }
    }

    func selectVendor(_ vendor: ASRVendor, isNew: Bool) {
        guard selectedVendor != vendor else { return }
        vendorDrafts[selectedVendor] = draft

        let currentEnabled = draft.enabled
        selectedVendor = vendor
        fetchedModels = []
        fetchStatus = ""
        testResult = ""
        credentialReuseMessage = ""

        if let cached = vendorDrafts[vendor] {
            draft = cached
        } else {
            var nextDraft = ProviderCatalog.defaultASRProfile(for: vendor)
            if !isNew {
                nextDraft.id = originalID
                nextDraft.enabled = currentEnabled
            }
            let reusable = existingProfiles.first { existing in
                existing.id != originalID
                    && ModelCapabilities.credentialScope(asrVendor: existing.vendor) == ModelCapabilities.credentialScope(asrVendor: vendor)
                    && existing.hasValidCredentials
            }
            if let reusable {
                nextDraft = CredentialReuseHelper.prefillASR(nextDraft, from: reusable)
                credentialReuseMessage = "已复用同厂商凭据与接口地址"
            }
            draft = nextDraft
            vendorDrafts[vendor] = nextDraft
        }

        let meta = ProviderCatalog.meta(for: vendor)
        showAdvanced = vendor == .custom
            || (vendor == .volcengine && draft.doubaoAuthMode == .appAndAccessToken)
        if vendor == .volcengine {
            useCustomModelInput = !draft.doubaoResourceId.isEmpty
                && !meta.recommendedModels.contains { $0.modelID == draft.doubaoResourceId }
        } else {
            useCustomModelInput = vendor == .custom
                || (!draft.model.isEmpty && !meta.recommendedModels.contains { $0.modelID == draft.model })
        }
    }

    func selectModelTag(_ tag: String) {
        testResult = ""
        if tag == customModelTag {
            useCustomModelInput = true
        } else {
            useCustomModelInput = false
            draft.model = tag
            let meta = ProviderCatalog.meta(for: selectedVendor)
            if let matched = meta.recommendedModels.first(where: { $0.modelID == tag }) {
                draft.name = matched.displayName
            } else {
                draft.name = tag
            }
        }
    }

    func fetchModels() {
        let baseURL = draft.baseURL
        let apiKey = draft.apiKey
        isFetching = true
        fetchStatus = ""
        Task {
            do {
                let ids = try await LLMCorrector.fetchAvailableModels(baseURL: baseURL, apiKey: apiKey)
                await MainActor.run {
                    self.fetchedModels = ids
                    self.isFetching = false
                    self.fetchStatus = ids.isEmpty ? "接口未返回可用模型" : "已拉取 \(ids.count) 个模型"
                }
            } catch {
                await MainActor.run {
                    self.isFetching = false
                    self.fetchStatus = "拉取失败：\(error.localizedDescription)"
                }
            }
        }
    }
}

public struct ASRProfileEditorSheet: View {
    @StateObject private var editor: ASREditorModel
    var isNew: Bool
    var onSave: (ASRProfile) -> Void
    var onCancel: () -> Void

    public init(
        profile: ASRProfile,
        isNew: Bool,
        onSave: @escaping (ASRProfile) -> Void,
        onCancel: @escaping () -> Void,
        existingProfiles: [ASRProfile] = []
    ) {
        self._editor = StateObject(wrappedValue: ASREditorModel(profile: profile, isNew: isNew, existingProfiles: existingProfiles))
        self.isNew = isNew
        self.onSave = onSave
        self.onCancel = onCancel
    }

    public var body: some View {
        let meta = ProviderCatalog.meta(for: editor.selectedVendor)

        VStack(spacing: 0) {
            HStack {
                Text(isNew ? "添加听写模型" : "编辑听写模型")
                    .font(.headline)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            HStack(spacing: 0) {
                List(selection: Binding<ASRVendor?>(
                    get: { editor.selectedVendor },
                    set: { newValue in
                        if let vendor = newValue {
                            editor.selectVendor(vendor, isNew: isNew)
                        }
                    }
                )) {
                    ForEach(ProviderCatalog.groupedASRVendors(), id: \.group.id) { section in
                        Section(section.group.rawValue) {
                            ForEach(section.items) { item in
                                Label(item.shortBadge, systemImage: item.sfSymbol)
                                    .tag(item.vendor)
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
                .frame(width: 176)

                Divider()

                Form {
                    Section {
                        if editor.selectedVendor == .custom {
                            Picker("接入协议", selection: $editor.draft.kind) {
                                Text("Whisper 兼容 (/audio/transcriptions)").tag(ASRProviderKind.openAIWhisper)
                                Text("多模态音频 (Chat Audio)").tag(ASRProviderKind.bailianMultimodal)
                            }
                            TextField("Base URL", text: $editor.draft.baseURL, prompt: Text("https://..."))
                        }

                        if editor.draft.kind == .doubaoStreaming {
                            if editor.draft.doubaoAuthMode == .apiKey {
                                SecureField("API Key", text: $editor.draft.doubaoApiKey, prompt: Text("粘贴火山引擎豆包语音 API Key"))
                                    .id("asr-doubao-key-\(editor.selectedVendor.rawValue)")
                            } else {
                                TextField("App ID", text: $editor.draft.doubaoAppId, prompt: Text("如：1234567890"))
                                    .id("asr-doubao-appid-\(editor.selectedVendor.rawValue)")
                                SecureField("Access Token", text: $editor.draft.doubaoAccessToken, prompt: Text("旧版 32 位 Token"))
                                    .id("asr-doubao-token-\(editor.selectedVendor.rawValue)")
                            }

                            LabeledContent("模型") {
                                let doubaoOptions = meta.recommendedModels
                                let selectedTag: String = {
                                    if editor.useCustomModelInput {
                                        return customModelTag
                                    }
                                    if doubaoOptions.contains(where: { $0.modelID == editor.draft.doubaoResourceId }) {
                                        return editor.draft.doubaoResourceId
                                    }
                                    return editor.draft.doubaoResourceId.isEmpty
                                        ? (doubaoOptions.first?.modelID ?? customModelTag)
                                        : customModelTag
                                }()
                                VStack(alignment: .leading, spacing: 6) {
                                    Picker("", selection: Binding(
                                        get: { selectedTag },
                                        set: { editor.selectDoubaoResourceTag($0) }
                                    )) {
                                        ForEach(Array(doubaoOptions.enumerated()), id: \.element.id) { idx, opt in
                                            let suffix = (idx == 0 && opt.badge != nil) ? "（推荐）" : ""
                                            Text("\(opt.displayName)\(suffix)").tag(opt.modelID)
                                        }
                                        Divider()
                                        Text("自定义 Resource ID…").tag(customModelTag)
                                    }
                                    .labelsHidden()
                                    .frame(maxWidth: .infinity)

                                    if selectedTag == customModelTag {
                                        TextField("输入自定义 Resource ID", text: $editor.draft.doubaoResourceId)
                                            .textFieldStyle(.roundedBorder)
                                    }
                                }
                            }
                        } else {
                            SecureField("API Key", text: $editor.draft.apiKey, prompt: Text("粘贴 API Key"))
                                .id("asr-http-key-\(editor.selectedVendor.rawValue)")

                            LabeledContent("模型") {
                                if editor.draft.kind == .deepseekASR {
                                    Picker("", selection: $editor.draft.model) {
                                        Text("deepseek-asr（推荐）").tag("deepseek-asr")
                                    }
                                    .labelsHidden()
                                    .frame(maxWidth: .infinity)
                                } else {
                                    UnifiedModelPickerRow(
                                        presetModels: meta.recommendedModels,
                                        fetchedModels: editor.fetchedModels,
                                        modelID: $editor.draft.model,
                                        isCustomMode: editor.useCustomModelInput,
                                        onSelectTag: { editor.selectModelTag($0) },
                                        canFetch: !editor.draft.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                            && !editor.draft.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                                        isFetching: editor.isFetching,
                                        fetchStatus: editor.fetchStatus,
                                        onFetch: { editor.fetchModels() }
                                    )
                                }
                            }
                        }

                        HStack(spacing: 10) {
                            Button(editor.testing ? "测试中…" : "测试连接") {
                                runASRTest()
                            }
                            .disabled(editor.testing || !editor.draft.hasValidCredentials)
                            .controlSize(.small)

                            if !editor.testResult.isEmpty {
                                let isOK = editor.testResult.hasPrefix("成功")
                                HStack(spacing: 4) {
                                    Image(systemName: isOK ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                        .font(.caption)
                                        .foregroundStyle(isOK ? Color.green : Color.orange)
                                    Text(editor.testResult)
                                        .font(.caption)
                                        .foregroundStyle(isOK ? .green : .orange)
                                        .lineLimit(2)
                                }
                                .help(editor.testResult)
                            }
                            Spacer()
                        }
                    } header: {
                        Text(meta.title)
                    } footer: {
                        let notes = [meta.hint, editor.credentialReuseMessage].filter { !$0.isEmpty }
                        if !notes.isEmpty {
                            Text(notes.joined(separator: " · "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    Section {
                        DisclosureGroup("高级设置", isExpanded: $editor.showAdvanced) {
                            TextField("显示名称", text: $editor.draft.name, prompt: Text("如：豆包流式 2.0"))

                            if editor.draft.kind == .doubaoStreaming {
                                Picker("鉴权模式", selection: $editor.draft.doubaoAuthMode) {
                                    ForEach(DoubaoAuthMode.allCases) { mode in
                                        Text(mode.displayName).tag(mode)
                                    }
                                }
                                Picker("流式端点", selection: $editor.draft.doubaoEndpoint) {
                                    Text("双向异步流式（推荐）").tag("wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_async")
                                    Text("标准流式").tag("wss://openspeech.bytedance.com/api/v3/sauc/bigmodel")
                                }
                            } else {
                                if editor.selectedVendor != .custom {
                                    TextField("Base URL", text: $editor.draft.baseURL, prompt: Text("https://..."))
                                }
                                LabeledContent("超时时间") {
                                    HStack(spacing: 8) {
                                        Slider(value: $editor.draft.timeoutSeconds, in: 5...30, step: 1)
                                        Text(String(format: "%.0fs", editor.draft.timeoutSeconds))
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                            .frame(width: 28, alignment: .trailing)
                                    }
                                }
                            }
                        }
                    }
                }
                .formStyle(.grouped)
            }

            Divider()

            HStack {
                if !editor.draft.hasValidCredentials {
                    Text("请填写 API 凭据")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("取消") { onCancel() }
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "添加到队列" : "保存修改") {
                    var trimmed = editor.draft
                    trimmed.vendor = editor.selectedVendor
                    trimmed.name = trimmed.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.name.isEmpty {
                        switch trimmed.kind {
                        case .doubaoStreaming:
                            trimmed.name = "豆包流式 2.0"
                        default:
                            trimmed.name = trimmed.model.isEmpty ? meta.shortBadge : trimmed.model
                        }
                    }
                    onSave(trimmed)
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(width: 660, height: 480)
    }

    private func runASRTest() {
        editor.testing = true
        editor.testResult = ""
        var profile = editor.draft
        profile.vendor = editor.selectedVendor
        Task {
            do {
                let ms = try await HTTPASRClient.testConnection(profile: profile)
                await MainActor.run {
                    editor.testResult = "成功（\(ms)ms）"
                    editor.testing = false
                }
            } catch {
                await MainActor.run {
                    editor.testResult = "失败：\(error.localizedDescription)"
                    editor.testing = false
                }
            }
        }
    }
}

// MARK: - Two-Column LLM Catalog & Editor Sheet

@MainActor
private final class LLMEditorModel: ObservableObject {
    @Published var draft: LLMProfile
    @Published var selectedPreset: LLMPreset
    @Published var showAdvanced: Bool
    @Published var useCustomModelInput: Bool
    @Published var fetchedModels: [String] = []
    @Published var isFetching = false
    @Published var fetchStatus = ""
    @Published var testing = false
    @Published var testResult = ""
    @Published var credentialReuseMessage = ""

    private let originalID: UUID
    private var presetDrafts: [LLMPreset: LLMProfile] = [:]

    init(profile: LLMProfile, isNew: Bool) {
        self.originalID = profile.id
        if isNew {
            self.draft = ProviderCatalog.defaultLLMProfile(for: profile.preset)
            self.selectedPreset = profile.preset
            self.showAdvanced = profile.preset == .custom
            self.useCustomModelInput = profile.preset == .custom
        } else {
            self.draft = profile
            self.selectedPreset = profile.preset
            self.showAdvanced = profile.preset == .custom
            let meta = ProviderCatalog.meta(for: profile.preset)
            self.useCustomModelInput = profile.preset == .custom
                || (!profile.model.isEmpty && !meta.recommendedModels.contains { $0.modelID == profile.model })
        }
        self.presetDrafts[self.selectedPreset] = self.draft
    }

    func selectPreset(_ preset: LLMPreset, isNew: Bool) {
        guard selectedPreset != preset else { return }
        presetDrafts[selectedPreset] = draft

        let currentEnabled = draft.enabled
        selectedPreset = preset
        fetchedModels = []
        fetchStatus = ""
        testResult = ""

        if let cached = presetDrafts[preset] {
            draft = cached
        } else {
            var nextDraft = ProviderCatalog.defaultLLMProfile(for: preset)
            if !isNew {
                nextDraft.id = originalID
                nextDraft.enabled = currentEnabled
            }
            draft = nextDraft
            presetDrafts[preset] = nextDraft
        }

        let meta = ProviderCatalog.meta(for: preset)
        showAdvanced = preset == .custom
        useCustomModelInput = preset == .custom
            || (!draft.model.isEmpty && !meta.recommendedModels.contains { $0.modelID == draft.model })
    }

    func selectModelTag(_ tag: String) {
        testResult = ""
        if tag == customModelTag {
            useCustomModelInput = true
        } else {
            useCustomModelInput = false
            draft.model = tag
            let meta = ProviderCatalog.meta(for: selectedPreset)
            if let matched = meta.recommendedModels.first(where: { $0.modelID == tag }) {
                draft.name = matched.displayName
            } else {
                draft.name = tag
            }
        }
    }

    func fetchModels() {
        let baseURL = draft.baseURL
        let apiKey = draft.apiKey
        isFetching = true
        fetchStatus = ""
        Task {
            do {
                let ids = try await LLMCorrector.fetchAvailableModels(
                    baseURL: baseURL,
                    apiKey: apiKey
                )
                await MainActor.run {
                    self.fetchedModels = ids
                    self.isFetching = false
                    self.fetchStatus = ids.isEmpty ? "接口未返回可用模型" : "已拉取 \(ids.count) 个模型"
                }
            } catch {
                await MainActor.run {
                    self.isFetching = false
                    self.fetchStatus = "拉取失败：\(error.localizedDescription)"
                }
            }
        }
    }
}

public struct LLMProfileEditorSheet: View {
    @StateObject private var editor: LLMEditorModel
    var systemPrompt: String
    var isNew: Bool
    var onSave: (LLMProfile) -> Void
    var onCancel: () -> Void

    public init(
        profile: LLMProfile,
        systemPrompt: String,
        isNew: Bool,
        onSave: @escaping (LLMProfile) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self._editor = StateObject(wrappedValue: LLMEditorModel(profile: profile, isNew: isNew))
        self.systemPrompt = systemPrompt
        self.isNew = isNew
        self.onSave = onSave
        self.onCancel = onCancel
    }

    public var body: some View {
        let meta = ProviderCatalog.meta(for: editor.selectedPreset)

        VStack(spacing: 0) {
            HStack {
                Text(isNew ? "添加 AI 处理模型" : "编辑 AI 处理模型")
                    .font(.headline)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            HStack(spacing: 0) {
                List(selection: Binding<LLMPreset?>(
                    get: { editor.selectedPreset },
                    set: { newValue in
                        if let preset = newValue {
                            editor.selectPreset(preset, isNew: isNew)
                        }
                    }
                )) {
                    ForEach(ProviderCatalog.groupedLLMVendors(), id: \.group.id) { section in
                        Section(section.group.rawValue) {
                            ForEach(section.items) { item in
                                Label(item.shortBadge, systemImage: item.sfSymbol)
                                    .tag(item.preset)
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
                .frame(width: 176)

                Divider()

                Form {
                    Section {
                        if editor.selectedPreset == .custom {
                            TextField("Base URL", text: $editor.draft.baseURL, prompt: Text("https://.../v1"))
                        }

                        SecureField("API Key", text: $editor.draft.apiKey, prompt: Text("粘贴 API Key"))
                            .id("llm-key-\(editor.selectedPreset.rawValue)")

                        LabeledContent("模型") {
                            UnifiedModelPickerRow(
                                presetModels: meta.recommendedModels,
                                fetchedModels: editor.fetchedModels,
                                modelID: $editor.draft.model,
                                isCustomMode: editor.useCustomModelInput,
                                onSelectTag: { editor.selectModelTag($0) },
                                canFetch: !editor.draft.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                    && !editor.draft.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                                isFetching: editor.isFetching,
                                fetchStatus: editor.fetchStatus,
                                onFetch: { editor.fetchModels() }
                            )
                        }

                        HStack(spacing: 10) {
                            Button(editor.testing ? "测试中…" : "测试连接") {
                                runTest()
                            }
                            .disabled(editor.testing || !editor.draft.hasValidCredentials)
                            .controlSize(.small)

                            if !editor.testResult.isEmpty {
                                let isOK = editor.testResult.hasPrefix("成功")
                                HStack(spacing: 4) {
                                    Image(systemName: isOK ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                        .font(.caption)
                                        .foregroundStyle(isOK ? Color.green : Color.orange)
                                    Text(editor.testResult)
                                        .font(.caption)
                                        .foregroundStyle(isOK ? .green : .orange)
                                        .lineLimit(2)
                                }
                                .help(editor.testResult)
                            }
                            Spacer()
                        }
                    } header: {
                        Text(meta.title)
                    } footer: {
                        if !meta.hint.isEmpty {
                            Text(meta.hint)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    Section {
                        DisclosureGroup("高级设置", isExpanded: $editor.showAdvanced) {
                            TextField("显示名称", text: $editor.draft.name, prompt: Text("如：Qwen3.8-Flash"))

                            if editor.selectedPreset != .custom {
                                TextField("Base URL", text: $editor.draft.baseURL, prompt: Text("https://.../v1"))
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                Picker("思考策略", selection: $editor.draft.thinkingMode) {
                                    ForEach(LLMThinkingMode.allCases) { mode in
                                        Text(mode.displayName).tag(mode)
                                    }
                                }

                                if editor.draft.thinkingMode == .auto {
                                    let resolved = editor.draft.thinkingMode.resolvedStrategy(
                                        preset: editor.selectedPreset,
                                        model: editor.draft.model,
                                        baseURL: editor.draft.baseURL
                                    )
                                    Text("当前自动适配：\(resolved.shortSummary)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }

                            LabeledContent("超时时间") {
                                HStack(spacing: 8) {
                                    Slider(value: $editor.draft.timeoutSeconds, in: 3...15, step: 1)
                                    Text(String(format: "%.0fs", editor.draft.timeoutSeconds))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .frame(width: 28, alignment: .trailing)
                                }
                            }
                        }
                    }
                }
                .formStyle(.grouped)
            }

            Divider()

            HStack {
                if !editor.draft.hasValidCredentials {
                    Text("请填写 API 凭据")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("取消") { onCancel() }
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "添加到队列" : "保存修改") {
                    var trimmed = editor.draft
                    trimmed.preset = editor.selectedPreset
                    trimmed.name = trimmed.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.name.isEmpty {
                        trimmed.name = trimmed.model.isEmpty ? meta.shortBadge : trimmed.model
                    }
                    onSave(trimmed)
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(width: 660, height: 480)
    }

    private func runTest() {
        editor.testing = true
        editor.testResult = ""
        var profile = editor.draft
        profile.preset = editor.selectedPreset
        let trimmedPrompt = systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let start = Date()
        Task {
            do {
                let corrector = LLMCorrector()
                let result = try await corrector.correctDetailed(
                    text: "呃那个今天我想测试一下语音输入纠错功能。",
                    profile: profile,
                    systemPrompt: trimmedPrompt
                )
                let ms = Int(Date().timeIntervalSince(start) * 1000)
                let statusText: String
                if result.detectedThinking {
                    let isLowStrategy = result.appliedStrategy == .reasoningEffortLow
                    if isLowStrategy {
                        if ms >= 3000 {
                            statusText = "成功（\(ms)ms · 低思考，该模型不可完全关思考）：\(result.text)"
                        } else {
                            statusText = "成功（\(ms)ms · 低思考）：\(result.text)"
                        }
                    } else {
                        statusText = "成功（\(ms)ms · 检测到深度思考，建议切换关思考或极速模型）：\(result.text)"
                    }
                } else if result.didFallbackFromUnsupportedParam {
                    statusText = "成功（\(ms)ms · 已自动兼容参数）：\(result.text)"
                } else {
                    statusText = "成功（\(ms)ms）：\(result.text)"
                }
                await MainActor.run {
                    editor.testResult = statusText
                    editor.testing = false
                }
            } catch {
                await MainActor.run {
                    editor.testResult = "失败：\(error.localizedDescription)"
                    editor.testing = false
                }
            }
        }
    }
}
