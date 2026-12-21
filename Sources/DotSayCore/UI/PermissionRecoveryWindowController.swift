import AppKit
import Combine
import SwiftUI

@MainActor
public final class PermissionRecoveryWindowController {
    private var window: NSWindow?
    private var closeObserver: NSObjectProtocol?
    private let updatedVersion: String
    private let onRestartInputMonitor: () -> Void

    public init(
        updatedVersion: String,
        onRestartInputMonitor: @escaping () -> Void
    ) {
        self.updatedVersion = updatedVersion
        self.onRestartInputMonitor = onRestartInputMonitor
    }

    deinit {
        if let observer = closeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    public func show() {
        if let window = window {
            window.level = .floating
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let rootView = PermissionRecoveryView(
            updatedVersion: updatedVersion,
            onPinChanged: { [weak self] pinned in
                self?.setFloating(pinned)
            },
            onRestartInputMonitor: onRestartInputMonitor,
            onClose: { [weak self] in
                self?.close()
            }
        )
        let hosting = NSHostingController(rootView: rootView)
        let window = NSWindow(contentViewController: hosting)
        window.title = "恢复系统权限"
        window.styleMask = [.titled, .closable]
        window.setContentSize(NSSize(width: 480, height: 400))
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.moveToActiveSpace]
        window.level = .floating
        window.center()

        removeCloseObserver()
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleWindowWillClose()
            }
        }

        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    public func setFloating(_ floating: Bool) {
        window?.level = floating ? .floating : .normal
    }

    public func close() {
        removeCloseObserver()
        window?.level = .normal
        window?.close()
        window = nil
    }

    private func handleWindowWillClose() {
        removeCloseObserver()
        window?.level = .normal
        window = nil
    }

    private func removeCloseObserver() {
        if let observer = closeObserver {
            NotificationCenter.default.removeObserver(observer)
            closeObserver = nil
        }
    }
}

@MainActor
private final class PermissionRecoveryViewModel: ObservableObject {
    @Published var isPinned: Bool = true
    @Published var micGranted: Bool = PermissionManager.microphoneGranted
    @Published var inputGranted: Bool = PermissionManager.inputMonitoringGranted
    @Published var axGranted: Bool = PermissionManager.accessibilityGranted
    private var didAutoRestart = false
    private var autoCloseTask: Task<Void, Never>?

    var allGranted: Bool {
        micGranted && inputGranted && axGranted
    }

    func refresh(onAllGranted: @escaping () -> Void, onAutoClose: @escaping () -> Void) {
        micGranted = PermissionManager.microphoneGranted
        inputGranted = PermissionManager.inputMonitoringGranted
        axGranted = PermissionManager.accessibilityGranted

        if allGranted && !didAutoRestart {
            didAutoRestart = true
            onAllGranted()
            autoCloseTask?.cancel()
            autoCloseTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                guard self != nil, !Task.isCancelled else { return }
                onAutoClose()
            }
        }
    }

    func cancelAutoClose() {
        autoCloseTask?.cancel()
        autoCloseTask = nil
    }
}

private struct PermissionRecoveryView: View {
    let updatedVersion: String
    var onPinChanged: (Bool) -> Void
    var onRestartInputMonitor: () -> Void
    var onClose: () -> Void

    @StateObject private var vm = PermissionRecoveryViewModel()
    private let refreshTimer = Timer.publish(every: 0.8, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            VStack(alignment: .leading, spacing: 12) {
                Text("由于开源版本暂未经过 Apple 正式签名，更新后系统需要重新确认以下权限：")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(spacing: 8) {
                    permissionRow(
                        title: "麦克风",
                        subtitle: "用于录音转文字（待机时不采集）",
                        granted: vm.micGranted,
                        actionTitle: "前往设置"
                    ) {
                        if PermissionManager.microphoneStatusText == "未申请" {
                            PermissionManager.requestMicrophone { _ in
                                vm.refresh(onAllGranted: onRestartInputMonitor, onAutoClose: onClose)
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
                        subtitle: "用于自动粘贴转写结果与改词收录",
                        granted: vm.axGranted,
                        actionTitle: "前往设置"
                    ) {
                        _ = PermissionManager.requestAccessibilityPrompt()
                        PermissionManager.openAccessibilitySettings()
                    }
                }

                if vm.allGranted {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text("全部权限已恢复，快捷键与语音输入已就绪")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.green)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.green.opacity(0.10))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.green.opacity(0.25), lineWidth: 1)
                    )
                } else {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "lightbulb.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.orange)
                            .padding(.top, 1)
                        Text("提示：如果系统设置里 DotSay 的开关仍显示为开启，但此处仍提示未就绪，请先选中 DotSay 点左下角「-」删除旧条目，再点「+」重新添加（或先关再开开关）。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.orange.opacity(0.08))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.orange.opacity(0.22), lineWidth: 1)
                    )
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)

            Divider()

            HStack {
                Button("稍后处理") {
                    vm.cancelAutoClose()
                    onClose()
                }
                Spacer()
                if vm.allGranted {
                    Button("开始使用") {
                        vm.cancelAutoClose()
                        onClose()
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button("重启输入监听") {
                        onRestartInputMonitor()
                        vm.refresh(onAllGranted: onRestartInputMonitor, onAutoClose: onClose)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: 480, height: 400)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            onPinChanged(vm.isPinned)
            vm.refresh(onAllGranted: onRestartInputMonitor, onAutoClose: onClose)
        }
        .onReceive(refreshTimer) { _ in
            vm.refresh(onAllGranted: onRestartInputMonitor, onAutoClose: onClose)
        }
        .onChange(of: vm.isPinned) { pinned in
            onPinChanged(pinned)
        }
        .onDisappear {
            vm.cancelAutoClose()
        }
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            if let icon = AppMetadata.appIconImage {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 36, height: 36)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text("DotSay 已更新至 v\(updatedVersion)")
                    .font(.headline)
                Text("配置与历史已保留")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.green)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 1.5)
                    .background(
                        Capsule()
                            .fill(Color.green.opacity(0.14))
                    )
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
            .recoveryFocusEffectDisabled()
            .help("窗口置顶，切到系统设置时不消失")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private func permissionRow(
        title: String,
        subtitle: String,
        granted: Bool,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle.dashed")
                .font(.system(size: 17))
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
                Text("已就绪")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.green)
            } else {
                Button(actionTitle, action: action)
                    .controlSize(.small)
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
                .stroke(granted ? Color.green.opacity(0.28) : Color.secondary.opacity(0.18), lineWidth: 1)
        )
    }
}

private extension View {
    @ViewBuilder
    func recoveryFocusEffectDisabled() -> some View {
        if #available(macOS 14.0, *) {
            self.focusEffectDisabled()
        } else {
            self
        }
    }
}
