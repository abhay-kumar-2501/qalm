#!/bin/sh
# Builds build/qalm.app from the SwiftPM executable (spec section 8).
#
#   scripts/build-app.sh              build and sign build/qalm.app (hardened runtime, scripts/qalm.entitlements),
#                                     with the sandboxed inference service embedded at
#                                     Contents/XPCServices/QalmInference.xpc (scripts/qalm-inference.entitlements)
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
    -h|--help) sed -n '2,18p' "$0"; exit 0 ;;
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
BIN_DIR="$(swift build -c release --arch arm64 $FLAGS --show-bin-path)"
BIN="$BIN_DIR/qalm"
[ -x "$BIN" ] || { echo "Build product not found: $BIN" >&2; exit 1; }
SVC_BIN="$BIN_DIR/qalm-inference"
LLAMA_SRC="$BIN_DIR/llama.framework"
[ -x "$SVC_BIN" ] || { echo "Build product not found: $SVC_BIN" >&2; exit 1; }
[ -d "$LLAMA_SRC" ] || { echo "llama.framework not found next to the build products: $LLAMA_SRC" >&2; exit 1; }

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

# On-device inference service (ONDEVICE-AGENT-PRD 4.9). llama.framework lives inside the service
# only: the qalm binary never links llama (checked after signing).
XPC="$APP/Contents/XPCServices/QalmInference.xpc"
LLAMA_FW="$XPC/Contents/Frameworks/llama.framework"
echo "Embedding the inference service: $XPC"
mkdir -p "$XPC/Contents/MacOS" "$XPC/Contents/Frameworks"
cp "$SVC_BIN" "$XPC/Contents/MacOS/qalm-inference"
strip -x "$XPC/Contents/MacOS/qalm-inference"
ditto "$LLAMA_SRC" "$LLAMA_FW"
# arm64 only and no local symbols (28 MB -> about 13 MB); headers and module map are build-time only.
LLAMA_BIN="$LLAMA_FW/Versions/A/llama"
[ -f "$LLAMA_BIN" ] || { echo "Unexpected llama.framework layout (no Versions/A/llama)" >&2; exit 1; }
if [ "$(lipo -archs "$LLAMA_BIN")" != "arm64" ]; then
  lipo "$LLAMA_BIN" -thin arm64 -output "$LLAMA_BIN.arm64"
  mv "$LLAMA_BIN.arm64" "$LLAMA_BIN"
fi
strip -x "$LLAMA_BIN"
rm -rf "$LLAMA_FW/Headers" "$LLAMA_FW/Modules" "$LLAMA_FW/Versions/A/Headers" "$LLAMA_FW/Versions/A/Modules"

cat > "$XPC/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>dev.qalm.qalm.inference</string>
  <key>CFBundleName</key><string>QalmInference</string>
  <key>CFBundleExecutable</key><string>qalm-inference</string>
  <key>CFBundlePackageType</key><string>XPC!</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>XPCService</key><dict><key>ServiceType</key><string>Application</string></dict>
</dict>
</plist>
EOF
plutil -lint "$XPC/Contents/Info.plist" >/dev/null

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

# Sign inside-out: llama.framework, then the service, then the app (whose seal covers both).
#
# Hardened runtime on the service and its framework (OD0 spike, gotcha G1): under the hardened
# runtime, library validation makes dyld refuse a framework whose Team ID differs from the
# process's. Ad-hoc and self-signed ("qalm Local Signing") signatures have no Team ID, so the
# service would die at launch. Without a Team ID both are therefore signed WITHOUT the runtime. The
# App Sandbox, which is what confines the service (no network, no files beyond the passed handle),
# does not need it. Developer ID path: the identity carries a Team ID, so framework, service and
# app all get --options runtime and the same Team ID, library validation passes, and notarization
# accepts the bundle (docs/RELEASE-CHECK.md). Never cs.disable-library-validation (PRD 7.3).
SVC_ENTITLEMENTS="$ROOT/scripts/qalm-inference.entitlements"
plutil -lint "$SVC_ENTITLEMENTS" >/dev/null
# The Team ID is read from a real signature (codesign -dv TeamIdentifier=), not guessed from the
# identity's name: sign a scratch copy of the service binary and look.
TEAM_PROBE="$(mktemp -d)/team-probe"
cp "$XPC/Contents/MacOS/qalm-inference" "$TEAM_PROBE"
codesign --force --sign "$IDENTITY" --timestamp=none "$TEAM_PROBE" >/dev/null 2>&1 \
  || { echo "Cannot sign with identity $IDENTITY" >&2; exit 1; }
