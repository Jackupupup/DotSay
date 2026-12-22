import Foundation
import CoreGraphics
import AppKit
import os

public final class GlobalInputMonitor {
    private static let logger = Logger(subsystem: "com.dotsay.app", category: "InputMonitor")
    public enum TapMode: Equatable, Sendable {
        case stopped
        case listenOnly
        case active

        public var displayText: String {
            switch self {
            case .active: return "运行中（完整拦截）"
            case .listenOnly: return "仅监听（需授予辅助功能）"
            case .stopped: return "未启动"
            }
        }
    }

    public var onPressDown: ((TriggerSource) -> Void)?
    public var onPressUp: ((TriggerSource) -> Void)?
    public var onCancel: (() -> Void)?
    public var onChordedKey: (() -> Void)?
    public var onReturnKeyDown: (() -> Void)?
    public var onTypingActivity: (() -> Void)?
    public var onCursorNavigation: (() -> Void)?

    private static let cursorNavigationKeyCodes: Set<UInt16> = [123, 124, 125, 126, 115, 119, 116, 121]
    public var onTapStatusChanged: ((TapMode) -> Void)?

    public private(set) var tapMode: TapMode = .stopped
    public var isRunning: Bool { tapMode != .stopped }

    private let stateLock = NSLock()
    private var config: TriggerConfig = TriggerConfig()
    private var isRecordingOrBusy = false
    private var isCapturingShortcut = false
    private var isCapturingMouseButton = false
    private var mouseButtonCaptureHandler: ((MouseTriggerButton) -> Void)?

    private var keyboardDownActive = false
    private var mouseDownActive = false
    private var hidMouseDownActive = false
    private var lastHIDMouseUpTime: CFAbsoluteTime = 0
    private var swallowNextEscUp = false

    private static let hidSyntheticCGEventSuppressSeconds: CFAbsoluteTime = 0.40

    private let logitechHIDMonitor = LogitechHIDMonitor()
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    public init() {
        logitechHIDMonitor.onButtonDown = { [weak self] button in
            self?.handleHIDMouseDown(button)
        }
        logitechHIDMonitor.onButtonUp = { [weak self] button in
            self?.handleHIDMouseUp(button)
        }
        logitechHIDMonitor.onAnyControlDown = { [weak self] cid in
            self?.handleHIDAnyControlDown(cid)
        }
    }

    deinit {
        stop()
    }

    public func updateConfig(_ newConfig: TriggerConfig) {
        stateLock.lock()
        config = newConfig
        if !newConfig.mouseEnabled {
            mouseDownActive = false
            hidMouseDownActive = false
        }
        if newConfig.hotkey == nil {
            keyboardDownActive = false
        }
        stateLock.unlock()
        logitechHIDMonitor.updateTargetButton(newConfig.mouseEnabled ? newConfig.mouseButton : nil)
    }

    public func setBusy(_ busy: Bool) {
        stateLock.lock()
        isRecordingOrBusy = busy
        stateLock.unlock()
    }

    public func setCapturingShortcut(_ capturing: Bool) {
        stateLock.lock()
        isCapturingShortcut = capturing
        if capturing {
            keyboardDownActive = false
            mouseDownActive = false
            hidMouseDownActive = false
        }
        stateLock.unlock()
    }

    public func startCapturingMouseButton(onCaptured: @escaping (MouseTriggerButton) -> Void) {
        stateLock.lock()
        isCapturingMouseButton = true
        mouseButtonCaptureHandler = onCaptured
        mouseDownActive = false
        hidMouseDownActive = false
        stateLock.unlock()
    }

    public func stopCapturingMouseButton() {
        stateLock.lock()
        isCapturingMouseButton = false
        mouseButtonCaptureHandler = nil
        stateLock.unlock()
    }

    @discardableResult
    public func start() -> Bool {
        if tapMode != .stopped { return true }

        let mask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.keyUp.rawValue) |
            (1 << CGEventType.flagsChanged.rawValue) |
            (1 << CGEventType.otherMouseDown.rawValue) |
            (1 << CGEventType.otherMouseUp.rawValue) |
            (1 << CGEventType.otherMouseDragged.rawValue)

        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        var resolvedMode: TapMode = .stopped
        var tapLocationLabel = "none"
        var createdTap: CFMachPort?

