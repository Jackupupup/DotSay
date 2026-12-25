import Foundation
import AppKit
import Combine

public enum CoordinatorIconState: Equatable {
    case idle
    case recording
    case processing
    case attention
}

@MainActor
public final class DictationCoordinator: ObservableObject {
    public let configStore: ConfigStore
    public let historyStore: HistoryStore
    public let hudController = HUDPanelController()
    public let inputMonitor = GlobalInputMonitor()

    @Published public private(set) var iconState: CoordinatorIconState = .idle
    @Published public private(set) var statusText: String = "就绪"
    @Published public private(set) var hasLastRecording: Bool = false
    @Published public private(set) var hasRetryableFailedAudio: Bool = false

    public var recentHistory: [String] {
        historyStore.entries.prefix(10).map(\.finalText)
    }

    private struct RecordedAudioSnapshot {
        let pcm: Data
        let context: ActiveInputContext?
        let capturedAt: Date
    }

    private let stateMachine: TriggerStateMachine
    private let audioEngine = AudioCaptureEngine()
    private let audioDucker = SystemAudioDucker()
    private let historyURL: URL

    private var activeASRSession: StreamingASRSession?
    private var activePrePolisher: SpeculativeLLMPrePolisher?
    private let pcmBufferLock = NSLock()
    private var recordedPCM = Data()
    private var sessionSoundGeneration: UInt64 = 0
    private var isCallCoexistenceSession = false
    private var diagnosticSession = UUID()
    private var recordingStartedAt: Date?
    private var pendingContext: ActiveInputContext?
    private var lastRecordedAudio: RecordedAudioSnapshot?
    private var permissionRecoveryTimer: Timer?
    private var duckingDelayTask: Task<Void, Never>?
    private var tailStopTask: Task<Void, Never>?
    private var activePipelineTask: Task<Void, Never>?
    private var wakeObserver: NSObjectProtocol?
    private var cancellables = Set<AnyCancellable>()

    private static let tunedHoldThresholdSeconds: TimeInterval = 0.35
    private static let tunedDebounceSeconds: TimeInterval = 0.0
    private static let releaseTailBufferNs: UInt64 = 150_000_000

    public init(configStore: ConfigStore = ConfigStore()) {
        self.configStore = configStore
        self.historyURL = configStore.fileURL
            .deletingLastPathComponent()
            .appendingPathComponent("history.json", isDirectory: false)
        self.historyStore = HistoryStore(fileURL: historyURL)
        self.stateMachine = TriggerStateMachine(
            holdThresholdSeconds: Self.tunedHoldThresholdSeconds,
            debounceSeconds: Self.tunedDebounceSeconds
        )

        bindConfig()
        bindInputMonitor()
    }

