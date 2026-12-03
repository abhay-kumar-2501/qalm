#!/bin/sh
# Renders every registered UI surface to PNG, offscreen, with no app launch, no Xcode and no
# permissions (docs/UI-REDESIGN-PRD.md section 10). Needs a logged-in GUI session (WindowServer);
# over plain SSH or on CI the render suites cannot draw.
#
#   scripts/render.sh                 redesign renders into docs/screenshots/redesign/<theme>/...
#   scripts/render.sh --baseline      also today's surfaces into docs/screenshots/redesign/baseline/
#                                     (the P0 "before" set; replaces that folder unless
#                                     QALM_RENDER_ONLY is set)
#   scripts/render.sh --out DIR       write somewhere else (default docs/screenshots/redesign)
#   scripts/render.sh -- ARGS         extra arguments passed to scripts/test.sh / swift test
#
# Optional filters (comma-separated): QALM_RENDER_ONLY=commandbar,claude (surface ids, see
# Sources/QalmRenderKit/SurfaceID.swift), QALM_RENDER_THEMES=ion, QALM_RENDER_VARIANTS=dark,light
# (dark, light, increase-contrast, reduce-transparency). QALM_RENDER_DEFAULT_THEME picks the theme
# for single-theme renders (default ion). QALM_SCRATCH shares a build folder, as in test.sh.
# QALM_TEST_RUNNER replaces scripts/test.sh with another executable taking the same arguments
# (for example a wrapper that takes a machine-wide build lock).
#
# How it works:
#   1. Render pass: QALM_RENDER_DIR=<out> scripts/test.sh --filter 'Renders|RenderCompleteness'.
#      Every `*Renders` suite draws through QalmRenderKit (`Render.png`, `Render.baseline`) and
#      skips when QALM_RENDER_DIR is unset, so a plain scripts/test.sh run (and CI) stays fast.
#      Each target's RenderCompletenessTests writes the files its registration list must produce
#      into a temporary manifest folder (QALM_RENDER_MANIFEST).
#   2. Finish pass: scripts/test.sh --filter RenderFinish compares the output folder with that
#      manifest (and, with --baseline, checks one baseline PNG per non-Autopilot surface). A
#      file missing, or older than this run's start (QALM_RENDER_STARTED), fails the run. It
#      then writes <out>/index.html, the contact sheet (plain HTML, no scripts).
#
# Each PNG is opaque, 2x, under 300 KB, and asserted non-blank by the kit itself (the view must
# change the canvas compared with backdrop and frame alone). Adding a render: see Sources/QalmRenderKit/Render.swift.
set -eu
CALLER="$PWD"
SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

OUT=""
BASELINE=0
while [ $# -gt 0 ]; do
  case "$1" in
    --baseline) BASELINE=1 ;;
    --out) [ $# -ge 2 ] || { echo "--out needs a directory" >&2; exit 2; }; OUT="$2"; shift ;;
    --) shift; break ;;
    -h|--help) awk 'NR > 1 && /^#/ { print; next } NR > 1 { exit }' "$SELF"; exit 0 ;;
    *) echo "Unknown argument: $1 (pass test arguments after --)" >&2; exit 2 ;;
  esac
  shift
done
# --out and QALM_TEST_RUNNER are relative to the caller's folder; everything else to the repo.
case "$OUT" in "") OUT="$ROOT/docs/screenshots/redesign" ;; /*) ;; *) OUT="$CALLER/$OUT" ;; esac
case "${QALM_TEST_RUNNER:-}" in ""|/*) ;; */*) QALM_TEST_RUNNER="$CALLER/$QALM_TEST_RUNNER" ;; esac
cd "$ROOT"

RUNNER="${QALM_TEST_RUNNER:-scripts/test.sh}"
MANIFEST="$(mktemp -d "${TMPDIR:-/tmp}/qalm-render-manifest.XXXXXX")"
trap 'rm -rf "$MANIFEST"' EXIT INT TERM

mkdir -p "$OUT"
if [ "$BASELINE" -eq 1 ]; then
  export QALM_RENDER_BASELINE=1
  if [ -z "${QALM_RENDER_ONLY:-}" ]; then rm -rf "$OUT/baseline"; fi
fi
# Files older than this cannot satisfy the manifest check (stale PNGs from an earlier run).
QALM_RENDER_STARTED="$(date +%s)"
export QALM_RENDER_DIR="$OUT" QALM_RENDER_MANIFEST="$MANIFEST" QALM_RENDER_STARTED

echo "render: pass 1, rendering into $OUT"
"$RUNNER" --filter 'Renders|RenderCompleteness' "$@"

echo "render: pass 2, manifest check and contact sheet"
QALM_RENDER_FINISH=1 "$RUNNER" --filter 'RenderFinish' "$@"

COUNT="$(find "$OUT" -name '*.png' | wc -l | tr -d ' ')"
echo "render: done, $COUNT PNGs under $OUT, contact sheet $OUT/index.html"
