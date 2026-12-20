import Foundation
import CoreAudio
import AudioToolbox

public final class SystemAudioDucker: @unchecked Sendable {
    private enum VolumeKind {
        case none
        case virtualMain(Float32)
        case stereoChannels(left: Float32, right: Float32)
    }

    private struct SavedBaseline {
        let deviceID: AudioDeviceID
        let originalMute: UInt32?
        let volumeKind: VolumeKind
    }

    private let lock = NSLock()
    private var savedBaseline: SavedBaseline?
    private var activeFadeTask: Task<Void, Never>?
    private var rampGeneration: UInt64 = 0

    public init() {}

    deinit {
        restoreImmediately()
    }

    public func apply(mode: AudioDuckingMode) {
        let (previousTask, gen): (Task<Void, Never>?, UInt64) = lock.withLock {
            rampGeneration &+= 1
            let t = activeFadeTask
            activeFadeTask = nil
            return (t, rampGeneration)
        }
        previousTask?.cancel()

        guard mode != .off else {
            restore()
            return
        }

        guard let deviceID = defaultOutputDeviceID() else { return }

        // Capture original baseline ONCE per ducking cycle to prevent progressive volume shrinkage.
        let baseline: SavedBaseline = lock.withLock {
            if let existing = savedBaseline, existing.deviceID == deviceID {
                return existing
            }
            let captured = captureBaseline(deviceID: deviceID)
            savedBaseline = captured
            return captured
        }

        let targetScale: Float32 = (mode == .mute) ? 0.0 : 0.20

        switch baseline.volumeKind {
        case .none:
            if mode == .mute, baseline.originalMute == 0 {
                setMute(deviceID: deviceID, value: 1)
            }
        case .virtualMain(let original):
            let startVol = getVirtualMainVolume(deviceID: deviceID) ?? original
            let targetVol = original * targetScale
            startRamp(
                generation: gen,
                durationMs: 180,
                steps: 15,
                easing: { t in 1.0 - (1.0 - t) * (1.0 - t) }, // Ease-Out
                applyStep: { [weak self] eased in
                    let value = startVol + (targetVol - startVol) * Float32(eased)
                    self?.setVirtualMainVolume(deviceID: deviceID, value: value)
                },
                onComplete: { [weak self] in
                    if mode == .mute, baseline.originalMute == 0 {
                        self?.setMute(deviceID: deviceID, value: 1)
                    }
                }
            )
        case .stereoChannels(let origLeft, let origRight):
            let startLeft = getChannelVolume(deviceID: deviceID, channel: 1) ?? origLeft
            let startRight = getChannelVolume(deviceID: deviceID, channel: 2) ?? origRight
            let targetLeft = origLeft * targetScale
            let targetRight = origRight * targetScale
            startRamp(
                generation: gen,
                durationMs: 180,
                steps: 15,
                easing: { t in 1.0 - (1.0 - t) * (1.0 - t) }, // Ease-Out
                applyStep: { [weak self] eased in
                    let l = startLeft + (targetLeft - startLeft) * Float32(eased)
                    let r = startRight + (targetRight - startRight) * Float32(eased)
                    self?.setChannelVolume(deviceID: deviceID, channel: 1, value: l)
                    self?.setChannelVolume(deviceID: deviceID, channel: 2, value: r)
                },
                onComplete: { [weak self] in
                    if mode == .mute, baseline.originalMute == 0 {
                        self?.setMute(deviceID: deviceID, value: 1)
                    }
                }
            )
        }
    }

    public func restore(onRestored: (@Sendable () -> Void)? = nil) {
        let (previousTask, baseline, gen): (Task<Void, Never>?, SavedBaseline?, UInt64) = lock.withLock {
            rampGeneration &+= 1
            let t = activeFadeTask
            activeFadeTask = nil
            return (t, savedBaseline, rampGeneration)
        }
        previousTask?.cancel()

        guard let baseline = baseline else {
            onRestored?()
            return
        }
        let deviceID = baseline.deviceID

        // Unmute first while volume is at 0 so the fade-in rises smoothly without a pop.
        if baseline.originalMute == 0 {
            setMute(deviceID: deviceID, value: 0)
        }

        switch baseline.volumeKind {
        case .none:
            if let originalMute = baseline.originalMute {
                setMute(deviceID: deviceID, value: originalMute)
            }
            let stillCurrent = lock.withLock { () -> Bool in
                guard rampGeneration == gen else { return false }
                savedBaseline = nil
                return true
            }
            if stillCurrent {
                onRestored?()
            }

        case .virtualMain(let original):
            let startVol = getVirtualMainVolume(deviceID: deviceID) ?? 0.0
            startRamp(
                generation: gen,
                durationMs: 200,
                steps: 16,
                easing: { t in 0.5 * (1.0 - cos(Double.pi * t)) }, // Ease-In-Out cosine
                applyStep: { [weak self] eased in
                    let value = startVol + (original - startVol) * Float32(eased)
                    self?.setVirtualMainVolume(deviceID: deviceID, value: value)
                },
                onComplete: { [weak self] in
                    guard let self = self else { return }
                    let stillCurrent = self.lock.withLock { () -> Bool in
                        guard self.rampGeneration == gen else { return false }
                        self.savedBaseline = nil
                        return true
                    }
                    guard stillCurrent else { return }
                    if let originalMute = baseline.originalMute {
                        self.setMute(deviceID: deviceID, value: originalMute)
                    }
                    onRestored?()
                }
            )

        case .stereoChannels(let origLeft, let origRight):
            let startLeft = getChannelVolume(deviceID: deviceID, channel: 1) ?? 0.0
            let startRight = getChannelVolume(deviceID: deviceID, channel: 2) ?? 0.0
            startRamp(
                generation: gen,
                durationMs: 200,
                steps: 16,
                easing: { t in 0.5 * (1.0 - cos(Double.pi * t)) }, // Ease-In-Out cosine
                applyStep: { [weak self] eased in
                    let l = startLeft + (origLeft - startLeft) * Float32(eased)
                    let r = startRight + (origRight - startRight) * Float32(eased)
                    self?.setChannelVolume(deviceID: deviceID, channel: 1, value: l)
                    self?.setChannelVolume(deviceID: deviceID, channel: 2, value: r)
                },
                onComplete: { [weak self] in
                    guard let self = self else { return }
                    let stillCurrent = self.lock.withLock { () -> Bool in
                        guard self.rampGeneration == gen else { return false }
                        self.savedBaseline = nil
                        return true
                    }
                    guard stillCurrent else { return }
                    if let originalMute = baseline.originalMute {
                        self.setMute(deviceID: deviceID, value: originalMute)
                    }
                    onRestored?()
                }
            )
        }
    }

