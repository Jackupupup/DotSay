import Foundation
import AppKit
import ApplicationServices

public enum AXTextReader {
    private static let lock = NSLock()
    private static var enhancedPIDs = Set<pid_t>()

    /// Apps whose Accessibility trees are intentionally restricted/hidden (e.g. WeChat 4.x Qt/anti-automation).
    /// Probing AX or setting `AXEnhancedUserInterface` on them fails to locate editable inputs and can trigger
    /// anti-automation window hiding or security warnings.
    public static func isAccessibilityRestrictedApp(bundleID: String?, appName: String? = nil) -> Bool {
        let lowerBundle = bundleID?.lowercased() ?? ""
        if lowerBundle.contains("xinwechat") {
            return true
        }
        let lowerName = appName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return lowerName == "wechat" || lowerName == "微信"
    }

    /// Apps where DotSay should assume a text field is ready for paste without probing Accessibility.
    /// Includes AX-restricted apps (WeChat), terminals, custom canvas editors, and remote desktop / VM clients.
    public static func shouldAssumeEditableApp(
        bundleID: String?,
        appName: String? = nil,
        executableName: String? = nil
    ) -> Bool {
        if isAccessibilityRestrictedApp(bundleID: bundleID, appName: appName) {
            return true
        }
        if isTerminalBundleID(bundleID) {
            return true
        }
        let lowerBundle = bundleID?.lowercased() ?? ""
        guard !lowerBundle.isEmpty else { return false }
        let alwaysEditableHints = [
            "zed", "jetbrains", "xcode",
            "parallels", "vmware", "utmapp.utm",
            "microsoft.rdc", "apple.screensharing",
            "rustdesk", "todesk", "sunlogin",
            "teamviewer", "anydesk", "moonlight",
            "realvnc", "vncviewer"
        ]
        return alwaysEditableHints.contains(where: { lowerBundle.contains($0) })
    }

    /// Chromium installed web apps / PWA app-mode shims are generated `.app` bundles whose
    /// executable is `app_mode_loader` and whose bundle ID is `<browser bundle id>.app.<id>`.
    /// They have no `Contents/Frameworks`, and the shim process usually does not expose the
    /// embedded web contents through Accessibility, so AX probing must not be used to decide
    /// whether a text field is focused.
    public static func isChromiumPWAApp(bundleID: String?, executableName: String? = nil) -> Bool {
        if executableName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "app_mode_loader" {
            return true
        }
        let lower = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        guard lower.contains(".app.") else { return false }
        let browserHints = [
            "com.google.chrome",
            "org.chromium",
            "com.microsoft.edgemac",
            "com.brave.browser",
            "company.thebrowser.",
            "com.vivaldi.",
            "com.operasoftware.",
            "com.citrolabs.ego"
        ]
        return browserHints.contains(where: { lower.contains($0) })
    }

    public static func isChromiumPWAApp(for app: NSRunningApplication?) -> Bool {
        guard let app else { return false }
        return isChromiumPWAApp(
            bundleID: app.bundleIdentifier,
            executableName: app.executableURL?.lastPathComponent
        )
    }

    /// Decides whether DotSay should assume a focused editable field without a reliable AX tree.
    /// PWA shims and system overlay hosts (Spotlight / Siri AI) can have no web-content AX tree or
    /// report focus under a helper PID, so refusing to paste based on AX would wrongly copy-only.
    public static func shouldAssumeEditableApp(
        bundleID: String?,
        appName: String?,
        executableName: String?,
        activationPolicy: NSApplication.ActivationPolicy?
    ) -> Bool {
        if shouldAssumeEditableApp(
            bundleID: bundleID,
            appName: appName,
            executableName: executableName
        ) {
            return true
        }
        if isSystemOverlayApp(
            bundleID: bundleID,
            appName: appName,
            activationPolicy: activationPolicy
        ) {
            return true
        }
        return isChromiumPWAApp(bundleID: bundleID, executableName: executableName)
    }

    /// Returns true when an AX element is only a container/window wrapper rather than an actual
    /// control. Chromium PWA shims (`app_mode_loader`) can expose only their chrome through AX and
    /// omit the embedded web contents; in that case a wrapper/nil focus must not be treated as
    /// "no text input".
    public static func isAXBlindContainer(_ element: AXUIElement) -> Bool {
        let role = roleName(of: resolveEditableContainer(from: element))
        return role == (kAXWindowRole as String)
            || role == (kAXGroupRole as String)
            || role == (kAXUnknownRole as String)
            || role == "AXGenericElement"
            || role == (kAXScrollAreaRole as String)
    }