    public func start() {
        applyConfigToComponents(configStore.config)
        restartInputMonitor()

        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    guard let self = self, !self.stateMachine.isBusy else { return }
                    self.restartInputMonitor()
                }
            }
        }
    }

    public func shutdown() {
        stopPermissionRecoveryTimer()
        if let observer = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            wakeObserver = nil
        }
        cancelActiveSession(playSound: false, showToast: false)
        LocalSenseVoiceEngine.shared.unloadImmediately()
        duckingDelayTask?.cancel()
        duckingDelayTask = nil
        audioDucker.restoreImmediately()
        inputMonitor.stop()
    }

    @discardableResult
    public func restartInputMonitor() -> Bool {
        inputMonitor.stop()
        let ok = inputMonitor.start()
        updatePermissionRecoveryTimer()
        refreshIdleState()
        return ok
    }

    private func updatePermissionRecoveryTimer() {
        if inputMonitor.tapMode == .active {
            stopPermissionRecoveryTimer()
            return
        }
        guard permissionRecoveryTimer == nil else { return }
        permissionRecoveryTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                if self.inputMonitor.tapMode == .active {
                    self.stopPermissionRecoveryTimer()
                    return
                }
                let canUpgradeToActive = PermissionManager.accessibilityGranted
                let canStartListenOnly = self.inputMonitor.tapMode == .stopped && PermissionManager.inputMonitoringGranted
                if canUpgradeToActive || canStartListenOnly {
                    _ = self.restartInputMonitor()
                }
            }
        }
    }

    private func stopPermissionRecoveryTimer() {
        permissionRecoveryTimer?.invalidate()
        permissionRecoveryTimer = nil
    }

    public func setCapturingShortcut(_ capturing: Bool) {
        inputMonitor.setCapturingShortcut(capturing)
    }

    public func startCapturingMouseButton(onCaptured: @escaping (MouseTriggerButton) -> Void) {
        inputMonitor.startCapturingMouseButton(onCaptured: onCaptured)
    }

    public func stopCapturingMouseButton() {
        inputMonitor.stopCapturingMouseButton()
    }

    private func bindConfig() {
        configStore.$config
            .receive(on: DispatchQueue.main)
            .sink { [weak self] cfg in
                self?.applyConfigToComponents(cfg)
            }
            .store(in: &cancellables)

        LocalASRManager.shared.$installState
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self = self, !self.stateMachine.isBusy else { return }
                self.refreshIdleState()
            }
            .store(in: &cancellables)
    }

    private func applyConfigToComponents(_ cfg: AppConfig) {
        stateMachine.holdThresholdSeconds = Self.tunedHoldThresholdSeconds
        stateMachine.debounceSeconds = Self.tunedDebounceSeconds
        inputMonitor.updateConfig(cfg.trigger)
        if !stateMachine.isBusy {
            refreshIdleState()
        }
    }

    private func bindInputMonitor() {
        inputMonitor.onPressDown = { [weak self] source in
            self?.handlePressDown(source: source)
        }
        inputMonitor.onPressUp = { [weak self] source in
            self?.handlePressUp(source: source)
        }
        inputMonitor.onCancel = { [weak self] in
            self?.handleCancel()
        }
        inputMonitor.onChordedKey = { [weak self] in
            self?.handleChordedKey()
        }
        inputMonitor.onTapStatusChanged = { [weak self] _ in
            DispatchQueue.main.async {
                self?.refreshIdleState()
            }
        }
    }

    private func handlePressDown(source: TriggerSource) {
        guard let action = stateMachine.handlePressDown(source: source) else { return }
        execute(action)
    }

    private func handlePressUp(source: TriggerSource) {
        guard let action = stateMachine.handlePressUp(source: source) else { return }
        execute(action)
    }

    private func handleCancel() {
        guard let action = stateMachine.handleCancel() else { return }
        execute(action)
    }

    private func handleChordedKey() {
        guard let action = stateMachine.handleChordedWithOtherKey() else { return }
        execute(action)
    }

    private func execute(_ action: TriggerAction) {
        switch action {
        case .startRecording(let mode):
            beginRecording(mode: mode)
        case .switchToHandsFree:
            hudController.showRecording(mode: .handsFree)
        case .finishRecording:
            finishRecordingAndProcess()
        case .cancelRecording(let reason):
            let shouldToast = (reason == .userCancelled)
            let playSound = (reason == .userCancelled)
            cancelActiveSession(playSound: playSound, showToast: shouldToast)
        }
    }

    private func beginRecording(mode: RecordingMode) {
        diagnosticSession = UUID()
        DiagnosticLogStore.shared.recordFocus("recording_requested", session: diagnosticSession, extra: [
            "microphoneGranted": String(PermissionManager.microphoneGranted),
            "inputMonitoringGranted": String(PermissionManager.inputMonitoringGranted)
        ])
        guard PermissionManager.accessibilityGranted else {
            DiagnosticLogStore.shared.record("recording_blocked", session: diagnosticSession, ["reason": "accessibility_denied"])
            stateMachine.reset()
            inputMonitor.setBusy(false)
            hudController.showToast("请先在「设置 → 通用」授予辅助功能权限", isWarning: true, duration: 2.2)
            refreshIdleState()
            return
        }

        guard PermissionManager.microphoneGranted else {
            DiagnosticLogStore.shared.record("recording_blocked", session: diagnosticSession, ["reason": "microphone_denied"])
            stateMachine.reset()
            inputMonitor.setBusy(false)
            PermissionManager.requestMicrophone { [weak self] granted in
                if !granted {
                    self?.hudController.showToast("请先在设置中授予麦克风权限", isWarning: true)
                }
            }
            refreshIdleState()
            return
        }

        guard configStore.config.hasAnyValidASRProfile else {
            DiagnosticLogStore.shared.record("recording_blocked", session: diagnosticSession, ["reason": "no_asr_profile"])
            stateMachine.reset()
            inputMonitor.setBusy(false)
            hudController.showToast("请先在「模型」页添加并启用听写模型", isWarning: true, duration: 2.0)
            refreshIdleState()
            return
        }

        let behavior = configStore.config.behavior
        let targetHogged = AudioDeviceManager.isTargetInputDeviceHogged(forUID: behavior.selectedInputDeviceUID)
        let otherAppUsingMic = AudioDeviceManager.isAnotherProcessUsingMicrophone()
        let audioPolicy = CallCoexistenceDecision.resolve(
            otherAppUsingMic: otherAppUsingMic,
            targetDeviceHogged: targetHogged,
            configuredDucking: behavior.audioDucking,
            configuredPlaySounds: behavior.playSoundEffects
        )

        if audioPolicy.shouldAbortAsOccupied {
            DiagnosticLogStore.shared.record("recording_blocked", session: diagnosticSession, ["reason": "microphone_occupied"])
            pendingContext = nil
            isCallCoexistenceSession = false
            stateMachine.reset()
            inputMonitor.setBusy(false)
            hudController.showToast(
                AudioCaptureError.microphoneOccupied.localizedDescription,
                style: .warning,
                duration: 2.0
            )
            refreshIdleState()
            return
        }

        if let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier {
            AXTextReader.enableEnhancedAccessibilityIfNeeded(pid: frontPID)
        }
        let willUseLLM = configStore.config.llmPipeline.enabled
            && configStore.config.llmPipeline.profiles.contains { $0.enabled && $0.hasValidCredentials }
        pendingContext = ActiveContextReader.capture(
            includeAppName: behavior.includeAppContext,
            includeCursorContext: willUseLLM && behavior.includeCursorContext
        )

        inputMonitor.setBusy(true)
        iconState = .recording
        statusText = "录音中…"
        recordingStartedAt = Date()
        isCallCoexistenceSession = audioPolicy.isCallCoexistence

        pcmBufferLock.lock()
        recordedPCM.removeAll(keepingCapacity: false)
        pcmBufferLock.unlock()

        duckingDelayTask?.cancel()
        duckingDelayTask = nil
        tailStopTask?.cancel()
        tailStopTask = nil
        activePipelineTask?.cancel()
        activePipelineTask = nil
        activePrePolisher?.cancel()
        activePrePolisher = nil
        sessionSoundGeneration &+= 1
        let startGeneration = sessionSoundGeneration
        audioDucker.restoreImmediately()
        if audioPolicy.shouldPlayChimes {
            SoundFeedback.playStart(behavior: behavior)
        }
        if audioPolicy.effectiveDucking != .off {
            let duckMode = audioPolicy.effectiveDucking
            duckingDelayTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard let self = self, !Task.isCancelled, self.stateMachine.isRecordingActive else { return }
                self.audioDucker.apply(mode: duckMode)
            }
        }
        hudController.showRecording(mode: mode)

        var streamingSession: StreamingASRSession?
        if let primary = configStore.config.primaryASRProfile, primary.kind == .doubaoStreaming {
            let prePolisher: SpeculativeLLMPrePolisher?
            if willUseLLM && configStore.config.llmPipeline.speculativePrePolish {
                prePolisher = SpeculativeLLMPrePolisher(
                    pipeline: configStore.config.llmPipeline,
                    context: pendingContext
                )
            } else {
                prePolisher = nil
            }
            activePrePolisher = prePolisher

            let doubao = DoubaoStreamingASRSession(profile: primary)
            doubao.start { [weak self, weak prePolisher] partial in
                self?.hudController.updatePartialText(partial)
                prePolisher?.updatePartialText(partial)
            }
            streamingSession = doubao
        }
        activeASRSession = streamingSession

        let willPlayStartSound = audioPolicy.shouldPlayChimes
            && behavior.soundVolume > 0.001
        let initialMuteMs = (willPlayStartSound && AudioDeviceManager.isDefaultOutputBuiltInSpeaker()) ? 85 : 0
        if let inputVol = AudioDeviceManager.inputVolumeScalar(forUID: behavior.selectedInputDeviceUID),
           inputVol < 0.25 {
            NSLog("[DotSay] Low macOS microphone input volume detected: %.0f%% (AGC compensating).", inputVol * 100)
        }

        do {
            try audioEngine.start(
                preferredDeviceUID: behavior.selectedInputDeviceUID,
                initialMuteDurationMs: initialMuteMs,
                otherAppUsingMic: audioPolicy.isCallCoexistence,
                onPCMChunk: { [weak self, weak streamingSession] chunk in
                    self?.appendRecordedPCM(chunk)
                    streamingSession?.sendAudioChunk(chunk)
                },
                onAudioLevel: { [weak self] level in
                    DispatchQueue.main.async {
                        self?.hudController.updateLevel(level)
                    }
                },
                onCaptureInterrupted: { [weak self] error in
                    Task { @MainActor [weak self] in
                        self?.handleCaptureInterruption(error, generation: startGeneration)
                    }
                }
            )
        } catch {
            DiagnosticLogStore.shared.record("recording_failed", session: diagnosticSession, ["errorType": String(describing: type(of: error)), "errorCode": String((error as NSError).code)])
            duckingDelayTask?.cancel()
            duckingDelayTask = nil
            pendingContext = nil
            isCallCoexistenceSession = false
            audioDucker.restore()
            streamingSession?.cancel()
            activeASRSession = nil
            activePrePolisher?.cancel()
            activePrePolisher = nil
            clearRecordedPCM()
            stateMachine.reset()
            inputMonitor.setBusy(false)
            hudController.showToast(error.localizedDescription, style: .warning, duration: 2.0)
            refreshIdleState()
        }
    }

    private func appendRecordedPCM(_ chunk: Data) {
        pcmBufferLock.lock()
        recordedPCM.append(chunk)
        pcmBufferLock.unlock()
    }

    private func takeRecordedPCM(tail: Data) -> Data {
        pcmBufferLock.lock()
        var full = recordedPCM
        recordedPCM.removeAll(keepingCapacity: false)
        pcmBufferLock.unlock()
        if !tail.isEmpty {
            full.append(tail)
        }
        return full
    }

    private func clearRecordedPCM() {
        pcmBufferLock.lock()
        recordedPCM.removeAll(keepingCapacity: false)
        pcmBufferLock.unlock()
    }

    private func finishRecordingAndProcess() {
        let stopTimestamp = Date()
        duckingDelayTask?.cancel()
        duckingDelayTask = nil
        tailStopTask?.cancel()
        tailStopTask = nil
        sessionSoundGeneration &+= 1
        let generation = sessionSoundGeneration
        let wasCallCoexistence = isCallCoexistenceSession
        isCallCoexistenceSession = false
        let behaviorSnapshot = configStore.config.behavior

        let cfg = configStore.config
        guard cfg.hasAnyValidASRProfile else {
            _ = audioEngine.stop()
            clearRecordedPCM()
            audioDucker.restore()
            activeASRSession?.cancel()
            activeASRSession = nil
            activePrePolisher?.cancel()
            activePrePolisher = nil
            pendingContext = nil
            stateMachine.completeProcessing()
            inputMonitor.setBusy(false)
            hudController.hide()
            refreshIdleState()
            return
        }

        // Transition capsule immediately so release feels instantaneous while we capture 150ms tail audio.
        iconState = .processing
        statusText = "识别中…"
        hudController.showProcessing(stage: "识别中")
        activePrePolisher?.notifyRecordingFinishing()

        tailStopTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.releaseTailBufferNs)
            guard let self = self,
                  !Task.isCancelled,
                  self.sessionSoundGeneration == generation,
                  self.stateMachine.state == .processing else {
                return
            }
            self.tailStopTask = nil

            let remainingPCM = self.audioEngine.stop()
            let hadAudioFrames = self.audioEngine.receivedAnyAudioFrames
            let hadNonZeroAudio = self.audioEngine.receivedNonZeroAudio
            let fullPCM = self.takeRecordedPCM(tail: remainingPCM)
            let streamingSession = self.activeASRSession
            self.activeASRSession = nil
            let prePolisher = self.activePrePolisher
            let capturedContext = self.pendingContext
            self.pendingContext = nil

            if !fullPCM.isEmpty && hadNonZeroAudio {
                self.lastRecordedAudio = RecordedAudioSnapshot(
                    pcm: fullPCM,
                    context: capturedContext,
                    capturedAt: Date()
                )
                self.hasLastRecording = true
            }

            self.audioDucker.restore { [weak self] in
                guard !wasCallCoexistence else { return }
                Task { @MainActor [weak self] in
                    guard let self = self, self.sessionSoundGeneration == generation else { return }
                    SoundFeedback.playStop(behavior: behaviorSnapshot)
                }
            }

            DiagnosticLogStore.shared.record("recording_finished", session: self.diagnosticSession, [
                "audioBytes": String(fullPCM.count), "hadFrames": String(hadAudioFrames), "hadNonZeroAudio": String(hadNonZeroAudio)
            ])
            if fullPCM.isEmpty || !hadNonZeroAudio {
                streamingSession?.cancel()
                prePolisher?.cancel()
                if self.activePrePolisher === prePolisher {
                    self.activePrePolisher = nil
                }
                self.stateMachine.completeProcessing()
                self.inputMonitor.setBusy(false)
                let occupied = wasCallCoexistence
                    || AudioDeviceManager.isTargetInputDeviceHogged(forUID: cfg.behavior.selectedInputDeviceUID)
                    || AudioDeviceManager.isAnotherProcessUsingMicrophone()
                let inputMuted = AudioDeviceManager.isInputMuted(forUID: cfg.behavior.selectedInputDeviceUID)
                if let captureErr = AudioCaptureError.classifySilentCapture(
                    hadAudioFrames: hadAudioFrames,
                    hadNonZeroAudio: hadNonZeroAudio,
                    inputMuted: inputMuted,
                    occupied: occupied
                ) {
                    let duration: TimeInterval = (captureErr == .noAudioInput) ? 1.8 : 2.0
                    self.hudController.showToast(captureErr.localizedDescription, style: .warning, duration: duration)
                } else {
                    self.hudController.showToast("未识别到语音", style: .error, duration: 1.2)
                }
                self.refreshIdleState()
                return
            }

            await self.runTranscriptionPipeline(
                fullPCM: fullPCM,
                remainingPCM: remainingPCM,
                streamingSession: streamingSession,
                capturedContext: capturedContext,
                stopTimestamp: stopTimestamp,
                requireProcessingState: true,
                prePolisher: prePolisher
            )
        }
    }

    public func retryLastFailedTranscription() {
        retranscribeLastRecording()
    }

    public func retranscribeLastRecording() {
        guard let latest = lastRecordedAudio,
              !latest.pcm.isEmpty,
              configStore.config.hasAnyValidASRProfile,
              stateMachine.beginExternalProcessing() else {
            return
        }

        inputMonitor.setBusy(true)
        iconState = .processing
        diagnosticSession = UUID()
        statusText = "重新识别中…"
        hudController.showProcessing(stage: "重新识别中")

        activePipelineTask?.cancel()
        let session = diagnosticSession
        activePipelineTask = Task { @MainActor [weak self] in
            guard let self = self else { return }
            defer {
                if self.diagnosticSession == session {
                    self.activePipelineTask = nil
                }
            }
            await self.runTranscriptionPipeline(
                fullPCM: latest.pcm,
                remainingPCM: Data(),
                streamingSession: nil,
                capturedContext: latest.context,
                stopTimestamp: Date(),
                requireProcessingState: true,
                prePolisher: nil
            )
        }
    }

    private func runTranscriptionPipeline(
        fullPCM: Data,
        remainingPCM: Data,
        streamingSession: StreamingASRSession?,
        capturedContext: ActiveInputContext?,
        stopTimestamp: Date,
        requireProcessingState: Bool,
        prePolisher: SpeculativeLLMPrePolisher? = nil
    ) async {
        defer {
            prePolisher?.cancel()
            if self.activePrePolisher === prePolisher {
                self.activePrePolisher = nil
            }
        }
        let cfg = configStore.config
        let session = diagnosticSession
        let diagnostics = DiagnosticLogStore.shared
        diagnostics.record("pipeline_started", session: session, ["audioBytes": String(fullPCM.count)])
        do {
            let asrResult = try await ASRFailoverExecutor.execute(
                profiles: cfg.asrProfiles,
                fullPCM: fullPCM,
                remainingPCM: remainingPCM,
                primaryStreamingSession: streamingSession,
                onSwitchingProvider: { [weak self] backupName in
                    Task { @MainActor [weak self] in
                        self?.statusText = "切换 \(backupName)…"
                        self?.hudController.showProcessing(stage: "切换 \(backupName)…")
                    }
                }
            )

            guard !requireProcessingState || self.stateMachine.state == .processing else { return }

            if asrResult.didFallback {
                prePolisher?.cancel()
            }

            diagnostics.record("asr_finished", session: session, ["chars": String(asrResult.text.count), "fallback": String(asrResult.didFallback)])
            guard !asrResult.text.isEmpty else {
                self.hasRetryableFailedAudio = false
                if requireProcessingState {
                    self.stateMachine.completeProcessing()
                }
                self.inputMonitor.setBusy(false)
                if let inputVol = AudioDeviceManager.inputVolumeScalar(forUID: cfg.behavior.selectedInputDeviceUID),
                   inputVol < 0.25 {
                    let pct = Int((inputVol * 100).rounded())
                    self.hudController.showToast("未识别到语音（系统麦克风音量仅 \(pct)%）", style: .error, duration: 2.0)
                } else {
                    self.hudController.showToast("未识别到语音", style: .error, duration: 1.2)
                }
                self.refreshIdleState()
                return
            }

            let asrElapsed = Date().timeIntervalSince(stopTimestamp)
            var finalText = asrResult.text
            var usedFallback = asrResult.didFallback
            var usedLLMProviderName: String?
            var llmElapsed: Double?
            var warningMessage: String?
            var prePolishOutcome = "none"

            if cfg.llmPipeline.enabled {
                let hasLLM = cfg.llmPipeline.profiles.contains { $0.enabled && $0.hasValidCredentials }
                if hasLLM {
                    let llmStart = Date()
                    var llmResult: LLMCorrectionResult?

                    if !asrResult.didFallback, let prePolisher = prePolisher {
                        let alreadyCached = prePolisher.hasReadyResult(
                            for: asrResult.text,
                            currentPipeline: cfg.llmPipeline
                        )
                        if !alreadyCached {
                            self.statusText = "AI 润色中"
                            self.hudController.showProcessing(stage: "AI 润色中")
                        }
                        if let resolved = await prePolisher.resolve(
                            finalASRText: asrResult.text,
                            currentPipeline: cfg.llmPipeline
                        ) {
                            llmResult = resolved.correction
                            prePolishOutcome = resolved.hitKind.rawValue
                        } else {
                            guard !requireProcessingState || self.stateMachine.state == .processing else { return }
                            if alreadyCached {
                                self.statusText = "AI 润色中"
                                self.hudController.showProcessing(stage: "AI 润色中")
                            }
                            prePolishOutcome = "miss"
                        }
                    }

                    if llmResult == nil {
                        self.statusText = "AI 润色中"
                        self.hudController.showProcessing(stage: "AI 润色中")
                        llmResult = await LLMCorrector.correctWithFailover(
                            text: asrResult.text,
                            pipeline: cfg.llmPipeline,
                            context: capturedContext,
                            onSwitchingProvider: { [weak self] backupName in
                                Task { @MainActor [weak self] in
                                    self?.statusText = "切换 \(backupName)…"
                                    self?.hudController.showProcessing(stage: "切换 \(backupName)…")
                                }
                            }
                        )
                    }

                    llmElapsed = Date().timeIntervalSince(llmStart)
                    if let result = llmResult {
                        if result.allFailed {
                            warningMessage = "AI 失败，已输出原文"
                        } else {
                            finalText = result.text
                            usedLLMProviderName = result.providerName
                            if result.didFallback {
                                usedFallback = true
                            }
                        }
                    }
                }
            }

            guard !requireProcessingState || self.stateMachine.state == .processing else { return }

            finalText = finalText.trimmingCharacters(in: .whitespacesAndNewlines)

            self.hasRetryableFailedAudio = false

            let elapsed = Date().timeIntervalSince(stopTimestamp)
            let llmTimingLabel = llmElapsed.map { String(format: "%.2fs", $0) } ?? "skipped"
            NSLog(
                "[DotSay] Pipeline completed: total=%.2fs, asr=%.2fs, llm=%@, prePolish=%@, asrModel=%@, llmModel=%@",
                elapsed,
                asrElapsed,
                llmTimingLabel,
                prePolishOutcome,
                asrResult.providerName,
                usedLLMProviderName ?? "none"
            )
            let focusedInput = AXTextReader.focusedInputState()
            let clipboardFallbackEnabled = cfg.behavior.copyToClipboardWhenNoTextInput
            var didCopyOnly = clipboardFallbackEnabled && focusedInput == .noneditable
            var pasteResult: PasteResult?
            diagnostics.recordFocus("delivery_decision", session: session, extra: [
                "focusedInput": focusedInput.rawValue,
                "copyWhenNoInput": String(clipboardFallbackEnabled),
                "chars": String(finalText.count),
                "elapsedMs": String(Int(elapsed * 1000)),
                "prePolish": prePolishOutcome,
                "llmFailed": String(warningMessage != nil)
            ])

            if !finalText.isEmpty {
                if didCopyOnly {
                    SmartPaster.copyOnly(finalText)
                    pasteResult = PasteResult(text: finalText, method: .copiedFallback)
                    diagnostics.record("delivery", session: session, ["method": "copiedFallback", "outcome": "no_editable_input_detected"])
                } else {
                    let result = await SmartPaster.insertSanitized(
                        finalText,
                        restoreDelayMs: cfg.behavior.pasteRestoreDelayMs,
                        diagnosticSession: session,
                        keepClipboardAfterPaste: clipboardFallbackEnabled
                    )
                    pasteResult = result
                    didCopyOnly = result.method == .copiedFallback
                }
                self.historyStore.record(HistoryEntry(
                    finalText: finalText,
                    rawASRText: asrResult.text,
                    elapsedSeconds: elapsed,
                    asrElapsedSeconds: asrElapsed,
                    llmElapsedSeconds: llmElapsed,
                    appName: capturedContext?.appName,
                    asrModelName: asrResult.providerName,
                    llmModelName: usedLLMProviderName,
                    copiedOnly: didCopyOnly
                ))
            }

            guard !Task.isCancelled, self.diagnosticSession == session,
                  !requireProcessingState || self.stateMachine.state == .processing else { return }
            if requireProcessingState {
                self.stateMachine.completeProcessing()
            }
            self.inputMonitor.setBusy(false)
            self.refreshIdleState()

            let notice = DictationNotice.completion(
                result: pasteResult,
                warning: warningMessage,
                usedFallback: usedFallback,
                elapsed: cfg.behavior.showElapsedTime ? elapsed : nil
            )
            if let notice {
                self.hudController.showToast(notice.message, style: notice.style, duration: notice.duration)
            } else {
                self.hudController.hide()
            }
        } catch ASRError.cancelled {
            diagnostics.record("pipeline_cancelled", session: session)
            if requireProcessingState {
                self.stateMachine.completeProcessing()
            }
            self.inputMonitor.setBusy(false)
            self.hudController.hide()
            self.refreshIdleState()
        } catch {
            diagnostics.record("pipeline_failed", session: session, ["errorType": String(describing: type(of: error)), "errorCode": String((error as NSError).code)])
            if !fullPCM.isEmpty {
                self.lastRecordedAudio = RecordedAudioSnapshot(
                    pcm: fullPCM,
                    context: capturedContext,
                    capturedAt: Date()
                )
                self.hasLastRecording = true
                self.hasRetryableFailedAudio = true
            }
            if requireProcessingState {
                self.stateMachine.completeProcessing()
            }
            self.inputMonitor.setBusy(false)
            let message = fullPCM.isEmpty
                ? error.localizedDescription
                : "\(error.localizedDescription)（可在菜单栏重试）"
            self.hudController.showToast(message, style: .error, duration: 2.4)
            self.refreshIdleState()
        }
    }

    private func handleCaptureInterruption(_ error: AudioCaptureError, generation: UInt64) {
        guard sessionSoundGeneration == generation, stateMachine.isRecordingActive else { return }
        DiagnosticLogStore.shared.record("capture_interrupted", session: diagnosticSession, ["errorType": String(describing: type(of: error)), "errorCode": String((error as NSError).code)])
        tailStopTask?.cancel()
        tailStopTask = nil
        duckingDelayTask?.cancel()
        duckingDelayTask = nil
        sessionSoundGeneration &+= 1
        isCallCoexistenceSession = false

        let tailPCM = audioEngine.stop()
        let fullPCM = takeRecordedPCM(tail: tailPCM)
        let capturedContext = pendingContext
        pendingContext = nil
        activeASRSession?.cancel()
        activeASRSession = nil
        activePrePolisher?.cancel()
        activePrePolisher = nil
        audioDucker.restore()
        stateMachine.reset()
        inputMonitor.setBusy(false)
        recordingStartedAt = nil

        if !fullPCM.isEmpty && ASRFailoverExecutor.hasAudibleSpeech(fullPCM) {
            lastRecordedAudio = RecordedAudioSnapshot(
                pcm: fullPCM,
                context: capturedContext,
                capturedAt: Date()
            )
            hasLastRecording = true
            hasRetryableFailedAudio = true
            let message = (error == .microphoneOccupied)
                ? "麦克风被占用，可菜单栏重试"
                : "麦克风中断，可菜单栏重试"
            hudController.showToast(message, style: .warning, duration: 2.4)
        } else {
            hudController.showToast(error.localizedDescription, style: .warning, duration: 2.0)
        }
        refreshIdleState()
    }

    private func cancelActiveSession(playSound: Bool, showToast: Bool) {
        DiagnosticLogStore.shared.record("session_cancelled", session: diagnosticSession)
        tailStopTask?.cancel()
        tailStopTask = nil
        activePipelineTask?.cancel()
        activePipelineTask = nil
        _ = audioEngine.stop()
        clearRecordedPCM()
        duckingDelayTask?.cancel()
        duckingDelayTask = nil
        sessionSoundGeneration &+= 1
        let generation = sessionSoundGeneration
        let suppressSounds = isCallCoexistenceSession
        isCallCoexistenceSession = false
        let behaviorSnapshot = configStore.config.behavior
        audioDucker.restore { [weak self] in
            guard playSound && !suppressSounds else { return }
            Task { @MainActor [weak self] in
                guard let self = self, self.sessionSoundGeneration == generation else { return }
                SoundFeedback.playCancel(behavior: behaviorSnapshot)
            }
        }
        activeASRSession?.cancel()
        activeASRSession = nil
        activePrePolisher?.cancel()
        activePrePolisher = nil
        pendingContext = nil
        stateMachine.reset()
        inputMonitor.setBusy(false)
        recordingStartedAt = nil

        if showToast {
            hudController.showToast("已取消", isWarning: false, duration: 0.8)
        } else {
            hudController.hide()
        }
        refreshIdleState()
    }

    public func clearHistory() {
        historyStore.clear()
    }

    private func refreshIdleState() {
        guard !stateMachine.isBusy else { return }
        if !PermissionManager.inputMonitoringGranted && inputMonitor.tapMode == .stopped {
            iconState = .attention
            statusText = "需授予输入监控权限"
        } else if !PermissionManager.accessibilityGranted {
            iconState = .attention
            statusText = "需授予辅助功能权限（用于粘贴与拦截侧键）"
        } else if !PermissionManager.microphoneGranted {
            iconState = .attention
            statusText = "需授予麦克风权限"
        } else if !configStore.config.hasAnyValidASRProfile {
            iconState = .attention
            statusText = "需配置听写模型"
        } else {
            iconState = .idle
            statusText = "就绪"
        }
    }
}

struct DictationNotice {
    let message: String
    let style: HUDToastStyle
    let duration: TimeInterval

    static func completion(
        result: PasteResult?, warning: String?, usedFallback: Bool, elapsed: TimeInterval?
    ) -> DictationNotice? {
        if result?.pasteFailed == true {
            return DictationNotice(message: "自动粘贴失败 · 可从历史复制", style: .warning, duration: 2.2)
        }
        if let warning {
            return DictationNotice(message: warning, style: .warning, duration: 1.8)
        }
        let timing = elapsed.map { String(format: "%.1fs", $0) }
        let suffix = timing.map { " · " + $0 } ?? ""
        // Clipboard retention is a recovery option, independent of the delivery method.
        if result?.method == .copiedFallback {
            return DictationNotice(message: "已复制到剪贴板" + suffix, style: .success, duration: 1.4)
        }
        if usedFallback {
            return DictationNotice(message: "已切备用" + suffix, style: .success, duration: 1.2)
        }
        return timing.map { DictationNotice(message: $0, style: .success, duration: 0.9) }
    }
}
