import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers

private struct ASREditRequest: Identifiable {
    let id = UUID()
    let profile: ASRProfile
    let isNew: Bool
}

private struct LLMEditRequest: Identifiable {
    let id = UUID()
    let profile: LLMProfile
    let isNew: Bool
}

@MainActor
private final class SettingsViewModel: ObservableObject {
    @Published var micGranted = PermissionManager.microphoneGranted
    @Published var axGranted = PermissionManager.accessibilityGranted
    @Published var inputGranted = PermissionManager.inputMonitoringGranted
    @Published var tapMode: GlobalInputMonitor.TapMode = .stopped
    @Published var editingASR: ASREditRequest?
    @Published var editingLLM: LLMEditRequest?
    @Published var inputDevices: [AudioInputDevice] = []
    @Published var newRuleSource: String = ""
    @Published var newRuleTarget: String = ""
    @Published var draggingASRID: UUID?
    @Published var draggingLLMID: UUID?
    @Published var historySearchQuery: String = ""
    @Published var expandedHistoryIDs: Set<UUID> = []
    @Published var copiedHistoryID: UUID?
    @Published var copiedVersionInfo: Bool = false

    private var copiedResetTask: Task<Void, Never>?
    private var copiedVersionResetTask: Task<Void, Never>?

    func clearDragging() {
        draggingASRID = nil
        draggingLLMID = nil
    }

    func markCopied(id: UUID) {
        copiedHistoryID = id
        copiedResetTask?.cancel()
        copiedResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard let self = self, !Task.isCancelled else { return }
            if self.copiedHistoryID == id {
                self.copiedHistoryID = nil
            }
        }
    }

    func markVersionCopied() {
        copiedVersionInfo = true
        copiedVersionResetTask?.cancel()
        copiedVersionResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_400_000_000)
            guard let self = self, !Task.isCancelled else { return }
            self.copiedVersionInfo = false
        }
    }
}

private struct ModelReorderDropDelegate: DropDelegate {
    let targetID: UUID
    let getDraggingID: () -> UUID?
    let clearDragging: () -> Void
    let move: (_ fromID: UUID, _ toID: UUID) -> Void

    func dropEntered(info: DropInfo) {
        guard let draggingID = getDraggingID(), draggingID != targetID else { return }
        withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
            move(draggingID, targetID)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        clearDragging()
        return true
    }
}

public struct SettingsView: View {
    @ObservedObject var store: ConfigStore
    @ObservedObject var historyStore: HistoryStore
    @ObservedObject var tabRouter: SettingsTabRouter
    @ObservedObject var updateChecker: UpdateChecker
    @ObservedObject var appUpdater: AppUpdater
    var onCapturingShortcutChanged: (Bool) -> Void
    var onStartCapturingMouseButton: (@escaping (MouseTriggerButton) -> Void) -> Void
    var onStopCapturingMouseButton: () -> Void
    var onRestartInputMonitor: () -> Void
    var onOpenOnboarding: () -> Void
    var onOpenUpdateWindow: () -> Void
    var onStartInAppUpdate: (AppReleaseInfo) -> Void
    var inputMonitorMode: () -> GlobalInputMonitor.TapMode

    @StateObject private var vm = SettingsViewModel()
    @ObservedObject private var launchAtLogin = LaunchAtLoginManager.shared
    private let permissionRefreshTimer = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    @MainActor
    public init(
        store: ConfigStore,
        historyStore: HistoryStore,
        tabRouter: SettingsTabRouter,
        updateChecker: UpdateChecker? = nil,
        appUpdater: AppUpdater? = nil,
        onCapturingShortcutChanged: @escaping (Bool) -> Void,
        onStartCapturingMouseButton: @escaping (@escaping (MouseTriggerButton) -> Void) -> Void = { _ in },
        onStopCapturingMouseButton: @escaping () -> Void = {},
        onRestartInputMonitor: @escaping () -> Void,
        onOpenOnboarding: @escaping () -> Void = {},
        onOpenUpdateWindow: @escaping () -> Void = {},
        onStartInAppUpdate: @escaping (AppReleaseInfo) -> Void = { _ in },
        inputMonitorMode: @escaping () -> GlobalInputMonitor.TapMode
    ) {
        self.store = store
        self.historyStore = historyStore
        self.tabRouter = tabRouter
        self.updateChecker = updateChecker ?? .shared
        self.appUpdater = appUpdater ?? .shared
        self.onCapturingShortcutChanged = onCapturingShortcutChanged
        self.onStartCapturingMouseButton = onStartCapturingMouseButton
        self.onStopCapturingMouseButton = onStopCapturingMouseButton
        self.onRestartInputMonitor = onRestartInputMonitor
        self.onOpenOnboarding = onOpenOnboarding
        self.onOpenUpdateWindow = onOpenUpdateWindow
        self.onStartInAppUpdate = onStartInAppUpdate
        self.inputMonitorMode = inputMonitorMode
    }

    private var hasMissingPermission: Bool {
        !vm.micGranted || !vm.inputGranted || !vm.axGranted
    }

