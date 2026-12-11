#!/bin/sh
# Tests scripts/install-app.sh against fake folders in a temporary directory. Never touches
# /Applications or the real support folder. Run: scripts/test-install-app.sh
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"
T="$(mktemp -d)"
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
echo "install-app tests passed"
