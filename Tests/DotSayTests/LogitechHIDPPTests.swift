import Testing
@testable import DotSayCore

@Suite("LogitechHIDPP")
struct LogitechHIDPPTests {
    @Test func buildGetFeatureRequestEncodesExpected20ByteFrame() {
        let req = LogitechHIDPPParser.buildGetFeatureRequest(deviceIndex: 0xFF)
        #expect(req.count == 20)
        #expect(req[0] == 0x11)
        #expect(req[1] == 0xFF)
        #expect(req[2] == 0x00)
        #expect(req[3] == 0x0D)
        #expect(req[4] == 0x1B)
        #expect(req[5] == 0x04)
        #expect(req[6...19].allSatisfy { $0 == 0x00 })
    }

    @Test func parseIRootFeatureReplySupports20And19ByteFrames() {
        var reply20 = [UInt8](repeating: 0, count: 20)
        reply20[0] = 0x11
        reply20[1] = 0xFF
        reply20[2] = 0x00
        reply20[3] = 0x0D
        reply20[4] = 0x0B // feature index 11
        let parsed20 = LogitechHIDPPParser.parseIRootFeatureReply(reportID: 0x11, bytes: reply20)
        #expect(parsed20?.deviceIndex == 0xFF)
        #expect(parsed20?.featureIndex == 0x0B)

        // 19-byte slice (reportID stripped by IOKit)
        let reply19 = Array(reply20.dropFirst())
        let parsed19 = LogitechHIDPPParser.parseIRootFeatureReply(reportID: 0x11, bytes: reply19)
        #expect(parsed19?.deviceIndex == 0xFF)
        #expect(parsed19?.featureIndex == 0x0B)

        // ReportID 0 with leading 0x11 byte
        let parsedZeroID = LogitechHIDPPParser.parseIRootFeatureReply(reportID: 0, bytes: reply20)
        #expect(parsedZeroID?.deviceIndex == 0xFF)
        #expect(parsedZeroID?.featureIndex == 0x0B)

        // Mismatched software ID rejected
        var wrongSw = reply20
        wrongSw[3] = 0x0A
        #expect(LogitechHIDPPParser.parseIRootFeatureReply(reportID: 0x11, bytes: wrongSw) == nil)

        // Feature index 0 (unsupported) rejected
        var zeroFeat = reply20
        zeroFeat[4] = 0x00
        #expect(LogitechHIDPPParser.parseIRootFeatureReply(reportID: 0x11, bytes: zeroFeat) == nil)
    }

