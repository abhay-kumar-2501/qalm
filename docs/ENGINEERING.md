# Engineering practices

How qalm is built. Branch naming and secrets are in [CONTRIBUTING.md](../CONTRIBUTING.md).

## One PR, one session

- Each PR or sub-phase is built in its own fresh Claude Code session, started with a self-contained brief:
  - goal
  - design doc path
  - base branch
  - acceptance tests
- The session ends when its PR is open and green.
- A coordinator session only plans, reviews and merges. This keeps its context small and its usage low.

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

CI is the source of truth. The `build-test` job in [.github/workflows/ci.yml](../.github/workflows/ci.yml) runs the full suite on the self-hosted runner `qalm-mac`, selected by the repo variable `CI_RUNS_ON`. GitHub-hosted macOS runners are blocked by billing.

Locally:

- Run only targeted tests, at background priority:

  ```sh
  taskpolicy -b scripts/test.sh --filter FuzzyMatcherTests
  ```

- All builds share one build folder, `~/Library/Caches/qalm-build`. `scripts/test.sh` uses it by default (`QALM_SCRATCH` overrides it). Pass `--scratch-path ~/Library/Caches/qalm-build` to any direct `swift build` or `swift test`.
- Never create a per-worktree `.build`. `scripts/build-app.sh` still builds into `.build`, so leave it to CI; if you need the app locally, delete `.build` afterwards.
- CI's Test step sets `QALM_SCRATCH: .build`, so the runner does not share the local build folder.
- Run the full suite locally only when no CI job is running (`pgrep -f Runner.Worker` prints nothing).
- Remove a worktree once its branch is pushed.
- While CI runs, keep the Mac on AC power with the lid open. Sleep drops the runner.

## Review

- Every PR gets an independent review before merge: the `/code-review` skill or a fresh reviewer agent.
- Safety-relevant code (Autopilot policy, the credential filter, isolation rules) gets the strongest reviewer.

## Product rules

- Solve real everyday jobs. No flash for its own sake.
- Leave seams for the future, with versioned formats.
- Use as little memory, disk and CPU as possible. Budgets are asserted by tests.
- Never interfere with macOS: no event taps or global input monitors, no stealing focus or the cursor, no writes to system settings.

The full isolation rules are in [AUTOPILOT-V3-PRD.md](AUTOPILOT-V3-PRD.md): standing rules (section 0.2) and isolation rules (section 4.2). Resource budgets are in section 11.3. [scripts/check-isolation.sh](../scripts/check-isolation.sh) enforces the rules that can be checked from source; `scripts/test.sh` runs it first. Passing the script does not prove the rest, so reviewers check them too.
