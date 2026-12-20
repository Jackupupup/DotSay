import Foundation

public enum TriggerSource: String, Equatable, Sendable {
    case keyboard
    case mouse
}

public enum RecordingMode: String, Equatable, Sendable {
    case pushToTalk
    case handsFree
}

public enum CancelReason: String, Equatable, Sendable {
    case tooShort
    case chorded
    case userCancelled
}

public enum TriggerState: Equatable, Sendable {
    case idle
    case pressing(startedAt: Date, source: TriggerSource)
    case handsFree(source: TriggerSource)
    case processing
}

public enum TriggerAction: Equatable, Sendable {
    case startRecording(mode: RecordingMode)
    case switchToHandsFree
    case finishRecording
    case cancelRecording(reason: CancelReason)
}

public final class TriggerStateMachine {
    public private(set) var state: TriggerState = .idle
    public var holdThresholdSeconds: TimeInterval
    public var debounceSeconds: TimeInterval

    public init(holdThresholdSeconds: TimeInterval = 0.30, debounceSeconds: TimeInterval = 0.04) {
        self.holdThresholdSeconds = max(0.10, holdThresholdSeconds)
        self.debounceSeconds = max(0.0, debounceSeconds)
    }

    public var isRecordingActive: Bool {
        switch state {
        case .pressing, .handsFree:
            return true
        case .idle, .processing:
            return false
        }
    }

    public var isBusy: Bool {
        state != .idle
    }

    @discardableResult
    public func handlePressDown(source: TriggerSource, at now: Date = Date()) -> TriggerAction? {
        switch state {
        case .idle:
            state = .pressing(startedAt: now, source: source)
            return .startRecording(mode: .pushToTalk)
        case .handsFree:
            state = .processing
            return .finishRecording
        case .pressing, .processing:
            return nil
        }
    }

    @discardableResult
    public func handlePressUp(source: TriggerSource, at now: Date = Date()) -> TriggerAction? {
        switch state {
        case .pressing(let startedAt, let activeSource) where activeSource == source:
            let elapsed = now.timeIntervalSince(startedAt)
            if elapsed < debounceSeconds {
                state = .idle
                return .cancelRecording(reason: .tooShort)
            } else if elapsed < holdThresholdSeconds {
                state = .handsFree(source: activeSource)
                return .switchToHandsFree
            } else {
                state = .processing
                return .finishRecording
            }
        case .pressing, .handsFree, .processing, .idle:
            return nil
        }
    }

    @discardableResult
    public func handleChordedWithOtherKey() -> TriggerAction? {
        guard case .pressing = state else {
            return nil
        }
        state = .idle
        return .cancelRecording(reason: .chorded)
    }

    @discardableResult
    public func handleCancel() -> TriggerAction? {
        switch state {
        case .pressing, .handsFree, .processing:
            state = .idle
            return .cancelRecording(reason: .userCancelled)
        case .idle:
            return nil
        }
    }

    @discardableResult
    public func beginExternalProcessing() -> Bool {
        guard state == .idle else { return false }
        state = .processing
        return true
    }

    public func completeProcessing() {
        if case .processing = state {
            state = .idle
        }
    }

    public func reset() {
        state = .idle
    }
}