    @Test func parseDivertedButtonsEventHandlesButtonsAndFiltersNoise() {
        let map: [UInt8: UInt8] = [0xFF: 0x0B]

        func makeEvent(devIdx: UInt8, featIdx: UInt8, funcSw: UInt8, cids: [UInt16]) -> [UInt8] {
            var p = [UInt8](repeating: 0, count: 20)
            p[0] = 0x11
            p[1] = devIdx
            p[2] = featIdx
            p[3] = funcSw
            for (i, cid) in cids.prefix(4).enumerated() {
                p[4 + i * 2] = UInt8((cid >> 8) & 0xFF)
                p[5 + i * 2] = UInt8(cid & 0xFF)
            }
            return p
        }

        // Back (0x0053)
        let back = LogitechHIDPPParser.parseDivertedButtonsEvent(
            reportID: 0x11,
            bytes: makeEvent(devIdx: 0xFF, featIdx: 0x0B, funcSw: 0x00, cids: [0x0053]),
            expectedFeatureIndexByDevice: map
        )
        #expect(back?.pressedCIDs == [0x0053])
        #expect(LogitechHIDPPParser.button(forControlID: 0x0053) == .back)

        // Forward (0x0056) & Middle (0x0052) multi-button chord
        let chord = LogitechHIDPPParser.parseDivertedButtonsEvent(
            reportID: 0x11,
            bytes: makeEvent(devIdx: 0xFF, featIdx: 0x0B, funcSw: 0x00, cids: [0x0056, 0x0052]),
            expectedFeatureIndexByDevice: map
        )
        #expect(chord?.pressedCIDs == [0x0056, 0x0052])
        #expect(LogitechHIDPPParser.button(forControlID: 0x0056) == .forward)
        #expect(LogitechHIDPPParser.button(forControlID: 0x0052) == .middle)

        // Release all (0x0000)
        let release = LogitechHIDPPParser.parseDivertedButtonsEvent(
            reportID: 0x11,
            bytes: makeEvent(devIdx: 0xFF, featIdx: 0x0B, funcSw: 0x00, cids: []),
            expectedFeatureIndexByDevice: map
        )
        #expect(release?.pressedCIDs == [])

        // Reject different feature index (e.g. scroll wheel 0x2121)
        let otherFeature = LogitechHIDPPParser.parseDivertedButtonsEvent(
            reportID: 0x11,
            bytes: makeEvent(devIdx: 0xFF, featIdx: 0x0C, funcSw: 0x00, cids: [0x0053]),
            expectedFeatureIndexByDevice: map
        )
        #expect(otherFeature == nil)

        // Reject non-event-0 packets (e.g. divertedRawXYEvent = 0x10 or reply with sw_id != 0)
        let wrongEvent = LogitechHIDPPParser.parseDivertedButtonsEvent(
            reportID: 0x11,
            bytes: makeEvent(devIdx: 0xFF, featIdx: 0x0B, funcSw: 0x10, cids: [0x0053]),
            expectedFeatureIndexByDevice: map
        )
        #expect(wrongEvent == nil)
        let nonZeroSw = LogitechHIDPPParser.parseDivertedButtonsEvent(
            reportID: 0x11,
            bytes: makeEvent(devIdx: 0xFF, featIdx: 0x0B, funcSw: 0x0D, cids: [0x0053]),
            expectedFeatureIndexByDevice: map
        )
        #expect(nonZeroSw == nil)
    }

    @Test func buildCidReportingRequestsEncodeTemporaryFlags() {
        let getReq = LogitechHIDPPParser.buildGetCidReportingRequest(
            deviceIndex: 0xFF,
            featureIndex: 0x0A,
            controlID: 0x0053
        )
        #expect(getReq.count == 20)
        #expect(getReq[0...5] == [0x11, 0xFF, 0x0A, 0x2D, 0x00, 0x53])
        #expect(getReq[6...19].allSatisfy { $0 == 0x00 })

        let setOn = LogitechHIDPPParser.buildSetCidReportingRequest(
            deviceIndex: 0xFF,
            featureIndex: 0x0A,
            controlID: 0x0053,
            divert: true
        )
        #expect(setOn.count == 20)
        #expect(setOn[0...6] == [0x11, 0xFF, 0x0A, 0x3D, 0x00, 0x53, 0x03])
        #expect(setOn[7...19].allSatisfy { $0 == 0x00 })

        let setOff = LogitechHIDPPParser.buildSetCidReportingRequest(
            deviceIndex: 0xFF,
            featureIndex: 0x0A,
            controlID: 0x0053,
            divert: false
        )
        #expect(setOff.count == 20)
        #expect(setOff[0...6] == [0x11, 0xFF, 0x0A, 0x3D, 0x00, 0x53, 0x02])
        #expect(setOff[7...19].allSatisfy { $0 == 0x00 })
    }

