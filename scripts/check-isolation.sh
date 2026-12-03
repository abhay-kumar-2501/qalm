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
    'CGEventTap|addGlobalMonitorForEvents' anywhere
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
  check "removeItem( in an Autopilot target (Trash only)" \
    'removeItem\(' \
    inside Sources/QalmAutopilot Sources/QalmAutopilotTools Sources/QalmAutopilotUI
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
  # I7: no new login or launch items. Login item lives in Sources/qalm/Models.swift
  # (SMAppService.mainApp); Components.swift only opens the Login Items settings pane.
  EXCL="Sources/qalm/Models.swift Sources/qalm/Components.swift"; EXRE=""
  check "I7 login or launch item outside the existing login-item code" \
    'SMAppService|LaunchAgents|LaunchDaemons|launchctl' anywhere
  EXCL=""; EXRE=""

  # Eval targets (PRD 10.1). Sources/QalmAutopilotTestKit (fakes, cassettes, runner) and
  # Sources/qalm-eval are test and eval only: nothing else may import the kit or the tools' test
  # SPI, so the app never links them. The general rules above (C4, C5, C11, I3, I7) scan them like
  # any target. The Autopilot-target rules (Trash only, I2, I6) are scoped to Sources/QalmAutopilot,
  # ...Tools and ...UI and deliberately do not cover the kit: its fakes create, move and delete
  # files inside their own temp sandbox and never reach the user's files.
  check "QalmAutopilotTestKit or its SPI imported outside the eval targets" \
    '(^|[[:space:]])import[[:space:]]+QalmAutopilotTestKit|@_spi\(QalmTestKit\)[[:space:]]+import' \
    outside Sources/QalmAutopilotTestKit Sources/qalm-eval

  # On-device inference (ONDEVICE-AGENT-PRD 4.9, 4.10). llama.cpp is imported only by the sandboxed
  # service, and the service and its protocol target never network and never open a path: the
  # weights arrive as a file handle. scripts/build-app.sh also checks the built binaries (nm -u).
  check "llama imported outside Sources/qalm-inference (only the sandboxed service links it)" \
    '(^|[[:space:]])import[[:space:]]+llama([[:space:]]|$)' outside Sources/qalm-inference
  check "network API in the inference service" \
    'URLSession|URLRequest|NWConnection|NWListener|NWBrowser|NWPathMonitor|WKWebView|CFSocket|CFStreamCreatePairWith|CFNetwork|(^|[[:space:]])import[[:space:]]+Network([[:space:]]|$)|(^|[^A-Za-z0-9_])(socket|connect|getaddrinfo|gethostbyname)\(' \
    inside Sources/qalm-inference Sources/QalmInferenceProtocol Sources/QalmInferenceService
  check "path-based file access in the inference service (use the passed handle)" \
    '(^|[^A-Za-z0-9_])(fopen|open|opendir)\(|FileManager|contentsOfFile|(Data|String|NSData|NSString)\(contentsOf|FileHandle\(for|fileURLWithPath|URL\(filePath:|llama_model_load_from_file\(|llama_model_load_from_splits|llama_state_save|llama_state_seq_save|llama_model_save' \
    inside Sources/qalm-inference Sources/QalmInferenceProtocol Sources/QalmInferenceService
  # The service-side handler ships only inside the service: the app links the protocol alone.
  check "QalmInferenceService imported outside Sources/qalm-inference" \
    '(^|[[:space:]])import[[:space:]]+QalmInferenceService([[:space:]]|$)' outside Sources/qalm-inference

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
expect_pass "I7 allowed in Models.swift" Sources/qalm/Models.swift 'SMAppService.mainApp.register()'
expect_pass "I7 allowed in Components.swift" Sources/qalm/Components.swift 'SMAppService.openSystemSettingsLoginItems()'
# Eval targets
expect_fail "test kit imported by the app" Sources/qalm/Planted.swift 'import QalmAutopilotTestKit'
expect_fail "test kit imported by a feature" Sources/QalmAutopilot/Planted.swift '@testable import QalmAutopilotTestKit'
expect_fail "tools SPI imported by the app" Sources/qalm/Planted.swift '@_spi(QalmTestKit) import QalmAutopilotTools'
expect_pass "test kit imported by qalm-eval" Sources/qalm-eval/Planted.swift 'import QalmAutopilotTestKit'
expect_pass "tools SPI imported by the kit" Sources/QalmAutopilotTestKit/Planted.swift '@_spi(QalmTestKit) import QalmAutopilotTools'
expect_pass "removeItem allowed in the test kit (temp sandbox)" Sources/QalmAutopilotTestKit/Planted.swift 'try fm.removeItem(at: u)'
# On-device inference
expect_fail "llama imported by the app" Sources/qalm/Planted.swift 'import llama'
expect_fail "llama imported by core" Sources/QalmCore/Planted.swift '@preconcurrency import llama'
expect_pass "llama imported by the service" Sources/qalm-inference/Planted.swift 'import llama'
expect_pass "llamaKit-like name is not llama" Sources/QalmCore/Planted.swift 'import llamaKit'
for t in qalm-inference QalmInferenceProtocol QalmInferenceService; do
  for tok in 'let s = URLSession.shared' 'let c = NWConnection(host: h, port: p, using: .tcp)' 'import Network' \
             'let fd = socket(AF_INET, SOCK_STREAM, 0)' 'let r = connect(fd, a, l)' 'getaddrinfo(h, nil, nil, &r)' \
             'let f = fopen(path, "rb")' 'let fd = open(path, O_RDONLY)' 'let d = FileManager.default' \
             'let h = FileHandle(forReadingAtPath: p)' 'let u = URL(fileURLWithPath: p)' \
             'let m = llama_model_load_from_file(path, params)' 'llama_state_save_file(ctx, p, t, n)' \
             'let d = try Data(contentsOf: u)' 'let s = try String(contentsOf: u, encoding: .utf8)' \
             'let u = URL(filePath: p)' 'let u = URL(fileURLWithPath: p)'; do
    expect_fail "inference:$tok in $t" "Sources/$t/Planted.swift" "$tok"
  done
  expect_pass "inference: fdopen on the passed descriptor in $t" "Sources/$t/Planted.swift" 'let f = fdopen(fd, "rb")'
  expect_pass "inference: NSXPCConnection in $t" "Sources/$t/Planted.swift" 'func listener(_ l: NSXPCListener, shouldAcceptNewConnection c: NSXPCConnection) -> Bool'
  expect_pass "inference: load from the handle in $t" "Sources/$t/Planted.swift" 'let m = llama_model_load_from_file_ptr(f, params)'
done
expect_pass "URLSession allowed outside the service" Sources/QalmCore/Planted.swift 'let s = URLSession.shared'
expect_fail "service handler imported by the app" Sources/qalm/Planted.swift 'import QalmInferenceService'
expect_fail "service handler imported by core" Sources/QalmCore/Planted.swift 'import QalmInferenceService'
expect_pass "append(contentsOf:) is not file access" Sources/QalmInferenceService/Planted.swift 'out.append(contentsOf: bytes)'
expect_pass "service handler imported by the service" Sources/qalm-inference/Planted.swift 'import QalmInferenceService'
expect_pass "protocol imported by core" Sources/QalmCore/Planted.swift 'import QalmInferenceProtocol'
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
