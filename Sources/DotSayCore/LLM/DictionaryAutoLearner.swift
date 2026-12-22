import Foundation

public struct LearnedCorrectionItem: Equatable, Sendable {
    public let source: String
    public let target: String
    public let promotedToVocabulary: Bool

    public init(source: String, target: String, promotedToVocabulary: Bool) {
        self.source = source
        self.target = target
        self.promotedToVocabulary = promotedToVocabulary
    }
}

public struct DeferredCorrectionItem: Equatable, Sendable {
    public let source: String
    public let target: String
    public let count: Int
    public let required: Int

    public init(source: String, target: String, count: Int, required: Int) {
        self.source = source
        self.target = target
        self.count = count
        self.required = required
    }
}

public struct RevertedHitItem: Equatable, Sendable {
    public let original: String
    public let replacement: String

    public init(original: String, replacement: String) {
        self.original = original
        self.replacement = replacement
    }
}

public struct AutoLearnOutcome: Equatable, Sendable {
    public let learnedPairs: [LearnedCorrectionItem]
    public let deferredPairs: [DeferredCorrectionItem]
    public let revertedHits: [RevertedHitItem]
    public let undoSnapshot: DictionaryConfig

    public init(
        learnedPairs: [LearnedCorrectionItem],
        deferredPairs: [DeferredCorrectionItem],
        revertedHits: [RevertedHitItem] = [],
        undoSnapshot: DictionaryConfig
    ) {
        self.learnedPairs = learnedPairs
        self.deferredPairs = deferredPairs
        self.revertedHits = revertedHits
        self.undoSnapshot = undoSnapshot
    }
}

public enum QuickAddResult: Equatable, Sendable {
    case vocabulary([String])
    case replacement(source: String, target: String)
}

public enum DictionaryQuickAddParser {
    private static let replacementSeparators = [" → ", " -> ", "→", "->", " = "]

    public static func parse(_ raw: String) -> QuickAddResult? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        for sep in replacementSeparators {
            if let range = trimmed.range(of: sep) {
                let lhs = String(trimmed[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let rhs = String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !lhs.isEmpty && !rhs.isEmpty && lhs != rhs {
                    return .replacement(source: lhs, target: rhs)
                }
                return nil
            }
        }

        let words = DictionaryTextHelpers.splitList(trimmed)
        return words.isEmpty ? nil : .vocabulary(words)
    }
}

public enum DictionaryAutoLearner {
    public static let pendingMaxAgeSeconds: TimeInterval = 30 * 24 * 60 * 60
    public static let maxPendingCount = 100
    public static let maxSuppressedCount = 200
    public static let revertSelfHealThreshold = 2

    public static func pairKey(source: String, target: String) -> String {
        "\(source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())\u{1F}\(target.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
    }

    public static func isSuppressed(source: String, target: String, in config: DictionaryConfig) -> Bool {
        let sLower = source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let tLower = target.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return config.suppressedAutoLearn.contains {
            $0.source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == sLower
                && $0.target.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == tLower
        }
    }

    public static func suppressAutoLearn(
        source: String,
        target: String,
        in config: inout DictionaryConfig,
        now: Date = Date()
    ) {
        let cleanSource = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTarget = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanSource.isEmpty, !cleanTarget.isEmpty else { return }

        let sLower = cleanSource.lowercased()
        let tLower = cleanTarget.lowercased()

        config.pendingAutoLearn.removeAll {
            $0.source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == sLower
                && $0.target.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == tLower
        }
        config.suppressedAutoLearn.removeAll {
            $0.source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == sLower
                && $0.target.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == tLower
        }
        config.suppressedAutoLearn.insert(
            SuppressedAutoLearnEntry(source: cleanSource, target: cleanTarget, createdAt: now),
            at: 0
        )
        if config.suppressedAutoLearn.count > maxSuppressedCount {
            config.suppressedAutoLearn = Array(config.suppressedAutoLearn.prefix(maxSuppressedCount))
        }
    }