        if let activeHIDTap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: GlobalInputMonitor.eventTapCallback,
            userInfo: userInfo
        ) {
            createdTap = activeHIDTap
            resolvedMode = .active
            tapLocationLabel = "HID"
        } else if let activeSessionTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: GlobalInputMonitor.eventTapCallback,
            userInfo: userInfo
        ) {
            createdTap = activeSessionTap
            resolvedMode = .active
            tapLocationLabel = "Session"
        } else if let passiveHIDTap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: GlobalInputMonitor.eventTapCallback,
            userInfo: userInfo
        ) {
            createdTap = passiveHIDTap
            resolvedMode = .listenOnly
            tapLocationLabel = "HID"
        } else if let passiveSessionTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: GlobalInputMonitor.eventTapCallback,
            userInfo: userInfo
        ) {
            createdTap = passiveSessionTap
            resolvedMode = .listenOnly
            tapLocationLabel = "Session"
        }

        guard let tap = createdTap else {
            tapMode = .stopped
            onTapStatusChanged?(.stopped)
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        eventTap = tap
        runLoopSource = source

        if let source = source {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
        CGEvent.tapEnable(tap: tap, enable: true)
        tapMode = resolvedMode
        stateLock.lock()
        let currentConfig = config
        stateLock.unlock()
        logitechHIDMonitor.updateTargetButton(currentConfig.mouseEnabled ? currentConfig.mouseButton : nil)
        logitechHIDMonitor.start()
        Self.logger.notice("Started mode=\(resolvedMode.displayText, privacy: .public) loc=\(tapLocationLabel, privacy: .public)")
        onTapStatusChanged?(resolvedMode)
        return true
    }

    public func stop() {
        guard tapMode != .stopped || eventTap != nil else { return }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
        tapMode = .stopped

        logitechHIDMonitor.stop()

        stateLock.lock()
        keyboardDownActive = false
        mouseDownActive = false
        hidMouseDownActive = false
        isCapturingMouseButton = false
        mouseButtonCaptureHandler = nil
        lastHIDMouseUpTime = 0
        swallowNextEscUp = false
        stateLock.unlock()
        onTapStatusChanged?(.stopped)
    }

    private static let eventTapCallback: CGEventTapCallBack = { proxy, type, event, refcon in
        guard let refcon = refcon else {
            return Unmanaged.passUnretained(event)
        }
        let monitor = Unmanaged<GlobalInputMonitor>.fromOpaque(refcon).takeUnretainedValue()
        return monitor.handleEvent(proxy: proxy, type: type, event: event)
    }

    private func handleHIDAnyControlDown(_ cid: UInt16) {
        stateLock.lock()
        guard isCapturingMouseButton else {
            stateLock.unlock()
            return
        }
        guard let captured = MouseTriggerButton.fromLogitechCID(cid) else {
            stateLock.unlock()
            return
        }
        isCapturingMouseButton = false
        let handler = mouseButtonCaptureHandler
        mouseButtonCaptureHandler = nil
        lastHIDMouseUpTime = CFAbsoluteTimeGetCurrent()
        stateLock.unlock()

        DispatchQueue.main.async {
            handler?(captured)
        }
    }

    private func handleHIDMouseDown(_ button: MouseTriggerButton) {
        stateLock.lock()
        let currentConfig = config
        let capturing = isCapturingShortcut || isCapturingMouseButton
        guard !capturing && currentConfig.mouseEnabled && currentConfig.mouseButton == button else {
            stateLock.unlock()
            return
        }
        let alreadyDown = hidMouseDownActive || mouseDownActive
        hidMouseDownActive = true
        mouseDownActive = false // HID takes ownership so synthetic CGEvent UP won't prematurely stop hold
        stateLock.unlock()

        if !alreadyDown {
            DispatchQueue.main.async { [weak self] in
                self?.onPressDown?(.mouse)
            }
        }
    }

    private func handleHIDMouseUp(_ button: MouseTriggerButton) {
        stateLock.lock()
        let currentConfig = config
        guard currentConfig.mouseButton == button else {
            stateLock.unlock()
            return
        }
        let wasDown = hidMouseDownActive
        hidMouseDownActive = false
        if wasDown {
            lastHIDMouseUpTime = CFAbsoluteTimeGetCurrent()
        }
        stateLock.unlock()

        if wasDown {
            DispatchQueue.main.async { [weak self] in
                self?.onPressUp?(.mouse)
            }
        }
    }

    private func handleEvent(
        proxy: CGEventTapProxy,
        type: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        stateLock.lock()
        let currentConfig = config
        let busy = isRecordingOrBusy
        let capturing = isCapturingShortcut
        let capturingMouse = isCapturingMouseButton
        stateLock.unlock()

        if capturing {
            return Unmanaged.passUnretained(event)
        }

        if capturingMouse {
            if type == .otherMouseDown {
                let buttonNumber = event.getIntegerValueField(.mouseEventButtonNumber)
                if let captured = MouseTriggerButton.fromButtonNumber(buttonNumber) {
                    stateLock.lock()
                    isCapturingMouseButton = false
                    let handler = mouseButtonCaptureHandler
                    mouseButtonCaptureHandler = nil
                    stateLock.unlock()
                    DispatchQueue.main.async {
                        handler?(captured)
                    }
                    return nil
                }
            }
            return Unmanaged.passUnretained(event)
        }

        // Escape cancels active recording/processing; Return/Enter/Tab notifies post-paste edit learner (never swallowed)
        if type == .keyDown || type == .keyUp {
            let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            if type == .keyDown && !busy && (keyCode == 36 || keyCode == 76 || keyCode == 48) {
                DispatchQueue.main.async { [weak self] in
                    self?.onReturnKeyDown?()
                }
            } else if type == .keyUp && !busy && keyCode != 53 && keyCode != 36 && keyCode != 76 && keyCode != 48 {
                if Self.cursorNavigationKeyCodes.contains(keyCode) {
                    DispatchQueue.main.async { [weak self] in
                        self?.onCursorNavigation?()
                    }
                } else {
                    DispatchQueue.main.async { [weak self] in
                        self?.onTypingActivity?()
                    }
                }
            }
            if keyCode == 53 {
                if type == .keyDown && busy {
                    stateLock.lock()
                    swallowNextEscUp = true
                    stateLock.unlock()
                    DispatchQueue.main.async { [weak self] in
                        self?.onCancel?()
                    }
                    return nil
                } else if type == .keyUp {
                    stateLock.lock()
                    let shouldSwallow = swallowNextEscUp
                    swallowNextEscUp = false
                    stateLock.unlock()
                    if shouldSwallow {
                        return nil
                    }
                }
            }
        }

        // Mouse button trigger (swallowed before reaching downstream hooks / target app)
        if currentConfig.mouseEnabled,
           let targetButton = currentConfig.mouseButton.buttonNumber,
           type == .otherMouseDragged {
            let buttonNumber = event.getIntegerValueField(.mouseEventButtonNumber)
            if buttonNumber == targetButton {
                stateLock.lock()
                let active = mouseDownActive || hidMouseDownActive
                stateLock.unlock()
                if active {
                    return nil
                }
            }
        }

        if currentConfig.mouseEnabled,
           let targetButton = currentConfig.mouseButton.buttonNumber,
           (type == .otherMouseDown || type == .otherMouseUp) {
            let buttonNumber = event.getIntegerValueField(.mouseEventButtonNumber)
            let matched = buttonNumber == targetButton

            if matched {
                stateLock.lock()
                let hidOwns = hidMouseDownActive || (CFAbsoluteTimeGetCurrent() - lastHIDMouseUpTime < Self.hidSyntheticCGEventSuppressSeconds)
                stateLock.unlock()

                if hidOwns {
                    Self.logger.debug("OtherMouse type=\(type.rawValue, privacy: .public) btn=\(buttonNumber, privacy: .public) suppressedByHID=true")
                    return nil
                }

                Self.logger.debug("OtherMouse type=\(type.rawValue, privacy: .public) btn=\(buttonNumber, privacy: .public) target=\(targetButton, privacy: .public) matched=true")
                if type == .otherMouseDown {
                    logitechHIDMonitor.recheckDiversionNow()
                    stateLock.lock()
                    let alreadyDown = mouseDownActive
                    mouseDownActive = true
                    stateLock.unlock()
                    if !alreadyDown {
                        DispatchQueue.main.async { [weak self] in
                            self?.onPressDown?(.mouse)
                        }
                    }
                } else {
                    stateLock.lock()
                    let wasDown = mouseDownActive
                    mouseDownActive = false
                    stateLock.unlock()
                    if wasDown {
                        DispatchQueue.main.async { [weak self] in
                            self?.onPressUp?(.mouse)
                        }
                    }
                }
                return nil
            } else {
                Self.logger.debug("OtherMouse type=\(type.rawValue, privacy: .public) btn=\(buttonNumber, privacy: .public) target=\(targetButton, privacy: .public) matched=false")
            }
        }

        // Keyboard trigger
        if let binding = currentConfig.hotkey {
            if binding.isSingleModifier {
                if type == .flagsChanged {
                    let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
                    let currentFlags = HotkeyModifiers.normalized(event.flags)
                    guard let targetFlag = HotkeyModifiers.modifierFlag(forKeyCode: binding.keyCode) else {
                        return Unmanaged.passUnretained(event)
                    }

                    let flagIsDown = (currentFlags & targetFlag) != 0
                    let matchesKey = keyCode == binding.keyCode
                        || (HotkeyModifiers.isFnKeyCode(binding.keyCode) && HotkeyModifiers.isFnKeyCode(keyCode))

                    if matchesKey {
                        let hasOtherMods = (currentFlags & ~targetFlag) != 0

                        if flagIsDown && !hasOtherMods {
                            stateLock.lock()
                            let alreadyDown = keyboardDownActive
                            keyboardDownActive = true
                            stateLock.unlock()
                            if !alreadyDown {
                                DispatchQueue.main.async { [weak self] in
                                    self?.onPressDown?(.keyboard)
                                }
                            }
                        } else if !flagIsDown {
                            stateLock.lock()
                            let wasDown = keyboardDownActive
                            keyboardDownActive = false
                            stateLock.unlock()
                            if wasDown {
                                DispatchQueue.main.async { [weak self] in
                                    self?.onPressUp?(.keyboard)
                                }
                            }
                        } else if flagIsDown && hasOtherMods {
                            // Another modifier was pressed while holding single modifier
                            stateLock.lock()
                            let wasDown = keyboardDownActive
                            keyboardDownActive = false
                            stateLock.unlock()
                            if wasDown {
                                DispatchQueue.main.async { [weak self] in
                                    self?.onChordedKey?()
                                }
                            }
                        }
                    } else if !flagIsDown {
                        // Safety release if modifier flag cleared with a different keyCode
                        stateLock.lock()
                        let wasDown = keyboardDownActive
                        if wasDown {
                            keyboardDownActive = false
                        }
                        stateLock.unlock()
                        if wasDown {
                            DispatchQueue.main.async { [weak self] in
                                self?.onPressUp?(.keyboard)
                            }
                        }
                    }
                } else if type == .keyDown {
                    // User pressed a regular key while holding single modifier (e.g. Fn + Delete)
                    stateLock.lock()
                    let wasDown = keyboardDownActive
                    if wasDown {
                        keyboardDownActive = false
                    }
                    stateLock.unlock()
                    if wasDown {
                        DispatchQueue.main.async { [weak self] in
                            self?.onChordedKey?()
                        }
                    }
                }
            } else if type == .keyDown || type == .keyUp {
                let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
                let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
                let currentFlags = HotkeyModifiers.normalized(event.flags)

                if keyCode == binding.keyCode {
                    if type == .keyDown {
                        if currentFlags == binding.modifiers && !isRepeat {
                            stateLock.lock()
                            let alreadyDown = keyboardDownActive
                            keyboardDownActive = true
                            stateLock.unlock()
                            if !alreadyDown {
                                DispatchQueue.main.async { [weak self] in
                                    self?.onPressDown?(.keyboard)
                                }
                            }
                            return nil
                        } else if isRepeat {
                            stateLock.lock()
                            let down = keyboardDownActive
                            stateLock.unlock()
                            if down {
                                return nil
                            }
                        }
                    } else if type == .keyUp {
                        stateLock.lock()
                        let wasDown = keyboardDownActive
                        keyboardDownActive = false
                        stateLock.unlock()
                        if wasDown {
                            DispatchQueue.main.async { [weak self] in
                                self?.onPressUp?(.keyboard)
                            }
                            return nil
                        }
                    }
                }
            }
        }

        return Unmanaged.passUnretained(event)
    }
}
