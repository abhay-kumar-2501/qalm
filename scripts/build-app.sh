#!/bin/sh
# Builds build/Avionics.app from the SwiftPM executable (spec section 8).
#
#   scripts/build-app.sh              build and sign build/Avionics.app
#   scripts/build-app.sh --install    also copy it to /Applications (quits a running copy first)
#
# Environment:
#   AVIONICS_SIGN_IDENTITY   code-signing identity name; default "-" (ad-hoc). With ad-hoc signing every
#                        rebuild has a new identity, so macOS drops the Accessibility and Screen
#                        Recording grants. Use a self-signed certificate during development.
#   AVIONICS_VERSION         CFBundleShortVersionString, default 0.1.0
#   AVIONICS_BUILD           CFBundleVersion, default the git commit count (or 1)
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
APP="$ROOT/build/Avionics.app"
VERSION="${AVIONICS_VERSION:-0.1.0}"
BUILD="${AVIONICS_BUILD:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"

echo "Building release binary (arm64)..."
swift build -c release --arch arm64
BIN="$(swift build -c release --arch arm64 --show-bin-path)/Avionics"
[ -x "$BIN" ] || { echo "Build product not found: $BIN" >&2; exit 1; }

echo "Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Avionics"

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>dev.avionics.Avionics</string>
  <key>CFBundleName</key><string>Avionics</string>
  <key>CFBundleDisplayName</key><string>Avionics</string>
  <key>CFBundleExecutable</key><string>Avionics</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSUIElement</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>Avionics sends commands you choose, and steps of Autopilot tasks you start, to Finder, System Events, Notes, Mail, Safari, Music and Spotify.</string>
  <key>NSCalendarsFullAccessUsageDescription</key><string>Avionics reads your calendar only when you switch on the calendar activity or run an Autopilot task that needs it.</string>
  <key>NSRemindersFullAccessUsageDescription</key><string>Avionics reads and updates your reminders only when you use a reminders feature or run an Autopilot task that needs them.</string>
  <key>NSContactsUsageDescription</key><string>Avionics looks up contact names only when a feature or an Autopilot task you start needs them.</string>
  <key>NSBluetoothAlwaysUsageDescription</key><string>Avionics shows the battery level and connection state of your Bluetooth devices.</string>
  <key>NSLocationWhenInUseUsageDescription</key><string>Avionics needs location permission only to show the name of the Wi-Fi network you are on, and only if you switch that on.</string>
  <key>NSDesktopFolderUsageDescription</key><string>Avionics reads or changes files on your Desktop only when you run a command or an Autopilot task that works with them.</string>
  <key>NSDocumentsFolderUsageDescription</key><string>Avionics reads or changes files in Documents only when you run a command or an Autopilot task that works with them.</string>
  <key>NSDownloadsFolderUsageDescription</key><string>Avionics reads or changes files in Downloads only when you run a command or an Autopilot task that works with them.</string>
</dict>
</plist>
EOF
plutil -lint "$APP/Contents/Info.plist" >/dev/null

echo "Signing (identity: ${AVIONICS_SIGN_IDENTITY:--})"
codesign --force --sign "${AVIONICS_SIGN_IDENTITY:--}" --identifier dev.avionics.Avionics "$APP"
codesign --verify --deep --strict "$APP"

echo "Checking isolation rules..."
"$ROOT/scripts/check-isolation.sh"

if [ "$INSTALL" -eq 1 ]; then
  if pgrep -x Avionics >/dev/null 2>&1; then
    echo "Quitting running Avionics..."
    osascript -e 'tell application id "dev.avionics.Avionics" to quit' >/dev/null 2>&1 || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x Avionics >/dev/null 2>&1 || break; sleep 0.5; done
  fi
  echo "Installing to /Applications/Avionics.app"
  rm -rf /Applications/Avionics.app
  cp -R "$APP" /Applications/Avionics.app
  echo "/Applications/Avionics.app"
else
  echo "$APP"
fi