    public static func unsuppress(
        source: String? = nil,
        target: String,
        in config: inout DictionaryConfig
    ) {
        let tLower = target.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let sLower = source?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        config.suppressedAutoLearn.removeAll { entry in
            let matchesTarget = entry.target.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == tLower
            if let sLower = sLower {
                return matchesTarget && entry.source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == sLower
            }
            return matchesTarget
        }
    }

    public static func clearSuppressedAutoLearn(in config: inout DictionaryConfig) {
        config.suppressedAutoLearn.removeAll()
    }

    public static func deleteVocabularyEntry(
        id: UUID,
        in config: inout DictionaryConfig,
        now: Date = Date()
    ) {
        guard let idx = config.vocabulary.firstIndex(where: { $0.id == id }) else { return }
        let removed = config.vocabulary.remove(at: idx)
        if removed.autoLearned {
            if removed.aliases.isEmpty {
                suppressAutoLearn(source: removed.word, target: removed.word, in: &config, now: now)
            } else {
                for alias in removed.aliases {
                    suppressAutoLearn(source: alias, target: removed.word, in: &config, now: now)
                }
            }
        }
    }

    public static func deleteRule(
        id: UUID,
        in config: inout DictionaryConfig,
        now: Date = Date()
    ) {
        guard let idx = config.rules.firstIndex(where: { $0.id == id }) else { return }
        let removed = config.rules.remove(at: idx)
        if removed.autoLearned {
            for variant in removed.sourceVariants {
                suppressAutoLearn(source: variant, target: removed.target, in: &config, now: now)
            }
        }
    }

    public static func matchingRevertHit(
        source: String,
        target: String,
        appliedHits: [DictionaryHit],
        config: DictionaryConfig
    ) -> DictionaryHit? {
        let lowerSource = source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowerTarget = target.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return appliedHits.first(where: { hit in
            let hitRepLower = hit.replacement.lowercased()
            let matchesRep = (hitRepLower == lowerSource)
                || lowerSource.split(whereSeparator: { $0.isWhitespace || $0 == "-" || $0 == "_" })
                    .contains { String($0) == hitRepLower }
            guard matchesRep else { return false }
            if hit.original.lowercased() == lowerTarget { return true }
            guard let id = hit.entryID else { return false }
            switch hit.kind {
            case .phonetic:
                return config.vocabulary.first(where: { $0.id == id })?.aliases.contains {
                    $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == lowerTarget
                } ?? false
            case .replacement:
                return config.rules.first(where: { $0.id == id })?.sourceVariants.contains {
                    $0.lowercased() == lowerTarget
                } ?? false
            }
        })
    }

    public static func hasRevertHit(
        pairs: [(source: String, target: String)],
        appliedHits: [DictionaryHit],
        config: DictionaryConfig
    ) -> Bool {
        guard !appliedHits.isEmpty else { return false }
        return pairs.contains {
            matchingRevertHit(source: $0.source, target: $0.target, appliedHits: appliedHits, config: config) != nil
        }
    }

    public struct SessionPairPartition {
        public let revertPairs: [(source: String, target: String)]
        public let candidatePairs: [(source: String, target: String)]

        public init(
            revertPairs: [(source: String, target: String)],
            candidatePairs: [(source: String, target: String)]
        ) {
            self.revertPairs = revertPairs
            self.candidatePairs = candidatePairs
        }
    }

