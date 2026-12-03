import Foundation
import Testing
@testable import Tenmaku

struct AuthenticatedInputReleaseTests {
    @Test func releaseInProgressCannotStartAnotherLockOrChangeConfiguration() {
        #expect(!ProtectionState.restoringDisplay.allowsConfiguration)
        #expect(!ProtectionState.waitingForInputRelease.allowsConfiguration)
    }

    @Test func authorizationRequiresTheSameRequestLayersAndUnlockedSession() {
        let release = AuthenticatedInputRelease(request: 4, layerRevision: 7, lockID: UUID(), beganAt: 100)
        #expect(release.isCurrent(request: 4, layerRevision: 7, sessionIsUnlocked: true))
        #expect(!release.isCurrent(request: 5, layerRevision: 7, sessionIsUnlocked: true))
        #expect(!release.isCurrent(request: 4, layerRevision: 8, sessionIsUnlocked: true))
        #expect(!release.isCurrent(request: 4, layerRevision: 7, sessionIsUnlocked: false))
        #expect(!release.shouldGuide(now: 101.99))
        #expect(release.shouldGuide(now: 102))
        #expect(release.isCurrent(request: 4, layerRevision: 7, sessionIsUnlocked: true))
    }
}
