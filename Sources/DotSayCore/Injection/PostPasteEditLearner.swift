import Foundation
import AppKit
import ApplicationServices
import os

public enum PostPasteEditDiff {
    public static func extractReplacement(original: String, edited: String) -> (source: String, target: String)? {
        guard original != edited, !edited.isEmpty else { return nil }

        let origChars = Array(original)
        let editChars = Array(edited)

        var prefixLen = 0
        let maxPrefix = min(origChars.count, editChars.count)
        while prefixLen < maxPrefix && origChars[prefixLen] == editChars[prefixLen] {
            prefixLen += 1
        }

        var suffixLen = 0
        let maxSuffix = min(origChars.count - prefixLen, editChars.count - prefixLen)
        while suffixLen < maxSuffix
            && origChars[origChars.count - 1 - suffixLen] == editChars[editChars.count - 1 - suffixLen] {
            suffixLen += 1
        }

        var origStart = prefixLen
        var origEnd = origChars.count - suffixLen
        var editStart = prefixLen
        var editEnd = editChars.count - suffixLen

        // Expand left across contiguous ASCII word characters so partial edits capture the whole word
        while origStart > 0 && editStart > 0
            && isASCIIWordChar(origChars[origStart - 1])
            && isASCIIWordChar(editChars[editStart - 1]) {
            origStart -= 1
            editStart -= 1
        }

        // Expand right across contiguous ASCII word characters
        while origEnd < origChars.count && editEnd < editChars.count
            && isASCIIWordChar(origChars[origEnd])
            && isASCIIWordChar(editChars[editEnd]) {
            origEnd += 1
            editEnd += 1
        }

        let source = String(origChars[origStart..<origEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
        let target = String(editChars[editStart..<editEnd]).trimmingCharacters(in: .whitespacesAndNewlines)

        guard !source.isEmpty, !target.isEmpty, source != target else { return nil }
        guard source.count >= 2, source.count <= 24, target.count <= 24 else { return nil }
        guard !source.contains(where: { $0.isNewline }), !target.contains(where: { $0.isNewline }) else { return nil }
        guard !isPurePunctuationOrWhitespace(source), !isPurePunctuationOrWhitespace(target) else { return nil }
        guard !containsDisallowedTargetPunctuation(target: target, source: source) else { return nil }

        if original.count > 12 && source.count > Int(Double(original.count) * 0.6) {
            return nil
        }

        // If the entire pasted text was replaced with zero shared prefix/suffix (for example,
        // user deleted a short utterance and an input placeholder or brand-new text appeared),
        // only accept it when it clearly looks like a phonetic/brand correction.
        let isTotalReplacement = (prefixLen == 0 && suffixLen == 0)
        if isTotalReplacement && !shouldLearnImmediately(source: source, target: target) {
            return nil
        }

        return (source, target)
    }

    /// Returns true when the correction looks like a genuine homophone/phonetic/spelling fix
    /// worth remembering immediately; unrelated wording edits (e.g. 分支→main, 键盘→胶囊, bot→bug)
    /// are never learned on the first edit and require repeated identical confirmation.
    public static func shouldLearnImmediately(source: String, target: String) -> Bool {
        let srcHasASCII = containsASCIIAlnum(source)
        let dstHasASCII = containsASCIIAlnum(target)

        // CJK -> ASCII: only learn immediately if the Chinese source is a genuine phonetic transliteration
        // of the English target (e.g. 欧卡→Orca, 杰米尼→Gemini), NOT semantic/wording swaps like 分支→main.
        if dstHasASCII && !srcHasASCII {
            guard source.count <= 8 else { return false }
            let pyS = foldPhonetic(toToneStrippedPinyin(source))
            let asciiT = foldPhonetic(asciiLettersOnly(target))
            guard pyS.count >= 2, asciiT.count >= 2 else { return false }
            return normalizedSimilarity(pyS, asciiT) >= 0.60
        }

        // ASCII -> ASCII: immediate only for casing fixes or close spelling/ASR approximations (>= 0.55).
        if srcHasASCII && dstHasASCII {
            let s = source.lowercased()
            let t = target.lowercased()
            return s == t || normalizedSimilarity(s, t) >= 0.55
        }

        if isPureCJK(source) && isPureCJK(target) {
            guard source.count == target.count else { return false }
            let pyS = toToneStrippedPinyin(source)
            let pyT = toToneStrippedPinyin(target)
            guard !pyS.isEmpty, !pyT.isEmpty else { return false }
            return normalizedSimilarity(pyS, pyT) >= 0.78
        }

        return false
    }

    private static func asciiLettersOnly(_ value: String) -> String {
        value.lowercased().filter { $0 >= "a" && $0 <= "z" }
    }

    /// Folds common English-to-Pinyin phonetic equivalents so transliterations compare accurately.
    private static func foldPhonetic(_ value: String) -> String {
        var s = value.lowercased()
        let replacements: [(String, String)] = [
            ("ph", "f"),
            ("zh", "z"),
            ("ch", "c"),
            ("sh", "s"),
            ("ee", "i"),
            ("oo", "u"),
            ("k", "c"),
            ("q", "c"),
            ("j", "g"),
            ("x", "s")
        ]
        for (from, to) in replacements {
            s = s.replacingOccurrences(of: from, with: to)
        }
        return s
    }

    private static func containsASCIIAlnum(_ value: String) -> Bool {
        value.unicodeScalars.contains { scalar in
            let v = scalar.value
            return (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122)
        }
    }

    private static func isPureCJK(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return trimmed.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 0x4E00 && v <= 0x9FFF) || (v >= 0x3400 && v <= 0x4DBF)
        }
    }