    /// Splits an observation's pairs into negative-feedback reverts and learning candidates while
    /// skipping pairs already processed in an earlier commit of the same edit session.
    public static func partitionSessionPairs(
        _ pairs: [(source: String, target: String)],
        appliedHits: [DictionaryHit],
        config: DictionaryConfig,
        alreadyAppliedRevertKeys: Set<String> = [],
        alreadyAppliedCandidateKeys: Set<String> = []
    ) -> SessionPairPartition {
        var revertPairs: [(source: String, target: String)] = []
        var candidatePairs: [(source: String, target: String)] = []

        for pair in pairs {
            let key = pairKey(source: pair.source, target: pair.target)
            if matchingRevertHit(
                source: pair.source,
                target: pair.target,
                appliedHits: appliedHits,
                config: config
            ) != nil {
                if !alreadyAppliedRevertKeys.contains(key) {
                    revertPairs.append(pair)
                }
            } else if !alreadyAppliedCandidateKeys.contains(key)
                && !isSuppressed(source: pair.source, target: pair.target, in: config) {
                candidatePairs.append(pair)
            }
        }

        return SessionPairPartition(revertPairs: revertPairs, candidatePairs: candidatePairs)
    }

    /// Records observed user corrections into `config` with persistent candidate counting.
    /// Phonetic / brand / spelling fixes (and AI-approved personal terms) promote directly into `vocabulary`
    /// (with the wrong form as alias), compounding across exact alias matching, local Pinyin fuzzy matching,
    /// and LLM prompts. Ambiguous/common-word aliases are also stored in `contextOnlyAliases` so blind local
    /// replacement never corrupts everyday sentences. Non-phonetic wording swaps are deferred in
    /// `pendingAutoLearn` until repeated `autoLearnRepeatThreshold` times.
    @discardableResult
    public static func recordObservedCorrections(
        _ pairs: [(source: String, target: String)],
        rawASRAliases: [String: [String]] = [:],
        appliedHits: [DictionaryHit] = [],
        sourceBundleID: String? = nil,
        sourceAppName: String? = nil,
        aiApprovedImmediateKeys: Set<String> = [],
        contextOnlyAliasKeys: Set<String> = [],
        into config: inout DictionaryConfig,
        now: Date = Date(),
        forceImmediate: Bool = false
    ) -> AutoLearnOutcome {
        let undoSnapshot = config
        prunePending(in: &config, now: now)

        guard !pairs.isEmpty else {
            return AutoLearnOutcome(learnedPairs: [], deferredPairs: [], revertedHits: [], undoSnapshot: undoSnapshot)
        }

        var learned: [LearnedCorrectionItem] = []
        var deferred: [DeferredCorrectionItem] = []
        var reverted: [RevertedHitItem] = []
        let required = max(1, min(5, config.autoLearnRepeatThreshold))

        for raw in pairs {
            let source = raw.source.trimmingCharacters(in: .whitespacesAndNewlines)
            let target = raw.target.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !source.isEmpty, !target.isEmpty, source != target else { continue }

            let lowerSource = source.lowercased()
            let lowerTarget = target.lowercased()
            let isAIApproved = aiApprovedImmediateKeys.contains(pairKey(source: source, target: target))

            // Negative feedback / false-positive self-healing:
            // If the user manually reverted a dictionary rewrite (A -> B back to A, including via an alias
            // of the matched vocabulary entry), NEVER learn the inverse rule B -> A or enqueue it in pending.
            // 1st revert immediately shifts the alias to context-only (stops blind replace); 2nd revert disables it.
            if let badHit = matchingRevertHit(
                source: source,
                target: target,
                appliedHits: appliedHits,
                config: config
            ) {
                if let healed = registerRevertOrSelfHeal(badHit, revertedTarget: target, in: &config) {
                    reverted.append(healed)
                }
                continue
            }

            // Respect user's explicit suppression memory (Undo / Dismiss / Delete auto-learned entry).
            if !forceImmediate && isSuppressed(source: source, target: target, in: config) {
                continue
            }

            // Global inverse-conflict guard: never learn B -> A when A -> B is already enabled in the dictionary.
            if hasInverseConflict(sourceLower: lowerSource, targetLower: lowerTarget, in: config) {
                continue
            }

            // Skip if already covered by an enabled vocabulary entry or replacement rule
            if isAlreadyCovered(sourceLower: lowerSource, target: target, targetLower: lowerTarget, in: config) {
                continue
            }

            // In offline mode (not AI-approved), drop common 2-char Chinese homophone pairs completely
            // so everyday typos like 老是->老师, 就错->纠错, 食品->视频 never even pollute pendingAutoLearn.
            if !forceImmediate
                && !isAIApproved
                && LocalLexicon.isCommonChineseWordPair(source: source, target: target)
                && PostPasteEditDiff.arePhoneticallyCloseChinese(source, target) {
                continue
            }

            let isPhoneticOrBrand = PostPasteEditDiff.shouldLearnImmediately(source: source, target: target)
            let immediate = forceImmediate || required <= 1 || isPhoneticOrBrand || isAIApproved

            if !immediate {
                if let idx = config.pendingAutoLearn.firstIndex(where: {
                    $0.source.lowercased() == lowerSource && $0.target == target
                }) {
                    let nextCount = config.pendingAutoLearn[idx].count + 1
                    config.pendingAutoLearn[idx].lastSeenAt = now
                    if nextCount >= required {
                        config.pendingAutoLearn.remove(at: idx)
                    } else {
                        config.pendingAutoLearn[idx].count = nextCount
                        deferred.append(DeferredCorrectionItem(
                            source: source,
                            target: target,
                            count: nextCount,
                            required: required
                        ))
                        continue
                    }
                } else {
                    config.pendingAutoLearn.insert(
                        PendingAutoLearnCandidate(source: source, target: target, count: 1, lastSeenAt: now),
                        at: 0
                    )
                    if config.pendingAutoLearn.count > maxPendingCount {
                        config.pendingAutoLearn.sort { $0.lastSeenAt > $1.lastSeenAt }
                        config.pendingAutoLearn = Array(config.pendingAutoLearn.prefix(maxPendingCount))
                    }
                    deferred.append(DeferredCorrectionItem(
                        source: source,
                        target: target,
                        count: 1,
                        required: required
                    ))
                    continue
                }
            } else {
                // Remove any matching pending candidate since we are promoting it now
                config.pendingAutoLearn.removeAll {
                    $0.source.lowercased() == lowerSource && $0.target == target
                }
            }

            let extraAliases = (rawASRAliases[lowerTarget] ?? [])
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && $0.count <= 24 && $0 != target }

            func shouldMarkContextOnly(_ alias: String, target: String) -> Bool {
                let lower = alias.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return contextOnlyAliasKeys.contains(lower)
                    || !DictionaryPostProcessor.isSafeForBlindLocalAlias(alias, target: target)
            }

            func appendContextOnly(_ alias: String, into list: inout [String]) {
                let clean = alias.trimmingCharacters(in: .whitespacesAndNewlines)
                let lower = clean.lowercased()
                guard !clean.isEmpty,
                      !list.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == lower }) else {
                    return
                }
                list.append(clean)
            }

