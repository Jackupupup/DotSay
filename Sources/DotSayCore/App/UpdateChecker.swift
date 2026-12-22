import AppKit
import Foundation

public enum UpdateAssetFormat: String, Equatable, Sendable {
    case dmg
    case zip
}

public struct AppReleaseInfo: Equatable, Sendable {
    public let version: String
    public let tagName: String
    public let title: String
    public let releaseNotes: String
    public let releasePageURL: URL
    public let downloadURL: URL?
    public let assetName: String?
    public let assetSizeBytes: Int64?
    public let assetSHA256: String?
    public let publishedAt: Date?

    public init(
        version: String,
        tagName: String,
        title: String,
        releaseNotes: String,
        releasePageURL: URL,
        downloadURL: URL?,
        assetName: String?,
        assetSizeBytes: Int64?,
        assetSHA256: String? = nil,
        publishedAt: Date?
    ) {
        self.version = version
        self.tagName = tagName
        self.title = title
        self.releaseNotes = releaseNotes
        self.releasePageURL = releasePageURL
        self.downloadURL = downloadURL
        self.assetName = assetName
        self.assetSizeBytes = assetSizeBytes
        self.assetSHA256 = assetSHA256
        self.publishedAt = publishedAt
    }

    public var assetFormat: UpdateAssetFormat? {
        guard let name = assetName?.lowercased() else { return nil }
        if name.hasSuffix(".dmg") {
            return .dmg
        }
        if name.hasSuffix(".zip") {
            return .zip
        }
        return nil
    }

    /// True only when the release provides a trusted download URL, supported archive format,
    /// and a valid SHA-256 digest required for verified in-app installation.
    public var supportsInAppInstall: Bool {
        downloadURL != nil && assetFormat != nil && assetSHA256 != nil
    }

    public var formattedAssetSize: String? {
        guard let bytes = assetSizeBytes, bytes > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

public enum UpdateCheckState: Equatable, Sendable {
    case idle
    case checking
    case upToDate(checkedAt: Date)
    case updateAvailable(AppReleaseInfo)
    case failed(String)
}

public enum ReleaseEvaluation: Equatable, Sendable {
    case upToDate
    case updateAvailable(AppReleaseInfo)
}

public enum UpdateCheckError: LocalizedError, Equatable, Sendable {
    case invalidResponse
    case invalidVersion(String)
    case untrustedReleaseURL
    case rateLimited
    case notFound
    case httpError(Int)
    case networkFailure

    public var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "无法解析版本信息，请直接前往发布页查看"
        case .invalidVersion:
            return "远端版本号格式异常，请直接前往发布页查看"
        case .untrustedReleaseURL:
            return "更新链接校验失败，请直接前往 GitHub 发布页查看"
        case .rateLimited:
            return "GitHub 访问频率受限，请稍后重试或前往发布页查看"
        case .notFound:
            return "暂未找到已发布版本"
        case .httpError(let code):
            return "检查更新失败（HTTP \(code)）"
        case .networkFailure:
            return "网络连接失败，请检查网络或代理后重试"
        }
    }
}

private struct GitHubReleasePayload: Decodable {
    struct Asset: Decodable {
        let name: String
        let size: Int64?
        let digest: String?
        let browserDownloadURL: String?

        private enum CodingKeys: String, CodingKey {
            case name
            case size
            case digest
            case browserDownloadURL = "browser_download_url"
        }
    }

    let tagName: String
    let name: String?
    let body: String?
    let htmlURL: String?
    let draft: Bool?
    let prerelease: Bool?
    let publishedAt: String?
    let assets: [Asset]?

    private enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case htmlURL = "html_url"
        case draft
        case prerelease
        case publishedAt = "published_at"
        case assets
    }
}

@MainActor
public final class UpdateChecker: ObservableObject {
    public typealias DataFetcher = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public static let shared = UpdateChecker()

