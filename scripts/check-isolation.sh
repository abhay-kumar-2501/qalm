#!/bin/sh
# Isolation checks for qalm (docs/V2-SPEC.md section 13, rules C4 and C11).
#
#   scripts/check-isolation.sh              scan Sources/ of this repo
#   scripts/check-isolation.sh --root DIR   scan DIR/Sources instead
#   scripts/check-isolation.sh --self-test  plant each violation in a temp copy of Sources/
#
# Scans *.swift, *.m, *.h and *.c under Sources/ only (never tools/, Tests/, docs/).
# Lines whose first non-blank characters are //, ///, * or /* are ignored, so documentation
# that names a forbidden API does not trip a rule. A trailing comment after code is NOT
# ignored. Every violation prints as `file:line: rule`; exit 1 if any, else one OK line.
#
# Autopilot v3 rules (PRD 4.2): I2 never raises/activates/focuses/moves/resizes, I3 no forbidden
# private calls, I6 child processes are enumerated, I7 no new login or launch items. Each is a
# `check` line below with its own description comment.
#
# Island-only app: Sources/qalm-island may import only QalmCore, QalmIsland, QalmSensors, QalmTime
# and modules of the macOS SDK (QALM_ISOLATION_SDK overrides the SDK path xcrun reports).
#
# SMC heuristic (rule "SMC command other than 5, 8, 9"): there is no SMC code to parse, so the
# check flags (a) an explicit `data8 = <n>` / `data8: <n>` with n not in {5, 8, 9}, and
# (b) write-style selector names: kSMCWrite*, kSMCSet*, kSMCUpdate*, kSMCReset*, SMCWrite*,
# SMCSet*, and SMC_CMD_* names containing WRITE, SET, UPDATE or RESET.
set -eu

