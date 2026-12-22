import Foundation
import AppKit
import SwiftUI
import ApplicationServices

public enum HUDToastStyle: Equatable, Sendable {
    case success
    case warning
    case error
}

public enum HUDContentState: Equatable {
    case recording(mode: RecordingMode)
    case processing(stage: String)
    case toast(message: String, style: HUDToastStyle)
    case actionToast(message: String, actionIcon: String, actionTooltip: String)

    var kindKey: String {
        switch self {
        case .recording(let mode): return "rec-\(mode.rawValue)"
        case .processing: return "proc"
        case .toast(_, let style):
            switch style {
            case .success: return "ok"
            case .warning: return "warn"
            case .error: return "err"
            }
        case .actionToast: return "act-toast"
        }
    }
}

enum HUDMetrics {
    static let canvasWidth: CGFloat = 680
    static let canvasHeight: CGFloat = 104
    static let capsuleHeight: CGFloat = 36
    static let horizontalPadding: CGFloat = 30 // 15 left + 15 right
    static let maxTextWidth: CGFloat = 176
    static let maxToastWidth: CGFloat = 460
    static let maxActionToastWidth: CGFloat = 620
    static let toastChromeWidth: CGFloat = 60 // 30 padding + icon + spacing + kerning margin
    static let actionToastChromeWidth: CGFloat = 98 // 30 padding + icon + 2×8 spacing + 22 undo button + kerning margin
    static let textFont = NSFont.systemFont(ofSize: 12.5, weight: .medium)

    static func measureTextWidth(_ text: String) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        return ceil((text as NSString).size(withAttributes: [.font: textFont]).width)
    }

    static func targetPillWidth(
        for content: HUDContentState,
        measuredTextWidth: CGFloat,
        hasText: Bool,
        maxWidth: CGFloat = maxActionToastWidth
    ) -> CGFloat {
        switch content {
        case .recording:
            if !hasText {
                return 78
            }
            let textSlot = min(maxTextWidth, measuredTextWidth + 2)
            return max(78, textSlot + horizontalPadding)
        case .processing(let stage):
            return max(96, min(220, measureTextWidth(stage) + 56))
        case .toast(let message, _):
            return max(82, min(min(maxToastWidth, maxWidth), measureTextWidth(message) + toastChromeWidth))
        case .actionToast(let message, _, _):
            return max(120, min(min(maxActionToastWidth, maxWidth), measureTextWidth(message) + actionToastChromeWidth))
        }
    }
}

/// Maintains a bounded sliding window over streaming ASR text and compensates `scrollOffset`
/// whenever leading characters are trimmed so the visible right edge never jumps.
public struct HUDStreamingTextWindow: Equatable {
    public static let maxWindowChars: Int = 96
    public static let trimmedWindowChars: Int = 72

    public private(set) var displayStartOffset: Int = 0
    public private(set) var displayText: String = ""
    public private(set) var measuredWidth: CGFloat = 0
    public var scrollOffset: CGFloat = 0
    public let maxTextWidth: CGFloat

    public init(maxTextWidth: CGFloat = 176) {
        self.maxTextWidth = maxTextWidth
    }

    public var targetScrollOffset: CGFloat {
        max(0, measuredWidth - maxTextWidth)
    }

    public mutating func reset() {
        displayStartOffset = 0
        displayText = ""
        measuredWidth = 0
        scrollOffset = 0
    }

    public mutating func update(fullText: String, measureWidth: (String) -> CGFloat) {
        let cleaned = fullText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            reset()
            return
        }

        if cleaned.count <= Self.maxWindowChars {
            displayStartOffset = 0
            displayText = cleaned
            measuredWidth = measureWidth(cleaned)
            scrollOffset = min(scrollOffset, targetScrollOffset)
            return
        }

