import AppKit

public enum MenuBarIconRenderer {
    /// Renders the DotSay 4-bar + top-left dot brand mark scaled crisply for the macOS menu bar (18×18pt).
    public static func image(for state: CoordinatorIconState, appearance: NSAppearance? = nil) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let isTemplate = (state == .idle)

        let isDark: Bool = {
            guard let match = appearance?.bestMatch(from: [.darkAqua, .aqua]) else {
                return false
            }
            return match == .darkAqua
        }()

        let img = NSImage(size: size, flipped: false) { rect in
            let barWidth: CGFloat = 2.1
            let barGap: CGFloat = 1.45
            let totalWidth = 4.0 * barWidth + 3.0 * barGap
            let startX = rect.midX - totalWidth / 2.0

            // Exact proportional vertical spans matching AppIcon.icns (original mark spans y: 282...742 → height 460)
            let scale: CGFloat = 13.0 / 460.0
            let markCenterY: CGFloat = (282.0 + 742.0) / 2.0 // 512
            let centerY: CGFloat = rect.midY

            func mapY(_ y: CGFloat) -> CGFloat {
                centerY + (y - markCenterY) * scale
            }

            let barSpans: [(CGFloat, CGFloat)] = [
                (434, 602),
                (358, 672),
                (282, 742),
                (434, 602)
            ]

            let barColor: NSColor
            let dotColor: NSColor
            switch state {
            case .idle:
                barColor = .black
                dotColor = .black
            case .recording:
                barColor = isDark ? NSColor.white.withAlphaComponent(0.92) : NSColor.black.withAlphaComponent(0.88)
                dotColor = NSColor(srgbRed: 0.957, green: 0.278, blue: 0.243, alpha: 1.0) // coral-red
            case .processing:
                barColor = isDark ? NSColor.white.withAlphaComponent(0.92) : NSColor.black.withAlphaComponent(0.88)
                dotColor = NSColor(srgbRed: 0.231, green: 0.510, blue: 0.965, alpha: 1.0) // luminous blue
            case .attention:
                barColor = isDark ? NSColor.white.withAlphaComponent(0.92) : NSColor.black.withAlphaComponent(0.88)
                dotColor = NSColor(srgbRed: 0.961, green: 0.620, blue: 0.043, alpha: 1.0) // amber
            }

            barColor.setFill()
            for (index, span) in barSpans.enumerated() {
                let x = startX + CGFloat(index) * (barWidth + barGap)
                let yMin = mapY(span.0)
                let yMax = mapY(span.1)
                let barRect = NSRect(x: x, y: yMin, width: barWidth, height: yMax - yMin)
                let path = NSBezierPath(roundedRect: barRect, xRadius: barWidth / 2.0, yRadius: barWidth / 2.0)
                path.fill()
            }

            let dotDiameter: CGFloat = 2.75
            let col1CenterX = startX + barWidth / 2.0
            let dotTopY = mapY(742)
            let dotRect = NSRect(
                x: col1CenterX - dotDiameter / 2.0,
                y: dotTopY - dotDiameter,
                width: dotDiameter,
                height: dotDiameter
            )
            dotColor.setFill()
            NSBezierPath(ovalIn: dotRect).fill()

            return true
        }

        img.isTemplate = isTemplate
        img.accessibilityDescription = "DotSay"
        return img
    }
}
