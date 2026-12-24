import Foundation
import CoreAudio

public struct AudioInputDevice: Identifiable, Equatable, Hashable, Sendable {
    public let id: String // persistent UID
    public let deviceID: AudioDeviceID
    public let name: String

    public init(id: String, deviceID: AudioDeviceID, name: String) {
        self.id = id
        self.deviceID = deviceID
        self.name = name
    }
}

public struct CallCoexistenceDecision: Equatable, Sendable {
    public let isCallCoexistence: Bool
    public let shouldAbortAsOccupied: Bool
    public let effectiveDucking: AudioDuckingMode
    public let shouldPlayChimes: Bool

    public init(
        isCallCoexistence: Bool,
        shouldAbortAsOccupied: Bool,
        effectiveDucking: AudioDuckingMode,
        shouldPlayChimes: Bool
    ) {
        self.isCallCoexistence = isCallCoexistence
        self.shouldAbortAsOccupied = shouldAbortAsOccupied
        self.effectiveDucking = effectiveDucking
        self.shouldPlayChimes = shouldPlayChimes
    }

    public static func resolve(
        otherAppUsingMic: Bool,
        targetDeviceHogged: Bool,
        configuredDucking: AudioDuckingMode,
        configuredPlaySounds: Bool
    ) -> CallCoexistenceDecision {
        CallCoexistenceDecision(
            isCallCoexistence: otherAppUsingMic,
            shouldAbortAsOccupied: targetDeviceHogged,
            effectiveDucking: otherAppUsingMic ? .off : configuredDucking,
            shouldPlayChimes: otherAppUsingMic ? false : configuredPlaySounds
        )
    }
}

public struct ProcessInputUsage: Equatable, Sendable {
    public let pid: pid_t
    public let isRunningInput: Bool
    public let bundleID: String?

    public init(pid: pid_t, isRunningInput: Bool, bundleID: String? = nil) {
        self.pid = pid
        self.isRunningInput = isRunningInput
        self.bundleID = bundleID
    }
}

public struct FallbackInputDeviceState: Equatable, Sendable {
    public let isHoggedByOther: Bool
    public let hasOutputChannels: Bool
    public let isRunningSomewhere: Bool

    public init(isHoggedByOther: Bool, hasOutputChannels: Bool, isRunningSomewhere: Bool) {
        self.isHoggedByOther = isHoggedByOther
        self.hasOutputChannels = hasOutputChannels
        self.isRunningSomewhere = isRunningSomewhere
    }
}

