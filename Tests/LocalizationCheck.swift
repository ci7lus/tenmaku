import Foundation
import TenmakuShared

/// Launch as an app to test language selection in Bundle.main without changing displays or input.
@main
struct LocalizationCheck {
    static func main() {
        LocalizationResources.require()
        let english = CommandLine.arguments[1] != "ja"
        check(L10n.settingsGeneral(), english ? "General" : "一般")
        check(L10n.walkthroughHelperTitle(), english ? "Install Helper (Optional)" : "ヘルパーのインストール（任意）")
        check(L10n.inputBackgroundActivityRequired(),
              english ? "Shielding requires Tenmaku to run in the background, even without the helper."
                  : "ヘルパーを使わない場合も、遮蔽には Tenmaku のバックグラウンド実行が必要です。")
        check(L10n.walkthroughBackgroundActivityApproval(),
              english ? "In Login Items, turn on background activity for Tenmaku.app."
                  : "ログイン項目で Tenmaku.app のバックグラウンド実行をオンにしてください。")
        check(L10n.settingsUnlockHold(), english ? "Hold Duration for the Shielding Release Key" : "遮蔽解除キーのホールド時間")
        check(L10n.settingsUnlockHoldSeconds(1), english ? "1 second" : "1秒")
        check(L10n.settingsUnlockHoldSeconds(5), english ? "5 seconds" : "5秒")
        precondition(L10n.unlockGuideMessage(7).contains(english ? "7 seconds" : "7秒"))
        precondition(L10n.unlockGuideMessage(1).contains(english ? "1 second." : "1秒"))
        precondition(L10n.unlockEscapeMessage(3).contains(english ? "3 seconds" : "3秒"))
        precondition(L10n.unlockEscapeMessage(1).contains(english ? "1 second to" : "1秒"))
        check(L10n.settingsUnlockKey(), english ? "Shielding Release Key" : "遮蔽解除キー")
        check(L10n.walkthroughSummaryTitle(), english ? "Setup Complete" : "セットアップ完了")
        let selectedKeyMessage = L10n.unlockGuideSelectedKeyMessage("Tab", L10n.settingsUnlockHoldSeconds(7))
        precondition(selectedKeyMessage.contains("Tab"))
        precondition(selectedKeyMessage.contains(english ? "7 seconds" : "7秒間"))
        let helperlessMessage = L10n.unlockGuideHelperlessMessage(L10n.settingsUnlockHoldSeconds(1))
        precondition(helperlessMessage.contains(english ? "1 second." : "1秒間"))
        precondition(helperlessMessage.contains(english ? "release the key" : "キーを離してください"))
        let helperlessSelectedKeyMessage = L10n.unlockGuideHelperlessSelectedKeyMessage("Tab", L10n.settingsUnlockHoldSeconds(7))
        precondition(helperlessSelectedKeyMessage.contains("Tab"))
        precondition(helperlessSelectedKeyMessage.contains(english ? "7 seconds" : "7秒間"))
        precondition(helperlessSelectedKeyMessage.contains(english ? "after releasing the key" : "キーを離した後"))
        check(L10n.menuFailed("DETAIL"), english ? "Failed: DETAIL" : "失敗: DETAIL")
        check(L10n.protectionStart(), english ? "Start Shielding" : "遮蔽を開始")
        check(L10n.protectionUnlock(), english ? "End Shielding…" : "遮蔽を解除…")
        check(L10n.menuShielded(), english ? "Shielding On" : "遮蔽中")
        check(L10n.unlockReleaseWaiting(), english ? "Authenticated. Waiting for keys and buttons to be released." : "認証済み。キーとボタンの解放を確認しています。")
        check(L10n.unlockRestoringDisplay(), english ? "Authenticated. Restoring the display…" : "認証済み。画面を戻しています…")
        check(L10n.unlockInputPaused(), english ? "Authenticated. Input is temporarily blocked until held keys and buttons are released." : "認証は完了しています。キーやボタンの解放を確認するまで、一時的に入力を止めています。")
        check(L10n.unlockReleaseKeys("A"), english ? "Press and release these keys once: A." : "次のキーを一度押してから離してください：A。")
        check(L10n.unlockReleaseButtons(), english ? "Release all mouse and trackpad buttons." : "マウスとトラックパッドのボタンをすべて離してください。")
        precondition(L10n.walkthroughLockMessage().contains(english ? "macOS lock screen" : "macOSの画面をロック"))
        precondition(L10n.walkthroughLockMessage().contains(english ? "maintain shielding" : "遮蔽を続けられなくなった"))
        check(localizedLayerError(LayerFailure.gammaFailed.error()),
              english ? "Could not adjust the colors on some displays." : "表示色を変更できなかった画面があります")
        check(localizedLayerError(LayerFailure.inputMonitoringDenied.error(status: -536870174)),
              english ? "Check the Input Monitoring permission (0xe00002e2)." : "入力監視の許可を確認してください（0xe00002e2）")
        check(localizedLayerError(NSError(domain: LayerFailure.domain, code: 999)),
              english ? "An unknown shielding error occurred." : "遮蔽の処理で不明なエラーが発生しました")
        check(localizedLayerError(NSError(domain: "other", code: 1)),
              english ? "An unknown shielding error occurred." : "遮蔽の処理で不明なエラーが発生しました")
        for failure in LayerFailure.allCases {
            let text = localizedLayerError(failure.error())
            precondition(!text.isEmpty && !text.contains(LayerFailure.domain), "Untranslated error: \(failure)")
            if english { precondition(text.range(of: "[ぁ-んァ-ヶ一-龯]", options: .regularExpression) == nil, text) }
        }
        print("\(CommandLine.arguments[1]): Language selection, plurals, and error messages passed")
    }

    static func check(_ actual: String, _ expected: String) {
        precondition(actual == expected, "Expected: \(expected) / Actual: \(actual)")
    }
}
