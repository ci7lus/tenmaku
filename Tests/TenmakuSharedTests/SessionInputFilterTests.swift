import CoreGraphics
import Foundation
import IOKit.hidsystem
import XCTest
@testable import TenmakuShared

private struct CheckFailure: Error, CustomStringConvertible {
    let description: String
}

private func expect(_ condition: Bool, _ message: String) throws {
    if !condition { throw CheckFailure(description: message) }
}

// Create CGEvents without installing an event tap or posting events.
private func event(pid: Int64 = 0, key: CGKeyCode? = nil, button: Int64? = nil, repeating: Bool = false, flags: CGEventFlags = []) -> CGEvent {
    let event = CGEvent(source: nil)!
    event.flags = flags
    if let key {
        event.type = .keyDown
        event.setIntegerValueField(.keyboardEventKeycode, value: Int64(key))
        event.setIntegerValueField(.keyboardEventAutorepeat, value: repeating ? 1 : 0)
    } else if let button {
        event.type = .otherMouseDown
        event.setIntegerValueField(.mouseEventButtonNumber, value: button)
    }
    // Keep keyboard and mouse fields on separate CGEvents.
    event.setIntegerValueField(.eventSourceUnixProcessID, value: pid)
    return event
}

final class SessionInputFilterTests: XCTestCase {
    func testInheritedModifierDownDoesNotCountAsRelease() {
        let modifiers: [(CGKeyCode, CGEventFlags, Int32)] = [
            (56, .maskShift, NX_DEVICELSHIFTKEYMASK), (60, .maskShift, NX_DEVICERSHIFTKEYMASK),
            (59, .maskControl, NX_DEVICELCTLKEYMASK), (62, .maskControl, NX_DEVICERCTLKEYMASK),
            (58, .maskAlternate, NX_DEVICELALTKEYMASK), (61, .maskAlternate, NX_DEVICERALTKEYMASK),
            (55, .maskCommand, NX_DEVICELCMDKEYMASK), (54, .maskCommand, NX_DEVICERCMDKEYMASK),
            (63, .maskSecondaryFn, 0),
        ]
        for (code, mask, side) in modifiers {
            var filter = SessionInputFilter()
            filter.engage(pressedKeys: [code])
            let down = mask.union(CGEventFlags(rawValue: UInt64(side)))
            _ = filter.handle(type: .flagsChanged, event: event(key: code, flags: down), now: 1)
            XCTAssertFalse(filter.releaseIfReady(), "Modifier \(code) is physically down")
            XCTAssertEqual(filter.releaseSnapshot.observedKeys, [code])
            _ = filter.handle(type: .flagsChanged, event: event(key: code), now: 2)
            XCTAssertTrue(filter.releaseIfReady())
        }
    }

    func testAmbiguousModifierFlagsKeepBlockingUntilAConfirmedRelease() {
        var filter = SessionInputFilter()
        filter.engage(pressedKeys: [56])
        for now in [1.0, 2.0] {
            _ = filter.handle(type: .flagsChanged, event: event(key: 56, flags: .maskShift), now: now)
            XCTAssertFalse(filter.releaseIfReady())
        }
        // Left Shift can be released while Right Shift remains held.
        let right = CGEventFlags.maskShift.union(CGEventFlags(rawValue: UInt64(NX_DEVICERSHIFTKEYMASK)))
        _ = filter.handle(type: .flagsChanged, event: event(key: 60, flags: right), now: 3)
        _ = filter.handle(type: .flagsChanged, event: event(key: 56, flags: right), now: 4)
        XCTAssertEqual(filter.releaseSnapshot.keys, [60])
        XCTAssertFalse(filter.releaseIfReady())
        _ = filter.handle(type: .flagsChanged, event: event(key: 60), now: 5)
        XCTAssertTrue(filter.releaseIfReady())
    }