    private static func toToneStrippedPinyin(_ value: String) -> String {
        let mutable = NSMutableString(string: value)
        CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
        CFStringTransform(mutable, nil, kCFStringTransformStripDiacritics, false)
        let lower = (mutable as String).lowercased()
        return lower.filter { $0 >= "a" && $0 <= "z" }
    }

    private static func normalizedSimilarity(_ a: String, _ b: String) -> Double {
        let aChars = Array(a)
        let bChars = Array(b)
        let maxLen = max(aChars.count, bChars.count)
        guard maxLen > 0 else { return 0.0 }
        let dist = levenshteinDistance(aChars, bChars)
        return 1.0 - Double(dist) / Double(maxLen)
    }

    private static func levenshteinDistance(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = Array(0...b.count)
        var curr = Array(repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            curr[0] = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
            }
            swap(&prev, &curr)
        }
        return prev[b.count]
    }

    private static func isASCIIWordChar(_ ch: Character) -> Bool {
        guard ch.unicodeScalars.count == 1, let v = ch.unicodeScalars.first?.value else { return false }
        return (v >= 65 && v <= 90) || (v >= 97 && v <= 122) || (v >= 48 && v <= 57) || v == 95 || v == 45
    }

    private static func isPurePunctuationOrWhitespace(_ value: String) -> Bool {
        value.unicodeScalars.allSatisfy {
            CharacterSet.punctuationCharacters.contains($0)
                || CharacterSet.whitespacesAndNewlines.contains($0)
                || CharacterSet.symbols.contains($0)
        }
    }

    /// Rejects UI placeholder hints or full clause replacements containing sentence punctuation / @ prompts
    /// when those characters were not present in the original source span.
    private static func containsDisallowedTargetPunctuation(target: String, source: String) -> Bool {
        let disallowed: Set<Character> = [
            "，", "。", "？", "！", "、", "：", "；", "…",
            ",", "?", "!", ";", "@"
        ]
        for ch in target where disallowed.contains(ch) {
            if !source.contains(ch) {
                return true
            }
        }
        return false
    }
}

@MainActor
public final class PostPasteEditLearner {
    private static let logger = Logger(subsystem: "com.dotsay.app", category: "EditLearner")

    private var startTask: Task<Void, Never>?
    private var returnCheckTask: Task<Void, Never>?
    private var pollTimer: Timer?
    private var observationStartedAt: Date?
    private var targetPID: pid_t = 0
    private var targetElement: AXUIElement?
    private var pastedText: String = ""
    private var placeholderText: String?
    private var prefixAnchor: String = ""
    private var suffixAnchor: String = ""
    private var lastObservedRegion: String = ""
    private var lastNonEmptyEditedRegion: String = ""
    private var lastChangeAt: Date?
    private var onLearned: ((String, String) -> Void)?
    // Intentionally preserved across cancel() so unrelated edits require 3 identical occurrences across dictations
    private var pendingCandidates: [String: Int] = [:]
    private static let maxPendingCandidates = 100

