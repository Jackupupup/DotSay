import SwiftUI

private let customModelTag = "__dotsay_custom_model__"

// MARK: - Shared Catalog UI Helpers

private struct SidebarGroupHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 2)
    }
}

private struct VendorSidebarRow: View {
    let title: String
    let sfSymbol: String
    let isSelected: Bool
    let isRecommended: Bool
    var customBadge: String? = nil
    var badgeTint: Color = .accentColor
    let action: () -> Void

    var body: some View {
        let badgeLabel = customBadge ?? (isRecommended ? "推荐" : nil)
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: sfSymbol)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .frame(width: 18)

                Text(title)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if let badgeLabel {
                    Text(badgeLabel)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(badgeTint)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule()
                                .fill(badgeTint.opacity(isSelected ? 0.18 : 0.11))
                        )
                        .fixedSize()
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7.5)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .compatibleFocusEffectDisabled()
    }
}

private struct AdvancedToggleButton: View {
    let isExpanded: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Text(isExpanded ? "收起高级设置" : "高级设置")
                    .font(.system(size: 11.5, weight: .medium))
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 9.5, weight: .semibold))
            }
            .foregroundStyle(Color.secondary)
        }
        .buttonStyle(.plain)
        .compatibleFocusEffectDisabled()
    }
}

