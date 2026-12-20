import Foundation

public enum WordReplacementEngine {
    public static func apply(to text: String, rules: [WordReplacementRule]) -> String {
        guard !text.isEmpty, !rules.isEmpty else { return text }

        let activeRules = rules
            .compactMap { rule -> (source: String, target: String)? in
                guard rule.enabled else { return nil }
                let src = rule.source.trimmingCharacters(in: .whitespacesAndNewlines)
                let dst = rule.target.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !src.isEmpty, src != dst else { return nil }
                return (src, dst)
            }
            .sorted { $0.source.count > $1.source.count }

        guard !activeRules.isEmpty else { return text }

        var result = text
        for rule in activeRules {
            if isPureASCIIWord(rule.source) {
                let escapedPattern = NSRegularExpression.escapedPattern(for: rule.source)
                let pattern = "(?<![A-Za-z0-9_])\(escapedPattern)(?![A-Za-z0-9_])"
                if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                    let escapedTemplate = NSRegularExpression.escapedTemplate(for: rule.target)
                    let range = NSRange(result.startIndex..<result.endIndex, in: result)
                    result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: escapedTemplate)
                }
            } else {
                result = result.replacingOccurrences(of: rule.source, with: rule.target, options: [.caseInsensitive])
            }
        }
        return result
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
