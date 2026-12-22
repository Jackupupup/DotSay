import AppKit
import SwiftUI

@MainActor
public final class OnboardingWindowController {
    private var window: NSWindow?
    private var closeObserver: NSObjectProtocol?
    private let store: ConfigStore
    private let onRestartInputMonitor: () -> Void
    private let onOpenSettings: () -> Void

    public init(
        store: ConfigStore,
        onRestartInputMonitor: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void
    ) {
        self.store = store
        self.onRestartInputMonitor = onRestartInputMonitor
        self.onOpenSettings = onOpenSettings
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

        let rootView = OnboardingView(
            store: store,
            onPinChanged: { [weak self] pinned in
                self?.setFloating(pinned)
            },
            onRestartInputMonitor: onRestartInputMonitor,
            onOpenSettings: onOpenSettings,
            onFinish: { [weak self] in
                self?.close()
            }
        )
        let hosting = NSHostingController(rootView: rootView)
        let window = NSWindow(contentViewController: hosting)
        window.title = "DotSay 引导"
        window.styleMask = [.titled, .closable]
        window.setContentSize(NSSize(width: 540, height: 500))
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
        if PermissionManager.microphoneGranted
            && PermissionManager.inputMonitoringGranted
            && PermissionManager.accessibilityGranted
            && store.config.hasAnyValidASRProfile
            && !store.config.hasCompletedOnboarding {
            store.update { $0.hasCompletedOnboarding = true }
        }
    }

    private func removeCloseObserver() {
        if let observer = closeObserver {
            NotificationCenter.default.removeObserver(observer)
            closeObserver = nil
        }
    }
}
