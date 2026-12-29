#!/usr/bin/env bash
# test-arm-resume-tier.sh — Fable-tier arm guard.
#
# Operator ruling 30: "we shouldn't arm fable unless theres a good reason" /
# "make sure this is STRUCTURAL otherwise it won't work". arm-resume.sh's
# --model passthrough is opt-in, so an unpinned arm relaunches
# on the operator's default model (Fable) — expensive, and wrong outside the
# judgment lane. This suite exercises the guard: an unpinned non-chief arm
# now defaults to opus; an explicit Fable-family --model on a non-chief arm
# is refused (rc=20) unless paired with --fable-ok; a *-chief.md handover
# (ruling 25 — a chief arm may pin Fable) is exempt from both.
#
# Uses --dry-run throughout so no real scheduler job is ever created. Harness
# shields, helpers, and the scheduler stub are copied from
# scripts/handover/test-arm-resume.sh (do not invent a new hermetic pattern).
set -uo pipefail
export HEADED_ARM_CPUSLICE=off

ARM="$(cd "$(dirname "$0")" && pwd)/arm-resume.sh"
[ -x "$ARM" ] || chmod +x "$ARM"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/arm-resume-tier.XXXXXX") || {
    echo "ERR test-arm-resume-tier: mktemp -d failed" >&2
    exit 1
}
trap 'rm -rf "$TMP"' EXIT
. "$(dirname "$ARM")/../lib/fleet-slots-shield.sh"
fleet_slots_shield "$TMP" || exit 1

export SKILL_TELEMETRY_DIR="$TMP/telemetry-default"
unset SKILL_TELEMETRY_DISABLE 2>/dev/null || true
unset ARM_NAME_TEMPLATE 2>/dev/null || true
unset RESUME_SLOT_THRESHOLD 2>/dev/null || true
unset CR_REQUIRE_CROSS_MODEL CR_FLOOR_FALLBACK 2>/dev/null || true
export WORKER_BRIDGE_ROOT="$TMP/worker-bridge-shield"
export WORKSPACE_TRUST_CONFIG="$TMP/claude-trust.json"
export HIMMEL_FLOW_RUNS_LEDGER="$TMP/flow-runs.jsonl"
export ARM_TEMP_CWD_OK=1
export ARM_RESUME_DOTENV_ROOT="$TMP/dotenv-shield"
export HIMMEL_ROUTE_LEDGER="$TMP/route-ledger.jsonl"
mkdir -p "$ARM_RESUME_DOTENV_ROOT"
export HIMMEL_POLICY_FOLLOWS_HOME=1
POLICY_HOME="$TMP/policy-home"
mkdir -p "$POLICY_HOME/.himmel"
export HOME="$POLICY_HOME"
unset ARMAUTOMERGE CR_MERGE_GATE_OK 2>/dev/null || true

assert_rc() {
    local label="$1" expected="$2" actual="$3"
    if [ "$actual" = "$expected" ]; then
        echo "PASS $label (rc=$actual)"
    else
        echo "FAIL $label — expected rc=$expected, got rc=$actual"
        FAILED=$((FAILED + 1))
    fi
}

assert_contains() {
    local label="$1" needle="$2" haystack="$3"
    case "$haystack" in
        *"$needle"*) echo "PASS $label" ;;
        *) echo "FAIL $label — output missing: $needle"; FAILED=$((FAILED + 1)) ;;
    esac
}

assert_model_flag() {
    local label="$1" model="$2" haystack="$3"
    case "$haystack" in
        *"--model $model "*|*"--model \"$model\""*) echo "PASS $label" ;;
        *) echo "FAIL $label — output missing: --model $model (bare or double-quoted)"; FAILED=$((FAILED + 1)) ;;
    esac
}

assert_managed_launch() {
    local label="$1" flags=" --model $2 --autocompact auto --effort medium " output="$3"
    case "$output" in
        *' -- bash -c '*'\ --model\ '*) flags=$(printf '%q' "$flags") ;;
    esac
    assert_contains "$label" "$flags" "$output"
}

assert_not_contains() {
    local label="$1" needle="$2" haystack="$3"
    case "$haystack" in
        *"$needle"*) echo "FAIL $label — output unexpectedly contains: $needle"; FAILED=$((FAILED + 1)) ;;
        *) echo "PASS $label" ;;
    esac
}

