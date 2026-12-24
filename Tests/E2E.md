# BarZen end-to-end tests

Run these checks on a logged-in Mac with the requested build running. Follow the case index in order. An agent can use the application's accessibility tree and keyboard or pointer controls for the UI steps. Run shell commands from this repository's root.

## Compatibility evidence

Record the output of `sw_vers`, hardware architecture, app build and whether this is a virtual or physical Mac. Keep CI, synthetic policy checks and device results separate. Do not change permissions without authorization.

Check the actual OS before moving any icon. Outside macOS 15 and 26, confirm the unsupported message and disabled layout controls. Do not run the movement cases there. Record them as BLOCKED. On supported systems check denial, recovery and the emergency shortcut separately.

## 1. Choose a scope

- **Smoke** covers the everyday path. Run all rows marked Smoke.
- **Full** includes Smoke and every additional row, including conditional cases. Report missing prerequisites per case.
- **One ID** runs that case with its setup, prerequisites and cleanup.

Use the installed copy by default. A request to test does not authorize replacing the app, changing macOS permissions or publishing a release. Record the running build separately from the test checkout. If a requested build is unavailable, mark the affected cases BLOCKED.

## 2. Prepare the run

Run this read-only preflight. Stop the installed-app checks if the process or bundle does not match the intended build.

```sh
(
  set -eu
  sw_vers -productVersion
  uname -m
  git rev-parse HEAD
  pid=$(pgrep -x BarZen || true)
  case "$pid" in
    ""|*[!0-9]*) echo "Expected exactly one BarZen process" >&2; exit 2 ;;
  esac
  exe=$(ps -p "$pid" -o comm=)
  app="${exe%/Contents/MacOS/BarZen}"
  test "$app" != "$exe"
  echo "$app"
  plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist"
  plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist"
  plutil -extract CFBundleVersion raw "$app/Contents/Info.plist"
)
```

Record the original frontmost app and relevant settings. Use a private run folder outside the checkout for the report. Never put personal data in logs or screenshots.

Run one interactive test at a time. Wait until the desktop is idle. Stop sending input on unexpected focus changes, user activity or a system prompt. Release only the modifiers held by the test. Clean up before retrying.

Run `swift test` for the unit suite and `swift test -c release` for the optimized suite. Report them separately from the installed-app checks. A green build or a successful helper launch alone cannot pass a case.

BarZen currently enables hiding on macOS 15 and 26. Check **System → Accessibility**, a visible menu bar, the absence of a shortcut conflict and no second menu bar manager. Record the initial pause state, icon size, relative order and visible/hidden counts per display. Use anonymous item IDs or counts as evidence. Do not list the user's apps. If hiding was intentionally paused, keep it paused unless testing a change is authorized.

### Shared menu and settings checks

Left-click the status icon and confirm the hidden icon grid opens. Press Escape without selecting anything and verify the original window keeps focus. Reopen the panel and press ⌘, to open **Layout**. Check **System** last and confirm the version. Close the window, then right-click or Control-click the icon. Verify **Settings…** and **Quit BarZen** are present. Choose **Settings…** and confirm the first tab resets. Do not quit a user's app or change permissions, login items or update preferences during the check.

## 3. Case index

