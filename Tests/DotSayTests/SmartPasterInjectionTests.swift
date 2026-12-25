import Foundation
import AppKit
import Testing
@testable import DotSayCore

@Suite("SmartPasterInjection")
struct SmartPasterInjectionTests {
    @Test func verifiesExpectedPasteAtTheOriginalUTF16Selection() throws {
        let paste = try #require(SmartPaster.PasteObservation(
            text: "听写", beforeText: "🚀旧内容", selection: 2..<3
        ))
        #expect(paste.matches(text: "🚀听写内容", selection: nil))
        #expect(!paste.matches(text: "🚀旧内容", selection: 2..<3))
        #expect(!paste.matches(text: "🚀别的内容", selection: 4..<4))
        #expect(!paste.matches(text: nil, selection: nil))
        let empty = try #require(SmartPaster.PasteObservation(text: "听写", beforeText: "", selection: nil))
        #expect(empty.matches(text: "听写", selection: nil))
        #expect(SmartPaster.PasteObservation(text: "听写", beforeText: nil, selection: nil) == nil)
    }

    @Test func verifiesLocalizedPasteInRichEditorWithMissingOrStaleSelection() throws {
        for selection in [nil, 0..<0, 9..<9] as [Range<Int>?] {
            let paste = try #require(SmartPaster.PasteObservation(
                text: "🚀 听写\n下一行", beforeText: "开头\n结尾", selection: selection
            ))
            #expect(paste.matches(text: "开头\r\n🚀\u{00A0}听写\r\n下一行结尾\n", selection: nil))
            #expect(!paste.matches(text: "开头\n结尾\n", selection: nil))
            #expect(!paste.matches(text: "开头\n听写结尾", selection: nil))
            #expect(!paste.matches(text: "开头\n🚀 听写\n下一行和另一段结尾", selection: nil))
        }
        let existing = try #require(SmartPaster.PasteObservation(
            text: "已经存在", beforeText: "已经存在\n旧内容", selection: nil
        ))
        #expect(!existing.matches(text: "已经存在\n新内容", selection: nil))
        #expect(existing.matches(text: "已经存在\n旧内容已经存在", selection: nil))
    }

    @Test func identicalPasteRequiresCaretAtEndOfReplacement() throws {
        let paste = try #require(SmartPaster.PasteObservation(
            text: "原文", beforeText: "这是原文。", selection: 2..<4
        ))
        #expect(!paste.matches(text: "这是原文。", selection: 2..<4))
        #expect(!paste.matches(text: "这是原文。", selection: 0..<0))
        #expect(!paste.matches(text: "这是原文。", selection: nil))
        #expect(paste.matches(text: "这是原文。", selection: 4..<4))
    }

    @MainActor
    @Test func restoresOriginalClipboardAndPreservesNewCopies() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("原剪贴板", forType: .string)
        let first = try #require(SmartPaster.beginPaste("第一次听写", on: pasteboard))
        let second = try #require(SmartPaster.beginPaste("第二次听写", on: pasteboard))
        #expect(!SmartPaster.finishPaste(first, on: pasteboard, retainText: false))
        #expect(pasteboard.string(forType: .string) == "第二次听写")
        SmartPaster.finishPaste(second, on: pasteboard, retainText: false)
        #expect(pasteboard.string(forType: .string) == "原剪贴板")

        let unconfirmed = try #require(SmartPaster.beginPaste("未确认的听写", on: pasteboard))
        #expect(SmartPaster.finishPaste(unconfirmed, on: pasteboard, retainText: true))
        #expect(pasteboard.string(forType: .string) == "未确认的听写")

        let replaced = try #require(SmartPaster.beginPaste("上屏期间", on: pasteboard))
        pasteboard.clearContents()
        pasteboard.setString("用户新复制", forType: .string)
        #expect(!SmartPaster.finishPaste(replaced, on: pasteboard, retainText: true))
        #expect(pasteboard.string(forType: .string) == "用户新复制")
    }

    @Test func distinguishesUncertainFocusFromKnownControls() {
        #expect(AXTextReader.classifyFocusedInput(role: nil, isEditable: false) == .unknown)
        for role in ["unknown", "AXWebArea", "AXGroup", "AXStaticText", "AXWindow", "AXLayoutArea"] {
            #expect(AXTextReader.classifyFocusedInput(role: role, isEditable: false) == .unknown)
        }
        #expect(AXTextReader.classifyFocusedInput(role: "AXGroup", isEditable: true) == .editable)
        #expect(AXTextReader.classifyFocusedInput(role: "AXButton", isEditable: false) == .noneditable)
    }

    @Test func detectsRemoteXPCUIServicesAndExcludesRegularApps() {
        #expect(AXTextReader.isRemoteXPCUIService(
            bundleID: "com.apple.appkit.xpc.openAndSavePanelService",
            bundlePath: "/System/Library/Frameworks/AppKit.framework/Versions/C/XPCServices/com.apple.appkit.xpc.openAndSavePanelService.xpc",
            activationPolicy: .accessory
        ) == true)
        #expect(AXTextReader.isRemoteXPCUIService(
            bundleID: "com.apple.security.pboxd",
            bundlePath: nil,
            activationPolicy: .prohibited
        ) == true)
        #expect(AXTextReader.isRemoteXPCUIService(
            bundleID: "com.example.xpc.helper",
            bundlePath: nil,
            activationPolicy: nil
        ) == true)
        #expect(AXTextReader.isRemoteXPCUIService(
            bundleID: "com.example.service",
            bundlePath: "/Library/Application Support/Foo.xpc/Contents/MacOS/Foo",
            activationPolicy: nil
        ) == true)
        #expect(AXTextReader.isRemoteXPCUIService(
            bundleID: "com.example.service",
            bundlePath: "/Library/Application Support/Foo.xpc",
            activationPolicy: nil
        ) == true)
        #expect(AXTextReader.isRemoteXPCUIService(
            bundleID: "com.apple.appkit.xpc.openAndSavePanelService",
            bundlePath: "/Applications/Fake.xpc",
            activationPolicy: .regular
        ) == false)
        #expect(AXTextReader.isRemoteXPCUIService(
            bundleID: "com.google.antigravity",
            bundlePath: "/Applications/Antigravity.app",
            activationPolicy: .regular
        ) == false)
        #expect(AXTextReader.isRemoteXPCUIService(
            bundleID: "com.apple.finder",
            bundlePath: "/System/Library/CoreServices/Finder.app",
            activationPolicy: nil
        ) == false)
    }

    @Test func matchesRemoteServiceHostOwnerName() {
        #expect(AXTextReader.matchRemoteServiceHost(
            serviceName: "Open and Save Panel Service (Antigravity)",
            hostAppName: "Antigravity"
        ) == .matchesHost)
        #expect(AXTextReader.matchRemoteServiceHost(
            serviceName: "Open and Save Panel Service (antigravity)",
            hostAppName: "Antigravity"
        ) == .matchesHost)
        #expect(AXTextReader.matchRemoteServiceHost(
            serviceName: "Open and Save Panel Service (Antigravity)",
            hostAppName: "Finder"
        ) == .belongsToDifferentHost)
        #expect(AXTextReader.matchRemoteServiceHost(
            serviceName: "Open and Save Panel Service",
            hostAppName: "Antigravity"
        ) == .unknownHost)
        #expect(AXTextReader.matchRemoteServiceHost(
            serviceName: "Open and Save Panel Service ()",
            hostAppName: "Antigravity"
        ) == .unknownHost)
        #expect(AXTextReader.matchRemoteServiceHost(
            serviceName: nil,
            hostAppName: "Antigravity"
        ) == .unknownHost)
        #expect(AXTextReader.matchRemoteServiceHost(
            serviceName: "Open and Save Panel Service (Antigravity)",
            hostAppName: nil
        ) == .unknownHost)
    }

    @Test func splicesUTF16RangesAccuratelyIncludingEmojiAndClamping() {
        #expect(AXTextReader.spliceUTF16("未命名文件夹", utf16Range: 0..<6, replacement: "新项目") == "新项目")
        #expect(AXTextReader.spliceUTF16("前缀后缀", utf16Range: 2..<2, replacement: "中间") == "前缀中间后缀")
        // 🚀 is 2 UTF-16 code units.
        #expect(AXTextReader.spliceUTF16("a🚀b", utf16Range: 1..<3, replacement: "X") == "aXb")
        #expect(AXTextReader.spliceUTF16("a🚀b", utf16Range: 3..<4, replacement: "!") == "a🚀!")
        #expect(AXTextReader.spliceUTF16("abc", utf16Range: -5..<99, replacement: "Z") == "Z")
        #expect(AXTextReader.spliceUTF16("", utf16Range: 0..<0, replacement: "新建") == "新建")
    }

    @Test func verifiesDirectInsertionResults() {
        // Normal replacement
        #expect(AXTextReader.verifyDirectInsertion(
            inserted: "新项目",
            beforeText: "未命名文件夹",
            beforeRange: 0..<6,
            afterText: "新项目",
            afterRange: 3..<3
        ) == true)

        // Silent no-op rejected
        #expect(AXTextReader.verifyDirectInsertion(
            inserted: "新项目",
            beforeText: "未命名文件夹",
            beforeRange: 0..<6,
            afterText: "未命名文件夹",
            afterRange: 0..<6
        ) == false)

        // Identical replacement with collapsed caret accepted
        #expect(AXTextReader.verifyDirectInsertion(
            inserted: "未命名文件夹",
            beforeText: "未命名文件夹",
            beforeRange: 0..<6,
            afterText: "未命名文件夹",
            afterRange: 6..<6
        ) == true)

        // Identical text where selection remained uncollapsed rejected as no-op
        #expect(AXTextReader.verifyDirectInsertion(
            inserted: "未命名文件夹",
            beforeText: "未命名文件夹",
            beforeRange: 0..<6,
            afterText: "未命名文件夹",
            afterRange: 0..<6
        ) == false)

        // Formatter-transformed filename (e.g. ":" -> "-") accepted to avoid double-insertion
        #expect(AXTextReader.verifyDirectInsertion(
            inserted: "a:b",
            beforeText: "未命名文件夹",
            beforeRange: 0..<6,
            afterText: "a-b",
            afterRange: 3..<3
        ) == true)

        // Unreadable afterText rejected
        #expect(AXTextReader.verifyDirectInsertion(
            inserted: "新项目",
            beforeText: "未命名文件夹",
            beforeRange: 0..<6,
            afterText: nil,
            afterRange: nil
        ) == false)

        // Nil beforeRange requires beforeText != nil and non-empty change
        #expect(AXTextReader.verifyDirectInsertion(
            inserted: "新项目",
            beforeText: "未命名文件夹",
            beforeRange: nil,
            afterText: "新项目",
            afterRange: nil
        ) == true)
        #expect(AXTextReader.verifyDirectInsertion(
            inserted: "新项目",
            beforeText: "未命名文件夹",
            beforeRange: nil,
            afterText: "未命名文件夹",
            afterRange: nil
        ) == false)
        #expect(AXTextReader.verifyDirectInsertion(
            inserted: "新项目",
            beforeText: nil,
            beforeRange: nil,
            afterText: "新项目",
            afterRange: nil
        ) == false)
    }

    @Test func sanitizesNewlinesAndChunksUTF16WithoutSplittingSurrogates() {
        #expect(SmartPaster.sanitizeForPaste("第一行\n第二行\t测试\u{1B}", flattenNewlines: true) == "第一行 第二行 测试")
        #expect(SmartPaster.sanitizeForPaste("第一行\n第二行\u{1B}", flattenNewlines: false) == "第一行\n第二行")

        let text = "0123456789abcde🚀end"
        let units = Array(text.utf16)
        let chunks = SmartPaster.chunkUTF16PreservingSurrogates(units, maxUnits: 16)
        // High surrogate of 🚀 sits at index 15 (end - 1), so chunk 1 must stop at 15 instead of splitting it.
        #expect(chunks.count == 2)
        #expect(chunks[0].count == 15)
        let lastOfFirst = chunks[0].last!
        #expect(!(0xD800...0xDBFF).contains(lastOfFirst))
        let roundTrip = String(decoding: chunks.flatMap { $0 }, as: UTF16.self)
        #expect(roundTrip == text)
        #expect(SmartPaster.chunkUTF16PreservingSurrogates([], maxUnits: 16).isEmpty)
    }

    @Test func directAXInsertionStateMachineCoversAllBranches() {
        // Branch 1: kAXSelectedTextAttribute succeeds and verifies.
        do {
            var value = "未命名文件夹"
            var range: Range<Int>? = 0..<6
            var valueWriteCount = 0
            let method = SmartPaster.performDirectAXInsertion(
                text: "新项目",
                readText: { value },
                readSelectedRange: { range },
                isSelectedTextSettable: { true },
                setSelectedText: { inserted in
                    value = AXTextReader.spliceUTF16(value, utf16Range: range ?? 0..<0, replacement: inserted)
                    range = inserted.utf16.count..<inserted.utf16.count
                    return true
                },
                isValueSettable: { true },
                setValue: { _ in
                    valueWriteCount += 1
                    return true
                },
                setSelectedRange: { range = $0 }
            )
            #expect(method == .axSelectedText)
            #expect(value == "新项目")
            #expect(valueWriteCount == 0)
        }

        // Branch 2: kAXSelectedTextAttribute returns true but silently no-ops -> falls back to axValueSplice.
        do {
            var value = "未命名文件夹"
            var range: Range<Int>? = 0..<6
            let method = SmartPaster.performDirectAXInsertion(
                text: "DotSay测试",
                readText: { value },
                readSelectedRange: { range },
                isSelectedTextSettable: { true },
                setSelectedText: { _ in true }, // silent no-op
                isValueSettable: { true },
                setValue: { next in
                    value = next
                    return true
                },
                setSelectedRange: { range = $0 }
            )
            #expect(method == .axValueSplice)
            #expect(value == "DotSay测试")
            #expect(range == 8..<8)
        }

        // Branch 3: kAXValueAttribute splice skipped when beforeRange == nil and beforeText is non-empty.
        do {
            var value = "已有名称"
            var valueWriteCount = 0
            let method = SmartPaster.performDirectAXInsertion(
                text: "覆盖尝试",
                readText: { value },
                readSelectedRange: { nil },
                isSelectedTextSettable: { false },
                setSelectedText: { _ in false },
                isValueSettable: { true },
                setValue: { next in
                    valueWriteCount += 1
                    value = next
                    return true
                },
                setSelectedRange: { _ in }
            )
            #expect(method == nil)
            #expect(valueWriteCount == 0)
            #expect(value == "已有名称")
        }

        // Branch 4: formatter transforms filename (e.g. "a:b" -> "a-b") on first attempt -> stops cleanly without double insert.
        do {
            var value = "未命名文件夹"
            var range: Range<Int>? = 0..<6
            var valueWriteCount = 0
            let method = SmartPaster.performDirectAXInsertion(
                text: "a:b",
                readText: { value },
                readSelectedRange: { range },
                isSelectedTextSettable: { true },
                setSelectedText: { inserted in
                    let formatted = inserted.replacingOccurrences(of: ":", with: "-")
                    value = AXTextReader.spliceUTF16(value, utf16Range: range ?? 0..<0, replacement: formatted)
                    range = formatted.utf16.count..<formatted.utf16.count
                    return true
                },
                isValueSettable: { true },
                setValue: { _ in
                    valueWriteCount += 1
                    return true
                },
                setSelectedRange: { range = $0 }
            )
            #expect(method == .axSelectedText)
            #expect(value == "a-b")
            #expect(valueWriteCount == 0)
        }

        // Branch 5: both paths fail -> returns nil.
        do {
            let method = SmartPaster.performDirectAXInsertion(
                text: "新项目",
                readText: { "未命名文件夹" },
                readSelectedRange: { 0..<6 },
                isSelectedTextSettable: { true },
                setSelectedText: { _ in false },
                isValueSettable: { true },
                setValue: { _ in false },
                setSelectedRange: { _ in }
            )
            #expect(method == nil)
        }
    }

    @Test func writesTransientAndAutoGeneratedMarkersToPasteboard() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        SmartPaster.writeTransientString("临时听写", to: pasteboard)
        #expect(pasteboard.string(forType: .string) == "临时听写")
        let types = pasteboard.pasteboardItems?.first?.types ?? []
        #expect(types.contains(SmartPaster.transientPasteboardType))
        #expect(types.contains(SmartPaster.autoGeneratedPasteboardType))
    }

    @Test func secureInputDecisionMatrix() {
        #expect(SmartPaster.shouldFallbackForSecureInput(isSecureEventInputEnabled: false, isFocusedSecureTextField: false) == false)
        #expect(SmartPaster.shouldFallbackForSecureInput(isSecureEventInputEnabled: true, isFocusedSecureTextField: false) == true)
        #expect(SmartPaster.shouldFallbackForSecureInput(isSecureEventInputEnabled: false, isFocusedSecureTextField: true) == true)
        #expect(SmartPaster.shouldFallbackForSecureInput(isSecureEventInputEnabled: true, isFocusedSecureTextField: true) == true)
    }

    @MainActor
    @Test func appKitTextFieldCellSelectedTextReplacesAndNotifies() {
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = "未命名文件夹"
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 320, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView?.addSubview(field)
        window.makeFirstResponder(field)

        if let editor = field.currentEditor() as? NSTextView {
            editor.selectedRange = NSRange(location: 0, length: (editor.string as NSString).length)
        }

        var didChangeCount = 0
        let observer = NotificationCenter.default.addObserver(
            forName: NSControl.textDidChangeNotification,
            object: field,
            queue: nil
        ) { _ in
            didChangeCount += 1
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        let editor = field.currentEditor() as? NSTextView
        #expect(editor != nil)
        editor?.setAccessibilitySelectedText("项目文档")
        #expect(field.stringValue == "项目文档")
        #expect(field.currentEditor()?.string == "项目文档")
        #expect(didChangeCount == 1)
    }
}
