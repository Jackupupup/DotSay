import CSherpaOnnxABI
import Darwin
import Foundation

final class SherpaOnnxDynamicBridge {
    typealias GetVersionStrFn = @convention(c) () -> UnsafePointer<CChar>?
    typealias CreateOfflineRecognizerFn = @convention(c) (UnsafePointer<SherpaOnnxOfflineRecognizerConfig>?) -> OpaquePointer?
    typealias DestroyOfflineRecognizerFn = @convention(c) (OpaquePointer?) -> Void
    typealias CreateOfflineStreamFn = @convention(c) (OpaquePointer?) -> OpaquePointer?
    typealias DestroyOfflineStreamFn = @convention(c) (OpaquePointer?) -> Void
    typealias AcceptWaveformOfflineFn = @convention(c) (OpaquePointer?, Int32, UnsafePointer<Float>?, Int32) -> Void
    typealias DecodeOfflineStreamFn = @convention(c) (OpaquePointer?, OpaquePointer?) -> Void
    typealias GetOfflineStreamResultFn = @convention(c) (OpaquePointer?) -> UnsafePointer<SherpaOnnxOfflineRecognizerResult>?
    typealias DestroyOfflineRecognizerResultFn = @convention(c) (UnsafePointer<SherpaOnnxOfflineRecognizerResult>?) -> Void

    // Intentionally retained for process lifetime: dlclose'ing ONNX Runtime C++ statics/thread pools
    // can crash on macOS. Model RAM is freed cleanly via DestroyOfflineRecognizer.
    private let verifiedStagingDir: URL
    private let ortHandle: UnsafeMutableRawPointer
    private let apiHandle: UnsafeMutableRawPointer

    let getVersionStr: GetVersionStrFn
    let createOfflineRecognizer: CreateOfflineRecognizerFn
    let destroyOfflineRecognizer: DestroyOfflineRecognizerFn
    let createOfflineStream: CreateOfflineStreamFn
    let destroyOfflineStream: DestroyOfflineStreamFn
    let acceptWaveformOffline: AcceptWaveformOfflineFn
    let decodeOfflineStream: DecodeOfflineStreamFn
    let getOfflineStreamResult: GetOfflineStreamResultFn
    let destroyOfflineRecognizerResult: DestroyOfflineRecognizerResultFn

    init(
        runtimeLibDir: URL,
        expectedSHA256ByFile: [String: String] = LocalASRAssetSpec.runtimeSpec().expectedExtractedSHA256
    ) throws {
        let verifiedDir = try LocalASRManager.verifyAndStageRuntimeLibraries(
            from: runtimeLibDir,
            expectedSHA256ByFile: expectedSHA256ByFile
        )
        let ortPath = verifiedDir.appendingPathComponent("libonnxruntime.dylib", isDirectory: false).path
        let apiPath = verifiedDir.appendingPathComponent("libsherpa-onnx-c-api.dylib", isDirectory: false).path

        guard let ort = dlopen(ortPath, RTLD_NOW | RTLD_LOCAL) else {
            let reason = dlerror().map { String(cString: $0) } ?? "unknown error"
            LocalASRManager.removeDirectoryRestoringPermissions(verifiedDir)
            throw LocalASRError.libraryLoadFailed("libonnxruntime.dylib (\(reason))")
        }
        guard let api = dlopen(apiPath, RTLD_NOW | RTLD_LOCAL) else {
            let reason = dlerror().map { String(cString: $0) } ?? "unknown error"
            dlclose(ort)
            LocalASRManager.removeDirectoryRestoringPermissions(verifiedDir)
            throw LocalASRError.libraryLoadFailed("libsherpa-onnx-c-api.dylib (\(reason))")
        }

        self.verifiedStagingDir = verifiedDir
        self.ortHandle = ort
        self.apiHandle = api

        func loadSymbol<T>(_ name: String, as type: T.Type) throws -> T {
            guard let ptr = dlsym(api, name) else {
                let reason = dlerror().map { String(cString: $0) } ?? "symbol not found"
                throw LocalASRError.libraryLoadFailed("\(name) (\(reason))")
            }
            return unsafeBitCast(ptr, to: T.self)
        }

        self.getVersionStr = try loadSymbol("SherpaOnnxGetVersionStr", as: GetVersionStrFn.self)
        self.createOfflineRecognizer = try loadSymbol("SherpaOnnxCreateOfflineRecognizer", as: CreateOfflineRecognizerFn.self)
        self.destroyOfflineRecognizer = try loadSymbol("SherpaOnnxDestroyOfflineRecognizer", as: DestroyOfflineRecognizerFn.self)
        self.createOfflineStream = try loadSymbol("SherpaOnnxCreateOfflineStream", as: CreateOfflineStreamFn.self)
        self.destroyOfflineStream = try loadSymbol("SherpaOnnxDestroyOfflineStream", as: DestroyOfflineStreamFn.self)
        self.acceptWaveformOffline = try loadSymbol("SherpaOnnxAcceptWaveformOffline", as: AcceptWaveformOfflineFn.self)
        self.decodeOfflineStream = try loadSymbol("SherpaOnnxDecodeOfflineStream", as: DecodeOfflineStreamFn.self)
        self.getOfflineStreamResult = try loadSymbol("SherpaOnnxGetOfflineStreamResult", as: GetOfflineStreamResultFn.self)
        self.destroyOfflineRecognizerResult = try loadSymbol("SherpaOnnxDestroyOfflineRecognizerResult", as: DestroyOfflineRecognizerResultFn.self)
    }

