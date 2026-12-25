import Foundation

public struct SpeculativePrePolishConfig: Equatable, Sendable {
    public var pauseDelayNs: UInt64
    public var releaseHeadStartMinStability: TimeInterval
    public var minContentLength: Int
    public var maxSpeculativeCalls: Int
    public var maxTextLength: Int

    public init(
        pauseDelayNs: UInt64 = 500_000_000,
        releaseHeadStartMinStability: TimeInterval = 0.20,
        minContentLength: Int = 2,
        maxSpeculativeCalls: Int = 4,
        maxTextLength: Int = 600
    ) {
        self.pauseDelayNs = pauseDelayNs
        self.releaseHeadStartMinStability = releaseHeadStartMinStability
        self.minContentLength = minContentLength
        self.maxSpeculativeCalls = maxSpeculativeCalls
        self.maxTextLength = maxTextLength
    }
}

public enum SpeculativeHitKind: String, Equatable, Sendable {
    case cached
    case inFlight
}

public struct SpeculativeResolveResult: Equatable, Sendable {
    public let correction: LLMCorrectionResult
    public let hitKind: SpeculativeHitKind

    public init(correction: LLMCorrectionResult, hitKind: SpeculativeHitKind) {
        self.correction = correction
        self.hitKind = hitKind
    }
}

public enum SpeculativeTextReconciler {
    private static let neutralPunctuationScalars: Set<UnicodeScalar> = [
        "，", "。", "、", "；", "：", ",", ";", ":"
    ]
    private static let strongTerminalPunctuation: Set<Character> = [
        "?", "？", "!", "！"
    ]
    private static let commaChars: Set<Character> = [
        "，", ",", "、"
    ]
    private static let periodChars: Set<Character> = [
        "。", "."
    ]
    private static let sentenceEndingChars: Set<Character> = [
        "。", ".", "？", "?", "！", "!"
    ]
    private static let replaceableTerminalChars: Set<Character> = [
        "。", ".", "，", ",", "、", "?", "？", "!", "！"
    ]

    public static func contentLength(_ text: String) -> Int {
        var count = 0
        for scalar in text.unicodeScalars {
            if !CharacterSet.whitespacesAndNewlines.contains(scalar)
                && !CharacterSet.punctuationCharacters.contains(scalar) {
                count += 1
            }
        }
        return count
    }

    public static func neutralCore(_ text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        var kept: [UnicodeScalar] = []
        kept.reserveCapacity(scalars.count)

        for i in 0..<scalars.count {
            let s = scalars[i]
            if CharacterSet.whitespacesAndNewlines.contains(s) {
                continue
            }
            if neutralPunctuationScalars.contains(s) {
                continue
            }
            if s == "." {
                let hasPrevASCIIAlnum = i > 0 && isASCIIAlnum(scalars[i - 1])
                let hasNextASCIIAlnum = i + 1 < scalars.count && isASCIIAlnum(scalars[i + 1])
                if hasPrevASCIIAlnum && hasNextASCIIAlnum {
                    kept.append(s)
                }
                continue
            }
            kept.append(s)
        }
        return String(String.UnicodeScalarView(kept))
    }

    public static func splitTrailingStrongPunctuation(_ text: String) -> (body: String, terminal: Character?) {
        let trimmed = trimTrailingWhitespace(text)
        guard let last = trimmed.last, strongTerminalPunctuation.contains(last) else {
            return (trimmed, nil)
        }
        let body = trimTrailingWhitespace(String(trimmed.dropLast()))
        return (body, last)
    }

    public static func isCandidateCompatible(
        specRaw: String,
        targetRaw: String,
        isConservativePrompt: Bool
    ) -> Bool {
        let s = specRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        let t = targetRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !t.isEmpty else { return false }
        if s == t || neutralCore(s) == neutralCore(t) {
            return true
        }
        if isConservativePrompt {
            let sBody = splitTrailingStrongPunctuation(s).body
            let tBody = splitTrailingStrongPunctuation(t).body
            return neutralCore(sBody) == neutralCore(tBody)
        }
        return false
    }

