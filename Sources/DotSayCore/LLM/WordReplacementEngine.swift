import Foundation

public enum WordReplacementEngine {
    public static func apply(to text: String, rules: [WordReplacementRule]) -> String {
        guard !text.isEmpty, !rules.isEmpty else { return text }

        var seenLower = Set<String>()
        let activeRules = rules
            .compactMap { rule -> (source: String, target: String, lower: String)? in
                guard rule.enabled else { return nil }
                let src = rule.source.trimmingCharacters(in: .whitespacesAndNewlines)
                let dst = rule.target.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !src.isEmpty, src != dst else { return nil }
                let lower = src.lowercased()
                guard seenLower.insert(lower).inserted else { return nil }
                return (src, dst, lower)
            }
            .sorted { $0.source.count > $1.source.count }

        guard !activeRules.isEmpty else { return text }

        // Single-pass, longest-first, non-overlapping replacement prevents cascading
        // double-replacements (e.g. A→B followed by B→C rewriting A's output into C).
        var lookup: [String: String] = Dictionary(minimumCapacity: activeRules.count)
        var subPatterns: [String] = []
        subPatterns.reserveCapacity(activeRules.count)

        for rule in activeRules {
            lookup[rule.lower] = rule.target
            let escaped = NSRegularExpression.escapedPattern(for: rule.source)
            if isPureASCIIWord(rule.source) {
                subPatterns.append("(?<![A-Za-z0-9_])\(escaped)(?![A-Za-z0-9_])")
            } else {
                subPatterns.append(escaped)
            }
        }

        let combinedPattern = subPatterns.joined(separator: "|")
        guard let regex = try? NSRegularExpression(pattern: combinedPattern, options: [.caseInsensitive]) else {
            return text
        }

        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = regex.matches(in: text, options: [], range: fullRange)
        guard !matches.isEmpty else { return text }

        var output = ""
        output.reserveCapacity(text.count)
        var cursor = text.startIndex

        for match in matches {
            guard let swiftRange = Range(match.range, in: text), swiftRange.lowerBound >= cursor else {
                continue
            }
            output.append(contentsOf: text[cursor..<swiftRange.lowerBound])
            let matched = String(text[swiftRange])
            output.append(lookup[matched.lowercased()] ?? matched)
            cursor = swiftRange.upperBound
        }
        output.append(contentsOf: text[cursor..<text.endIndex])
        return output
    }

    private static func isPureASCIIWord(_ value: String) -> Bool {
        guard !value.isEmpty else { return false }
        for scalar in value.unicodeScalars {
            let v = scalar.value
            let isLetter = (v >= 65 && v <= 90) || (v >= 97 && v <= 122)
            let isDigit = v >= 48 && v <= 57
            let isExtra = v == 95 || v == 45 // _ or -
            if !isLetter && !isDigit && !isExtra {
                return false
            }
        }
        return true
    }
}
