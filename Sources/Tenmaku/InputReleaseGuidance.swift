import Carbon
import Foundation
import TenmakuShared

enum InputReleaseGuidance {
    static func message(for snapshot: InputReleaseSnapshot) -> String {
        var parts: [String] = []
        if !snapshot.keys.isEmpty {
            parts.append(L10n.unlockReleaseKeys(snapshot.keys.map(keyName).joined(separator: ", ")))
        }
        if snapshot.buttonCount > 0 { parts.append(L10n.unlockReleaseButtons()) }
        return parts.joined(separator: " ")
    }

    private static func keyName(_ code: CGKeyCode) -> String {
        switch Int(code) {
        case kVK_Shift: return L10n.settingsUnlockKeyLeftModifier("Shift")
        case kVK_RightShift: return L10n.settingsUnlockKeyRightModifier("Shift")
        case kVK_Control: return L10n.settingsUnlockKeyLeftModifier("Control")
        case kVK_RightControl: return L10n.settingsUnlockKeyRightModifier("Control")
        case kVK_Command: return L10n.settingsUnlockKeyLeftModifier("Command")
        case kVK_RightCommand: return L10n.settingsUnlockKeyRightModifier("Command")
        case kVK_Option: return L10n.settingsUnlockKeyLeftModifier("Option")
        case kVK_RightOption: return L10n.settingsUnlockKeyRightModifier("Option")
        case kVK_Escape: return "Esc"
        case kVK_Function: return "Fn"
        default: return UnlockKey(virtualKey: code)?.title ?? L10n.settingsUnlockKeyCode(Int(code))
        }
    }
}