SELF="$0"
ROOT=""
SELFTEST=0
while [ $# -gt 0 ]; do
  case "$1" in
    --self-test) SELFTEST=1 ;;
    --root) [ $# -ge 2 ] || { echo "--root needs a directory" >&2; exit 2; }; ROOT="$2"; shift ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done

if [ -z "$ROOT" ]; then
  ROOT="$(cd "$(dirname "$SELF")/.." && pwd)"
fi

# ---------------------------------------------------------------------------------------------
# check <rule description> <ERE> <mode> [prefix...]
#   mode anywhere: violation wherever it appears
#   mode outside:  violation unless the file is at/under one of the prefixes
#   mode inside:   violation only if the file is at/under one of the prefixes
# Optional exclusions, assigned on their own line before a check and cleared after it
# (never as `VAR=x check`: POSIX sh keeps such assignments after a function call):
#   EXCL  space-separated paths/prefixes whose files never violate (any mode)
#   EXRE  awk regex; files whose path matches it never violate
# ---------------------------------------------------------------------------------------------
run_checks() {
  cd "$ROOT"
  [ -d Sources ] || { echo "No Sources/ directory under $ROOT" >&2; return 2; }
  OUT="$(mktemp)"
  EXCL=""; EXRE=""

  check() {
    desc="$1"; re="$2"; mode="$3"; shift 3
    # One recursive grep per rule; awk applies the path scope and the comment-line filter.
    LC_ALL=C grep -rnE --include='*.swift' --include='*.m' --include='*.h' --include='*.c' -- "$re" Sources 2>/dev/null |
    awk -v d="$desc" -v mode="$mode" -v prefixes="$*" -v excl="${EXCL:-}" -v exre="${EXRE:-}" '
      BEGIN { np = split(prefixes, P, " "); nx = split(excl, X, " ") }
      {
        i = index($0, ":"); f = substr($0, 1, i - 1); rest = substr($0, i + 1)
        j = index(rest, ":"); n = substr(rest, 1, j - 1); line = substr(rest, j + 1)
        hit = 0
        for (k = 1; k <= np; k++) if (f == P[k] || index(f, P[k] "/") == 1) hit = 1
        for (k = 1; k <= nx; k++) if (f == X[k] || index(f, X[k] "/") == 1) next
        if (exre != "" && f ~ exre) next
        if (mode == "outside" && hit) next
        if (mode == "inside" && !hit) next
        if (line ~ /^[ \t]*(\/\/|\*|\/\*)/) next
        print f ":" n ": " d
      }' >> "$OUT" || true
  }

  check "private API / dynamic loading outside Sources/QalmSensors (C4)" \
    'dlopen|dlsym|PrivateFrameworks|@_silgen_name|IOConnectCallStructMethod|IOHIDEventSystemClient|MTDevice|IOReport' \
    outside Sources/QalmSensors
  check "global event monitoring is forbidden (C5)" \
    'CGEventTap|CGEvent\.tapCreate|IOHIDManager|addGlobalMonitorForEvents' anywhere
  check "sensor/preference write call is forbidden (C11)" \
    'IORegistryEntrySetCFProperty|CFPreferencesSet' anywhere
  check "SMC command other than 5, 8, 9 (C11)" \
    'data8[[:space:]]*[=:][[:space:]]*([0-46-7]|[0-9][0-9]+)([^0-9]|$)|kSMC(Write|Set|Update|Reset)|SMC(Write|Set)[A-Za-z]|SMC_CMD_[A-Z_]*(WRITE|SET|UPDATE|RESET)' \
    anywhere
  check "AudioObjectSetPropertyData outside Sources/QalmControl/Audio" \
    'AudioObjectSetPropertyData' outside Sources/QalmControl/Audio
  check "CGSetDisplayTransfer outside Sources/QalmControl/Dimming" \
    'CGSetDisplayTransfer' outside Sources/QalmControl/Dimming
  check "Automations may only invoke verbs: no AudioObject, AXUIElement, NSAppleScript, Process( or mutating FileManager call" \
    'AudioObject|AXUIElement|NSAppleScript|Process\(|\.(moveItem|copyItem|removeItem|trashItem|createDirectory|createFile|linkItem|replaceItem|setAttributes)\(' \
    inside Sources/QalmAutomations
  check "AX action/set-value outside QalmWindows, QalmClaude/Selection, QalmAutopilot/AX" \
    'AXUIElementPerformAction|AXUIElementSetAttributeValue' \
    outside Sources/QalmWindows Sources/QalmClaude/Selection Sources/QalmAutopilot/AX
  check "CGEvent posting outside QalmCore/System/KeystrokePoster.swift" \
    '\.post\(tap:|CGEventPost|\.postToPid|CGEventPostToPid' \
    outside Sources/QalmCore/System/KeystrokePoster.swift
  # M2: expired audit-log task folders are really deleted. The one allowed removeItem( is in
  # Audit/TaskFolderRemoval.swift, which only takes a task-named folder directly inside the tasks
  # root (symlinks unlinked, never followed). Only that exact file is excluded.
  EXCL="Sources/QalmAutopilot/Audit/TaskFolderRemoval.swift"
  check "removeItem( in an Autopilot target (Trash only)" \
    'removeItem\(' \
    inside Sources/QalmAutopilot Sources/QalmAutopilotTools Sources/QalmAutopilotUI
  EXCL=""
  check "context.force.start outside Sources/QalmScale" \
    'context\.force\.start|\.force\.start\(' outside Sources/QalmScale

  # Autopilot v3 (PRD 4.2). Autopilot targets: Sources/QalmAutopilot, ...Tools, ...UI.
  # I2: never raise, activate, focus, move or resize. Reads of kAXPositionAttribute/kAXSizeAttribute
  # (frame computation in AX/LiveAXDriver.swift) are legitimate, so only SET calls on the
  # focus/position/size attributes are flagged, plus kAXRaiseAction and .activate( anywhere.
  # LiveLifecycle.swift hands focus back to the user's app once (V2-SPEC 10A.3).
  EXCL="Sources/QalmAutopilot/Live/LiveLifecycle.swift"; EXRE=""
  check \
    "I2 Autopilot never raises, activates, focuses, moves or resizes" \
    'kAXRaiseAction|AXUIElementSetAttributeValue\([^)]*(kAXPositionAttribute|kAXSizeAttribute|kAXFrontmostAttribute|kAXMainAttribute)|\.activate\(' \
    inside Sources/QalmAutopilot Sources/QalmAutopilotTools Sources/QalmAutopilotUI
  # I3: forbidden private calls, everywhere (QalmSensors included).
  EXCL=""; EXRE=""
  check "I3 forbidden private call" \
    '_AXObserverAddNotificationAndCheckRemote|SLEventPostToPid|SLPSPostEventRecordTo|CGVirtualDisplay' anywhere
  # I6: child processes are enumerated. The PRD names ShortcutsRunner, Zip, ShellRunner,
  # ChromeLauncher and MCPStdio files (basename contains the word). None exist yet: the only current
  # user is Sources/QalmAutopilotTools/Services.swift (shortcuts, zip/ditto), allowed explicitly.
  EXCL="Sources/QalmAutopilotTools/Services.swift"
  EXRE='/[^/]*(ShortcutsRunner|Zip|ShellRunner|ChromeLauncher|MCPStdio)[^/]*$'
  check \
    "I6 Process( in an Autopilot target outside the enumerated runner files" \
    '(^|[^A-Za-z0-9_])Process\(' \
    inside Sources/QalmAutopilot Sources/QalmAutopilotTools Sources/QalmAutopilotUI
  # I7: no new login or launch items. The login item (SMAppService.mainApp) and its toggle, which
  # opens the Login Items settings pane, live in Sources/QalmCore/UI/LoginItem.swift.
  EXCL="Sources/QalmCore/UI/LoginItem.swift"; EXRE=""
  check "I7 login or launch item outside the existing login-item code" \
    'SMAppService|LaunchAgents|LaunchDaemons|launchctl' anywhere
  EXCL=""; EXRE=""
  # I9b (§8.3): the orchestrator acts on events, never timers or polling (`env.timer` included).
  check "I9b timer or sleep in Sources/QalmAutopilot/Orchestrator" \
    'Task\.sleep|scheduledTimer|asyncAfter|DispatchSourceTimer|\.timer\(' inside Sources/QalmAutopilot/Orchestrator

  # Eval targets (PRD 10.1). Sources/QalmAutopilotTestKit (fakes, cassettes, runner) and
  # Sources/qalm-eval are test and eval only: nothing else may import the kit or the tools' test
  # SPI, so the app never links them. The general rules above (C4, C5, C11, I3, I7) scan them like
  # any target. The Autopilot-target rules (Trash only, I2, I6) are scoped to Sources/QalmAutopilot,
  # ...Tools and ...UI and deliberately do not cover the kit: its fakes create, move and delete
  # files inside their own temp sandbox and never reach the user's files.
  check "QalmAutopilotTestKit or its SPI imported outside the eval targets" \
    '(^|[[:space:]])import[[:space:]]+QalmAutopilotTestKit|@_spi\(QalmTestKit\)[[:space:]]+import' \
    outside Sources/QalmAutopilotTestKit Sources/qalm-eval

  # Island-only app (docs/ENGINEERING.md, "Two products"): Sources/qalm-island imports only
  # QalmCore, QalmIsland, QalmSensors and QalmTime, plus Apple's own modules (a framework or Swift
  # module in the macOS SDK). Anything else, another qalm module or a third-party package, would
  # link code the Island-only app must not ship. `@testable`, `@preconcurrency` and
  # `import struct M.T` forms are all read for the module name.
  if [ -d Sources/qalm-island ]; then
    SDK="${QALM_ISOLATION_SDK:-$(xcrun --sdk macosx --show-sdk-path 2>/dev/null || true)}"
    IMPORT_RE='^[[:space:]]*(@[A-Za-z_]+(\([^)]*\))?[[:space:]]+)*import[[:space:]]+((typealias|struct|class|enum|protocol|let|var|func)[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)'
    LC_ALL=C grep -rnE --include='*.swift' -- "$IMPORT_RE" Sources/qalm-island 2>/dev/null |
    while IFS= read -r hit; do
      f="${hit%%:*}"; rest="${hit#*:}"; n="${rest%%:*}"; line="${rest#*:}"
      module="$(printf '%s\n' "$line" | sed -nE "s/${IMPORT_RE}.*/\\5/p")"
      [ -n "$module" ] || continue
      case "$module" in
        QalmCore|QalmIsland|QalmSensors|QalmTime) continue ;;
        Qalm*|qalm*) ;;   # any other qalm module: never
        *)
          if [ -n "$SDK" ] && { [ -d "$SDK/System/Library/Frameworks/$module.framework" ] \
               || [ -d "$SDK/usr/lib/swift/$module.swiftmodule" ]; }; then continue; fi ;;
      esac
      echo "$f:$n: qalm-island imports $module (allowed: QalmCore, QalmIsland, QalmSensors, QalmTime, Apple SDK modules)" >> "$OUT"
    done
  fi

  rc=0
  if [ -s "$OUT" ]; then
    sort -u "$OUT"
    rc=1
  fi
  rm -f "$OUT"
  return $rc
}

