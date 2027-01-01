#!/usr/bin/env bash
# shellcheck shell=bash extended-analysis=false
# test-backfill-time-box.sh — --time-box for backfill-sessions.sh.
# Usage: bash scripts/luna/test-backfill-time-box.sh
# Promise: a time-boxed backfill stops between sessions and the same command resumes it, counting nothing twice.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BACKFILL="$SCRIPT_DIR/backfill-sessions.sh"
FIXTURE="$SCRIPT_DIR/testdata/fixture-normal.jsonl"
export HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=A

[ -f "$BACKFILL" ] || { echo "FAIL: backfill-sessions.sh not found at $BACKFILL"; exit 1; }
[ -f "$FIXTURE" ] || { echo "FAIL: fixture not found at $FIXTURE"; exit 1; }

PASS=0
FAIL=0
. "$SCRIPT_DIR/../lib/himmel-tmp.sh" || exit 1
TMP_ROOT="$(himmel_tmp_mkdir backfill-time-box)" || exit 1
trap 'rm -rf "$TMP_ROOT"' EXIT

pass() { printf '  PASS: %s\n' "$1"; PASS=$((PASS + 1)); }
fail() {
    printf '  FAIL: %s\n' "$1"
    [ $# -lt 2 ] || printf '    %s\n' "$2"
    FAIL=$((FAIL + 1))
}
assert_eq() {
    if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "expected [$2] got [$3]"; fi
}
assert_has() {
    if grep -qF -- "$2" <<< "$3"; then pass "$1"; else fail "$1" "missing [$2] in: $3"; fi
}
assert_lacks() {
    if grep -qF -- "$2" <<< "$3"; then fail "$1" "unexpected [$2] in: $3"; else pass "$1"; fi
}

STEP_CLOCK="$TMP_ROOT/step-clock.sh"
cat > "$STEP_CLOCK" <<'EOF'
#!/usr/bin/env bash
counter="${STEP_CLOCK_FILE:?}"
now="$(cat "$counter" 2>/dev/null || echo 0)"
printf '%s\n' "$now"
printf '%s\n' "$((now + ${STEP_CLOCK_STEP:-10}))" > "$counter"
EOF
chmod +x "$STEP_CLOCK"

new_sandbox() {
    SB="$TMP_ROOT/$1"
    VAULT="$SB/vault"
    REPO="$SB/repo"
    PROJ="$SB/projects"
    STATE="$SB/state.json"
    mkdir -p "$VAULT" "$REPO/.claude" "$PROJ"
    local slug n cwd_escaped
    slug="$(printf '%s' "$REPO" | awk '{gsub(/[^a-zA-Z0-9]/, "-"); print}')"
    mkdir -p "$PROJ/$slug"
    cwd_escaped="$(printf '%s' "$REPO" | sed 's|\\|\\\\|g; s|/|\\/|g')"
    for n in 1 2 3 4; do
        sed -e "s|__CWD_PLACEHOLDER__|$cwd_escaped|g" -e "s|test-session-normal-001|tb-session-$n|g" \
            "$FIXTURE" > "$PROJ/$slug/tb-session-$n.jsonl"
    done
    printf '{"enabled":true,"vault_path":"%s"}\n' "$VAULT" > "$REPO/.claude/end-session-wiki.json"
    printf '0\n' > "$SB/clock"
    jq -n --arg v "$VAULT" '{vaults: {v: $v}}' > "$SB/luna-vaults.json"
}

run_backfill() {
    OUT="$(STEP_CLOCK_FILE="$SB/clock" STEP_CLOCK_STEP="${STEP:-10}" BACKFILL_NOW_CMD="$STEP_CLOCK" \
        bash "$BACKFILL" --projects-dir "$PROJ" --project "$REPO" --state-file "$STATE" \
        --vault-registry "$SB/luna-vaults.json" "$@" 2>&1)"
    RC=$?
}

note_count() { find "$VAULT/sessions" -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' '; }
resume_files() { find "$SB" -maxdepth 1 -name 'state.json.resume-*' | wc -l | tr -d ' '; }

echo ""
echo "Case 0: the comparisons see a match at the start of a text that is longer than a pipe holds"
long="$(printf 'early\n%02000000d' 0)"
case "$(assert_has probe early "$long")" in *PASS:*) pass "a text that is there is found" ;; *) fail "a text that is there is found" ;; esac
case "$(assert_lacks probe early "$long")" in *FAIL:*) pass "a text that should be absent is found" ;; *) fail "a text that should be absent is found" ;; esac