| ID | Scope | Observable behavior | Related tests |
|---|---|---|---|
| BZ-001 | Smoke | Hide an icon, open its own menu, then restore it | [Layout plan](CoreTests/PlanTests.swift) |
| BZ-002 | Full | New icons arrive without exposing the hidden group | [Arrivals](CoreTests/ArrivalTests.swift) |
| BZ-003 | Smoke | The popover, Layout and System agree on state | [Layout](CoreTests/LayoutTests.swift) |
| BZ-004 | Full | A manual pause persists until Resume Hiding | [Recovery](CoreTests/DisplayChangeTests.swift) |
| BZ-005 | Full | Reorder two disposable items and restore each independently | [Layout](CoreTests/LayoutTests.swift) |
| BZ-006 | Full | A returning app regains its hidden state | [Recovery](CoreTests/RecoveryTests.swift) |
| BZ-007 | Full | Supported system modules are discovered independently | [System extras](CoreTests/SystemExtraTests.swift) |
| BZ-008 | Full | A changed display layout settles without repeated unfolding | [Display changes](CoreTests/DisplayChangeTests.swift) |
| BZ-009 | Full | Visible arrivals recover on resume without interrupting input | [Arrivals](CoreTests/ArrivalTests.swift) |
| BZ-010 | Full | Retry an individual failed move or menu | [Feedback](SettingsTests/LayoutRecoveryTests.swift), [Displays](CoreTests/BarDisplayTests.swift) |
| BZ-011 | Full | Restore a verified layout after relaunch | [Saved layout](SettingsTests/LayoutRecoveryTests.swift) |
| BZ-012 | Full | Recover after permission loss or shortcut conflict | [Pause](SettingsTests/LayoutRecoveryTests.swift) |
| BZ-013 | Smoke | Type to find a hidden icon | [Panel search](SettingsTests/PanelSearchTests.swift) |
| BZ-014 | Full | Update a folded group and protect pointer input | [Placement](SettingsTests/PlacementStabilityTests.swift) |
| BZ-015 | Full | Hide and reorder with a stationary pointer | [Relay](SettingsTests/PlacementStabilityTests.swift), [Sampler](Live/Pointer.swift) |
| BZ-016 | Smoke | Resume a saved layout after input | [Launch](SettingsTests/LayoutRecoveryTests.swift), [Input](SettingsTests/PlacementStabilityTests.swift) |
| BZ-017 | Full | Optional Suite shortcut and recovery | [Module](SettingsTests/ModuleTests.swift), [Layout](SettingsTests/LayoutRecoveryTests.swift) |
| BZ-018 | Full | Startup restore and repeated interruptions | [Startup](SettingsTests/StartupRestoreTests.swift) |

## 4. Run the cases

Start `./Tests/Live/status-item.sh --fixture` in a separate terminal session. Keep it running. It provides **BarZenStatusProbe**, a checkmark with a harmless menu. For BZ-005 and BZ-013, also run `./Tests/Live/status-item.sh --neighbor` in another session for **BarZenNeighbor**, a diamond. These fixtures expire after ten minutes. The no-argument command runs a separate, short-lived arrival check.

Allow five seconds for each placement unless specified. Before each case confirm the current state in **Layout** and on the actual menu bar. A tile in **Hidden** alone does not prove its icon disappeared. Use only the fixtures for moving or opening items. If a fixture is already saved in a personal layout, use a clean test account instead of changing an unknown preference.

### BZ-001 · Hide, open and restore a menu

1. Right-click BarZen, choose **Settings…** and confirm **Layout** opens. Right-click **BarZenStatusProbe** under **Menu Bar** and choose **Hide**. Its checkmark must disappear from the bar and appear in **Hidden**.
2. Close settings and click BarZen. Select the probe tile. Verify **BarZen test menu** and **Quit Probe** appear. Keep the menu open for two seconds. Other hidden icons must stay hidden. Only the selected icon may be briefly visible.
3. Press Escape. Verify the menu closes and the checkmark folds away within five seconds. Reopen the panel, right-click the tile and choose **Restore to Menu Bar**. Verify the checkmark returns and the hidden count returns to baseline.

### BZ-002 · Observe three arrivals

With hiding active, keep at least one item folded. If needed, hide only the checkmark as in BZ-001. Keep the probe alive throughout the observation. Close the panel and settings. Run `./Tests/Live/status-item.sh` once, allowing 90 seconds including compilation. Leave the menu bar alone during the roughly 20-second observation.

