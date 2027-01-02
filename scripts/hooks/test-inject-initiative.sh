#!/usr/bin/env bash
# test-inject-initiative.sh — smoke test for scripts/hooks/inject-initiative.sh.
#
# Covers:
#   1. Default (env unset) → exits 0 with empty stdout (no directive injected).
#   2. HIMMEL_INITIATIVE=1 → exits 0, prints the initiative directive.
#   3. Other truthy values (true/on/yes/all/...) also activate (all four steps).
#   4. Falsy values (0/false/empty/no/off) do NOT activate.
#   5. No stdin payload still works (SessionStart may pipe a JSON body or not).
#   6. The injected directive must NOT instruct merging (operator gate).
#   7. Hook always exits 0 (never blocks session start).
#
# Per-part toggles (mirrors CRITIC_PANEL_TIERS):
#   8.  A single-token subset lists only that step and omits the others.
#   9.  A multi-token subset lists exactly the named steps.
#   10. Steps render in canonical order regardless of input order.
#   11. Unknown tokens mixed with valid ones are ignored, valid ones still fire.
#   12. Tokens parse case-insensitively and tolerate surrounding whitespace.
#   13. The directive echoes the recognized tokens (Active steps: ...).
#   14. Safety invariants (no-merge, no-rail-relaxation) appear in EVERY subset.
#   15. `all` activates all four steps.
#   16. Duplicate / trailing-comma tokens collapse to a single rendered step.
#
# Pointer form: the hook emits a ~370 B POINTER, not the 3,150 B
# runbook. Per-worker assertions therefore run against the `Active steps:` CSV
# (assert_step / assert_no_step) rather than step prose, and three cases guard
# the new contract:
#   26. The emitted runbook path resolves AND that file still carries the bodies.
#   27. Injected output stays within the 400-byte budget (every worker set).
#   28. No runbook body has crept back inline.

set -euo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

repo_root=$(git rev-parse --show-toplevel)
hook="$repo_root/scripts/hooks/inject-initiative.sh"

if [ ! -f "$hook" ]; then
    echo "FAIL: $hook not found" >&2
    exit 1
fi

pass=0
fail=0

TMPII=$(mktemp -d)
DISK=""
trap 'rm -rf "$TMPII" ${DISK:+"$DISK"}' EXIT
# shellcheck source=scripts/lib/himmel-tmp.sh
# shellcheck disable=SC1091
DISK=$(. "$repo_root/scripts/lib/himmel-tmp.sh" && himmel_tmp_mkdir inject-initiative-test) || { echo "FAIL: no disk folder for the temp folder row"; exit 1; }
mkdir -p "$TMPII/noenv" "$TMPII/home"
export HIMMEL_REPO="$TMPII/noenv"
export HOME="$TMPII/home"

export TMPDIR="$TMPII/markers"
mkdir -p "$TMPDIR"

assert_pass() {
    pass=$((pass + 1))
    echo "  PASS: $1"
}

assert_fail() {
    fail=$((fail + 1))
    echo "  FAIL: $1"
}

assert_has() {
    if grepq "$3" "$2"; then
        assert_pass "$1"
    else
        assert_fail "$1 (missing: $2)"
    fi
}

assert_lacks() {
    if grepq "$3" "$2"; then
        assert_fail "$1 (unexpected: $2)"
    else
        assert_pass "$1"
    fi
}

echo "Test 1: default OFF (env unset)"
out=$(unset HIMMEL_INITIATIVE; printf '{"source":"startup"}' | bash "$hook")
if [ -z "$out" ]; then
    assert_pass "no directive injected when env unset"
else
    assert_fail "expected empty stdout, got: $out"
fi

echo "Test 2: HIMMEL_INITIATIVE=1 → active"
out=$(printf '{}' | HIMMEL_INITIATIVE=1 bash "$hook")
if grepq "$out" "HIMMEL_INITIATIVE is active"; then
    assert_pass "directive injected when env=1"
else
    assert_fail "expected 'HIMMEL_INITIATIVE is active' in output, got: $out"
fi

echo "Test 3: other truthy values activate"
for val in true TRUE on ON yes YES; do
    out=$(printf '{}' | HIMMEL_INITIATIVE="$val" bash "$hook")
    if grepq "$out" "HIMMEL_INITIATIVE is active"; then
        assert_pass "truthy value '$val' activates"
    else
        assert_fail "truthy value '$val' should activate but did not"
    fi