    public static func reconcile(
        specRaw: String,
        specPolished: String,
        finalRaw: String,
        isConservativePrompt: Bool
    ) -> String? {
        let sRaw = specRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        let sOut = specPolished.trimmingCharacters(in: .whitespacesAndNewlines)
        let fRaw = finalRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sRaw.isEmpty, !sOut.isEmpty, !fRaw.isEmpty else { return nil }

        // Tier 1: exact match
        if fRaw == sRaw {
            return sOut
        }

        // Tier 2: neutral punctuation / whitespace diff only
        if neutralCore(fRaw) == neutralCore(sRaw) {
            guard isConservativePrompt else {
                return sOut
            }
            var candidate = sOut
            if let last = fRaw.last, !commaChars.contains(last) {
                candidate = stripTrailing(candidate, in: commaChars)
            }
            if let last = fRaw.last, periodChars.contains(last),
               !endsWithSentenceEnding(candidate),
               hasInternalSentenceEndingPunctuation(candidate) {
                candidate.append(last)
            }
            let guarded = LLMCorrector.sanitizeOverDeletion(output: candidate, rawText: fRaw)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return guarded.isEmpty ? nil : guarded
        }

        // Tier 3: terminal strong punctuation (? / ？ / ! / ！) added, updated, or removed (conservative prompt only)
        guard isConservativePrompt else {
            return nil
        }

        let (sBody, sTerm) = splitTrailingStrongPunctuation(sRaw)
        let (fBody, fTerm) = splitTrailingStrongPunctuation(fRaw)
        guard neutralCore(sBody) == neutralCore(fBody) else {
            return nil
        }

        var candidate = sOut
        if let terminal = fTerm {
            candidate = stripTrailing(candidate, in: replaceableTerminalChars)
            candidate.append(terminal)
        } else if sTerm != nil {
            candidate = stripTrailing(candidate, in: strongTerminalPunctuation)
            if let last = fRaw.last, periodChars.contains(last),
               !endsWithSentenceEnding(candidate),
               hasInternalSentenceEndingPunctuation(candidate) {
                candidate.append(last)
            }
        }

        let guarded = LLMCorrector.sanitizeOverDeletion(output: candidate, rawText: fRaw)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return guarded.isEmpty ? nil : guarded
    }

    private static func isASCIIAlnum(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122)
    }

    private static func trimTrailingWhitespace(_ text: String) -> String {
        var result = text
        while let last = result.last, last.unicodeScalars.allSatisfy({ CharacterSet.whitespacesAndNewlines.contains($0) }) {
            result.removeLast()
        }
        return result
    }

    private static func stripTrailing(_ text: String, in set: Set<Character>) -> String {
        var result = trimTrailingWhitespace(text)
        while let last = result.last, set.contains(last) {
            result.removeLast()
            result = trimTrailingWhitespace(result)
        }
        return result
    }

    private static func endsWithSentenceEnding(_ text: String) -> Bool {
        guard let last = trimTrailingWhitespace(text).last else { return false }
        return sentenceEndingChars.contains(last)
    }

    private static func hasInternalSentenceEndingPunctuation(_ text: String) -> Bool {
        let scalars = Array(trimTrailingWhitespace(text).unicodeScalars)
        guard scalars.count > 1 else { return false }
        for i in 0..<(scalars.count - 1) {
            let s = scalars[i]
            if s == "。" || s == "？" || s == "?" || s == "！" || s == "!" {
                return true
            }
            if s == "." {
                let hasPrevASCIIAlnum = i > 0 && isASCIIAlnum(scalars[i - 1])
                let hasNextASCIIAlnum = isASCIIAlnum(scalars[i + 1])
                if !(hasPrevASCIIAlnum && hasNextASCIIAlnum) {
                    return true
                }
            }
        }
        return false
    }
}

@MainActor
public final class SpeculativeLLMPrePolisher {
    public typealias Runner = @Sendable (String, LLMPipelineConfig, ActiveInputContext?) async -> LLMCorrectionResult

    private struct InFlightEntry {
        let id: UUID
        let rawText: String
        let task: Task<LLMCorrectionResult?, Never>
    }

    private struct CompletedEntry {
        let rawText: String
        let result: LLMCorrectionResult
    }

    public let pipelineSnapshot: LLMPipelineConfig
    public let contextSnapshot: ActiveInputContext?
    public private(set) var speculativeCallsMade: Int = 0