        let desiredStart = cleaned.count - Self.trimmedWindowChars
        if desiredStart > displayStartOffset {
            let dropCount = desiredStart - displayStartOffset
            if dropCount < displayText.count {
                let kept = String(displayText.dropFirst(dropCount))
                let droppedWidth = max(0, measuredWidth - measureWidth(kept))
                scrollOffset = max(0, scrollOffset - droppedWidth)
            } else {
                scrollOffset = 0
            }
            displayStartOffset = desiredStart
        } else if displayStartOffset > cleaned.count {
            displayStartOffset = desiredStart
        }

        displayText = String(cleaned.dropFirst(displayStartOffset))
        measuredWidth = measureWidth(displayText)
        scrollOffset = min(scrollOffset, targetScrollOffset)
    }
}

@MainActor
public final class HUDViewModel: ObservableObject {
    @Published public var isVisible: Bool = false
    @Published public var isRendered: Bool = false
    @Published public var content: HUDContentState = .recording(mode: .pushToTalk)
    @Published public var animTime: TimeInterval = 0.0
    @Published public var smoothedLevel: Float = 0.0
    @Published public var partialText: String = ""
    @Published public var measuredTextWidth: CGFloat = 0.0
    @Published public var animatedPillWidth: CGFloat = 78.0
    @Published public var animatedScrollOffset: CGFloat = 0.0
    public var onToastAction: (() -> Void)?
    public var maxAvailablePillWidth: CGFloat = HUDMetrics.maxActionToastWidth

    private var rawLevel: Float = 0.0
    private var textWindow = HUDStreamingTextWindow(maxTextWidth: HUDMetrics.maxTextWidth)
    private var frameTimer: Timer?
    private var lastTickDate: Date?

    deinit {
        frameTimer?.invalidate()
    }

    public func startAnimationLoop(snapWidth: Bool) {
        if snapWidth {
            animatedPillWidth = currentTargetPillWidth()
            animatedScrollOffset = currentTargetScrollOffset()
        }
        guard frameTimer == nil else { return }
        lastTickDate = Date()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tickFrame()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        frameTimer = timer
    }

    public func stopAnimationLoop() {
        frameTimer?.invalidate()
        frameTimer = nil
        lastTickDate = nil
    }

    public func updateRawLevel(_ raw: Float) {
        let clamped = max(0.0, min(1.0, raw))
        let gated: Float = clamped < 0.035 ? 0.0 : clamped
        rawLevel = gated
        // Fast attack immediately when a louder audio chunk arrives
        if gated > smoothedLevel {
            smoothedLevel += (gated - smoothedLevel) * 0.45
        }
    }

    public func setPartialText(_ newText: String) {
        textWindow.scrollOffset = animatedScrollOffset
        textWindow.update(fullText: newText, measureWidth: HUDMetrics.measureTextWidth)
        partialText = textWindow.displayText
        measuredTextWidth = textWindow.measuredWidth
        animatedScrollOffset = textWindow.scrollOffset
    }

    public func resetLiveMetrics() {
        rawLevel = 0.0
        smoothedLevel = 0.0
        textWindow.reset()
        partialText = ""
        measuredTextWidth = 0.0
        animatedScrollOffset = 0.0
    }

    private func currentTargetPillWidth() -> CGFloat {
        HUDMetrics.targetPillWidth(
            for: content,
            measuredTextWidth: measuredTextWidth,
            hasText: !partialText.isEmpty,
            maxWidth: maxAvailablePillWidth
        )
    }

    private func currentTargetScrollOffset() -> CGFloat {
        guard case .recording = content, !partialText.isEmpty else { return 0 }
        return max(0, measuredTextWidth - HUDMetrics.maxTextWidth)
    }

