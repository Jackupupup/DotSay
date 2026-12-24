import Foundation

/// Kinds of events recorded in the dictionary learning log.
/// The log is local-only (Application Support, 0600) and is used to quantify
/// how well auto-learning and dictionary hits perform.
public enum DictionaryLearnAction: String, Codable, Sendable, CaseIterable {
    /// AI judge verdict for one candidate pair (approved = worth learning as a personal term).
    case judged
    /// AI judge unavailable or unparseable; conservative offline fallback used.
    case judgeFallback
    /// Pair was auto-applied (promoted to vocabulary, or saved as a replacement rule).
    case learned
    /// Pair was observed but has not yet reached the repeat threshold.
    case deferred
    /// A dictionary hit was reverted by the user; learning for it was paused or self-healed.
    case reverted
    /// User tapped undo on an auto-learn toast (treated as rejection of the pair).
    case undone
    /// User tapped undo on a revert toast (the paused hit was restored).
    case revertRestored
    /// User clicked "记住" on a pending candidate.
    case promoted
    /// User clicked "忽略" on a pending candidate (treated as rejection).
    case dismissed
    /// User deleted a vocabulary entry or rule (rejection if it was auto-learned).
    case removed
    /// User added entries through quick-add.
    case manualAdd
    /// A dictionary entry/rule was applied to a dictation.
    case hit
}

public struct DictionaryLearnEvent: Codable, Sendable, Equatable {
    public var schema: Int
    public var timestamp: Date
    public var action: DictionaryLearnAction
    public var source: String?
    public var target: String?
    public var sessionID: String?
    public var appName: String?
    public var appBundleID: String?
    /// Judge category raw value (e.g. "personal_term").
    public var category: String?
    /// Judge verdict (approved) for `.judged`; promoted-to-vocabulary flag for `.learned`.
    public var approved: Bool?
    public var safeForBlindReplace: Bool?
    public var promotedToVocabulary: Bool?
    /// "vocabulary" or "replacement" for `.hit`.
    public var hitKind: String?
    public var entryID: String?
    public var count: Int?
    /// Whether the affected dictionary item was auto-learned (for `.removed`).
    public var autoLearned: Bool?
    public var note: String?

    public init(
        action: DictionaryLearnAction,
        timestamp: Date = Date(),
        source: String? = nil,
        target: String? = nil,
        sessionID: String? = nil,
        appName: String? = nil,
        appBundleID: String? = nil,
        category: String? = nil,
        approved: Bool? = nil,
        safeForBlindReplace: Bool? = nil,
        promotedToVocabulary: Bool? = nil,
        hitKind: String? = nil,
        entryID: String? = nil,
        count: Int? = nil,
        autoLearned: Bool? = nil,
        note: String? = nil
    ) {
        self.schema = 1
        self.timestamp = timestamp
        self.action = action
        self.source = source
        self.target = target
        self.sessionID = sessionID
        self.appName = appName
        self.appBundleID = appBundleID
        self.category = category
        self.approved = approved
        self.safeForBlindReplace = safeForBlindReplace
        self.promotedToVocabulary = promotedToVocabulary
        self.hitKind = hitKind
        self.entryID = entryID
        self.count = count
        self.autoLearned = autoLearned
        self.note = note
    }
}

/// Append-only JSONL log of dictionary learning events.
/// Writes are serialized on a private queue so callers on the main actor never block on disk I/O.
public final class DictionaryLearnEventLog: @unchecked Sendable {
    public static let shared = DictionaryLearnEventLog()

    public let fileURL: URL
    private let queue = DispatchQueue(label: "com.dotsay.dictionary-learn-log")

    public static var defaultFileURL: URL {
        ConfigStore.defaultFileURL
            .deletingLastPathComponent()
            .appendingPathComponent("dictionary-learn-events.jsonl", isDirectory: false)
    }

    public init(fileURL: URL = DictionaryLearnEventLog.defaultFileURL) {
        self.fileURL = fileURL
    }

    /// Queue an event for append. Returns immediately.
    public func record(_ event: DictionaryLearnEvent) {
        queue.async { [fileURL] in
            Self.append(event, to: fileURL)
        }
    }

    /// Read every well-formed event, in file order. Malformed lines are skipped.
    public func readAll() -> [DictionaryLearnEvent] {
        queue.sync {
            guard let data = try? Data(contentsOf: fileURL) else { return [] }
            let decoder = Self.makeDecoder()
            return data
                .split(separator: 0x0A)
                .compactMap { try? decoder.decode(DictionaryLearnEvent.self, from: Data($0)) }
        }
    }

    /// Block until all events queued so far have been written.
    public func flush() {
        queue.sync {}
    }

    // MARK: - Private

    private static func append(_ event: DictionaryLearnEvent, to url: URL) {
        guard var line = try? makeEncoder().encode(event) else { return }
        line.append(0x0A)

        let fm = FileManager.default
        do {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !fm.fileExists(atPath: url.path) {
                fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
        } catch {
            NSLog("[DotSay] DictionaryLearnEventLog append failed: %@", LogSanitizer.safeErrorSummary(error))
        }
    }

    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

// MARK: - Removal helpers (mirror the suppression rules in DictionaryAutoLearner)

extension DictionaryLearnEventLog {
    /// Records a deleted vocabulary entry. For auto-learned entries this is one rejection per alias,
    /// matching `DictionaryAutoLearner.deleteVocabularyEntry`.
    func recordRemoval(of entry: VocabularyEntry, now: Date = Date()) {
        guard entry.autoLearned, !entry.aliases.isEmpty else {
            record(DictionaryLearnEvent(
                action: .removed, timestamp: now,
                source: entry.word, target: entry.word,
                autoLearned: entry.autoLearned
            ))
            return
        }
        for alias in entry.aliases {
            record(DictionaryLearnEvent(
                action: .removed, timestamp: now,
                source: alias, target: entry.word,
                autoLearned: true
            ))
        }
    }

    /// Records a deleted replacement rule. Auto-learned rules are one rejection per source variant.
    func recordRemoval(of rule: WordReplacementRule, now: Date = Date()) {
        let sources = rule.autoLearned ? rule.sourceVariants : [rule.source]
        for source in sources {
            record(DictionaryLearnEvent(
                action: .removed, timestamp: now,
                source: source, target: rule.target,
                autoLearned: rule.autoLearned
            ))
        }
    }
}
