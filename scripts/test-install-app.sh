#!/bin/sh
# Tests scripts/install-app.sh against fake folders in a temporary directory. Never touches
# /Applications or the real support folder. Run: scripts/test-install-app.sh
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"
# A space in the path: every variable in the script must be quoted.
T="$(mktemp -d "${TMPDIR:-/tmp}/qalm install test.XXXXXX")"
trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }

mkdir -p "$T/apps" "$T/support" "$T/new.app/Contents" "$T/bin"
echo new > "$T/new.app/Contents/version"
echo settings > "$T/support/settings.json"
export QALM_INSTALL_DIR="$T/apps" QALM_SUPPORT_DIR="$T/support" QALM_BACKUP_DIR="$T/backups"

# 1. First install, no old app: installed, backed up, path printed.
OUT="$("$HERE/install-app.sh" "$T/new.app")"
[ "$(cat "$T/apps/qalm.app/Contents/version")" = new ] || fail "app not installed"
echo "$OUT" | grep -q "Backed up .* to $T/backups/qalm-support-" || fail "backup path not printed: $OUT"
[ "$(cat "$T"/backups/qalm-support-*/settings.json)" = settings ] || fail "settings not backed up"

# 2. Replace an existing app: the new one wins, nothing is left behind.
mkdir -p "$T/apps/qalm.app/Contents"; echo old > "$T/apps/qalm.app/Contents/version"
"$HERE/install-app.sh" "$T/new.app" >/dev/null
[ "$(cat "$T/apps/qalm.app/Contents/version")" = new ] || fail "app not replaced"
[ "$(ls -A "$T/apps")" = qalm.app ] || fail "temporary copies left behind: $(ls -A "$T/apps")"

# 3. A failed copy leaves the old app in place.
echo old > "$T/apps/qalm.app/Contents/version"
printf '#!/bin/sh\nexit 1\n' > "$T/bin/cp"; chmod +x "$T/bin/cp"
# The shim fails only the app copy (the backup was made by the first runs, with the real cp).
mv "$T/support" "$T/support.gone"
if PATH="$T/bin:$PATH" "$HERE/install-app.sh" "$T/new.app" >/dev/null 2>&1; then fail "a failed copy reported success"; fi
[ "$(cat "$T/apps/qalm.app/Contents/version")" = old ] || fail "old app lost after a failed copy"
[ "$(ls -A "$T/apps")" = qalm.app ] || fail "temporary copies left after a failed copy"

# 4. A failed backup installs nothing.
mv "$T/support.gone" "$T/support"
if PATH="$T/bin:$PATH" "$HERE/install-app.sh" "$T/new.app" >/dev/null 2>&1; then fail "a failed backup reported success"; fi
[ "$(cat "$T/apps/qalm.app/Contents/version")" = old ] || fail "app replaced after a failed backup"
# 5. The swap fails: the second move (new app into place) fails, the old app comes back.
mv "$T/support.gone" "$T/support" 2>/dev/null || true
REALMV="$(command -v mv)"
printf '#!/bin/sh\ncase "$1" in *.qalm.app.new.*) exit 1 ;; esac\nexec "%s" "$@"\n' "$REALMV" > "$T/bin/mv"
chmod +x "$T/bin/mv"; rm -f "$T/bin/cp"
if PATH="$T/bin:$PATH" "$HERE/install-app.sh" "$T/new.app" >/dev/null 2>&1; then fail "a failed swap reported success"; fi
[ "$(cat "$T/apps/qalm.app/Contents/version")" = old ] || fail "old app not restored after a failed swap"
[ "$(ls -A "$T/apps")" = qalm.app ] || fail "temporary copies left after a failed swap: $(ls -A "$T/apps")"

# 6. Every move after the first fails (so the old app cannot even be put back): the trap must keep
# the only copy, never delete it.
printf '#!/bin/sh\nn=0; [ -f "%s/count" ] && n=$(cat "%s/count")\necho $((n + 1)) > "%s/count"\n[ "$n" -ge 1 ] && exit 1\nexec "%s" "$@"\n' "$T" "$T" "$T" "$REALMV" > "$T/bin/mv"
rm -f "$T/count"
if PATH="$T/bin:$PATH" "$HERE/install-app.sh" "$T/new.app" >/dev/null 2>&1; then fail "a double failure reported success"; fi
KEPT="$(ls -d "$T"/apps/.qalm.app.old.* 2>/dev/null | head -1)"
[ -n "$KEPT" ] && [ "$(cat "$KEPT/Contents/version")" = old ] || fail "the only copy of the old app was deleted"
echo "install-app tests passed"