The [probe](Live/StatusItem.swift) adds and removes a distinct temporary item three times. It checks the bar every 50 ms. Require exit 0, `Passed`, three cycles, an unchanged baseline and no leftover arrival icon. Record cycles, sample count, hidden and visible counts. Any observed exposure of a hidden item, disappearance of a visible item or failed arrival is a failure in a valid run. If an unrelated app exited or the display changed, record the interruption and repeat from a fresh baseline. Exit 2 indicates missing setup. Restore any icon hidden for this case.

### BZ-003 · Popover and settings

With the checkmark hidden, open the panel and use its **Settings** button. Verify **Layout** opens. Compare **Small** and **Large** using the same tile in the reopened panel. Verify the icon size changes without moving the item out of **Hidden**. Open **System** and verify the version and Accessibility status. Do not toggle login or update settings. Close and reopen settings to confirm **Layout** is selected. Restore the original size and checkmark visibility. Confirm Escape dismisses the panel.

### BZ-004 · Pause and resume

Use a private desktop where exposing the full bar is safe. Hide the checkmark. Press Control-Option-Command-H. The icons must expand and the panel must offer **Resume Hiding**. Wait ten seconds, then open and close the panel. The explicit pause must persist. Click **Resume Hiding** once. Verify the checkmark folds, the previous visible group remains available and hiding stays active for ten seconds. Restore the checkmark.

### BZ-005 · Order and individual selection

Use a disposable profile for drag tests because dragging can persist a custom order. Hide the checkmark and diamond. Drag one hidden tile onto its neighbor. Close and reopen the panel. The new relative order must persist. With a saved custom order, launch an extra visible fixture before editing the hidden group. Verify it retains its position and is not appended to the saved order. Open each tile and verify it shows its own menu, **BarZen test menu** or **BarZen neighbor menu**. Dismiss with Escape. Restore just the diamond. The checkmark must remain hidden. Return both fixtures to their starting positions and close the neighbor.

### BZ-006 · A hidden app quits and returns

Hide the checkmark. Open its menu through BarZen and select **Quit Probe**. Verify its shell exits and its saved tile becomes unavailable without exposing other items. Relaunch `./Tests/Live/status-item.sh --fixture`. Within ten seconds the returning checkmark must be hidden again, with a single usable tile. Open the menu once to verify the new process owns it. Restore the probe.

### BZ-007 · Discover system items

On a Mac with two distinguishable Control Center items already in the bar, compare the items with **Layout**. For example, Battery and Wi-Fi should have separate tiles. The clock and Control Center button must not be offered for hiding. Do not enable new macOS modules or change connectivity. In a disposable layout only, hide one supported module, confirm the other stays visible, then restore it. Record discovery and independent placement separately. If either cannot be checked, report the missing coverage.

### BZ-008 · Display change

Use an authorized test setup where a display transition is available. Never disconnect a user's display or put an active Mac to sleep for this test. Hide the checkmark. Record the original state, observe a switch between two display layouts and allow up to 15 seconds after the geometry settles. Verify the checkmark folds again, unrelated icons keep their state and hiding stays stable for ten seconds. Repeat after returning to the original layout. Record each direction. If no transition is available, mark this case BLOCKED.

### BZ-009 · Visible arrivals on the wrong side

Use an authorized disposable desktop with a visible menu bar. Start with a hidden checkmark and a visible diamond. Pause hiding, then Command-drag the diamond to the far left of the bar. Confirm it is left of the expanded divider using a read-only status-window inventory. If the position cannot be confirmed, record BLOCKED.

1. Select **Resume Hiding** once. Hold Shift immediately and keep it down for three seconds. Confirm the diamond stays put while the key is held. Release only the test key. Stop if there is unexpected pointer or focus movement.
2. Leave input idle for up to ten seconds. Confirm the diamond is visible, the checkmark is hidden and the action reads **Pause Hiding**. Check the actual icons as well as the settings. Watch for another ten seconds and fail on repeated moves, unexpected expansion or a second resume request.
3. Repeat with the diamond relaunched while paused. Verify its position again before counting this trial. Record the before/after sides and recovery time. Restore both fixtures and the original pause state.

