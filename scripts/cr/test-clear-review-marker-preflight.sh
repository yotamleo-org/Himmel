#!/usr/bin/env bash
# Tests for clear-review-marker.sh --preflight (every missing floor in one run,
# nothing written) and exit 75 for a CI run still pending, in both modes.
# Promise: --preflight lists every missing floor and writes nothing; a pending CI run exits 75, not a refusal.
set -uo pipefail

unset ARMAUTOMERGE CR_MERGE_GATE_OK CR_REQUIRE_CROSS_MODEL CHECK_CI_DISTINCT_DEADLINE
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
export FORCE_COLOR=3
export HIMMEL_POLICY_FOLLOWS_HOME=1

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB_DIR="$SCRIPT_DIR/../lib"
# shellcheck source=../lib/fixture-tempdir.sh
. "$LIB_DIR/fixture-tempdir.sh"

PASS=0
FAIL=0
OUT=""
RC=0
pass() { PASS=$((PASS + 1)); }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1" >&2; }

REPO_TEMPLATE=""
FLOOR_KEYS=$(fixture_mktemp_dir) || { echo "FAIL: mktemp for the key dir failed" >&2; exit 1; }
trap '[ -n "$REPO_TEMPLATE" ] && rm -rf "$REPO_TEMPLATE"; rm -rf "$FLOOR_KEYS"' EXIT
export CR_FLOOR_KEY_DIR="$FLOOR_KEYS/keys"
export HOME="$FLOOR_KEYS/home"
mkdir -p "$HOME"
export MERGE_BLOCK_ALERT_CMD=true