if [ "$SELFTEST" -eq 0 ]; then
  if (run_checks); then
    echo "check-isolation: OK"
    exit 0
  fi
  echo "check-isolation: FAILED" >&2
  exit 1
fi

# ---------------------------------------------------------------------------------------------
# Self-test: every case runs the checker on a fresh temp copy of Sources/ with one planted file.
# ---------------------------------------------------------------------------------------------
[ -d "$ROOT/Sources" ] || { echo "No Sources/ under $ROOT" >&2; exit 2; }
TMP="$(mktemp -d)"
[ -n "$TMP" ] && [ -d "$TMP" ] || { echo "mktemp failed" >&2; exit 2; }
trap 'rm -rf "${TMP:?}"' EXIT INT TERM
PASS=0
FAILN=0

# fresh_copy: reset $TMP/Sources to a pristine copy
fresh_copy() {
  rm -rf "${TMP:?}/Sources"
  cp -R "$ROOT/Sources" "$TMP/Sources"
}
scan() { "$SELF" --root "$TMP" >/dev/null 2>&1; }
ok()  { PASS=$((PASS + 1)); }
bad() { FAILN=$((FAILN + 1)); echo "SELF-TEST FAIL: $1" >&2; }

# plant <relative path> <content>: writes a new file into the fresh copy
plant() {
  fresh_copy
  mkdir -p "$TMP/$(dirname "$1")"
  printf '%s\n' "$2" > "$TMP/$1"
}
# expect_fail <label> <path> <content> ; expect_pass <label> <path> <content>
expect_fail() {
  plant "$2" "$3"
  if scan; then bad "$1: violation not detected ($2)"; else ok; fi
}
expect_pass() {
  plant "$2" "$3"
  if scan; then ok; else bad "$1: wrongly rejected ($2)"; fi
}