    func testInheritedKeyWaitsWithoutEndingProtectionAndOnlyPhysicalReleaseClearsIt() {
        var filter = SessionInputFilter()
        filter.engage(pressedKeys: [0, 57])
        XCTAssertEqual(filter.releaseSnapshot.initialKeys, [0])
        XCTAssertEqual(filter.releaseSnapshot.observedKeys, [])
        XCTAssertFalse(filter.releaseIfReady())
        XCTAssertTrue(filter.isEngaged)
        XCTAssertFalse(filter.isDraining)
        XCTAssertTrue(filter.handle(type: .keyUp, event: event(pid: 123, key: 0), now: 100))
        XCTAssertFalse(filter.releaseIfReady())
        XCTAssertEqual(filter.releaseSnapshot.initialKeys, [0])
        XCTAssertFalse(filter.handle(type: .keyDown, event: event(key: 0, repeating: true), now: 101))
        XCTAssertEqual(filter.releaseSnapshot.initialKeys, [0])
        XCTAssertFalse(filter.handle(type: .keyDown, event: event(key: 0), now: 102))
        XCTAssertEqual(filter.releaseSnapshot.initialKeys, [])
        XCTAssertEqual(filter.releaseSnapshot.observedKeys, [0])
        XCTAssertFalse(filter.handle(type: .keyUp, event: event(key: 0), now: 103))
        XCTAssertTrue(filter.releaseIfReady())
        XCTAssertFalse(filter.isEngaged || filter.isDraining)
    }

    func testReleaseChecksNewInputAtomicallyAndKeepsOtherControlsBlocked() {
        var filter = SessionInputFilter()
        filter.engage()
        XCTAssertTrue(filter.releaseSnapshot.isReady)
        _ = filter.handle(type: .flagsChanged, event: event(key: 56, flags: .maskShift), now: 1)
        _ = filter.handle(type: .leftMouseDown, event: event(button: 0), now: 2)
        XCTAssertFalse(filter.releaseIfReady())
        XCTAssertTrue(filter.isEngaged)
        XCTAssertFalse(filter.handle(type: .mouseMoved, event: event(), now: 3))
        XCTAssertEqual(filter.releaseSnapshot.observedKeys, [56])
        XCTAssertEqual(filter.releaseSnapshot.buttonCount, 1)
        _ = filter.handle(type: .flagsChanged, event: event(key: 56), now: 4)
        XCTAssertFalse(filter.releaseIfReady())
        _ = filter.handle(type: .leftMouseUp, event: event(button: 0), now: 5)
        XCTAssertTrue(filter.releaseIfReady())
    }

    func testReengagementPreservesOriginAndConfirmedHandoffClearsIt() {
        var filter = SessionInputFilter()
        filter.engage(pressedKeys: [0])
        _ = filter.handle(type: .keyDown, event: event(key: 1), now: 1)
        filter.engage(pressedKeys: [0, 1, 2])
        XCTAssertEqual(filter.releaseSnapshot.initialKeys, [0, 2])
        XCTAssertEqual(filter.releaseSnapshot.observedKeys, [1])
        filter.release(afterSessionLock: true)
        XCTAssertTrue(filter.releaseSnapshot.isReady)
        XCTAssertFalse(filter.releaseIfReady(), "An inactive filter must not authorize another release")
    }

    func testOnlySelectedPhysicalKeyRequestsTouchIDAndEscapeStillWorks() throws {
        let durations = try XCTUnwrap(InputHoldDurations(unlockSeconds: 2, escapeSeconds: 3))
        var filter = SessionInputFilter(holdDurations: durations, unlockKey: .space)
        filter.engage()

        XCTAssertFalse(filter.handle(type: .keyDown, event: event(key: 0), now: 1))
        XCTAssertFalse(filter.handle(type: .flagsChanged, event: event(key: 55, flags: .maskCommand), now: 1))
        XCTAssertTrue(filter.handle(type: .keyDown, event: event(pid: 123, key: 49), now: 1))
        XCTAssertNil(filter.takeUnlockHoldUpdate(now: 4))

        XCTAssertFalse(filter.handle(type: .keyDown, event: event(key: 49), now: 5))
        XCTAssertNil(filter.takeUnlockHoldUpdate(now: 6.99))
        XCTAssertEqual(filter.takeUnlockHoldUpdate(now: 7), .awaitingRelease)
        XCTAssertTrue(filter.handle(type: .keyUp, event: event(pid: 123, key: 49), now: 7.1))
        XCTAssertNil(filter.takeUnlockHoldUpdate(now: 7.2))
        XCTAssertFalse(filter.handle(type: .keyUp, event: event(key: 0), now: 7.3))
        XCTAssertNil(filter.takeUnlockHoldUpdate(now: 7.4))
        XCTAssertFalse(filter.handle(type: .keyUp, event: event(key: 49), now: 7.5))
        XCTAssertEqual(filter.takeUnlockHoldUpdate(now: 7.6), .readyForAuthentication)
        XCTAssertTrue(filter.isEngaged)
        XCTAssertNil(filter.takeUnlockHoldUpdate(now: 7.7))

        XCTAssertFalse(filter.handle(type: .keyDown, event: event(key: 53), now: 8))
        XCTAssertFalse(filter.takeEscapeRequest(now: 10.99))
        XCTAssertTrue(filter.takeEscapeRequest(now: 11))
        XCTAssertNil(filter.takeUnlockHoldUpdate(now: 11))
    }

