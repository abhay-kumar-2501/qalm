# Engineering practices

How qalm is built. Branch naming and secrets are in [CONTRIBUTING.md](../CONTRIBUTING.md).

## Session workflow

- Sessions form a hierarchy:
  - The coordinator, `qalm 0`, plans, reviews and runs the merge queue and roadmap. It writes no feature code.
  - Leads, `qalm 1` and `qalm 2`, plan, brief, review and merge their area.
  - Workers are named `qalm <lead>.<n> · <task> (<item>)`.
- One task = one session = one branch = one PR.
- Each new task gets a fresh session with a short, self-contained brief: goal, files, known facts and what done looks like (including design doc path, base branch and acceptance tests).
- Searches, reviews and checks go to subagents, not sessions.
- Small review and CI fixes stay in the PR's session.
- Each lead has at most 2-3 active workers.
- Run one local Swift build at a time, machine-wide. Every session builds through a shared lock script, which runs the build under `taskpolicy -b` with `-j 2`.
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

Local build limits are under [Session workflow](#session-workflow).

- Each session has its own build folder, `~/Library/Caches/qalm-build-<name>`, set with `QALM_SCRATCH`. Run this through the build lock:

  ```sh
  QALM_SCRATCH=~/Library/Caches/qalm-build-<name> scripts/test.sh --filter FuzzyMatcherTests
  ```

- Always set `QALM_SCRATCH`: when it is unset, `scripts/test.sh` falls back to `~/Library/Caches/qalm-build`. Pass the session's folder as `--scratch-path` to any direct `swift build` or `swift test`.
- Never create a per-worktree `.build`. `scripts/build-app.sh` is a release build into `.build`, so leave it to CI.
- CI sets `QALM_SCRATCH` for the whole job to the workspace `.build` (on self-hosted PR runs a link to that branch's own cache, `~/.qalm-ci/spm/<branch-slug>`), and `scripts/test.sh` refuses to run under CI without it, so the runner never uses a local session's folder. Run CI manually with `clean: true` for a clean final pre-merge run.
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
