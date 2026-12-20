import Foundation
import IOKit.hid
import os

public enum LogitechHIDPPParser {
    public static let logitechVendorID: Int = 0x046D
    public static let longReportID: UInt8 = 0x11
    public static let reprogControlsV4FeatureID: UInt16 = 0x1B04
    public static let querySoftwareID: UInt8 = 0x0D

    public static func controlID(for button: MouseTriggerButton) -> UInt16? {
        button.logitechControlID
    }

    public static func button(forControlID cid: UInt16) -> MouseTriggerButton? {
        MouseTriggerButton.fromLogitechCID(cid)
    }

    public static func buildGetFeatureRequest(
        deviceIndex: UInt8,
        featureID: UInt16 = reprogControlsV4FeatureID,
        softwareID: UInt8 = querySoftwareID
    ) -> [UInt8] {
        var packet = [UInt8](repeating: 0, count: 20)
        packet[0] = longReportID
        packet[1] = deviceIndex
        packet[2] = 0x00 // IRoot feature index
        packet[3] = softwareID & 0x0F // Function 0 (getFeature) + sw_id
        packet[4] = UInt8((featureID >> 8) & 0xFF)
        packet[5] = UInt8(featureID & 0xFF)
        return packet
    }

    public static func buildGetCidReportingRequest(
        deviceIndex: UInt8,
        featureIndex: UInt8,
        controlID: UInt16,
        softwareID: UInt8 = querySoftwareID
    ) -> [UInt8] {
        var packet = [UInt8](repeating: 0, count: 20)
        packet[0] = longReportID
        packet[1] = deviceIndex
        packet[2] = featureIndex
        packet[3] = 0x20 | (softwareID & 0x0F) // Function 2 (getCidReporting) + sw_id
        packet[4] = UInt8((controlID >> 8) & 0xFF)
        packet[5] = UInt8(controlID & 0xFF)
        return packet
    }

    public static func buildSetCidReportingRequest(
        deviceIndex: UInt8,
        featureIndex: UInt8,
        controlID: UInt16,
        divert: Bool,
        softwareID: UInt8 = querySoftwareID
    ) -> [UInt8] {
        var packet = [UInt8](repeating: 0, count: 20)
        packet[0] = longReportID
        packet[1] = deviceIndex
        packet[2] = featureIndex
        packet[3] = 0x30 | (softwareID & 0x0F) // Function 3 (setCidReporting) + sw_id
        packet[4] = UInt8((controlID >> 8) & 0xFF)
        packet[5] = UInt8(controlID & 0xFF)
        // Temporary divert only (never touches persistent NVRAM):
        // bit 1 (0x02) = dvalid, bit 0 (0x01) = divert
        packet[6] = divert ? 0x03 : 0x02
        return packet
    }

    public static func extractLongPayload(reportID: UInt32, bytes: [UInt8]) -> ArraySlice<UInt8>? {
        if (reportID == UInt32(longReportID) || reportID == 0) && bytes.count >= 20 && bytes[0] == longReportID {
            return bytes[1..<20]
        }
        if reportID == UInt32(longReportID) && bytes.count == 19 {
            return bytes[0..<19]
        }
        return nil
    }

    public static func parseIRootFeatureReply(
        reportID: UInt32,
        bytes: [UInt8],
        expectedSoftwareID: UInt8 = querySoftwareID
    ) -> (deviceIndex: UInt8, featureIndex: UInt8)? {
        guard let payload = extractLongPayload(reportID: reportID, bytes: bytes) else {
            return nil
        }
        let base = payload.startIndex
        let devIdx = payload[base]
        let featIdxField = payload[base + 1]
        let funcSw = payload[base + 2]
        guard featIdxField == 0x00,
              funcSw == (expectedSoftwareID & 0x0F) else {
            return nil
        }
        let discoveredFeatureIndex = payload[base + 3]
        guard discoveredFeatureIndex != 0x00 else {
            return nil
        }
        return (devIdx, discoveredFeatureIndex)
    }

