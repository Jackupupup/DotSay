import Foundation
import Testing
@testable import DotSayCore

@Suite("LocalASR")
struct LocalASRTests {
    @Test func pinnedAssetSpecsUseTrustedHTTPSURLsAndValidSHA256() {
        let specs = [
            LocalASRAssetSpec.runtimeArm64,
            LocalASRAssetSpec.runtimeX64,
            LocalASRAssetSpec.senseVoiceModelSpec
        ]
        for spec in specs {
            #expect(spec.downloadURL.scheme == "https")
            #expect(spec.downloadURL.host == "github.com")
            #expect(spec.downloadURL.path.hasPrefix("/k2-fsa/sherpa-onnx/releases/download/"))
            #expect(GitHubDownloadRedirectDelegate.isAllowedDownloadRedirectURL(spec.downloadURL) == true)
            #expect(spec.expectedSizeBytes > 0)
            #expect(spec.expectedSHA256.count == 64)
            #expect(spec.expectedSHA256.allSatisfy { $0.isASCII && $0.isHexDigit })
        }
        #expect(LocalASRAssetSpec.runtimeSpec(for: "arm64") == LocalASRAssetSpec.runtimeArm64)
        #expect(LocalASRAssetSpec.runtimeSpec(for: "x86_64") == LocalASRAssetSpec.runtimeX64)

        for runtimeSpec in [LocalASRAssetSpec.runtimeArm64, LocalASRAssetSpec.runtimeX64] {
            for requiredFile in LocalASRManager.requiredRuntimeFiles {
                let hash = runtimeSpec.expectedExtractedSHA256[requiredFile]
                #expect(hash != nil)
                #expect(hash?.count == 64)
                #expect(hash?.allSatisfy { $0.isASCII && $0.isHexDigit } == true)
            }
        }
    }

    @Test func tarVerboseListingValidatorRejectsLinksAndDeviceNodes() throws {
        try LocalASRManager.validateTarVerboseListing([
            "drwxr-xr-x  0 runner staff       0 Dec  9 19:50 sherpa-onnx/lib/",
            "-rwxr-xr-x  0 runner staff 6306464 Dec  9 19:50 sherpa-onnx/lib/libsherpa-onnx-c-api.dylib",
            "-rw-r--r--  0 runner staff 28775120 Dec  9 19:50 sherpa-onnx/lib/libonnxruntime.dylib"
        ])

        let dangerousLines = [
            "lrwxr-xr-x  0 runner staff       0 Dec  9 19:50 evil -> /etc/passwd",
            "hrwxr-xr-x  0 runner staff       0 Dec  9 19:50 hardlink link to /etc/hosts",
            "crw-r--r--  0 root   wheel       0 Dec  9 19:50 devnull",
            "brw-r--r--  0 root   wheel       0 Dec  9 19:50 disk0",
            "prw-r--r--  0 runner staff       0 Dec  9 19:50 fifo"
        ]
        for line in dangerousLines {
            do {
                try LocalASRManager.validateTarVerboseListing([line])
                Issue.record("Expected unsafe tar entry type to be rejected: \(line)")
            } catch {
                #expect(error is LocalASRError)
            }
        }
    }

    @Test func modelIDValidationPreventsPathTraversal() {
        #expect(LocalASRManager.isValidModelID(LocalASRModelID.senseVoiceSmall) == true)
        #expect(LocalASRManager.isValidModelID("custom-model_v1.2") == true)

        let unsafeIDs = ["", " ", "../escape", "a/b", "a\\b", ".hidden", "..", "bad\0id"]
        for bad in unsafeIDs {
            #expect(LocalASRManager.isValidModelID(bad) == false)
            #expect(LocalASRManager.isModelInstalled(modelID: bad) == false)
            let resolved = LocalASRManager.modelDirectoryURL(modelID: bad)
            #expect(resolved.lastPathComponent == LocalASRAssetSpec.senseVoiceFolderName)
        }
    }

    @Test func verifyAndStageRuntimeLibrariesEnforcesSHA256PermissionsAndNoSymlinks() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("DotSayRuntimeVerifyTest-\(UUID().uuidString)", isDirectory: true)
        let libDir = root.appendingPathComponent("lib", isDirectory: true)
        let tempRoot = root.appendingPathComponent("stage-root", isDirectory: true)
        defer { LocalASRManager.removeDirectoryRestoringPermissions(root) }

