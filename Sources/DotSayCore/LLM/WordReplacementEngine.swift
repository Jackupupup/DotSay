import Foundation

public struct ReplacementHit: Equatable, Sendable {
    public let original: String
    public let target: String
    public let charRange: Range<Int>
    public let ruleID: UUID?

    public init(original: String, target: String, charRange: Range<Int>, ruleID: UUID? = nil) {
        self.original = original
        self.target = target
        self.charRange = charRange
        self.ruleID = ruleID
    }
}

public struct ReplacementResult: Equatable, Sendable {
    public let text: String
    public let hits: [ReplacementHit]
    public let lockedCharRanges: [Range<Int>]

    public init(text: String, hits: [ReplacementHit], lockedCharRanges: [Range<Int>]) {
        self.text = text
        self.hits = hits
        self.lockedCharRanges = lockedCharRanges
    }
}

public enum WordReplacementEngine {
    public static func isValidRegex(_ pattern: String) -> Bool {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return (try? NSRegularExpression(pattern: trimmed, options: [])) != nil
    }

    public static func apply(
        to text: String,
        rules: [WordReplacementRule],
        activeAppBundleID: String? = nil
    ) -> String {
        applyDetailed(to: text, rules: rules, activeAppBundleID: activeAppBundleID).text
    }

    public static func applyDetailed(
        to text: String,
        rules: [WordReplacementRule],
        activeAppBundleID: String? = nil
    ) -> ReplacementResult {
        guard !text.isEmpty, !rules.isEmpty else {
            return ReplacementResult(text: text, hits: [], lockedCharRanges: [])
        }

        let eligibleRules = rules.filter { rule in
            guard rule.enabled else { return false }
            guard !rule.appBundleIDs.isEmpty else { return true }
            guard let active = activeAppBundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  !active.isEmpty else {
                return false
            }
            return rule.appBundleIDs.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == active }
        }
        guard !eligibleRules.isEmpty else {
            return ReplacementResult(text: text, hits: [], lockedCharRanges: [])
        }

        let literalResult = applyLiteralRules(to: text, rules: eligibleRules.filter { !$0.isRegex })
        let regexRules = eligibleRules.filter { $0.isRegex }
        guard !regexRules.isEmpty else {
            return literalResult
        }

