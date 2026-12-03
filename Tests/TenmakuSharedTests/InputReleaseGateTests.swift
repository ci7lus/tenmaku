import Foundation
import XCTest
@testable import TenmakuShared

final class InputReleaseGateTests: XCTestCase {
    func testSessionInterruptionKeepsTheFilterEngaged() {
        let gate = InputReleaseGate()
        let lockID = UUID()
        let request = InputReleaseRequest(lockID: lockID, authorization: 1, expiresAt: 11)
        var filter = SessionInputFilter()
        filter.engage()
        let result = gate.withAuthorization(request, lockID: lockID, sessionIsUnlocked: false, now: 10) {
            filter.releaseIfReady()
        }
        XCTAssertNil(result)
        XCTAssertTrue(filter.isEngaged)
    }

    func testDelayedCommitCannotReleaseAfterDeadline() {
        let gate = InputReleaseGate()
        let lockID = UUID()
        let request = InputReleaseRequest(lockID: lockID, authorization: 1, expiresAt: 11)
        var released = false
        let result = gate.withAuthorization(request, lockID: lockID, sessionIsUnlocked: true, now: 11) {
            released = true
            return true
        }
        XCTAssertNil(result)
        XCTAssertFalse(released)
    }

    func testCancellationRejectsAlreadyQueuedAndLaterCallsForThatRequest() {
        let gate = InputReleaseGate()
        let lockID = UUID()
        let request = InputReleaseRequest(lockID: lockID, authorization: 3, expiresAt: 11)
        gate.cancel(through: 3)
        XCTAssertNil(gate.withAuthorization(request, lockID: lockID, sessionIsUnlocked: true, now: 10) { true })
        let next = InputReleaseRequest(lockID: lockID, authorization: 4, expiresAt: 11)
        XCTAssertEqual(gate.withAuthorization(next, lockID: lockID, sessionIsUnlocked: true, now: 10) { true }, true)
    }

    func testReengagementAndConnectionLossRejectOldCommands() {
        let gate = InputReleaseGate()
        let lockID = UUID()
        let request = InputReleaseRequest(lockID: lockID, authorization: 1, expiresAt: 11)
        XCTAssertNil(gate.withAuthorization(request, lockID: UUID(), sessionIsUnlocked: true, now: 10) { true })
        gate.invalidate()
        XCTAssertNil(gate.withAuthorization(request, lockID: lockID, sessionIsUnlocked: true, now: 10) { true })
        gate.cancel(through: 0)
        XCTAssertNil(gate.withAuthorization(request, lockID: lockID, sessionIsUnlocked: true, now: 10) { true })
        let restartedUI = InputReleaseGate()
        XCTAssertEqual(restartedUI.withAuthorization(request, lockID: lockID, sessionIsUnlocked: true, now: 10) { true }, true)
    }

    func testInvalidOrUnboundedDeadlineCannotAuthorizeRelease() {
        let gate = InputReleaseGate()
        let lockID = UUID()
        for expiry in [Double.nan, .infinity, 10, 12] {
            let request = InputReleaseRequest(lockID: lockID, authorization: 1, expiresAt: expiry)
            XCTAssertNil(gate.withAuthorization(request, lockID: lockID, sessionIsUnlocked: true, now: 10) { true })
        }
    }
}
