# Engineering practices

How qalm is built. Branch naming and secrets are in [CONTRIBUTING.md](../CONTRIBUTING.md).

## Working in parallel

- One task = one branch = one PR. Give each task a short, self-contained brief: goal, files, known facts and what done looks like (including design doc path, base branch and acceptance tests).
- Keep at most two or three tasks in flight at once, so reviews and merges keep up.
- Run one local Swift build at a time on a machine. Run it at low priority, for example `taskpolicy -b swift build -j 2`, so the Mac stays usable.
- Locally, run only targeted `--filter` tests: no full suites or release builds. CI runs the full suite and is the source of truth.
- After merge, remove the worktree, the branch and `~/Library/Caches/qalm-build-<name>`.

## PR size and shape

- At most 600 changed lines, not counting tests and fixtures. Split anything larger.
- Branch off `main`.
- Stack at most one level deep: base a PR on an open PR only when unavoidable. After the parent is squash-merged, move the child onto `main`:

  ```sh
  git fetch origin
  git rebase --onto origin/main <old-parent-tip>
  ```

## Commits and merging

- Commit messages and PR titles are [Conventional Commits](https://www.conventionalcommits.org/).
- Commit trailer: `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`
- PR bodies end with: `🤖 Generated with [Claude Code](https://claude.com/claude-code)`
- Squash-merge, and only after `build-test` is green.
- Never push to `main`. No auto-merge. No releases.

## Feature flags

New user-facing surfaces ship behind a flag that is off by default (for example `autopilotWebEnabled`) until their acceptance tests pass.

## Builds and tests

The `build-test` job in [.github/workflows/ci.yml](../.github/workflows/ci.yml) runs the full suite on the self-hosted runner `qalm-mac`, selected by the repo variable `CI_RUNS_ON`. GitHub-hosted macOS runners are blocked by billing.

Local build limits are under [Working in parallel](#working-in-parallel).

- Each worktree has its own build folder, `~/Library/Caches/qalm-build-<name>`, set with `QALM_SCRATCH`:

  ```sh
  QALM_SCRATCH=~/Library/Caches/qalm-build-<name> scripts/test.sh --filter FuzzyMatcherTests
  ```

- Always set `QALM_SCRATCH`: when it is unset, `scripts/test.sh` falls back to `~/Library/Caches/qalm-build`. Pass that folder as `--scratch-path` to any direct `swift build` or `swift test`.
- Never create a per-worktree `.build`. `scripts/build-app.sh` is a release build into `.build`, so leave it to CI.
- CI sets `QALM_SCRATCH` for the whole job to the workspace `.build` (on self-hosted PR runs a link to that branch's own cache, `~/.qalm-ci/spm/<branch-slug>`), and `scripts/test.sh` refuses to run under CI without it, so the runner never uses a local session's folder. Run CI manually with `clean: true` for a clean final pre-merge run.
- While CI runs, keep the Mac on AC power with the lid open. Sleep drops the runner.

## Two products

The repo builds two apps from the same libraries. Every module stays in the repo, built and tested by CI, whichever app ships.

| | Full app | Island-only app |
|---|---|---|
| SwiftPM product | `qalm` (`Sources/qalm`) | `qalm-island` (`Sources/qalm-island`) |
| Links | every module | only QalmCore, QalmIsland, QalmSensors and QalmTime |
| Bundle | `scripts/build-app.sh` → `build/qalm.app` | `scripts/build-app.sh --island-only` → `build/island/qalm.app` |
| Entitlements | `scripts/qalm.entitlements` | `scripts/qalm-island.entitlements` (Apple events and calendars only) |
| Info.plist usage strings | every feature's | Apple events (Music, Spotify), calendars, audio capture (waveform) |

- **What Island-only runs.** The Island in its `.islandOnly` configuration (no menu bar readout, no pill under the system pop-up, only music and timers under Activities), over a `LiveSensorHub` with the `.island` profile (only the probes for `IslandSensorNeeds.metrics`, no background history). QalmTime runs for the calendar activity and timers, and Core's notices. The Events switch (`time.calendarActivity`) is the only calendar control: turning it on also turns the Island's calendar kind on (`IslandFeature.follow`). No hotkeys, command bar, onboarding or other features. Its Settings window has Island, Events and General, and no reset or remove-all-data, because the settings folder also holds the full app's data.
- **Same identity.** Both bundles use the name `qalm`, the executable `Contents/MacOS/qalm` and, by default, the bundle id `dev.qalm.qalm` with the same signing identity. Installing one over the other keeps the login item and the privacy grants. Only one can be installed at a time.
- **Shared settings.** Both read and write `~/Library/Application Support/qalm/settings.json`. The store keeps every key it does not know, so switching apps loses nothing. Both run `LaunchMigrations` first, so whichever opens first sets the same first-launch markers. Island-only ignores `feature.island.enabled`, `feature.time.enabled` and `feature.sensors.enabled` (it always runs them). A metric pinned from Telemetry that is not an Island metric shows as the default glyph there, and is kept for the full app.
- **Review builds.** `QALM_BUNDLE_ID=dev.qalm.island.review scripts/build-app.sh --island-only` signs a bundle with another id, so it never shares grants or the login item with the installed app. `--install` refuses any id but `dev.qalm.qalm`. Under any id other than `dev.qalm.qalm` (or none), the Island-only app never uses the owner's settings folder: it uses `QALM_SETTINGS_DIR` when set and not blank, else `~/Library/Application Support/<bundle id>` (`SettingsLocation` in QalmCore). Under `dev.qalm.qalm` the override is ignored.
- **Footprint.** `scripts/measure-footprint.sh` reads both bundles (it never builds or launches anything) and prints executable size, bundle size and linked frameworks, and fails if the Island-only executable has symbols of a module it must not link. CI runs it and uploads the table. Runtime memory and CPU are checked on the device ([RELEASE-CHECK.md](RELEASE-CHECK.md#island-only-app)).
- **Isolation.** `scripts/check-isolation.sh` fails if `Sources/qalm-island` imports anything but those four modules and Apple's SDK modules.
- **Installing** either app is an owner or coordinator step: `scripts/build-app.sh [--island-only] --install`. Back up `~/Library/Application Support/qalm` first.

## Review

- Every PR gets an independent review before merge: the `/code-review` skill or a fresh reviewer agent.
- Safety-relevant code (Autopilot policy, the credential filter, isolation rules) gets the strongest reviewer.

## Product rules

- Solve real everyday jobs. No flash for its own sake.
- Leave seams for the future, with versioned formats.
- Use as little memory, disk and CPU as possible. Budgets are asserted by tests.
- Never interfere with macOS: no event taps or global input monitors, no stealing focus or the cursor, no writes to system settings.

The full isolation rules are in [AUTOPILOT-V3-PRD.md](AUTOPILOT-V3-PRD.md): standing rules (section 0.2) and isolation rules (section 4.2). Resource budgets are in section 11.3. [scripts/check-isolation.sh](../scripts/check-isolation.sh) enforces the rules that can be checked from source; `scripts/test.sh` runs it first. Passing the script does not prove the rest, so reviewers check them too.