    public static func parseGetCidReportingReply(
        reportID: UInt32,
        bytes: [UInt8],
        expectedFeatureIndexByDevice: [UInt8: UInt8],
        expectedSoftwareID: UInt8 = querySoftwareID
    ) -> (deviceIndex: UInt8, controlID: UInt16, isDiverted: Bool)? {
        parseCidReportingReply(
            reportID: reportID,
            bytes: bytes,
            expectedFeatureIndexByDevice: expectedFeatureIndexByDevice,
            expectedFuncSw: 0x20 | (expectedSoftwareID & 0x0F)
        )
    }

    public static func parseSetCidReportingReply(
        reportID: UInt32,
        bytes: [UInt8],
        expectedFeatureIndexByDevice: [UInt8: UInt8],
        expectedSoftwareID: UInt8 = querySoftwareID
    ) -> (deviceIndex: UInt8, controlID: UInt16, isDiverted: Bool)? {
        parseCidReportingReply(
            reportID: reportID,
            bytes: bytes,
            expectedFeatureIndexByDevice: expectedFeatureIndexByDevice,
            expectedFuncSw: 0x30 | (expectedSoftwareID & 0x0F)
        )
    }

    private static func parseCidReportingReply(
        reportID: UInt32,
        bytes: [UInt8],
        expectedFeatureIndexByDevice: [UInt8: UInt8],
        expectedFuncSw: UInt8
    ) -> (deviceIndex: UInt8, controlID: UInt16, isDiverted: Bool)? {
        guard let payload = extractLongPayload(reportID: reportID, bytes: bytes) else {
            return nil
        }
        let base = payload.startIndex
        let devIdx = payload[base]
        let featIdx = payload[base + 1]
        let funcSw = payload[base + 2]
        guard expectedFeatureIndexByDevice[devIdx] == featIdx,
              funcSw == expectedFuncSw else {
            return nil
        }
        let cid = (UInt16(payload[base + 3]) << 8) | UInt16(payload[base + 4])
        let flags = payload[base + 5]
        return (devIdx, cid, (flags & 0x01) != 0)
    }

    /// Detects an external 0x1B04 setCidReporting reply/echo (different sw_id) that cleared diversion.
    public static func parseExternalCidUndivert(
        reportID: UInt32,
        bytes: [UInt8],
        expectedFeatureIndexByDevice: [UInt8: UInt8],
        ownSoftwareID: UInt8 = querySoftwareID
    ) -> (deviceIndex: UInt8, controlID: UInt16)? {
        guard let payload = extractLongPayload(reportID: reportID, bytes: bytes) else {
            return nil
        }
        let base = payload.startIndex
        let devIdx = payload[base]
        let featIdx = payload[base + 1]
        let funcSw = payload[base + 2]
        guard expectedFeatureIndexByDevice[devIdx] == featIdx,
              (funcSw & 0xF0) == 0x30,
              (funcSw & 0x0F) != (ownSoftwareID & 0x0F) else {
            return nil
        }
        let cid = (UInt16(payload[base + 3]) << 8) | UInt16(payload[base + 4])
        let flags = payload[base + 5]
        guard (flags & 0x01) == 0 else {
            return nil
        }
        return (devIdx, cid)
    }

    public static func parseDivertedButtonsEvent(
        reportID: UInt32,
        bytes: [UInt8],
        expectedFeatureIndexByDevice: [UInt8: UInt8]
    ) -> (deviceIndex: UInt8, pressedCIDs: Set<UInt16>)? {
        guard let payload = extractLongPayload(reportID: reportID, bytes: bytes) else {
            return nil
        }
        let base = payload.startIndex
        let devIdx = payload[base]
        let featIdx = payload[base + 1]
        let funcSw = payload[base + 2]

        guard expectedFeatureIndexByDevice[devIdx] == featIdx,
              funcSw == 0x00 else {
            return nil
        }

        var cids = Set<UInt16>()
        for offset in [3, 5, 7, 9] {
            let cid = (UInt16(payload[base + offset]) << 8) | UInt16(payload[base + offset + 1])
            if cid != 0 {
                cids.insert(cid)
            }
        }
        return (devIdx, cids)
    }
}

public final class LogitechHIDMonitor {
    private static let logger = Logger(subsystem: "com.dotsay.app", category: "LogitechHID")

