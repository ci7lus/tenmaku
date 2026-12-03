import AppKit
import ApplicationServices
import TenmakuShared

if CommandLine.arguments.contains("--diagnose-a-key") {
    let arguments = Array(CommandLine.arguments.dropFirst())
    let seconds = arguments.count == 1 ? 900 : Double(arguments.last ?? "")
    guard arguments.first == "--diagnose-a-key", arguments.count <= 2,
          let seconds, seconds.isFinite, (1...86_400).contains(seconds) else {
        FileHandle.standardError.write(Data("Usage: TenmakuInput --diagnose-a-key [seconds: 1...86400]\n".utf8))
        exit(64)
    }
    exit(AKeyDiagnostic().run(seconds: seconds))
}

if CommandLine.arguments.contains(requestSessionInputAccessArgument) {
    _ = NSApplication.shared
    _ = CGRequestListenEventAccess()
    _ = CGRequestPostEventAccess()
    _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    exit(0)
}

let layer = EventTapInputLayer()
let listener = LayerListener(service: .sessionInput, input: layer)
listener.resume()
exitWhenIdle { [layer] in layer.isIdle() }
RunLoop.main.run()