done

echo "Test 4: falsy and unrecognized values stay off"
for val in 0 false "" no off maybe 2 enabled ",,,"; do
    out=$(printf '{}' | HIMMEL_INITIATIVE="$val" bash "$hook")
    if [ -z "$out" ]; then
        assert_pass "falsy/unrecognized value '$val' stays off"
    else
        assert_fail "value '$val' should be off but injected: $out"
    fi
done

echo "Test 5: no stdin payload still works"
out=$(HIMMEL_INITIATIVE=1 bash "$hook" </dev/null)
if grepq "$out" "HIMMEL_INITIATIVE is active"; then
    assert_pass "no stdin payload tolerated"
else
    assert_fail "expected activation even without stdin, got: $out"
fi

echo "Test 6: directive does not instruct merge (operator gate preserved)"
out=$(HIMMEL_INITIATIVE=1 bash "$hook" </dev/null)
if grepq "$out" -i "do NOT merge"; then
    assert_pass "directive explicitly excludes merge"
else
    assert_fail "directive must explicitly exclude merge, got: $out"
fi

echo "Test 7: hook always exits 0 (never blocks session start)"
printf '{}' | bash "$hook" >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 0 ]; then
    assert_pass "exit 0 when env unset"
else
    assert_fail "expected exit 0 when unset, got rc=$rc"
fi
printf '{}' | HIMMEL_INITIATIVE=0 bash "$hook" >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 0 ]; then
    assert_pass "exit 0 on falsy value"
else
    assert_fail "expected exit 0 on falsy, got rc=$rc"
fi
printf '{}' | HIMMEL_INITIATIVE=1 bash "$hook" >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 0 ]; then
    assert_pass "exit 0 when active"
else
    assert_fail "expected exit 0 when active, got rc=$rc"
fi

steps_csv() { printf '%s\n' "$1" | sed -n 's/.*Active steps: //p' | head -1; }

assert_step() {
    local csv
    csv=",$(steps_csv "$3"),"
    case "$csv" in
        *",$2,"*) assert_pass "$1" ;;
        *)        assert_fail "$1 (step $2 missing from: $csv)" ;;
    esac
}

assert_no_step() {
    local csv
    csv=",$(steps_csv "$3"),"
    case "$csv" in
        *",$2,"*) assert_fail "$1 (unexpected step $2 in: $csv)" ;;
        *)        assert_pass "$1" ;;
    esac
}

echo "Test 8: subset prcheck lists only the pr-check step"
out=$(printf '{}' | HIMMEL_INITIATIVE=prcheck bash "$hook")
assert_step    "prcheck step present"  "prcheck"  "$out"
assert_no_step "pr step omitted"       "pr"       "$out"
assert_no_step "ticket step omitted"   "ticket"   "$out"
assert_no_step "handover step omitted" "handover" "$out"

echo "Test 9: subset prcheck,pr lists prcheck + pr only"
out=$(printf '{}' | HIMMEL_INITIATIVE=prcheck,pr bash "$hook")
assert_step    "prcheck step present"  "prcheck"  "$out"
assert_step    "pr step present"       "pr"       "$out"
assert_no_step "ticket step omitted"   "ticket"   "$out"
assert_no_step "handover step omitted" "handover" "$out"

echo "Test 10: handover,prcheck renders prcheck first (canonical order)"
out=$(printf '{}' | HIMMEL_INITIATIVE=handover,prcheck bash "$hook")
assert_has "canonical order in the CSV" "Active steps: prcheck,handover" "$out"

echo "Test 11: prcheck,bogus ignores bogus, keeps prcheck"
out=$(printf '{}' | HIMMEL_INITIATIVE=prcheck,bogus bash "$hook")
assert_step  "prcheck step present"    "prcheck" "$out"
assert_lacks "no bogus echoed as step" "bogus"   "$out"

echo "Test 12: 'PR, ticket' parses case-insensitively, trims spaces"
out=$(printf '{}' | HIMMEL_INITIATIVE="PR, ticket" bash "$hook")
assert_has "normalized to canonical lowercase CSV" "Active steps: pr,ticket" "$out"

echo "Test 13: directive echoes the active tokens (typo visibility)"
out=$(printf '{}' | HIMMEL_INITIATIVE=prcheck,pr bash "$hook")
assert_has "active-steps line present" "Active steps:"          "$out"
assert_has "active-steps lists both tokens in order" "Active steps: prcheck,pr" "$out"

