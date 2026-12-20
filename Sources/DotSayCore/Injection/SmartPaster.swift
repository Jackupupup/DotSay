import Foundation
import AppKit
import CoreGraphics

public enum SmartPaster {
    private struct PasteboardSnapshotItem {
        let entries: [(type: NSPasteboard.PasteboardType, data: Data)]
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