assert_not_matches() {
    local label="$1" pattern="$2" haystack="$3" status
    grep -Eq "$pattern" <<<"$haystack"
    status=$?
    case "$status" in
        0) echo "FAIL $label — output unexpectedly matches: $pattern"; FAILED=$((FAILED + 1)) ;;
        1) echo "PASS $label" ;;
        *) echo "FAIL $label — grep could not evaluate the pattern (exit $status): $pattern"; FAILED=$((FAILED + 1)) ;;
    esac
}

FAILED=0

WORK_REPO="$TMP/work-repo"
mkdir -p "$WORK_REPO"
git init -q "$WORK_REPO"

HANDOVER_DIR="$TMP/statedocs/handovers"
mkdir -p "$HANDOVER_DIR"
git init -q "$TMP/statedocs"

_FT_FILE="$TMP/future-time.cache"
future_time() {
    local _now _target _value
    _now=$(date +%s)
    _target=0; _value=""
    [ -s "$_FT_FILE" ] && read -r _target _value < "$_FT_FILE"
    if [ -z "$_value" ] || [ "$(( _target - _now ))" -lt 600 ]; then
        _target=$(( _now + 1800 ))
        _value=$(python3 -c "import datetime,sys; print(datetime.datetime.fromtimestamp(int(sys.argv[1])).strftime('%H:%M'))" "$_target")
        printf '%s %s\n' "$_target" "$_value" > "$_FT_FILE"
    fi
    printf '%s' "$_value"
}

make_handover() {
    local base="${1:-handover-$RANDOM.md}"
    local path="$HANDOVER_DIR/$base"
    {
        printf -- '---\n'
        printf 'session_kind: test\n'
        printf 'resume_cwd: %s\n' "$WORK_REPO"
        printf -- '---\n'
        printf '# Test handover\n'
        [ -z "${2:-}" ] || printf '%s\n' "$2"
    } > "$path"
    printf '%s' "$path"
}

SCHED_STUB="$TMP/sched-stub"
mkdir -p "$SCHED_STUB"
cat > "$SCHED_STUB/schtasks" <<EOF
#!/usr/bin/env bash
db="$TMP/sched-stub.tasks"
cmd="\${1:-}"; shift || true
tn=""
while [ \$# -gt 0 ]; do
    case "\$1" in
        /tn)   tn="\${2:-}"; shift 2 ;;
        /tn=*) tn="\${1#/tn=}"; shift ;;
        *)     shift ;;
    esac
done
case "\$cmd" in
    /query)
        [ -f "\$db" ] || exit 0
        while IFS= read -r t; do
            [ -n "\$t" ] && printf '"\\\\%s","2026-01-01","Ready"\\n' "\$t"
        done < "\$db"
        exit 0 ;;
    /create|/delete)
        if [ -f "\$db" ]; then
            grep -vFx "\$tn" "\$db" > "\$db.tmp" 2>/dev/null || : > "\$db.tmp"
            mv "\$db.tmp" "\$db"
        fi
        [ "\$cmd" = /create ] && printf '%s\\n' "\$tn" >> "\$db"
        exit 0 ;;
    *) exit 0 ;;
esac
EOF
cat > "$SCHED_STUB/atq" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
cat > "$SCHED_STUB/crontab" <<'EOF'
#!/bin/sh
[ "$1" = -l ] || exit 2
exit 0
EOF
cat > "$SCHED_STUB/at" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
cat > "$SCHED_STUB/powershell" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
cat > "$SCHED_STUB/claude" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$SCHED_STUB/schtasks" "$SCHED_STUB/atq" "$SCHED_STUB/at" "$SCHED_STUB/claude" "$SCHED_STUB/powershell" "$SCHED_STUB/crontab"

run_arm() {
    SCHTASKS_CMD="$SCHED_STUB/schtasks" PATH="$SCHED_STUB:$PATH" bash "$ARM" "$@"
}

