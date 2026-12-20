import Foundation
import AppKit
import ApplicationServices

public struct ActiveInputContext: Equatable, Sendable {
    public let appName: String?
    public let beforeCursor: String
    public let afterCursor: String

    public init(appName: String?, beforeCursor: String, afterCursor: String) {
        self.appName = appName
        self.beforeCursor = beforeCursor
        self.afterCursor = afterCursor
    }

    public var isEmpty: Bool {
        let hasApp = !(appName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasBefore = !beforeCursor.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasAfter = !afterCursor.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return !hasApp && !hasBefore && !hasAfter
    }

    public func formatUserMessage(for asrText: String) -> String {
        guard !isEmpty else { return asrText }
        var lines: [String] = []
        if let app = appName?.trimmingCharacters(in: .whitespacesAndNewlines), !app.isEmpty {
            lines.append("当前应用：\(app)")
        }
        if !beforeCursor.isEmpty {
            lines.append("光标前文本：\(beforeCursor)")
        }
        if !afterCursor.isEmpty {
            lines.append("光标后文本：\(afterCursor)")
        }
        lines.append("")
        lines.append("[待校对语音文本]")
        lines.append(asrText)
        return lines.joined(separator: "\n")
    }
}

public enum ActiveContextReader {
    public static func capture(
        includeAppName: Bool,
        includeCursorContext: Bool,
        maxCharsPerSide: Int = 150
    ) -> ActiveInputContext? {
        guard includeAppName || includeCursorContext else { return nil }

        let frontApp = NSWorkspace.shared.frontmostApplication
        let appName = includeAppName ? frontApp?.localizedName : nil
        var before = ""
        var after = ""

        if includeCursorContext && PermissionManager.accessibilityGranted {
            if let pid = frontApp?.processIdentifier {
                AXTextReader.enableEnhancedAccessibilityIfNeeded(pid: pid)
            }
            if let element = AXTextReader.focusedElement(for: frontApp?.processIdentifier),
               let fullText = AXTextReader.readText(of: element),
               !fullText.isEmpty {
                var rangeRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
                   let rangeValue = rangeRef,
                   CFGetTypeID(rangeValue) == AXValueGetTypeID() {
                    var cfRange = CFRange(location: 0, length: 0)
                    if AXValueGetValue(rangeValue as! AXValue, .cfRange, &cfRange) {
                        let nsText = fullText as NSString
                        let totalLen = nsText.length
                        let loc = max(0, min(cfRange.location, totalLen))
                        let selEnd = max(loc, min(cfRange.location + cfRange.length, totalLen))

                        let beforeStart = max(0, loc - maxCharsPerSide)
                        if loc > beforeStart {
                            before = nsText.substring(with: NSRange(location: beforeStart, length: loc - beforeStart))
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                        }

                        let afterEnd = min(totalLen, selEnd + maxCharsPerSide)
                        if afterEnd > selEnd {
                            after = nsText.substring(with: NSRange(location: selEnd, length: afterEnd - selEnd))
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    }
                }
            }
        }

        let context = ActiveInputContext(appName: appName, beforeCursor: before, afterCursor: after)
        return context.isEmpty ? nil : context
    }
}
