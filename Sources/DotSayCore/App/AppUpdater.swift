import AppKit
import CryptoKit
import Foundation

public struct CodeSignatureInfo: Equatable, Sendable {
    public let identifier: String?
    public let teamIdentifier: String?
    public let authorities: [String]
    public let isAdHoc: Bool

    public init(
        identifier: String?,
        teamIdentifier: String?,
        authorities: [String],
        isAdHoc: Bool
    ) {
        self.identifier = identifier
        self.teamIdentifier = teamIdentifier
        self.authorities = authorities
        self.isAdHoc = isAdHoc
    }

    public var isDeveloperIDApplication: Bool {
        authorities.first?.hasPrefix("Developer ID Application:") == true
    }

    public var isAppleDevelopment: Bool {
        authorities.first?.hasPrefix("Apple Development:") == true
    }

    nonisolated public static func parse(codesignStderr: String) -> CodeSignatureInfo {
        var identifier: String?
        var teamIdentifier: String?
        var signature: String?
        var authorities: [String] = []

        for rawLine in codesignStderr.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Identifier=") {
                let value = String(line.dropFirst("Identifier=".count)).trimmingCharacters(in: .whitespaces)
                if !value.isEmpty { identifier = value }
            } else if line.hasPrefix("TeamIdentifier=") {
                let value = String(line.dropFirst("TeamIdentifier=".count)).trimmingCharacters(in: .whitespaces)
                if !value.isEmpty && value.lowercased() != "not set" {
                    teamIdentifier = value
                }
            } else if line.hasPrefix("Signature=") {
                let value = String(line.dropFirst("Signature=".count)).trimmingCharacters(in: .whitespaces)
                if !value.isEmpty { signature = value.lowercased() }
            } else if line.hasPrefix("Authority=") {
                let value = String(line.dropFirst("Authority=".count)).trimmingCharacters(in: .whitespaces)
                if !value.isEmpty { authorities.append(value) }
            }
        }

        let isAdHoc = (signature == "adhoc") || authorities.isEmpty
        return CodeSignatureInfo(
            identifier: identifier,
            teamIdentifier: teamIdentifier,
            authorities: authorities,
            isAdHoc: isAdHoc
        )
    }
}

public enum UpdateSignatureCompatibility: Equatable, Sendable {
    case preserved(teamIdentifier: String)
    case upgradedToSigned(teamIdentifier: String)
    case requiresPermissionRegrant(reason: String)

    public var preservesPermissions: Bool {
        if case .preserved = self {
            return true
        }
        return false
    }
}

public struct InstallTargetResolution: Equatable, Sendable {
    public let targetAppURL: URL
    public let requiresLocationSwitchToApplications: Bool

    public init(targetAppURL: URL, requiresLocationSwitchToApplications: Bool) {
        self.targetAppURL = targetAppURL
        self.requiresLocationSwitchToApplications = requiresLocationSwitchToApplications
    }
}

public struct PreparedUpdate: Equatable, Sendable {
    public let release: AppReleaseInfo
    public let stagedAppURL: URL
    public let stagingDirectoryURL: URL
    public let targetAppURL: URL
    public let stagedBundleVersion: String?
    public let signatureCompatibility: UpdateSignatureCompatibility
    public let requiresLocationSwitchToApplications: Bool

    public init(
        release: AppReleaseInfo,
        stagedAppURL: URL,
        stagingDirectoryURL: URL,
        targetAppURL: URL,
        stagedBundleVersion: String?,
        signatureCompatibility: UpdateSignatureCompatibility,
        requiresLocationSwitchToApplications: Bool
    ) {
        self.release = release
        self.stagedAppURL = stagedAppURL
        self.stagingDirectoryURL = stagingDirectoryURL
        self.targetAppURL = targetAppURL
        self.stagedBundleVersion = stagedBundleVersion
        self.signatureCompatibility = signatureCompatibility
        self.requiresLocationSwitchToApplications = requiresLocationSwitchToApplications
    }
}

public enum AppUpdateInstallState: Equatable, Sendable {
    case idle
    case downloading(release: AppReleaseInfo, progress: Double?, bytesReceived: Int64, totalBytes: Int64?)
    case verifying(release: AppReleaseInfo, stageDescription: String)
    case readyToInstall(PreparedUpdate)
    case installing(PreparedUpdate)
    case failed(release: AppReleaseInfo?, message: String)
}

public struct PendingPostUpdate: Equatable, Sendable {
    public let fromVersion: String
    public let toVersion: String
    public let expectsPermissionRegrant: Bool
    public let installedAt: Date

    public init(
        fromVersion: String,
        toVersion: String,
        expectsPermissionRegrant: Bool,
        installedAt: Date
    ) {
        self.fromVersion = fromVersion
        self.toVersion = toVersion
        self.expectsPermissionRegrant = expectsPermissionRegrant
        self.installedAt = installedAt
    }
}