plant_policy() {
    printf '{"policy":%s}\n' "$1" > "$POLICY_HOME/.himmel/config.json"
}
arm_policy_row() {
    local ho
    ho=$(make_handover)
    run_arm --time "$(future_time)" --handover "$ho" --dry-run 2>&1
}
out=$(arm_policy_row)
assert_contains "z1: with no scratch policy the arm reads none, whatever the real station has" "no ~/.himmel/config.json" "$out"
plant_policy '{"ARMAUTOMERGE":"1"}'
out=$(arm_policy_row)
assert_contains "z2: ARMAUTOMERGE=1 planted in the scratch policy reaches the arm" "arm-resume: automerge=1 " "$out"
plant_policy '{"ARMAUTOMERGE":"0"}'
out=$(arm_policy_row)
assert_contains "z3: ARMAUTOMERGE=0 planted in the scratch policy reaches the arm" "arm-resume: automerge=0 " "$out"
plant_policy '{"CR_REQUIRE_CROSS_MODEL":"1"}'
out=$(arm_policy_row)
assert_contains "z4: CR_REQUIRE_CROSS_MODEL=1 planted alone makes the arm warn" "CR_REQUIRE_CROSS_MODEL is on and CR_FLOOR_FALLBACK is not set" "$out"
plant_policy '{"CR_REQUIRE_CROSS_MODEL":"1","CR_FLOOR_FALLBACK":"claude-only"}'
out=$(arm_policy_row)
assert_contains "z5: the planted claude-only fallback arm runs to the end of the dry-run" "arm-resume: dry-run complete" "$out"
assert_not_contains "z5: the planted claude-only fallback silences that warning" "CR_REQUIRE_CROSS_MODEL is on and CR_FLOOR_FALLBACK is not set" "$out"
rm -f "$POLICY_HOME/.himmel/config.json"

HO_A=$(make_handover)
out=$(run_arm --time "$(future_time)" --handover "$HO_A" --dry-run 2>&1)
rc=$?
assert_rc "a: unpinned non-chief arm exits 0" 0 "$rc"
assert_contains "a: guard line reports the routed model, not an opus default" "arm-resume: model=claude-sonnet-5-6 (no --model given; route W2 for kind build" "$out"
assert_not_contains "a: no opus default" "default to opus" "$out"
assert_not_contains "a: guard line cites no ruling number" "ruling" "$out"
assert_model_flag "a: relaunch command carries the routed model" claude-sonnet-5-6 "$out"
assert_contains "a: relaunch command carries the routed effort" "--effort medium " "$out"
assert_not_contains "a: relaunch command carries no fable token" 'fable' "$out"

out=$(run_arm --help 2>&1)
rc=$?
assert_rc "a: --help exits 0" 0 "$rc"
assert_not_contains "a: --help text cites no ruling number" "ruling" "$out"

HO_B1=$(make_handover)
out=$(run_arm --time "$(future_time)" --handover "$HO_B1" --model claude-fable-5 --dry-run 2>&1)
rc=$?
assert_rc "b1: claude-fable-5 pin refused" 20 "$rc"
assert_contains "b1: stderr names --fable-ok" '--fable-ok' "$out"
assert_contains "b1: stderr states the rule" "a non-chief arm may not pin it without a reason" "$out"
assert_not_contains "b1: stderr cites no ruling number" "ruling" "$out"
assert_not_contains "b1: nothing armed (no dry-run completion line)" "dry-run complete" "$out"

HO_B2=$(make_handover)
out=$(run_arm --time "$(future_time)" --handover "$HO_B2" --model fable --dry-run 2>&1)
rc=$?
assert_rc "b2: bare 'fable' pin refused (family match, not literal)" 20 "$rc"
assert_contains "b2: stderr names --fable-ok" '--fable-ok' "$out"

HO_B3=$(make_handover)
out=$(run_arm --time "$(future_time)" --handover "$HO_B3" --model Claude-Fable-5 --dry-run 2>&1)
rc=$?
assert_rc "b3: Claude-Fable-5 (mixed case) pin refused" 20 "$rc"

HO_C=$(make_handover)
out=$(PROMPT_TARGET_OK=1 run_arm --time "$(future_time)" --handover "$HO_C" --model claude-fable-5 --fable-ok "operator ruling: judgment lane" --dry-run 2>&1)
rc=$?
assert_rc "c: justified fable pin exits 0" 0 "$rc"
assert_contains "c: guard line echoes the reason" "arm-resume: model=claude-fable-5 (fable pinned; reason: operator ruling: judgment lane)" "$out"
assert_model_flag "c: relaunch command carries the fable model" claude-fable-5 "$out"

HO_C2=$(make_handover)
out=$(run_arm --time "$(future_time)" --handover "$HO_C2" --model=fable --fable-ok="judgment lane" --dry-run 2>&1)
rc=$?
assert_rc "c2: --fable-ok= spelling exits 0" 0 "$rc"
assert_model_flag "c2: relaunch command carries the fable model" fable "$out"