    private func tickFrame() {
        let now = Date()
        let rawDt = lastTickDate.map { now.timeIntervalSince($0) } ?? (1.0 / 60.0)
        lastTickDate = now
        let dt = min(1.0 / 30.0, max(1.0 / 120.0, rawDt))

        animTime += dt

        // Continuous smooth audio level decay between packets
        let levelAlpha = Float(1.0 - exp(-dt * (rawLevel > smoothedLevel ? 18.0 : 8.5)))
        let nextLevel = smoothedLevel + (rawLevel - smoothedLevel) * levelAlpha
        smoothedLevel = nextLevel < 0.008 ? 0.0 : nextLevel

        // Sub-pixel smooth pill width interpolation
        let targetWidth = currentTargetPillWidth()
        let widthDiff = targetWidth - animatedPillWidth
        if abs(widthDiff) < 0.15 {
            if animatedPillWidth != targetWidth {
                animatedPillWidth = targetWidth
            }
        } else {
            let widthFactor = CGFloat(1.0 - exp(-dt * 11.5))
            animatedPillWidth += widthDiff * widthFactor
        }

        // Sub-pixel smooth horizontal text scroll interpolation
        let targetScroll = currentTargetScrollOffset()
        let scrollDiff = targetScroll - animatedScrollOffset
        if abs(scrollDiff) < 0.15 {
            if animatedScrollOffset != targetScroll {
                animatedScrollOffset = targetScroll
            }
        } else {
            let scrollFactor = CGFloat(1.0 - exp(-dt * 10.5))
            animatedScrollOffset += scrollDiff * scrollFactor
        }
    }
}

private struct SpokenlyFlowCapsuleView: View {
    @ObservedObject var viewModel: HUDViewModel

    private static let obsidianFill = Color(red: 0.065, green: 0.065, blue: 0.08).opacity(0.95)

    var body: some View {
        ZStack {
            if viewModel.isRendered {
                capsuleBody(time: viewModel.animTime)
                    .scaleEffect(viewModel.isVisible ? 1.0 : 0.88)
                    .offset(y: viewModel.isVisible ? 0 : 10)
                    .opacity(viewModel.isVisible ? 1.0 : 0.0)
                    .animation(.spring(response: 0.30, dampingFraction: 0.84), value: viewModel.isVisible)
            }
        }
        .frame(width: HUDMetrics.canvasWidth, height: HUDMetrics.canvasHeight, alignment: .center)
        .background(Color.clear)
    }

    private func capsuleBody(time t: TimeInterval) -> some View {
        let pillWidth = max(68, viewModel.animatedPillWidth)

        return ZStack {
            Capsule()
                .fill(Self.obsidianFill)

            capsuleContent(time: t, pillWidth: pillWidth)
                .padding(.horizontal, 15)
                .frame(width: pillWidth, height: HUDMetrics.capsuleHeight, alignment: .center)
                .clipShape(Capsule())

            FlowingBorderOverlay(
                content: viewModel.content,
                time: t,
                level: viewModel.smoothedLevel
            )
            .allowsHitTesting(false)
        }
        .frame(width: pillWidth, height: HUDMetrics.capsuleHeight)
        .shadow(color: Color.black.opacity(0.40), radius: 12, x: 0, y: 4)
    }

    @ViewBuilder
    private func capsuleContent(time t: TimeInterval, pillWidth: CGFloat) -> some View {
        switch viewModel.content {
        case .recording:
            let slotWidth = max(0, pillWidth - HUDMetrics.horizontalPadding)

            Group {
                if viewModel.partialText.isEmpty {
                    LiquidWaveView(time: t, level: viewModel.smoothedLevel)
                } else {
                    LiveStreamingTextView(
                        text: viewModel.partialText,
                        textWidth: viewModel.measuredTextWidth,
                        slotWidth: slotWidth,
                        scrollOffset: viewModel.animatedScrollOffset
                    )
                }
            }
            .id(viewModel.content.kindKey)
            .transition(.opacity)

        case .processing(let stage):
            HStack(spacing: 8) {
                PulsingDotsView(time: t)
                Text(stage)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.92))
                    .lineLimit(1)
                    .fixedSize()
            }
            .id(viewModel.content.kindKey)
            .transition(.opacity)

