#!/bin/sh
# Runs every qalm sensor probe. All probes are read-only and need no root.
# notch.swift and trackpad.swift briefly show a window (2 s and 3 s).
# bluetooth.swift skips IOBluetooth unless passed --iobluetooth (TCC kills processes without NSBluetoothAlwaysUsageDescription).
# Prints the probes that failed at the end and exits 1 if any did.
set -u
cd "$(dirname "$0")" || exit 1
WORK="$(mktemp -d)" || exit 1
trap 'rm -rf "$WORK"' EXIT
trap 'exit 130' INT TERM
FAILED=""
for p in power thermal_hid ioreport cpu_gpu_mem display notch audio storage network bluetooth trackpad misc; do
  echo "################ $p"
  if swift "$p.swift" >"$WORK/out" 2>&1; then :; else FAILED="$FAILED $p"; fi
  grep -v 'warning:' "$WORK/out"
done
echo "################ smc (temperatures + power keys)"
if swiftc -O smc.swift -o "$WORK/qalm-smc-probe" && "$WORK/qalm-smc-probe" T P B; then :; else FAILED="$FAILED smc"; fi
if [ -n "$FAILED" ]; then
  echo "FAILED probes:$FAILED" >&2
  exit 1
fi
