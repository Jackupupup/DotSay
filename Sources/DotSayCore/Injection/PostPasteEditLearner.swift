import Foundation
import AppKit
import ApplicationServices
import NaturalLanguage
import os

public enum PostPasteEditDiff {
    private static let chineseParticles: Set<Character> = [
        "的", "地", "得", "了", "吗", "呢", "啊", "吧", "呀", "嘛",
        "哦", "嗯", "呃", "呵", "哈", "哇"
    ]

    private static let chineseStopwords: Set<Character> = [
        "的", "地", "得", "了", "吗", "呢", "啊", "吧", "呀", "嘛",
        "这", "那", "个", "一", "不", "在", "是", "有", "和", "与",
        "把", "被", "给", "到", "从", "就", "都", "也", "还", "很",
        "要", "会", "能", "想", "去", "来", "看", "做", "找", "叫",
        "用", "我", "你", "他", "她", "它", "们"
    ]

    private static let maxSegments = 600
    private static let maxExtractedPairs = 3

    private enum SegmentKind: Equatable {
        case asciiWord
        case han
        case separator // whitespace / punctuation / symbol
        case other
    }

    private struct DiffSegment: Equatable {
        let text: String
        let kind: SegmentKind
        let charStart: Int
        let charEnd: Int
    }

    private struct DiffHunk {
        let origSegStart: Int
        let origSegEnd: Int
        let editSegStart: Int
        let editSegEnd: Int
    }