            // In-place spelling-typo upgrade merge:
            // When fixing a previously learned word itself (e.g. cloude [← cloud] -> Claude),
            // upgrade that entry into Claude [← cloud, cloude] instead of leaving conflicting entries.
            if immediate && (isPhoneticOrBrand || isAIApproved),
               let oldIdx = config.vocabulary.firstIndex(where: {
                   $0.word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == lowerSource
               }) {
                let oldEntry = config.vocabulary.remove(at: oldIdx)
                var mergedAliases: [String] = []
                var mergedContextOnly = oldEntry.contextOnlyAliases
                var seenAliases: Set<String> = [lowerTarget]
                for candidate in oldEntry.aliases + [source] + extraAliases {
                    let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
                    let key = trimmed.lowercased()
                    guard !trimmed.isEmpty, seenAliases.insert(key).inserted else { continue }
                    mergedAliases.append(trimmed)
                    if shouldMarkContextOnly(trimmed, target: target) {
                        appendContextOnly(trimmed, into: &mergedContextOnly)
                    }
                }

                if let targetIdx = config.vocabulary.firstIndex(where: {
                    $0.word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == lowerTarget
                }) {
                    var existingKeys = Set(config.vocabulary[targetIdx].aliases.map {
                        $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    })
                    existingKeys.insert(config.vocabulary[targetIdx].word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
                    for alias in mergedAliases where existingKeys.insert(alias.lowercased()).inserted {
                        config.vocabulary[targetIdx].aliases.append(alias)
                    }
                    for ctxAlias in mergedContextOnly {
                        appendContextOnly(ctxAlias, into: &config.vocabulary[targetIdx].contextOnlyAliases)
                    }
                    var excludeKeys = Set(config.vocabulary[targetIdx].excludeContexts.map { $0.lowercased() })
                    for ctx in oldEntry.excludeContexts where excludeKeys.insert(ctx.lowercased()).inserted {
                        config.vocabulary[targetIdx].excludeContexts.append(ctx)
                    }
                    config.vocabulary[targetIdx].hitCount += oldEntry.hitCount
                    if let oldUsed = oldEntry.lastUsedAt {
                        if let curUsed = config.vocabulary[targetIdx].lastUsedAt {
                            config.vocabulary[targetIdx].lastUsedAt = max(curUsed, oldUsed)
                        } else {
                            config.vocabulary[targetIdx].lastUsedAt = oldUsed
                        }
                    }
                    config.vocabulary[targetIdx].enabled = true
                } else {
                    config.vocabulary.insert(
                        VocabularyEntry(
                            word: target,
                            aliases: mergedAliases,
                            contextOnlyAliases: mergedContextOnly,
                            excludeContexts: oldEntry.excludeContexts,
                            enabled: true,
                            phoneticEnabled: true,
                            autoLearned: true,
                            createdAt: now,
                            hitCount: oldEntry.hitCount,
                            lastUsedAt: oldEntry.lastUsedAt
                        ),
                        at: 0
                    )
                }
                learned.append(LearnedCorrectionItem(source: source, target: target, promotedToVocabulary: true))
                continue
            }

            // Promote to vocabulary when target already exists there, when it's a phonetic/brand/AI-approved correction,
            // or when the user explicitly confirmed a concise standalone term (e.g. from History quick-correct).
            if let vocabIdx = config.vocabulary.firstIndex(where: {
                $0.word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == lowerTarget
            }) {
                var existing = Set(config.vocabulary[vocabIdx].aliases.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
                existing.insert(config.vocabulary[vocabIdx].word.lowercased())
                if existing.insert(lowerSource).inserted {
                    config.vocabulary[vocabIdx].aliases.append(source)
                }
                if shouldMarkContextOnly(source, target: target) {
                    appendContextOnly(source, into: &config.vocabulary[vocabIdx].contextOnlyAliases)
                }
                for alias in extraAliases {
                    if existing.insert(alias.lowercased()).inserted {
                        config.vocabulary[vocabIdx].aliases.append(alias)
                    }
                    if shouldMarkContextOnly(alias, target: target) {
                        appendContextOnly(alias, into: &config.vocabulary[vocabIdx].contextOnlyAliases)
                    }
                }
                config.vocabulary[vocabIdx].enabled = true
                learned.append(LearnedCorrectionItem(source: source, target: target, promotedToVocabulary: true))
            } else if isPhoneticOrBrand || isAIApproved || (forceImmediate && target.count <= 20 && !target.contains(where: { $0.isNewline })) {
                var aliases: [String] = [source]
                var contextOnly: [String] = []
                if shouldMarkContextOnly(source, target: target) {
                    appendContextOnly(source, into: &contextOnly)
                }
                var seenAliases: Set<String> = [lowerTarget, lowerSource]
                for alias in extraAliases where seenAliases.insert(alias.lowercased()).inserted {
                    aliases.append(alias)
                    if shouldMarkContextOnly(alias, target: target) {
                        appendContextOnly(alias, into: &contextOnly)
                    }
                }
                let newEntry = VocabularyEntry(
                    word: target,
                    aliases: aliases,
                    contextOnlyAliases: contextOnly,
                    excludeContexts: [],
                    enabled: true,
                    phoneticEnabled: true,
                    autoLearned: true,
                    createdAt: now
                )
                config.vocabulary.insert(newEntry, at: 0)
                learned.append(LearnedCorrectionItem(source: source, target: target, promotedToVocabulary: true))
            } else {
                // Scope common-word non-phonetic rules (e.g. 分支 -> main) to the originating app
                let cleanBundle = sourceBundleID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let shouldScopeToApp = !cleanBundle.isEmpty && LocalLexicon.isKnownCommonWord(source)
                let scopedBundles = shouldScopeToApp ? [cleanBundle] : []
                let scopedNames = shouldScopeToApp ? [sourceAppName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? sourceAppName! : cleanBundle] : []

                if let ruleIdx = config.rules.firstIndex(where: { rule in
                    !rule.isRegex && rule.sourceVariants.contains { $0.lowercased() == lowerSource }
                }) {
                    config.rules[ruleIdx].target = target
                    config.rules[ruleIdx].enabled = true
                    config.rules[ruleIdx].autoLearned = true
                    if shouldScopeToApp && !config.rules[ruleIdx].appBundleIDs.isEmpty {
                        if !config.rules[ruleIdx].appBundleIDs.contains(where: { $0.lowercased() == cleanBundle.lowercased() }) {
                            config.rules[ruleIdx].appBundleIDs.append(cleanBundle)
                            config.rules[ruleIdx].appDisplayNames.append(scopedNames[0])
                        }
                    }
                } else {
                    let rule = WordReplacementRule(
                        source: source,
                        target: target,
                        enabled: true,
                        autoLearned: true,
                        appBundleIDs: scopedBundles,
                        appDisplayNames: scopedNames
                    )
                    config.rules.insert(rule, at: 0)
                }
                learned.append(LearnedCorrectionItem(source: source, target: target, promotedToVocabulary: false))
            }
        }

        return AutoLearnOutcome(
            learnedPairs: learned,
            deferredPairs: deferred,
            revertedHits: reverted,
            undoSnapshot: undoSnapshot
        )
    }

