#!/bin/sh
# Installs a built qalm.app (usage: scripts/install-app.sh <path to qalm.app>), called by
# `scripts/build-app.sh --install`.
#
#   1. Backs up the support folder (settings and history) to a dated folder and prints its path.
#   2. Quits the installed copy if it is running.
#   3. Copies the app to a temporary name next to the installed one, then renames it into place,
#      so a failed copy never leaves the Mac without an app.
#
# Environment (defaults are the real locations; tests point them at a temporary folder):
#   QALM_INSTALL_DIR   where qalm.app is installed, default /Applications
#   QALM_SUPPORT_DIR   the folder to back up, default ~/Library/Application Support/qalm. The full and
#                      the Island-only app both use it (SettingsLocation), so there is only one.
#   QALM_BACKUP_DIR    where dated backups go, default ~/Library/Backups/qalm
set -eu

SRC="${1:-}"
[ -d "$SRC" ] || { echo "usage: $0 <path to qalm.app>" >&2; exit 2; }
DEST_DIR="${QALM_INSTALL_DIR:-/Applications}"
SUPPORT_DIR="${QALM_SUPPORT_DIR:-$HOME/Library/Application Support/qalm}"
BACKUP_DIR="${QALM_BACKUP_DIR:-$HOME/Library/Backups/qalm}"
FINAL="$DEST_DIR/qalm.app"
STAGED="$DEST_DIR/.qalm.app.new.$$"
PREVIOUS="$DEST_DIR/.qalm.app.old.$$"

# On any exit, including an interrupt between the two moves: if the installed app is missing, the
# set-aside copy goes back, and it is deleted only once the installed app exists.
cleanup() {
  rm -rf "$STAGED"
  if [ ! -e "$FINAL" ] && [ -e "$PREVIOUS" ]; then
    mv "$PREVIOUS" "$FINAL" || echo "error: the previous app is kept at $PREVIOUS" >&2
  fi
  if [ -e "$FINAL" ]; then rm -rf "$PREVIOUS"; fi
}
trap cleanup EXIT
trap 'exit 130' INT TERM

# 1. Backup.
if [ -d "$SUPPORT_DIR" ]; then
  STAMP="$(date +%Y%m%d-%H%M%S)"
  BACKUP="$BACKUP_DIR/qalm-support-$STAMP"
  [ ! -e "$BACKUP" ] || BACKUP="$BACKUP-$$"
  mkdir -p "$BACKUP_DIR"
  cp -R "$SUPPORT_DIR" "$BACKUP" || { echo "error: could not back up $SUPPORT_DIR; nothing was installed." >&2; exit 1; }
  echo "Backed up $SUPPORT_DIR to $BACKUP"
else
  echo "No support folder at $SUPPORT_DIR; nothing to back up."
fi

# 2. Quit a running copy. Match it by its executable path, so other processes named qalm
# (a build in another folder, a test run) are neither waited for nor quit.
INSTALLED_BIN="$FINAL/Contents/MacOS/qalm"
if pgrep -f "$INSTALLED_BIN" >/dev/null 2>&1; then
  echo "Quitting running qalm..."
  osascript -e 'tell application id "dev.qalm.qalm" to quit' >/dev/null 2>&1 || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -f "$INSTALLED_BIN" >/dev/null 2>&1 || break; sleep 0.5; done
  if pgrep -f "$INSTALLED_BIN" >/dev/null 2>&1; then
    echo "error: qalm is still running, so $FINAL was not replaced." >&2
    echo "error: quit qalm from its menu bar icon, then run this again. The new build is at $SRC." >&2
    exit 1
  fi
fi

# 3. Copy under a temporary name, then swap it in. The old app is set aside, not deleted, until
# the new one is in place; if the swap fails it goes back.
echo "Installing to $FINAL"
cp -R "$SRC" "$STAGED" || { echo "error: the copy failed; $FINAL was not touched." >&2; exit 1; }
if [ -e "$FINAL" ]; then
  mv "$FINAL" "$PREVIOUS"
  if ! mv "$STAGED" "$FINAL"; then
    mv "$PREVIOUS" "$FINAL" || true
    echo "error: could not move the new app into place; the old one was restored." >&2
    exit 1
  fi
else
  mv "$STAGED" "$FINAL"
fi
echo "$FINAL"
