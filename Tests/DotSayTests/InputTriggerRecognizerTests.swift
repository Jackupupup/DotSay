import Testing
import CoreGraphics
@testable import DotSayCore

@Suite("Input trigger recognizer")
struct InputTriggerRecognizerTests {
    @Test func modifierChordAndMouseClickCancelPress() {
        var recognizer = InputTriggerRecognizer()
        let config = TriggerConfig(hotkey: .fnKey)
        #expect(recognizer.handle(.flagsChanged(keyCode: 63, rawFlags: CGEventFlags.maskSecondaryFn.rawValue), config: config, isBusy: false).signal == .pressDown(.keyboard))
        #expect(recognizer.handle(.leftMouseDown, config: config, isBusy: false).signal == .chorded)
    }

    @Test func boundMouseIsSwallowedAndUnboundMousePasses() {
        var recognizer = InputTriggerRecognizer()
        let config = TriggerConfig(hotkey: nil, mouseButton: .back)
        #expect(recognizer.handle(.mouseDown(button: 3), config: config, isBusy: false).swallow)
        #expect(recognizer.handle(.mouseUp(button: 3), config: config, isBusy: false).swallow)
        #expect(!recognizer.handle(.mouseDown(button: 4), config: config, isBusy: false).swallow)
    }

    @Test func rightAndLeftModifierMasksRemainIndependent() {
        var recognizer = InputTriggerRecognizer()
        let config = TriggerConfig(hotkey: HotkeyBinding(keyCode: 61, modifiers: 0, isSingleModifier: true, displayLabel: "右 ⌥"))
        #expect(recognizer.handle(.flagsChanged(keyCode: 61, rawFlags: 0x10), config: config, isBusy: false).signal == .pressDown(.keyboard))
        #expect(recognizer.handle(.flagsChanged(keyCode: 58, rawFlags: 0x08), config: config, isBusy: false).signal == nil)
    }
}

extension InputTriggerRecognizerTests {
    @Test func ordinaryBindingRepeatDoesNotCancelAsChord() {
        var recognizer = InputTriggerRecognizer()
        let binding = HotkeyBinding(keyCode: 80, modifiers: 0, isSingleModifier: false, displayLabel: "F19")
        let config = TriggerConfig(hotkey: binding)
        #expect(recognizer.handle(.keyDown(keyCode: 80, rawFlags: 0, isRepeat: false), config: config, isBusy: false).signal == .pressDown(.keyboard))
        let repeatDecision = recognizer.handle(.keyDown(keyCode: 80, rawFlags: 0, isRepeat: true), config: config, isBusy: false)
        #expect(repeatDecision.swallow)
        #expect(repeatDecision.signal == nil)
    }
}
