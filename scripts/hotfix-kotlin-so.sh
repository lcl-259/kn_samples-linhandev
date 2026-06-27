#!/usr/bin/env bash
# Kotlin/Native SO hotfix: edit Kotlin -> build libc2k.so -> HQF quickfix (no full HAP rebuild).
#
# Usage:
#   ./scripts/hotfix-kotlin-so.sh install          # one-time full HAP install
#   ./scripts/hotfix-kotlin-so.sh apply [message]  # build so + push HQF (+ optional kt edit)
#   ./scripts/hotfix-kotlin-so.sh verify [message] # read greeting from device hilog
#   ./scripts/hotfix-kotlin-so.sh status           # quickfix info + current greeting
#   ./scripts/hotfix-kotlin-so.sh clean-patch      # remove device quickfix patches
#   ./scripts/hotfix-kotlin-so.sh help
set -euo pipefail

_script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$_script_dir/.." && pwd -P)"
cd "$ROOT"
export HARMONY_DEV_ROOT="$ROOT"

# shellcheck disable=SC1091
source "$_script_dir/lib/harmony-dev-env.sh"

KOTLIN_FILE="$ROOT/kotlinApp/src/ohosArm64Main/kotlin/helloworld.kt"
C2K_SO="$ROOT/harmonyApp/entry/libs/arm64-v8a/libc2k.so"
HQF="$ENTRY_OUT/entry-default-signed.hqf"
LOG_TAG="HOTFIX_TEST"
BASELINE_GREETING="Hello from Kotlin/Native"
HILOG_RETRIES="${HILOG_RETRIES:-8}"
HILOG_SLEEP_SEC="${HILOG_SLEEP_SEC:-2}"

usage() {
  cat <<EOF
Kotlin/Native SO hotfix (no full HAP rebuild)

Commands:
  install              Uninstall, clear quickfix, full debug HAP install + baseline check
  apply [message]      Build libc2k.so, assembleDevHqf, bm quickfix, verify greeting
                       If [message] is given, patch helloworld.kt return string first.
                       If omitted, uses the string already in helloworld.kt.
  verify [message]     Restart app and check hilog greeting (default: read from helloworld.kt)
  status               Show bm quickfix -q and current device greeting
  clean-patch          bm quickfix -r on device (keeps installed HAP)
  help                 Show this help

Environment:
  HILOG_RETRIES        Poll count for hilog (default: $HILOG_RETRIES)
  HILOG_SLEEP_SEC      Seconds between hilog polls (default: $HILOG_SLEEP_SEC)

Examples:
  ./scripts/hotfix-kotlin-so.sh install
  ./scripts/hotfix-kotlin-so.sh apply "Hello from Kotlin hotfix"
  # or edit kotlinApp/.../helloworld.kt yourself, then:
  ./scripts/hotfix-kotlin-so.sh apply
EOF
}

log() { printf '==> %s\n' "$*"; }

clear_device_quickfix() {
  hdc shell bm quickfix -r -b "$BUNDLE" 2>/dev/null || true
}

read_kotlin_greeting() {
  python3 - "$KOTLIN_FILE" <<'PY'
import re, sys
text = open(sys.argv[1]).read()
m = re.search(r'fun helloworld\(\): String = "([^"]*)"', text)
if not m:
    raise SystemExit("greeting string not found in helloworld.kt")
print(m.group(1))
PY
}

patch_kotlin_greeting() {
  local msg="$1"
  python3 - "$KOTLIN_FILE" "$msg" <<'PY'
import re, sys
path, msg = sys.argv[1], sys.argv[2]
text = open(path).read()
new = re.sub(
    r'fun helloworld\(\): String = "[^"]*"',
    f'fun helloworld(): String = "{msg}"',
    text,
    count=1,
)
if new == text:
    raise SystemExit(f"Could not patch greeting in {path}")
open(path, "w").write(new)
PY
  log "Patched helloworld.kt -> \"$msg\""
}

capture_greeting_line() {
  local attempt line
  hdc shell aa force-stop "$BUNDLE" >/dev/null 2>&1 || true
  hdc shell hilog -r >/dev/null 2>&1 || true
  sleep 1
  hdc shell aa start -a "$ABILITY" -b "$BUNDLE" >/dev/null 2>&1 || true
  for ((attempt = 1; attempt <= HILOG_RETRIES; attempt++)); do
    sleep "$HILOG_SLEEP_SEC"
    line="$(hdc shell "hilog -x | grep ${LOG_TAG}" 2>/dev/null | tr -d '\r' | grep 'greeting=' | tail -1 || true)"
    if [[ -n "$line" ]]; then
      echo "$line"
      return 0
    fi
  done
  echo ""
  return 1
}

