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
    private let editLearner = PostPasteEditLearner()
    private let historyURL: URL

    private var activeASRSession: StreamingASRSession?
    private let pcmBufferLock = NSLock()
    private var recordedPCM = Data()
    private var sessionSoundGeneration: UInt64 = 0
    private var isCallCoexistenceSession = false
    private var recordingStartedAt: Date?
    private var pendingContext: ActiveInputContext?
    private var lastRecordedAudio: RecordedAudioSnapshot?
    private var permissionRecoveryTimer: Timer?
    private var duckingDelayTask: Task<Void, Never>?
    private var tailStopTask: Task<Void, Never>?
    private var activePipelineTask: Task<Void, Never>?
    private var wakeObserver: NSObjectProtocol?
    private var activeLearnSessionID: UUID?
    private var activeLearnBaseDictionary: DictionaryConfig?
    private var activeLearnPostDictionary: DictionaryConfig?
    private var learnJudgeTasks: [UUID: Task<Void, Never>] = [:]
    private var sessionProcessedKeys: [UUID: (reverts: Set<String>, candidates: Set<String>)] = [:]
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
        editLearner.cancel()
        for task in learnJudgeTasks.values {
            task.cancel()
        }
        learnJudgeTasks.removeAll()
        sessionProcessedKeys.removeAll()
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
        inputMonitor.onReturnKeyDown = { [weak self] in
            self?.editLearner.handleReturnKeyPressed()
        }
        inputMonitor.onTypingActivity = { [weak self] in
            self?.editLearner.handleTypingActivity()
        }
        inputMonitor.onCursorNavigation = { [weak self] in
            self?.editLearner.handleCursorNavigationActivity()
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
        guard PermissionManager.accessibilityGranted else {
            stateMachine.reset()
            inputMonitor.setBusy(false)
            hudController.showToast("请先在「设置 → 通用」授予辅助功能权限", isWarning: true, duration: 2.2)
            refreshIdleState()
            return
        }

        guard PermissionManager.microphoneGranted else {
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

        editLearner.flushAndCancel()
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
        let hotwords = activeHotwords(from: configStore.config)
        if let primary = configStore.config.primaryASRProfile, primary.kind == .doubaoStreaming {
            let doubao = DoubaoStreamingASRSession(profile: primary, hotwords: hotwords)
            doubao.start { [weak self] partial in
                self?.hudController.updatePartialText(partial)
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
            duckingDelayTask?.cancel()
            duckingDelayTask = nil
            pendingContext = nil
            isCallCoexistenceSession = false
            audioDucker.restore()
            streamingSession?.cancel()
            activeASRSession = nil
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

            if fullPCM.isEmpty || !hadNonZeroAudio {
                streamingSession?.cancel()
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
                requireProcessingState: true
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
        statusText = "重新识别中…"
        hudController.showProcessing(stage: "重新识别中")

        activePipelineTask?.cancel()
        activePipelineTask = Task { @MainActor [weak self] in
            guard let self = self else { return }
            defer { self.activePipelineTask = nil }
            await self.runTranscriptionPipeline(
                fullPCM: latest.pcm,
                remainingPCM: Data(),
                streamingSession: nil,
                capturedContext: latest.context,
                stopTimestamp: Date(),
                requireProcessingState: true
            )
        }
    }

    private func runTranscriptionPipeline(
        fullPCM: Data,
        remainingPCM: Data,
        streamingSession: StreamingASRSession?,
        capturedContext: ActiveInputContext?,
        stopTimestamp: Date,
        requireProcessingState: Bool
    ) async {
        let cfg = configStore.config
        let hotwords = activeHotwords(from: cfg)
        do {
            let asrResult = try await ASRFailoverExecutor.execute(
                profiles: cfg.asrProfiles,
                fullPCM: fullPCM,
                remainingPCM: remainingPCM,
                primaryStreamingSession: streamingSession,
                hotwords: hotwords,
                onSwitchingProvider: { [weak self] backupName in
                    Task { @MainActor [weak self] in
                        self?.statusText = "切换 \(backupName)…"
                        self?.hudController.showProcessing(stage: "切换 \(backupName)…")
                    }
                }
            )

            guard !requireProcessingState || self.stateMachine.state == .processing else { return }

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
            var semanticHits: [DictionaryHit] = []
            var llmEvaluatedHintIDs = Set<UUID>()

            if cfg.llmPipeline.enabled {
                let hasLLM = cfg.llmPipeline.profiles.contains { $0.enabled && $0.hasValidCredentials }
                if hasLLM {
                    self.statusText = "AI 润色中"
                    self.hudController.showProcessing(stage: "AI 润色中")
                    let llmHints = DictionaryPostProcessor.retrieveLLMCandidateHints(
                        for: asrResult.text,
                        config: cfg.dictionary
                    )
                    let llmStart = Date()
                    let llmResult = await LLMCorrector.correctWithFailover(
                        text: asrResult.text,
                        pipeline: cfg.llmPipeline,
                        context: capturedContext,
                        dictionaryHints: llmHints,
                        onSwitchingProvider: { [weak self] backupName in
                            Task { @MainActor [weak self] in
                                self?.statusText = "切换 \(backupName)…"
                                self?.hudController.showProcessing(stage: "切换 \(backupName)…")
                            }
                        }
                    )
                    llmElapsed = Date().timeIntervalSince(llmStart)
                    if llmResult.allFailed {
                        warningMessage = "AI 失败，已输出原文"
                    } else {
                        finalText = llmResult.text
                        usedLLMProviderName = llmResult.providerName
                        if llmResult.didFallback {
                            usedFallback = true
                        }
                        llmEvaluatedHintIDs = Set(llmHints.map(\.entryID))
                        semanticHits = DictionaryPostProcessor.detectSemanticHits(
                            rawText: asrResult.text,
                            correctedText: finalText,
                            hints: llmHints
                        )
                    }
                }
            }

            guard !requireProcessingState || self.stateMachine.state == .processing else { return }

            let activeBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            let dictResult = DictionaryPostProcessor.apply(
                to: finalText.trimmingCharacters(in: .whitespacesAndNewlines),
                config: cfg.dictionary,
                activeAppBundleID: activeBundleID,
                llmEvaluatedHintIDs: llmEvaluatedHintIDs
            )
            finalText = dictResult.text
            let allAppliedHits = semanticHits + dictResult.hits
            if !allAppliedHits.isEmpty {
                configStore.update { nextCfg in
                    _ = DictionaryAutoLearner.recordHits(allAppliedHits, into: &nextCfg.dictionary)
                }
                for hit in allAppliedHits {
                    DictionaryLearnEventLog.shared.record(DictionaryLearnEvent(
                        action: .hit,
                        source: hit.original,
                        target: hit.replacement,
                        appBundleID: activeBundleID,
                        hitKind: hit.kind.rawValue,
                        entryID: hit.entryID?.uuidString
                    ))
                }
            }

            self.hasRetryableFailedAudio = false

            let elapsed = Date().timeIntervalSince(stopTimestamp)
            let llmTimingLabel = llmElapsed.map { String(format: "%.2fs", $0) } ?? "skipped"
            NSLog(
                "[DotSay] Pipeline completed: total=%.2fs, asr=%.2fs, llm=%@, asrModel=%@, llmModel=%@",
                elapsed,
                asrElapsed,
                llmTimingLabel,
                asrResult.providerName,
                usedLLMProviderName ?? "none"
            )
            var didCopyOnly = cfg.behavior.copyToClipboardWhenNoTextInput
                && !AXTextReader.hasFocusedEditableInput()

            if !finalText.isEmpty {
                if didCopyOnly {
                    SmartPaster.copyOnly(finalText)
                } else {
                    let pasteResult = await SmartPaster.insertSanitized(
                        finalText,
                        restoreDelayMs: cfg.behavior.pasteRestoreDelayMs
                    )
                    if pasteResult.method == .copiedFallback {
                        didCopyOnly = true
                    } else if cfg.dictionary.autoLearnEnabled && !pasteResult.text.isEmpty {
                        self.editLearner.beginObservation(
                            pastedText: pasteResult.text,
                            rawASRText: asrResult.text,
                            appliedHits: allAppliedHits,
                            onRollbackSession: { [weak self] sid in
                                self?.rollbackLearnedSession(sessionID: sid)
                            }
                        ) { [weak self] observation in
                            guard let self = self else { return }
                            self.recordLearnedObservation(observation)
                        }
                    }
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

            if requireProcessingState {
                self.stateMachine.completeProcessing()
            }
            self.inputMonitor.setBusy(false)
            self.refreshIdleState()

            if let warning = warningMessage {
                self.hudController.showToast(warning, isWarning: true, duration: 1.8)
            } else if didCopyOnly && !finalText.isEmpty {
                let message = cfg.behavior.showElapsedTime
                    ? String(format: "已复制到剪贴板 · %.1fs", elapsed)
                    : "已复制到剪贴板"
                self.hudController.showToast(message, isWarning: false, duration: 1.4)
            } else if usedFallback {
                let message = cfg.behavior.showElapsedTime ? String(format: "已切备用 · %.1fs", elapsed) : "已切备用"
                self.hudController.showToast(message, isWarning: false, duration: 1.2)
            } else if cfg.behavior.showElapsedTime {
                self.hudController.showToast(String(format: "%.1fs", elapsed), isWarning: false, duration: 0.9)
            } else {
                self.hudController.hide()
            }
        } catch ASRError.cancelled {
            if requireProcessingState {
                self.stateMachine.completeProcessing()
            }
            self.inputMonitor.setBusy(false)
            self.hudController.hide()
            self.refreshIdleState()
        } catch {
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

    private func rollbackLearnedSession(sessionID: UUID) {
        learnJudgeTasks[sessionID]?.cancel()
        learnJudgeTasks.removeValue(forKey: sessionID)
        sessionProcessedKeys.removeValue(forKey: sessionID)
        guard sessionID == activeLearnSessionID,
              let base = activeLearnBaseDictionary,
              let post = activeLearnPostDictionary,
              configStore.config.dictionary == post else {
            return
        }
        activeLearnSessionID = nil
        activeLearnBaseDictionary = nil
        activeLearnPostDictionary = nil
        configStore.update { cfg in
            cfg.dictionary = base
        }
        if !stateMachine.isBusy {
            hudController.hide()
        }
    }

    private func recordSessionProcessedKeys(
        sessionID: UUID,
        keys: Set<String>,
        isRevert: Bool,
        resetSession: Bool
    ) {
        var entry = resetSession
            ? (reverts: Set<String>(), candidates: Set<String>())
            : (sessionProcessedKeys[sessionID] ?? (reverts: Set<String>(), candidates: Set<String>()))
        if isRevert {
            entry.reverts.formUnion(keys)
        } else {
            entry.candidates.formUnion(keys)
        }
        sessionProcessedKeys[sessionID] = entry
        if sessionProcessedKeys.count > 8 {
            let activeJudgeIDs = Set(learnJudgeTasks.keys)
            for key in Array(sessionProcessedKeys.keys)
            where key != sessionID && key != activeLearnSessionID && !activeJudgeIDs.contains(key) {
                sessionProcessedKeys.removeValue(forKey: key)
            }
        }
    }

    private func recordLearnedObservation(_ observation: PostPasteEditObservationResult) {
        guard !observation.pairs.isEmpty else { return }

        let currentDict = configStore.config.dictionary
        let isSameSession = (observation.sessionID == activeLearnSessionID)
        let canSupersedeSession = observation.supersededPrevious
            && isSameSession
            && activeLearnBaseDictionary != nil
            && activeLearnPostDictionary == currentDict

        let dictForMatching = canSupersedeSession ? (activeLearnBaseDictionary ?? currentDict) : currentDict
        let priorKeys = canSupersedeSession
            ? (reverts: Set<String>(), candidates: Set<String>())
            : (sessionProcessedKeys[observation.sessionID] ?? (reverts: Set<String>(), candidates: Set<String>()))

        let partition = DictionaryAutoLearner.partitionSessionPairs(
            observation.pairs,
            appliedHits: observation.appliedHits,
            config: dictForMatching,
            alreadyAppliedRevertKeys: priorKeys.reverts,
            alreadyAppliedCandidateKeys: priorKeys.candidates
        )
        let revertPairs = partition.revertPairs
        let candidatePairs = partition.candidatePairs

        // Negative-feedback reverts are applied synchronously so false-positive self-healing is immediate.
        if !revertPairs.isEmpty {
            let revertKeys = Set(revertPairs.map { DictionaryAutoLearner.pairKey(source: $0.source, target: $0.target) })
            applyLearnedPairs(
                observation: observation,
                pairs: revertPairs,
                aiApprovedImmediateKeys: [],
                contextOnlyAliasKeys: [],
                allowSupersede: canSupersedeSession,
                isRevertBatch: true,
                trackedKeys: revertKeys
            )
        }

        guard !candidatePairs.isEmpty else { return }

        let candidateAllowSupersede = canSupersedeSession && revertPairs.isEmpty
        let rawCandidateKeys = Set(candidatePairs.map { DictionaryAutoLearner.pairKey(source: $0.source, target: $0.target) })
        let newRawKeys = Set(observation.newlyCommittedPairs.map { DictionaryAutoLearner.pairKey(source: $0.source, target: $0.target) })
        let fallbackDisplayKeys: Set<String>? = candidateAllowSupersede
            ? Set(observation.newlyCommittedPairs.map { "\($0.source.lowercased())\u{1F}\($0.target)" })
            : nil

        let llmPipeline = configStore.config.llmPipeline
        let hasActiveCloudLLM = llmPipeline.enabled
            && llmPipeline.profiles.contains { $0.enabled && $0.hasValidCredentials }

        if hasActiveCloudLLM {
            let sessionID = observation.sessionID
            learnJudgeTasks[sessionID]?.cancel()
            let judgeCandidates = candidatePairs.map { pair in
                let rawAliases = observation.rawASRAliases[pair.target.lowercased()] ?? []
                return DictionaryLearnJudgeCandidate(source: pair.source, target: pair.target, rawASRAliases: rawAliases)
            }
            learnJudgeTasks[sessionID] = Task { @MainActor [weak self] in
                guard let self = self else { return }
                let judgments = await DictionaryLearnJudge.evaluate(
                    originalSentence: observation.originalSentence,
                    editedSentence: observation.editedSentence,
                    rawASRText: observation.rawASRText,
                    candidates: judgeCandidates,
                    pipeline: llmPipeline
                )
                guard !Task.isCancelled else { return }
                self.learnJudgeTasks.removeValue(forKey: sessionID)

                guard self.configStore.config.dictionary.autoLearnEnabled else { return }

                if let judgments = judgments {
                    self.logLearnJudgments(judgments, observation: observation)
                    self.recordSessionProcessedKeys(
                        sessionID: sessionID,
                        keys: rawCandidateKeys,
                        isRevert: false,
                        resetSession: false
                    )
                    let approved = judgments.filter { $0.worthLearning && $0.category == .personalTerm }
                    guard !approved.isEmpty else {
                        return
                    }
                    var approvedPairs: [(source: String, target: String)] = []
                    var approvedKeys = Set<String>()
                    var contextOnlyKeys = Set<String>()
                    var displayKeys = Set<String>()
                    for item in approved {
                        let s = item.normalizedSource
                        let t = item.normalizedTarget
                        let normKey = DictionaryAutoLearner.pairKey(source: s, target: t)
                        let rawKey = DictionaryAutoLearner.pairKey(source: item.source, target: item.target)
                        approvedPairs.append((source: s, target: t))
                        approvedKeys.insert(normKey)
                        if newRawKeys.contains(rawKey) {
                            displayKeys.insert("\(s.lowercased())\u{1F}\(t)")
                        }
                        if !item.safeForBlindReplace {
                            contextOnlyKeys.insert(s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
                        }
                    }
                    let allTrackedKeys = rawCandidateKeys.union(approvedKeys)
                    let displayFilterKeys: Set<String>? = candidateAllowSupersede ? displayKeys : nil
                    self.applyLearnedPairs(
                        observation: observation,
                        pairs: approvedPairs,
                        aiApprovedImmediateKeys: approvedKeys,
                        contextOnlyAliasKeys: contextOnlyKeys,
                        allowSupersede: candidateAllowSupersede,
                        isRevertBatch: false,
                        trackedKeys: allTrackedKeys,
                        displayFilterKeys: displayFilterKeys
                    )
                } else {
                    // Network failure / unparseable response -> conservative offline fallback.
                    DictionaryLearnEventLog.shared.record(DictionaryLearnEvent(
                        action: .judgeFallback,
                        sessionID: observation.sessionID.uuidString,
                        appName: observation.appName,
                        appBundleID: observation.appBundleID,
                        count: candidatePairs.count
                    ))
                    self.applyLearnedPairs(
                        observation: observation,
                        pairs: candidatePairs,
                        aiApprovedImmediateKeys: [],
                        contextOnlyAliasKeys: [],
                        allowSupersede: candidateAllowSupersede,
                        isRevertBatch: false,
                        trackedKeys: rawCandidateKeys,
                        displayFilterKeys: fallbackDisplayKeys
                    )
                }
            }
        } else {
            applyLearnedPairs(
                observation: observation,
                pairs: candidatePairs,
                aiApprovedImmediateKeys: [],
                contextOnlyAliasKeys: [],
                allowSupersede: candidateAllowSupersede,
                isRevertBatch: false,
                trackedKeys: rawCandidateKeys,
                displayFilterKeys: fallbackDisplayKeys
            )
        }
    }

    // MARK: - Learning event log

    private func logLearnJudgments(
        _ judgments: [DictionaryLearnJudgment],
        observation: PostPasteEditObservationResult
    ) {
        for item in judgments {
            DictionaryLearnEventLog.shared.record(DictionaryLearnEvent(
                action: .judged,
                source: item.normalizedSource,
                target: item.normalizedTarget,
                sessionID: observation.sessionID.uuidString,
                appName: observation.appName,
                appBundleID: observation.appBundleID,
                category: item.category.rawValue,
                approved: item.worthLearning && item.category == .personalTerm,
                safeForBlindReplace: item.safeForBlindReplace
            ))
        }
    }

    private func logLearnOutcome(
        _ outcome: AutoLearnOutcome,
        observation: PostPasteEditObservationResult
    ) {
        let sid = observation.sessionID.uuidString
        for item in outcome.learnedPairs {
            DictionaryLearnEventLog.shared.record(DictionaryLearnEvent(
                action: .learned,
                source: item.source,
                target: item.target,
                sessionID: sid,
                appName: observation.appName,
                appBundleID: observation.appBundleID,
                promotedToVocabulary: item.promotedToVocabulary
            ))
        }
        for item in outcome.deferredPairs {
            DictionaryLearnEventLog.shared.record(DictionaryLearnEvent(
                action: .deferred,
                source: item.source,
                target: item.target,
                sessionID: sid,
                appName: observation.appName,
                appBundleID: observation.appBundleID,
                count: item.count
            ))
        }
        for item in outcome.revertedHits {
            DictionaryLearnEventLog.shared.record(DictionaryLearnEvent(
                action: .reverted,
                source: item.original,
                target: item.replacement,
                sessionID: sid,
                appName: observation.appName,
                appBundleID: observation.appBundleID
            ))
        }
    }

    private func logUndo(
        isRevertToast: Bool,
        itemsToSuppress: [LearnedCorrectionItem],
        revertedHits: [RevertedHitItem],
        observation: PostPasteEditObservationResult
    ) {
        let sid = observation.sessionID.uuidString
        if isRevertToast {
            for item in revertedHits {
                DictionaryLearnEventLog.shared.record(DictionaryLearnEvent(
                    action: .revertRestored,
                    source: item.original,
                    target: item.replacement,
                    sessionID: sid,
                    appName: observation.appName,
                    appBundleID: observation.appBundleID
                ))
            }
        } else {
            for item in itemsToSuppress {
                DictionaryLearnEventLog.shared.record(DictionaryLearnEvent(
                    action: .undone,
                    source: item.source,
                    target: item.target,
                    sessionID: sid,
                    appName: observation.appName,
                    appBundleID: observation.appBundleID,
                    promotedToVocabulary: item.promotedToVocabulary
                ))
            }
        }
    }

    private func applyLearnedPairs(
        observation: PostPasteEditObservationResult,
        pairs: [(source: String, target: String)],
        aiApprovedImmediateKeys: Set<String>,
        contextOnlyAliasKeys: Set<String>,
        allowSupersede: Bool,
        isRevertBatch: Bool,
        trackedKeys: Set<String>,
        displayFilterKeys: Set<String>? = nil
    ) {
        guard !pairs.isEmpty else { return }
        var capturedOutcome: AutoLearnOutcome?
        let isSameSession = (observation.sessionID == activeLearnSessionID)
        let canSupersede = allowSupersede
            && isSameSession
            && activeLearnBaseDictionary != nil
            && activeLearnPostDictionary == configStore.config.dictionary

        let undoBaseSnapshot: DictionaryConfig? = canSupersede ? activeLearnBaseDictionary : nil
        if !isSameSession {
            activeLearnSessionID = observation.sessionID
            activeLearnBaseDictionary = configStore.config.dictionary
        }

        configStore.update { cfg in
            if canSupersede, let base = activeLearnBaseDictionary {
                cfg.dictionary = base
            }
            capturedOutcome = DictionaryAutoLearner.recordObservedCorrections(
                pairs,
                rawASRAliases: observation.rawASRAliases,
                appliedHits: observation.appliedHits,
                sourceBundleID: observation.appBundleID,
                sourceAppName: observation.appName,
                aiApprovedImmediateKeys: aiApprovedImmediateKeys,
                contextOnlyAliasKeys: contextOnlyAliasKeys,
                into: &cfg.dictionary
            )
        }
        if let outcome = capturedOutcome {
            logLearnOutcome(outcome, observation: observation)
        }
        activeLearnPostDictionary = configStore.config.dictionary
        recordSessionProcessedKeys(
            sessionID: observation.sessionID,
            keys: trackedKeys,
            isRevert: isRevertBatch,
            resetSession: canSupersede
        )

        guard let outcome = capturedOutcome, !stateMachine.isBusy else {
            return
        }

        let displayLearned: [LearnedCorrectionItem]
        if let filterKeys = displayFilterKeys, !filterKeys.isEmpty {
            let filtered = outcome.learnedPairs.filter {
                filterKeys.contains("\($0.source.lowercased())\u{1F}\($0.target)")
            }
            displayLearned = filtered.isEmpty ? outcome.learnedPairs : filtered
        } else {
            displayLearned = outcome.learnedPairs
        }

        let message: String
        let tooltip: String
        let undoToastText: String
        var isRevertToast = false
        if let reverted = outcome.revertedHits.first {
            isRevertToast = true
            message = "已暂停易误伤纠错：\(reverted.original) → \(reverted.replacement)"
            tooltip = "撤回本次暂停"
            undoToastText = "已恢复纠错"
        } else if let first = displayLearned.first {
            guard configStore.config.dictionary.autoLearnNotificationsEnabled else {
                return
            }
            if displayLearned.count == 1 {
                message = first.promotedToVocabulary
                    ? "已学会：\(first.source) → \(first.target)"
                    : "已记住：\(first.source) → \(first.target)"
            } else {
                message = "已学会 \(displayLearned.count) 处纠错：\(first.source) → \(first.target) 等"
            }
            tooltip = "撤回本次自动学习"
            undoToastText = "已撤回，后续不再自动收录"
        } else {
            return
        }

        let snapshot = undoBaseSnapshot ?? outcome.undoSnapshot
        let itemsToSuppress = canSupersede ? outcome.learnedPairs : displayLearned
        hudController.showActionToast(
            message,
            actionIcon: "arrow.uturn.backward",
            actionTooltip: tooltip,
            duration: 4.5
        ) { [weak self] in
            guard let self = self else { return }
            self.activeLearnSessionID = nil
            self.activeLearnBaseDictionary = nil
            self.activeLearnPostDictionary = nil
            self.sessionProcessedKeys.removeValue(forKey: observation.sessionID)
            self.configStore.update { cfg in
                cfg.dictionary.vocabulary = snapshot.vocabulary
                cfg.dictionary.rules = snapshot.rules
                cfg.dictionary.pendingAutoLearn = snapshot.pendingAutoLearn
                if !isRevertToast {
                    for item in itemsToSuppress {
                        DictionaryAutoLearner.suppressAutoLearn(
                            source: item.source,
                            target: item.target,
                            in: &cfg.dictionary
                        )
                    }
                }
            }
            self.logUndo(
                isRevertToast: isRevertToast,
                itemsToSuppress: itemsToSuppress,
                revertedHits: outcome.revertedHits,
                observation: observation
            )
            self.hudController.showToast(undoToastText, isWarning: false, duration: 1.2)
        }
    }

    private func activeHotwords(from cfg: AppConfig) -> [String] {
        []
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
