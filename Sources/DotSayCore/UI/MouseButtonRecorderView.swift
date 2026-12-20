import SwiftUI
import AppKit

@MainActor
private final class MouseButtonRecorderModel: ObservableObject {
    @Published var isRecording = false
    var eventMonitor: Any?

    deinit {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }
}

public struct MouseButtonRecorderView: View {
    @Binding var button: MouseTriggerButton
    var onStartCapturing: (@escaping (MouseTriggerButton) -> Void) -> Void
    var onStopCapturing: () -> Void

    @StateObject private var model = MouseButtonRecorderModel()

    public init(
        button: Binding<MouseTriggerButton>,
        onStartCapturing: @escaping (@escaping (MouseTriggerButton) -> Void) -> Void,
        onStopCapturing: @escaping () -> Void
    ) {
        self._button = button
        self.onStartCapturing = onStartCapturing
        self.onStopCapturing = onStopCapturing
    }

    public var body: some View {
        HStack(spacing: 8) {
            if model.isRecording {
                Text("请按下目标鼠标键…")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .frame(minWidth: 148)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color.accentColor.opacity(0.12))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(Color.accentColor, lineWidth: 1)
                    )

                Button("取消") {
                    stopRecording()
                }
                .controlSize(.small)
            } else {
                Menu {
                    ForEach(MouseTriggerButton.presets) { preset in
                        Button {
                            button = preset
                        } label: {
                            HStack {
                                Text(preset.displayName)
                                if button == preset {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }

                    if !MouseTriggerButton.presets.contains(button) {
                        Button {
                            // Already selected custom button
                        } label: {
                            HStack {
                                Text(button.displayName)
                                Image(systemName: "checkmark")
                            }
                        }
                    }

                    Divider()

                    Button("录制按键…") {
                        startRecording()
                    }
                } label: {
                    Text(button.displayName)
                }
                .fixedSize()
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

    private func startRecording() {
        stopRecording()
        model.isRecording = true

        onStartCapturing { captured in
            Task { @MainActor in
                guard model.isRecording else { return }
                button = captured
                stopRecording()
            }
        }

        // Local fallback monitor when Input Monitoring isn't active yet, plus Esc cancellation
        model.eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.otherMouseDown, .keyDown]) { event in
            guard model.isRecording else { return event }
            if event.type == .keyDown && event.keyCode == 53 {
                stopRecording()
                return nil
            }
            if event.type == .otherMouseDown,
               let captured = MouseTriggerButton.fromButtonNumber(Int64(event.buttonNumber)) {
                button = captured
                stopRecording()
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
            onStopCapturing()
        }
    }
}
