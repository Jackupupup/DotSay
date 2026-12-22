import Foundation

public enum LocalASRModelID {
    public static let senseVoiceSmall = "sense-voice-small-int8"
}

public enum LocalASRLanguage: String, CaseIterable, Identifiable, Codable, Sendable {
    case auto
    case zh
    case en
    case yue
    case ja
    case ko

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "自动检测（推荐）"
        case .zh: return "中文"
        case .en: return "英文"
        case .yue: return "粤语"
        case .ja: return "日语"
        case .ko: return "韩语"
        }
    }

    public var shortName: String {
        switch self {
        case .auto: return "自动语言"
        case .zh: return "中文"
        case .en: return "英文"
        case .yue: return "粤语"
        case .ja: return "日语"
        case .ko: return "韩语"
        }
    }

    public static func displayShortName(for raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return LocalASRLanguage(rawValue: trimmed)?.shortName ?? LocalASRLanguage.auto.shortName
    }
}

public struct LocalASRAssetSpec: Equatable, Sendable {
    public let id: String
    public let fileName: String
    public let downloadURL: URL
    public let expectedSizeBytes: Int64
    public let expectedSHA256: String

    public init(
        id: String,
        fileName: String,
        downloadURL: URL,
        expectedSizeBytes: Int64,
        expectedSHA256: String
    ) {
        self.id = id
        self.fileName = fileName
        self.downloadURL = downloadURL
        self.expectedSizeBytes = expectedSizeBytes
        self.expectedSHA256 = expectedSHA256
    }

    public static let runtimeVersion = "v2.0.4"
    public static let senseVoiceFolderName = "sense-voice-small-int8-2025-09-09"

    public static let runtimeArm64 = LocalASRAssetSpec(
        id: "sherpa-onnx-runtime-arm64",
        fileName: "sherpa-onnx-v2.0.4-osx-arm64-shared-no-tts-lib.tar.bz2",
        downloadURL: URL(string: "https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.4/sherpa-onnx-v2.0.4-osx-arm64-shared-no-tts-lib.tar.bz2")!,
        expectedSizeBytes: 9_360_453,
        expectedSHA256: "2862e2cbd00c5a94e1a939b48f56b9d15f3a7361535e63deb92937d1928539b5"
    )

    public static let runtimeX64 = LocalASRAssetSpec(
        id: "sherpa-onnx-runtime-x86_64",
        fileName: "sherpa-onnx-v2.0.4-osx-x64-shared-no-tts-lib.tar.bz2",
        downloadURL: URL(string: "https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.4/sherpa-onnx-v2.0.4-osx-x64-shared-no-tts-lib.tar.bz2")!,
        expectedSizeBytes: 10_712_221,
        expectedSHA256: "103ce1db60b4e30a4b2c52a9c852f8fb3c3376ebe808eff69f6063cd2bc377a4"
    )

    public static let senseVoiceModelSpec = LocalASRAssetSpec(
        id: LocalASRModelID.senseVoiceSmall,
        fileName: "sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2025-09-09.tar.bz2",
        downloadURL: URL(string: "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2025-09-09.tar.bz2")!,
        expectedSizeBytes: 165_783_878,
        expectedSHA256: "7305f7905bfcf77fa0b39388a313f3da35c68d971661a65475b56fb2162c8e63"
    )

    public static var currentArch: String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "arm64"
        #endif
    }

    public static func runtimeSpec(for arch: String = currentArch) -> LocalASRAssetSpec {
        arch == "x86_64" ? runtimeX64 : runtimeArm64
    }

    public static var combinedDownloadSizeBytes: Int64 {
        runtimeSpec().expectedSizeBytes + senseVoiceModelSpec.expectedSizeBytes
    }
}

