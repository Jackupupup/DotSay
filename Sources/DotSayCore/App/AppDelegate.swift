import AppKit
import Combine

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let configStore = ConfigStore()
    private let updateChecker = UpdateChecker.shared
    private let appUpdater = AppUpdater.shared
    private lazy var coordinator = DictationCoordinator(configStore: configStore)
    private lazy var updateWindowController = UpdateWindowController(
        updateChecker: updateChecker,
        appUpdater: appUpdater
    )
    private var permissionRecoveryController: PermissionRecoveryWindowController?
    private lazy var onboardingController: OnboardingWindowController = OnboardingWindowController(
        store: configStore,
        onRestartInputMonitor: { [weak self] in
            self?.coordinator.restartInputMonitor()
        },
        onOpenSettings: { [weak self] in
            self?.settingsController.show()
        }
    )
    private lazy var settingsController: SettingsWindowController = SettingsWindowController(
        store: configStore,
        historyStore: coordinator.historyStore,
        updateChecker: updateChecker,
        appUpdater: appUpdater,
        onCapturingShortcutChanged: { [weak self] capturing in
            self?.coordinator.setCapturingShortcut(capturing)
        },
        onStartCapturingMouseButton: { [weak self] onCaptured in
            self?.coordinator.startCapturingMouseButton(onCaptured: onCaptured)
        },
        onStopCapturingMouseButton: { [weak self] in
            self?.coordinator.stopCapturingMouseButton()
        },
        onRestartInputMonitor: { [weak self] in
            self?.coordinator.restartInputMonitor()
        },
        onOpenOnboarding: { [weak self] in
            self?.onboardingController.show()
        },
        onOpenUpdateWindow: { [weak self] in
            self?.updateWindowController.showAndCheck()
        },
        onStartInAppUpdate: { [weak self] release in
            self?.updateWindowController.showAndStartUpdate(for: release)
        },
        inputMonitorMode: { [weak self] in
            self?.coordinator.inputMonitor.tapMode ?? .stopped
        }
    )

    private var statusItem: NSStatusItem?
    private var cancellables = Set<AnyCancellable>()

    public override init() {
        super.init()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupMainMenu()

        setupStatusItem()
        bindCoordinator()
        coordinator.start()

        if !configStore.config.hasCompletedOnboarding || !configStore.config.hasAnyValidASRProfile {
            onboardingController.show()
        }

        if let postUpdate = AppUpdater.consumePendingPostUpdateIfNeeded(currentVersion: AppMetadata.shortVersion),
           configStore.config.hasCompletedOnboarding {
            let allPermissionsGranted = PermissionManager.microphoneGranted
                && PermissionManager.inputMonitoringGranted
                && PermissionManager.accessibilityGranted
            if allPermissionsGranted {
                coordinator.hudController.showToast(
                    "DotSay 已更新至 \(AppMetadata.formattedVersion)",
                    isWarning: false,
                    duration: 2.2
                )
            } else {
                let controller = PermissionRecoveryWindowController(
                    updatedVersion: postUpdate.toVersion,
                    onRestartInputMonitor: { [weak self] in
                        self?.coordinator.restartInputMonitor()
                    }
                )
                permissionRecoveryController = controller
                controller.show()
            }
        }

        updateChecker.scheduleAutomaticCheckIfNeeded(
            enabled: configStore.config.behavior.autoCheckForUpdates
        )
    }

    public func applicationWillTerminate(_ notification: Notification) {
        coordinator.shutdown()
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        // App menu (kept hidden in .accessory mode; enables ⌘Q)
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        let aboutMenuItem = NSMenuItem(title: "关于 DotSay", action: #selector(openAboutTab), keyEquivalent: "")
        aboutMenuItem.target = self
        appMenu.addItem(aboutMenuItem)
        appMenu.addItem(.separator())
        let settingsMenuItem = NSMenuItem(title: "设置…", action: #selector(openSettings), keyEquivalent: ",")
        settingsMenuItem.target = self
        appMenu.addItem(settingsMenuItem)
        let checkUpdateMenuItem = NSMenuItem(title: "检查更新…", action: #selector(checkForUpdatesFromMenu), keyEquivalent: "")
        checkUpdateMenuItem.target = self
        appMenu.addItem(checkUpdateMenuItem)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 DotSay", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // Edit menu (enables ⌘Z / ⇧⌘Z / ⌘X / ⌘C / ⌘V / ⌘A in TextField, SecureField, and TextEditor)
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // Window menu (enables ⌘W to close Settings window)
        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        self.statusItem = item
        updateStatusIcon(coordinator.iconState)
    }

    private func bindCoordinator() {
        coordinator.$iconState
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                self?.updateStatusIcon(state)
            }
            .store(in: &cancellables)
    }

    private func updateStatusIcon(_ state: CoordinatorIconState) {
        guard let button = statusItem?.button else { return }
        button.image = MenuBarIconRenderer.image(for: state, appearance: button.effectiveAppearance)
        button.toolTip = "DotSay \(AppMetadata.formattedVersion) — \(coordinator.statusText)"
    }

    private func makeMenuItem(title: String, action: Selector?, keyEquivalent: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.image = nil
        if #available(macOS 27.0, *) {
            item.preferredImageVisibility = .hidden
        }
        return item
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        LaunchAtLoginManager.shared.refresh()

        let needsAttention = coordinator.iconState == .attention
        let monitorStopped = !coordinator.inputMonitor.isRunning
        if needsAttention || monitorStopped {
            if needsAttention {
                let warnItem = makeMenuItem(title: coordinator.statusText, action: #selector(openSettings))
                warnItem.target = self
                menu.addItem(warnItem)
            }
            if monitorStopped {
                let restartItem = makeMenuItem(title: "重启输入监听", action: #selector(restartMonitor))
                restartItem.target = self
                menu.addItem(restartItem)
            }
            menu.addItem(.separator())
        }

        let pasteRecentItem = makeMenuItem(title: "最近转写", action: nil)
        let recentEntries = Array(coordinator.historyStore.entries.prefix(10))
        if recentEntries.isEmpty {
            pasteRecentItem.isEnabled = false
        } else {
            let submenu = NSMenu()
            for (index, entry) in recentEntries.enumerated() {
                let text = entry.finalText
                let singleLine = text
                    .replacingOccurrences(of: "\r\n", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let preview = singleLine.count > 46 ? String(singleLine.prefix(46)) + "…" : singleLine
                let item = makeMenuItem(
                    title: preview,
                    action: #selector(pasteHistoryItem(_:)),
                    keyEquivalent: index == 0 ? "v" : ""
                )
                item.target = self
                item.tag = index
                item.toolTip = text
                submenu.addItem(item)
            }
            submenu.addItem(.separator())
            let allHistoryItem = makeMenuItem(title: "查看全部历史…", action: #selector(openHistoryTab))
            allHistoryItem.target = self
            submenu.addItem(allHistoryItem)
            let clearItem = makeMenuItem(title: "清空记录", action: #selector(clearHistory))
            clearItem.target = self
            submenu.addItem(clearItem)
            pasteRecentItem.submenu = submenu
        }
        menu.addItem(pasteRecentItem)

        let retranscribeTitle = coordinator.hasRetryableFailedAudio ? "重试上次转写" : "重新转写上一次录音"
        let retranscribeItem = makeMenuItem(title: retranscribeTitle, action: #selector(retryLastFailedTranscription))
        retranscribeItem.target = self
        retranscribeItem.isEnabled = coordinator.hasRetryableFailedAudio || coordinator.hasLastRecording
        menu.addItem(retranscribeItem)

        menu.addItem(.separator())

        let launchItem = makeMenuItem(title: "开机自启动", action: #selector(toggleLaunchAtLogin))
        launchItem.target = self
        launchItem.state = LaunchAtLoginManager.shared.isEnabled ? .on : .off
        menu.addItem(launchItem)

        menu.addItem(.separator())

        let settingsItem = makeMenuItem(title: "设置…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let updateTitle: String
        switch appUpdater.installState {
        case .readyToInstall(let prepared):
            updateTitle = "安装 v\(prepared.release.version) 并重启…"
        case .downloading(let release, let progress, _, _):
            if let progress {
                updateTitle = "正在下载 v\(release.version) (\(Int((progress * 100).rounded()))%)…"
            } else {
                updateTitle = "正在下载 v\(release.version)…"
            }
        case .verifying:
            updateTitle = "正在准备更新…"
        case .installing:
            updateTitle = "正在安装更新…"
        case .idle, .failed:
            if let release = updateChecker.availableRelease {
                updateTitle = "发现新版本 v\(release.version)…"
            } else {
                updateTitle = "检查更新…"
            }
        }
        let updateItem = makeMenuItem(title: updateTitle, action: #selector(checkForUpdatesFromMenu))
        updateItem.target = self
        menu.addItem(updateItem)

        let aboutItem = makeMenuItem(title: "关于 DotSay", action: #selector(openAboutTab))
        aboutItem.target = self
        menu.addItem(aboutItem)

        menu.addItem(.separator())

        let quitItem = makeMenuItem(title: "退出 DotSay", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    @objc private func pasteHistoryItem(_ sender: NSMenuItem) {
        let index = sender.tag
        guard coordinator.recentHistory.indices.contains(index) else { return }
        let text = coordinator.recentHistory[index]
        let delayMs = configStore.config.behavior.pasteRestoreDelayMs
        let clipboardFallbackEnabled = configStore.config.behavior.copyToClipboardWhenNoTextInput
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 60_000_000)
            let result = await SmartPaster.insertSanitized(
                text, restoreDelayMs: delayMs, keepClipboardAfterPaste: clipboardFallbackEnabled
            )
            if result.method == .copiedFallback {
                coordinator.hudController.showToast("已复制到剪贴板", isWarning: false, duration: 1.4)
            } else if result.pasteFailed {
                coordinator.hudController.showToast("自动粘贴失败 · 可从历史复制", isWarning: true, duration: 2.2)
            }
        }
    }

    @objc private func clearHistory() {
        coordinator.clearHistory()
    }

    @objc private func openHistoryTab() {
        settingsController.show(tab: .history)
    }

    @objc private func retryLastFailedTranscription() {
        coordinator.retryLastFailedTranscription()
    }

    @objc private func openSettings() {
        settingsController.show()
    }

    @objc private func openAboutTab() {
        settingsController.show(tab: .about)
    }

    @objc private func checkForUpdatesFromMenu() {
        updateWindowController.showAndCheck()
    }

    @objc private func toggleLaunchAtLogin() {
        let target = !LaunchAtLoginManager.shared.isEnabled
        switch LaunchAtLoginManager.shared.setEnabled(target) {
        case .success(.requiresApproval):
            LaunchAtLoginManager.shared.openLoginItemsSettings()
            coordinator.hudController.showToast("请在系统设置「登录项」中允许 DotSay", isWarning: true, duration: 2.2)
        case .success:
            break
        case .failure(let error):
            coordinator.hudController.showToast("开机自启动设置失败：\(error.localizedDescription)", isWarning: true, duration: 2.2)
        }
    }

    @objc private func restartMonitor() {
        let ok = coordinator.restartInputMonitor()
        coordinator.hudController.showToast(ok ? "输入监听已重启" : "请先授予输入监控权限", isWarning: !ok, duration: 1.4)
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
