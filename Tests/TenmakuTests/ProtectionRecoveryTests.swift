import Foundation
import Testing
@testable import Tenmaku

@MainActor
struct ProtectionRecoveryTests {
    @Test func missingMonitorRestartsAndLiveCoverIsLeftAlone() async {
        var recovery = CoverRecovery()
        var attempts: [Bool?] = []
        for held in [nil, false, true, true] as [Bool?] {
            await recovery.check(isCurrent: { true }, hasProtection: { held }, restore: {
                attempts.append(held)
                return true
            })
        }
        #expect(attempts == [false])
    }

    @Test func recoveryBacksOffAndResetsAfterSuccess() async {
        var recovery = CoverRecovery()
        var attempts: [TimeInterval] = []
        for now in [0, 0.2, 0.25, 0.5, 0.75, 1.0] {
            await recovery.check(now: { now }, isCurrent: { true }, hasProtection: { false }, restore: {
                attempts.append(now)
                return now >= 0.75
            })
        }
        #expect(attempts == [0, 0.25, 0.75, 1.0])
    }

    @Test func retryDelayStartsAfterSlowProbeAndRestorationFinish() async {
        var recovery = CoverRecovery()
        var time: TimeInterval = 0
        var probes: [TimeInterval] = []
        for start in [0.0, 6.0, 6.24, 6.25, 12.5, 12.75] {
            time = start
            await recovery.check(now: { time }, isCurrent: { true }, hasProtection: {
                probes.append(time)
                time += 3
                return false
            }, restore: {
                time += 3
                return false
            })
        }
        #expect(probes == [0, 6.25, 12.75])
    }

    @Test func intentionalReleaseDuringProbePreventsRestoration() async {
        var recovery = CoverRecovery()
        var current = true
        await recovery.check(isCurrent: { current }, hasProtection: {
            current = false
            return false
        }, restore: {
            Issue.record("Restored after cancellation")
            return false
        })
    }

    @Test func escapeCanBeCollectedDuringSuspendedCoverQuery() async {
        var recovery = CoverRecovery()
        var escapeReceived = false
        let (signal, continuation) = AsyncStream<Void>.makeStream()
        let monitor = EscapeMonitor.start(poll: { true }, onRequest: {
            escapeReceived = true
            continuation.finish()
        })
        defer { monitor.cancel() }
        await recovery.check(isCurrent: { !escapeReceived }, hasProtection: {
            for await _ in signal {}
            return false
        }, restore: {
            Issue.record("Restored after handoff began")
            return false
        })
        #expect(escapeReceived)
    }

    @Test(.timeLimit(.minutes(1))) func consumedEscapeSurvivesAPauseInTheSameLock() async {
        var paused = false
        var polls = 0
        var deliveries = 0
        let (delivered, signal) = AsyncStream<Void>.makeStream()
        let monitor = EscapeMonitor.start(isPaused: { paused }, poll: {
            polls += 1
            if polls > 1 {
                signal.finish()
                return false
            }
            paused = true
            Task { @MainActor in paused = false }
            return true
        }, onRequest: {
            #expect(!paused)
            deliveries += 1
            signal.finish()
        })
        defer { monitor.cancel() }
        for await _ in delivered {}
        #expect(polls == 1)
        #expect(deliveries == 1)
    }

    @Test func endedLockIgnoresLateEscapeReply() async {
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (reply, finish) = AsyncStream<Void>.makeStream()
        let monitor = EscapeMonitor.start(poll: {
            signal.finish()
            for await _ in reply {}
            return true
        }, onRequest: { Issue.record("Accepted a stale request") })
        for await _ in started {}
        monitor.cancel()
        finish.finish()
        await monitor.value
    }

    @Test func commandReturnsOnlyTheReceiversDecision() async throws {
        let name = "jp.pronama.tenmaku.test.\(UUID().uuidString)"
        var allow = false
        let port = try #require(HandoffCommand.listen(name: name) { allow })
        defer { CFMessagePortInvalidate(port) }
        let refused = await Task.detached { HandoffCommand.send(name: name) }.value
        #expect(refused == .refused)
        allow = true
        let accepted = await Task.detached { HandoffCommand.send(name: name) }.value
        #expect(accepted == .accepted)
    }
}

struct HandoffVerificationTests {
    @Test func terminalCannotLockOrRelockTheSession() {
        var verification = HandoffVerification<Int>(alreadyLocked: true)
        let now = ContinuousClock.now
        #expect(verification.observe(locked: false, layout: nil, now: now, returnedWithInput: false) == .resume)
        #expect(verification.observe(locked: true, layout: 1, now: now, returnedWithInput: false) == .wait)
        #expect(verification.observe(locked: false, layout: 1, now: now + .seconds(2), returnedWithInput: true) == .resume)
    }

    @Test(arguments: [false, true])
    func requiresContinuousCoverageOfOneLayout(alreadyLocked: Bool) {
        var verification = HandoffVerification<Int>(alreadyLocked: alreadyLocked)
        let now = ContinuousClock.now
        #expect(verification.observe(locked: true, layout: 1, now: now, returnedWithInput: false) == .wait)
        #expect(verification.observe(locked: true, layout: nil, now: now + .seconds(2), returnedWithInput: false) == .wait)
        #expect(verification.observe(locked: true, layout: 1, now: now + .seconds(3), returnedWithInput: false) == .wait)
        #expect(verification.observe(locked: true, layout: 2, now: now + .seconds(5), returnedWithInput: false) == .wait)
        #expect(verification.observe(locked: true, layout: 2, now: now + .milliseconds(6499), returnedWithInput: false) == .wait)
        #expect(verification.observe(locked: true, layout: 2, now: now + .milliseconds(6500), returnedWithInput: false) == .release(2))
    }

    @Test func escapeCanRequestLockUntilTheUserReturns() {
        var verification = HandoffVerification<Int>(alreadyLocked: false)
        let now = ContinuousClock.now
        #expect(verification.observe(locked: false, layout: nil, now: now, returnedWithInput: true) == .requestLock)
        #expect(verification.observe(locked: true, layout: nil, now: now, returnedWithInput: false) == .wait)
        #expect(verification.observe(locked: false, layout: nil, now: now, returnedWithInput: true) == .resume)
    }
}