    private static func registerRevertOrSelfHeal(
        _ hit: DictionaryHit,
        revertedTarget: String,
        in config: inout DictionaryConfig
    ) -> RevertedHitItem? {
        guard let id = hit.entryID else { return nil }
        switch hit.kind {
        case .phonetic:
            guard let idx = config.vocabulary.firstIndex(where: { $0.id == id }) else { return nil }
            config.vocabulary[idx].revertCount += 1
            if config.vocabulary[idx].revertCount >= revertSelfHealThreshold {
                config.vocabulary[idx].revertCount = 0
                selfHealRevertedHit(hit, revertedTarget: revertedTarget, in: &config)
                return RevertedHitItem(original: hit.original, replacement: hit.replacement)
            }
            // Staged 1st-strike self-healing: immediately demote reverted alias to context-only
            // so blind local replacement stops right away while preserving the entry for 2nd-strike disable.
            let revertedTrimmed = revertedTarget.trimmingCharacters(in: .whitespacesAndNewlines)
            let revertedLower = revertedTrimmed.lowercased()
            let matchingAlias = config.vocabulary[idx].aliases.first {
                $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == revertedLower
            }
            if let aliasToDemote = matchingAlias ?? (hit.matchedViaAlias ? hit.original.trimmingCharacters(in: .whitespacesAndNewlines) : nil),
               !aliasToDemote.isEmpty {
                let demoteLower = aliasToDemote.lowercased()
                if !config.vocabulary[idx].contextOnlyAliases.contains(where: {
                    $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == demoteLower
                }) {
                    config.vocabulary[idx].contextOnlyAliases.append(aliasToDemote)
                }
            }
            return nil
        case .replacement:
            guard let idx = config.rules.firstIndex(where: { $0.id == id }) else { return nil }
            config.rules[idx].revertCount += 1
            if config.rules[idx].revertCount >= revertSelfHealThreshold {
                config.rules[idx].revertCount = 0
                selfHealRevertedHit(hit, revertedTarget: revertedTarget, in: &config)
                return RevertedHitItem(original: hit.original, replacement: hit.replacement)
            }
            return nil
        }
    }

