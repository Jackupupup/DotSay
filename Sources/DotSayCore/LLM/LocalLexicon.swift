import Foundation
import NaturalLanguage

/// On-device lexicon helper backed by macOS `NLEmbedding` and `NLTokenizer` (zero network access).
/// Used to distinguish genuine common words (stricter fuzzy threshold, per-app scoping,
/// and protection against blind replacement) from garbled/unknown spellings.
public enum LocalLexicon {
    public static let highFrequencyChineseStopwords: Set<Character> = [
        "的", "地", "得", "了", "吗", "呢", "啊", "吧", "呀", "嘛",
        "这", "那", "个", "一", "不", "在", "是", "有", "和", "与",
        "把", "被", "给", "到", "从", "就", "都", "也", "还", "很",
        "要", "会", "能", "想", "去", "来", "看", "做", "找", "叫",
        "用", "我", "你", "他", "她", "它", "们"
    ]

    private static let lock = NSLock()
    private static var loadedEnglish = false
    private static var englishEmbedding: NLEmbedding?
    private static var loadedChinese = false
    private static var chineseEmbedding: NLEmbedding?
    private static let chineseTokenizer = NLTokenizer(unit: .word)

    public static func containsChineseStopword(_ text: String) -> Bool {
        text.contains(where: { highFrequencyChineseStopwords.contains($0) })
    }

    public static func isPureHan(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return trimmed.unicodeScalars.allSatisfy {
            ($0.value >= 0x4E00 && $0.value <= 0x9FFF) || ($0.value >= 0x3400 && $0.value <= 0x4DBF)
        }
    }

    public static func isLexicalChineseWord(_ rawWord: String) -> Bool {
        let trimmed = rawWord.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, isPureHan(trimmed) else { return false }
        if isKnownCommonWord(trimmed) {
            return true
        }
        lock.lock()
        defer { lock.unlock() }
        chineseTokenizer.string = trimmed
        var rangeCount = 0
        var spansWholeWord = false
        chineseTokenizer.enumerateTokens(in: trimmed.startIndex..<trimmed.endIndex) { range, _ in
            rangeCount += 1
            if range == trimmed.startIndex..<trimmed.endIndex {
                spansWholeWord = true
            }
            return rangeCount <= 1
        }
        chineseTokenizer.string = nil
        return rangeCount == 1 && spansWholeWord
    }

    public static func isCommonChineseWordPair(source: String, target: String) -> Bool {
        let s = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let t = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.count == 2, t.count == 2, isPureHan(s), isPureHan(t) else { return false }
        if containsChineseStopword(s) || containsChineseStopword(t) {
            return true
        }
        return isKnownCommonWord(s) && isLexicalChineseWord(t)
    }

    public static func isUnsafeForBlindChineseReplace(_ rawWord: String) -> Bool {
        let trimmed = rawWord.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 2, isPureHan(trimmed) else { return false }
        return isKnownCommonWord(trimmed) || containsChineseStopword(trimmed)
    }

    public static func isKnownCommonWord(_ rawWord: String) -> Bool {
        let trimmed = rawWord.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let hasASCII = trimmed.unicodeScalars.contains {
            ($0.value >= 65 && $0.value <= 90) || ($0.value >= 97 && $0.value <= 122)
        }
        let hasHan = trimmed.unicodeScalars.contains {
            ($0.value >= 0x4E00 && $0.value <= 0x9FFF) || ($0.value >= 0x3400 && $0.value <= 0x4DBF)
        }

        // Mixed CJK+ASCII tokens (e.g. fast-speech glitches like "到say") are never common dictionary words.
        if hasASCII && hasHan {
            return false
        }

        if hasASCII && trimmed.unicodeScalars.allSatisfy({
            ($0.value >= 65 && $0.value <= 90) || ($0.value >= 97 && $0.value <= 122)
        }) {
            return englishContains(trimmed.lowercased())
        }

        if hasHan && trimmed.count >= 2 && trimmed.unicodeScalars.allSatisfy({
            ($0.value >= 0x4E00 && $0.value <= 0x9FFF) || ($0.value >= 0x3400 && $0.value <= 0x4DBF)
        }) {
            return chineseContains(trimmed)
        }

        return false
    }

    private static func englishContains(_ lower: String) -> Bool {
        lock.lock()
        if !loadedEnglish {
            loadedEnglish = true
            englishEmbedding = NLEmbedding.wordEmbedding(for: .english)
        }
        let embedding = englishEmbedding
        lock.unlock()
        return embedding?.contains(lower) ?? false
    }

    private static func chineseContains(_ word: String) -> Bool {
        lock.lock()
        if !loadedChinese {
            loadedChinese = true
            chineseEmbedding = NLEmbedding.wordEmbedding(for: .simplifiedChinese)
        }
        let embedding = chineseEmbedding
        lock.unlock()
        return embedding?.contains(word) ?? false
    }
}