    private static let lastAutoCheckDefaultsKey = "DotSay.lastAutomaticUpdateCheckAt"
    private static let autoCheckIntervalSeconds: TimeInterval = 24 * 60 * 60

    private static let redirectDelegate = SecureRedirectDelegate()
    private static let sharedSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 15
        return URLSession(configuration: config, delegate: redirectDelegate, delegateQueue: nil)
    }()

    @Published public private(set) var state: UpdateCheckState = .idle

    public var availableRelease: AppReleaseInfo? {
        if case .updateAvailable(let release) = state {
            return release
        }
        return nil
    }

    public var isChecking: Bool {
        if case .checking = state {
            return true
        }
        return false
    }

    private let fetcher: DataFetcher
    private let currentVersionProvider: () -> String
    private let userDefaults: UserDefaults
    private let nowProvider: () -> Date
    private var activeTask: Task<Void, Never>?
    private var scheduledAutoCheckTask: Task<Void, Never>?

    public init(
        fetcher: DataFetcher? = nil,
        currentVersionProvider: @escaping () -> String = { AppMetadata.shortVersion },
        userDefaults: UserDefaults = .standard,
        nowProvider: @escaping () -> Date = { Date() }
    ) {
        self.fetcher = fetcher ?? { request in
            try await Self.sharedSession.data(for: request)
        }
        self.currentVersionProvider = currentVersionProvider
        self.userDefaults = userDefaults
        self.nowProvider = nowProvider
    }

    deinit {
        activeTask?.cancel()
        scheduledAutoCheckTask?.cancel()
    }

    public func scheduleAutomaticCheckIfNeeded(enabled: Bool, delaySeconds: TimeInterval = 5.0) {
        scheduledAutoCheckTask?.cancel()
        scheduledAutoCheckTask = nil
        guard enabled else { return }

        let delayNs = UInt64(max(0, delaySeconds) * 1_000_000_000)
        scheduledAutoCheckTask = Task { @MainActor [weak self] in
            if delayNs > 0 {
                try? await Task.sleep(nanoseconds: delayNs)
            }
            guard let self = self, !Task.isCancelled else { return }
            self.checkForUpdates(userInitiated: false)
        }
    }

    @discardableResult
    public func checkForUpdates(userInitiated: Bool = true) -> Task<Void, Never>? {
        if isChecking {
            return activeTask
        }

        let now = nowProvider()
        if !userInitiated {
            if let lastCheck = userDefaults.object(forKey: Self.lastAutoCheckDefaultsKey) as? Date,
               now.timeIntervalSince(lastCheck) < Self.autoCheckIntervalSeconds {
                return nil
            }
            if availableRelease != nil {
                return nil
            }
        }

        let previousState = state
        if userInitiated {
            state = .checking
        }

        let currentVersion = currentVersionProvider()
        let request = Self.makeLatestReleaseRequest(currentVersion: currentVersion)
        let fetcher = self.fetcher

        let task = Task { @MainActor [weak self] in
            guard let self = self else { return }
            defer { self.activeTask = nil }

            do {
                let (data, response) = try await fetcher(request)
                guard !Task.isCancelled else { return }

                guard let http = response as? HTTPURLResponse else {
                    throw UpdateCheckError.invalidResponse
                }

                switch http.statusCode {
                case 200...299:
                    break
                case 403, 429:
                    throw UpdateCheckError.rateLimited
                case 404:
                    throw UpdateCheckError.notFound
                default:
                    throw UpdateCheckError.httpError(http.statusCode)
                }

                let evaluation = try Self.parseLatestRelease(
                    data: data,
                    currentVersion: currentVersion
                )
                let checkedAt = self.nowProvider()
                self.userDefaults.set(checkedAt, forKey: Self.lastAutoCheckDefaultsKey)

                switch evaluation {
                case .upToDate:
                    if userInitiated {
                        self.state = .upToDate(checkedAt: checkedAt)
                    } else if case .idle = previousState {
                        self.state = .idle
                    }
                case .updateAvailable(let release):
                    self.state = .updateAvailable(release)
                }
            } catch is CancellationError {
                if userInitiated {
                    self.state = previousState
                }
            } catch let updateError as UpdateCheckError {
                if userInitiated {
                    self.state = .failed(updateError.localizedDescription)
                } else {
                    NSLog("[DotSay] Automatic update check failed: %@", updateError.localizedDescription)
                }
            } catch {
                if userInitiated {
                    self.state = .failed(UpdateCheckError.networkFailure.localizedDescription)
                } else {
                    NSLog("[DotSay] Automatic update check failed: %@", LogSanitizer.safeErrorSummary(error))
                }
            }
        }

        activeTask = task
        return task
    }

    public func openDownloadOrReleasePage(for release: AppReleaseInfo) {
        let targetURL = release.downloadURL ?? release.releasePageURL
        guard Self.isTrustedReleaseURL(targetURL) else {
            NSWorkspace.shared.open(AppMetadata.releasesURL)
            return
        }
        NSWorkspace.shared.open(targetURL)
    }

    public func openReleasePage(for release: AppReleaseInfo) {
        guard Self.isTrustedReleaseURL(release.releasePageURL) else {
            NSWorkspace.shared.open(AppMetadata.releasesURL)
            return
        }
        NSWorkspace.shared.open(release.releasePageURL)
    }

    // MARK: - Pure Request / Parse / Security Helpers

    nonisolated public static func makeLatestReleaseRequest(currentVersion: String) -> URLRequest {
        var request = URLRequest(url: AppMetadata.latestReleaseAPIURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 12
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("DotSay/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        return request
    }

    /// Ensures any release or download link opened by the app points strictly over HTTPS to this repository on github.com.
    nonisolated public static func isTrustedReleaseURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https",
              let host = url.host?.lowercased(), host == "github.com" else {
            return false
        }
        let expectedPrefix = "/\(AppMetadata.repositorySlug)/".lowercased()
        return url.path.lowercased().hasPrefix(expectedPrefix)
    }

    nonisolated public static func parseLatestRelease(
        data: Data,
        currentVersion: String
    ) throws -> ReleaseEvaluation {
        guard let currentSemVer = SemanticVersion(currentVersion) else {
            throw UpdateCheckError.invalidVersion(currentVersion)
        }

        let payload: GitHubReleasePayload
        do {
            payload = try JSONDecoder().decode(GitHubReleasePayload.self, from: data)
        } catch {
            throw UpdateCheckError.invalidResponse
        }

        if payload.draft == true || payload.prerelease == true {
            return .upToDate
        }

        guard let remoteSemVer = SemanticVersion(payload.tagName) else {
            throw UpdateCheckError.invalidVersion(payload.tagName)
        }

        guard remoteSemVer > currentSemVer else {
            return .upToDate
        }

        let releasePageURL: URL
        if let rawHTML = payload.htmlURL,
           let parsed = URL(string: rawHTML),
           isTrustedReleaseURL(parsed) {
            releasePageURL = parsed
        } else if payload.htmlURL == nil {
            releasePageURL = AppMetadata.releasesURL
        } else {
            throw UpdateCheckError.untrustedReleaseURL
        }

        let selectedAsset = selectPreferredAsset(from: payload.assets ?? [])
        let validatedDownloadURL: URL?
        if let rawDownload = selectedAsset?.browserDownloadURL,
           let parsed = URL(string: rawDownload),
           isTrustedReleaseURL(parsed) {
            validatedDownloadURL = parsed
        } else {
            validatedDownloadURL = nil
        }

        let title = (payload.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = title.isEmpty ? "DotSay v\(remoteSemVer.description)" : title
        let notes = cleanReleaseNotes(payload.body ?? "")
        let publishedAt = parseISO8601Date(payload.publishedAt)

        let info = AppReleaseInfo(
            version: remoteSemVer.description,
            tagName: payload.tagName,
            title: resolvedTitle,
            releaseNotes: notes,
            releasePageURL: releasePageURL,
            downloadURL: validatedDownloadURL,
            assetName: validatedDownloadURL != nil ? selectedAsset?.name : nil,
            assetSizeBytes: validatedDownloadURL != nil ? selectedAsset?.size : nil,
            assetSHA256: validatedDownloadURL != nil ? parseSHA256Digest(selectedAsset?.digest) : nil,
            publishedAt: publishedAt
        )
        return .updateAvailable(info)
    }

    nonisolated public static func parseSHA256Digest(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("sha256:") else { return nil }
        let hex = String(trimmed.dropFirst("sha256:".count)).lowercased()
        guard hex.count == 64, hex.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
            return nil
        }
        return hex
    }

    nonisolated public static func isSafeAssetName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed == name,
              !trimmed.hasPrefix("."),
              !trimmed.contains("/"),
              !trimmed.contains("\\"),
              !trimmed.contains(".."),
              !trimmed.contains("\0") else {
            return false
        }
        return true
    }

    nonisolated private static func selectPreferredAsset(from assets: [GitHubReleasePayload.Asset]) -> GitHubReleasePayload.Asset? {
        let safeAssets = assets.filter { isSafeAssetName($0.name) }
        let dmgAssets = safeAssets.filter { $0.name.lowercased().hasSuffix(".dmg") }
        if let preferredDMG = selectPreferredArchive(from: dmgAssets) {
            return preferredDMG
        }
        let zipAssets = safeAssets.filter { $0.name.lowercased().hasSuffix(".zip") }
        return selectPreferredArchive(from: zipAssets)
    }

    nonisolated private static func selectPreferredArchive(from assets: [GitHubReleasePayload.Asset]) -> GitHubReleasePayload.Asset? {
        if let universal = assets.first(where: { $0.name.lowercased().contains("universal") }) {
            return universal
        }
        if let macOS = assets.first(where: { $0.name.lowercased().contains("macos") }) {
            return macOS
        }
        return assets.first
    }

    nonisolated public static func cleanReleaseNotes(_ rawBody: String) -> String {
        var text = rawBody.replacingOccurrences(of: "\r\n", with: "\n")

        // Remove collapsible English translation blocks (<details>...</details>)
        if let regex = try? NSRegularExpression(pattern: #"(?s)<details>.*?</details>"#) {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
        }

        // Remove repeated first-launch xattr boilerplate section if separated by horizontal rule
        if let range = text.range(of: "\n---\n") {
            let afterRule = text[range.upperBound...]
            if afterRule.contains("首次打开说明") || afterRule.contains("First-Launch Note") || afterRule.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                text = String(text[..<range.lowerBound])
            }
        }

        // Strip leading version heading (e.g. "## DotSay v0.1.3") and simplify markdown syntax for native Text display
        let lines = text.components(separatedBy: "\n")
        var cleanedLines: [String] = []
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "---" {
                continue
            }
            if cleanedLines.isEmpty && trimmed.hasPrefix("## ") && trimmed.lowercased().contains("dotsay") {
                continue
            }
            var rendered = trimmed
            if rendered.hasPrefix("### ") {
                rendered = String(rendered.dropFirst(4))
            } else if rendered.hasPrefix("## ") {
                rendered = String(rendered.dropFirst(3))
            } else if rendered.hasPrefix("- ") {
                rendered = "• " + String(rendered.dropFirst(2))
            }
            rendered = rendered.replacingOccurrences(of: "**", with: "")
            cleanedLines.append(rendered)
        }

        // Collapse excessive blank lines
        var result: [String] = []
        var previousWasEmpty = true
        for line in cleanedLines {
            let isEmpty = line.isEmpty
            if isEmpty && previousWasEmpty { continue }
            result.append(line)
            previousWasEmpty = isEmpty
        }
        while result.last?.isEmpty == true {
            result.removeLast()
        }

        return result.joined(separator: "\n")
    }

    nonisolated private static func parseISO8601Date(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) {
            return date
        }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: value)
    }
}
