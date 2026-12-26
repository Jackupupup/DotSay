import Foundation
import Combine

// Decoding-only compatibility for pre-v4 configurations. Local inference is no longer available.
public enum LocalASRModelID { public static let senseVoiceSmall = "sensevoice-small" }
public enum LocalASRLanguage: String, CaseIterable, Identifiable, Sendable { case auto; public var id: String { rawValue }; var displayName: String { "自动" }; static func displayShortName(for _: String) -> String { "自动" } }
public enum LocalASRInstallState: Equatable, Sendable { case ready(Int64), notInstalled, downloading(stage: String, progress: Double?, received: Int64, total: Int64?), verifying(stage: String), failed(String); var isReady: Bool { if case .ready = self { return true }; return false } }
@MainActor public final class LocalASRManager: ObservableObject {
    public static let shared = LocalASRManager()
    @Published public private(set) var installState: LocalASRInstallState = .notInstalled
    private init() {}
    public func refreshInstallState() {}
    public func startDownload(completion: (() -> Void)? = nil) { completion?() }
    public func cancelDownload() {}
    public func deleteInstalledFiles() { installState = .notInstalled }
    public static func isAssetReady(modelID: String) -> Bool { false }
}
public final class LocalSenseVoiceEngine {
    public static let shared = LocalSenseVoiceEngine()
    private init() {}
    public func warmUpAndTest(modelID: String, language: String) async throws -> Int { throw ASRError.localInferenceFailed("local inference removed") }
    public func transcribe(pcmData: Data, modelID: String, language: String) async throws -> String { throw ASRError.localInferenceFailed("local inference removed") }
    public func unloadImmediately() {}
}

extension ASRProfile {
    public static func localSenseVoiceDefault(name: String = "本地模型（已移除）") -> ASRProfile {
        ASRProfile(name: name, enabled: false, vendor: .local, kind: .localSenseVoice, model: LocalASRModelID.senseVoiceSmall)
    }
}
