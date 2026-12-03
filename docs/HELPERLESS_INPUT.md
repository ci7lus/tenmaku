# Input Control Without the Helper

On 2026-11-10, the user chose to make the privileged helper optional and allow Tenmaku to start the app lock without it after explaining the limitations.

## Architecture and Decisions

- Run unprivileged input control in `TenmakuInput.app` under a dedicated LaunchAgent. A tap in the UI process would stop blocking input when the UI exits. Reusing the helper executable would show the helper's name in permission settings even when the user chose to proceed without it.
- The input layer implements the existing `ShieldLayer` protocol. Both modes share the display layers, Touch ID, state monitoring, and handoff to the system lock.
- Setup includes an optional Install button. Click Next without installing to skip the helper. Tenmaku uses the helper when it is installed and approved. In every other case it runs without the helper. General settings displays the current mode. The mode stays fixed for the duration of the app lock, and installation changes take effect at the next activation.
- When the UI restarts, check both input services for active protections independently of the setting. If more than one input layer remains active, keep them all until authentication succeeds.
- Use separate XPC calls to confirm the app lock and to check for remaining changes or pending input releases. Restore tracking when the tap has failed or an input release is pending. A missing reply leaves the state unknown.

## Input Handling and Limitations

Unprivileged input control uses a session-level event tap. Apple's documentation and SDK restrict HID-level taps to root. Accept synthetic events with a positive source PID and block events with a PID of zero or an invalid PID. Treat each input path as unverified until this distinction has been tested on hardware.

The known limitations come from the [verification record](VERIFICATION.md) and its [summary](VERIFICATION_SUMMARY.md).

- While Secure Event Input is active, Tenmaku cannot block physical keystrokes or detect the unlock hold or the Esc fallback. Tenmaku refuses to start in this state. If Secure Event Input becomes active during the app lock, keep shielding in place and hand off to the macOS lock screen unless Touch ID authentication is in progress. Codex and other clients can use the unlock command in the menu or General settings to request Touch ID authentication. The app lock stays active until authentication succeeds.
- Some Claude clicks have a PID of zero and are indistinguishable from physical input. Tenmaku blocks those clicks. Support for all Codex and Claude actions without the helper is unverified.
- Use hardware acceptance tests to assess system keys, dedicated gestures, pointer blocking at the session level, and actions from each client separately.

Measure each hold from the initial key press and ignore repeats. For normal unlock, play a release cue if the key is still down when the hold qualifies. Request Touch ID after receiving the release of that key. Esc has its own hold duration, which defaults to 10 seconds. Set it to 1–30 seconds in General settings. The new value takes effect at the next activation. After authentication, continue to discard blocked keys and buttons until they are released. If macOS disables the tap, clear the locked state and keep the remaining shielding in place during handoff to the system lock.

