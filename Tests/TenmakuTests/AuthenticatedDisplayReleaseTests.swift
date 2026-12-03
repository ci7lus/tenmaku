import Testing
@testable import Tenmaku

@MainActor
struct AuthenticatedDisplayReleaseTests {
    @Test func restoresDisplayOnlyAfterCoverShutdownIsConfirmed() async {
        var coverActive = true
        var gammaActive = true
        var steps: [String] = []
        let outcome = await AuthenticatedDisplayRelease.run(isCurrent: { true },
            releaseCover: { steps.append("cover.release"); coverActive = false; return nil },
            coverHasProtection: { steps.append("cover.status"); return coverActive },
            releaseGamma: {
                #expect(!coverActive)
                steps.append("gamma.release"); gammaActive = false; return nil
            }, gammaHasProtection: { steps.append("gamma.status"); return gammaActive })
        #expect(outcome == .restored)
        #expect(!coverActive && !gammaActive)
        #expect(steps == ["cover.release", "cover.status", "gamma.release", "gamma.status"])
    }

    @Test func failedCoverShutdownNeverRestoresGamma() async {
        var gammaRestored = false
        let outcome = await AuthenticatedDisplayRelease.run(isCurrent: { true },
            releaseCover: { "failure" }, coverHasProtection: { false },
            releaseGamma: { gammaRestored = true; return nil }, gammaHasProtection: { false })
        #expect(outcome == .failed)
        #expect(!gammaRestored)
    }

    @Test func lateCoverReplyCannotRestoreGammaAfterAuthorizationIsCancelled() async {
        var authorized = true
        var coverReply: CheckedContinuation<String?, Never>?
        var gammaRestored = false
        let task = Task { @MainActor in
            await AuthenticatedDisplayRelease.run(isCurrent: { authorized },
                releaseCover: { await withCheckedContinuation { coverReply = $0 } },
                coverHasProtection: { false }, releaseGamma: { gammaRestored = true; return nil },
                gammaHasProtection: { false })
        }
        while coverReply == nil { await Task.yield() }
        authorized = false
        coverReply?.resume(returning: nil)
        let outcome = await task.value
        #expect(outcome == .cancelled)
        #expect(!gammaRestored)
    }

    @Test func failedGammaRestorationDoesNotCompleteRelease() async {
        let outcome = await AuthenticatedDisplayRelease.run(isCurrent: { true },
            releaseCover: { nil }, coverHasProtection: { false },
            releaseGamma: { "failure" }, gammaHasProtection: { false })
        #expect(outcome == .failed)
    }

    @Test(arguments: [true, nil] as [Bool?])
    func unconfirmedCoverShutdownNeverRestoresGamma(status: Bool?) async {
        var gammaRestored = false
        let outcome = await AuthenticatedDisplayRelease.run(isCurrent: { true },
            releaseCover: { nil }, coverHasProtection: { status },
            releaseGamma: { gammaRestored = true; return nil }, gammaHasProtection: { false })
        #expect(outcome == .failed)
        #expect(!gammaRestored)
    }

    @Test(arguments: [true, nil] as [Bool?])
    func gammaStatusMustConfirmRestoration(status: Bool?) async {
        let outcome = await AuthenticatedDisplayRelease.run(isCurrent: { true },
            releaseCover: { nil }, coverHasProtection: { false },
            releaseGamma: { nil }, gammaHasProtection: { status })
        #expect(outcome == .failed)
    }

    @Test(arguments: 0...4)
    func cancellationAtEveryBoundaryPreventsFurtherCommands(boundary: Int) async {
        var completed = 0
        let outcome = await AuthenticatedDisplayRelease.run(isCurrent: { completed < boundary },
            releaseCover: { completed += 1; return nil }, coverHasProtection: { completed += 1; return false },
            releaseGamma: { completed += 1; return nil }, gammaHasProtection: { completed += 1; return false })
        #expect(outcome == .cancelled)
        #expect(completed == boundary)
    }
}