        case .toast(let message, let style):
            let (iconName, iconColor): (String, Color) = {
                switch style {
                case .success:
                    return ("checkmark.circle.fill", Color(red: 0.20, green: 0.84, blue: 0.36))
                case .warning:
                    return ("exclamationmark.triangle.fill", Color(red: 1.0, green: 0.65, blue: 0.08))
                case .error:
                    return ("xmark.circle.fill", Color(red: 1.0, green: 0.27, blue: 0.25))
                }
            }()
            HStack(spacing: 7) {
                Image(systemName: iconName)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(iconColor)
                Text(message)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.94))
                    .lineLimit(1)
                    .fixedSize()
            }
            .id(viewModel.content.kindKey)
            .transition(.opacity)

        case .actionToast(let message, let actionIcon, let actionTooltip):
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color(red: 0.20, green: 0.84, blue: 0.36))
                Text(message)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.94))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(1)
                Button {
                    viewModel.onToastAction?()
                } label: {
                    Image(systemName: actionIcon)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.92))
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(Color.white.opacity(0.16)))
                }
                .buttonStyle(.plain)
                .help(actionTooltip)
            }
            .id(viewModel.content.kindKey)
            .transition(.opacity)
        }
    }
}

/// Single unified 3-layer Capsule stroke tree (prevents double-capsule ghosting across state transitions).
private struct FlowingBorderOverlay: View {
    let content: HUDContentState
    let time: TimeInterval
    let level: Float

    var body: some View {
        let style = resolvedStyle

        ZStack {
            Capsule()
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75)
            Capsule()
                .stroke(style.gradient, lineWidth: style.bloomWidth)
                .blur(radius: style.bloomRadius)
                .opacity(style.bloomOpacity)
            Capsule()
                .strokeBorder(style.gradient, lineWidth: style.coreWidth)
        }
    }

    private struct BorderStyle {
        let gradient: AngularGradient
        let bloomWidth: CGFloat
        let bloomRadius: CGFloat
        let bloomOpacity: Double
        let coreWidth: CGFloat
    }

    private var resolvedStyle: BorderStyle {
        switch content {
        case .recording(let mode):
            let primary = mode == .handsFree
                ? Color(red: 1.0, green: 0.45, blue: 0.16)
                : Color(red: 1.0, green: 0.20, blue: 0.22)
            let highlight = mode == .handsFree
                ? Color(red: 1.0, green: 0.72, blue: 0.26)
                : Color(red: 1.0, green: 0.42, blue: 0.46)
            let angle = Angle.degrees((time * 165.0).truncatingRemainder(dividingBy: 360.0))
            let gradient = AngularGradient(
                gradient: Gradient(stops: [
                    .init(color: primary.opacity(0.08), location: 0.00),
                    .init(color: primary.opacity(0.26), location: 0.20),
                    .init(color: primary.opacity(0.90), location: 0.34),
                    .init(color: highlight, location: 0.42),
                    .init(color: primary.opacity(0.90), location: 0.50),
                    .init(color: primary.opacity(0.24), location: 0.64),
                    .init(color: primary.opacity(0.08), location: 1.00)
                ]),
                center: .center,
                angle: angle
            )
            return BorderStyle(
                gradient: gradient,
                bloomWidth: 2.6,
                bloomRadius: 2.4,
                bloomOpacity: 0.36 + Double(min(1.0, level)) * 0.18,
                coreWidth: 1.5
            )

        case .processing:
            let primary = Color(red: 0.16, green: 0.56, blue: 1.0)
            let highlight = Color(red: 0.48, green: 0.80, blue: 1.0)
            let angle = Angle.degrees((time * 180.0).truncatingRemainder(dividingBy: 360.0))
            let gradient = AngularGradient(
                gradient: Gradient(stops: [
                    .init(color: primary.opacity(0.08), location: 0.00),
                    .init(color: primary.opacity(0.28), location: 0.20),
                    .init(color: primary.opacity(0.90), location: 0.34),
                    .init(color: highlight, location: 0.42),
                    .init(color: primary.opacity(0.90), location: 0.50),
                    .init(color: primary.opacity(0.26), location: 0.64),
                    .init(color: primary.opacity(0.08), location: 1.00)
                ]),
                center: .center,
                angle: angle
            )
            return BorderStyle(
                gradient: gradient,
                bloomWidth: 2.6,
                bloomRadius: 2.4,
                bloomOpacity: 0.44,
                coreWidth: 1.5
            )

        case .toast(_, let style):
            let rim: Color
            switch style {
            case .success:
                rim = Color(red: 0.20, green: 0.84, blue: 0.36).opacity(0.40)
            case .warning:
                rim = Color(red: 1.0, green: 0.65, blue: 0.08).opacity(0.45)
            case .error:
                rim = Color(red: 1.0, green: 0.27, blue: 0.25).opacity(0.50)
            }
            let gradient = AngularGradient(
                colors: [rim, rim],
                center: .center
            )
            return BorderStyle(
                gradient: gradient,
                bloomWidth: 1.4,
                bloomRadius: 1.5,
                bloomOpacity: 0.18,
                coreWidth: 1.0
            )

        case .actionToast:
            let rim = Color(red: 0.20, green: 0.84, blue: 0.36).opacity(0.40)
            let gradient = AngularGradient(
                colors: [rim, rim],
                center: .center
            )
            return BorderStyle(
                gradient: gradient,
                bloomWidth: 1.4,
                bloomRadius: 1.5,
                bloomOpacity: 0.18,
                coreWidth: 1.0
            )
        }
    }
}