Secure Event Input can suppress a key-up event, leaving input marked as held. The initial HID state can also disagree with delivered release events, as observed on [2026-12-03](VERIFICATION.md#a-key-state-before-shielding-on-2026-12-03). Track inherited keys separately from presses observed during shielding.

After helperless Touch ID succeeds, restore the desktop while keeping input blocking and idle-sleep prevention active. Confirm the cover monitor has stopped before restoring gamma. After 2 seconds, an automatic floating notice, the menu and General settings identify the controls that need releasing. The notice asks the user to press and release the remaining keys or release mouse and trackpad buttons. It needs no click and uses no speech. The wait itself does not trigger a macOS lock. Only a physical release clears a tracked key; neither synthetic events nor a timeout clear it. The agent checks readiness and removes the filter in one serialized operation. The main app completes the input-release phase after that operation succeeds; the desktop is already visible.

Monitor input protection during the wait. Intentional display restoration is a distinct state, not a fault. A session interruption or an unexpected protection-layer revision change invalidates the authenticated release and restores emergency concealment. UI restart requires new authentication. Holding Esc during the wait requests the normal verified macOS lock handoff. Missing status, an unhealthy filter, and Secure Event Input retain the existing failure handling. After confirming the lock screen during handoff, clear remaining tracking so the user can authenticate with macOS.

Release attempts identify the input lock captured before Touch ID, expire after one second, and use a cancellation gate scoped to the UI's XPC connection. The agent checks cancellation and session state at commit. A reply arriving after UI cancellation cannot advance release; the app restores emergency concealment, checks input again and hands off if input protection cannot be confirmed. Modifier press/release decisions use event flags, including the left/right SDK masks; ambiguous flags retain tracking.

## Implementation and Verification Sequence

1. Verify input classification, key holds, and waiting for held controls to be released using tests that leave OS input unchanged.
2. Implement the input agent, its bundle, XPC, and mode selection and restoration.
3. Add optional installation and skip instructions to Setup. Show permissions and limitations for each mode. Show the current mode and its limitations in General settings.
4. Check production and test builds, signing, and the UI. Run tests that darken physical displays separately, after the user confirms.

## Diagnose A-key state before shielding

Use the explicit diagnostic mode to observe virtual key `0`, the physical A-key position, before starting shielding. It runs as a separate process with a passive, listen-only session event tap. It does not register an XPC service, block or post input, seize devices, or change the displays. Normal agent launches do not enable this mode.

1. Build and sign the updated app with `scripts/build.sh` using your usual `SIGN_IDENTITY`. Finish any active shielding session before replacing its app bundle.
2. Confirm that TenmakuInput has Input Monitoring permission. The diagnostic exits with an error if permission is missing or the event tap cannot be created.
3. Before shielding, run the embedded executable in Terminal. This example observes for one hour:

```sh
build/Tenmaku.app/Contents/Library/Helpers/TenmakuInput.app/Contents/MacOS/TenmakuInput --diagnose-a-key 3600 > /tmp/tenmaku-a-key.log
```

Omit the duration for 15 minutes. The accepted range is 1 to 86400 seconds. Press Ctrl-C to stop early. Diagnostic output goes to stdout and the unified-log subsystem `jp.pronama.tenmaku`, category `a-key-diagnostic`.

4. On a nonconfidential test screen, try a local A-key press and release, the same remote action, and remote connection and disconnection separately. Note the time of each action. Observe before starting shielding so the record includes the initial state and any preceding transition.
5. Read `/tmp/tenmaku-a-key.log`. To correlate it with a later shielding attempt, collect both diagnostic categories:

```sh
/usr/bin/log show --last 2h --style compact --predicate 'subsystem == "jp.pronama.tenmaku" AND (category == "a-key-diagnostic" OR category == "unlock")'
```

The diagnostic records these observations:

- `reason=initial` reports the state at startup, including a key already down. It does not establish when or why that state began.
- `A-key event` reports key-down and key-up events for key `0`, their source PID and source state, and their event timestamp. The first repeat from each source is recorded; subsequent repeats from that source are suppressed until a nonrepeat A event or a repeat from another source arrives. Other key codes and text are not recorded by this diagnostic mode.
- `A-key state` reports changes in the HID and combined-session state tables, Secure Event Input, listen permission, and tap availability. State is sampled every 50 ms. A sampling gap over 250 ms is reported even if the state is unchanged.
- `observation interrupted` marks a disabled tap and an attempt to enable it again. Lost permission or an unavailable tap ends the diagnostic with a nonzero exit status.

Compare the first HID state change with the event records and your action times. An event PID is metadata, not proof of which app caused a state change. State tables are not independent physical-device measurements. Diagnostic observations never authorize removing protection.

Secure Event Input can hide keyboard events. Other event filters, including Tenmaku's shielding filter, can also prevent events from reaching this observer. Changes shorter than the sampling interval can be missed. Use the existing `unlock` logs to follow Tenmaku's tracking after shielding starts. No event in the diagnostic log does not prove that no input occurred.

## References

Use this repository's specification and implementation, the verification records listed above, the macOS SDK headers `CGEvent.h`, `CGEventTypes.h` and `CGEventSource.h`, and Apple's public documentation. Third-party code and samples were excluded.

- Consulted the tap locations, permissions, and event mask for creation on 2026-11-10. [CGEventTapCreate](https://developer.apple.com/documentation/coregraphics/cgevent/tapcreate(tap:place:options:eventsofinterest:callback:userinfo:))
- Consulted the event's source process ID field on 2026-11-10. [eventSourceUnixProcessID](https://developer.apple.com/documentation/coregraphics/cgeventfield/eventsourceunixprocessid)
- Consulted passive event-tap behavior on 2026-12-01. [CGEventTapOptions](https://developer.apple.com/documentation/coregraphics/cgeventtapoptions). Used documentation and local SDK declarations only; no sample implementation was adopted.
- Consulted caller identity, connection lifetime, and event flags on 2026-12-03. [NSXPCConnection.current](https://developer.apple.com/documentation/foundation/nsxpcconnection/current()), [invalidationHandler](https://developer.apple.com/documentation/foundation/nsxpcconnection/invalidationhandler), [CGEvent.flags](https://developer.apple.com/documentation/coregraphics/cgevent/flags), and local SDK declarations in `IOKit/hidsystem/IOLLEvent.h`. Used no sample implementation.

## Verification Results

On 2026-11-10, `swift test` passed 23 unit tests covering input classification, holds, waiting for release, and clearing tracked controls after lock confirmation. The tests create events without installing a tap or posting events.

Verification covered production and test builds, universal app packaging and signing, and the LaunchAgent configuration. A standalone probe that called the input agent's preflight could create a keyboard tap that passed input through. This used the probe process's permissions. The behavior and permission setup of the signed TenmakuInput app with the user's grants remain unverified.

In a preview with no-op lock and permission requests, verification exercised Setup's optional installation and the Next button's skip flow. It also checked each mode's explanation, the permission instructions and status, and the mode indicator and unlock button in General settings.

Hardware verification remains pending for helperless physical input blocking, pointer input, compatibility with actual clients, Touch ID, and maintaining protection during failures and UI restarts. Tests that darken physical displays require prior user confirmation. Unit test and build results do not satisfy these acceptance tests.