    var versionString: String {
        guard let cStr = getVersionStr() else { return "unknown" }
        return String(cString: cStr)
    }

    func createSenseVoiceRecognizer(
        modelPath: String,
        tokensPath: String,
        language: String,
        numThreads: Int32
    ) -> OpaquePointer? {
        let normalizedLang = language.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "auto"
            : language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        return modelPath.withCString { modelCStr in
            tokensPath.withCString { tokensCStr in
                normalizedLang.withCString { langCStr in
                    "cpu".withCString { providerCStr in
                        "greedy_search".withCString { decodingCStr in
                            var config = SherpaOnnxOfflineRecognizerConfig()
                            config.feat_config.sample_rate = 16_000
                            config.feat_config.feature_dim = 80
                            config.model_config.sense_voice.model = modelCStr
                            config.model_config.sense_voice.language = langCStr
                            config.model_config.sense_voice.use_itn = 1
                            config.model_config.tokens = tokensCStr
                            config.model_config.num_threads = numThreads
                            config.model_config.debug = 0
                            config.model_config.provider = providerCStr
                            config.decoding_method = decodingCStr
                            return createOfflineRecognizer(&config)
                        }
                    }
                }
            }
        }
    }
}

public final class LocalSenseVoiceEngine: @unchecked Sendable {
    public static let shared = LocalSenseVoiceEngine()