echo "Test 14: safety invariants present in every subset"
for val in prcheck pr pr,ticket handover all 1; do
    out=$(printf '{}' | HIMMEL_INITIATIVE="$val" bash "$hook")
    assert_has "[$val] excludes merge"       "Do NOT merge"                  "$out"
    assert_has "[$val] no rail relaxation"   "does NOT relax any safety rail" "$out"
done

echo "Test 15: all activates the full chain"
out=$(printf '{}' | HIMMEL_INITIATIVE=all bash "$hook")
assert_has "all → the legacy four-worker CSV" "Active steps: prcheck,pr,ticket,handover" "$out"

echo "Test 16: 'pr,pr,' renders a single pr step"
out=$(printf '{}' | HIMMEL_INITIATIVE=pr,pr, bash "$hook")
assert_has "duplicate collapses in the CSV" "Active steps: pr$" "$out"

echo "Test 17: prcheck,execute carries the execute worker"
out=$(printf '{}' | HIMMEL_INITIATIVE=prcheck,execute bash "$hook")
assert_has "execute worker in canonical order" "Active steps: execute,prcheck" "$out"

echo "Test 18: prcheck,merge carries the merge worker and drops the no-merge line"
out=$(printf '{}' | HIMMEL_INITIATIVE=prcheck,merge bash "$hook")
assert_step  "merge worker present"                       "merge"        "$out"
assert_lacks "no-merge line dropped when merge active" "Do NOT merge" "$out"

echo "Test 19: merge,public carries both workers"
out=$(printf '{}' | HIMMEL_INITIATIVE=merge,public bash "$hook")
assert_has "merge,public in canonical order" "Active steps: merge,public" "$out"

echo "Test 20: HIMMEL_AFK=1 selects the afk profile over the day profile"
out=$(printf '{}' | HIMMEL_AFK=1 HIMMEL_INITIATIVE=prcheck HIMMEL_INITIATIVE_AFK=all bash "$hook")
assert_has "afk six-worker CSV" "Active steps: execute,prcheck,pr,ticket,merge,handover" "$out"
assert_has "afk header names the afk var" "HIMMEL_INITIATIVE_AFK is active" "$out"
echo "Test 20c: a set falsy HIMMEL_AFK stays on the day profile"
out=$(printf '{}' | HIMMEL_AFK=0 HIMMEL_INITIATIVE=prcheck HIMMEL_INITIATIVE_AFK=all bash "$hook")
assert_has "conflict reads the day profile" "Active steps: prcheck" "$out"
assert_lacks "conflict does not widen to the afk profile" "HIMMEL_INITIATIVE_AFK is active" "$out"

echo "Test 21: plan,prcheck → plan is echoed for typo visibility"
out=$(printf '{}' | HIMMEL_INITIATIVE=plan,prcheck bash "$hook")
assert_has "plan echoed in the CSV" "Active steps: plan,prcheck" "$out"

FIX="$TMPII/himmel"; mkdir -p "$FIX"
printf 'HIMMEL_INITIATIVE=prcheck,pr\n' > "$FIX/.env"

echo "Test 22: HIMMEL_INITIATIVE unset → workers resolved from the himmel .env"
out=$(unset HIMMEL_INITIATIVE; printf '{}' | HIMMEL_REPO="$FIX" bash "$hook")
assert_has "active-steps echoes .env subset" "Active steps: prcheck,pr" "$out"

echo "Test 23: process env overrides the .env value"
out=$(printf '{}' | HIMMEL_REPO="$FIX" HIMMEL_INITIATIVE=handover bash "$hook")
assert_step    "process-env handover wins" "handover" "$out"
assert_no_step " .env prcheck suppressed"  "prcheck"  "$out"

echo "Test 24: a sibling repo .env is not read (CWD-safety)"
DECOY="$TMPII/decoy"; mkdir -p "$DECOY"; git -C "$DECOY" init --quiet
printf 'HIMMEL_INITIATIVE=ticket\n' > "$DECOY/.env"
out=$(cd "$DECOY" && unset HIMMEL_INITIATIVE; printf '{}' | HIMMEL_REPO="$FIX" bash "$hook")
assert_step    "himmel .env subset used"   "prcheck" "$out"
assert_no_step "decoy .env subset ignored" "ticket"  "$out"

