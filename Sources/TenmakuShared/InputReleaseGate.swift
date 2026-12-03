import Foundation

public struct InputReleaseState: Codable, Sendable {
    public let lockID: UUID
    public let snapshot: InputReleaseSnapshot

    public init(lockID: UUID, snapshot: InputReleaseSnapshot) {
        self.lockID = lockID
        self.snapshot = snapshot
    }
}

public struct InputReleaseRequest: Codable, Sendable {
    // Shorter than the client's reply timeout, so an expired queued command cannot release input during handoff.
    public static let lifetime: TimeInterval = 1
    public let lockID: UUID
    public let authorization: Int
    public let expiresAt: TimeInterval

    public init(lockID: UUID, authorization: Int, expiresAt: TimeInterval) {
        self.lockID = lockID
        self.authorization = authorization
        self.expiresAt = expiresAt
    }
}

/// One gate per XPC connection. Revocation happens on receipt, before work is queued on the event-delivery thread.
public final class InputReleaseGate: @unchecked Sendable {
    private let lock = NSLock()
    private var active = true
    private var cancelledThrough = 0

    public init() {}

    public func cancel(through authorization: Int) {
        lock.lock()
        defer { lock.unlock() }
        cancelledThrough = max(cancelledThrough, authorization)
    }

    public func invalidate() {
        lock.lock()
        defer { lock.unlock() }
        active = false
    }

    /// The operation and revocation are serialized. Once the operation commits, later cancellation cannot undo it.
    public func withAuthorization<Result>(_ request: InputReleaseRequest, lockID: UUID,
                                          sessionIsUnlocked: Bool, now: TimeInterval, operation: () -> Result) -> Result? {
        lock.lock()
        defer { lock.unlock() }
        guard active, sessionIsUnlocked, request.authorization > cancelledThrough, request.lockID == lockID,
              now.isFinite, request.expiresAt.isFinite, request.expiresAt > now,
              request.expiresAt - now <= InputReleaseRequest.lifetime else { return nil }
        return operation()
    }
}
