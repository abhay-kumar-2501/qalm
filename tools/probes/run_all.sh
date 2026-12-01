#!/bin/sh
# Runs every MACE sensor probe. All probes are read-only and need no root.
# notch.swift and trackpad.swift briefly show a window (2 s and 3 s).
# bluetooth.swift skips IOBluetooth unless passed --iobluetooth (TCC kills processes without NSBluetoothAlwaysUsageDescription).
cd "$(dirname "$0")" || exit 1
for p in power thermal_hid ioreport cpu_gpu_mem display notch audio storage network bluetooth trackpad misc; do
  echo "################ $p"; swift "$p.swift" 2>&1 | grep -v 'warning:'
done
echo "################ smc (temperatures + power keys)"
swiftc -O smc.swift -o "${TMPDIR:-/tmp}/mace-smc-probe" && "${TMPDIR:-/tmp}/mace-smc-probe" T P B