public enum AppUpdaterError: LocalizedError, Equatable, Sendable {
    case noDownloadableAsset
    case missingChecksum
    case untrustedDownloadURL
    case httpError(Int)
    case downloadCancelled
    case downloadTooLarge
    case downloadFailed
    case checksumMismatch
    case extractionFailed(String)
    case invalidBundle(String)
    case versionMismatch(expected: String, actual: String)
    case signatureVerificationFailed(String)
    case signatureDowngradeBlocked
    case unsupportedInstallLocation(String)
    case notWritable(String)
    case installLaunchFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noDownloadableAsset:
            return "该版本暂未提供可安装的 macOS 更新包，请前往 GitHub 发布页查看"
        case .missingChecksum:
            return "远端版本缺少 SHA-256 校验摘要，为确保安全已取消自动安装，请前往 GitHub 发布页手动核验下载"
        case .untrustedDownloadURL:
            return "下载地址安全校验未通过，已取消下载"
        case .httpError(let code):
            return "下载更新失败（HTTP \(code)），请稍后重试"
        case .downloadCancelled:
            return "已取消下载"
        case .downloadTooLarge:
            return "下载文件体积超出安全上限，已取消下载"
        case .downloadFailed:
            return "下载更新包失败，请检查网络或代理后重试"
        case .checksumMismatch:
            return "更新包 SHA-256 校验未通过，文件可能已损坏，已丢弃"
        case .extractionFailed(let detail):
            return "解压更新包失败：\(detail)"
        case .invalidBundle(let detail):
            return "更新包结构校验失败：\(detail)"
        case .versionMismatch(let expected, let actual):
            return "更新包版本不一致（预期 v\(expected)，实际 v\(actual)）"
        case .signatureVerificationFailed(let detail):
            return "更新包代码签名校验失败：\(detail)"
        case .signatureDowngradeBlocked:
            return "检测到新版本签名身份异常（可能存在降级或更换开发者风险），已阻止安装"
        case .unsupportedInstallLocation(let detail):
            return detail
        case .notWritable(let detail):
            return detail
        case .installLaunchFailed(let detail):
            return "启动安装程序失败：\(detail)"
        }
    }
}

public final class GitHubDownloadRedirectDelegate: NSObject, URLSessionDownloadDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    private static let allowedHosts: Set<String> = [
        "github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com",
        "github-releases.githubusercontent.com"
    ]

    public static let defaultMaxDownloadBytes: Int64 = 256 * 1024 * 1024

    private let lock = NSLock()
    private let destinationURL: URL
    private let maxDownloadBytes: Int64
    private let onProgress: @Sendable (Int64, Int64) -> Void
    private var continuation: CheckedContinuation<URL, Error>?
    private var didResume = false

    public init(
        destinationURL: URL,
        maxDownloadBytes: Int64 = GitHubDownloadRedirectDelegate.defaultMaxDownloadBytes,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) {
        self.destinationURL = destinationURL
        self.maxDownloadBytes = max(1, maxDownloadBytes)
        self.onProgress = onProgress
        super.init()
    }

    public func attach(continuation: CheckedContinuation<URL, Error>) {
        lock.lock()
        self.continuation = continuation
        lock.unlock()
    }

    public func failIfPending(with error: Error) {
        resumeOnce(.failure(error))
    }

    private func resumeOnce(_ result: Result<URL, Error>) {
        lock.lock()
        guard !didResume, let cont = continuation else {
            lock.unlock()
            return
        }
        didResume = true
        continuation = nil
        lock.unlock()

        switch result {
        case .success(let url):
            cont.resume(returning: url)
        case .failure(let error):
            cont.resume(throwing: error)
        }
    }

    nonisolated public static func isAllowedDownloadRedirectURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https",
              let host = url.host?.lowercased(), allowedHosts.contains(host) else {
            return false
        }
        let port = url.port ?? 443
        return port == 443
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if let nextURL = request.url, Self.isAllowedDownloadRedirectURL(nextURL) {
            completionHandler(request)
        } else {
            completionHandler(nil)
        }
    }

    public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        if totalBytesWritten > maxDownloadBytes || (totalBytesExpectedToWrite > 0 && totalBytesExpectedToWrite > maxDownloadBytes) {
            resumeOnce(.failure(AppUpdaterError.downloadTooLarge))
            downloadTask.cancel()
            return
        }
        onProgress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse,
           !(200...299).contains(http.statusCode) {
            resumeOnce(.failure(AppUpdaterError.httpError(http.statusCode)))
            return
        }

        let fm = FileManager.default
        if let values = try? location.resourceValues(forKeys: [.fileSizeKey]),
           let actualSize = values.fileSize,
           Int64(actualSize) > maxDownloadBytes {
            try? fm.removeItem(at: location)
            resumeOnce(.failure(AppUpdaterError.downloadTooLarge))
            return
        }

        do {
            if fm.fileExists(atPath: destinationURL.path) {
                try fm.removeItem(at: destinationURL)
            }
            try fm.moveItem(at: location, to: destinationURL)
            resumeOnce(.success(destinationURL))
        } catch {
            resumeOnce(.failure(AppUpdaterError.downloadFailed))
        }
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        if let error = error {
            let nsErr = error as NSError
            if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
                resumeOnce(.failure(AppUpdaterError.downloadCancelled))
            } else if let updaterError = error as? AppUpdaterError {
                resumeOnce(.failure(updaterError))
            } else {
                resumeOnce(.failure(AppUpdaterError.downloadFailed))
            }
        } else {
            resumeOnce(.failure(AppUpdaterError.downloadFailed))
        }
    }
}

