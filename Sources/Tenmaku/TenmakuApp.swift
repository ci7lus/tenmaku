import AppKit

@main
@MainActor
enum TenmakuApp {
    static func main() {
        if CommandLine.arguments.dropFirst().contains(HandoffCommand.argument) {
            HandoffCommand.run()
        }
        LocalizationResources.require()
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusMenu: StatusMenu?
    private let protection = ProtectionController()
    private var handoffPort: CFMessagePort?
    private lazy var settings = SettingsWindowController(protection: protection)

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusMenu = StatusMenu(protection: protection, openSettings: { [settings] in settings.show() })
        protection.restoreIfEngaged()
        handoffPort = HandoffCommand.listen { [weak protection] in
            protection?.requestLockedSessionHandoff() == true
        }
        if handoffPort == nil { NSLog("Tenmaku: Unable to listen for --handoff requests.") }
        settings.show(onlyIfNeeded: true)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        settings.show()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        protection.canQuit ? .terminateNow : .terminateCancel
    }
}

enum DefaultsKey {
    static let walkthroughCompleted = "walkthroughCompleted"
    static let unlockHoldSeconds = "unlockHoldSeconds"
    static let unlockKey = "unlockKey"
    static let customUnlockKeyEnabled = "customUnlockKeyEnabled"
    static let escapeHoldSeconds = "escapeHoldSeconds"
}
