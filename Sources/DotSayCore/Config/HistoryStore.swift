import Foundation
import Combine

public struct HistoryEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var createdAt: Date
    public var finalText: String
    public var rawASRText: String
    public var elapsedSeconds: Double?
    public var asrElapsedSeconds: Double?
    public var llmElapsedSeconds: Double?
    public var appName: String?
    public var asrModelName: String?
    public var llmModelName: String?
    public var copiedOnly: Bool

    public var hasAIChange: Bool {
        !rawASRText.isEmpty && rawASRText != finalText
    }

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        finalText: String,
        rawASRText: String = "",
        elapsedSeconds: Double? = nil,
        asrElapsedSeconds: Double? = nil,
        llmElapsedSeconds: Double? = nil,
        appName: String? = nil,
        asrModelName: String? = nil,
        llmModelName: String? = nil,
        copiedOnly: Bool = false
    ) {
        self.id = id
        self.createdAt = createdAt
        self.finalText = finalText
        self.rawASRText = rawASRText
        self.elapsedSeconds = elapsedSeconds
        self.asrElapsedSeconds = asrElapsedSeconds
        self.llmElapsedSeconds = llmElapsedSeconds
        self.appName = appName
        self.asrModelName = asrModelName
        self.llmModelName = llmModelName
        self.copiedOnly = copiedOnly
    }

    private enum CodingKeys: String, CodingKey {
        case id, createdAt, finalText, rawASRText, elapsedSeconds, asrElapsedSeconds, llmElapsedSeconds
        case appName, asrModelName, llmModelName, copiedOnly
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        self.finalText = try c.decodeIfPresent(String.self, forKey: .finalText) ?? ""
        self.rawASRText = try c.decodeIfPresent(String.self, forKey: .rawASRText) ?? ""
        self.elapsedSeconds = try c.decodeIfPresent(Double.self, forKey: .elapsedSeconds)
        self.asrElapsedSeconds = try c.decodeIfPresent(Double.self, forKey: .asrElapsedSeconds)
        self.llmElapsedSeconds = try c.decodeIfPresent(Double.self, forKey: .llmElapsedSeconds)
        self.appName = try c.decodeIfPresent(String.self, forKey: .appName)
        self.asrModelName = try c.decodeIfPresent(String.self, forKey: .asrModelName)
        self.llmModelName = try c.decodeIfPresent(String.self, forKey: .llmModelName)
        self.copiedOnly = try c.decodeIfPresent(Bool.self, forKey: .copiedOnly) ?? false
    }
}

@MainActor
public final class HistoryStore: ObservableObject {
    public static let maxEntries = 500

    @Published public private(set) var entries: [HistoryEntry]
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
        self.entries = Self.load(from: fileURL)
    }

    public func record(_ entry: HistoryEntry) {
        let trimmed = entry.finalText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        entries.insert(entry, at: 0)
        if entries.count > Self.maxEntries {
            entries = Array(entries.prefix(Self.maxEntries))
        }
        save()
    }

    public func updateFinalText(id: UUID, finalText: String) {
        let trimmed = finalText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return }
        guard entries[idx].finalText != trimmed else { return }
        entries[idx].finalText = trimmed
        save()
    }

    public func delete(id: UUID) {
        let before = entries.count
        entries.removeAll { $0.id == id }
        if entries.count != before {
            save()
        }
    }

    public func clear() {
        entries.removeAll()
        save()
    }

    private static func load(from url: URL) -> [HistoryEntry] {
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url) else {
            return []
        }

        let decoder = JSONDecoder()
        if let decoded = try? decoder.decode([HistoryEntry].self, from: data) {
            return Array(decoded.prefix(maxEntries))
        }

        // Backward-compatible migration from legacy [String] history.json
        if let legacyStrings = try? decoder.decode([String].self, from: data) {
            return legacyStrings
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .prefix(maxEntries)
                .map { HistoryEntry(finalText: $0, rawASRText: "") }
        }

        return []
    }

    private func save() {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted]
            let data = try encoder.encode(entries)
            try SecureFileWriter.writeAtomically(data, to: fileURL)
        } catch {
            NSLog("[DotSay] Failed to save history: %@", LogSanitizer.safeErrorSummary(error))
        }
    }
}
