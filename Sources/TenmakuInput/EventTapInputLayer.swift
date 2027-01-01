import AppKit
import ApplicationServices
import Carbon
import CoreGraphics
import Foundation
import IOKit.hid
import IOKit.pwr_mgt
import OSLog
import TenmakuShared

private let unlockLog = Logger(subsystem: "jp.pronama.tenmaku", category: "unlock")

/// Unprivileged input control that runs independently of the UI.
final class EventTapInputLayer: NSObject, InputControl, LayerConnectionObserver, @unchecked Sendable {
    private let releaseCue = NSSound(named: "Tink")
    private var filter = SessionInputFilter()
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var pointerOnly = false
    private var faulted = false
    private var sleepAssertion: IOPMAssertionID?
    private var generation = 0
    private var lockID = UUID()
    private let connectionLock = NSLock()
    private var releaseGates: [ObjectIdentifier: InputReleaseGate] = [:]
    private var releaseReplies: [@Sendable (NSError?) -> Void] = []

    private static let keyTypes: [CGEventType] = [.keyDown, .keyUp, .flagsChanged]
    private static let pointerTypes: [CGEventType] = [
        .mouseMoved,
        .leftMouseDown, .leftMouseUp, .leftMouseDragged,
        .rightMouseDown, .rightMouseUp, .rightMouseDragged,
        .otherMouseDown, .otherMouseUp, .otherMouseDragged, .scrollWheel,
    ]

    private static var pressedButtons: Set<Int64> {
        Set((0..<32).compactMap { number -> Int64? in
            guard let button = CGMouseButton(rawValue: UInt32(number)),
                  CGEventSource.buttonState(.hidSystemState, button: button) else { return nil }
            return Int64(number)
        })
    }

    func preflight(unlockHoldSeconds: Double, escapeHoldSeconds: Double, reply: @escaping @Sendable (NSError?) -> Void) {
        preflight(unlockHoldSeconds: unlockHoldSeconds, escapeHoldSeconds: escapeHoldSeconds, unlockKeyUsage: UnlockKey.any.rawValue, reply: reply)
    }

    func preflight(unlockHoldSeconds: Double, escapeHoldSeconds: Double, unlockKeyUsage: Int, reply: @escaping @Sendable (NSError?) -> Void) {
        preflight(unlockHoldSeconds: unlockHoldSeconds, escapeHoldSeconds: escapeHoldSeconds, unlockKeyUsage: unlockKeyUsage, pointerOnly: false, reply: reply)
    }

