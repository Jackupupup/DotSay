import AppKit
import SwiftUI
import Combine

public enum SettingsTab: String, CaseIterable, Identifiable, Hashable {
    case models
    case triggers
    case general
    case history
    case diagnostics
    case about

    public var id: String { rawValue }

    public var toolbarIdentifier: NSToolbarItem.Identifier {
        NSToolbarItem.Identifier("dotsay.settings.\(rawValue)")
    }

    public var title: String {
        switch self {
        case .models: return "模型"
        case .triggers: return "触发"
        case .general: return "通用"
        case .history: return "历史"
        case .diagnostics: return "日志"
        case .about: return "关于"
        }
    }

    public var sfSymbol: String {
        switch self {
        case .models: return "square.stack.3d.up"
        case .triggers: return "keyboard"
        case .general: return "gearshape"
        case .history: return "clock.arrow.circlepath"
        case .diagnostics: return "doc.text.magnifyingglass"
        case .about: return "info.circle"
        }
    }
}

@MainActor
public final class SettingsTabRouter: ObservableObject {
    private static let lastTabKey = "dotsay.settings.lastSelectedTab"

    @Published public var selectedTab: SettingsTab {
        didSet {
            UserDefaults.standard.set(selectedTab.rawValue, forKey: Self.lastTabKey)
        }
    }

    public init() {
        if let raw = UserDefaults.standard.string(forKey: Self.lastTabKey),
           let saved = SettingsTab(rawValue: raw) {
            self.selectedTab = saved
        } else {
            self.selectedTab = .models
        }
    }
}

@MainActor
public final class SettingsWindowController: NSObject, NSToolbarDelegate {
    private var window: NSWindow?
    private var closeObserver: NSObjectProtocol?
    private var tabCancellable: AnyCancellable?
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
        super.init()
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
            syncWindowChrome(for: tabRouter.selectedTab, window: window)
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
        // Settings panes are sized to their content and use the standard macOS preference toolbar.
        // Keeping the window non-resizable avoids a pane-dependent layout becoming awkward at
        // arbitrary sizes, and matches the behavior people expect from macOS settings windows.
        window.styleMask = [.titled, .closable]
        window.toolbarStyle = .preference

        let toolbar = NSToolbar(identifier: "DotSaySettingsToolbar")
        toolbar.delegate = self
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        toolbar.displayMode = .iconAndLabel
        window.toolbar = toolbar

        syncWindowChrome(for: tabRouter.selectedTab, window: window)
        window.setContentSize(NSSize(width: 760, height: 600))
        window.isReleasedWhenClosed = false
        window.center()

        tabCancellable = tabRouter.$selectedTab
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak window] selected in
                guard let window = window else { return }
                self?.syncWindowChrome(for: selected, window: window)
            }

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

    private func syncWindowChrome(for tab: SettingsTab, window: NSWindow) {
        window.title = tab.title
        if window.toolbar?.selectedItemIdentifier != tab.toolbarIdentifier {
            window.toolbar?.selectedItemIdentifier = tab.toolbarIdentifier
        }
    }

    @objc private func selectToolbarTab(_ sender: NSToolbarItem) {
        guard let tab = SettingsTab.allCases.first(where: { $0.toolbarIdentifier == sender.itemIdentifier }) else {
            return
        }
        tabRouter.selectedTab = tab
    }

    public func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsTab.allCases.map(\.toolbarIdentifier)
    }

    public func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsTab.allCases.map(\.toolbarIdentifier)
    }

    public func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsTab.allCases.map(\.toolbarIdentifier)
    }

    public func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        guard let tab = SettingsTab.allCases.first(where: { $0.toolbarIdentifier == itemIdentifier }) else {
            return nil
        }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = tab.title
        item.paletteLabel = tab.title
        item.image = NSImage(systemSymbolName: tab.sfSymbol, accessibilityDescription: tab.title)
        item.target = self
        item.action = #selector(selectToolbarTab(_:))
        return item
    }

    private func removeCloseObserver() {
        if let observer = closeObserver {
            NotificationCenter.default.removeObserver(observer)
            closeObserver = nil
        }
    }
}