### BZ-010 · Retry without disturbing other icons

Use an isolated test account with both probes and a reproducible refused move. Hide both probes. Allow 15 seconds. Verify **Still visible** identifies the refused probe, while the other stays folded. Expand the issue list in Layout if necessary. Choose **Retry** for that probe only. Confirm one new attempt, no exposure of the other probe and either a cleared warning on success or a persistent, actionable warning. Observe for ten seconds without further retries. Restore both.

Separately, use a narrow or notched test display where the borrowed checkmark cannot fit beside BarZen. Open its tile. Verify no other menu opens, and look for **Not enough space** in the panel. Make room on the test bar and select **Try Again**. Verify **BarZen test menu** opens once. Dismiss and restore the checkmark. Record each unavailable failure condition as BLOCKED.

### BZ-011 · Restore a verified layout

On a disposable profile, hide the checkmark, leave the diamond visible and verify all running managed apps are correctly placed. Keep one unrelated saved app offline from launch and confirm its slot survives restoration. Reopen Layout after ten seconds. Choose **Pause Hiding**, swap the hidden selections and change icon size. Relaunch the same build. Confirm the edits persist and hiding stays paused. Cancel **Restore Last Working Layout…** once and check nothing changes. Confirm it next time. Only the original selections and order should return. Resume once and confirm the actual bar matches within 15 seconds. Restore both probes and size.

Repeat BZ-008 with the diamond visible. After returning, pause and check its relative position if the neighbor is still identifiable. For an authorized upgrade run, begin with a preconfigured older build and verify the same selections after the upgrade. A legacy pause with no recorded cause should retry once on upgrade. For builds that record manual intent, verify both the active and manually paused cases. Check for duplicate tiles when only one version of a migrated utility is running. Record upgrade and display coverage separately.

### BZ-012 · Permission loss and shortcut conflict

Only change permissions with explicit authorization on an isolated Mac. With the checkmark hidden, revoke Accessibility for BarZen during the BZ-008 settling interval. Return to Layout immediately. Within five seconds confirm hiding pauses, the divider expands, edits and resume are blocked and selections persist. Restore access. Leave input idle and verify automatic placement within 15 seconds. Repeat with a manual pause already in place and verify no folding until **Resume Hiding**. Repeat with Layout closed until the next timer tick. Restore the checkmark and initial permission state.

On a test account with a known conflict for Control-Option-Command-H, launch BarZen. Check that hiding stays paused. Release the test shortcut. Verify automatic recovery when idle without clicking **Retry**. Repeat with both access and the shortcut unavailable. Verify that restoring only one keeps the bar expanded. Restore the original shortcut configuration. Mark each unavailable setup BLOCKED.

### BZ-013 · Type to find a hidden icon

1. Hide both probes as in BZ-001. Record their order. Open the panel and immediately type `BarZen` without clicking a text field. Both probes must remain in the results. Use ↑ and ↓ to highlight **BarZenNeighbor**. Press Return. Only the diamond menu should open. Dismiss it and verify the diamond folds again.
2. Reopen the panel. The original title and full grid should return. Type `StatusProbe` and click the result to open the checkmark menu. Dismiss it. Reopen and type `BarZenNoSuchProbe`. Check for **No matching icons**. Return must leave the panel open without invoking any menu.
3. Press ⌘A and Delete. Confirm the entire query clears and the original order returns. Type a partial name, press Escape and reopen. The panel should be unfiltered. Type again and verify ⌘, opens Layout while filtering. Restore both probes before quitting them. If the panel loses focus before input, record the interruption and retry from an unopened panel.

### BZ-014 · Recheck placement after an update

Use a disposable profile with two authorized builds on a local Sparkle test feed. The source build must include the restart handler. Never install a public update for this test. Mark unavailable steps BLOCKED.

