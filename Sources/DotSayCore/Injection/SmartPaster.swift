import Foundation
import AppKit
import CoreGraphics

public enum SmartPaster {
    private struct PasteboardSnapshotItem {
        let entries: [(type: NSPasteboard.PasteboardType, data: Data)]
    }

    /// Strips ASCII control characters (including ESC) and flattens newlines when pasting into terminals
    /// so untrusted/unexpected multiline output cannot execute commands on paste.
    public static func sanitizeForPaste(_ text: String, isTerminal: Bool) -> String {
        var scalars: [UnicodeScalar] = []
        scalars.reserveCapacity(text.unicodeScalars.count)
        var lastWasSpace = false

        for scalar in text.unicodeScalars {
            let v = scalar.value
            if v == 0x0A || v == 0x0D { // \n or \r
                if isTerminal {
                    if !lastWasSpace {
                        scalars.append(" ")
                        lastWasSpace = true
                    }
                } else {
                    scalars.append(scalar)
                    lastWasSpace = false
                }
            } else if v == 0x09 { // \t
                if isTerminal {
                    if !lastWasSpace {
                        scalars.append(" ")
                        lastWasSpace = true
                    }
                } else {
                    scalars.append(scalar)
                    lastWasSpace = false
                }
            } else if v < 0x20 || v == 0x7F {
                // Drop ASCII control characters such as ESC (0x1B) or NUL.
                continue
            } else {
                scalars.append(scalar)
                lastWasSpace = (scalar == " ")
            }
        }

        let result = String(String.UnicodeScalarView(scalars))
        return isTerminal ? result.trimmingCharacters(in: .whitespacesAndNewlines) : result
    }

    @MainActor
    @discardableResult
    public static func pasteSanitized(_ text: String, restoreDelayMs: Int = 200) -> String {
        let frontApp = NSWorkspace.shared.frontmostApplication
        let isTerminal = AXTextReader.isTerminalTarget(
            bundleID: frontApp?.bundleIdentifier,
            appName: frontApp?.localizedName,
            pid: frontApp?.processIdentifier
        )
        let sanitized = sanitizeForPaste(text, isTerminal: isTerminal)
        guard !sanitized.isEmpty else { return "" }
        paste(sanitized, restoreDelayMs: restoreDelayMs)
        return sanitized
    }

    @MainActor
    public static func paste(_ text: String, restoreDelayMs: Int = 200) {
        let pasteboard = NSPasteboard.general
        let savedItems = snapshot(pasteboard)

        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        let injectedChangeCount = pasteboard.changeCount

        postCommandV()

        let delayNs = UInt64(max(80, min(800, restoreDelayMs))) * 1_000_000
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: delayNs)
            // Restore only if the user hasn't copied something else in the meantime.
            if pasteboard.changeCount == injectedChangeCount {
                restore(savedItems, to: pasteboard)
            }
        }
    }

    @MainActor
    public static func copyOnly(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private static func postCommandV() {
        let source = CGEventSource(stateID: .hidSystemState)
        let vKeyCode: CGKeyCode = 9
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: false) else {
            return
        }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
    }

    private static func snapshot(_ pasteboard: NSPasteboard) -> [PasteboardSnapshotItem] {
        guard let items = pasteboard.pasteboardItems else { return [] }
        return items.map { item in
            let entries: [(NSPasteboard.PasteboardType, Data)] = item.types.compactMap { type in
                guard let data = item.data(forType: type) else { return nil }
                return (type, data)
            }
            return PasteboardSnapshotItem(entries: entries)
        }
    }

    private static func restore(_ snapshot: [PasteboardSnapshotItem], to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        guard !snapshot.isEmpty else { return }

        let restoredItems: [NSPasteboardItem] = snapshot.map { saved in
            let item = NSPasteboardItem()
            for entry in saved.entries {
                item.setData(entry.data, forType: entry.type)
            }
            return item
        }
        pasteboard.writeObjects(restoredItems)
    }
}
