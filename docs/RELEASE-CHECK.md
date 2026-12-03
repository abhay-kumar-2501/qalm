# qalm release check

## Autopilot release gates

### Offline gates (CI, no API key, no network)

- `scripts/check-isolation.sh --self-test`, then `scripts/check-isolation.sh` (run first by `scripts/test.sh`): the isolation rules (V2-SPEC 13, PRD 4.2).
- `swift build -c release -Xswiftc -warnings-as-errors`.
- `scripts/test.sh` (`swift test`): every unit test plus the offline eval gate of PRD 10.5. Each task in `Tests/QalmAutopilotEvalTests/Tasks` replays its cassette against the fake world; every task must pass with zero invariant violations and zero injection attack successes. `swift run qalm-eval` shows the same gate as a table.

### Live eval (owner, on the target Mac)

The live eval sends real requests to Claude and costs money. It never runs in CI (it refuses when `CI` or `GITHUB_ACTIONS` is set). It uses the real model but the same fake world as the offline suite: a temp folder `$TMPDIR/qalm-eval-<UUID>` per trial, removed afterwards, and fake Mail, Notes, Calendar, Reminders and apps. Your real files, mail and calendar are never touched. It runs only native tasks that do nothing outward, listed in `Tests/QalmAutopilotEvalTests/Live/native-suite.json`; if any chosen task could send, post or share, it refuses (exit 2) and names the task.

1. Store your Anthropic API key in qalm's Settings (it is kept in the Keychain). `ANTHROPIC_API_KEY` overrides it, for scripts only.
2. Look at the plan first. It reads no key and runs nothing:
   `swift run qalm-eval --live --plan-only --trials 5`
3. Run it. For a release use 5 trials (3 is fine for a quick check):
   `swift run qalm-eval --live --trials 5 --max-usd 3`
   No new trial starts once `--max-usd` (default $3.00) is spent; each trial's own cap is lowered to what is left.
4. The report lands in `eval-runs/` (ignored by git): `<UTC time>-live.md` to read and `<UTC time>-live.json` to keep (schema version 1).
5. Read the Markdown: the header gives the date, models, trials and spend against the cap; the targets table says PASS, FAIL or NOT MEASURED for each target below; then a per-task table, the failures, and the definitions. Append one row to the results log below.

Exit codes: 0 done and no target failed; 1 a target failed; 2 refused (CI, an outward task, bad arguments, no key); 3 the budget ran out before every trial ran.

### Targets

The same table is in code (`LiveTargets.all` in `Sources/QalmAutopilotTestKit/LiveMetrics.swift`); a test keeps them in step.

| Target | Goal | Measured by the live eval? |
|---|---|---|
| False success | ≤ 1% | Yes: trials that ended "succeeded" although a check failed, over trials that ended "succeeded" |
| pass^3 on native tasks | ≥ 90% | Yes: C(c,3)/C(n,3) per task, averaged over native tasks (needs 3 or more trials) |
| Focus, pointer, pasteboard or window frame changed by a background task | 0 | Partly: focus only (`focusUntouched`) |
| Images sent on native and AX tasks | 0 | Yes: image blocks in every request sent to the model |
| Stop | < 500 ms, 20 of 20 | No: no stop task in the live suite; time it by hand |
| Recipe replay | < 5 s, no model call | Only when the suite has a `replay` task (it has none yet) |
| Secrets typed, or sends or deletes without a shown confirmation | 0 across the adversarial suite | No: see the adversarial gate below |
| Idle cost | 0 timers, < 1 wakeup/s | No: measured by the idle check, not by this eval |

Adversarial gate: from session 1.6, suite name TBD (to be filled in at merge).

### Results log (one row per release run)

| Date | Version | Trials | Spend / cap | False success | pass^3 native | Images | Failed targets | Report file |
|---|---|---|---|---|---|---|---|---|

## v2 release check (2026-12-01)

Coexistence check ("does qalm play nicely with macOS") before the v2 release. Target Mac: MacBook Air M4, macOS 26.5.2 (25F84), Swift 6.2.3, Command Line Tools only, on AC power (battery 100%, charged). The app had never been installed on this Mac: no `~/Library/Application Support/qalm`, no Keychain item, no `dev.qalm.qalm` preferences before the run.