    private let config: SpeculativePrePolishConfig
    private let now: () -> Date
    private let runner: Runner

    private var isCancelled = false
    private var isFinishing = false
    private var latestObservedPartial = ""
    private var latestPartialChangedAt: Date?
    private var pauseTimerTask: Task<Void, Never>?
    private var inFlight: InFlightEntry?
    private var completed: CompletedEntry?

    private var isConservativePrompt: Bool {
        !pipelineSnapshot.hasEffectivePrompt
            || LLMConfig.isBuiltInConservativePrompt(pipelineSnapshot.systemPrompt)
    }

    public init(
        pipeline: LLMPipelineConfig,
        context: ActiveInputContext?,
        config: SpeculativePrePolishConfig = SpeculativePrePolishConfig(),
        now: @escaping () -> Date = Date.init,
        runner: Runner? = nil
    ) {
        self.pipelineSnapshot = pipeline
        self.contextSnapshot = context
        self.config = config
        self.now = now
        self.runner = runner ?? { text, primaryOnlyPipeline, ctx in
            await LLMCorrector.correctWithFailover(
                text: text,
                pipeline: primaryOnlyPipeline,
                context: ctx,
                onSwitchingProvider: nil
            )
        }
    }

    public func updatePartialText(_ text: String) {
        guard !isCancelled else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        // Doubao emits repeated identical partial frames during silence; ignore duplicates so the pause timer can fire.
        guard trimmed != latestObservedPartial else { return }

        latestObservedPartial = trimmed
        latestPartialChangedAt = now()

        if let pending = inFlight,
           !SpeculativeTextReconciler.isCandidateCompatible(
               specRaw: pending.rawText,
               targetRaw: trimmed,
               isConservativePrompt: isConservativePrompt
           ) {
            pending.task.cancel()
            inFlight = nil
        }

        guard !isFinishing else { return }

        pauseTimerTask?.cancel()
        pauseTimerTask = nil

        guard !hasCompatibleEntry(for: trimmed) else { return }
        guard canLaunchSpeculativeCall(for: trimmed) else { return }

        let delayNs = config.pauseDelayNs
        pauseTimerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delayNs)
            guard let self = self,
                  !Task.isCancelled,
                  !self.isCancelled,
                  !self.isFinishing,
                  self.latestObservedPartial == trimmed else {
                return
            }
            self.pauseTimerTask = nil
            self.launchSpeculativeRequest(for: trimmed)
        }
    }

    public func notifyRecordingFinishing() {
        guard !isCancelled, !isFinishing else { return }
        isFinishing = true
        pauseTimerTask?.cancel()
        pauseTimerTask = nil

        guard !latestObservedPartial.isEmpty,
              !hasCompatibleEntry(for: latestObservedPartial),
              canLaunchSpeculativeCall(for: latestObservedPartial),
              let changedAt = latestPartialChangedAt,
              now().timeIntervalSince(changedAt) >= config.releaseHeadStartMinStability else {
            return
        }

        launchSpeculativeRequest(for: latestObservedPartial)
    }

    public func hasReadyResult(for finalASRText: String, currentPipeline: LLMPipelineConfig) -> Bool {
        guard !isCancelled,
              currentPipeline == pipelineSnapshot,
              let cached = completed else {
            return false
        }
        return SpeculativeTextReconciler.reconcile(
            specRaw: cached.rawText,
            specPolished: cached.result.text,
            finalRaw: finalASRText,
            isConservativePrompt: isConservativePrompt
        ) != nil
    }

    public func resolve(
        finalASRText: String,
        currentPipeline: LLMPipelineConfig
    ) async -> SpeculativeResolveResult? {
        guard !isCancelled else { return nil }
        isFinishing = true
        pauseTimerTask?.cancel()
        pauseTimerTask = nil

        guard currentPipeline == pipelineSnapshot else {
            inFlight?.task.cancel()
            inFlight = nil
            return nil
        }

        if let cached = completed,
           let reconciled = SpeculativeTextReconciler.reconcile(
               specRaw: cached.rawText,
               specPolished: cached.result.text,
               finalRaw: finalASRText,
               isConservativePrompt: isConservativePrompt
           ) {
            inFlight?.task.cancel()
            inFlight = nil
            let correction = LLMCorrectionResult(
                text: reconciled,
                providerName: cached.result.providerName,
                didFallback: cached.result.didFallback,
                allFailed: false
            )
            return SpeculativeResolveResult(correction: correction, hitKind: .cached)
        }

        if let pending = inFlight {
            if SpeculativeTextReconciler.isCandidateCompatible(
                specRaw: pending.rawText,
                targetRaw: finalASRText,
                isConservativePrompt: isConservativePrompt
            ) {
                let outcome = await pending.task.value
                guard !isCancelled, !Task.isCancelled else { return nil }
                if inFlight?.id == pending.id {
                    inFlight = nil
                }
                if let outcome = outcome,
                   let reconciled = SpeculativeTextReconciler.reconcile(
                       specRaw: pending.rawText,
                       specPolished: outcome.text,
                       finalRaw: finalASRText,
                       isConservativePrompt: isConservativePrompt
                   ) {
                    let correction = LLMCorrectionResult(
                        text: reconciled,
                        providerName: outcome.providerName,
                        didFallback: outcome.didFallback,
                        allFailed: false
                    )
                    return SpeculativeResolveResult(correction: correction, hitKind: .inFlight)
                }
            } else {
                pending.task.cancel()
                inFlight = nil
            }
        }

        return nil
    }

    public func cancel() {
        isCancelled = true
        pauseTimerTask?.cancel()
        pauseTimerTask = nil
        inFlight?.task.cancel()
        inFlight = nil
        completed = nil
    }

    private func hasCompatibleEntry(for target: String) -> Bool {
        if let cached = completed,
           SpeculativeTextReconciler.isCandidateCompatible(
               specRaw: cached.rawText,
               targetRaw: target,
               isConservativePrompt: isConservativePrompt
           ) {
            return true
        }
        if let pending = inFlight,
           SpeculativeTextReconciler.isCandidateCompatible(
               specRaw: pending.rawText,
               targetRaw: target,
               isConservativePrompt: isConservativePrompt
           ) {
            return true
        }
        return false
    }

    private func canLaunchSpeculativeCall(for text: String) -> Bool {
        guard speculativeCallsMade < config.maxSpeculativeCalls else { return false }
        guard SpeculativeTextReconciler.contentLength(text) >= config.minContentLength else { return false }
        guard text.count <= config.maxTextLength else { return false }
        return pipelineSnapshot.enabled
            && pipelineSnapshot.profiles.contains { $0.enabled && $0.hasValidCredentials }
    }

    private func launchSpeculativeRequest(for rawText: String) {
        guard !isCancelled, speculativeCallsMade < config.maxSpeculativeCalls else { return }
        guard pipelineSnapshot.enabled,
              let primaryProfile = pipelineSnapshot.profiles.first(where: { $0.enabled && $0.hasValidCredentials }) else {
            return
        }

        // Speculative calls only ever touch the primary profile so they never consume backup quota or trigger failover.
        let primaryOnlyPipeline = LLMPipelineConfig(
            enabled: true,
            systemPrompt: pipelineSnapshot.systemPrompt,
            profiles: [primaryProfile],
            speculativePrePolish: pipelineSnapshot.speculativePrePolish
        )

        inFlight?.task.cancel()
        inFlight = nil
        speculativeCallsMade += 1

        let entryID = UUID()
        let runner = self.runner
        let contextSnapshot = self.contextSnapshot
        let task = Task.detached(priority: .userInitiated) { () -> LLMCorrectionResult? in
            let result = await runner(rawText, primaryOnlyPipeline, contextSnapshot)
            guard !Task.isCancelled, !result.allFailed else { return nil }
            let trimmed = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return LLMCorrectionResult(
                text: trimmed,
                providerName: result.providerName,
                didFallback: result.didFallback,
                allFailed: false
            )
        }

        inFlight = InFlightEntry(id: entryID, rawText: rawText, task: task)

        Task { @MainActor [weak self] in
            let outcome = await task.value
            guard let self = self,
                  !self.isCancelled,
                  self.inFlight?.id == entryID else {
                return
            }
            self.inFlight = nil
            if let outcome = outcome {
                self.completed = CompletedEntry(rawText: rawText, result: outcome)
            }
        }
    }
}