echo "Test 25: no .env at the resolved root → fail-open OFF"
out=$(unset HIMMEL_INITIATIVE; printf '{}' | HIMMEL_REPO="$TMPII/noenv" bash "$hook"; echo "rc=$?")
assert_has  "fail-open exits 0" "rc=0" "$out"
body=$(unset HIMMEL_INITIATIVE; printf '{}' | HIMMEL_REPO="$TMPII/noenv" bash "$hook")
if [ -z "$body" ]; then assert_pass "no directive when no .env + env unset"; else assert_fail "expected OFF, got: $body"; fi

echo "Test 25b: HIMMEL_INITIATIVE in ~/.himmel/himmel.conf, no clone .env"
CONFHOME="$TMPII/confhome"; mkdir -p "$CONFHOME/.himmel"
printf 'HIMMEL_INITIATIVE=prcheck,pr\n' > "$CONFHOME/.himmel/himmel.conf"
out=$(unset HIMMEL_INITIATIVE; printf '{}' | HOME="$CONFHOME" HIMMEL_REPO="$TMPII/noenv" bash "$hook")
assert_has "active-steps echoes the himmel.conf subset" "Active steps: prcheck,pr" "$out"

echo "Test 26: the pointer names a runbook file that exists and carries the bodies"
out=$(printf '{}' | HIMMEL_REPO="$repo_root" HIMMEL_INITIATIVE=1 bash "$hook")
assert_has "pointer line present" "Step bodies (read then; or now if handover-resumed): " "$out"
runbook=$(printf '%s\n' "$out" | sed -n 's/^Step bodies (read then; or now if handover-resumed): //p' | head -1)
if [ -n "$runbook" ] && [ -f "$runbook" ]; then
    assert_pass "runbook path resolves to a file"
    rb=$(cat "$runbook")
    assert_has "runbook keeps the tasklist-seed preamble" "seed the tasklist"          "$rb"
    assert_has "runbook is handover-conditional"          "started from a handover"   "$rb"
    for tok in plan execute prcheck pr ticket merge public handover; do
        assert_has "runbook documents the $tok worker" "^- \*\*$tok\*\*" "$rb"
    done
    assert_has "runbook keeps the merge directive"          "gh pr merge --squash --auto" "$rb"
    assert_has "runbook marks the public step retired"      "retired, nothing to run" "$rb"
else
    assert_fail "runbook path does not resolve to a file (got: $runbook)"
fi

