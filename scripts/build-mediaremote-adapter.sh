#!/bin/sh
# Builds MediaRemoteAdapter.framework from the vendored source in vendor/mediaremote-adapter
# (ungive/mediaremote-adapter, pinned in THIRD_PARTY_NOTICES.md). Never downloads anything and
# never uses a prebuilt binary: the framework is compiled here with the Command Line Tools'
# clang, with the same sources and flags as upstream's CMakeLists.txt (CMake is not required).
#
#   scripts/build-mediaremote-adapter.sh OUT_DIR
#
# Writes OUT_DIR/MediaRemoteAdapter.framework (arm64, unsigned: build-app.sh signs it with the
# app's identity) and OUT_DIR/mediaremote-adapter.pl (the upstream script, unchanged).
#
# The framework is never linked into qalm. At run time the Island starts
#   /usr/bin/perl <bundle>/Contents/Resources/mediaremote-adapter.pl \
#                 <bundle>/Contents/Frameworks/MediaRemoteAdapter.framework stream ...
# (IslandAdapterProcess), after checking the bundle's signature.
set -eu

[ $# -eq 1 ] && [ -n "$1" ] || { echo "usage: $0 OUT_DIR" >&2; exit 2; }
mkdir -p "$1"
OUT="$(cd "$1" && pwd)"
cd "$(dirname "$0")/.."
SRC="$(pwd)/vendor/mediaremote-adapter"
[ -f "$SRC/LICENSE" ] || { echo "Missing $SRC" >&2; exit 1; }
xcrun --find clang >/dev/null 2>&1 || { echo "clang not found: install the Xcode Command Line Tools" >&2; exit 1; }

NAME=MediaRemoteAdapter
FW="$OUT/$NAME.framework"
rm -rf "$FW" "$OUT/mediaremote-adapter.pl"
mkdir -p "$FW/Versions/A/Resources"

# Upstream CMakeLists.txt ADAPTER_SOURCES, in the same order (as "$@": paths may hold spaces).
set --
for f in src/adapter/env.m src/adapter/get.m src/adapter/globals.m src/adapter/keys.m \
         src/adapter/now_playing.m src/adapter/repeat.m src/adapter/seek.m src/adapter/send.m \
         src/adapter/shuffle.m src/adapter/speed.m src/adapter/stream.m src/adapter/commands.m \
         src/adapter/test.m src/private/MediaRemote.m src/utility/Debounce.m src/utility/helpers.m; do
  set -- "$@" "$SRC/$f"
done

# Upstream flags: -fobjc-arc, -fvisibility=default (the perl script looks the entry points up by
# name), Foundation + AppKit + UniformTypeIdentifiers. arm64 only, like the app. The prefix map
# keeps this checkout's absolute path (and user name) out of the binary.
xcrun clang -arch arm64 -mmacosx-version-min=26.0 -dynamiclib -O2 \
  -fobjc-arc -fvisibility=default \
  -ffile-prefix-map="$SRC"=vendor/mediaremote-adapter \
  -I "$SRC/include" -I "$SRC/src" \
  -framework Foundation -framework AppKit -framework UniformTypeIdentifiers \
  -install_name "@rpath/$NAME.framework/Versions/A/$NAME" \
  -current_version 0.9.1 -compatibility_version 0.9.0 \
  -o "$FW/Versions/A/$NAME" "$@"

cat > "$FW/Versions/A/Resources/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>dev.qalm.MediaRemoteAdapter</string>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleExecutable</key><string>$NAME</string>
  <key>CFBundlePackageType</key><string>FMWK</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleShortVersionString</key><string>0.9.1</string>
  <key>CFBundleVersion</key><string>0.9.1</string>
</dict>
</plist>
EOF
plutil -lint "$FW/Versions/A/Resources/Info.plist" >/dev/null
ln -s A "$FW/Versions/Current"
ln -s "Versions/Current/$NAME" "$FW/$NAME"
ln -s Versions/Current/Resources "$FW/Resources"

cp "$SRC/bin/mediaremote-adapter.pl" "$OUT/mediaremote-adapter.pl"
chmod 644 "$OUT/mediaremote-adapter.pl"

# No build path may land in the binary.
if strings "$FW/Versions/A/$NAME" | grep -qF "$SRC"; then
  echo "$NAME contains the build path $SRC" >&2; exit 1
fi
# The perl script calls these entry points by name: fail the build if any is missing.
for symbol in adapter_stream_env adapter_send_env adapter_seek_env; do
  nm -gU "$FW/Versions/A/$NAME" | grep -q " _$symbol\$" \
    || { echo "$NAME is missing the exported symbol $symbol" >&2; exit 1; }
done
echo "$FW"
