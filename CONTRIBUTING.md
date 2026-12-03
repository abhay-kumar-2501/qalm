# Contributing

How PRs are sized, built, tested, reviewed and merged is in [docs/ENGINEERING.md](docs/ENGINEERING.md).

## Workflow

- Never push to `main`. Every change goes through a pull request with green CI.
- Branch from `main` using a prefix: `feat/`, `fix/`, `chore/`, `docs/`, `refactor/`, `test/`, for example `fix/snap-cycle-order`.
- Make small, focused commits. Each commit builds and passes tests on its own.
- Write commit messages and PR titles as [Conventional Commits](https://www.conventionalcommits.org/): `type(scope): summary`, for example `feat(windows): add centre-third snap`. Types match the branch prefixes (plus `ci`, `build`, `perf` when they fit).
- PRs are squash-merged, and the PR title becomes the commit subject on `main`. Keep the title in Conventional Commit form.
- Branches are deleted after merge.

## Before you open a PR

```sh
# Targeted tests only, in this session's build folder, run through the build lock.
QALM_SCRATCH=~/Library/Caches/qalm-build-<name> scripts/test.sh --filter <SuiteName>
```

CI runs the full suite, a release build with warnings as errors and `scripts/build-app.sh`; see [docs/ENGINEERING.md](docs/ENGINEERING.md#builds-and-tests). Tests must not touch the real Keychain, the user's pasteboard or system settings; use fakes. A test that truly cannot run on a headless runner gets an explicit runtime skip when the `CI` environment variable is set. Do not delete tests to get green.

## Secrets

Never commit secrets: API keys, tokens, certificates, signing identities or `.env` files. The Anthropic API key lives only in the login Keychain. If a secret is committed by mistake, revoke it first, then remove it from history.

## Coexistence rules

qalm adds to macOS and replaces nothing. The rules are in [docs/MVP-SPEC.md, section 1](docs/MVP-SPEC.md#1-coexistence-with-macos) and override every feature requirement. In short:

- Never take a macOS system shortcut or a common app shortcut; every new shortcut passes the clash check and is rebindable.
- Add to built-in features; never replace or disable them.
- No background changes to system state or other apps' preferences.
- Public APIs only.
- No key interception: no `CGEventTap`, no global `NSEvent` monitor.
- The pasteboard is the user's: read-only monitoring, written only on explicit user action.
- Small footprint, independent per-feature switches, clean removal.
- Fail visibly: report conflicts, missing permissions and failed actions in the menu and Settings.