private struct ProcessResult: Sendable {
    let status: Int32
    let stdout: Data
    let stderr: Data
}

@MainActor
public final class AppUpdater: ObservableObject {
    public static let shared = AppUpdater()

    nonisolated private static let pendingFromVersionKey = "DotSay.pendingPostUpdate.fromVersion"
    nonisolated private static let pendingToVersionKey = "DotSay.pendingPostUpdate.toVersion"
    nonisolated private static let pendingExpectsRegrantKey = "DotSay.pendingPostUpdate.expectsPermissionRegrant"
    nonisolated private static let pendingInstalledAtKey = "DotSay.pendingPostUpdate.installedAt"
    private static let defaultPendingMaxAgeSeconds: TimeInterval = 600

    @Published public private(set) var installState: AppUpdateInstallState = .idle

    public var isBusy: Bool {
        switch installState {
        case .downloading, .verifying, .installing:
            return true
        case .idle, .readyToInstall, .failed:
            return false
        }
    }

    public var preparedUpdate: PreparedUpdate? {
        switch installState {
        case .readyToInstall(let prepared), .installing(let prepared):
            return prepared
        case .idle, .downloading, .verifying, .failed:
            return nil
        }
    }

    public var activeRelease: AppReleaseInfo? {
        switch installState {
        case .idle:
            return nil
        case .downloading(let release, _, _, _):
            return release
        case .verifying(let release, _):
            return release
        case .readyToInstall(let prepared), .installing(let prepared):
            return prepared.release
        case .failed(let release, _):
            return release
        }
    }

    private let currentBundleURLProvider: () -> URL
    private let currentVersionProvider: () -> String
    private let expectedBundleIDProvider: () -> String
    private let userDefaults: UserDefaults
    private let nowProvider: () -> Date
    private let terminateHandler: @MainActor () -> Void

    private var activeTask: Task<Void, Never>?
    private var activeDownloadTask: URLSessionDownloadTask?
    private var activeSession: URLSession?
    private var activeStagingDirectory: URL?

    public init(
        currentBundleURLProvider: @escaping () -> URL = { Bundle.main.bundleURL },
        currentVersionProvider: @escaping () -> String = { AppMetadata.shortVersion },
        expectedBundleIDProvider: @escaping () -> String = { Bundle.main.bundleIdentifier ?? "com.dotsay.app" },
        userDefaults: UserDefaults = .standard,
        nowProvider: @escaping () -> Date = { Date() },
        terminateHandler: @escaping @MainActor () -> Void = { NSApp.terminate(nil) }
    ) {
        self.currentBundleURLProvider = currentBundleURLProvider
        self.currentVersionProvider = currentVersionProvider
        self.expectedBundleIDProvider = expectedBundleIDProvider
        self.userDefaults = userDefaults
        self.nowProvider = nowProvider
        self.terminateHandler = terminateHandler
    }

