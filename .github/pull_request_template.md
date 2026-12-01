## Summary

<!-- What changes, in a sentence or two. The PR title must be a Conventional Commit; it becomes the squash commit subject. -->

## Why

<!-- The problem or goal. Link issues or spec sections. -->

## How tested

<!-- Commands run, manual checks, macOS version. -->

- [ ] `scripts/test.sh`
- [ ] `scripts/build-app.sh` and manual check where relevant

## Coexistence checklist (docs/MVP-SPEC.md section 1)

- [ ] No writes to system or other apps' settings (no `defaults write`, no system preference changes)
- [ ] No event taps or global key monitors (`CGEventTap`, global `NSEvent` monitor)
- [ ] Any new or changed shortcut is conflict-checked (spec section 4.3) and rebindable
- [ ] No secrets committed
- [ ] Not applicable (no behaviour change)

## Screenshots

<!-- Required where the UI changed; delete otherwise. -->