fresh_copy
if scan; then ok; else bad "clean copy of Sources/ should pass"; fi

# Rule 1: private API outside Sensors
for tok in dlopen dlsym PrivateFrameworks @_silgen_name IOConnectCallStructMethod IOHIDEventSystemClient MTDevice IOReport; do
  expect_fail "private:$tok" Sources/QalmCore/Planted.swift "let x = $tok(1)"
  expect_pass "private:$tok allowed in Sensors" Sources/QalmSensors/Planted.swift "let x = $tok(1)"
done
# Rule 2
expect_fail "CGEventTap" Sources/QalmCore/Planted.swift 'let t = CGEventTapCreate(a)'
expect_fail "CGEventTap in Sensors" Sources/QalmSensors/Planted.swift 'let t = CGEventTapCreate(a)'
expect_fail "CGEvent.tapCreate" Sources/QalmCore/Planted.swift 'let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: m, callback: cb, userInfo: nil)'
expect_fail "CGEvent.tapCreateForPid" Sources/QalmCore/Planted.swift 'let t = CGEvent.tapCreateForPid(pid: p, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: m, callback: cb, userInfo: nil)'
expect_fail "IOHIDManagerOpen" Sources/QalmCore/Planted.swift 'let r = IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))'
expect_fail "IOHIDManagerCreate in Sensors" Sources/QalmSensors/Planted.swift 'let m = IOHIDManagerCreate(kCFAllocatorDefault, 0)'
expect_fail "addGlobalMonitor" Sources/QalmIsland/Planted.swift 'NSEvent.addGlobalMonitorForEvents(matching: .any) { _ in }'
# Rule 3
expect_fail "IORegistrySet" Sources/QalmSensors/Planted.swift 'IORegistryEntrySetCFProperty(e, k, v)'
expect_fail "CFPreferencesSet" Sources/QalmCore/Planted.swift 'CFPreferencesSetValue(k, v, a, b, c)'
expect_fail "SMC data8=6" Sources/QalmSensors/Planted.swift 'input.data8 = 6'
expect_fail "SMC data8=10" Sources/QalmSensors/Planted.swift 'input.data8 = 10'
expect_fail "SMC kSMCWriteKey" Sources/QalmSensors/Planted.swift 'let c = kSMCWriteKey'
expect_fail "SMC SMC_CMD_WRITE" Sources/QalmSensors/Planted.h '#define SMC_CMD_WRITE_BYTES 6'
for n in 5 8 9; do
  expect_pass "SMC data8=$n allowed" Sources/QalmSensors/Planted.swift "input.data8 = $n"