1. Hide the checkmark and diamond. Record their window IDs, the visible order and the saved layout. Update and relaunch with both probe processes running. Confirm both fold again without **Retry** and without a series of individual restore moves during shutdown. Confirm the saved choices and visible order match. Pause and verify both probes return to their original neighbors.
2. Reproduce one transient refusal during launch. Let the owner recover after **Still visible** appears. Allow two idle timer checks. Confirm only the missed probe is retried and the folded sibling stays hidden. For a permanent refusal, repeat BZ-010. Pause during the wait and verify no retry until resume.
3. During automatic placement move the pointer over a blank area, scroll and hold Shift. No new move should start during input. After releasing all controls, allow idle time. Verify the pointer stays at its last position and input remains responsive. Try both menu buttons on a probe and repeat on a secondary display. Record any jump or unexpected click as a failure. Restore both probes before quitting.
4. Repeat the upgrade with a test Suite and **Restart & Update**, first with BarZen’s extra icon off, then on. Place a contiguous group of hidden probes across the notch with its rightmost item visible when expanded. Verify the divider moves once without rearranging the probes. Repeat after a transient missing divider and with an unknown item interrupting the group. The unknown item must stay accessible. Repeat after **Pause Hiding** and verify both probes remain visible until resumed.

### BZ-015 · Keep the pointer stationary throughout each move

1. Start both probes as in BZ-005. Record their current order. Park the pointer in a blank area away from the menu bar. Use Accessibility actions or keyboard controls so the operator does not move the pointer. If unavailable, record BLOCKED.
2. Run `swift Tests/Live/Pointer.swift` for each action. During its five-second window, hide the checkmark, then in a separate run reveal it. Repeat for a reorder and its inverse. Confirm each actual window changes sides or order during its sample interval. An unchanged layout is not a pass.
3. Require zero samples away from the starting position, including transient jumps. Investigate unexpected input, clicks, cursor disappearance or stuck buttons. Repeat any run interrupted by physical input. Repeat on a second display when available.
4. Interrupt placement before the press with a held modifier. Verify the new move waits. Release the modifier and confirm completion. Restore both probes to their original positions.

### BZ-016 · Resume a saved layout after input

1. Use an authorized test Mac with the two probes from BZ-005. Record the starting layout. Hide only the checkmark and verify the diamond stays visible. Test the standalone app and the Zen Suite plugin separately, recording the loaded version and starting with the other copy stopped. Mark missing builds BLOCKED.
2. Start the configured app or enable its plugin while holding Shift. Keep it down for three seconds. Confirm the panel and Layout show no input warning or input retry button. No icon should move. Release Shift and leave the pointer still. Record the time until **Applying layout…** or the first move, then verify the checkmark hides within ten seconds and the diamond remains visible. A pointer jump, unexpected click or failure to complete is a failure.
3. Repeat with continuous typing in a disposable blank document, then with pointer motion over a blank area. Verify no new move during continuous input and successful hiding after stopping. Discard the document. Repeat with a pause during the wait. Verify no movement for five seconds after releasing input until **Resume Hiding**. Disable the plugin during a wait and verify no late attempt. Record interruptions separately and rerun interrupted cases.
4. Relaunch or re-enable hiding with only the checkmark hidden. With the diamond visible, add the diamond to Hidden while holding Shift. Verify the checkmark stays offscreen throughout, the diamond remains in place and the panel shows no input warning. Release Shift and stop moving the pointer. Verify the diamond joins the hidden group automatically without revealing the checkmark. Repeat using both a drag and the context menu. Restore the original configuration and both probes.

### BZ-017 · Optional shortcut in Zen Suite

