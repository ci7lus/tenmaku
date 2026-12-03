import CoreGraphics
import Foundation

/// Diagnostic observations only. This type never decides whether input can pass or protection can end.
public struct AKeyDiagnosticTrace {
    public struct Snapshot: Equatable {
        public var hidDown: Bool
        public var sessionDown: Bool
        public var secureInput: Bool
        public var listenAllowed: Bool
        public var tapEnabled: Bool

        public init(hidDown: Bool, sessionDown: Bool, secureInput: Bool, listenAllowed: Bool, tapEnabled: Bool) {
            self.hidDown = hidDown
            self.sessionDown = sessionDown
            self.secureInput = secureInput
            self.listenAllowed = listenAllowed
            self.tapEnabled = tapEnabled
        }

        var fields: String {
            "hidDown=\(hidDown) sessionDown=\(sessionDown) secureInput=\(secureInput) listenAllowed=\(listenAllowed) tapEnabled=\(tapEnabled)"
        }
    }

    private var previous: Snapshot?
    private var lastSampleTime: TimeInterval?
    private var repeatSource: (pid: Int64, state: Int64)?

    public init() {}

    public mutating func sample(_ snapshot: Snapshot, now: TimeInterval) -> String? {
        let gap = lastSampleTime.map { now - $0 } ?? 0
        defer {
            previous = snapshot
            lastSampleTime = now
        }
        let reason: String
        if previous == nil { reason = "initial" }
        else if gap > 0.25 { reason = "sampling-gap" }
        else if previous != snapshot { reason = "changed" }
        else { return nil }
        return "A-key state. reason=\(reason) keyCode=0 sampleGapSeconds=\(gap) \(snapshot.fields)"
    }

    public mutating func event(type: CGEventType, event: CGEvent, snapshot: Snapshot) -> String? {
        guard type == .keyDown || type == .keyUp,
              event.getIntegerValueField(.keyboardEventKeycode) == 0 else { return nil }
        let pid = event.getIntegerValueField(.eventSourceUnixProcessID)
        let state = event.getIntegerValueField(.eventSourceStateID)
        let repeating = type == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        if repeating {
            guard repeatSource?.pid != pid || repeatSource?.state != state else { return nil }
            repeatSource = (pid, state)
        } else {
            repeatSource = nil
        }
        let name = type == .keyDown ? "keyDown" : "keyUp"
        return "A-key event. event=\(name) keyCode=0 sourcePID=\(pid) sourceState=\(state) repeat=\(repeating) eventTimestamp=\(event.timestamp) \(snapshot.fields)"
    }
}
