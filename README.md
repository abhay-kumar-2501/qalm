# qalm

[![CI](https://github.com/abhay-kumar-2501/qalm/actions/workflows/ci.yml/badge.svg)](https://github.com/abhay-kumar-2501/qalm/actions/workflows/ci.yml)

qalm is a macOS menu bar app where you press one key and tell your Mac what you need; it finds it, answers it, or does it in the background, and shows you what it did. See [`docs/PRODUCT.md`](docs/PRODUCT.md) for the product brief: the three bars, the everyday jobs and the standing rules.

This is an early build, made for developers for now. Today it ships a command bar, Claude chat and actions on selected text, clipboard history, window snapping and a window switcher, plus early background tasks (Autopilot) with a small set of native tools. It also includes an instruments suite (telemetry, sensors, readout). It adds to macOS and replaces nothing: it changes no system setting, and ⌘Tab, ⌘Space, Mission Control and macOS window tiling work as before. Each feature has its own switch.

Requires macOS 26 or later on Apple silicon (the package manifest still declares macOS 15 and is due to be raised). Swift 6.2 with the Command Line Tools is enough to build it; Xcode is not needed.

## Install

```sh
scripts/make-signing-identity.sh  # once: creates the local "qalm Local Signing" identity (optional)
scripts/build-app.sh              # builds and signs build/qalm.app
scripts/build-app.sh --install    # also copies it to /Applications (quits a running copy first)
open build/qalm.app
```

The app is always signed with the hardened runtime and the entitlements in `scripts/qalm.entitlements`. `scripts/build-app.sh` signs with the "qalm Local Signing" identity when your keychain has it, and ad hoc otherwise. With ad-hoc signing, every rebuild looks like a new app to macOS, so it asks again for Accessibility, Screen Recording and Automation, and the Keychain asks again for the API key. Run `scripts/make-signing-identity.sh` once to keep permissions across rebuilds (macOS may ask for your login password). To sign with another identity, such as a Developer ID, set `QALM_SIGN_IDENTITY="Identity Name"`.

On first launch an onboarding window explains the permissions, offers to save an API key and lists your shortcuts. Every step can be skipped, and you can reopen it from Settings > General > Show Setup Guide.

Run the tests with `scripts/test.sh`, not plain `swift test` (see `docs/MVP-SPEC.md`, section 12.1).

## Shortcuts

All of them can be changed in Settings > Shortcuts. qalm refuses a combination macOS or another qalm shortcut already uses, and tells you why.

| Shortcut | Action |
|---|---|
| ⌃⌥Space | Command bar |
| ⌃⌥V | Clipboard history |
| ⌃⌥A | Claude: actions on selected text, or chat when nothing is selected |
| ⌃⌥Tab / ⌃⌥⇧Tab | Window switcher, forward and backward |
| ⌃⌥← → ↑ ↓ | Snap to left, right, top, bottom half (left and right cycle 1/2, 2/3, 1/3 on repeat) |
| ⌃⌥Return | Maximize to the visible frame |
| ⌃⌥C | Centre the window |
| ⌃⌥P | Autopilot task panel |
| ⌃⌥D | Telemetry dashboard |
| ⌃⌥S | Trackpad scale |

Other actions (quarters, thirds, moving a window to another display, text from screen, colour picker, snippets, Claude chat on its own, and more) have no default key. Run them from the command bar or bind them in Settings > Shortcuts. If a terminal or Emacs-style editor needs ⌃⌥ keys for itself, add it to the excluded apps list in the same tab; qalm releases all its shortcuts while that app is in front.

A shortcut that cannot be registered is shown in the menu bar menu ("Shortcut conflicts") and in Settings. qalm never picks a substitute by itself.

## Permissions

| Permission | Needed for | Without it |
|---|---|---|
| Accessibility | Window snapping, window switcher, pasting from clipboard history or Claude, reading and replacing selected text | Those actions do nothing; the menu shows "Accessibility permission needed" |
| Screen Recording (optional) | Sending a screenshot to Claude | The screenshot toggle is disabled |
| Automation (asked on first use) | Dark mode (System Events), Empty Trash (Finder), Claude's note tool (Notes) | That one action reports the missing permission |

Grant them in System Settings > Privacy & Security. The status in qalm' onboarding and Settings updates within a couple of seconds, without a relaunch. macOS may ask you to reopen qalm after you allow Screen Recording.

Claude needs an Anthropic API key. Enter it in Settings > Claude; it goes straight into your login Keychain and is never shown again, logged or written to a file. qalm sends nothing over the network except when you use a Claude feature.

Launch at login is off by default. Turn it on in Settings > General; it then appears in System Settings > General > Login Items.

## Data

| Location | Contents |
|---|---|
| `qalm.app` | The app (recommended in `/Applications`) |
| Login Keychain, service `dev.qalm.qalm`, account `anthropic-api-key` | The API key |
| `~/Library/Application Support/qalm/` | `settings.json`, `live-queries.json`, `Clipboard/` |

qalm writes nowhere else: no `UserDefaults`, no caches, nothing in other apps' folders.

## Complete removal

1. Quit qalm from its menu bar icon, and turn off "Open qalm at login" in Settings > General first (or remove it in System Settings > General > Login Items).
2. Delete `qalm.app` (for example `/Applications/qalm.app`).
3. Delete the Keychain item:
   ```sh
   security delete-generic-password -s dev.qalm.qalm
   ```
4. Delete the data folder:
   ```sh
   rm -rf "$HOME/Library/Application Support/qalm"
   ```
5. Optional: privacy entries for Accessibility and Screen Recording stay listed in System Settings until you remove them there. They grant nothing once the app is gone. To clear them:
   ```sh
   tccutil reset All dev.qalm.qalm
   ```

Afterwards `find ~/Library -iname '*qalm*'` should return nothing.
