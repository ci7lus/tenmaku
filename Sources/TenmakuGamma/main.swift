import AppKit
import OSLog
import TenmakuShared

private let gammaLog = Logger(subsystem: "jp.pronama.tenmaku", category: "display-shielding")

private enum GammaReadback {
    case zero
    case nonzero
    case unavailable
}

final class GammaLayer: NSObject, ShieldLayer, GammaHealth, @unchecked Sendable {
    private var timer: DispatchSourceTimer?
    private var generation = 0
    private var stability = GammaStability()
    private var sampledDisplays: Set<CGDirectDisplayID> = []

    func preflight(unlockHoldSeconds: Double, escapeHoldSeconds: Double, reply: @escaping @Sendable (NSError?) -> Void) {
        reply(nil)
    }

    func engage(unlockHoldSeconds: Double, escapeHoldSeconds: Double, reply: @escaping @Sendable (NSError?) -> Void) {
        DispatchQueue.main.async { [self] in
            blackOutAll()
            if timer == nil {
                let timer = DispatchSource.makeTimerSource(queue: .main)
                timer.schedule(deadline: .now(), repeating: .milliseconds(20))
                timer.setEventHandler { [weak self] in self?.blackOutAll() }
                timer.resume()
                self.timer = timer
            }
            generation += 1
            #if TENMAKU_TEST_BUILD
            let current = generation
            DispatchQueue.main.asyncAfter(deadline: .now() + testAutoReleaseSeconds) { [self] in
                if current == generation { stop() }
            }
            #endif
            let black = allDisplaysBlack()
            stability.record(allBlack: black, at: ProcessInfo.processInfo.systemUptime)
            reply(black ? nil : LayerFailure.gammaFailed.error())
        }
    }

    func release(afterSessionLock: Bool, reply: @escaping @Sendable (NSError?) -> Void) {
        DispatchQueue.main.async { [self] in
            guard timer != nil else { return reply(nil) }
            if afterSessionLock, LockedScreenLayout.confirmed() == nil {
                return reply(LayerFailure.sessionLockUnconfirmed.error())
            }
            stop()
            reply(nil)
        }
    }

    func isIdle() -> Bool {
        timer == nil
    }

    func takeUnlockRequest(reply: @escaping @Sendable (Bool) -> Void) {
        reply(false)
    }

    func takeEscapeRequest(reply: @escaping @Sendable (Bool) -> Void) {
        reply(false)
    }

    func hasProtection(reply: @escaping @Sendable (Bool) -> Void) {
        DispatchQueue.main.async { [self] in reply(timer != nil) }
    }

    func isEngaged(reply: @escaping @Sendable (Bool) -> Void) {
        DispatchQueue.main.async { [self] in
            reply(timer != nil && allDisplaysBlack())
        }
    }

    func sample(reply: @escaping @Sendable (Bool, Double) -> Void) {
        DispatchQueue.main.async { [self] in
            let now = ProcessInfo.processInfo.systemUptime
            reply(timer != nil, stability.isCurrent(at: now) ? stability.blackSince ?? -1 : -1)
        }
    }

    private func allDisplaysBlack() -> Bool {
        guard let displays = onlineDisplayIDs() else { return false }
        return displays.allSatisfy { readGamma($0) == .zero } && displays == onlineDisplayIDs()
    }

    private func stop() {
        generation += 1
        timer?.cancel()
        timer = nil
        stability = GammaStability()
        sampledDisplays = []
        CGDisplayRestoreColorSyncSettings()
    }

    private func readGamma(_ display: CGDirectDisplayID) -> GammaReadback {
        let capacity = CGDisplayGammaTableCapacity(display)
        var red = [CGGammaValue](repeating: 1, count: Int(capacity))
        var green = red
        var blue = red
        var sampleCount: UInt32 = 0
        guard capacity > 0,
              CGGetDisplayTransferByTable(display, capacity, &red, &green, &blue, &sampleCount) == .success,
              sampleCount > 0, sampleCount <= capacity else { return .unavailable }
        let samples = Int(sampleCount)
        let isZero = red.prefix(samples).allSatisfy { $0 == 0 }
            && green.prefix(samples).allSatisfy { $0 == 0 }
            && blue.prefix(samples).allSatisfy { $0 == 0 }
        return isZero ? .zero : .nonzero
    }

    private func blackOutAll() {
        let online = onlineDisplayIDs()
        let displays = online ?? []
        let displaySetChanged = sampledDisplays != displays
        let previousBlackSince = stability.blackSince
        if displaySetChanged {
            sampledDisplays = displays
            stability = GammaStability()
        }
        // Record the readings for every display before reapplying gamma can erase evidence of nonzero values.
        let unverified = displays.compactMap { display -> (display: CGDirectDisplayID, readback: GammaReadback)? in
            let readback = readGamma(display)
            return readback == .zero ? nil : (display, readback)
        }
        let allBlack = !displays.isEmpty && unverified.isEmpty && displays == onlineDisplayIDs()
        stability.record(allBlack: allBlack, at: ProcessInfo.processInfo.systemUptime)
        for (display, _) in unverified {
            let capacity = CGDisplayGammaTableCapacity(display)
            guard capacity > 0 else { continue }
            let zeros = [CGGammaValue](repeating: 0, count: Int(capacity))
            CGSetDisplayTransferByTable(display, capacity, zeros, zeros, zeros)
        }
        guard let previousBlackSince, previousBlackSince != stability.blackSince else { return }
        if online == nil {
            gammaLog.notice("Gamma stability reset because the online display list was unavailable")
        } else if displaySetChanged {
            gammaLog.notice("Gamma stability reset because the online display set changed")
        } else if !unverified.isEmpty {
            let unavailable = unverified.filter { $0.readback == .unavailable }.count
            let nonzero = unverified.count - unavailable
            gammaLog.notice("Gamma stability reset after readback found \(nonzero) displays with nonzero gamma and \(unavailable) with unavailable gamma")
        } else if !allBlack {
            gammaLog.notice("Gamma stability reset because the online display list could not be confirmed after readback")
        } else {
            gammaLog.notice("Gamma stability reset because the sampling gap exceeded 250 ms")
        }
    }
}

let layer = GammaLayer()
let listener = LayerListener(service: .gamma, layer: layer)
let healthListener = LayerListener(gammaHealth: layer)
listener.resume()
healthListener.resume()
exitWhenIdle { [layer] in layer.isIdle() }
// Run NSApplication to receive display reconfiguration notifications.
NSApplication.shared.setActivationPolicy(.prohibited)
NSApplication.shared.run()
