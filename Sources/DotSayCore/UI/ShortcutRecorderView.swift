import SwiftUI
import AppKit
import CoreGraphics

@MainActor
private final class ShortcutRecorderModel: ObservableObject {
    @Published var isRecording = false
    var eventMonitor: Any?
    var pendingSingleModifierKeyCode: UInt16?
    var modifierWasChorded = false

    deinit {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }
}

public struct ShortcutRecorderView: View {
    @Binding var binding: HotkeyBinding?
    var onCapturingChanged: (Bool) -> Void

    @StateObject private var model = ShortcutRecorderModel()

    public init(binding: Binding<HotkeyBinding?>, onCapturingChanged: @escaping (Bool) -> Void) {
        self._binding = binding
        self.onCapturingChanged = onCapturingChanged
    }

    public var body: some View {
        HStack(spacing: 8) {
            if model.isRecording {
                Button {
                    stopRecording()
                } label: {
                    Text(displayText)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(Color.accentColor)
                        .frame(minWidth: 140)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.accentColor.opacity(0.12))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Color.accentColor, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)

                Button("取消") {
                    stopRecording()
                }
                .controlSize(.small)
            } else {
                Button {
                    startRecording()
                } label: {
                    Text(displayText)
                        .frame(minWidth: 120)
                }
                .controlSize(.regular)

                if binding != nil {
                    Button("清除") {
                        binding = nil
                    }
                    .controlSize(.small)
                }
            }
        }
        .onDisappear {
            if model.isRecording {
                stopRecording()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { _ in
            if model.isRecording {
                stopRecording()
            }
        }
    }

    private var displayText: String {
        if model.isRecording {
            return "请按下目标键或组合键…"
        }
        return binding?.displayLabel ?? "未设置（点击录入）"
    }

    private func startRecording() {
        stopRecording()
        model.isRecording = true
        model.pendingSingleModifierKeyCode = nil
        model.modifierWasChorded = false
        onCapturingChanged(true)

        model.eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            if event.type == .flagsChanged {
                handleFlagsChanged(event)
                return nil
            } else if event.type == .keyDown {
                handleKeyDown(event)
                return nil
            }
            return event
        }
    }

    private func stopRecording() {
        if let monitor = model.eventMonitor {
            NSEvent.removeMonitor(monitor)
            model.eventMonitor = nil
        }
        if model.isRecording {
            model.isRecording = false
            onCapturingChanged(false)
        }
        model.pendingSingleModifierKeyCode = nil
        model.modifierWasChorded = false
    }

    private func handleFlagsChanged(_ event: NSEvent) {
        let keyCode = event.keyCode
        let cgFlags = CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))
        let normalized = HotkeyModifiers.normalized(cgFlags)
        guard let targetFlag = HotkeyModifiers.modifierFlag(forKeyCode: keyCode) else { return }

        let isDown = (normalized & targetFlag) != 0
        if isDown {
            let otherMods = normalized & ~targetFlag
            if otherMods == 0 && model.pendingSingleModifierKeyCode == nil {
                model.pendingSingleModifierKeyCode = keyCode
                model.modifierWasChorded = false
            } else {
                model.modifierWasChorded = true
            }
        } else {
            if model.pendingSingleModifierKeyCode == keyCode && !model.modifierWasChorded {
                let label = HotkeyModifiers.displayName(forKeyCode: keyCode)
                binding = HotkeyBinding(
                    keyCode: keyCode,
                    modifiers: targetFlag,
                    isSingleModifier: true,
                    displayLabel: label
                )
                stopRecording()
            } else if normalized == 0 {
                model.pendingSingleModifierKeyCode = nil
                model.modifierWasChorded = false
            }
        }
    }

    private func handleKeyDown(_ event: NSEvent) {
        let keyCode = event.keyCode
        let cgFlags = CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))
        let normalized = HotkeyModifiers.normalized(cgFlags)

        if keyCode == 53 && normalized == 0 {
            stopRecording()
            return
        }

        model.modifierWasChorded = true
        model.pendingSingleModifierKeyCode = nil

        let label = HotkeyModifiers.formatCombo(keyCode: keyCode, modifiers: normalized)
        binding = HotkeyBinding(
            keyCode: keyCode,
            modifiers: normalized,
            isSingleModifier: false,
            displayLabel: label
        )
        stopRecording()
    }
}
