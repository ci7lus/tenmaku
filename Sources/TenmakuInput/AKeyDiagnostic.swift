import Carbon
import CoreGraphics
import Foundation
import OSLog
import TenmakuShared

/// Runs on the main run loop, separately from the input service and its protection lifecycle.
final class AKeyDiagnostic: @unchecked Sendable {
    private let logger = Logger(subsystem: "jp.pronama.tenmaku", category: "a-key-diagnostic")
    private var trace = AKeyDiagnosticTrace()
    private var tap: CFMachPort?
    private var exitCode: Int32 = 0

    func run(seconds: TimeInterval) -> Int32 {
        guard CGPreflightListenEventAccess() else {
            log("A-key diagnostic failed. reason=input-monitoring-permission-missing")
            return 1
        }
        let mask = CGEventMask(1) << CGEventType.keyDown.rawValue | CGEventMask(1) << CGEventType.keyUp.rawValue
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
            options: .listenOnly, eventsOfInterest: mask,
            callback: { _, type, event, context in
                let diagnostic = Unmanaged<AKeyDiagnostic>.fromOpaque(context!).takeUnretainedValue()
                diagnostic.observe(type: type, event: event)
                return Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            log("A-key diagnostic failed. reason=listen-only-tap-unavailable")
            return 1
        }
        self.tap = tap
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            self.tap = nil
            log("A-key diagnostic failed. reason=run-loop-source-unavailable")
            return 1
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        log("A-key diagnostic started. keyCode=0 durationSeconds=\(seconds) sampleIntervalSeconds=0.05 mode=listen-only")
        sample()
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        let timer = Timer(timeInterval: 0.05, repeats: true) { [self] _ in
            sample()
            if ProcessInfo.processInfo.systemUptime >= deadline {
                stop(reason: "duration-elapsed")
            } else if !observationAvailable {
                exitCode = 1
                stop(reason: "observation-unavailable")
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        let signals = [SIGINT, SIGTERM].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { [self] in stop(reason: "signal-\(number)") }
            source.resume()
            return source
        }
        defer {
            timer.invalidate()
            signals.forEach { $0.cancel() }
            signal(SIGINT, SIG_DFL)
            signal(SIGTERM, SIG_DFL)
            CFMachPortInvalidate(tap)
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            self.tap = nil
        }
        CFRunLoopRun()
        return exitCode
    }

    private var observationAvailable: Bool {
        guard let tap else { return false }
        return CGPreflightListenEventAccess() && CFMachPortIsValid(tap) && CGEvent.tapIsEnabled(tap: tap)
    }

    private func snapshot() -> AKeyDiagnosticTrace.Snapshot {
        AKeyDiagnosticTrace.Snapshot(
            hidDown: CGEventSource.keyState(.hidSystemState, key: 0),
            sessionDown: CGEventSource.keyState(.combinedSessionState, key: 0),
            secureInput: IsSecureEventInputEnabled(),
            listenAllowed: CGPreflightListenEventAccess(),
            tapEnabled: tap.map { CFMachPortIsValid($0) && CGEvent.tapIsEnabled(tap: $0) } ?? false)
    }

    private func sample() {
        if let line = trace.sample(snapshot(), now: ProcessInfo.processInfo.systemUptime) { log(line) }
    }

    private func observe(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            let reason = type == .tapDisabledByTimeout ? "timeout" : "user-input"
            log("A-key observation interrupted. reason=\(reason)")
            sample()
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            sample()
            return
        }
        guard type == .keyDown || type == .keyUp,
              event.getIntegerValueField(.keyboardEventKeycode) == 0 else { return }
        if let line = trace.event(type: type, event: event, snapshot: snapshot()) { log(line) }
    }

    private func stop(reason: String) {
        sample()
        log("A-key diagnostic stopped. reason=\(reason)")
        CFRunLoopStop(CFRunLoopGetMain())
    }

    private func log(_ message: String) {
        let line = "\(Date().ISO8601Format()) uptime=\(ProcessInfo.processInfo.systemUptime) \(message)"
        logger.notice("\(line, privacy: .public)")
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }
}
