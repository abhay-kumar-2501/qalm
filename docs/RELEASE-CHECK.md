# Avionics release check

Integration run on the target Mac: MacBook Air M4, macOS 26.5.2 (25F84), Swift 6.2.3, Command Line Tools only (`/Library/Developer/CommandLineTools`), on battery. Date: 2026-11-30. App: `build/Avionics.app` built by `scripts/build-app.sh` (ad-hoc signed, not installed to `/Applications`).

Status key: **PASS** means checked here by a command, with the evidence given. **FAIL** means checked and failed (none remain). **MANUAL** means it needs a person at the screen or real-world conditions; the steps are in the [manual checklist](#manual-checklist) below.

## Summary

| Area | PASS | FAIL | MANUAL |
|---|---|---|---|
| Build and package (section 8) | 5 | 0 | 0 |
| Shortcuts and input (section 9) | 1 (extra automated check) | 0 | 12 |
| Behaviour (section 9) | 4 | 0 | 1 |
| Resources (section 9) | 1 (short run; the one-hour run is manual) | 0 | 1 |
| Quit and removal (section 9) | 4 | 0 | 0, plus visual parts of 2 items |

Two problems were found during the run and fixed before the final measurements (see [Fixed during the check](#fixed-during-the-check)).

## Build and package

| Item | Status | Evidence |
|---|---|---|
| `swift build` with zero warnings | PASS | After `rm -rf .build/arm64-apple-macosx/debug`, `swift build 2>&1 \| grep -c 'warning:'` gave `0`, then `Build complete!`. The release build in `scripts/build-app.sh` also printed no warnings. |
| Tests pass | PASS | `scripts/test.sh`: `Test run with 301 tests in 46 suites passed`. It was 290 before integration; 11 tests were added. |
| `scripts/build-app.sh` | PASS | Produced `build/Avionics.app` with Info.plist `dev.avionics.Avionics`, `LSUIElement`, arm64. |
| `codesign --verify --deep --strict build/Avionics.app` | PASS | Exit 0. `codesign -dv`: `Identifier=dev.avionics.Avionics`, `Signature=adhoc`. |
| Launch, found by path | PASS | `open build/Avionics.app`, then `pgrep -fl build/Avionics.app/Contents/MacOS/Avionics` returned one PID. On first run its only window was 560×552 (the onboarding window, from `CGWindowListCopyWindowInfo` for that PID). No second Avionics process existed. |

## Section 9: shortcuts and input

| Item | Status | Evidence or reason |
|---|---|---|
| Avionics defaults vs. this Mac's enabled system shortcuts (rule C1, section 4.3 step 2) | PASS | A Swift script called `CopySymbolicHotKeys` and compared all 21 defaults from section 4.1, matching on key code and ⌃⌥⌘⇧ and ignoring the function-key flag. Result: `230 total, 169 enabled; Avionics defaults checked: 21; clashes: 0`. |
| ⌘Space Spotlight, ⌥⌘Space Finder search, Spotlight clipboard history | MANUAL | Needs the screen. M6. |
| ⌘Tab, ⌘⇧Tab, ⌘` | MANUAL | M6. (Section 4.2 measured that the system refuses these registrations with `-9878`.) |
| ⌃←/→ Spaces, ⌃↑ Mission Control, ⌃↓ App Exposé | MANUAL | M6. No Avionics default uses these (script above). |
| Globe+⌃ tiling, edge-drag tiling, green-button menu | MANUAL | M6. Avionics has no window observers or drag handling (`grep` for event taps and global monitors below). |
| ⌘⇧3/4/5 screenshots | MANUAL | M6. |
| ⌃⌘Space emoji, Globe, input-source switching | MANUAL | M6. |
| ⌥Space, ⌘⇧V, ⌥Tab behave as before | MANUAL | M6. All three are on the static reserve list, so Avionics refuses them. |
| ⌃Space, ⌃Tab, ⌃C/A/E/K in VS Code and Terminal | MANUAL | M6. |
| Writing Tools | MANUAL | M6. |
| Dictation, function-row keys | MANUAL | M6. |
| Avionics defaults shadow nothing in Safari, Chrome, Terminal, VS Code, Word, Excel; re-check the section 4.2 app column | MANUAL | M6 (also spec open point 4). |
| No Raycast hotkey equals an Avionics default | MANUAL | Checked read-only as far as possible: `Raycast.app` is not in `/Applications` (only an update copy under `~/Library/Application Support/com.raycast.macos/Updates/`), Raycast was not running, and `defaults read com.raycast.macos` has no hotkey values, only two flags. Raycast keeps its hotkeys in its own database, which was not opened. M6 has the steps. |

## Section 9: behaviour

| Item | Status | Evidence |
|---|---|---|
| General pasteboard `changeCount` unchanged at idle | PASS | A helper printed `NSPasteboard.general.changeCount` every 30 s while Avionics ran. First run, onboarding open, 3 min: `377` throughout. Second run, onboarding done, 5 min: `379` throughout. Final build, first run, 2 min: `379` throughout. Quit and `kill -9` left it unchanged. That is about 10 minutes in total but not one continuous 10-minute run. The move from 377 to 379 between runs, while Avionics was not running, came from the test suite and was fixed (see below). |
| `defaults read -g`, `com.apple.dock`, `com.apple.symbolichotkeys`, `com.apple.WindowManager` byte-identical | PASS (launch, idle, quit) | Snapshots were taken before the first launch and after three launch-and-quit cycles plus one `kill -9`. `-g`, `symbolichotkeys` and `WindowManager` were byte-identical. `com.apple.dock` differed only in the Dock's own `"mod-count" = 1767` → `1769`. A controlled cycle (read `mod-count`, wait 90 s, launch Avionics, quit, wait 60 s) never changed it, so Avionics did not cause it. A second full snapshot around one more 60-second launch-and-quit cycle was byte-identical for all four domains (same SHA-1 before and after). The "full feature tour" part needs the screen: repeat the snapshot after M2–M5. |
| Only the app process; no launch agent or daemon installed | PASS | While running, `pgrep -fl Avionics` showed only `…/build/Avionics.app/Contents/MacOS/Avionics`. `ls -la ~/Library/LaunchAgents /Library/LaunchAgents /Library/LaunchDaemons` was byte-identical before the first launch and at the end. |
| No event tap; no private frameworks | PASS | `otool -L` lists only `/System/Library/Frameworks/*` public frameworks, `libSystem`, `libobjc` and Swift runtime dylibs; `grep -i PrivateFrameworks` found nothing. `nm -u` and `strings` on the binary: no `CGEventTap*` and no `addGlobalMonitorForEvents`. `grep -rnE 'CGEventTap\|addGlobalMonitorForEvents' Sources` found nothing. The only `NSEvent` monitor is a local one in the switcher panel. In the unified log for the Avionics processes (`/usr/bin/log show --predicate 'process == "Avionics"' --info`, about 1,600 lines), no line mentions an event tap or global monitor. |
| Each feature toggled off alone leaves the other three working | MANUAL | M7. Covered in unit tests: `HotkeyCenter` unregisters a disabled feature's hotkeys (`pressingRunsHandlerOnlyWhenActive`), and each feature's `stop()` tests. |

## Section 9: resources

| Item | Status | Evidence |
|---|---|---|
| Idle CPU under 0.5%, memory under 150 MB | PASS (short run, battery) | `ps -o time=,rss= -p <pid>` every 30 s. With onboarding done and no window, 5 min: CPU time 0.20 s → 0.26 s, so **0.02%**, and RSS 35–44 MB. Final build, first run with onboarding open (Accessibility and Screen Recording polled once a second), 2 min: 0.32 s → 0.35 s, so **0.025%**, and RSS 58 MB. The budget's one hour of use on AC and on battery is still manual: M7. |
| No wake attributed to Avionics with the lid closed for 10 minutes | MANUAL | M7. Design: the only timer (clipboard) stops while the screen is asleep or locked. |
| (Diagnostics counters) | n/a | Diagnostics is a debug-build menu item; the release `.app` does not include it. The timer count is now exposed (`ActiveTimers.count`). |

## Section 9: quit and removal

| Item | Status | Evidence |
|---|---|---|
| After Quit, every Avionics shortcut is inert at once | PASS (registration); MANUAL (keys reach the app) | A helper in a second process registered ⌃⌥⌘Space and ⌃⌥← with `kEventHotKeyExclusive`. While Avionics ran it got `-9878` (taken). One to two seconds after `osascript -e 'tell application id "dev.avionics.Avionics" to quit'` it got `0` (free). Pressing the keys in an app is M7. |
| After Quit, windows stay, pasteboard unchanged, no Avionics window or status item | PASS (pasteboard, process); MANUAL (visual) | `changeCount` was unchanged across Quit, and no Avionics process or window remained (`pgrep`, `CGWindowListCopyWindowInfo`). On macOS 26, status items are drawn by Control Center, so their removal could not be attributed to Avionics from the command line: M7. |
| After the removal steps, the Keychain item is gone and `find ~/Library -iname '*avionics*'` is empty | PASS | The runs created only `~/Library/Application Support/Avionics/` (an empty `Clipboard/` folder; `settings.json` only when a setting changed) and no Keychain item (`security find-generic-password -s dev.avionics.Avionics`: not found). After `security delete-generic-password -s dev.avionics.Avionics` and `rm -rf ~/Library/Application\ Support/Avionics`, the `find` output matched the pre-launch baseline exactly. On this Mac the baseline of the original `*mace*` search was not empty: it had two Python time-zone files named `America/Maceio` and this repository itself, which sits under `~/Library/Application Support/Claude/…`. No `Saved Application State`, cache, HTTP storage, preferences or container entries for `dev.avionics.Avionics` exist. |
| `kill -9` leaves the same state as Quit | PASS | After `kill -9 <pid>`: no process, `changeCount` unchanged, both test combos free again (`0`), launch-agent folders unchanged, and on disk only the same `Application Support/Avionics` contents as after Quit. |

## Spec open points (section 11)

1. **`kEventHotKeyExclusive` and third-party hotkeys.** Measured. Exclusive against exclusive clashes are reported across processes in both directions (`-9878`). A shared (non-exclusive) Carbon registration does not clash with an exclusive one in either order (helper processes, ⌃⌥⌘F12: `0` and `0`). Event-tap or global-monitor hotkeys are invisible to Carbon. Clashes with such apps cannot be detected; the spec now says so.
2. **`fallbacks: "default"` and the beta header.** Not checked: it needs a live API key. M4.
3. **`claude.copyFallback` default.** Decided: stays off (rule C6). There is now exactly one toggle, in Settings > Claude.
4. **App column of the conflict table.** M6.

## Fixed during the check

- **The test suite changed the user's clipboard.** `ProviderTests.copyingMarksTheWriteAsOurOwn` wrote the general pasteboard twice and restored only its plain string. Found when `changeCount` moved from 377 to 379 between runs while Avionics was not running. It now uses a private pasteboard; `changeCount` is unchanged across `scripts/test.sh`.
- **Automation permission polled once a second.** With onboarding or Settings open, `PermissionCenter` called `AEDeterminePermissionToAutomateTarget` for System Events every second: about 260 Apple Event Manager TCC checks in 4 minutes in the unified log. It now polls only Accessibility and Screen Recording. With the final build the log shows `0` `AEDetermine…` lines.
- **Empty `settings.json` on quit.** `SettingsStore.flush()` on termination always wrote the file, even when nothing had changed. It now writes only a pending change.

## Manual checklist

Do these on this Mac with Avionics running, all four features on, and Accessibility granted (onboarding step 2, or System Settings > Privacy & Security > Accessibility). With ad-hoc signing, re-grant Accessibility after every rebuild. Tick each box. Any failure blocks release (spec section 9).

### M1. First run and onboarding

- [ ] With no `~/Library/Application Support/Avionics` folder and no Keychain item, `open build/Avionics.app`. Within 1 s an Avionics icon (a ⌘ in a rounded square) appears in the menu bar, there is no Dock icon and no app menu, and the "Welcome to Avionics" window opens. If the icon is missing, check whether the notch is hiding it (too many menu bar items) or whether it is switched off in System Settings > Menu Bar; the automated run could not see status items, which macOS 26 draws through Control Center.
- [ ] Step through all six steps with Continue, then Back to step 1. Skip works on every step.
- [ ] Step 2 (Accessibility): click Grant, enable Avionics in System Settings. The status dot turns green within 2 s without relaunching.
- [ ] Step 3 (Screen Recording) is marked optional. Step 4 (API key) is skippable. Step 5 lists all 21 shortcuts with no conflict warning. Step 6 (Open at login) is off.
- [ ] Finish. Quit and relaunch: onboarding does not open again. Settings > General > Show Setup Guide reopens it at step 1.
- [ ] With Accessibility turned off again, the status menu shows "Accessibility permission needed…", and it opens onboarding at the Accessibility step.

### M2. Window snapping on real windows

Use a resizable window (TextEdit, Safari) on the built-in display, then on an external display if you have one.

- [ ] ⌃⌥← / → / ↑ / ↓ snap to the left, right, top and bottom half. Pressing ⌃⌥← again cycles the width 1/2 → 2/3 → 1/3.
- [ ] ⌃⌥U / I / J / K snap to the four quarters; ⌃⌥D / F / G to the thirds; ⌃⌥Return fills the visible frame (below the menu bar, above the Dock), not full screen; ⌃⌥C centres without resizing.
- [ ] With two displays, ⌃⌥⌘→ and ⌃⌥⌘← move the window to the next and previous display, keeping its relative position and size.
- [ ] In a native full-screen window, every snap key beeps and does nothing.
- [ ] A window macOS has tiled (drag to a screen edge, or Globe+⌃←) is only moved when you press an Avionics key on it. Dragging a window never triggers Avionics.
- [ ] Without Accessibility, the first snap key opens onboarding's Accessibility step once; later presses only beep.

### M3. Window switcher feel

- [ ] Hold ⌃⌥ and press Tab: the switcher panel appears near the middle of the screen with one row per window (two windows of one app are two rows), the second row selected. More Tabs advance, ⇧Tab goes back. Releasing ⌃⌥ focuses the selected window and raises only that window.
- [ ] Esc while holding ⌃⌥ cancels and leaves focus unchanged. Minimized windows are listed after on-screen ones.
- [ ] It feels instant (no visible lag on press or release), and ⌘Tab still works as before alongside it.

### M4. Claude chat with a real API key

- [ ] Settings > Claude: paste an Anthropic API key and Save. Only "Key saved" is shown; `security find-generic-password -s dev.avionics.Avionics` lists the item (do not print the password).
- [ ] ⌃⌥⌘C opens the chat panel. Send "Write three sentences about the ocean." Text streams in incrementally; Stop works mid-stream; New chat clears it; the model picker switches between Opus and Haiku.
- [ ] Ask "What files did I change today in Documents?" The `search_files` tool runs without asking and the answer lists files.
- [ ] Ask Claude to put text on the clipboard: a confirmation appears first; Cancel leaves the pasteboard unchanged.
- [ ] Without Screen Recording the "Include screenshot" toggle is disabled; with it, a screenshot is attached and described.
- [ ] Open the command bar, type a query with no other match: the last row is "Ask Claude: …". With many matches (type "a"), "Ask Claude" is still the last row. Return opens the chat with the query sent.
- [ ] Remove the key in Settings: "Ask Claude" disappears from the command bar the next time you type, and the chat panel shows the key prompt. Its "Open Settings…" link opens Settings on the Claude tab.
- [ ] Spec open point 2: the first chat request with Opus succeeds with the `anthropic-beta` header and `fallbacks: "default"`. If the API rejects either, remove both (spec 5.2) and record it here.
- [ ] Select text in TextEdit, press ⌃⌥⌘A: the popover offers Explain, Rewrite, Summarize, Fix Grammar, Ask…. Rewrite streams a result; Replace puts it in place; Copy copies it.

### M5. Paste from clipboard history

- [ ] Copy a sentence in TextEdit, an image (⌘⇧⌃4 then a region), and a file in Finder, in that order. ⌃⌥⌘V shows three entries, newest first, with source app icons.
- [ ] Type to search; Esc closes. Check `changeCount` before and after (`osascript -l JavaScript -e 'ObjC.import("AppKit"); $.NSPasteboard.generalPasteboard.changeCount'`): unchanged.
- [ ] Click into TextEdit, ⌃⌥⌘V, choose the sentence, Return: it is pasted, and `changeCount` moved by exactly 1. ⇧Return pastes as plain text; ⌘Return copies without pasting; ⌘P pins; ⌘⌫ deletes.
- [ ] Copy a password from the Passwords app (or 1Password): no entry appears.
- [ ] Quit and relaunch: the history is still there. Clear History (panel or Settings) leaves only pinned items.

### M6. Coexistence with Spotlight, tiling and Writing Tools (spec 9, shortcuts and input)

With Avionics running:

- [ ] ⌘Space opens Spotlight; ⌥⌘Space opens a Finder search window; Spotlight's clipboard history (open Spotlight and switch to its clipboard view) still lists recent copies, including ones made while Avionics runs.
- [ ] ⌘Tab, ⌘⇧Tab and ⌘` behave as before.
- [ ] ⌃← and ⌃→ switch Spaces; ⌃↑ opens Mission Control; ⌃↓ shows app windows.
- [ ] Globe+⌃ with ←, →, ↑, ↓, F, C and R tile, fill, centre and restore; dragging a window to a screen edge tiles it; the green-button tiling menu works.
- [ ] ⌘⇧3, ⌘⇧4 and ⌘⇧5 take screenshots.
- [ ] ⌃⌘Space opens the emoji picker; the Globe key does its configured action. If you add a second input source: ⌃Space and ⌃⌥Space switch sources (remove it afterwards).
- [ ] ⌥Space types a non-breaking space in TextEdit; ⌘⇧V pastes and matches style in Safari and Notes; ⌥Tab behaves as before in Numbers.
- [ ] ⌃Space completion and ⌃Tab tab switching work in VS Code and Terminal; ⌃C, ⌃A, ⌃E, ⌃K reach the shell in Terminal.
- [ ] Writing Tools: right-click selected text in TextEdit or Notes, choose Writing Tools > Proofread (or Rewrite). It appears and works.
- [ ] Dictation (press the dictation key or Globe twice) and the function-row keys (brightness, volume, media) work.
- [ ] Quit Avionics. In Safari, Chrome, Terminal, VS Code, Word and Excel, press each Avionics default shortcut (table in the README): none does anything surprising, so Avionics was not shadowing an app function. Re-check the "Common apps" column of spec 4.2 in those apps (spec open point 4).
- [ ] Raycast: open Raycast Settings > Extensions and look at every assigned hotkey, and the Raycast Hotkey in General. None equals an Avionics default. (Raycast.app was not in /Applications during the automated check, and its hotkeys live in its own database, which was not read.)

### M7. Behaviour and resources over time

- [ ] Each feature switched off alone in Settings > General leaves the other three working, and switching it back on restores its shortcuts and command-bar rows without a relaunch.
- [ ] After one hour of normal use, on battery and on AC: Activity Monitor shows Avionics under 0.5% CPU (5-minute average) and under 150 MB memory.
- [ ] Close the lid for 10 minutes, then run `pmset -g log | grep -i -E 'wake.*Avionics|Avionics.*wake'`: no wake attributed to Avionics.
- [ ] After Quit (menu > Quit Avionics), every Avionics shortcut is inert at once (⌃⌥← reaches the front app), windows stay where they are, and no Avionics window or menu bar icon remains.
- [ ] Launch at login: turn it on in Settings > General, check System Settings > General > Login Items lists Avionics, then turn it off and check it is gone.

### M8. Repeat the automated checks after the tour

After M2 to M5 (skip Toggle Dark Mode), quit Avionics and repeat the `defaults read` comparison for `-g`, `com.apple.dock`, `com.apple.symbolichotkeys` and `com.apple.WindowManager` against a snapshot taken before the tour. Expect them byte-identical. If they differ, check whether only Dock's `mod-count` changed and whether it also changes without Avionics.

```sh
for d in -g com.apple.dock com.apple.symbolichotkeys com.apple.WindowManager; do defaults read $d > "/tmp/before-$d.txt"; done
# ... tour ..., then quit Avionics
for d in -g com.apple.dock com.apple.symbolichotkeys com.apple.WindowManager; do defaults read $d | cmp -s - "/tmp/before-$d.txt" && echo "$d identical" || echo "$d DIFFERS"; done
```