echo ""
echo "Case 1: run inside the time box completes"
new_sandbox case1
STEP=1 run_backfill --time-box 1000
assert_eq "exit 0" 0 "$RC"
assert_has "complete line carries the counts" "backfill: complete captured=4 deliberately_excluded=0 ineligible=0 unresolved=0 not_yet_looked_at=0" "$OUT"
assert_has "all four sessions written" "new=4" "$OUT"
assert_eq "four notes" 4 "$(note_count)"
assert_eq "no resume state left" 0 "$(resume_files)"

echo ""
echo "Case 2: expiry stops between sessions, saves counts, exits 3"
new_sandbox case2
run_backfill --time-box 25
assert_eq "exit 3" 3 "$RC"
assert_has "partial summary" "backfill: partial captured=3 deliberately_excluded=0 ineligible=0 unresolved=0 not_yet_looked_at=1 time-box=25s" "$OUT"
assert_has "partial counts the finished sessions" "new=3" "$OUT"
assert_eq "three notes" 3 "$(note_count)"
assert_eq "resume state and done set saved" 2 "$(resume_files)"
saved="$(cat "$SB"/state.json.resume-*[0-9a-f] 2>/dev/null)"
assert_has "saved counts: not_yet_looked_at" "not_yet_looked_at=1" "$saved"
assert_has "saved counts: processed" "processed=3" "$saved"
assert_has "saved counts: CNT_NEW" "CNT_NEW=3" "$saved"

echo ""
echo "Case 3: the next run resumes and completes"
run_backfill --time-box 25
assert_eq "exit 0" 0 "$RC"
assert_has "resumed after N" "resumed after 3 session(s)" "$OUT"
assert_has "counts are cumulative across the resume" "new=4" "$OUT"
assert_has "complete line" "backfill: complete captured=4 deliberately_excluded=0 ineligible=0 unresolved=0 not_yet_looked_at=0" "$OUT"
assert_eq "four notes, none rewritten twice" 4 "$(note_count)"
assert_eq "resume state cleared" 0 "$(resume_files)"
run_backfill --time-box 25
assert_lacks "a finished backfill does not resume again" "resumed after" "$OUT"

echo ""
echo "Case 4: a resume with a different time box still resumes"
new_sandbox case4
run_backfill --time-box 25
assert_eq "first run partial" 3 "$RC"
run_backfill
assert_eq "hand run exit 0" 0 "$RC"
assert_has "resumed without a time box" "resumed after 3 session(s)" "$OUT"
assert_eq "resume state cleared" 0 "$(resume_files)"

echo ""
echo "Case 4b: a session whose secret scan report cannot be read is tried again by the next run"
new_sandbox case4b
PATH="$SCRIPT_DIR/../hooks/testdata/scanner:$PATH" GITLEAKS_STUB_RC=1 GITLEAKS_STUB_OUT='[{"Secret":' run_backfill --time-box 25
assert_eq "first run partial" 3 "$RC"
assert_eq "no note yet" 0 "$(note_count)"
assert_has "the sessions are still to do" "not_yet_looked_at=4" "$OUT"
STEP=1 run_backfill --time-box 1000
assert_eq "exit 0" 0 "$RC"
assert_eq "four notes once the scan works" 4 "$(note_count)"

echo ""
echo "Case 5: no time box means no limit and no extra output"
new_sandbox case5
STEP=1000 run_backfill
assert_eq "exit 0" 0 "$RC"
assert_has "all sessions written" "new=4" "$OUT"
assert_lacks "no partial line" "backfill: partial" "$OUT"
assert_lacks "no complete line" "backfill: complete" "$OUT"
assert_eq "no resume state" 0 "$(resume_files)"
new_sandbox case5b
STEP=1000 run_backfill --time-box 0
assert_eq "--time-box 0 is off" 0 "$RC"
assert_eq "all notes written" 4 "$(note_count)"

echo ""
echo "Case 6: BACKFILL_TIME_BOX env, flag wins"
new_sandbox case6
BACKFILL_TIME_BOX=25 run_backfill
assert_eq "env cuts the run" 3 "$RC"
new_sandbox case6b
BACKFILL_TIME_BOX=25 run_backfill --time-box 1000
assert_eq "flag overrides env" 0 "$RC"
new_sandbox case6c
BACKFILL_TIME_BOX=25 run_backfill --time-box 0
assert_eq "flag 0 overrides env" 0 "$RC"

