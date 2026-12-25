import AppKit
import SwiftUI
import Combine

public enum SettingsTab: String, CaseIterable, Identifiable, Hashable {
    case models
    case history
    case triggers
    case general
    case about
    case diagnostics

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .models: return "模型"
        case .history: return "历史"
        case .triggers: return "触发"
        case .general: return "通用"
        case .diagnostics: return "日志"
        case .about: return "关于"
        }
    }

    public var sfSymbol: String {
        switch self {
        case .models: return "square.stack.3d.up"
        case .history: return "clock.arrow.circlepath"
        case .triggers: return "keyboard"
        case .general: return "gearshape"
        case .diagnostics: return "doc.text.magnifyingglass"
        case .about: return "info.circle"
        }
    }
}

@MainActor
public final class SettingsTabRouter: ObservableObject {
    @Published public var selectedTab: SettingsTab = .models

    public init() {}
}

@MainActor
public final class SettingsWindowController {
    private var window: NSWindow?
    private var closeObserver: NSObjectProtocol?
    private let store: ConfigStore
    private let historyStore: HistoryStore
    private let updateChecker: UpdateChecker
    private let appUpdater: AppUpdater
    private let tabRouter = SettingsTabRouter()
    private let onCapturingShortcutChanged: (Bool) -> Void
    private let onStartCapturingMouseButton: (@escaping (MouseTriggerButton) -> Void) -> Void
    private let onStopCapturingMouseButton: () -> Void
    private let onRestartInputMonitor: () -> Void
    private let onOpenOnboarding: () -> Void
    private let onOpenUpdateWindow: () -> Void
    private let onStartInAppUpdate: (AppReleaseInfo) -> Void
    private let inputMonitorMode: () -> GlobalInputMonitor.TapMode

    public init(
        store: ConfigStore,
        historyStore: HistoryStore,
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

    deinit {
        if let observer = closeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    public func show(tab: SettingsTab? = nil) {
        if let tab = tab {
            tabRouter.selectedTab = tab
        }

        if let window = window {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let rootView = SettingsView(
            store: store,
            historyStore: historyStore,
            tabRouter: tabRouter,
            updateChecker: updateChecker,
            appUpdater: appUpdater,
            onCapturingShortcutChanged: onCapturingShortcutChanged,
            onStartCapturingMouseButton: onStartCapturingMouseButton,
            onStopCapturingMouseButton: onStopCapturingMouseButton,
            onRestartInputMonitor: onRestartInputMonitor,
            onOpenOnboarding: onOpenOnboarding,
            onOpenUpdateWindow: onOpenUpdateWindow,
            onStartInAppUpdate: onStartInAppUpdate,
            inputMonitorMode: inputMonitorMode
        )
        let hosting = NSHostingController(rootView: rootView)
        let window = NSWindow(contentViewController: hosting)
        window.title = "DotSay 设置"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.setContentSize(NSSize(width: 660, height: 560))
        window.isReleasedWhenClosed = false
        window.center()

        removeCloseObserver()
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.onCapturingShortcutChanged(false)
                self?.onStopCapturingMouseButton()
            }
        }

        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func removeCloseObserver() {
        if let observer = closeObserver {
            NotificationCenter.default.removeObserver(observer)
            closeObserver = nil
        }
    }
}