    private static func selfHealRevertedHit(
        _ hit: DictionaryHit,
        revertedTarget: String,
        in config: inout DictionaryConfig
    ) {
        guard let id = hit.entryID else { return }
        switch hit.kind {
        case .phonetic:
            guard let idx = config.vocabulary.firstIndex(where: { $0.id == id }) else { return }
            let revertedLower = revertedTarget.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let hasMatchingAlias = config.vocabulary[idx].aliases.contains {
                $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == revertedLower
            }
            if hit.matchedViaAlias || hasMatchingAlias {
                let badLower = hasMatchingAlias
                    ? revertedLower
                    : hit.original.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                config.vocabulary[idx].aliases.removeAll {
                    $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == badLower
                }
                if config.vocabulary[idx].autoLearned && config.vocabulary[idx].aliases.isEmpty {
                    config.vocabulary[idx].enabled = false
                }
            } else {
                if config.vocabulary[idx].autoLearned {
                    config.vocabulary[idx].enabled = false
                } else {
                    let badWord = hit.original.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !badWord.isEmpty && !config.vocabulary[idx].excludeContexts.contains(where: {
                        $0.lowercased() == badWord.lowercased()
                    }) {
                        config.vocabulary[idx].excludeContexts.append(badWord)
                    }
                }
            }
        case .replacement:
            if let idx = config.rules.firstIndex(where: { $0.id == id }) {
                config.rules[idx].enabled = false
            }
        }
    }

