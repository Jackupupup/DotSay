import Foundation

public enum DictionaryHitKind: String, Equatable, Sendable {
    case replacement
    case phonetic

    public var displayName: String {
        switch self {
        case .replacement: return "替换"
        case .phonetic: return "同音"
        }
    }
}

public struct DictionaryHit: Equatable, Sendable {
    public let kind: DictionaryHitKind
    public let original: String
    public let replacement: String
    public let score: Double?
    public let entryID: UUID?
    public let matchedViaAlias: Bool

    public init(
        kind: DictionaryHitKind,
        original: String,
        replacement: String,
        score: Double? = nil,
        entryID: UUID? = nil,
        matchedViaAlias: Bool = false
    ) {
        self.kind = kind
        self.original = original
        self.replacement = replacement
        self.score = score
        self.entryID = entryID
        self.matchedViaAlias = matchedViaAlias
    }
}

public struct DictionaryProcessResult: Equatable, Sendable {
    public let text: String
    public let hits: [DictionaryHit]

    public init(text: String, hits: [DictionaryHit]) {
        self.text = text
        self.hits = hits
    }
}

public struct DictionaryCandidateHint: Equatable, Sendable {
    public let entryID: UUID
    public let word: String
    public let matchedAliases: [String]

    public init(entryID: UUID, word: String, matchedAliases: [String] = []) {
        self.entryID = entryID
        self.word = word
        self.matchedAliases = matchedAliases
    }
}

public enum DictionaryPostProcessor {
    /// Returns false for single legitimate common-word aliases (e.g. `spoken` -> `spokenly`,
    /// `cloud` -> `Claude`) so blind local replacement never corrupts everyday usage.
    /// Pure casing fixes (e.g. `api` -> `API`), multi-word phrases, mixed CJK+ASCII, and non-lexicon
    /// typos remain safe for deterministic local replacement.
    public static func isSafeForBlindLocalAlias(_ alias: String, target: String) -> Bool {
        let trimmedAlias = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTarget = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAlias.isEmpty else { return false }
        if trimmedAlias.lowercased() == trimmedTarget.lowercased() {
            return true
        }
        if LocalLexicon.isKnownCommonWord(trimmedAlias) {
            return false
        }
        if LocalLexicon.isUnsafeForBlindChineseReplace(trimmedAlias)
            && LocalLexicon.isPureHan(trimmedTarget) {
            return false
        }
        return true
    }

