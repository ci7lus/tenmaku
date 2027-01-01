import Carbon
import CoreGraphics
import Foundation
import IOKit.hidsystem

/// Classify events and track held controls. The caller owns tap installation and event delivery.
/// Pass monotonic uptime. Block PIDs of zero or less because they are indistinguishable from physical input.
public struct SessionInputFilter {
    public enum UnlockHoldUpdate: Equatable {
        case awaitingRelease
        case readyForAuthentication
    }

    private enum Hold {
        case timing(since: TimeInterval)
        case awaitingReleaseCue
        case qualified
    }

    private let holdDurations: InputHoldDurations
    private let unlockKey: UnlockKey
    public private(set) var pressedKeys: Set<CGKeyCode> = []
    private var initialKeys: Set<CGKeyCode> = []
    private var pressedButtons: Set<Int64> = []
    private var holds: [CGKeyCode: Hold] = [:]
    private var releasedUnlockKeys: Set<CGKeyCode> = []
    private var escapeRequested = false

    public private(set) var isEngaged = false
    public var isDraining: Bool { !isEngaged && hasPressedControls }
    public var hasPressedControls: Bool { !pressedKeys.isEmpty || !pressedButtons.isEmpty }
    public var pressedKeyCount: Int { pressedKeys.count }
    public var pressedButtonCount: Int { pressedButtons.count }
    public var releaseSnapshot: InputReleaseSnapshot {
        InputReleaseSnapshot(initialKeys: initialKeys.sorted(),
            observedKeys: pressedKeys.subtracting(initialKeys).sorted(), buttonCount: pressedButtons.count)
    }

    public init(holdDurations: InputHoldDurations = .standard, unlockKey: UnlockKey = .any) {
        self.holdDurations = holdDurations
        self.unlockKey = unlockKey
    }

    public mutating func engage(pressedKeys: Set<CGKeyCode> = [], pressedButtons: Set<Int64> = []) {
        // Keep tracking controls that are still held when protection is restarted.
        initialKeys.formUnion(pressedKeys.subtracting([57]).subtracting(self.pressedKeys))
        self.pressedKeys.formUnion(pressedKeys.subtracting([57]))
        self.pressedButtons.formUnion(pressedButtons)
        holds.removeAll()
        releasedUnlockKeys.removeAll()
        escapeRequested = false
        isEngaged = true
    }

    public mutating func release(afterSessionLock: Bool = false) {
        isEngaged = false
        holds.removeAll()
        releasedUnlockKeys.removeAll()
        escapeRequested = false
        if afterSessionLock {
            pressedKeys = []
            initialKeys = []
            pressedButtons = []
        }
    }

    public enum ReleaseOutcome {
        case escape, waiting, released
    }

    /// Check Esc and release in one operation. Keep an Esc request until handoff or the next poll.
    public mutating func attemptRelease(now: TimeInterval) -> ReleaseOutcome {
        settleDueHolds(now: now)
        if escapeRequested { return .escape }
        return releaseIfReady() ? .released : .waiting
    }

    mutating func releaseIfReady() -> Bool {
        guard isEngaged, !hasPressedControls, !escapeRequested else { return false }
        release()
        return true
    }