echo ""
echo "Case 7: invalid values exit 2"
for bad in -5 abc 1.5 ""; do
    new_sandbox case7
    run_backfill --time-box "$bad"
    assert_eq "--time-box [$bad] exits 2" 2 "$RC"
done
BACKFILL_TIME_BOX=-1 run_backfill
assert_eq "BACKFILL_TIME_BOX=-1 exits 2" 2 "$RC"
BACKFILL_TIME_BOX=x run_backfill
assert_eq "BACKFILL_TIME_BOX=x exits 2" 2 "$RC"
assert_eq "nothing written on a bad value" 0 "$(note_count)"

echo ""
echo "Case 8: progress each run, dry-run ignores the box"
new_sandbox case8
run_backfill --time-box 1
assert_eq "a one-second box still processes a session and exits 3" 3 "$RC"
assert_eq "one note" 1 "$(note_count)"
new_sandbox case8b
run_backfill --time-box 1 --dry-run
assert_eq "dry-run exits 0" 0 "$RC"
assert_eq "dry-run writes no resume state" 0 "$(resume_files)"

echo ""
echo "Case 9: a different argument set does not pick up the saved state"
new_sandbox case9
run_backfill --time-box 25
assert_eq "partial" 3 "$RC"
run_backfill --time-box 25 --include-orphaned
assert_lacks "different args start fresh" "resumed after" "$OUT"

echo ""
echo "Case 10: --help documents the time box and exit codes"
help_out="$(bash "$BACKFILL" --help 2>&1)"
assert_has "help names --time-box" "--time-box" "$help_out"
assert_has "help documents exit 3" "3 partial" "$help_out"

echo ""
echo "Case 11: the same command in another repository does not pick up the saved state"
SB="$TMP_ROOT/case11"
STATE="$SB/state.json"
CODEX="$SB/codex-sessions"
mkdir -p "$SB/home" "$CODEX"
for r in a b; do
    mkdir -p "$SB/repo-$r/.claude" "$SB/vault-$r"
    git -C "$SB/repo-$r" init -q
    printf '{"enabled":true,"vault_path":"%s"}\n' "$SB/vault-$r" > "$SB/repo-$r/.claude/end-session-wiki.json"
done
jq -n --arg a "$SB/vault-a" --arg b "$SB/vault-b" '{vaults: {a: $a, b: $b}}' > "$SB/luna-vaults.json"
n=0
for r in b b a a; do
    n=$((n + 1))
    {
        jq -cn --arg id "tb-codex-$n" --arg cwd "$SB/repo-$r" \
            '{timestamp:"2026-06-20T06:00:00Z",type:"session_meta",payload:{id:$id,timestamp:"2026-06-20T06:00:00Z",originator:"codex_cli_rs",cwd:$cwd}}'
        jq -cn '{timestamp:"2026-06-20T06:02:00Z",type:"response_item",payload:{type:"custom_tool_call",name:"exec",input:"const result = await tools.exec_command({cmd:\"git status\"});",call_id:"call_fixture"}}'
        jq -cn '{timestamp:"2026-06-20T06:05:00Z",type:"response_item",payload:{type:"message",role:"assistant",content:[{type:"output_text",text:"Codex fixture reply."}],phase:"final_answer"}}'
    } > "$CODEX/rollout-2026-06-20T06-00-00-tb-codex-$n.jsonl"
done
printf '0\n' > "$SB/clock"
run_in_repo() {
    OUT="$(cd "$SB/repo-$1" && HOME="$SB/home" STEP_CLOCK_FILE="$SB/clock" BACKFILL_NOW_CMD="$STEP_CLOCK" \
        bash "$BACKFILL" --source codex --codex-sessions-dir "$CODEX" --state-file "$STATE" \
        --vault-registry "$SB/luna-vaults.json" --time-box "$2" 2>&1)"
    RC=$?
}
vault_notes() { find "$SB/vault-$1/sessions" -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' '; }
run_in_repo a 25
assert_eq "first repository is cut" 3 "$RC"
run_in_repo b 1000
assert_eq "second repository completes" 0 "$RC"
assert_lacks "second repository starts its own run" "resumed after" "$OUT"
assert_eq "second repository has both its notes" 2 "$(vault_notes b)"
run_in_repo a 1000
assert_has "first repository still resumes" "resumed after 3 session(s)" "$OUT"
assert_eq "first repository has both its notes" 2 "$(vault_notes a)"

echo ""
printf 'Results: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
