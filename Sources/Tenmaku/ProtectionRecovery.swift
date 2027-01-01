import Foundation

/// One instance per watch task. A live cover can be waiting for six seconds of stable gamma.
@MainActor
struct CoverRecovery {
    private var retryAfter: TimeInterval = 0
    private var delay: TimeInterval = 0.25

    mutating func check(now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }, isCurrent: () -> Bool,
                        hasProtection: () async -> Bool?, restore: () async -> Bool) async {
        guard now() >= retryAfter, isCurrent() else { return }
        let held = await hasProtection()
        guard isCurrent() else { return }
        if held == true {
            self = CoverRecovery()
            return
        }
        guard held == false else { return }

        let restored = await restore()
        guard isCurrent() else { return }
        if restored {
            self = CoverRecovery()
        } else {
            retryAfter = now() + delay
            delay = min(delay * 2, 5)
        }
    }
}

/// Keep one consumer per lock. A handoff or release attempt may fail and resume monitoring.
@MainActor
enum EscapeMonitor {
    static func start(isPaused: @escaping @MainActor () -> Bool = { false },
                      poll: @escaping @MainActor () async -> Bool,
                      onRequest: @escaping @MainActor () -> Void) -> Task<Void, Never> {
        Task {
            var pending = false
            while !Task.isCancelled {
                if !pending && !isPaused() { pending = await poll() }
                guard !Task.isCancelled else { return }
                if pending && !isPaused() {
                    pending = false
                    onRequest()
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }
}

/// A terminal request may use an existing lock, but must never initiate a new one.
struct HandoffVerification<Layout: Equatable> {
    enum Action: Equatable {
        case requestLock, wait, resume
        case release(Layout)
    }

    private let alreadyLocked: Bool
    private var sawLockedSession = false
    private var coveredSince: (layout: Layout, time: ContinuousClock.Instant)?

    init(alreadyLocked: Bool) {
        self.alreadyLocked = alreadyLocked
    }

    mutating func observe(locked: Bool, layout: Layout?, now: ContinuousClock.Instant,
                          returnedWithInput: Bool) -> Action {
        guard locked else {
            coveredSince = nil
            return alreadyLocked || (sawLockedSession && returnedWithInput) ? .resume : .requestLock
        }
        sawLockedSession = true
        guard let layout else {
            coveredSince = nil
            return .wait
        }
        // The lock flags can change before loginwindow finishes drawing.
        guard let coveredSince, coveredSince.layout == layout else {
            coveredSince = (layout, now)
            return .wait
        }
        return now - coveredSince.time >= .milliseconds(1500) ? .release(layout) : .wait
    }
}
