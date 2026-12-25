#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Build an isolated Artemis lab app and run either the full SelfTest suite or specific groups.
# Never alters /Applications/Artemis.app or user data (uses dev.findles.Artemis.<ID>).
#
# Usage:
#   scripts/test.sh [options] [all | <group>...]
#
# Arguments:
#   all                   Run all standard SelfTest groups (plumbing + withExtensions) [default]
#   <group>...            Run one or more specific groups (space- or comma-separated)
#
# Options:
#   --list                List all plumbing, withExtensions, and opt-in SelfTest groups
#   --with-optin          Run standard suite plus interactive opt-in window/fullscreen groups
#   --isolate             Run each selected group in its own fresh app launch
#   --chunk <k>/<n>       Run 1-based chunk k of n from standard (or selected) groups
#   --impacted [base]     Select groups changed relative to <base> via tools/test-impact.py (default: main)
#   --build-only          Build and sign the isolated lab app without running tests
#   --no-build            Reuse existing .build/<ID>/Artemis <ID>.app
#   --clean               Remove cached lab state for dev.findles.Artemis.<ID> before running
#   --release             Build Release configuration with ARTEMIS_LAB enabled instead of Debug
#   --id <ID>             Lab identifier / isolated container suffix (default: TestLab)
#   --allow-known-failures Allow failures listed in tools/selftest-known-failures
#   -h, --help            Show this help
set -euo pipefail

cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

LAB_ID="TestLab"
CONFIG="Debug"
DO_BUILD=1
DO_RUN=1
DO_CLEAN=0
DO_LIST=0
WITH_OPTIN=0
ISOLATE=0
ALLOW_KNOWN=0
CHUNK_SPEC=""
IMPACTED_BASE=""
USE_IMPACTED=0
RAW_GROUPS=()

usage() {
  sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'
  exit "${1:-0}"
}

while (($#)); do
  case "$1" in
    --list) DO_LIST=1; DO_BUILD=0; DO_RUN=0 ;;
    --with-optin) WITH_OPTIN=1 ;;
    --isolate) ISOLATE=1 ;;
    --chunk)
      [[ $# -ge 2 && "$2" =~ ^[0-9]+/[0-9]+$ ]] || { echo "test.sh: --chunk requires K/N (e.g. 1/3)" >&2; exit 2; }
      CHUNK_SPEC="$2"
      shift
      ;;
    --impacted)
      USE_IMPACTED=1
      if [[ $# -ge 2 && "$2" != -* ]]; then
        IMPACTED_BASE="$2"
        shift
      else
        IMPACTED_BASE="main"
      fi
      ;;
    --build-only) DO_RUN=0 ;;
    --no-build) DO_BUILD=0 ;;
    --clean) DO_CLEAN=1 ;;
    --release) CONFIG="Release" ;;
    --id)
      [[ $# -ge 2 ]] || { echo "test.sh: --id requires an argument" >&2; exit 2; }
      LAB_ID="$2"
      shift
      ;;
    --allow-known-failures) ALLOW_KNOWN=1 ;;
    -h|--help) usage 0 ;;
    -*)
      echo "test.sh: unknown option: $1" >&2
      usage 2
      ;;
    *)
      IFS=',' read -r -a parts <<<"$1"
      for part in "${parts[@]}"; do
        [[ -n "$part" ]] && RAW_GROUPS+=("$part")
      done
      ;;
  esac
  shift
done