TEAM_ID="$(codesign -dv "$TEAM_PROBE" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
rm -rf "$(dirname "$TEAM_PROBE")"
SVC_RUNTIME=""
SVC_RUNTIME_NOTE="no hardened runtime: the identity has no Team ID"
case "$TEAM_ID" in
  ""|"not set") TEAM_ID="" ;;
  *) SVC_RUNTIME="--options runtime"; SVC_RUNTIME_NOTE="hardened runtime: Team ID $TEAM_ID" ;;
esac
echo "Signing the inference service ($SVC_RUNTIME_NOTE)"
# shellcheck disable=SC2086
codesign --force --sign "$IDENTITY" $SVC_RUNTIME "$TIMESTAMP" "$LLAMA_FW"
# shellcheck disable=SC2086
codesign --force --sign "$IDENTITY" --identifier dev.qalm.qalm.inference $SVC_RUNTIME \
  --entitlements "$SVC_ENTITLEMENTS" "$TIMESTAMP" "$XPC"

echo "Signing (identity: $IDENTITY [$IDENTITY_SOURCE], hardened runtime)"
codesign --force --sign "$IDENTITY" --identifier dev.qalm.qalm \
  --options runtime --entitlements "$ENTITLEMENTS" "$TIMESTAMP" "$APP"
codesign --verify --deep --strict "$APP"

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

# The inference service (PRD 4.9, 4.10). Its entitlements must be EXACTLY {app-sandbox: true}: no
# network, file, Apple-event, get-task-allow or cs.* key. Compared as normalised JSON.
SVC_ENT_FILE="$(mktemp)"
codesign -d --entitlements - --xml "$XPC" > "$SVC_ENT_FILE" 2>/dev/null || true
SVC_ENT_JSON="$(plutil -convert json -o - "$SVC_ENT_FILE" 2>/dev/null || echo unreadable)"
rm -f "$SVC_ENT_FILE"
[ "$SVC_ENT_JSON" = '{"com.apple.security.app-sandbox":true}' ] \
  || { echo "Inference service entitlements must be exactly {app-sandbox: true}, got: $SVC_ENT_JSON" >&2; exit 1; }
if [ -n "$SVC_RUNTIME" ]; then
  codesign -dv "$XPC" 2>&1 | grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]+\([^)]*runtime' \
    || { echo "Inference service lacks the hardened runtime under a Team ID identity" >&2; exit 1; }
fi
# Framework, service and app carry the same Team ID (or none), or library validation fails.
for signed in "$LLAMA_FW" "$XPC" "$APP"; do
  SIGNED_TEAM="$(codesign -dv "$signed" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
  [ "$SIGNED_TEAM" = "not set" ] && SIGNED_TEAM=""
  [ "$SIGNED_TEAM" = "$TEAM_ID" ] \
    || { echo "$signed has Team ID '$SIGNED_TEAM', expected '$TEAM_ID'" >&2; exit 1; }
done
# The app never links llama.
if otool -L "$APP/Contents/MacOS/qalm" | grep -qi llama; then
  echo "The qalm app binary links llama; only the inference service may" >&2; exit 1
fi
# No socket, resolver or Network.framework symbols, and no networking library, in the service or
# llama.framework. ADVISORY: a binary can reach these indirectly (dlsym, a system framework), so
# the control is the sandbox entitlement check above; this catches accidental direct use early.
for bin in "$XPC/Contents/MacOS/qalm-inference" "$LLAMA_BIN"; do
  NET_SYMBOLS="$(nm -u "$bin" | grep -E '^_(socket|connect|connectx|sendto|sendmsg|getaddrinfo|gethostbyname|gethostbyname2)$|^_nw_|^_CFSocket|^_CFStreamCreatePairWithSocket' || true)"
  [ -z "$NET_SYMBOLS" ] || { echo "$bin imports network symbols:" >&2; echo "$NET_SYMBOLS" >&2; exit 1; }
  if otool -L "$bin" | grep -Eq 'CFNetwork\.framework|/Network\.framework|libcurl'; then
    echo "$bin links a networking library:" >&2; otool -L "$bin" >&2; exit 1
  fi
done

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