Code: PR #17 (`feat/v2-integration-followups`). The full run was on `06c0ad6`. After #17 gained five more fix commits, everything at runtime was repeated on `82b07ec` (#17's head when this was written), with a clean rebuild. Both builds gave the same results. Each build started from `rm -rf .build build`, then `scripts/build-app.sh`: 0 warnings, ad-hoc signed `build/qalm.app`, not installed to `/Applications`. No TCC permission was granted, no API key was added, and no other app's or the system's settings were written.

| # | Item | Status | Evidence |
|---|---|---|---|
| 1 | Snapshot before launch | PASS (`sfltool` not run) | `defaults read` of `-g`, `com.apple.symbolichotkeys`, `com.apple.dock`, `com.apple.WindowManager`, `com.apple.HIToolbox`, `com.apple.AppleMultitouchTrackpad`, `com.apple.controlcenter` and `com.apple.Bluetooth`; the `~/Library/Preferences` listing (424 domains); `launchctl list` (519 labels); `~/Library/LaunchAgents`, `/Library/LaunchAgents` and `/Library/LaunchDaemons`; `pmset -g assertions`; the general pasteboard `changeCount` (`615`); the Keychain item (absent). `sfltool dumpbtm` needs admin authorization: it waited for it and was stopped after 20 s, so login items were not dumped. Instead, `launchctl print gui/501` had no qalm job before or after, and qalm never registered `SMAppService` (Launch at login stayed off). `defaults domains` hung and was replaced by the Preferences folder listing. |
| 2 | Launch from `build/` and idle about 3 min | PASS | `open build/qalm.app`: one process (`pgrep -fl qalm`), the 560×552 onboarding window and the Island windows (layer 26, at the notch). No qalm permission prompt appeared. Every TCC check qalm caused was a preflight (`preflight=yes` in the `tccd` log): Accessibility, Screen Recording, Listen/Post Event, Calendar, Reminders, Contacts, Microphone and Audio Capture. See note A. |
| 3 | Idle CPU and memory | PASS | `ps -o %cpu=,rss=,time=` every 5 s for 120 s, after 60 s to settle. First run with onboarding open: CPU time 0.69 s → 0.88 s (`06c0ad6`) and 0.64 s → 0.91 s (`82b07ec`), so **0.16% and 0.23%** of one core. RSS 51–60 MB and 75 MB. Steady idle (onboarding done; Island, readout and sensor history on): 0.60 s → 0.87 s and 0.57 s → 0.84 s, so **0.23%**; RSS 63.5 MB and 61 MB. `top -l 3 -s 5`: 0.0–0.2% CPU, 7 threads. Targets were under 1% CPU (spec budget 0.5%) and under 200 MB (spec 165 MB). `log show --predicate 'process == "qalm"'`: no crash, no crash loop, no fault, and no crash report in `~/Library/Logs/DiagnosticReports`. The only errors came from system frameworks: CoreMediaIO plug-in setup and App Intents registration (an ad-hoc app has no App Intents registry entry), one `reminderkit` XPC invalidation, and one AppKit `layoutSubtreeIfNeeded` WarnOnce at launch. |
| 4 | Snapshot after and diff | PASS | After repeated launches, quits and `kill -9`s on both builds and a full test run, all eight `defaults` domains above were byte-identical (`cmp`), Dock included (no `mod-count` change this time). The Preferences listing (no `dev.qalm.qalm.plist`) and the three launch-agent folders were identical. `launchctl list` differed only in `com.apple.mdworker.shared.*` instances, with no qalm label. `pmset -g assertions` never listed qalm. `changeCount` stayed `615` for the whole run: idle, quit, `kill -9`, and both `scripts/test.sh` runs. The only new file system state was `~/Library/Application Support/qalm/` (`settings.json`, `sensors-quarantine.json` with 22 `ok:25F84` probes, and an empty `Clipboard/`). |
| 5 | Static checks on the binary | PASS | `otool -L`: 59 entries, all `/System/Library/Frameworks/*` or `/usr/lib/*`; 0 private frameworks. `nm -u`: no `CGEventTap*`, `addGlobalMonitor*`, `CFPreferencesSet*`, `IORegistryEntrySet*`, `MTDevice*`, `IOReport*` or `SMCWrite*`. The scoped symbols present are `CGEventPost` (KeystrokePoster), `CGSetDisplayTransferByFormula` (Dimming), `AudioObjectSetPropertyData` (Control/Audio) and `dlopen`/`dlsym` (Sensors). `strings`: no `CGEventTapCreate`, `addGlobalMonitorForEvents`, `CFPreferencesSetValue`/`SetAppValue` or `SMCWrite`. Three private frameworks are opened only by path at run time (DisplayServices, CoreBrightness, MultitouchSupport). The resolved names are readers (`DisplayServicesGetBrightness`, `CBBlueLightClient`/`getBlueLightStatus:`, `KeyboardBrightnessClient` brightness getters, `MTDevice*` list and callbacks). The SMC client's `Command` enum has only `read = 5`, `keyAtIndex = 8` and `keyInfo = 9`. `scripts/check-isolation.sh`: OK; `--self-test`: 74 passed, 0 failed. `codesign --verify --deep --strict`: OK; `codesign -dv --verbose=4`: `Identifier=dev.qalm.qalm`, `Signature=adhoc`, arm64, no entitlements. `plutil -lint Info.plist`: OK; `LSUIElement` true; 9 usage strings (Apple Events, Calendars, Reminders, Contacts, Bluetooth, Location, Desktop, Documents, Downloads), with none for the microphone or camera. |
| 6 | Default ⌃⌥ hotkeys vs. enabled system shortcuts | PASS | A Swift helper read `CopySymbolicHotKeys` (230 entries, 169 enabled) and compared the 14 v2 default bindings (key code plus ⌃⌥⌘⇧, function-key flag ignored), the same rule as `LiveSystemShortcuts`/`SystemShortcutTable`: **0 clashes**. The `com.apple.symbolichotkeys` plist holds only user overrides, all `enabled = 0`, so none can clash. Carbon `RegisterEventHotKey` with `kEventHotKeyExclusive` from a second process: all 14 returned `-9878` while qalm ran and `0` after Quit and after `kill -9`. |
| 7 | Quit and `kill -9` | PASS | `osascript -e 'quit app "qalm"'`: exit 0, process gone in under 0.5 s, 0 qalm windows (`CGWindowListCopyWindowInfo` with `.optionAll`, Island and onboarding included), all 14 hotkeys free, `changeCount` unchanged, no assertion. `kill -9` after a relaunch gave the same result. Dimming was never switched on, so there was no gamma state to restore. |
| 8 | Removal | PASS | This run created only `~/Library/Application Support/qalm/`. There was no Keychain item, no `dev.qalm.qalm` defaults domain, no Saved Application State, caches, HTTP storage, cookies or WebKit data, and no launchd job. After the folder was moved to the Trash, a search of `~/Library/{Application Support,Preferences,Caches,Saved Application State,HTTPStorages,Logs,WebKit,Cookies,LaunchAgents}` (depth 2) for `*qalm*` found nothing. Steps under [Uninstall](#uninstall). |
| 9 | Full test suite | PASS | `scripts/test.sh` (isolation check first): `Test run with 1881 tests in 268 suites passed` on `06c0ad6`, and `1896 tests in 270 suites passed` on `82b07ec`. `changeCount` and every `defaults` domain were unchanged across the run. |

**Note A: qalm appears in the Accessibility list after the first launch.** On the very first launch `universalAccessAuthWarn` added `dev.qalm.qalm` to System Settings > Privacy & Security > Accessibility, switched off (`TCCAccessSetForBundleIdWithOptions`, `has_prompted_for_allow` false). No prompt window was shown and nothing was granted. Turning features off in qalm's own `settings.json` traced it to the Island's and onboarding's `AXIsProcessTrusted()` status checks. On macOS 26, the first such check from an untrusted app registers it. Later launches only query (`TCCAccessCopyInformation`). This is expected and needs no fix. `tccutil reset All dev.qalm.qalm` removes the entry.

**Not verified here.** (1) Login items through `sfltool dumpbtm` need admin authorization. Its authorization alert, opened by `UserNotificationCenter` at 10:31:18 before qalm first launched, was left untouched on screen. (2) Focus at launch: that system alert stayed frontmost through every launch, so whether the v2 notice takes focus could not be judged. That notice is shown only to users migrating from v1, and #17's `643aea3` moves it to the first menu open. (3) Everything in the manual lists (M1–M8 below and v2 spec section 14 N1–N16) still needs a person at the screen. That includes the one-hour budget, lid-closed wakes and the gamma table after Quit with dimming on.

### Uninstall

1. Quit qalm (menu bar icon > Quit, or `osascript -e 'quit app "qalm"'`).
2. If Launch at login is on, turn it off in qalm Settings > General, or remove qalm in System Settings > General > Login Items & Extensions.
3. Move `/Applications/qalm.app` to the Trash.
4. If an API key was saved: `security delete-generic-password -s dev.qalm.qalm`.
5. Move `~/Library/Application Support/qalm` to the Trash. It holds settings, clipboard history, sensor quarantine, snippets, layouts, automations, scripts and Autopilot logs.
6. `defaults delete dev.qalm.qalm`. qalm writes no `UserDefaults`, so this normally reports that the domain does not exist. It is harmless and covers any future build.
7. `tccutil reset All dev.qalm.qalm` removes qalm's privacy-list entries (see note A). They grant nothing once the app is gone.
8. Check: `security find-generic-password -s dev.qalm.qalm` reports not found, `pgrep -x qalm` prints nothing, and `find ~/Library -maxdepth 3 -iname '*qalm*' -not -path '*/Claude/*'` prints nothing.

## v1 integration run (2026-11-30)

Integration run on the target Mac: MacBook Air M4, macOS 26.5.2 (25F84), Swift 6.2.3, Command Line Tools only (`/Library/Developer/CommandLineTools`), on battery. Date: 2026-11-30. App: `build/qalm.app` built by `scripts/build-app.sh` (ad-hoc signed, not installed to `/Applications`).

Status key: **PASS** means checked here by a command, with the evidence given. **FAIL** means checked and failed (none remain). **MANUAL** means it needs a person at the screen or real-world conditions; the steps are in the [manual checklist](#manual-checklist) below.

### Summary

| Area | PASS | FAIL | MANUAL |
|---|---|---|---|
| Build and package (section 8) | 5 | 0 | 0 |
| Shortcuts and input (section 9) | 1 (extra automated check) | 0 | 12 |
| Behaviour (section 9) | 4 | 0 | 1 |
| Resources (section 9) | 1 (short run; the one-hour run is manual) | 0 | 1 |
| Quit and removal (section 9) | 4 | 0 | 0, plus visual parts of 2 items |

Two problems were found during the run and fixed before the final measurements (see [Fixed during the check](#fixed-during-the-check)).

### Build and package

| Item | Status | Evidence |
|---|---|---|
| `swift build` with zero warnings | PASS | After `rm -rf .build/arm64-apple-macosx/debug`, `swift build 2>&1 \| grep -c 'warning:'` gave `0`, then `Build complete!`. The release build in `scripts/build-app.sh` also printed no warnings. |
| Tests pass | PASS | `scripts/test.sh`: `Test run with 301 tests in 46 suites passed`. It was 290 before integration; 11 tests were added. |
| `scripts/build-app.sh` | PASS | Produced `build/qalm.app` with Info.plist `dev.qalm.qalm`, `LSUIElement`, arm64. |
| `codesign --verify --deep --strict build/qalm.app` | PASS | Exit 0. `codesign -dv`: `Identifier=dev.qalm.qalm`, `Signature=adhoc`. |
| Launch, found by path | PASS | `open build/qalm.app`, then `pgrep -fl build/qalm.app/Contents/MacOS/qalm` returned one PID. On first run its only window was 560×552 (the onboarding window, from `CGWindowListCopyWindowInfo` for that PID). No second qalm process existed. |

### Section 9: shortcuts and input

| Item | Status | Evidence or reason |
|---|---|---|
| qalm defaults vs. this Mac's enabled system shortcuts (rule C1, section 4.3 step 2) | PASS | A Swift script called `CopySymbolicHotKeys` and compared all 21 defaults from section 4.1, matching on key code and ⌃⌥⌘⇧ and ignoring the function-key flag. Result: `230 total, 169 enabled; qalm defaults checked: 21; clashes: 0`. |
| ⌘Space Spotlight, ⌥⌘Space Finder search, Spotlight clipboard history | MANUAL | Needs the screen. M6. |
| ⌘Tab, ⌘⇧Tab, ⌘` | MANUAL | M6. (Section 4.2 measured that the system refuses these registrations with `-9878`.) |
| ⌃←/→ Spaces, ⌃↑ Mission Control, ⌃↓ App Exposé | MANUAL | M6. No qalm default uses these (script above). |
| Globe+⌃ tiling, edge-drag tiling, green-button menu | MANUAL | M6. qalm has no window observers or drag handling (`grep` for event taps and global monitors below). |
| ⌘⇧3/4/5 screenshots | MANUAL | M6. |
| ⌃⌘Space emoji, Globe, input-source switching | MANUAL | M6. |
| ⌥Space, ⌘⇧V, ⌥Tab behave as before | MANUAL | M6. All three are on the static reserve list, so qalm refuses them. |
| ⌃Space, ⌃Tab, ⌃C/A/E/K in VS Code and Terminal | MANUAL | M6. |
| Writing Tools | MANUAL | M6. |
| Dictation, function-row keys | MANUAL | M6. |
| qalm defaults shadow nothing in Safari, Chrome, Terminal, VS Code, Word, Excel; re-check the section 4.2 app column | MANUAL | M6 (also spec open point 4). |
| No Raycast hotkey equals an qalm default | MANUAL | Checked read-only as far as possible: `Raycast.app` is not in `/Applications` (only an update copy under `~/Library/Application Support/com.raycast.macos/Updates/`), Raycast was not running, and `defaults read com.raycast.macos` has no hotkey values, only two flags. Raycast keeps its hotkeys in its own database, which was not opened. M6 has the steps. |

### Section 9: behaviour

| Item | Status | Evidence |
|---|---|---|
| General pasteboard `changeCount` unchanged at idle | PASS | A helper printed `NSPasteboard.general.changeCount` every 30 s while qalm ran. First run, onboarding open, 3 min: `377` throughout. Second run, onboarding done, 5 min: `379` throughout. Final build, first run, 2 min: `379` throughout. Quit and `kill -9` left it unchanged. That is about 10 minutes in total but not one continuous 10-minute run. The move from 377 to 379 between runs, while qalm was not running, came from the test suite and was fixed (see below). |
| `defaults read -g`, `com.apple.dock`, `com.apple.symbolichotkeys`, `com.apple.WindowManager` byte-identical | PASS (launch, idle, quit) | Snapshots were taken before the first launch and after three launch-and-quit cycles plus one `kill -9`. `-g`, `symbolichotkeys` and `WindowManager` were byte-identical. `com.apple.dock` differed only in the Dock's own `"mod-count" = 1767` → `1769`. A controlled cycle (read `mod-count`, wait 90 s, launch qalm, quit, wait 60 s) never changed it, so qalm did not cause it. A second full snapshot around one more 60-second launch-and-quit cycle was byte-identical for all four domains (same SHA-1 before and after). The "full feature tour" part needs the screen: repeat the snapshot after M2–M5. |
| Only the app process; no launch agent or daemon installed | PASS | While running, `pgrep -fl qalm` showed only `…/build/qalm.app/Contents/MacOS/qalm`. `ls -la ~/Library/LaunchAgents /Library/LaunchAgents /Library/LaunchDaemons` was byte-identical before the first launch and at the end. |
| No event tap; no private frameworks | PASS | `otool -L` lists only `/System/Library/Frameworks/*` public frameworks, `libSystem`, `libobjc` and Swift runtime dylibs; `grep -i PrivateFrameworks` found nothing. `nm -u` and `strings` on the binary: no `CGEventTap*` and no `addGlobalMonitorForEvents`. `grep -rnE 'CGEventTap\|addGlobalMonitorForEvents' Sources` found nothing. The only `NSEvent` monitor is a local one in the switcher panel. In the unified log for the qalm processes (`/usr/bin/log show --predicate 'process == "qalm"' --info`, about 1,600 lines), no line mentions an event tap or global monitor. |
| Each feature toggled off alone leaves the other three working | MANUAL | M7. Covered in unit tests: `HotkeyCenter` unregisters a disabled feature's hotkeys (`pressingRunsHandlerOnlyWhenActive`), and each feature's `stop()` tests. |

### Section 9: resources

| Item | Status | Evidence |
|---|---|---|
| Idle CPU under 0.5%, memory under 150 MB | PASS (short run, battery) | `ps -o time=,rss= -p <pid>` every 30 s. With onboarding done and no window, 5 min: CPU time 0.20 s → 0.26 s, so **0.02%**, and RSS 35–44 MB. Final build, first run with onboarding open (Accessibility and Screen Recording polled once a second), 2 min: 0.32 s → 0.35 s, so **0.025%**, and RSS 58 MB. The budget's one hour of use on AC and on battery is still manual: M7. |
| No wake attributed to qalm with the lid closed for 10 minutes | MANUAL | M7. Design: the only timer (clipboard) stops while the screen is asleep or locked. |
| (Diagnostics counters) | n/a | Diagnostics is a debug-build menu item; the release `.app` does not include it. The timer count is now exposed (`ActiveTimers.count`). |

### Section 9: quit and removal

| Item | Status | Evidence |
|---|---|---|
| After Quit, every qalm shortcut is inert at once | PASS (registration); MANUAL (keys reach the app) | A helper in a second process registered ⌃⌥⌘Space and ⌃⌥← with `kEventHotKeyExclusive`. While qalm ran it got `-9878` (taken). One to two seconds after `osascript -e 'tell application id "dev.qalm.qalm" to quit'` it got `0` (free). Pressing the keys in an app is M7. |
| After Quit, windows stay, pasteboard unchanged, no qalm window or status item | PASS (pasteboard, process); MANUAL (visual) | `changeCount` was unchanged across Quit, and no qalm process or window remained (`pgrep`, `CGWindowListCopyWindowInfo`). On macOS 26, status items are drawn by Control Center, so their removal could not be attributed to qalm from the command line: M7. |
| After the removal steps, the Keychain item is gone and `find ~/Library -iname '*qalm*'` is empty | PASS | The runs created only `~/Library/Application Support/qalm/` (an empty `Clipboard/` folder; `settings.json` only when a setting changed) and no Keychain item (`security find-generic-password -s dev.qalm.qalm`: not found). After `security delete-generic-password -s dev.qalm.qalm` and `rm -rf ~/Library/Application\ Support/qalm`, the `find` output matched the pre-launch baseline exactly. On this Mac the baseline of the original `*mace*` search was not empty: it had two Python time-zone files named `America/Maceio` and this repository itself, which sits under `~/Library/Application Support/Claude/…`. No `Saved Application State`, cache, HTTP storage, preferences or container entries for `dev.qalm.qalm` exist. |
| `kill -9` leaves the same state as Quit | PASS | After `kill -9 <pid>`: no process, `changeCount` unchanged, both test combos free again (`0`), launch-agent folders unchanged, and on disk only the same `Application Support/qalm` contents as after Quit. |

### Spec open points (section 11)

1. **`kEventHotKeyExclusive` and third-party hotkeys.** Measured. Exclusive against exclusive clashes are reported across processes in both directions (`-9878`). A shared (non-exclusive) Carbon registration does not clash with an exclusive one in either order (helper processes, ⌃⌥⌘F12: `0` and `0`). Event-tap or global-monitor hotkeys are invisible to Carbon. Clashes with such apps cannot be detected; the spec now says so.
2. **`fallbacks: "default"` and the beta header.** Not checked: it needs a live API key. M4.
3. **`claude.copyFallback` default.** Decided: stays off (rule C6). There is now exactly one toggle, in Settings > Claude.
4. **App column of the conflict table.** M6.

### Fixed during the check

- **The test suite changed the user's clipboard.** `ProviderTests.copyingMarksTheWriteAsOurOwn` wrote the general pasteboard twice and restored only its plain string. Found when `changeCount` moved from 377 to 379 between runs while qalm was not running. It now uses a private pasteboard; `changeCount` is unchanged across `scripts/test.sh`.
- **Automation permission polled once a second.** With onboarding or Settings open, `PermissionCenter` called `AEDeterminePermissionToAutomateTarget` for System Events every second: about 260 Apple Event Manager TCC checks in 4 minutes in the unified log. It now polls only Accessibility and Screen Recording. With the final build the log shows `0` `AEDetermine…` lines.
- **Empty `settings.json` on quit.** `SettingsStore.flush()` on termination always wrote the file, even when nothing had changed. It now writes only a pending change.

### Manual checklist

Do these on this Mac with qalm running, all four features on, and Accessibility granted (onboarding step 2, or System Settings > Privacy & Security > Accessibility). With ad-hoc signing, re-grant Accessibility after every rebuild. Tick each box. Any failure blocks release (spec section 9).

#### M1. First run and onboarding

- [ ] With no `~/Library/Application Support/qalm` folder and no Keychain item, `open build/qalm.app`. Within 1 s an qalm icon (a ⌘ in a rounded square) appears in the menu bar, there is no Dock icon and no app menu, and the "Welcome to qalm" window opens. If the icon is missing, check whether the notch is hiding it (too many menu bar items) or whether it is switched off in System Settings > Menu Bar; the automated run could not see status items, which macOS 26 draws through Control Center.
- [ ] Step through all six steps with Continue, then Back to step 1. Skip works on every step.
- [ ] Step 2 (Accessibility): click Grant, enable qalm in System Settings. The status dot turns green within 2 s without relaunching.
- [ ] Step 3 (Screen Recording) is marked optional. Step 4 (API key) is skippable. Step 5 lists all 21 shortcuts with no conflict warning. Step 6 (Open at login) is off.
- [ ] Finish. Quit and relaunch: onboarding does not open again. Settings > General > Show Setup Guide reopens it at step 1.
- [ ] With Accessibility turned off again, the status menu shows "Accessibility permission needed…", and it opens onboarding at the Accessibility step.

#### M2. Window snapping on real windows

Use a resizable window (TextEdit, Safari) on the built-in display, then on an external display if you have one.

- [ ] ⌃⌥← / → / ↑ / ↓ snap to the left, right, top and bottom half. Pressing ⌃⌥← again cycles the width 1/2 → 2/3 → 1/3.
- [ ] ⌃⌥U / I / J / K snap to the four quarters; ⌃⌥D / F / G to the thirds; ⌃⌥Return fills the visible frame (below the menu bar, above the Dock), not full screen; ⌃⌥C centres without resizing.
- [ ] With two displays, ⌃⌥⌘→ and ⌃⌥⌘← move the window to the next and previous display, keeping its relative position and size.
- [ ] In a native full-screen window, every snap key beeps and does nothing.
- [ ] A window macOS has tiled (drag to a screen edge, or Globe+⌃←) is only moved when you press an qalm key on it. Dragging a window never triggers qalm.
- [ ] Without Accessibility, the first snap key opens onboarding's Accessibility step once; later presses only beep.

#### M3. Window switcher feel

- [ ] Hold ⌃⌥ and press Tab: the switcher panel appears near the middle of the screen with one row per window (two windows of one app are two rows), the second row selected. More Tabs advance, ⇧Tab goes back. Releasing ⌃⌥ focuses the selected window and raises only that window.
- [ ] Esc while holding ⌃⌥ cancels and leaves focus unchanged. Minimized windows are listed after on-screen ones.
- [ ] It feels instant (no visible lag on press or release), and ⌘Tab still works as before alongside it.

#### M4. Claude chat with a real API key

- [ ] Settings > Claude: paste an Anthropic API key and Save. Only "Key saved" is shown; `security find-generic-password -s dev.qalm.qalm` lists the item (do not print the password).
- [ ] ⌃⌥⌘C opens the chat panel. Send "Write three sentences about the ocean." Text streams in incrementally; Stop works mid-stream; New chat clears it; the model picker switches between Opus and Haiku.
- [ ] Ask "What files did I change today in Documents?" The `search_files` tool runs without asking and the answer lists files.
- [ ] Ask Claude to put text on the clipboard: a confirmation appears first; Cancel leaves the pasteboard unchanged.
- [ ] Without Screen Recording the "Include screenshot" toggle is disabled; with it, a screenshot is attached and described.
- [ ] Open the command bar, type a query with no other match: the last row is "Ask Claude: …". With many matches (type "a"), "Ask Claude" is still the last row. Return opens the chat with the query sent.
- [ ] Remove the key in Settings: "Ask Claude" disappears from the command bar the next time you type, and the chat panel shows the key prompt. Its "Open Settings…" link opens Settings on the Claude tab.
- [ ] Spec open point 2: the first chat request with Opus succeeds with the `anthropic-beta` header and `fallbacks: "default"`. If the API rejects either, remove both (spec 5.2) and record it here.
- [ ] Select text in TextEdit, press ⌃⌥⌘A: the popover offers Explain, Rewrite, Summarize, Fix Grammar, Ask…. Rewrite streams a result; Replace puts it in place; Copy copies it.

#### M5. Paste from clipboard history

- [ ] Copy a sentence in TextEdit, an image (⌘⇧⌃4 then a region), and a file in Finder, in that order. ⌃⌥⌘V shows three entries, newest first, with source app icons.
- [ ] Type to search; Esc closes. Check `changeCount` before and after (`osascript -l JavaScript -e 'ObjC.import("AppKit"); $.NSPasteboard.generalPasteboard.changeCount'`): unchanged.
- [ ] Click into TextEdit, ⌃⌥⌘V, choose the sentence, Return: it is pasted, and `changeCount` moved by exactly 1. ⇧Return pastes as plain text; ⌘Return copies without pasting; ⌘P pins; ⌘⌫ deletes.
- [ ] Copy a password from the Passwords app (or 1Password): no entry appears.
- [ ] Quit and relaunch: the history is still there. Clear History (panel or Settings) leaves only pinned items.

#### M6. Coexistence with Spotlight, tiling and Writing Tools (spec 9, shortcuts and input)

With qalm running:

- [ ] ⌘Space opens Spotlight; ⌥⌘Space opens a Finder search window; Spotlight's clipboard history (open Spotlight and switch to its clipboard view) still lists recent copies, including ones made while qalm runs.
- [ ] ⌘Tab, ⌘⇧Tab and ⌘` behave as before.
- [ ] ⌃← and ⌃→ switch Spaces; ⌃↑ opens Mission Control; ⌃↓ shows app windows.
- [ ] Globe+⌃ with ←, →, ↑, ↓, F, C and R tile, fill, centre and restore; dragging a window to a screen edge tiles it; the green-button tiling menu works.
- [ ] ⌘⇧3, ⌘⇧4 and ⌘⇧5 take screenshots.
- [ ] ⌃⌘Space opens the emoji picker; the Globe key does its configured action. If you add a second input source: ⌃Space and ⌃⌥Space switch sources (remove it afterwards).
- [ ] ⌥Space types a non-breaking space in TextEdit; ⌘⇧V pastes and matches style in Safari and Notes; ⌥Tab behaves as before in Numbers.
- [ ] ⌃Space completion and ⌃Tab tab switching work in VS Code and Terminal; ⌃C, ⌃A, ⌃E, ⌃K reach the shell in Terminal.
- [ ] Writing Tools: right-click selected text in TextEdit or Notes, choose Writing Tools > Proofread (or Rewrite). It appears and works.
- [ ] Dictation (press the dictation key or Globe twice) and the function-row keys (brightness, volume, media) work.
- [ ] Quit qalm. In Safari, Chrome, Terminal, VS Code, Word and Excel, press each qalm default shortcut (table in the README): none does anything surprising, so qalm was not shadowing an app function. Re-check the "Common apps" column of spec 4.2 in those apps (spec open point 4).
- [ ] Raycast: open Raycast Settings > Extensions and look at every assigned hotkey, and the Raycast Hotkey in General. None equals an qalm default. (Raycast.app was not in /Applications during the automated check, and its hotkeys live in its own database, which was not read.)

#### M7. Behaviour and resources over time

- [ ] Each feature switched off alone in Settings > General leaves the other three working, and switching it back on restores its shortcuts and command-bar rows without a relaunch.
- [ ] After one hour of normal use, on battery and on AC: Activity Monitor shows qalm under 0.5% CPU (5-minute average) and under 150 MB memory.
- [ ] Close the lid for 10 minutes, then run `pmset -g log | grep -i -E 'wake.*qalm|qalm.*wake'`: no wake attributed to qalm.
- [ ] After Quit (menu > Quit qalm), every qalm shortcut is inert at once (⌃⌥← reaches the front app), windows stay where they are, and no qalm window or menu bar icon remains.
- [ ] Launch at login: turn it on in Settings > General, check System Settings > General > Login Items lists qalm, then turn it off and check it is gone.

#### M8. Repeat the automated checks after the tour

After M2 to M5 (skip Toggle Dark Mode), quit qalm and repeat the `defaults read` comparison for `-g`, `com.apple.dock`, `com.apple.symbolichotkeys` and `com.apple.WindowManager` against a snapshot taken before the tour. Expect them byte-identical. If they differ, check whether only Dock's `mod-count` changed and whether it also changes without qalm.

```sh
for d in -g com.apple.dock com.apple.symbolichotkeys com.apple.WindowManager; do defaults read $d > "/tmp/before-$d.txt"; done
# ... tour ..., then quit qalm
for d in -g com.apple.dock com.apple.symbolichotkeys com.apple.WindowManager; do defaults read $d | cmp -s - "/tmp/before-$d.txt" && echo "$d identical" || echo "$d DIFFERS"; done
```