    /// Returns true only for Chromium / Electron apps that require `AXEnhancedUserInterface`
    /// or `AXManualAccessibility` to expose their Accessibility text trees.
    /// Prevents unnecessary AX mutations on native AppKit, Qt, password manager, and anti-automation apps.
    public static func shouldEnableEnhancedAccessibility(
        bundleID: String?,
        appName: String? = nil,
        frameworkEntries: [String] = [],
        executableName: String? = nil,
        activationPolicy: NSApplication.ActivationPolicy? = nil
    ) -> Bool {
        if isAccessibilityRestrictedApp(bundleID: bundleID, appName: appName) {
            return false
        }
        if ActiveContextReader.isPasswordManagerApp(bundleID: bundleID, appName: appName) {
            return false
        }
        if isSystemOverlayApp(
            bundleID: bundleID,
            appName: appName,
            activationPolicy: activationPolicy
        ) {
            return false
        }

        let lowerBundle = bundleID?.lowercased() ?? ""
        let chromiumBundleHints = [
            "com.google.chrome",
            "org.chromium",
            "com.microsoft.edgemac",
            "com.brave.browser",
            "company.thebrowser.",
            "com.vivaldi.",
            "com.operasoftware.",
            "com.citrolabs.ego",
            "com.microsoft.vscode",
            "com.todesktop.",
            "com.tinyspeck.slackmacgap",
            "com.hnc.discord",
            "notion.id",
            "com.electron.",
            "com.tencent.qq",
            "com.bytedance.feishu",
            "com.alibaba.dingtalk"
        ]
        if chromiumBundleHints.contains(where: { lowerBundle.contains($0) }) {
            return true
        }

        if isChromiumPWAApp(bundleID: bundleID, executableName: executableName) {
            return true
        }

        return frameworkEntries.contains { entry in
            let lower = entry.lowercased()
            return lower.contains("electron")
                || lower.contains("chromium")
                || lower.contains("chrome")
                || lower.contains("helper (renderer)")
                || lower.contains("nwjs")
        }
    }

    private static func isAccessibilityRestrictedPID(_ pid: pid_t) -> Bool {
        guard pid > 0, let app = NSRunningApplication(processIdentifier: pid) else {
            return false
        }
        return isAccessibilityRestrictedApp(bundleID: app.bundleIdentifier, appName: app.localizedName)
    }

    private static func inspectFrameworkEntries(for bundleURL: URL) -> [String] {
        let fm = FileManager.default
        let frameworksURL = bundleURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Frameworks", isDirectory: true)
        guard let topLevel = try? fm.contentsOfDirectory(atPath: frameworksURL.path) else {
            return []
        }
        var entries = topLevel
        // Chromium-based browsers (Chrome, Arc, Edge, Brave, ego lite, etc.) nest their
        // Renderer helpers and chrome_crashpad_handler inside `<Name> Framework.framework/Versions/Current/Helpers/`.
        for item in topLevel where item.hasSuffix(".framework") {
            let fwURL = frameworksURL.appendingPathComponent(item, isDirectory: true)
            let nestedHelperDirs = [
                fwURL.appendingPathComponent("Versions/Current/Helpers", isDirectory: true),
                fwURL.appendingPathComponent("Helpers", isDirectory: true)
            ]
            for helpersDir in nestedHelperDirs {
                if let helperEntries = try? fm.contentsOfDirectory(atPath: helpersDir.path) {
                    entries.append(contentsOf: helperEntries)
                }
            }
        }
        return entries
    }