build_repo_template() {
    REPO_TEMPLATE=$(fixture_mktemp_dir) || return 1
    (
        fixture_enter_git_init_dir "$REPO_TEMPLATE" || exit 1
        git init -q -b main .
        git config user.email t@t.t; git config user.name t
        echo hi > f.txt
        git add f.txt
        git commit -qm "base"
        git checkout -qb feat/x
        echo more >> f.txt
        echo ':' > g.sh
        git add g.sh
        git commit -qam "work"
        git init -q --bare .git/test-origin.git
        git remote add origin .git/test-origin.git
        git push -q -u origin feat/x
    ) >/dev/null 2>&1 || { rm -rf "$REPO_TEMPLATE"; return 1; }
    mkdir -p "$REPO_TEMPLATE/scripts/cr" "$REPO_TEMPLATE/scripts/lib" "$REPO_TEMPLATE/scripts/lint" "$REPO_TEMPLATE/bin" \
        || { rm -rf "$REPO_TEMPLATE"; return 1; }
    mkdir -p "$REPO_TEMPLATE/scripts/handover"
    cp "$SCRIPT_DIR/../handover/blast-scope.cjs" "$SCRIPT_DIR/../handover/claude-floor.mjs" "$REPO_TEMPLATE/scripts/handover/" || return 1
    local f
    for f in clear-review-marker.sh ledger-append.sh anchor-handoff.sh review-round.sh ledger-amend-auth.js; do
        cp "$SCRIPT_DIR/$f" "$REPO_TEMPLATE/scripts/cr/$f" \
            || { echo "FAIL: cp $f into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    done
    for f in chokepoint-seam-guard.sh shared-branch-lock.sh prim.sh review-default-base.sh timeout-bin.sh merge-block-alert.sh; do
        cp "$LIB_DIR/$f" "$REPO_TEMPLATE/scripts/lib/$f" \
            || { echo "FAIL: cp $f into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    done
    cp "$SCRIPT_DIR/../lint/check-history-comments.sh" "$SCRIPT_DIR/../lint/ticket-refs.awk" "$SCRIPT_DIR/../lint/ticket-ref-allow.tsv" "$REPO_TEMPLATE/scripts/lint/" \
        || { echo "FAIL: cp history-comments gate files into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    git -C "$REPO_TEMPLATE" add -A scripts/cr scripts/lib scripts/lint bin \
        || { echo "FAIL: git add of template scaffold failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
}
build_repo_template || { echo "FAIL: could not build repo template fixture" >&2; exit 1; }

make_repo() {
    tmp=$(fixture_mktemp_dir) || return 1
    cp -R "$REPO_TEMPLATE"/. "$tmp"/ || { rm -rf "$tmp"; return 1; }
    sha=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
    base=$(git -C "$tmp" rev-parse --verify refs/heads/main)
    mkdir -p "$tmp/.git/cr-pending/feat"
    printf '2026-12-01T10:00:00+00:00 | %s | full | origin | refs/heads/feat/x | .git/test-origin.git | %s\n' "$sha" "$base" > "$tmp/.git/cr-pending/feat/x"
}

write_ledger() {
    local tmp="$1" l; shift
    : > "$tmp/.git/cr-critic-scores.jsonl"
    for l in "$@"; do printf '%s\n' "$l" >> "$tmp/.git/cr-critic-scores.jsonl"; done
}
avail_ok() { printf '{"kind":"avail","head":"%s","model":"codex","status":"ok"}' "$1"; }
score_row() { printf '{"kind":"score","ts":"2026-12-01T10:30:00Z","branch":"feat/x","head":"%s","model":"codex"}' "$1"; }
fixed_sug() { printf '{"kind":"finding","branch":"feat/x","head":"%s","model":"codex","finding_id":"codex-1","severity":"sug","file":"g.sh","line":1,"verdict":"fixed"}' "$1"; }

stub_gh() {
    cat > "$1/bin/gh" <<STUB
#!/usr/bin/env bash
for a in "\$@"; do [ "\$a" = "--head" ] && { [ -z "${2:-}" ] || echo "7 ${2:-}"; exit 0; }; done
exit 1
STUB
    chmod +x "$1/bin/gh"
}
stub_check_ci() {
    printf '#!/usr/bin/env bash\nexit %s\n' "$2" > "$1/scripts/check-ci.sh"
    chmod +x "$1/scripts/check-ci.sh"
}
stub_check_ci_deadline_pending() {
    cat > "$1/scripts/check-ci.sh" <<'STUB'
#!/usr/bin/env bash
echo "check-ci: DEADLINE-PENDING" >&2
[ "${CHECK_CI_DISTINCT_DEADLINE:-0}" = 1 ] && exit 7
exit 2
STUB
    chmod +x "$1/scripts/check-ci.sh"
}

run_gate() {
    RC=0
    OUT=$(cd "$tmp" && env HIMMEL_REPO="$tmp" PATH="$tmp/bin:$PATH" bash "$tmp/scripts/cr/clear-review-marker.sh" "$@" 2>&1) || RC=$?
}
expect_rc() { if [ "$RC" -eq "$1" ]; then pass; else fail "$2 (expected rc=$1, got $RC)"; echo "    out: $OUT" >&2; fi; }
expect_out() { if grep -qE -- "$1" <<< "$OUT"; then pass; else fail "$2"; echo "    out: $OUT" >&2; fi; }
expect_no_out() { if grep -qE -- "$1" <<< "$OUT"; then fail "$2"; echo "    out: $OUT" >&2; else pass; fi; }
marker_kept() { if [ -f "$tmp/.git/cr-pending/feat/x" ]; then pass; else fail "$1: the marker must remain"; fi; }
no_log() { if [ -e "$tmp/.git/clear-cr-marker.log" ]; then fail "$1: preflight must not write the clear-marker log"; else pass; fi; }

echo "== clear-review-marker.sh --preflight tests =="

make_repo || exit 1
write_ledger "$tmp" "$(score_row "$sha")" "$(fixed_sug "$sha")"
ledger_before=$(cksum < "$tmp/.git/cr-critic-scores.jsonl")
stub_gh "$tmp"; stub_check_ci "$tmp" 0
run_gate --preflight
expect_rc 14 "three missing floors: preflight exits 14"
expect_out 'MISSING reason=no-responders' "preflight names the missing critic response"
expect_out 'MISSING reason=missing-variant-sweep' "preflight names the missing variant sweep"
expect_out 'MISSING reason=missing-preflight' "preflight names the missing known-findings preflight row"
expect_out 'write-verdicts\.sh sweep' "preflight prints the sweep fix command"
expect_out 'ledger-append\.sh preflight' "preflight prints the preflight-row fix command"
expect_out 'Run /pr-check on this HEAD' "preflight prints the responder fix"
marker_kept "three missing floors preflight"
no_log "three missing floors preflight"
if [ "$(cksum < "$tmp/.git/cr-critic-scores.jsonl")" = "$ledger_before" ]; then pass; else fail "preflight must not write the ledger"; fi
run_gate
expect_rc 14 "three missing floors: clear mode still refuses with 14"
expect_out 'REFUSED reason=no-responders' "clear mode still refuses at the first floor"
expect_no_out 'missing-variant-sweep' "clear mode still stops at the first floor"
marker_kept "three missing floors clear"
rm -rf "$tmp"

make_repo || exit 1
write_ledger "$tmp" "$(avail_ok "$sha")"
stub_gh "$tmp" "$sha"; stub_check_ci_deadline_pending "$tmp"
run_gate
expect_rc 75 "CI pending: clear mode exits 75"
expect_out 'WAIT reason=ci-pending' "CI pending is logged as a wait"
expect_no_out 'REFUSED' "CI pending is not a refusal"
marker_kept "CI pending clear"
if grep -q 'REFUSED' "$tmp/.git/clear-cr-marker.log" 2>/dev/null; then fail "CI pending wrote a REFUSED log row"; else pass; fi
rm -f "$tmp/.git/clear-cr-marker.log"
run_gate --preflight
expect_rc 75 "CI pending: preflight exits 75"
expect_out 'WAIT reason=ci-pending' "preflight reports the CI wait"
marker_kept "CI pending preflight"
no_log "CI pending preflight"
rm -rf "$tmp"

make_repo || exit 1
write_ledger "$tmp" "$(score_row "$sha")"
stub_gh "$tmp" "$sha"; stub_check_ci "$tmp" 1
run_gate --preflight
expect_rc 14 "floor gap plus red CI: preflight exits 14"
expect_out 'MISSING reason=no-responders' "preflight names the floor gap beside red CI"
expect_out 'MISSING reason=missing-preflight' "preflight names the preflight-row gap beside red CI"
expect_out 'MISSING reason=ci-not-green' "preflight names red CI beside the floor gaps"
no_log "red CI preflight"
rm -rf "$tmp"

make_repo || exit 1
write_ledger "$tmp" "$(score_row "$sha")"
stub_gh "$tmp"; stub_check_ci "$tmp" 0
CR_REQUIRE_CROSS_MODEL=1 run_gate --preflight
expect_rc 14 "two floor gaps: preflight exits 14"
expect_out 'MISSING reason=no-responders' "preflight names the first floor gap"
expect_out 'MISSING reason=no-cross-model' "preflight names the second floor gap"
no_log "two floor gaps preflight"
CR_REQUIRE_CROSS_MODEL=1 run_gate
expect_rc 14 "two floor gaps: clear mode refuses with 14"
expect_no_out 'no-cross-model' "clear mode stops at the first floor gap"
rm -rf "$tmp"

make_repo || exit 1
write_ledger "$tmp" "$(avail_ok "$sha")"
stub_gh "$tmp" "$sha"; stub_check_ci "$tmp" 1
run_gate
expect_rc 16 "red CI: clear mode still exits 16"
expect_out 'REFUSED reason=ci-not-green' "red CI is still a refusal"
rm -rf "$tmp"

make_repo || exit 1
write_ledger "$tmp" "$(avail_ok "$sha")"
stub_gh "$tmp"; stub_check_ci "$tmp" 0
run_gate --preflight
expect_rc 0 "complete fixture: preflight exits 0"
expect_out 'preflight: every floor holds' "preflight says the clear would pass"
marker_kept "complete fixture preflight"
no_log "complete fixture preflight"
run_gate
expect_rc 0 "complete fixture: clear mode clears"
if [ -f "$tmp/.git/cr-pending/feat/x" ]; then fail "complete fixture: the marker must be cleared"; else pass; fi
if grep -q "CLEARED branch=feat/x sha=$sha responders=1" "$tmp/.git/clear-cr-marker.log"; then pass; else fail "complete fixture: the CLEARED log row is unchanged"; fi
rm -rf "$tmp"

make_repo || exit 1
write_ledger "$tmp" "$(avail_ok "$sha")"
stub_gh "$tmp"; stub_check_ci "$tmp" 0
for _combo in --dry-run --pre-push --check-findings; do
    run_gate --preflight "$_combo"
    expect_rc 10 "--preflight with $_combo is a usage error"
done
rm -rf "$tmp"

echo "preflight: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
