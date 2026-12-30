import SwiftUI
import AppKit
import Combine

private struct OnboardingASREditRequest: Identifiable {
    let id = UUID()
    let profile: ASRProfile
    let isNew: Bool
}

private struct OnboardingLLMEditRequest: Identifiable {
    let id = UUID()
    let profile: LLMProfile
    let isNew: Bool
}

@MainActor
private final class OnboardingViewModel: ObservableObject {
    @Published var step: Int = 0
    @Published var isPinned: Bool = true
    @Published var micGranted: Bool = PermissionManager.microphoneGranted
    @Published var inputGranted: Bool = PermissionManager.inputMonitoringGranted
    @Published var axGranted: Bool = PermissionManager.accessibilityGranted
    @Published var editingASR: OnboardingASREditRequest?
    @Published var editingLLM: OnboardingLLMEditRequest?
    @Published var practiceText: String = ""
    var didAutoRestartTap: Bool = false

    func refreshPermissions(onAllGranted: () -> Void) {
        micGranted = PermissionManager.microphoneGranted
        inputGranted = PermissionManager.inputMonitoringGranted
        axGranted = PermissionManager.accessibilityGranted
        if micGranted && inputGranted && axGranted && !didAutoRestartTap {
            didAutoRestartTap = true
            onAllGranted()
        }
    }
}

public struct OnboardingView: View {
    @ObservedObject var store: ConfigStore
    var onPinChanged: (Bool) -> Void
    var onRestartInputMonitor: () -> Void
    var onOpenSettings: () -> Void
    var onFinish: () -> Void

    @StateObject private var vm = OnboardingViewModel()
    private let refreshTimer = Timer.publish(every: 0.8, on: .main, in: .common).autoconnect()

