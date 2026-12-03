#!/bin/bash
# Per-branch SwiftPM build caches for the self-hosted CI runner (.github/workflows/ci.yml).
#
#   scripts/ci-cache.sh prepare   choose clean or cached mode and point ./.build at the right place
#   scripts/ci-cache.sh wipe      empty this branch's cache (the clean retry after a cached failure)
#   scripts/ci-cache.sh release   mark this branch's cache as consistent (last step of a run not cancelled)
#
# Layout: $QALM_CI_ROOT/spm/<branch-slug>/{build,key,dirty}. ./.build is a symlink to .../build.
# Each branch has its own cache, so one branch's objects can never satisfy another branch's link.
# A cache is wiped when its key (Package.swift, Package.resolved, swift version, macOS version)
# changes, when it grows past 8 GB, or when the last run that used it was cancelled or timed out
# ("dirty" marker: a build killed midway can leave SwiftPM's incremental state inconsistent).
# At most 4 caches and 12 GB in total are kept; the least recently used go first.
# This script never touches ~/Library/Caches/qalm-build* (the local sessions' build folders).
#
# Environment (set by ci.yml):
#   QALM_CI_USE_CACHE   "true" for an incremental run; anything else is a clean run in ./.build
#   QALM_CI_BRANCH      branch name the cache is keyed on (prepare)
#   QALM_CI_CACHE_DIR   the cache folder printed by prepare (wipe, release)
#   QALM_CI_ROOT        default ~/.qalm-ci
set -euo pipefail

ROOT_DIR="${QALM_CI_ROOT:-$HOME/.qalm-ci}"
SPM_DIR="$ROOT_DIR/spm"
MAX_CACHES="${QALM_CI_MAX_CACHES:-4}"
MAX_TOTAL_KB=$(( ${QALM_CI_MAX_TOTAL_GB:-12} * 1024 * 1024 ))
MAX_ONE_KB=$(( ${QALM_CI_MAX_ONE_GB:-8} * 1024 * 1024 ))

out() { if [ -n "${GITHUB_OUTPUT:-}" ]; then printf '%s=%s\n' "$1" "$2" >> "$GITHUB_OUTPUT"; fi; }
size_kb() { if [ -e "$1" ]; then du -sk "$1" | cut -f1; else echo 0; fi; }
guard() {
  case "$1" in
    "$HOME"/Library/Caches/*) echo "error: refusing to use a developer cache: $1" >&2; exit 2 ;;
    "$SPM_DIR"/?*) ;;
    *) echo "error: cache folder outside $SPM_DIR: $1" >&2; exit 2 ;;
  esac
}

slug() {
  local name="$1" hash
  hash="$(printf '%s' "$name" | shasum -a 256 | cut -c1-8)"
  printf '%s-%s' "$(printf '%s' "$name" | tr -c 'A-Za-z0-9._-' '-' | cut -c1-60)" "$hash"
}

cache_key() {
  { cat Package.swift
    if [ -f Package.resolved ]; then cat Package.resolved; fi
    swift --version 2>&1
    sw_vers -productVersion; } | shasum -a 256 | cut -d' ' -f1
}

# Least recently used first: drop other branches' caches until both caps hold.
evict() {
  local keep="$1" count total victim
  while :; do
    count=0
    for d in "$SPM_DIR"/*/; do [ -d "$d" ] && count=$((count + 1)); done
    total="$(size_kb "$SPM_DIR")"
    if [ "$count" -le "$MAX_CACHES" ] && [ "$total" -le "$MAX_TOTAL_KB" ]; then return 0; fi
    # ls -tr: oldest mtime first. Slugs contain only [A-Za-z0-9._-], so word splitting is safe.
    victim=""
    for d in $(ls -dtr "$SPM_DIR"/*/ 2>/dev/null); do
      d="${d%/}"
      if [ "$d" != "$keep" ]; then victim="$d"; break; fi
    done
    if [ -z "$victim" ]; then return 0; fi
    guard "$victim"
    echo "LRU: removing cache $(basename "$victim") ($(size_kb "$victim") KB; $count caches, $total KB in total)"
    rm -rf "$victim"
  done
}

prepare() {
  rm -rf .build
  # One-time cleanup of the single cache shared by every branch (PR #51), the cause of the leak.
  if [ -e "$ROOT_DIR/spm-build" ] || [ -e "$ROOT_DIR/spm-build.stamp" ]; then
    echo "Removing the old shared cache $ROOT_DIR/spm-build"
    rm -rf "$ROOT_DIR/spm-build" "$ROOT_DIR/spm-build.stamp"
  fi
  if [ "${QALM_CI_USE_CACHE:-}" != "true" ]; then
    mkdir -p .build
    echo "Clean run: fresh .build in the workspace, no cache."
    out mode clean
    return 0
  fi
  local branch="${QALM_CI_BRANCH:?QALM_CI_BRANCH is not set}"
  local dir key
  dir="$SPM_DIR/$(slug "$branch")"
  guard "$dir"
  key="$(cache_key)"
  mkdir -p "$SPM_DIR"
  if [ -d "$dir" ]; then
    if [ ! -f "$dir/key" ] || [ "$(cat "$dir/key")" != "$key" ]; then
      echo "Cache key changed or missing: wiping $dir"; rm -rf "$dir"
    elif [ -e "$dir/dirty" ]; then
      echo "The last run on this cache was cancelled or timed out: wiping $dir"; rm -rf "$dir"
    elif [ "$(size_kb "$dir")" -gt "$MAX_ONE_KB" ]; then
      echo "Cache is over $((MAX_ONE_KB / 1024 / 1024)) GB: wiping $dir"; rm -rf "$dir"
    fi
  fi
  mkdir -p "$dir/build"
  printf '%s\n' "$key" > "$dir/key"
  : > "$dir/dirty"   # removed by `release` when the job ends without being cancelled
  touch "$dir"       # mtime is the LRU clock
  evict "$dir"
  ln -sfn "$dir/build" .build
  echo "Incremental run: branch '$branch' -> $dir (key $key)"
  out mode cache
  out dir "$dir"
}

wipe() {
  local dir="${QALM_CI_CACHE_DIR:?QALM_CI_CACHE_DIR is not set}"
  guard "$dir"
  echo "Wiping $dir/build for a clean retry"
  rm -rf "$dir/build"
  mkdir -p "$dir/build"
  : > "$dir/dirty"
  touch "$dir"
}

release() {
  local dir="${QALM_CI_CACHE_DIR:?QALM_CI_CACHE_DIR is not set}"
  guard "$dir"
  rm -f "$dir/dirty"
  touch "$dir"
}

case "${1:-}" in
  prepare) prepare ;;
  wipe) wipe ;;
  release) release ;;
  *) sed -n '2,20p' "$0"; exit 2 ;;
esac