    /// Enables Accessibility text trees in Electron / Chromium apps once per process (zero extra permissions).
    public static func enableEnhancedAccessibilityIfNeeded(pid: pid_t) {
        guard pid > 0 else { return }
        let shouldCheck: Bool = lock.withLock {
            enhancedPIDs.insert(pid).inserted
        }
        guard shouldCheck else { return }

        guard let app = NSRunningApplication(processIdentifier: pid) else { return }
        if isAccessibilityRestrictedApp(bundleID: app.bundleIdentifier, appName: app.localizedName)
            || ActiveContextReader.isPasswordManagerApp(bundleID: app.bundleIdentifier, appName: app.localizedName) {
            return
        }

        let frameworkEntries = app.bundleURL.map(inspectFrameworkEntries(for:)) ?? []
        guard shouldEnableEnhancedAccessibility(
            bundleID: app.bundleIdentifier,
            appName: app.localizedName,
            frameworkEntries: frameworkEntries,
            executableName: app.executableURL?.lastPathComponent,
            activationPolicy: app.activationPolicy
        ) else {
            return
        }

        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(axApp, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    public enum RemoteServiceHostMatch: Equatable, Sendable {
        case matchesHost
        case belongsToDifferentHost
        case unknownHost
    }

    /// Returns true for macOS out-of-process XPC UI hosts such as `openAndSavePanelService`
    /// whose focused UI elements belong to a separate PID from the frontmost regular application.
    public static func isRemoteXPCUIService(
        bundleID: String?,
        bundlePath: String? = nil,
        activationPolicy: NSApplication.ActivationPolicy? = nil
    ) -> Bool {
        if activationPolicy == .regular {
            return false
        }
        let lowerBundle = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if lowerBundle == "com.apple.appkit.xpc.openandsavepanelservice"
            || lowerBundle == "com.apple.security.pboxd"
            || lowerBundle.contains(".xpc.") {
            return true
        }
        let lowerPath = bundlePath?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return lowerPath.hasSuffix(".xpc") || lowerPath.contains(".xpc/")
    }

    /// Matches macOS ViewBridge service names (e.g. `"Open and Save Panel Service (Antigravity)"`)
    /// against the frontmost host application's localized name.
    public static func matchRemoteServiceHost(serviceName: String?, hostAppName: String?) -> RemoteServiceHostMatch {
        guard let rawService = serviceName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawService.isEmpty,
              let rawHost = hostAppName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawHost.isEmpty,
              rawService.hasSuffix(")"),
              let openParen = rawService.range(of: "(", options: .backwards) else {
            return .unknownHost
        }
        let innerStart = openParen.upperBound
        let innerEnd = rawService.index(before: rawService.endIndex)
        guard innerStart < innerEnd else {
            return .unknownHost
        }
        let owner = rawService[innerStart..<innerEnd].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !owner.isEmpty else {
            return .unknownHost
        }
        return owner.lowercased() == rawHost.lowercased() ? .matchesHost : .belongsToDifferentHost
    }

    public static func elementPID(of element: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, pid > 0 else {
            return nil
        }
        return pid
    }

    public static func isRemoteXPCUIServicePID(_ pid: pid_t) -> Bool {
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier,
              let app = NSRunningApplication(processIdentifier: pid) else {
            return false
        }
        return isRemoteXPCUIService(
            bundleID: app.bundleIdentifier,
            bundlePath: app.bundleURL?.path,
            activationPolicy: app.activationPolicy
        )
    }

    /// Returns true for system overlay / key-thief UI hosts such as Spotlight / Siri AI
    /// (`com.apple.campo`) and other non-regular helper processes that can receive keyboard focus
    /// while `NSWorkspace.frontmostApplication` still reports the previously frontmost app.
    public static func isSystemOverlayApp(
        bundleID: String?,
        appName: String? = nil,
        bundlePath: String? = nil,
        activationPolicy: NSApplication.ActivationPolicy? = nil
    ) -> Bool {
        let lowerBundle = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if lowerBundle == "com.apple.campo"
            || lowerBundle == "com.apple.spotlight"
            || lowerBundle == "com.apple.siri"
            || lowerBundle == "com.apple.sirincservice"
            || lowerBundle.hasPrefix("com.apple.spotlight.")
            || lowerBundle.hasPrefix("com.apple.siri.") {
            return true
        }
        let lowerName = appName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if lowerName == "siri" || lowerName == "siri ai" || lowerName == "spotlight" {
            return true
        }
        let lowerPath = bundlePath?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if lowerPath.contains("/siri ai.app")
            || lowerPath.contains("/spotlight.app")
            || lowerPath.contains("/siri.app") {
            return true
        }
        return false
    }

    public static func isSystemOverlayPID(_ pid: pid_t) -> Bool {
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier,
              let app = NSRunningApplication(processIdentifier: pid) else {
            return false
        }
        if isRemoteXPCUIService(
            bundleID: app.bundleIdentifier,
            bundlePath: app.bundleURL?.path,
            activationPolicy: app.activationPolicy
        ) {
            return false
        }
        return isSystemOverlayApp(
            bundleID: app.bundleIdentifier,
            appName: app.localizedName,
            bundlePath: app.bundleURL?.path,
            activationPolicy: app.activationPolicy
        )
    }

    public static func shouldAcceptSystemWideFocusedElement(
        expectedPID: pid_t?,
        actualPID: pid_t,
        isOverlay: Bool
    ) -> Bool {
        guard let expectedPID, expectedPID > 0 else { return true }
        if actualPID == expectedPID { return true }
        return isOverlay
    }

    public static func shouldPreferDirectAXInsertion(
        for element: AXUIElement,
        hostPID: pid_t?,
        elementPID: pid_t? = nil,
        isRemoteXPC: Bool = false,
        isOverlay: Bool = false
    ) -> Bool {
        let resolvedPID = elementPID ?? self.elementPID(of: element)
        let resolvedRemoteXPC = elementPID == nil && !isRemoteXPC
            ? (resolvedPID.map(isRemoteXPCUIServicePID) ?? false)
            : isRemoteXPC
        let resolvedOverlay = elementPID == nil && !isOverlay
            ? (resolvedPID.map(isSystemOverlayPID) ?? false)
            : isOverlay
        return shouldPreferDirectAXInsertion(
            hostPID: hostPID,
            elementPID: resolvedPID,
            isRemoteXPC: resolvedRemoteXPC,
            isOverlay: resolvedOverlay,
            isSingleLine: isSingleLineTextElement(element),
            isInsideNativeModalSheet: isInsideNativeModalSheet(element)
        )
    }

    public static func shouldPreferDirectAXInsertion(
        hostPID: pid_t?,
        elementPID: pid_t?,
        isRemoteXPC: Bool,
        isOverlay: Bool,
        isSingleLine: Bool,
        isInsideNativeModalSheet: Bool
    ) -> Bool {
        if isRemoteXPC, let elPID = elementPID, elPID != hostPID {
            return true
        }
        if isOverlay {
            return isSingleLine
        }
        return isSingleLine && isInsideNativeModalSheet
    }

    public static func focusedElement(for pid: pid_t? = nil) -> AXUIElement? {
        if let pid = pid, isAccessibilityRestrictedPID(pid) {
            return nil
        }
        var remoteSystemWideCandidate: AXUIElement?
        let systemWide = AXUIElementCreateSystemWide()
        if let el = copyAXElement(from: systemWide, attribute: kAXFocusedUIElementAttribute as CFString) {
            if let expectedPID = pid, expectedPID > 0 {
                var actualPID: pid_t = 0
                if AXUIElementGetPid(el, &actualPID) == .success {
                    let remoteXPC = isRemoteXPCUIServicePID(actualPID)
                    let overlay = isSystemOverlayPID(actualPID)
                    if shouldAcceptSystemWideFocusedElement(
                        expectedPID: expectedPID,
                        actualPID: actualPID,
                        isOverlay: overlay
                    ) {
                        return el
                    }
                    if remoteXPC {
                        let match = matchRemoteServiceHost(
                            serviceName: NSRunningApplication(processIdentifier: actualPID)?.localizedName,
                            hostAppName: NSRunningApplication(processIdentifier: expectedPID)?.localizedName
                        )
                        switch match {
                        case .matchesHost:
                            return el
                        case .unknownHost:
                            remoteSystemWideCandidate = el
                        case .belongsToDifferentHost:
                            break
                        }
                    }
                }
            } else {
                return el
            }
        }
        if let pid = pid, pid > 0 {
            let axApp = AXUIElementCreateApplication(pid)
            if let el = copyAXElement(from: axApp, attribute: kAXFocusedUIElementAttribute as CFString) {
                return el
            }
        }
        return remoteSystemWideCandidate
    }

    public static func roleName(of element: AXUIElement) -> String {
        var roleRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleRef) == .success,
              let role = roleRef as? String else {
            return "unknown"
        }
        return role
    }

    public static func subroleName(of element: AXUIElement) -> String? {
        var subroleRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subroleRef) == .success,
              let subrole = subroleRef as? String else {
            return nil
        }
        return subrole
    }