done
# Rule 4
expect_fail "AudioObjectSetPropertyData" Sources/QalmCore/Planted.swift 'AudioObjectSetPropertyData(a, b, 0, nil, 4, c)'
expect_pass "AudioObjectSetPropertyData allowed" Sources/QalmControl/Audio/Planted.swift 'AudioObjectSetPropertyData(a, b, 0, nil, 4, c)'
# Rule 5
expect_fail "CGSetDisplayTransfer" Sources/QalmControl/Planted.swift 'CGSetDisplayTransferByTable(d, 1, r, g, b)'
expect_pass "CGSetDisplayTransfer allowed" Sources/QalmControl/Dimming/Planted.swift 'CGSetDisplayTransferByTable(d, 1, r, g, b)'
# Rule 6
for tok in 'AudioObjectGetPropertyData(a)' 'AXUIElementCreateSystemWide()' 'NSAppleScript(source: s)' 'let p = Process()' \
           'try fm.moveItem(at: a, to: b)' 'try fm.copyItem(at: a, to: b)' 'try fm.removeItem(at: a)' 'try fm.trashItem(at: a, resultingItemURL: nil)' \
           'try fm.createDirectory(at: a, withIntermediateDirectories: true)' 'fm.createFile(atPath: a, contents: nil)' \
           'try fm.linkItem(at: a, to: b)' 'try fm.replaceItem(at: a, withItemAt: b)' 'try fm.setAttributes([:], ofItemAtPath: a)'; do
  expect_fail "automations:$tok" Sources/QalmAutomations/Planted.swift "$tok"
done
expect_pass "Process( allowed outside Automations" Sources/QalmCore/Planted.swift 'let p = Process()'
expect_pass "read-only FileManager allowed in Automations" Sources/QalmAutomations/Planted.swift 'let e = fm.fileExists(atPath: a)'
# Rule 7
expect_fail "AX perform" Sources/QalmCore/Planted.swift 'AXUIElementPerformAction(e, a)'
expect_fail "AX set" Sources/QalmAutopilot/Planted.swift 'AXUIElementSetAttributeValue(e, a, v)'
expect_pass "AX allowed Windows" Sources/QalmWindows/Planted.swift 'AXUIElementPerformAction(e, a)'
expect_pass "AX allowed Claude/Selection" Sources/QalmClaude/Selection/Planted.swift 'AXUIElementSetAttributeValue(e, a, v)'
expect_pass "AX allowed Autopilot/AX" Sources/QalmAutopilot/AX/Planted.swift 'AXUIElementPerformAction(e, a)'
# Rule 8
for tok in 'ev.post(tap: .cghidEventTap)' 'CGEventPost(t, e)' 'ev.postToPid(p)' 'CGEventPostToPid(p, e)'; do
  expect_fail "post:$tok" Sources/QalmCore/Planted.swift "$tok"
  expect_pass "post:$tok allowed" Sources/QalmCore/System/KeystrokePoster.swift "$tok"
