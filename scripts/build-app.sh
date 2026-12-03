#!/bin/sh
# Builds build/qalm.app from the SwiftPM executable (spec section 8).
#
#   scripts/build-app.sh              build and sign build/qalm.app
#   scripts/build-app.sh --install    also copy it to /Applications (quits a running copy first)
#
# Environment:
#   QALM_SIGN_IDENTITY   code-signing identity name; default "-" (ad-hoc). With ad-hoc signing every
#                        rebuild has a new identity, so macOS drops the Accessibility and Screen
#                        Recording grants. Use a self-signed certificate during development.
#   QALM_VERSION         CFBundleShortVersionString, default 0.1.0
#   QALM_SWIFT_FLAGS     extra flags for `swift build`; default "-Xswiftc -warnings-as-errors". CI's build step
#                        passes the same flags, so this step reuses its release build instead of redoing it.
#   QALM_BUILD           CFBundleVersion, default the git commit count (or 1)
set -eu

INSTALL=0
for arg in "$@"; do
  case "$arg" in
    --install) INSTALL=1 ;;
    -h|--help) sed -n '2,13p' "$0"; exit 0 ;;
    *) echo "Unknown argument: $arg" >&2; exit 2 ;;
  esac
done

cd "$(dirname "$0")/.."
ROOT="$(pwd)"
APP="$ROOT/build/qalm.app"
VERSION="${QALM_VERSION:-0.1.0}"
BUILD="${QALM_BUILD:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"

echo "Building release binary (arm64)..."
# Same flags as the CI build step (.github/workflows/ci.yml): any difference rebuilds every module.
FLAGS="${QALM_SWIFT_FLAGS--Xswiftc -warnings-as-errors}"
# shellcheck disable=SC2086
swift build -c release --arch arm64 $FLAGS
# shellcheck disable=SC2086
BIN="$(swift build -c release --arch arm64 $FLAGS --show-bin-path)/qalm"
[ -x "$BIN" ] || { echo "Build product not found: $BIN" >&2; exit 1; }

echo "Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/qalm"
# Drop local symbols before signing (31.5 MB -> 13.7 MB); signing after keeps the signature valid.
strip -x "$APP/Contents/MacOS/qalm"
[ -f "$ROOT/assets/AppIcon.icns" ] || { echo "Missing assets/AppIcon.icns (run scripts/make-icon.sh)" >&2; exit 1; }
cp "$ROOT/assets/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>dev.qalm.qalm</string>
  <key>CFBundleName</key><string>qalm</string>
  <key>CFBundleDisplayName</key><string>qalm</string>
  <key>CFBundleExecutable</key><string>qalm</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSUIElement</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>qalm sends commands you choose, and steps of Autopilot tasks you start, to Finder, System Events, Notes, Mail, Safari, Music and Spotify.</string>
  <key>NSCalendarsFullAccessUsageDescription</key><string>qalm reads your calendar only when you switch on the calendar activity or run an Autopilot task that needs it.</string>
  <key>NSRemindersFullAccessUsageDescription</key><string>qalm reads and updates your reminders only when you use a reminders feature or run an Autopilot task that needs them.</string>
  <key>NSContactsUsageDescription</key><string>qalm looks up contact names only when a feature or an Autopilot task you start needs them.</string>
  <key>NSBluetoothAlwaysUsageDescription</key><string>qalm shows the battery level and connection state of your Bluetooth devices.</string>
  <key>NSLocationWhenInUseUsageDescription</key><string>qalm needs location permission only to show the name of the Wi-Fi network you are on, and only if you switch that on.</string>
  <key>NSDesktopFolderUsageDescription</key><string>qalm reads or changes files on your Desktop only when you run a command or an Autopilot task that works with them.</string>
  <key>NSDocumentsFolderUsageDescription</key><string>qalm reads or changes files in Documents only when you run a command or an Autopilot task that works with them.</string>
  <key>NSDownloadsFolderUsageDescription</key><string>qalm reads or changes files in Downloads only when you run a command or an Autopilot task that works with them.</string>
</dict>
</plist>
EOF
plutil -lint "$APP/Contents/Info.plist" >/dev/null

echo "Signing (identity: ${QALM_SIGN_IDENTITY:--})"
codesign --force --sign "${QALM_SIGN_IDENTITY:--}" --identifier dev.qalm.qalm "$APP"
codesign --verify --deep --strict "$APP"

echo "Checking isolation rules..."
"$ROOT/scripts/check-isolation.sh"

if [ "$INSTALL" -eq 1 ]; then
  if pgrep -x qalm >/dev/null 2>&1; then
    echo "Quitting running qalm..."
    osascript -e 'tell application id "dev.qalm.qalm" to quit' >/dev/null 2>&1 || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x qalm >/dev/null 2>&1 || break; sleep 0.5; done
  fi
  echo "Installing to /Applications/qalm.app"
  rm -rf /Applications/qalm.app
  cp -R "$APP" /Applications/qalm.app
  echo "/Applications/qalm.app"
else
  echo "$APP"
fi
