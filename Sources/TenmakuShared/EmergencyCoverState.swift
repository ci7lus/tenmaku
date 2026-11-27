import Foundation

public enum GammaCondition {
    case idle
    case unstable
    case black(since: TimeInterval)
}

public enum CoverObservation: Equatable {
    case coverRequired(Reason)
    case recovering(since: TimeInterval)

    public enum Reason: String {
        case gammaInactive = "gamma protection was inactive"
        case gammaUnverified = "gamma protection could not be verified"
        case gammaContinuityChanged = "the start time of continuous zero gamma changed"
        case incompleteWindowCoverage = "full display coverage could not be verified"
    }
}

public enum EmergencyCoverState {
    case starting(deadline: TimeInterval)
    case monitoring(blackSince: TimeInterval)
    case covering(verifiedSince: TimeInterval?)
    case handoff

    public var needsCover: Bool {
        switch self {
        case .covering, .handoff: true
        case .starting, .monitoring: false
        }
    }

    public var canAbortArming: Bool {
        if case .starting = self { return true }
        return false
    }

    public var isReady: Bool {
        if case .monitoring = self { return true }
        return false
    }

    public mutating func requireCover() {
        if case .handoff = self { return }
        self = .covering(verifiedSince: nil)
    }

    @discardableResult
    public mutating func observe(_ gamma: GammaCondition, allCovered: Bool, at now: TimeInterval) -> CoverObservation? {
        if case .handoff = self { return nil }
        if case .starting(let deadline) = self, case .idle = gamma, now < deadline { return nil }
        guard case .black(let blackSince) = gamma else {
            requireCover()
            if case .idle = gamma { return .coverRequired(.gammaInactive) }
            return .coverRequired(.gammaUnverified)
        }
        if case .monitoring(let previousBlackSince) = self, previousBlackSince != blackSince {
            requireCover()
            return .coverRequired(.gammaContinuityChanged)
        }
        guard case .covering(let verifiedSince) = self else {
            self = .monitoring(blackSince: blackSince)
            return nil
        }
        guard allCovered else {
            requireCover()
            return .coverRequired(.incompleteWindowCoverage)
        }
        let since = verifiedSince ?? now
        let recoveryStartedAt = max(since, blackSince)
        if now - recoveryStartedAt >= 6 {
            self = .monitoring(blackSince: blackSince)
            return nil
        } else {
            self = .covering(verifiedSince: since)
            return .recovering(since: recoveryStartedAt)
        }
    }
}

public struct GammaStability {
    public private(set) var blackSince: TimeInterval?
    private var lastSample: TimeInterval?

    public init() {}

    public mutating func record(allBlack: Bool, at now: TimeInterval) {
        if !allBlack {
            blackSince = nil
        } else if blackSince == nil || !isCurrent(at: now) {
            blackSince = now
        }
        lastSample = now
    }

    public func isCurrent(at now: TimeInterval) -> Bool {
        lastSample.map { now - $0 <= 0.25 } ?? false
    }
}
