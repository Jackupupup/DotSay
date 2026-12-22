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
    @ObservedObject private var localASR = LocalASRManager.shared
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
            .padding(.horizontal, 24)
            .padding(.vertical, 18)

            Divider()
            footerBar
        }
        .frame(width: 540, height: 500)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            localASR.refreshInstallState()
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
                }
            )
        }
        .sheet(item: $vm.editingLLM) { req in
            LLMProfileEditorSheet(
                profile: req.profile,
                systemPrompt: store.config.llmPipeline.systemPrompt,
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
                    .frame(width: 36, height: 36)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("欢迎使用 DotSay")
                        .font(.headline)
                    Text(AppMetadata.formattedVersion)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule()
                                .fill(Color.secondary.opacity(0.12))
                        )
                }
                HStack(spacing: 6) {
                    stepPill(index: 0, title: "1. 系统权限")
                    Text("›").foregroundStyle(.tertiary).font(.caption)
                    stepPill(index: 1, title: "2. 听写模型")
                    Text("›").foregroundStyle(.tertiary).font(.caption)
                    stepPill(index: 2, title: "3. 试一试")
                }
            }

            Spacer()

            Button {
                vm.isPinned.toggle()
            } label: {
                Image(systemName: vm.isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(vm.isPinned ? Color.accentColor : Color.secondary)
                    .frame(width: 28, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(vm.isPinned ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.10))
                    )
            }
            .buttonStyle(.plain)
            .onboardingFocusEffectDisabled()
            .help("窗口置顶，切到系统设置时不消失")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private func stepPill(index: Int, title: String) -> some View {
        let isActive = vm.step == index
        let isDone = vm.step > index
        return Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                vm.step = index
            }
        } label: {
            Text(title)
                .font(.system(size: 11, weight: isActive ? .semibold : .regular))
                .foregroundStyle(isActive ? Color.accentColor : (isDone ? Color.primary : Color.secondary))
        }
        .buttonStyle(.plain)
        .onboardingFocusEffectDisabled()
    }

    private var footerBar: some View {
        HStack {
            if vm.step == 0 {
                Button("稍后设置") {
                    completeOnboarding()
                }
                .controlSize(.regular)
            } else {
                Button("上一步") {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        vm.step -= 1
                    }
                }
                .controlSize(.regular)
            }

            Spacer()

            if vm.step < 2 {
                Button("下一步") {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        vm.step += 1
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
            } else {
                Button("开始使用 DotSay") {
                    completeOnboarding()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    // MARK: - Step 0: Permissions

    private var permissionsStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("先授予 3 项系统权限")
                    .font(.title3.weight(.semibold))
                Text("引导窗口会自动保持置顶，去系统设置打开开关后状态会实时变绿。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            VStack(spacing: 10) {
                permissionCard(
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

                permissionCard(
                    title: "输入监控",
                    subtitle: "用于响应全局快捷键与鼠标侧键",
                    granted: vm.inputGranted,
                    actionTitle: "前往设置"
                ) {
                    _ = PermissionManager.requestInputMonitoring()
                    PermissionManager.openInputMonitoringSettings()
                }

                permissionCard(
                    title: "辅助功能",
                    subtitle: "用于自动粘贴转写结果与改词收录",
                    granted: vm.axGranted,
                    actionTitle: "前往设置"
                ) {
                    _ = PermissionManager.requestAccessibilityPrompt()
                    PermissionManager.openAccessibilitySettings()
                }
            }

            Spacer()

            if vm.micGranted && vm.inputGranted && vm.axGranted {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text("全部权限已就绪，点击「下一步」配置听写模型。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func permissionCard(
        title: String,
        subtitle: String,
        granted: Bool,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle.dashed")
                .font(.system(size: 18))
                .foregroundStyle(granted ? Color.green : Color.orange)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13.5, weight: .medium))
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if granted {
                Text("已授权")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.green)
            } else {
                Button(actionTitle, action: action)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(granted ? Color.green.opacity(0.28) : Color.secondary.opacity(0.18), lineWidth: 1)
        )
    }

    // MARK: - Step 1: Models

    private var modelsStep: some View {
        let readyCloudASR = store.config.asrProfiles.filter {
            $0.kind != .localSenseVoice && $0.enabled && $0.hasValidCredentials
        }
        let readyLLM = store.config.llmPipeline.profiles.filter { $0.enabled && $0.hasValidCredentials }

        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("配置听写模型")
                    .font(.title3.weight(.semibold))
                Text("没有 API Key 可直接下载免费本地模型离线使用；也可以填入自己的云端 API Key 获得更高准确率。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            localModelOnboardingCard

            modelSummaryCard(
                title: "云端 API 听写（自带 Key，可选）",
                summary: readyCloudASR.isEmpty
                    ? "支持豆包流式、百炼、DeepSeek、OpenAI 等，精度更高"
                    : "已就绪：\(readyCloudASR.map(\.name).joined(separator: "、"))",
                isReady: !readyCloudASR.isEmpty,
                buttonTitle: "+ 添加云端模型"
            ) {
                vm.editingASR = OnboardingASREditRequest(profile: .doubaoDefault(name: "豆包流式 2.0"), isNew: true)
            }

            modelSummaryCard(
                title: "AI 处理模型（纠错润色，可选）",
                summary: readyLLM.isEmpty
                    ? "可选配置，未填时直接输出原始听写文本"
                    : "已就绪：\(readyLLM.map(\.name).joined(separator: "、"))",
                isReady: !readyLLM.isEmpty,
                buttonTitle: "+ 添加 AI 模型"
            ) {
                vm.editingLLM = OnboardingLLMEditRequest(profile: .bailianDefault(name: "百炼 Qwen3.8-Flash"), isNew: true)
            }

            HStack {
                Spacer()
                Button("打开完整设置…") {
                    onOpenSettings()
                }
                .buttonStyle(.link)
                .font(.caption)
            }

            Spacer()
        }
    }

    private var isLocalSenseVoiceEnabled: Bool {
        store.config.asrProfiles.contains { $0.kind == .localSenseVoice && $0.enabled }
    }

    private var localModelOnboardingCard: some View {
        let state = localASR.installState
        let enabledInConfig = isLocalSenseVoiceEnabled
        let cardReady = state.isReady && enabledInConfig

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Circle()
                    .fill(cardReady || state.isReady ? Color.green : Color.orange)
                    .frame(width: 9, height: 9)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("本地离线听写（SenseVoice Small）")
                            .font(.system(size: 13.5, weight: .medium))
                        Text("免 API Key")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(Color.green)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.green.opacity(0.14)))
                    }
                    Text(localCardSubtitle(state: state, enabledInConfig: enabledInConfig))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Spacer()

                switch state {
                case .ready:
                    if enabledInConfig {
                        Text("已启用")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.green)
                    } else {
                        Button("立即启用") {
                            activateLocalSenseVoiceProfile()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                case .notInstalled:
                    Button("一键下载并启用") {
                        localASR.startDownload {
                            activateLocalSenseVoiceProfile()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                case .downloading:
                    Button("取消") {
                        localASR.cancelDownload()
                    }
                    .controlSize(.small)
                case .verifying:
                    ProgressView()
                        .controlSize(.small)
                case .failed:
                    Button("重试") {
                        localASR.startDownload {
                            activateLocalSenseVoiceProfile()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }

            if case .downloading(let stage, let progress, let received, let total) = state {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(stage)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(formatOnboardingByteProgress(received: received, total: total))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    if let progress {
                        ProgressView(value: progress)
                            .progressViewStyle(.linear)
                    } else {
                        ProgressView()
                            .progressViewStyle(.linear)
                    }
                }
                .padding(.leading, 21)
            } else if case .verifying(let stage) = state {
                Text(stage)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 21)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(cardReady ? Color.green.opacity(0.28) : Color.secondary.opacity(0.18), lineWidth: 1)
        )
    }

    private func localCardSubtitle(state: LocalASRInstallState, enabledInConfig: Bool) -> String {
        switch state {
        case .ready:
            return enabledInConfig
                ? "本地离线模型已就绪（SenseVoice Small）；若同时启用云端备用或 AI 润色，仍会使用对应云端接口"
                : "本地模型已下载，点击「立即启用」即可离线听写"
        case .notInstalled:
            return "免费离线 · 支持中英混排与标点（需下载约 168 MB）"
        case .downloading:
            return "下载完成后将自动启用"
        case .verifying:
            return "正在校验并安装本地组件…"
        case .failed(let message):
            return message
        }
    }

    private func formatOnboardingByteProgress(received: Int64, total: Int64?) -> String {
        let got = ByteCountFormatter.string(fromByteCount: received, countStyle: .file)
        if let total, total > 0 {
            let sum = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
            return "\(got) / \(sum)"
        }
        return got
    }

    private func activateLocalSenseVoiceProfile() {
        store.update { cfg in
            cfg.asrProfiles.removeAll { !$0.hasValidCredentials && $0.kind != .localSenseVoice }
            if let idx = cfg.asrProfiles.firstIndex(where: { $0.kind == .localSenseVoice }) {
                cfg.asrProfiles[idx].enabled = true
                if cfg.asrProfiles[idx].model.isEmpty {
                    cfg.asrProfiles[idx].model = LocalASRModelID.senseVoiceSmall
                }
            } else {
                cfg.asrProfiles.insert(.localSenseVoiceDefault(), at: 0)
            }
        }
    }

    private func modelSummaryCard(
        title: String,
        summary: String,
        isReady: Bool,
        buttonTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            Circle()
                .fill(isReady ? Color.green : Color.orange)
                .frame(width: 9, height: 9)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13.5, weight: .medium))
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer()

            Button(buttonTitle, action: action)
                .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 14)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.secondary.opacity(0.18), lineWidth: 1)
        )
    }

    // MARK: - Step 2: Try It

    private var practiceStep: some View {
        let hotkeyBinding = store.config.trigger.hotkey
        let hotkeyLabel = hotkeyBinding?.displayLabel ?? "未设置"
        let mouseEnabled = store.config.trigger.mouseEnabled
        let mouseName = store.config.trigger.mouseButton.displayName
        let mouseLabel = mouseEnabled ? mouseName : "未启用"
        let placeholderText: String = {
            switch (hotkeyBinding != nil, mouseEnabled) {
            case (true, true):
                return "点这里，按住 \(hotkeyLabel) 或鼠标「\(mouseName)」说一句话试试看…"
            case (true, false):
                return "点这里，按住 \(hotkeyLabel) 说一句话试试看…"
            case (false, true):
                return "点这里，按住鼠标「\(mouseName)」说一句话试试看…"
            case (false, false):
                return "请先在「设置 → 触发」启用快捷键或鼠标触发"
            }
        }()

        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("试着说第一句话")
                    .font(.title3.weight(.semibold))
                Text("点击下方文本框，长按说话松手上屏，轻按进入免提模式再按结束。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                triggerBadge(icon: "keyboard", label: "键盘：\(hotkeyLabel)")
                triggerBadge(icon: "computermouse", label: "鼠标：\(mouseLabel)")
                Spacer()
            }

            ZStack(alignment: .topLeading) {
                TextEditor(text: $vm.practiceText)
                    .font(.system(size: 13))
                    .padding(6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .textBackgroundColor)))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(Color.secondary.opacity(0.24), lineWidth: 1)
                    )

                if vm.practiceText.isEmpty {
                    Text(placeholderText)
                        .font(.system(size: 13))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 12)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private func triggerBadge(icon: String, label: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Text(label)
                .font(.system(size: 12, weight: .medium))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.secondary.opacity(0.12))
        )
    }

    private func completeOnboarding() {
        store.update { cfg in
            cfg.hasCompletedOnboarding = true
        }
        onRestartInputMonitor()
        onFinish()
    }
}

private extension View {
    @ViewBuilder
    func onboardingFocusEffectDisabled() -> some View {
        if #available(macOS 14.0, *) {
            self.focusEffectDisabled()
        } else {
            self
        }
    }
}
