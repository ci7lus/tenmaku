import Foundation

/// Kept only in the UI process and invalidated with its authentication request.
struct AuthenticatedInputRelease {
    let request: Int
    let layerRevision: Int
    let lockID: UUID
    let beganAt: TimeInterval
    var displaysRestored = false

    func isCurrent(request: Int, layerRevision: Int, sessionIsUnlocked: Bool) -> Bool {
        self.request == request && self.layerRevision == layerRevision && sessionIsUnlocked
    }

    func shouldGuide(now: TimeInterval) -> Bool { now - beganAt >= 2 }
}
