import Foundation
import Testing
@testable import DotSayCore

@Suite("TriggerStateMachine")
struct TriggerStateMachineTests {
    @Test func longPressFinishesOnRelease() {
        let sm = TriggerStateMachine(holdThresholdSeconds: 0.30, debounceSeconds: 0.04)
        let t0 = Date(timeIntervalSince1970: 1000)

        #expect(sm.handlePressDown(source: .keyboard, at: t0) == .startRecording(mode: .pushToTalk))
        #expect(sm.isRecordingActive)

        let action = sm.handlePressUp(source: .keyboard, at: t0.addingTimeInterval(0.45))
        #expect(action == .finishRecording)
        #expect(sm.state == .processing)

        sm.completeProcessing()
        #expect(sm.state == .idle)
    }

    @Test func shortPressEntersHandsFreeAndSecondPressFinishes() {
        let sm = TriggerStateMachine(holdThresholdSeconds: 0.30, debounceSeconds: 0.04)
        let t0 = Date(timeIntervalSince1970: 1000)

        #expect(sm.handlePressDown(source: .mouse, at: t0) == .startRecording(mode: .pushToTalk))
        #expect(sm.handlePressUp(source: .mouse, at: t0.addingTimeInterval(0.15)) == .switchToHandsFree)
        #expect(sm.state == .handsFree(source: .mouse))

        #expect(sm.handlePressDown(source: .mouse, at: t0.addingTimeInterval(2.0)) == .finishRecording)
        #expect(sm.state == .processing)

        #expect(sm.handlePressUp(source: .mouse, at: t0.addingTimeInterval(2.1)) == nil)
        #expect(sm.state == .processing)
    }

    @Test func microBounceCancelsSilently() {
        let sm = TriggerStateMachine(holdThresholdSeconds: 0.30, debounceSeconds: 0.04)
        let t0 = Date(timeIntervalSince1970: 1000)

        _ = sm.handlePressDown(source: .keyboard, at: t0)
        #expect(sm.handlePressUp(source: .keyboard, at: t0.addingTimeInterval(0.02)) == .cancelRecording(reason: .tooShort))
        #expect(sm.state == .idle)
    }

    @Test func escapeCancelsInAllActiveStates() {
        let sm = TriggerStateMachine(holdThresholdSeconds: 0.30, debounceSeconds: 0.04)
        let t0 = Date(timeIntervalSince1970: 1000)

        #expect(sm.handleCancel() == nil)

        _ = sm.handlePressDown(source: .keyboard, at: t0)
        #expect(sm.handleCancel() == .cancelRecording(reason: .userCancelled))
        #expect(sm.state == .idle)

        _ = sm.handlePressDown(source: .keyboard, at: t0)
        _ = sm.handlePressUp(source: .keyboard, at: t0.addingTimeInterval(0.1))
        #expect(sm.state == .handsFree(source: .keyboard))
        #expect(sm.handleCancel() == .cancelRecording(reason: .userCancelled))
        #expect(sm.state == .idle)

        _ = sm.handlePressDown(source: .keyboard, at: t0)
        _ = sm.handlePressUp(source: .keyboard, at: t0.addingTimeInterval(0.5))
        #expect(sm.state == .processing)
        #expect(sm.handleCancel() == .cancelRecording(reason: .userCancelled))
        #expect(sm.state == .idle)
    }

    @Test func chordedWithOtherKeyCancelsPressing() {
        let sm = TriggerStateMachine(holdThresholdSeconds: 0.30, debounceSeconds: 0.04)
        let t0 = Date(timeIntervalSince1970: 1000)

        _ = sm.handlePressDown(source: .keyboard, at: t0)
        #expect(sm.handleChordedWithOtherKey() == .cancelRecording(reason: .chorded))
        #expect(sm.state == .idle)
        #expect(sm.handlePressUp(source: .keyboard, at: t0.addingTimeInterval(0.5)) == nil)
    }

    @Test func externalProcessingBlocksConcurrentPressAndSupportsEscCancel() {
        let sm = TriggerStateMachine(holdThresholdSeconds: 0.30, debounceSeconds: 0.04)

        #expect(sm.beginExternalProcessing() == true)
        #expect(sm.state == .processing)
        #expect(sm.beginExternalProcessing() == false)
        #expect(sm.handlePressDown(source: .keyboard) == nil)
        #expect(sm.handlePressDown(source: .mouse) == nil)
        #expect(sm.handleCancel() == .cancelRecording(reason: .userCancelled))
        #expect(sm.state == .idle)
    }
}