    /// Unified deterministic local dictionary pipeline:
    /// 1a) Explicit exact, multi-alias & regex word replacements (producing locked spans)
    /// 1b) Deterministic exact replacement for local-safe VocabularyEntry.aliases (respecting excludeContexts,
    ///     skipping context-only aliases and single common-word / unsafe 2-char Chinese aliases so they are
    ///     disambiguated contextually by the LLM)
    /// 2)  Pure-Swift Pinyin/phoneme & ASCII fuzzy vocabulary matching (on unlocked spans only, skipping
    ///     entries already reviewed by the LLM in this turn)
    public static func apply(
        to text: String,
        config: DictionaryConfig,
        activeAppBundleID: String? = nil,
        llmEvaluatedHintIDs: Set<UUID> = []
    ) -> DictionaryProcessResult {
        guard !text.isEmpty else {
            return DictionaryProcessResult(text: text, hits: [])
        }

        var hits: [DictionaryHit] = []

        // Stage 1a: Explicit word replacements & regex rules (per-app scoped when rule.appBundleIDs is non-empty)
        let step1 = WordReplacementEngine.applyDetailed(
            to: text,
            rules: config.rules,
            activeAppBundleID: activeAppBundleID
        )
        for h in step1.hits {
            hits.append(DictionaryHit(kind: .replacement, original: h.original, replacement: h.target, entryID: h.ruleID))
        }

        var currentText = step1.text
        var lockedRanges = step1.lockedCharRanges

        // Filter out context-only aliases and unsafe/common-word aliases for BOTH Stage 1b and Stage 2 so
        // PhoneticHotwordEngine.buildPatternSequences never emits an exact 1.0 pattern for e.g. "spoken" or "就错".
        let localSafeVocabulary: [VocabularyEntry] = config.vocabulary.map { entry in
            var copy = entry
            let contextOnlyLower = Set(
                entry.contextOnlyAliases.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            )
            copy.aliases = entry.aliases.filter { alias in
                let lower = alias.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !contextOnlyLower.contains(lower) else { return false }
                return isSafeForBlindLocalAlias(alias, target: entry.word)
            }
            return copy
        }

        // Stage 1b: Exact local-safe vocabulary aliases (always active on enabled entries, respects excludeContexts)
        let aliasResult = applyExactVocabularyAliases(
            to: currentText,
            entries: localSafeVocabulary,
            lockedRanges: lockedRanges
        )
        currentText = aliasResult.text
        lockedRanges = aliasResult.lockedRanges
        hits.append(contentsOf: aliasResult.hits)

        // Stage 2: Phonetic / fuzzy vocabulary matching on remaining unlocked spans
        if config.phoneticMatchingEnabled && !localSafeVocabulary.isEmpty {
            let stage2Entries = localSafeVocabulary.filter { !llmEvaluatedHintIDs.contains($0.id) }
            if !stage2Entries.isEmpty {
                let step2 = PhoneticHotwordEngine.apply(
                    to: currentText,
                    entries: stage2Entries,
                    threshold: config.phoneticSensitivity.threshold,
                    lockedRanges: lockedRanges
                )
                currentText = step2.text
                for m in step2.matches {
                    hits.append(DictionaryHit(
                        kind: .phonetic,
                        original: m.original,
                        replacement: m.target,
                        score: m.score,
                        entryID: m.entryID
                    ))
                }
            }
        }

        return DictionaryProcessResult(text: currentText, hits: hits)
    }