    public init() {}

    deinit {
        startTask?.cancel()
        returnCheckTask?.cancel()
        pollTimer?.invalidate()
    }

    public func cancel() {
        startTask?.cancel()
        startTask = nil
        returnCheckTask?.cancel()
        returnCheckTask = nil
        pollTimer?.invalidate()
        pollTimer = nil
        targetElement = nil
        onLearned = nil
        observationStartedAt = nil
        lastChangeAt = nil
        lastObservedRegion = ""
        lastNonEmptyEditedRegion = ""
        pastedText = ""
        placeholderText = nil
        prefixAnchor = ""
        suffixAnchor = ""
    }

    /// Skips auto-learning in accessibility-restricted apps (e.g. WeChat), password managers, terminals,
    /// and sensitive windows/documents (e.g. `.env`, `.key`).
    public nonisolated static func shouldSkipObservation(
        bundleID: String?,
        appName: String?,
        windowTitle: String?
    ) -> Bool {
        AXTextReader.isAccessibilityRestrictedApp(bundleID: bundleID, appName: appName)
            || ActiveContextReader.isSensitiveContextApp(bundleID: bundleID, appName: appName)
            || ActiveContextReader.isSensitiveWindowOrDocument(windowTitle)
    }

    /// Performs one final AX read and finalizes any pending edit before the next dictation starts.
    public func flushAndCancel() {
        guard observationStartedAt != nil else {
            cancel()
            return
        }
        if let frontApp = NSWorkspace.shared.frontmostApplication,
           frontApp.processIdentifier == targetPID {
            if AXTextReader.isAccessibilityRestrictedApp(
                bundleID: frontApp.bundleIdentifier,
                appName: frontApp.localizedName
            ) || Self.shouldSkipObservation(
                bundleID: frontApp.bundleIdentifier,
                appName: frontApp.localizedName,
                windowTitle: AXTextReader.focusedWindowTitle(for: targetPID)
            ) {
                cancel()
                return
            }
            if let element = targetElement,
               !AXTextReader.isSecureTextField(element),
               let currentValue = AXTextReader.readText(of: element),
               let editedRegion = extractRegion(from: currentValue) {
                let trimmed = editedRegion.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty && (placeholderText == nil || trimmed != placeholderText) {
                    lastNonEmptyEditedRegion = editedRegion
                }
            }
        }
        finalizeFromLastNonEmpty()
    }

