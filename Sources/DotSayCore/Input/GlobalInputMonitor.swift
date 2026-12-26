import Foundation
import CoreGraphics
import AppKit

public final class TapContext {
    public let generation: UInt64
    public init(generation: UInt64) { self.generation = generation }
}

public enum EventTapValidation {
    public static func accepts(mask: CGEventMask, required: CGEventMask) -> Bool {
        (mask & required) == required
    }
}

public final class GlobalInputMonitor {
    public enum TapMode: Equatable, Sendable { case stopped, listenOnly, active
        public var displayText: String { switch self { case .stopped: "未启动"; case .listenOnly: "仅监听（需授予辅助功能）"; case .active: "运行中（完整拦截）" } }
    }
    public var onPressDown: ((TriggerSource) -> Void)?
    public var onPressUp: ((TriggerSource) -> Void)?
    public var onCancel: (() -> Void)?
    public var onChordedKey: (() -> Void)?
    public var onTapStatusChanged: ((TapMode) -> Void)?
    public private(set) var tapMode: TapMode = .stopped
    public var isRunning: Bool { tapMode != .stopped }
    private let lock = NSLock()
    private var config = TriggerConfig()
    private var busy = false
    private var recognizer = InputTriggerRecognizer()
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var thread: Thread?
    private var runLoop: CFRunLoop?
    private var capturingMouse = false
    private var mouseHandler: ((MouseTriggerButton) -> Void)?
    private var generation: UInt64 = 0
    private var tapContext: TapContext?

    public init() {}
    deinit { stop() }
    public func updateConfig(_ value: TriggerConfig) { lock.lock(); config = value; lock.unlock() }
    public func setBusy(_ value: Bool) { lock.lock(); busy = value; lock.unlock() }
    public func setCapturingShortcut(_ value: Bool) { lock.lock(); recognizer.setCapturingShortcut(value); lock.unlock() }
    public func startCapturingMouseButton(onCaptured: @escaping (MouseTriggerButton) -> Void) { lock.lock(); capturingMouse = true; mouseHandler = onCaptured; recognizer.setCapturingMouse(true); lock.unlock() }
    public func stopCapturingMouseButton() { lock.lock(); capturingMouse = false; mouseHandler = nil; recognizer.setCapturingMouse(false); lock.unlock() }

    @discardableResult public func start() -> Bool {
        guard tapMode == .stopped else { return true }
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue) | (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.leftMouseDown.rawValue) | (1 << CGEventType.rightMouseDown.rawValue) | (1 << CGEventType.otherMouseDown.rawValue) | (1 << CGEventType.otherMouseUp.rawValue) | (1 << CGEventType.otherMouseDragged.rawValue)
        generation &+= 1
        tapContext = TapContext(generation: generation)
        let info = Unmanaged.passUnretained(self).toOpaque()
        guard let created = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask, callback: Self.callback, userInfo: info) ?? CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: mask, callback: Self.callback, userInfo: info) else { tapMode = .stopped; onTapStatusChanged?(.stopped); return false }
        guard EventTapValidation.accepts(mask: mask, required: mask) else { CFMachPortInvalidate(created); return false }
        tap = created; tapMode = .active
        thread = Thread { [weak self] in
            guard let self else { return }
            let rl = CFRunLoopGetCurrent(); self.runLoop = rl
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, created, 0); self.source = source
            if let source { CFRunLoopAddSource(rl, source, .commonModes) }
            CGEvent.tapEnable(tap: created, enable: true); CFRunLoopRun()
        }
        thread?.name = "com.dotsay.input-tap"; thread?.qualityOfService = .userInteractive; thread?.start()
        onTapStatusChanged?(.active); return true
    }
    public func stop() { guard tapMode != .stopped else { return }; if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }; if let rl = runLoop { CFRunLoopStop(rl) }; tap = nil; source = nil; thread = nil; runLoop = nil; tapContext = nil; tapMode = .stopped; lock.lock(); recognizer.reset(); lock.unlock(); onTapStatusChanged?(.stopped) }
    private static let callback: CGEventTapCallBack = { _, type, event, refcon in
        guard let refcon else { return Unmanaged.passUnretained(event) }
        return Unmanaged<GlobalInputMonitor>.fromOpaque(refcon).takeUnretainedValue().handle(type, event)
    }
    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput { if let tap { CGEvent.tapEnable(tap: tap, enable: true) }; return Unmanaged.passUnretained(event) }
        if event.getIntegerValueField(.eventSourceUserData) == 0x44534159 { return Unmanaged.passUnretained(event) }
        lock.lock(); let cfg = config; let isBusy = busy; let input: InputEvent?
        switch type { case .leftMouseDown: input = .leftMouseDown; case .rightMouseDown: input = .rightMouseDown; case .flagsChanged: input = .flagsChanged(keyCode: UInt16(event.getIntegerValueField(.keyboardEventKeycode)), rawFlags: event.flags.rawValue); case .keyDown: input = .keyDown(keyCode: UInt16(event.getIntegerValueField(.keyboardEventKeycode)), rawFlags: event.flags.rawValue, isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0); case .keyUp: input = .keyUp(keyCode: UInt16(event.getIntegerValueField(.keyboardEventKeycode)), rawFlags: event.flags.rawValue); case .otherMouseDown: input = .mouseDown(button: event.getIntegerValueField(.mouseEventButtonNumber)); case .otherMouseUp: input = .mouseUp(button: event.getIntegerValueField(.mouseEventButtonNumber)); case .otherMouseDragged: input = .mouseDragged(button: event.getIntegerValueField(.mouseEventButtonNumber)); default: input = nil }
        guard let input else { lock.unlock(); return Unmanaged.passUnretained(event) }
        let decision = recognizer.handle(input, config: cfg, isBusy: isBusy); let handler = mouseHandler; lock.unlock()
        if let signal = decision.signal { CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { [weak self] in guard let self else { return }; switch signal { case .pressDown(let source): self.onPressDown?(source); case .pressUp(let source): self.onPressUp?(source); case .cancel: self.onCancel?(); case .chorded: self.onChordedKey?(); case .capturedMouseButton(let button): handler?(button) } }; CFRunLoopWakeUp(CFRunLoopGetMain()) }
        return decision.swallow ? nil : Unmanaged.passUnretained(event)
    }
}
