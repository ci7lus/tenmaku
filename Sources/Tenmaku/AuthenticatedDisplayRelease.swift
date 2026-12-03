/// Display restoration is authorized separately from releasing held physical input.
@MainActor
enum AuthenticatedDisplayRelease {
    enum Outcome: Equatable {
        case restored
        case cancelled
        case failed
    }

    static func run(isCurrent: () -> Bool,
                    releaseCover: () async -> String?, coverHasProtection: () async -> Bool?,
                    releaseGamma: () async -> String?, gammaHasProtection: () async -> Bool?) async -> Outcome {
        guard isCurrent() else { return .cancelled }
        let coverFailure = await releaseCover()
        guard isCurrent() else { return .cancelled }
        guard coverFailure == nil else { return .failed }
        let coverHeld = await coverHasProtection()
        guard isCurrent() else { return .cancelled }
        guard coverHeld == false else { return .failed }
        let gammaFailure = await releaseGamma()
        guard isCurrent() else { return .cancelled }
        guard gammaFailure == nil else { return .failed }
        let gammaHeld = await gammaHasProtection()
        guard isCurrent() else { return .cancelled }
        return gammaHeld == false ? .restored : .failed
    }
}