    /// Return true to pass the event through, or false for the caller to drop it.
    public mutating func handle(type: CGEventType, event: CGEvent, now: TimeInterval) -> Bool {
        switch type {
        case .keyDown, .keyUp, .flagsChanged,
             .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
             .otherMouseDown, .otherMouseUp, .mouseMoved,
             .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel:
            break
        default:
            return true
        }
        guard isEngaged || isDraining else { return true }
        guard event.getIntegerValueField(.eventSourceUnixProcessID) <= 0 else { return true }

        // Record a completed hold before processing the release so it is available to the next poll.
        settleDueHolds(now: now)
        // Block and track new physical input while draining.
        // Wait for all controls to be released so held modifiers do not carry over to new key presses.
        switch type {
        case .keyDown:
            let code = CGKeyCode(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
            guard code != 57 else { return false }
            let wasNew = pressedKeys.insert(code).inserted
            if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 { initialKeys.remove(code) }
            if isEngaged, wasNew, event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                beginHold(for: code, now: now)
            }
        case .keyUp:
            let code = CGKeyCode(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
            pressedKeys.remove(code)
            initialKeys.remove(code)
            endHold(for: code)
        case .flagsChanged:
            let code = CGKeyCode(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
            // Caps Lock reports a toggle without creating a held state.
            guard [54, 55, 56, 58, 59, 60, 61, 62, 63].contains(code) else { return false }
            switch Self.modifierIsDown(code, flags: event.flags) {
            case false:
                initialKeys.remove(code)
                pressedKeys.remove(code)
                endHold(for: code)
            case true:
                initialKeys.remove(code)
                let wasNew = pressedKeys.insert(code).inserted
                if isEngaged, wasNew { beginHold(for: code, now: now) }
            case nil:
                // Aggregate flags without side information cannot prove this key was released.
                pressedKeys.insert(code)
            }
        case .leftMouseDown:
            pressedButtons.insert(0)
        case .rightMouseDown:
            pressedButtons.insert(1)
        case .otherMouseDown:
            pressedButtons.insert(event.getIntegerValueField(.mouseEventButtonNumber))
        case .leftMouseUp:
            pressedButtons.remove(0)
        case .rightMouseUp:
            pressedButtons.remove(1)
        case .otherMouseUp:
            pressedButtons.remove(event.getIntegerValueField(.mouseEventButtonNumber))
        default:
            break
        }
        return false
    }

    private static func modifierIsDown(_ code: CGKeyCode, flags: CGEventFlags) -> Bool? {
        let mask: CGEventFlags
        let side: Int32
        let opposite: Int32
        switch code {
        case 56: (mask, side, opposite) = (.maskShift, NX_DEVICELSHIFTKEYMASK, NX_DEVICERSHIFTKEYMASK)
        case 60: (mask, side, opposite) = (.maskShift, NX_DEVICERSHIFTKEYMASK, NX_DEVICELSHIFTKEYMASK)
        case 59: (mask, side, opposite) = (.maskControl, NX_DEVICELCTLKEYMASK, NX_DEVICERCTLKEYMASK)
        case 62: (mask, side, opposite) = (.maskControl, NX_DEVICERCTLKEYMASK, NX_DEVICELCTLKEYMASK)
        case 58: (mask, side, opposite) = (.maskAlternate, NX_DEVICELALTKEYMASK, NX_DEVICERALTKEYMASK)
        case 61: (mask, side, opposite) = (.maskAlternate, NX_DEVICERALTKEYMASK, NX_DEVICELALTKEYMASK)
        case 55: (mask, side, opposite) = (.maskCommand, NX_DEVICELCMDKEYMASK, NX_DEVICERCMDKEYMASK)
        case 54: (mask, side, opposite) = (.maskCommand, NX_DEVICERCMDKEYMASK, NX_DEVICELCMDKEYMASK)
        case 63: return flags.contains(.maskSecondaryFn)
        default: return nil
        }
        if flags.rawValue & UInt64(side) != 0 { return true }
        if !flags.contains(mask) || flags.rawValue & UInt64(opposite) != 0 { return false }
        return nil
    }

    public mutating func takeUnlockHoldUpdate(now: TimeInterval) -> UnlockHoldUpdate? {
        settleDueHolds(now: now)
        let readyForAuthentication = releasedUnlockKeys.contains { !pressedKeys.contains($0) }
        releasedUnlockKeys.removeAll()
        var needsReleaseCue = false
        for (code, hold) in holds {
            guard case .awaitingReleaseCue = hold else { continue }
            holds[code] = .qualified
            needsReleaseCue = true
        }
        if readyForAuthentication { return .readyForAuthentication }
        return needsReleaseCue ? .awaitingRelease : nil
    }

    public mutating func takeEscapeRequest(now: TimeInterval) -> Bool {
        settleDueHolds(now: now)
        let requested = escapeRequested
        escapeRequested = false
        return requested
    }

    private mutating func beginHold(for code: CGKeyCode, now: TimeInterval) {
        releasedUnlockKeys.remove(code)
        if Int(code) == kVK_Escape || unlockKey.matches(virtualKey: code) {
            holds[code] = .timing(since: now)
        }
    }

    private mutating func endHold(for code: CGKeyCode) {
        guard let hold = holds.removeValue(forKey: code), Int(code) != kVK_Escape else { return }
        if case .timing = hold { return }
        releasedUnlockKeys.insert(code)
    }

    private mutating func settleDueHolds(now: TimeInterval) {
        guard isEngaged else { return }
        for (code, hold) in holds {
            guard case .timing(let startedAt) = hold else { continue }
            let isEscape = Int(code) == kVK_Escape
            guard now - startedAt >= holdDurations.seconds(isEscape: isEscape) else { continue }
            if isEscape {
                holds[code] = .qualified
                escapeRequested = true
            } else {
                holds[code] = .awaitingReleaseCue
            }
        }
    }
}
