## Summary

<!-- What changes, in a sentence or two. The PR title must be a Conventional Commit; it becomes the squash commit subject. See docs/ENGINEERING.md. -->

## Why

<!-- The everyday user job this serves. Link issues or spec sections. -->

## Changes

<!-- Main changes. Note any feature flag, and the parent PR if stacked. -->

## Test plan

<!-- Commands run, manual checks, macOS version. -->

CI run:

## Footprint impact

- Memory:
- Disk:
- CPU:

## Safety and isolation checklist

- [ ] No writes to system or other apps' settings (no `defaults write`, no system preference changes)
- [ ] No event taps or global input monitors (`CGEventTap`, global `NSEvent` monitor)
- [ ] No focus or cursor stealing; no raising, moving or resizing other apps' windows on qalm's own initiative
- [ ] Any new or changed shortcut is conflict-checked (docs/MVP-SPEC.md section 4.3) and rebindable
- [ ] New user-facing surface is behind a default-off flag
- [ ] No secrets committed
- [ ] Independent review done (strongest reviewer for Autopilot policy, credential filter or isolation rules)

## Screenshots

<!-- Required where the UI changed; delete otherwise. -->

<!-- End the PR body with: 🤖 Generated with [Claude Code](https://claude.com/claude-code) -->
