#!/bin/sh
# Builds build/qalm.app from the SwiftPM executable (spec section 8).
#
#   scripts/build-app.sh              build and sign build/qalm.app (hardened runtime, scripts/qalm.entitlements)
#   scripts/build-app.sh --install    also copy it to /Applications (quits a running copy first)
#
# Environment:
#   QALM_SIGN_IDENTITY   code-signing identity (name or SHA-1). If unset, the self-signed identity
#                        "qalm Local Signing" is used when `security find-identity` lists it (create it
#                        once with scripts/make-signing-identity.sh); otherwise "-" (ad-hoc). With ad-hoc signing
#                        every rebuild has a new identity, so macOS drops the TCC grants (Accessibility,
#                        Screen Recording, Automation...) and Keychain "Always Allow" on each rebuild.
#   QALM_VERSION         CFBundleShortVersionString, default 0.1.0
#   QALM_SWIFT_FLAGS     extra flags for `swift build`; default "-Xswiftc -warnings-as-errors". CI's build step
#                        passes the same flags, so this step reuses its release build instead of redoing it.
#   QALM_BUILD           CFBundleVersion, default the git commit count (or 1)
set -eu

INSTALL=0
for arg in "$@"; do
  case "$arg" in
    --install) INSTALL=1 ;;
    -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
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
# The Island's Now Playing helper (any app's track, cover and buttons): built from the vendored
# source (never a prebuilt binary), signed below with the app's identity before the app itself.
echo "Building the Now Playing helper (vendor/mediaremote-adapter)"
mkdir -p "$APP/Contents/Frameworks"
"$ROOT/scripts/build-mediaremote-adapter.sh" "$APP/Contents/Frameworks" >/dev/null
mv "$APP/Contents/Frameworks/mediaremote-adapter.pl" "$APP/Contents/Resources/mediaremote-adapter.pl"
cp "$ROOT/THIRD_PARTY_NOTICES.md" "$APP/Contents/Resources/THIRD_PARTY_NOTICES.md"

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
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSUIElement</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>qalm sends commands you choose, and steps of Autopilot tasks you start, to Finder, System Events, Notes, Mail, Safari, Music and Spotify. It also asks Music or Spotify which song is playing, to show its title and cover in the Island.</string>
  <key>NSCalendarsFullAccessUsageDescription</key><string>qalm reads your calendar only when you switch on the calendar activity or run an Autopilot task that needs it.</string>
  <key>NSRemindersFullAccessUsageDescription</key><string>qalm reads and updates your reminders only when you use a reminders feature or run an Autopilot task that needs them.</string>
  <key>NSContactsUsageDescription</key><string>qalm looks up contact names only when a feature or an Autopilot task you start needs them.</string>
  <key>NSAudioCaptureUsageDescription</key><string>qalm measures only how loud the playing music is, on this Mac, to draw the Island's live waveform, and only if you switch that on. It never records, stores or sends audio.</string>
  <key>NSBluetoothAlwaysUsageDescription</key><string>qalm shows the battery level and connection state of your Bluetooth devices.</string>
  <key>NSLocationWhenInUseUsageDescription</key><string>qalm needs location permission only to show the name of the Wi-Fi network you are on, and only if you switch that on.</string>
  <key>NSDesktopFolderUsageDescription</key><string>qalm reads or changes files on your Desktop only when you run a command or an Autopilot task that works with them.</string>
  <key>NSDocumentsFolderUsageDescription</key><string>qalm reads or changes files in Documents only when you run a command or an Autopilot task that works with them.</string>
  <key>NSDownloadsFolderUsageDescription</key><string>qalm reads or changes files in Downloads only when you run a command or an Autopilot task that works with them.</string>
</dict>
</plist>
EOF
plutil -lint "$APP/Contents/Info.plist" >/dev/null

LOCAL_IDENTITY_NAME="qalm Local Signing"
if [ -n "${QALM_SIGN_IDENTITY:-}" ]; then
  IDENTITY="$QALM_SIGN_IDENTITY"; IDENTITY_SOURCE="QALM_SIGN_IDENTITY"