    func testKeyboardUsageMatchesSelectedKey() {
        XCTAssertTrue(UnlockKey.space.matches(hidUsage: 0x2C))
        XCTAssertFalse(UnlockKey.space.matches(hidUsage: 0x28))
        XCTAssertFalse(UnlockKey.space.matches(hidUsage: 0x29))
        XCTAssertTrue(UnlockKey.any.matches(hidUsage: 0x28))
        XCTAssertFalse(UnlockKey.any.matches(hidUsage: 0x29))
    }

    func testSelectableKeysHaveUniqueVirtualKeyMappings() {
        let keys = UnlockKey.allCases.filter { $0 != .any }
        let codes = keys.compactMap { key -> CGKeyCode? in
            let matches = (0..<128).map(CGKeyCode.init).filter { key.matches(virtualKey: $0) }
            XCTAssertEqual(matches.count, 1, "\(key)")
            return matches.first
        }
        XCTAssertEqual(Set(codes).count, keys.count)
        XCTAssertNil(UnlockKey(rawValue: 0x29))
    }

    func testKeyCaptureMapsPhysicalPositionToBothBackends() throws {
        let space = try XCTUnwrap(UnlockKey(virtualKey: 49))
        XCTAssertTrue(space.matches(virtualKey: 49))
        XCTAssertTrue(space.matches(hidUsage: 0x2C))
        let f5 = try XCTUnwrap(UnlockKey(virtualKey: 0x60))
        XCTAssertTrue(f5.matches(hidUsage: 0x3E))
        XCTAssertNil(UnlockKey(virtualKey: 53))
        XCTAssertNil(UnlockKey(virtualKey: 0x39))
    }

    func testMissedKeyUpKeepsInputBlockedUntilConfirmedSystemLock() throws {
        var filter = SessionInputFilter()
        filter.engage()
        _ = filter.handle(type: .keyDown, event: event(key: 0), now: 0)
        // If Secure Event Input hides a release event, keep tracking the held input through normal unlock.
        filter.release(afterSessionLock: false)
        try expect(filter.isDraining, "Held input passed through before its release was confirmed")
        try expect(!filter.handle(type: .mouseMoved, event: event(), now: 10), "Input passed through while waiting for release")
        // The caller can release input again after verifying the lock screen is active so macOS can receive authentication input.
        filter.release(afterSessionLock: true)
        try expect(!filter.isDraining && !filter.hasPressedControls, "Input remained blocked after the lock was confirmed")
        try expect(filter.handle(type: .keyDown, event: event(key: 0), now: 11), "Input could not reach macOS authentication")
    }

    // Pass physical input while the filter is inactive.
    func testIdleInput() throws {
        var filter = SessionInputFilter()
        try expect(filter.handle(type: .keyDown, event: event(), now: 0), "A key press was blocked while the filter was inactive")
        try expect(!filter.isEngaged && !filter.isDraining && !filter.hasPressedControls, "The inactive filter tracked input as pressed")
    }