    public func startUpdate(for release: AppReleaseInfo) {
        if case .readyToInstall(let prepared) = installState,
           prepared.release.version == release.version,
           FileManager.default.fileExists(atPath: prepared.stagedAppURL.path) {
            return
        }

        if isBusy {
            return
        }

        guard let downloadURL = release.downloadURL, let format = release.assetFormat else {
            installState = .failed(release: release, message: AppUpdaterError.noDownloadableAsset.localizedDescription)
            return
        }

        guard let expectedSHA256 = release.assetSHA256, !expectedSHA256.isEmpty else {
            installState = .failed(release: release, message: AppUpdaterError.missingChecksum.localizedDescription)
            return
        }

        guard UpdateChecker.isTrustedReleaseURL(downloadURL),
              GitHubDownloadRedirectDelegate.isAllowedDownloadRedirectURL(downloadURL) else {
            installState = .failed(release: release, message: AppUpdaterError.untrustedDownloadURL.localizedDescription)
            return
        }

        let currentBundleURL = currentBundleURLProvider()
        let expectedBundleID = expectedBundleIDProvider()
        let targetResolution: InstallTargetResolution
        do {
            targetResolution = try Self.resolveInstallTarget(currentBundleURL: currentBundleURL)
        } catch {
            installState = .failed(release: release, message: error.localizedDescription)
            return
        }

        cleanupActiveStagingDirectory()

        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DotSayUpdate-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(
                at: stagingDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            installState = .failed(release: release, message: AppUpdaterError.extractionFailed("无法创建临时目录").localizedDescription)
            return
        }

        activeStagingDirectory = stagingDir
        // Never trust remote assetName for local filesystem path composition.
        let archiveFileName = "update.\(format.rawValue)"
        let archiveDestinationURL = stagingDir.appendingPathComponent(archiveFileName, isDirectory: false)
        let expectedTotalBytes = release.assetSizeBytes

        installState = .downloading(
            release: release,
            progress: nil,
            bytesReceived: 0,
            totalBytes: expectedTotalBytes
        )

        let task = Task { @MainActor [weak self] in
            guard let self = self else { return }
            defer {
                self.activeTask = nil
                self.activeDownloadTask = nil
                self.activeSession?.finishTasksAndInvalidate()
                self.activeSession = nil
            }

            do {
                let downloadedURL = try await self.downloadArchive(
                    from: downloadURL,
                    to: archiveDestinationURL,
                    release: release,
                    fallbackTotalBytes: expectedTotalBytes
                )
                try Task.checkCancellation()

                self.installState = .verifying(release: release, stageDescription: "正在校验文件完整性…")
                let actualSHA256 = try await Task.detached(priority: .userInitiated) {
                    try Self.computeSHA256(of: downloadedURL)
                }.value
                guard actualSHA256 == expectedSHA256 else {
                    throw AppUpdaterError.checksumMismatch
                }
                try Task.checkCancellation()

                self.installState = .verifying(release: release, stageDescription: "正在解压更新包…")
                let stagedAppURL = try await Task.detached(priority: .userInitiated) {
                    try Self.extractAppBundle(from: downloadedURL, format: format, into: stagingDir)
                }.value
                try Task.checkCancellation()

                self.installState = .verifying(release: release, stageDescription: "正在验证应用与代码签名…")
                let (stagedBundleVersion, signatureCompatibility) = try await Task.detached(priority: .userInitiated) {
                    let bundleVersion = try Self.validateStagedAppBundle(
                        at: stagedAppURL,
                        expectedBundleID: expectedBundleID,
                        expectedVersion: release.version
                    )
                    let currentSig = try Self.inspectCodeSignature(at: currentBundleURL)
                    let candidateSig = try Self.inspectCodeSignature(at: stagedAppURL)
                    let compatibility = try Self.evaluateSignatureCompatibility(
                        current: currentSig,
                        candidate: candidateSig
                    )
                    // Only strip quarantine AFTER mandatory SHA-256, bundle structure,
                    // deep codesign, and anti-downgrade compatibility checks all pass.
                    Self.stripQuarantineAttribute(at: stagedAppURL)
                    return (bundleVersion, compatibility)
                }.value
                try Task.checkCancellation()

                // Remove the downloaded archive once stagedAppURL is verified to save disk space.
                try? FileManager.default.removeItem(at: downloadedURL)

                let prepared = PreparedUpdate(
                    release: release,
                    stagedAppURL: stagedAppURL,
                    stagingDirectoryURL: stagingDir,
                    targetAppURL: targetResolution.targetAppURL,
                    stagedBundleVersion: stagedBundleVersion,
                    signatureCompatibility: signatureCompatibility,
                    requiresLocationSwitchToApplications: targetResolution.requiresLocationSwitchToApplications
                )
                self.installState = .readyToInstall(prepared)
            } catch is CancellationError {
                self.cleanupActiveStagingDirectory()
                self.installState = .idle
            } catch AppUpdaterError.downloadCancelled {
                self.cleanupActiveStagingDirectory()
                self.installState = .idle
            } catch {
                self.cleanupActiveStagingDirectory()
                self.installState = .failed(release: release, message: error.localizedDescription)
            }
        }

        activeTask = task
    }

    public func cancelUpdate() {
        activeDownloadTask?.cancel()
        activeTask?.cancel()
        activeTask = nil
        activeDownloadTask = nil
        activeSession?.invalidateAndCancel()
        activeSession = nil
        cleanupActiveStagingDirectory()
        installState = .idle
    }

    public func discardPreparedUpdate() {
        guard !isBusy else { return }
        cleanupActiveStagingDirectory()
        installState = .idle
    }

