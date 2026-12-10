#!/bin/sh
# Runs `swift test` on a Command Line Tools-only Mac.
#
# The Command Line Tools ship Swift Testing as Testing.framework in
# $DEVELOPER_DIR/Library/Developer/Frameworks, but SwiftPM only adds that folder with -I,
# so `import Testing` fails and the test bundle cannot load the framework, and the Foundation cross-import overlay (_Testing_Foundation)
# ships without a module. This adds the framework search path and rpath and turns cross-import
# overlays off. With Xcode selected, it is plain `swift test`. Extra arguments pass through,
# e.g. `scripts/test.sh --filter FuzzyMatcherTests`. The build folder, passed as `--scratch-path`,
# is QALM_SCRATCH, default ~/Library/Caches/qalm-build, so no worktree gets its own .build. Sessions
# set their own ~/Library/Caches/qalm-build-<name> (docs/ENGINEERING.md). Under CI (the CI variable is
# set) QALM_SCRATCH is required and may not point into ~/Library/Caches/qalm-build*: CI must never build
# in, or pick up objects from, a local session's folder.
set -eu
# Tests run on the user's own Mac: no test window is ever drawn on the real screen (QalmCore's
# Headless). The test runners are detected anyway; this makes it explicit for any other runner.
export QALM_HEADLESS=1
if [ -n "${CI:-}" ]; then
  if [ -z "${QALM_SCRATCH:-}" ]; then
    echo "error: CI is set but QALM_SCRATCH is not; refusing the developer default ~/Library/Caches/qalm-build." >&2
    echo "error: set QALM_SCRATCH to a folder inside the CI workspace (ci.yml sets it for the whole job)." >&2
    exit 2
  fi
  # Resolve links (CI's .build is a link to a per-branch cache) before checking where it really is.
  RESOLVED="$(cd "$QALM_SCRATCH" 2>/dev/null && pwd -P || printf '%s' "$QALM_SCRATCH")"
  HOME_RESOLVED="$(cd "$HOME" 2>/dev/null && pwd -P || printf '%s' "$HOME")"
  for p in "$QALM_SCRATCH" "$RESOLVED"; do
    case "$p" in
      "$HOME"/Library/Caches/qalm-build*|"$HOME_RESOLVED"/Library/Caches/qalm-build*)
        echo "error: CI is set and QALM_SCRATCH ($QALM_SCRATCH -> $RESOLVED) is a local session's build folder." >&2
        exit 2 ;;
    esac
  done
fi
QALM_SCRATCH="${QALM_SCRATCH:-$HOME/Library/Caches/qalm-build}"
# Isolation rules first (spec section 13); a violation stops the run before swift test.
"$(dirname "$0")/check-isolation.sh"
DEV_DIR="$(xcode-select -p 2>/dev/null || echo /Library/Developer/CommandLineTools)"
FRAMEWORKS="$DEV_DIR/Library/Developer/Frameworks"
case "$DEV_DIR" in
  *.app/Contents/Developer*) ;; # full Xcode (e.g. CI): plain swift test, no workaround
  *CommandLineTools*)
    if [ -d "$FRAMEWORKS/Testing.framework" ]; then
      exec swift test --scratch-path "$QALM_SCRATCH" \
        -Xswiftc -F -Xswiftc "$FRAMEWORKS" \
        -Xswiftc -Xfrontend -Xswiftc -disable-cross-import-overlays \
        -Xlinker -rpath -Xlinker "$FRAMEWORKS" \
        "$@"
    fi
    ;;
esac
exec swift test --scratch-path "$QALM_SCRATCH" "$@"