    private final class TrackedDevice {
        let device: IOHIDDevice
        let productID: Int
        let usagePage: Int
        let bufferCapacity: Int = 64
        let reportBuffer: UnsafeMutablePointer<UInt8>
        var featureIndexByDevice: [UInt8: UInt8] = [:]
        var pressedCIDsByDevice: [UInt8: Set<UInt16>] = [:]
        var selfDivertedCIDsByDevice: [UInt8: Set<UInt16>] = [:]
        var lastProbeTime: CFAbsoluteTime = 0
        var lastActivityTime: CFAbsoluteTime = 0
        var lastRecheckTime: CFAbsoluteTime = 0
        var recentRedivertTimestamps: [CFAbsoluteTime] = []
        var didLogRedivertBackoff: Bool = false

        init(device: IOHIDDevice, productID: Int, usagePage: Int) {
            self.device = device
            self.productID = productID
            self.usagePage = usagePage
            self.reportBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
            self.reportBuffer.initialize(repeating: 0, count: 64)
        }

        deinit {
            reportBuffer.deinitialize(count: bufferCapacity)
            reportBuffer.deallocate()
        }
    }

    public var onButtonDown: ((MouseTriggerButton) -> Void)?
    public var onButtonUp: ((MouseTriggerButton) -> Void)?
    public var onAnyControlDown: ((UInt16) -> Void)?

    private var manager: IOHIDManager?
    private var trackedDevices: [OpaquePointer: TrackedDevice] = [:]
    private var targetButton: MouseTriggerButton?

    public init() {}

    deinit {
        stop()
    }