CANONICAL_PATH_B=74
FIXED_BUDGET=$(( 400 - CANONICAL_PATH_B ))
budget_check() {
    local label="$1" bytes="$2" out="$3" path fixed
    path=$(printf '%s\n' "$out" | sed -n 's/^Step bodies (read then; or now if handover-resumed): //p' | head -1)
    if [ -z "$path" ]; then
        assert_fail "[$label] could not find the step-bodies path line — budget not measurable"
        return
    fi
    fixed=$(( bytes - ${#path} ))
    if [ "$fixed" -le "$FIXED_BUDGET" ]; then
        assert_pass "[$label] fixed content $fixed B (budget $FIXED_BUDGET = 400 - $CANONICAL_PATH_B canonical path); total here $bytes B with a ${#path} B path"
    else
        assert_fail "[$label] fixed content $fixed B — over the $FIXED_BUDGET B budget, so a canonical install would exceed the 400 B acceptance criterion"
    fi
}
echo "Test 27: pointer output stays within the 400-byte budget"
for val in 1 all prcheck,pr plan,execute,prcheck,pr,ticket,public,handover; do
    out=$(printf '{}' | HIMMEL_REPO="$repo_root" HIMMEL_INITIATIVE="$val" bash "$hook")
    budget_check "$val" "$(printf '%s\n' "$out" | wc -c | tr -d '[:space:]')" "$out"
done
out=$(printf '{}' | HIMMEL_REPO="$repo_root" HIMMEL_AFK=1 HIMMEL_INITIATIVE_AFK=all bash "$hook")
budget_check "afk all" "$(printf '%s\n' "$out" | wc -c | tr -d '[:space:]')" "$out"

echo "Test 28: the runbook bodies stay OUT of the injected pointer"
out=$(printf '{}' | HIMMEL_REPO="$repo_root" HIMMEL_INITIATIVE=plan,execute,prcheck,pr,ticket,merge,public,handover bash "$hook")
assert_lacks "no tasklist-seed body inline"  "seed your native tasklist"   "$out"
assert_lacks "no merge body inline"          "merge-on-green.sh"           "$out"
assert_lacks "no public body inline"         "RETIRED at the 2026-09-09"  "$out"
assert_lacks "no execute body inline"        "subagent-driven-development" "$out"
assert_lacks "no prcheck body inline"        "fix every finding"           "$out"
assert_lacks "no pr body inline"             "open or refresh the PR"      "$out"
assert_lacks "no ticket body inline"         "Transition the Jira ticket"  "$out"
assert_lacks "no handover body inline"       "[Ww]rite the handover"       "$out"


echo "Test 29: same session_id within the freshness window -> second call silent"
sid29="sid-dedup-$$-a"
out1=$(printf '{"session_id":"%s"}' "$sid29" | HIMMEL_INITIATIVE=1 bash "$hook")
assert_has "first call injects" "HIMMEL_INITIATIVE is active" "$out1"
out2=$(printf '{"session_id":"%s"}' "$sid29" | HIMMEL_INITIATIVE=1 bash "$hook")
if [ -z "$out2" ]; then
    assert_pass "second call within window stays silent"
else
    assert_fail "second call should be silent, got: $out2"
fi
printf '{"session_id":"%s"}' "$sid29" | HIMMEL_INITIATIVE=1 bash "$hook" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then
    assert_pass "second call still exits 0"
else
    assert_fail "second call should exit 0, got rc=$rc"
fi

echo "Test 30: a different session_id injects independently"
sid30="sid-dedup-$$-b"
out=$(printf '{"session_id":"%s"}' "$sid30" | HIMMEL_INITIATIVE=1 bash "$hook")
assert_has "different session_id injects" "HIMMEL_INITIATIVE is active" "$out"

echo "Test 31: a stale marker (backdated past the window) re-injects"
sid31="sid-dedup-$$-c"
marker_dir="$TMPDIR/himmel-inject-initiative-${sid31}"
mkdir -p "$marker_dir"
printf '%s\n' "$(($(date +%s) - 3600))" >"$marker_dir/ts"
out=$(printf '{"session_id":"%s"}' "$sid31" | HIMMEL_INITIATIVE=1 bash "$hook")
assert_has "stale marker re-injects" "HIMMEL_INITIATIVE is active" "$out"

echo "Test 32: missing session_id injects on every call (fail-open)"
out1=$(printf '{}' | HIMMEL_INITIATIVE=1 bash "$hook")
out2=$(printf '{}' | HIMMEL_INITIATIVE=1 bash "$hook")
assert_has "first call (no session_id) injects"  "HIMMEL_INITIATIVE is active" "$out1"
assert_has "second call (no session_id) injects" "HIMMEL_INITIATIVE is active" "$out2"

echo "Test 33: orphaned marker (no ts file) fails open and injects"
sid33="sid-dedup-$$-d"
marker_dir="$TMPDIR/himmel-inject-initiative-${sid33}"
mkdir -p "$marker_dir"
rm -f "$marker_dir/ts"
out=$(printf '{"session_id":"%s"}' "$sid33" | HIMMEL_INITIATIVE=1 bash "$hook")
assert_has "orphaned marker injects (fail-open)" "HIMMEL_INITIATIVE is active" "$out"
if [ -s "$marker_dir/ts" ]; then
    assert_pass "orphaned marker got a refreshed ts stamp"
else
    assert_fail "orphaned marker ts file was not refreshed"
fi
out=$(printf '{"session_id":"%s"}' "$sid33" | HIMMEL_INITIATIVE=1 bash "$hook")
if [ -z "$out" ]; then
    assert_pass "call after the refresh dedups normally"
else
    assert_fail "call after the refresh should be silent, got: $out"
fi

echo "Test 34: without TMPDIR the marker goes to the disk temp folder"
sid34="sid-dedup-$$-e"
out=$(printf '{"session_id":"%s"}' "$sid34" | env -u TMPDIR HIMMEL_TMP_ROOT="$DISK/root" HIMMEL_INITIATIVE=1 bash "$hook")
assert_has "the directive is injected without TMPDIR" "HIMMEL_INITIATIVE is active" "$out"
if [ -s "$DISK/root/himmel-inject-initiative-${sid34}/ts" ]; then
    assert_pass "the marker is in the disk temp folder"
else
    assert_fail "the marker is not in the disk temp folder"
fi

echo
echo "RESULTS: $pass passed, $fail failed"
[ "$fail" -eq 0 ] || exit 1
exit 0