    public func restoreImmediately() {
        let (previousTask, baseline): (Task<Void, Never>?, SavedBaseline?) = lock.withLock {
            rampGeneration &+= 1
            let t = activeFadeTask
            activeFadeTask = nil
            let b = savedBaseline
            savedBaseline = nil
            return (t, b)
        }
        previousTask?.cancel()

        guard let baseline = baseline else { return }
        switch baseline.volumeKind {
        case .none:
            break
        case .virtualMain(let original):
            setVirtualMainVolume(deviceID: baseline.deviceID, value: original)
        case .stereoChannels(let origLeft, let origRight):
            setChannelVolume(deviceID: baseline.deviceID, channel: 1, value: origLeft)
            setChannelVolume(deviceID: baseline.deviceID, channel: 2, value: origRight)
        }
        if let originalMute = baseline.originalMute {
            setMute(deviceID: baseline.deviceID, value: originalMute)
        }
    }

    private func startRamp(
        generation: UInt64,
        durationMs: Int,
        steps: Int,
        easing: @escaping @Sendable (Double) -> Double,
        applyStep: @escaping @Sendable (Double) -> Void,
        onComplete: @escaping @Sendable () -> Void
    ) {
        let stepIntervalNs = UInt64(max(8, durationMs / max(1, steps))) * 1_000_000
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            for step in 1...steps {
                guard let self = self, !Task.isCancelled else { return }
                let stillCurrent = self.lock.withLock { self.rampGeneration == generation }
                guard stillCurrent else { return }
                let progress = Double(step) / Double(steps)
                applyStep(easing(progress))
                if step < steps {
                    try? await Task.sleep(nanoseconds: stepIntervalNs)
                }
            }
            guard let self = self, !Task.isCancelled else { return }
            let stillCurrent = self.lock.withLock { self.rampGeneration == generation }
            guard stillCurrent else { return }
            onComplete()
        }
        lock.withLock {
            if rampGeneration == generation {
                activeFadeTask = task
            } else {
                task.cancel()
            }
        }
    }

    private func captureBaseline(deviceID: AudioDeviceID) -> SavedBaseline {
        let mute = getMute(deviceID: deviceID)
        if let virtualVol = getVirtualMainVolume(deviceID: deviceID) {
            return SavedBaseline(deviceID: deviceID, originalMute: mute, volumeKind: .virtualMain(virtualVol))
        }
        if let left = getChannelVolume(deviceID: deviceID, channel: 1),
           let right = getChannelVolume(deviceID: deviceID, channel: 2) {
            return SavedBaseline(deviceID: deviceID, originalMute: mute, volumeKind: .stereoChannels(left: left, right: right))
        }
        return SavedBaseline(deviceID: deviceID, originalMute: mute, volumeKind: .none)
    }

    private func defaultOutputDeviceID() -> AudioDeviceID? {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        guard status == noErr, deviceID != 0 else { return nil }
        return deviceID
    }

    private func getMute(deviceID: AudioDeviceID) -> UInt32? {
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return nil }
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value)
        return status == noErr ? value : nil
    }

    private func setMute(deviceID: AudioDeviceID, value: UInt32) {
        var mutValue = value
        let size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return }
        _ = AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &mutValue)
    }

    private func getVirtualMainVolume(deviceID: AudioDeviceID) -> Float32? {
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return nil }
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value)
        return status == noErr ? value : nil
    }

    private func setVirtualMainVolume(deviceID: AudioDeviceID, value: Float32) {
        var mutValue = max(0.0, min(1.0, value))
        let size = UInt32(MemoryLayout<Float32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return }
        _ = AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &mutValue)
    }

    private func getChannelVolume(deviceID: AudioDeviceID, channel: UInt32) -> Float32? {
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: channel
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return nil }
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value)
        return status == noErr ? value : nil
    }

    private func setChannelVolume(deviceID: AudioDeviceID, channel: UInt32, value: Float32) {
        var mutValue = max(0.0, min(1.0, value))
        let size = UInt32(MemoryLayout<Float32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: channel
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return }
        _ = AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &mutValue)
    }
}
