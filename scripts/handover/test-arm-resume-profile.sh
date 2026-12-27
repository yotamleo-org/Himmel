#!/usr/bin/env bash
# test-arm-resume-profile.sh -- arm-resume.sh's relaunched claude
# runs under a role-matched plugin profile (--settings <file>), never the
# operator's full plugin set. Dry-run only: no real scheduler, no network.
# Covers: role inferred from the handover doc, the explicit --profile override,
# the chief doc -> chief rule, the fail-closed refusal (rc 2) on an unknown
# profile, and the --settings arg in the at / crontab launch body.
# Usage: bash scripts/handover/test-arm-resume-profile.sh   (bash 3.2-safe)
set -uo pipefail
export HEADED_ARM_CPUSLICE=off

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ARM="$SCRIPT_DIR/arm-resume.sh"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/arm-resume-profile.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
. "$SCRIPT_DIR/../lib/fleet-slots-shield.sh"
fleet_slots_shield "$TMP" || exit 1
export ARM_RESUME_LOG_DIR="$TMP/arm-logs"
export CADENCE_USAGE_CACHE="$TMP/bank-cache.json" CLAUDE_USAGE_CACHE="$TMP/bank-cache.json"
export SKILL_TELEMETRY_DIR="$TMP/telemetry"
export WORKSPACE_TRUST_CONFIG="$TMP/claude-trust.json"
export HIMMEL_FLOW_RUNS_LEDGER="$TMP/flow-runs.jsonl"
export HIMMEL_PROFILE_SETTINGS_DIR="$TMP/profiles"
unset HIMMEL_HEADROOM_PROXY HEADROOM_BIN 2>/dev/null || true

FAILED=0
assert_rc() {
    if [ "$3" = "$2" ]; then echo "PASS $1 (rc=$3)"; else echo "FAIL $1 -- expected rc=$2, got rc=$3"; FAILED=$((FAILED + 1)); fi
}
assert_contains() {
    case "$3" in
        *"$2"*) echo "PASS $1" ;;
        *) echo "FAIL $1 -- output missing: $2"; printf '%s\n' "$3" | head -8 | sed 's/^/    got: /'; FAILED=$((FAILED + 1)) ;;
    esac
}
assert_not_contains() {
    case "$3" in
        *"$2"*) echo "FAIL $1 -- output unexpectedly contains: $2"; FAILED=$((FAILED + 1)) ;;
        *) echo "PASS $1" ;;
    esac
}

WORK_REPO="$TMP/work-repo"; mkdir -p "$WORK_REPO"; git init -q "$WORK_REPO"
HANDOVER_DIR="$TMP/statedocs/handovers"; mkdir -p "$HANDOVER_DIR"; git init -q "$TMP/statedocs"
export HANDOVER_DIR
future_time() { python3 -c 'import datetime; print((datetime.datetime.now()+datetime.timedelta(minutes=30)).strftime("%H:%M"))'; }

make_doc() {
    local path="$HANDOVER_DIR/$1"; shift
    { printf -- '---\nsession_kind: test\nresume_cwd: %s\n---\n' "$WORK_REPO"; printf '%s\n' "$@"; } > "$path"
    printf '%s' "$path"
}

STUB="$TMP/stub"; mkdir -p "$STUB"
for t in schtasks atq at claude; do printf '#!/usr/bin/env bash\nexit 0\n' > "$STUB/$t"; done
printf '#!/usr/bin/env bash\nexit 1\n' > "$STUB/powershell"
chmod +x "$STUB"/*

arm() { PATH="$STUB:$PATH" bash "$ARM" --time "$(future_time)" --dry-run "$@" 2>&1; }

# shellcheck disable=SC2016  # backticks are literal doc text
WORKER=$(make_doc handover-worker.md '# worker doc' 'Your RETASK token is `M-X-1`.')
out=$(arm --handover "$WORKER"); rc=$?
assert_rc "T1 worker doc dry-run" 0 "$rc"
assert_contains "T1 relaunch carries --settings" "--settings " "$out"
assert_contains "T1 worker doc -> worker-impl profile file" "/worker-impl.json" "$out"

CON=$(make_doc handover-chief.md '# CHIEF handover' 'body')
out=$(arm --handover "$CON"); rc=$?
assert_rc "T2 chief doc dry-run" 0 "$rc"
assert_contains "T2 chief doc -> chief profile file" "/chief.json" "$out"

# shellcheck disable=SC2016  # backticks are literal doc text
EXP=$(make_doc handover-explicit.md '# worker doc' 'profile: design' 'Your RETASK token is `M-X-2`.')
out=$(arm --handover "$EXP"); rc=$?
assert_rc "T3 explicit-profile doc dry-run" 0 "$rc"
assert_contains "T3 doc profile line selects design" "/design.json" "$out"
assert_not_contains "T3 not the inferred worker-impl" "/worker-impl.json" "$out"

out=$(arm --handover "$EXP" --profile bare); rc=$?
assert_rc "T4 --profile override dry-run" 0 "$rc"
assert_contains "T4 --profile selects bare" "/bare.json" "$out"
assert_not_contains "T4 doc profile line overridden" "/design.json" "$out"

out=$(arm --handover "$WORKER" --profile no-such-profile); rc=$?
assert_rc "T5 unknown profile refuses the arm" 2 "$rc"
assert_contains "T5 refusal names the profile" "no-such-profile" "$out"

PLAIN=$(make_doc handover-plain.md '# plain notes')
out=$(arm --handover "$PLAIN"); rc=$?
assert_rc "T6 plain doc dry-run" 0 "$rc"
assert_contains "T6 plain doc -> user profile file" "/user.json" "$out"

# shellcheck disable=SC2016  # backticks are literal doc text
NEWW=$(make_doc handover-worker-nonce.md '# worker doc' 'Your RETASK nonce is `M-X-3`.')
out=$(arm --handover "$NEWW"); rc=$?
assert_rc "T8 RETASK-nonce worker doc dry-run" 0 "$rc"
assert_contains "T8 RETASK-nonce worker doc -> worker-impl profile file" "/worker-impl.json" "$out"

PROSE=$(make_doc handover-prose.md '# plain notes' 'Per-worker RETASK nonces use the phrase "Your RETASK nonce is".')
out=$(arm --handover "$PROSE"); rc=$?
assert_rc "T9 prose-only doc dry-run" 0 "$rc"
assert_contains "T9 prose naming RETASK nonces is not a worker doc" "/user.json" "$out"

LEGF=$(find "$TMP/profiles" -name worker-impl.json -type f | head -1)
# shellcheck disable=SC2015  # echo cannot fail; A && B || C is the intended guard
[ -f "$LEGF" ] && grep -q '"enabledPlugins"' "$LEGF" \
    && echo "PASS T7 resolved settings file written" \
    || { echo "FAIL T7 resolved settings file missing or malformed"; FAILED=$((FAILED + 1)); }

if [ "$FAILED" -gt 0 ]; then echo "---"; echo "FAIL $FAILED case(s)"; exit 1; fi
echo "---"; echo "ALL PASS"