done
# Rule 9
for t in QalmAutopilot QalmAutopilotTools QalmAutopilotUI; do
  expect_fail "removeItem in $t" "Sources/$t/Planted.swift" 'try fm.removeItem(at: u)'
done
expect_pass "removeItem allowed elsewhere" Sources/QalmCore/Planted.swift 'try fm.removeItem(at: u)'
expect_pass "removeItem allowed in TaskFolderRemoval.swift" Sources/QalmAutopilot/Audit/TaskFolderRemoval.swift 'try fm.removeItem(at: u)'
expect_fail "removeItem beside TaskFolderRemoval.swift" Sources/QalmAutopilot/Audit/Planted.swift 'try fm.removeItem(at: u)'
expect_fail "removeItem in a file named like it elsewhere" Sources/QalmAutopilotTools/TaskFolderRemoval.swift 'try fm.removeItem(at: u)'
expect_fail "removeItem in a prefixed name" Sources/QalmAutopilot/Audit/TaskFolderRemoval.swift.bak.swift 'try fm.removeItem(at: u)'
# Rule 10
expect_fail "force.start" Sources/QalmCore/Planted.swift 'context.force.start(x)'
expect_fail "force.start 2" Sources/QalmClaude/Planted.swift 'self.force.start(x)'
expect_pass "force.start allowed" Sources/QalmScale/Planted.swift 'context.force.start(x)'
# Autopilot v3 rules
for t in QalmAutopilot QalmAutopilotTools QalmAutopilotUI; do
  for tok in 'AXUIElementPerformAction(e, kAXRaiseAction as CFString)' 'NSApp.activate(ignoringOtherApps: true)' \
             'AXUIElementSetAttributeValue(e, kAXPositionAttribute as CFString, v)' 'AXUIElementSetAttributeValue(e, kAXSizeAttribute as CFString, v)' \
             'AXUIElementSetAttributeValue(e, kAXFrontmostAttribute as CFString, kCFBooleanTrue)' 'AXUIElementSetAttributeValue(e, kAXMainAttribute as CFString, kCFBooleanTrue)'; do
    expect_fail "I2:$tok in $t" "Sources/$t/Planted.swift" "$tok"
  done
done
expect_pass "I2 read of position allowed" Sources/QalmAutopilot/AX/Planted.swift 'let p = attribute(e, kAXPositionAttribute)'
expect_pass "I2 activate allowed in LiveLifecycle" Sources/QalmAutopilot/Live/LiveLifecycle.swift 'app.activate()'
expect_pass "I2 activate allowed outside Autopilot" Sources/QalmCore/Planted.swift 'app.activate()'
for tok in _AXObserverAddNotificationAndCheckRemote SLEventPostToPid SLPSPostEventRecordTo CGVirtualDisplay; do
  expect_fail "I3:$tok" Sources/QalmCore/Planted.swift "let x = $tok(1)"
  expect_fail "I3:$tok in Sensors" Sources/QalmSensors/Planted.swift "let x = $tok(1)"
done
expect_fail "I6 Process( in Autopilot" Sources/QalmAutopilot/Planted.swift 'let p = Process()'
expect_fail "I6 Process( in Autopilot UI" Sources/QalmAutopilotUI/Planted.swift 'let p = Process()'
expect_fail "I6 MockProcess-like name in unlisted file" Sources/QalmAutopilotTools/Planted.swift 'let p = Process()'
for n in ShortcutsRunner Zip ShellRunner ChromeLauncher MCPStdio; do
  expect_pass "I6 $n allowed" "Sources/QalmAutopilotTools/$n.swift" 'let p = Process()'
  expect_pass "I6 prefixed $n allowed" "Sources/QalmAutopilotTools/Live${n}Impl.swift" 'let p = Process()'
done
expect_pass "I6 runProcess( not a Process(" Sources/QalmAutopilot/Planted.swift 'try runProcess(args)'
expect_pass "I6 Process( allowed outside Autopilot" Sources/QalmCore/Planted.swift 'let p = Process()'
for tok in 'SMAppService.mainApp.register()' 'let d = "~/Library/LaunchAgents"' 'let d = "/Library/LaunchDaemons"' 'run("launchctl", "load")'; do
  expect_fail "I7:$tok" Sources/QalmCore/Planted.swift "$tok"