public enum AudioDeviceManager {
    public static func availableInputDevices() -> [AudioInputDevice] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize
        ) == noErr, dataSize > 0 else {
            return []
        }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
            &deviceIDs
        ) == noErr else {
            return []
        }

        var results: [AudioInputDevice] = []
        for id in deviceIDs {
            guard hasInputChannels(deviceID: id),
                  let uid = stringProperty(deviceID: id, selector: kAudioDevicePropertyDeviceUID),
                  let name = stringProperty(deviceID: id, selector: kAudioObjectPropertyName),
                  !uid.isEmpty else {
                continue
            }
            results.append(AudioInputDevice(id: uid, deviceID: id, name: name))
        }
        return results.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public static func deviceID(forUID uid: String) -> AudioDeviceID? {
        let trimmed = uid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return availableInputDevices().first(where: { $0.id == trimmed })?.deviceID
    }

    public static func defaultInputDeviceID() -> AudioDeviceID? {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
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

    public static func targetInputDeviceID(forUID preferredUID: String? = nil) -> AudioDeviceID? {
        if let uid = preferredUID?.trimmingCharacters(in: .whitespacesAndNewlines), !uid.isEmpty {
            return deviceID(forUID: uid) ?? defaultInputDeviceID()
        }
        return defaultInputDeviceID()
    }

    /// Returns true if the specified device is exclusively hogged by another process (not `currentPID`).
    public static func isDeviceHoggedByAnotherProcess(
        _ deviceID: AudioDeviceID,
        currentPID: pid_t = getpid()
    ) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyHogMode,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return false }
        var hogPID: pid_t = -1
        var size = UInt32(MemoryLayout<pid_t>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &hogPID) == noErr else {
            return false
        }
        return hogPID != -1 && hogPID != currentPID
    }

    /// Returns true if the resolved target input device is exclusively hogged by another process.
    public static func isTargetInputDeviceHogged(
        forUID preferredUID: String? = nil,
        currentPID: pid_t = getpid()
    ) -> Bool {
        guard let deviceID = targetInputDeviceID(forUID: preferredUID) else { return false }
        return isDeviceHoggedByAnotherProcess(deviceID, currentPID: currentPID)
    }

    /// macOS system daemons that keep a mic stream open permanently (e.g. "Hey Siri" listening
    /// in `corespeechd`). They are not call/recording apps, so they must not suppress feedback chimes.
    static let ignoredSystemInputBundleIDs: Set<String> = [
        "com.apple.CoreSpeech"
    ]

    public static func evaluateOtherProcessInputUsage(
        processes: [ProcessInputUsage],
        currentPID: pid_t
    ) -> Bool {
        processes.contains { process in
            guard process.pid != currentPID, process.isRunningInput else { return false }
            if let bundleID = process.bundleID, ignoredSystemInputBundleIDs.contains(bundleID) {
                return false
            }
            return true
        }
    }

    public static func evaluateFallbackInputUsage(devices: [FallbackInputDeviceState]) -> Bool {
        devices.contains { $0.isHoggedByOther || (!$0.hasOutputChannels && $0.isRunningSomewhere) }
    }

    /// Read-only check for whether another process currently has an active microphone input stream.
    /// Uses `kAudioHardwarePropertyProcessObjectList` on macOS 14.2+ (distinguishes duplex output
    /// playback from actual mic capture), and falls back safely on macOS 13.0–14.1.
    public static func isAnotherProcessUsingMicrophone(currentPID: pid_t = getpid()) -> Bool {
        var processListAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(AudioObjectID(kAudioObjectSystemObject), &processListAddr) {
            var dataSize: UInt32 = 0
            if AudioObjectGetPropertyDataSize(
                AudioObjectID(kAudioObjectSystemObject),
                &processListAddr,
                0,
                nil,
                &dataSize
            ) == noErr, dataSize > 0 {
                let count = Int(dataSize) / MemoryLayout<AudioObjectID>.size
                var processObjects = [AudioObjectID](repeating: 0, count: count)
                if AudioObjectGetPropertyData(
                    AudioObjectID(kAudioObjectSystemObject),
                    &processListAddr,
                    0,
                    nil,
                    &dataSize,
                    &processObjects
                ) == noErr {
                    var usages: [ProcessInputUsage] = []
                    usages.reserveCapacity(processObjects.count)
                    for obj in processObjects {
                        var pid: pid_t = 0
                        var pidSize = UInt32(MemoryLayout<pid_t>.size)
                        var pidAddr = AudioObjectPropertyAddress(
                            mSelector: kAudioProcessPropertyPID,
                            mScope: kAudioObjectPropertyScopeGlobal,
                            mElement: kAudioObjectPropertyElementMain
                        )
                        guard AudioObjectGetPropertyData(obj, &pidAddr, 0, nil, &pidSize, &pid) == noErr else {
                            continue
                        }

                        var runningInput: UInt32 = 0
                        var runSize = UInt32(MemoryLayout<UInt32>.size)
                        var runAddr = AudioObjectPropertyAddress(
                            mSelector: kAudioProcessPropertyIsRunningInput,
                            mScope: kAudioObjectPropertyScopeGlobal,
                            mElement: kAudioObjectPropertyElementMain
                        )
                        guard AudioObjectGetPropertyData(obj, &runAddr, 0, nil, &runSize, &runningInput) == noErr else {
                            continue
                        }
                        var bundleRef: Unmanaged<CFString>?
                        var bundleSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
                        var bundleAddr = AudioObjectPropertyAddress(
                            mSelector: kAudioProcessPropertyBundleID,
                            mScope: kAudioObjectPropertyScopeGlobal,
                            mElement: kAudioObjectPropertyElementMain
                        )
                        var bundleID: String?
                        if AudioObjectGetPropertyData(obj, &bundleAddr, 0, nil, &bundleSize, &bundleRef) == noErr,
                           let ref = bundleRef {
                            bundleID = ref.takeRetainedValue() as String
                        }
                        usages.append(ProcessInputUsage(
                            pid: pid,
                            isRunningInput: runningInput != 0,
                            bundleID: bundleID
                        ))
                    }
                    return evaluateOtherProcessInputUsage(processes: usages, currentPID: currentPID)
                }
            }
        }

        let devices = availableInputDevices().map { device in
            FallbackInputDeviceState(
                isHoggedByOther: isDeviceHoggedByAnotherProcess(device.deviceID, currentPID: currentPID),
                hasOutputChannels: hasChannels(deviceID: device.deviceID, scope: kAudioDevicePropertyScopeOutput),
                isRunningSomewhere: isDeviceRunningSomewhere(deviceID: device.deviceID)
            )
        }
        return evaluateFallbackInputUsage(devices: devices)
    }

    /// Returns true when the selected or default input device is muted or its input volume is effectively 0.
    public static func isInputMuted(forUID preferredUID: String? = nil) -> Bool {
        guard let deviceID = targetInputDeviceID(forUID: preferredUID) else { return false }

        for element: UInt32 in [kAudioObjectPropertyElementMain, 1] {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: element
            )
            guard AudioObjectHasProperty(deviceID, &address) else { continue }
            var muted: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &muted) == noErr, muted != 0 {
                return true
            }
        }

        if let vol = inputVolumeScalar(forUID: preferredUID), vol <= 0.001 {
            return true
        }
        return false
    }

    public static func inputDeviceTransportType(forUID preferredUID: String? = nil) -> UInt32? {
        guard let deviceID = targetInputDeviceID(forUID: preferredUID) else { return nil }
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address),
              AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &transport) == noErr else {
            return nil
        }
        return transport
    }

    public static func isSlowWakeupTransport(_ transportType: UInt32?) -> Bool {
        guard let transportType = transportType else { return false }
        switch transportType {
        case kAudioDeviceTransportTypeBluetooth,
             kAudioDeviceTransportTypeBluetoothLE,
             kAudioDeviceTransportTypeContinuityCaptureWireless,
             kAudioDeviceTransportTypeAirPlay:
            return true
        default:
            return false
        }
    }

    public static func recommendedNoAudioWatchdogSeconds(
        transportType: UInt32?,
        otherAppUsingMic: Bool
    ) -> TimeInterval {
        if isSlowWakeupTransport(transportType) {
            return otherAppUsingMic ? 2.0 : 3.0
        }
        return 1.5
    }

    /// Returns the macOS input volume scalar (0.0...1.0) for the selected or default input device, if readable.
    public static func inputVolumeScalar(forUID preferredUID: String? = nil) -> Float? {
        guard let deviceID = targetInputDeviceID(forUID: preferredUID) else { return nil }

        for element: UInt32 in [kAudioObjectPropertyElementMain, 1] {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioObjectPropertyScopeInput,
                mElement: element
            )
            guard AudioObjectHasProperty(deviceID, &address) else { continue }
            var value: Float32 = 0
            var size = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr {
                return min(1.0, max(0.0, value))
            }
        }
        return nil
    }

    /// Returns true when the default output device is the Mac's built-in speaker (excluding wired headphones).
    public static func isDefaultOutputBuiltInSpeaker() -> Bool {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var outAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &outAddr,
            0,
            nil,
            &size,
            &deviceID
        ) == noErr, deviceID != 0 else {
            return false
        }

        var transport: UInt32 = 0
        var tSize = UInt32(MemoryLayout<UInt32>.size)
        var tAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(deviceID, &tAddr, 0, nil, &tSize, &transport) == noErr,
              transport == kAudioDeviceTransportTypeBuiltIn else {
            return false
        }

        var source: UInt32 = 0
        var sSize = UInt32(MemoryLayout<UInt32>.size)
        var sAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDataSource,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &sAddr),
           AudioObjectGetPropertyData(deviceID, &sAddr, 0, nil, &sSize, &source) == noErr {
            let headphonesFourCC: UInt32 = 0x6864_706E // 'hdpn'
            if source == headphonesFourCC {
                return false
            }
        }
        return true
    }

    private static func isDeviceRunningSomewhere(deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return false }
        var isRunning: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &isRunning) == noErr else {
            return false
        }
        return isRunning != 0
    }

    private static func hasInputChannels(deviceID: AudioDeviceID) -> Bool {
        hasChannels(deviceID: deviceID, scope: kAudioDevicePropertyScopeInput)
    }

    private static func hasChannels(deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize) == noErr,
              dataSize >= MemoryLayout<AudioBufferList>.size else {
            return false
        }

        let rawPtr = UnsafeMutableRawPointer.allocate(
            byteCount: Int(dataSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawPtr.deallocate() }

        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, rawPtr) == noErr else {
            return false
        }

        let bufferList = rawPtr.assumingMemoryBound(to: AudioBufferList.self)
        let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
        let totalChannels = buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
        return totalChannels > 0
    }

    private static func stringProperty(deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfString: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &cfString) == noErr,
              let str = cfString?.takeRetainedValue() else {
            return nil
        }
        return str as String
    }
}