private struct LiquidWaveView: View {
    let time: TimeInterval
    let level: Float

    private let barCount = 9
    private let envelope: [Double] = [0.34, 0.56, 0.78, 0.94, 1.00, 0.94, 0.78, 0.56, 0.34]

    var body: some View {
        let energy = Double(min(1.0, max(0.0, level)))
        HStack(spacing: 2.8) {
            ForEach(0..<barCount, id: \.self) { index in
                let h1 = (sin(time * 7.2 + Double(index) * 0.68) + 1.0) * 0.5
                let h2 = (cos(time * 4.5 - Double(index) * 0.42) + 1.0) * 0.5
                let harmonic = 0.62 * h1 + 0.38 * h2

                let idleBreath = 3.5 + 1.6 * ((sin(time * 2.8 + Double(index) * 0.52) + 1.0) * 0.5)
                let speechHeight = energy * (5.5 + harmonic * 12.5) * envelope[index]
                let barHeight = min(19.5, max(3.3, idleBreath * (1.0 - energy * 0.55) + speechHeight))
                let opacity = 0.46 + 0.54 * min(1.0, energy * 0.85 + harmonic * 0.25)

                Capsule()
                    .fill(Color.white.opacity(opacity))
                    .frame(width: 2.4, height: CGFloat(barHeight))
            }
        }
        .frame(height: 20)
    }
}

private struct LiveStreamingTextView: View {
    let text: String
    let textWidth: CGFloat
    let slotWidth: CGFloat
    let scrollOffset: CGFloat

    var body: some View {
        let xOffset = max(0, (slotWidth - textWidth) / 2.0) - scrollOffset

        // Smooth edge feather strengths (0 = sharp, 1 = full fade)
        let leftStrength = Double(min(1.0, max(0.0, scrollOffset / 16.0)))
        let rightLag = max(0, (textWidth - scrollOffset) - slotWidth)
        let rightStrength = Double(min(0.85, max(0.0, rightLag / 16.0)))

        ZStack(alignment: .leading) {
            Text(text)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.94))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .offset(x: xOffset)
        }
        .frame(width: slotWidth, height: 22, alignment: .leading)
        .clipped()
        .mask {
            LinearGradient(
                stops: [
                    .init(color: Color.black.opacity(1.0 - leftStrength), location: 0.00),
                    .init(color: Color.black, location: 0.20),
                    .init(color: Color.black, location: 0.86),
                    .init(color: Color.black.opacity(1.0 - rightStrength), location: 1.00)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
    }
}

private struct PulsingDotsView: View {
    let time: TimeInterval

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<3, id: \.self) { index in
                let wave = (sin(time * 6.2 - Double(index) * 0.95) + 1.0) * 0.5
                Circle()
                    .fill(Color.white.opacity(0.32 + wave * 0.68))
                    .frame(width: 4.8, height: 4.8)
                    .scaleEffect(0.78 + CGFloat(wave) * 0.28)
            }
        }
    }
}

