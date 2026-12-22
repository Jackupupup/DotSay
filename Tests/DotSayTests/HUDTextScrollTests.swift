import CoreGraphics
import Testing
@testable import DotSayCore

@Suite("HUDTextScroll")
struct HUDTextScrollTests {
    @Test func streamingTextMaintainsContinuousVisibleRightEdgeAcrossWindowTrim() {
        var window = HUDStreamingTextWindow(maxTextWidth: 176)
        let charWidth: CGFloat = 12
        let measure: (String) -> CGFloat = { CGFloat($0.count) * charWidth }

        var previousVisibleEnd: CGFloat = 0
        var text = ""
        for i in 1...150 {
            text.append(Character(UnicodeScalar(0x4E00 + (i % 50))!))
            window.update(fullText: text, measureWidth: measure)

            // Simulate animation catching up to target scroll offset smoothly
            let target = window.targetScrollOffset
            window.scrollOffset = window.scrollOffset + (target - window.scrollOffset) * 0.6

            if i > 20 {
                let visibleRightEdge = CGFloat(window.displayStartOffset) * charWidth + window.measuredWidth
                #expect(visibleRightEdge >= previousVisibleEnd)
                previousVisibleEnd = visibleRightEdge
                #expect(window.scrollOffset <= window.targetScrollOffset)
                #expect(window.scrollOffset >= 0)
            }
        }

        #expect(window.displayStartOffset > 0)
        #expect(window.displayText.count <= HUDStreamingTextWindow.maxWindowChars)
    }

    @Test func trimCompensatesScrollOffsetWithoutSnappingToZero() {
        var window = HUDStreamingTextWindow(maxTextWidth: 176)
        let measure: (String) -> CGFloat = { CGFloat($0.count) * 10 }

        let before = String(repeating: "你", count: 96)
        window.update(fullText: before, measureWidth: measure)
        window.scrollOffset = window.targetScrollOffset // 960 - 176 = 784

        // Adding 1 char crosses 96 -> trims to 72 (drops 25 chars = 250px)
        let after = before + "好"
        window.update(fullText: after, measureWidth: measure)
        #expect(window.displayStartOffset == 25)
        #expect(window.displayText.count == 72)
        // Expected compensated offset: 784 - 250 = 534 (matches new target 720 - 176 = 544 minus 10px new char!)
        #expect(window.scrollOffset == 534)
        #expect(window.targetScrollOffset == 544)
    }

    @Test func resetAndShorterRewriteClampSafely() {
        var window = HUDStreamingTextWindow(maxTextWidth: 176)
        let measure: (String) -> CGFloat = { CGFloat($0.count) * 10 }

        window.update(fullText: String(repeating: "测", count: 110), measureWidth: measure)
        window.scrollOffset = window.targetScrollOffset

        window.update(fullText: "短句", measureWidth: measure)
        #expect(window.displayStartOffset == 0)
        #expect(window.displayText == "短句")
        #expect(window.scrollOffset == 0)

        window.update(fullText: "   ", measureWidth: measure)
        #expect(window.displayText.isEmpty)
        #expect(window.measuredWidth == 0)
        #expect(window.scrollOffset == 0)
    }

    @Test func actionToastPillExpandsToFitLongCorrectionWithoutTruncation() {
        let messages = [
            "已学会：cloud code → Claude Code",
            "已学会：CapsWriter-Offline → CapsWriter-Offline",
            "已学会：dot c → dotsay"
        ]
        for msg in messages {
            let content = HUDContentState.actionToast(
                message: msg,
                actionIcon: "arrow.uturn.backward",
                actionTooltip: "撤回本次自动学习"
            )
            let width = HUDMetrics.targetPillWidth(for: content, measuredTextWidth: 0, hasText: true)
            let textWidth = HUDMetrics.measureTextWidth(msg)
            #expect(width >= textWidth + 90)
            #expect(width <= HUDMetrics.canvasWidth - 48)
        }

        let extreme = "已学会：" + String(repeating: "LongDictionaryWord", count: 8)
        let extremeContent = HUDContentState.actionToast(
            message: extreme,
            actionIcon: "arrow.uturn.backward",
            actionTooltip: "撤回本次自动学习"
        )
        #expect(HUDMetrics.targetPillWidth(for: extremeContent, measuredTextWidth: 0, hasText: true) <= HUDMetrics.maxActionToastWidth)
        #expect(HUDMetrics.targetPillWidth(for: extremeContent, measuredTextWidth: 0, hasText: true, maxWidth: 400) == 400)
    }
}