    public func beginObservation(pastedText: String, onLearned: @escaping (String, String) -> Void) {
        cancel()
        guard PermissionManager.accessibilityGranted else { return }
        let trimmedPaste = pastedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedPaste.count >= 2, trimmedPaste.count <= 200 else { return }

        guard let frontApp = NSWorkspace.shared.frontmostApplication else { return }
        let pid = frontApp.processIdentifier
        if AXTextReader.isAccessibilityRestrictedApp(
            bundleID: frontApp.bundleIdentifier,
            appName: frontApp.localizedName
        ) || Self.shouldSkipObservation(
            bundleID: frontApp.bundleIdentifier,
            appName: frontApp.localizedName,
            windowTitle: AXTextReader.focusedWindowTitle(for: pid)
        ) {
            Self.logger.debug("Skipped sensitive/restricted app/window observation (pid=\(pid, privacy: .public))")
            return
        }
        AXTextReader.enableEnhancedAccessibilityIfNeeded(pid: pid)

        startTask = Task { @MainActor [weak self] in
            let retryDelaysNs: [UInt64] = [250_000_000, 350_000_000, 450_000_000]
            for (attempt, delayNs) in retryDelaysNs.enumerated() {
                try? await Task.sleep(nanoseconds: delayNs)
                guard let self = self, !Task.isCancelled else { return }
                guard let currentFront = NSWorkspace.shared.frontmostApplication,
                      currentFront.processIdentifier == pid else {
                    Self.logger.debug("Aborted: frontmost app changed (pid=\(pid, privacy: .public))")
                    return
                }
                if AXTextReader.isAccessibilityRestrictedApp(
                    bundleID: currentFront.bundleIdentifier,
                    appName: currentFront.localizedName
                ) || Self.shouldSkipObservation(
                    bundleID: currentFront.bundleIdentifier,
                    appName: currentFront.localizedName,
                    windowTitle: AXTextReader.focusedWindowTitle(for: pid)
                ) {
                    Self.logger.debug("Skipped sensitive window observation (pid=\(pid, privacy: .public))")
                    return
                }
                AXTextReader.enableEnhancedAccessibilityIfNeeded(pid: pid)

                guard let rawFocused = AXTextReader.focusedElement(for: pid) else {
                    if attempt == retryDelaysNs.count - 1 {
                        Self.logger.debug("Unavailable focused AX element (pid=\(pid, privacy: .public))")
                    }
                    continue
                }

                guard !AXTextReader.isSecureTextField(rawFocused) else {
                    Self.logger.debug("Skipped secure text field observation (pid=\(pid, privacy: .public))")
                    return
                }

                let resolved = AXTextReader.resolveEditableContainer(from: rawFocused)
                let rawRole = AXTextReader.roleName(of: rawFocused)
                let resolvedRole = AXTextReader.roleName(of: resolved)

                var chosenElement: AXUIElement = resolved
                var chosenText: String? = AXTextReader.readText(of: resolved)
                var matchRange = chosenText.flatMap { text in
                    text.range(of: pastedText, options: [.backwards])
                        ?? text.range(of: trimmedPaste, options: [.backwards])
                }

                if matchRange == nil && resolved !== rawFocused {
                    let rawText = AXTextReader.readText(of: rawFocused)
                    if let rawMatch = rawText.flatMap({ text in
                        text.range(of: pastedText, options: [.backwards])
                            ?? text.range(of: trimmedPaste, options: [.backwards])
                    }) {
                        chosenElement = rawFocused
                        chosenText = rawText
                        matchRange = rawMatch
                    }
                }

                guard let initialValue = chosenText, let range = matchRange else {
                    if attempt == retryDelaysNs.count - 1 {
                        let len = chosenText?.count ?? -1
                        Self.logger.debug("No match (pid=\(pid, privacy: .public) rawRole=\(rawRole, privacy: .public) resRole=\(resolvedRole, privacy: .public) readLen=\(len, privacy: .public) pasteLen=\(trimmedPaste.count, privacy: .public))")
                    }
                    continue
                }

                let matchedText = String(initialValue[range])
                let prefixSlice = initialValue[..<range.lowerBound]
                let suffixSlice = initialValue[range.upperBound...]

                self.targetPID = pid
                self.targetElement = chosenElement
                self.pastedText = matchedText
                self.placeholderText = AXTextReader.placeholderText(of: chosenElement)
                self.prefixAnchor = String(prefixSlice.suffix(16))
                self.suffixAnchor = String(suffixSlice.prefix(16))
                self.lastObservedRegion = matchedText
                self.lastNonEmptyEditedRegion = matchedText
                self.lastChangeAt = nil
                self.observationStartedAt = Date()
                self.onLearned = onLearned

                Self.logger.debug("Observing (pid=\(pid, privacy: .public) rawRole=\(rawRole, privacy: .public) resRole=\(resolvedRole, privacy: .public) len=\(matchedText.count, privacy: .public))")
                self.pollTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.poll()
                    }
                }
                return
            }
        }
    }

    /// Captures the edited text immediately before Return sends/clears a chat input box.
    public func handleReturnKeyPressed() {
        guard observationStartedAt != nil, let element = targetElement else { return }

        if let currentValue = AXTextReader.readText(of: element),
           let editedRegion = extractRegion(from: currentValue) {
            let trimmed = editedRegion.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && (placeholderText == nil || trimmed != placeholderText) {
                lastNonEmptyEditedRegion = editedRegion
            }
        }

        returnCheckTask?.cancel()
        returnCheckTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard let self = self, !Task.isCancelled, self.observationStartedAt != nil else { return }

            let sameApp = NSWorkspace.shared.frontmostApplication?.processIdentifier == self.targetPID
            let currentText = self.targetElement.flatMap { AXTextReader.readText(of: $0) }
            let trimmedNow = currentText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let isClearedOrPlaceholder = trimmedNow.isEmpty || (self.placeholderText != nil && trimmedNow == self.placeholderText)

            if !sameApp || isClearedOrPlaceholder {
                self.finalizeFromLastNonEmpty()
            }
        }
    }

    private func poll() {
        guard let startedAt = observationStartedAt,
              Date().timeIntervalSince(startedAt) <= 15.0 else {
            finalizeFromLastNonEmpty()
            return
        }

        guard let frontApp = NSWorkspace.shared.frontmostApplication,
              frontApp.processIdentifier == targetPID,
              let element = targetElement else {
            finalizeFromLastNonEmpty()
            return
        }

        if AXTextReader.isAccessibilityRestrictedApp(
            bundleID: frontApp.bundleIdentifier,
            appName: frontApp.localizedName
        ) || Self.shouldSkipObservation(
            bundleID: frontApp.bundleIdentifier,
            appName: frontApp.localizedName,
            windowTitle: AXTextReader.focusedWindowTitle(for: targetPID)
        ) || AXTextReader.isSecureTextField(element) {
            cancel()
            return
        }

        guard let currentValue = AXTextReader.readText(of: element) else {
            finalizeFromLastNonEmpty()
            return
        }

        let trimmedFull = currentValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedFull.isEmpty || (placeholderText != nil && trimmedFull == placeholderText) {
            finalizeFromLastNonEmpty()
            return
        }

        guard let editedRegion = extractRegion(from: currentValue) else {
            finalizeFromLastNonEmpty()
            return
        }

        let trimmedRegion = editedRegion.trimmingCharacters(in: .whitespacesAndNewlines)
        if placeholderText != nil && trimmedRegion == placeholderText {
            finalizeFromLastNonEmpty()
            return
        }
        if !trimmedRegion.isEmpty {
            lastNonEmptyEditedRegion = editedRegion
        }

        if editedRegion != lastObservedRegion {
            lastObservedRegion = editedRegion
            lastChangeAt = Date()
            return
        }

        if editedRegion != pastedText,
           !trimmedRegion.isEmpty,
           let changedAt = lastChangeAt,
           Date().timeIntervalSince(changedAt) >= 1.0 {
            finalizeFromLastNonEmpty()
        }
    }

    private func finalizeFromLastNonEmpty() {
        let original = pastedText
        let edited = lastNonEmptyEditedRegion
        let callback = onLearned
        cancel()

        guard !original.isEmpty, !edited.isEmpty, edited != original else { return }
        if let learned = PostPasteEditDiff.extractReplacement(original: original, edited: edited) {
            if PostPasteEditDiff.shouldLearnImmediately(source: learned.source, target: learned.target) {
                Self.logger.notice("Learned replacement (srcLen=\(learned.source.count, privacy: .public) dstLen=\(learned.target.count, privacy: .public))")
                callback?(learned.source, learned.target)
            } else {
                let key = "\(learned.source.lowercased())\u{1F}\(learned.target)"
                let nextCount = (pendingCandidates[key] ?? 0) + 1
                if nextCount >= 3 {
                    pendingCandidates.removeValue(forKey: key)
                    Self.logger.notice("Learned repeated replacement (srcLen=\(learned.source.count, privacy: .public) dstLen=\(learned.target.count, privacy: .public))")
                    callback?(learned.source, learned.target)
                } else {
                    if pendingCandidates.count >= Self.maxPendingCandidates && pendingCandidates[key] == nil {
                        pendingCandidates.removeAll()
                    }
                    pendingCandidates[key] = nextCount
                    Self.logger.debug("Deferred non-similar edit (count=\(nextCount, privacy: .public)/3)")
                }
            }
        } else {
            Self.logger.debug("Edit ignored by diff filter (origLen=\(original.count, privacy: .public) editLen=\(edited.count, privacy: .public))")
        }
    }

    private func extractRegion(from value: String) -> String? {
        var startIdx = value.startIndex
        if !prefixAnchor.isEmpty {
            guard let preRange = value.range(of: prefixAnchor) else { return nil }
            startIdx = preRange.upperBound
        }

        var endIdx = value.endIndex
        if !suffixAnchor.isEmpty {
            let searchArea = value[startIdx...]
            guard let sufRange = searchArea.range(of: suffixAnchor, options: [.backwards]) else { return nil }
            endIdx = sufRange.lowerBound
        }

        guard startIdx <= endIdx else { return nil }
        return String(value[startIdx..<endIdx])
    }
}
