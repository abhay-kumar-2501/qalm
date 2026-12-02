#!/bin/sh
# Runs `swift test` on a Command Line Tools-only Mac.
#
# The Command Line Tools ship Swift Testing as Testing.framework in
# $DEVELOPER_DIR/Library/Developer/Frameworks, but SwiftPM only adds that folder with -I,
# so `import Testing` fails and the test bundle cannot load the framework, and the Foundation cross-import overlay (_Testing_Foundation)
# ships without a module. This adds the framework search path and rpath and turns cross-import
# overlays off. With Xcode selected, it is plain `swift test`. Extra arguments pass through,
# e.g. `scripts/test.sh --filter FuzzyMatcherTests`. QALM_SCRATCH, when set, is passed as
# `--scratch-path` (a build folder shared between worktrees).
set -eu
# Isolation rules first (spec section 13); a violation stops the run before swift test.
"$(dirname "$0")/check-isolation.sh"
DEV_DIR="$(xcode-select -p 2>/dev/null || echo /Library/Developer/CommandLineTools)"
FRAMEWORKS="$DEV_DIR/Library/Developer/Frameworks"
case "$DEV_DIR" in
  *.app/Contents/Developer*) ;; # full Xcode (e.g. CI): plain swift test, no workaround
  *CommandLineTools*)
    if [ -d "$FRAMEWORKS/Testing.framework" ]; then
      exec swift test ${QALM_SCRATCH:+--scratch-path "$QALM_SCRATCH"} \
        -Xswiftc -F -Xswiftc "$FRAMEWORKS" \
        -Xswiftc -Xfrontend -Xswiftc -disable-cross-import-overlays \
        -Xlinker -rpath -Xlinker "$FRAMEWORKS" \
        "$@"
    fi
    ;;
esac
exec swift test ${QALM_SCRATCH:+--scratch-path "$QALM_SCRATCH"} "$@"
