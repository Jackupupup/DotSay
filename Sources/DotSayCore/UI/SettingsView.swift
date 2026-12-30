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

private struct PendingModelDelete: Identifiable {
    let id: UUID
    let name: String
    let isASR: Bool
}

@MainActor
private final class SettingsViewModel: ObservableObject {
    @Published var micGranted = PermissionManager.microphoneGranted
    @Published var axGranted = PermissionManager.accessibilityGranted
    @Published var inputGranted = PermissionManager.inputMonitoringGranted
    @Published var tapMode: GlobalInputMonitor.TapMode = .stopped
    @Published var editingASR: ASREditRequest?
    @Published var editingLLM: LLMEditRequest?
    @Published var pendingDelete: PendingModelDelete?
    @Published var selectedASRID: UUID?
    @Published var selectedLLMID: UUID?
    @Published var inputDevices: [AudioInputDevice] = []
    @Published var draggingASRID: UUID?
    @Published var draggingLLMID: UUID?
    @Published var historySearchQuery: String = ""
    @Published var expandedHistoryIDs: Set<UUID> = []
    @Published var copiedHistoryID: UUID?
    @Published var copiedVersionInfo: Bool = false
    @Published var isHotwordsExpanded = false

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

private struct NativeSearchField: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: NativeSearchField

        init(_ parent: NativeSearchField) {
            self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSSearchField else { return }
            if parent.text != field.stringValue {
                parent.text = field.stringValue
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = placeholder
        field.delegate = context.coordinator
        field.sendsSearchStringImmediately = true
        field.focusRingType = .default
        field.bezelStyle = .roundedBezel
        return field
    }

    func updateNSView(_ nsView: NSSearchField, context: Context) {
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        if nsView.placeholderString != placeholder {
            nsView.placeholderString = placeholder
        }
    }
}

private struct AddRemoveSegmentedControl: NSViewRepresentable {
    var canRemove: Bool
    var addHelp: String
    var removeHelp: String
    var onAdd: () -> Void
    var onRemove: () -> Void

    final class Coordinator: NSObject {
        var onAdd: () -> Void
        var onRemove: () -> Void

        init(onAdd: @escaping () -> Void, onRemove: @escaping () -> Void) {
            self.onAdd = onAdd
            self.onRemove = onRemove
        }

        @objc func handleClick(_ sender: NSSegmentedControl) {
            switch sender.selectedSegment {
            case 0:
                onAdd()
            case 1:
                onRemove()
            default:
                break
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onAdd: onAdd, onRemove: onRemove)
    }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let plusImage = NSImage(systemSymbolName: "plus", accessibilityDescription: addHelp) ?? NSImage()
        let minusImage = NSImage(systemSymbolName: "minus", accessibilityDescription: removeHelp) ?? NSImage()
        let config = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
        let control = NSSegmentedControl(
            images: [
                plusImage.withSymbolConfiguration(config) ?? plusImage,
                minusImage.withSymbolConfiguration(config) ?? minusImage
            ],
            trackingMode: .momentary,
            target: context.coordinator,
            action: #selector(Coordinator.handleClick(_:))
        )
        control.controlSize = .small
        control.segmentStyle = .automatic
        control.setWidth(26, forSegment: 0)
        control.setWidth(26, forSegment: 1)
        control.setToolTip(addHelp, forSegment: 0)
        control.setToolTip(removeHelp, forSegment: 1)
        control.setEnabled(canRemove, forSegment: 1)
        return control
    }

    func updateNSView(_ nsView: NSSegmentedControl, context: Context) {
        context.coordinator.onAdd = onAdd
        context.coordinator.onRemove = onRemove
        nsView.setEnabled(canRemove, forSegment: 1)
        nsView.setToolTip(addHelp, forSegment: 0)
        nsView.setToolTip(removeHelp, forSegment: 1)
    }
}

private extension View {
    @ViewBuilder
    func hideScrollContentBackgroundIfAvailable() -> some View {
        if #available(macOS 13.0, *) {
            self.scrollContentBackground(.hidden)
        } else {
            self
        }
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