    private static func hasInverseConflict(
        sourceLower: String,
        targetLower: String,
        in config: DictionaryConfig
    ) -> Bool {
        if config.vocabulary.contains(where: { entry in
            entry.enabled
                && entry.word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == sourceLower
                && entry.aliases.contains {
                    $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == targetLower
                }
        }) {
            return true
        }
        if config.rules.contains(where: { rule in
            rule.enabled
                && !rule.isRegex
                && rule.target.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == sourceLower
                && rule.sourceVariants.contains { $0.lowercased() == targetLower }
        }) {
            return true
        }
        return false
    }

    @discardableResult
    public static func promotePending(
        id: UUID,
        in config: inout DictionaryConfig,
        now: Date = Date()
    ) -> AutoLearnOutcome? {
        guard let idx = config.pendingAutoLearn.firstIndex(where: { $0.id == id }) else {
            return nil
        }
        let candidate = config.pendingAutoLearn.remove(at: idx)
        unsuppress(source: candidate.source, target: candidate.target, in: &config)
        return recordObservedCorrections(
            [(candidate.source, candidate.target)],
            into: &config,
            now: now,
            forceImmediate: true
        )
    }

    public static func dismissPending(id: UUID, in config: inout DictionaryConfig, now: Date = Date()) {
        guard let idx = config.pendingAutoLearn.firstIndex(where: { $0.id == id }) else {
            return
        }
        let candidate = config.pendingAutoLearn.remove(at: idx)
        suppressAutoLearn(source: candidate.source, target: candidate.target, in: &config, now: now)
    }

