#!/bin/sh
# Builds assets/AppIcon.icns from the brand masters (docs/BRAND.md section 7).
#
#   scripts/make-icon.sh
#
# Renders with assets/icon/render-icon.swift (CoreGraphics, needs only the Command Line Tools) at each
# exact pixel size: the simplified variant for the 16 and 32 px slots, the full icon from 64 px up.
# qlmanage/sips are not used: they do not give a faithful transparent render of the SVG masters.
set -eu

cd "$(dirname "$0")/.."
ROOT="$(pwd)"
OUT="$ROOT/build/icon"
SET="$OUT/AppIcon.iconset"
ICNS="$ROOT/assets/AppIcon.icns"

mkdir -p "$OUT"
swiftc -O "$ROOT/assets/icon/render-icon.swift" -o "$OUT/render-icon"
rm -rf "$SET"
mkdir -p "$SET"

render() { # name pixels
  if [ "$2" -le 32 ]; then variant=small; else variant=full; fi
  "$OUT/render-icon" "$variant" "$2" "$SET/$1.png"
}
render icon_16x16 16
render icon_16x16@2x 32
render icon_32x32 32
render icon_32x32@2x 64
render icon_128x128 128
render icon_128x128@2x 256
render icon_256x256 256
render icon_256x256@2x 512
render icon_512x512 512
render icon_512x512@2x 1024

iconutil -c icns "$SET" -o "$ICNS"
echo "$ICNS"