    public var body: some View {
        Group {
            switch tabRouter.selectedTab {
            case .models:
                modelsTab
            case .triggers:
                triggersTab
            case .general:
                generalTab
            case .history:
                historyTab
            case .diagnostics:
                DiagnosticLogView()
            case .about:
                aboutTab
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            refreshPermissions()
            syncSelections()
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
                    vm.selectedASRID = saved.id
                    vm.editingASR = nil
                },
                onCancel: { vm.editingASR = nil },
                existingProfiles: store.config.asrProfiles
            )
        }
        .sheet(item: $vm.editingLLM) { req in
            LLMProfileEditorSheet(
                profile: req.profile,
                systemPrompt: effectiveLLMSystemPrompt,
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
                    vm.selectedLLMID = saved.id
                    vm.editingLLM = nil
                },
                onCancel: { vm.editingLLM = nil }
            )
        }
        .alert(
            vm.pendingDelete.map { "删除「\($0.name)」？" } ?? "删除模型？",
            isPresented: Binding(
                get: { vm.pendingDelete != nil },
                set: { isPresented in
                    if !isPresented {
                        vm.pendingDelete = nil
                    }
                }
            ),
            presenting: vm.pendingDelete
        ) { target in
            Button("取消", role: .cancel) {
                vm.pendingDelete = nil
            }
            Button("删除", role: .destructive) {
                if target.isASR {
                    deleteASR(id: target.id)
                } else {
                    deleteLLM(id: target.id)
                }
                vm.pendingDelete = nil
            }
        } message: { _ in
            Text("此操作将移除该模型的配置与已保存的 API 凭据，且无法撤销。")
        }
    }

    private func sectionFooter(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func syncSelections() {
        let asr = visibleASRProfiles
        if let selected = vm.selectedASRID, !asr.contains(where: { $0.id == selected }) {
            vm.selectedASRID = asr.first?.id
        } else if vm.selectedASRID == nil {
            vm.selectedASRID = asr.first?.id
        }

        let llm = store.config.llmPipeline.profiles
        if let selected = vm.selectedLLMID, !llm.contains(where: { $0.id == selected }) {
            vm.selectedLLMID = llm.first?.id
        } else if vm.selectedLLMID == nil {
            vm.selectedLLMID = llm.first?.id
        }
    }

    // MARK: - Models Tab

    private var modelsTab: some View {
        Form {
            asrSection
            aiProcessingSection
            if store.config.llmPipeline.enabled {
                llmModelsSection
            }
        }
        .formStyle(.grouped)
    }

    private var visibleASRProfiles: [ASRProfile] {
        store.config.asrProfiles.filter { $0.vendor != .local && $0.kind != .localSenseVoice }
    }

    private var asrSection: some View {
        let profiles = visibleASRProfiles
        let isReorderable = profiles.count > 1
        let selectedProfile = profiles.first(where: { $0.id == vm.selectedASRID })

        return Section {
            if profiles.isEmpty {
                Text("尚未添加听写模型，点击下方「+」添加。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(profiles) { profile in
                    let isSelected = vm.selectedASRID == profile.id
                    let row = modelRow(
                        name: profile.name,
                        subtitle: conciseASRSubtitle(profile),
                        enabled: profile.enabled,
                        ready: profile.hasValidCredentials,
                        isSelected: isSelected,
                        isDragging: vm.draggingASRID == profile.id,
                        onSelect: { vm.selectedASRID = profile.id },
                        onToggle: { isOn in
                            store.update { cfg in
                                if let idx = cfg.asrProfiles.firstIndex(where: { $0.id == profile.id }) {
                                    cfg.asrProfiles[idx].enabled = isOn
                                }
                            }
                        },
                        onEdit: {
                            vm.selectedASRID = profile.id
                            vm.editingASR = ASREditRequest(profile: profile, isNew: false)
                        }
                    )
                    .contextMenu {
                        modelContextMenu(
                            enabled: profile.enabled,
                            canMoveUp: isReorderable && profiles.first?.id != profile.id,
                            canMoveDown: isReorderable && profiles.last?.id != profile.id,
                            onEdit: {
                                vm.selectedASRID = profile.id
                                vm.editingASR = ASREditRequest(profile: profile, isNew: false)
                            },
                            onToggleEnabled: {
                                store.update { cfg in
                                    if let idx = cfg.asrProfiles.firstIndex(where: { $0.id == profile.id }) {
                                        cfg.asrProfiles[idx].enabled.toggle()
                                    }
                                }
                            },
                            onMoveUp: { moveASR(id: profile.id, offset: -1) },
                            onMoveDown: { moveASR(id: profile.id, offset: 1) },
                            onDelete: { vm.pendingDelete = PendingModelDelete(id: profile.id, name: profile.name, isASR: true) }
                        )
                    }

                    if isReorderable {
                        row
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
                        row
                    }
                }
                .onHover { hovering in
                    if hovering && NSEvent.pressedMouseButtons == 0 {
                        vm.clearDragging()
                    }
                }
            }

            listActionBar(
                canRemove: selectedProfile != nil,
                canEdit: selectedProfile != nil,
                addHelp: "添加听写模型",
                removeHelp: "移除所选听写模型",
                onAdd: {
                    vm.editingASR = ASREditRequest(profile: .doubaoDefault(), isNew: true)
                },
                onRemove: {
                    if let selectedProfile {
                        vm.pendingDelete = PendingModelDelete(id: selectedProfile.id, name: selectedProfile.name, isASR: true)
                    }
                },
                onEdit: {
                    if let selectedProfile {
                        vm.editingASR = ASREditRequest(profile: selectedProfile, isNew: false)
                    }
                }
            )
        } header: {
            Text("听写模型")
        } footer: {
            sectionFooter(
                profiles.count > 1
                    ? "按从上到下的顺序调用，拖动或右键可调整优先级，失败时自动顺延。"
                    : "将语音转为文字；双击列表行或点击「编辑…」修改配置。"
            )
        }
    }

    private var aiProcessingSection: some View {
        let isAIActive = store.config.llmPipeline.enabled
        let savedCount = store.config.llmPipeline.profiles.count

        return Section {
            Toggle("启用 AI 后处理", isOn: binding(\.llmPipeline.enabled))
                .toggleStyle(.switch)

            if isAIActive {
                VStack(alignment: .leading, spacing: 6) {
                    LabeledContent("整理风格") {
                        Picker("", selection: Binding(
                            get: { store.config.llmPipeline.polishPreset },
                            set: { value in
                                store.update { cfg in
                                    cfg.polishPreset = value
                                    cfg.llmPipeline.polishPreset = value
                                }
                            }
                        )) {
                            ForEach(PolishPreset.allCases) { preset in
                                Text(preset.displayName).tag(preset)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 320)
                    }

                    Text(explanation(for: store.config.llmPipeline.polishPreset))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if store.config.llmPipeline.polishPreset == .custom {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("自定义提示词")
                                .font(.callout)
                            Spacer()
                            Button("清空") {
                                store.update { cfg in
                                    cfg.customPrompt = ""
                                    cfg.llmPipeline.customPrompt = ""
                                    cfg.llmPipeline.systemPrompt = ""
                                }
                            }
                            .controlSize(.small)
                            .disabled(!store.config.llmPipeline.hasEffectivePrompt)

                            Button("恢复默认") {
                                store.update { cfg in
                                    cfg.customPrompt = LLMConfig.defaultSystemPrompt
                                    cfg.llmPipeline.customPrompt = LLMConfig.defaultSystemPrompt
                                    cfg.llmPipeline.systemPrompt = ""
                                }
                            }
                            .controlSize(.small)
                            .disabled(store.config.llmPipeline.effectiveCustomPrompt == LLMConfig.defaultSystemPrompt)
                        }

                        ZStack(alignment: .topLeading) {
                            TextEditor(text: customPromptBinding)
                                .font(.callout)
                                .hideScrollContentBackgroundIfAvailable()
                                .frame(height: 84)
                                .padding(4)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(Color(nsColor: .textBackgroundColor))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
                                )

                            if store.config.llmPipeline.effectiveCustomPrompt.isEmpty {
                                Text("留空则仅运行基础纠错；填写后将使用自定义提示词。")
                                    .font(.callout)
                                    .foregroundStyle(.tertiary)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 8)
                                    .allowsHitTesting(false)
                            }
                        }
                    }
                }

                DisclosureGroup(isExpanded: $vm.isHotwordsExpanded) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("每行一条：正词 | 别名1 | 别名2")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextEditor(text: hotwordTextBinding)
                            .font(.system(.caption, design: .monospaced))
                            .hideScrollContentBackgroundIfAvailable()
                            .frame(height: 76)
                            .padding(4)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Color(nsColor: .textBackgroundColor))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
                            )
                    }
                    .padding(.top, 4)
                } label: {
                    HStack {
                        Text("专有词纠正")
                        Spacer()
                        Text("\(store.config.llmPipeline.hotwords.entries.count) 条")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("AI 处理")
        } footer: {
            if !isAIActive {
                sectionFooter(
                    savedCount > 0
                        ? "关闭时直接输出原始听写文本；已保留 \(savedCount) 个 AI 模型配置。"
                        : "关闭时直接输出原始听写文本。"
                )
            }
        }
    }

    private var llmModelsSection: some View {
        let profiles = store.config.llmPipeline.profiles
        let isReorderable = profiles.count > 1
        let selectedProfile = profiles.first(where: { $0.id == vm.selectedLLMID })

        return Section {
            if profiles.isEmpty {
                Text("尚未添加 AI 处理模型，当前将直接输出原始听写文本。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(profiles) { profile in
                    let isSelected = vm.selectedLLMID == profile.id
                    let row = modelRow(
                        name: profile.name,
                        subtitle: conciseLLMSubtitle(profile),
                        enabled: profile.enabled,
                        ready: profile.hasValidCredentials,
                        isSelected: isSelected,
                        isDragging: vm.draggingLLMID == profile.id,
                        onSelect: { vm.selectedLLMID = profile.id },
                        onToggle: { isOn in
                            store.update { cfg in
                                if let idx = cfg.llmPipeline.profiles.firstIndex(where: { $0.id == profile.id }) {
                                    cfg.llmPipeline.profiles[idx].enabled = isOn
                                }
                            }
                        },
                        onEdit: {
                            vm.selectedLLMID = profile.id
                            vm.editingLLM = LLMEditRequest(profile: profile, isNew: false)
                        }
                    )
                    .contextMenu {
                        modelContextMenu(
                            enabled: profile.enabled,
                            canMoveUp: isReorderable && profiles.first?.id != profile.id,
                            canMoveDown: isReorderable && profiles.last?.id != profile.id,
                            onEdit: {
                                vm.selectedLLMID = profile.id
                                vm.editingLLM = LLMEditRequest(profile: profile, isNew: false)
                            },
                            onToggleEnabled: {
                                store.update { cfg in
                                    if let idx = cfg.llmPipeline.profiles.firstIndex(where: { $0.id == profile.id }) {
                                        cfg.llmPipeline.profiles[idx].enabled.toggle()
                                    }
                                }
                            },
                            onMoveUp: { moveLLM(id: profile.id, offset: -1) },
                            onMoveDown: { moveLLM(id: profile.id, offset: 1) },
                            onDelete: { vm.pendingDelete = PendingModelDelete(id: profile.id, name: profile.name, isASR: false) }
                        )
                    }

                    if isReorderable {
                        row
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
                        row
                    }
                }
                .onHover { hovering in
                    if hovering && NSEvent.pressedMouseButtons == 0 {
                        vm.clearDragging()
                    }
                }
            }

            listActionBar(
                canRemove: selectedProfile != nil,
                canEdit: selectedProfile != nil,
                addHelp: "添加 AI 处理模型",
                removeHelp: "移除所选 AI 处理模型",
                onAdd: {
                    vm.editingLLM = LLMEditRequest(profile: .bailianDefault(), isNew: true)
                },
                onRemove: {
                    if let selectedProfile {
                        vm.pendingDelete = PendingModelDelete(id: selectedProfile.id, name: selectedProfile.name, isASR: false)
                    }
                },
                onEdit: {
                    if let selectedProfile {
                        vm.editingLLM = LLMEditRequest(profile: selectedProfile, isNew: false)
                    }
                }
            )
        } header: {
            Text("AI 处理模型")
        } footer: {
            sectionFooter(
                profiles.count > 1
                    ? "按从上到下的顺序调用，拖动或右键可调整优先级，失败时自动保留原文。"
                    : "用于纠错与润色；双击列表行或点击「编辑…」修改配置。"
            )
        }
    }

    private var effectiveLLMSystemPrompt: String {
        PolishPromptBuilder.systemPrompt(
            preset: store.config.llmPipeline.polishPreset,
            customPrompt: store.config.llmPipeline.effectiveCustomPrompt,
            glossary: HotwordInjector.systemGlossary(store.config.llmPipeline.hotwords)
        )
    }

    private var customPromptBinding: Binding<String> {
        Binding(
            get: { store.config.llmPipeline.effectiveCustomPrompt },
            set: { value in
                store.update { cfg in
                    cfg.customPrompt = value
                    cfg.llmPipeline.customPrompt = value
                    cfg.llmPipeline.systemPrompt = ""
                }
            }
        )
    }

    private var hotwordTextBinding: Binding<String> {
        Binding(
            get: { store.config.llmPipeline.hotwords.text },
            set: { value in
                store.update { cfg in
                    let table = HotwordTable(text: value)
                    cfg.hotwords = table
                    cfg.llmPipeline.hotwords = table
                    cfg.llmPipeline.hotwordsMigrationCompleted = true
                }
            }
        )
    }

    private func explanation(for preset: PolishPreset) -> String {
        switch preset {
        case .light: return "只修正错字、标点和明显口吃，尽量保留原话。"
        case .clean: return "去掉口水词和自我改口，让日常听写更顺畅。"
        case .structured: return "适合长段口述，会按主题分段并整理明确要点。"
        case .custom: return "按下方填写的自定义提示词处理；留空则仅做基础纠错。"
        }
    }

    private func conciseASRSubtitle(_ profile: ASRProfile) -> String {
        let vendor = profile.vendor.shortBadge
        if profile.kind == .doubaoStreaming {
            return "\(vendor) · 流式语音识别"
        }
        let raw = profile.summarySubtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return vendor }
        let normalizedName = profile.name.lowercased().replacingOccurrences(of: " ", with: "")
        let normalizedRaw = raw.lowercased().replacingOccurrences(of: " ", with: "")
        if normalizedName.contains(normalizedRaw) {
            return vendor
        }
        if raw.localizedCaseInsensitiveContains(vendor) {
            return raw
        }
        return "\(vendor) · \(raw)"
    }

    private func conciseLLMSubtitle(_ profile: LLMProfile) -> String {
        let vendor = profile.preset.shortBadge
        let model = profile.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { return "\(vendor) · 未填模型" }
        let normalizedName = profile.name.lowercased().replacingOccurrences(of: " ", with: "")
        let normalizedModel = model.lowercased().replacingOccurrences(of: " ", with: "")
        if normalizedName.contains(normalizedModel) {
            return vendor
        }
        return "\(vendor) · \(model)"
    }

    private func modelRow(
        name: String,
        subtitle: String,
        enabled: Bool,
        ready: Bool,
        isSelected: Bool,
        isDragging: Bool,
        onSelect: @escaping () -> Void,
        onToggle: @escaping (Bool) -> Void,
        onEdit: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 10) {
            Toggle("", isOn: Binding(get: { enabled }, set: onToggle))
                .labelsHidden()
                .toggleStyle(.checkbox)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(name)
                        .font(.body)
                        .foregroundStyle(enabled ? .primary : .secondary)
                        .lineLimit(1)
                    if !ready {
                        Text("未填凭据")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
        )
        .opacity(isDragging ? 0.35 : 1.0)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            onSelect()
            onEdit()
        }
        .onTapGesture {
            onSelect()
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .listRowInsets(EdgeInsets(top: 3, leading: 6, bottom: 3, trailing: 6))
    }

    private func listActionBar(
        canRemove: Bool,
        canEdit: Bool,
        addHelp: String,
        removeHelp: String,
        onAdd: @escaping () -> Void,
        onRemove: @escaping () -> Void,
        onEdit: @escaping () -> Void
    ) -> some View {
        HStack {
            AddRemoveSegmentedControl(
                canRemove: canRemove,
                addHelp: addHelp,
                removeHelp: removeHelp,
                onAdd: onAdd,
                onRemove: onRemove
            )
            .fixedSize()

            Spacer()

            Button("编辑…", action: onEdit)
                .controlSize(.small)
                .disabled(!canEdit)
        }
        .listRowInsets(EdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10))
    }

    @ViewBuilder
    private func modelContextMenu(
        enabled: Bool,
        canMoveUp: Bool,
        canMoveDown: Bool,
        onEdit: @escaping () -> Void,
        onToggleEnabled: @escaping () -> Void,
        onMoveUp: @escaping () -> Void,
        onMoveDown: @escaping () -> Void,
        onDelete: @escaping () -> Void
    ) -> some View {
        Button("编辑…", action: onEdit)
        Button(enabled ? "停用" : "启用", action: onToggleEnabled)
        if canMoveUp || canMoveDown {
            Divider()
            Button("上移", action: onMoveUp)
                .disabled(!canMoveUp)
            Button("下移", action: onMoveDown)
                .disabled(!canMoveDown)
        }
        Divider()
        Button("删除", role: .destructive, action: onDelete)
    }

    private func deleteASR(id: UUID) {
        store.update { cfg in
            cfg.asrProfiles.removeAll { $0.id == id }
        }
        if vm.selectedASRID == id {
            vm.selectedASRID = visibleASRProfiles.first?.id
        }
    }

    private func deleteLLM(id: UUID) {
        store.update { cfg in
            cfg.llmPipeline.profiles.removeAll { $0.id == id }
        }
        if vm.selectedLLMID == id {
            vm.selectedLLMID = store.config.llmPipeline.profiles.first?.id
        }
    }

    private func moveASR(id: UUID, offset: Int) {
        store.update { cfg in
            guard let idx = cfg.asrProfiles.firstIndex(where: { $0.id == id }) else { return }
            let target = idx + offset
            guard cfg.asrProfiles.indices.contains(target) else { return }
            cfg.asrProfiles.move(
                fromOffsets: IndexSet(integer: idx),
                toOffset: offset > 0 ? target + 1 : target
            )
        }
    }

    private func moveLLM(id: UUID, offset: Int) {
        store.update { cfg in
            guard let idx = cfg.llmPipeline.profiles.firstIndex(where: { $0.id == id }) else { return }
            let target = idx + offset
            guard cfg.llmPipeline.profiles.indices.contains(target) else { return }
            cfg.llmPipeline.profiles.move(
                fromOffsets: IndexSet(integer: idx),
                toOffset: offset > 0 ? target + 1 : target
            )
        }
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
                NativeSearchField(text: $vm.historySearchQuery, placeholder: "搜索历史记录")
                    .frame(maxWidth: 280)

                Spacer()

                Text("\(filtered.count) 条")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()

                Button("清空") {
                    vm.expandedHistoryIDs.removeAll()
                    historyStore.clear()
                }
                .controlSize(.small)
                .disabled(historyStore.entries.isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            if filtered.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: historyStore.entries.isEmpty ? "clock.arrow.circlepath" : "magnifyingglass")
                        .font(.system(size: 28, weight: .regular))
                        .foregroundStyle(.tertiary)
                    Text(historyStore.entries.isEmpty ? "暂无转写记录" : "没有匹配的记录")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                    Text(historyStore.entries.isEmpty ? "完成一次语音输入后，最近 500 条结果会保存在本机。" : "请尝试更换搜索关键词。")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(filtered) { entry in
                        historyEntryRow(entry)
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    private func historyEntryRow(_ entry: HistoryEntry) -> some View {
        let isExpanded = vm.expandedHistoryIDs.contains(entry.id)
        let isCopied = vm.copiedHistoryID == entry.id

        var metaParts: [String] = [formatHistoryTimestamp(entry.createdAt)]
        if let appName = entry.appName, !appName.isEmpty {
            metaParts.append(appName)
        }
        if let elapsed = entry.elapsedSeconds {
            metaParts.append(String(format: "%.1fs", elapsed))
        }
        if entry.copiedOnly {
            metaParts.append("仅剪贴板")
        }

        let timingTooltip: String? = {
            if let asrSec = entry.asrElapsedSeconds, let llmSec = entry.llmElapsedSeconds {
                return String(format: "听写 %.2fs · AI %.2fs", asrSec, llmSec)
            }
            if let asrSec = entry.asrElapsedSeconds {
                return String(format: "听写 %.2fs（未启用 AI 处理）", asrSec)
            }
            return nil
        }()

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                Text(entry.finalText)
                    .font(.body)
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
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("删除")
                }
            }

            HStack(spacing: 8) {
                if let timingTooltip {
                    Text(metaParts.joined(separator: " · "))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .help(timingTooltip)
                } else {
                    Text(metaParts.joined(separator: " · "))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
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
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.accentColor)
                }
            }

            if isExpanded && entry.hasAIChange {
                HStack(alignment: .top, spacing: 8) {
                    Rectangle()
                        .fill(Color(nsColor: .separatorColor))
                        .frame(width: 2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("识别原文")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.tertiary)
                        Text(entry.rawASRText)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(.vertical, 4)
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
            Section {
                LabeledContent("触发快捷键") {
                    ShortcutRecorderView(
                        binding: binding(\.trigger.hotkey),
                        onCapturingChanged: onCapturingShortcutChanged
                    )
                }

                Toggle("启用鼠标触发", isOn: binding(\.trigger.mouseEnabled))

                LabeledContent("鼠标触发按键") {
                    MouseButtonRecorderView(
                        button: binding(\.trigger.mouseButton),
                        onStartCapturing: onStartCapturingMouseButton,
                        onStopCapturing: onStopCapturingMouseButton
                    )
                }
                .disabled(!store.config.trigger.mouseEnabled)
            } header: {
                Text("快捷触发")
            } footer: {
                sectionFooter("若鼠标侧键被驱动拦截长按，请在驱动中留空该键，或改绑前进侧键 / 中键。")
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
                    LabeledContent("提示音量") {
                        HStack(spacing: 8) {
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
                                    SoundFeedback.previewStart(volume: store.config.behavior.soundVolume)
                                }
                            )
                            .frame(width: 150)

                            Text("\(Int((store.config.behavior.soundVolume * 100).rounded()))%")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 36, alignment: .trailing)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - General Tab (Launch, Output, Context & Permissions)

    private var generalTab: some View {
        Form {
            Section("启动") {
                Toggle("开机自启动", isOn: Binding(
                    get: { launchAtLogin.isEnabled },
                    set: { newValue in
                        if case .success(.requiresApproval) = launchAtLogin.setEnabled(newValue) {
                            launchAtLogin.openLoginItemsSettings()
                        }
                    }
                ))
                if launchAtLogin.requiresApproval {
                    LabeledContent("需要在系统设置「登录项」中允许") {
                        Button("打开登录项") {
                            launchAtLogin.openLoginItemsSettings()
                        }
                        .controlSize(.small)
                    }
                    .foregroundStyle(.orange)
                }
            }

            Section {
                Toggle("完成后胶囊显示耗时", isOn: binding(\.behavior.showElapsedTime))
                Toggle("无法确认上屏时保留到剪贴板", isOn: binding(\.behavior.copyToClipboardWhenNoTextInput))
            } header: {
                Text("上屏与胶囊")
            } footer: {
                sectionFooter("当目标输入框不可读或无焦点时，保留转写结果以便手动粘贴。")
            }

            Section {
                Toggle("包含活动应用名称", isOn: binding(\.behavior.includeAppContext))
                Toggle("包含光标前后文本", isOn: binding(\.behavior.includeCursorContext))
            } header: {
                Text("智能上下文")
            } footer: {
                sectionFooter("默认关闭；自动跳过密码框、密码管理器、终端及敏感文件窗口。")
            }

            Section("系统权限") {
                permissionRow(
                    title: "麦克风",
                    subtitle: "用于语音录入",
                    granted: vm.micGranted,
                    actionTitle: "申请 / 设置",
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
                    actionTitle: "打开设置",
                    action: {
                        _ = PermissionManager.requestInputMonitoring()
                        PermissionManager.openInputMonitoringSettings()
                    }
                )
                permissionRow(
                    title: "辅助功能",
                    subtitle: "用于自动粘贴转写结果",
                    granted: vm.axGranted,
                    actionTitle: "申请 / 设置",
                    action: {
                        _ = PermissionManager.requestAccessibilityPrompt()
                        PermissionManager.openAccessibilitySettings()
                    }
                )

                if vm.micGranted && vm.inputGranted && vm.axGranted && vm.tapMode != .active {
                    LabeledContent("快捷键监听尚未启动") {
                        Button("重试") {
                            onRestartInputMonitor()
                            refreshPermissions()
                        }
                        .controlSize(.small)
                    }
                    .foregroundStyle(.orange)
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - About Tab (App Identity, Updates, Support & Links)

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
        Form {
            Section {
                aboutIdentityRow
            }
            aboutUpdateSection
            aboutSupportAndLinksSection
        }
        .formStyle(.grouped)
    }

    private var aboutIdentityRow: some View {
        HStack(spacing: 14) {
            if let icon = AppMetadata.appIconImage {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 52, height: 52)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(AppMetadata.displayName())
                    .font(.title2.weight(.semibold))

                Text("纯原生 macOS 语音输入工具")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                Button {
                    SmartPaster.copyOnly("\(AppMetadata.displayName()) \(AppMetadata.formattedVersionWithBuild)")
                    vm.markVersionCopied()
                } label: {
                    HStack(spacing: 4) {
                        Text(vm.copiedVersionInfo ? "已复制版本信息" : "\(AppMetadata.formattedVersion) (\(AppMetadata.buildNumber))")
                            .font(.caption.monospaced())
                        if vm.copiedVersionInfo {
                            Image(systemName: "checkmark")
                                .font(.caption2.weight(.semibold))
                        }
                    }
                    .foregroundStyle(vm.copiedVersionInfo ? Color.green : Color.secondary)
                }
                .buttonStyle(.borderless)
                .help("点击复制版本号")
            }

            Spacer()
        }
        .padding(.vertical, 4)
    }

    private var aboutUpdateSection: some View {
        Section {
            HStack(spacing: 12) {
                updateStatusIcon

                VStack(alignment: .leading, spacing: 2) {
                    Text(updateStatusTitle)
                        .font(.body.weight(.medium))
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
                if !release.releaseNotes.isEmpty {
                    GroupBox {
                        ScrollView {
                            Text(release.releaseNotes)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 110)
                    }
                }

                updaterStatusRow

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
                    Button("打开 GitHub Releases") {
                        NSWorkspace.shared.open(AppMetadata.releasesURL)
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            }

            Toggle("启动时自动检查更新", isOn: binding(\.behavior.autoCheckForUpdates))
        } header: {
            Text("软件更新")
        } footer: {
            sectionFooter("每 24 小时最多检查一次，仅查询 GitHub Releases 公开版本号。")
        }
    }

    @ViewBuilder
    private var updateStatusIcon: some View {
        switch updateChecker.state {
        case .idle:
            Image(systemName: "arrow.triangle.2.circlepath.circle")
                .font(.title3)
                .foregroundStyle(.secondary)
        case .checking:
            ProgressView()
                .controlSize(.small)
                .frame(width: 20, height: 20)
        case .upToDate:
            Image(systemName: "checkmark.circle.fill")
                .font(.title3)
                .foregroundStyle(.green)
        case .updateAvailable:
            Image(systemName: "arrow.down.circle.fill")
                .font(.title3)
                .foregroundStyle(Color.accentColor)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title3)
                .foregroundStyle(.orange)
        }
    }

    @ViewBuilder
    private var updaterStatusRow: some View {
        switch appUpdater.installState {
        case .downloading(_, let progress, let bytesReceived, let totalBytes):
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("正在下载更新…")
                        .font(.caption.weight(.medium))
                    Spacer()
                    let receivedText = ByteCountFormatter.string(fromByteCount: max(0, bytesReceived), countStyle: .file)
                    if let totalBytes, totalBytes > 0 {
                        let totalText = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
                        Text("\(receivedText) / \(totalText)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    } else {
                        Text(receivedText)
                            .font(.caption.monospacedDigit())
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
        case .verifying(_, let stageDescription):
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(stageDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .readyToInstall(let prepared):
            Label("v\(prepared.release.version) 已校验完成，可立即安装并重启", systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
        case .installing:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("正在安装并重启 DotSay…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .failed(_, let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
                .lineLimit(2)
        case .idle:
            EmptyView()
        }
    }

    @ViewBuilder
    private func updatePrimaryActionButton(for release: AppReleaseInfo) -> some View {
        switch appUpdater.installState {
        case .readyToInstall:
            Button("安装并重启应用") {
                appUpdater.installAndRelaunch()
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
            if release.supportsInAppInstall {
                Button(release.formattedAssetSize.map { "立即更新 (\($0))" } ?? "立即更新") {
                    onStartInAppUpdate(release)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            } else {
                Button("前往下载") {
                    updateChecker.openDownloadOrReleasePage(for: release)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
    }

    private var updateStatusTitle: String {
        switch updateChecker.state {
        case .idle:
            return "尚未检查更新"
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
            return "当前版本 \(AppMetadata.formattedVersion)"
        case .checking:
            return "正在查询 GitHub Releases 最新版本…"
        case .upToDate(let checkedAt):
            let timeStr = Self.updateCheckTimeFormatter.string(from: checkedAt)
            return "上次检查 \(timeStr)"
        case .updateAvailable(let release):
            if let publishedAt = release.publishedAt {
                let dateStr = Self.releaseDateFormatter.string(from: publishedAt)
                return "当前 \(AppMetadata.formattedVersion) → 最新 v\(release.version) · \(dateStr)"
            }
            return "当前 \(AppMetadata.formattedVersion) → 最新 v\(release.version)"
        case .failed(let message):
            return message
        }
    }

    private var aboutSupportAndLinksSection: some View {
        Section("支持与链接") {
            LabeledContent("初次使用引导") {
                Button("打开引导…", action: onOpenOnboarding)
                    .controlSize(.small)
            }
            LabeledContent("本地配置文件") {
                Button("在访达中显示") {
                    NSWorkspace.shared.activateFileViewerSelecting([store.fileURL])
                }
                .controlSize(.small)
            }
            aboutLinkRow(title: "GitHub 项目主页", value: AppMetadata.repositorySlug) {
                NSWorkspace.shared.open(AppMetadata.repositoryURL)
            }
            aboutLinkRow(title: "发布版本与更新日志", value: "Releases") {
                NSWorkspace.shared.open(AppMetadata.releasesURL)
            }
            aboutLinkRow(title: "问题反馈与建议", value: "Issues") {
                NSWorkspace.shared.open(AppMetadata.issuesURL)
            }
            LabeledContent("开源协议", value: "MIT License")
        }
    }

    private func aboutLinkRow(title: String, value: String, action: @escaping () -> Void) -> some View {
        LabeledContent(title) {
            Button(value, action: action)
                .buttonStyle(.link)
        }
    }

    private func permissionRow(
        title: String,
        subtitle: String,
        granted: Bool,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        LabeledContent {
            if granted {
                Label("已授权", systemImage: "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(.green)
            } else {
                Button(actionTitle, action: action)
                    .controlSize(.small)
            }
        } label: {
            Text(title)
            Text(subtitle)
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