private final class NonActivatingHUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
public final class HUDPanelController {
    private let viewModel = HUDViewModel()
    private var panel: NonActivatingHUDPanel?
    private var hideTask: Task<Void, Never>?
    private var dismissTask: Task<Void, Never>?

    public init() {}

    public func showRecording(mode: RecordingMode) {
        cancelScheduledHide()
        viewModel.onToastAction = nil
        panel?.ignoresMouseEvents = true
        if case .recording = viewModel.content, viewModel.isRendered {
            withAnimation(.easeInOut(duration: 0.16)) {
                viewModel.content = .recording(mode: mode)
                viewModel.isVisible = true
            }
            viewModel.startAnimationLoop(snapWidth: false)
        } else {
            viewModel.resetLiveMetrics()
            viewModel.content = .recording(mode: mode)
            presentPanel(snapWidth: true, interactive: false)
        }
    }

    public func updateLevel(_ level: Float) {
        guard case .recording = viewModel.content, viewModel.isVisible else { return }
        viewModel.updateRawLevel(level)
    }

    public func updatePartialText(_ text: String) {
        guard case .recording = viewModel.content else { return }
        viewModel.setPartialText(text)
    }

    public func showProcessing(stage: String) {
        cancelScheduledHide()
        viewModel.onToastAction = nil
        panel?.ignoresMouseEvents = true
        let wasRendered = viewModel.isRendered
        withAnimation(.easeInOut(duration: 0.16)) {
            viewModel.content = .processing(stage: stage)
        }
        presentPanel(snapWidth: !wasRendered, interactive: false)
    }

    public func showToast(_ message: String, isWarning: Bool = false, duration: TimeInterval = 1.4) {
        showToast(message, style: isWarning ? .warning : .success, duration: duration)
    }

    public func showToast(_ message: String, style: HUDToastStyle, duration: TimeInterval = 1.4) {
        cancelScheduledHide()
        viewModel.onToastAction = nil
        panel?.ignoresMouseEvents = true
        let wasRendered = viewModel.isRendered
        withAnimation(.easeInOut(duration: 0.16)) {
            viewModel.content = .toast(message: message, style: style)
        }
        presentPanel(snapWidth: !wasRendered, interactive: false)
        hideTask = Task { @MainActor [weak self] in
            let ns = UInt64(max(0.4, duration) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: ns)
            if !Task.isCancelled {
                self?.hide()
            }
        }
    }

    public func showActionToast(
        _ message: String,
        actionIcon: String = "arrow.uturn.backward",
        actionTooltip: String = "撤回",
        duration: TimeInterval = 4.5,
        onAction: @escaping () -> Void
    ) {
        cancelScheduledHide()
        let wasRendered = viewModel.isRendered
        viewModel.onToastAction = { [weak self] in
            guard let self = self else { return }
            self.panel?.ignoresMouseEvents = true
            self.viewModel.onToastAction = nil
            self.hideTask?.cancel()
            self.hideTask = nil
            onAction()
        }
        withAnimation(.easeInOut(duration: 0.16)) {
            viewModel.content = .actionToast(
                message: message,
                actionIcon: actionIcon,
                actionTooltip: actionTooltip
            )
        }
        presentPanel(snapWidth: !wasRendered, interactive: true)
        hideTask = Task { @MainActor [weak self] in
            let ns = UInt64(max(0.8, duration) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: ns)
            if !Task.isCancelled {
                self?.hide()
            }
        }
    }