public enum LocalASRInstallState: Equatable, Sendable {
    case notInstalled
    case downloading(stage: String, progress: Double?, bytesReceived: Int64, totalBytes: Int64?)
    case verifying(stage: String)
    case ready(diskUsageBytes: Int64)
    case failed(message: String)

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    public var isBusy: Bool {
        switch self {
        case .downloading, .verifying:
            return true
        case .notInstalled, .ready, .failed:
            return false
        }
    }
}

public enum LocalASRError: LocalizedError, Equatable, Sendable {
    case untrustedURL
    case httpError(Int)
    case downloadCancelled
    case downloadFailed(String)
    case checksumMismatch(String)
    case unsafeArchiveEntry(String)
    case extractionFailed(String)
    case missingRequiredFiles(String)
    case notInstalled
    case libraryLoadFailed(String)
    case recognizerInitFailed
    case inferenceFailed(String)

    public var errorDescription: String? {
        switch self {
        case .untrustedURL:
            return "下载地址安全校验未通过，已取消下载"
        case .httpError(let code):
            return "下载失败（HTTP \(code)），请稍后重试"
        case .downloadCancelled:
            return "已取消下载"
        case .downloadFailed(let detail):
            return detail.isEmpty ? "下载失败，请检查网络或代理后重试" : "下载失败：\(detail)"
        case .checksumMismatch(let name):
            return "\(name) SHA-256 校验未通过，文件可能已损坏，已丢弃"
        case .unsafeArchiveEntry(let entry):
            return "检测到不安全的压缩包路径：\(entry)"
        case .extractionFailed(let detail):
            return "解压失败：\(detail)"
        case .missingRequiredFiles(let detail):
            return "解压后缺少必要文件：\(detail)"
        case .notInstalled:
            return "本地听写模型尚未下载，请在「设置 → 模型」中下载"
        case .libraryLoadFailed(let detail):
            return "加载本地推理引擎失败：\(detail)"
        case .recognizerInitFailed:
            return "初始化本地识别模型失败，请尝试删除后重新下载"
        case .inferenceFailed(let detail):
            return "本地语音识别失败：\(detail)"
        }
    }
}

@MainActor
public final class LocalASRManager: ObservableObject {
    public static let shared = LocalASRManager()

    nonisolated public static let requiredRuntimeFiles = [
        "libonnxruntime.dylib",
        "libsherpa-onnx-c-api.dylib"
    ]
    nonisolated public static let requiredModelFiles = [
        "model.int8.onnx",
        "tokens.txt"
    ]

    public let baseDirectoryURL: URL
    private let unloadHandler: @Sendable () -> Void

    @Published public private(set) var installState: LocalASRInstallState = .notInstalled

    private var activeTask: Task<Void, Never>?
    private var activeDownloadTask: URLSessionDownloadTask?
    private var activeSession: URLSession?
    private var activeStagingDirectory: URL?

    public init(
        baseDirectoryURL: URL = LocalASRManager.defaultBaseDirectoryURL,
        unloadHandler: @escaping @Sendable () -> Void = { LocalSenseVoiceEngine.shared.unloadImmediately() }
    ) {
        self.baseDirectoryURL = baseDirectoryURL
        self.unloadHandler = unloadHandler
        self.installState = Self.evaluateInstallState(baseDirectory: baseDirectoryURL)
    }