parse_groups() {
  python3 - "$1" <<'PY'
import re, sys

mode = sys.argv[1]
with open("Artemis/models/SelfTest.swift") as f:
    text = f.read()

start = text.index("static func run(manager: TabManager)")
end = text.index("forgetTestTraces(manager)", start)
body = text[start:end]

def extract_array(marker):
    idx = body.index(marker)
    sub = body[idx:]
    end_idx = sub.index("\n        ]")
    return re.findall(r'^\s*\(?\s*"([a-z0-9]+)",', sub[:end_idx], re.M)

plumbing = extract_array("let plumbing:")
with_ext = extract_array("let withExtensions:")
optin = [
    g for g in re.findall(r'groups\.contains\("([a-z0-9]+)"\)', body)
    if g not in plumbing and g not in with_ext
]
extras = [
    "demo-boosts", "demo-devtools", "demo-webapps", "demo-intelligence",
    "demo-agent", "demo-capture", "demo-easels",
    "without-webapps", "without-intelligence", "without-agent",
    "without-capture", "without-easels",
]
for e in extras:
    if e not in optin:
        optin.append(e)

if mode == "list":
    print(f"Standard plumbing ({len(plumbing)}):")
    print("  " + " ".join(plumbing))
    print(f"\nStandard withExtensions ({len(with_ext)}):")
    print("  " + " ".join(with_ext))
    print(f"\nOpt-in / special ({len(optin)}):")
    print("  " + " ".join(optin))
elif mode == "standard":
    print("\n".join(plumbing + with_ext))
elif mode == "all_valid":
    print("\n".join(plumbing + with_ext + optin))
PY
}

if (( DO_LIST )); then
  parse_groups list
  exit 0
fi

resolve_identity() {
  if [[ -n "${ARTEMIS_SIGN_IDENTITY:-}" ]]; then
    printf '%s\n' "$ARTEMIS_SIGN_IDENTITY"
    return
  fi
  local top common file
  top=$(git rev-parse --show-toplevel 2>/dev/null || true)
  common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)
  for file in ${top:+"$top/.signing-identity"} ${common:+"$common/../.signing-identity"}; do
    if [[ -f "$file" ]]; then
      cat "$file"
      return
    fi
  done
  security find-identity -v -p codesigning 2>/dev/null \
    | grep -E '"(Apple Development|Mac Developer):' \
    | head -n 1 \
    | sed -E 's/.*"([^"]+)".*/\1/' || true
}

IDENTITY=$(resolve_identity)
if [[ -z "$IDENTITY" ]]; then
  echo "test.sh: no Apple Development / Mac Developer signing identity found in Keychain." >&2
  echo "Set ARTEMIS_SIGN_IDENTITY or create .signing-identity (tools/addons/pack.sh requires a real certificate)." >&2
  exit 1
fi
export ARTEMIS_SIGN_IDENTITY="$IDENTITY"

BID="dev.findles.Artemis.$LAB_ID"
APP=".build/$LAB_ID/Artemis $LAB_ID.app"
EXE="$PWD/$APP/Contents/MacOS/Artemis $LAB_ID"
LOG="$HOME/Library/Logs/Artemis/artemis-selftest-$LAB_ID.log"
BENCH_OUT="/private/tmp/artemis-perf"