1. On an authorized test Mac with compatible host and plugin builds, record the initial settings and use the two probes from BZ-005. Start with no BarZen shortcut preference. Add BarZen in the Suite. Verify no BarZen icon, clickable shortcut or BarZen layout tile. Hide the checkmark and keep the diamond visible.
2. Use the Zen Suite panel to open BarZen. Open the hidden checkmark menu and dismiss it. Within ten seconds the checkmark should return to hiding. Enable the extra icon in Menu Bar. Verify one clickable BarZen icon, unchanged hidden selection and a working panel. Restart and verify the choice survives. Disable the extra icon and repeat the menu test.
3. With only the Suite icon visible, check that no blank slot remains and the borrowed checkmark appears next to Zen Suite. Hide the Suite icon too. Verify the two neighboring icons close the gap, no empty shortcut window remains, and the diamond stays visible. Reopen from Spotlight, borrow the checkmark, dismiss it and verify it folds again.
4. Use Control-Option-Command-H to recover the checkmark. Check for blank slots while paused, after resuming and after unhiding the last probe. Toggle only the Suite icon while the BarZen shortcut stays off, then test the BarZen shortcut alone. Verify the panel, borrowed menu and emergency recovery in each state. Restore both icon preferences, probe positions and pause state. Stop the plugin before checking that standalone BarZen still has its button. Mark unavailable builds or permissions BLOCKED.

### BZ-018 · Restart and safe mode

Only use a disposable account authorized for termination tests. Run once with standalone BarZen and once with a test Suite containing only BarZen. Start from the BZ-005 probes with the checkmark hidden and the diamond visible. Record the build, pause state and icon counts. Do not terminate a personal session.

1. Force quit the test process **after** placement. Relaunch, let the bar settle and confirm within 15 seconds that only the checkmark hides without a prompt. Repeat after a normal quit. With separate reboot approval repeat after login, allowing the probes to start in either order.
2. Use **Pause Hiding**, terminate and relaunch. Wait 15 seconds. Both probes must remain visible until **Resume Hiding**. Confirm the selections are unchanged.
3. In a debugger, interrupt the test process after the startup attempt is persisted and before placement finishes. Relaunch. One interruption must allow another automatic attempt. Interrupt that attempt at the same point. Relaunch and confirm safe mode leaves both probes visible, even after another relaunch. A missed breakpoint is an invalid trial.
4. Resume once, allow 15 seconds for placement, and verify only the checkmark hides. Repeat step 1 to verify the counter reset. Recreate safe mode and update the test app or plugin. Verify an automatic retry on the new build with no change to saved selections. Restore both probes and the starting pause state. Record blocked steps separately.

## 5. Clean up

Dismiss open menus with Escape. Restore only the changes made by this run, including hidden fixtures, any system item, icon size, ordering and the original pause state. Restore each probe to the bar **before** choosing **Quit Probe**. Confirm its terminal exits and no fixture tile or app remains. Compare the real bar and settings against the initial counts and relative order.

If an icon is inaccessible, use Control-Option-Command-H on a private screen to expand the bar. Reopen BarZen from Finder if its button cannot be reached. Use **Resume Hiding** only if hiding was active before the test. Stop further moves and report any unresolved difference. Never reset preferences to recover a test.

## 6. Record the result

Use **PASS** for a verified outcome, **FAIL** for a mismatch after valid setup, **BLOCKED** for a missing prerequisite or interrupted observation and **NOT RUN** for a selected case that was skipped. Give a reason for each incomplete case. Continue independent cases when safe. Keep the first failure and every retry, even if a retry passes. Only report an overall pass after every selected case passes and cleanup succeeds.

Save an English report as `<run-folder>/BarZen/report.md`. Include the date, scope, macOS version, CPU, running app path, version, build, test commit and both unit results. Record one row per selected case. For a fix, include the failing build, the retested build and the observed difference.

| ID | Result | Valid / attempted | Expected | Observed and evidence | Cleanup |
|---|---|---|---|---|---|
| … | … | … | … | … | … |

When adding a feature or fixing a bug, keep the relevant unit tests and add or update the user flow here. Preserve existing IDs. Include test data, exact steps, observable outcomes, timeouts, invalid attempts, cleanup and a link to related tests. Write repository content in English, including comments, sample data and screenshots.