else
  # No -v: an untrusted self-signed certificate is not "valid" for policy purposes, but codesign
  # can still sign with it. Use its SHA-1 so a duplicate name cannot make codesign ambiguous.
  LOCAL_HASH="$(security find-identity -p codesigning 2>/dev/null \
    | awk -v name="\"$LOCAL_IDENTITY_NAME\"" 'index($0, name) { print $2; exit }')"
  if [ -n "$LOCAL_HASH" ]; then
    IDENTITY="$LOCAL_HASH"; IDENTITY_SOURCE="keychain identity \"$LOCAL_IDENTITY_NAME\""
  else
    IDENTITY="-"; IDENTITY_SOURCE="ad-hoc"
    echo "warning: no \"$LOCAL_IDENTITY_NAME\" code-signing identity in the keychain; signing ad hoc," >&2
    echo "warning: so macOS resets qalm's TCC grants and Keychain \"Always Allow\" on every rebuild." >&2
    echo "warning: run scripts/make-signing-identity.sh once to keep permissions across rebuilds." >&2
  fi
fi
ENTITLEMENTS="$ROOT/scripts/qalm.entitlements"
plutil -lint "$ENTITLEMENTS" >/dev/null
# Only a Developer ID identity gets a secure timestamp (needed for notarization). Ad-hoc signatures
# cannot carry one, and local identities skip it so builds work offline.
TIMESTAMP="--timestamp=none"
case "$IDENTITY" in
  -) ;;
  "Developer ID Application"*) TIMESTAMP="--timestamp" ;;
  *) security find-identity -p codesigning 2>/dev/null | grep -F "$IDENTITY" \
       | grep -q '"Developer ID Application' && TIMESTAMP="--timestamp" ;;
esac
echo "Signing (identity: $IDENTITY [$IDENTITY_SOURCE], hardened runtime)"
# Nested code first, never --deep: the helper framework gets the app's identity, so the app can
# require the same certificate before it lets perl load it (IslandAdapterPaths.verifySignatures).
codesign --force --sign "$IDENTITY" --identifier dev.qalm.MediaRemoteAdapter \
  --options runtime "$TIMESTAMP" "$APP/Contents/Frameworks/MediaRemoteAdapter.framework"
codesign --force --sign "$IDENTITY" --identifier dev.qalm.qalm \
  --options runtime --entitlements "$ENTITLEMENTS" "$TIMESTAMP" "$APP"
codesign --verify --deep --strict "$APP"
codesign --verify --strict "$APP/Contents/Frameworks/MediaRemoteAdapter.framework"
[ -f "$APP/Contents/Resources/mediaremote-adapter.pl" ] \
  || { echo "Missing the Now Playing helper script" >&2; exit 1; }

# The hardened runtime blocks DYLD_INSERT_LIBRARIES and debugger attach, so no other process can
# borrow qalm's TCC grants or Keychain access. Fail the build if either protection is missing.
SIGN_INFO="$(codesign -dv "$APP" 2>&1)"
echo "$SIGN_INFO" | grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]+\([^)]*runtime' \
  || { echo "Signature lacks the hardened runtime flag:" >&2; echo "$SIGN_INFO" >&2; exit 1; }
SIGNED_ENTITLEMENTS="$(codesign -d --entitlements - --xml "$APP" 2>/dev/null)"
for forbidden in com.apple.security.get-task-allow \
                 com.apple.security.cs.allow-dyld-environment-variables \
                 com.apple.security.cs.disable-library-validation; do
  if echo "$SIGNED_ENTITLEMENTS" | grep -q "$forbidden"; then
    echo "Signature carries forbidden entitlement $forbidden" >&2; exit 1
  fi
done
echo "$SIGNED_ENTITLEMENTS" | grep -q com.apple.security.automation.apple-events \
  || { echo "Signature is missing the entitlements from $ENTITLEMENTS" >&2; exit 1; }

echo "Checking isolation rules..."
"$ROOT/scripts/check-isolation.sh"

if [ "$INSTALL" -eq 1 ]; then
  # Match the installed copy by its executable path, so other processes named qalm (a build in
  # another folder, a test run) are neither waited for nor quit.
  INSTALLED_BIN="/Applications/qalm.app/Contents/MacOS/qalm"
  if pgrep -f "$INSTALLED_BIN" >/dev/null 2>&1; then
    echo "Quitting running qalm..."
    osascript -e 'tell application id "dev.qalm.qalm" to quit' >/dev/null 2>&1 || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -f "$INSTALLED_BIN" >/dev/null 2>&1 || break; sleep 0.5; done
    if pgrep -f "$INSTALLED_BIN" >/dev/null 2>&1; then
      echo "error: qalm is still running, so /Applications/qalm.app was not replaced." >&2
      echo "error: quit qalm from its menu bar icon, then run this again. The new build is at $APP." >&2
      exit 1
    fi
  fi
  echo "Installing to /Applications/qalm.app"
  rm -rf /Applications/qalm.app
  cp -R "$APP" /Applications/qalm.app
  echo "/Applications/qalm.app"
else
  echo "$APP"
fi