    @discardableResult
    public static func addManualInput(
        _ raw: String,
        into config: inout DictionaryConfig,
        now: Date = Date()
    ) -> Int {
        guard let parsed = DictionaryQuickAddParser.parse(raw) else { return 0 }
        switch parsed {
        case .vocabulary(let words):
            var added = 0
            var existing = Set(config.vocabulary.map { $0.word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
            for word in words {
                let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                unsuppress(target: trimmed, in: &config)
                if existing.insert(trimmed.lowercased()).inserted {
                    config.vocabulary.insert(
                        VocabularyEntry(word: trimmed, autoLearned: false, createdAt: now),
                        at: 0
                    )
                    added += 1
                }
            }
            return added

        case .replacement(let source, let target):
            let lowerSource = source.lowercased()
            let lowerTarget = target.lowercased()
            unsuppress(source: source, target: target, in: &config)
            config.pendingAutoLearn.removeAll {
                $0.source.lowercased() == lowerSource && $0.target == target
            }

            let isPhonetic = PostPasteEditDiff.shouldLearnImmediately(source: source, target: target)
            if let vocabIdx = config.vocabulary.firstIndex(where: {
                $0.word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == lowerTarget
            }) {
                let alreadyAlias = config.vocabulary[vocabIdx].word.lowercased() == lowerSource
                    || config.vocabulary[vocabIdx].aliases.contains {
                        $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == lowerSource
                    }
                if !alreadyAlias {
                    config.vocabulary[vocabIdx].aliases.append(source)
                }
                config.vocabulary[vocabIdx].enabled = true
                return 1
            } else if isPhonetic {
                let entry = VocabularyEntry(
                    word: target,
                    aliases: [source],
                    enabled: true,
                    phoneticEnabled: true,
                    autoLearned: false,
                    createdAt: now
                )
                config.vocabulary.insert(entry, at: 0)
                return 1
            } else {
                if let ruleIdx = config.rules.firstIndex(where: { rule in
                    !rule.isRegex && rule.source.lowercased() == lowerSource
                }) {
                    config.rules[ruleIdx].target = target
                    config.rules[ruleIdx].enabled = true
                    config.rules[ruleIdx].autoLearned = false
                } else {
                    config.rules.insert(
                        WordReplacementRule(source: source, target: target, enabled: true, autoLearned: false),
                        at: 0
                    )
                }
                return 1
            }
        }
    }

    public static func recordHits(_ hits: [DictionaryHit], into config: inout DictionaryConfig, now: Date = Date()) -> Bool {
        var didChange = false
        var vocabHitCounts: [UUID: Int] = [:]
        var ruleHitCounts: [UUID: Int] = [:]

        for hit in hits {
            guard let id = hit.entryID else { continue }
            switch hit.kind {
            case .phonetic:
                vocabHitCounts[id, default: 0] += 1
            case .replacement:
                ruleHitCounts[id, default: 0] += 1
            }
        }

        if !vocabHitCounts.isEmpty {
            for i in config.vocabulary.indices {
                let id = config.vocabulary[i].id
                if let count = vocabHitCounts[id] {
                    config.vocabulary[i].hitCount += count
                    config.vocabulary[i].lastUsedAt = now
                    didChange = true
                }
            }
        }

        if !ruleHitCounts.isEmpty {
            for i in config.rules.indices {
                let id = config.rules[i].id
                if let count = ruleHitCounts[id] {
                    config.rules[i].hitCount += count
                    config.rules[i].lastUsedAt = now
                    didChange = true
                }
            }
        }

        return didChange
    }

    private static func isAlreadyCovered(
        sourceLower: String,
        target: String,
        targetLower: String,
        in config: DictionaryConfig
    ) -> Bool {
        if let entry = config.vocabulary.first(where: {
            $0.enabled && $0.word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == targetLower
        }) {
            if entry.word.lowercased() == sourceLower
                || entry.aliases.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == sourceLower }) {
                return true
            }
        }
        if config.rules.contains(where: { rule in
            rule.enabled
                && !rule.isRegex
                && rule.target == target
                && rule.sourceVariants.contains(where: { $0.lowercased() == sourceLower })
        }) {
            return true
        }
        return false
    }

    private static func prunePending(in config: inout DictionaryConfig, now: Date) {
        let cutoff = now.addingTimeInterval(-pendingMaxAgeSeconds)
        config.pendingAutoLearn.removeAll { $0.lastSeenAt < cutoff }
        if config.pendingAutoLearn.count > maxPendingCount {
            config.pendingAutoLearn.sort { $0.lastSeenAt > $1.lastSeenAt }
            config.pendingAutoLearn = Array(config.pendingAutoLearn.prefix(maxPendingCount))
        }
    }
}
