import Foundation

public struct PhoneticMatch: Equatable, Sendable {
    public let original: String
    public let target: String
    public let score: Double
    public let charRange: Range<Int>
    public let entryID: UUID?

    public init(original: String, target: String, score: Double, charRange: Range<Int>, entryID: UUID? = nil) {
        self.original = original
        self.target = target
        self.score = score
        self.charRange = charRange
        self.entryID = entryID
    }
}

public struct PhoneticCorrectionResult: Equatable, Sendable {
    public let text: String
    public let matches: [PhoneticMatch]

    public init(text: String, matches: [PhoneticMatch]) {
        self.text = text
        self.matches = matches
    }
}

public enum PhoneticHotwordEngine {
    public enum TokenLang: Equatable, Sendable {
        case zh
        case en
        case num
        case other
    }

    public struct PhoneticToken: Equatable, Sendable {
        public let value: String
        public let lang: TokenLang
        public let isWordStart: Bool
        public let isWordEnd: Bool
        public let isTone: Bool
        public let charStart: Int
        public let charEnd: Int
        public let precededByHardPunctuation: Bool

        public init(
            value: String,
            lang: TokenLang,
            isWordStart: Bool,
            isWordEnd: Bool,
            isTone: Bool,
            charStart: Int,
            charEnd: Int,
            precededByHardPunctuation: Bool = false
        ) {
            self.value = value
            self.lang = lang
            self.isWordStart = isWordStart
            self.isWordEnd = isWordEnd
            self.isTone = isTone
            self.charStart = charStart
            self.charEnd = charEnd
            self.precededByHardPunctuation = precededByHardPunctuation
        }
    }

    private static let hardPunctuationChars: Set<Character> = [
        "，", "。", "？", "！", "、", "；", "：", ",", ".", ";", ":", "?", "!", "\n", "\r"
    ]

    private struct PinyinSyllable: Sendable {
        let initial: String?
        let final: String
        let tone: String
    }

    private struct PatternSequence {
        let tokens: [PhoneticToken]
        let isSingleHanChar: Bool
        let isPureASCII: Bool
        let isShortSingleASCII: Bool
        let hasZh: Bool
        let hasEn: Bool
        let hasNum: Bool
    }

    private struct SemanticToken {
        let start: Int
        let end: Int
    }

    private struct CandidateMatch {
        let charStart: Int
        let charEnd: Int
        let score: Double
        let target: String
        let excludeContexts: [String]
        let entryID: UUID
    }

    private static let cacheLock = NSLock()
    private static var pinyinCache: [Character: PinyinSyllable] = [:]

    private static let multiCharInitials = ["zh", "ch", "sh"]
    private static let singleCharInitials: Set<Character> = [
        "b", "p", "m", "f", "d", "t", "n", "l",
        "g", "k", "h", "j", "q", "x", "r", "z", "c", "s", "y", "w"
    ]

    private static let similarPhonemePairs: Set<String> = {
        let groups: [(String, String)] = [
            // Front/back nasals
            ("an", "ang"), ("en", "eng"), ("in", "ing"), ("ian", "iang"), ("uan", "uang"),
            // Flat/retroflex sibilants
            ("z", "zh"), ("c", "ch"), ("s", "sh"),
            // Lateral/nasal & labial/glottal
            ("l", "n"), ("f", "h"),
            // Confusable finals
            ("ai", "ei"), ("o", "uo"), ("e", "ie"),
            // Voiced/voiceless stops
            ("p", "b"), ("t", "d"), ("k", "g")
        ]
        var set = Set<String>()
        for (a, b) in groups {
            set.insert("\(a)|\(b)")
            set.insert("\(b)|\(a)")
        }
        return set
    }()

    // MARK: - Public API

