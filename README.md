# qalm

> **This project has been stopped.** Development ended on December 16, 2026. The code, open pull requests and docs stay here for reference only. There will be no further updates, fixes or support.

[![CI](https://github.com/abhay-kumar-2501/qalm/actions/workflows/ci.yml/badge.svg)](https://github.com/abhay-kumar-2501/qalm/actions/workflows/ci.yml)

qalm is a native menu bar companion for macOS 26 and later. You press one key and tell your Mac what you need; it finds it, answers it, or does it in the background, and shows you what it did. See [`docs/PRODUCT.md`](docs/PRODUCT.md) for the product brief.

What it includes today:

- **Dynamic Island** around the notch: live notices for volume, brightness, charging, battery and more.
- **Command bar** to launch apps, find files, run quick commands and ask Claude, using your own Anthropic API key.
- **Clipboard history** you can search, filter and paste from.
- **Keep awake**, **timers** and focus sessions.
- **Window tools**: snapping and a window switcher.
- **Instruments**: telemetry, sensors and a trackpad scale.
- **Autopilot** (early): background tasks with a small set of native tools.

This is an early build, made for developers for now. qalm adds to macOS and replaces nothing: it changes a system setting (such as dark mode, volume or brightness) only when you ask it to, and Cmd-Tab, Cmd-Space, Mission Control and macOS window tiling work as before. Each feature has its own switch.

## Requirements

- macOS 26 or later on Apple silicon (the package manifest still declares macOS 15 and is due to be raised; the app bundle already requires 26).
- An Anthropic API key, only if you want the Claude features.
- To build from source: Swift 6.2 with the Command Line Tools. Xcode is not needed.

## Install

1. Download `qalm.app.zip` from the [latest release](https://github.com/abhay-kumar-2501/qalm/releases/latest) and unzip it.
2. Move `qalm.app` to `/Applications`.
3. Open it. qalm is not notarized by Apple, so macOS blocks the first launch. To allow it, either:
   - right-click `qalm.app` and choose **Open**, then click **Open** again; or
   - open **System Settings > Privacy & Security**, scroll to the message about qalm and click **Open Anyway**.

You only need to do this once. On first launch an onboarding window explains the permissions, offers to save an API key and lists your shortcuts. Every step can be skipped, and you can reopen it from Settings > General > Show Setup Guide.

## Build from source

```sh
scripts/make-signing-identity.sh  # once: creates the local "qalm Local Signing" identity (optional)
scripts/build-app.sh              # builds and signs build/qalm.app
scripts/build-app.sh --install    # also copies it to /Applications (quits a running copy first)
open build/qalm.app
```

The app is always signed with the hardened runtime and the entitlements in `scripts/qalm.entitlements`. `scripts/build-app.sh` signs with the "qalm Local Signing" identity when your keychain has it, and ad hoc otherwise. With ad-hoc signing, every rebuild looks like a new app to macOS, so it asks again for Accessibility, Screen Recording and Automation, and the Keychain asks again for the API key. Run `scripts/make-signing-identity.sh` once to keep permissions across rebuilds (macOS may ask for your login password). To sign with another identity, such as a Developer ID, set `QALM_SIGN_IDENTITY="Identity Name"`.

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
| ⌃⌥C | Center the window |
| ⌃⌥P | Autopilot task panel |
| ⌃⌥D | Telemetry dashboard |
| ⌃⌥S | Trackpad scale |

Other actions (quarters, thirds, moving a window to another display, text from screen, color picker, snippets, Claude chat on its own, and more) have no default key. Run them from the command bar or bind them in Settings > Shortcuts. If a terminal or Emacs-style editor needs ⌃⌥ keys for itself, add it to the excluded apps list in the same tab; qalm releases all its shortcuts while that app is in front.

A shortcut that cannot be registered is shown in the menu bar menu ("Shortcut conflicts") and in Settings. qalm never picks a substitute by itself.

## Permissions

Every permission is optional. qalm asks only when you first use a feature that needs it.

| Permission | Needed for | Without it |
|---|---|---|
| Accessibility | Window snapping, window switcher, pasting from clipboard history or Claude, reading and replacing selected text | Those actions do nothing; the menu shows "Accessibility permission needed" |
| Screen Recording | Sending a screenshot to Claude | The screenshot toggle is disabled |
| Automation (asked on first use) | Dark mode (System Events), Empty Trash (Finder), Claude's note tool (Notes), and Autopilot steps in Mail, Safari, Music and Spotify | That one action reports the missing permission |
| Calendars, Reminders, Contacts | Calendar activity, reminders features and contact names, only when you switch them on or run an Autopilot task that needs them | Those features stay off |
| Bluetooth | Battery level and connection state of your Bluetooth devices | No device battery in the Island |
| Location | Showing the name of your Wi-Fi network (macOS ties this to location), only if you switch it on | No Wi-Fi name |
| Audio capture | Measuring how loud the playing music is, to draw the Island waveform, only if you switch it on. It never records, stores or sends audio | No live waveform |
| Desktop, Documents, Downloads folders | Commands or Autopilot tasks that work with files there | Those commands report the missing access |

Grant them in System Settings > Privacy & Security. The status in qalm's onboarding and Settings updates within a couple of seconds, without a relaunch. macOS may ask you to reopen qalm after you allow Screen Recording.

Launch at login is off by default. Turn it on in Settings > General; it then appears in System Settings > General > Login Items.

## Privacy

- Your data stays on your Mac. Clipboard history, settings and task logs are stored locally (see Data below).
- Claude features need your own Anthropic API key. Enter it in Settings > Claude; it goes straight into your login Keychain and is never shown again, logged or written to a file.
- qalm has no analytics, crash reporting or telemetry service, and it does not send usage data to its author or anyone else. (The "telemetry" instruments show your Mac's own sensor readings on screen only.)
- The only network requests in the code are: Anthropic's API (`api.anthropic.com`) when you use a Claude feature or check your key, and the European Central Bank's public exchange-rate file, only if you opt in to currency conversion in the command bar. That request carries none of your data. Anything you send to Claude is handled under Anthropic's terms.

## Data

| Location | Contents |
|---|---|
| `qalm.app` | The app (recommended in `/Applications`) |
| Login Keychain, service `dev.qalm.qalm`, account `anthropic-api-key` | The API key |
| `~/Library/Application Support/qalm/` | `settings.json` (and `settings.corrupt.json` or `settings.corrupt-*.json` backups if it was ever unreadable), `live-queries.json`, `currency-rates.json`, `snippets.json`, `window-layouts.json` (and `window-layouts.json.corrupt` if it was ever unreadable), `automations.json`, `automation-log.json`, `sensors-quarantine.json`, `Clipboard/`, `Scripts/` (your own scripts), `Autopilot/` (task logs and `grants.json`) |
| Temporary folder | `qalm-clipboard/` (files dragged out of clipboard history) and short-lived `qalm-shortcut-*.txt` files, deleted after use |

Apart from the files you ask it to change, qalm writes nowhere else: no caches, nothing in other apps' folders. The one exception is Mic Mute: while qalm has a microphone muted by turning its gain down, it keeps the gain to restore in `UserDefaults`, and removes it on unmute.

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

## License

MIT. See [`LICENSE`](LICENSE).