    nonisolated public static var defaultBaseDirectoryURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("DotSay", isDirectory: true)
            .appendingPathComponent("LocalASR", isDirectory: true)
    }

    nonisolated public static func runtimeDirectoryURL(
        arch: String = LocalASRAssetSpec.currentArch,
        baseDirectory: URL = defaultBaseDirectoryURL
    ) -> URL {
        baseDirectory
            .appendingPathComponent("runtime", isDirectory: true)
            .appendingPathComponent("\(LocalASRAssetSpec.runtimeVersion)-\(arch)", isDirectory: true)
    }

    nonisolated public static func runtimeLibDirectoryURL(
        arch: String = LocalASRAssetSpec.currentArch,
        baseDirectory: URL = defaultBaseDirectoryURL
    ) -> URL {
        runtimeDirectoryURL(arch: arch, baseDirectory: baseDirectory)
            .appendingPathComponent("lib", isDirectory: true)
    }

    nonisolated public static func modelDirectoryURL(
        modelID: String = LocalASRModelID.senseVoiceSmall,
        baseDirectory: URL = defaultBaseDirectoryURL
    ) -> URL {
        let folderName = (modelID == LocalASRModelID.senseVoiceSmall)
            ? LocalASRAssetSpec.senseVoiceFolderName
            : modelID
        return baseDirectory
            .appendingPathComponent("models", isDirectory: true)
            .appendingPathComponent(folderName, isDirectory: true)
    }

    nonisolated public static func isRuntimeInstalled(
        arch: String = LocalASRAssetSpec.currentArch,
        baseDirectory: URL = defaultBaseDirectoryURL
    ) -> Bool {
        let libDir = runtimeLibDirectoryURL(arch: arch, baseDirectory: baseDirectory)
        return requiredRuntimeFiles.allSatisfy { fileExistsAndNonEmpty(libDir.appendingPathComponent($0)) }
    }

    nonisolated public static func isModelInstalled(
        modelID: String = LocalASRModelID.senseVoiceSmall,
        baseDirectory: URL = defaultBaseDirectoryURL
    ) -> Bool {
        let modelDir = modelDirectoryURL(modelID: modelID, baseDirectory: baseDirectory)
        return requiredModelFiles.allSatisfy { fileExistsAndNonEmpty(modelDir.appendingPathComponent($0)) }
    }

    nonisolated public static func isAssetReady(
        modelID: String = LocalASRModelID.senseVoiceSmall,
        baseDirectory: URL = defaultBaseDirectoryURL
    ) -> Bool {
        isRuntimeInstalled(baseDirectory: baseDirectory)
            && isModelInstalled(modelID: modelID, baseDirectory: baseDirectory)
    }

    nonisolated public static func installedDiskUsageBytes(
        modelID: String = LocalASRModelID.senseVoiceSmall,
        baseDirectory: URL = defaultBaseDirectoryURL
    ) -> Int64 {
        let libDir = runtimeLibDirectoryURL(baseDirectory: baseDirectory)
        let modelDir = modelDirectoryURL(modelID: modelID, baseDirectory: baseDirectory)
        let runtimeBytes = requiredRuntimeFiles.reduce(Int64(0)) { $0 + fileSizeBytes(libDir.appendingPathComponent($1)) }
        let modelBytes = requiredModelFiles.reduce(Int64(0)) { $0 + fileSizeBytes(modelDir.appendingPathComponent($1)) }
        return runtimeBytes + modelBytes
    }

    nonisolated private static func evaluateInstallState(baseDirectory: URL) -> LocalASRInstallState {
        guard isAssetReady(modelID: LocalASRModelID.senseVoiceSmall, baseDirectory: baseDirectory) else {
            return .notInstalled
        }
        return .ready(diskUsageBytes: installedDiskUsageBytes(baseDirectory: baseDirectory))
    }

    nonisolated private static func fileExistsAndNonEmpty(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true,
              values.isSymbolicLink == false,
              let size = values.fileSize,
              size > 0 else {
            return false
        }
        return true
    }

    nonisolated private static func fileSizeBytes(_ url: URL) -> Int64 {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
              let size = values.fileSize else {
            return 0
        }
        return Int64(size)
    }

    nonisolated public static func validateTarEntryPaths(_ entries: [String]) throws {
        for rawEntry in entries {
            let entry = rawEntry.trimmingCharacters(in: .whitespacesAndNewlines)
            if entry.isEmpty {
                throw LocalASRError.unsafeArchiveEntry("<empty>")
            }
            if entry.contains("\0") || entry.hasPrefix("/") || entry.hasPrefix("\\") {
                throw LocalASRError.unsafeArchiveEntry(entry)
            }
            let components = entry.split(separator: "/").map(String.init)
            if components.contains("..") {
                throw LocalASRError.unsafeArchiveEntry(entry)
            }
        }
    }

    public func refreshInstallState() {
        guard !installState.isBusy else { return }
        installState = Self.evaluateInstallState(baseDirectory: baseDirectoryURL)
    }

    public func startDownload(onReady: (@MainActor () -> Void)? = nil) {
        if installState.isBusy {
            return
        }

        let needRuntime = !Self.isRuntimeInstalled(baseDirectory: baseDirectoryURL)
        let needModel = !Self.isModelInstalled(modelID: LocalASRModelID.senseVoiceSmall, baseDirectory: baseDirectoryURL)
        if !needRuntime && !needModel {
            let state = Self.evaluateInstallState(baseDirectory: baseDirectoryURL)
            installState = state
            onReady?()
            return
        }

        var jobs: [(spec: LocalASRAssetSpec, stage: String, isRuntime: Bool)] = []
        if needRuntime {
            jobs.append((LocalASRAssetSpec.runtimeSpec(), "正在下载本地推理引擎…", true))
        }
        if needModel {
            jobs.append((LocalASRAssetSpec.senseVoiceModelSpec, "正在下载 SenseVoice 模型…", false))
        }

        for job in jobs {
            guard GitHubDownloadRedirectDelegate.isAllowedDownloadRedirectURL(job.spec.downloadURL) else {
                installState = .failed(message: LocalASRError.untrustedURL.localizedDescription)
                return
            }
        }

        cleanupActiveStagingDirectory()

        let fm = FileManager.default
        let stagingDir = fm.temporaryDirectory
            .appendingPathComponent("DotSayLocalASR-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true, attributes: [
                .posixPermissions: 0o700
            ])
        } catch {
            installState = .failed(message: LocalASRError.extractionFailed("无法创建临时目录").localizedDescription)
            return
        }
        activeStagingDirectory = stagingDir

        let totalBytes = jobs.reduce(Int64(0)) { $0 + $1.spec.expectedSizeBytes }
        let baseDir = baseDirectoryURL

        installState = .downloading(
            stage: jobs[0].stage,
            progress: 0,
            bytesReceived: 0,
            totalBytes: totalBytes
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
                var completedBytes: Int64 = 0
                for job in jobs {
                    try Task.checkCancellation()
                    let archiveURL = stagingDir.appendingPathComponent(job.spec.fileName, isDirectory: false)
                    let baseOffset = completedBytes
                    let stageText = job.stage

                    _ = try await self.downloadAsset(
                        spec: job.spec,
                        destinationURL: archiveURL,
                        stage: stageText,
                        completedOffsetBytes: baseOffset,
                        combinedTotalBytes: totalBytes
                    )
                    try Task.checkCancellation()

                    let verifyLabel = job.isRuntime ? "正在校验推理引擎完整性…" : "正在校验模型完整性…"
                    self.installState = .verifying(stage: verifyLabel)
                    let actualSHA = try await Task.detached(priority: .userInitiated) {
                        try AppUpdater.computeSHA256(of: archiveURL)
                    }.value
                    guard actualSHA == job.spec.expectedSHA256 else {
                        throw LocalASRError.checksumMismatch(job.isRuntime ? "推理引擎" : "SenseVoice 模型")
                    }
                    try Task.checkCancellation()

                    let extractLabel = job.isRuntime ? "正在安装推理引擎…" : "正在解压 SenseVoice 模型…"
                    self.installState = .verifying(stage: extractLabel)

                    let isRuntime = job.isRuntime
                    let jobDir = stagingDir.appendingPathComponent(job.spec.id, isDirectory: true)
                    try await Task.detached(priority: .userInitiated) {
                        if isRuntime {
                            let targetDir = Self.runtimeLibDirectoryURL(baseDirectory: baseDir)
                            try Self.extractAndInstall(
                                archiveURL: archiveURL,
                                workDir: jobDir,
                                requiredFiles: Self.requiredRuntimeFiles,
                                targetDir: targetDir,
                                filePermissions: 0o700
                            )
                        } else {
                            let targetDir = Self.modelDirectoryURL(
                                modelID: LocalASRModelID.senseVoiceSmall,
                                baseDirectory: baseDir
                            )
                            try Self.extractAndInstall(
                                archiveURL: archiveURL,
                                workDir: jobDir,
                                requiredFiles: Self.requiredModelFiles,
                                targetDir: targetDir,
                                filePermissions: 0o600
                            )
                        }
                        try? FileManager.default.removeItem(at: archiveURL)
                    }.value

                    completedBytes += job.spec.expectedSizeBytes
                }

                self.cleanupActiveStagingDirectory()
                self.installState = Self.evaluateInstallState(baseDirectory: baseDir)
                if self.installState.isReady {
                    onReady?()
                }
            } catch is CancellationError {
                self.cleanupActiveStagingDirectory()
                self.installState = Self.evaluateInstallState(baseDirectory: baseDir)
            } catch LocalASRError.downloadCancelled {
                self.cleanupActiveStagingDirectory()
                self.installState = Self.evaluateInstallState(baseDirectory: baseDir)
            } catch {
                self.cleanupActiveStagingDirectory()
                self.installState = .failed(message: error.localizedDescription)
            }
        }

        activeTask = task
    }

    public func cancelDownload() {
        activeDownloadTask?.cancel()
        activeTask?.cancel()
        activeTask = nil
        activeDownloadTask = nil
        activeSession?.invalidateAndCancel()
        activeSession = nil
        cleanupActiveStagingDirectory()
        installState = Self.evaluateInstallState(baseDirectory: baseDirectoryURL)
    }

    public func deleteInstalledFiles() {
        cancelDownload()
        unloadHandler()
        let fm = FileManager.default
        let runtimeDir = baseDirectoryURL.appendingPathComponent("runtime", isDirectory: true)
        let modelsDir = baseDirectoryURL.appendingPathComponent("models", isDirectory: true)
        try? fm.removeItem(at: runtimeDir)
        try? fm.removeItem(at: modelsDir)
        installState = Self.evaluateInstallState(baseDirectory: baseDirectoryURL)
    }

    private func downloadAsset(
        spec: LocalASRAssetSpec,
        destinationURL: URL,
        stage: String,
        completedOffsetBytes: Int64,
        combinedTotalBytes: Int64
    ) async throws -> URL {
        let delegate = GitHubDownloadRedirectDelegate(
            destinationURL: destinationURL,
            onProgress: { [weak self] bytesWritten, totalExpected in
                Task { @MainActor [weak self] in
                    guard let self = self, self.installState.isBusy else { return }
                    let currentTotal = totalExpected > 0 ? totalExpected : spec.expectedSizeBytes
                    let clampedCurrent = min(max(0, bytesWritten), currentTotal)
                    let overallBytes = completedOffsetBytes + clampedCurrent
                    let progress = combinedTotalBytes > 0
                        ? min(1.0, max(0.0, Double(overallBytes) / Double(combinedTotalBytes)))
                        : nil
                    self.installState = .downloading(
                        stage: stage,
                        progress: progress,
                        bytesReceived: overallBytes,
                        totalBytes: combinedTotalBytes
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
        config.timeoutIntervalForResource = 600

        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        self.activeSession = session

        var request = URLRequest(url: spec.downloadURL)
        request.httpMethod = "GET"
        request.setValue("DotSay/\(AppMetadata.shortVersion)", forHTTPHeaderField: "User-Agent")

        do {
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
        } catch AppUpdaterError.downloadCancelled {
            throw LocalASRError.downloadCancelled
        } catch AppUpdaterError.httpError(let code) {
            throw LocalASRError.httpError(code)
        } catch {
            throw LocalASRError.downloadFailed("请检查网络或代理后重试")
        }
    }

    private func cleanupActiveStagingDirectory() {
        if let dir = activeStagingDirectory {
            try? FileManager.default.removeItem(at: dir)
            activeStagingDirectory = nil
        }
    }

    nonisolated private static func extractAndInstall(
        archiveURL: URL,
        workDir: URL,
        requiredFiles: [String],
        targetDir: URL,
        filePermissions: Int
    ) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: workDir.path) {
            try fm.removeItem(at: workDir)
        }
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true, attributes: [
            .posixPermissions: 0o700
        ])
        defer { try? fm.removeItem(at: workDir) }

        // Step 1: List archive contents and guard against path traversal (tar-slip)
        let listResult = try runTar(arguments: ["-tjf", archiveURL.path])
        guard listResult.status == 0 else {
            throw LocalASRError.extractionFailed("无法读取压缩包目录")
        }
        let entries = String(decoding: listResult.stdout, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .map(String.init)
        try validateTarEntryPaths(entries)

        // Step 2: Extract into isolated 0700 staging directory
        let extractResult = try runTar(arguments: ["-xjf", archiveURL.path, "-C", workDir.path])
        guard extractResult.status == 0 else {
            throw LocalASRError.extractionFailed("解压命令返回错误 (\(extractResult.status))")
        }

        // Step 3: Locate ONLY the required regular non-symlink files
        var foundFiles: [String: URL] = [:]
        if let enumerator = fm.enumerator(
            at: workDir,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let fileURL as URL in enumerator {
                let name = fileURL.lastPathComponent
                guard requiredFiles.contains(name), foundFiles[name] == nil else { continue }
                let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values?.isRegularFile == true, values?.isSymbolicLink == false else {
                    continue
                }
                foundFiles[name] = fileURL
            }
        }

        let missing = requiredFiles.filter { foundFiles[$0] == nil }
        if !missing.isEmpty {
            throw LocalASRError.missingRequiredFiles(missing.joined(separator: "、"))
        }

        // Step 4: Copy into atomic temp sibling directory with strict permissions, then swap in
        let parentDir = targetDir.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true, attributes: [
            .posixPermissions: 0o700
        ])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parentDir.path)

        let tempTargetDir = parentDir.appendingPathComponent(".tmp-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempTargetDir, withIntermediateDirectories: true, attributes: [
            .posixPermissions: 0o700
        ])
        defer { try? fm.removeItem(at: tempTargetDir) }

        for name in requiredFiles {
            guard let sourceURL = foundFiles[name] else { continue }
            let dstURL = tempTargetDir.appendingPathComponent(name, isDirectory: false)
            try fm.copyItem(at: sourceURL, to: dstURL)
            try fm.setAttributes([.posixPermissions: filePermissions], ofItemAtPath: dstURL.path)
        }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tempTargetDir.path)

        if fm.fileExists(atPath: targetDir.path) {
            let backupURL = parentDir.appendingPathComponent(".bak-\(UUID().uuidString)", isDirectory: true)
            do {
                try fm.moveItem(at: targetDir, to: backupURL)
                try fm.moveItem(at: tempTargetDir, to: targetDir)
                try? fm.removeItem(at: backupURL)
            } catch {
                if !fm.fileExists(atPath: targetDir.path) && fm.fileExists(atPath: backupURL.path) {
                    try? fm.moveItem(at: backupURL, to: targetDir)
                }
                throw LocalASRError.extractionFailed("替换安装目录失败")
            }
        } else {
            try fm.moveItem(at: tempTargetDir, to: targetDir)
        }

        // Ensure directory hierarchy keeps 0700 permissions
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: targetDir.path)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parentDir.path)
    }

    nonisolated private static func runTar(arguments: [String]) throws -> (status: Int32, stdout: Data, stderr: Data) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, outData, errData)
    }
}