    private static let idleUnloadInterval: TimeInterval = 300.0
    private static let specialTagRegex: NSRegularExpression? = try? NSRegularExpression(pattern: #"<\|[^|>]+\|>"#)

    private let baseDirectoryURL: URL
    private let queue = DispatchQueue(label: "com.dotsay.local-sensevoice", qos: .userInitiated)

    private var bridge: SherpaOnnxDynamicBridge?
    private var recognizer: OpaquePointer?
    private var loadedModelPath: String?
    private var loadedLanguage: String?
    private var idleUnloadWorkItem: DispatchWorkItem?

    public init(baseDirectoryURL: URL = LocalASRManager.defaultBaseDirectoryURL) {
        self.baseDirectoryURL = baseDirectoryURL
    }

    public func transcribe(
        pcmData: Data,
        modelID: String = LocalASRModelID.senseVoiceSmall,
        language: String = "auto"
    ) async throws -> String {
        guard !pcmData.isEmpty else { return "" }
        let samples = Self.pcm16LEToFloatSamples(pcmData)
        guard !samples.isEmpty else { return "" }
        let chunks = Self.splitAudioIntoChunks(samples: samples)

        let normalizedLang = language.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "auto"
            : language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [weak self] in
                guard let self = self else {
                    continuation.resume(throwing: ASRError.cancelled)
                    return
                }
                do {
                    let (activeBridge, activeRecognizer) = try self.ensureRecognizerLocked(
                        modelID: modelID,
                        language: normalizedLang
                    )
                    var segments: [String] = []
                    segments.reserveCapacity(chunks.count)

                    for chunk in chunks where !chunk.isEmpty {
                        guard let stream = activeBridge.createOfflineStream(activeRecognizer) else {
                            throw LocalASRError.inferenceFailed("无法创建离线识别流")
                        }
                        defer { activeBridge.destroyOfflineStream(stream) }

                        chunk.withUnsafeBufferPointer { buf in
                            activeBridge.acceptWaveformOffline(stream, 16_000, buf.baseAddress, Int32(buf.count))
                        }
                        activeBridge.decodeOfflineStream(activeRecognizer, stream)

                        guard let resultPtr = activeBridge.getOfflineStreamResult(stream) else {
                            continue
                        }
                        defer { activeBridge.destroyOfflineRecognizerResult(resultPtr) }

                        if let textPtr = resultPtr.pointee.text {
                            let cleaned = Self.cleanTranscript(String(cString: textPtr))
                            if !cleaned.isEmpty {
                                segments.append(cleaned)
                            }
                        }
                    }

                    self.scheduleIdleUnloadLocked()
                    continuation.resume(returning: segments.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines))
                } catch let error as LocalASRError {
                    switch error {
                    case .notInstalled:
                        continuation.resume(throwing: ASRError.localModelNotInstalled)
                    default:
                        continuation.resume(throwing: ASRError.localInferenceFailed(error.localizedDescription))
                    }
                } catch {
                    continuation.resume(throwing: ASRError.localInferenceFailed(error.localizedDescription))
                }
            }
        }
    }

    public func warmUpAndTest(
        modelID: String = LocalASRModelID.senseVoiceSmall,
        language: String = "auto"
    ) async throws -> Int {
        guard LocalASRManager.isAssetReady(modelID: modelID, baseDirectory: baseDirectoryURL) else {
            throw ASRError.localModelNotInstalled
        }
        let start = Date()
        let silentPCM = Data(count: 9600) // 0.3s 16 kHz 16-bit mono silence
        _ = try await transcribe(pcmData: silentPCM, modelID: modelID, language: language)
        return Int(Date().timeIntervalSince(start) * 1000)
    }

    public func unloadImmediately() {
        queue.async { [weak self] in
            self?.unloadRecognizerLocked()
        }
    }

    private func ensureRecognizerLocked(
        modelID: String,
        language: String
    ) throws -> (SherpaOnnxDynamicBridge, OpaquePointer) {
        guard LocalASRManager.isAssetReady(modelID: modelID, baseDirectory: baseDirectoryURL) else {
            throw LocalASRError.notInstalled
        }

        let libDir = LocalASRManager.runtimeLibDirectoryURL(baseDirectory: baseDirectoryURL)
        let modelDir = LocalASRManager.modelDirectoryURL(modelID: modelID, baseDirectory: baseDirectoryURL)
        let modelPath = modelDir.appendingPathComponent("model.int8.onnx").path
        let tokensPath = modelDir.appendingPathComponent("tokens.txt").path

        let activeBridge: SherpaOnnxDynamicBridge
        if let existing = bridge {
            activeBridge = existing
        } else {
            let loaded = try SherpaOnnxDynamicBridge(runtimeLibDir: libDir)
            NSLog("[DotSay] Loaded sherpa-onnx runtime v%@", loaded.versionString)
            bridge = loaded
            activeBridge = loaded
        }

        if let existingRecognizer = recognizer,
           loadedModelPath == modelPath,
           loadedLanguage == language {
            return (activeBridge, existingRecognizer)
        }

        unloadRecognizerLocked()

        let threads = Int32(min(4, max(2, ProcessInfo.processInfo.activeProcessorCount / 2)))
        guard let created = activeBridge.createSenseVoiceRecognizer(
            modelPath: modelPath,
            tokensPath: tokensPath,
            language: language,
            numThreads: threads
        ) else {
            throw LocalASRError.recognizerInitFailed
        }

        recognizer = created
        loadedModelPath = modelPath
        loadedLanguage = language
        return (activeBridge, created)
    }

    private func scheduleIdleUnloadLocked() {
        idleUnloadWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.unloadRecognizerLocked()
        }
        idleUnloadWorkItem = item
        queue.asyncAfter(deadline: .now() + Self.idleUnloadInterval, execute: item)
    }

    private func unloadRecognizerLocked() {
        idleUnloadWorkItem?.cancel()
        idleUnloadWorkItem = nil
        if let rec = recognizer, let activeBridge = bridge {
            activeBridge.destroyOfflineRecognizer(rec)
            NSLog("[DotSay] Unloaded local SenseVoice recognizer to release memory.")
        }
        recognizer = nil
        loadedModelPath = nil
        loadedLanguage = nil
    }

    // MARK: - Pure Audio & Transcript Helpers

    public static func pcm16LEToFloatSamples(_ pcmData: Data) -> [Float] {
        let sampleCount = pcmData.count / 2
        guard sampleCount > 0 else { return [] }
        var output = [Float](repeating: 0, count: sampleCount)
        pcmData.withUnsafeBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            for i in 0..<sampleCount {
                let offset = i * 2
                let lo = UInt16(bytes[offset])
                let hi = UInt16(bytes[offset + 1])
                let sample = Int16(bitPattern: lo | (hi << 8))
                output[i] = max(-1.0, min(1.0, Float(sample) / 32768.0))
            }
        }
        return output
    }

    /// Splits audio longer than `maxChunkSeconds` at the lowest-energy 100 ms window
    /// between `minSplitSeconds` and `maxChunkSeconds` so long hands-free dictation
    /// stays inside SenseVoice's optimal ~30s window without clipping words.
    public static func splitAudioIntoChunks(
        samples: [Float],
        sampleRate: Int = 16_000,
        maxChunkSeconds: Int = 28,
        minSplitSeconds: Int = 20
    ) -> [[Float]] {
        let maxSamples = max(sampleRate, maxChunkSeconds * sampleRate)
        let minSplitSamples = max(sampleRate / 2, min(maxSamples - sampleRate / 2, minSplitSeconds * sampleRate))
        guard samples.count > maxSamples else {
            return [samples]
        }

        var chunks: [[Float]] = []
        var start = 0
        let windowSize = max(1, sampleRate / 10) // 100 ms window
        let stepSize = max(1, windowSize / 2)

        while start < samples.count {
            let remaining = samples.count - start
            if remaining <= maxSamples {
                chunks.append(Array(samples[start..<samples.count]))
                break
            }

            let searchStart = start + minSplitSamples
            let searchEnd = min(samples.count - windowSize, start + maxSamples - windowSize)
            var bestSplit = start + maxSamples

            if searchEnd > searchStart {
                var minEnergy = Float.greatestFiniteMagnitude
                var pos = searchStart
                while pos <= searchEnd {
                    var sumSq: Float = 0
                    for i in pos..<(pos + windowSize) {
                        let s = samples[i]
                        sumSq += s * s
                    }
                    if sumSq < minEnergy {
                        minEnergy = sumSq
                        bestSplit = pos + windowSize / 2
                    }
                    pos += stepSize
                }
            }

            if bestSplit <= start {
                bestSplit = start + maxSamples
            }
            chunks.append(Array(samples[start..<bestSplit]))
            start = bestSplit
        }

        return chunks
    }

    public static func cleanTranscript(_ raw: String) -> String {
        var text = raw
        if let regex = specialTagRegex {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func smokeTestBridge(runtimeLibDir: URL) throws -> (version: String, nilOnMissingModel: Bool) {
        let loaded = try SherpaOnnxDynamicBridge(runtimeLibDir: runtimeLibDir)
        let rec = loaded.createSenseVoiceRecognizer(
            modelPath: "/nonexistent/dotsay/model.int8.onnx",
            tokensPath: "/nonexistent/dotsay/tokens.txt",
            language: "auto",
            numThreads: 2
        )
        if let rec {
            loaded.destroyOfflineRecognizer(rec)
            return (loaded.versionString, false)
        }
        return (loaded.versionString, true)
    }
}
