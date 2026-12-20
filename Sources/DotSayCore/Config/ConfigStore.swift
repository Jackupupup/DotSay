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
            NSLog("[DotSay] Failed to decode config at %@: %@", url.path, String(describing: error))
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
        let fm = FileManager.default
        let directory = fileURL.deletingLastPathComponent()
        do {
            if !fm.fileExists(atPath: directory.path) {
                try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [
                    .posixPermissions: 0o700
                ])
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(config)
            try data.write(to: fileURL, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            return true
        } catch {
            NSLog("[DotSay] Failed to save config at %@: %@", fileURL.path, String(describing: error))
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