    public var body: some View {
        VStack(spacing: 0) {
            settingsTopBar
            Divider()
            Group {
                switch tabRouter.selectedTab {
                case .models:
                    modelsTab
                case .history:
                    historyTab
                case .dictionary:
                    dictionaryTab
                case .triggers:
                    triggersTab
                case .general:
                    generalTab
                case .about:
                    aboutTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 660, height: 560)
        .onAppear {
            refreshPermissions()
        }
        .onReceive(permissionRefreshTimer) { _ in
            refreshPermissions()
        }
        .sheet(item: $vm.editingASR) { req in
            ASRProfileEditorSheet(
                profile: req.profile,
                isNew: req.isNew,
                onSave: { saved in
                    store.update { cfg in
                        if req.isNew && saved.hasValidCredentials {
                            cfg.asrProfiles.removeAll { !$0.hasValidCredentials && $0.id != saved.id }
                        }
                        if let idx = cfg.asrProfiles.firstIndex(where: { $0.id == saved.id }) {
                            cfg.asrProfiles[idx] = saved
                        } else {
                            cfg.asrProfiles.append(saved)
                        }
                    }
                    vm.editingASR = nil
                },
                onCancel: { vm.editingASR = nil }
            )
        }
        .sheet(item: $vm.editingLLM) { req in
            LLMProfileEditorSheet(
                profile: req.profile,
                systemPrompt: store.config.llmPipeline.systemPrompt,
                isNew: req.isNew,
                onSave: { saved in
                    store.update { cfg in
                        if req.isNew && saved.hasValidCredentials {
                            cfg.llmPipeline.profiles.removeAll { !$0.hasValidCredentials && $0.id != saved.id }
                        }
                        if let idx = cfg.llmPipeline.profiles.firstIndex(where: { $0.id == saved.id }) {
                            cfg.llmPipeline.profiles[idx] = saved
                        } else {
                            cfg.llmPipeline.profiles.append(saved)
                        }
                    }
                    vm.editingLLM = nil
                },
                onCancel: { vm.editingLLM = nil }
            )
        }
    }

    // MARK: - Top Tab Bar (macOS Preferences Style)

    private var settingsTopBar: some View {
        HStack(spacing: 6) {
            ForEach(SettingsTab.allCases) { tab in
                let isSelected = tabRouter.selectedTab == tab
                Button {
                    tabRouter.selectedTab = tab
                } label: {
                    VStack(spacing: 4) {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: tab.sfSymbol)
                                .font(.system(size: 15.5, weight: isSelected ? .semibold : .regular))
                                .frame(height: 18)

                            if tab == .general && hasMissingPermission {
                                Circle()
                                    .fill(Color.orange)
                                    .frame(width: 6, height: 6)
                                    .offset(x: 6, y: -1)
                            } else if tab == .about && updateChecker.availableRelease != nil {
                                Circle()
                                    .fill(Color.accentColor)
                                    .frame(width: 6, height: 6)
                                    .offset(x: 6, y: -1)
                            }
                        }

                        Text(tab.title)
                            .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                    }
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .frame(width: 74, height: 48)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(isSelected ? Color.accentColor.opacity(0.12) : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .settingsFocusEffectDisabled()
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - Home Tab: Priority-ordered Models

    private var modelsTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                asrSection
                Divider()
                llmSection
            }
            .padding(18)
        }
    }

    private func sectionRoleBadge(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color.secondary.opacity(0.12))
            )
    }

