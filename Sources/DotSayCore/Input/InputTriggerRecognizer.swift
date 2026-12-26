public enum InjectedEventMarker { public static let dotsay: Int64 = 0x44534159 }

import Foundation

public enum InputEvent: Equatable, Sendable {
    case flagsChanged(keyCode: UInt16, rawFlags: UInt64)
    case keyDown(keyCode: UInt16, rawFlags: UInt64, isRepeat: Bool)
    case keyUp(keyCode: UInt16, rawFlags: UInt64)
    case leftMouseDown
    case rightMouseDown
    case mouseDown(button: Int64)
    case mouseUp(button: Int64)
    case mouseDragged(button: Int64)
}

public enum InputSignal: Equatable, Sendable {
    case pressDown(TriggerSource)
    case pressUp(TriggerSource)
    case cancel
    case chorded
    case capturedMouseButton(MouseTriggerButton)
}

public struct InputDecision: Equatable, Sendable {
    public let swallow: Bool
    public let signal: InputSignal?
    public init(swallow: Bool, signal: InputSignal? = nil) { self.swallow = swallow; self.signal = signal }
}

public struct InputTriggerRecognizer: Sendable {
    private var keyboardDown = false
    private var mouseDown = false
    private var swallowEscUp = false
    private var capturingMouse = false
    private var capturingShortcut = false

    public init() {}
    public mutating func reset() { keyboardDown = false; mouseDown = false; swallowEscUp = false }
    public mutating func setCapturingShortcut(_ value: Bool) { capturingShortcut = value; if value { reset() } }
    public mutating func setCapturingMouse(_ value: Bool) { capturingMouse = value; if value { reset() } }

    public mutating func handle(_ event: InputEvent, config: TriggerConfig, isBusy: Bool) -> InputDecision {
        if capturingShortcut { return InputDecision(swallow: false) }
        switch event {
        case .leftMouseDown, .rightMouseDown:
            if keyboardDown {
                keyboardDown = false
                return InputDecision(swallow: false, signal: .chorded)
            }
            return InputDecision(swallow: false)
        case .mouseDown(let button):
            if capturingMouse, let captured = MouseTriggerButton.fromButtonNumber(button) {
                capturingMouse = false
                return InputDecision(swallow: true, signal: .capturedMouseButton(captured))
            }
            guard config.mouseEnabled, config.mouseButton.buttonNumber == button else { return InputDecision(swallow: false) }
            mouseDown = true
            return InputDecision(swallow: true, signal: .pressDown(.mouse))
        case .mouseUp(let button), .mouseDragged(let button):
            guard config.mouseEnabled, config.mouseButton.buttonNumber == button, mouseDown else { return InputDecision(swallow: false) }
            if case .mouseUp = event { mouseDown = false; return InputDecision(swallow: true, signal: .pressUp(.mouse)) }
            return InputDecision(swallow: true)
        case .flagsChanged(let keyCode, let rawFlags):
            guard config.keyboardEnabled, let binding = config.hotkey, binding.isSingleModifier,
                  keyCode == binding.keyCode || (HotkeyModifiers.isFnKeyCode(binding.keyCode) && HotkeyModifiers.isFnKeyCode(keyCode)),
                  let flag = HotkeyModifiers.modifierFlag(forKeyCode: binding.keyCode) else { return InputDecision(swallow: false) }
            let down = (rawFlags & HotkeyModifiers.deviceModifierMask(forKeyCode: binding.keyCode, fallback: flag)) != 0
            if down && !keyboardDown { keyboardDown = true; return InputDecision(swallow: false, signal: .pressDown(.keyboard)) }
            if !down && keyboardDown { keyboardDown = false; return InputDecision(swallow: false, signal: .pressUp(.keyboard)) }
            return InputDecision(swallow: false)
        case .keyDown(let keyCode, let rawFlags, let isRepeat):
            if keyCode == 53 && isBusy { swallowEscUp = true; return InputDecision(swallow: true, signal: .cancel) }
            guard config.keyboardEnabled, let binding = config.hotkey else { return InputDecision(swallow: false) }
            if binding.isSingleModifier {
                if keyboardDown {
                    keyboardDown = false
                    return InputDecision(swallow: false, signal: .chorded)
                }
                return InputDecision(swallow: false)
            }
            if keyCode == binding.keyCode {
                guard HotkeyModifiers.normalized(rawFlags) == binding.modifiers else { return InputDecision(swallow: false) }
                if isRepeat && keyboardDown { return InputDecision(swallow: true) }
                if !isRepeat && !keyboardDown {
                    keyboardDown = true
                    return InputDecision(swallow: true, signal: .pressDown(.keyboard))
                }
                return InputDecision(swallow: keyboardDown)
            }
            if keyboardDown {
                keyboardDown = false
                return InputDecision(swallow: false, signal: .chorded)
            }
            return InputDecision(swallow: false)
        case .keyUp(let keyCode, _):
            if keyCode == 53 && swallowEscUp { swallowEscUp = false; return InputDecision(swallow: true) }
            guard config.keyboardEnabled, let binding = config.hotkey, !binding.isSingleModifier, keyCode == binding.keyCode, keyboardDown else { return InputDecision(swallow: false) }
            keyboardDown = false
            return InputDecision(swallow: true, signal: .pressUp(.keyboard))
        }
    }
}