    public func hide() {
        hideTask?.cancel()
        hideTask = nil
        dismissTask?.cancel()
        viewModel.onToastAction = nil
        panel?.ignoresMouseEvents = true

        withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
            viewModel.isVisible = false
        }

        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 260_000_000)
            guard let self = self, !Task.isCancelled, !self.viewModel.isVisible else { return }
            self.viewModel.stopAnimationLoop()
            self.viewModel.isRendered = false
            self.viewModel.resetLiveMetrics()
            self.panel?.orderOut(nil)
        }
    }

    private func cancelScheduledHide() {
        hideTask?.cancel()
        hideTask = nil
        dismissTask?.cancel()
        dismissTask = nil
    }

    private func presentPanel(snapWidth: Bool, interactive: Bool = false) {
        if panel == nil {
            let hosting = FirstMouseHostingView(rootView: SpokenlyFlowCapsuleView(viewModel: viewModel))
            hosting.frame = NSRect(x: 0, y: 0, width: HUDMetrics.canvasWidth, height: HUDMetrics.canvasHeight)
            hosting.wantsLayer = true
            hosting.layer?.backgroundColor = NSColor.clear.cgColor

            let p = NonActivatingHUDPanel(
                contentRect: NSRect(x: 0, y: 0, width: HUDMetrics.canvasWidth, height: HUDMetrics.canvasHeight),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.level = .statusBar
            p.becomesKeyOnlyIfNeeded = true
            p.ignoresMouseEvents = !interactive
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
            p.contentView = hosting
            self.panel = p
        }

        guard let panel = panel else { return }
        panel.ignoresMouseEvents = !interactive
        repositionBottomCenter(panel)

        let wasRendered = viewModel.isRendered
        viewModel.isRendered = true
        viewModel.startAnimationLoop(snapWidth: snapWidth)
        panel.orderFrontRegardless()

        if !wasRendered || !viewModel.isVisible {
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.viewModel.isRendered else { return }
                withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
                    self.viewModel.isVisible = true
                }
            }
        }
    }

    private func repositionBottomCenter(_ panel: NSPanel) {
        let targetScreen = focusedElementScreen()
            ?? NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) })
            ?? NSScreen.main
        guard let targetScreen = targetScreen else { return }
        let visible = targetScreen.visibleFrame
        viewModel.maxAvailablePillWidth = min(HUDMetrics.maxActionToastWidth, max(320, visible.width - 80))
        let x = visible.midX - HUDMetrics.canvasWidth / 2
        let y = visible.minY + 12
        panel.setFrame(
            NSRect(x: x, y: y, width: HUDMetrics.canvasWidth, height: HUDMetrics.canvasHeight),
            display: true
        )
    }

    private func focusedElementScreen() -> NSScreen? {
        guard PermissionManager.accessibilityGranted,
              let primaryHeight = NSScreen.screens.first?.frame.height else {
            return nil
        }
        if let frontApp = NSWorkspace.shared.frontmostApplication,
           AXTextReader.isAccessibilityRestrictedApp(
               bundleID: frontApp.bundleIdentifier,
               appName: frontApp.localizedName
           ) {
            return nil
        }

        let systemWide = AXUIElementCreateSystemWide()
        var focusRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focusRef) == .success,
              let focusValue = focusRef,
              CFGetTypeID(focusValue) == AXUIElementGetTypeID() else {
            return nil
        }
        let element = focusValue as! AXUIElement

        var posRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              let posValue = posRef,
              CFGetTypeID(posValue) == AXValueGetTypeID() else {
            return nil
        }

        var origin = CGPoint.zero
        guard AXValueGetValue(posValue as! AXValue, .cgPoint, &origin) else {
            return nil
        }

        var size = CGSize.zero
        var sizeRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
           let sizeValue = sizeRef,
           CFGetTypeID(sizeValue) == AXValueGetTypeID() {
            AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
        }

        let quartzCenter = CGPoint(x: origin.x + size.width / 2, y: origin.y + size.height / 2)
        // Convert Quartz top-left origin coordinates to Cocoa bottom-left screen coordinates
        let cocoaCenter = NSPoint(x: quartzCenter.x, y: primaryHeight - quartzCenter.y)
        return NSScreen.screens.first(where: { $0.frame.contains(cocoaCenter) })
    }
}