    private var asrSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("听写模型（语音转文字）")
                            .font(.headline)
                        sectionRoleBadge("必选")
                    }
                    Text(store.config.asrProfiles.count > 1 ? "按从上到下顺序调用，失败自动顺延" : "将语音转为文字，至少启用一个有效模型")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    vm.editingASR = ASREditRequest(profile: .doubaoDefault(), isNew: true)
                } label: {
                    Label("添加听写模型", systemImage: "plus")
                }
                .controlSize(.small)
            }

            if store.config.asrProfiles.isEmpty {
                emptyCard(text: "尚未添加听写模型，请点击右上角「添加听写模型」。")
            } else {
                let isReorderable = store.config.asrProfiles.count > 1
                VStack(spacing: 8) {
                    ForEach(store.config.asrProfiles) { profile in
                        let card = modelRowCard(
                            vendorBadge: profile.vendor.shortBadge,
                            name: profile.name,
                            subtitle: profile.summarySubtitle,
                            enabled: profile.enabled,
                            ready: profile.hasValidCredentials,
                            isReorderable: isReorderable,
                            isDragging: vm.draggingASRID == profile.id,
                            onToggle: { isOn in
                                store.update { cfg in
                                    if let idx = cfg.asrProfiles.firstIndex(where: { $0.id == profile.id }) {
                                        cfg.asrProfiles[idx].enabled = isOn
                                    }
                                }
                            },
                            onEdit: {
                                vm.editingASR = ASREditRequest(profile: profile, isNew: false)
                            },
                            onDelete: {
                                store.update { cfg in
                                    cfg.asrProfiles.removeAll { $0.id == profile.id }
                                }
                            }
                        )
                        if isReorderable {
                            card
                                .onDrag {
                                    vm.draggingASRID = profile.id
                                    return NSItemProvider(object: profile.id.uuidString as NSString)
                                }
                                .onDrop(
                                    of: [.text],
                                    delegate: ModelReorderDropDelegate(
                                        targetID: profile.id,
                                        getDraggingID: { vm.draggingASRID },
                                        clearDragging: { vm.clearDragging() },
                                        move: { fromID, toID in
                                            store.update { cfg in
                                                guard let fromIndex = cfg.asrProfiles.firstIndex(where: { $0.id == fromID }),
                                                      let toIndex = cfg.asrProfiles.firstIndex(where: { $0.id == toID }),
                                                      fromIndex != toIndex else { return }
                                                cfg.asrProfiles.move(
                                                    fromOffsets: IndexSet(integer: fromIndex),
                                                    toOffset: toIndex > fromIndex ? toIndex + 1 : toIndex
                                                )
                                            }
                                        }
                                    )
                                )
                        } else {
                            card
                        }
                    }
                }
                .onHover { hovering in
                    if hovering && NSEvent.pressedMouseButtons == 0 {
                        vm.clearDragging()
                    }
                }
            }
        }
    }

    private var llmSectionSubtitle: String {
        if !store.config.llmPipeline.hasEffectivePrompt {
            return "提示词为空，当前直接输出原始听写文本，不调用 AI 修改"
        }
        if !store.config.llmPipeline.enabled {
            return "已关闭，当前直接输出原始听写文本"
        }
        if store.config.llmPipeline.profiles.count > 1 {
            return "按从上到下顺序调用，失败自动保留原文"
        }
        return "将按下方提示词处理听写结果，失败自动保留原文"
    }

    private var llmSection: some View {
        let hasPrompt = store.config.llmPipeline.hasEffectivePrompt
        let isAIActive = store.config.llmPipeline.enabled && hasPrompt

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("AI 处理模型")
                            .font(.headline)
                        sectionRoleBadge("可选")
                    }
                    Text(llmSectionSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                HStack(spacing: 10) {
                    Button {
                        vm.editingLLM = LLMEditRequest(profile: .bailianDefault(), isNew: true)
                    } label: {
                        Label("添加 AI 模型", systemImage: "plus")
                    }
                    .controlSize(.small)

                    Toggle("", isOn: Binding(
                        get: { store.config.llmPipeline.enabled && store.config.llmPipeline.hasEffectivePrompt },
                        set: { newValue in
                            store.update { $0.llmPipeline.enabled = newValue }
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(!hasPrompt)
                    .help(hasPrompt ? "开启或关闭 AI 后处理" : "提示词为空时自动停用 AI 处理，填写提示词后可开启")
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                Group {
                    if store.config.llmPipeline.profiles.isEmpty {
                        emptyCard(text: "尚未添加 AI 处理模型，当前将直接输出原始听写文本。")
                    } else {
                        let isReorderable = store.config.llmPipeline.profiles.count > 1
                        VStack(spacing: 8) {
                            ForEach(store.config.llmPipeline.profiles) { profile in
                                let card = modelRowCard(
                                    vendorBadge: profile.preset.shortBadge,
                                    name: profile.name,
                                    subtitle: profile.summarySubtitle,
                                    enabled: profile.enabled,
                                    ready: profile.hasValidCredentials,
                                    isReorderable: isReorderable,
                                    isDragging: vm.draggingLLMID == profile.id,
                                    onToggle: { isOn in
                                        store.update { cfg in
                                            if let idx = cfg.llmPipeline.profiles.firstIndex(where: { $0.id == profile.id }) {
                                                cfg.llmPipeline.profiles[idx].enabled = isOn
                                            }
                                        }
                                    },
                                    onEdit: {
                                        vm.editingLLM = LLMEditRequest(profile: profile, isNew: false)
                                    },
                                    onDelete: {
                                        store.update { cfg in
                                            cfg.llmPipeline.profiles.removeAll { $0.id == profile.id }
                                        }
                                    }
                                )
                                if isReorderable {
                                    card
                                        .onDrag {
                                            vm.draggingLLMID = profile.id
                                            return NSItemProvider(object: profile.id.uuidString as NSString)
                                        }
                                        .onDrop(
                                            of: [.text],
                                            delegate: ModelReorderDropDelegate(
                                                targetID: profile.id,
                                                getDraggingID: { vm.draggingLLMID },
                                                clearDragging: { vm.clearDragging() },
                                                move: { fromID, toID in
                                                    store.update { cfg in
                                                        guard let fromIndex = cfg.llmPipeline.profiles.firstIndex(where: { $0.id == fromID }),
                                                              let toIndex = cfg.llmPipeline.profiles.firstIndex(where: { $0.id == toID }),
                                                              fromIndex != toIndex else { return }
                                                        cfg.llmPipeline.profiles.move(
                                                            fromOffsets: IndexSet(integer: fromIndex),
                                                            toOffset: toIndex > fromIndex ? toIndex + 1 : toIndex
                                                        )
                                                    }
                                                }
                                            )
                                        )
                                } else {
                                    card
                                }
                            }
                        }
                        .onHover { hovering in
                            if hovering && NSEvent.pressedMouseButtons == 0 {
                                vm.clearDragging()
                            }
                        }
                    }
                }
                .opacity(isAIActive ? 1.0 : 0.52)

                promptSection
                    .opacity(hasPrompt && !store.config.llmPipeline.enabled ? 0.65 : 1.0)
            }
        }
    }

    private var promptStatusBadgeText: String {
        if !store.config.llmPipeline.hasEffectivePrompt {
            return "已清空 · 原样输出"
        }
        if LLMConfig.isBuiltInConservativePrompt(store.config.llmPipeline.systemPrompt) {
            return "默认"
        }
        return "已自定义"
    }

    private var promptSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("全局 AI 提示词")
                    .font(.subheadline.weight(.semibold))
                sectionRoleBadge(promptStatusBadgeText)
                Spacer()
            }

            ZStack(alignment: .topLeading) {
                TextEditor(text: binding(\.llmPipeline.systemPrompt))
                    .font(.system(size: 11.5))
                    .frame(height: 88)
                    .padding(2)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.secondary.opacity(0.22), lineWidth: 1)
                    )

                if store.config.llmPipeline.systemPrompt.isEmpty {
                    Text("留空则自动停用 AI 处理并逐字保留听写原文；输入提示词后将按要求处理文本。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .allowsHitTesting(false)
                }
            }

            HStack(spacing: 8) {
                Text("清空后将停用 AI 处理，原样输出听写原文")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("清空") {
                    store.update { $0.llmPipeline.systemPrompt = "" }
                }
                .controlSize(.small)
                .disabled(!store.config.llmPipeline.hasEffectivePrompt)

                Button("恢复默认") {
                    store.update { $0.llmPipeline.systemPrompt = LLMConfig.defaultSystemPrompt }
                }
                .controlSize(.small)
                .disabled(store.config.llmPipeline.systemPrompt == LLMConfig.defaultSystemPrompt)
            }
        }
    }

    private func modelRowCard(
        vendorBadge: String,
        name: String,
        subtitle: String,
        enabled: Bool,
        ready: Bool,
        isReorderable: Bool,
        isDragging: Bool,
        onToggle: @escaping (Bool) -> Void,
        onEdit: @escaping () -> Void,
        onDelete: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            if isReorderable {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .help("拖动调整顺序")
            }

            Toggle("", isOn: Binding(get: { enabled }, set: onToggle))
                .labelsHidden()
                .toggleStyle(.checkbox)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(ready ? Color.green : Color.orange)
                        .frame(width: 7, height: 7)
                    Text(vendorBadge)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color.secondary.opacity(0.12))
                        )
                    Text(name)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(enabled ? .primary : .secondary)
                        .lineLimit(1)
                    if !ready {
                        Text("未填凭据")
                            .font(.system(size: 10))
                            .foregroundStyle(.orange)
                    }
                }
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Button("编辑", action: onEdit)
                .controlSize(.small)

            Button(action: onDelete) {
                Image(systemName: "trash")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("删除")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(isDragging ? Color.accentColor.opacity(0.55) : Color.secondary.opacity(0.18), lineWidth: isDragging ? 1.5 : 1)
        )
        .opacity(isDragging ? 0.35 : 1.0)
        .contentShape(RoundedRectangle(cornerRadius: 10))
    }

    private func emptyCard(text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4]))
                    .foregroundStyle(Color.secondary.opacity(0.35))
            )
    }

    // MARK: - History Tab

    private var filteredHistoryEntries: [HistoryEntry] {
        let query = vm.historySearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return historyStore.entries }
        return historyStore.entries.filter { entry in
            entry.finalText.lowercased().contains(query)
                || entry.rawASRText.lowercased().contains(query)
                || (entry.appName?.lowercased().contains(query) ?? false)
        }
    }

    private var historyTab: some View {
        let filtered = filteredHistoryEntries
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                TextField("搜索历史记录…", text: $vm.historySearchQuery)
                    .textFieldStyle(.roundedBorder)

                Text("共 \(filtered.count) 条")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize()

                Button("清空") {
                    vm.expandedHistoryIDs.removeAll()
                    historyStore.clear()
                }
                .controlSize(.small)
                .disabled(historyStore.entries.isEmpty)
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 10)

            ScrollView {
                if filtered.isEmpty {
                    emptyCard(
                        text: historyStore.entries.isEmpty
                            ? "暂无转写记录。使用快捷键或鼠标侧键完成一次语音输入后，最近 500 条结果会保存在本地。"
                            : "没有匹配的记录。"
                    )
                    .padding(.horizontal, 18)
                    .padding(.top, 4)
                } else {
                    LazyVStack(spacing: 8) {
                        ForEach(filtered) { entry in
                            historyEntryCard(entry)
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.bottom, 18)
                    .padding(.top, 2)
                }
            }
        }
    }

    private func historyEntryCard(_ entry: HistoryEntry) -> some View {
        let isExpanded = vm.expandedHistoryIDs.contains(entry.id)
        let isCopied = vm.copiedHistoryID == entry.id

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Text(entry.finalText)
                    .font(.system(size: 13))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 6) {
                    Button(isCopied ? "已复制" : "复制") {
                        SmartPaster.copyOnly(entry.finalText)
                        vm.markCopied(id: entry.id)
                    }
                    .controlSize(.small)
                    .foregroundStyle(isCopied ? Color.green : Color.primary)

                    Button {
                        vm.expandedHistoryIDs.remove(entry.id)
                        historyStore.delete(id: entry.id)
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("删除")
                }
            }

            HStack(spacing: 8) {
                Text(formatHistoryTimestamp(entry.createdAt))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                if let appName = entry.appName, !appName.isEmpty {
                    Text(appName)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color.secondary.opacity(0.11))
                        )
                }

                if let elapsed = entry.elapsedSeconds {
                    if let asrSec = entry.asrElapsedSeconds, let llmSec = entry.llmElapsedSeconds {
                        Text(String(format: "%.1fs (听写 %.1fs · AI %.1fs)", elapsed, asrSec, llmSec))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    } else if let asrSec = entry.asrElapsedSeconds {
                        Text(String(format: "%.1fs (听写)", elapsed))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .help(String(format: "听写 %.2fs（未启用 AI 处理）", asrSec))
                    } else {
                        Text(String(format: "%.1fs", elapsed))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }
                }

                if entry.copiedOnly {
                    Text("剪贴板")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color.secondary.opacity(0.12))
                        )
                }

                Spacer()

                if entry.hasAIChange {
                    Button(isExpanded ? "收起原文" : "对比原文") {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            if isExpanded {
                                vm.expandedHistoryIDs.remove(entry.id)
                            } else {
                                vm.expandedHistoryIDs.insert(entry.id)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                }
            }

            if isExpanded && entry.hasAIChange {
                VStack(alignment: .leading, spacing: 3) {
                    Text("识别原文")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.tertiary)
                    Text(entry.rawASRText)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill(Color.secondary.opacity(0.08))
                )
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.secondary.opacity(0.16), lineWidth: 1)
        )
    }

    private static let historyTodayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "'今天' HH:mm"
        return formatter
    }()

    private static let historyDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()

    private func formatHistoryTimestamp(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) {
            return Self.historyTodayFormatter.string(from: date)
        }
        return Self.historyDateFormatter.string(from: date)
    }

    // MARK: - Triggers Tab

    private var triggersTab: some View {
        Form {
            Section("快捷触发") {
                HStack {
                    Text("触发快捷键")
                    Spacer()
                    ShortcutRecorderView(
                        binding: binding(\.trigger.hotkey),
                        onCapturingChanged: onCapturingShortcutChanged
                    )
                }

                Toggle("启用鼠标触发", isOn: binding(\.trigger.mouseEnabled))

                HStack {
                    Text("鼠标触发按键")
                    Spacer()
                    MouseButtonRecorderView(
                        button: binding(\.trigger.mouseButton),
                        onStartCapturing: onStartCapturingMouseButton,
                        onStopCapturing: onStopCapturingMouseButton
                    )
                }
                .disabled(!store.config.trigger.mouseEnabled)
            }

            Section("录音与提示音") {
                Picker("输入麦克风", selection: binding(\.behavior.selectedInputDeviceUID)) {
                    Text("跟随 macOS 默认").tag("")
                    ForEach(vm.inputDevices) { device in
                        Text(device.name).tag(device.id)
                    }
                    if !store.config.behavior.selectedInputDeviceUID.isEmpty
                        && !vm.inputDevices.contains(where: { $0.id == store.config.behavior.selectedInputDeviceUID }) {
                        Text("已断开的设备（将回退默认）").tag(store.config.behavior.selectedInputDeviceUID)
                    }
                }

                Picker("录音期间系统音量", selection: binding(\.behavior.audioDucking)) {
                    ForEach(AudioDuckingMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                Toggle("播放提示音", isOn: binding(\.behavior.playSoundEffects))

                if store.config.behavior.playSoundEffects {
                    HStack(spacing: 8) {
                        Text("唤出提示音")
                        Spacer()
                        Picker("", selection: Binding(
                            get: { store.config.behavior.startSound },
                            set: { newValue in
                                guard newValue != store.config.behavior.startSound else { return }
                                store.update { $0.behavior.startSound = newValue }
                                SoundFeedback.preview(preset: newValue, volume: store.config.behavior.soundVolume)
                            }
                        )) {
                            soundPickerOptions(SoundEffectPreset.startSoundOptions)
                        }
                        .labelsHidden()
                        .frame(width: 120)

                        Button {
                            SoundFeedback.preview(
                                preset: store.config.behavior.startSound,
                                volume: store.config.behavior.soundVolume
                            )
                        } label: {
                            Image(systemName: "speaker.wave.2")
                        }
                        .buttonStyle(.borderless)
                        .disabled(store.config.behavior.startSound == .none)
                        .help("试听")
                    }

                    HStack(spacing: 8) {
                        Text("结束提示音")
                        Spacer()
                        Picker("", selection: Binding(
                            get: { store.config.behavior.stopSound },
                            set: { newValue in
                                guard newValue != store.config.behavior.stopSound else { return }
                                store.update { $0.behavior.stopSound = newValue }
                                SoundFeedback.preview(preset: newValue, volume: store.config.behavior.soundVolume)
                            }
                        )) {
                            soundPickerOptions(SoundEffectPreset.stopSoundOptions)
                        }
                        .labelsHidden()
                        .frame(width: 120)

                        Button {
                            SoundFeedback.preview(
                                preset: store.config.behavior.stopSound,
                                volume: store.config.behavior.soundVolume
                            )
                        } label: {
                            Image(systemName: "speaker.wave.2")
                        }
                        .buttonStyle(.borderless)
                        .disabled(store.config.behavior.stopSound == .none)
                        .help("试听")
                    }

                    HStack(spacing: 10) {
                        Text("提示音量")
                        Spacer()
                        Slider(
                            value: Binding(
                                get: { store.config.behavior.soundVolume },
                                set: { newValue in
                                    guard abs(store.config.behavior.soundVolume - newValue) >= 0.001 else { return }
                                    store.update { $0.behavior.soundVolume = newValue }
                                }
                            ),
                            in: 0.05...1.0,
                            step: 0.05,
                            onEditingChanged: { editing in
                                guard !editing else { return }
                                let sample = store.config.behavior.startSound != .none
                                    ? store.config.behavior.startSound
                                    : store.config.behavior.stopSound
                                SoundFeedback.preview(preset: sample, volume: store.config.behavior.soundVolume)
                            }
                        )
                        .frame(width: 150)

                        Text("\(Int((store.config.behavior.soundVolume * 100).rounded()))%")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 36, alignment: .trailing)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Dictionary Tab

    @ViewBuilder
    private func soundPickerOptions(_ options: [SoundEffectPreset]) -> some View {
        ForEach(options.filter { $0 != .none }) { preset in
            Text(preset.displayName).tag(preset)
        }
        Divider()
        Text(SoundEffectPreset.none.displayName).tag(SoundEffectPreset.none)
    }

    private var hasHotwordCapableASR: Bool {
        store.config.asrProfiles.contains { $0.enabled && $0.kind.supportsCloudHotwords }
    }

    private var dictionaryTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Toggle("键盘改词后自动收录", isOn: binding(\.dictionary.autoLearnEnabled))
                            .toggleStyle(.switch)
                            .controlSize(.small)
                        Spacer()
                        Text(store.config.dictionary.sendHotwordsToASR && hasHotwordCapableASR ? "本地替换 + 云端热词" : "仅本地生效")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Divider()

                    Toggle("将词典作为热词发往云端听写模型", isOn: binding(\.dictionary.sendHotwordsToASR))
                        .toggleStyle(.switch)
                        .controlSize(.small)

                    Text("词替换默认仅在本地生效（对所有听写模型有效）；自动收录会自动跳过密码框、密码管理器、终端及 .env 等敏感窗口。开启云端热词后，会将最多 50 条已启用的目标词随当前云端听写请求发送（支持豆包流式、百炼多模态及 Whisper 兼容接口），以提升专有名词识别率。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if store.config.dictionary.sendHotwordsToASR && !hasHotwordCapableASR && !store.config.asrProfiles.isEmpty {
                        Text("当前已启用的听写模型暂不支持云端热词，词典仅在本地自动替换生效。")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color(nsColor: .controlBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.secondary.opacity(0.16), lineWidth: 1)
                )

                HStack(spacing: 8) {
                    TextField("原词（如 dsay）", text: $vm.newRuleSource)
                        .textFieldStyle(.roundedBorder)
                    Text("→")
                        .foregroundStyle(.secondary)
                    TextField("替换为（如 DotSay）", text: $vm.newRuleTarget)
                        .textFieldStyle(.roundedBorder)
                    Button("添加") {
                        addDictionaryRule()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(
                        vm.newRuleSource.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || vm.newRuleTarget.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                }

                if store.config.dictionary.rules.isEmpty {
                    emptyCard(text: "暂无词替换规则。可在上方手动添加，或上屏后直接用键盘改错词，DotSay 会自动收录。")
                } else {
                    VStack(spacing: 8) {
                        ForEach(store.config.dictionary.rules) { rule in
                            HStack(spacing: 10) {
                                Toggle("", isOn: Binding(
                                    get: { rule.enabled },
                                    set: { isOn in
                                        store.update { cfg in
                                            if let idx = cfg.dictionary.rules.firstIndex(where: { $0.id == rule.id }) {
                                                cfg.dictionary.rules[idx].enabled = isOn
                                            }
                                        }
                                    }
                                ))
                                .labelsHidden()
                                .toggleStyle(.checkbox)

                                Text(rule.source)
                                    .font(.system(size: 13))
                                    .foregroundStyle(rule.enabled ? .primary : .secondary)
                                    .lineLimit(1)

                                Image(systemName: "arrow.right")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.tertiary)

                                Text(rule.target)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(rule.enabled ? .primary : .secondary)
                                    .lineLimit(1)

                                if rule.autoLearned {
                                    Text("自动")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(
                                            RoundedRectangle(cornerRadius: 4)
                                                .fill(Color.secondary.opacity(0.12))
                                        )
                                }

                                Spacer()

                                Button {
                                    store.update { cfg in
                                        cfg.dictionary.rules.removeAll { $0.id == rule.id }
                                    }
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.borderless)
                                .help("删除")
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(
                                RoundedRectangle(cornerRadius: 10)
                                    .fill(Color(nsColor: .controlBackgroundColor))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(Color.secondary.opacity(0.16), lineWidth: 1)
                            )
                        }
                    }
                }
            }
            .padding(18)
        }
    }

    private func addDictionaryRule() {
        let src = vm.newRuleSource.trimmingCharacters(in: .whitespacesAndNewlines)
        let dst = vm.newRuleTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !src.isEmpty, !dst.isEmpty, src != dst else { return }

        store.update { cfg in
            if let idx = cfg.dictionary.rules.firstIndex(where: { $0.source.lowercased() == src.lowercased() }) {
                cfg.dictionary.rules[idx].target = dst
                cfg.dictionary.rules[idx].enabled = true
                cfg.dictionary.rules[idx].autoLearned = false
            } else {
                cfg.dictionary.rules.insert(
                    WordReplacementRule(source: src, target: dst, enabled: true, autoLearned: false),
                    at: 0
                )
            }
        }
        vm.newRuleSource = ""
        vm.newRuleTarget = ""
    }

    // MARK: - General Tab (Output, Context, Permissions & App)

    private var generalTab: some View {
        Form {
            Section("上屏与胶囊") {
                Toggle("完成后胶囊显示耗时", isOn: binding(\.behavior.showElapsedTime))
                Toggle("无输入框时自动复制到剪贴板", isOn: binding(\.behavior.copyToClipboardWhenNoTextInput))
            }

            Section {
                Toggle("包含活动应用名称", isOn: binding(\.behavior.includeAppContext))
                Toggle("包含光标前后文本", isOn: binding(\.behavior.includeCursorContext))
            } header: {
                Text("智能上下文")
            } footer: {
                Text("开启后，AI 润色时会附带当前应用名或光标前后文本（默认关闭；自动跳过密码框、密码管理器、终端及 .env 等敏感窗口）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("系统权限") {
                permissionRow(
                    title: "麦克风",
                    subtitle: "用于语音录入",
                    granted: vm.micGranted,
                    actionTitle: vm.micGranted ? "已就绪" : "申请 / 设置",
                    action: {
                        if AVCaptureStatus.isNotDetermined {
                            PermissionManager.requestMicrophone { _ in refreshPermissions() }
                        } else {
                            PermissionManager.openMicrophoneSettings()
                        }
                    }
                )
                permissionRow(
                    title: "输入监控",
                    subtitle: "用于响应快捷键与鼠标按键",
                    granted: vm.inputGranted,
                    actionTitle: vm.inputGranted ? "已就绪" : "打开设置",
                    action: {
                        _ = PermissionManager.requestInputMonitoring()
                        PermissionManager.openInputMonitoringSettings()
                    }
                )
                permissionRow(
                    title: "辅助功能",
                    subtitle: "用于自动粘贴转写结果",
                    granted: vm.axGranted,
                    actionTitle: vm.axGranted ? "已就绪" : "申请 / 设置",
                    action: {
                        _ = PermissionManager.requestAccessibilityPrompt()
                        PermissionManager.openAccessibilitySettings()
                    }
                )

                if vm.micGranted && vm.inputGranted && vm.axGranted && vm.tapMode != .active {
                    HStack {
                        Text("快捷键监听尚未启动，点击重试")
                            .font(.caption)
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("重试") {
                            onRestartInputMonitor()
                            refreshPermissions()
                        }
                        .controlSize(.small)
                    }
                }
            }

            Section("应用") {
                HStack(spacing: 10) {
                    if let icon = AppMetadata.appIconImage {
                        Image(nsImage: icon)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: 24, height: 24)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(AppMetadata.displayName())
                                .fontWeight(.medium)
                            Text(AppMetadata.formattedVersion)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                            if let release = updateChecker.availableRelease {
                                Text("新版本 v\(release.version)")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(Color.accentColor)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(
                                        Capsule()
                                            .fill(Color.accentColor.opacity(0.14))
                                    )
                            }
                        }
                        Text("Build \(AppMetadata.buildNumber)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(generalUpdateButtonTitle) {
                        onOpenUpdateWindow()
                    }
                    .controlSize(.small)
                }
                Toggle("开机自启动", isOn: Binding(
                    get: { launchAtLogin.isEnabled },
                    set: { newValue in
                        if case .success(.requiresApproval) = launchAtLogin.setEnabled(newValue) {
                            launchAtLogin.openLoginItemsSettings()
                        }
                    }
                ))
                if launchAtLogin.requiresApproval {
                    HStack {
                        Text("需要在系统设置「登录项」中允许")
                            .font(.caption)
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("打开登录项") {
                            launchAtLogin.openLoginItemsSettings()
                        }
                        .controlSize(.small)
                    }
                }
                HStack {
                    Text("初次使用引导")
                    Spacer()
                    Button("打开引导…", action: onOpenOnboarding)
                        .controlSize(.small)
                }
                HStack {
                    Text("本地配置文件")
                    Spacer()
                    Button("在访达中显示") {
                        NSWorkspace.shared.activateFileViewerSelecting([store.fileURL])
                    }
                    .controlSize(.small)
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - About Tab (App Identity, Version & Updates)

    private static let updateCheckTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private static let releaseDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private var aboutTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                aboutHeroCard
                aboutUpdateCard
                aboutLinksCard
            }
            .padding(18)
        }
    }

    private var aboutHeroCard: some View {
        HStack(spacing: 16) {
            if let icon = AppMetadata.appIconImage {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 64, height: 64)
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(AppMetadata.displayName())
                        .font(.title2.weight(.semibold))

                    Button {
                        SmartPaster.copyOnly("\(AppMetadata.displayName()) \(AppMetadata.formattedVersionWithBuild)")
                        vm.markVersionCopied()
                    } label: {
                        HStack(spacing: 4) {
                            Text(vm.copiedVersionInfo ? "已复制版本信息" : "\(AppMetadata.formattedVersion) (Build \(AppMetadata.buildNumber))")
                                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            if vm.copiedVersionInfo {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 9.5, weight: .bold))
                            }
                        }
                        .foregroundStyle(vm.copiedVersionInfo ? Color.green : Color.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            Capsule()
                                .fill(vm.copiedVersionInfo ? Color.green.opacity(0.14) : Color.secondary.opacity(0.12))
                        )
                    }
                    .buttonStyle(.plain)
                    .help("点击复制版本号")
                }

                Text("极致精简、纯原生 macOS 语音输入工具")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)

                Text("macOS 13+ · Apple Silicon & Intel Universal")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 16)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.secondary.opacity(0.16), lineWidth: 1)
        )
    }

    private var aboutUpdateCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                updateStatusIcon

                VStack(alignment: .leading, spacing: 2) {
                    Text(updateStatusTitle)
                        .font(.system(size: 13.5, weight: .medium))
                    Text(updateStatusSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer()

                Button(updateChecker.isChecking ? "检查中…" : "检查更新") {
                    updateChecker.checkForUpdates(userInitiated: true)
                }
                .controlSize(.small)
                .disabled(updateChecker.isChecking)
            }

            if case .updateAvailable(let release) = updateChecker.state {
                Divider()

                if !release.releaseNotes.isEmpty {
                    ScrollView {
                        Text(release.releaseNotes)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 130)
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.secondary.opacity(0.07))
                    )
                }

                updaterStatusStrip

                HStack(spacing: 10) {
                    updatePrimaryActionButton(for: release)

                    Button("查看发布页") {
                        updateChecker.openReleasePage(for: release)
                    }
                    .controlSize(.small)

                    Spacer()
                }
            } else if case .failed = updateChecker.state {
                HStack {
                    Spacer()
                    Button("直接打开 GitHub Releases ↗") {
                        NSWorkspace.shared.open(AppMetadata.releasesURL)
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 4) {
                Toggle("启动时自动检查更新", isOn: binding(\.behavior.autoCheckForUpdates))
                    .toggleStyle(.switch)
                    .controlSize(.small)

                Text("每 24 小时最多检查一次，仅查询 GitHub Releases 公开版本号，不上传任何账号、音频或使用数据。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(
                    updateChecker.availableRelease != nil
                        ? Color.accentColor.opacity(0.35)
                        : Color.secondary.opacity(0.16),
                    lineWidth: 1
                )
        )
    }

    @ViewBuilder
    private var updateStatusIcon: some View {
        switch updateChecker.state {
        case .idle:
            Image(systemName: "arrow.triangle.2.circlepath.circle")
                .font(.system(size: 20))
                .foregroundStyle(.secondary)
        case .checking:
            ProgressView()
                .controlSize(.small)
                .frame(width: 20, height: 20)
        case .upToDate:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 20))
                .foregroundStyle(.green)
        case .updateAvailable:
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 20))
                .foregroundStyle(Color.accentColor)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 20))
                .foregroundStyle(.orange)
        }
    }

    private var generalUpdateButtonTitle: String {
        switch appUpdater.installState {
        case .readyToInstall:
            return "安装并重启…"
        case .downloading, .verifying:
            return "查看更新进度…"
        case .installing:
            return "正在安装…"
        case .idle, .failed:
            return updateChecker.availableRelease != nil ? "查看更新…" : "检查更新"
        }
    }

    @ViewBuilder
    private var updaterStatusStrip: some View {
        switch appUpdater.installState {
        case .downloading(_, let progress, let bytesReceived, let totalBytes):
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text("正在下载更新…")
                        .font(.system(size: 11.5, weight: .medium))
                    Spacer()
                    let receivedText = ByteCountFormatter.string(fromByteCount: max(0, bytesReceived), countStyle: .file)
                    if let totalBytes, totalBytes > 0 {
                        let totalText = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
                        Text("\(receivedText) / \(totalText)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    } else {
                        Text(receivedText)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
                if let progress {
                    ProgressView(value: progress, total: 1.0)
                        .progressViewStyle(.linear)
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.accentColor.opacity(0.08))
            )
        case .verifying(_, let stageDescription):
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(stageDescription)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.accentColor.opacity(0.08))
            )
        case .readyToInstall(let prepared):
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.green)
                Text("v\(prepared.release.version) 已校验完成，可立即安装并重启")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.green.opacity(0.09))
            )
        case .installing:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("正在安装并重启 DotSay…")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.accentColor.opacity(0.08))
            )
        case .failed(_, let message):
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.orange.opacity(0.08))
            )
        case .idle:
            EmptyView()
        }
    }

    @ViewBuilder
    private func updatePrimaryActionButton(for release: AppReleaseInfo) -> some View {
        switch appUpdater.installState {
        case .readyToInstall:
            Button {
                appUpdater.installAndRelaunch()
            } label: {
                Label("安装并重启应用", systemImage: "arrow.triangle.2.circlepath")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        case .downloading, .verifying:
            Button("查看下载进度") {
                onOpenUpdateWindow()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        case .installing:
            Button("正在安装…") {}
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(true)
        case .idle, .failed:
            if release.downloadURL != nil, release.assetFormat != nil {
                Button {
                    onStartInAppUpdate(release)
                } label: {
                    if let size = release.formattedAssetSize {
                        Label("立即更新 (\(size))", systemImage: "arrow.down.circle")
                    } else {
                        Label("立即更新", systemImage: "arrow.down.circle")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            } else {
                Button {
                    updateChecker.openDownloadOrReleasePage(for: release)
                } label: {
                    Label("前往下载", systemImage: "arrow.up.right.square")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
    }

    private var updateStatusTitle: String {
        switch updateChecker.state {
        case .idle:
            return "软件更新"
        case .checking:
            return "正在检查更新…"
        case .upToDate:
            return "当前已是最新版本"
        case .updateAvailable(let release):
            return "发现新版本 v\(release.version)"
        case .failed:
            return "检查更新失败"
        }
    }

    private var updateStatusSubtitle: String {
        switch updateChecker.state {
        case .idle:
            return "当前版本 \(AppMetadata.formattedVersion)，点击右侧按钮检查 GitHub Releases 最新版本。"
        case .checking:
            return "正在连接 GitHub Releases 查询最新版本…"
        case .upToDate(let checkedAt):
            let timeStr = Self.updateCheckTimeFormatter.string(from: checkedAt)
            return "当前版本 \(AppMetadata.formattedVersion) · 上次检查 \(timeStr)"
        case .updateAvailable(let release):
            if let publishedAt = release.publishedAt {
                let dateStr = Self.releaseDateFormatter.string(from: publishedAt)
                return "当前 \(AppMetadata.formattedVersion) → 最新 v\(release.version) · 发布于 \(dateStr)"
            }
            return "当前 \(AppMetadata.formattedVersion) → 最新 v\(release.version)"
        case .failed(let message):
            return message
        }
    }

    private var aboutLinksCard: some View {
        VStack(spacing: 0) {
            aboutLinkRow(title: "GitHub 项目主页", value: AppMetadata.repositorySlug) {
                NSWorkspace.shared.open(AppMetadata.repositoryURL)
            }
            Divider().padding(.leading, 16)
            aboutLinkRow(title: "全部发布版本与更新日志", value: "Releases") {
                NSWorkspace.shared.open(AppMetadata.releasesURL)
            }
            Divider().padding(.leading, 16)
            aboutLinkRow(title: "问题反馈与建议", value: "Issues") {
                NSWorkspace.shared.open(AppMetadata.issuesURL)
            }
            Divider().padding(.leading, 16)
            HStack {
                Text("开源协议")
                    .font(.system(size: 13))
                Spacer()
                Text("MIT License")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.secondary.opacity(0.16), lineWidth: 1)
        )
    }

    private func aboutLinkRow(title: String, value: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(.system(size: 13))
                    .foregroundStyle(.primary)
                Spacer()
                HStack(spacing: 4) {
                    Text(value)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func permissionRow(
        title: String,
        subtitle: String,
        granted: Bool,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(granted ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)
                    Text(title)
                        .fontWeight(.medium)
                }
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(actionTitle, action: action)
                .controlSize(.small)
                .disabled(granted)
        }
    }

    private func refreshPermissions() {
        vm.micGranted = PermissionManager.microphoneGranted
        vm.axGranted = PermissionManager.accessibilityGranted
        vm.inputGranted = PermissionManager.inputMonitoringGranted
        vm.tapMode = inputMonitorMode()
        vm.inputDevices = AudioDeviceManager.availableInputDevices()
        launchAtLogin.refresh()
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<AppConfig, Value>) -> Binding<Value> {
        Binding(
            get: { store.config[keyPath: keyPath] },
            set: { newValue in
                store.update { $0[keyPath: keyPath] = newValue }
            }
        )
    }
}

private enum AVCaptureStatus {
    static var isNotDetermined: Bool {
        PermissionManager.microphoneStatusText == "未申请"
    }
}

private extension View {
    @ViewBuilder
    func settingsFocusEffectDisabled() -> some View {
        if #available(macOS 14.0, *) {
            self.focusEffectDisabled()
        } else {
            self
        }
    }
}