    /// Locally screens enabled vocabulary entries against `text` so only the few relevant
    /// candidates (typically 0–2) are attached to the active LLM proofreading request.
    public static func retrieveLLMCandidateHints(
        for text: String,
        config: DictionaryConfig,
        maxHints: Int = 5
    ) -> [DictionaryCandidateHint] {
        guard maxHints > 0, !text.isEmpty, !config.vocabulary.isEmpty else {
            return []
        }

        struct ScoredHint {
            let hint: DictionaryCandidateHint
            let score: Double
        }

        var scored: [ScoredHint] = []
        let activeEntries = config.vocabulary.filter {
            $0.enabled && !$0.word.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        for entry in activeEntries {
            let word = entry.word.trimmingCharacters(in: .whitespacesAndNewlines)
            var matchedAliases: [String] = []
            var seenAliases = Set<String>()

            for rawAlias in entry.aliases {
                let alias = rawAlias.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !alias.isEmpty, alias != word else { continue }
                if countBoundaryMatches(in: text, term: alias, caseSensitive: false) > 0,
                   seenAliases.insert(alias.lowercased()).inserted {
                    matchedAliases.append(alias)
                }
            }

            if !matchedAliases.isEmpty {
                scored.append(ScoredHint(
                    hint: DictionaryCandidateHint(entryID: entry.id, word: word, matchedAliases: matchedAliases),
                    score: 1.0
                ))
                continue
            }

            // Skip redundant fuzzy hint when the exact target word is already present.
            if countBoundaryMatches(in: text, term: word, caseSensitive: true) > 0 {
                continue
            }

            if entry.phoneticEnabled {
                let matches = PhoneticHotwordEngine.candidateTerms(
                    in: text,
                    entries: [entry],
                    looseThreshold: 0.65
                )
                if !matches.isEmpty {
                    scored.append(ScoredHint(
                        hint: DictionaryCandidateHint(entryID: entry.id, word: word, matchedAliases: []),
                        score: 0.65
                    ))
                }
            }
        }

        scored.sort {
            if abs($0.score - $1.score) > 1e-6 { return $0.score > $1.score }
            return $0.hint.word.count > $1.hint.word.count
        }

        var seenIDs = Set<UUID>()
        var result: [DictionaryCandidateHint] = []
        for item in scored {
            if seenIDs.insert(item.hint.entryID).inserted {
                result.append(item.hint)
                if result.count >= maxHints {
                    break
                }
            }
        }
        return result
    }

    /// Detects which retrieved candidate hints were actually adopted by the LLM so hit counts
    /// and negative-feedback revert tracking remain accurate for contextual disambiguation.
    public static func detectSemanticHits(
        rawText: String,
        correctedText: String,
        hints: [DictionaryCandidateHint]
    ) -> [DictionaryHit] {
        guard !rawText.isEmpty, !correctedText.isEmpty, rawText != correctedText, !hints.isEmpty else {
            return []
        }

        var hits: [DictionaryHit] = []
        for hint in hints {
            let rawWordCount = countBoundaryMatches(in: rawText, term: hint.word, caseSensitive: false)
            let corrWordCount = countBoundaryMatches(in: correctedText, term: hint.word, caseSensitive: false)
            guard corrWordCount > rawWordCount else { continue }

            let adoptedAlias = hint.matchedAliases.first { alias in
                countBoundaryMatches(in: rawText, term: alias, caseSensitive: false)
                    > countBoundaryMatches(in: correctedText, term: alias, caseSensitive: false)
            }
            hits.append(DictionaryHit(
                kind: .phonetic,
                original: adoptedAlias ?? hint.word,
                replacement: hint.word,
                score: 1.0,
                entryID: hint.entryID,
                matchedViaAlias: adoptedAlias != nil
            ))
        }
        return hits
    }

    private static func countBoundaryMatches(in text: String, term: String, caseSensitive: Bool) -> Int {
        guard !text.isEmpty, !term.isEmpty else { return 0 }
        let escaped = NSRegularExpression.escapedPattern(for: term)
        let pattern = WordReplacementEngine.asciiBoundaryPattern(for: term, scopedPattern: escaped)
        let opts: NSRegularExpression.Options = caseSensitive ? [] : [.caseInsensitive]
        guard let regex = try? NSRegularExpression(pattern: pattern, options: opts) else {
            return 0
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.numberOfMatches(in: text, options: [], range: range)
    }

    private struct AliasVariant {
        let alias: String
        let target: String
        let excludeContexts: [String]
        let entryID: UUID
    }

    private static func applyExactVocabularyAliases(
        to text: String,
        entries: [VocabularyEntry],
        lockedRanges: [Range<Int>]
    ) -> (text: String, lockedRanges: [Range<Int>], hits: [DictionaryHit]) {
        guard !text.isEmpty, !entries.isEmpty else {
            return (text, lockedRanges, [])
        }

        var variants: [AliasVariant] = []
        for entry in entries where entry.enabled {
            let target = entry.word.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !target.isEmpty else { continue }
            for rawAlias in entry.aliases {
                let alias = rawAlias.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !alias.isEmpty, alias != target else { continue }
                variants.append(AliasVariant(
                    alias: alias,
                    target: target,
                    excludeContexts: entry.excludeContexts,
                    entryID: entry.id
                ))
            }
        }
        guard !variants.isEmpty else {
            return (text, lockedRanges, [])
        }

        variants.sort { $0.alias.count > $1.alias.count }
        var seenLower = Set<String>()
        var lookup: [String: AliasVariant] = [:]
        var subPatterns: [String] = []

        for v in variants {
            let lower = v.alias.lowercased()
            guard seenLower.insert(lower).inserted else { continue }
            lookup[lower] = v
            let escaped = NSRegularExpression.escapedPattern(for: v.alias)
            subPatterns.append(WordReplacementEngine.asciiBoundaryPattern(for: v.alias, scopedPattern: escaped))
        }

        guard let regex = try? NSRegularExpression(pattern: subPatterns.joined(separator: "|"), options: [.caseInsensitive]) else {
            return (text, lockedRanges, [])
        }

        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = regex.matches(in: text, options: [], range: fullRange)
        guard !matches.isEmpty else {
            return (text, lockedRanges, [])
        }

        var output = ""
        output.reserveCapacity(text.count)
        var outCharCount = 0
        var cursor = text.startIndex
        var newLocked: [Range<Int>] = []
        var hits: [DictionaryHit] = []

        var origCharCursor = 0
        var lastIdx = text.startIndex

        for match in matches {
            guard let swiftRange = Range(match.range, in: text), swiftRange.lowerBound >= cursor else {
                continue
            }
            let prefixStartOrig = origCharCursor
            let matchOrigStart = origCharCursor + text.distance(from: lastIdx, to: swiftRange.lowerBound)
            let matchOrigEnd = matchOrigStart + text.distance(from: swiftRange.lowerBound, to: swiftRange.upperBound)
            let matchOrigRange = matchOrigStart..<matchOrigEnd

            let overlapsLocked = lockedRanges.contains { $0.overlaps(matchOrigRange) }
            let matched = String(text[swiftRange])
            let variant = lookup[matched.lowercased()]

            let blacklisted: Bool
            if let v = variant, !v.excludeContexts.isEmpty {
                blacklisted = PhoneticHotwordEngine.isBlacklistedContext(
                    in: text,
                    charRange: matchOrigRange,
                    blacklist: v.excludeContexts,
                    window: 5
                )
            } else {
                blacklisted = false
            }

            let prefix = text[cursor..<swiftRange.lowerBound]
            let prefixStartOut = outCharCount
            output.append(contentsOf: prefix)
            outCharCount += prefix.count

            // Carry forward locked sub-ranges intersecting prefix
            let prefixShift = prefixStartOut - prefixStartOrig
            for lr in lockedRanges {
                let low = max(lr.lowerBound, prefixStartOrig)
                let high = min(lr.upperBound, matchOrigStart)
                if low < high {
                    newLocked.append((low + prefixShift)..<(high + prefixShift))
                }
            }

            if !overlapsLocked, !blacklisted, let v = variant, matched != v.target {
                let startOut = outCharCount
                output.append(v.target)
                outCharCount += v.target.count
                newLocked.append(startOut..<outCharCount)
                hits.append(DictionaryHit(
                    kind: .phonetic,
                    original: matched,
                    replacement: v.target,
                    score: 1.0,
                    entryID: v.entryID,
                    matchedViaAlias: true
                ))
            } else {
                let matchStartOut = outCharCount
                output.append(matched)
                outCharCount += matched.count
                let matchShift = matchStartOut - matchOrigStart
                for lr in lockedRanges {
                    let low = max(lr.lowerBound, matchOrigStart)
                    let high = min(lr.upperBound, matchOrigEnd)
                    if low < high {
                        newLocked.append((low + matchShift)..<(high + matchShift))
                    }
                }
            }

            origCharCursor = matchOrigEnd
            lastIdx = swiftRange.upperBound
            cursor = swiftRange.upperBound
        }

        if cursor < text.endIndex {
            let tailStartOrig = origCharCursor
            let tailStartOut = outCharCount
            let tail = text[cursor..<text.endIndex]
            output.append(contentsOf: tail)
            outCharCount += tail.count
            let tailShift = tailStartOut - tailStartOrig
            for lr in lockedRanges {
                let low = max(lr.lowerBound, tailStartOrig)
                if low < lr.upperBound {
                    newLocked.append((low + tailShift)..<(lr.upperBound + tailShift))
                }
            }
        }

        return (output, newLocked, hits)
    }
}
