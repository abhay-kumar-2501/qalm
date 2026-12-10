#!/bin/sh
# Static footprint of the two products (docs/ENGINEERING.md, "Two products"). Reads built bundles
# only: it never builds, launches, opens or installs an app. Runtime memory and CPU are an
# on-device check (docs/RELEASE-CHECK.md).
#
#   scripts/measure-footprint.sh [--full APP] [--island APP] [--out FILE]
#
# Defaults: build/qalm.app (scripts/build-app.sh) and build/island/qalm.app (--island-only). For each
# it prints the executable's size (already stripped by build-app.sh), the whole bundle's size, and
# the frameworks and libraries the executable links (otool -L), as a Markdown table, then the
# frameworks only the full app links. A missing bundle is reported as such and skipped.
#
# Exit 1 if the Island-only executable contains Swift symbols of a module it must not link (every
# Sources/ module except QalmCore, QalmCoreObjC, QalmIsland, QalmSensors, QalmTime and itself).
set -eu

cd "$(dirname "$0")/.."
FULL="build/qalm.app"
ISLAND="build/island/qalm.app"
OUTFILE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --full) FULL="$2"; shift ;;
    --island) ISLAND="$2"; shift ;;
    --out) OUTFILE="$2"; shift ;;
    -h|--help) awk 'NR > 1 && !/^#/ { exit } NR > 1' "$0"; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done

TMP="$(mktemp -d)"
trap 'rm -rf "${TMP:?}"' EXIT INT TERM

mb() { awk -v b="$1" 'BEGIN { printf "%.1f MB", b / 1000000 }'; }

# links <executable>: one linked library per line, by name (Foundation, libswiftCore...), sorted.
links() {
  otool -L "$1" | tail -n +2 | awk '{ print $1 }' \
    | sed -E 's|.*/([^/]+)\.framework/.*|\1|; s|.*/(lib[^/]+)\.dylib$|\1|' | sort -u
}

row() { # row <label> <bundle> <links-file>
  label="$1"; app="$2"; out="$3"
  bin="$app/Contents/MacOS/qalm"
  if [ ! -x "$bin" ]; then
    printf '| %s | not built | not built | - | - |\n' "$label"
    : > "$out"
    return
  fi
  bytes="$(stat -f%z "$bin")"
  bundle_kb="$(du -sk "$app" | awk '{ print $1 }')"
  links "$bin" > "$out"
  frameworks="$(grep -vc '^lib' "$out" || true)"
  libs="$(grep -c '^lib' "$out" || true)"
  printf '| %s | %s | %s | %s | %s |\n' "$label" "$(mb "$bytes")" "$(mb $((bundle_kb * 1024)))" "$frameworks" "$libs"
  echo "$bytes" > "$out.bytes"
}

{
  echo "| Variant | Executable | Bundle | Frameworks linked | Libraries linked |"
  echo "|---|---:|---:|---:|---:|"
  row "Full (qalm)" "$FULL" "$TMP/full"
  row "Island-only (qalm-island)" "$ISLAND" "$TMP/island"
  if [ -f "$TMP/full.bytes" ] && [ -f "$TMP/island.bytes" ]; then
    echo
    awk -v f="$(cat "$TMP/full.bytes")" -v i="$(cat "$TMP/island.bytes")" \
      'BEGIN { printf "Island-only executable: %.0f%% of the full one (%.1f MB smaller).\n", 100 * i / f, (f - i) / 1000000 }'
    only="$(comm -23 "$TMP/full" "$TMP/island" | tr '\n' ' ')"
    echo "Linked by the full app only: ${only:-none}"
    extra="$(comm -13 "$TMP/full" "$TMP/island" | tr '\n' ' ')"
    [ -z "$extra" ] || echo "Linked by the Island-only app only: $extra"
  fi
} > "$TMP/report"
cat "$TMP/report"
[ -z "$OUTFILE" ] || cp "$TMP/report" "$OUTFILE"

# Link proof: no Swift symbol of an excluded module in the Island-only executable. strip -x keeps
# global symbols, so a linked module's mangled prefix ($s<length><Module>) would show.
rc=0
if [ -x "$ISLAND/Contents/MacOS/qalm" ]; then
  nm -gU "$ISLAND/Contents/MacOS/qalm" 2>/dev/null > "$TMP/symbols" || true
  for dir in Sources/*/; do
    module="$(basename "$dir" | tr '-' '_')"
    case "$module" in QalmCore|QalmCoreObjC|QalmIsland|QalmSensors|QalmTime|qalm_island) continue ;; esac
    if grep -q "\$s${#module}${module}" "$TMP/symbols"; then
      echo "error: the Island-only executable contains symbols of $module" >&2
      rc=1
    fi
  done
  [ "$rc" -ne 0 ] || echo "Link check: the Island-only executable has no symbols of the modules it must not link."
fi
exit $rc