HO_D1=$(make_handover "arm-guard-chief.md")
out=$(run_arm --time "$(future_time)" --handover "$HO_D1" --dry-run 2>&1)
rc=$?
assert_rc "d1: unpinned chief arm exits 0" 0 "$rc"
assert_contains "d1: guard line reports the chief route" "arm-resume: model=claude-opus-5-6 (no --model given; route C1 for kind chief" "$out"
assert_model_flag "d1: relaunch command carries Opus" claude-opus-5-6 "$out"
assert_contains "d1: relaunch command carries the chief effort" "--effort medium " "$out"
assert_not_matches "d1: the relaunch command carries no --model= spelling" '(^|[[:space:]])--model=' "$out"

HO_D2=$(make_handover "arm-guard-CHIEF.MD")
out=$(PROMPT_TARGET_OK=1 run_arm --time "$(future_time)" --handover "$HO_D2" --model claude-fable-5 --dry-run 2>&1)
rc=$?
assert_rc "d2: chief arm with fable pin, no --fable-ok, is exempt" 0 "$rc"
assert_contains "d2: guard line names the chief-arm exemption" "arm-resume: model=claude-fable-5 (fable pinned; chief arm, exempt from --fable-ok)" "$out"
assert_model_flag "d2: relaunch command carries the fable model" claude-fable-5 "$out"

HO_D3=$(make_handover "arm-guard-chief.md")
out=$(run_arm --time "$(future_time)" --handover "$HO_D3" --dry-run 2>&1)
rc=$?
assert_rc "d3: unpinned chief arm exits 0" 0 "$rc"
assert_contains "d3: guard line reports the chief route" "arm-resume: model=claude-opus-5-6 (no --model given; route C1" "$out"
HO_D4=$(make_handover "arm-guard-chief.md")
out=$(PROMPT_TARGET_OK=1 run_arm --time "$(future_time)" --handover "$HO_D4" --model claude-fable-5 --dry-run 2>&1)
rc=$?
assert_rc "d4: chief arm with fable pin, no --fable-ok, is exempt" 0 "$rc"
assert_contains "d4: guard line names the chief-arm exemption" "arm-resume: model=claude-fable-5 (fable pinned; chief arm, exempt from --fable-ok)" "$out"

HO_E1=$(make_handover)
out=$(run_arm --time "$(future_time)" --handover "$HO_E1" --model opus --dry-run 2>&1)
rc=$?
assert_rc "e1: explicit non-fable --model opus still passes through" 0 "$rc"
assert_model_flag "e1: relaunch command carries --model opus" opus "$out"
assert_contains "e1: guard line reports an explicit pin" "arm-resume: model=opus (explicitly pinned)" "$out"

HO_E2=$(make_handover)
out=$(run_arm --time "$(future_time)" --handover "$HO_E2" --model sonnet --dry-run 2>&1)
rc=$?
assert_rc "e2: explicit non-fable --model sonnet still passes through" 0 "$rc"
assert_model_flag "e2: relaunch command carries --model sonnet" sonnet "$out"

HO_E3=$(make_handover)
out=$(run_arm --time "$(future_time)" --handover "$HO_E3" --model --dry-run 2>&1)
rc=$?
assert_rc "e3: --model with a missing/option-looking value still exits 2" 2 "$rc"
assert_contains "e3: rejects the option-looking value" '--model requires a non-empty, non-option value' "$out"

HO_E4=$(make_handover)
out=$(run_arm --time "$(future_time)" --handover "$HO_E4" --model claude-fable-5 \
      --fable-ok "$(printf 'forged\nRESUME ARMED for 00:00')" --dry-run 2>&1)
rc=$?
assert_rc "e4: --fable-ok carrying a newline exits 2" 2 "$rc"
assert_contains "e4: refusal names the single-printable-line rule" 'must be a single printable line' "$out"

HO_E5=$(make_handover)
out=$(run_arm --time "$(future_time)" --handover "$HO_E5" --model claude-fable-5 \
      --fable-ok="$(printf 'forged\nRESUME ARMED for 00:00')" --dry-run 2>&1)
rc=$?
assert_rc "e5: --fable-ok=<value> spelling refuses a newline too" 2 "$rc"
assert_contains "e5: refusal names the single-printable-line rule" 'must be a single printable line' "$out"