        return applyRegexRules(
            to: literalResult.text,
            initialHits: literalResult.hits,
            initialLockedRanges: literalResult.lockedCharRanges,
            regexRules: regexRules
        )
    }

    /// Applies one-sided ASCII word boundaries so:
    /// - `"api"` gets both boundaries (`rapidapi` stays intact)
    /// - `"你好"` gets neither (matches inside Chinese sentences)
    /// - `"到say"` gets right boundary only (matches `"打开到say设置"`, never `"到saying"`)
    /// - `"dot说"` gets left boundary only (matches `"用 dot说"`, never `"robot说"`)
    public static func asciiBoundaryPattern(for literal: String, scopedPattern: String) -> String {
        let leading = literal.unicodeScalars.first.map(isASCIIWordScalar) == true ? "(?<![A-Za-z0-9_])" : ""
        let trailing = literal.unicodeScalars.last.map(isASCIIWordScalar) == true ? "(?![A-Za-z0-9_])" : ""
        return "\(leading)\(scopedPattern)\(trailing)"
    }

    // MARK: - Phase A: Single-Pass Literal & Multi-Alias Rules

    private struct LiteralVariant {
        let source: String
        let target: String
        let caseSensitive: Bool
        let ruleID: UUID
    }

    private static func applyLiteralRules(to text: String, rules: [WordReplacementRule]) -> ReplacementResult {
        guard !rules.isEmpty else {
            return ReplacementResult(text: text, hits: [], lockedCharRanges: [])
        }

        var variants: [LiteralVariant] = []
        for rule in rules {
            let dst = rule.target.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !dst.isEmpty else { continue }
            for src in rule.sourceVariants {
                if rule.caseSensitive {
                    guard src != dst else { continue }
                } else if src == dst {
                    continue
                }
                variants.append(LiteralVariant(source: src, target: dst, caseSensitive: rule.caseSensitive, ruleID: rule.id))
            }
        }

        guard !variants.isEmpty else {
            return ReplacementResult(text: text, hits: [], lockedCharRanges: [])
        }

        // Longest-first; when lengths tie, case-sensitive takes priority so exact casing rules win.
        variants.sort { lhs, rhs in
            if lhs.source.count != rhs.source.count {
                return lhs.source.count > rhs.source.count
            }
            if lhs.caseSensitive != rhs.caseSensitive {
                return lhs.caseSensitive && !rhs.caseSensitive
            }
            return false
        }

        var deduped: [LiteralVariant] = []
        var exactLookup: [String: (target: String, ruleID: UUID)] = [:]
        var lowerLookup: [String: (target: String, ruleID: UUID)] = [:]
        var seenExact = Set<String>()
        var seenLower = Set<String>()

        for variant in variants {
            if variant.caseSensitive {
                if seenExact.insert(variant.source).inserted {
                    deduped.append(variant)
                    exactLookup[variant.source] = (variant.target, variant.ruleID)
                }
            } else {
                let lower = variant.source.lowercased()
                if seenLower.insert(lower).inserted {
                    deduped.append(variant)
                    lowerLookup[lower] = (variant.target, variant.ruleID)
                }
            }
        }

        var subPatterns: [String] = []
        subPatterns.reserveCapacity(deduped.count)

        for variant in deduped {
            let escaped = NSRegularExpression.escapedPattern(for: variant.source)
            let scoped = variant.caseSensitive ? "(?-i:\(escaped))" : "(?i:\(escaped))"
            subPatterns.append(Self.asciiBoundaryPattern(for: variant.source, scopedPattern: scoped))
        }

        let combinedPattern = subPatterns.joined(separator: "|")
        guard let regex = try? NSRegularExpression(pattern: combinedPattern, options: []) else {
            return ReplacementResult(text: text, hits: [], lockedCharRanges: [])
        }

        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = regex.matches(in: text, options: [], range: fullRange)
        guard !matches.isEmpty else {
            return ReplacementResult(text: text, hits: [], lockedCharRanges: [])
        }

        var output = ""
        output.reserveCapacity(text.count)
        var outputCharCount = 0
        var cursor = text.startIndex
        var hits: [ReplacementHit] = []
        var lockedRanges: [Range<Int>] = []

        for match in matches {
            guard let swiftRange = Range(match.range, in: text), swiftRange.lowerBound >= cursor else {
                continue
            }
            let unchanged = text[cursor..<swiftRange.lowerBound]
            output.append(contentsOf: unchanged)
            outputCharCount += unchanged.count

            let matched = String(text[swiftRange])
            let resolved = exactLookup[matched] ?? lowerLookup[matched.lowercased()]
            let replacement = resolved?.target ?? matched

            let startChar = outputCharCount
            output.append(replacement)
            outputCharCount += replacement.count
            let range = startChar..<outputCharCount

            hits.append(ReplacementHit(original: matched, target: replacement, charRange: range, ruleID: resolved?.ruleID))
            lockedRanges.append(range)
            cursor = swiftRange.upperBound
        }

        if cursor < text.endIndex {
            output.append(contentsOf: text[cursor..<text.endIndex])
        }

        return ReplacementResult(text: output, hits: hits, lockedCharRanges: lockedRanges)
    }

    // MARK: - Phase B: Regex Rules (Unlocked Spans Only)

    private static func applyRegexRules(
        to text: String,
        initialHits: [ReplacementHit],
        initialLockedRanges: [Range<Int>],
        regexRules: [WordReplacementRule]
    ) -> ReplacementResult {
        var currentText = text
        var lockedRanges = mergeRanges(initialLockedRanges)
        var allHits = initialHits

        for rule in regexRules {
            let pattern = rule.source.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !pattern.isEmpty else { continue }
            let options: NSRegularExpression.Options = rule.caseSensitive ? [] : [.caseInsensitive]
            guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
                continue
            }

            let chars = Array(currentText)
            var segments: [(text: String, locked: Bool)] = []
            var cursor = 0

            for locked in lockedRanges {
                let low = max(0, min(locked.lowerBound, chars.count))
                let high = max(low, min(locked.upperBound, chars.count))
                if low > cursor {
                    segments.append((String(chars[cursor..<low]), false))
                }
                if high > low {
                    segments.append((String(chars[low..<high]), true))
                }
                cursor = high
            }
            if cursor < chars.count {
                segments.append((String(chars[cursor..<chars.count]), false))
            }

            var newText = ""
            var newLocked: [Range<Int>] = []
            var newCharCount = 0
            var didModify = false

            for segment in segments {
                if segment.locked {
                    let start = newCharCount
                    newText.append(segment.text)
                    newCharCount += segment.text.count
                    newLocked.append(start..<newCharCount)
                    continue
                }

                let segStr = segment.text
                let fullNSRange = NSRange(segStr.startIndex..<segStr.endIndex, in: segStr)
                let matches = regex.matches(in: segStr, options: [], range: fullNSRange)
                guard !matches.isEmpty else {
                    newText.append(segStr)
                    newCharCount += segStr.count
                    continue
                }

                var segCursor = segStr.startIndex
                for match in matches {
                    guard let swiftRange = Range(match.range, in: segStr), swiftRange.lowerBound >= segCursor else {
                        continue
                    }
                    let prefix = segStr[segCursor..<swiftRange.lowerBound]
                    newText.append(contentsOf: prefix)
                    newCharCount += prefix.count

                    let original = String(segStr[swiftRange])
                    let replaced = regex.replacementString(
                        for: match,
                        in: segStr,
                        offset: 0,
                        template: rule.target
                    )
                    let start = newCharCount
                    newText.append(replaced)
                    newCharCount += replaced.count
                    let range = start..<newCharCount

                    if replaced != original {
                        allHits.append(ReplacementHit(original: original, target: replaced, charRange: range, ruleID: rule.id))
                        didModify = true
                    }
                    if start < newCharCount {
                        newLocked.append(range)
                    }
                    segCursor = swiftRange.upperBound
                }
                if segCursor < segStr.endIndex {
                    let tail = segStr[segCursor..<segStr.endIndex]
                    newText.append(contentsOf: tail)
                    newCharCount += tail.count
                }
            }

            if didModify {
                currentText = newText
                lockedRanges = mergeRanges(newLocked)
            }
        }

        return ReplacementResult(text: currentText, hits: allHits, lockedCharRanges: lockedRanges)
    }

    private static func mergeRanges(_ ranges: [Range<Int>]) -> [Range<Int>] {
        let nonEmpty = ranges.filter { !$0.isEmpty }.sorted { $0.lowerBound < $1.lowerBound }
        guard var current = nonEmpty.first else { return [] }
        var merged: [Range<Int>] = []
        for next in nonEmpty.dropFirst() {
            if next.lowerBound <= current.upperBound {
                current = current.lowerBound..<max(current.upperBound, next.upperBound)
            } else {
                merged.append(current)
                current = next
            }
        }
        merged.append(current)
        return merged
    }

    private static func isASCIIWordScalar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (v >= 65 && v <= 90) || (v >= 97 && v <= 122) || (v >= 48 && v <= 57) || v == 95 || v == 45
    }
}