    public func updateTargetButton(_ button: MouseTriggerButton?) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.updateTargetButton(button)
            }
            return
        }
        guard button != targetButton else { return }
        targetButton = button
        reconcileDiversionForAllDevices()
    }

    public func recheckDiversionNow() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.recheckDiversionNow()
            }
            return
        }
        guard let btn = targetButton, let desiredCID = btn.logitechControlID else { return }
        let now = CFAbsoluteTimeGetCurrent()

        for (_, tracked) in trackedDevices {
            guard !tracked.featureIndexByDevice.isEmpty,
                  now - tracked.lastRecheckTime >= 2.0 else {
                continue
            }
            tracked.lastRecheckTime = now
            for (devIdx, featIdx) in tracked.featureIndexByDevice {
                let query = LogitechHIDPPParser.buildGetCidReportingRequest(
                    deviceIndex: devIdx,
                    featureIndex: featIdx,
                    controlID: desiredCID
                )
                _ = sendHIDPPReport(query, to: tracked.device)
            }
        }
    }

    public func start() {
        guard manager == nil else { return }

        let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let match: [String: Any] = [
            kIOHIDVendorIDKey as String: LogitechHIDPPParser.logitechVendorID
        ]
        IOHIDManagerSetDeviceMatching(mgr, match as CFDictionary)

        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(mgr, LogitechHIDMonitor.deviceMatchedCallback, context)
        IOHIDManagerRegisterDeviceRemovalCallback(mgr, LogitechHIDMonitor.deviceRemovedCallback, context)
        IOHIDManagerScheduleWithRunLoop(mgr, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)

        let openResult = IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
        if openResult != kIOReturnSuccess {
            Self.logger.notice("IOHIDManagerOpen ret=\(openResult, privacy: .public)")
        }
        manager = mgr
        Self.logger.notice("Started passive Logitech HID++ monitor")
    }

    public func stop() {
        for (_, tracked) in trackedDevices {
            for (devIdx, cids) in tracked.selfDivertedCIDsByDevice {
                guard let featIdx = tracked.featureIndexByDevice[devIdx] else { continue }
                for cid in cids {
                    let req = LogitechHIDPPParser.buildSetCidReportingRequest(
                        deviceIndex: devIdx,
                        featureIndex: featIdx,
                        controlID: cid,
                        divert: false
                    )
                    let ret = sendHIDPPReport(req, to: tracked.device)
                    Self.logger.notice("Restored cid=\(cid, privacy: .public) devIdx=\(devIdx, privacy: .public) ret=\(ret, privacy: .public)")
                }
            }
            tracked.selfDivertedCIDsByDevice.removeAll()

            IOHIDDeviceRegisterInputReportCallback(
                tracked.device,
                tracked.reportBuffer,
                tracked.bufferCapacity,
                nil,
                nil
            )
        }
        trackedDevices.removeAll()

        if let mgr = manager {
            IOHIDManagerUnscheduleFromRunLoop(mgr, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
            manager = nil
        }
    }

    private func reconcileDiversionForAllDevices() {
        let desiredCID = targetButton?.logitechControlID

        for (_, tracked) in trackedDevices {
            for (devIdx, featIdx) in tracked.featureIndexByDevice {
                let diverted = tracked.selfDivertedCIDsByDevice[devIdx] ?? []
                for cid in diverted where cid != desiredCID {
                    let req = LogitechHIDPPParser.buildSetCidReportingRequest(
                        deviceIndex: devIdx,
                        featureIndex: featIdx,
                        controlID: cid,
                        divert: false
                    )
                    _ = sendHIDPPReport(req, to: tracked.device)
                    tracked.selfDivertedCIDsByDevice[devIdx]?.remove(cid)
                    Self.logger.notice("Restored cid=\(cid, privacy: .public) devIdx=\(devIdx, privacy: .public)")
                }

                if let desiredCID = desiredCID,
                   !(tracked.selfDivertedCIDsByDevice[devIdx]?.contains(desiredCID) ?? false) {
                    let query = LogitechHIDPPParser.buildGetCidReportingRequest(
                        deviceIndex: devIdx,
                        featureIndex: featIdx,
                        controlID: desiredCID
                    )
                    _ = sendHIDPPReport(query, to: tracked.device)
                }
            }
        }
    }

    @discardableResult
    private func sendHIDPPReport(_ req20: [UInt8], to device: IOHIDDevice) -> IOReturn {
        var packet = req20
        let ret20 = IOHIDDeviceSetReport(
            device,
            kIOHIDReportTypeOutput,
            CFIndex(LogitechHIDPPParser.longReportID),
            &packet,
            packet.count
        )
        if ret20 == kIOReturnSuccess {
            return ret20
        }
        var packet19 = Array(req20.dropFirst())
        return IOHIDDeviceSetReport(
            device,
            kIOHIDReportTypeOutput,
            CFIndex(LogitechHIDPPParser.longReportID),
            &packet19,
            packet19.count
        )
    }

    private static let deviceMatchedCallback: IOHIDDeviceCallback = { context, _, _, device in
        guard let context = context else { return }
        let monitor = Unmanaged<LogitechHIDMonitor>.fromOpaque(context).takeUnretainedValue()
        monitor.handleDeviceMatched(device)
    }

    private static let deviceRemovedCallback: IOHIDDeviceCallback = { context, _, _, device in
        guard let context = context else { return }
        let monitor = Unmanaged<LogitechHIDMonitor>.fromOpaque(context).takeUnretainedValue()
        monitor.handleDeviceRemoved(device)
    }

    private static let inputReportCallback: IOHIDReportCallback = { context, _, sender, _, reportID, report, reportLength in
        guard let context = context, let sender = sender, reportLength > 0 else { return }
        let monitor = Unmanaged<LogitechHIDMonitor>.fromOpaque(context).takeUnretainedValue()
        let device = Unmanaged<IOHIDDevice>.fromOpaque(sender).takeUnretainedValue()
        let bytes = Array(UnsafeBufferPointer(start: report, count: reportLength))
        monitor.handleInputReport(device: device, reportID: reportID, bytes: bytes)
    }

    private func handleDeviceMatched(_ device: IOHIDDevice) {
        let key = OpaquePointer(Unmanaged.passUnretained(device).toOpaque())
        if trackedDevices[key] != nil { return }

        guard let usagePage = supportedHIDPPUsagePage(for: device) else {
            return
        }
        let pid = intProperty(device, key: kIOHIDProductIDKey) ?? 0
        let tracked = TrackedDevice(device: device, productID: pid, usagePage: usagePage)
        trackedDevices[key] = tracked

        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(
            device,
            tracked.reportBuffer,
            tracked.bufferCapacity,
            LogitechHIDMonitor.inputReportCallback,
            context
        )

        probeFeatureTable(for: tracked)
    }

    private func probeFeatureTable(for tracked: TrackedDevice) {
        tracked.lastProbeTime = CFAbsoluteTimeGetCurrent()
        let deviceIndices: [UInt8] = (tracked.usagePage == 0xFF43)
            ? [0xFF]
            : [0xFF, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06]

        for devIdx in deviceIndices {
            let req = LogitechHIDPPParser.buildGetFeatureRequest(deviceIndex: devIdx)
            let ret = sendHIDPPReport(req, to: tracked.device)
            Self.logger.notice("Matched pid=\(tracked.productID, privacy: .public) usagePage=\(tracked.usagePage, privacy: .public) probe devIdx=\(devIdx, privacy: .public) ret=\(ret, privacy: .public)")
        }
    }

    private func handleDeviceRemoved(_ device: IOHIDDevice) {
        let key = OpaquePointer(Unmanaged.passUnretained(device).toOpaque())
        guard let tracked = trackedDevices.removeValue(forKey: key) else { return }

        IOHIDDeviceRegisterInputReportCallback(
            tracked.device,
            tracked.reportBuffer,
            tracked.bufferCapacity,
            nil,
            nil
        )

        var heldButtons = Set<MouseTriggerButton>()
        for cids in tracked.pressedCIDsByDevice.values {
            for cid in cids {
                if let btn = LogitechHIDPPParser.button(forControlID: cid) {
                    heldButtons.insert(btn)
                }
            }
        }
        for btn in heldButtons {
            Self.logger.notice("Device removed while held; releasing btn=\(btn.storageKey, privacy: .public)")
            onButtonUp?(btn)
        }
    }

    private func handleInputReport(device: IOHIDDevice, reportID: UInt32, bytes: [UInt8]) {
        let key = OpaquePointer(Unmanaged.passUnretained(device).toOpaque())
        guard let tracked = trackedDevices[key] else { return }

        let now = CFAbsoluteTimeGetCurrent()
        let idleSeconds = tracked.lastActivityTime > 0 ? (now - tracked.lastActivityTime) : 0
        tracked.lastActivityTime = now

        if tracked.featureIndexByDevice.isEmpty {
            if now - tracked.lastProbeTime >= 3.0 {
                probeFeatureTable(for: tracked)
            }
        } else if idleSeconds >= 12.0,
                  now - tracked.lastRecheckTime >= 2.0,
                  let desiredCID = targetButton?.logitechControlID {
            tracked.lastRecheckTime = now
            for (devIdx, featIdx) in tracked.featureIndexByDevice {
                let query = LogitechHIDPPParser.buildGetCidReportingRequest(
                    deviceIndex: devIdx,
                    featureIndex: featIdx,
                    controlID: desiredCID
                )
                _ = sendHIDPPReport(query, to: device)
            }
        }

        if let reply = LogitechHIDPPParser.parseIRootFeatureReply(reportID: reportID, bytes: bytes) {
            tracked.featureIndexByDevice[reply.deviceIndex] = reply.featureIndex
            Self.logger.notice("Discovered 0x1b04 featIdx=\(reply.featureIndex, privacy: .public) devIdx=\(reply.deviceIndex, privacy: .public)")
            if let desiredCID = targetButton?.logitechControlID {
                let query = LogitechHIDPPParser.buildGetCidReportingRequest(
                    deviceIndex: reply.deviceIndex,
                    featureIndex: reply.featureIndex,
                    controlID: desiredCID
                )
                _ = sendHIDPPReport(query, to: device)
            }
            return
        }

        if let reply = LogitechHIDPPParser.parseGetCidReportingReply(
            reportID: reportID,
            bytes: bytes,
            expectedFeatureIndexByDevice: tracked.featureIndexByDevice
        ) {
            guard targetButton?.logitechControlID == reply.controlID,
                  let featIdx = tracked.featureIndexByDevice[reply.deviceIndex] else {
                return
            }
            if reply.isDiverted {
                tracked.didLogRedivertBackoff = false
                Self.logger.debug("CID \(reply.controlID, privacy: .public) already diverted; listening")
            } else {
                let windowStart = now - 15.0
                tracked.recentRedivertTimestamps.removeAll { $0 < windowStart }
                if tracked.recentRedivertTimestamps.count >= 3 {
                    if !tracked.didLogRedivertBackoff {
                        tracked.didLogRedivertBackoff = true
                        Self.logger.notice("Redivert backoff: cid=\(reply.controlID, privacy: .public) overridden externally")
                    }
                    return
                }
                tracked.didLogRedivertBackoff = false
                tracked.recentRedivertTimestamps.append(now)

                let req = LogitechHIDPPParser.buildSetCidReportingRequest(
                    deviceIndex: reply.deviceIndex,
                    featureIndex: featIdx,
                    controlID: reply.controlID,
                    divert: true
                )
                let ret = sendHIDPPReport(req, to: device)
                if ret == kIOReturnSuccess {
                    tracked.selfDivertedCIDsByDevice[reply.deviceIndex, default: []].insert(reply.controlID)
                }
                Self.logger.notice("Diverted cid=\(reply.controlID, privacy: .public) devIdx=\(reply.deviceIndex, privacy: .public) ret=\(ret, privacy: .public)")
            }
            return
        }

        if let reply = LogitechHIDPPParser.parseSetCidReportingReply(
            reportID: reportID,
            bytes: bytes,
            expectedFeatureIndexByDevice: tracked.featureIndexByDevice
        ) {
            Self.logger.notice("SetCidReporting ack cid=\(reply.controlID, privacy: .public) diverted=\(reply.isDiverted, privacy: .public)")
            return
        }

        if let external = LogitechHIDPPParser.parseExternalCidUndivert(
            reportID: reportID,
            bytes: bytes,
            expectedFeatureIndexByDevice: tracked.featureIndexByDevice
        ) {
            if targetButton?.logitechControlID == external.controlID {
                Self.logger.notice("External undivert detected cid=\(external.controlID, privacy: .public); scheduling recheck")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                    self?.recheckDiversionNow()
                }
            }
            return
        }

        if let event = LogitechHIDPPParser.parseDivertedButtonsEvent(
            reportID: reportID,
            bytes: bytes,
            expectedFeatureIndexByDevice: tracked.featureIndexByDevice
        ) {
            let prev = tracked.pressedCIDsByDevice[event.deviceIndex] ?? []
            let curr = event.pressedCIDs
            guard prev != curr else { return }
            tracked.pressedCIDsByDevice[event.deviceIndex] = curr

            let newlyPressed = curr.subtracting(prev)
            let newlyReleased = prev.subtracting(curr)

            for cid in newlyPressed {
                onAnyControlDown?(cid)
                if let btn = LogitechHIDPPParser.button(forControlID: cid) {
                    Self.logger.debug("HID++ DOWN btn=\(btn.storageKey, privacy: .public) cid=\(cid, privacy: .public)")
                    onButtonDown?(btn)
                }
            }
            for cid in newlyReleased {
                if let btn = LogitechHIDPPParser.button(forControlID: cid) {
                    Self.logger.debug("HID++ UP btn=\(btn.storageKey, privacy: .public) cid=\(cid, privacy: .public)")
                    onButtonUp?(btn)
                }
            }
        }
    }

    private func supportedHIDPPUsagePage(for device: IOHIDDevice) -> Int? {
        let supported: Set<Int> = [0xFF43, 0xFF00]
        if let primary = intProperty(device, key: kIOHIDPrimaryUsagePageKey), supported.contains(primary) {
            return primary
        }
        if let pairs = IOHIDDeviceGetProperty(device, kIOHIDDeviceUsagePairsKey as CFString) as? [[String: Any]] {
            for pair in pairs {
                if let page = (pair[kIOHIDDeviceUsagePageKey as String] as? NSNumber)?.intValue,
                   supported.contains(page) {
                    return page
                }
            }
        }
        return nil
    }

    private func intProperty(_ device: IOHIDDevice, key: String) -> Int? {
        (IOHIDDeviceGetProperty(device, key as CFString) as? NSNumber)?.intValue
    }
}
