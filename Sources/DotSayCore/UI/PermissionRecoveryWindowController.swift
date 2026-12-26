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

            Form {
                Section {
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
                        subtitle: "用于自动粘贴转写结果",
                        granted: vm.axGranted,
                        actionTitle: "前往设置"
                    ) {
                        _ = PermissionManager.requestAccessibilityPrompt()
                        PermissionManager.openAccessibilitySettings()
                    }
                } header: {
                    Text("更新后需要重新确认以下权限")
                } footer: {
                    if vm.allGranted {
                        Label("全部权限已恢复，快捷键与语音输入已就绪。", systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "info.circle")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.top, 1)
                            Text("若系统设置中开关仍为开启但此处未就绪，请先选中 DotSay 点「-」移除，再点「+」重新添加。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .formStyle(.grouped)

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
        .frame(width: 480, height: 380)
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
                    .frame(width: 32, height: 32)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("DotSay 已更新至 v\(updatedVersion)")
                    .font(.headline)
                Text("配置与历史已保留")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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

    private func permissionRow(
        title: String,
        subtitle: String,
        granted: Bool,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        LabeledContent {
            if granted {
                Label("已就绪", systemImage: "checkmark.circle.fill")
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
}