if (( USE_IMPACTED )); then
  if (( ${#RAW_GROUPS[@]} )); then
    echo "test.sh: cannot combine --impacted with explicit group names" >&2
    exit 2
  fi
  selected=$(python3 tools/test-impact.py select --base "$IMPACTED_BASE" -v | tee /dev/stderr | tail -n 1)
  if [[ "$selected" == "none" ]]; then
    echo "test.sh: no impacted SelfTest groups for changes vs $IMPACTED_BASE"
    exit 0
  elif [[ "$selected" != "1" ]]; then
    IFS=',' read -r -a RAW_GROUPS <<<"$selected"
  fi
fi

# Determine requested group spec(s)
SELFTEST_MODE="all"
SELECTED_GROUPS=()
if (( ${#RAW_GROUPS[@]} )); then
  if [[ "${#RAW_GROUPS[@]}" -eq 1 && "${RAW_GROUPS[0]}" == "all" ]]; then
    SELFTEST_MODE="all"
  else
    SELFTEST_MODE="specific"
    valid_list=$(parse_groups all_valid)
    for g in "${RAW_GROUPS[@]}"; do
      g_lower=$(printf '%s' "$g" | tr '[:upper:]' '[:lower:]')
      if ! grep -Fxq "$g_lower" <<<"$valid_list"; then
        echo "test.sh: unknown SelfTest group '$g' (run 'scripts/test.sh --list' to inspect groups)" >&2
        exit 2
      fi
      SELECTED_GROUPS+=("$g_lower")
    done
  fi
fi

stop_lab() {
  pkill -f "^$EXE" 2>/dev/null || true
  for _ in {1..15}; do
    pgrep -qf "^$EXE" || return 0
    sleep 0.2
  done
  pkill -9 -f "^$EXE" 2>/dev/null || true
}

if (( DO_CLEAN )); then
  echo "==> Cleaning isolated lab state ($BID)"
  stop_lab
  defaults delete "$BID" 2>/dev/null || true
  (( DO_BUILD )) && rm -rf ".build/$LAB_ID"
  rm -rf \
    "$LOG" \
    "$HOME/Library/Logs/Artemis"/*-"$LAB_ID".* \
    "$HOME/Library/WebKit/$BID" \
    "$HOME/Library/Caches/$BID" \
    "$HOME/Library/HTTPStorages/$BID" \
    "$HOME/Library/HTTPStorages/$BID.binarycookies" \
    "$HOME/Library/Application Support/$BID" \
    "$HOME/Library/Preferences/$BID.plist" \
    "$HOME/Library/Saved Application State/$BID.savedState"
fi

if (( DO_BUILD )); then
  echo "==> Building isolated lab app ($LAB_ID, $CONFIG)"
  if [[ "$CONFIG" == "Release" ]]; then
    rm -f ".build/Build/Products/Release/Artemis.app/Contents/MacOS/Artemis"
    xcodebuild -scheme Artemis -configuration Release -destination 'platform=macOS' -derivedDataPath .build \
      'SWIFT_ACTIVE_COMPILATION_CONDITIONS=ARTEMIS_LAB $(inherited)' build \
      | grep -E "error:|BUILD" | tee /dev/stderr | grep -q "BUILD SUCCEEDED"
    PERF_ID="$LAB_ID" PERF_CONFIG="Release" tools/perflab.sh --copy
  else
    PERF_ID="$LAB_ID" PERF_CONFIG="Debug" tools/perflab.sh
  fi
fi

if (( ! DO_RUN )); then
  echo "Built lab app: $APP"
  exit 0
fi

[[ -x "$EXE" ]] || { echo "test.sh: lab executable missing at $EXE (omit --no-build)" >&2; exit 1; }
mkdir -p "$BENCH_OUT" "$(dirname "$LOG")"
ABS_APP="$PWD/$APP"

alert_user() {
  echo ""
  echo ">>> ATTENTION: Artemis SelfTest is about to start — please leave keyboard and mouse untouched! <<<"
  if [[ -f /System/Library/Sounds/Hero.aiff ]]; then
    for _ in 1 2 3; do
      afplay /System/Library/Sounds/Hero.aiff 2>/dev/null || break
      sleep 0.15
    done
  else
    osascript -e 'beep 3' 2>/dev/null || printf '\a\a\a'
  fi
  sleep 2
}

check_known_failures() {
  local log_file="$1"
  local fail_lines=()
  while IFS= read -r line; do
    fail_lines+=("$line")
  done < <(grep '^FAIL ' "$log_file" || true)

  if (( ! ${#fail_lines[@]} )); then
    return 0
  fi
  if (( ! ALLOW_KNOWN )); then
    return 1
  fi

  local known=()
  if [[ -f tools/selftest-known-failures ]]; then
    while IFS= read -r k; do
      [[ -n "$k" && "$k" != \#* ]] && known+=("$k")
    done < tools/selftest-known-failures
  fi

  local unexpected=0
  local title matched
  for line in "${fail_lines[@]}"; do
    title="${line#FAIL }"
    title="${title%% — *}"
    matched=0
    for k in "${known[@]+"${known[@]}"}"; do
      if [[ "$title" == "$k" ]]; then
        matched=1
        break
      fi
    done
    if (( ! matched )); then
      echo "Unexpected failure: $line" >&2
      unexpected=1
    fi
  done
  return "$unexpected"
}

run_invocation() {
  local spec="$1"
  local label="$2"
  echo ""
  echo "==> Running SelfTest [$label] (ARTEMIS_SELFTEST=$spec)"
  stop_lab
  rm -f "$LOG"

  trap 'stop_lab; exit 130' INT TERM
  local status=0
  open -W -n --env "ARTEMIS_SELFTEST=$spec" --env "ARTEMIS_DIAG=perf" --env "ARTEMIS_BENCH_DIR=$BENCH_OUT" "$ABS_APP" || status=$?
  trap - INT TERM

  if [[ ! -f "$LOG" ]]; then
    echo "test.sh: log not created at $LOG (exit $status)" >&2
    return 1
  fi
  if ! grep -q '^done ' "$LOG"; then
    echo "test.sh: suite [$label] did not finish with a 'done' line (exit $status)" >&2
    tail -n 30 "$LOG" >&2
    return 1
  fi

  local summary
  summary=$(grep -E '^[0-9]+ passed, [0-9]+ failed$' "$LOG" | tail -n 1 || true)
  echo "Result [$label]: ${summary:-missing summary} (log: $LOG)"

  if (( status != 0 )); then
    echo "test.sh: app exited with status $status" >&2
    return "$status"
  fi
  if ! check_known_failures "$LOG"; then
    echo "Failures in [$label]:" >&2
    grep '^FAIL ' "$LOG" >&2 || true
    return 1
  fi
  return 0
}

if [[ -n "$CHUNK_SPEC" ]]; then
  k="${CHUNK_SPEC%/*}"
  n="${CHUNK_SPEC#*/}"
  (( n >= 1 && k >= 1 && k <= n )) || { echo "test.sh: invalid --chunk '$CHUNK_SPEC' (expected 1 <= K <= N)" >&2; exit 2; }
  source_groups=()
  if [[ "$SELFTEST_MODE" == "all" ]]; then
    while IFS= read -r g; do [[ -n "$g" ]] && source_groups+=("$g"); done < <(parse_groups standard)
  else
    source_groups=("${SELECTED_GROUPS[@]}")
  fi
  total=${#source_groups[@]}
  start=$(( (k - 1) * total / n ))
  end=$(( k * total / n ))
  SELECTED_GROUPS=()
  for (( idx=start; idx<end; idx++ )); do
    SELECTED_GROUPS+=("${source_groups[$idx]}")
  done
  if (( ! ${#SELECTED_GROUPS[@]} )); then
    echo "test.sh: chunk $CHUNK_SPEC is empty for $total groups"
    exit 0
  fi
  SELFTEST_MODE="specific"
fi

RUN_SPECS=()
RUN_LABELS=()

if (( ISOLATE )); then
  if [[ "$SELFTEST_MODE" == "all" ]]; then
    while IFS= read -r g; do
      [[ -n "$g" ]] && { RUN_SPECS+=("$g"); RUN_LABELS+=("$g"); }
    done < <(parse_groups standard)
  else
    for g in "${SELECTED_GROUPS[@]}"; do
      RUN_SPECS+=("$g")
      RUN_LABELS+=("$g")
    done
  fi
else
  if [[ "$SELFTEST_MODE" == "all" ]]; then
    RUN_SPECS+=("1")
    RUN_LABELS+=("standard suite")
  else
    joined=$(IFS=,; echo "${SELECTED_GROUPS[*]}")
    RUN_SPECS+=("$joined")
    RUN_LABELS+=("$joined")
  fi
fi

if (( WITH_OPTIN )); then
  # Interactive opt-in groups safe to run locally without external lab servers or demo loops
  for g in lightsfullscreen fullscreenescape lobbyfullscreen windowless; do
    RUN_SPECS+=("$g")
    RUN_LABELS+=("opt-in: $g")
  done
fi

alert_user
overall=0
for idx in "${!RUN_SPECS[@]}"; do
  if ! run_invocation "${RUN_SPECS[$idx]}" "${RUN_LABELS[$idx]}"; then
    overall=1
    if (( ISOLATE )); then
      echo "Stopping after failure in [${RUN_LABELS[$idx]}]." >&2
      break
    fi
  fi
done

exit "$overall"