    public static func isSecureTextField(_ element: AXUIElement) -> Bool {
        var current: AXUIElement? = element
        for _ in 0..<3 {
            guard let el = current else { break }
            if subroleName(of: el) == (kAXSecureTextFieldSubrole as String) {
                return true
            }
            if roleName(of: el).lowercased().contains("secure") {
                return true
            }
            current = copyAXElement(from: el, attribute: kAXParentAttribute as CFString)
        }
        return false
    }

    public static func focusedWindowTitle(for pid: pid_t?) -> String? {
        guard let pid = pid, pid > 0, !isAccessibilityRestrictedPID(pid) else { return nil }
        let axApp = AXUIElementCreateApplication(pid)
        guard let window = copyAXElement(from: axApp, attribute: kAXFocusedWindowAttribute as CFString) else {
            return nil
        }
        var parts: [String] = []
        var titleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &titleRef) == .success,
           let title = titleRef as? String, !title.isEmpty {
            parts.append(title)
        }
        var docRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(window, kAXDocumentAttribute as CFString, &docRef) == .success,
           let doc = docRef as? String, !doc.isEmpty {
            parts.append(doc)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    public static func isTerminalBundleID(_ bundleID: String?) -> Bool {
        let lower = bundleID?.lowercased() ?? ""
        guard !lower.isEmpty else { return false }
        let terminalHints = [
            "terminal", "iterm", "warp", "ghostty", "alacritty",
            "kitty", "wezterm", "hyper", "tabby", "rio", "termius", "securecrt"
        ]
        return terminalHints.contains(where: { lower.contains($0) })
    }

    public static func isTerminalApp(bundleID: String?, appName: String?) -> Bool {
        if isTerminalBundleID(bundleID) {
            return true
        }
        let lowerName = appName?.lowercased() ?? ""
        guard !lowerName.isEmpty else { return false }
        let nameHints = [
            "terminal", "iterm", "warp", "ghostty", "alacritty",
            "kitty", "wezterm", "hyper", "tabby", "termius", "securecrt", "终端"
        ]
        return nameHints.contains(where: { lowerName.contains($0) })
    }

    /// Detects integrated terminal panes (e.g. VS Code / Cursor xterm.js) from AX metadata without matching normal code filenames.
    public static func isTerminalElementMetadata(
        description: String?,
        title: String?,
        domClasses: [String] = []
    ) -> Bool {
        if domClasses.contains(where: { $0.lowercased().contains("xterm") }) {
            return true
        }
        for raw in [description, title] {
            guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  !text.isEmpty else { continue }
            if text.contains("xterm") {
                return true
            }
            if text == "terminal" || text == "终端"
                || text.hasPrefix("terminal ") || text.hasPrefix("terminal,") || text.hasPrefix("terminal:")
                || text.hasPrefix("终端 ") || text.hasPrefix("终端,") || text.hasPrefix("终端：") {
                return true
            }
        }
        return false
    }

    public static func isFocusedElementTerminal(for pid: pid_t?) -> Bool {
        guard PermissionManager.accessibilityGranted,
              let focused = focusedElement(for: pid) else {
            return false
        }
        var current: AXUIElement? = focused
        for _ in 0..<3 {
            guard let el = current else { break }
            var descRef: CFTypeRef?
            let desc = (AXUIElementCopyAttributeValue(el, kAXDescriptionAttribute as CFString, &descRef) == .success)
                ? (descRef as? String) : nil
            var titleRef: CFTypeRef?
            let title = (AXUIElementCopyAttributeValue(el, kAXTitleAttribute as CFString, &titleRef) == .success)
                ? (titleRef as? String) : nil
            var domRef: CFTypeRef?
            let domClasses = (AXUIElementCopyAttributeValue(el, "AXDOMClassList" as CFString, &domRef) == .success)
                ? (domRef as? [String] ?? []) : []
            if isTerminalElementMetadata(description: desc, title: title, domClasses: domClasses) {
                return true
            }
            current = copyAXElement(from: el, attribute: kAXParentAttribute as CFString)
        }
        return false
    }

    public static func isTerminalTarget(bundleID: String?, appName: String?, pid: pid_t?) -> Bool {
        if isTerminalApp(bundleID: bundleID, appName: appName) {
            return true
        }
        if isAccessibilityRestrictedApp(bundleID: bundleID, appName: appName) {
            return false
        }
        return isFocusedElementTerminal(for: pid)
    }

    /// Walks up parent elements when Chromium/Electron focuses an inner text leaf or wrapper node.
    public static func resolveEditableContainer(from element: AXUIElement) -> AXUIElement {
        let preferredRoles: Set<String> = [
            kAXTextAreaRole as String,
            kAXTextFieldRole as String,
            "AXSearchField",
            kAXComboBoxRole as String
        ]
        let wrapperRoles: Set<String> = [
            kAXStaticTextRole as String,
            kAXGroupRole as String,
            kAXUnknownRole as String,
            "AXGenericElement"
        ]

        let initialRole = roleName(of: element)
        if preferredRoles.contains(initialRole) {
            return element
        }
        guard wrapperRoles.contains(initialRole) else {
            return element
        }

        var current = element
        for _ in 0..<4 {
            guard let parent = copyAXElement(from: current, attribute: kAXParentAttribute as CFString) else {
                break
            }
            let parentRole = roleName(of: parent)
            if preferredRoles.contains(parentRole) {
                return parent
            }
            current = parent
        }
        return element
    }

    public static func isSingleLineTextElement(_ element: AXUIElement) -> Bool {
        let container = resolveEditableContainer(from: element)
        let role = roleName(of: container)
        return role == (kAXTextFieldRole as String)
            || role == "AXSearchField"
            || role == (kAXComboBoxRole as String)
    }

    public static func isInsideNativeModalSheet(_ element: AXUIElement) -> Bool {
        var current: AXUIElement? = element
        for _ in 0..<8 {
            guard let el = current else { break }
            let role = roleName(of: el)
            if role == (kAXSheetRole as String) {
                return true
            }
            if role == "AXWebArea" || role == (kAXWindowRole as String) {
                return false
            }
            current = copyAXElement(from: el, attribute: kAXParentAttribute as CFString)
        }
        return false
    }

    public static func spliceUTF16(_ base: String, utf16Range: Range<Int>, replacement: String) -> String {
        let ns = base as NSString
        let totalLen = ns.length
        let start = max(0, min(utf16Range.lowerBound, totalLen))
        let end = max(start, min(utf16Range.upperBound, totalLen))
        return ns.replacingCharacters(in: NSRange(location: start, length: end - start), with: replacement)
    }

    public static func verifyDirectInsertion(
        inserted: String,
        beforeText: String?,
        beforeRange: Range<Int>?,
        afterText: String?,
        afterRange: Range<Int>?
    ) -> Bool {
        guard let afterText = afterText else { return false }
        if let beforeText = beforeText, let beforeRange = beforeRange {
            let expected = spliceUTF16(beforeText, utf16Range: beforeRange, replacement: inserted)
            if afterText == expected {
                if expected == beforeText && !beforeRange.isEmpty {
                    return afterRange?.isEmpty == true
                }
                return true
            }
            return afterText != beforeText && !afterText.isEmpty
        }
        if beforeRange == nil {
            return beforeText != nil && afterText != beforeText && !afterText.isEmpty
        }
        return false
    }

    @discardableResult
    public static func setSelectedTextRange(_ utf16Range: Range<Int>, of element: AXUIElement) -> Bool {
        let lower = max(0, utf16Range.lowerBound)
        let length = max(0, utf16Range.count)
        var cfRange = CFRange(location: lower, length: length)
        guard let value = AXValueCreate(.cfRange, &cfRange) else { return false }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, value) == .success
    }

