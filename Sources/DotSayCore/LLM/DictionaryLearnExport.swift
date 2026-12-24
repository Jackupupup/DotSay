import Foundation

/// Exports the dictionary learning event log as a single CSV file.
public enum DictionaryLearnExport {
    public static let csvHeader = [
        "timestamp", "action", "source", "target", "session_id", "app_name", "app_bundle_id",
        "category", "approved", "safe_for_blind_replace", "promoted_to_vocabulary",
        "hit_kind", "entry_id", "count", "auto_learned", "note"
    ]

    public static func csv(_ events: [DictionaryLearnEvent]) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        var lines = [csvHeader.joined(separator: ",")]
        for e in events {
            let fields: [String] = [
                formatter.string(from: e.timestamp),
                e.action.rawValue,
                e.source ?? "",
                e.target ?? "",
                e.sessionID ?? "",
                e.appName ?? "",
                e.appBundleID ?? "",
                e.category ?? "",
                e.approved.map { $0 ? "true" : "false" } ?? "",
                e.safeForBlindReplace.map { $0 ? "true" : "false" } ?? "",
                e.promotedToVocabulary.map { $0 ? "true" : "false" } ?? "",
                e.hitKind ?? "",
                e.entryID ?? "",
                e.count.map(String.init) ?? "",
                e.autoLearned.map { $0 ? "true" : "false" } ?? "",
                e.note ?? ""
            ]
            lines.append(fields.map(csvEscape).joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Writes one CSV file. The file contains dictated text, so it is owner-readable only.
    public static func writeCSV(events: [DictionaryLearnEvent], to url: URL) throws {
        try Data(csv(events).utf8).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Quote per RFC 4180, and neutralise spreadsheet formula injection
    /// (cells starting with = + - @ are prefixed with an apostrophe).
    static func csvEscape(_ raw: String) -> String {
        var value = raw
        if let first = value.first, "=+-@\t\r".contains(first) {
            value = "'" + value
        }
        let needsQuoting = value.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" })
        guard needsQuoting else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