done
expect_pass "I7 allowed in LoginItem.swift" Sources/QalmCore/UI/LoginItem.swift 'SMAppService.mainApp.register()'
expect_pass "I7 settings pane allowed in LoginItem.swift" Sources/QalmCore/UI/LoginItem.swift 'SMAppService.openSystemSettingsLoginItems()'
expect_fail "I7 not allowed in the old Models.swift" Sources/qalm/Models.swift 'SMAppService.mainApp.register()'
for tok in 'try await Task.sleep(for: d)' 'Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in }' \
           'DispatchQueue.main.asyncAfter(deadline: t) {}' 'let t: DispatchSourceTimer = s'; do
  expect_fail "I9b:$tok" Sources/QalmAutopilot/Orchestrator/Planted.swift "$tok"
done
expect_fail "I9b env.timer" Sources/QalmAutopilot/Orchestrator/Planted.swift 'try await env.timer(.seconds(1))'
expect_pass "I9b sleep allowed outside Orchestrator" Sources/QalmAutopilot/Planted.swift 'try await Task.sleep(for: d)'
# Eval targets
expect_fail "test kit imported by the app" Sources/qalm/Planted.swift 'import QalmAutopilotTestKit'
expect_fail "test kit imported by a feature" Sources/QalmAutopilot/Planted.swift '@testable import QalmAutopilotTestKit'
expect_fail "tools SPI imported by the app" Sources/qalm/Planted.swift '@_spi(QalmTestKit) import QalmAutopilotTools'
expect_pass "test kit imported by qalm-eval" Sources/qalm-eval/Planted.swift 'import QalmAutopilotTestKit'
expect_pass "tools SPI imported by the kit" Sources/QalmAutopilotTestKit/Planted.swift '@_spi(QalmTestKit) import QalmAutopilotTools'
expect_pass "removeItem allowed in the test kit (temp sandbox)" Sources/QalmAutopilotTestKit/Planted.swift 'try fm.removeItem(at: u)'
# Island-only app imports
for tok in 'import QalmCore' 'import QalmIsland' 'import QalmSensors' 'import QalmTime' 'import AppKit' 'import SwiftUI' \
           'import Observation' 'import os' '@preconcurrency import ServiceManagement' 'import struct Foundation.URL'; do
  expect_pass "island-only allows $tok" Sources/qalm-island/Planted.swift "$tok"
done
for tok in 'import QalmClipboard' 'import QalmTelemetry' 'import QalmAutopilot' '@testable import QalmLauncher' \
           'import QalmCoreObjC' 'import qalm_eval' 'import class QalmWindows.WindowsFeature' 'import SomePackage' \
           '@preconcurrency import QalmControl'; do
  expect_fail "island-only rejects $tok" Sources/qalm-island/Planted.swift "$tok"
done
expect_pass "island-only: a commented import is ignored" Sources/qalm-island/Planted.swift '// import QalmClipboard'
expect_pass "other targets may import any module" Sources/qalm/Planted.swift 'import QalmClipboard'
# Comments
expect_pass "comment //" Sources/QalmCore/Planted.swift '// No CGEventTap and no dlopen here'
expect_pass "comment ///" Sources/QalmCore/Planted.swift '    /// Never calls CGEventPost'
expect_pass "comment *" Sources/QalmCore/Planted.swift ' * addGlobalMonitorForEvents is forbidden'
expect_pass "comment /*" Sources/QalmCore/Planted.swift '/* IORegistryEntrySetCFProperty */'
expect_fail "trailing comment does not hide code" Sources/QalmCore/Planted.swift 'let t = CGEventTapCreate(a) // sneaky'
# Out-of-scope file types
expect_pass "non-source extension ignored" Sources/QalmCore/Planted.md 'CGEventTap dlopen'

echo "check-isolation self-test: $PASS passed, $FAILN failed"
[ "$FAILN" -eq 0 ]
