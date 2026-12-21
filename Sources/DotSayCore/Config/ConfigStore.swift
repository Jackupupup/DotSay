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
        self.config = ConfigStore.loadFromDisk(at: fileURL) ?? AppConfig()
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