    // Block all in-scope PID 0 events while the filter is engaged.
    func testPhysicalInput() throws {
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .leftMouseUp,
            .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp, .mouseMoved,
            .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel]
        for type in types {
            var filter = SessionInputFilter()
            filter.engage()
            try expect(!filter.handle(type: type, event: event(key: 56), now: 0), "In-scope event \(type.rawValue) passed through")
        }
    }

    // Block unknown sources the same way as PID 0.
    func testUnknownSource() throws {
        var filter = SessionInputFilter()
        filter.engage()
        // The field has no missing-value sentinel, so unknown and missing sources are both 0 at the API boundary.
        try expect(!filter.handle(type: .mouseMoved, event: event(pid: 0), now: 0), "An event from an unknown source passed through")
        try expect(!filter.handle(type: .keyDown, event: event(pid: -1), now: 0), "An event with a negative PID passed through")
    }

    // Pass events with positive PIDs without tracking them as presses or holds.
    func testSyntheticInput() throws {
        var filter = SessionInputFilter()
        filter.engage()
        try expect(filter.handle(type: .keyDown, event: event(pid: 1234, key: 1), now: 0), "A synthetic key press was blocked")
        try expect(filter.handle(type: .leftMouseDown, event: event(pid: 1234), now: 0), "A synthetic click was blocked")
        try expect(!filter.hasPressedControls, "Synthetic input counted as a physical press")
        try expect(filter.takeUnlockHoldUpdate(now: 60) == nil, "Synthetic input made an unlock request")
        filter.release()
        try expect(!filter.isDraining, "Synthetic input left the filter draining")
    }

    // Key repeat preserves the original hold start and issues one cue until the key is released.
    func testRepeatHold() throws {
        var filter = SessionInputFilter(holdDurations: InputHoldDurations(unlockSeconds: 5, escapeSeconds: 10)!)
        filter.engage()
        _ = filter.handle(type: .keyDown, event: event(key: 0), now: 10)
        _ = filter.handle(type: .keyDown, event: event(key: 0, repeating: true), now: 14)
        try expect(filter.takeUnlockHoldUpdate(now: 14.99) == nil, "A request was made before the hold threshold")
        XCTAssertEqual(filter.takeUnlockHoldUpdate(now: 15), .awaitingRelease, "Key repeat extended the required hold")
        XCTAssertNil(filter.takeUnlockHoldUpdate(now: 20), "The same hold made repeated requests")
        _ = filter.handle(type: .keyDown, event: event(key: 0, repeating: true), now: 21)
        try expect(filter.takeUnlockHoldUpdate(now: 30) == nil, "Key repeat made a second request")
        _ = filter.handle(type: .keyUp, event: event(key: 0), now: 31)
        XCTAssertEqual(filter.takeUnlockHoldUpdate(now: 31.5), .readyForAuthentication)
        _ = filter.handle(type: .keyDown, event: event(key: 0), now: 32)
        XCTAssertEqual(filter.takeUnlockHoldUpdate(now: 37), .awaitingRelease, "Pressing the key again did not make a request")
    }

    // Request normal unlock after the configured hold duration.
    func testCustomHoldDuration() throws {
        var filter = SessionInputFilter(holdDurations: InputHoldDurations(unlockSeconds: 1.5, escapeSeconds: 10)!)
        filter.engage()
        _ = filter.handle(type: .keyDown, event: event(key: 9), now: 2)
        try expect(filter.takeUnlockHoldUpdate(now: 3.49) == nil, "A request was made before the configured hold threshold")
        XCTAssertEqual(filter.takeUnlockHoldUpdate(now: 3.5), .awaitingRelease, "The configured hold duration was ignored")
    }

    // A qualifying modifier requests authentication when its release arrives as flagsChanged.
    func testModifierHold() throws {
        var filter = SessionInputFilter(holdDurations: InputHoldDurations(unlockSeconds: 2, escapeSeconds: 10)!)
        filter.engage()
        let leftCommand = CGEventFlags.maskCommand.union(CGEventFlags(rawValue: UInt64(NX_DEVICELCMDKEYMASK)))
        _ = filter.handle(type: .flagsChanged, event: event(key: 55, flags: leftCommand), now: 1)
        XCTAssertEqual(filter.takeUnlockHoldUpdate(now: 3), .awaitingRelease, "The filter missed a Command hold")
        try expect(filter.takeUnlockHoldUpdate(now: 4) == nil, "A single Command hold made multiple requests")
        XCTAssertFalse(filter.handle(type: .flagsChanged, event: event(key: 55), now: 4.1))
        XCTAssertEqual(filter.takeUnlockHoldUpdate(now: 4.2), .readyForAuthentication)
    }

    // Track the left, right, and additional mouse buttons independently.
    func testMouseButtons() throws {
        var filter = SessionInputFilter()
        filter.engage()
        _ = filter.handle(type: .leftMouseDown, event: event(button: 0), now: 1)
        _ = filter.handle(type: .rightMouseDown, event: event(button: 1), now: 2)
        _ = filter.handle(type: .otherMouseDown, event: event(button: 2), now: 3)
        filter.release()
        _ = filter.handle(type: .leftMouseUp, event: event(button: 0), now: 4)
        try expect(filter.isDraining, "Releasing the left button also released the other buttons")
        _ = filter.handle(type: .rightMouseUp, event: event(button: 1), now: 5)
        try expect(filter.isDraining, "Releasing the right button also released the additional button")
        _ = filter.handle(type: .otherMouseUp, event: event(button: 2), now: 6)
        try expect(!filter.isDraining, "The filter kept draining after the additional button was released")
    }

    // Brief presses leave no unlock request.
    func testEarlyRelease() throws {
        var filter = SessionInputFilter(holdDurations: InputHoldDurations(unlockSeconds: 2, escapeSeconds: 10)!)
        filter.engage()
        _ = filter.handle(type: .keyDown, event: event(key: 8), now: 1)
        _ = filter.handle(type: .keyUp, event: event(key: 8), now: 2.9)
        try expect(filter.takeUnlockHoldUpdate(now: 100) == nil, "A released key made a request")
        try expect(!filter.hasPressedControls, "A released key remained tracked as pressed")
    }

    func testCustomEscapeHoldDuration() throws {
        for escapeSeconds in [1.0, 3, 20, 30] {
            let durations = try XCTUnwrap(InputHoldDurations(unlockSeconds: 7, escapeSeconds: escapeSeconds))
            var filter = SessionInputFilter(holdDurations: durations)
            filter.engage()
            _ = filter.handle(type: .keyDown, event: event(key: 53), now: 4)
            try expect(!filter.takeEscapeRequest(now: 4 + escapeSeconds - 0.01), "A request was made before the configured Esc hold threshold")
            try expect(filter.takeEscapeRequest(now: 4 + escapeSeconds), "The configured Esc hold duration was ignored")
            try expect(!filter.takeEscapeRequest(now: 100), "A single Esc hold made multiple requests")
            try expect(filter.takeUnlockHoldUpdate(now: 100) == nil, "Esc requested normal unlock")
        }
    }

    // By default, holding Esc for 10 seconds requests handoff only.
    func testEscapeHold() throws {
        var filter = SessionInputFilter(holdDurations: InputHoldDurations(unlockSeconds: 1, escapeSeconds: 10)!)
        filter.engage()
        _ = filter.handle(type: .keyDown, event: event(key: 53), now: 4)
        try expect(filter.takeUnlockHoldUpdate(now: 5) == nil, "Esc requested normal unlock")
        try expect(!filter.takeEscapeRequest(now: 13.99), "A request was made before the Esc hold threshold")
        try expect(filter.takeEscapeRequest(now: 14), "Holding Esc for 10 seconds did not make a request")
        try expect(!filter.takeEscapeRequest(now: 20), "A single Esc hold made multiple requests")
    }

    // Keep the normal unlock request until the next poll when the key is released after the threshold.
    func testReleasedHoldRequest() throws {
        var filter = SessionInputFilter()
        filter.engage()
        _ = filter.handle(type: .keyDown, event: event(key: 0), now: 0)
        _ = filter.handle(type: .keyUp, event: event(key: 0), now: 5.1)
        try expect(filter.takeUnlockHoldUpdate(now: 5.2) == .readyForAuthentication, "The request from holding for more than 5 seconds disappeared on release")
        try expect(filter.takeUnlockHoldUpdate(now: 5.3) == nil, "The same hold returned another request")
    }

    func testRepressingUnlockKeyBeforePollCancelsEarlierRequest() throws {
        var filter = SessionInputFilter()
        filter.engage()
        _ = filter.handle(type: .keyDown, event: event(key: 0), now: 0)
        _ = filter.handle(type: .keyUp, event: event(key: 0), now: 5.1)
        _ = filter.handle(type: .keyDown, event: event(key: 0), now: 5.2)
        XCTAssertNil(filter.takeUnlockHoldUpdate(now: 5.3))
        _ = filter.handle(type: .keyUp, event: event(key: 0), now: 10.3)
        XCTAssertEqual(filter.takeUnlockHoldUpdate(now: 10.4), .readyForAuthentication)
    }

    // Releasing a regular key just before the threshold leaves no request.
    func testEarlyHoldRelease() throws {
        var filter = SessionInputFilter()
        filter.engage()
        _ = filter.handle(type: .keyDown, event: event(key: 0), now: 0)
        _ = filter.handle(type: .keyUp, event: event(key: 0), now: 4.9)
        try expect(filter.takeUnlockHoldUpdate(now: 5.2) == nil, "A hold shorter than 5 seconds left a request")
    }

    func testEscapeReleasedDuringDisplayRestorePreventsInputCommit() {
        var filter = SessionInputFilter()
        filter.engage()
        _ = filter.handle(type: .keyDown, event: event(key: 53), now: 0)
        XCTAssertFalse(filter.takeEscapeRequest(now: 9.9))
        _ = filter.handle(type: .keyUp, event: event(key: 53), now: 10.1)
        XCTAssertTrue(filter.releaseSnapshot.isReady)
        XCTAssertEqual(filter.attemptRelease(now: 10.2), .escape)
        XCTAssertTrue(filter.isEngaged)
        XCTAssertTrue(filter.takeEscapeRequest(now: 10.3))
        filter.release(afterSessionLock: true)
        filter.engage()
        XCTAssertEqual(filter.attemptRelease(now: 11), .released)
    }

    func testEscapeQualifyingAtInputCommitTakesPriorityOverWaiting() {
        var filter = SessionInputFilter()
        filter.engage()
        _ = filter.handle(type: .keyDown, event: event(key: 53), now: 0)
        XCTAssertEqual(filter.attemptRelease(now: 9.9), .waiting)
        XCTAssertEqual(filter.attemptRelease(now: 10), .escape)
        XCTAssertTrue(filter.isEngaged)
    }

    // Keep the Esc request until the next poll when Esc is released after the threshold.
    func testReleasedEscapeRequest() throws {
        var filter = SessionInputFilter()
        filter.engage()
        _ = filter.handle(type: .keyDown, event: event(key: 53), now: 0)
        _ = filter.handle(type: .keyUp, event: event(key: 53), now: 10.1)
        try expect(filter.takeUnlockHoldUpdate(now: 10.2) == nil, "Esc left a normal unlock request")
        try expect(filter.takeEscapeRequest(now: 10.2), "The request from holding Esc for more than 10 seconds disappeared on release")
        try expect(!filter.takeEscapeRequest(now: 10.3), "The same Esc hold returned another request")
    }

    // Releasing Esc just before the threshold leaves no request.
    func testEarlyEscapeRelease() throws {
        var filter = SessionInputFilter()
        filter.engage()
        _ = filter.handle(type: .keyDown, event: event(key: 53), now: 0)
        _ = filter.handle(type: .keyUp, event: event(key: 53), now: 9.9)
        try expect(!filter.takeEscapeRequest(now: 10.2), "Holding Esc for less than 10 seconds left a request")
    }

    // Unlocking and reengaging cancel pending requests.
    func testReleaseAndReengageClearRequests() throws {
        var filter = SessionInputFilter()
        filter.engage()
        _ = filter.handle(type: .keyDown, event: event(key: 0), now: 0)
        _ = filter.handle(type: .keyUp, event: event(key: 0), now: 5.1)
        filter.release()
        try expect(filter.takeUnlockHoldUpdate(now: 5.2) == nil, "A pending request remained after unlock")
        filter.engage()
        _ = filter.handle(type: .keyDown, event: event(key: 53), now: 6)
        _ = filter.handle(type: .keyUp, event: event(key: 53), now: 16.1)
        filter.engage()
        try expect(!filter.takeEscapeRequest(now: 16.2), "An earlier Esc request remained after reengaging")
    }

    // Releasing a modifier resets its hold.
    func testModifierRelease() throws {
        var filter = SessionInputFilter(holdDurations: InputHoldDurations(unlockSeconds: 2, escapeSeconds: 10)!)
        filter.engage()
        _ = filter.handle(type: .flagsChanged, event: event(key: 56, flags: .maskShift), now: 1)
        try expect(filter.hasPressedControls, "The filter missed the Shift press")
        _ = filter.handle(type: .flagsChanged, event: event(key: 56), now: 2)
        try expect(!filter.hasPressedControls, "The filter missed the Shift release")
        try expect(filter.takeUnlockHoldUpdate(now: 100) == nil, "A released Shift key made a request")
    }

    // Toggling Caps Lock leaves no hold or drain state.
    func testCapsLock() throws {
        var filter = SessionInputFilter()
        filter.engage(pressedKeys: [57])
        _ = filter.handle(type: .flagsChanged, event: event(key: 57), now: 0)
        try expect(filter.takeUnlockHoldUpdate(now: 100) == nil, "Toggling Caps Lock made a request")
        filter.release()
        try expect(!filter.isDraining && !filter.hasPressedControls, "Toggling Caps Lock left the filter draining")
    }

    // Track input held before engagement and block it until release after unlock.
    func testInitialPressedControls() throws {
        var filter = SessionInputFilter()
        filter.engage(pressedKeys: [12], pressedButtons: [0])
        try expect(filter.isEngaged && filter.hasPressedControls, "The filter lost track of a press from before engagement")
        try expect(filter.takeUnlockHoldUpdate(now: 100) == nil, "A press from before engagement made a new unlock request")
        filter.release()
        try expect(!filter.isEngaged && filter.isDraining, "Held input was unblocked on unlock")
        try expect(filter.pressedKeyCount == 1 && filter.pressedButtonCount == 1, "Release diagnostics did not report both held controls")
        try expect(!filter.handle(type: .keyDown, event: event(key: 12, repeating: true), now: 10000), "Repeat events from a held key passed through")
        try expect(!filter.handle(type: .keyUp, event: event(key: 12), now: 10001), "Release of a held key passed through")
        try expect(filter.isDraining, "Draining ended while a button was still held")
        try expect(filter.pressedKeyCount == 0 && filter.pressedButtonCount == 1, "Release diagnostics did not distinguish keys from buttons")
        try expect(!filter.handle(type: .leftMouseUp, event: event(), now: 10002), "Release of a held button passed through")
        try expect(!filter.isDraining && !filter.hasPressedControls, "The filter kept draining after all controls were released")
        try expect(filter.pressedKeyCount == 0 && filter.pressedButtonCount == 0, "Release diagnostics retained a released control")
        try expect(filter.handle(type: .keyDown, event: event(key: 12), now: 10003), "A new key press was blocked after draining")
    }

    // Block new physical input during draining until it is released.
    func testDrainingInput() throws {
        var filter = SessionInputFilter()
        filter.engage(pressedKeys: [56])
        filter.release()
        try expect(!filter.handle(type: .keyDown, event: event(key: 0), now: 1), "A new key press passed through while Shift was held")
        try expect(filter.handle(type: .keyDown, event: event(pid: 1234, key: 0), now: 1), "A synthetic key press was blocked while draining")
        try expect(!filter.handle(type: .flagsChanged, event: event(key: 56), now: 2), "The held Shift key release passed through")
        try expect(filter.isDraining, "Draining ended before the newly pressed key was released")
        try expect(!filter.handle(type: .mouseMoved, event: event(), now: 3), "Pointer movement passed through while draining")
        try expect(!filter.handle(type: .keyUp, event: event(key: 0), now: 4), "Release of a newly pressed physical key passed through")
        try expect(!filter.isDraining, "The filter kept draining after the new physical key was released")
    }

    // Synthetic release events leave held physical input in place.
    func testSyntheticRelease() throws {
        var filter = SessionInputFilter()
        filter.engage(pressedKeys: [0])
        filter.release()
        try expect(filter.handle(type: .keyUp, event: event(pid: 1234, key: 0), now: 1), "A synthetic release was blocked")
        try expect(filter.isDraining, "A synthetic release ended draining for physical input")
        _ = filter.handle(type: .keyUp, event: event(key: 0), now: 2)
        try expect(!filter.isDraining, "The filter kept draining after the physical key was released")
    }

    // Reengaging preserves held input and cancels earlier hold requests.
    func testReengage() throws {
        var filter = SessionInputFilter()
        filter.engage()
        _ = filter.handle(type: .keyDown, event: event(key: 1), now: 1)
        filter.release()
        filter.engage()
        try expect(filter.isEngaged && !filter.isDraining && filter.hasPressedControls, "The filter lost track of held input on reengagement")
        try expect(filter.takeUnlockHoldUpdate(now: 100) == nil, "An earlier hold made a request after reengaging")
        _ = filter.handle(type: .keyUp, event: event(key: 1), now: 101)
        _ = filter.handle(type: .keyDown, event: event(key: 1), now: 102)
        XCTAssertEqual(filter.takeUnlockHoldUpdate(now: 107), .awaitingRelease, "A new hold did not make a request after reengaging")
        filter.release()
        try expect(filter.takeUnlockHoldUpdate(now: 200) == nil && !filter.takeEscapeRequest(now: 200), "A request remained after unlock")
    }

    // Pass out-of-scope events while the filter is engaged.
    func testUnrelatedEvent() throws {
        var filter = SessionInputFilter()
        filter.engage()
        try expect(filter.handle(type: .null, event: event(), now: 0), "An out-of-scope event was blocked")
    }
}