private extension View {
    @ViewBuilder
    func compatibleFocusEffectDisabled() -> some View {
        if #available(macOS 14.0, *) {
            self.focusEffectDisabled()
        } else {
            self
        }
    }
}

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
                    .font(.system(size: 10.5))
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
        if isNew {
            self.draft = ProviderCatalog.defaultASRProfile(for: profile.vendor)
            self.selectedVendor = profile.vendor
            self.showAdvanced = profile.vendor == .custom
            self.useCustomModelInput = profile.vendor == .custom
        } else {
            self.draft = profile
            self.selectedVendor = profile.vendor
            self.showAdvanced = profile.vendor == .custom
                || (profile.vendor == .volcengine && profile.doubaoAuthMode == .appAndAccessToken)
            let meta = ProviderCatalog.meta(for: profile.vendor)
            if profile.vendor == .volcengine {
                self.useCustomModelInput = !profile.doubaoResourceId.isEmpty
                    && !meta.recommendedModels.contains { $0.modelID == profile.doubaoResourceId }
            } else {
                self.useCustomModelInput = profile.vendor == .custom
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
    @ObservedObject private var localASR = LocalASRManager.shared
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
                Text(isNew ? "添加听写模型（语音转文字）" : "编辑听写模型")
                    .font(.headline)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()
            if !editor.credentialReuseMessage.isEmpty {
                Text(editor.credentialReuseMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
            }

            HStack(spacing: 0) {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(ProviderCatalog.groupedASRVendors(), id: \.group.id) { section in
                            SidebarGroupHeader(title: section.group.rawValue)
                            ForEach(section.items) { item in
                                VendorSidebarRow(
                                    title: item.shortBadge,
                                    sfSymbol: item.sfSymbol,
                                    isSelected: editor.selectedVendor == item.vendor,
                                    isRecommended: item.isRecommended,
                                    customBadge: item.vendor == .local ? "免 Key" : nil,
                                    badgeTint: item.vendor == .local ? .green : .accentColor,
                                    action: {
                                        editor.selectVendor(item.vendor, isNew: isNew)
                                    }
                                )
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 10)
                }
                .frame(width: 184)
                .background(Color(nsColor: .windowBackgroundColor).opacity(0.6))

                Divider()

                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Image(systemName: meta.sfSymbol)
                                    .foregroundStyle(Color.accentColor)
                                Text(meta.title)
                                    .font(.title3.weight(.semibold))
                            }
                            if !meta.hint.isEmpty {
                                Text(meta.hint)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        // Primary configuration card
                        if editor.draft.kind == .localSenseVoice {
                            localModelManagementCard
                        } else {
                            VStack(alignment: .leading, spacing: 12) {
                            if editor.selectedVendor == .custom {
                                labeledRow("接入协议") {
                                    Picker("", selection: $editor.draft.kind) {
                                        Text("Whisper 兼容 (/audio/transcriptions)").tag(ASRProviderKind.openAIWhisper)
                                        Text("多模态音频 (Chat Audio)").tag(ASRProviderKind.bailianMultimodal)
                                    }
                                    .labelsHidden()
                                }
                                labeledRow("Base URL") {
                                    TextField("https://...", text: $editor.draft.baseURL)
                                        .textFieldStyle(.roundedBorder)
                                }
                            }

                            if editor.draft.kind == .doubaoStreaming {
                                if editor.draft.doubaoAuthMode == .apiKey {
                                    labeledRow("API Key") {
                                        SecureField("粘贴火山引擎豆包语音 API Key", text: $editor.draft.doubaoApiKey)
                                            .textFieldStyle(.roundedBorder)
                                            .id("asr-doubao-key-\(editor.selectedVendor.rawValue)")
                                    }
                                } else {
                                    labeledRow("App ID") {
                                        TextField("如：1234567890", text: $editor.draft.doubaoAppId)
                                            .textFieldStyle(.roundedBorder)
                                            .id("asr-doubao-appid-\(editor.selectedVendor.rawValue)")
                                    }
                                    labeledRow("Access Token") {
                                        SecureField("旧版 32 位 Token", text: $editor.draft.doubaoAccessToken)
                                            .textFieldStyle(.roundedBorder)
                                            .id("asr-doubao-token-\(editor.selectedVendor.rawValue)")
                                    }
                                }
                                labeledRow("模型") {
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
                                            TextField("输入自定义 Resource ID（如 volc.seedasr.sauc.duration）", text: $editor.draft.doubaoResourceId)
                                                .textFieldStyle(.roundedBorder)
                                        }
                                    }
                                }
                            } else {
                                labeledRow("API Key") {
                                    SecureField("粘贴 API Key", text: $editor.draft.apiKey)
                                        .textFieldStyle(.roundedBorder)
                                        .id("asr-http-key-\(editor.selectedVendor.rawValue)")
                                }
                                labeledRow("模型") {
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
                                            .font(.system(size: 11))
                                            .foregroundStyle(isOK ? Color.green : Color.orange)
                                        Text(editor.testResult)
                                            .font(.caption)
                                            .foregroundStyle(isOK ? .green : .orange)
                                            .lineLimit(3)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    .help(editor.testResult)
                                }

                                Spacer()
                                AdvancedToggleButton(isExpanded: editor.showAdvanced) {
                                    withAnimation(.easeInOut(duration: 0.18)) {
                                        editor.showAdvanced.toggle()
                                    }
                                }
                            }
                            }
                            .padding(14)
                            .background(
                                RoundedRectangle(cornerRadius: 10)
                                    .fill(Color(nsColor: .controlBackgroundColor))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(Color.secondary.opacity(0.16), lineWidth: 1)
                            )
                        }

                        if editor.showAdvanced {
                            VStack(alignment: .leading, spacing: 10) {
                                labeledRow("显示名称") {
                                    TextField(
                                        editor.draft.kind == .localSenseVoice ? "如：SenseVoice Small（本地）" : "如：豆包流式 2.0",
                                        text: $editor.draft.name
                                    )
                                    .textFieldStyle(.roundedBorder)
                                }

                                if editor.draft.kind == .localSenseVoice {
                                    labeledRow("识别语言") {
                                        Picker("", selection: $editor.draft.localLanguage) {
                                            ForEach(LocalASRLanguage.allCases) { lang in
                                                Text(lang.displayName).tag(lang.rawValue)
                                            }
                                        }
                                        .labelsHidden()
                                    }
                                } else if editor.draft.kind == .doubaoStreaming {
                                    labeledRow("鉴权模式") {
                                        Picker("", selection: $editor.draft.doubaoAuthMode) {
                                            ForEach(DoubaoAuthMode.allCases) { mode in
                                                Text(mode.displayName).tag(mode)
                                            }
                                        }
                                        .labelsHidden()
                                    }
                                    labeledRow("流式端点") {
                                        Picker("", selection: $editor.draft.doubaoEndpoint) {
                                            Text("双向异步流式（推荐）").tag("wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_async")
                                            Text("标准流式").tag("wss://openspeech.bytedance.com/api/v3/sauc/bigmodel")
                                        }
                                        .labelsHidden()
                                    }
                                } else {
                                    if editor.selectedVendor != .custom {
                                        labeledRow("Base URL") {
                                            TextField("https://...", text: $editor.draft.baseURL)
                                                .textFieldStyle(.roundedBorder)
                                        }
                                    }
                                    labeledRow("超时时间") {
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
                            .padding(12)
                            .background(
                                RoundedRectangle(cornerRadius: 10)
                                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.65))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(Color.secondary.opacity(0.14), lineWidth: 1)
                            )
                            .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    }
                    .padding(16)
                }
            }

            Divider()

            HStack {
                HStack(spacing: 5) {
                    if editor.draft.kind == .localSenseVoice {
                        Circle()
                            .fill(localASR.installState.isReady ? Color.green : Color.orange)
                            .frame(width: 7, height: 7)
                        Text(localFooterStatusText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Circle()
                            .fill(editor.draft.hasValidCredentials ? Color.green : Color.orange)
                            .frame(width: 7, height: 7)
                        Text(editor.draft.hasValidCredentials ? "凭据已填写" : "请填写 API 凭据后再保存")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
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
                        case .localSenseVoice:
                            trimmed.name = "SenseVoice Small（本地）"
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
            .padding(.vertical, 11)
        }
        .frame(width: 670, height: 470)
        .onAppear {
            localASR.refreshInstallState()
        }
    }

    private var localFooterStatusText: String {
        switch localASR.installState {
        case .ready:
            return "本地模型已就绪，免 API 凭据"
        case .downloading, .verifying:
            return "正在准备本地模型…"
        case .notInstalled, .failed:
            return "请先下载本地模型，或加入队列后在设置中下载"
        }
    }

    private var localModelManagementCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("SenseVoice Small (int8)")
                    .font(.system(size: 13.5, weight: .semibold))
                Text("支持中/英/粤/日/韩自动识别与标点 · 下载约 168 MB（含 sherpa-onnx 推理引擎，仅保存在本机）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            switch localASR.installState {
            case .notInstalled:
                HStack(spacing: 10) {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 8, height: 8)
                    Text("尚未下载到本地")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("下载模型（约 168 MB）") {
                        localASR.startDownload()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

            case .downloading(let stage, let progress, let received, let total):
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(stage)
                            .font(.caption.weight(.medium))
                        Spacer()
                        Text(formatByteProgress(received: received, total: total))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Button("取消") {
                            localASR.cancelDownload()
                        }
                        .controlSize(.small)
                    }
                    if let progress {
                        ProgressView(value: progress)
                            .progressViewStyle(.linear)
                    } else {
                        ProgressView()
                            .progressViewStyle(.linear)
                    }
                }

            case .verifying(let stage):
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(stage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }

            case .ready(let diskBytes):
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(Color.green)
                            .frame(width: 8, height: 8)
                        Text("已下载就绪（占用 \(ByteCountFormatter.string(fromByteCount: diskBytes, countStyle: .file))）")
                            .font(.caption)
                            .foregroundStyle(.primary)
                        Spacer()
                        Button("删除本地文件") {
                            editor.testResult = ""
                            localASR.deleteInstalledFiles()
                        }
                        .controlSize(.small)
                        .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 10) {
                        Button(editor.testing ? "测试中…" : "测试识别") {
                            runASRTest()
                        }
                        .disabled(editor.testing)
                        .controlSize(.small)

                        if !editor.testResult.isEmpty {
                            let isOK = editor.testResult.hasPrefix("成功")
                            HStack(spacing: 4) {
                                Image(systemName: isOK ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(isOK ? Color.green : Color.orange)
                                Text(editor.testResult)
                                    .font(.caption)
                                    .foregroundStyle(isOK ? .green : .orange)
                                    .lineLimit(3)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .help(editor.testResult)
                        }

                        Spacer()
                    }
                }

            case .failed(let message):
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.orange)
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack {
                        Spacer()
                        Button("重试下载") {
                            localASR.startDownload()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
            }

            HStack {
                Spacer()
                AdvancedToggleButton(isExpanded: editor.showAdvanced) {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        editor.showAdvanced.toggle()
                    }
                }
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.secondary.opacity(0.16), lineWidth: 1)
        )
    }

    private func formatByteProgress(received: Int64, total: Int64?) -> String {
        let got = ByteCountFormatter.string(fromByteCount: received, countStyle: .file)
        if let total, total > 0 {
            let sum = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
            return "\(got) / \(sum)"
        }
        return got
    }

    private func labeledRow<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(width: 78, alignment: .trailing)
            content()
        }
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
                Text(isNew ? "添加 AI 处理模型（纠错润色）" : "编辑 AI 处理模型")
                    .font(.headline)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            HStack(spacing: 0) {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(ProviderCatalog.groupedLLMVendors(), id: \.group.id) { section in
                            SidebarGroupHeader(title: section.group.rawValue)
                            ForEach(section.items) { item in
                                VendorSidebarRow(
                                    title: item.shortBadge,
                                    sfSymbol: item.sfSymbol,
                                    isSelected: editor.selectedPreset == item.preset,
                                    isRecommended: item.isRecommended,
                                    action: {
                                        editor.selectPreset(item.preset, isNew: isNew)
                                    }
                                )
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 10)
                }
                .frame(width: 184)
                .background(Color(nsColor: .windowBackgroundColor).opacity(0.6))

                Divider()

                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Image(systemName: meta.sfSymbol)
                                    .foregroundStyle(Color.accentColor)
                                Text(meta.title)
                                    .font(.title3.weight(.semibold))
                            }
                            if !meta.hint.isEmpty {
                                Text(meta.hint)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        // Unified 2-row primary card
                        VStack(alignment: .leading, spacing: 12) {
                            if editor.selectedPreset == .custom {
                                labeledRow("Base URL") {
                                    TextField("https://.../v1", text: $editor.draft.baseURL)
                                        .textFieldStyle(.roundedBorder)
                                }
                            }

                            labeledRow("API Key") {
                                SecureField("粘贴 API Key", text: $editor.draft.apiKey)
                                    .textFieldStyle(.roundedBorder)
                                    .id("llm-key-\(editor.selectedPreset.rawValue)")
                            }

                            labeledRow("模型") {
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
                                            .font(.system(size: 11))
                                            .foregroundStyle(isOK ? Color.green : Color.orange)
                                        Text(editor.testResult)
                                            .font(.caption)
                                            .foregroundStyle(isOK ? .green : .orange)
                                            .lineLimit(3)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    .help(editor.testResult)
                                }

                                Spacer()

                                AdvancedToggleButton(isExpanded: editor.showAdvanced) {
                                    withAnimation(.easeInOut(duration: 0.18)) {
                                        editor.showAdvanced.toggle()
                                    }
                                }
                            }
                        }
                        .padding(14)
                        .background(
                            RoundedRectangle(cornerRadius: 10)
                                .fill(Color(nsColor: .controlBackgroundColor))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(Color.secondary.opacity(0.16), lineWidth: 1)
                        )

                        if editor.showAdvanced {
                            VStack(alignment: .leading, spacing: 10) {
                                labeledRow("显示名称") {
                                    TextField("如：Qwen3.8-Flash", text: $editor.draft.name)
                                        .textFieldStyle(.roundedBorder)
                                }
                                if editor.selectedPreset != .custom {
                                    labeledRow("Base URL") {
                                        TextField("https://.../v1", text: $editor.draft.baseURL)
                                            .textFieldStyle(.roundedBorder)
                                    }
                                }
                                labeledRow("思考策略") {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Picker("", selection: $editor.draft.thinkingMode) {
                                            ForEach(LLMThinkingMode.allCases) { mode in
                                                Text(mode.displayName).tag(mode)
                                            }
                                        }
                                        .labelsHidden()

                                        if editor.draft.thinkingMode == .auto {
                                            let resolved = editor.draft.thinkingMode.resolvedStrategy(
                                                preset: editor.selectedPreset,
                                                model: editor.draft.model,
                                                baseURL: editor.draft.baseURL
                                            )
                                            Text("当前自动适配：\(resolved.shortSummary)")
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                labeledRow("超时时间") {
                                    HStack(spacing: 8) {
                                        Slider(value: $editor.draft.timeoutSeconds, in: 3...15, step: 1)
                                        Text(String(format: "%.0fs", editor.draft.timeoutSeconds))
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                            .frame(width: 28, alignment: .trailing)
                                    }
                                }
                            }
                            .padding(12)
                            .background(
                                RoundedRectangle(cornerRadius: 10)
                                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.65))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(Color.secondary.opacity(0.14), lineWidth: 1)
                            )
                            .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    }
                    .padding(16)
                }
            }

            Divider()

            HStack {
                HStack(spacing: 5) {
                    Circle()
                        .fill(editor.draft.hasValidCredentials ? Color.green : Color.orange)
                        .frame(width: 7, height: 7)
                    Text(editor.draft.hasValidCredentials ? "凭据已填写" : "请填写 API 凭据后再保存")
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
            .padding(.vertical, 11)
        }
        .frame(width: 680, height: 500)
    }

    private func labeledRow<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(width: 78, alignment: .trailing)
            content()
        }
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