    public func installAndRelaunch() {
        guard case .readyToInstall(let prepared) = installState else { return }

        let fm = FileManager.default
        guard fm.fileExists(atPath: prepared.stagedAppURL.path) else {
            cleanupActiveStagingDirectory()
            installState = .failed(release: prepared.release, message: "临时安装包已失效，请重新下载")
            return
        }

        let scriptURL = prepared.stagingDirectoryURL.appendingPathComponent("install_and_relaunch.sh", isDirectory: false)
        let backupURL = prepared.targetAppURL
            .deletingLastPathComponent()
            .appendingPathComponent(".\(prepared.targetAppURL.lastPathComponent).backup.\(UUID().uuidString)", isDirectory: false)

        do {
            let script = Self.makeInstallHelperScript()
            try Data(script.utf8).write(to: scriptURL, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

            installState = .installing(prepared)

            Self.recordPendingPostUpdate(
                fromVersion: currentVersionProvider(),
                toVersion: prepared.release.version,
                expectsPermissionRegrant: !prepared.signatureCompatibility.preservesPermissions,
                userDefaults: userDefaults,
                now: nowProvider()
            )
            userDefaults.synchronize()

            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = [
                scriptURL.path,
                String(ProcessInfo.processInfo.processIdentifier),
                prepared.stagedAppURL.path,
                prepared.targetAppURL.path,
                prepared.stagingDirectoryURL.path,
                backupURL.path
            ]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()

            // Ownership of stagingDirectoryURL transfers to the detached helper script.
            activeStagingDirectory = nil

            let terminate = self.terminateHandler
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 50_000_000)
                terminate()
            }
        } catch {
            installState = .failed(
                release: prepared.release,
                message: AppUpdaterError.installLaunchFailed(error.localizedDescription).localizedDescription
            )
        }
    }

    nonisolated public static let maxUpdateArchiveBytes: Int64 = 100 * 1024 * 1024

    private func downloadArchive(
        from url: URL,
        to destinationURL: URL,
        release: AppReleaseInfo,
        fallbackTotalBytes: Int64?
    ) async throws -> URL {
        let delegate = GitHubDownloadRedirectDelegate(
            destinationURL: destinationURL,
            maxDownloadBytes: Self.maxUpdateArchiveBytes,
            onProgress: { [weak self] bytesWritten, totalExpected in
                Task { @MainActor [weak self] in
                    guard let self = self else { return }
                    guard case .downloading(let currentRelease, _, _, _) = self.installState,
                          currentRelease.version == release.version else {
                        return
                    }
                    let resolvedTotal: Int64?
                    if totalExpected > 0 {
                        resolvedTotal = totalExpected
                    } else if let fallback = fallbackTotalBytes, fallback > 0 {
                        resolvedTotal = fallback
                    } else {
                        resolvedTotal = nil
                    }
                    let progress: Double?
                    if let total = resolvedTotal, total > 0 {
                        progress = min(1.0, max(0.0, Double(bytesWritten) / Double(total)))
                    } else {
                        progress = nil
                    }
                    self.installState = .downloading(
                        release: release,
                        progress: progress,
                        bytesReceived: bytesWritten,
                        totalBytes: resolvedTotal
                    )
                }
            }
        )

        let config = URLSessionConfiguration.ephemeral
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 300

        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        self.activeSession = session

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("DotSay/\(currentVersionProvider())", forHTTPHeaderField: "User-Agent")

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.attach(continuation: continuation)
                let task = session.downloadTask(with: request)
                Task { @MainActor [weak self] in
                    self?.activeDownloadTask = task
                }
                task.resume()
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.activeDownloadTask?.cancel()
            }
            delegate.failIfPending(with: AppUpdaterError.downloadCancelled)
        }
    }

    private func cleanupActiveStagingDirectory() {
        if let dir = activeStagingDirectory {
            try? FileManager.default.removeItem(at: dir)
            activeStagingDirectory = nil
        }
    }

    // MARK: - Pure Verification, Inspection & Planning Helpers

    nonisolated public static func computeSHA256(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        var hasher = SHA256()
        let chunkSize = 256 * 1024
        while true {
            let chunk = try handle.read(upToCount: chunkSize)
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    nonisolated public static func evaluateSignatureCompatibility(
        current: CodeSignatureInfo,
        candidate: CodeSignatureInfo
    ) throws -> UpdateSignatureCompatibility {
        if current.isDeveloperIDApplication {
            guard candidate.isDeveloperIDApplication,
                  let currentTeam = current.teamIdentifier, !currentTeam.isEmpty,
                  candidate.teamIdentifier == currentTeam else {
                throw AppUpdaterError.signatureDowngradeBlocked
            }
            return .preserved(teamIdentifier: currentTeam)
        }

        if current.isAdHoc {
            if candidate.isDeveloperIDApplication,
               let candidateTeam = candidate.teamIdentifier, !candidateTeam.isEmpty {
                return .upgradedToSigned(teamIdentifier: candidateTeam)
            }
            if candidate.isAdHoc {
                return .requiresPermissionRegrant(
                    reason: "当前为开源 ad-hoc 签名版本，安装重启后可能需要在系统设置中重新确认权限。"
                )
            }
            throw AppUpdaterError.signatureDowngradeBlocked
        }

        if current.isAppleDevelopment {
            if candidate.isAppleDevelopment,
               !current.authorities.isEmpty,
               candidate.authorities.first == current.authorities.first,
               let currentTeam = current.teamIdentifier, !currentTeam.isEmpty,
               candidate.teamIdentifier == currentTeam {
                return .preserved(teamIdentifier: currentTeam)
            }
            if candidate.isDeveloperIDApplication,
               let candidateTeam = candidate.teamIdentifier, !candidateTeam.isEmpty {
                return .upgradedToSigned(teamIdentifier: candidateTeam)
            }
            if candidate.isAdHoc {
                return .requiresPermissionRegrant(
                    reason: "当前运行版本使用本机开发证书，发布版为 ad-hoc 签名，重启后需要重新确认系统权限。"
                )
            }
            throw AppUpdaterError.signatureDowngradeBlocked
        }

        if !current.authorities.isEmpty && candidate.authorities == current.authorities {
            return .preserved(teamIdentifier: candidate.teamIdentifier ?? "")
        }
        if candidate.isAdHoc {
            return .requiresPermissionRegrant(
                reason: "新版本签名身份与当前不同，重启后可能需要重新确认系统权限。"
            )
        }
        throw AppUpdaterError.signatureDowngradeBlocked
    }

    nonisolated public static func resolveInstallTarget(
        currentBundleURL: URL,
        applicationsDirectory: URL = URL(fileURLWithPath: "/Applications", isDirectory: true),
        isWritable: (String) -> Bool = { FileManager.default.isWritableFile(atPath: $0) },
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) throws -> InstallTargetResolution {
        let normalizedCurrent = currentBundleURL.standardizedFileURL
        guard normalizedCurrent.pathExtension.lowercased() == "app" else {
            throw AppUpdaterError.unsupportedInstallLocation("当前以开发命令行模式运行，请从 .app 包启动后再使用应用内更新。")
        }

        let currentPath = normalizedCurrent.path
        let currentParentPath = normalizedCurrent.deletingLastPathComponent().path
        let isTranslocated = currentPath.contains("/AppTranslocation/")
        let isMountedVolume = currentPath.hasPrefix("/Volumes/")
        let isReadOnlyVolume = isMountedVolume && !isWritable(currentParentPath)

        let targetURL: URL
        let requiresSwitch: Bool
        if isTranslocated || isMountedVolume || isReadOnlyVolume {
            targetURL = applicationsDirectory
                .appendingPathComponent(normalizedCurrent.lastPathComponent, isDirectory: true)
                .standardizedFileURL
            requiresSwitch = true
        } else {
            targetURL = normalizedCurrent
            requiresSwitch = false
        }

        let targetParentPath = targetURL.deletingLastPathComponent().path
        if !isWritable(targetParentPath) {
            throw AppUpdaterError.notWritable("当前账户无权写入 \(targetURL.path)，请前往 GitHub 下载手动替换。")
        }
        if fileExists(targetURL.path) && !isWritable(targetURL.path) {
            throw AppUpdaterError.notWritable("当前账户无权写入 \(targetURL.path)，请前往 GitHub 下载手动替换。")
        }

        return InstallTargetResolution(
            targetAppURL: targetURL,
            requiresLocationSwitchToApplications: requiresSwitch
        )
    }

    nonisolated public static func extractAppBundle(
        from archiveURL: URL,
        format: UpdateAssetFormat,
        into stagingDir: URL
    ) throws -> URL {
        let fm = FileManager.default
        let stagedAppURL = stagingDir.appendingPathComponent("DotSay.app", isDirectory: true)
        if fm.fileExists(atPath: stagedAppURL.path) {
            try? fm.removeItem(at: stagedAppURL)
        }

        switch format {
        case .dmg:
            let attachResult = try runProcess(
                executableURL: URL(fileURLWithPath: "/usr/bin/hdiutil"),
                arguments: ["attach", "-nobrowse", "-readonly", "-noautoopen", "-plist", archiveURL.path]
            )
            guard attachResult.status == 0 else {
                let errText = String(data: attachResult.stderr, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                throw AppUpdaterError.extractionFailed(errText.isEmpty ? "无法挂载 DMG 镜像" : errText)
            }

            guard let mountPoint = parseMountPoint(from: attachResult.stdout) else {
                throw AppUpdaterError.extractionFailed("未能识别 DMG 挂载路径")
            }
            defer {
                detachVolume(at: mountPoint)
            }

            let mountURL = URL(fileURLWithPath: mountPoint, isDirectory: true)
            guard let sourceAppURL = locateAppBundle(in: mountURL) else {
                throw AppUpdaterError.extractionFailed("DMG 镜像中未找到 .app 应用包")
            }

            let dittoResult = try runProcess(
                executableURL: URL(fileURLWithPath: "/usr/bin/ditto"),
                arguments: [sourceAppURL.path, stagedAppURL.path]
            )
            guard dittoResult.status == 0 else {
                let errText = String(data: dittoResult.stderr, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                throw AppUpdaterError.extractionFailed(errText.isEmpty ? "拷贝应用包失败" : errText)
            }

        case .zip:
            let extractDir = stagingDir.appendingPathComponent("extracted", isDirectory: true)
            if fm.fileExists(atPath: extractDir.path) {
                try? fm.removeItem(at: extractDir)
            }
            try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)

            let unzipResult = try runProcess(
                executableURL: URL(fileURLWithPath: "/usr/bin/ditto"),
                arguments: ["-x", "-k", archiveURL.path, extractDir.path]
            )
            guard unzipResult.status == 0 else {
                let errText = String(data: unzipResult.stderr, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                throw AppUpdaterError.extractionFailed(errText.isEmpty ? "解压 ZIP 归档失败" : errText)
            }

            guard let sourceAppURL = locateAppBundle(in: extractDir) else {
                throw AppUpdaterError.extractionFailed("ZIP 归档中未找到 .app 应用包")
            }

            try fm.moveItem(at: sourceAppURL, to: stagedAppURL)
        }

        return stagedAppURL
    }

    nonisolated private static func stripQuarantineAttribute(at appURL: URL) {
        _ = try? runProcess(
            executableURL: URL(fileURLWithPath: "/usr/bin/xattr"),
            arguments: ["-dr", "com.apple.quarantine", appURL.path]
        )
    }

    nonisolated public static func validateStagedAppBundle(
        at stagedAppURL: URL,
        expectedBundleID: String,
        expectedVersion: String
    ) throws -> String? {
        let fm = FileManager.default
        let appValues = try? stagedAppURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard appValues?.isDirectory == true, appValues?.isSymbolicLink == false else {
            throw AppUpdaterError.invalidBundle("应用包不是常规目录")
        }

        let infoPlistURL = stagedAppURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Info.plist", isDirectory: false)
        let plistValues = try? infoPlistURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard plistValues?.isRegularFile == true, plistValues?.isSymbolicLink == false else {
            throw AppUpdaterError.invalidBundle("Info.plist 缺失或为非常规文件")
        }
        guard let plistData = try? Data(contentsOf: infoPlistURL),
              let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any] else {
            throw AppUpdaterError.invalidBundle("缺少或无法读取 Info.plist")
        }

        guard let bundleID = plist["CFBundleIdentifier"] as? String,
              bundleID == expectedBundleID else {
            throw AppUpdaterError.invalidBundle("Bundle Identifier 不匹配")
        }

        guard let executableName = plist["CFBundleExecutable"] as? String,
              !executableName.isEmpty,
              !executableName.contains("/"),
              !executableName.contains("\\"),
              !executableName.contains(".."),
              !executableName.contains("\0") else {
            throw AppUpdaterError.invalidBundle("缺少可执行文件声明")
        }

        let executableURL = stagedAppURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("MacOS", isDirectory: true)
            .appendingPathComponent(executableName, isDirectory: false)
        let execValues = try? executableURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard execValues?.isRegularFile == true,
              execValues?.isSymbolicLink == false,
              fm.isExecutableFile(atPath: executableURL.path) else {
            throw AppUpdaterError.invalidBundle("主可执行文件缺失或不可执行")
        }

        guard let actualVersionRaw = plist["CFBundleShortVersionString"] as? String,
              let actualSemVer = SemanticVersion(actualVersionRaw),
              let expectedSemVer = SemanticVersion(expectedVersion) else {
            throw AppUpdaterError.invalidBundle("版本号字段无效")
        }
        guard actualSemVer == expectedSemVer else {
            throw AppUpdaterError.versionMismatch(expected: expectedSemVer.description, actual: actualSemVer.description)
        }

        let verifyResult = try runProcess(
            executableURL: URL(fileURLWithPath: "/usr/bin/codesign"),
            arguments: ["--verify", "--deep", "--strict", stagedAppURL.path]
        )
        guard verifyResult.status == 0 else {
            let errText = String(data: verifyResult.stderr, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw AppUpdaterError.signatureVerificationFailed(errText.isEmpty ? "签名验证未通过" : errText)
        }

        return plist["CFBundleVersion"] as? String
    }

    nonisolated public static func inspectCodeSignature(at appURL: URL) throws -> CodeSignatureInfo {
        let result = try runProcess(
            executableURL: URL(fileURLWithPath: "/usr/bin/codesign"),
            arguments: ["-dvv", appURL.path]
        )
        guard result.status == 0 else {
            let errText = String(data: result.stderr, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw AppUpdaterError.signatureVerificationFailed(errText.isEmpty ? "无法读取代码签名信息" : errText)
        }
        let stderrText = String(data: result.stderr, encoding: .utf8) ?? ""
        return CodeSignatureInfo.parse(codesignStderr: stderrText)
    }

    nonisolated public static func makeInstallHelperScript() -> String {
        """
        #!/bin/sh
        set -eu

        PARENT_PID="$1"
        STAGED_APP="$2"
        TARGET_APP="$3"
        STAGING_DIR="$4"
        BACKUP_APP="$5"

        TRIES=0
        while kill -0 "$PARENT_PID" 2>/dev/null; do
            TRIES=$((TRIES + 1))
            if [ "$TRIES" -ge 150 ]; then
                break
            fi
            sleep 0.1
        done

        cleanup() {
            if [ -n "$STAGING_DIR" ]; then
                rm -rf "$STAGING_DIR" >/dev/null 2>&1 || true
            fi
        }

        if [ -e "$BACKUP_APP" ]; then
            rm -rf "$BACKUP_APP" >/dev/null 2>&1 || true
        fi

        HAD_EXISTING=0
        if [ -e "$TARGET_APP" ]; then
            HAD_EXISTING=1
            if ! mv "$TARGET_APP" "$BACKUP_APP"; then
                cleanup
                exit 1
            fi
        fi

        if ! mv "$STAGED_APP" "$TARGET_APP"; then
            if [ "$HAD_EXISTING" -eq 1 ] && [ -e "$BACKUP_APP" ]; then
                mv "$BACKUP_APP" "$TARGET_APP" >/dev/null 2>&1 || true
            fi
            cleanup
            exit 1
        fi

        if [ "$HAD_EXISTING" -eq 1 ] && [ -e "$BACKUP_APP" ]; then
            rm -rf "$BACKUP_APP" >/dev/null 2>&1 || true
        fi

        cleanup
        open "$TARGET_APP" || open -n "$TARGET_APP"
        """
    }

    // MARK: - Post-Update Marker Persistence

    nonisolated public static func recordPendingPostUpdate(
        fromVersion: String,
        toVersion: String,
        expectsPermissionRegrant: Bool,
        userDefaults: UserDefaults = .standard,
        now: Date = Date()
    ) {
        userDefaults.set(fromVersion, forKey: pendingFromVersionKey)
        userDefaults.set(toVersion, forKey: pendingToVersionKey)
        userDefaults.set(expectsPermissionRegrant, forKey: pendingExpectsRegrantKey)
        userDefaults.set(now, forKey: pendingInstalledAtKey)
    }

    nonisolated public static func consumePendingPostUpdateIfNeeded(
        currentVersion: String,
        userDefaults: UserDefaults = .standard,
        now: Date = Date(),
        maxAgeSeconds: TimeInterval = 600
    ) -> PendingPostUpdate? {
        guard let toVersion = userDefaults.string(forKey: pendingToVersionKey),
              let installedAt = userDefaults.object(forKey: pendingInstalledAtKey) as? Date else {
            return nil
        }

        let fromVersion = userDefaults.string(forKey: pendingFromVersionKey) ?? ""
        let expectsRegrant = userDefaults.bool(forKey: pendingExpectsRegrantKey)

        let age = now.timeIntervalSince(installedAt)
        guard age >= 0 && age <= maxAgeSeconds else {
            clearPendingPostUpdate(userDefaults: userDefaults)
            return nil
        }

        let isMatch: Bool
        if let currentSemVer = SemanticVersion(currentVersion),
           let targetSemVer = SemanticVersion(toVersion) {
            isMatch = currentSemVer >= targetSemVer
        } else {
            isMatch = currentVersion == toVersion
        }

        guard isMatch else {
            return nil
        }

        clearPendingPostUpdate(userDefaults: userDefaults)
        return PendingPostUpdate(
            fromVersion: fromVersion,
            toVersion: toVersion,
            expectsPermissionRegrant: expectsRegrant,
            installedAt: installedAt
        )
    }

    nonisolated private static func clearPendingPostUpdate(userDefaults: UserDefaults) {
        userDefaults.removeObject(forKey: pendingFromVersionKey)
        userDefaults.removeObject(forKey: pendingToVersionKey)
        userDefaults.removeObject(forKey: pendingExpectsRegrantKey)
        userDefaults.removeObject(forKey: pendingInstalledAtKey)
    }

    // MARK: - Subprocess & Archive Helpers

    nonisolated private static func parseMountPoint(from plistData: Data) -> String? {
        guard let root = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
              let entities = root["system-entities"] as? [[String: Any]] else {
            return nil
        }
        for entity in entities {
            if let mountPoint = entity["mount-point"] as? String {
                let trimmed = mountPoint.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return trimmed
                }
            }
        }
        return nil
    }

    nonisolated internal static func locateAppBundle(in directory: URL) -> URL? {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        let appBundles = entries.filter { url in
            guard url.lastPathComponent != "__MACOSX",
                  url.pathExtension.lowercased() == "app" else {
                return false
            }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            return values?.isDirectory == true && values?.isSymbolicLink == false
        }

        if let preferred = appBundles.first(where: { $0.lastPathComponent == "DotSay.app" }) {
            return preferred
        }
        return appBundles.count == 1 ? appBundles.first : appBundles.first
    }

    nonisolated private static func detachVolume(at mountPoint: String) {
        let hdiutil = URL(fileURLWithPath: "/usr/bin/hdiutil")
        if let result = try? runProcess(executableURL: hdiutil, arguments: ["detach", mountPoint]),
           result.status == 0 {
            return
        }
        _ = try? runProcess(executableURL: hdiutil, arguments: ["detach", mountPoint, "-force"])
    }

    nonisolated private static func runProcess(
        executableURL: URL,
        arguments: [String]
    ) throws -> ProcessResult {
        let process = Process()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()

        process.executableURL = executableURL
        process.arguments = arguments
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.standardInput = FileHandle.nullDevice

        try process.run()

        final class DataBox: @unchecked Sendable {
            var data = Data()
        }
        let stdoutBox = DataBox()
        let stderrBox = DataBox()
        let group = DispatchGroup()

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            stdoutBox.data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            stderrBox.data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        group.wait()
        process.waitUntilExit()

        return ProcessResult(
            status: process.terminationStatus,
            stdout: stdoutBox.data,
            stderr: stderrBox.data
        )
    }
}