    public static func hasFocusedEditableInput() -> Bool {
        if !PermissionManager.accessibilityGranted { return true }
        if !Thread.isMainThread,
           NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            return true
        }
        return focusedInputState() == .editable
    }

    enum FocusedInputState: String {
        case editable
        case noneditable
        case unknown
    }

    static func focusedInputState() -> FocusedInputState {
        guard PermissionManager.accessibilityGranted else { return .unknown }

        let frontApp = NSWorkspace.shared.frontmostApplication
        if frontApp?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            guard Thread.isMainThread else { return .unknown }
            return MainActor.assumeIsolated {
                NSApp.keyWindow?.firstResponder is NSText ? .editable : .noneditable
            }
        }

        if shouldAssumeEditableApp(
            bundleID: frontApp?.bundleIdentifier,
            appName: frontApp?.localizedName,
            executableName: frontApp?.executableURL?.lastPathComponent,
            activationPolicy: frontApp?.activationPolicy
        ) {
            return .editable
        }

        guard let pid = frontApp?.processIdentifier, pid > 0 else {
            return .noneditable
        }

        enableEnhancedAccessibilityIfNeeded(pid: pid)
        let focused = focusedElement(for: pid)
        return classifyFocusedInput(
            role: focused.map { roleName(of: resolveEditableContainer(from: $0)) },
            isEditable: focused.map(isElementEditable) ?? false
        )
    }

    /// A wrapper or text leaf can be reported in place of the actual keyboard focus.
    /// Only a recognized non-text control is enough to skip a paste attempt.
    static func classifyFocusedInput(role: String?, isEditable: Bool) -> FocusedInputState {
        if isEditable { return .editable }
        switch role {
        case "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton",
             "AXMenuItem", "AXSlider", "AXScrollBar", "AXStepper", "AXDisclosureTriangle",
             "AXIncrementor", "AXSwitch":
            return .noneditable
        default:
            return .unknown
        }
    }

    public static func isElementEditable(_ element: AXUIElement) -> Bool {
        let container = resolveEditableContainer(from: element)
        if isEditableElement(element) { return true }
        if container !== element && isEditableElement(container) { return true }
        return false
    }

    private static func isEditableElement(_ element: AXUIElement) -> Bool {
        let role = roleName(of: element)
        let editableRoles: Set<String> = [
            kAXTextAreaRole as String,
            kAXTextFieldRole as String,
            kAXComboBoxRole as String,
            "AXSearchField"
        ]
        if editableRoles.contains(role) {
            return true
        }

        var editableRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, "AXEditable" as CFString, &editableRef) == .success,
           let isEditable = editableRef as? Bool {
            return isEditable
        }

        let nonTextSettableRoles: Set<String> = [
            "AXSlider", "AXCheckBox", "AXPopUpButton", "AXScrollBar", "AXStepper",
            "AXScrollArea", "AXWindow", "AXApplication", "AXList", "AXTable",
            "AXOutline", "AXWebArea", "AXSplitGroup", "AXTabGroup", "AXToolbar",
            "AXMenuBar", "AXButton", "AXRadioButton", "AXDisclosureTriangle", "AXIncrementor"
        ]
        if !nonTextSettableRoles.contains(role) {
            var settable: DarwinBoolean = false
            if AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success,
               settable.boolValue {
                return true
            }
        }

        let containerRoles: Set<String> = [
            kAXGroupRole as String,
            kAXUnknownRole as String,
            "AXGenericElement"
        ]
        if containerRoles.contains(role) {
            // Only treat a generic container as editable when its selected text can actually be modified
            // (read-only web pages and Finder views may expose selection ranges without being editable).
            var selectedTextSettable: DarwinBoolean = false
            if AXUIElementIsAttributeSettable(
                element,
                kAXSelectedTextAttribute as CFString,
                &selectedTextSettable
            ) == .success, selectedTextSettable.boolValue {
                return true
            }
        }

        return false
    }

    /// Reads placeholder text (e.g. "有问题尽管问，@ 或 /") if exposed via AXPlaceholderValue.
    public static func placeholderText(of element: AXUIElement) -> String? {
        if let direct = readPlaceholderAttribute(of: element) {
            return direct
        }
        let container = resolveEditableContainer(from: element)
        if container !== element, let containerPh = readPlaceholderAttribute(of: container) {
            return containerPh
        }
        return nil
    }

    /// Reads accessibility description/title label (some Chromium/Electron editors expose placeholder copy here
    /// rather than via `AXPlaceholderValue`).
    public static func accessibleLabel(of element: AXUIElement) -> String? {
        if let direct = readLabelAttribute(of: element) {
            return direct
        }
        let container = resolveEditableContainer(from: element)
        if container !== element, let containerLabel = readLabelAttribute(of: container) {
            return containerLabel
        }
        return nil
    }

    /// Reads the UTF-16 selected text range (`location..<(location + length)`) if exposed by the editor.
    public static func selectedTextRange(of element: AXUIElement) -> Range<Int>? {
        if let direct = readCFRangeAttribute(kAXSelectedTextRangeAttribute as CFString, of: element) {
            return direct
        }
        let container = resolveEditableContainer(from: element)
        if container !== element {
            return readCFRangeAttribute(kAXSelectedTextRangeAttribute as CFString, of: container)
        }
        return nil
    }

    /// Returns true while an input method (IME) reports an active marked/composing text range.
    public static func hasMarkedText(of element: AXUIElement) -> Bool {
        if let range = readCFRangeAttribute("AXMarkedTextRange" as CFString, of: element), !range.isEmpty {
            return true
        }
        let container = resolveEditableContainer(from: element)
        if container !== element,
           let range = readCFRangeAttribute("AXMarkedTextRange" as CFString, of: container), !range.isEmpty {
            return true
        }
        return false
    }

    private static func readCFRangeAttribute(_ attr: CFString, of element: AXUIElement) -> Range<Int>? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr, &ref) == .success,
              let value = ref,
              CFGetTypeID(value) == AXValueGetTypeID() else {
            return nil
        }
        var cfRange = CFRange(location: 0, length: 0)
        guard AXValueGetValue(value as! AXValue, .cfRange, &cfRange),
              cfRange.location >= 0,
              cfRange.length >= 0 else {
            return nil
        }
        return cfRange.location..<(cfRange.location + cfRange.length)
    }

    private static func readPlaceholderAttribute(of element: AXUIElement) -> String? {
        var phRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPlaceholderValueAttribute as CFString, &phRef) == .success,
              let ph = phRef as? String else {
            return nil
        }
        let trimmed = ph.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func readLabelAttribute(of element: AXUIElement) -> String? {
        for attr in [kAXDescriptionAttribute as CFString, kAXTitleAttribute as CFString] {
            var ref: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, attr, &ref) == .success,
               let text = ref as? String {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return trimmed
                }
            }
        }
        return nil
    }

    /// Reads text from native AppKit fields as well as Electron / Chromium / WebKit contenteditable editors,
    /// while refusing to misreport empty-field placeholder overlays as user-entered text.
    /// Set `allowStaticTextFallback` to `false` when capturing cursor context so non-editable placeholder overlays
    /// (which lack `AXPlaceholderValue` / `AXNumberOfCharacters`) are never scraped via child `AXStaticText` traversal.
    public static func readText(
        of element: AXUIElement,
        allowStaticTextFallback: Bool = true
    ) -> String? {
        let placeholder = placeholderText(of: element)
        func strippingPlaceholder(_ text: String) -> String {
            guard let ph = placeholder else { return text }
            return text.trimmingCharacters(in: .whitespacesAndNewlines) == ph ? "" : text
        }

        // 1. Standard AXValue
        var valueRef: CFTypeRef?
        let valErr = AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &valueRef)
        let directString = (valErr == .success) ? (valueRef as? String) : nil
        if let direct = directString, !direct.isEmpty {
            return strippingPlaceholder(direct)
        }

        // 2. Parameterized AXStringForRange (common on Chromium / WebView text inputs)
        var countRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXNumberOfCharactersAttribute as CFString, &countRef) == .success,
           let num = countRef as? NSNumber {
            let rawLength = num.intValue
            if rawLength == 0 {
                // Element explicitly reports 0 characters; do NOT walk static-text placeholder overlays.
                return ""
            }
            let length = min(max(0, rawLength), 8000)
            if length > 0 {
                var cfRange = CFRange(location: 0, length: length)
                if let rangeVal = AXValueCreate(.cfRange, &cfRange) {
                    var strRef: CFTypeRef?
                    if AXUIElementCopyParameterizedAttributeValue(
                        element,
                        kAXStringForRangeParameterizedAttribute as CFString,
                        rangeVal,
                        &strRef
                    ) == .success, let str = strRef as? String {
                        return strippingPlaceholder(str)
                    }
                }
            }
        }

        // 3. Chromium / WebKit TextMarker protocol (contenteditable / Lexical / ProseMirror)
        if let markerText = readTextUsingTextMarkers(of: element) {
            return strippingPlaceholder(markerText)
        }
        let container = resolveEditableContainer(from: element)
        if container !== element, let markerText = readTextUsingTextMarkers(of: container) {
            return strippingPlaceholder(markerText)
        }

        // 4. Bounded recursive traversal of AXStaticText children (skipping known placeholder text)
        if allowStaticTextFallback {
            var collected = ""
            var visited = 0
            collectStaticText(
                from: element,
                placeholder: placeholder,
                depth: 0,
                maxDepth: 10,
                maxNodes: 200,
                visited: &visited,
                output: &collected
            )
            if !collected.isEmpty {
                return strippingPlaceholder(collected)
            }
        }

        return directString.map(strippingPlaceholder)
    }

    private static func readTextUsingTextMarkers(of element: AXUIElement) -> String? {
        var startRef: CFTypeRef?
        var endRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, "AXStartTextMarker" as CFString, &startRef) == .success,
              AXUIElementCopyAttributeValue(element, "AXEndTextMarker" as CFString, &endRef) == .success,
              let startMarker = startRef,
              let endMarker = endRef else {
            return nil
        }

        let markers = [startMarker, endMarker] as CFArray
        var markerRangeRef: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element,
            "AXTextMarkerRangeForUnorderedTextMarkers" as CFString,
            markers,
            &markerRangeRef
        ) == .success, let markerRange = markerRangeRef else {
            return nil
        }

        var textRef: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element,
            "AXStringForTextMarkerRange" as CFString,
            markerRange,
            &textRef
        ) == .success, let text = textRef as? String else {
            return nil
        }
        return text
    }

    private static func copyAXElement(from parent: AXUIElement, attribute: CFString) -> AXUIElement? {
        var ref: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(parent, attribute, &ref)
        guard err == .success, let value = ref, CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return (value as! AXUIElement)
    }

    private static func collectStaticText(
        from element: AXUIElement,
        placeholder: String?,
        depth: Int,
        maxDepth: Int,
        maxNodes: Int,
        visited: inout Int,
        output: inout String
    ) {
        guard depth <= maxDepth, visited < maxNodes else { return }
        visited += 1

        let role = roleName(of: element)
        if role == (kAXStaticTextRole as String) {
            var valRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &valRef) == .success,
               let text = valRef as? String, !text.isEmpty {
                if let ph = placeholder, text.trimmingCharacters(in: .whitespacesAndNewlines) == ph {
                    return
                }
                output.append(text)
            }
            return
        }

        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else {
            return
        }

        for child in children {
            guard visited < maxNodes else { break }
            collectStaticText(
                from: child,
                placeholder: placeholder,
                depth: depth + 1,
                maxDepth: maxDepth,
                maxNodes: maxNodes,
                visited: &visited,
                output: &output
            )
        }
    }
}