        try fm.createDirectory(at: libDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        let ortURL = libDir.appendingPathComponent("libonnxruntime.dylib")
        let apiURL = libDir.appendingPathComponent("libsherpa-onnx-c-api.dylib")
        try Data("fake-ort-bytes".utf8).write(to: ortURL)
        try Data("fake-api-bytes".utf8).write(to: apiURL)
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: ortURL.path)
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: apiURL.path)

        let ortHash = try AppUpdater.computeSHA256(of: ortURL)
        let apiHash = try AppUpdater.computeSHA256(of: apiURL)
        let expected = [
            "libonnxruntime.dylib": ortHash,
            "libsherpa-onnx-c-api.dylib": apiHash
        ]

        // 1. Valid files with matching hashes succeed and stage with 0500 permissions
        let staged = try LocalASRManager.verifyAndStageRuntimeLibraries(
            from: libDir,
            expectedSHA256ByFile: expected,
            temporaryRoot: tempRoot
        )
        let stagedOrt = staged.appendingPathComponent("libonnxruntime.dylib")
        let stagedAttrs = try fm.attributesOfItem(atPath: stagedOrt.path)
        #expect((stagedAttrs[.posixPermissions] as? NSNumber)?.intValue == 0o500)
        #expect(try AppUpdater.computeSHA256(of: stagedOrt) == ortHash)

        // 2. Tampered file fails with checksumMismatch
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: ortURL.path)
        try Data("tampered-ort".utf8).write(to: ortURL)
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: ortURL.path)
        #expect(throws: LocalASRError.checksumMismatch("libonnxruntime.dylib")) {
            _ = try LocalASRManager.verifyAndStageRuntimeLibraries(
                from: libDir,
                expectedSHA256ByFile: expected,
                temporaryRoot: tempRoot
            )
        }

        // 3. Symlinked dylib is rejected via O_NOFOLLOW
        let externalFile = root.appendingPathComponent("external.dylib")
        try Data("fake-ort-bytes".utf8).write(to: externalFile)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: ortURL.path)
        try fm.removeItem(at: ortURL)
        try fm.createSymbolicLink(at: ortURL, withDestinationURL: externalFile)
        do {
            _ = try LocalASRManager.verifyAndStageRuntimeLibraries(
                from: libDir,
                expectedSHA256ByFile: expected,
                temporaryRoot: tempRoot
            )
            Issue.record("Expected symlinked runtime dylib to be rejected")
        } catch LocalASRError.libraryLoadFailed {
            // Expected
        }

        // 4. World-writable dylib is rejected
        try fm.removeItem(at: ortURL)
        try Data("fake-ort-bytes".utf8).write(to: ortURL)
        try fm.setAttributes([.posixPermissions: 0o777], ofItemAtPath: ortURL.path)
        do {
            _ = try LocalASRManager.verifyAndStageRuntimeLibraries(
                from: libDir,
                expectedSHA256ByFile: expected,
                temporaryRoot: tempRoot
            )
            Issue.record("Expected world-writable runtime dylib to be rejected")
        } catch LocalASRError.libraryLoadFailed {
            // Expected
        }
    }

    @Test func tarEntryValidatorAllowsSafeRelativePathsAndRejectsTraversal() throws {
        try LocalASRManager.validateTarEntryPaths([
            "sherpa-onnx-v2.0.4-osx-arm64-shared-no-tts-lib/",
            "sherpa-onnx-v2.0.4-osx-arm64-shared-no-tts-lib/lib/libonnxruntime.dylib",
            "sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2025-09-09/model.int8.onnx",
            "./tokens.txt"
        ])

        let badEntries = [
            "/etc/passwd",
            "../escape.dylib",
            "foo/../../bar",
            "\\windows\\system32\\cmd.exe",
            "   ",
            "dir/file\0evil"
        ]
        for bad in badEntries {
            do {
                try LocalASRManager.validateTarEntryPaths([bad])
                Issue.record("Expected unsafe tar entry to be rejected: \(bad)")
            } catch {
                #expect(error is LocalASRError)
            }
        }
    }

    @MainActor
    @Test func managerDetectsReadinessAndDeletesInstalledFiles() throws {
        let fm = FileManager.default
        let tempBase = fm.temporaryDirectory
            .appendingPathComponent("DotSayLocalASRTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempBase) }

        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0

            func increment() {
                lock.lock()
                value += 1
                lock.unlock()
            }

            var current: Int {
                lock.lock()
                defer { lock.unlock() }
                return value
            }
        }
        let unloadCounter = Counter()
        let manager = LocalASRManager(baseDirectoryURL: tempBase, unloadHandler: {
            unloadCounter.increment()
        })
        #expect(manager.installState == .notInstalled)
        #expect(LocalASRManager.isAssetReady(baseDirectory: tempBase) == false)

        let libDir = LocalASRManager.runtimeLibDirectoryURL(baseDirectory: tempBase)
        let modelDir = LocalASRManager.modelDirectoryURL(baseDirectory: tempBase)
        try fm.createDirectory(at: libDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: modelDir, withIntermediateDirectories: true)
        try Data("ort".utf8).write(to: libDir.appendingPathComponent("libonnxruntime.dylib"))
        try Data("api".utf8).write(to: libDir.appendingPathComponent("libsherpa-onnx-c-api.dylib"))
        // Still missing model files
        manager.refreshInstallState()
        #expect(manager.installState == .notInstalled)

        try Data("model-bytes".utf8).write(to: modelDir.appendingPathComponent("model.int8.onnx"))
        try Data("tokens".utf8).write(to: modelDir.appendingPathComponent("tokens.txt"))
        manager.refreshInstallState()

        guard case .ready(let bytes) = manager.installState else {
            Issue.record("Expected .ready state after creating required runtime and model files")
            return
        }
        #expect(bytes == Int64("ort".utf8.count + "api".utf8.count + "model-bytes".utf8.count + "tokens".utf8.count))

        manager.deleteInstalledFiles()
        #expect(unloadCounter.current == 1)
        #expect(manager.installState == .notInstalled)
        #expect(LocalASRManager.isAssetReady(baseDirectory: tempBase) == false)
    }

    @Test func pcmConversionAndChunkSplittingPreserveSamples() {
        let inputSamples: [Int16] = [0, 32767, -32768, 16384, -16384]
        var pcm = Data()
        for sample in inputSamples {
            var le = sample.littleEndian
            withUnsafeBytes(of: &le) { pcm.append(contentsOf: $0) }
        }
        let floats = LocalSenseVoiceEngine.pcm16LEToFloatSamples(pcm)
        #expect(floats.count == 5)
        #expect(floats[0] == 0.0)
        #expect(abs(floats[1] - (32767.0 / 32768.0)) < 0.0001)
        #expect(floats[2] == -1.0)
        #expect(abs(floats[3] - 0.5) < 0.0001)
        #expect(abs(floats[4] + 0.5) < 0.0001)

        // Short audio (<= 28s) stays a single chunk
        let shortAudio = [Float](repeating: 0.1, count: 16_000 * 20)
        let shortChunks = LocalSenseVoiceEngine.splitAudioIntoChunks(samples: shortAudio)
        #expect(shortChunks.count == 1)
        #expect(shortChunks[0].count == shortAudio.count)

        // 45s audio with a quiet pause around 24s splits inside the quiet region without losing samples
        let sampleRate = 16_000
        var longAudio = [Float](repeating: 0.3, count: sampleRate * 45)
        let pauseStart = sampleRate * 24
        let pauseEnd = sampleRate * 24 + sampleRate / 2
        for i in pauseStart..<pauseEnd {
            longAudio[i] = 0.0
        }
        let chunks = LocalSenseVoiceEngine.splitAudioIntoChunks(samples: longAudio)
        #expect(chunks.count == 2)
        #expect(chunks[0].count + chunks[1].count == longAudio.count)
        #expect(chunks[0].count >= sampleRate * 23 && chunks[0].count <= sampleRate * 25)
    }

    @Test func cleanTranscriptStripsSenseVoiceTags() {
        let raw = "<|zh|><|NEUTRAL|><|Speech|><|withitn|>你好，今天测试一下 SenseVoice。"
        #expect(LocalSenseVoiceEngine.cleanTranscript(raw) == "你好，今天测试一下 SenseVoice。")
        #expect(LocalSenseVoiceEngine.cleanTranscript("  <|en|><|HAPPY|>  Hello world!  ") == "Hello world!")
        #expect(LocalSenseVoiceEngine.cleanTranscript("<|nospeech|><|BGM|>") == "")
        #expect(LocalSenseVoiceEngine.cleanTranscript("普通文本，不含标签。") == "普通文本，不含标签。")
    }

    @Test func asrProfileLocalSenseVoiceRoundTripsAndDefaultsLanguageToAuto() throws {
        var profile = ASRProfile.localSenseVoiceDefault()
        profile.localLanguage = "zh"
        let encoded = try JSONEncoder().encode(profile)
        let decoded = try JSONDecoder().decode(ASRProfile.self, from: encoded)
        #expect(decoded.vendor == .local)
        #expect(decoded.kind == .localSenseVoice)
        #expect(decoded.model == LocalASRModelID.senseVoiceSmall)
        #expect(decoded.localLanguage == "zh")
        #expect(decoded.summarySubtitle == "SenseVoice Small · 中文")

        let legacyJSON = """
        {
          "name": "SenseVoice",
          "enabled": true,
          "kind": "localSenseVoice",
          "model": "sense-voice-small-int8"
        }
        """
        let legacyDecoded = try JSONDecoder().decode(ASRProfile.self, from: Data(legacyJSON.utf8))
        #expect(legacyDecoded.vendor == .local)
        #expect(legacyDecoded.localLanguage == "auto")
        #expect(legacyDecoded.summarySubtitle == "SenseVoice Small · 自动语言")
    }

    @Test func localErrorSummariesAreSanitized() {
        #expect(LogSanitizer.safeErrorSummary(ASRError.localModelNotInstalled) == "ASRError.localModelNotInstalled")
        let summary = LogSanitizer.safeErrorSummary(ASRError.localInferenceFailed("bad sk-secret9999999999"))
        #expect(summary.hasPrefix("ASRError.localInferenceFailed("))
        #expect(!summary.contains("sk-secret9999999999"))
        #expect(ASRError.localModelNotInstalled.errorDescription?.contains("设置 → 模型") == true)
    }

    @Test func localSenseVoiceWorksInFailoverQueue() async throws {
        let localProfile = ASRProfile.localSenseVoiceDefault(name: "本地 SenseVoice")
        // Note: ASRFailoverExecutor filters by profile.hasValidCredentials (which checks default dir on disk).
        // Verify cloud failure falls back to local when local assets are present, and verify local's
        // isReady gate matches asset presence.
        #expect(localProfile.isReady(localAssetCheck: { _ in false }) == false)
        #expect(localProfile.isReady(localAssetCheck: { _ in true }) == true)

        var cloud = ASRProfile.bailianDefault(name: "云端百炼")
        cloud.apiKey = "dummy-key"

        if LocalASRManager.isAssetReady() {
            let result = try await ASRFailoverExecutor.execute(
                profiles: [cloud, localProfile],
                fullPCM: Data([1, 2, 3, 4]),
                remainingPCM: Data(),
                primaryStreamingSession: nil,
                bufferedRunner: { profile, _ in
                    if profile.kind == .bailianMultimodal {
                        throw ASRError.timeout
                    }
                    return "本地兜底成功"
                }
            )
            #expect(result.text == "本地兜底成功")
            #expect(result.providerName == "本地 SenseVoice")
            #expect(result.didFallback == true)
        } else {
            let soleCloud = try await ASRFailoverExecutor.execute(
                profiles: [cloud, localProfile],
                fullPCM: Data([1, 2, 3, 4]),
                remainingPCM: Data(),
                primaryStreamingSession: nil,
                bufferedRunner: { _, _ in "云端成功" }
            )
            #expect(soleCloud.text == "云端成功")
            #expect(soleCloud.didFallback == false)
        }
    }

    @Test func realDynamicLibrarySmokeTestWhenScratchDylibExists() throws {
        guard let rawPath = ProcessInfo.processInfo.environment["DOTSAY_LOCAL_ASR_SMOKE_LIB_DIR"],
              !rawPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        let smokeLib = URL(fileURLWithPath: rawPath, isDirectory: true)
        guard FileManager.default.fileExists(atPath: smokeLib.appendingPathComponent("libsherpa-onnx-c-api.dylib").path) else {
            return
        }
        let result = try LocalSenseVoiceEngine.smokeTestBridge(runtimeLibDir: smokeLib)
        #expect(result.version == "2.0.4")
        #expect(result.nilOnMissingModel == true)
    }
}