    /// Normalizes web / Electron / Chromium Accessibility strings so NBSP, ZWSP, BOM,
    /// and line-separator quirks never break pasted-text anchoring or diffing.
    public static func normalizeAccessibilityText(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\u{2029}", with: "\n")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\u{200B}", with: "")
            .replacingOccurrences(of: "\u{FEFF}", with: "")
    }

    public struct ExtractedReplacement: Equatable, Sendable {
        public let source: String
        public let target: String
        public let origRange: Range<Int>
        public let editRange: Range<Int>

        public init(source: String, target: String, origRange: Range<Int>, editRange: Range<Int>) {
            self.source = source
            self.target = target
            self.origRange = origRange
            self.editRange = editRange
        }
    }

    public static func extractReplacement(original: String, edited: String) -> (source: String, target: String)? {
        extractReplacements(original: original, edited: edited).first
    }

    public static func extractReplacements(original: String, edited: String) -> [(source: String, target: String)] {
        extractDetailedReplacements(original: original, edited: edited).map { ($0.source, $0.target) }
    }

    public static func extractDetailedReplacements(original: String, edited: String) -> [ExtractedReplacement] {
        let normOrig = normalizeAccessibilityText(original).trimmingCharacters(in: .whitespacesAndNewlines)
        let normEdit = normalizeAccessibilityText(edited).trimmingCharacters(in: .whitespacesAndNewlines)
        guard normOrig != normEdit, !normEdit.isEmpty else { return [] }

        let origChars = Array(normOrig)
        let editChars = Array(normEdit)

        let origSegs = tokenizeSegments(origChars)
        let editSegs = tokenizeSegments(editChars)

        // Fallback to single prefix/suffix span for unusually long text to keep diff latency bounded.
        if origSegs.count > maxSegments || editSegs.count > maxSegments || origSegs.count * editSegs.count > 220_000 {
            if let item = extractSinglePrefixSuffix(origChars: origChars, editChars: editChars, original: normOrig) {
                return [item]
            }
            return []
        }

        let anchors = lcsAnchors(origSegs, editSegs)
        let origContentCount = origSegs.filter { $0.kind != .separator }.count
        let unchangedContentCount = anchors.filter { origSegs[$0.0].kind != .separator }.count

        var hunks: [DiffHunk] = []
        var prevO = -1
        var prevE = -1
        for (oIdx, eIdx) in anchors {
            if oIdx > prevO + 1 || eIdx > prevE + 1 {
                hunks.append(DiffHunk(
                    origSegStart: prevO + 1,
                    origSegEnd: oIdx,
                    editSegStart: prevE + 1,
                    editSegEnd: eIdx
                ))
            }
            prevO = oIdx
            prevE = eIdx
        }
        if prevO + 1 < origSegs.count || prevE + 1 < editSegs.count {
            hunks.append(DiffHunk(
                origSegStart: prevO + 1,
                origSegEnd: origSegs.count,
                editSegStart: prevE + 1,
                editSegEnd: editSegs.count
            ))
        }

        // Coalesce adjacent hunks separated only by whitespace anchors when one hunk is a
        // pure deletion/insertion and the other is a replacement (prevents multi-word English
        // fixes like "Dot C" -> "dotsay" or "not say" -> "dotsay" from splitting on internal spaces).
        var mergedHunks: [DiffHunk] = []
        for hunk in hunks {
            if let last = mergedHunks.last {
                let origGap = origSegs[last.origSegEnd..<hunk.origSegStart]
                let editGap = editSegs[last.editSegEnd..<hunk.editSegStart]
                let origGapIsOnlyWS = !origGap.isEmpty && origGap.allSatisfy {
                    $0.kind == .separator && $0.text.unicodeScalars.allSatisfy { CharacterSet.whitespaces.contains($0) }
                }
                let editGapIsOnlyWS = !editGap.isEmpty && editGap.allSatisfy {
                    $0.kind == .separator && $0.text.unicodeScalars.allSatisfy { CharacterSet.whitespaces.contains($0) }
                }
                let lastIsOneSided = last.origSegEnd == last.origSegStart || last.editSegEnd == last.editSegStart
                let currIsOneSided = hunk.origSegEnd == hunk.origSegStart || hunk.editSegEnd == hunk.editSegStart
                if origGapIsOnlyWS && editGapIsOnlyWS && (lastIsOneSided != currIsOneSided) {
                    mergedHunks[mergedHunks.count - 1] = DiffHunk(
                        origSegStart: last.origSegStart,
                        origSegEnd: hunk.origSegEnd,
                        editSegStart: last.editSegStart,
                        editSegEnd: hunk.editSegEnd
                    )
                    continue
                }
            }
            mergedHunks.append(hunk)
        }

        // Ignore pure punctuation / whitespace hunks when judging total rewrite or collecting fixes.
        let substantiveHunks = mergedHunks.filter { hunk in
            let origSlice = origSegs[hunk.origSegStart..<hunk.origSegEnd]
            let editSlice = editSegs[hunk.editSegStart..<hunk.editSegEnd]
            return origSlice.contains(where: { $0.kind != .separator })
                || editSlice.contains(where: { $0.kind != .separator })
        }
        guard !substantiveHunks.isEmpty else { return [] }

        let totalChangedOrigChars = substantiveHunks.reduce(0) { acc, hunk in
            let s = charRange(for: origSegs, segStart: hunk.origSegStart, segEnd: hunk.origSegEnd, fallbackChars: origChars)
            return acc + (s.map { $0.upperBound - $0.lowerBound } ?? 0)
        }
        if origChars.count > 12 && totalChangedOrigChars > Int(Double(origChars.count) * 0.6) {
            return []
        }

        let isTotalReplacement = (unchangedContentCount == 0 && origContentCount > 0)
        var results: [ExtractedReplacement] = []
        var seenPairs = Set<String>()

        for hunk in substantiveHunks {
            guard let item = extractPair(
                for: hunk,
                origSegs: origSegs,
                editSegs: editSegs,
                origChars: origChars,
                editChars: editChars,
                editedText: normEdit
            ) else {
                continue
            }

            if isTotalReplacement && !isLikelySameWordFix(source: item.source, target: item.target) {
                continue
            }

            let key = "\(item.source.lowercased())\u{1F}\(item.target)"
            if seenPairs.insert(key).inserted {
                results.append(item)
                if results.count >= maxExtractedPairs {
                    break
                }
            }
        }

        return results
    }

    private static func extractPair(
        for hunk: DiffHunk,
        origSegs: [DiffSegment],
        editSegs: [DiffSegment],
        origChars: [Character],
        editChars: [Character],
        editedText: String
    ) -> ExtractedReplacement? {
        // Pure deletion or pure insertion hunk -> ignore
        guard hunk.origSegEnd > hunk.origSegStart, hunk.editSegEnd > hunk.editSegStart else {
            return nil
        }

        guard let rawOrigRange = charRange(for: origSegs, segStart: hunk.origSegStart, segEnd: hunk.origSegEnd, fallbackChars: origChars),
              let rawEditRange = charRange(for: editSegs, segStart: hunk.editSegStart, segEnd: hunk.editSegEnd, fallbackChars: editChars) else {
            return nil
        }

        var origStart = rawOrigRange.lowerBound
        var origEnd = rawOrigRange.upperBound
        var editStart = rawEditRange.lowerBound
        var editEnd = rawEditRange.upperBound

        // Trim leading/trailing separators (spaces/punctuation) attached to the hunk boundaries
        while origStart < origEnd && isPurePunctuationOrWhitespace(String(origChars[origStart])) { origStart += 1 }
        while origEnd > origStart && isPurePunctuationOrWhitespace(String(origChars[origEnd - 1])) { origEnd -= 1 }
        while editStart < editEnd && isPurePunctuationOrWhitespace(String(editChars[editStart])) { editStart += 1 }
        while editEnd > editStart && isPurePunctuationOrWhitespace(String(editChars[editEnd - 1])) { editEnd -= 1 }

        // Expand across contiguous ASCII word characters so partial edits capture the full word
        while origStart > 0 && editStart > 0
            && isASCIIWordChar(origChars[origStart - 1])
            && isASCIIWordChar(editChars[editStart - 1]) {
            origStart -= 1
            editStart -= 1
        }
        while origEnd < origChars.count && editEnd < editChars.count
            && isASCIIWordChar(origChars[origEnd])
            && isASCIIWordChar(editChars[editEnd]) {
            origEnd += 1
            editEnd += 1
        }

        guard origStart < origEnd, editStart < editEnd else { return nil }

        var source = String(origChars[origStart..<origEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
        var target = String(editChars[editStart..<editEnd]).trimmingCharacters(in: .whitespacesAndNewlines)

        // Single-character Chinese homophone word expansion (e.g. 百练→百炼, 核弦→核显, 富平→傅平, 张伟→张玮)
        if source.count == 1 && target.count == 1,
           let sChar = source.first, let tChar = target.first,
           isHanChar(sChar), isHanChar(tChar) {
            if let expanded = expandSingleCharChineseHomophone(
                origChars: origChars,
                editChars: editChars,
                origIndex: origStart,
                editIndex: editStart,
                editedText: editedText,
                sourceChar: sChar,
                targetChar: tChar
            ) {
                source = expanded.source
                target = expanded.target
                origStart = expanded.origRange.lowerBound
                origEnd = expanded.origRange.upperBound
                editStart = expanded.editRange.lowerBound
                editEnd = expanded.editRange.upperBound
            } else {
                return nil
            }
        }

        guard validateCandidate(source: source, target: target) else { return nil }
        return ExtractedReplacement(
            source: source,
            target: target,
            origRange: origStart..<origEnd,
            editRange: editStart..<editEnd
        )
    }

    private static let chineseTokenizerLock = NSLock()
    private static let sharedChineseTokenizer = NLTokenizer(unit: .word)

    private static let englishFunctionWords: Set<String> = [
        "a", "an", "the", "is", "was", "were", "am", "are", "be", "been",
        "do", "does", "did", "have", "has", "had", "to", "of", "in", "on",
        "at", "for", "from", "with", "by", "it", "its", "this", "that",
        "these", "those", "and", "or", "but", "if", "not", "no", "yes",
        "i", "me", "my", "we", "you", "he", "she", "they", "them"
    ]

    private static let englishIrregularFamilies: [Set<String>] = [
        ["go", "goes", "went", "gone"],
        ["run", "runs", "ran"],
        ["good", "better", "best"],
        ["bad", "worse", "worst"],
        ["child", "children"],
        ["person", "people"],
        ["man", "men"],
        ["woman", "women"],
        ["write", "writes", "wrote", "written"],
        ["make", "makes", "made"],
        ["take", "takes", "took", "taken"],
        ["see", "sees", "saw", "seen"],
        ["come", "comes", "came"],
        ["be", "am", "is", "are", "was", "were", "been"],
        ["do", "does", "did", "done"],
        ["have", "has", "had"],
        ["buy", "buys", "bought"],
        ["think", "thinks", "thought"],
        ["say", "says", "said"]
    ]

    private static let englishIrregularIndex: [String: Set<String>] = {
        var map: [String: Set<String>] = [:]
        for family in englishIrregularFamilies {
            for word in family {
                map[word, default: []].formUnion(family)
            }
        }
        return map
    }()

    private static let informalContractions: [String: String] = [
        "wanna": "want to",
        "gonna": "going to",
        "gotta": "got to",
        "kinda": "kind of",
        "sorta": "sort of",
        "lemme": "let me",
        "gimme": "give me",
        "dunno": "do not know"
    ]

    private static let englishInflectionSuffixes = [
        "'s", "ies", "ied", "ier", "iest", "ing", "es", "ed", "er", "est", "s"
    ]

    private static func tokenizeChineseWordRanges(in text: String) -> [Range<Int>] {
        chineseTokenizerLock.lock()
        defer { chineseTokenizerLock.unlock() }
        sharedChineseTokenizer.string = text
        var ranges: [Range<Int>] = []
        sharedChineseTokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let start = text.distance(from: text.startIndex, to: range.lowerBound)
            let end = text.distance(from: text.startIndex, to: range.upperBound)
            if start < end {
                ranges.append(start..<end)
            }
            return true
        }
        sharedChineseTokenizer.string = nil
        return ranges
    }

    private static func isEnglishGrammarNoise(source: String, target: String) -> Bool {
        let sLower = source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let tLower = target.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !sLower.isEmpty, !tLower.isEmpty else { return true }

        // Standalone English function words should never be learned as targets
        if englishFunctionWords.contains(tLower) {
            return true
        }

        // Casing fixes (e.g. api -> API) are legitimate, never grammar noise
        if sLower == tLower {
            return false
        }

        // Informal contractions (e.g. wanna -> want to)
        if informalContractions[sLower] == tLower || informalContractions[tLower] == sLower {
            return true
        }

        // Only run inflection check on pure ASCII alphabetic single words
        guard isPureASCIILetters(sLower), isPureASCIILetters(tLower) else {
            return false
        }

        if let family = englishIrregularIndex[sLower], family.contains(tLower) {
            return true
        }

        let sBases = possibleEnglishBases(sLower)
        let tBases = possibleEnglishBases(tLower)
        return !sBases.isDisjoint(with: tBases)
    }

    private static func possibleEnglishBases(_ word: String) -> Set<String> {
        var bases: Set<String> = [word]
        for suffix in englishInflectionSuffixes where word.hasSuffix(suffix) {
            let stem = String(word.dropLast(suffix.count))
            guard stem.count >= 2 else { continue }
            bases.insert(stem)
            if suffix == "ies" || suffix == "ied" || suffix == "ier" || suffix == "iest" {
                bases.insert(stem + "y")
            }
            if suffix == "ed" || suffix == "er" || suffix == "est" || suffix == "ing" {
                bases.insert(stem + "e")
                if stem.count >= 3 {
                    let chars = Array(stem)
                    if chars[chars.count - 1] == chars[chars.count - 2] {
                        bases.insert(String(chars.dropLast()))
                    }
                }
            }
        }
        return bases
    }

    private static func isPureASCIILetters(_ value: String) -> Bool {
        !value.isEmpty && value.unicodeScalars.allSatisfy {
            ($0.value >= 65 && $0.value <= 90) || ($0.value >= 97 && $0.value <= 122)
        }
    }

    private static func expandSingleCharChineseHomophone(
        origChars: [Character],
        editChars: [Character],
        origIndex: Int,
        editIndex: Int,
        editedText: String,
        sourceChar: Character,
        targetChar: Character
    ) -> ExtractedReplacement? {
        if chineseParticles.contains(sourceChar) && chineseParticles.contains(targetChar) {
            return nil
        }
        guard areSingleHanCharsPhoneticallyClose(sourceChar, targetChar) else {
            return nil
        }

        let tokenCharRanges = tokenizeChineseWordRanges(in: editedText)

        func isValidExpansionRange(_ editRange: Range<Int>, requiredLen: ClosedRange<Int>) -> ExtractedReplacement? {
            guard requiredLen.contains(editRange.count) else { return nil }
            let slice = editChars[editRange]
            guard slice.allSatisfy({ isHanChar($0) && !chineseStopwords.contains($0) }) else { return nil }

            let leftOffset = editIndex - editRange.lowerBound
            let rightOffset = editRange.upperBound - editIndex
            let oLow = origIndex - leftOffset
            let oHigh = origIndex + rightOffset
            guard oLow >= 0, oHigh <= origChars.count, oHigh - oLow == editRange.count else { return nil }

            // All surrounding characters inside the expanded word must match verbatim.
            for k in 0..<editRange.count {
                let ei = editRange.lowerBound + k
                let oi = oLow + k
                if ei == editIndex { continue }
                if editChars[ei] != origChars[oi] { return nil }
            }

            let src = String(origChars[oLow..<oHigh])
            let dst = String(editChars[editRange])
            return src != dst ? ExtractedReplacement(source: src, target: dst, origRange: oLow..<oHigh, editRange: editRange) : nil
        }

        guard let coveringIdx = tokenCharRanges.firstIndex(where: { $0.contains(editIndex) }) else {
            return nil
        }
        let covering = tokenCharRanges[coveringIdx]

        // 1. Token covering the edited char itself (2...3 Han chars, no stopwords)
        if let pair = isValidExpansionRange(covering, requiredLen: 2...3) {
            return pair
        }

        // 2. Immediately preceding Han token (1...2 chars, no stopwords) -> expand left
        if coveringIdx > 0 {
            let prev = tokenCharRanges[coveringIdx - 1]
            if prev.upperBound == editIndex && (1...2).contains(prev.count) {
                let combined = prev.lowerBound..<(editIndex + 1)
                if let pair = isValidExpansionRange(combined, requiredLen: 2...3) {
                    return pair
                }
            }
        }

        // 3. Immediately following Han token (1...2 chars, no stopwords) -> expand right
        if coveringIdx + 1 < tokenCharRanges.count {
            let next = tokenCharRanges[coveringIdx + 1]
            if next.lowerBound == editIndex + 1 && (1...2).contains(next.count) {
                let combined = editIndex..<next.upperBound
                if let pair = isValidExpansionRange(combined, requiredLen: 2...3) {
                    return pair
                }
            }
        }

        return nil
    }

    private static func areSingleHanCharsPhoneticallyClose(_ a: Character, _ b: Character) -> Bool {
        let pyA = toToneStrippedPinyin(String(a))
        let pyB = toToneStrippedPinyin(String(b))
        guard !pyA.isEmpty, !pyB.isEmpty else { return false }
        if pyA == pyB { return true }
        if normalizedSimilarity(pyA, pyB) >= 0.65 { return true }

        // Check Chinese initial/final similarity using PhoneticHotwordEngine tokens
        let toksA = PhoneticHotwordEngine.tokenize(String(a)).filter { $0.lang == .zh && !$0.isTone }
        let toksB = PhoneticHotwordEngine.tokenize(String(b)).filter { $0.lang == .zh && !$0.isTone }
        guard toksA.count == toksB.count, !toksA.isEmpty else { return false }
        var sameOrSimilar = 0
        for (ta, tb) in zip(toksA, toksB) {
            if ta.value == tb.value {
                sameOrSimilar += 2
            } else if isSimilarChinesePhoneme(ta.value, tb.value) {
                sameOrSimilar += 1
            }
        }
        return Double(sameOrSimilar) / Double(toksA.count * 2) >= 0.65
    }

    private static func isSimilarChinesePhoneme(_ a: String, _ b: String) -> Bool {
        let groups: [Set<String>] = [
            ["an", "ang"], ["en", "eng"], ["in", "ing"], ["ian", "iang"], ["uan", "uang"],
            ["z", "zh"], ["c", "ch"], ["s", "sh"], ["l", "n"], ["f", "h"],
            ["ai", "ei"], ["o", "uo"], ["e", "ie"], ["p", "b"], ["t", "d"], ["k", "g"]
        ]
        let pair: Set<String> = [a, b]
        return groups.contains { pair.isSubset(of: $0) }
    }

    private static func extractSinglePrefixSuffix(
        origChars: [Character],
        editChars: [Character],
        original: String
    ) -> ExtractedReplacement? {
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

        while origStart > 0 && editStart > 0
            && isASCIIWordChar(origChars[origStart - 1])
            && isASCIIWordChar(editChars[editStart - 1]) {
            origStart -= 1
            editStart -= 1
        }
        while origEnd < origChars.count && editEnd < editChars.count
            && isASCIIWordChar(origChars[origEnd])
            && isASCIIWordChar(editChars[editEnd]) {
            origEnd += 1
            editEnd += 1
        }
        let source = String(origChars[origStart..<origEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
        let target = String(editChars[editStart..<editEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard validateCandidate(source: source, target: target) else { return nil }
        if original.count > 12 && source.count > Int(Double(original.count) * 0.6) {
            return nil
        }
        if prefixLen == 0 && suffixLen == 0 && !shouldLearnImmediately(source: source, target: target) {
            return nil
        }
        return ExtractedReplacement(
            source: source,
            target: target,
            origRange: origStart..<origEnd,
            editRange: editStart..<editEnd
        )
    }

    private static func isLikelySameWordFix(source: String, target: String) -> Bool {
        if shouldLearnImmediately(source: source, target: target) {
            return true
        }
        // Single-word ASCII partial-prefix/suffix correction (e.g. "Antigua" -> "Antigravity")
        if containsASCIIAlnum(source) && containsASCIIAlnum(target) {
            let s = Array(source.lowercased())
            let t = Array(target.lowercased())
            var sharedPrefix = 0
            while sharedPrefix < min(s.count, t.count) && s[sharedPrefix] == t[sharedPrefix] {
                sharedPrefix += 1
            }
            var sharedSuffix = 0
            while sharedSuffix < min(s.count - sharedPrefix, t.count - sharedPrefix)
                && s[s.count - 1 - sharedSuffix] == t[t.count - 1 - sharedSuffix] {
                sharedSuffix += 1
            }
            if (sharedPrefix >= 3 || sharedSuffix >= 3)
                && normalizedSimilarity(source.lowercased(), target.lowercased()) >= 0.45 {
                return true
            }
        }
        return false
    }

    private static let chineseFragmentMarkers: Set<Character> = [
        "我", "你", "他", "她", "它", "们", "就", "了", "的",
        "把", "被", "是", "在", "都", "也", "还", "吗", "呢", "啊", "吧"
    ]

    private static let spokenClauseParticles: Set<Character> = [
        "吧", "呢", "吗", "啊", "呀", "嘛", "哦", "嗯", "呃", "的", "了"
    ]

    private static func validateCandidate(source: String, target: String) -> Bool {
        guard !source.isEmpty, !target.isEmpty, source != target else { return false }
        guard source.count >= 2, source.count <= 24, target.count <= 24 else { return false }
        guard !source.contains(where: { $0.isNewline }), !target.contains(where: { $0.isNewline }) else { return false }
        guard !isPurePunctuationOrWhitespace(source), !isPurePunctuationOrWhitespace(target) else { return false }
        guard !containsDisallowedTargetPunctuation(target: target, source: source) else { return false }
        guard !isEnglishGrammarNoise(source: source, target: target) else { return false }

        // Block English token -> Chinese clause fragment (e.g. "Live" -> "他就收录了") during rewrites.
        let srcPureASCII = !containsHan(source) && containsASCIIAlnum(source)
        let dstPureCJK = !containsASCIIAlnum(target) && containsHan(target)
        if srcPureASCII && dstPureCJK && target.filter(isHanChar).count >= 3
            && target.contains(where: { chineseFragmentMarkers.contains($0) }) {
            return false
        }

        // Block non-phonetic spoken-particle Chinese clause replacements (e.g. "听到的吧" -> "停顿6s").
        if isPureCJK(source) && source.count >= 3
            && source.contains(where: { spokenClauseParticles.contains($0) })
            && !shouldLearnImmediately(source: source, target: target) {
            return false
        }
        return true
    }

    private static func containsHan(_ value: String) -> Bool {
        value.contains(where: isHanChar)
    }

    /// Detects when the user is substantially rewriting a sentence rather than fixing 1–2 typos,
    /// allowing the incremental learner to abort and roll back any mid-rewrite commits.
    public static func isMajorSentenceRewrite(
        original: String,
        edited: String,
        previousEdited: String? = nil
    ) -> Bool {
        let normOrig = normalizeAccessibilityText(original).trimmingCharacters(in: .whitespacesAndNewlines)
        let normEdit = normalizeAccessibilityText(edited).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normOrig.isEmpty, !normEdit.isEmpty, normOrig != normEdit else { return false }

        let origChars = Array(normOrig)
        let editChars = Array(normEdit)
        let origSegs = tokenizeSegments(origChars)
        let origContentCount = origSegs.filter { $0.kind != .separator }.count
        guard origContentCount >= 6 else { return false }

        if let prev = previousEdited {
            let prevTrim = normalizeAccessibilityText(prev).trimmingCharacters(in: .whitespacesAndNewlines)
            if origChars.count >= 25 && prevTrim.count - editChars.count > 14 {
                return true
            }
        }

        let editSegs = tokenizeSegments(editChars)
        guard origSegs.count <= maxSegments, editSegs.count <= maxSegments,
              origSegs.count * editSegs.count <= 220_000 else {
            return abs(editChars.count - origChars.count) > Int(Double(origChars.count) * 0.45)
        }

        let anchors = lcsAnchors(origSegs, editSegs)
        var hunks: [DiffHunk] = []
        var prevO = -1
        var prevE = -1
        for (oIdx, eIdx) in anchors {
            if oIdx > prevO + 1 || eIdx > prevE + 1 {
                hunks.append(DiffHunk(
                    origSegStart: prevO + 1,
                    origSegEnd: oIdx,
                    editSegStart: prevE + 1,
                    editSegEnd: eIdx
                ))
            }
            prevO = oIdx
            prevE = eIdx
        }
        if prevO + 1 < origSegs.count || prevE + 1 < editSegs.count {
            hunks.append(DiffHunk(
                origSegStart: prevO + 1,
                origSegEnd: origSegs.count,
                editSegStart: prevE + 1,
                editSegEnd: editSegs.count
            ))
        }

        let mergedHunks = coalesceWhitespaceSplitHunks(hunks, origSegs: origSegs, editSegs: editSegs)
        let substantiveHunks = mergedHunks.filter { hunk in
            origSegs[hunk.origSegStart..<hunk.origSegEnd].contains(where: { $0.kind != .separator })
                || editSegs[hunk.editSegStart..<hunk.editSegEnd].contains(where: { $0.kind != .separator })
        }

        let totalChangedOrigChars = substantiveHunks.reduce(0) { acc, hunk in
            let s = charRange(for: origSegs, segStart: hunk.origSegStart, segEnd: hunk.origSegEnd, fallbackChars: origChars)
            return acc + (s.map { $0.upperBound - $0.lowerBound } ?? 0)
        }

        if origChars.count >= 25 {
            if totalChangedOrigChars > Int(Double(origChars.count) * 0.35) { return true }
            if substantiveHunks.count >= 4 { return true }
            if abs(editChars.count - origChars.count) > max(12, Int(Double(origChars.count) * 0.45)) { return true }
        } else if origChars.count > 12 {
            if totalChangedOrigChars > Int(Double(origChars.count) * 0.60) { return true }
            if substantiveHunks.count >= 4 { return true }
            if abs(editChars.count - origChars.count) > Int(Double(origChars.count) * 0.60) { return true }
        }
        return false
    }

    private static func coalesceWhitespaceSplitHunks(
        _ hunks: [DiffHunk],
        origSegs: [DiffSegment],
        editSegs: [DiffSegment]
    ) -> [DiffHunk] {
        var mergedHunks: [DiffHunk] = []
        for hunk in hunks {
            if let last = mergedHunks.last {
                let origGap = origSegs[last.origSegEnd..<hunk.origSegStart]
                let editGap = editSegs[last.editSegEnd..<hunk.editSegStart]
                let origGapIsOnlyWS = !origGap.isEmpty && origGap.allSatisfy {
                    $0.kind == .separator && $0.text.unicodeScalars.allSatisfy { CharacterSet.whitespaces.contains($0) }
                }
                let editGapIsOnlyWS = !editGap.isEmpty && editGap.allSatisfy {
                    $0.kind == .separator && $0.text.unicodeScalars.allSatisfy { CharacterSet.whitespaces.contains($0) }
                }
                let lastIsOneSided = last.origSegEnd == last.origSegStart || last.editSegEnd == last.editSegStart
                let currIsOneSided = hunk.origSegEnd == hunk.origSegStart || hunk.editSegEnd == hunk.editSegStart
                if origGapIsOnlyWS && editGapIsOnlyWS && (lastIsOneSided != currIsOneSided) {
                    mergedHunks[mergedHunks.count - 1] = DiffHunk(
                        origSegStart: last.origSegStart,
                        origSegEnd: hunk.origSegEnd,
                        editSegStart: last.editSegStart,
                        editSegEnd: hunk.editSegEnd
                    )
                    continue
                }
            }
            mergedHunks.append(hunk)
        }
        return mergedHunks
    }

    /// Converts mixed CJK+ASCII strings (e.g. "到say" -> "daosay") into a unified lowercase phonetic key.
    private static func mixedPhoneticKey(_ value: String) -> String {
        var out = ""
        for ch in value {
            if isHanChar(ch) {
                out.append(toToneStrippedPinyin(String(ch)))
            } else if isASCIIWordChar(ch) && ch != "_" && ch != "-" {
                out.append(String(ch).lowercased())
            }
        }
        return out
    }

    /// Returns true when the correction looks like a genuine homophone/phonetic/spelling fix
    /// worth remembering immediately; unrelated wording edits (e.g. 分支→main, 键盘→胶囊, bot→bug)
    /// are deferred until repeated confirmation.
    public static func shouldLearnImmediately(source: String, target: String) -> Bool {
        let srcHasASCII = containsASCIIAlnum(source)
        let dstHasASCII = containsASCIIAlnum(target)
        let srcHasCJK = source.contains(where: isHanChar)
        let dstHasCJK = target.contains(where: isHanChar)

        // Mixed CJK+ASCII fast-speech glitch (e.g. 到say -> DotSay, 道say -> DotSay, dot说 -> DotSay)
        if (srcHasASCII && srcHasCJK) || (dstHasASCII && dstHasCJK) {
            let keyS = foldPhonetic(mixedPhoneticKey(source))
            let keyT = foldPhonetic(mixedPhoneticKey(target))
            guard keyS.count >= 3, keyT.count >= 3 else { return false }
            return normalizedSimilarity(keyS, keyT) >= 0.58
        }

        // CJK -> ASCII: genuine phonetic transliteration only (e.g. 欧卡→Orca, 杰米尼→Gemini).
        if dstHasASCII && !srcHasASCII {
            guard source.count <= 8 else { return false }
            let pyS = foldPhonetic(toToneStrippedPinyin(source))
            let asciiT = foldPhonetic(asciiLettersOnly(target))
            guard pyS.count >= 2, asciiT.count >= 2 else { return false }
            return normalizedSimilarity(pyS, asciiT) >= 0.60
        }

        // ASCII -> ASCII: casing fixes, space-normalized matches, close spelling/ASR approximations,
        // or Soundex fast-speech matches sharing prefix/suffix (e.g. "Dot C" / "Dotc" -> "dotsay").
        if srcHasASCII && dstHasASCII {
            let s = source.lowercased()
            let t = target.lowercased()
            if s == t || normalizedSimilarity(s, t) >= 0.55 {
                return true
            }
            let compactS = asciiAlnumOnly(s)
            let compactT = asciiAlnumOnly(t)
            if !compactS.isEmpty && compactS == compactT {
                return true
            }
            if compactS.count >= 3 && compactT.count >= 3 && normalizedSimilarity(compactS, compactT) >= 0.60 {
                return true
            }
            let lettersS = asciiLettersOnly(source)
            let lettersT = asciiLettersOnly(target)
            let minLetters = min(lettersS.count, lettersT.count)
            let maxLetters = max(lettersS.count, lettersT.count)
            if minLetters >= 4
                && (maxLetters - minLetters) <= 3
                && Double(maxLetters) <= Double(minLetters) * 1.5
                && englishSoundex(lettersS) == englishSoundex(lettersT)
                && (sharedPrefixLength(lettersS, lettersT) >= 2 || sharedSuffixLength(lettersS, lettersT) >= 2)
                && normalizedSimilarity(lettersS, lettersT) >= 0.45 {
                return true
            }
            return false
        }

        if isPureCJK(source) && isPureCJK(target) {
            guard source.count == target.count else { return false }
            let pyS = toToneStrippedPinyin(source)
            let pyT = toToneStrippedPinyin(target)
            if !pyS.isEmpty && !pyT.isEmpty && normalizedSimilarity(pyS, pyT) >= 0.78 {
                return true
            }
            // Fall back to phoneme-level matching (catches front/back nasals, flat/retroflex sibilants, l/n, etc.)
            let entry = VocabularyEntry(word: target, enabled: true, phoneticEnabled: true)
            let result = PhoneticHotwordEngine.apply(
                to: source,
                entries: [entry],
                threshold: PhoneticSensitivity.balanced.threshold
            )
            return result.text == target
        }

        return false
    }

    // MARK: - Segmentation & LCS

    private static func tokenizeSegments(_ chars: [Character]) -> [DiffSegment] {
        var segments: [DiffSegment] = []
        var i = 0
        let count = chars.count

        while i < count {
            let ch = chars[i]
            if isASCIIWordChar(ch) {
                let start = i
                var end = i + 1
                while end < count && isASCIIWordChar(chars[end]) { end += 1 }
                segments.append(DiffSegment(
                    text: String(chars[start..<end]),
                    kind: .asciiWord,
                    charStart: start,
                    charEnd: end
                ))
                i = end
            } else if isHanChar(ch) {
                segments.append(DiffSegment(
                    text: String(ch),
                    kind: .han,
                    charStart: i,
                    charEnd: i + 1
                ))
                i += 1
            } else if isPurePunctuationOrWhitespace(String(ch)) {
                segments.append(DiffSegment(
                    text: String(ch),
                    kind: .separator,
                    charStart: i,
                    charEnd: i + 1
                ))
                i += 1
            } else {
                segments.append(DiffSegment(
                    text: String(ch),
                    kind: .other,
                    charStart: i,
                    charEnd: i + 1
                ))
                i += 1
            }
        }
        return segments
    }

    private static func lcsAnchors(_ a: [DiffSegment], _ b: [DiffSegment]) -> [(Int, Int)] {
        let n = a.count
        let m = b.count
        guard n > 0, m > 0 else { return [] }
        let stride = m + 1
        var dp = Array(repeating: 0, count: (n + 1) * stride)

        for i in 1...n {
            let row = i * stride
            let prev = (i - 1) * stride
            let ai = a[i - 1].text
            for j in 1...m {
                if ai == b[j - 1].text {
                    dp[row + j] = dp[prev + j - 1] + 1
                } else {
                    let up = dp[prev + j]
                    let left = dp[row + j - 1]
                    dp[row + j] = up >= left ? up : left
                }
            }
        }

        var anchors: [(Int, Int)] = []
        var i = n
        var j = m
        while i > 0 && j > 0 {
            if a[i - 1].text == b[j - 1].text {
                anchors.append((i - 1, j - 1))
                i -= 1
                j -= 1
            } else if dp[(i - 1) * stride + j] > dp[i * stride + (j - 1)] {
                i -= 1
            } else {
                j -= 1
            }
        }
        anchors.reverse()
        return anchors
    }

    private static func charRange(
        for segs: [DiffSegment],
        segStart: Int,
        segEnd: Int,
        fallbackChars: [Character]
    ) -> Range<Int>? {
        guard segStart < segEnd, segStart < segs.count, segEnd <= segs.count else { return nil }
        let low = max(0, min(segs[segStart].charStart, fallbackChars.count))
        let high = max(low, min(segs[segEnd - 1].charEnd, fallbackChars.count))
        return low < high ? low..<high : nil
    }

    /// Returns true when a newly read AX string looks like a cleared input, placeholder/accessible-label
    /// overlay, or an unrelated replacement after sending a message (e.g. Orca showing its composer prompt).
    public static func isLikelyClearedOrPlaceholderReplacement(
        original: String,
        candidate: String,
        placeholder: String? = nil,
        accessibleLabel: String? = nil
    ) -> Bool {
        let trimmed = normalizeAccessibilityText(candidate).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }

        if let ph = placeholder.map(normalizeAccessibilityText)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !ph.isEmpty, trimmed == ph {
            return true
        }
        if let label = accessibleLabel.map(normalizeAccessibilityText)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !label.isEmpty, trimmed == label {
            return true
        }

        let normOrig = normalizeAccessibilityText(original).trimmingCharacters(in: .whitespacesAndNewlines)
        let origSegs = tokenizeSegments(Array(normOrig))
        let origContentCount = origSegs.filter { $0.kind != .separator }.count
        if origContentCount >= 4 {
            let candSegs = tokenizeSegments(Array(trimmed))
            let anchors = lcsAnchors(origSegs, candSegs)
            let unchangedContent = anchors.filter { origSegs[$0.0].kind != .separator }.count
            if unchangedContent == 0 {
                return true
            }
            if Double(unchangedContent) / Double(origContentCount) < 0.20
                && extractReplacements(original: normOrig, edited: trimmed).isEmpty {
                return true
            }
        }
        return false
    }

    /// Detects un-committed Chinese IME pinyin text (e.g. `shan'dian'shuo` or `shandianshuo` replacing `扇点硕`)
    /// so fast incremental triggers wait until the user picks Han characters or commits via Enter.
    public static func isLikelyIMEComposingCandidate(source: String, target: String) -> Bool {
        if hasPinyinApostropheBetweenASCII(target) && !source.contains("'") && !source.contains("’") {
            return true
        }
        guard isPureCJK(source), target == target.lowercased() else { return false }
        let isASCIILowerPinyinChars = !target.isEmpty && target.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 97 && v <= 122) || v == 32 || v == 39 || v == 0x2019
        }
        guard isASCIILowerPinyinChars else { return false }
        let pyS = toToneStrippedPinyin(source)
        let lettersT = asciiLettersOnly(target)
        guard !pyS.isEmpty, lettersT.count >= 2 else { return false }
        return pyS.hasPrefix(lettersT) || (lettersT.count >= 4 && normalizedSimilarity(pyS, lettersT) >= 0.72)
    }

    fileprivate static func hasPinyinApostropheBetweenASCII(_ text: String) -> Bool {
        let chars = Array(text)
        guard chars.count >= 3 else { return false }
        for i in 1..<(chars.count - 1) {
            let ch = chars[i]
            if (ch == "'" || ch == "’")
                && isASCIIWordChar(chars[i - 1])
                && isASCIIWordChar(chars[i + 1]) {
                return true
            }
        }
        return false
    }

    /// Extracts the region corresponding to `pastedText` from `value` using prefix/suffix anchors.
    /// Rejects single-side anchor losses when `value` no longer overlaps sufficiently with `pastedText`,
    /// preventing post-send placeholder text from overwriting buffered edits.
    public static func extractAnchoredRegion(
        from value: String,
        pastedText: String,
        prefixAnchor: String,
        suffixAnchor: String
    ) -> String? {
        extractAnchoredRegionRange(
            from: value,
            pastedText: pastedText,
            prefixAnchor: prefixAnchor,
            suffixAnchor: suffixAnchor
        ).map { String(value[$0]) }
    }

    public static func extractAnchoredRegionRange(
        from value: String,
        pastedText: String,
        prefixAnchor: String,
        suffixAnchor: String
    ) -> Range<String.Index>? {
        let hasPrefix = !prefixAnchor.isEmpty
        let hasSuffix = !suffixAnchor.isEmpty

        guard hasPrefix || hasSuffix else {
            return value.startIndex..<value.endIndex
        }

        let foundPre = hasPrefix ? value.range(of: prefixAnchor) : nil
        let searchStart = foundPre?.upperBound ?? value.startIndex
        let foundSuf = hasSuffix ? value[searchStart...].range(of: suffixAnchor, options: [.backwards]) : nil

        if hasPrefix && hasSuffix {
            if foundPre == nil && foundSuf == nil {
                return nil
            }
            if let pre = foundPre, let suf = foundSuf {
                return pre.upperBound <= suf.lowerBound ? pre.upperBound..<suf.lowerBound : nil
            }
            if let suf = foundSuf {
                let endIdx = suf.lowerBound
                let maxLen = pastedText.count + 48
                let startIdx = value.index(endIdx, offsetBy: -min(maxLen, value.distance(from: value.startIndex, to: endIdx)))
                return startIdx <= endIdx ? startIdx..<endIdx : nil
            }
            if let pre = foundPre {
                let startIdx = pre.upperBound
                let maxLen = pastedText.count + 48
                let remaining = value.distance(from: startIdx, to: value.endIndex)
                let endIdx = value.index(startIdx, offsetBy: min(maxLen, remaining))
                return startIdx <= endIdx ? startIdx..<endIdx : nil
            }
            return nil
        }

        if hasPrefix {
            if let pre = foundPre {
                return pre.upperBound..<value.endIndex
            }
            return hasSufficientContentOverlap(pastedText: pastedText, value: value) ? value.startIndex..<value.endIndex : nil
        }

        if let suf = foundSuf {
            return value.startIndex..<suf.lowerBound
        }
        return hasSufficientContentOverlap(pastedText: pastedText, value: value) ? value.startIndex..<value.endIndex : nil
    }

    private static func hasSufficientContentOverlap(pastedText: String, value: String) -> Bool {
        let normPaste = normalizeAccessibilityText(pastedText).trimmingCharacters(in: .whitespacesAndNewlines)
        let normValue = normalizeAccessibilityText(value).trimmingCharacters(in: .whitespacesAndNewlines)
        let pasteSegs = tokenizeSegments(Array(normPaste))
        let pasteContentCount = pasteSegs.filter { $0.kind != .separator }.count
        guard pasteContentCount > 0, !normValue.isEmpty else { return false }
        let valueSegs = tokenizeSegments(Array(normValue))
        let anchors = lcsAnchors(pasteSegs, valueSegs)
        let matchedContent = anchors.filter { pasteSegs[$0.0].kind != .separator }.count
        return Double(matchedContent) / Double(pasteContentCount) >= 0.35
    }

    // MARK: - Phonetic & Character Helpers

    private static func asciiLettersOnly(_ value: String) -> String {
        value.lowercased().filter { $0 >= "a" && $0 <= "z" }
    }

    private static func asciiAlnumOnly(_ value: String) -> String {
        value.lowercased().filter { ($0 >= "a" && $0 <= "z") || ($0 >= "0" && $0 <= "9") }
    }

    private static func sharedPrefixLength(_ a: String, _ b: String) -> Int {
        let aChars = Array(a)
        let bChars = Array(b)
        let limit = min(aChars.count, bChars.count)
        var i = 0
        while i < limit && aChars[i] == bChars[i] { i += 1 }
        return i
    }

    private static func sharedSuffixLength(_ a: String, _ b: String) -> Int {
        let aChars = Array(a)
        let bChars = Array(b)
        let limit = min(aChars.count, bChars.count)
        var i = 0
        while i < limit && aChars[aChars.count - 1 - i] == bChars[bChars.count - 1 - i] { i += 1 }
        return i
    }

    private static func englishSoundex(_ word: String) -> String {
        let upper = Array(word.uppercased())
        guard let first = upper.first else { return "" }

        func code(for ch: Character) -> Character? {
            switch ch {
            case "B", "F", "P", "V": return "1"
            case "C", "G", "J", "K", "Q", "S", "X", "Z": return "2"
            case "D", "T": return "3"
            case "L": return "4"
            case "M", "N": return "5"
            case "R": return "6"
            default: return nil
            }
        }

        var result: [Character] = [first]
        var prevCode = code(for: first)

        for ch in upper.dropFirst() {
            let c = code(for: ch)
            if let c = c, c != prevCode {
                result.append(c)
                if result.count == 4 { break }
            }
            if ch == "H" || ch == "W" {
                continue
            }
            prevCode = c
        }

        while result.count < 4 {
            result.append("0")
        }
        return String(result)
    }

    private static func foldPhonetic(_ value: String) -> String {
        var s = value.lowercased()
        let replacements: [(String, String)] = [
            ("ph", "f"), ("zh", "z"), ("ch", "c"), ("sh", "s"),
            ("ee", "i"), ("oo", "u"), ("k", "c"), ("q", "c"),
            ("j", "g"), ("x", "s")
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

    fileprivate static func isPureCJK(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return trimmed.allSatisfy(isHanChar)
    }

    fileprivate static func isHanChar(_ ch: Character) -> Bool {
        guard ch.unicodeScalars.count == 1, let v = ch.unicodeScalars.first?.value else { return false }
        return (v >= 0x4E00 && v <= 0x9FFF) || (v >= 0x3400 && v <= 0x4DBF)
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

private final class AXObserverBridge {
    weak var owner: PostPasteEditLearner?

    init(owner: PostPasteEditLearner) {
        self.owner = owner
    }
}

private let postPasteAXCallback: AXObserverCallback = { _, _, notification, refcon in
    guard let refcon = refcon else { return }
    let bridge = Unmanaged<AXObserverBridge>.fromOpaque(refcon).takeUnretainedValue()
    let notifName = notification as String
    Task { @MainActor in
        bridge.owner?.handleAXNotification(notifName)
    }
}

public struct ReplacementPair: Equatable, Sendable {
    public let source: String
    public let target: String

    public init(source: String, target: String) {
        self.source = source
        self.target = target
    }
}

public struct EditSampleInput: Sendable {
    public let editedRegion: String
    public let caretOffsetInRegion: Int?
    public let selectionLength: Int
    public let hasMarkedText: Bool
    public let cursorMovedExplicitly: Bool
    public let now: Date

    public init(
        editedRegion: String,
        caretOffsetInRegion: Int? = nil,
        selectionLength: Int = 0,
        hasMarkedText: Bool = false,
        cursorMovedExplicitly: Bool = false,
        now: Date = Date()
    ) {
        self.editedRegion = editedRegion
        self.caretOffsetInRegion = caretOffsetInRegion
        self.selectionLength = selectionLength
        self.hasMarkedText = hasMarkedText
        self.cursorMovedExplicitly = cursorMovedExplicitly
        self.now = now
    }
}

public struct IncrementalCommitDecision: Equatable, Sendable {
    public let allCommittedPairs: [ReplacementPair]
    public let newlyCommittedPairs: [ReplacementPair]
    public let supersededPrevious: Bool

    public init(
        allCommittedPairs: [ReplacementPair],
        newlyCommittedPairs: [ReplacementPair],
        supersededPrevious: Bool
    ) {
        self.allCommittedPairs = allCommittedPairs
        self.newlyCommittedPairs = newlyCommittedPairs
        self.supersededPrevious = supersededPrevious
    }
}

public enum IncrementalSampleOutcome: Equatable, Sendable {
    case noChange
    case commit(IncrementalCommitDecision)
    case abortAndRollback
}

/// Tracks individual edited hunks inside a pasted utterance so each word commits immediately when the user
/// moves to another word, moves the cursor/selection away, types boundary punctuation, or pauses briefly,
/// while supporting in-session supersession if a half-typed word is later finished and abort/rollback on major rewrites.
public final class PostPasteIncrementalTracker {
    public static let atomicIdleSettleDuration: TimeInterval = 0.6
    public static let phoneticIdleSettleDuration: TimeInterval = 1.2
    public static let generalIdleSettleDuration: TimeInterval = 1.8
    public static let cursorLeaveAntiGlitchDelay: TimeInterval = 0.15

    private static let boundaryPunctuation: Set<Character> = [
        "，", "。", "？", "！", "、", "；", "：", ",", ".", "?", "!", ";", ":"
    ]

    private struct TrackedHunk {
        var origRange: Range<Int>
        var editRange: Range<Int>
        var source: String
        var target: String
        var lastChangedAt: Date
        var appearedAtomically: Bool
        var committedTarget: String?
    }

    private let pastedText: String
    private var previousTrimmedRegion: String
    private var trackedHunks: [TrackedHunk] = []
    private var abortedAsRewrite = false
    private var hasEverCommitted = false

    public init(pastedText: String) {
        self.pastedText = pastedText
        self.previousTrimmedRegion = PostPasteEditDiff.normalizeAccessibilityText(pastedText)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func processSample(_ input: EditSampleInput) -> IncrementalCommitDecision? {
        if case .commit(let decision) = evaluateSample(input) {
            return decision
        }
        return nil
    }

    public func evaluateSample(_ input: EditSampleInput) -> IncrementalSampleOutcome {
        guard !abortedAsRewrite else { return .noChange }

        let normEdit = PostPasteEditDiff.normalizeAccessibilityText(input.editedRegion)
        let leadingTrimChars = normEdit.prefix(while: { $0.isWhitespace || $0.isNewline }).count
        let currTrimmed = normEdit.trimmingCharacters(in: .whitespacesAndNewlines)
        let adjCaret = input.caretOffsetInRegion.map { $0 - leadingTrimChars }

        if PostPasteEditDiff.isMajorSentenceRewrite(
            original: pastedText,
            edited: currTrimmed,
            previousEdited: previousTrimmedRegion
        ) {
            abortedAsRewrite = true
            trackedHunks.removeAll()
            previousTrimmedRegion = currTrimmed
            return hasEverCommitted ? .abortAndRollback : .noChange
        }

        let prevChars = Array(previousTrimmedRegion)
        let currChars = Array(currTrimmed)
        let textChangedInSample = (previousTrimmedRegion != currTrimmed)
        var firstDiffIdx: Int?
        var insertedCharAtDiff: Character?
        if textChangedInSample {
            let minCount = min(prevChars.count, currChars.count)
            var prefixLen = 0
            while prefixLen < minCount && prevChars[prefixLen] == currChars[prefixLen] {
                prefixLen += 1
            }
            firstDiffIdx = prefixLen
            if prefixLen < currChars.count {
                insertedCharAtDiff = currChars[prefixLen]
            }
        }
        previousTrimmedRegion = currTrimmed

        let detailed = PostPasteEditDiff.extractDetailedReplacements(original: pastedText, edited: currTrimmed)
        let changedIndices = reconcile(detailed: detailed, now: input.now)

        var newlyCommitted: [ReplacementPair] = []
        var anySuperseded = false

        for idx in trackedHunks.indices {
            let hunk = trackedHunks[idx]
            guard hunk.committedTarget != hunk.target else { continue }
            // Never commit a hunk that was actively edited in this exact sample.
            if changedIndices.contains(idx) { continue }

            let caretNearThisHunk: Bool
            if let c = adjCaret {
                let selEnd = c + max(0, input.selectionLength)
                let selectionOverlaps = (c < hunk.editRange.upperBound && selEnd > hunk.editRange.lowerBound)
                caretNearThisHunk = selectionOverlaps || (c >= hunk.editRange.lowerBound - 1 && c <= hunk.editRange.upperBound + 1)
            } else {
                caretNearThisHunk = true
            }

            // IME guard: hold while marked text overlaps this hunk or target still looks like raw pinyin.
            if input.hasMarkedText && caretNearThisHunk {
                continue
            }
            if PostPasteEditDiff.isLikelyIMEComposingCandidate(source: hunk.source, target: hunk.target) {
                continue
            }

            var ready = false

            // Trigger A: user edited another hunk or another non-adjacent span in the sentence (0ms).
            if !changedIndices.isEmpty {
                ready = true
            } else if textChangedInSample, let diffIdx = firstDiffIdx,
                      diffIdx < hunk.editRange.lowerBound - 1 || diffIdx >= hunk.editRange.upperBound + 1 {
                ready = true
            }

            // Trigger B: punctuation or script boundary typed immediately after this hunk (0ms).
            if !ready, textChangedInSample, let diffIdx = firstDiffIdx,
               diffIdx == hunk.editRange.upperBound, let inserted = insertedCharAtDiff {
                if Self.boundaryPunctuation.contains(inserted) {
                    ready = true
                } else if PostPasteEditDiff.isHanChar(inserted) {
                    ready = true
                }
            }

            // Trigger C: cursor/mouse moved outside this hunk.
            if !ready, let c = adjCaret {
                let selEnd = c + max(0, input.selectionLength)
                let selectionOverlaps = (c < hunk.editRange.upperBound && selEnd > hunk.editRange.lowerBound)
                if !selectionOverlaps {
                    if input.cursorMovedExplicitly && (c < hunk.editRange.lowerBound || c > hunk.editRange.upperBound) {
                        ready = true
                    } else if (c < hunk.editRange.lowerBound - 1 || c > hunk.editRange.upperBound + 1)
                        && input.now.timeIntervalSince(hunk.lastChangedAt) >= Self.cursorLeaveAntiGlitchDelay {
                        ready = true
                    }
                }
            }

            // Trigger D: short adaptive idle settle (0.6s atomic / 1.2s phonetic / 1.8s general).
            if !ready {
                let isImmediate = PostPasteEditDiff.shouldLearnImmediately(source: hunk.source, target: hunk.target)
                let threshold: TimeInterval
                if hunk.appearedAtomically && isImmediate {
                    threshold = Self.atomicIdleSettleDuration
                } else if isImmediate {
                    threshold = Self.phoneticIdleSettleDuration
                } else {
                    threshold = Self.generalIdleSettleDuration
                }
                if input.now.timeIntervalSince(hunk.lastChangedAt) >= threshold {
                    ready = true
                }
            }

            if ready {
                if hunk.committedTarget != nil {
                    anySuperseded = true
                }
                trackedHunks[idx].committedTarget = hunk.target
                newlyCommitted.append(ReplacementPair(source: hunk.source, target: hunk.target))
            }
        }

        guard !newlyCommitted.isEmpty else { return .noChange }
        hasEverCommitted = true
        let allCommitted = trackedHunks.compactMap { hunk -> ReplacementPair? in
            guard let target = hunk.committedTarget else { return nil }
            return ReplacementPair(source: hunk.source, target: target)
        }
        return .commit(IncrementalCommitDecision(
            allCommittedPairs: allCommitted,
            newlyCommittedPairs: newlyCommitted,
            supersededPrevious: anySuperseded
        ))
    }

    public func flushAll(editedRegion: String, now: Date = Date()) -> IncrementalCommitDecision? {
        guard !abortedAsRewrite else { return nil }
        let currTrimmed = PostPasteEditDiff.normalizeAccessibilityText(editedRegion)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !currTrimmed.isEmpty else { return nil }
        if PostPasteEditDiff.isMajorSentenceRewrite(original: pastedText, edited: currTrimmed) {
            abortedAsRewrite = true
            trackedHunks.removeAll()
            return nil
        }
        previousTrimmedRegion = currTrimmed

        let detailed = PostPasteEditDiff.extractDetailedReplacements(original: pastedText, edited: currTrimmed)
        _ = reconcile(detailed: detailed, now: now)

        var newlyCommitted: [ReplacementPair] = []
        var anySuperseded = false

        for idx in trackedHunks.indices {
            let hunk = trackedHunks[idx]
            guard hunk.committedTarget != hunk.target else { continue }
            if PostPasteEditDiff.hasPinyinApostropheBetweenASCII(hunk.target)
                && !hunk.source.contains("'") && !hunk.source.contains("’") {
                continue
            }
            if hunk.committedTarget != nil {
                anySuperseded = true
            }
            trackedHunks[idx].committedTarget = hunk.target
            newlyCommitted.append(ReplacementPair(source: hunk.source, target: hunk.target))
        }

        guard !newlyCommitted.isEmpty else { return nil }
        hasEverCommitted = true
        let allCommitted = trackedHunks.compactMap { hunk -> ReplacementPair? in
            guard let target = hunk.committedTarget else { return nil }
            return ReplacementPair(source: hunk.source, target: target)
        }
        return IncrementalCommitDecision(
            allCommittedPairs: allCommitted,
            newlyCommittedPairs: newlyCommitted,
            supersededPrevious: anySuperseded
        )
    }

    private func reconcile(detailed: [PostPasteEditDiff.ExtractedReplacement], now: Date) -> Set<Int> {
        var nextHunks: [TrackedHunk] = []
        var usedOldIndices = Set<Int>()
        var changedIndices = Set<Int>()

        for item in detailed {
            // Prefer exact origRange match, then overlapping origRange.
            let matchedOldIdx = trackedHunks.indices.first(where: { idx in
                !usedOldIndices.contains(idx) && trackedHunks[idx].origRange == item.origRange
            }) ?? trackedHunks.indices.first(where: { idx in
                !usedOldIndices.contains(idx) && trackedHunks[idx].origRange.overlaps(item.origRange)
            })

            if let oldIdx = matchedOldIdx {
                usedOldIndices.insert(oldIdx)
                var existing = trackedHunks[oldIdx]
                if existing.target != item.target || existing.source != item.source {
                    let grewAtomically = (item.target.count - existing.target.count >= 3)
                        || (PostPasteEditDiff.isPureCJK(item.target)
                            && !PostPasteEditDiff.isPureCJK(existing.target)
                            && item.target.count >= 2)
                    existing.source = item.source
                    existing.target = item.target
                    existing.origRange = item.origRange
                    existing.editRange = item.editRange
                    existing.lastChangedAt = now
                    existing.appearedAtomically = grewAtomically
                    changedIndices.insert(nextHunks.count)
                } else {
                    existing.origRange = item.origRange
                    existing.editRange = item.editRange
                }
                nextHunks.append(existing)
            } else {
                let atomic = (item.target.count >= 2 && PostPasteEditDiff.isPureCJK(item.target))
                    || item.target.count >= 3
                changedIndices.insert(nextHunks.count)
                nextHunks.append(TrackedHunk(
                    origRange: item.origRange,
                    editRange: item.editRange,
                    source: item.source,
                    target: item.target,
                    lastChangedAt: now,
                    appearedAtomically: atomic,
                    committedTarget: nil
                ))
            }
        }

        trackedHunks = nextHunks
        return changedIndices
    }
}

public struct PostPasteEditObservationResult: Sendable {
    public let sessionID: UUID
    public let pairs: [(source: String, target: String)]
    public let newlyCommittedPairs: [(source: String, target: String)]
    public let supersededPrevious: Bool
    public let rawASRAliases: [String: [String]]
    public let appliedHits: [DictionaryHit]
    public let appBundleID: String?
    public let appName: String?

    public init(
        sessionID: UUID = UUID(),
        pairs: [(source: String, target: String)],
        newlyCommittedPairs: [(source: String, target: String)] = [],
        supersededPrevious: Bool = false,
        rawASRAliases: [String: [String]] = [:],
        appliedHits: [DictionaryHit] = [],
        appBundleID: String? = nil,
        appName: String? = nil
    ) {
        self.sessionID = sessionID
        self.pairs = pairs
        self.newlyCommittedPairs = newlyCommittedPairs
        self.supersededPrevious = supersededPrevious
        self.rawASRAliases = rawASRAliases
        self.appliedHits = appliedHits
        self.appBundleID = appBundleID
        self.appName = appName
    }
}

@MainActor
public final class PostPasteEditLearner {
    private static let logger = Logger(subsystem: "com.dotsay.app", category: "EditLearner")
    private static let maxObservationDuration: TimeInterval = 60.0
    private static let pollInterval: TimeInterval = 0.25
    private static let typingSampleDelayNs: UInt64 = 50_000_000
    private static let cursorSampleDelayNs: UInt64 = 60_000_000
    private static let maxPastedLength = 2000

    private var startTask: Task<Void, Never>?
    private var commitCheckTask: Task<Void, Never>?
    private var typingSampleTask: Task<Void, Never>?
    private var cursorSampleTask: Task<Void, Never>?
    private var pollTimer: Timer?
    private var axObserver: AXObserver?
    private var axRunLoopSource: CFRunLoopSource?
    private var axBridge: AXObserverBridge?
    private var appDeactivateObserver: NSObjectProtocol?
    private var mouseClickMonitor: Any?

    private var sessionID = UUID()
    private var incrementalTracker: PostPasteIncrementalTracker?
    private var observationStartedAt: Date?
    private var targetPID: pid_t = 0
    private var targetBundleID: String?
    private var targetAppName: String?
    private var targetElement: AXUIElement?
    private var pastedText: String = ""
    private var rawASRText: String = ""
    private var appliedHits: [DictionaryHit] = []
    private var placeholderText: String?
    private var accessibleLabel: String?
    private var prefixAnchor: String = ""
    private var suffixAnchor: String = ""
    private var lastObservedRegion: String = ""
    private var lastNonEmptyEditedRegion: String = ""
    private var onObserved: ((PostPasteEditObservationResult) -> Void)?
    private var onRollbackSession: ((UUID) -> Void)?

    public init() {}

    deinit {
        startTask?.cancel()
        commitCheckTask?.cancel()
        typingSampleTask?.cancel()
        cursorSampleTask?.cancel()
        pollTimer?.invalidate()
        if let source = axRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        if let observer = appDeactivateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        if let monitor = mouseClickMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    public func cancel() {
        startTask?.cancel()
        startTask = nil
        commitCheckTask?.cancel()
        commitCheckTask = nil
        typingSampleTask?.cancel()
        typingSampleTask = nil
        cursorSampleTask?.cancel()
        cursorSampleTask = nil
        pollTimer?.invalidate()
        pollTimer = nil
        stopAXObserver()
        if let observer = appDeactivateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            appDeactivateObserver = nil
        }
        if let monitor = mouseClickMonitor {
            NSEvent.removeMonitor(monitor)
            mouseClickMonitor = nil
        }
        targetElement = nil
        targetBundleID = nil
        targetAppName = nil
        onObserved = nil
        onRollbackSession = nil
        incrementalTracker = nil
        observationStartedAt = nil
        lastObservedRegion = ""
        lastNonEmptyEditedRegion = ""
        pastedText = ""
        rawASRText = ""
        appliedHits = []
        placeholderText = nil
        accessibleLabel = nil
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
        flushPending(endSession: true)
    }

    public func beginObservation(
        pastedText: String,
        rawASRText: String = "",
        appliedHits: [DictionaryHit] = [],
        onRollbackSession: ((UUID) -> Void)? = nil,
        onObserved: @escaping (PostPasteEditObservationResult) -> Void
    ) {
        cancel()
        guard PermissionManager.accessibilityGranted else { return }
        let normalizedPaste = PostPasteEditDiff.normalizeAccessibilityText(pastedText)
        let trimmedPaste = normalizedPaste.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedPaste.count >= 2, trimmedPaste.count <= Self.maxPastedLength else { return }

        guard let frontApp = NSWorkspace.shared.frontmostApplication else { return }
        let pid = frontApp.processIdentifier
        if Self.shouldSkipObservation(
            bundleID: frontApp.bundleIdentifier,
            appName: frontApp.localizedName,
            windowTitle: AXTextReader.focusedWindowTitle(for: pid)
        ) {
            Self.logger.debug("Skipped sensitive/restricted app/window observation (pid=\(pid, privacy: .public))")
            return
        }
        AXTextReader.enableEnhancedAccessibilityIfNeeded(pid: pid)

        startTask = Task { @MainActor [weak self] in
            let retryDelaysNs: [UInt64] = [220_000_000, 320_000_000, 420_000_000]
            for (attempt, delayNs) in retryDelaysNs.enumerated() {
                try? await Task.sleep(nanoseconds: delayNs)
                guard let self = self, !Task.isCancelled else { return }
                guard let currentFront = NSWorkspace.shared.frontmostApplication,
                      currentFront.processIdentifier == pid else {
                    Self.logger.debug("Aborted: frontmost app changed (pid=\(pid, privacy: .public))")
                    return
                }
                if Self.shouldSkipObservation(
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
                var chosenText: String? = AXTextReader.readText(of: resolved).map(PostPasteEditDiff.normalizeAccessibilityText)
                var matchRange = chosenText.flatMap { text in
                    text.range(of: normalizedPaste, options: [.backwards])
                        ?? text.range(of: trimmedPaste, options: [.backwards])
                }

                if matchRange == nil && resolved !== rawFocused {
                    let rawText = AXTextReader.readText(of: rawFocused).map(PostPasteEditDiff.normalizeAccessibilityText)
                    if let rawMatch = rawText.flatMap({ text in
                        text.range(of: normalizedPaste, options: [.backwards])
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

                let rawLabel = AXTextReader.accessibleLabel(of: chosenElement)
                    .map(PostPasteEditDiff.normalizeAccessibilityText)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)

                self.sessionID = UUID()
                self.incrementalTracker = PostPasteIncrementalTracker(pastedText: matchedText)
                self.targetPID = pid
                self.targetBundleID = currentFront.bundleIdentifier
                self.targetAppName = currentFront.localizedName
                self.targetElement = chosenElement
                self.pastedText = matchedText
                self.rawASRText = rawASRText
                self.appliedHits = appliedHits
                self.placeholderText = AXTextReader.placeholderText(of: chosenElement).map(PostPasteEditDiff.normalizeAccessibilityText)
                self.accessibleLabel = (rawLabel != nil && !rawLabel!.isEmpty && rawLabel != matchedText && !initialValue.contains(rawLabel!))
                    ? rawLabel
                    : nil
                self.prefixAnchor = String(prefixSlice.suffix(20))
                self.suffixAnchor = String(suffixSlice.prefix(20))
                self.lastObservedRegion = matchedText
                self.lastNonEmptyEditedRegion = matchedText
                self.observationStartedAt = Date()
                self.onObserved = onObserved
                self.onRollbackSession = onRollbackSession

                self.startAXObserver(pid: pid, element: chosenElement)
                self.appDeactivateObserver = NSWorkspace.shared.notificationCenter.addObserver(
                    forName: NSWorkspace.didActivateApplicationNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self = self, self.observationStartedAt != nil else { return }
                        if NSWorkspace.shared.frontmostApplication?.processIdentifier != self.targetPID {
                            self.flushPending(endSession: false)
                        }
                    }
                }
                self.mouseClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.handleCursorNavigationActivity()
                    }
                }

                Self.logger.debug("Observing (pid=\(pid, privacy: .public) rawRole=\(rawRole, privacy: .public) resRole=\(resolvedRole, privacy: .public) len=\(matchedText.count, privacy: .public))")
                self.pollTimer = Timer.scheduledTimer(withTimeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.poll()
                    }
                }
                return
            }
        }
    }

    /// Debounces a quick AX read ~50ms after typing so fast edits followed immediately by punctuation,
    /// editing another word, Return, or app-switching are captured promptly.
    public func handleTypingActivity() {
        guard observationStartedAt != nil else { return }
        typingSampleTask?.cancel()
        typingSampleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.typingSampleDelayNs)
            guard let self = self, !Task.isCancelled, self.observationStartedAt != nil else { return }
            _ = self.sampleAndEvaluate(allowBackground: false, cursorMovedExplicitly: false)
        }
    }

    /// Debounces a quick AX read ~60ms after arrow/navigation keys, mouse clicks, or selection notifications
    /// so leaving an edited word commits it immediately.
    public func handleCursorNavigationActivity() {
        guard observationStartedAt != nil else { return }
        cursorSampleTask?.cancel()
        cursorSampleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.cursorSampleDelayNs)
            guard let self = self, !Task.isCancelled, self.observationStartedAt != nil else { return }
            _ = self.sampleAndEvaluate(allowBackground: false, cursorMovedExplicitly: true)
        }
    }

    /// Captures the edited text immediately before Return / Enter / Tab sends, clears, or leaves a field.
    public func handleReturnKeyPressed() {
        handleCommitKeyPressed()
    }

    public func handleCommitKeyPressed() {
        guard observationStartedAt != nil else { return }
        typingSampleTask?.cancel()
        typingSampleTask = nil
        cursorSampleTask?.cancel()
        cursorSampleTask = nil

        let stillPresent = sampleAndEvaluate(allowBackground: false, cursorMovedExplicitly: true)
        if !stillPresent {
            flushPending(endSession: true)
            return
        }

        commitCheckTask?.cancel()
        commitCheckTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard let self = self, !Task.isCancelled, self.observationStartedAt != nil else { return }

            let nowPresent = self.sampleAndEvaluate(allowBackground: true, cursorMovedExplicitly: true)
            if !nowPresent {
                self.flushPending(endSession: true)
                return
            }

            let sameApp = NSWorkspace.shared.frontmostApplication?.processIdentifier == self.targetPID
            if !sameApp {
                self.flushPending(endSession: false)
            } else if let focused = AXTextReader.focusedElement(for: self.targetPID),
                      let target = self.targetElement,
                      !CFEqual(focused, target),
                      !CFEqual(AXTextReader.resolveEditableContainer(from: focused), target) {
                self.flushPending(endSession: false)
            }
        }
    }

    fileprivate func handleAXNotification(_ notification: String) {
        guard observationStartedAt != nil else { return }
        if notification == (kAXValueChangedNotification as String) {
            poll()
        } else if notification == (kAXSelectedTextChangedNotification as String) {
            handleCursorNavigationActivity()
        } else if notification == (kAXApplicationDeactivatedNotification as String) {
            flushPending(endSession: false)
        } else if notification == (kAXFocusedUIElementChangedNotification as String) {
            // Brief grace wait so focus flicker doesn't kill valid edits prematurely.
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard let self = self, self.observationStartedAt != nil else { return }
                guard let frontApp = NSWorkspace.shared.frontmostApplication,
                      frontApp.processIdentifier == self.targetPID else {
                    self.flushPending(endSession: false)
                    return
                }
                if let focused = AXTextReader.focusedElement(for: self.targetPID),
                   let target = self.targetElement {
                    let resolved = AXTextReader.resolveEditableContainer(from: focused)
                    if !CFEqual(focused, target) && !CFEqual(resolved, target) {
                        self.flushPending(endSession: false)
                    }
                }
            }
        }
    }

    private func startAXObserver(pid: pid_t, element: AXUIElement) {
        stopAXObserver()
        var observer: AXObserver?
        guard AXObserverCreate(pid, postPasteAXCallback, &observer) == .success,
              let axObs = observer else {
            return
        }
        let bridge = AXObserverBridge(owner: self)
        let refcon = Unmanaged.passUnretained(bridge).toOpaque()
        let axApp = AXUIElementCreateApplication(pid)

        AXObserverAddNotification(axObs, element, kAXValueChangedNotification as CFString, refcon)
        AXObserverAddNotification(axObs, element, kAXSelectedTextChangedNotification as CFString, refcon)
        AXObserverAddNotification(axObs, axApp, kAXFocusedUIElementChangedNotification as CFString, refcon)
        AXObserverAddNotification(axObs, axApp, kAXApplicationDeactivatedNotification as CFString, refcon)

        let source = AXObserverGetRunLoopSource(axObs)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)

        self.axBridge = bridge
        self.axObserver = axObs
        self.axRunLoopSource = source
    }

    private func stopAXObserver() {
        if let source = axRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            axRunLoopSource = nil
        }
        if let obs = axObserver {
            if let el = targetElement {
                AXObserverRemoveNotification(obs, el, kAXValueChangedNotification as CFString)
                AXObserverRemoveNotification(obs, el, kAXSelectedTextChangedNotification as CFString)
            }
            if targetPID > 0 {
                let axApp = AXUIElementCreateApplication(targetPID)
                AXObserverRemoveNotification(obs, axApp, kAXFocusedUIElementChangedNotification as CFString)
                AXObserverRemoveNotification(obs, axApp, kAXApplicationDeactivatedNotification as CFString)
            }
            axObserver = nil
        }
        axBridge = nil
    }

    @discardableResult
    private func sampleAndEvaluate(allowBackground: Bool, cursorMovedExplicitly: Bool) -> Bool {
        if !allowBackground {
            guard let frontApp = NSWorkspace.shared.frontmostApplication,
                  frontApp.processIdentifier == targetPID else {
                return false
            }
            if Self.shouldSkipObservation(
                bundleID: frontApp.bundleIdentifier,
                appName: frontApp.localizedName,
                windowTitle: AXTextReader.focusedWindowTitle(for: targetPID)
            ) {
                cancel()
                return false
            }
        } else if AXTextReader.isAccessibilityRestrictedApp(bundleID: targetBundleID, appName: targetAppName) {
            return false
        }

        guard let element = targetElement,
              !AXTextReader.isSecureTextField(element),
              let rawValue = AXTextReader.readText(of: element) else {
            return false
        }

        let currentValue = PostPasteEditDiff.normalizeAccessibilityText(rawValue)
        if PostPasteEditDiff.isLikelyClearedOrPlaceholderReplacement(
            original: pastedText,
            candidate: currentValue,
            placeholder: placeholderText,
            accessibleLabel: accessibleLabel
        ) {
            return false
        }

        guard let regionRange = PostPasteEditDiff.extractAnchoredRegionRange(
            from: currentValue,
            pastedText: pastedText,
            prefixAnchor: prefixAnchor,
            suffixAnchor: suffixAnchor
        ) else {
            return false
        }

        let editedRegion = String(currentValue[regionRange])
        if PostPasteEditDiff.isLikelyClearedOrPlaceholderReplacement(
            original: pastedText,
            candidate: editedRegion,
            placeholder: placeholderText,
            accessibleLabel: accessibleLabel
        ) {
            return false
        }

        var caretOffsetInRegion: Int?
        var selectionLength = 0
        if let utf16Range = AXTextReader.selectedTextRange(of: element) {
            let totalUTF16 = currentValue.utf16.count
            let clampedLow = max(0, min(utf16Range.lowerBound, totalUTF16))
            let clampedHigh = max(clampedLow, min(utf16Range.upperBound, totalUTF16))
            let lowIdx = String.Index(utf16Offset: clampedLow, in: currentValue)
            let highIdx = String.Index(utf16Offset: clampedHigh, in: currentValue)
            caretOffsetInRegion = currentValue.distance(from: regionRange.lowerBound, to: lowIdx)
            selectionLength = currentValue.distance(from: lowIdx, to: highIdx)
        }
        let marked = AXTextReader.hasMarkedText(of: element)

        lastNonEmptyEditedRegion = editedRegion
        lastObservedRegion = editedRegion

        if let outcome = incrementalTracker?.evaluateSample(EditSampleInput(
            editedRegion: editedRegion,
            caretOffsetInRegion: caretOffsetInRegion,
            selectionLength: selectionLength,
            hasMarkedText: marked,
            cursorMovedExplicitly: cursorMovedExplicitly,
            now: Date()
        )) {
            switch outcome {
            case .noChange:
                break
            case .commit(let decision):
                emitDecision(decision, editedRegion: editedRegion)
            case .abortAndRollback:
                let sid = sessionID
                let rollback = onRollbackSession
                Self.logger.notice("Aborted major rewrite and rolled back session commits")
                cancel()
                rollback?(sid)
                return false
            }
        }
        return true
    }

    private func poll() {
        guard let startedAt = observationStartedAt,
              Date().timeIntervalSince(startedAt) <= Self.maxObservationDuration else {
            flushPending(endSession: true)
            return
        }

        guard let frontApp = NSWorkspace.shared.frontmostApplication,
              frontApp.processIdentifier == targetPID,
              targetElement != nil else {
            return
        }

        if Self.shouldSkipObservation(
            bundleID: frontApp.bundleIdentifier,
            appName: frontApp.localizedName,
            windowTitle: AXTextReader.focusedWindowTitle(for: targetPID)
        ) || (targetElement.map(AXTextReader.isSecureTextField) ?? false) {
            cancel()
            return
        }

        let stillPresent = sampleAndEvaluate(allowBackground: false, cursorMovedExplicitly: false)
        if !stillPresent && lastNonEmptyEditedRegion != pastedText {
            flushPending(endSession: true)
        }
    }

    private func flushPending(endSession: Bool) {
        if targetElement != nil {
            _ = sampleAndEvaluate(allowBackground: true, cursorMovedExplicitly: true)
        }

        let edited = lastNonEmptyEditedRegion
        let decision = (!pastedText.isEmpty && !edited.isEmpty && edited != pastedText)
            ? incrementalTracker?.flushAll(editedRegion: edited)
            : nil

        if let decision = decision {
            emitDecision(decision, editedRegion: edited)
        }

        if endSession {
            cancel()
        }
    }

    private func emitDecision(_ decision: IncrementalCommitDecision, editedRegion: String) {
        guard let callback = onObserved, !decision.allCommittedPairs.isEmpty else { return }

        let allPairs = decision.allCommittedPairs.map { (source: $0.source, target: $0.target) }
        let newPairs = decision.newlyCommittedPairs.map { (source: $0.source, target: $0.target) }

        var rawAliases: [String: [String]] = [:]
        if !rawASRText.isEmpty && rawASRText != pastedText {
            let rawPairs = PostPasteEditDiff.extractReplacements(original: rawASRText, edited: editedRegion)
            let learnedTargets = Set(allPairs.map { $0.target.lowercased() })
            for rawPair in rawPairs {
                let tKey = rawPair.target.lowercased()
                guard learnedTargets.contains(tKey) else { continue }
                let cleanedSrc = rawPair.source.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleanedSrc.isEmpty, cleanedSrc.count <= 24, cleanedSrc != rawPair.target else { continue }
                var list = rawAliases[tKey] ?? []
                if !list.contains(where: { $0.lowercased() == cleanedSrc.lowercased() }) {
                    list.append(cleanedSrc)
                    rawAliases[tKey] = list
                }
            }
        }

        Self.logger.notice("Committed \(newPairs.count, privacy: .public) edit replacement(s) (superseded=\(decision.supersededPrevious, privacy: .public))")
        callback(PostPasteEditObservationResult(
            sessionID: sessionID,
            pairs: allPairs,
            newlyCommittedPairs: newPairs,
            supersededPrevious: decision.supersededPrevious,
            rawASRAliases: rawAliases,
            appliedHits: appliedHits,
            appBundleID: targetBundleID,
            appName: targetAppName
        ))
    }
}