HO_F1=$(make_handover)
out=$(run_arm --time "$(future_time)" --handover "$HO_F1" --model claude-fable-5-1 --fable-ok "judgment lane" --dry-run 2>&1)
rc=$?
assert_rc "f1: a resume on claude-fable-5-1 is refused" 25 "$rc"
assert_contains "f1: the refusal names Fable 5.2 and Fable 5.1" "prompt-target: refused: docs/handover/afk-mode.md is written for Fable 5.2 and this launch runs claude-fable-5-1 (Fable 5.1). Launch claude-fable-5-2" "$out"
assert_not_contains "f1: nothing armed (no dry-run completion line)" "dry-run complete" "$out"
out=$(cd "$TMP" && run_arm --time "$(future_time)" --handover "$HO_F1" --model claude-fable-5-1 --fable-ok "judgment lane" --dry-run 2>&1)
rc=$?
assert_rc "f2: refused from a working directory outside the checkout too" 25 "$rc"
assert_contains "f2: the refusal names Fable 5.2" "is written for Fable 5.2" "$out"
out=$(PROMPT_TARGET_OK=1 run_arm --time "$(future_time)" --handover "$HO_F1" --model claude-fable-5-1 --fable-ok "judgment lane" --dry-run 2>&1)
rc=$?
assert_rc "f3: PROMPT_TARGET_OK=1 arms the refused one" 0 "$rc"
assert_contains "f3: it says off" "prompt-target: off (PROMPT_TARGET_OK=1):" "$out"
assert_model_flag "f3: the relaunch command carries the model unchanged" claude-fable-5-1 "$out"
out=$(run_arm --time "$(future_time)" --handover "$HO_F1" --model claude-fable-5-2 --fable-ok "judgment lane" --dry-run 2>&1)
rc=$?
assert_rc "f4: claude-fable-5-2 --fable-ok arms" 0 "$rc"
assert_not_contains "f4: nothing printed" "prompt-target:" "$out"
out=$(run_arm --time "$(future_time)" --handover "$HO_F1" --model claude-fable-6 --fable-ok "judgment lane" --dry-run 2>&1)
rc=$?
assert_rc "f5: claude-fable-6 --fable-ok arms" 0 "$rc"
assert_contains "f5: with a note" "prompt-target: note: docs/handover/afk-mode.md was checked up to Fable 5.2 and this launch runs claude-fable-6 (Fable 6)." "$out"
HO_F6=$(make_handover "arm-target-chief.md")
out=$(run_arm --time "$(future_time)" --handover "$HO_F6" --dry-run 2>&1)
rc=$?
assert_rc "f6: a chief arm with no --model arms" 0 "$rc"
assert_not_contains "f6: the routed Opus is not refused by the prompt target" "prompt-target: refused" "$out"

HO_G1=$(make_handover "" '> **Leg kind:** design')
out=$(run_arm --time "$(future_time)" --handover "$HO_G1" --dry-run 2>&1)
rc=$?
assert_rc "g1: a design worker resume arms" 0 "$rc"
assert_contains "g1: a design worker is routed by its leg kind (W5)" "model=claude-opus-5-6 (no --model given; route W5 for kind design, effort medium," "$out"
assert_managed_launch "g1: relaunch at medium effort" claude-opus-5-6 "$out"
HO_G2=$(make_handover "" '> **Leg kind:** build')
out=$(run_arm --time "$(future_time)" --handover "$HO_G2" --ship-only --dry-run 2>&1)
rc=$?
assert_rc "g2: a ship-only resume arms" 0 "$rc"
assert_contains "g2: a ship-only resume takes W6" "model=claude-sonnet-5-6 (no --model given; route W6 for kind ship-only-resume, effort medium," "$out"
assert_managed_launch "g2: relaunch at medium effort" claude-sonnet-5-6 "$out"
HO_G3=$(make_handover "" '> **Proof leg:** ACME-1')
out=$(run_arm --time "$(future_time)" --handover "$HO_G3" --dry-run 2>&1)
assert_contains "g3: a proof leg resume is a proof run (W6)" "route W6 for kind proof-run" "$out"
HO_G4=$(make_handover "arm-route-chief.md")
out=$(run_arm --time "$(future_time)" --handover "$HO_G4" --ship-only --dry-run 2>&1)
assert_contains "g4: a chief stays kind chief even with --ship-only" "route C1 for kind chief" "$out"
HO_G5=$(make_handover)
out=$(run_arm --time "$(future_time)" --handover "$HO_G5" --model opus --dry-run 2>&1)
rc=$?
assert_rc "g5: an explicit --model still arms" 0 "$rc"
assert_contains "g5: the explicit pin is kept" "arm-resume: model=opus (explicitly pinned" "$out"
assert_contains "g5: and the reason names the route it differs from" "route W2 for kind build says claude-sonnet-5-6" "$out"
HO_G6=$(make_handover)
out=$(run_arm --time "$(future_time)" --handover "$HO_G6" --dry-run --ship-only=x 2>&1)
rc=$?
assert_rc "g6: --ship-only takes no value" 2 "$rc"