    func preflight(unlockHoldSeconds: Double, escapeHoldSeconds: Double, unlockKeyUsage: Int, pointerOnly: Bool, reply: @escaping @Sendable (NSError?) -> Void) {
        DispatchQueue.main.async { [self] in
            guard UnlockKey(rawValue: unlockKeyUsage) != nil else { return reply(LayerFailure.invalidUnlockKey.error()) }
            guard InputHoldDurations(unlockSeconds: unlockHoldSeconds, escapeSeconds: escapeHoldSeconds) != nil else {
                return reply(LayerFailure.invalidUnlockHold.error())
            }
            if filter.isEngaged { return reply(self.pointerOnly == pointerOnly && isHealthy ? nil : LayerFailure.inputControlStopped.error()) }
            if filter.isDraining || (pointerOnly && !Self.pressedButtons.isEmpty) { return reply(LayerFailure.inputControlsHeld.error()) }
            if !pointerOnly && IsSecureEventInputEnabled() { return reply(LayerFailure.secureEventInput.error()) }
            if let failure = permissionFailure() { return reply(failure) }
            // A tap that includes mouse events can still be created without keyboard permissions, with only the key events removed from its mask.
            let keyboardMask = CGEventMask(1) << CGEventType.keyDown.rawValue | CGEventMask(1) << CGEventType.keyUp.rawValue
            guard let probe = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                options: .defaultTap, eventsOfInterest: pointerOnly ? CGEventMask(1) << CGEventType.leftMouseDown.rawValue : keyboardMask,
                callback: { _, _, event, _ in Unmanaged.passUnretained(event) }, userInfo: nil),
                  let probeSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, probe, 0) else {
                return reply(LayerFailure.inputPermissionsMissing.error())
            }
            CFRunLoopAddSource(CFRunLoopGetMain(), probeSource, .commonModes)
            let enabled = CGEvent.tapIsEnabled(tap: probe)
            CFMachPortInvalidate(probe)
            CFRunLoopRemoveSource(CFRunLoopGetMain(), probeSource, .commonModes)
            reply(enabled ? nil : LayerFailure.inputControlStartFailed.error())
        }
    }

    func engage(unlockHoldSeconds: Double, escapeHoldSeconds: Double, reply: @escaping @Sendable (NSError?) -> Void) {
        engage(unlockHoldSeconds: unlockHoldSeconds, escapeHoldSeconds: escapeHoldSeconds, unlockKeyUsage: UnlockKey.any.rawValue, reply: reply)
    }

    func engage(unlockHoldSeconds: Double, escapeHoldSeconds: Double, unlockKeyUsage: Int, reply: @escaping @Sendable (NSError?) -> Void) {
        engage(unlockHoldSeconds: unlockHoldSeconds, escapeHoldSeconds: escapeHoldSeconds, unlockKeyUsage: unlockKeyUsage, pointerOnly: false, reply: reply)
    }

    func engage(unlockHoldSeconds: Double, escapeHoldSeconds: Double, unlockKeyUsage: Int, pointerOnly: Bool, reply: @escaping @Sendable (NSError?) -> Void) {
        DispatchQueue.main.async { [self] in
            guard let unlockKey = UnlockKey(rawValue: unlockKeyUsage) else { return reply(LayerFailure.invalidUnlockKey.error()) }
            guard let durations = InputHoldDurations(unlockSeconds: unlockHoldSeconds, escapeSeconds: escapeHoldSeconds) else {
                return reply(LayerFailure.invalidUnlockHold.error())
            }
            if filter.isEngaged { return reply(self.pointerOnly == pointerOnly && isHealthy ? nil : LayerFailure.inputControlStopped.error()) }
            if filter.isDraining || (pointerOnly && !Self.pressedButtons.isEmpty) { return reply(LayerFailure.inputControlsHeld.error()) }
            if !pointerOnly && IsSecureEventInputEnabled() { return reply(LayerFailure.secureEventInput.error()) }
            if let failure = permissionFailure() { return reply(failure) }
            let types = pointerOnly ? Self.pointerTypes : Self.keyTypes + Self.pointerTypes
            let mask = types.reduce(CGEventMask(0)) { $0 | CGEventMask(1) << $1.rawValue }
            guard let newTap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                options: .defaultTap, eventsOfInterest: mask,
                callback: { _, type, event, context in
                    let layer = Unmanaged<EventTapInputLayer>.fromOpaque(context!).takeUnretainedValue()
                    return layer.handle(type: type, event: event)
                }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
                return reply(LayerFailure.inputControlStartFailed.error())
            }
            guard let newSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, newTap, 0) else {
                CFMachPortInvalidate(newTap)
                return reply(LayerFailure.inputControlMonitorFailed.error())
            }
            tap = newTap
            source = newSource
            faulted = false
            self.pointerOnly = pointerOnly
            let keys: Set<CGKeyCode> = pointerOnly ? [] : Set((0..<128).compactMap { code -> CGKeyCode? in
                let key = CGKeyCode(code)
                return CGEventSource.keyState(.hidSystemState, key: key) ? key : nil
            })
            let buttons = Self.pressedButtons
            if pointerOnly && !buttons.isEmpty {
                removeTap()
                return reply(LayerFailure.inputControlsHeld.error())
            }
            filter = SessionInputFilter(holdDurations: durations, unlockKey: unlockKey)
            filter.engage(pressedKeys: keys, pressedButtons: buttons)
            CFRunLoopAddSource(CFRunLoopGetMain(), newSource, .commonModes)
            preventIdleSleep()
            generation += 1
            lockID = UUID()
            logInputState("Input tracking started from HID state")
            #if TENMAKU_TEST_BUILD
            let current = generation
            DispatchQueue.main.asyncAfter(deadline: .now() + testAutoReleaseSeconds) { [self] in
                if generation == current { stop() }
            }
            #endif
            reply(isHealthy ? nil : LayerFailure.inputControlStartFailed.error())
        }
    }

    func release(afterSessionLock: Bool, reply: @escaping @Sendable (NSError?) -> Void) {
        DispatchQueue.main.async { [self] in
            if afterSessionLock, LockedScreenLayout.confirmed() == nil {
                return reply(LayerFailure.sessionLockUnconfirmed.error())
            }
            stop(afterSessionLock: afterSessionLock)
            guard filter.isDraining else {
                finishReleases(nil)
                return reply(nil)
            }
            releaseReplies.append(reply)
            let current = generation
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [self] in
                guard generation == current, filter.isDraining else { return }
                // Keep the display shielded if Secure Event Input prevented receiving a release and the user still cannot interact.
                // Keep filtering here so the UI can maintain shielding and hand off to the system lock.
                logInputState("Input release wait timed out")
                finishReleases(LayerFailure.inputReleaseUnconfirmed.error())
            }
            logInputState("Waiting for input release")
        }
    }

    func connectionOpened(_ id: ObjectIdentifier) {
        connectionLock.lock()
        defer { connectionLock.unlock() }
        releaseGates[id] = InputReleaseGate()
    }

    func connectionClosed(_ id: ObjectIdentifier) {
        connectionLock.lock()
        let gate = releaseGates.removeValue(forKey: id)
        connectionLock.unlock()
        gate?.invalidate()
    }

    private func currentReleaseGate() -> InputReleaseGate? {
        guard let connection = NSXPCConnection.current() else { return nil }
        connectionLock.lock()
        defer { connectionLock.unlock() }
        return releaseGates[ObjectIdentifier(connection)]
    }

    func cancelInputRelease(through authorization: Int) {
        currentReleaseGate()?.cancel(through: authorization)
    }

    func inputReleaseState(reply: @escaping @Sendable (Data?, NSError?) -> Void) {
        DispatchQueue.main.async { [self] in
            guard !pointerOnly, filter.isEngaged, isHealthy else {
                return reply(nil, LayerFailure.inputControlStopped.error())
            }
            guard !IsSecureEventInputEnabled() else { return reply(nil, LayerFailure.secureEventInput.error()) }
            let state = InputReleaseState(lockID: lockID, snapshot: filter.releaseSnapshot)
            reply(try? JSONEncoder().encode(state), nil)
        }
    }

    func releaseIfReady(request data: Data, reply: @escaping @Sendable (Data?, NSError?) -> Void) {
        guard let gate = currentReleaseGate(),
              let request = try? JSONDecoder().decode(InputReleaseRequest.self, from: data) else {
            return reply(nil, LayerFailure.inputReleaseUnconfirmed.error())
        }
        DispatchQueue.main.async { [self] in
            guard !pointerOnly, filter.isEngaged, isHealthy else {
                return reply(nil, LayerFailure.inputControlStopped.error())
            }
            guard !IsSecureEventInputEnabled() else { return reply(nil, LayerFailure.secureEventInput.error()) }
            guard let snapshot = try? JSONEncoder().encode(filter.releaseSnapshot) else {
                return reply(nil, LayerFailure.inputReleaseUnconfirmed.error())
            }
            let outcome = gate.withAuthorization(request, lockID: lockID,
                sessionIsUnlocked: currentSessionIsLocked() == false && consoleSessionIsLocked(uid: getuid()) == false,
                now: ProcessInfo.processInfo.systemUptime) {
                let result = filter.attemptRelease(now: ProcessInfo.processInfo.systemUptime)
                if result == .released {
                    logInputState("Input release confirmed after authenticated wait")
                    stop()
                    finishReleases(nil)
                }
                return result
            }
            guard let outcome else {
                unlockLog.notice("Rejected stale authenticated input release. authorization=\(request.authorization)")
                return reply(nil, LayerFailure.inputReleaseUnconfirmed.error())
            }
            if outcome == .escape {
                return reply(nil, LayerFailure.inputReleaseInterruptedByEscape.error())
            }
            reply(snapshot, nil)
        }
    }

    func isEngaged(pointerOnly: Bool, reply: @escaping @Sendable (Bool) -> Void) {
        DispatchQueue.main.async { [self] in reply(filter.isEngaged && self.pointerOnly == pointerOnly && isHealthy) }
    }

    func isEngaged(reply: @escaping @Sendable (Bool) -> Void) {
        DispatchQueue.main.async { [self] in reply(filter.isEngaged && isHealthy) }
    }

    func takeUnlockRequest(reply: @escaping @Sendable (Bool) -> Void) {
        DispatchQueue.main.async { [self] in
            switch filter.takeUnlockHoldUpdate(now: ProcessInfo.processInfo.systemUptime) {
            case .awaitingRelease:
                let cueStarted = releaseCue?.play() == true
                unlockLog.notice("Unlock hold reached. Waiting for the key to be released. cueStarted=\(cueStarted)")
                logInputState("Unlock hold awaiting key release")
                reply(false)
            case .readyForAuthentication:
                unlockLog.notice("Unlock trigger key release observed")
                logInputState("Input state before requesting Touch ID")
                reply(true)
            case nil:
                reply(false)
            }
        }
    }

    func takeEscapeRequest(reply: @escaping @Sendable (Bool) -> Void) {
        DispatchQueue.main.async { [self] in
            let requested = filter.takeEscapeRequest(now: ProcessInfo.processInfo.systemUptime)
            if requested { unlockLog.notice("Physical Esc hold detected by session input") }
            reply(requested)
        }
    }

    func hasProtection(reply: @escaping @Sendable (Bool) -> Void) {
        DispatchQueue.main.async { [self] in reply(filter.isEngaged || filter.isDraining || tap != nil) }
    }

    func isIdle() -> Bool { !filter.isEngaged && !filter.isDraining }

    private var isHealthy: Bool {
        guard let tap else { return false }
        return !faulted && CFMachPortIsValid(tap) && CGEvent.tapIsEnabled(tap: tap) && permissionFailure() == nil
    }

    func hasInputPermissions(reply: @escaping @Sendable (Bool) -> Void) {
        DispatchQueue.main.async { [self] in reply(permissionFailure() == nil) }
    }

    private func permissionFailure() -> NSError? {
        guard AXIsProcessTrusted() else {
            return LayerFailure.inputAccessibilityDenied.error()
        }
        guard IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted else {
            return LayerFailure.inputListenDenied.error()
        }
        return nil
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // Report the interruption to the monitor so it can hand off to the system lock.
            let firstFault = !faulted
            faulted = true
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            if firstFault {
                let reason = type == .tapDisabledByTimeout ? "timeout" : "user input"
                unlockLog.notice("Session event tap was disabled. reason=\(reason, privacy: .public)")
                logInputState("Input state after event tap interruption")
            }
            return Unmanaged.passUnretained(event)
        }
        let wasTracking = filter.isEngaged || filter.isDraining
        let wasDraining = filter.isDraining
        let keysBefore = filter.pressedKeys
        let pass = filter.handle(type: type, event: event, now: ProcessInfo.processInfo.systemUptime)
        if wasTracking {
            logKeyEvent(type: type, event: event, keysBefore: keysBefore, wasDraining: wasDraining, passed: pass)
        }
        if !filter.isEngaged && !filter.isDraining {
            removeTap()
            if !releaseReplies.isEmpty { unlockLog.notice("Input release wait completed") }
            finishReleases(nil)
        }
        return pass ? Unmanaged.passUnretained(event) : nil
    }

    private func logKeyEvent(type: CGEventType, event: CGEvent, keysBefore: Set<CGKeyCode>, wasDraining: Bool, passed: Bool) {
        let eventName: String
        switch type {
        case .keyDown: eventName = "keyDown"
        case .keyUp: eventName = "keyUp"
        case .flagsChanged: eventName = "flagsChanged"
        default: return
        }
        let code = CGKeyCode(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let pid = event.getIntegerValueField(.eventSourceUnixProcessID)
        let wasPressed = keysBefore.contains(code)
        let isPressed = filter.pressedKeys.contains(code)
        // Retain synthetic events only when they concern a key already tracked as physical input.
        guard pid <= 0 || wasPressed else { return }
        let repeating = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        guard type != .keyDown || !repeating || wasPressed != isPressed else { return }
        let flags = event.flags.rawValue
        let sourceState = event.getIntegerValueField(.eventSourceStateID)
        let secureEventInput = IsSecureEventInputEnabled()
        let decision = passed ? "pass-source-pid" : "block"
        let tracking = wasPressed == isPressed ? "unchanged" : (isPressed ? "added" : "removed")
        unlockLog.notice("Input key tracking. generation=\(self.generation) event=\(eventName, privacy: .public) keyCode=\(code) sourcePID=\(pid) sourceState=\(sourceState) flags=\(flags) repeat=\(repeating) decision=\(decision, privacy: .public) tracking=\(tracking, privacy: .public) pressedBefore=\(wasPressed) pressedAfter=\(isPressed) draining=\(wasDraining) secureEventInput=\(secureEventInput)")
    }

    private func logInputState(_ event: String) {
        let secureEventInput = IsSecureEventInputEnabled()
        let keys = filter.pressedKeys.sorted()
        let keyCodes = keys.map { String($0) }.joined(separator: ",")
        let initialKeyCodes = filter.releaseSnapshot.initialKeys.map { String($0) }.joined(separator: ",")
        // These source-state samples are diagnostic only; they never authorize releasing input.
        let hidDown = keys.filter { CGEventSource.keyState(.hidSystemState, key: $0) }
            .map { String($0) }.joined(separator: ",")
        unlockLog.notice("\(event, privacy: .public). generation=\(self.generation) trackedKeys=\(self.filter.pressedKeyCount) keyCodes=[\(keyCodes, privacy: .public)] initialKeyCodes=[\(initialKeyCodes, privacy: .public)] trackedKeysDownInHIDState=[\(hidDown, privacy: .public)] trackedButtons=\(self.filter.pressedButtonCount) engaged=\(self.filter.isEngaged) draining=\(self.filter.isDraining) secureEventInput=\(secureEventInput)")
    }

    private func stop(afterSessionLock: Bool = false) {
        logInputState(afterSessionLock ? "Input state before confirmed session lock release" : "Input state before normal release")
        generation += 1
        // The caller retries release after confirming the lock screen is present.
        // After handing off to macOS authentication, discard tracking for any release events that were missed.
        filter.release(afterSessionLock: afterSessionLock)
        if let assertion = sleepAssertion {
            IOPMAssertionRelease(assertion)
            sleepAssertion = nil
        }
        if !filter.isDraining { removeTap() }
    }

    private func finishReleases(_ failure: NSError?) {
        let replies = releaseReplies
        releaseReplies = []
        replies.forEach { $0(failure) }
    }

    private func removeTap() {
        if let tap { CFMachPortInvalidate(tap) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
    }

    private func preventIdleSleep() {
        guard sleepAssertion == nil else { return }
        var assertion = IOPMAssertionID(0)
        if IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn), "Tenmaku lock" as CFString, &assertion) == kIOReturnSuccess {
            sleepAssertion = assertion
        }
    }
}
