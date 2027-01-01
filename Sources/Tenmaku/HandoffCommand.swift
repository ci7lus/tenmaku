import Foundation
import TenmakuShared

/// The port accepts a request only. The UI verifies the session and the lock screen itself.
enum HandoffCommand {
    static let argument = "--handoff"
    static var name: String { "jp.pronama.tenmaku.handoff.\(getuid())" }
    private static let requestID: Int32 = 1

    @MainActor private static var handle: (() -> Bool)?

    @MainActor
    static func listen(name: String = name, onRequest: @escaping () -> Bool) -> CFMessagePort? {
        guard let port = CFMessagePortCreateLocal(nil, name as CFString, { _, id, _, _ in
            let accepted = MainActor.assumeIsolated { id == HandoffCommand.requestID && HandoffCommand.handle?() == true }
            return Unmanaged.passRetained(Data([accepted ? 1 : 0]) as CFData)
        }, nil, nil) else { return nil }
        handle = onRequest
        CFMessagePortSetDispatchQueue(port, .main)
        return port
    }

    enum Result: Equatable {
        case unavailable, refused, accepted
    }

    static func send(name: String = name) -> Result {
        guard let port = CFMessagePortCreateRemote(nil, name as CFString) else { return .unavailable }
        var reply: Unmanaged<CFData>?
        let status = CFMessagePortSendRequest(port, requestID, nil, 1, 3, CFRunLoopMode.defaultMode.rawValue, &reply)
        guard status == kCFMessagePortSuccess, let data = reply?.takeRetainedValue() else { return .unavailable }
        return data as Data == Data([1]) ? .accepted : .refused
    }

    static func run() -> Never {
        guard CommandLine.arguments.count == 2, consoleSessionIsLocked(uid: getuid()) == true else {
            print("Tenmaku requires a locked macOS console session for --handoff.")
            exit(EXIT_FAILURE)
        }
        switch send() {
        case .accepted:
            print("Handoff requested. Wait for the macOS login screen before signing in.")
            exit(EXIT_SUCCESS)
        case .refused:
            print("Tenmaku requires active shielding and a verified macOS lock screen.")
        case .unavailable:
            print("No reply from Tenmaku. Check that the menu bar app is running in this login session.")
        }
        exit(EXIT_FAILURE)
    }
}