    public static func apply(
        to text: String,
        entries: [VocabularyEntry],
        threshold: Double = PhoneticSensitivity.balanced.threshold,
        lockedRanges: [Range<Int>] = [],
        blacklistWindow: Int = 5
    ) -> PhoneticCorrectionResult {
        guard !text.isEmpty, !entries.isEmpty else {
            return PhoneticCorrectionResult(text: text, matches: [])
        }

        let activeEntries = entries.filter { entry in
            entry.enabled
                && entry.phoneticEnabled
                && !entry.word.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !activeEntries.isEmpty else {
            return PhoneticCorrectionResult(text: text, matches: [])
        }

        let chars = Array(text)
        let inputTokens = tokenize(chars)
        guard !inputTokens.isEmpty else {
            return PhoneticCorrectionResult(text: text, matches: [])
        }

        let inputHasZh = inputTokens.contains { $0.lang == .zh }
        let inputHasEn = inputTokens.contains { $0.lang == .en }
        let inputHasNum = inputTokens.contains { $0.lang == .num }
        let semanticTokens = tokenizeSemanticWords(chars)

        var candidates: [CandidateMatch] = []

        for entry in activeEntries {
            let target = entry.word.trimmingCharacters(in: .whitespacesAndNewlines)
            let patterns = buildPatternSequences(for: entry, target: target)
            guard !patterns.isEmpty else { continue }

            for pattern in patterns {
                if pattern.isSingleHanChar { continue }
                if pattern.hasZh && !inputHasZh { continue }
                if pattern.hasEn && !inputHasEn { continue }
                if pattern.hasNum && !inputHasNum { continue }

                let effectiveThreshold = pattern.isShortSingleASCII ? 1.0 : threshold
                let rawHits = searchConstrained(
                    pattern: pattern,
                    inputTokens: inputTokens,
                    inputChars: chars,
                    threshold: effectiveThreshold
                )

                for hit in rawHits {
                    let range = hit.charStart..<hit.charEnd
                    if overlapsAny(range, lockedRanges) { continue }

                    let original = String(chars[hit.charStart..<hit.charEnd])
                    if original == target { continue }

                    if !entry.contextOnlyAliases.isEmpty {
                        let origLower = original.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        if entry.contextOnlyAliases.contains(where: {
                            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == origLower
                        }) {
                            continue
                        }
                    }

                    if !entry.excludeContexts.isEmpty && isBlacklisted(
                        chars: chars,
                        matchStart: hit.charStart,
                        matchEnd: hit.charEnd,
                        blacklist: entry.excludeContexts,
                        semanticTokens: semanticTokens,
                        window: blacklistWindow
                    ) {
                        continue
                    }

                    candidates.append(CandidateMatch(
                        charStart: hit.charStart,
                        charEnd: hit.charEnd,
                        score: hit.score,
                        target: target,
                        excludeContexts: entry.excludeContexts,
                        entryID: entry.id
                    ))
                }
            }
        }

        guard !candidates.isEmpty else {
            return PhoneticCorrectionResult(text: text, matches: [])
        }

        // Resolve conflicts: higher score first, then longer span, then earlier offset.
        candidates.sort { lhs, rhs in
            if abs(lhs.score - rhs.score) > 1e-6 {
                return lhs.score > rhs.score
            }
            let lhsLen = lhs.charEnd - lhs.charStart
            let rhsLen = rhs.charEnd - rhs.charStart
            if lhsLen != rhsLen {
                return lhsLen > rhsLen
            }
            return lhs.charStart < rhs.charStart
        }

        var accepted: [CandidateMatch] = []
        var occupied: [Range<Int>] = []
        for candidate in candidates {
            let range = candidate.charStart..<candidate.charEnd
            if overlapsAny(range, occupied) { continue }
            occupied.append(range)
            accepted.append(candidate)
        }

        accepted.sort { $0.charStart < $1.charStart }

        var output = ""
        output.reserveCapacity(text.count)
        var matchRecords: [PhoneticMatch] = []
        var cursor = 0

        for match in accepted {
            if match.charStart > cursor {
                output.append(contentsOf: chars[cursor..<match.charStart])
            }
            let original = String(chars[match.charStart..<match.charEnd])
            output.append(match.target)
            matchRecords.append(PhoneticMatch(
                original: original,
                target: match.target,
                score: match.score,
                charRange: match.charStart..<match.charEnd,
                entryID: match.entryID
            ))
            cursor = match.charEnd
        }
        if cursor < chars.count {
            output.append(contentsOf: chars[cursor..<chars.count])
        }

        return PhoneticCorrectionResult(text: output, matches: matchRecords)
    }

    /// Returns enabled vocabulary words that are exact or loose phonetic/fuzzy candidates in `text`.
    /// Used to prioritize the most relevant terms when injecting vocabulary hints into the LLM prompt.
    public static func candidateTerms(
        in text: String,
        entries: [VocabularyEntry],
        looseThreshold: Double = 0.65
    ) -> [String] {
        guard !text.isEmpty, !entries.isEmpty else { return [] }

        let activeEntries = entries.filter { entry in
            entry.enabled && !entry.word.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !activeEntries.isEmpty else { return [] }

        let chars = Array(text)
        let inputTokens = tokenize(chars)
        guard !inputTokens.isEmpty else { return [] }

        let inputHasZh = inputTokens.contains { $0.lang == .zh }
        let inputHasEn = inputTokens.contains { $0.lang == .en }
        let inputHasNum = inputTokens.contains { $0.lang == .num }
        let lowerText = text.lowercased()

        var scored: [(word: String, score: Double)] = []
        for entry in activeEntries {
            let word = entry.word.trimmingCharacters(in: .whitespacesAndNewlines)
            if lowerText.contains(word.lowercased()) {
                scored.append((word, 1.0))
                continue
            }
            let patterns = buildPatternSequences(for: entry, target: word)
            var bestScore = 0.0
            for pattern in patterns {
                if pattern.isSingleHanChar { continue }
                if pattern.hasZh && !inputHasZh { continue }
                if pattern.hasEn && !inputHasEn { continue }
                if pattern.hasNum && !inputHasNum { continue }

                let effThreshold = pattern.isShortSingleASCII ? 1.0 : looseThreshold
                let hits = searchConstrained(
                    pattern: pattern,
                    inputTokens: inputTokens,
                    inputChars: chars,
                    threshold: effThreshold
                )
                if let top = hits.first, top.score > bestScore {
                    bestScore = top.score
                }
            }
            if bestScore >= looseThreshold {
                scored.append((word, bestScore))
            }
        }

        scored.sort {
            if abs($0.score - $1.score) > 1e-6 { return $0.score > $1.score }
            return $0.word.count > $1.word.count
        }
        var seen = Set<String>()
        var result: [String] = []
        for item in scored {
            if seen.insert(item.word.lowercased()).inserted {
                result.append(item.word)
            }
        }
        return result
    }

    // MARK: - Pattern Building & Tokenization

    private static func buildPatternSequences(for entry: VocabularyEntry, target: String) -> [PatternSequence] {
        var rawTexts: [String] = [target]
        for alias in entry.aliases {
            let trimmed = alias.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                rawTexts.append(trimmed)
            }
        }

        var sequences: [PatternSequence] = []
        var seenSignatures = Set<String>()

        func appendSequence(_ tokens: [PhoneticToken], raw: String) {
            guard !tokens.isEmpty else { return }
            let sig = tokens.map { "\($0.lang):\($0.value)" }.joined(separator: "\u{1F}")
            guard seenSignatures.insert(sig).inserted else { return }

            let hanCount = raw.filter(isHanChar).count
            let isSingleHan = (hanCount == 1) && tokens.allSatisfy { $0.lang == .zh }
            let isPureASCII = tokens.allSatisfy { $0.lang == .en || $0.lang == .num }
            let isShortSingleASCII = tokens.count == 1 && tokens[0].lang == .en && tokens[0].value.count < 4

            sequences.append(PatternSequence(
                tokens: tokens,
                isSingleHanChar: isSingleHan,
                isPureASCII: isPureASCII,
                isShortSingleASCII: isShortSingleASCII,
                hasZh: tokens.contains { $0.lang == .zh },
                hasEn: tokens.contains { $0.lang == .en },
                hasNum: tokens.contains { $0.lang == .num }
            ))
        }

        for raw in rawTexts {
            let tokens = tokenize(Array(raw))
            appendSequence(tokens, raw: raw)

            // For camelCase or multi-word pure-ASCII terms (e.g. "DotSay", "PyTorch"),
            // also allow matching their concatenated form ("dotsay", "pytorch").
            if tokens.count >= 2 && tokens.count <= 4 && tokens.allSatisfy({ $0.lang == .en }) {
                let joined = tokens.map(\.value).joined()
                let joinedToken = PhoneticToken(
                    value: joined,
                    lang: .en,
                    isWordStart: true,
                    isWordEnd: true,
                    isTone: false,
                    charStart: 0,
                    charEnd: raw.count
                )
                appendSequence([joinedToken], raw: joined)
            }
        }

        return sequences
    }

    public static func tokenize(_ text: String) -> [PhoneticToken] {
        tokenize(Array(text))
    }

    private static func tokenize(_ chars: [Character]) -> [PhoneticToken] {
        var tokens: [PhoneticToken] = []
        var i = 0
        let count = chars.count
        var sawHardPunct = false

        while i < count {
            let ch = chars[i]

            if isHanChar(ch) {
                let syllable = chineseSyllable(for: ch)
                let hardFlag = sawHardPunct
                sawHardPunct = false
                if let initial = syllable.initial {
                    tokens.append(PhoneticToken(
                        value: initial,
                        lang: .zh,
                        isWordStart: true,
                        isWordEnd: false,
                        isTone: false,
                        charStart: i,
                        charEnd: i + 1,
                        precededByHardPunctuation: hardFlag
                    ))
                    tokens.append(PhoneticToken(
                        value: syllable.final,
                        lang: .zh,
                        isWordStart: false,
                        isWordEnd: false,
                        isTone: false,
                        charStart: i,
                        charEnd: i + 1
                    ))
                } else {
                    tokens.append(PhoneticToken(
                        value: syllable.final,
                        lang: .zh,
                        isWordStart: true,
                        isWordEnd: false,
                        isTone: false,
                        charStart: i,
                        charEnd: i + 1,
                        precededByHardPunctuation: hardFlag
                    ))
                }
                tokens.append(PhoneticToken(
                    value: syllable.tone,
                    lang: .zh,
                    isWordStart: false,
                    isWordEnd: true,
                    isTone: true,
                    charStart: i,
                    charEnd: i + 1
                ))
                i += 1
            } else if isASCIILetter(ch) {
                let hardFlag = sawHardPunct
                sawHardPunct = false
                let start = i
                var end = i + 1
                while end < count && isASCIILetter(chars[end]) {
                    let prev = chars[end - 1]
                    let curr = chars[end]
                    // Split camelCase: lowercase -> Uppercase
                    if isASCIILower(prev) && isASCIIUpper(curr) {
                        break
                    }
                    // Split acronym boundary: HTTPServer -> HTTP | Server
                    if isASCIIUpper(prev) && isASCIIUpper(curr),
                       end + 1 < count && isASCIILower(chars[end + 1]) {
                        break
                    }
                    end += 1
                }
                let word = String(chars[start..<end]).lowercased()
                tokens.append(PhoneticToken(
                    value: word,
                    lang: .en,
                    isWordStart: true,
                    isWordEnd: true,
                    isTone: false,
                    charStart: start,
                    charEnd: end,
                    precededByHardPunctuation: hardFlag
                ))
                i = end
            } else if isASCIIDigit(ch) {
                let hardFlag = sawHardPunct
                sawHardPunct = false
                let start = i
                var end = i + 1
                while end < count && isASCIIDigit(chars[end]) {
                    end += 1
                }
                let num = String(chars[start..<end])
                tokens.append(PhoneticToken(
                    value: num,
                    lang: .num,
                    isWordStart: true,
                    isWordEnd: true,
                    isTone: false,
                    charStart: start,
                    charEnd: end,
                    precededByHardPunctuation: hardFlag
                ))
                i = end
            } else {
                if hardPunctuationChars.contains(ch) {
                    sawHardPunct = true
                }
                i += 1
            }
        }

        return tokens
    }

    private static func chineseSyllable(for ch: Character) -> PinyinSyllable {
        cacheLock.lock()
        if let cached = pinyinCache[ch] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let mutable = NSMutableString(string: String(ch))
        CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
        let nfd = (mutable as String).decomposedStringWithCanonicalMapping

        var letters: [Character] = []
        var tone = "5"
        for scalar in nfd.unicodeScalars {
            switch scalar.value {
            case 0x0304:
                tone = "1"
            case 0x0301:
                tone = "2"
            case 0x030C:
                tone = "3"
            case 0x0300:
                tone = "4"
            case 0x0308:
                if letters.last == "u" {
                    letters[letters.count - 1] = "v"
                }
            default:
                if (scalar.value >= 65 && scalar.value <= 90) || (scalar.value >= 97 && scalar.value <= 122) {
                    let lower = String(scalar).lowercased()
                    if let c = lower.first {
                        letters.append(c)
                    }
                }
            }
        }

        let clean = String(letters)
        let syllable: PinyinSyllable
        if clean.isEmpty {
            syllable = PinyinSyllable(initial: nil, final: String(ch), tone: "5")
        } else {
            var matchedInitial: String?
            for prefix in multiCharInitials where clean.hasPrefix(prefix) {
                matchedInitial = prefix
                break
            }
            if matchedInitial == nil, let first = clean.first, singleCharInitials.contains(first) {
                matchedInitial = String(first)
            }
            if let initStr = matchedInitial {
                let remainder = String(clean.dropFirst(initStr.count))
                if remainder.isEmpty {
                    syllable = PinyinSyllable(initial: nil, final: clean, tone: tone)
                } else {
                    syllable = PinyinSyllable(initial: initStr, final: remainder, tone: tone)
                }
            } else {
                syllable = PinyinSyllable(initial: nil, final: clean, tone: tone)
            }
        }

        cacheLock.lock()
        pinyinCache[ch] = syllable
        cacheLock.unlock()
        return syllable
    }

    // MARK: - Constrained Phonetic Subsequence DP

    private static func searchConstrained(
        pattern: PatternSequence,
        inputTokens: [PhoneticToken],
        inputChars: [Character],
        threshold: Double
    ) -> [(score: Double, charStart: Int, charEnd: Int)] {
        let hw = pattern.tokens
        let n = hw.count
        let m = inputTokens.count
        guard n > 0, m > 0 else { return [] }

        // Use a small relaxed slack during DP so unknown/garbled spellings can benefit from LocalLexicon tiering.
        let dpFloor = pattern.isShortSingleASCII ? 1.0 : max(0.78, threshold - 0.04)
        let maxAllowedDist = Double(n) * (1.0 - dpFloor) + 1e-9
        let stride = m + 1
        var dp = Array(repeating: Double.infinity, count: (n + 1) * stride)
        var startIdx = Array(repeating: 0, count: (n + 1) * stride)

        for j in 0...m {
            if j == 0 || (j < m && inputTokens[j].isWordStart) {
                dp[j] = 0.0
                startIdx[j] = j
            }
        }

        for i in 1...n {
            let h = hw[i - 1]
            let row = i * stride
            let prevRow = (i - 1) * stride
            var rowMin = Double.infinity

            for j in 1...m {
                let inp = inputTokens[j - 1]
                let cost = tokenCost(h, inp)

                let matchDist = dp[prevRow + j - 1] + cost
                let delDist = dp[prevRow + j] + 1.0
                let insDist = dp[row + j - 1] + 1.0

                let best: Double
                let origin: Int
                if matchDist <= delDist && matchDist <= insDist {
                    best = matchDist
                    origin = startIdx[prevRow + j - 1]
                } else if delDist <= insDist {
                    best = delDist
                    origin = startIdx[prevRow + j]
                } else {
                    best = insDist
                    origin = startIdx[row + j - 1]
                }
                dp[row + j] = best
                startIdx[row + j] = origin
                if best < rowMin {
                    rowMin = best
                }
            }

            if rowMin > maxAllowedDist {
                return []
            }
        }

        var results: [(score: Double, charStart: Int, charEnd: Int)] = []
        let lastRow = n * stride

        for j in 1...m {
            guard inputTokens[j - 1].isWordEnd else { continue }
            let dist = dp[lastRow + j]
            guard dist <= maxAllowedDist else { continue }

            let s = startIdx[lastRow + j]
            guard s < j else { continue }

            // Block multi-token matches from crossing hard clause/sentence punctuation (e.g. "Charge B, che").
            if j - s > 1 && inputTokens[(s + 1)..<j].contains(where: { $0.precededByHardPunctuation }) {
                continue
            }

            let charStart = inputTokens[s].charStart
            let charEnd = inputTokens[j - 1].charEnd
            guard charStart < charEnd else { continue }

            let score = max(0.0, 1.0 - dist / Double(n))
            guard score >= dpFloor - 1e-9 else { continue }

            // Local lexicon evidence tiering (only for fuzzy matches; exact 1.0 matches always pass):
            // block 2-char common/stopword Chinese strings from blind fuzzy overwrite,
            // tighten for other genuine common words, and relax slightly for garbled/unknown spellings.
            if score < 0.9999 {
                let original = String(inputChars[charStart..<charEnd])
                if LocalLexicon.isUnsafeForBlindChineseReplace(original) {
                    continue
                }
                let requiredScore: Double
                if LocalLexicon.isKnownCommonWord(original) {
                    requiredScore = min(0.98, threshold + 0.10)
                } else if !pattern.isShortSingleASCII
                    && (!original.allSatisfy(isHanChar) && original.count >= 4 || original.filter(isHanChar).count >= 3) {
                    requiredScore = dpFloor
                } else {
                    requiredScore = threshold
                }
                guard score >= requiredScore - 1e-9 else { continue }
            }

            // Anti-false-positive boundary guard for pure-ASCII patterns (e.g. prevent "API" matching inside "rapidapi").
            if pattern.isPureASCII {
                if charStart > 0 && isASCIIWordChar(inputChars[charStart - 1]) {
                    continue
                }
                if charEnd < inputChars.count && isASCIIWordChar(inputChars[charEnd]) {
                    continue
                }
            }

            // Anti-false-positive length guard for single-token ASCII fuzzy matches.
            if n == 1 && hw[0].lang == .en && !pattern.isShortSingleASCII {
                guard j - s == 1 else { continue }
                let inpToken = inputTokens[s]
                guard inpToken.lang == .en, inpToken.value.count >= 3 else { continue }
                let pLen = hw[0].value.count
                let iLen = inpToken.value.count
                let maxDiff = max(2, max(pLen, iLen) / 4)
                guard abs(pLen - iLen) <= maxDiff else { continue }
            }

            results.append((score, charStart, charEnd))
        }

        results.sort {
            if abs($0.score - $1.score) > 1e-6 { return $0.score > $1.score }
            return ($0.charEnd - $0.charStart) > ($1.charEnd - $1.charStart)
        }
        return results
    }

    private static func tokenCost(_ a: PhoneticToken, _ b: PhoneticToken) -> Double {
        if a.lang != b.lang { return 1.0 }
        if a.value == b.value { return 0.0 }

        switch a.lang {
        case .zh:
            if a.isTone && b.isTone { return 0.25 }
            if a.isTone || b.isTone { return 1.0 }
            if similarPhonemePairs.contains("\(a.value)|\(b.value)") { return 0.45 }
            return 1.0

        case .en:
            let lenA = a.value.count
            let lenB = b.value.count
            let maxLen = max(lenA, lenB)
            guard maxLen > 0 else { return 0.0 }

            let maxDiff = max(2, Int(ceil(Double(maxLen) * 0.30)))
            if abs(lenA - lenB) > maxDiff {
                return 1.0
            }

            let aChars = Array(a.value)
            let bChars = Array(b.value)
            let levRatio = Double(levenshtein(aChars, bChars)) / Double(maxLen)
            let lcsDist = 1.0 - Double(lcsLength(aChars, bChars)) / Double(maxLen)
            let baseCost = 0.6 * levRatio + 0.4 * lcsDist

            if lenA >= 4 && lenB >= 4
                && isPureASCIILetters(a.value)
                && isPureASCIILetters(b.value)
                && levRatio <= 0.55
                && soundex(a.value) == soundex(b.value) {
                return baseCost * 0.45
            }
            return baseCost

        case .num, .other:
            return 1.0
        }
    }

    // MARK: - String Distance & Soundex

    private static func levenshtein(_ a: [Character], _ b: [Character]) -> Int {
        let m = a.count
        let n = b.count
        if m == 0 { return n }
        if n == 0 { return m }

        var prev = Array(0...n)
        var curr = Array(repeating: 0, count: n + 1)

        for i in 1...m {
            curr[0] = i
            let ai = a[i - 1]
            for j in 1...n {
                let cost = ai == b[j - 1] ? 0 : 1
                curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
            }
            swap(&prev, &curr)
        }
        return prev[n]
    }

    private static func lcsLength(_ a: [Character], _ b: [Character]) -> Int {
        let m = a.count
        let n = b.count
        if m == 0 || n == 0 { return 0 }

        var prev = Array(repeating: 0, count: n + 1)
        var curr = Array(repeating: 0, count: n + 1)

        for i in 1...m {
            let ai = a[i - 1]
            for j in 1...n {
                if ai == b[j - 1] {
                    curr[j] = prev[j - 1] + 1
                } else {
                    curr[j] = max(prev[j], curr[j - 1])
                }
            }
            swap(&prev, &curr)
        }
        return prev[n]
    }

    private static func soundex(_ word: String) -> String {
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

    // MARK: - Neighbor Blacklist & Range Helpers

    private static func tokenizeSemanticWords(_ chars: [Character]) -> [SemanticToken] {
        var tokens: [SemanticToken] = []
        var i = 0
        let count = chars.count
        while i < count {
            let ch = chars[i]
            if isHanChar(ch) {
                tokens.append(SemanticToken(start: i, end: i + 1))
                i += 1
            } else if isASCIILetter(ch) {
                let start = i
                var end = i + 1
                while end < count && isASCIILetter(chars[end]) { end += 1 }
                tokens.append(SemanticToken(start: start, end: end))
                i = end
            } else if isASCIIDigit(ch) {
                let start = i
                var end = i + 1
                while end < count && isASCIIDigit(chars[end]) { end += 1 }
                tokens.append(SemanticToken(start: start, end: end))
                i = end
            } else {
                i += 1
            }
        }
        return tokens
    }

    public static func isBlacklistedContext(
        in text: String,
        charRange: Range<Int>,
        blacklist: [String],
        window: Int = 5
    ) -> Bool {
        guard !blacklist.isEmpty else { return false }
        let chars = Array(text)
        let semanticTokens = tokenizeSemanticWords(chars)
        return isBlacklisted(
            chars: chars,
            matchStart: max(0, min(charRange.lowerBound, chars.count)),
            matchEnd: max(0, min(charRange.upperBound, chars.count)),
            blacklist: blacklist,
            semanticTokens: semanticTokens,
            window: window
        )
    }

    private static func isBlacklisted(
        chars: [Character],
        matchStart: Int,
        matchEnd: Int,
        blacklist: [String],
        semanticTokens: [SemanticToken],
        window: Int
    ) -> Bool {
        let activeBlacklist = blacklist
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        guard !activeBlacklist.isEmpty else { return false }

        var overlapped: [Int] = []
        for (idx, token) in semanticTokens.enumerated() {
            if !(token.end <= matchStart || token.start >= matchEnd) {
                overlapped.append(idx)
            }
        }

        let winStart: Int
        let winEnd: Int
        if let firstIdx = overlapped.first, let lastIdx = overlapped.last {
            let lowToken = max(0, firstIdx - window)
            let highToken = min(semanticTokens.count - 1, lastIdx + window)
            winStart = min(matchStart, semanticTokens[lowToken].start)
            winEnd = max(matchEnd, semanticTokens[highToken].end)
        } else {
            winStart = max(0, matchStart - window)
            winEnd = min(chars.count, matchEnd + window)
        }

        let contextSlice = String(chars[winStart..<winEnd]).lowercased()
        return activeBlacklist.contains { contextSlice.contains($0) }
    }

    private static func overlapsAny(_ range: Range<Int>, _ ranges: [Range<Int>]) -> Bool {
        ranges.contains { $0.overlaps(range) }
    }

    // MARK: - Character Classification

    private static func isHanChar(_ ch: Character) -> Bool {
        guard ch.unicodeScalars.count == 1, let v = ch.unicodeScalars.first?.value else { return false }
        return (v >= 0x4E00 && v <= 0x9FFF) || (v >= 0x3400 && v <= 0x4DBF)
    }

    private static func isASCIILetter(_ ch: Character) -> Bool {
        isASCIILower(ch) || isASCIIUpper(ch)
    }

    private static func isASCIILower(_ ch: Character) -> Bool {
        guard ch.unicodeScalars.count == 1, let v = ch.unicodeScalars.first?.value else { return false }
        return v >= 97 && v <= 122
    }

    private static func isASCIIUpper(_ ch: Character) -> Bool {
        guard ch.unicodeScalars.count == 1, let v = ch.unicodeScalars.first?.value else { return false }
        return v >= 65 && v <= 90
    }

    private static func isASCIIDigit(_ ch: Character) -> Bool {
        guard ch.unicodeScalars.count == 1, let v = ch.unicodeScalars.first?.value else { return false }
        return v >= 48 && v <= 57
    }

    private static func isASCIIWordChar(_ ch: Character) -> Bool {
        isASCIILetter(ch) || isASCIIDigit(ch) || ch == "_"
    }

    private static func isPureASCIILetters(_ value: String) -> Bool {
        !value.isEmpty && value.unicodeScalars.allSatisfy {
            ($0.value >= 65 && $0.value <= 90) || ($0.value >= 97 && $0.value <= 122)
        }
    }
}