HO_H1=$(make_handover)
out=$(run_arm --time "$(future_time)" --handover "$HO_H1" --effort low --dry-run 2>&1)
rc=$?
assert_rc "h1: --effort low arms an unpinned resume" 0 "$rc"
assert_contains "h1: the guard line names the explicit effort" "effort low (explicit --effort, over the route's medium)" "$out"
assert_contains "h1: the relaunch carries the explicit effort" "--effort low " "$out"
assert_not_contains "h1: and not the route's" "--effort medium " "$out"
HO_H2=$(make_handover)
out=$(run_arm --time "$(future_time)" --handover "$HO_H2" --model opus --effort xhigh --dry-run 2>&1)
rc=$?
assert_rc "h2: --effort xhigh arms a pinned resume" 0 "$rc"
assert_contains "h2: the guard line names the explicit effort" "effort xhigh (explicit --effort, over the route's medium)" "$out"
assert_contains "h2: the relaunch carries the explicit effort" "--effort xhigh " "$out"
assert_not_contains "h2: and not the route's" "--effort medium " "$out"
HO_H3=$(make_handover)
out=$(run_arm --time "$(future_time)" --handover "$HO_H3" --effort=medium --dry-run 2>&1)
rc=$?
assert_rc "h3: --effort=medium is accepted" 0 "$rc"
assert_contains "h3: the relaunch carries it" "--effort medium " "$out"
HO_H4=$(make_handover)
out=$(run_arm --time "$(future_time)" --handover "$HO_H4" --effort banana --dry-run 2>&1)
rc=$?
assert_rc "h4: an unknown effort is refused" 2 "$rc"
assert_contains "h4: the refusal names --effort and the known levels" "--effort must be one of: low medium high xhigh" "$out"
for _h6_e in max persistent; do
    out=$(run_arm --time "$(future_time)" --handover "$HO_H4" --effort "$_h6_e" --dry-run 2>&1)
    rc=$?
    assert_rc "h6: the Codex-only effort $_h6_e is refused for a native Claude resume" 2 "$rc"
    assert_contains "h6: its refusal lists the native levels only" "--effort must be one of: low medium high xhigh" "$out"
done
out=$(run_arm --time "$(future_time)" --handover "$HO_H4" --dry-run --effort 2>&1)
rc=$?
assert_rc "h5: --effort with no value is refused" 2 "$rc"
assert_contains "h5: the refusal names --effort" "--effort requires a value" "$out"
out=$(run_arm --help 2>&1)
assert_contains "h6: --help documents --effort" "--effort <level>" "$out"

NONODE="$TMP/nonode"
mkdir -p "$NONODE"
printf '#!/usr/bin/env bash\ncase "$*" in *route.mjs*) exit 127 ;; esac\nexec %q "$@"\n' "$(command -v node)" > "$NONODE/node"
chmod +x "$NONODE/node"
HO_G7=$(make_handover)
out=$(SCHTASKS_CMD="$SCHED_STUB/schtasks" PATH="$NONODE:$SCHED_STUB:$PATH" bash "$ARM" --time "$(future_time)" --handover "$HO_G7" --dry-run 2>&1)
rc=$?
assert_rc "g7: with no router answer an unpinned resume is refused" 26 "$rc"
assert_contains "g7: the refusal names --model" "pass --model" "$out"
out=$(SCHTASKS_CMD="$SCHED_STUB/schtasks" PATH="$NONODE:$SCHED_STUB:$PATH" bash "$ARM" --time "$(future_time)" --handover "$HO_G7" --model sonnet --dry-run 2>&1)
rc=$?
assert_rc "g7: with no router answer a pinned resume still arms" 0 "$rc"


echo "---"
echo "Run scripts/handover/test-arm-resume.sh and scripts/handover/test-arm-resume-identity.sh"
echo "separately for the dedupe/collision/self-cleaning regression coverage this suite does"
echo "not duplicate (per ACME-2332 scope)."

if [ "$FAILED" -gt 0 ]; then
    echo "---"
    echo "FAIL $FAILED case(s)"
    exit 1
fi
echo "---"
echo "PASS all cases"
exit 0
