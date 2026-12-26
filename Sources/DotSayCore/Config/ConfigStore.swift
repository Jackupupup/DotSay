import Foundation

public final class ConfigStore: ObservableObject {
    public let fileURL: URL

    @Published public var config: AppConfig

    public static var defaultFileURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("DotSay", isDirectory: true)
            .appendingPathComponent("config.json", isDirectory: false)
    }

    public init(fileURL: URL = ConfigStore.defaultFileURL) {
        self.fileURL = fileURL
        if let data = try? Data(contentsOf: fileURL), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let version = object["version"] as? Int, version < 4 {
            let backup = fileURL.deletingLastPathComponent().appendingPathComponent("config.v3.bak.json")
            try? SecureFileWriter.writeAtomically(data, to: backup)
        }
        self.config = ConfigStore.loadFromDisk(at: fileURL) ?? AppConfig()
        let rawObject = (try? Data(contentsOf: fileURL)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let pipelineObject = rawObject?["llmPipeline"] as? [String: Any]
        let currentHotwords = pipelineObject?["hotwords"] as? [String: Any]
        let currentEntries = currentHotwords?["entries"] as? [[String: Any]] ?? []
        if currentEntries.isEmpty && !config.llmPipeline.hotwordsMigrationCompleted {
            let backupURL = fileURL.deletingLastPathComponent().appendingPathComponent("config.v3.bak.json")
            let backupObject = (try? Data(contentsOf: backupURL)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let legacyDictionary = (rawObject?["dictionary"] as? [String: Any]) ?? (backupObject?["dictionary"] as? [String: Any])
            let vocabulary = (legacyDictionary?["vocabulary"] as? [[String: Any]]) ?? []
            let migratedEntries = vocabulary.compactMap { item -> [String: Any]? in
                let word = (item["word"] as? String) ?? (item["correct"] as? String) ?? (item["term"] as? String) ?? (item["value"] as? String) ?? ""
                guard !word.isEmpty else { return nil }
                let aliases = (item["aliases"] as? [String]) ?? []
                return ["id": UUID().uuidString.lowercased(), "word": word, "aliases": aliases]
            }
            if !migratedEntries.isEmpty {
                let table = HotwordTable(entries: migratedEntries.compactMap { item in
                    guard let word = item["word"] as? String else { return nil }
                    return HotwordEntry(word: word, aliases: item["aliases"] as? [String] ?? [])
                })
                config.hotwords = table
                config.llmPipeline.hotwords = table
            }
            config.llmPipeline.hotwordsMigrationCompleted = true
        }
        if config.llmPipeline.polishPreset == .clean && config.llmPipeline.customPrompt.isEmpty && config.llmPipeline.systemPrompt == LLMConfig.defaultSystemPrompt {
            config.llmPipeline.systemPrompt = ""
        }
        let needsSchemaWrite = self.config.version < 4 || pipelineObject?["polishPreset"] == nil || pipelineObject?["hotwords"] == nil || !config.llmPipeline.hotwords.entries.isEmpty && currentEntries.isEmpty || config.llmPipeline.polishPreset == .clean && config.llmPipeline.systemPrompt.isEmpty && pipelineObject?["systemPrompt"] as? String == LLMConfig.defaultSystemPrompt
        if needsSchemaWrite, FileManager.default.fileExists(atPath: fileURL.path) {
            _ = self.save()
        }
    }

    private static func loadFromDisk(at url: URL) -> AppConfig? {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            return try decoder.decode(AppConfig.self, from: data)
        } catch {
            NSLog("[DotSay] Failed to decode config: %@", LogSanitizer.safeErrorSummary(error))
            return nil
        }
    }

    public func reload() {
        if let loaded = ConfigStore.loadFromDisk(at: fileURL) {
            self.config = loaded
        }
    }

    @discardableResult
    public func save() -> Bool {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(config)
            try SecureFileWriter.writeAtomically(data, to: fileURL)
            return true
        } catch {
            NSLog("[DotSay] Failed to save config: %@", LogSanitizer.safeErrorSummary(error))
            return false
        }
    }

    public func update(_ mutate: (inout AppConfig) -> Void) {
        var next = config
        mutate(&next)
        config = next
        _ = save()
    }
}
