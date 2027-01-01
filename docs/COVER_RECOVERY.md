# Cover crash and unlock recovery

On 2026-12-31, TenmakuCover 0.3.0 (14) crashed at 12:01, 21:09:01 and 21:09:23 JST. Each report shows the XPC error block in CoverLayer.pollGamma() entering Swift executor checking and failing dispatch_assert_queue. Gamma sampling gaps exceeded 250 ms before the crashes. The cause of those delays is unknown. Restarting the UI restored monitoring only briefly.

## Recovery observed on December 31

While macOS was locked, TenmakuInput reported Secure Event Input and detected left Shift. No Esc handoff was logged. The logs cannot distinguish a missed physical Esc from a request the UI never collected. Restarting the UI alone did not resolve the incident.

After the active lock record was backed up and moved aside, UI startup entered the existing activeLockRecordMissing handoff at 21:12:45 JST. The app confirmed the macOS lock screen and released input, gamma and cover in order at 21:12:47. This confirms the handoff worked on this occasion. It does not establish physical display coverage during the incident.

## Recovery behavior

- The UI and cover agent create the gamma proxy through `gammaHealthProxy(onError:)`. Its error block is `@Sendable`. The cover agent checks the generation on the main actor before handling a disconnect.
- The UI checks whether a cover that reports it is not ready still owns protection. It calls `restoreCover` only when the agent confirms it has stopped. A live cover keeps its six-second gamma verification interval. Each retry delay starts when the failed restoration returns and doubles from 250 ms up to five seconds. A canceled monitor or changed revision cannot initiate a retry from a stale reply.
- One Esc monitor stays with the lock through display restoration. It pauses during handoff or shutdown and retains a pending reply if monitoring resumes for the same lock. Ending the lock discards pending replies. Secure Event Input can still suppress physical keyboard events.
- Once the displays return, the authenticated release task waits for any outstanding Esc poll and checks Esc again. The input agent checks for a qualifying hold in the same operation that removes the filter. Even if Esc has already been released, a pending request keeps the filter active and takes priority over normal release.

## Request handoff when Esc is unavailable

From a terminal in the same login session as the running menu bar app, run the installed executable with `--handoff` as described in the [README](../README.md#recover-when-esc-is-unavailable). The command needs the updated app. Leave the active lock record in place.

The command exits with status 0 when the app accepts the request. A refusal or missing reply returns status 1. A timeout leaves the outcome unknown. The app checks the lock flags and opaque login windows again for 1.5 seconds in the same layout and follows the existing [handoff sequence](IMPLEMENTATION.md#handoff-to-the-session-lock). Only sign in once the macOS login screen appears. The command never requests a new session lock.

## Checks

The automated tests use anonymous XPC connections, an isolated command port, and simulated display and input responses. They cover a rejected gamma connection, recovery retries, cancellation, Esc polling during a suspended cover query, and interruption or layout changes during handoff.

Hardware verification remains open. With prior user confirmation, run A09, A10, A12, A13, A15 and A16, including extended session lock, wake, Secure Event Input and a terminal request during handoff interruption. Check for exposure and input passthrough as specified in [SPEC.md](SPEC.md#acceptance-tests).