    public init(
        store: ConfigStore,
        onPinChanged: @escaping (Bool) -> Void,
        onRestartInputMonitor: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        onFinish: @escaping () -> Void
    ) {
        self.store = store
        self.onPinChanged = onPinChanged
        self.onRestartInputMonitor = onRestartInputMonitor
        self.onOpenSettings = onOpenSettings
        self.onFinish = onFinish
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            Group {
                switch vm.step {
                case 0: permissionsStep
                case 1: modelsStep
                default: practiceStep
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
            footerBar
        }
        .frame(width: 540, height: 480)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            vm.refreshPermissions(onAllGranted: onRestartInputMonitor)
            if !store.config.hasCompletedOnboarding
                && vm.micGranted && vm.inputGranted && vm.axGranted
                && !store.config.hasAnyValidASRProfile {
                vm.step = 1
            }
            vm.isPinned = (vm.step == 0)
            onPinChanged(vm.isPinned)
        }
        .onReceive(refreshTimer) { _ in
            if vm.step == 0 || vm.step == 2 {
                vm.refreshPermissions(onAllGranted: onRestartInputMonitor)
            }
        }
        .onChange(of: vm.step) { newStep in
            let shouldPin = (newStep == 0)
            vm.isPinned = shouldPin
            onPinChanged(shouldPin)
        }
        .onChange(of: vm.isPinned) { pinned in
            onPinChanged(pinned)
        }
        .sheet(item: $vm.editingASR) { req in
            ASRProfileEditorSheet(
                profile: req.profile,
                isNew: req.isNew,
                onSave: { saved in
                    store.update { cfg in
                        if saved.hasValidCredentials {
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
                onCancel: {
                    vm.editingASR = nil
                },
                existingProfiles: store.config.asrProfiles
            )
        }
        .sheet(item: $vm.editingLLM) { req in
            LLMProfileEditorSheet(
                profile: req.profile,
                systemPrompt: PolishPromptBuilder.systemPrompt(
                    preset: store.config.llmPipeline.polishPreset,
                    customPrompt: store.config.llmPipeline.effectiveCustomPrompt,
                    glossary: HotwordInjector.systemGlossary(store.config.llmPipeline.hotwords)
                ),
                isNew: req.isNew,
                onSave: { saved in
                    store.update { cfg in
                        cfg.llmPipeline.enabled = true
                        if saved.hasValidCredentials {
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
                onCancel: {
                    vm.editingLLM = nil
                }
            )
        }
    }

    // MARK: - Header & Footer

    private var headerBar: some View {
        HStack(spacing: 12) {
            if let icon = AppMetadata.appIconImage {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 32, height: 32)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("欢迎使用 DotSay")
                    .font(.headline)

                HStack(spacing: 6) {
                    stepLink(index: 0, title: "1. 系统权限")
                    Text("›").foregroundStyle(.tertiary).font(.caption)
                    stepLink(index: 1, title: "2. 听写模型")
                    Text("›").foregroundStyle(.tertiary).font(.caption)
                    stepLink(index: 2, title: "3. 试一试")
                }
            }

            Spacer()

            Button {
                vm.isPinned.toggle()
            } label: {
                Image(systemName: vm.isPinned ? "pin.fill" : "pin")
                    .font(.callout)
                    .foregroundStyle(vm.isPinned ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.borderless)
            .help("窗口置顶，切到系统设置时不消失")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private func stepLink(index: Int, title: String) -> some View {
        let isActive = vm.step == index
        let isDone = vm.step > index
        return Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                vm.step = index
            }
        } label: {
            Text(title)
                .font(.caption.weight(isActive ? .semibold : .regular))
                .foregroundStyle(isActive ? Color.accentColor : (isDone ? Color.primary : Color.secondary))
        }
        .buttonStyle(.plain)
    }

    private var footerBar: some View {
        HStack {
            if vm.step == 0 {
                Button("稍后设置") {
                    completeOnboarding()
                }
            } else {
                Button("上一步") {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        vm.step -= 1
                    }
                }
            }

            Spacer()

            if vm.step < 2 {
                Button("下一步") {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        vm.step += 1
                    }
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button("开始使用 DotSay") {
                    completeOnboarding()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    // MARK: - Step 0: Permissions

    private var permissionsStep: some View {
        Form {
            Section {
                permissionRow(
                    title: "麦克风",
                    subtitle: "用于录音转文字（待机时不采集）",
                    granted: vm.micGranted,
                    actionTitle: "授权"
                ) {
                    if PermissionManager.microphoneStatusText == "未申请" {
                        PermissionManager.requestMicrophone { _ in
                            vm.refreshPermissions(onAllGranted: onRestartInputMonitor)
                        }
                    } else {
                        PermissionManager.openMicrophoneSettings()
                    }
                }

                permissionRow(
                    title: "输入监控",
                    subtitle: "用于响应全局快捷键与鼠标侧键",
                    granted: vm.inputGranted,
                    actionTitle: "前往设置"
                ) {
                    _ = PermissionManager.requestInputMonitoring()
                    PermissionManager.openInputMonitoringSettings()
                }

                permissionRow(
                    title: "辅助功能",
                    subtitle: "用于自动粘贴转写结果",
                    granted: vm.axGranted,
                    actionTitle: "前往设置"
                ) {
                    _ = PermissionManager.requestAccessibilityPrompt()
                    PermissionManager.openAccessibilitySettings()
                }
            } header: {
                Text("先授予 3 项系统权限")
            } footer: {
                if vm.micGranted && vm.inputGranted && vm.axGranted {
                    Label("全部权限已就绪，点击「下一步」配置听写模型。", systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text("窗口会自动保持置顶，在系统设置中开启开关后状态会实时更新。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .formStyle(.grouped)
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

    // MARK: - Step 1: Models

    private var modelsStep: some View {
        let readyCloudASR = store.config.asrProfiles.filter {
            $0.kind != .localSenseVoice && $0.enabled && $0.hasValidCredentials
        }
        let readyLLM = store.config.llmPipeline.profiles.filter { $0.enabled && $0.hasValidCredentials }

        return Form {
            Section {
                LabeledContent {
                    Button(readyCloudASR.isEmpty ? "添加…" : "再添加一个…") {
                        vm.editingASR = OnboardingASREditRequest(profile: .doubaoDefault(name: "豆包流式 2.0"), isNew: true)
                    }
                    .controlSize(.small)
                } label: {
                    Text("听写模型（必选）")
                    Text(readyCloudASR.isEmpty
                        ? "支持火山豆包流式、阿里云百炼、DeepSeek 及自定义 API"
                        : "已就绪：\(readyCloudASR.map(\.name).joined(separator: "、"))")
                }

                LabeledContent {
                    Button(readyLLM.isEmpty ? "添加…" : "再添加一个…") {
                        vm.editingLLM = OnboardingLLMEditRequest(profile: .bailianDefault(name: "百炼 Qwen3.8-Flash"), isNew: true)
                    }
                    .controlSize(.small)
                } label: {
                    Text("AI 处理模型（可选）")
                    Text(readyLLM.isEmpty
                        ? "用于纠错与润色，不配置时直接输出原始听写文本"
                        : "已就绪：\(readyLLM.map(\.name).joined(separator: "、"))")
                }
            } header: {
                Text("配置听写模型")
            } footer: {
                HStack {
                    Text("填入自己的云端 API Key 即可开始使用。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("打开完整设置…") {
                        onOpenSettings()
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Step 2: Try It

    private var practiceStep: some View {
        let hotkeyBinding = store.config.trigger.hotkey
        let hotkeyLabel = hotkeyBinding?.displayLabel ?? "未设置"
        let mouseEnabled = store.config.trigger.mouseEnabled
        let mouseName = store.config.trigger.mouseButton.displayName
        let triggerSummary: String = {
            switch (hotkeyBinding != nil, mouseEnabled) {
            case (true, true):
                return "键盘 \(hotkeyLabel) 或鼠标「\(mouseName)」"
            case (true, false):
                return "键盘 \(hotkeyLabel)"
            case (false, true):
                return "鼠标「\(mouseName)」"
            case (false, false):
                return "请在「设置 → 触发」启用快捷键或鼠标触发"
            }
        }()
        let placeholderText: String = (hotkeyBinding != nil || mouseEnabled)
            ? "点击这里，按住 \(triggerSummary) 说一句话试试看…"
            : "请先在「设置 → 触发」启用快捷键或鼠标触发"

        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("试着说第一句话")
                    .font(.title3.weight(.semibold))
                Text("当前触发：\(triggerSummary) · 长按说话松手上屏，轻按切换免提。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ZStack(alignment: .topLeading) {
                TextEditor(text: $vm.practiceText)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color(nsColor: .textBackgroundColor)))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
                    )

                if vm.practiceText.isEmpty {
                    Text(placeholderText)
                        .font(.body)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 12)
                        .allowsHitTesting(false)
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
    }

    private func completeOnboarding() {
        store.update { cfg in
            cfg.hasCompletedOnboarding = true
        }
        onRestartInputMonitor()
        onFinish()
    }
}