greeting_value_from_line() {
  sed -n 's/.*greeting=\(.*\)/\1/p' | tr -d '\r'
}

expect_greeting() {
  local label="$1"
  local expected="$2"
  local line actual
  line="$(capture_greeting_line)" || true
  if [[ -z "$line" ]]; then
    echo "FAIL: $label (no ${LOG_TAG} greeting in hilog)" >&2
    exit 1
  fi
  echo "$line"
  actual="$(echo "$line" | greeting_value_from_line)"
  if [[ "$actual" == "$expected" ]]; then
    log "PASS: $label (greeting=$expected)"
  else
    echo "FAIL: $label (expected greeting=$expected, got greeting=$actual)" >&2
    exit 1
  fi
}

show_quickfix_status() {
  log "bm quickfix -q -b $BUNDLE"
  hdc shell bm quickfix -q -b "$BUNDLE" 2>&1 | tr -d '\r' || true
}

build_kotlin_so_only() {
  log "Build & publish libc2k.so (Gradle only, no assembleHap)"
  ./gradlew :kotlinApp:publishDebugBinariesToHarmonyApp --no-daemon
  [[ -f "$C2K_SO" ]] || { echo "error: missing $C2K_SO" >&2; exit 1; }
  ls -la "$C2K_SO"
}

pack_hqf() {
  log "assembleDevHqf (HQF patch package, not assembleHap)"
  hvigorw --mode module -p module=entry@default -p product=default -p buildMode=debug assembleDevHqf --no-daemon
  [[ -f "$HQF" ]] || { echo "error: missing $HQF" >&2; exit 1; }
  ls -la "$HQF"
}

push_hqf() {
  local tmp="data/local/tmp/kotlin_hotfix_$$"
  log "bm quickfix install -> device"
  hdc shell "rm -rf $tmp && mkdir -p $tmp"
  hdc file send "$HQF" "$tmp/"
  local out rc=0
  out="$(hdc shell bm quickfix -a -f "$tmp" -d -o 2>&1 | tr -d '\r')" || rc=$?
  echo "$out"
  hdc shell "rm -rf $tmp" || true
  # Some device builds print errno 9568392 yet still apply the patch; confirm via query + hilog.
  if [[ $rc -ne 0 ]]; then
    log "warn: bm quickfix exit $rc (will verify via quickfix query + hilog)"
  fi
  if echo "$out" | grep -qi 'success\|successfully'; then
    log "quickfix command reported success"
  fi
}

cmd_install() {
  require_device
  log "Full install baseline HAP"
  clear_device_quickfix
  hdc uninstall "$BUNDLE" 2>/dev/null || true
  clear_device_quickfix
  ./gradlew :kotlinApp:startHarmonyAppDebug --rerun-tasks --no-daemon
  expect_greeting "baseline after install" "$BASELINE_GREETING"
}

cmd_apply() {
  require_device
  local msg="${1:-}"
  if [[ -n "$msg" ]]; then
    patch_kotlin_greeting "$msg"
  fi
  local expected
  expected="$(read_kotlin_greeting)"
  build_kotlin_so_only
  pack_hqf
  push_hqf
  show_quickfix_status
  expect_greeting "after kotlin so hotfix" "$expected"
  log "Done. Device greeting: $expected"
}

cmd_verify() {
  require_device
  local expected="${1:-$(read_kotlin_greeting)}"
  expect_greeting "verify" "$expected"
}

cmd_status() {
  require_device
  show_quickfix_status
  echo ""
  log "Current device greeting (cold start):"
  local line
  line="$(capture_greeting_line)" || true
  if [[ -n "$line" ]]; then
    echo "$line"
  else
    echo "(no ${LOG_TAG} greeting found in hilog)"
  fi
  echo ""
  log "helloworld.kt expects: $(read_kotlin_greeting)"
}

cmd_clean_patch() {
  require_device
  log "Remove quickfix patches for $BUNDLE"
  clear_device_quickfix
  show_quickfix_status
}

main() {
  [[ $# -ge 1 ]] || usage
  case "$1" in
    install)     cmd_install ;;
    apply)       shift; cmd_apply "${1:-}" ;;
    verify)      shift; cmd_verify "${1:-}" ;;
    status)      cmd_status ;;
    clean-patch) cmd_clean_patch ;;
    help|-h|--help) usage ;;
    *) echo "unknown command: $1" >&2; usage ;;
  esac
}

main "$@"
