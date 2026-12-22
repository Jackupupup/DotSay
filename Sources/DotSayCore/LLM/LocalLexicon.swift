import Foundation
import NaturalLanguage

/// On-device lexicon helper backed by macOS `NLEmbedding` (zero network access).
/// Used to distinguish genuine common words (stricter fuzzy threshold, per-app scoping)
/// from garbled/unknown spellings (slightly relaxed fuzzy threshold).
public enum LocalLexicon {
    private static let lock = NSLock()
    private static var loadedEnglish = false
    private static var englishEmbedding: NLEmbedding?
    private static var loadedChinese = false
    private static var chineseEmbedding: NLEmbedding?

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