    @Test func parseCidReportingRepliesSupport20And19ByteFramesAndFilterMismatch() {
        let map: [UInt8: UInt8] = [0xFF: 0x0A]

        var getReply20 = [UInt8](repeating: 0, count: 20)
        getReply20[0] = 0x11
        getReply20[1] = 0xFF
        getReply20[2] = 0x0A
        getReply20[3] = 0x2D
        getReply20[4] = 0x00
        getReply20[5] = 0x53
        getReply20[6] = 0x01 // diverted bit set

        let parsedGet20 = LogitechHIDPPParser.parseGetCidReportingReply(
            reportID: 0x11,
            bytes: getReply20,
            expectedFeatureIndexByDevice: map
        )
        #expect(parsedGet20?.deviceIndex == 0xFF)
        #expect(parsedGet20?.controlID == 0x0053)
        #expect(parsedGet20?.isDiverted == true)

        var getReply19 = Array(getReply20.dropFirst())
        getReply19[5] = 0x00 // not diverted
        let parsedGet19 = LogitechHIDPPParser.parseGetCidReportingReply(
            reportID: 0x11,
            bytes: getReply19,
            expectedFeatureIndexByDevice: map
        )
        #expect(parsedGet19?.controlID == 0x0053)
        #expect(parsedGet19?.isDiverted == false)

        var setReply20 = getReply20
        setReply20[3] = 0x3D
        let parsedSet20 = LogitechHIDPPParser.parseSetCidReportingReply(
            reportID: 0x11,
            bytes: setReply20,
            expectedFeatureIndexByDevice: map
        )
        #expect(parsedSet20?.deviceIndex == 0xFF)
        #expect(parsedSet20?.controlID == 0x0053)
        #expect(parsedSet20?.isDiverted == true)

        let parsedSet19 = LogitechHIDPPParser.parseSetCidReportingReply(
            reportID: 0x11,
            bytes: Array(setReply20.dropFirst()),
            expectedFeatureIndexByDevice: map
        )
        #expect(parsedSet19?.isDiverted == true)

        // Reject wrong feature index and wrong software ID
        var badFeat = setReply20
        badFeat[2] = 0x09
        #expect(LogitechHIDPPParser.parseSetCidReportingReply(reportID: 0x11, bytes: badFeat, expectedFeatureIndexByDevice: map) == nil)
        var badSw = getReply20
        badSw[3] = 0x2A
        #expect(LogitechHIDPPParser.parseGetCidReportingReply(reportID: 0x11, bytes: badSw, expectedFeatureIndexByDevice: map) == nil)
    }

    @Test func parseExternalCidUndivertDetectsOtherClientClearAndIgnoresOwnOrDiverted() {
        let map: [UInt8: UInt8] = [0xFF: 0x0A]
        var packet = [UInt8](repeating: 0, count: 20)
        packet[0] = 0x11
        packet[1] = 0xFF
        packet[2] = 0x0A
        packet[3] = 0x35 // func 3 (setCidReporting), external sw_id 5
        packet[4] = 0x00
        packet[5] = 0x53 // Back
        packet[6] = 0x02 // dvalid=1, divert=0

        let detected = LogitechHIDPPParser.parseExternalCidUndivert(
            reportID: 0x11,
            bytes: packet,
            expectedFeatureIndexByDevice: map
        )
        #expect(detected?.deviceIndex == 0xFF)
        #expect(detected?.controlID == 0x0053)

        // Ignore own software ID (0x0D)
        var ownPacket = packet
        ownPacket[3] = 0x3D
        #expect(LogitechHIDPPParser.parseExternalCidUndivert(reportID: 0x11, bytes: ownPacket, expectedFeatureIndexByDevice: map) == nil)

        // Ignore external divert-ON (bit 0 = 1)
        var divertOn = packet
        divertOn[6] = 0x03
        #expect(LogitechHIDPPParser.parseExternalCidUndivert(reportID: 0x11, bytes: divertOn, expectedFeatureIndexByDevice: map) == nil)

        // Ignore wrong feature index
        var wrongFeat = packet
        wrongFeat[2] = 0x08
        #expect(LogitechHIDPPParser.parseExternalCidUndivert(reportID: 0x11, bytes: wrongFeat, expectedFeatureIndexByDevice: map) == nil)
    }
}
