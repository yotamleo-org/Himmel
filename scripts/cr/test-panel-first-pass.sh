#!/usr/bin/env bash
# shellcheck shell=bash extended-analysis=false
# scripts/cr/test-panel-first-pass.sh -- smoke test for panel-first-pass.sh
# Bash 3.2 safe.
#
# Hermetic: builds a throwaway git repo under mktemp plus a throwaway
# "scripts" tree that mirrors the real scripts/cr, scripts/guardrails,
# scripts/lib layout -- a COPY of panel-first-pass.sh under test, REAL
# (unmodified) copies of guardrails/lib.sh and lib/load-dotenv.sh (this
# suite does not re-test default_branch/load_dotenv), and a STUBBED
# critic-panel.sh so no run ever reaches the real one, which spends the
# operator's paid OpenAI bank. The stub is a PATH-side fixture, not a
# test-only env seam added to panel-first-pass.sh itself: the script under
# test always resolves critic-panel.sh from its own HIMMEL_ROOT, so pointing
# HIMMEL_ROOT at the fixture tree is enough to intercept the call.
#
# No network: the panel is stubbed and the real `rtk` binary (if installed
# on this operator's machine) is excluded from PATH below, so the rc=1
# fail-open case never nondeterministically takes the rtk-retry branch.
# No writes outside the fixture: asserted at the end by checking the script's
# own mktemp scratch files (cr-panel-avail.*) never survive in the shared
# system temp dir. (A whole-repo `git status --porcelain` diff was tried
# first and dropped: this worktree has other workers committing
# unrelated scripts/cr/* files concurrently, so that diff is contaminated by
# noise that has nothing to do with this script.)
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"

# shellcheck source=../lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$HERE/../lib/fixture-tempdir.sh"
tmp="$(fixture_mktemp_dir)" || exit 1
trap 'rm -rf "$tmp"' EXIT
fail=0

ok()  { echo "ok - $1"; }
bad() { echo "FAIL - $1"; fail=1; }

assert_has() {
    case "$1" in
        *"$2"*) ok "$3" ;;
        *) bad "$3 (missing '$2'; got: $1)" ;;
    esac
}
assert_lacks() {
    case "$1" in
        *"$2"*) bad "$3 (unexpectedly contains '$2'; got: $1)" ;;
        *) ok "$3" ;;
    esac
}

_list_panel_avail_tmp() {
    (
        shopt -s nullglob
        for f in "${TMPDIR:-/tmp}"/cr-panel-avail.* "${TMPDIR:-/tmp}"/cr-pfp-ctx.*; do
            printf '%s\n' "$f"
        done
    ) | sort
}

_rtk_bin="$(command -v rtk 2>/dev/null || true)"
if [ -n "$_rtk_bin" ]; then
    _rtk_dir="$(dirname "$_rtk_bin")"
    _newpath=""
    _old_ifs="$IFS"; IFS=':'
    for _p in $PATH; do
        if [ "$_p" != "$_rtk_dir" ]; then
            _newpath="${_newpath:+$_newpath:}$_p"
        fi
    done
    IFS="$_old_ifs"
    PATH="$_newpath"; export PATH
fi

unset HIMMEL_SESSION_LANE

fx="$tmp/fx"
mkdir -p "$fx/scripts/cr" "$fx/scripts/guardrails" "$fx/scripts/lib"
cp "$HERE/panel-first-pass.sh" "$fx/scripts/cr/panel-first-pass.sh"
[ ! -f "$HERE/pr-check-step0-head.sh" ] || cp "$HERE/pr-check-step0-head.sh" "$fx/scripts/cr/pr-check-step0-head.sh"
cp "$HERE/anchor-handoff.sh" "$fx/scripts/cr/anchor-handoff.sh"
cp "$HERE/base-resolver.sh" "$fx/scripts/cr/base-resolver.sh"
cp "$HERE/review-round.sh" "$fx/scripts/cr/review-round.sh"
cp "$HERE/ledger-amend-auth.js" "$fx/scripts/cr/ledger-amend-auth.js"
cp "$HERE/known-findings.sh" "$HERE/known-findings.json" "$HERE/ledger-append.sh" "$HERE/critic-pre-existing-tag.py" "$fx/scripts/cr/"
cp "$HERE/../guardrails/lib.sh" "$fx/scripts/guardrails/lib.sh"
cp "$HERE/../lib/load-dotenv.sh" "$fx/scripts/lib/load-dotenv.sh"
cp "$HERE/../lib/station-id.cjs" "$HERE/../lib/policy-home.cjs" "$HERE/../lib/config-seam-gate.sh" "$HERE/../lib/chokepoint-seam-guard.sh" "$fx/scripts/lib/"
cp "$HERE/../lib/shared-branch-lock.sh" "$fx/scripts/lib/shared-branch-lock.sh"
cp "$HERE/critic-context-pack.sh" "$fx/scripts/cr/critic-context-pack.sh"
cp "$HERE/../lib/prim.sh" "$HERE/../lib/git-clean.sh" "$fx/scripts/lib/"
chmod +x "$fx/scripts/cr/panel-first-pass.sh"
mkdir -p "$fx/scripts/ledger"
cp "$HERE/../ledger/ceiling-lookup.sh" "$HERE/../ledger/ledger-lib.sh" "$fx/scripts/ledger/"
cp "$HERE/../lib/session-lane.sh" "$fx/scripts/lib/session-lane.sh"
cp "$HERE/../lib/timeout-bin.sh" "$fx/scripts/lib/timeout-bin.sh"
export HIMMEL_REPO="$fx" HIMMEL_CEILINGS_LEDGER="$tmp/no-ceilings-ledger.tsv"
case "$HIMMEL_CEILINGS_LEDGER" in "$tmp"/*) ok "the ceilings ledger is pinned inside the fixture" ;; *) bad "the ceilings ledger escapes the fixture"; exit 1 ;; esac
assert_no_ceilings() { assert_lacks "$1" "CEILINGS:" "$2 prints no CEILINGS header"; }
ceilings_count() { printf '%s\n' "$1" | grep -c '^CEILINGS:' | tr -d ' '; }

CALL_LOG="$tmp/panel-calls.log"
export CALL_LOG
ARGS_LOG="$tmp/panel-args.log"
export ARGS_LOG
cat > "$fx/scripts/cr/critic-panel.sh" <<'STUBEOF'
#!/usr/bin/env bash
case " $* " in *" --pin-ref refs/himmel/outside/0..0 "*) echo "critic-panel.sh: REFUSING --pin-ref refs/himmel/outside/0..0 — not a commit (stub of the real refusal)" >&2; exit 7 ;; esac
printf 'called\n' >> "$CALL_LOG"
printf '%s\n' "$*" >> "$ARGS_LOG"
# STDIN_LOG keeps the diff the panel was handed; CTX_COPY keeps the context
# file it was handed (the script under test removes its own copy on exit).
if [ -n "${STDIN_LOG:-}" ]; then cat > "$STDIN_LOG"; else cat >/dev/null; fi
if [ -n "${CTX_COPY:-}" ]; then
    _prev=""
    for _a in "$@"; do
        if [ "$_prev" = "--context-file" ] && [ -n "$_a" ] && [ -f "$_a" ]; then cp "$_a" "$CTX_COPY"; fi
        _prev="$_a"
    done
fi
if [ -n "${PROBE_LEDGER:-}" ]; then
    if grep -qF '"kind":"preflight"' "$PROBE_LEDGER" 2>/dev/null; then echo yes; else echo no; fi > "$PROBE_OUT"
fi
if [ -n "${STUB_ROWS:-}" ]; then
    _sb="" _sh="" _p=""
    for _a in "$@"; do
        case "$_p" in --branch) _sb="$_a" ;; --head) _sh="$_a" ;; esac
        _p="$_a"
    done
    for _row in $STUB_ROWS; do
        _m="${_row%%:*}" _rest="${_row#*:}"
        _st="${_rest%%:*}" _rs=""
        [ "$_rest" = "$_st" ] || _rs="${_rest#*:}"
        CR_LEDGER="$(git rev-parse --git-common-dir)/cr-critic-scores.jsonl" bash "$(dirname "$0")/ledger-append.sh" avail \
            --branch "$_sb" --head "$_sh" --model "$_m" --status "$_st" ${_rs:+--reason "$_rs"} >/dev/null 2>&1
        if [ -n "${STUB_QUIET:-}" ]; then :
        elif [ "$_st" = ok ]; then echo "panel-availability: $_m ok" >&2
        else echo "panel-availability: $_m unavailable (rc=1) reason=$_rs" >&2
        fi
    done
fi
[ -n "${FAKE_OUT:-}" ] && printf '%s\n' "$FAKE_OUT"
[ -n "${FAKE_ERR:-}" ] && printf '%s\n' "$FAKE_ERR" >&2
[ -z "${FAKE_SLEEP:-}" ] || sleep "$FAKE_SLEEP"
if [ -n "${FAKE_RC_RETRY:-}" ] && [ "$(wc -l < "$CALL_LOG")" -gt 1 ]; then exit "$FAKE_RC_RETRY"; fi
exit "${FAKE_RC:-0}"
STUBEOF
chmod +x "$fx/scripts/cr/critic-panel.sh"
SCRIPT="$fx/scripts/cr/panel-first-pass.sh"

mkdir -p "$tmp/ghbin"
cat > "$tmp/ghbin/gh" <<'GHEOF'
#!/usr/bin/env bash
if [ "${1:-}" = api ] && [ "${2:-}" = --paginate ]; then
    case "${3:-}" in
        repos/*/commits/*/check-runs) [ -z "${GH_CHECKRUNS_FILE:-}" ] || cat "$GH_CHECKRUNS_FILE"; exit 0 ;;
    esac
fi
if [ "${1:-}" = api ]; then
    case "${2:-}" in
        repos/*/compare/*)
            [ "${GH_COMPARE_RC:-0}" = 0 ] || exit "$GH_COMPARE_RC"
            _br="${2##*...}"
            if [ "$_br" = "${GH_REMOTE_DEFAULT:-main}" ]; then
                printf '%s\n' "${GH_COMPARE_STATUS:-ahead}"
            else
                printf 'identical\n'
            fi
            exit 0 ;;
        'repos/{owner}/{repo}')
            printf '%s\n' "${GH_REMOTE_DEFAULT:-main}"
            exit 0 ;;
    esac
fi
printf 'unexpected gh invocation\n' >&2
exit 1
GHEOF
chmod +x "$tmp/ghbin/gh"
PATH="$tmp/ghbin:$PATH"; export PATH

repo="$tmp/repo"
mkdir -p "$repo"
(
    fixture_enter_git_init_dir "$repo" || exit 1
    git -c init.defaultBranch=main init -q
    git config user.email t@t.test
    git config user.name tester
    git config commit.gpgsign false
    echo base > f.txt
    git add f.txt
    git commit -q -m init
    git checkout -q -b feature
    echo change >> f.txt
    git commit -q -am change
    git branch feature-empty main
) || { echo "FAIL: fixture repo setup failed" >&2; exit 1; }

main_sha="$(git -C "$repo" rev-parse main)"
feature_sha="$(git -C "$repo" rev-parse feature)"
empty_sha="$(git -C "$repo" rev-parse feature-empty)"

_pre_tmp="$(_list_panel_avail_tmp)"

rm -f "$CALL_LOG" "$tmp/err"
out="$( (cd "$repo" && bash "$SCRIPT" --branch feature) 2>"$tmp/err" )"; rc=$?
err="$(cat "$tmp/err")"
if [ "$rc" -eq 2 ]; then ok "T1 missing --head exits 2"; else bad "T1 missing --head exit (got $rc)"; fi
assert_has "$err" "no step 0 head record for 'feature'" "T1 H6 diagnostic names the missing record"
assert_has "$err" "pr-check-step0.sh" "T1 H6 diagnostic names the step 0 command"
assert_no_ceilings "$err" "T1 exit 2"
if [ -f "$CALL_LOG" ]; then bad "T1 panel invoked on a usage error"; else ok "T1 panel never invoked"; fi
if grep -qF '"kind":"preflight"' "$repo/.git/cr-critic-scores.jsonl" 2>/dev/null; then bad "T1 H6 a preflight row was written"; else ok "T1 H6 no preflight row"; fi

rm -f "$CALL_LOG" "$tmp/err"
out="$( (cd "$repo" && bash "$SCRIPT" --head "$feature_sha") 2>"$tmp/err" )"; rc=$?
err="$(cat "$tmp/err")"
if [ "$rc" -eq 2 ]; then ok "T2 missing --branch exits 2"; else bad "T2 missing --branch exit (got $rc)"; fi
assert_has "$err" "--branch is required" "T2 diagnostic on stderr"
if [ -f "$CALL_LOG" ]; then bad "T2 panel invoked on a usage error"; else ok "T2 panel never invoked"; fi

rm -f "$CALL_LOG" "$tmp/err"
out="$( (cd "$repo" && CR_PROFILE=none bash "$SCRIPT" --head "$feature_sha" --branch feature) 2>"$tmp/err" )"; rc=$?
if [ "$rc" -eq 0 ]; then ok "T3 CR_PROFILE=none exits 0"; else bad "T3 CR_PROFILE=none exit (got $rc)"; fi
assert_has "$out" "claude-only review (CR_PROFILE=none)" "T3 skip note on stdout"
assert_has "$out" "captured diff base: main ($main_sha)" "T3 captured-base line"
if [ -f "$CALL_LOG" ]; then bad "T3 panel invoked despite CR_PROFILE=none"; else ok "T3 panel never invoked"; fi

rm -f "$CALL_LOG" "$tmp/err"
git -C "$repo" worktree add -q "$tmp/wt-empty" feature-empty
out="$( (cd "$tmp/wt-empty" && bash "$SCRIPT" --head "$empty_sha" --branch feature-empty) 2>"$tmp/err" )"; rc=$?
if [ "$rc" -eq 0 ]; then ok "T4 empty diff exits 0"; else bad "T4 empty diff exit (got $rc)"; fi
assert_has "$out" "empty diff - critic panel skipped" "T4 skip note on stdout"
assert_has "$out" "captured diff base: main ($main_sha)" "T4 captured-base line"
if [ -f "$CALL_LOG" ]; then bad "T4 panel invoked on an empty diff"; else ok "T4 panel never invoked"; fi
err="$(cat "$tmp/err")"
assert_lacks "$err" "panel-elapsed:" "T4 no elapsed tell on a skip path (panel never invoked)"

rm -f "$CALL_LOG" "$tmp/err"
out="$( (cd "$repo" && FAKE_RC=7 FAKE_OUT='SENTINEL-EXIT7-FINDINGS' \
    FAKE_ERR='panel-availability: codex unavailable (rc=7)' \
    bash "$SCRIPT" --head "$feature_sha" --branch feature) 2>"$tmp/err" )"; rc=$?
err="$(cat "$tmp/err")"
if [ "$rc" -eq 7 ]; then ok "T5 panel exit 7 propagates as exit 7"; else bad "T5 panel exit 7 (got $rc)"; fi
assert_has "$err" "critic-panel.sh exit 7" "T5 ABORT text on stderr"
assert_has "$err" "Re-run /pr-check from step 1." "T5 ABORT re-run instruction"
assert_lacks "$out" "SENTINEL-EXIT7-FINDINGS" "T5 no findings fallback on stdout"
if [ -f "$CALL_LOG" ] && [ "$(wc -l < "$CALL_LOG" | tr -d ' ')" = "1" ]; then
    ok "T5 panel called exactly once (no rtk-retry on exit 7)"
else
    bad "T5 unexpected panel call count"
fi

t164_count() { grep -cF '"kind":"round-scope"' "$repo/.git/cr-critic-scores.jsonl" 2>/dev/null | tr -d ' '; }
t164_before="$(t164_count)"
rm -f "$CALL_LOG" "$tmp/err"
out="$( (cd "$repo" && FAKE_RC=1 FAKE_OUT='PHANTOM-FINDING-MUST-NOT-SURVIVE' \
    FAKE_ERR='panel-availability: codex unavailable (rc=1)' \
    bash "$SCRIPT" --head "$feature_sha" --branch feature) 2>"$tmp/err" )"; rc=$?
err="$(cat "$tmp/err")"
if [ "$rc" -eq 0 ]; then ok "T6 panel exit 1 degrades to exit 0"; else bad "T6 panel exit 1 exit (got $rc)"; fi
assert_has "$err" "critic panel unavailable (all critics failed) - claude-only review" "T6 fail-open message on stderr"
assert_has "$err" "panel-availability: codex unavailable (rc=1)" "T6 availability line surfaced on stderr"
assert_lacks "$out" "PHANTOM-FINDING-MUST-NOT-SURVIVE" "T6 findings reset to empty on fail-open"
assert_has "$err" "panel-elapsed:" "T6 elapsed tell printed for an invoked panel with an empty findings block"
if [ -f "$CALL_LOG" ] && [ "$(wc -l < "$CALL_LOG" | tr -d ' ')" = "1" ]; then
    ok "T6 panel called exactly once (rtk excluded from PATH)"
else
    bad "T6 unexpected panel call count"
fi

rm -f "$CALL_LOG" "$tmp/err"
out="$( (cd "$repo" && FAKE_RC=6 FAKE_OUT='PHANTOM-FINDING-MUST-NOT-SURVIVE' \
    bash "$SCRIPT" --head "$feature_sha" --branch feature) 2>"$tmp/err" )"; rc=$?
err="$(cat "$tmp/err")"
if [ "$rc" -eq 0 ]; then ok "T6b panel exit 6 degrades to exit 0"; else bad "T6b panel exit 6 exit (got $rc)"; fi
assert_has "$err" "critic panel REFUSED to certify this run (exit 6" "T6b refusal note on stderr"
assert_lacks "$err" "all critics failed" "T6b exit 6 is not described as all critics failed"
assert_lacks "$out" "PHANTOM-FINDING-MUST-NOT-SURVIVE" "T6b findings reset to empty"
rm -rf "$repo/.git/cr-review-rounds"
rm -f "$CALL_LOG" "$tmp/err"
out="$( (cd "$repo" && FAKE_RC=5 FAKE_OUT='[codex-1] f.txt:1 unsaved finding' \
    FAKE_ERR=$'panel-availability: codex ok\ncritic-panel.sh: CR-ledger append failed; this run is NOT certified' \
    bash "$SCRIPT" --head "$feature_sha" --branch feature) 2>"$tmp/err" )"; rc=$?
err="$(cat "$tmp/err")"
if [ "$rc" -eq 5 ]; then ok "T6f panel exit 5 aborts at exit 5"; else bad "T6f panel exit 5 (got $rc)"; fi
assert_has "$out" "[codex-1] f.txt:1 unsaved finding" "T6f findings stay visible"
assert_has "$err" "ABORT - critic-panel.sh exit 5" "T6f names the abort"
assert_has "$err" "critic-panel.sh: CR-ledger append failed" "T6f keeps the panel's cause"
assert_lacks "$err" "panel-availability:" "T6f emits no availability row"
if [ ! -e "$repo/.git/cr-review-rounds/feature.start.bak" ]; then ok "T6f the round is settled"; else bad "T6f exit 5 left the round snapshot"; fi
if [ "$(cat "$repo/.git/cr-review-rounds/feature.round" 2>/dev/null)" = 1 ]; then ok "T6f the round stays counted"; else bad "T6f .round after exit 5"; fi
rm -rf "$repo/.git/cr-review-rounds"
rm -f "$CALL_LOG" "$tmp/err"
out="$( (cd "$repo" && FAKE_RC=2 FAKE_ERR='critic-panel: mktemp failed' \
    bash "$SCRIPT" --head "$feature_sha" --branch feature) 2>"$tmp/err" )"; rc=$?
err="$(cat "$tmp/err")"
if [ "$rc" -eq 0 ]; then ok "T6e panel exit 2 degrades to exit 0"; else bad "T6e panel exit 2 exit (got $rc)"; fi
assert_has "$err" "critic panel unavailable (exit 2: critic-panel: mktemp failed - check free space in TMPDIR) - claude-only review" "T6e mktemp cause named on stderr"
assert_lacks "$err" "all critics failed" "T6e exit 2 is not described as all critics failed"
rm -rf "$repo/.git/cr-review-rounds"
rm -f "$CALL_LOG" "$tmp/err"
out="$( (cd "$repo" && FAKE_RC=2 FAKE_ERR='usage: critic-panel.sh [--worktree <path>]' \
    bash "$SCRIPT" --head "$feature_sha" --branch feature) 2>"$tmp/err" )"; rc=$?
err="$(cat "$tmp/err")"
assert_has "$err" "critic panel unavailable (exit 2: usage error: usage: critic-panel.sh [--worktree <path>]) - claude-only review" "T6e usage cause named on stderr"
assert_lacks "$err" "mktemp" "T6e usage-error exit 2 does not claim mktemp"
if [ "$(t164_count)" = "$t164_before" ]; then ok "T1.64 panel rc 1, 6 and 2 write no round-scope row"; else bad "T1.64 a claude-only fallback wrote a round-scope row ($t164_before before, $(t164_count) after)"; fi
rm -rf "$repo/.git/cr-review-rounds"

rm -f "$CALL_LOG" "$tmp/err"
out="$( (cd "$repo" && FAKE_RC=6 FAKE_ERR='critic-panel.sh: could not record certify-refused on the CR ledger' \
    bash "$SCRIPT" --head "$feature_sha" --branch feature) 2>"$tmp/err" )"; rc=$?
err="$(cat "$tmp/err")"
if [ "$rc" -eq 7 ]; then ok "T6c unrecorded refusal aborts at exit 7"; else bad "T6c unrecorded refusal exit (got $rc, want 7)"; fi
assert_has "$err" "could not be recorded" "T6c abort names the unrecorded refusal"
if [ ! -e "$repo/.git/cr-review-rounds/feature.round" ]; then ok "T6c the unrecorded refusal gives the round back (no .round, as before the start)"; else bad "T6c round after the unrecorded refusal (got $(cat "$repo/.git/cr-review-rounds/feature.round" 2>/dev/null), want no .round)"; fi
if [ ! -e "$repo/.git/cr-review-rounds/feature.head" ]; then ok "T6c the unrecorded refusal leaves no unreviewed .head"; else bad "T6c .head after the unrecorded refusal still names $(cat "$repo/.git/cr-review-rounds/feature.head")"; fi
rm -rf "$repo/.git/cr-review-rounds"

mkdir -p "$tmp/rtkbin"
printf '#!/usr/bin/env bash\necho "diff --git a/f.txt b/f.txt"\n' > "$tmp/rtkbin/rtk"
chmod +x "$tmp/rtkbin/rtk"
rm -f "$CALL_LOG" "$tmp/err"
out="$( (cd "$repo" && PATH="$tmp/rtkbin:$PATH" FAKE_RC=6 FAKE_RC_RETRY=1 \
    FAKE_ERR='critic-panel.sh: could not record certify-refused on the CR ledger' \
    bash "$SCRIPT" --head "$feature_sha" --branch feature) 2>"$tmp/err" )"; rc=$?
if [ "$rc" -eq 7 ]; then ok "T6d exit 6 with rtk on PATH still aborts at exit 7"; else bad "T6d exit 6 with rtk (got $rc, want 7)"; fi
if [ "$(wc -l < "$CALL_LOG")" -eq 1 ]; then ok "T6d exit 6 is not retried"; else bad "T6d panel calls (want 1)"; fi
rm -rf "$repo/.git/cr-review-rounds"

rm -f "$CALL_LOG" "$tmp/err"
out="$( (cd "$repo" && FAKE_RC=0 FAKE_OUT='[codex-1] f.txt:1 critical bug here' \
    FAKE_ERR='panel-availability: codex ok' \
    bash "$SCRIPT" --head "$feature_sha" --branch feature) 2>"$tmp/err" )"; rc=$?
err="$(cat "$tmp/err")"
if [ "$rc" -eq 0 ]; then ok "T7 panel exit 0 exits 0"; else bad "T7 panel exit 0 exit (got $rc)"; fi
assert_has "$out" "[codex-1] f.txt:1 critical bug here" "T7 findings on stdout"
assert_has "$err" "panel-availability: codex ok" "T7 availability on stderr"
assert_lacks "$out" "panel-availability: codex ok" "T7 availability NOT leaked onto stdout"
assert_lacks "$err" "[codex-1] f.txt:1 critical bug here" "T7 findings NOT leaked onto stderr"
assert_has "$out" "captured diff base: main ($main_sha)" "T7 captured-base line"
assert_lacks "$err" "panel-elapsed:" "T7 no elapsed tell when the panel returned findings"

BOGUS_SHA="0000000000000000000000000000000000000000"
rm -f "$CALL_LOG" "$tmp/err"
out="$( (cd "$repo" && FAKE_RC=0 FAKE_OUT='MUST-NOT-REVIEW' \
    bash "$SCRIPT" --head "$BOGUS_SHA" --branch feature) 2>"$tmp/err" )"; rc=$?
err="$(cat "$tmp/err")"
if [ "$rc" -eq 7 ]; then ok "T8 unresolvable --head exits 7"; else bad "T8 unresolvable --head exit (got $rc, want 7)"; fi
assert_has "$err" "--head $BOGUS_SHA does not resolve to a commit in this repo" "T8 ABORT names the argument, not the panel"
assert_has "$err" "pr-check-step0.sh" "T8 H6 the remedy names step 0"
assert_lacks "$err" "never expand a short hash by hand" "T8 H6 the old remedy text is gone"
assert_lacks "$err" "critic panel unavailable" "T8 must NOT report a critic outage for a caller error"
assert_no_ceilings "$err" "T8 a pre-round exit 7"
assert_lacks "$out" "MUST-NOT-REVIEW" "T8 no findings from a run that never reviewed"
if [ -f "$CALL_LOG" ]; then bad "T8 panel invoked on an unresolvable pin"; else ok "T8 panel never invoked"; fi

mutant="$fx/scripts/cr/panel-first-pass.mutant.sh"
awk '
    index($0, "if ! git rev-parse --verify --quiet") == 1 && index($0, "HEAD_SHA") { drop = 1 }
    drop && $0 == "fi" { drop = 0; next }
    !drop { print }
' "$SCRIPT" > "$mutant"
if cmp -s "$SCRIPT" "$mutant"; then
    bad "T9 control is VACUOUS: the guard-deleting mutation matched nothing, so the mutant is the fixed script"
else
    ok "T9 mutation applied (guard block removed)"
    if grep -q 'does not resolve to a commit in this repo' "$mutant"; then
        bad "T9 control is VACUOUS: the mutant still carries the guard's ABORT message"
    else
        ok "T9 mutant no longer carries the guard"
    fi
    rm -f "$CALL_LOG" "$tmp/err"
    out="$( (cd "$repo" && bash "$mutant" --head "$BOGUS_SHA" --branch feature) 2>"$tmp/err" )"; rc=$?
    err="$(cat "$tmp/err")"
    assert_has "$out" "captured diff base: main ($main_sha)" "T9 control RAN (produced the captured-base line)"
    if [ "$rc" -eq 0 ]; then ok "T9 control reproduces the exact defect (exit 0 on an unresolvable pin)"; else bad "T9 control did not reproduce the defect: exit $rc, want the pre-fix 0"; fi
    assert_has "$err" "critic panel unavailable" "T9 control reproduces the misleading outage message"
fi

up="$tmp/upstream.git"
mkdir -p "$up"
git init -q --bare "$up"
repo2="$tmp/repo2"
mkdir -p "$repo2"
(
    fixture_enter_git_init_dir "$repo2" || exit 1
    git -c init.defaultBranch=main init -q
    git config user.email t@t.test
    git config user.name tester
    git config commit.gpgsign false
    echo A > f.txt
    git add f.txt
    git commit -q -m A
    echo B >> f.txt
    git commit -q -am B
    git remote add origin "$up"
    git push -q origin main
    git remote set-head origin -a >/dev/null 2>&1 || true
    git checkout -q -b feature
    echo C >> f.txt
    git commit -q -am C
    stale_main="$(git rev-parse main~1)"
    git update-ref refs/heads/main "$stale_main"
    git update-ref refs/remotes/origin/main "$stale_main"
) || { echo "FAIL: T10 fixture setup failed" >&2; exit 1; }

r2_local_main="$(git -C "$repo2" rev-parse refs/heads/main)"
r2_stale_origin_main="$(git -C "$repo2" rev-parse refs/remotes/origin/main)"
r2_upstream_main="$(git --git-dir="$up" rev-parse refs/heads/main)"
r2_feature="$(git -C "$repo2" rev-parse feature)"

if [ "$r2_local_main" = "$r2_stale_origin_main" ] && [ "$r2_stale_origin_main" != "$r2_upstream_main" ]; then
    ok "T10 fixture starts stale: local/main and cached origin/main are $r2_local_main; upstream main is $r2_upstream_main"
else
    bad "T10 fixture is VACUOUS: expected both cached refs stale behind upstream"
fi

rm -f "$CALL_LOG" "$ARGS_LOG" "$tmp/err"
out="$( (cd "$repo2" && FAKE_RC=0 FAKE_OUT='[codex-1] f.txt:1 finding' \
    bash "$SCRIPT" --head "$r2_feature" --branch feature) 2>"$tmp/err" )"; rc=$?
err="$(cat "$tmp/err")"
if [ "$rc" -eq 0 ]; then ok "T10 exits 0"; else bad "T10 exit (got $rc)"; fi
r2_fetched_origin_main="$(git -C "$repo2" rev-parse refs/remotes/origin/main)"
assert_has "$out" "captured diff base: main ($r2_upstream_main)" "T10 fetches and captures current origin/main, not stale cached refs"
assert_lacks "$out" "main ($r2_local_main)" "T10 diff base does NOT carry stale local/cached main"
if [ "$r2_fetched_origin_main" = "$r2_upstream_main" ]; then
    ok "T10 fetch refreshed refs/remotes/origin/main"
else
    bad "T10 fetch did not refresh origin/main (got $r2_fetched_origin_main, want $r2_upstream_main)"
fi

if [ -f "$ARGS_LOG" ]; then
    args="$(cat "$ARGS_LOG")"
    assert_has "$args" "--base-sha $r2_upstream_main" "T12 panel received the fetched origin base sha"
    assert_lacks "$args" "--base-sha $r2_local_main" "T12 panel did NOT receive the stale local/cached base sha"
    _base_sha_count="$(grep -o -- '--base-sha' "$ARGS_LOG" | wc -l | tr -d ' ')"
    if [ "$_base_sha_count" = "1" ]; then
        ok "T12 exactly one --base-sha handoff (capture-once holds)"
    else
        bad "T12 expected exactly one --base-sha handoff, got $_base_sha_count"
    fi
else
    bad "T12 ARGS_LOG missing from the T10 run"
fi

rm -f "$CALL_LOG" "$tmp/err"
out="$( (cd "$repo" && FAKE_RC=0 FAKE_OUT='[codex-1] f.txt:1 finding' \
    bash "$SCRIPT" --head "$feature_sha" --branch feature) 2>"$tmp/err" )"; rc=$?
assert_has "$out" "captured diff base: main ($main_sha)" "T11 no-remote control resolves the local branch"

mutant2="$fx/scripts/cr/panel-first-pass.mutant2.sh"
# shellcheck disable=SC2016  # single-quoted sed programs match literal shell syntax in $SCRIPT
sed -e 's|! cr_fetch_base "$review_root" "$db"|! true|' \
    -e 's|^base_ref=.*|base_ref="$db"|' "$SCRIPT" > "$mutant2"
if cmp -s "$SCRIPT" "$mutant2"; then
    bad "T13 control is VACUOUS: the mutation matched nothing, so the mutant is the fixed script"
else
    ok "T13 mutation applied (fetch + origin-first resolution bypassed)"
    # shellcheck disable=SC2016  # literal source needle, not shell expansion
    if grep -q 'base_ref="$(cr_resolve_base_ref' "$mutant2"; then
        bad "T13 control is VACUOUS: the mutant still calls the origin-first resolver"
    else
        ok "T13 mutant now resolves the bare local \$db"
    fi
    chmod +x "$mutant2"
    rm -f "$CALL_LOG" "$ARGS_LOG" "$tmp/err"
    out="$( (cd "$repo2" && FAKE_RC=0 FAKE_OUT='[codex-1] f.txt:1 finding' \
        bash "$mutant2" --head "$r2_feature" --branch feature) 2>"$tmp/err" )"; rc=$?
    if [ "$rc" -eq 0 ]; then ok "T13 control RAN to completion (exit 0)"; else bad "T13 control did not run to completion: exit $rc"; fi
    assert_has "$out" "captured diff base: main ($r2_local_main)" "T13 control reproduces the SPECIFIC wrong value (stale local main)"
    assert_lacks "$out" "main ($r2_upstream_main)" "T13 control does not carry the correct fetched origin sha"
fi

repo3="$tmp/repo3"
mkdir -p "$repo3"
(
    fixture_enter_git_init_dir "$repo3" || exit 1
    git -c init.defaultBranch=main init -q
    git config user.email t@t.test
    git config user.name tester
    git config commit.gpgsign false
    echo A > f.txt
    git add f.txt
    git commit -q -m A
    up3="$tmp/upstream3.git"
    git init -q --bare "$up3"
    git remote add origin "$up3"
    git push -q origin main
    echo SHADOW > shadow.txt
    git add shadow.txt
    git commit -q -m shadow
    git update-ref refs/heads/origin/main HEAD
    git checkout -q main
) || { echo "FAIL: T14 fixture setup failed" >&2; exit 1; }
r3_tracking_main="$(git -C "$repo3" rev-parse refs/remotes/origin/main)"
r3_shadow_main="$(git -C "$repo3" rev-parse refs/heads/origin/main)"
if [ "$r3_tracking_main" = "$r3_shadow_main" ]; then
    bad "T14 fixture is VACUOUS: shadow branch and tracking ref point at the same commit"
else
    ok "T14 fixture has a real shadow: refs/heads/origin/main ($r3_shadow_main) != refs/remotes/origin/main ($r3_tracking_main)"
fi
r3_resolved="$( (
    . "$HERE/base-resolver.sh"
    cr_resolve_base_ref "$repo3" main
) )"
assert_has "$r3_resolved" "refs/remotes/origin/main" "T14 cr_resolve_base_ref returns the fully-qualified tracking ref"
r3_rev="$(git -C "$repo3" rev-parse --verify --quiet "$r3_resolved^{commit}" 2>/dev/null)" || r3_rev=""
if [ "$r3_rev" = "$r3_tracking_main" ]; then
    ok "T14 resolved ref rev-parses to the tracking commit, not the shadow branch"
else
    bad "T14 resolved ref rev-parsed to $r3_rev, want the tracking commit $r3_tracking_main (got shadow $r3_shadow_main?)"
fi

rm -rf "$repo/.git/cr-review-rounds"
rm -f "$CALL_LOG" "$tmp/err"
out="$( (cd "$repo" && GH_COMPARE_STATUS=diverged FAKE_RC=0 FAKE_OUT='MUST-NOT-REVIEW' \
    bash "$SCRIPT" --head "$feature_sha" --branch feature) 2>"$tmp/err" )"; rc=$?
err="$(cat "$tmp/err")"
if [ "$rc" -ne 0 ]; then ok "T15 a base the remote does not vouch for aborts the run (rc=$rc)"; else bad "T15 diverged base was accepted"; fi
assert_has "$err" "gh compare says 'diverged'" "T15 refusal names the remote verdict"
assert_lacks "$out" "MUST-NOT-REVIEW" "T15 no findings from a refused run"
if [ -f "$CALL_LOG" ]; then bad "T15 panel invoked past a refused base"; else ok "T15 panel never invoked"; fi
rm -rf "$repo/.git/cr-review-rounds"

ledger="$repo/.git/cr-critic-scores.jsonl"
probe="$tmp/probe-out"
rm -f "$ledger" "$probe" "$CALL_LOG" "$tmp/err"
rm -rf "$repo/.git/cr-review-rounds"
out="$( (cd "$repo" && PROBE_LEDGER="$ledger" PROBE_OUT="$probe" FAKE_RC=0 FAKE_OUT='[codex-1] f.txt:1 finding' \
    bash "$SCRIPT" --head "$feature_sha" --branch feature) 2>"$tmp/err" )"; rc=$?
err="$(cat "$tmp/err")"
if [ "$rc" -eq 0 ]; then ok "T16 clean diff runs the preflight and reaches round 1"; else bad "T16 exit (got $rc; err: $err)"; fi
assert_has "$(cat "$probe" 2>/dev/null)" "yes" "T16 preflight row on the ledger BEFORE the panel ran"
assert_has "$(cat "$ledger" 2>/dev/null)" "\"kind\":\"preflight\"" "T16 ledger holds a preflight row"
assert_has "$(cat "$ledger" 2>/dev/null)" "\"branch\":\"feature\"" "T16 preflight row stamped with the branch"
assert_has "$(cat "$ledger" 2>/dev/null)" "$feature_sha" "T16 preflight row stamped with the head"
assert_has "$out" "[codex-1] f.txt:1 finding" "T16 panel findings still reach stdout"
assert_has "$err" "preflight:" "T16 preflight summary line shown"

rm -f "$CALL_LOG" "$tmp/err"
rm -rf "$repo/.git/cr-review-rounds"
out="$( (cd "$repo" && FAKE_RC=0 bash "$SCRIPT" --head "$feature_sha" --branch feature) 2>"$tmp/err" )"; rc=$?
if [ "$rc" -eq 0 ]; then ok "T17 second run exits 0"; else bad "T17 second run exit (got $rc)"; fi
n_pre="$(grep -cF '"kind":"preflight"' "$ledger" 2>/dev/null)"
if [ "$n_pre" = 1 ]; then ok "T17 an existing preflight row is not duplicated"; else bad "T17 preflight rows after a second run (got $n_pre, want 1)"; fi

git -C "$repo" worktree add -q -b feature-hit "$tmp/wt-hit" main
(
    cd "$tmp/wt-hit" || exit 1
    mkdir -p scripts
    printf '#!/usr/bin/env bash\nrm -f /tmp/zz\n' > scripts/x.sh
    git add scripts/x.sh
    git -c user.email=t@t.test -c user.name=tester -c commit.gpgsign=false commit -q -m hit
) || bad "T18 fixture commit failed"
hit_sha="$(git -C "$tmp/wt-hit" rev-parse HEAD)"
rm -f "$CALL_LOG" "$tmp/err"
rm -rf "$repo/.git/cr-review-rounds"
out="$( (cd "$tmp/wt-hit" && FAKE_RC=0 bash "$SCRIPT" --head "$hit_sha" --branch feature-hit) 2>"$tmp/err" )"; rc=$?
err="$(cat "$tmp/err")"
if [ "$rc" -eq 3 ]; then ok "T18 open preflight hits exit 3"; else bad "T18 open hits exit (got $rc; err: $err)"; fi
assert_no_ceilings "$err" "T18 exit 3"
if [ -f "$CALL_LOG" ]; then bad "T18 panel invoked past open preflight hits"; else ok "T18 panel never invoked"; fi
assert_has "$err" "known-findings.sh" "T18 message names known-findings.sh"
assert_has "$err" "ledger-append.sh" "T18 message names ledger-append.sh preflight"
hit_rows="$(grep -F '"kind":"preflight"' "$ledger" | grep -F '"branch":"feature-hit"')"
if [ -n "$hit_rows" ]; then bad "T18 a preflight row was written for a branch with open hits"; else ok "T18 no preflight row for open hits"; fi
if compgen -G "$repo/.git/cr-review-rounds/*" >/dev/null; then bad "T18 a review round was started"; else ok "T18 no review round started"; fi
git -C "$repo" worktree remove --force "$tmp/wt-hit" 2>/dev/null
rm -rf "$repo/.git/cr-review-rounds"

kf_json="$fx/scripts/cr/known-findings.json"
cp "$kf_json" "$tmp/known-findings.json.orig"
printf '{ not json' > "$kf_json"
rm -f "$CALL_LOG" "$tmp/err"
rm -rf "$repo/.git/cr-review-rounds"
git -C "$repo" worktree add -q -b feature-kfcrash "$tmp/wt-kfcrash" main
(
    cd "$tmp/wt-kfcrash" || exit 1
    printf 'clean\n' > kfcrash.txt
    git add kfcrash.txt
    git -c user.email=t@t.test -c user.name=tester -c commit.gpgsign=false commit -q -m clean
) || bad "T19 fixture commit failed"
kfc_sha="$(git -C "$tmp/wt-kfcrash" rev-parse HEAD)"
out="$( (cd "$tmp/wt-kfcrash" && FAKE_RC=0 bash "$SCRIPT" --head "$kfc_sha" --branch feature-kfcrash) 2>"$tmp/err" )"; rc=$?
err="$(cat "$tmp/err")"
cp "$tmp/known-findings.json.orig" "$kf_json"
git -C "$repo" worktree remove --force "$tmp/wt-kfcrash" 2>/dev/null
if [ "$rc" -eq 9 ]; then ok "T19 a crashed known-findings.sh exits 9"; else bad "T19 crashed preflight exit (got $rc; err: $err)"; fi
assert_no_ceilings "$err" "T19 exit 9"
if [ -f "$CALL_LOG" ]; then bad "T19 panel invoked past a crashed preflight"; else ok "T19 panel never invoked"; fi
crash_rows="$(grep -F '"kind":"preflight"' "$ledger" | grep -F '"branch":"feature-kfcrash"')"
if [ -n "$crash_rows" ]; then bad "T19 a preflight row was written for a crashed preflight"; else ok "T19 no preflight row for a crashed preflight"; fi
if compgen -G "$repo/.git/cr-review-rounds/*" >/dev/null; then bad "T19 a review round was started"; else ok "T19 no review round started"; fi
assert_has "$err" "known-findings.sh" "T19 message names known-findings.sh"
rm -rf "$repo/.git/cr-review-rounds"

la="$fx/scripts/cr/ledger-append.sh"
cp "$la" "$tmp/ledger-append.sh.orig"
printf '#!/usr/bin/env bash\necho "ledger-append: refused" >&2\nexit 1\n' > "$la"
rm -f "$CALL_LOG" "$tmp/err"
rm -rf "$repo/.git/cr-review-rounds"
git -C "$repo" worktree add -q -b feature-lafail "$tmp/wt-lafail" main
(
    cd "$tmp/wt-lafail" || exit 1
    printf 'clean\n' > lafail.txt
    git add lafail.txt
    git -c user.email=t@t.test -c user.name=tester -c commit.gpgsign=false commit -q -m clean
) || bad "T20 fixture commit failed"
laf_sha="$(git -C "$tmp/wt-lafail" rev-parse HEAD)"
out="$( (cd "$tmp/wt-lafail" && FAKE_RC=0 bash "$SCRIPT" --head "$laf_sha" --branch feature-lafail) 2>"$tmp/err" )"; rc=$?
err="$(cat "$tmp/err")"
cp "$tmp/ledger-append.sh.orig" "$la"
git -C "$repo" worktree remove --force "$tmp/wt-lafail" 2>/dev/null
if [ "$rc" -eq 9 ]; then ok "T20 a refused ledger-append exits 9"; else bad "T20 unrecorded preflight exit (got $rc; err: $err)"; fi
if [ -f "$CALL_LOG" ]; then bad "T20 panel invoked past an unrecorded preflight"; else ok "T20 panel never invoked"; fi
la_rows="$(grep -F '"kind":"preflight"' "$ledger" | grep -F '"branch":"feature-lafail"')"
if [ -n "$la_rows" ]; then bad "T20 a preflight row exists for an unrecorded preflight"; else ok "T20 no preflight row"; fi
if compgen -G "$repo/.git/cr-review-rounds/*" >/dev/null; then bad "T20 a review round was started"; else ok "T20 no review round started"; fi
assert_has "$err" "ledger-append.sh" "T20 message names ledger-append.sh"
rm -rf "$repo/.git/cr-review-rounds"

amb="$tmp/ambient-ledger.jsonl"
kf_sh="$fx/scripts/cr/known-findings.sh"
cp "$kf_sh" "$tmp/known-findings.sh.orig"
# shellcheck disable=SC2016 # the stub body expands in the stub, not here
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "${CR_LEDGER:-unset}" > "%s"\nexit 0\n' "$tmp/kf-ledger-seen" > "$kf_sh"
rm -f "$amb" "$CALL_LOG" "$tmp/err" "$tmp/kf-ledger-seen"
git -C "$repo" worktree add -q -b feature-ambient "$tmp/wt-ambient" main
(
    cd "$tmp/wt-ambient" || exit 1
    printf 'clean\n' > ambient.txt
    git add ambient.txt
    git -c user.email=t@t.test -c user.name=tester -c commit.gpgsign=false commit -q -m clean
) || bad "T21 fixture commit failed"
amb_sha="$(git -C "$tmp/wt-ambient" rev-parse HEAD)"
out="$( (cd "$tmp/wt-ambient" && CR_LEDGER="$amb" FAKE_RC=0 bash "$SCRIPT" --head "$amb_sha" --branch feature-ambient) 2>"$tmp/err" )"; rc=$?
err="$(cat "$tmp/err")"
cp "$tmp/known-findings.sh.orig" "$kf_sh"
git -C "$repo" worktree remove --force "$tmp/wt-ambient" 2>/dev/null
kf_seen="$(cat "$tmp/kf-ledger-seen" 2>/dev/null)"
if [ "$kf_seen" = "$ledger" ]; then ok "T21 known-findings.sh reads the git-common ledger"; else bad "T21 known-findings.sh saw CR_LEDGER=$kf_seen (want $ledger)"; fi
if [ "$rc" -eq 0 ]; then ok "T21 run with an ambient CR_LEDGER exits 0"; else bad "T21 exit (got $rc; err: $err)"; fi
amb_rows="$(grep -F '"kind":"preflight"' "$ledger" | grep -F '"branch":"feature-ambient"')"
if [ -n "$amb_rows" ]; then ok "T21 preflight row recorded on the git-common ledger"; else bad "T21 no preflight row on the git-common ledger"; fi
if [ -e "$amb" ]; then bad "T21 the ambient CR_LEDGER file was written"; else ok "T21 the ambient CR_LEDGER file is untouched"; fi
rm -rf "$repo/.git/cr-review-rounds"

up4="$tmp/upstream4.git"
git init -q --bare "$up4"
repo4="$tmp/repo4"
mkdir -p "$repo4"
(
    fixture_enter_git_init_dir "$repo4" || exit 1
    git -c init.defaultBranch=main init -q
    git config user.email t@t.test
    git config user.name tester
    git config commit.gpgsign false
    echo A > f.txt
    git add f.txt
    git commit -q -m A
    git remote add origin "$up4"
    git push -q origin main
    git checkout -q -b feature
    echo C >> f.txt
    git commit -q -am C
    git remote set-url origin "$tmp/no-such-remote.git"
) || { echo "FAIL: T22 fixture setup failed" >&2; exit 1; }
r4_feature="$(git -C "$repo4" rev-parse feature)"

rm -f "$CALL_LOG" "$tmp/err"
rm -rf "$repo4/.git/cr-review-rounds"
out="$( (cd "$repo4" && FAKE_RC=0 FAKE_OUT='MUST-NOT-REVIEW' \
    bash "$SCRIPT" --head "$r4_feature" --branch feature) 2>"$tmp/err" )"; rc=$?
err="$(cat "$tmp/err")"
if [ "$rc" -eq 7 ]; then ok "T23 native lane with a dead origin aborts exit 7"; else bad "T23 native lane exit (got $rc, want 7)"; fi
assert_has "$err" "could not fetch origin/main" "T23 names the failed fetch"
assert_lacks "$out" "MUST-NOT-REVIEW" "T23 no findings from a run that never reviewed"
if [ -f "$CALL_LOG" ]; then bad "T23 panel invoked past a failed fetch"; else ok "T23 panel never invoked"; fi

git -C "$repo4" remote set-url origin "$up4"

printf '{"range":["f.txt",1,1]}\n\nA\n' > "$tmp/ctx.txt"
rm -f "$CALL_LOG" "$ARGS_LOG" "$tmp/err"
out="$( (cd "$repo4" && FAKE_RC=0 FAKE_OUT='[codex-1] f.txt:1 finding' \
    bash "$SCRIPT" --head "$r4_feature" --branch feature --context-file "$tmp/ctx.txt") 2>"$tmp/err" )"; rc=$?
if [ "$rc" -eq 0 ]; then ok "T25 a context file run exits 0"; else bad "T25 exit (got $rc; err: $(cat "$tmp/err"))"; fi
assert_has "$(cat "$ARGS_LOG" 2>/dev/null)" "--context-file $tmp/ctx.txt" "T25 the panel receives the context file"
rm -rf "$repo4/.git/cr-review-rounds"
rm -f "$CALL_LOG" "$ARGS_LOG" "$tmp/err" "$tmp/pack-copy"
printf 'PACK-INTENT-LINE\n' > "$tmp/pack-intent.txt"
out="$( (cd "$repo4" && FAKE_RC=0 FAKE_OUT='[codex-1] f.txt:1 finding' CTX_COPY="$tmp/pack-copy" \
    CR_CONTEXT_PACK=1 CR_CONTEXT_INTENT_FILE="$tmp/pack-intent.txt" \
    bash "$SCRIPT" --head "$r4_feature" --branch feature) 2>"$tmp/err" )"; rc=$?
if [ "$rc" -eq 0 ]; then ok "CP the context pack run exits 0"; else bad "CP exit (got $rc; err: $(cat "$tmp/err"))"; fi
assert_has "$(cat "$ARGS_LOG" 2>/dev/null)" "--context-file /" "CP the panel receives the pack as its context file"
assert_has "$(cat "$tmp/pack-copy" 2>/dev/null)" "PACK-INTENT-LINE" "CP the pack carries the ticket intent"
rm -rf "$repo4/.git/cr-review-rounds"
rm -f "$CALL_LOG" "$tmp/err"
out="$( (cd "$repo4" && FAKE_RC=0 \
    bash "$SCRIPT" --head "$r4_feature" --branch feature --context-file "$tmp/no-such-ctx") 2>"$tmp/err" )"; rc=$?
if [ "$rc" -eq 2 ]; then ok "T25 an unreadable context file exits 2"; else bad "T25 unreadable exit (got $rc, want 2)"; fi
if [ -f "$CALL_LOG" ]; then bad "T25 panel invoked with an unreadable context file"; else ok "T25 panel never invoked"; fi
rm -rf "$repo4/.git/cr-review-rounds"
mkdir -p "$tmp/ctx-dir"
rm -f "$CALL_LOG" "$tmp/err"
out="$( (cd "$repo4" && FAKE_RC=0 \
    bash "$SCRIPT" --head "$r4_feature" --branch feature --context-file "$tmp/ctx-dir") 2>"$tmp/err" )"; rc=$?
if [ "$rc" -eq 2 ]; then ok "T25 a directory context file exits 2"; else bad "T25 directory exit (got $rc, want 2)"; fi
if [ -f "$CALL_LOG" ]; then bad "T25 panel invoked with a directory context file"; else ok "T25 panel never invoked for a directory"; fi
if [ -e "$repo4/.git/cr-review-rounds/feature.round" ]; then bad "T25 a directory context file spent a round"; else ok "T25 a directory context file spends no round"; fi
rm -rf "$repo4/.git/cr-review-rounds"

r5_new() {
    mkdir -p "$1"
    (
        fixture_enter_git_init_dir "$1" || exit 1
        git -c init.defaultBranch=main init -q
        git config user.email t@t.test
        git config user.name tester
        git config commit.gpgsign false
        echo base > f.txt
        git add f.txt
        git commit -q -m init
        git checkout -q -b feature
        echo change >> f.txt
        git commit -q -am change
    ) || { echo "FAIL: T26 fixture repo setup failed" >&2; exit 1; }
}
r5_commit() { ( cd "$1" && echo "$3" >> "$2" && git add "$2" && git commit -q -m "edit $2" && git rev-parse HEAD ); }
r5_avail() { ( cd "$1" && CR_LEDGER="$1/.git/cr-critic-scores.jsonl" bash "$fx/scripts/cr/ledger-append.sh" avail --branch feature --head "$2" --model codex --status ok >/dev/null ); }
r5_round() {
    rm -f "$CALL_LOG" "$ARGS_LOG" "$tmp/stdin-log" "$tmp/ctx-copy" "$tmp/err"
    r5_out="$( (cd "$1" && STDIN_LOG="$tmp/stdin-log" CTX_COPY="$tmp/ctx-copy" FAKE_RC=0 FAKE_OUT="${R5_FAKE_OUT:-}" \
        bash "$SCRIPT" --head "$2" --branch feature "${@:3}") 2>"$tmp/err" )"; r5_rc=$?
    r5_err="$(cat "$tmp/err")"
    r5_stdin="$(cat "$tmp/stdin-log" 2>/dev/null)"
    r5_args="$(cat "$ARGS_LOG" 2>/dev/null)"
    r5_ctx="$(cat "$tmp/ctx-copy" 2>/dev/null)"
}

r5a="$tmp/repo5a"; r5_new "$r5a"
r5a_h1="$(git -C "$r5a" rev-parse HEAD)"
r5_round "$r5a" "$r5a_h1"
if [ "$r5_rc" -eq 0 ]; then ok "T26 round 1 exits 0"; else bad "T26 round 1 exit (got $r5_rc; err: $r5_err)"; fi
assert_has "$r5_out" "round 1 of 3" "T26 round 1 is round 1"
assert_has "$r5_stdin" "+change" "T26 round 1 reviews the full branch diff"
assert_lacks "$r5_args" "--context-file /" "T26 round 1 passes no context file"
r5_avail "$r5a" "$r5a_h1"
r5a_h2="$(r5_commit "$r5a" g.txt second)"
r5_round "$r5a" "$r5a_h2"
if [ "$r5_rc" -eq 0 ]; then ok "T26 round 2 exits 0"; else bad "T26 round 2 exit (got $r5_rc; err: $r5_err)"; fi
assert_has "$r5_out" "round 2 of 3" "T26 round 2 is round 2"
assert_has "$r5_out" "round 2 of 3 on feature (increment from $r5a_h1)" "T26 round 2 reviews the increment start names, from the last reviewed head"
assert_has "$r5_stdin" "+second" "T26 round 2 reviews the change since the last round"
assert_lacks "$r5_stdin" "+change" "T26 round 2 does not re-review the earlier round's diff"
assert_has "$r5_args" "--context-file /" "T26 round 2 passes the whole PR as context"
assert_has "$r5_ctx" '{"range":["f.txt",2,2]}' "T26 context ranges cover the earlier round's hunk"
assert_has "$r5_ctx" '{"range":["g.txt",1,1]}' "T26 context ranges cover the delta's hunk"
assert_has "$r5_ctx" "+change" "T26 context text holds the whole PR"
assert_has "$r5_err" "round 2 reviews" "T26 round 2 says which range it reviewed"

r5b="$tmp/repo5b"; r5_new "$r5b"
r5b_h1="$(git -C "$r5b" rev-parse HEAD)"
r5_round "$r5b" "$r5b_h1"
( cd "$r5b" && CR_LEDGER="$r5b/.git/cr-critic-scores.jsonl" bash "$fx/scripts/cr/ledger-append.sh" avail --branch feature --head "$r5b_h1" --model codex --status unavailable --reason timeout >/dev/null ) || bad "T26 fallback B: unavailable row"
r5b_h2="$(r5_commit "$r5b" g.txt second)"
r5_round "$r5b" "$r5b_h2"
assert_has "$r5_out" "round 2 of 3" "T26 fallback B: round 2 ran"
assert_has "$r5_stdin" "+change" "T26 fallback B: an empty start point reviews the full diff"
assert_lacks "$r5_args" "--context-file /" "T26 fallback B: no context file with the full diff"

r5e="$tmp/repo5e"; r5_new "$r5e"
r5e_h1="$(git -C "$r5e" rev-parse HEAD)"
r5_round "$r5e" "$r5e_h1"
r5_avail "$r5e" "$r5e_h1"
r5e_h2="$(r5_commit "$r5e" g.txt second)"
r5_round "$r5e" "$r5e_h2"
r5_avail "$r5e" "$r5e_h2"
(cd "$r5e" && git checkout -q main && echo upstream > u.txt && git add u.txt && git commit -q -m upstream && git checkout -q feature && git merge -q --no-edit main) \
    || { echo "FAIL: T26 merge fixture failed" >&2; exit 1; }
r5e_h3="$(git -C "$r5e" rev-parse HEAD)"
r5_round "$r5e" "$r5e_h3"
if [ "$r5_rc" -eq 0 ]; then ok "T26 E: a carried head exits 0"; else bad "T26 E: carried exit (got $r5_rc; err: $r5_err)"; fi
assert_has "$r5_out" "round 2 carried on feature" "T26 E: a clean merge of the base is carried at round 2"
if [ -f "$CALL_LOG" ]; then bad "T26 E: a carried head ran the panel"; else ok "T26 E: a carried head runs no panel"; fi
if [ "$(cat "$r5e/.git/cr-review-rounds/feature.round")" = 2 ]; then ok "T26 E: a carried head spends no round"; else bad "T26 E: .round (got $(cat "$r5e/.git/cr-review-rounds/feature.round"), want 2)"; fi

rg="$tmp/repo10578"; r5_new "$rg"
rg_h1="$(git -C "$rg" rev-parse HEAD)"
mkdir -p "$rg/.git/cr-review-rounds"
printf '3\n' > "$rg/.git/cr-review-rounds/feature.round"
printf '%s\n' "$rg_h1" > "$rg/.git/cr-review-rounds/feature.head"
r5_avail "$rg" "$rg_h1"
rg_h2="$(r5_commit "$rg" g.txt fix)"
printf 'completed\tfailure\tshell-unit\n' > "$tmp/checkruns.tsv"
(cd "$rg" && GH_CHECKRUNS_FILE="$tmp/checkruns.tsv" FAKE_RC=7 bash "$SCRIPT" --head "$rg_h2" --branch feature >"$tmp/out" 2>"$tmp/err"); rg_rc=$?
if [ "$rg_rc" -eq 7 ]; then ok "10578 give-back-in-process: the panel exit 7 aborts at 7"; else bad "10578 give-back-in-process exit (got $rg_rc; err: $(cat "$tmp/err"))"; fi
assert_has "$(cat "$tmp/out")" "delta round 4" "10578 give-back-in-process: the round was the CI-red delta round"
assert_has "$(cat "$tmp/err")" "the aborted round was given back" "10578 give-back-in-process: give_back says so"
if [ "$(cat "$rg/.git/cr-review-rounds/feature.round" 2>/dev/null)" = 3 ]; then ok "10578 give-back-in-process: .round is 3 again"; else bad "10578 give-back-in-process: .round (got $(cat "$rg/.git/cr-review-rounds/feature.round" 2>/dev/null), want 3)"; fi
if [ ! -e "$rg/.git/cr-review-rounds/feature.cired" ]; then ok "10578 give-back-in-process: the CI-red unlock is given back"; else bad "10578 give-back-in-process: .cired is still present"; fi

fxl="$tmp/fx-incl"
cp -R "$fx" "$fxl"
cat > "$fxl/scripts/cr/review-round.sh" <<'RRSTUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${RR_ARGV_LOG:-/dev/null}"
case "${1:-}" in
    start) printf '2 increment %s\n' "$RR_STUB_L" ;;
    *) exit 0 ;;
esac
RRSTUB
rl="$tmp/repo-incl"; r5_new "$rl"
rl_h2="$(r5_commit "$rl" g.txt second)"
rl_l="$(cd "$rl" && git checkout -q -b lside main && echo lmarker > l.txt && git add l.txt && git commit -q -m lside && git rev-parse HEAD && git checkout -q feature)"
rm -f "$CALL_LOG" "$ARGS_LOG" "$tmp/stdin-log" "$tmp/err"
rl_out="$( (cd "$rl" && RR_STUB_L="$rl_l" STDIN_LOG="$tmp/stdin-log" FAKE_RC=0 \
    bash "$fxl/scripts/cr/panel-first-pass.sh" --head "$rl_h2" --branch feature) 2>"$tmp/err" )"; rl_rc=$?
if [ "$rl_rc" -eq 0 ]; then ok "10578 pfp-diffs-start-L: the run exits 0"; else bad "10578 pfp-diffs-start-L exit (got $rl_rc; err: $(cat "$tmp/err"))"; fi
if [ "$(cat "$tmp/stdin-log" 2>/dev/null)" = "$(git -C "$rl" diff "$rl_l" "$rl_h2")" ]; then ok "10578 pfp-diffs-start-L: the panel's stdin is git diff L H"; else bad "10578 pfp-diffs-start-L: the panel's stdin is not git diff L H (got: $(cat "$tmp/stdin-log" 2>/dev/null))"; fi
assert_has "$rl_out" "increment from $rl_l" "10578 pfp-diffs-start-L: the round line names L"
rm -f "$CALL_LOG" "$tmp/stdin-log" "$tmp/err" "$tmp/rr-argv"
(cd "$rl" && RR_STUB_L="$rl_l" RR_ARGV_LOG="$tmp/rr-argv" STDIN_LOG="$tmp/stdin-log" FAKE_RC=0 TMPDIR="$tmp/no-such-tmpdir" \
    bash "$fxl/scripts/cr/panel-first-pass.sh" --head "$rl_h2" --branch feature >/dev/null 2>"$tmp/err"); rl_rc=$?
if [ "$rl_rc" -eq 5 ]; then ok "10578 increment-context-aborts: no whole-PR context file aborts at 5"; else bad "10578 increment-context-aborts exit (got $rl_rc; err: $(cat "$tmp/err"))"; fi
assert_has "$(cat "$tmp/err")" "whole-PR context for the increment cannot be built" "10578 increment-context-aborts: the abort names the missing context"
if [ -f "$CALL_LOG" ]; then bad "10578 increment-context-aborts: the panel ran without its context"; else ok "10578 increment-context-aborts: the panel never runs"; fi
assert_has "$(cat "$tmp/rr-argv" 2>/dev/null)" "abort --branch feature --head $rl_h2" "10578 increment-context-aborts: the aborted round is given back"

cat > "$fxl/scripts/cr/critic-pre-existing-tag.py" <<'TAGSTUB'
import os, sys
with open(os.environ["TAG_LOG"], "a") as f:
    f.write(" ".join(sys.argv[1:]) + "\n")
sys.stdout.write(sys.stdin.read())
TAGSTUB
cat > "$fxl/scripts/cr/review-round.sh" <<'RRSTUB'
#!/usr/bin/env bash
case "${1:-}" in
    start) printf '%s\n' "$RR_STUB_ANSWER" ;;
    *) exit 0 ;;
esac
RRSTUB
rm -f "$tmp/tag-log"
(cd "$rl" && RR_STUB_ANSWER="1 increment $rl_l" TAG_LOG="$tmp/tag-log" FAKE_RC=0 FAKE_OUT='## Important Issues (1 found)
- [codex-1]: a finding [f.txt:1]' bash "$fxl/scripts/cr/panel-first-pass.sh" --head "$rl_h2" --branch feature >/dev/null 2>"$tmp/err")
assert_has "$(cat "$tmp/tag-log" 2>/dev/null)" "--increment --head $rl_h2" "10578 tagger-on-increment: an increment answer at round 1 runs the tagger with --increment"
assert_has "$(cat "$tmp/tag-log" 2>/dev/null)" "--from $rl_l" "10578 tagger-on-increment: the tagger reads the increment from L"
rm -f "$tmp/tag-log"
(cd "$rl" && RR_STUB_ANSWER="3 delta $rl_l" TAG_LOG="$tmp/tag-log" FAKE_RC=0 FAKE_OUT='## Important Issues (1 found)
- [codex-1]: a finding [f.txt:1]' bash "$fxl/scripts/cr/panel-first-pass.sh" --head "$rl_h2" --branch feature >/dev/null 2>"$tmp/err"); rl_rc=$?
if [ "$rl_rc" -eq 0 ]; then ok "10578 tagger-on-increment: the delta answer run exits 0"; else bad "10578 tagger-on-increment: the delta answer run exit (got $rl_rc; err: $(cat "$tmp/err"))"; fi
if [ -e "$tmp/tag-log" ]; then bad "10578 tagger-on-increment: a delta answer ran the tagger ($(cat "$tmp/tag-log"))"; else ok "10578 tagger-on-increment: a delta answer never runs the tagger"; fi

rfs="$tmp/repo-fs"; r5_new "$rfs"
rfs_h1="$(git -C "$rfs" rev-parse HEAD)"
r5_round "$rfs" "$rfs_h1"
r5_avail "$rfs" "$rfs_h1"
rfs_h2="$(r5_commit "$rfs" g.txt second)"
(cd "$rfs" && FAKE_RC=1 bash "$SCRIPT" --head "$rfs_h2" --branch feature >/dev/null 2>"$tmp/err"); rfs_rc=$?
if [ "$rfs_rc" -eq 0 ]; then ok "10578 fallback-settles: the claude-only fallback exits 0"; else bad "10578 fallback-settles exit (got $rfs_rc; err: $(cat "$tmp/err"))"; fi
if [ ! -e "$rfs/.git/cr-review-rounds/feature.start.bak" ]; then ok "10578 fallback-settles: no snapshot is left after the fallback"; else bad "10578 fallback-settles: the fallback left a snapshot"; fi
if [ "$(cat "$rfs/.git/cr-review-rounds/feature.round")" = 2 ]; then ok "10578 fallback-settles: the fallback round stays counted"; else bad "10578 fallback-settles: .round (got $(cat "$rfs/.git/cr-review-rounds/feature.round"), want 2)"; fi
rfs_h3="$(r5_commit "$rfs" g.txt third)"
rfs_out="$(cd "$rfs" && bash "$fx/scripts/cr/review-round.sh" start --branch feature --head "$rfs_h3" 2>&1)"; rfs_rc=$?
if [ "$rfs_rc" -eq 0 ]; then ok "10578 fallback-settles: a start at a new head is admitted at once"; else bad "10578 fallback-settles: the next start (rc $rfs_rc: $rfs_out)"; fi

pfx="$tmp/fx-11854"
cp -R "$fx" "$pfx"
mv "$pfx/scripts/cr/review-round.sh" "$pfx/scripts/cr/review-round.real.sh"
cat > "$pfx/scripts/cr/review-round.sh" <<'RRWRAP'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${RR_CALL_LOG:-/dev/null}"
case " $* " in
    *" --unanswered "*)
        [ -z "${RR_LEDGER_COPY:-}" ] || cp "$(git rev-parse --git-common-dir)/cr-critic-scores.jsonl" "$RR_LEDGER_COPY"
        exec bash "$(dirname "$0")/review-round.real.sh" "$@" 2>>"${RR_ERR_LOG:-/dev/null}" ;;
esac
exec bash "$(dirname "$0")/review-round.real.sh" "$@"
RRWRAP
p_real_node="$(command -v node)"
p_shim="$tmp/p-shim"
mkdir -p "$p_shim"
cat > "$p_shim/hook.js" <<'HOOKEOF'
const fs = require("fs"), e = process.env;
if (e.P_FAULT_RENAME) {
  const orig = fs.renameSync;
  fs.renameSync = function (a, b) {
    if (String(b).endsWith(e.P_FAULT_RENAME) && (e.P_FAULT_ALWAYS || !fs.existsSync(e.P_FIRED))) {
      fs.writeFileSync(e.P_FIRED, "fired\n");
      throw new Error("injected rename fault");
    }
    return orig.apply(this, arguments);
  };
}
HOOKEOF
cat > "$p_shim/node" <<NODEEOF
#!/usr/bin/env bash
exec "$p_real_node" --require "$p_shim/hook.js" "\$@"
NODEEOF
chmod +x "$p_shim/node"
P_ENV=()
p_eq() { if [ "$1" = "$2" ]; then ok "$3"; else bad "$3 (got '$1', want '$2')"; fi; }
p_run() {
    rm -f "$tmp/p.err" "$CALL_LOG"
    rm -f "$tmp/p-abort.err"
    (cd "$1" && env ${P_ENV[@]+"${P_ENV[@]}"} RR_CALL_LOG="$tmp/p-calls.log" RR_ERR_LOG="$tmp/p-abort.err" bash "$pfx/scripts/cr/panel-first-pass.sh" --head "$2" --branch feature) >/dev/null 2>"$tmp/p.err"; p_rc=$?
    p_err="$(cat "$tmp/p.err")"
}
p_f() { cat "$1/.git/cr-review-rounds/feature.$2" 2>/dev/null; }
p_lines() { if [ -f "$1/.git/cr-review-rounds/feature.outage" ]; then awk 'NF { n++ } END { print n + 0 }' "$1/.git/cr-review-rounds/feature.outage"; else echo 0; fi; }
p_files() { local s; for s in round free scope head.prev delta cired verdicts; do printf '%s %s\n' "$s" "$(cksum < "$1/.git/cr-review-rounds/feature.$s" 2>/dev/null || echo absent)"; done; }
p_calls() { grep -c "^$1" "$tmp/p-calls.log" 2>/dev/null | tr -d ' '; }
P_ANS="codex:ok"
P_MISS="codex:unavailable:generic-rc-1 claude:ok"
P_DOWN="codex:unavailable:generic-rc-1"
p_seed() {
    r5_new "$1"
    p_h0="$(git -C "$1" rev-parse HEAD)"
    P_ENV=(STUB_ROWS="$P_ANS" FAKE_RC=0); p_run "$1" "$p_h0"
    p_h1="$(r5_commit "$1" g.txt one)"; p_run "$1" "$p_h1"
    p_eq "$(p_f "$1" round)" 2 "11854 fixture: two answered rounds on $(basename "$1")"
    p_h2="$(r5_commit "$1" g.txt two)"
    p_pre="$(p_files "$1")"
    rm -f "$tmp/p-calls.log"
}

pa="$tmp/p-floor-rc0"; p_seed "$pa"
P_ENV=(STUB_ROWS="$P_MISS" FAKE_RC=0); p_run "$pa" "$p_h2"
p_eq "$p_rc" 0 "P.floor-rc0: the run exits 0"
p_eq "$(p_f "$pa" round)" 2 "P.floor-rc0: .round stays 2 (abort: $(cat "$tmp/p-abort.err" 2>/dev/null))"
p_eq "$(p_f "$pa" head)" "$p_h1" "P.floor-rc0: .head stays on the answered head"
p_eq "$(p_lines "$pa")" 1 "P.floor-rc0: one .outage line"
assert_has "$p_err" "no external critic answered at $p_h2 - the round was given back" "P.floor-rc0: stderr says the round was given back"

pa="$tmp/p-answered"; p_seed "$pa"
P_ENV=(STUB_ROWS="$P_ANS" FAKE_RC=0); p_run "$pa" "$p_h2"
p_eq "$(p_f "$pa" round)" 3 "P.answered: .round 3"
p_eq "$(p_f "$pa" head)" "$p_h2" "P.answered: .head on the answered head"
p_eq "$(p_lines "$pa")" 0 "P.answered: no .outage"

pa="$tmp/p-rc1"; p_seed "$pa"
P_ENV=(STUB_ROWS="$P_DOWN" FAKE_RC=1); p_run "$pa" "$p_h2"
p_eq "$(p_f "$pa" round)" 2 "P.rc1: .round stays 2"
p_eq "$(p_files "$pa")" "$p_pre" "P.rc1: every round file but .head is at its pre-start bytes"
if [ ! -e "$pa/.git/cr-review-rounds/feature.start.bak" ]; then ok "P.rc1: no snapshot left"; else bad "P.rc1: a snapshot is left"; fi
p_eq "$(p_calls settle)" 0 "P.rc1: settle is not called"

pa="$tmp/p-floor-row"; p_seed "$pa"
rm -f "$tmp/p-ledger-copy"
P_ENV=(STUB_ROWS="$P_MISS" FAKE_RC=0 RR_LEDGER_COPY="$tmp/p-ledger-copy"); p_run "$pa" "$p_h2"
p_eq "$(p_f "$pa" round)" 2 "P.floor-row: the round was given back"
if [ -f "$tmp/p-ledger-copy" ] && cmp -s "$tmp/p-ledger-copy" "$pa/.git/cr-critic-scores.jsonl"; then ok "P.floor-row: the ledger after the give-back equals the copy taken right before it"; else bad "P.floor-row: no copy, or the ledger changed across the give-back"; fi
assert_has "$(cat "$pa/.git/cr-critic-scores.jsonl")" '"head":"'"$p_h2"'","model":"claude","status":"ok"' "P.floor-row: the floor's avail claude ok row stays"

pa="$tmp/p-certify"; p_seed "$pa"
P_ENV=(STUB_ROWS="critic-panel:unavailable:certify-refused" FAKE_RC=6); p_run "$pa" "$p_h2"
p_eq "$(p_f "$pa" round)" 3 "P.certify: .round 3"

pa="$tmp/p-rc1-norow"; p_seed "$pa"
P_ENV=(FAKE_RC=1); p_run "$pa" "$p_h2"
p_eq "$(p_calls settle)" 1 "P.rc1-norow: settle is called"
p_eq "$(p_f "$pa" round)" 3 "P.rc1-norow: .round 3"
if [ ! -e "$pa/.git/cr-review-rounds/feature.start.bak" ]; then ok "P.rc1-norow: no snapshot left"; else bad "P.rc1-norow: a snapshot is left"; fi

pa="$tmp/p-f1-nodispatch"; p_seed "$pa"
P_ENV=(STUB_ROWS="codex:unavailable:same-family-skipped" FAKE_RC=9 PATH="$tmp/rtkbin:$PATH"); p_run "$pa" "$p_h2"
p_eq "$p_rc" 0 "F1 no-dispatch: the run exits 0 (claude-only)"
p_eq "$(wc -l < "$CALL_LOG" | tr -d ' ')" 1 "F1 no-dispatch: the panel is called once (no rtk re-run)"
assert_has "$p_err" "critic panel found no cross-family critic (exit 9" "F1 no-dispatch: stderr names exit 9"
assert_lacks "$p_err" "all critics failed" "F1 no-dispatch: not described as all critics failed"
p_eq "$(p_calls "abort --branch feature --head $p_h2")" 1 "F1 no-dispatch: the give-back is requested (review-round.sh abort)"
p_eq "$(p_f "$pa" round)" 2 "F1 no-dispatch: the round is given back"
p_eq "$(p_calls 'abort --unanswered')" 0 "F1 no-dispatch: not through the unanswered give-back"
pa="$tmp/p-f1-failed"; p_seed "$pa"
P_ENV=(STUB_ROWS="codex:unavailable:timeout" FAKE_RC=9); p_run "$pa" "$p_h2"
p_eq "$(p_f "$pa" round)" 2 "F1 none answered: the round is given back"
pa="$tmp/p-f1-answered"; p_seed "$pa"
P_ENV=(STUB_ROWS="codex:unavailable:not-accepted" FAKE_RC=9); p_run "$pa" "$p_h2"
p_eq "$(p_f "$pa" round)" 3 "F1 answered, not accepted: the round counts"
assert_lacks "$p_err" "given back" "F1 answered, not accepted: no given-back line"
if [ ! -e "$pa/.git/cr-review-rounds/feature.start.bak" ]; then ok "F1 answered, not accepted: no snapshot left"; else bad "F1 answered, not accepted: a snapshot is left"; fi

pa="$tmp/p-rc5"; r5_new "$pa"
p_h0="$(git -C "$pa" rev-parse HEAD)"
P_ENV=(STUB_ROWS="$P_ANS" FAKE_RC=0); p_run "$pa" "$p_h0"
p_h1="$(r5_commit "$pa" g.txt one)"
P_ENV=(FAKE_RC=5); p_run "$pa" "$p_h1"
p_eq "$(p_f "$pa" round)" 2 "P.head-after-rc5: the exit-5 round is settled counted"
p_h2="$(r5_commit "$pa" g.txt two)"
P_ENV=(STUB_ROWS="$P_MISS" FAKE_RC=0); p_run "$pa" "$p_h2"
p_eq "$(p_f "$pa" round)" 2 "P.head-after-rc5: .round stays 2"
p_eq "$(p_f "$pa" head)" "$p_h0" "P.head-after-rc5: .head goes to the answered head, never the unanswered one"

pa="$tmp/p-rerun"; p_seed "$pa"
P_ENV=(STUB_ROWS="$P_MISS" FAKE_RC=0); p_run "$pa" "$p_h2"
p_eq "$(p_f "$pa" round)" 2 "P.same-head-rerun: the first run gave the round back"
p_run "$pa" "$p_h2"
p_eq "$(p_f "$pa" round)" 3 "P.same-head-rerun: the re-run counts"
p_eq "$(p_lines "$pa")" 1 "P.same-head-rerun: .outage keeps one line"
assert_lacks "$p_err" "given back" "P.same-head-rerun: the re-run does not say given back"

for p_mode in floor rc1; do
    pa="$tmp/p-x4-$p_mode"; p_seed "$pa"
    if [ "$p_mode" = floor ]; then P_ENV=(STUB_ROWS="$P_MISS" FAKE_RC=0); else P_ENV=(STUB_ROWS="$P_DOWN" FAKE_RC=1); fi
    for n in 1 2 3; do
        p_hn="$(r5_commit "$pa" g.txt "x4-$n")"; p_run "$pa" "$p_hn"
        p_eq "$(p_f "$pa" round)" 2 "P.$p_mode-x4: run $n gives its round back"
    done
    p_eq "$(p_lines "$pa")" 3 "P.$p_mode-x4: three .outage lines"
    p_hn="$(r5_commit "$pa" g.txt x4-4)"; p_run "$pa" "$p_hn"
    p_eq "$(p_f "$pa" round)" 3 "P.$p_mode-x4: run 4 counts"
    if [ "$p_mode" = floor ]; then
        assert_has "$(cat "$pa/.git/cr-critic-scores.jsonl")" '"head":"'"$p_hn"'","model":"claude","status":"ok"' "P.floor-x4: the counted run's floor row stays"
    else
        p_eq "$(p_calls settle)" 1 "P.rc1-x4: the fourth settles"
    fi
done

pa="$tmp/p-reset"; r5_new "$pa"
p_h0="$(git -C "$pa" rev-parse HEAD)"
P_ENV=(STUB_ROWS="$P_ANS" FAKE_RC=0); p_run "$pa" "$p_h0"
P_ENV=(STUB_ROWS="$P_MISS" FAKE_RC=0)
for n in 1 2 3; do p_hn="$(r5_commit "$pa" g.txt "rs-$n")"; p_run "$pa" "$p_hn"; done
p_eq "$(p_lines "$pa")" 3 "P.outage-reset: three give-backs in the first outage"
p_hn="$(r5_commit "$pa" g.txt rs-ok)"
P_ENV=(STUB_ROWS="$P_ANS" FAKE_RC=0); p_run "$pa" "$p_hn"
p_eq "$(p_f "$pa" round)" 2 "P.outage-reset: the answered run counts"
p_hn="$(r5_commit "$pa" g.txt rs-4)"
P_ENV=(STUB_ROWS="$P_MISS" FAKE_RC=0); p_run "$pa" "$p_hn"
p_eq "$(p_f "$pa" round)" 2 "P.outage-reset: the next non-answer run is given back"
assert_has "$p_err" "the round was given back" "P.outage-reset: it says so"

for p_mode in 0 1; do
    pa="$tmp/p-free-$p_mode"; p_seed "$pa"
    p_ht="$(cd "$pa" && git reset -q --hard "$p_h1" && mkdir -p tests && echo t > tests/t.sh && git add tests/t.sh && git commit -q -m tests && git rev-parse HEAD)"
    if [ "$p_mode" = 0 ]; then P_ENV=(STUB_ROWS="$P_MISS" FAKE_RC=0); else P_ENV=(STUB_ROWS="$P_DOWN" FAKE_RC=1); fi
    p_run "$pa" "$p_ht"
    p_eq "$(p_f "$pa" round)" 2 "P.free-rc$p_mode: .round 2 as before"
    assert_lacks "$p_err" "given back" "P.free-rc$p_mode: no given-back line"
    p_eq "$(p_lines "$pa")" 0 "P.free-rc$p_mode: no .outage"
    [ "$p_mode" = 0 ] || p_eq "$(p_calls settle)" 1 "P.free-rc1: it still settles"
done
pa="$tmp/p-free-ans"; p_seed "$pa"
p_ht="$(cd "$pa" && git reset -q --hard "$p_h1" && mkdir -p tests && echo t > tests/t.sh && git add tests/t.sh && git commit -q -m tests && git rev-parse HEAD)"
P_ENV=(STUB_ROWS="$P_ANS" FAKE_RC=0); p_run "$pa" "$p_ht"
p_eq "$(p_f "$pa" round)" 2 "P.free-answered: .round 2, the free attempt stays free"
p_eq "$(p_lines "$pa")" 0 "P.free-answered: no .outage"
assert_lacks "$p_err" "given back" "P.free-answered: no given-back line"

pa="$tmp/p-unfinished"; p_seed "$pa"
rm -f "$tmp/p-unf.fired"
P_ENV=(STUB_ROWS="$P_MISS" FAKE_RC=0 PATH="$p_shim:$PATH" P_FAULT_RENAME=feature.round P_FIRED="$tmp/p-unf.fired"); p_run "$pa" "$p_h2"
if [ -e "$tmp/p-unf.fired" ]; then ok "P.unfinished: the node shim fired"; else bad "P.unfinished: the node shim never fired"; fi
p_eq "$(p_calls 'abort --unanswered')" 2 "P.unfinished: exactly two abort --unanswered calls"
p_eq "$(p_calls settle)" 0 "P.unfinished: no settle"
p_eq "$(p_f "$pa" round)" 2 "P.unfinished: .round 2"
p_eq "$(p_lines "$pa")" 1 "P.unfinished: one .outage line"

pa="$tmp/p-unfinished-p"; p_seed "$pa"
rm -f "$tmp/p-unfp.fired"
P_ENV=(STUB_ROWS="$P_DOWN" FAKE_RC=1 PATH="$p_shim:$PATH" P_FAULT_RENAME=feature.round P_FAULT_ALWAYS=1 P_FIRED="$tmp/p-unfp.fired"); p_run "$pa" "$p_h2"
p_eq "$(p_calls 'abort --unanswered')" 2 "P.unfinished-persistent: exactly two abort --unanswered calls"
p_eq "$(p_calls settle)" 0 "P.unfinished-persistent: no settle"
p_eq "$(p_lines "$pa")" 1 "P.unfinished-persistent: one .outage line"
assert_has "$p_err" "the give-back at $p_h2 is unfinished" "P.unfinished-persistent: stderr names the unfinished give-back"
if [ -e "$pa/.git/cr-review-rounds/feature.start.bak" ]; then ok "P.unfinished-persistent: the snapshot is kept"; else bad "P.unfinished-persistent: the snapshot is gone"; fi

pa="$tmp/p-skipped"; p_seed "$pa"
P_ENV=(STUB_ROWS="$P_MISS" STUB_QUIET=1 FAKE_RC=0 FAKE_ERR="panel-availability: codex unavailable (trivial-diff keep-one cap) reason=keep-one-skipped
panel-availability: claude ok"); p_run "$pa" "$p_h2"
p_eq "$(p_f "$pa" round)" 3 "P.skipped-beside-direct: the round counts"
p_eq "$(p_lines "$pa")" 0 "P.skipped-beside-direct: no .outage"
assert_lacks "$p_err" "given back" "P.skipped-beside-direct: no given-back line"
P_ENV=()

r6="$tmp/repo5g"; r5_new "$r6"
r6_h1="$(git -C "$r6" rev-parse HEAD)"
R5_FAKE_OUT='## Important Issues (1 found)
- [codex-1]: the old line is wrong [f.txt:1]'
r5_round "$r6" "$r6_h1"
assert_has "$r5_out" "- [codex-1]: the old line is wrong [f.txt:1]" "T27 round 1 leaves the finding untagged"
assert_lacks "$r5_out" "[pre-existing]" "T27 round 1 tags nothing"
r5_avail "$r6" "$r6_h1"
r6_h2="$(r5_commit "$r6" g.txt second)"
( cd "$r6" && CR_LEDGER="$r6/.git/cr-critic-scores.jsonl" bash "$fx/scripts/cr/ledger-append.sh" finding \
    --branch feature --head "$r6_h2" --model codex --id codex-1 --severity imp --file f.txt --line 1 --verdict "" >/dev/null 2>&1 ) \
    || bad "T27 fixture finding row"
r5_round "$r6" "$r6_h2"
assert_has "$r5_out" "- [codex-1]: the old line is wrong [pre-existing] [f.txt:1]" "T27 round 2 tags an Important on code older than the PR"
assert_has "$(cat "$r6/.git/cr-critic-scores.jsonl")" '"pre_existing":true' "T27 round 2 sets the pre_existing ledger field"
R5_FAKE_OUT=""

rs_rows() { grep -F '"kind":"round-scope"' "$1/.git/cr-critic-scores.jsonl" 2>/dev/null; }
rs_last() { rs_rows "$1" | tail -n 1; }
rs_count() { rs_rows "$1" | grep -c . | tr -d ' '; }

rs1="$tmp/repo-rs1"; r5_new "$rs1"
rs1_main="$(git -C "$rs1" rev-parse main)"; rs1_h1="$(git -C "$rs1" rev-parse HEAD)"
r5_round "$rs1" "$rs1_h1"
row="$(rs_last "$rs1")"
assert_has "$row" '"scope":"full"' "T1.30 round 1 writes a full row"
assert_has "$row" "\"head\":\"$rs1_h1\"" "T1.30 the row carries the head"
assert_has "$row" "\"base_sha\":\"$rs1_main\"" "T1.30 the row carries the captured base"
assert_has "$row" '"from":null' "T1.30 a full row has no from"
assert_has "$row" '"round":1' "T1.30 the row carries round 1"
assert_has "$row" '"source":"panel-first-pass"' "T1.30 the row names its source"
assert_has "$row" '"pr":null' "T1.30 the checkout route has no pr"
assert_has "$row" '"branch":"feature"' "T1.30 the row carries the branch"
if [ "$(rs_count "$rs1")" = 1 ]; then ok "T1.30 exactly one row"; else bad "T1.30 row count (got $(rs_count "$rs1"))"; fi

r5_avail "$rs1" "$rs1_h1"
rs1_h2="$(r5_commit "$rs1" g.txt second)"
r5_round "$rs1" "$rs1_h2"
row="$(rs_last "$rs1")"
assert_has "$r5_err" "round 2 reviews $rs1_h1..$rs1_h2" "T1.31 round 2 is scoped"
assert_has "$row" '"scope":"delta"' "T1.31 a scoped round 2 writes delta"
assert_has "$row" "\"from\":\"$rs1_h1\"" "T1.31 from is the range's left side"
assert_has "$row" '"round":2' "T1.31 the row carries round 2"

assert_has "$(rs_last "$r5b")" '"scope":"full"' "T1.33 a round with no reviewed head writes full"
assert_has "$(rs_last "$r5b")" '"round":2' "T1.33 the full row keeps its round"

rs2="$tmp/repo-rs2"; r5_new "$rs2"
rs2_h1="$(git -C "$rs2" rev-parse HEAD)"
r5_round "$rs2" "$rs2_h1" --full
r5_avail "$rs2" "$rs2_h1"
rs2_h2="$(r5_commit "$rs2" g.txt second)"
r5_round "$rs2" "$rs2_h2" --full
row="$(rs_last "$rs2")"
if [ "$r5_rc" -eq 0 ]; then ok "T1.34 --full round 2 exits 0"; else bad "T1.34 exit (got $r5_rc; err: $r5_err)"; fi
assert_has "$r5_out" "round 2 of 3" "T1.34 --full still counts round 2"
assert_has "$r5_stdin" "+change" "T1.34 --full round 2 reviews the whole branch"
assert_lacks "$r5_err" "round 2 reviews" "T1.34 --full skips the since-last-round scoping"
assert_has "$row" '"scope":"full"' "T1.34 --full round 2 writes full"
assert_has "$row" '"round":2' "T1.34 the row carries round 2"

fx2="$tmp/fx2"; cp -R "$fx" "$fx2"
cat > "$fx2/scripts/cr/review-round.sh" <<'RREOF'
#!/usr/bin/env bash
case "${1:-}" in
    start)
        if [ -n "${RR_START_RC:-}" ]; then echo "review-round: cap reached" >&2; exit "$RR_START_RC"; fi
        printf '4 delta %s\n' "$RR_FROM" ;;
    abort) printf 'given back\n'; printf 'abort\n' >> "$RR_LOG" ;;
    from) printf '%s\n' "$RR_FROM" ;;
esac
exit 0
RREOF
SCRIPT2="$fx2/scripts/cr/panel-first-pass.sh"
RR_LOG="$tmp/rr.log"; export RR_LOG
rs3="$tmp/repo-rs3"; r5_new "$rs3"
rs3_h1="$(git -C "$rs3" rev-parse HEAD)"
rs3_h2="$(r5_commit "$rs3" g.txt second)"
rs3_run() {
    rm -f "$CALL_LOG" "$RR_LOG" "$tmp/err"
    r5_out="$( (cd "$rs3" && RR_FROM="$rs3_h1" FAKE_RC=0 bash "$SCRIPT2" --head "$rs3_h2" --branch feature "$@") 2>"$tmp/err" )"; r5_rc=$?
    r5_err="$(cat "$tmp/err")"
}
rs3_run
row="$(rs_last "$rs3")"
assert_has "$r5_out" "delta round 4" "T1.32 the post-cap delta round ran"
assert_has "$row" '"scope":"delta"' "T1.32 the post-cap delta round writes delta"
assert_has "$row" "\"from\":\"$rs3_h1\"" "T1.32 from is the delta start"
assert_has "$row" '"round":4' "T1.32 the row carries the post-cap round"
n_before="$(rs_count "$rs3")"
rs3_run --full
if [ "$r5_rc" -eq 8 ]; then ok "T1.35 --full on the post-cap delta round exits 8"; else bad "T1.35 delta exit (got $r5_rc; err: $r5_err)"; fi
assert_has "$r5_err" "outside PR past its three full rounds: hand it to a maintainer takeover." "T1.35 the takeover line on the delta round"
assert_no_ceilings "$r5_err" "T1.35 the FULL-delta takeover exit 8"
if [ -f "$CALL_LOG" ]; then bad "T1.35 panel invoked past the cap"; else ok "T1.35 panel never invoked on the delta round"; fi
assert_has "$(cat "$RR_LOG" 2>/dev/null)" "abort" "T1.35 the refused delta round is given back"
rm -f "$CALL_LOG" "$tmp/err"
r5_out="$( (cd "$rs3" && RR_START_RC=8 RR_FROM="$rs3_h1" FAKE_RC=0 bash "$SCRIPT2" --head "$rs3_h2" --branch feature --full) 2>"$tmp/err" )"; r5_rc=$?
r5_err="$(cat "$tmp/err")"
if [ "$r5_rc" -eq 8 ]; then ok "T1.35 --full on a cap refusal exits 8"; else bad "T1.35 cap exit (got $r5_rc; err: $r5_err)"; fi
assert_has "$r5_err" "outside PR past its three full rounds: hand it to a maintainer takeover." "T1.35 the takeover line on a cap refusal"
assert_no_ceilings "$r5_err" "T1.35 the cap refusal exit 8"
rs3_run_bad() {
    rm -f "$CALL_LOG" "$RR_LOG" "$tmp/err"
    r5_out="$( (cd "$rs3" && RR_FROM=0000000000000000000000000000000000000000 FAKE_RC=0 bash "$SCRIPT2" --head "$rs3_h2" --branch feature) 2>"$tmp/err" )"; r5_rc=$?
    r5_err="$(cat "$tmp/err")"
}
rs3_run_bad
if [ "$r5_rc" -eq 5 ]; then ok "an unreadable delta diff exits 5"; else bad "unreadable delta exit (got $r5_rc; err: $r5_err)"; fi
assert_has "$r5_err" "could not read the delta diff" "the unreadable delta names itself"
assert_no_ceilings "$r5_err" "an unreadable delta exit 5"
if [ "$(rs_count "$rs3")" = "$n_before" ]; then ok "T1.35 a refused --full run writes no row"; else bad "T1.35 row count moved ($n_before to $(rs_count "$rs3"))"; fi

mkdir -p "$tmp/rtkbin"
cat > "$tmp/rtkbin/rtk" <<'RTKEOF'
#!/usr/bin/env bash
[ "$1" = proxy ] && shift
exec "$@"
RTKEOF
chmod +x "$tmp/rtkbin/rtk"
rs4="$tmp/repo-rs4"; r5_new "$rs4"
rs4_h1="$(git -C "$rs4" rev-parse HEAD)"
rm -f "$CALL_LOG" "$tmp/err"
out="$( (cd "$rs4" && PATH="$tmp/rtkbin:$PATH" FAKE_RC=1 FAKE_RC_RETRY=0 bash "$SCRIPT" --head "$rs4_h1" --branch feature) 2>"$tmp/err" )"; rc=$?
if [ "$(wc -l < "$CALL_LOG" | tr -d ' ')" = 2 ]; then ok "T1.36 the panel was retried through rtk"; else bad "T1.36 panel calls (got $(wc -l < "$CALL_LOG"))"; fi
if [ "$(rs_count "$rs4")" = 1 ]; then ok "T1.36 the rtk retry writes one row"; else bad "T1.36 row count (got $(rs_count "$rs4"); err: $(cat "$tmp/err"))"; fi

rs5="$tmp/repo-rs5"; r5_new "$rs5"
rs5_h1="$(git -C "$rs5" rev-parse HEAD)"
rm -f "$CALL_LOG" "$tmp/err"
out="$( (cd "$rs5" && FAKE_RC=0 FAKE_ERR='panel-availability: codex ok
panel-availability: gemini unavailable (rc=1)' bash "$SCRIPT" --head "$rs5_h1" --branch feature) 2>"$tmp/err" )"; rc=$?
if [ "$(rs_count "$rs5")" = 1 ]; then ok "T1.37 one ok and one failed critic writes the row"; else bad "T1.37 mixed row count (got $(rs_count "$rs5"))"; fi
rs6="$tmp/repo-rs6"; r5_new "$rs6"
rs6_h1="$(git -C "$rs6" rev-parse HEAD)"
rm -f "$CALL_LOG" "$tmp/err"
out="$( (cd "$rs6" && FAKE_RC=1 FAKE_ERR='panel-availability: codex unavailable (rc=1)' bash "$SCRIPT" --head "$rs6_h1" --branch feature) 2>"$tmp/err" )"; rc=$?
assert_has "$(cat "$tmp/err")" "all critics failed" "T1.37 the all-failed run degraded"
if [ "$(rs_count "$rs6")" = 0 ]; then ok "T1.37 all critics failed writes no row"; else bad "T1.37 all-failed row count (got $(rs_count "$rs6"))"; fi

rs7="$tmp/repo-rs7"; r5_new "$rs7"
rs7_h1="$(git -C "$rs7" rev-parse HEAD)"
out="$( (cd "$rs7" && CR_PROFILE=none bash "$SCRIPT" --head "$rs7_h1" --branch feature --full) 2>/dev/null )"
if [ "$(rs_count "$rs7")" = 0 ]; then ok "T1.38 CR_PROFILE=none writes no row"; else bad "T1.38 CR_PROFILE=none wrote a row"; fi
out="$( (cd "$tmp/wt-empty" && bash "$SCRIPT" --head "$empty_sha" --branch feature-empty --full) 2>/dev/null )"
rs_empty="$(rs_rows "$repo" | grep -F '"branch":"feature-empty"')"
if [ -n "$rs_empty" ]; then bad "T1.38 an empty diff wrote a row"; else ok "T1.38 an empty diff writes no row"; fi
out="$( (cd "$rs7" && bash "$SCRIPT" --head 0000000000000000000000000000000000000000 --branch feature --full) 2>/dev/null )"
if [ "$(rs_count "$rs7")" = 0 ]; then ok "T1.38 an early refusal writes no row"; else bad "T1.38 an early refusal wrote a row"; fi

rec_common() { (cd "$1" && cd -P -- "$(git rev-parse --git-common-dir)" && pwd -P); }
rec_path() { printf '%s/cr-step0-head/%s\n' "$(rec_common "$1")" "$(printf '%s' "$2" | git hash-object --stdin)"; }
seed_record() {
    local p
    p="$(rec_path "$1" "$2")"
    mkdir -p "${p%/*}"
    printf 'branch=%s\nhead=%s\ntoplevel=%s\n' "$2" "$3" "$4" > "$p"
    [ -z "${5:-}" ] || printf '%s\n' "$5" >> "$p"
}
clear_record() { rm -rf "$(rec_path "$1" "$2")"; }
h_ledger="$repo/.git/cr-critic-scores.jsonl"
[ ! -f "$h_ledger" ] || mv "$h_ledger" "$tmp/h-ledger.keep"
h_top="$(git -C "$repo" rev-parse --show-toplevel)"
h_rec="$(rec_path "$repo" feature)"
h_common="$(rec_common "$repo")"
h_run() {
    rm -f "$CALL_LOG" "$ARGS_LOG" "$tmp/err"
    out="$( (cd "$repo" && FAKE_RC=0 bash "$SCRIPT" "$@") 2>"$tmp/err" )"; rc=$?
    err="$(cat "$tmp/err")"
}
h_pf() { if [ -f "$h_ledger" ]; then grep -cF '"kind":"preflight"' "$h_ledger" | tr -d ' '; else echo 0; fi; }
h_round() { cksum 2>/dev/null < "$repo/.git/cr-review-rounds/feature.round" || echo absent; }
h_refused() {
    if [ "$rc" -eq 7 ]; then ok "$1 exits 7"; else bad "$1 exit (got $rc, want 7; err: $err)"; fi
    if [ -f "$CALL_LOG" ]; then bad "$1: the panel ran"; else ok "$1: the panel never ran"; fi
    if [ "$(h_pf)" = 0 ]; then ok "$1: no preflight row"; else bad "$1: a preflight row was written"; fi
    if [ "$(h_round)" = "$h_round_before" ]; then ok "$1: the round counter is unchanged"; else bad "$1: the round counter changed ($h_round_before to $(h_round))"; fi
}

rm -rf "$repo/.git/cr-review-rounds"
seed_record "$repo" feature "$feature_sha" "$h_top"
h_run --branch feature
if [ "$rc" -eq 0 ]; then ok "H1 a record and no --head exits 0"; else bad "H1 exit (got $rc; err: $err)"; fi
assert_has "$(cat "$ARGS_LOG" 2>/dev/null)" "--head $feature_sha --branch feature" "H1 the panel receives --branch feature and the record's full head"
assert_has "$(grep -F '"kind":"preflight"' "$h_ledger" 2>/dev/null)" "\"head\":\"$feature_sha\"" "H1 the preflight row carries the full head"
assert_has "$(grep -F '"kind":"round-scope"' "$h_ledger" 2>/dev/null)" "\"head\":\"$feature_sha\"" "H1 the round-scope row carries the full head"
if [ "$(cat "$repo/.git/cr-review-rounds/feature.head" 2>/dev/null)" = "$feature_sha" ]; then ok "H1 review-round.sh's .head holds the full head"; else bad "H1 .head (got '$(cat "$repo/.git/cr-review-rounds/feature.head" 2>/dev/null)')"; fi

h_round_before="$(h_round)"
rm -f "$h_ledger"
h_bogus="${feature_sha:0:8}deadbeefdeadbeefdeadbeefdeadbeef"
if git -C "$repo" cat-file -e "$h_bogus" 2>/dev/null; then bad "H2 fixture: the invented sha names an object"; fi
h_run --branch feature --head "$h_bogus"
h_refused "H2 an invented tail"
assert_has "$err" "$feature_sha" "H2 the refusal prints the real full head"

for h_try in "$main_sha" "${main_sha:0:8}"; do
    h_run --branch feature --head "$h_try"
    h_refused "H5 --head $h_try"
    assert_has "$err" "is not the step 0 head. Step 0 recorded $feature_sha" "H5 --head $h_try: the refusal prints the step 0 head"
done

seed_record "$repo" feature "$main_sha" "$h_top"
h_run --branch feature
h_refused "H4 head"
assert_has "$err" "the checkout moved since step 0" "H4 head: the message names the moved checkout"
assert_has "$err" "do not pass it as --head; re-run step 0" "H4 head: both heads are diagnostics, not a --head"
seed_record "$repo" feature "$feature_sha" "/nonexistent/elsewhere"
h_run --branch feature
h_refused "H4 toplevel"
assert_has "$err" "was written in /nonexistent/elsewhere, not this worktree ($h_top)" "H4 toplevel: the message names both trees"
seed_record "$repo" feature "$feature_sha" "$h_top"
sed 's/^branch=feature$/branch=other/' "$h_rec" > "$tmp/h-rec" && cat "$tmp/h-rec" > "$h_rec"
h_run --branch feature
h_refused "H4 branch"
assert_has "$err" "names branch other, not feature" "H4 branch: the message names both branches"
h_malformed() {
    h_refused "$1"
    assert_has "$err" "is malformed, not a plain file, or in a format this copy does not read" "$1: the message names the unreadable record"
    assert_has "$err" "remove $h_rec and re-run step 0" "$1: the message names the path to remove"
    assert_has "$err" "pass --head $feature_sha" "$1: the message names the full live HEAD"
}
seed_record "$repo" feature "$feature_sha" "$h_top" "future=1"
h_run --branch feature
h_malformed "H4 a fourth key"
seed_record "$repo" feature "$feature_sha" ""
h_run --branch feature
h_malformed "H4 an empty toplevel="
seed_record "$repo" feature "${feature_sha:0:8}" "$h_top"
h_run --branch feature
h_malformed "H4 a short all-hex head="
seed_record "$repo" feature "${feature_sha%?}g" "$h_top"
h_run --branch feature
h_malformed "H4 a full-length head= with a non-hex character"
seed_record "$repo" feature "${feature_sha}${feature_sha:0:24}" "$h_top"
h_run --branch feature
h_malformed "H4 a 64-hex head= in a repository of 40-hex ids"
h_tree="$(git -C "$repo" rev-parse --verify --quiet "$feature_sha^{tree}")" || h_tree=""
if [ "${#h_tree}" -eq "${#feature_sha}" ]; then ok "H4 fixture: the tree id is a full id"; else bad "H4 fixture: no tree id for $feature_sha (got '$h_tree')"; fi
seed_record "$repo" feature "$h_tree" "$h_top"
h_run --branch feature
h_malformed "H4 a head= naming a tree, not a commit"
clear_record "$repo" feature
printf 'branch=feature\nhead=%s\ntoplevel=%s\n' "$feature_sha" "$h_top" > "$tmp/h-valid-rec"
ln -s "$tmp/h-valid-rec" "$h_rec"
h_run --branch feature
h_malformed "H4 a symlink at the record path"
rm -f "$h_rec"
mkdir -p "$h_rec"
h_run --branch feature
h_malformed "H4 a directory at the record path"
rm -rf "$h_common/cr-step0-head"
mkdir -p "$tmp/h-linked"
cp "$tmp/h-valid-rec" "$tmp/h-linked/${h_rec##*/}"
h_linked_state() { find "$tmp/h-linked" -print | sort | cksum; cksum < "$tmp/h-linked/${h_rec##*/}"; }
h_linked_before="$(h_linked_state)"
ln -s "$tmp/h-linked" "$h_common/cr-step0-head"
h_run --branch feature
h_refused "H4 cr-step0-head a symlink"
assert_has "$err" "remove $h_common/cr-step0-head and re-run step 0" "H4 cr-step0-head a symlink: the message names the directory to remove"
assert_has "$err" "pass --head $feature_sha" "H4 cr-step0-head a symlink: the message names the full live HEAD"
if [ "$(h_linked_state)" = "$h_linked_before" ]; then ok "H4 cr-step0-head a symlink: the link's target is unchanged"; else bad "H4 cr-step0-head a symlink: the link's target changed"; fi
rm -f "$h_common/cr-step0-head"

seed_record "$repo" feature "$feature_sha" "$h_top" "future=1"
for h_try in "$main_sha" "$BOGUS_SHA"; do
    h_run --branch feature --head "$h_try"
    h_malformed "H8c --head $h_try"
done

seed_record "$repo" feature "$feature_sha" "$h_top"
rm -rf "$repo/.git/cr-review-rounds"
h_run --branch feature --head "$feature_sha"
if [ "$rc" -eq 0 ]; then ok "H3a a full --head with a record exits 0"; else bad "H3a exit (got $rc; err: $err)"; fi
assert_has "$(cat "$ARGS_LOG" 2>/dev/null)" "--head $feature_sha " "H3a the panel receives the full head"
rm -rf "$repo/.git/cr-review-rounds"
h_run --branch feature --head "${feature_sha:0:8}"
if [ "$rc" -eq 0 ]; then ok "H3b a short --head with a record exits 0"; else bad "H3b exit (got $rc; err: $err)"; fi
assert_has "$(cat "$ARGS_LOG" 2>/dev/null)" "--head $feature_sha " "H3b the panel receives the record's full head"
clear_record "$repo" feature
rm -rf "$repo/.git/cr-review-rounds"
h_run --branch feature --head "${feature_sha:0:8}"
if [ "$rc" -eq 0 ]; then ok "H3c a short --head with no record exits 0"; else bad "H3c exit (got $rc; err: $err)"; fi
assert_has "$(cat "$ARGS_LOG" 2>/dev/null)" "--head ${feature_sha:0:8} " "H3c the panel receives the short head as typed"

seed_record "$repo" feature "$feature_sha" "$h_top" "future=1"
rm -rf "$repo/.git/cr-review-rounds"
h_run --branch feature --head "$feature_sha"
if [ "$rc" -eq 0 ]; then ok "H8a an unreadable record and a full --head exits 0"; else bad "H8a exit (got $rc; err: $err)"; fi
assert_has "$(cat "$ARGS_LOG" 2>/dev/null)" "--head $feature_sha " "H8a the panel receives the full head"
assert_has "$err" "is unreadable by this copy of panel-first-pass.sh; using the typed --head" "H8b the run warns about the unreadable record"
rm -rf "$repo/.git/cr-review-rounds"
h_run --branch feature --head "${feature_sha:0:8}"
if [ "$rc" -eq 0 ]; then ok "H8b an unreadable record and a short --head exits 0"; else bad "H8b exit (got $rc; err: $err)"; fi
assert_has "$(cat "$ARGS_LOG" 2>/dev/null)" "--head $feature_sha " "H8b the panel receives the full head"
clear_record "$repo" feature
rm -rf "$repo/.git/cr-review-rounds"

fxnl="$tmp/fx-nolib"; cp -R "$fx" "$fxnl"; rm -f "$fxnl/scripts/cr/pr-check-step0-head.sh"
rm -f "$tmp/err"
(cd "$repo" && CR_PROFILE=none bash "$fxnl/scripts/cr/panel-first-pass.sh" --head "$feature_sha" --branch feature) >/dev/null 2>"$tmp/err"; rc=$?
if [ "$rc" -eq 2 ]; then ok "H6 a copy without the library exits 2"; else bad "H6 a copy without the library exit (got $rc)"; fi
assert_has "$(cat "$tmp/err")" "cannot load scripts/cr/pr-check-step0-head.sh" "H6 the refusal names the library"
rm -f "$h_ledger"
[ ! -f "$tmp/h-ledger.keep" ] || mv "$tmp/h-ledger.keep" "$h_ledger"

cp "$HERE/../lib/outside-contributors.sh" "$HERE/../lib/timeout-bin.sh" "$fx/scripts/lib/"
(
    cd "$fx" || exit 1
    git -c init.defaultBranch=main init -q
    git config user.email t@t.test
    git config user.name tester
    git config commit.gpgsign false
    git add -A
    git commit -q -m anchor
) || { echo "FAIL: fixture anchor checkout setup failed" >&2; exit 1; }
pr_home="$tmp/pr-home"; mkdir -p "$pr_home/.himmel"
printf '[{"login":"Goomal","id":"U_goomal"}]\n' > "$pr_home/.himmel/outside-contributors.json"
pr_canary="$tmp/pr-canary"
mkdir -p "$tmp/prbin"
cat > "$tmp/prbin/gh" <<'GHEOF'
#!/usr/bin/env bash
if [ "${1:-}" = pr ] && [ "${2:-}" = view ]; then
    _json="$(printf '{"author":{"login":"%s","id":"%s"},"headRefName":"%s","headRefOid":"%s","baseRefName":"%s","state":"OPEN"}' \
        "${PR_LOGIN:-Goomal}" "${PR_ID:-U_goomal}" "${PR_BRANCH:-feat/outside-thing}" "$PR_OID" "${PR_BASE-main}")"
    _q=""
    for _a in "$@"; do [ "$_prev" = "--jq" ] && _q="$_a"; _prev="$_a"; done
    if [ -n "$_q" ]; then printf '%s' "$_json" | jq -r "$_q"; else printf '%s\n' "$_json"; fi
    exit 0
fi
exec "$GH_FALLBACK" "$@"
GHEOF
chmod +x "$tmp/prbin/gh"
pr_origin="$tmp/pr-origin.git"; prrepo="$tmp/prrepo"
git init -q --bare -b main "$pr_origin"
mkdir -p "$prrepo"
(
    fixture_enter_git_init_dir "$prrepo" || exit 1
    git -c init.defaultBranch=main init -q
    git config user.email t@t.test
    git config user.name tester
    git config commit.gpgsign false
    echo base > f.txt
    git add f.txt
    git commit -q -m base
    git remote add origin "$pr_origin"
    git push -q origin main
    git checkout -q -b prside
    echo change >> f.txt
    printf 'touch "%s"\n' "$pr_canary" > evil-test.sh
    git add -A
    git commit -q -m pr-change
    git update-ref refs/himmel/outside/7 HEAD
    head -c 300000 /dev/zero | tr '\0' 'a' > big.txt
    git add big.txt
    git commit -q -m pr-big
    git update-ref refs/himmel/outside/8 HEAD
    git reset -q --hard refs/himmel/outside/7
    git checkout -q main
    git branch -q -D prside
    for pad_spec in "9 204800" "10 204801"; do
        pad_ref="${pad_spec%% *}"; pad_want="${pad_spec##* }"
        pad_n=1000
        for _pass in 1 2; do
            git checkout -q -B padside main
            head -c "$pad_n" /dev/zero | tr '\0' 'a' > pad.txt
            echo >> pad.txt
            git add pad.txt
            git commit -q -m "pr-pad-$pad_ref"
            pad_sz="$(git diff main...HEAD | wc -c | tr -d ' ')"
            [ "$_pass" = 1 ] && pad_n=$((pad_n + pad_want - pad_sz))
        done
        [ "$pad_sz" = "$pad_want" ] || { echo "FAIL: pad fixture $pad_ref is $pad_sz bytes, want $pad_want" >&2; exit 1; }
        git update-ref "refs/himmel/outside/$pad_ref" HEAD
        git checkout -q main
    done
    git branch -q -D padside
    git checkout -q -b elsewhere
) || { echo "FAIL: --pr fixture repo setup failed" >&2; exit 1; }
pr_oid="$(git -C "$prrepo" rev-parse refs/himmel/outside/7)"
pr_base="$(git -C "$prrepo" rev-parse main)"
pr_before="$(git -C "$prrepo" status --porcelain; git -C "$prrepo" rev-parse HEAD; git -C "$prrepo" config --list | cksum)"
pr_run() {
    rm -f "$CALL_LOG" "$ARGS_LOG" "$tmp/stdin-log" "$tmp/err"
    pr_out="$( (cd "$prrepo" && HOME="$pr_home" GH_FALLBACK="$tmp/ghbin/gh" PR_OID="$pr_oid" STDIN_LOG="$tmp/stdin-log" FAKE_RC=0 \
        PATH="$tmp/prbin:$PATH" bash "$SCRIPT" "$@") 2>"$tmp/err" )"; pr_rc=$?
    pr_err="$(cat "$tmp/err")"
}
pr_rounds() { local f n=0; for f in "$prrepo"/.git/cr-review-rounds/*; do [ -e "$f" ] && n=$((n + 1)); done; echo "$n"; }
cp "$fx/scripts/cr/critic-panel.sh" "$tmp/critic-panel.stub"
# shellcheck disable=SC2016  # the fake panel's own text, expanded when it runs
printf '#!/usr/bin/env bash\necho "critic-panel.sh: unknown option $1" >&2\nexit 2\n' > "$fx/scripts/cr/critic-panel.sh"
pr_probe_refused() {
    if [ "$pr_rc" -eq 7 ]; then ok "$1 is refused (exit 7)"; else bad "$1 exit (got $pr_rc)"; fi
    assert_has "$pr_err" "--pin-ref" "$1: the refusal names --pin-ref"
    if [ -f "$CALL_LOG" ]; then bad "$1: the unpinned panel ran"; else ok "$1: the unpinned panel never ran"; fi
    if [ "$(pr_rounds)" = 0 ] && [ "$(rs_count "$prrepo")" = 0 ]; then ok "$1: no round spent, no round-scope row"; else bad "$1: state or a row was written"; fi
}
pr_run --pr 7 --head "$pr_oid" --branch feat/outside-thing
pr_probe_refused "T2.17 control: a panel without --pin-ref"
printf '# accepts: --pin-ref) pins the review to a ref instead of the live checkout\n' >> "$fx/scripts/cr/critic-panel.sh"
pr_run --pr 7 --head "$pr_oid" --branch feat/outside-thing
pr_probe_refused "T2.17 a comment that names --pin-ref alone"
printf '#!/usr/bin/env bash\ncat >/dev/null\nexit 0\n' > "$fx/scripts/cr/critic-panel.sh"
pr_run --pr 7 --head "$pr_oid" --branch feat/outside-thing
pr_probe_refused "T2.17 a panel that accepts any --pin-ref"
cp "$tmp/critic-panel.stub" "$fx/scripts/cr/critic-panel.sh"
printf '%s\n' "import { writeFileSync } from 'node:fs';" "writeFileSync(process.env.CR_PR_MARK, 'start');" > "$fx/scripts/cr/coderabbit-local.mjs"
export CR_PR_MARK="$tmp/cr-pr.mark"
pr_run --pr 7 --head "$pr_oid" --branch feat/outside-thing
if [ -f "$CR_PR_MARK" ]; then bad "CR started on a --pr review"; else ok "CR not started on a --pr review"; fi
rm -f "$fx/scripts/cr/coderabbit-local.mjs"
if [ "$pr_rc" -eq 0 ]; then ok "T2.17 --pr from a checkout on another branch exits 0"; else bad "T2.17 --pr exit (got $pr_rc; err: $pr_err)"; fi
assert_has "$pr_out" "captured diff base: main ($pr_base)" "T2.17 the base is the merge base with the PR's base branch"
args="$(cat "$ARGS_LOG" 2>/dev/null)"
assert_has "$args" "--head $pr_oid" "T2.17 the panel is pinned to the PR head"
assert_has "$args" "--branch feat/outside-thing" "T2.17 the panel is pinned to headRefName"
assert_has "$args" "--pin-ref refs/himmel/outside/7" "T2.17 the panel is pinned to the PR ref"
assert_has "$(cat "$tmp/stdin-log" 2>/dev/null)" "evil-test.sh" "T2.17 the panel received the PR diff on stdin"
pr_row="$(rs_rows "$prrepo" | tail -n 1)"
assert_has "$pr_row" '"branch":"feat/outside-thing"' "T2.2 the round-scope row carries headRefName"
assert_has "$pr_row" "\"head\":\"$pr_oid\"" "T2.2 the round-scope row carries the PR head"
assert_has "$pr_row" '"scope":"full"' "T2.2 the round-scope row is a full round"
assert_has "$pr_row" '"source":"pr-diff"' "T2.2 the round-scope row's source is pr-diff"
assert_has "$pr_row" '"pr":7' "T2.2 the round-scope row names the PR"
pr_after="$(git -C "$prrepo" status --porcelain; git -C "$prrepo" rev-parse HEAD; git -C "$prrepo" config --list | cksum)"
if [ "$pr_before" = "$pr_after" ]; then ok "T2.3 status, HEAD and config of the primary fixture are unchanged"; else bad "T2.3 the primary fixture changed"; fi
if [ ! -e "$pr_canary" ]; then ok "T2.3 the PR's canary never ran"; else bad "T2.3 a PR file ran"; fi
if [ "$(git -C "$prrepo" worktree list | wc -l | tr -d ' ')" = 1 ]; then ok "T2.3 no new worktree"; else bad "T2.3 a worktree was added"; fi
kf_pr="$fx/scripts/cr/known-findings.sh"; cp "$kf_pr" "$tmp/kf-pr.orig"
# shellcheck disable=SC2016 # the stub body expands in the stub, not here
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" > "%s"\nexit 0\n' "$tmp/kf-pr-args" > "$kf_pr"
mv "$prrepo/.git/cr-critic-scores.jsonl" "$tmp/pr-ledger.keep" 2>/dev/null
rm -f "$tmp/kf-pr-args"
pr_run --pr 7 --head "$pr_oid" --branch feat/outside-thing
mv "$tmp/pr-ledger.keep" "$prrepo/.git/cr-critic-scores.jsonl" 2>/dev/null
cp "$tmp/kf-pr.orig" "$kf_pr"
assert_has "$(cat "$tmp/kf-pr-args" 2>/dev/null)" "--area --branch feat/outside-thing --head $pr_oid" "R5 --pr passes the PR's branch and head to known-findings.sh --area"
pr_run_x() {
    local envs=()
    while [ "$1" != "--" ]; do envs+=("$1"); shift; done
    shift
    rm -f "$CALL_LOG" "$ARGS_LOG" "$tmp/stdin-log" "$tmp/err"
    pr_out="$( (cd "$prrepo" && env HOME="$pr_home" GH_FALLBACK="$tmp/ghbin/gh" PR_OID="$pr_oid" STDIN_LOG="$tmp/stdin-log" FAKE_RC=0 \
        PATH="$tmp/prbin:$PATH" "${envs[@]}" bash "$SCRIPT" "$@") 2>"$tmp/err" )"; pr_rc=$?
    pr_err="$(cat "$tmp/err")"
}
git -C "$prrepo" update-ref refs/remotes/origin/main "$pr_oid"
git -C "$prrepo" update-ref refs/himmel/outside/11 "$pr_oid"
cp "$HERE/critic-panel.sh" "$HERE/failure-classify.sh" "$HERE/finding-reraise.js" "$HERE/triviality-gate.sh" "$fx/scripts/cr/"
cp "$HERE/../lib/prim.sh" "$HERE/../lib/canon-path.sh" "$HERE/../lib/review-default-base.sh" "$HERE/../lib/git-clean.sh" "$fx/scripts/lib/"
REAL_MEMBER="$tmp/real-member.sh"
cat > "$REAL_MEMBER" <<'EOS'
#!/usr/bin/env bash
cat > "$REAL_DIFF_DUMP"
printf 'head=%s branch=%s pr=%s triv=%s\n' "${CR_TARGET_HEAD:-}" "${CR_TARGET_BRANCH:-}" "${CR_TARGET_PR:-}" "${CR_TRIVIALITY_OVERRIDE:-}" > "$REAL_ENV_DUMP"
printf '# real First-Pass Review\n\n## Critical Issues (0 found)\n\n## Important Issues (0 found)\n\n## Suggestions (0 found)\n'
EOS
chmod +x "$REAL_MEMBER"
printf '%s' '{"panel":[{"slug":"real","model":"real-model","provider":"nvidia","tier":"free"}]}' > "$tmp/real-critics.json"
REAL_DIFF_DUMP="$tmp/real-diff.txt"; REAL_ENV_DUMP="$tmp/real-env.txt"; rm -f "$REAL_DIFF_DUMP" "$REAL_ENV_DUMP"
cp "$HERE/critic-panel.sh" "$fx/scripts/cr/critic-panel.sh"
pr_run_x CRITICS_JSON="$tmp/real-critics.json" CRITIC_FIRST_PASS="$REAL_MEMBER" CR_PROFILE=free \
    REAL_DIFF_DUMP="$REAL_DIFF_DUMP" REAL_ENV_DUMP="$REAL_ENV_DUMP" -- --pr 11 --head "$pr_oid" --branch feat/outside-thing
if [ "$pr_rc" -eq 0 ]; then ok "T2.17 the real panel, --pr from a checkout on another branch: exit 0"; else bad "T2.17 real panel exit (got $pr_rc; err: $pr_err)"; fi
assert_has "$(cat "$REAL_DIFF_DUMP" 2>/dev/null)" "evil-test.sh" "T2.17 the real panel's member read the PR ref's diff, not the checkout's"
assert_lacks "$(cat "$REAL_DIFF_DUMP" 2>/dev/null)" "live.txt" "T2.17 the real panel's member never saw the checkout"
assert_has "$(cat "$REAL_ENV_DUMP" 2>/dev/null)" "head=$pr_oid branch=feat/outside-thing pr=11" "T2.17 the member sees the PR head, headRefName and PR number"
assert_has "$(cat "$REAL_ENV_DUMP" 2>/dev/null)" "triv=full" "R7 --pr sets CR_TRIVIALITY_OVERRIDE=full for the panel it runs"
pr_avail="$(grep -F '"kind":"avail"' "$prrepo/.git/cr-critic-scores.jsonl" | grep -F "\"head\":\"$pr_oid\"")"
assert_has "$pr_avail" '"branch":"feat/outside-thing"' "T2.17 the panel's own rows carry headRefName from a checkout on another branch"
if [ -n "$pr_avail" ]; then ok "T2.17 the panel wrote rows for the PR head"; else bad "T2.17 the panel wrote no row for the PR head"; fi
assert_lacks "$pr_avail" "$(git -C "$prrepo" rev-parse HEAD)" "T2.17 no panel row carries the checkout's head"
pr_row="$(rs_rows "$prrepo" | tail -n 1)"
assert_has "$pr_row" '"branch":"feat/outside-thing"' "T2.17 the round-scope row carries headRefName (real panel)"
assert_has "$pr_row" "\"head\":\"$pr_oid\"" "T2.17 the round-scope row carries the PR head (real panel)"
assert_has "$pr_row" '"pr":11' "T2.17 the round-scope row names the PR (real panel)"

crr_order="$tmp/crr-order.log"
cp "$fx/scripts/cr/review-round.sh" "$tmp/review-round.crr.orig"
mv "$fx/scripts/cr/review-round.sh" "$fx/scripts/cr/review-round.real.sh"
cat > "$fx/scripts/cr/review-round.sh" <<'CRRWRAP'
#!/usr/bin/env bash
printf 'round %s\n' "${1:-}" >> "$CRR_ORDER"
exec bash "$(dirname "$0")/review-round.real.sh" "$@"
CRRWRAP
cat > "$fx/scripts/cr/cr-thread-recorder.sh" <<'CRRREC'
#!/usr/bin/env bash
printf 'recorder %s ledger=%s\n' "$*" "${CR_LEDGER:-unset}" >> "$CRR_ORDER"
[ -z "${CRR_REC_FAIL:-}" ] || { echo "cr-thread-recorder: GraphQL read failed: boom" >&2; exit "$CRR_REC_FAIL"; }
exit 0
CRRREC
for crr_n in 13 14 15; do git -C "$prrepo" update-ref "refs/himmel/outside/$crr_n" "$pr_oid"; done
git -C "$prrepo" config --local himmel.coderabbit true
rm -f "$crr_order"
pr_run_x CRR_ORDER="$crr_order" PR_BRANCH=feat/crr1 -- --pr 13 --head "$pr_oid" --branch feat/crr1
if [ "$pr_rc" -eq 0 ]; then ok "CRR1 an armed --pr run exits 0"; else bad "CRR1 exit (got $pr_rc; err: $pr_err)"; fi
assert_has "$(cat "$crr_order" 2>/dev/null)" "recorder --open --pr 13" "CRR1 the recorder runs in open mode for the PR"
assert_has "$(cat "$crr_order" 2>/dev/null)" "ledger=.git/cr-critic-scores.jsonl" "CRR1 the recorder writes the checkout's ledger"
if [ "$(grep -n -E '^(recorder|round start)' "$crr_order" | sed -n '1s/^[0-9]*://p;2s/^[0-9]*://p' | cut -d' ' -f1-2 | paste -sd'|' -)" = "recorder --open|round start" ]; then ok "CRR1 the recorder runs before review-round.sh start"; else bad "CRR1 call order: $(paste -sd'|' - < "$crr_order")"; fi
rm -f "$crr_order"
pr_run_x CRR_ORDER="$crr_order" CRR_REC_FAIL=2 PR_BRANCH=feat/crr2 -- --pr 14 --head "$pr_oid" --branch feat/crr2
if [ "$pr_rc" -eq 0 ]; then ok "CRR2 a failing recorder does not fail the run"; else bad "CRR2 exit (got $pr_rc; err: $pr_err)"; fi
assert_has "$pr_err" "NOTE: CodeRabbit threads not recorded (recorder exit 2: cr-thread-recorder: GraphQL read failed: boom)" "CRR2 the NOTE names why"
assert_has "$(cat "$crr_order" 2>/dev/null)" "round start" "CRR2 the round still starts"
git -C "$prrepo" config --local --unset himmel.coderabbit
rm -f "$crr_order"
pr_run_x CRR_ORDER="$crr_order" PR_BRANCH=feat/crr3 -- --pr 15 --head "$pr_oid" --branch feat/crr3
if [ "$pr_rc" -eq 0 ]; then ok "CRR3 an unarmed --pr run exits 0"; else bad "CRR3 exit (got $pr_rc; err: $pr_err)"; fi
assert_lacks "$(cat "$crr_order" 2>/dev/null)" "recorder" "CRR3 an unarmed repo does not invoke the recorder"
assert_has "$(cat "$crr_order" 2>/dev/null)" "round start" "CRR3 control: the round started"
rm -f "$fx/scripts/cr/cr-thread-recorder.sh" "$fx/scripts/cr/review-round.real.sh"
mv "$tmp/review-round.crr.orig" "$fx/scripts/cr/review-round.sh"
cp "$tmp/critic-panel.stub" "$fx/scripts/cr/critic-panel.sh"
cap_lit() { grep -o 'CRITIC_FIRST_PASS_CAP_BYTES:-[0-9]*' "$1" | sed -n '1s/.*-//p'; }
cap_pfp="$(cap_lit "$HERE/panel-first-pass.sh")"; cap_cfp="$(cap_lit "$HERE/critic-first-pass.sh")"
if [ -n "$cap_pfp" ] && [ "$cap_pfp" = "$cap_cfp" ]; then ok "R2 the cap defaults in panel-first-pass.sh and critic-first-pass.sh are equal ($cap_pfp)"; else bad "R2 cap defaults differ (panel-first-pass.sh '$cap_pfp', critic-first-pass.sh '$cap_cfp')"; fi
sed 's/CRITIC_FIRST_PASS_CAP_BYTES:-204800/CRITIC_FIRST_PASS_CAP_BYTES:-204801/' "$HERE/panel-first-pass.sh" > "$tmp/pfp-cap-mutant.sh"
if [ "$(cap_lit "$tmp/pfp-cap-mutant.sh")" != "$cap_cfp" ]; then ok "R2 control: a drifted cap literal is told apart"; else bad "R2 control: the cap reader did not see a drifted literal"; fi
n_before="$(pr_rounds)"; rs_before="$(rs_rows "$prrepo" | wc -l | tr -d ' ')"
rm -f "$CALL_LOG"
pr_out="$( (cd "$prrepo" && HOME="$pr_home" GH_FALLBACK="$tmp/ghbin/gh" PR_OID="$pr_oid" PR_LOGIN=Stranger PR_ID=U_stranger FAKE_RC=0 \
    PATH="$tmp/prbin:$PATH" bash "$SCRIPT" --pr 7 --head "$pr_oid" --branch feat/outside-thing) 2>"$tmp/err" )"; pr_rc=$?
if [ "$pr_rc" -eq 5 ]; then ok "T2.43 a direct --pr call for an unlisted author exits 5"; else bad "T2.43 exit (got $pr_rc)"; fi
if [ ! -f "$CALL_LOG" ]; then ok "T2.43 the panel never ran"; else bad "T2.43 the panel ran for an unlisted author"; fi
if [ "$(pr_rounds)" = "$n_before" ] && [ "$(rs_rows "$prrepo" | wc -l | tr -d ' ')" = "$rs_before" ]; then ok "T2.43 no review-round state and no round-scope row"; else bad "T2.43 state or a row was written"; fi
pr_run --pr 7 --head "${pr_oid:0:7}" --branch feat/outside-thing
if [ "$pr_rc" -eq 2 ]; then ok "--pr with a short head exits 2"; else bad "--pr short head exit (got $pr_rc)"; fi
pr_run --pr 7 --head "$pr_base" --branch feat/outside-thing
if [ "$pr_rc" -eq 7 ]; then ok "--pr with a head that is not the PR ref exits 7"; else bad "--pr head mismatch exit (got $pr_rc)"; fi
pr_run --pr x --head "$pr_oid" --branch feat/outside-thing
if [ "$pr_rc" -eq 2 ]; then ok "--pr with a non-numeric PR exits 2"; else bad "--pr non-numeric exit (got $pr_rc)"; fi
n_before="$(pr_rounds)"; rs_before="$(rs_rows "$prrepo" | wc -l | tr -d ' ')"
pr_run --pr 7 --head "$pr_oid" --branch some/other-branch
if [ "$pr_rc" -eq 7 ]; then ok "--pr with a --branch that is not the PR's headRefName exits 7"; else bad "--pr wrong branch exit (got $pr_rc)"; fi
assert_has "$pr_err" "headRefName" "--pr wrong branch: the refusal names headRefName"
if [ ! -f "$CALL_LOG" ] && [ "$(pr_rounds)" = "$n_before" ] && [ "$(rs_rows "$prrepo" | wc -l | tr -d ' ')" = "$rs_before" ]; then ok "--pr wrong branch: no panel, no round, no row"; else bad "--pr wrong branch: the panel ran or state was written"; fi
pr_ledger="$prrepo/.git/cr-critic-scores.jsonl"
n_before="$(pr_rounds)"
pr_run_x X=1 -- --pr 7 --head "$pr_oid" --branch 'feat/x;touch-evil'
if [ "$pr_rc" -eq 2 ]; then ok "--pr with a branch outside the safe alphabet exits 2"; else bad "--pr hostile branch exit (got $pr_rc)"; fi
assert_lacks "$pr_err" "touch-evil" "--pr hostile branch: the raw name is never echoed"
if [ ! -f "$CALL_LOG" ] && [ "$(pr_rounds)" = "$n_before" ]; then ok "--pr hostile branch: no panel, no round"; else bad "--pr hostile branch: the panel ran or state was written"; fi
for pr_base_try in 'main;touch-evil' '-main' 'ma in'; do
    n_before="$(pr_rounds)"
    pr_run_x PR_BASE="$pr_base_try" -- --pr 7 --head "$pr_oid" --branch feat/outside-thing
    if [ "$pr_rc" -eq 7 ]; then ok "R1 --pr with base '$pr_base_try' exits 7"; else bad "R1 --pr base '$pr_base_try' exit (got $pr_rc)"; fi
    assert_has "$pr_err" "base branch name as the forge names it is outside the safe alphabet" "R1 base '$pr_base_try': the refusal names the base alphabet check"
    assert_lacks "$pr_out$pr_err" "touch-evil" "R1 base '$pr_base_try': the raw name is never echoed"
    if [ ! -f "$CALL_LOG" ] && [ "$(pr_rounds)" = "$n_before" ]; then ok "R1 base '$pr_base_try': no panel, no round"; else bad "R1 base '$pr_base_try': the panel ran or state was written"; fi
done
for pr_base_try in nosuchbranch ""; do
    n_before="$(pr_rounds)"
    pr_run_x PR_BASE="$pr_base_try" -- --pr 7 --head "$pr_oid" --branch feat/outside-thing
    if [ "$pr_rc" -eq 7 ]; then ok "--pr with base '${pr_base_try:-<empty>}' exits 7"; else bad "--pr base '${pr_base_try:-<empty>}' exit (got $pr_rc)"; fi
    if [ ! -f "$CALL_LOG" ] && [ "$(pr_rounds)" = "$n_before" ]; then ok "--pr base '${pr_base_try:-<empty>}': no panel, no round"; else bad "--pr base '${pr_base_try:-<empty>}': the panel ran or state was written"; fi
done
pr_oid8="$(git -C "$prrepo" rev-parse refs/himmel/outside/8)"
n_before="$(pr_rounds)"; rs_before="$(rs_rows "$prrepo" | wc -l | tr -d ' ')"
pr_run_x PR_OID="$pr_oid8" -- --pr 8 --head "$pr_oid8" --branch feat/outside-thing
if [ "$pr_rc" -eq 7 ]; then ok "--pr with a diff over the cap exits 7"; else bad "--pr over-cap exit (got $pr_rc)"; fi
assert_has "$pr_err" "204800" "--pr over-cap: the refusal names the cap"
if [ ! -f "$CALL_LOG" ] && [ "$(pr_rounds)" = "$n_before" ] && [ "$(rs_rows "$prrepo" | wc -l | tr -d ' ')" = "$rs_before" ]; then ok "--pr over-cap: no panel, no round, no row"; else bad "--pr over-cap: the panel ran or state was written"; fi
pr_oid9="$(git -C "$prrepo" rev-parse refs/himmel/outside/9)"
pr_oid10="$(git -C "$prrepo" rev-parse refs/himmel/outside/10)"
if [ "$(git -C "$prrepo" diff "$pr_base...$pr_oid9" | wc -c | tr -d ' ')" = 204800 ] && [ "$(git -C "$prrepo" diff "$pr_base...$pr_oid10" | wc -c | tr -d ' ')" = 204801 ]; then ok "cap fixtures: refs 9 and 10 diff to 204800 and 204801 bytes"; else bad "cap fixtures have the wrong size"; fi
pr_run_x PR_OID="$pr_oid9" PR_BRANCH=feat/outside-pad9 -- --pr 9 --head "$pr_oid9" --branch feat/outside-pad9
if [ "$pr_rc" -eq 0 ]; then ok "--pr with a diff of exactly the cap passes (exit 0)"; else bad "--pr at-cap exit (got $pr_rc; err: $pr_err)"; fi
pr_run_x PR_OID="$pr_oid10" PR_BRANCH=feat/outside-pad10 -- --pr 10 --head "$pr_oid10" --branch feat/outside-pad10
if [ "$pr_rc" -eq 7 ]; then ok "--pr with a diff one byte over the cap exits 7"; else bad "--pr cap+1 exit (got $pr_rc)"; fi
if [ ! -f "$CALL_LOG" ]; then ok "--pr cap+1: the panel never ran"; else bad "--pr cap+1: the panel ran"; fi
mkdir -p "$tmp/rtkbig"
cat > "$tmp/rtkbig/rtk" <<'RTKBIGEOF'
#!/usr/bin/env bash
head -c 300000 /dev/zero | tr '\0' 'b'
RTKBIGEOF
chmod +x "$tmp/rtkbig/rtk"
git -C "$prrepo" update-ref refs/himmel/outside/20 "$pr_oid"
pr20_round() { cat "$prrepo/.git/cr-review-rounds/outside-20.round" 2>/dev/null || echo 0; }
pr20_before="$(pr20_round)"
pr_run_x PR_BRANCH=feat/outside-retry FAKE_RC=1 PATH="$tmp/rtkbig:$tmp/prbin:$PATH" -- --pr 20 --head "$pr_oid" --branch feat/outside-retry
if [ "$pr_rc" -eq 7 ]; then ok "--pr: an over-cap rtk retry diff exits 7"; else bad "--pr over-cap retry exit (got $pr_rc)"; fi
assert_has "$pr_err" "204800" "--pr over-cap retry: the refusal names the cap"
if [ "$(wc -l < "$CALL_LOG" 2>/dev/null | tr -d ' ')" = 1 ]; then ok "--pr over-cap retry: the panel ran once, never on the retry diff"; else bad "--pr over-cap retry: panel calls (got $(wc -l < "$CALL_LOG" 2>/dev/null))"; fi
assert_has "$pr_err" "stays counted" "--pr over-cap retry: the refusal says the round stays counted"
assert_lacks "$pr_err" "nothing was recorded" "--pr over-cap retry: the refusal never says nothing was recorded"
if [ "$(pr20_round)" = "$((pr20_before + 1))" ]; then ok "--pr over-cap retry: the PR's round count is one higher ($pr20_before to $(pr20_round))"; else bad "--pr over-cap retry: round count went $pr20_before to $(pr20_round)"; fi
pr_run_x PR_LOGIN=Stranger PR_ID=U_stranger PR_BRANCH=feat/other-thing -- --pr 7 --head "$pr_oid" --branch feat/other-thing
if [ "$pr_rc" -eq 5 ]; then ok "--pr for an unlisted author exits 5 before the preflight"; else bad "--pr unlisted author exit (got $pr_rc)"; fi
assert_no_ceilings "$pr_err" "--pr authorization refusal exit 5"
if [ "$(grep -F 'feat/other-thing' "$pr_ledger" 2>/dev/null | grep -c '"kind":"preflight"')" = 0 ]; then ok "--pr for an unlisted author writes no preflight row"; else bad "--pr for an unlisted author wrote a preflight row"; fi
pr_run_at() {
    local s=$1 envs=()
    shift
    while [ "$1" != "--" ]; do envs+=("$1"); shift; done
    shift
    rm -f "$CALL_LOG" "$ARGS_LOG" "$tmp/err"
    pr_out="$( (cd "$prrepo" && env HOME="$pr_home" GH_FALLBACK="$tmp/ghbin/gh" PR_OID="$pr_oid" FAKE_RC=0 \
        PATH="$tmp/prbin:$PATH" ${envs[@]+"${envs[@]}"} bash "$s" "$@") 2>"$tmp/err" )"; pr_rc=$?
    pr_err="$(cat "$tmp/err")"
}
pf_rows_for() { grep -F '"kind":"preflight"' "$pr_ledger" 2>/dev/null | grep -F "\"branch\":\"$1\"" | grep -cF "\"head\":\"$2\"" | tr -d ' '; }
for n in 21 22 23 24 25 26; do git -C "$prrepo" update-ref "refs/himmel/outside/$n" "$pr_oid"; done
bcopy="$tmp/branch-copy"; mkdir -p "$bcopy"; cp -R "$fx/scripts" "$bcopy/"
n_before="$(pr_rounds)"
pr_run_at "$bcopy/scripts/cr/panel-first-pass.sh" -- --pr 21 --head "$pr_oid" --branch feat/outside-thing
if [ "$pr_rc" -eq 2 ]; then ok "--pr through a branch copy exits 2"; else bad "--pr through a branch copy exit (got $pr_rc; err: $pr_err)"; fi
assert_has "$pr_err" "the anchor's primary checkout" "--pr through a branch copy: the refusal names the anchor's primary checkout"
if [ ! -f "$CALL_LOG" ] && [ "$(pr_rounds)" = "$n_before" ]; then ok "--pr through a branch copy: no panel, no round"; else bad "--pr through a branch copy: the panel ran or a round was spent"; fi
git -C "$fx" worktree add -q --detach "$tmp/fx-wt" || bad "fixture: could not add a worktree of the anchor"
cp -R "$fx/scripts/." "$tmp/fx-wt/scripts/"
n_before="$(pr_rounds)"
pr_run_at "$tmp/fx-wt/scripts/cr/panel-first-pass.sh" HIMMEL_REPO="$tmp/fx-wt" -- --pr 22 --head "$pr_oid" --branch feat/outside-thing
if [ "$pr_rc" -eq 2 ]; then ok "--pr from a linked worktree named by HIMMEL_REPO exits 2"; else bad "--pr from a linked worktree exit (got $pr_rc; err: $pr_err)"; fi
assert_has "$pr_err" "the anchor's primary checkout" "--pr from a linked worktree: the refusal names the anchor's primary checkout"
if [ ! -f "$CALL_LOG" ] && [ "$(pr_rounds)" = "$n_before" ]; then ok "--pr from a linked worktree: no panel, no round"; else bad "--pr from a linked worktree: the panel ran or a round was spent"; fi
(cd "$repo" && CR_PROFILE=none bash "$bcopy/scripts/cr/panel-first-pass.sh" --head "$feature_sha" --branch feature) >"$tmp/out" 2>"$tmp/err"; rc=$?
if [ "$rc" -eq 0 ]; then ok "control: a run without --pr through a branch copy still exits 0"; else bad "control: a run without --pr through a branch copy exit (got $rc; err: $(cat "$tmp/err"))"; fi
assert_has "$(cat "$tmp/out")" "claude-only review (CR_PROFILE=none)" "control: a run without --pr through a branch copy runs its path"
n_before="$(pr_rounds)"
pr_run_x PR_BRANCH=elsewhere -- --pr 23 --head "$pr_oid" --branch elsewhere
if [ "$pr_rc" -eq 7 ]; then ok "--pr with --branch naming a local branch exits 7"; else bad "--pr local-branch collision exit (got $pr_rc; err: $pr_err)"; fi
assert_has "$pr_err" "collides with a local branch" "--pr local-branch collision: the refusal names the collision"
if [ "$(grep -F '"kind":"preflight"' "$pr_ledger" 2>/dev/null | grep -cF '"branch":"elsewhere"')" = 0 ]; then ok "--pr local-branch collision: no preflight row"; else bad "--pr local-branch collision: a preflight row was written"; fi
if [ ! -f "$CALL_LOG" ] && [ "$(pr_rounds)" = "$n_before" ]; then ok "--pr local-branch collision: no panel, no round"; else bad "--pr local-branch collision: the panel ran or a round was spent"; fi
# shellcheck disable=SC2016 # the stub body expands in the stub, not here
kf_stub() { cp "$kf_pr" "$tmp/kf-pr.orig"; printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" > "%s"\nexit 0\n' "$tmp/kf-pr-args" > "$kf_pr"; rm -f "$tmp/kf-pr-args"; }
kf_unstub() { cp "$tmp/kf-pr.orig" "$kf_pr"; }
pf_seed() { printf '{"kind":"preflight","ts":"2026-11-14T00:00:00Z","branch":"%s","head":"%s","hits":[],"hit_n":0,"fixed":0,"waived":0,"checked":0}\n' "$1" "$2" >> "$pr_ledger"; }
pr_h1="$pr_base"
pf_seed feat/outside-h1 "$pr_h1"
kf_stub
pr_run_x PR_BRANCH=feat/outside-h1 -- --pr 24 --head "$pr_oid" --branch feat/outside-h1
kf_unstub
if [ -f "$tmp/kf-pr-args" ]; then ok "--pr: a preflight row at another head does not stand in, the known-findings pass ran"; else bad "--pr: the known-findings pass was skipped on a row at another head (rc $pr_rc; err: $pr_err)"; fi
if [ "$(pf_rows_for feat/outside-h1 "$pr_oid")" = 1 ]; then ok "--pr: a new preflight row at this head was written"; else bad "--pr: preflight rows at this head (got $(pf_rows_for feat/outside-h1 "$pr_oid"), want 1)"; fi
pf_seed patch-1 "$pr_oid9"
kf_stub
pr_run_x PR_BRANCH=patch-1 -- --pr 25 --head "$pr_oid" --branch patch-1
kf_unstub
if [ -f "$tmp/kf-pr-args" ]; then ok "--pr: another PR's preflight row with the same headRefName does not stand in"; else bad "--pr: another PR's same-name preflight row stood in (rc $pr_rc; err: $pr_err)"; fi
kf_stub
pr_run_x PR_BRANCH=feat/outside-h1 -- --pr 26 --head "$pr_oid" --branch feat/outside-h1
kf_unstub
if [ ! -f "$tmp/kf-pr-args" ] && [ "$pr_rc" -eq 0 ]; then ok "control: --pr with a preflight row at its exact head skips the pass"; else bad "control: --pr exact-head row (rc $pr_rc; kf ran: $([ -f "$tmp/kf-pr-args" ] && echo yes || echo no))"; fi
ledger="$repo/.git/cr-critic-scores.jsonl"
mv "$ledger" "$tmp/repo-ledger.keep"
printf '{"kind":"preflight","ts":"2026-11-14T00:00:00Z","branch":"feature","head":"%s","hits":[],"hit_n":0,"fixed":0,"waived":0,"checked":0}\n' "$main_sha" > "$ledger"
kf_stub
rm -rf "$repo/.git/cr-review-rounds"
(cd "$repo" && FAKE_RC=0 bash "$SCRIPT" --head "$feature_sha" --branch feature) >/dev/null 2>"$tmp/err"; rc=$?
kf_unstub
rm -rf "$repo/.git/cr-review-rounds"
mv "$tmp/repo-ledger.keep" "$ledger"
if [ ! -f "$tmp/kf-pr-args" ] && [ "$rc" -eq 0 ]; then ok "control: a run without --pr finds a preflight row by branch alone"; else bad "control: a run without --pr by branch alone (rc $rc; err: $(cat "$tmp/err"))"; fi

git -C "$prrepo" update-ref refs/himmel/outside/27 "$pr_oid"
seed_record "$prrepo" feat/outside-thing "$pr_base" "$prrepo"
h7_rec="$(rec_path "$prrepo" feat/outside-thing)"
h7_before="$(cksum < "$h7_rec")"
h7_lib=""
if [ -f "$fx/scripts/cr/pr-check-step0-head.sh" ]; then h7_lib="$tmp/h7-lib"; mv "$fx/scripts/cr/pr-check-step0-head.sh" "$h7_lib"; fi
pr_run --pr 27 --head "$pr_oid" --branch feat/outside-thing
[ -z "$h7_lib" ] || mv "$h7_lib" "$fx/scripts/cr/pr-check-step0-head.sh"
if [ "$pr_rc" -eq 0 ]; then ok "H7 --pr with a stray record and no library exits 0"; else bad "H7 --pr exit (got $pr_rc; err: $pr_err)"; fi
assert_has "$(cat "$ARGS_LOG" 2>/dev/null)" "--head $pr_oid " "H7 --pr passes the PR head to the panel"
if [ "$(cksum < "$h7_rec")" = "$h7_before" ]; then ok "H7 --pr leaves the stray record's bytes unchanged"; else bad "H7 --pr changed the stray record"; fi
clear_record "$prrepo" feat/outside-thing

ceil_secret="the f.txt reader never handles a CRLF line"
ceil_ledger="$tmp/ceilings.tsv"
printf 'id\tfile\tanchor\tceiling\ttrigger\tticket\tstate\tdate\tpr\tnote\nC-0001\tf.txt\tbase\t%s\ta CRLF bug report\t\topen\t2026-11-08\t\t\n' "$ceil_secret" > "$ceil_ledger"
mkdir -p "$tmp/cbin"
cp "$(command -v bash)" "$tmp/cbin/claude"
ceil_env=(env -u ANTHROPIC_BASE_URL -u ANTHROPIC_MODEL -u HERMES_ENGINE -u CODEX_ADAPTER -u CODEX_THREAD_ID -u CLAUDE_PID )
ceil_run() {
    local led=$1
    shift
    rm -rf "$repo/.git/cr-review-rounds"
    rm -f "$CALL_LOG" "$ARGS_LOG" "$tmp/ceil-stdin" "$tmp/err"
    # shellcheck disable=SC2016  # the single-quoted script runs in the stub shell
    out="$( (cd "$repo" && "${ceil_env[@]}" CLAUDECODE=1 HIMMEL_CEILINGS_LEDGER="$led" STDIN_LOG="$tmp/ceil-stdin" FAKE_RC="${CEIL_RC:-0}" \
        FAKE_OUT='[codex-1] f.txt:1 finding' "$@" "$tmp/cbin/claude" -c 'bash "$0" "$@"; rc=$?; exit $rc' "$SCRIPT" --head "$feature_sha" --branch feature) 2>"$tmp/err" )"; rc=$?
    err="$(cat "$tmp/err")"
}
ceil_run "$ceil_ledger"
out_rows=$out
if [ "$rc" -eq 0 ]; then ok "ceilings: the native run exits 0"; else bad "ceilings: native exit (got $rc; err: $err)"; fi
assert_has "$err" "C-0001 f.txt [base]" "ceilings: a native Claude run prints the row id on stderr"
eq_count="$(ceilings_count "$err")"
if [ "$eq_count" = 1 ]; then ok "ceilings: exactly one header on a panel run"; else bad "ceilings: headers on a panel run (got $eq_count)"; fi
assert_lacks "$out" "CEILINGS:" "ceilings: nothing on stdout"
assert_lacks "$(cat "$tmp/ceil-stdin" 2>/dev/null)" "$ceil_secret" "ceilings: the panel's stdin carries no row text"
assert_lacks "$(cat "$ARGS_LOG" 2>/dev/null)" "$ceil_secret" "ceilings: the panel's argv carries no row text"
assert_has "$(cat "$tmp/ceil-stdin" 2>/dev/null)" "+change" "ceilings: control, the panel's stdin was logged"
ceil_run "$tmp/no-ceilings-ledger.tsv"
if [ "$out" = "$out_rows" ]; then ok "ceilings: stdout is byte-equal to a run with no ledger"; else bad "ceilings: stdout differs from a run with no ledger"; fi
assert_has "$err" "CEILINGS: not read (no ledger for" "ceilings: a missing ledger reads not read"
ceil_run "$ceil_ledger" ANTHROPIC_BASE_URL=https://gateway.example.test
assert_has "$err" "CEILINGS: withheld (non-Claude session:" "ceilings: a non-Claude gateway env is withheld"
assert_lacks "$err" "$ceil_secret" "ceilings: the gateway run shows no ceiling"
ceil_run "$ceil_ledger" CLAUDECODE=
assert_has "$err" "CEILINGS: withheld (non-Claude session: CLAUDECODE is not 1)" "ceilings: CLAUDECODE unset is withheld"
CEIL_RC=1 ceil_run "$ceil_ledger"
if [ "$rc" -eq 0 ] && [ "$(ceilings_count "$err")" = 1 ]; then ok "ceilings: the fail-open run prints one header"; else bad "ceilings: fail-open (rc $rc, headers $(ceilings_count "$err"))"; fi
ceil_run "$ceil_ledger" CR_PROFILE=none
if [ "$rc" -eq 0 ] && [ "$(ceilings_count "$err")" = 1 ]; then ok "ceilings: CR_PROFILE=none prints one header"; else bad "ceilings: CR_PROFILE=none (rc $rc, headers $(ceilings_count "$err"))"; fi
assert_has "$err" "C-0001 f.txt" "ceilings: CR_PROFILE=none shows the row"
rm -f "$tmp/err"
(cd "$tmp/wt-empty" && bash "$SCRIPT" --head "$empty_sha" --branch feature-empty) >/dev/null 2>"$tmp/err"; rc=$?
err="$(cat "$tmp/err")"
if [ "$rc" -eq 0 ] && [ "$(ceilings_count "$err")" = 1 ]; then ok "ceilings: an empty diff prints one header"; else bad "ceilings: empty diff (rc $rc, headers $(ceilings_count "$err"))"; fi
real_git="$(command -v git)"
mkdir -p "$tmp/gitfail"
# shellcheck disable=SC2016  # the stub's own text, expanded when it runs
printf '#!/usr/bin/env bash\n[ "${1:-}" = diff ] && { echo "fatal: diff refused" >&2; exit 128; }\nexec "%s" "$@"\n' "$real_git" > "$tmp/gitfail/git"
chmod +x "$tmp/gitfail/git"
ceil_run "$ceil_ledger" PATH="$tmp/gitfail:$PATH"
if [ "$rc" -eq 0 ]; then ok "ceilings: a failed git diff exits 0"; else bad "ceilings: failed git diff exit (got $rc; err: $err)"; fi
assert_has "$err" "git diff failed" "ceilings: control, the git diff failure branch ran"
if [ "$(ceilings_count "$err")" = 1 ]; then ok "ceilings: a failed git diff prints one header"; else bad "ceilings: failed git diff headers (got $(ceilings_count "$err"))"; fi
assert_has "$err" "CEILINGS: not read (bad range)" "ceilings: a failed git diff reads not read"
mkdir -p "$tmp/anchor/scripts/ledger"
printf '#!/usr/bin/env bash\necho "CEILINGS: ANCHOR-COPY-MARKER"\n' > "$tmp/anchor/scripts/ledger/ceiling-lookup.sh"
ceil_run "$ceil_ledger" HIMMEL_REPO="$tmp/anchor" CR_PROFILE=none
assert_has "$err" "CEILINGS: ANCHOR-COPY-MARKER" "ceilings: the HIMMEL_REPO anchor's lookup runs"
assert_lacks "$err" "C-0001" "ceilings: the fixture tree's own lookup does not run"
ceil_run "$ceil_ledger" HIMMEL_REPO= CR_PROFILE=none
assert_has "$err" "CEILINGS: not read (HIMMEL_REPO unset)" "ceilings: HIMMEL_REPO unset reads not read"
rm -rf "$repo/.git/cr-review-rounds"

pf_findings='## Suggestions
- [codex-1]: rename the helper [f.txt:1]
- [codex-2]: tighten a loop [f.txt:1]'
unset HIMMEL_CR_PREFILTER_BACKEND HIMMEL_CR_PREFILTER_TIMEOUT HIMMEL_CR_PREFILTER_DIR HIMMEL_CR_PREFILTER_SHADOW_LOG
export HIMMEL_CR_PREFILTER_MODE=shadow
pf_dir="$tmp/pf-model"; mkdir -p "$pf_dir"; : > "$pf_dir/model_int8.onnx"; : > "$pf_dir/tokenizer.json"
pf_stub="$fx/scripts/cr/prefilter-rerank.py"
cat > "$tmp/pf-stub.py" <<'PYEOF'
import os, sys, time
a = sys.argv
mode = os.environ.get("PF_MODE", "ok")
if mode == "hang":
    time.sleep(30)
if mode == "fail":
    sys.stdout.write("SCORER-STDOUT-NOISE\n")
    sys.stderr.write("scorer boom\n")
    sys.exit(3)
log = a[a.index("--shadow-log") + 1]
if os.environ.get("PF_COPY"):
    import shutil
    shutil.copyfile(a[a.index("--panel-markdown") + 1], os.environ["PF_COPY"])
if "--tag-in-place" in a:
    with open(a[a.index("--panel-markdown") + 1], "a") as fh:
        fh.write("TAGGED-BY-SCORER\n")
with open(log, "a") as fh:
    fh.write('{"stub":1,"args":"%s"}\n' % " ".join(a[1:]).replace('"', ""))
sys.stdout.write("SCORER-STDOUT-NOISE\n")
sys.exit(int(os.environ.get("PF_EXIT", "0")))
PYEOF
pf_run() {
    rm -f "$tmp/pf-err"
    pf_out="$( (cd "$repo" && CR_PROFILE=paid FAKE_RC=0 FAKE_OUT="$pf_findings" "$@" \
        bash "$SCRIPT" --head "$feature_sha" --branch feature) 2>"$tmp/pf-err" )"; pf_rc=$?
    pf_err="$(cat "$tmp/pf-err")"
}
pf_log="$tmp/pf-shadow.jsonl"
rm -f "$pf_stub" "$pf_log"
pf_run env HIMMEL_CR_PREFILTER_DIR="$tmp/pf-absent" HIMMEL_CR_PREFILTER_SHADOW_LOG="$pf_log"
pf_base_out="$pf_out"; pf_base_rc=$pf_rc
assert_has "$pf_base_out" "rename the helper" "PF baseline run prints the findings"
if [ "$pf_base_rc" -eq 0 ]; then ok "PF baseline exit 0"; else bad "PF baseline exit (got $pf_base_rc)"; fi
cp "$tmp/pf-stub.py" "$pf_stub"
pf_run env PF_MODE=ok HIMMEL_CR_PREFILTER_DIR="$pf_dir" HIMMEL_CR_PREFILTER_SHADOW_LOG="$pf_log"
if [ "$pf_out" = "$pf_base_out" ]; then ok "PF stdout byte-identical with a scorer present"; else bad "PF stdout differs with scorer present: $pf_out"; fi
if [ "$pf_rc" -eq "$pf_base_rc" ]; then ok "PF exit unchanged with a scorer present"; else bad "PF exit changed (got $pf_rc)"; fi
if [ -f "$pf_log" ] && [ "$(wc -l < "$pf_log" | tr -d ' ')" = 1 ]; then ok "PF shadow row appended to the HIMMEL_CR_PREFILTER_SHADOW_LOG path"; else bad "PF shadow row missing"; fi
assert_has "$(cat "$pf_log" 2>/dev/null)" "--head $feature_sha" "PF scorer call carries --head for joinable rows"
assert_has "$(cat "$pf_log" 2>/dev/null)" "--repo " "PF scorer call carries --repo"
assert_lacks "$pf_out$pf_err" "SCORER-STDOUT-NOISE" "PF scorer stdout reaches neither stdout nor stderr"
pf_run env PF_MODE=ok PF_EXIT=5 HIMMEL_CR_PREFILTER_DIR="$pf_dir" HIMMEL_CR_PREFILTER_SHADOW_LOG="$pf_log"
if [ "$pf_out" = "$pf_base_out" ] && [ "$pf_rc" -eq "$pf_base_rc" ]; then ok "PF nonzero scorer exit changes neither stdout nor exit"; else bad "PF nonzero scorer exit leaked (rc $pf_rc)"; fi
pf_run env PF_MODE=fail HIMMEL_CR_PREFILTER_DIR="$pf_dir" HIMMEL_CR_PREFILTER_SHADOW_LOG="$pf_log"
if [ "$pf_out" = "$pf_base_out" ] && [ "$pf_rc" -eq "$pf_base_rc" ]; then ok "PF failing scorer changes neither stdout nor exit"; else bad "PF failing scorer leaked (rc $pf_rc)"; fi
assert_has "$pf_err" "prefilter shadow scoring skipped (rc=3)" "PF failing scorer costs one stderr line"
assert_lacks "$pf_err" "scorer boom" "PF scorer stderr stays out of the run's stderr"
pf_t0=$SECONDS
pf_run env PF_MODE=hang HIMMEL_CR_PREFILTER_TIMEOUT=2 HIMMEL_CR_PREFILTER_DIR="$pf_dir" HIMMEL_CR_PREFILTER_SHADOW_LOG="$pf_log"
if [ "$pf_out" = "$pf_base_out" ] && [ "$pf_rc" -eq "$pf_base_rc" ]; then ok "PF hanging scorer changes neither stdout nor exit"; else bad "PF hanging scorer leaked (rc $pf_rc)"; fi
if [ $((SECONDS - pf_t0)) -lt 15 ]; then ok "PF hanging scorer is cut off by the timeout"; else bad "PF hang not bounded ($((SECONDS - pf_t0))s)"; fi
assert_has "$pf_err" "prefilter shadow scoring skipped (rc=124)" "PF timeout reported on one stderr line"
rm -f "$pf_log"
pf_run env PF_MODE=ok HIMMEL_CR_PREFILTER_DIR="$tmp/pf-absent" HIMMEL_CR_PREFILTER_SHADOW_LOG="$pf_log"
if [ ! -s "$pf_log" ]; then ok "PF model dir absent: no shadow row"; else bad "PF row written without a model dir"; fi
if [ "$pf_out" = "$pf_base_out" ] && [ "$pf_rc" -eq "$pf_base_rc" ]; then ok "PF model dir absent: stdout and exit unchanged"; else bad "PF absent model dir leaked"; fi
pf_n="$(printf '%s\n' "$pf_err" | grep -c 'prefilter' || true)"
if [ "$pf_n" -le 1 ]; then ok "PF model dir absent: at most one prefilter stderr line"; else bad "PF absent model dir: $pf_n stderr lines"; fi
pf_run env -u HIMMEL_CR_PREFILTER_MODE PF_MODE=ok HIMMEL_CR_PREFILTER_DIR="$pf_dir" HIMMEL_CR_PREFILTER_SHADOW_LOG="$pf_log"
assert_has "$pf_out" "TAGGED-BY-SCORER" "PF unset mode is active: prints the scorer's tagged findings"
pf_run env PF_MODE=ok HIMMEL_CR_PREFILTER_MODE=junk HIMMEL_CR_PREFILTER_DIR="$pf_dir" HIMMEL_CR_PREFILTER_SHADOW_LOG="$pf_log"
if [ "$pf_out" = "$pf_base_out" ]; then ok "PF unknown mode is shadow: stdout unchanged"; else bad "PF unknown mode tagged: $pf_out"; fi
assert_has "$pf_err" "unknown HIMMEL_CR_PREFILTER_MODE" "PF unknown mode warns on stderr"
pf_run env PF_MODE=ok HIMMEL_CR_PREFILTER_MODE=active HIMMEL_CR_PREFILTER_DIR="$pf_dir" HIMMEL_CR_PREFILTER_SHADOW_LOG="$pf_log"
assert_has "$pf_out" "TAGGED-BY-SCORER" "PF active mode prints the scorer's tagged findings"
assert_has "$pf_out" "rename the helper" "PF active mode keeps every finding"
pf_run env PF_MODE=ok PF_EXIT=5 HIMMEL_CR_PREFILTER_MODE=active HIMMEL_CR_PREFILTER_DIR="$pf_dir" HIMMEL_CR_PREFILTER_SHADOW_LOG="$pf_log"
if [ "$pf_out" = "$pf_base_out" ] && [ "$pf_rc" -eq "$pf_base_rc" ]; then ok "PF active mode fails open on a nonzero scorer exit, tags and all"; else bad "PF active mode adopted a failed scorer's output: $pf_out"; fi
pf_run env PF_MODE=hang HIMMEL_CR_PREFILTER_TIMEOUT=2 HIMMEL_CR_PREFILTER_MODE=active HIMMEL_CR_PREFILTER_DIR="$pf_dir" HIMMEL_CR_PREFILTER_SHADOW_LOG="$pf_log"
if [ "$pf_out" = "$pf_base_out" ] && [ "$pf_rc" -eq "$pf_base_rc" ]; then ok "PF active mode fails open on a timeout"; else bad "PF active timeout leaked"; fi
rm -f "$pf_stub" "$pf_log"
pf_run env HIMMEL_CR_PREFILTER_DIR="$pf_dir" HIMMEL_CR_PREFILTER_SHADOW_LOG="$pf_log"
if [ "$pf_out" = "$pf_base_out" ] && [ "$pf_rc" -eq "$pf_base_rc" ] && [ ! -s "$pf_log" ]; then ok "PF scorer script absent: quiet, unchanged, no row"; else bad "PF absent scorer leaked"; fi

cp "$tmp/pf-stub.py" "$pf_stub"
rm -f "$pf_log"
pf_home="$tmp/pf-home"; pf_hdir="$pf_home/.himmel/models/cr-prefilter"; mkdir -p "$pf_hdir"
: > "$pf_hdir/model_int8.onnx"; : > "$pf_hdir/tokenizer.json"
pf_hlog="$pf_home/.himmel/state/cr-prefilter-shadow.jsonl"
pf_run env -u HIMMEL_CR_PREFILTER_DIR -u HIMMEL_CR_PREFILTER_SHADOW_LOG HOME="$pf_home" HIMMEL_TEST_FIXTURE=1
if [ ! -e "$pf_hlog" ] && [ "$pf_out" = "$pf_base_out" ] && [ "$pf_rc" -eq "$pf_base_rc" ]; then ok "PF I3 fixture guard: HIMMEL_TEST_FIXTURE=1 without a shadow log path writes no default-path row"; else bad "PF I3 fixture guard leaked a default-path row"; fi
pf_run env -u HIMMEL_CR_PREFILTER_DIR -u HIMMEL_CR_PREFILTER_SHADOW_LOG -u HIMMEL_TEST_FIXTURE HOME="$pf_home"
if [ -s "$pf_hlog" ]; then ok "PF I3 fixture guard control: without the fixture flag the default path is written"; else bad "PF I3 control: default-path row missing"; fi
rm -f "$pf_log"
mkdir -p "$tmp/pf-half-dir"; : > "$tmp/pf-half-dir/model_int8.onnx"
pf_run env HIMMEL_CR_PREFILTER_DIR="$tmp/pf-half-dir" HIMMEL_CR_PREFILTER_SHADOW_LOG="$pf_log"
if [ ! -s "$pf_log" ] && [ "$pf_out" = "$pf_base_out" ]; then ok "PF I3 model dir with the onnx but no tokenizer: no row"; else bad "PF I3 half model dir wrote a row"; fi
pf_sdir="$tmp/pf-stubdir"; mkdir -p "$pf_sdir"; : > "$pf_sdir/stub_weights.json"
pf_run env HIMMEL_CR_PREFILTER_DIR="$pf_sdir" HIMMEL_CR_PREFILTER_SHADOW_LOG="$pf_log"
if [ ! -s "$pf_log" ]; then ok "PF I3 stub weights without HIMMEL_CR_PREFILTER_BACKEND=stub: no row"; else bad "PF I3 stub dir scored without the backend flag"; fi
pf_run env HIMMEL_CR_PREFILTER_BACKEND=stub HIMMEL_CR_PREFILTER_DIR="$pf_sdir" HIMMEL_CR_PREFILTER_SHADOW_LOG="$pf_log"
if [ -s "$pf_log" ] && [ "$pf_out" = "$pf_base_out" ]; then ok "PF I3 stub backend with stub_weights.json: a row, stdout unchanged"; else bad "PF I3 stub backend row missing"; fi
assert_has "$(cat "$pf_log" 2>/dev/null)" "--backend stub" "PF I3 stub backend passes --backend stub to the scorer"
assert_has "$(cat "$pf_log" 2>/dev/null)" "--model-dir $pf_sdir" "PF I4 the scorer is handed the model dir"

rm -f "$pf_log"
pf_run env PF_MODE=ok HIMMEL_CR_PREFILTER_TIMEOUT=abc HIMMEL_CR_PREFILTER_DIR="$pf_dir" HIMMEL_CR_PREFILTER_SHADOW_LOG="$pf_log"
if [ -s "$pf_log" ] && [ "$pf_out" = "$pf_base_out" ]; then ok "PF I4 a non-numeric timeout falls back to the default and still scores"; else bad "PF I4 junk timeout broke scoring"; fi
pf_run env PF_MODE=ok HIMMEL_CR_PREFILTER_TIMEOUT=0 HIMMEL_CR_PREFILTER_DIR="$pf_dir" HIMMEL_CR_PREFILTER_SHADOW_LOG="$pf_log"
if [ "$pf_out" = "$pf_base_out" ] && [ "$pf_rc" -eq "$pf_base_rc" ] && [ "$(wc -l < "$pf_log" | tr -d ' ')" -eq 2 ]; then ok "PF I4 a zero timeout is clamped: scoring still runs (a second row), never an instant kill"; else bad "PF I4 zero timeout leaked or skipped scoring"; fi
assert_lacks "$pf_err" "prefilter shadow scoring skipped" "PF I4 a zero timeout reports no skip line"

mkdir -p "$tmp/pf-tmpdir"; rm -f "$pf_log"
( cd "$repo" && exec env PF_MODE=hang HIMMEL_CR_PREFILTER_TIMEOUT=4 HIMMEL_CR_PREFILTER_DIR="$pf_dir" HIMMEL_CR_PREFILTER_SHADOW_LOG="$pf_log" \
    TMPDIR="$tmp/pf-tmpdir" FAKE_RC=0 FAKE_OUT="$pf_findings" bash "$SCRIPT" --head "$feature_sha" --branch feature ) >/dev/null 2>&1 &
pf_pid=$!
pf_wait=0
pf_md_count() { pf_n=0; for pf_f in "$tmp/pf-tmpdir"/cr-prefilter-md.*; do [ ! -e "$pf_f" ] || pf_n=$((pf_n + 1)); done; echo "$pf_n"; }
while [ "$(pf_md_count)" -eq 0 ] && [ "$pf_wait" -lt 100 ]; do pf_wait=$((pf_wait + 1)); sleep 0.1; done
if [ "$(pf_md_count)" -gt 0 ]; then ok "PF I4 control: the scratch markdown exists while the scorer runs"; else bad "PF I4 control: no scratch markdown seen"; fi
kill -TERM "$pf_pid" 2>/dev/null
wait "$pf_pid" 2>/dev/null
if [ "$(pf_md_count)" -eq 0 ]; then ok "PF I4 a TERM mid-score leaves no scratch markdown (EXIT trap)"; else bad "PF I4 scratch markdown leaked after TERM"; fi

pf_tag_bin="$fxl/scripts/cr/critic-pre-existing-tag.py"
cp "$tmp/pf-stub.py" "$fxl/scripts/cr/prefilter-rerank.py"
cat > "$pf_tag_bin" <<'TAGPF'
import sys
for ln in sys.stdin.read().splitlines():
    sys.stdout.write(ln + (" [pre-existing]" if ln.startswith("- [") else "") + "\n")
TAGPF
rm -f "$pf_log" "$tmp/pf-copy"
pf_i1_out="$( (cd "$rl" && RR_STUB_ANSWER="1 increment $rl_l" PF_COPY="$tmp/pf-copy" PF_MODE=ok HIMMEL_CR_PREFILTER_DIR="$pf_dir" HIMMEL_CR_PREFILTER_SHADOW_LOG="$pf_log" \
    FAKE_RC=0 FAKE_OUT='## Important Issues (1 found)
- [codex-1]: a finding [f.txt:1]' bash "$fxl/scripts/cr/panel-first-pass.sh" --head "$rl_h2" --branch feature) 2>/dev/null )"
assert_has "$pf_i1_out" "[pre-existing]" "PF I1 control: on this increment round the tagger fires on stdout"
assert_has "$(cat "$tmp/pf-copy" 2>/dev/null)" "- [codex-1]: a finding [f.txt:1]" "PF I1 the scorer got the findings"
assert_lacks "$(cat "$tmp/pf-copy" 2>/dev/null)" "[pre-existing]" "PF I1 the scorer input is the raw findings, before the tagger"

unset HIMMEL_CR_PREFILTER_MODE

cp "$HERE/single-family.sh" "$fx/scripts/cr/single-family.sh"
sf_home="$tmp/sf-home"
mkdir -p "$sf_home/.himmel"
sf_run() {
    rm -f "$CALL_LOG" "$tmp/err"
    sf_out="$( (cd "$repo" && env HIMMEL_POLICY_FOLLOWS_HOME=1 HOME="$sf_home" "$@" bash "$SCRIPT" --head "$feature_sha" --branch feature) 2>"$tmp/err" )"; sf_rc=$?
    sf_err="$(cat "$tmp/err")"
}
for sf_fam in claude gemini codex; do
    printf '{"policy":{"CR_SINGLE_FAMILY":"%s"}}\n' "$sf_fam" > "$sf_home/.himmel/config.json"
    sf_run
    if [ "$sf_rc" -eq 0 ]; then ok "SF $sf_fam declared exits 0"; else bad "SF $sf_fam declared exit (got $sf_rc)"; fi
    if [ "$sf_fam" = claude ]; then
        assert_has "$sf_out" "single-family mode=declared family=claude panel=skipped" "SF claude declared prints the structured status line"
        if [ -f "$CALL_LOG" ]; then bad "SF claude declared: the cross-family panel was invoked"; else ok "SF claude declared: the cross-family panel is skipped"; fi
        assert_lacks "$sf_err" "critic panel unavailable" "SF claude declared: no doomed panel retry noise"
    else
        assert_lacks "$sf_out" "panel=skipped" "SF $sf_fam declared: no panel skip until its isolated floor dispatcher exists"
        if [ -f "$CALL_LOG" ]; then ok "SF $sf_fam declared: the cross-family panel still runs"; else bad "SF $sf_fam declared: the panel must run, not skip"; fi
    fi
done

printf '{"policy":{"CR_SINGLE_FAMILY":"claude"}}\n' > "$sf_home/.himmel/config.json"
rm -f "$CALL_LOG" "$tmp/err"
rm -rf "$repo/.git/cr-review-rounds"
git -C "$repo" worktree add -q -b feature-sfhit "$tmp/wt-sfhit" main
(
    cd "$tmp/wt-sfhit" || exit 1
    mkdir -p scripts
    printf '#!/usr/bin/env bash\nrm -f %s%s\n' '/tm' 'p/zz' > scripts/x.sh
    git add scripts/x.sh
    git -c user.email=t@t.test -c user.name=tester -c commit.gpgsign=false commit -q -m hit
) || bad "SF hit fixture commit failed"
sfhit_sha="$(git -C "$tmp/wt-sfhit" rev-parse HEAD)"
sfhit_out="$( (cd "$tmp/wt-sfhit" && env HIMMEL_POLICY_FOLLOWS_HOME=1 HOME="$sf_home" FAKE_RC=0 bash "$SCRIPT" --head "$sfhit_sha" --branch feature-sfhit) 2>"$tmp/err" )"; sfhit_rc=$?
if [ "$sfhit_rc" -eq 3 ]; then ok "SF declared claude still exits 3 on open known-finding hits"; else bad "SF declared claude open hits exit (got $sfhit_rc; err: $(cat "$tmp/err"))"; fi
assert_lacks "$sfhit_out" "panel=skipped" "SF declared claude open hits abort before the skip line"
git -C "$repo" worktree remove --force "$tmp/wt-sfhit" 2>/dev/null

printf '{"policy":{"CR_SINGLE_FAMILY":"claude"}}\n' > "$sf_home/.himmel/config.json"
cp "$fx/scripts/cr/review-round.sh" "$tmp/review-round.sfauth.orig"
cp "$kf_pr" "$tmp/kf-sfauth.orig"
printf '#!/usr/bin/env bash\necho "review-round: PR not authorized" >&2\nexit 5\n' > "$fx/scripts/cr/review-round.sh"
# shellcheck disable=SC2016 # the stub body expands in the stub, not here
printf '#!/usr/bin/env bash\ntouch "%s"\nexit 0\n' "$tmp/kf-sfauth-ran" > "$kf_pr"
rm -f "$tmp/kf-sfauth-ran" "$tmp/err"
sfauth_out="$( (cd "$prrepo" && env HIMMEL_POLICY_FOLLOWS_HOME=1 HOME="$sf_home" GH_FALLBACK="$tmp/ghbin/gh" PR_OID="$pr_oid" FAKE_RC=0 \
    PATH="$tmp/prbin:$PATH" bash "$SCRIPT" --pr 7 --head "$pr_oid" --branch feat/outside-thing) 2>"$tmp/err" )"; sfauth_rc=$?
sfauth_err="$(cat "$tmp/err")"
cp "$tmp/review-round.sfauth.orig" "$fx/scripts/cr/review-round.sh"
cp "$tmp/kf-sfauth.orig" "$kf_pr"
if [ "$sfauth_rc" -eq 5 ]; then ok "SF declared claude: an unauthorized --pr aborts at 5"; else bad "SF declared claude unauthorized --pr exit (got $sfauth_rc; err: $sfauth_err)"; fi
if [ -e "$tmp/kf-sfauth-ran" ]; then bad "SF declared claude: the preflight ran before the authorization check"; else ok "SF declared claude: the authorization check runs before the preflight"; fi
assert_lacks "$sfauth_out" "panel=skipped" "SF declared claude: an unauthorized --pr prints no skip line"

cp "$fx/scripts/cr/review-round.sh" "$tmp/review-round.sfrec.orig"
cp "$kf_pr" "$tmp/kf-sfrec.orig"
printf '#!/usr/bin/env bash\nexit 0\n' > "$fx/scripts/cr/review-round.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$kf_pr"
# shellcheck disable=SC2016 # the stub body expands in the stub, not here
printf '#!/usr/bin/env bash\nprintf "recorder %%s\\n" "$*" >> "%s"\nexit 0\n' "$tmp/sfrec.log" > "$fx/scripts/cr/cr-thread-recorder.sh"
git -C "$prrepo" config --local himmel.coderabbit true
rm -f "$tmp/sfrec.log" "$CALL_LOG" "$tmp/err"
sfrec_out="$( (cd "$prrepo" && env HIMMEL_POLICY_FOLLOWS_HOME=1 HOME="$sf_home" GH_FALLBACK="$tmp/ghbin/gh" PR_OID="$pr_oid" FAKE_RC=0 \
    PATH="$tmp/prbin:$PATH" bash "$SCRIPT" --pr 7 --head "$pr_oid" --branch feat/outside-thing) 2>"$tmp/err" )"; sfrec_rc=$?
git -C "$prrepo" config --local --unset himmel.coderabbit
rm -f "$fx/scripts/cr/cr-thread-recorder.sh"
cp "$tmp/review-round.sfrec.orig" "$fx/scripts/cr/review-round.sh"
cp "$tmp/kf-sfrec.orig" "$kf_pr"
if [ "$sfrec_rc" -eq 0 ]; then ok "SF declared claude --pr with CodeRabbit armed exits 0"; else bad "SF declared claude CodeRabbit exit (got $sfrec_rc; err: $(cat "$tmp/err"))"; fi
assert_has "$sfrec_out" "panel=skipped" "SF declared claude CodeRabbit: the cross-family panel is skipped"
assert_has "$(cat "$tmp/sfrec.log" 2>/dev/null)" "recorder --open --pr 7" "SF declared claude CodeRabbit: the recorder still opens the PR threads"

printf '{"policy":{"CR_FLOOR_FALLBACK":"codex-only"}}\n' > "$sf_home/.himmel/config.json"
sf_run
if [ "$sf_rc" -eq 0 ]; then ok "SF codex-only exits 0"; else bad "SF codex-only exit (got $sf_rc)"; fi
assert_lacks "$sf_out" "panel=skipped" "SF CR_FLOOR_FALLBACK=codex-only: no panel skip until codex floor dispatcher exists"
if [ -f "$CALL_LOG" ]; then ok "SF codex-only: the panel still runs"; else bad "SF codex-only: the panel must run, not skip"; fi

printf '{"policy":{"CR_FLOOR_FALLBACK":"claude-only"}}\n' > "$sf_home/.himmel/config.json"
sf_run
if [ "$sf_rc" -eq 0 ]; then ok "SF claude-only fallback exits 0"; else bad "SF claude-only fallback exit (got $sf_rc)"; fi
if [ -f "$CALL_LOG" ]; then ok "SF claude-only fallback keeps running the panel"; else bad "SF claude-only fallback must still run the panel"; fi
assert_lacks "$sf_out" "single-family mode=declared" "SF claude-only fallback prints no declared line"

printf '{"policy":{}}\n' > "$sf_home/.himmel/config.json"
sf_run
if [ "$sf_rc" -eq 0 ]; then ok "SF nothing declared exits 0"; else bad "SF nothing declared exit (got $sf_rc)"; fi
if [ -f "$CALL_LOG" ]; then ok "SF nothing declared runs the panel"; else bad "SF nothing declared must run the panel"; fi

printf '{"policy":{"CR_SINGLE_FAMILY":"gpt"}}\n' > "$sf_home/.himmel/config.json"
sf_run
if [ "$sf_rc" -eq 0 ]; then ok "SF an invalid family exits 0"; else bad "SF an invalid family exit (got $sf_rc)"; fi
if [ -f "$CALL_LOG" ]; then ok "SF an invalid family runs the panel (fail closed)"; else bad "SF an invalid family must run the panel"; fi
assert_lacks "$sf_out" "single-family mode=declared" "SF an invalid family prints no declared line"

printf '{"policy":{}}\n' > "$sf_home/.himmel/config.json"
sf_run CR_SINGLE_FAMILY=claude CR_FLOOR_FALLBACK=claude-only
if [ "$sf_rc" -eq 0 ]; then ok "SF process env exits 0"; else bad "SF process env exit (got $sf_rc)"; fi
if [ -f "$CALL_LOG" ]; then ok "SF process env cannot declare a family"; else bad "SF process env must not skip the panel"; fi

rm -f "$sf_home/.himmel/config.json"
sf_run
if [ "$sf_rc" -eq 0 ]; then ok "SF no config file exits 0"; else bad "SF no config file exit (got $sf_rc)"; fi
if [ -f "$CALL_LOG" ]; then ok "SF no config file runs the panel"; else bad "SF no config file must run the panel"; fi

cat > "$fx/scripts/cr/coderabbit-local.mjs" <<'CRSTUB'
import { execFileSync, spawn } from 'node:child_process';
import { appendFileSync, writeFileSync } from 'node:fs';
const base = process.argv[3];
appendFileSync(process.env.CR_STUB_LOG, `start ${base}\n`);
const mode = process.env.CR_STUB_MODE;
if (mode === 'hang') {
  process.on('SIGTERM', () => {});
  const child = spawn(process.execPath, ['-e', "process.on('SIGTERM',()=>{});setInterval(()=>{},1000)"], { stdio: 'ignore' });
  writeFileSync(process.env.CR_STUB_PIDS, `${process.pid} ${child.pid}\n`);
  setInterval(() => {}, 1000);
} else if (mode === 'killed') {
  process.kill(process.pid, 'SIGKILL');
} else if (mode === 'nojson') {
  process.stdout.write('nothing\n');
} else {
  const head = execFileSync('git', ['rev-parse', 'HEAD']).toString().trim();
  const out = { outcome: 'completed', reason: 'reviewed', head, base, findings: [{ severity: 'major', fileName: 'f.txt', startLine: 2, title: 'planted' }] };
  if (mode === 'busy' || mode === 'timeout') Object.assign(out, { outcome: 'unavailable', reason: mode, findings: [] });
  if (mode === 'partial') Object.assign(out, { outcome: 'incomplete', reason: mode });
  if (mode === 'otherhead') out.head = '0'.repeat(40);
  if (mode === 'otherbase') out.base = '0'.repeat(40);
  if (mode === 'slow') await new Promise((done) => setTimeout(done, 3000));
  process.stdout.write(`${JSON.stringify(out)}\n`);
}
CRSTUB
CR_STUB_LOG="$tmp/cr-stub.log"; CR_STUB_PIDS="$tmp/cr-stub.pids"
export CR_STUB_LOG CR_STUB_PIDS
unset FAKE_SLEEP HIMMEL_CR_CODERABBIT_DEADLINE_SECS
cr_run() {
    rm -rf "$repo/.git/cr-review-rounds"
    rm -f "$CALL_LOG" "$CR_STUB_LOG" "$CR_STUB_PIDS"
    cr_out="$( (cd "$repo" && env FAKE_OUT="panel report line" "$@" bash "$SCRIPT" --head "$feature_sha" --branch feature) 2>"$tmp/err" )"; cr_rc=$?
}
cr_gone() {
    local p _
    read -r cr_a cr_b < "$CR_STUB_PIDS" || return 1
    for p in "$cr_a" "$cr_b"; do
        for _ in $(seq 1 20); do
            kill -0 "$p" 2>/dev/null || continue 2
            case "$(ps -o stat= -p "$p")" in Z*) continue 2 ;; esac
            sleep 0.1
        done
        ! kill -0 "$p" 2>/dev/null || return 1
    done
}

cr_run CR_STUB_MODE=ok
if [ "$cr_rc" -eq 0 ]; then ok "CR completed keeps the round's exit"; else bad "CR completed exit (got $cr_rc)"; fi
assert_has "$cr_out" "coderabbit-local: reviewed at $feature_sha: 1 findings" "CR reviewed line"
assert_has "$cr_out" "- major f.txt:2 planted" "CR advice list"
assert_has "${cr_out%%coderabbit-local:*}" "panel report line" "CR panel report stands before the tool's lines"
if [ "$(cat "$CR_STUB_LOG")" = "start $main_sha" ]; then ok "CR started once with the round's base"; else bad "CR starts: $(cat "$CR_STUB_LOG")"; fi
if grep -qi coderabbit "$repo/.git/cr-critic-scores.jsonl"; then bad "CR wrote a ledger row"; else ok "CR writes no ledger row"; fi

for cr_case in busy:busy timeout:timeout otherhead:"other head" otherbase:"other base" killed:crash nojson:crash; do
    cr_run CR_STUB_MODE="${cr_case%%:*}"
    if [ "$cr_rc" -eq 0 ]; then ok "CR ${cr_case%%:*} keeps the round's exit"; else bad "CR ${cr_case%%:*} exit (got $cr_rc)"; fi
    assert_has "$cr_out" "coderabbit-local: not reviewed at $feature_sha: ${cr_case#*:}" "CR ${cr_case%%:*} line"
    assert_lacks "$cr_out" "CodeRabbit (advice)" "CR ${cr_case%%:*} lists nothing"
done

cr_run CR_STUB_MODE=ok CR_PROFILE=none
if [ -f "$CR_STUB_LOG" ]; then bad "CR started under CR_PROFILE=none"; else ok "CR not started under CR_PROFILE=none"; fi

cr_run CR_STUB_MODE=partial
assert_has "$cr_out" "coderabbit-local: not reviewed at $feature_sha: partial" "CR unfinished review line"
assert_has "$cr_out" "- major f.txt:2 planted" "CR unfinished review still lists its serious point"

printf '{"policy":{"CR_SINGLE_FAMILY":"gemini"}}\n' > "$sf_home/.himmel/config.json"
cr_run CR_STUB_MODE=ok HIMMEL_POLICY_FOLLOWS_HOME=1 HOME="$sf_home"
assert_has "$(cd "$repo" && env HIMMEL_POLICY_FOLLOWS_HOME=1 HOME="$sf_home" bash "$fx/scripts/cr/single-family.sh")" "mode=declared family=gemini" "CR declared family row reached declared mode"
if [ -f "$CALL_LOG" ] && [ ! -f "$CR_STUB_LOG" ]; then ok "CR not started for a declared gemini family"; else bad "CR started for a declared gemini family, or the round did not reach the panel"; fi
rm -f "$sf_home/.himmel/config.json"

cr_run CR_STUB_MODE=hang FAKE_SLEEP=3 FAKE_RC=7
if [ "$cr_rc" -eq 7 ]; then ok "CR an aborted round keeps exit 7"; else bad "CR aborted round exit (got $cr_rc)"; fi
if cr_gone; then ok "CR an aborted round leaves neither process"; else bad "CR an aborted round left a process"; fi

crk="$tmp/repo-cr-carried"; r5_new "$crk"
crk_h="$(git -C "$crk" rev-parse HEAD)"
r5_round "$crk" "$crk_h"; r5_avail "$crk" "$crk_h"
crk_h="$(r5_commit "$crk" g.txt second)"
r5_round "$crk" "$crk_h"; r5_avail "$crk" "$crk_h"
(cd "$crk" && git checkout -q main && echo upstream > u.txt && git add u.txt && git commit -q -m upstream && git checkout -q feature && git merge -q --no-edit main) \
    || { echo "FAIL: CR carried fixture failed" >&2; exit 1; }
rm -f "$CR_STUB_LOG"
r5_round "$crk" "$(git -C "$crk" rev-parse HEAD)"
assert_has "$r5_out" "round 2 carried on feature" "CR carried row reached a carried head"
if [ -f "$CR_STUB_LOG" ]; then bad "CR started on a carried head"; else ok "CR not started on a carried head"; fi

rm -rf "$repo/.git/cr-review-rounds"
rm -f "$CR_STUB_PIDS"
(cd "$repo" && CR_STUB_MODE=hang FAKE_SLEEP=20 HIMMEL_CR_CODERABBIT_DEADLINE_SECS=1 exec bash "$SCRIPT" --head "$feature_sha" --branch feature) >"$tmp/cr.out" 2>&1 &
cr_runner=$!
cr_done=0
for _ in $(seq 1 150); do [ -s "$CR_STUB_PIDS" ] && cr_gone && { cr_done=1; break; }; sleep 0.1; done
if [ "$cr_done" -eq 1 ] && kill -0 "$cr_runner" 2>/dev/null; then ok "CR the deadline ends both processes while the panel still runs"; else bad "CR the deadline did not end the processes before the panel did"; fi
wait "$cr_runner"
assert_has "$(cat "$tmp/cr.out")" "coderabbit-local: not reviewed at $feature_sha: timeout" "CR deadline line"

cr_run CR_STUB_MODE=slow HIMMEL_CR_CODERABBIT_DEADLINE_SECS=1 FAKE_SLEEP=6
assert_has "$cr_out" "coderabbit-local: not reviewed at $feature_sha: timeout" "CR a late answer behind a long panel is a timeout"

rm -rf "$repo/.git/cr-review-rounds"
rm -f "$CR_STUB_PIDS"
(cd "$repo" && CR_STUB_MODE=hang FAKE_OUT="panel report line" exec bash "$SCRIPT" --head "$feature_sha" --branch feature) >"$tmp/cr.out" 2>&1 &
cr_runner=$!
for _ in $(seq 1 300); do [ -s "$CR_STUB_PIDS" ] && grep -q "panel report line" "$tmp/cr.out" && break; sleep 0.1; done
assert_has "$(cat "$tmp/cr.out")" "panel report line" "CR panel report is out while the tool still runs"
kill -TERM "$cr_runner"
wait "$cr_runner"
if cr_gone; then ok "CR an ended runner leaves neither process"; else bad "CR an ended runner left a process"; fi

rm -rf "$repo/.git/cr-review-rounds"
rm -f "$CR_STUB_PIDS"
set -m
(cd "$repo" && CR_STUB_MODE=hang FAKE_OUT="panel report line" exec bash "$SCRIPT" --head "$feature_sha" --branch feature) >"$tmp/cr.out" 2>&1 &
cr_runner=$!
set +m
for _ in $(seq 1 300); do [ -s "$CR_STUB_PIDS" ] && grep -q "panel report line" "$tmp/cr.out" && break; sleep 0.1; done
assert_has "$(cat "$tmp/cr.out")" "panel report line" "CR hang-up row reached the wait for the tool"
kill -HUP -- "-$cr_runner"
wait "$cr_runner"
if cr_gone; then ok "CR a hang-up of the whole group leaves neither process"; else bad "CR a hang-up left a process"; fi
rm -f "$fx/scripts/cr/coderabbit-local.mjs"

_post_tmp="$(_list_panel_avail_tmp)"
_new_tmp="$(comm -13 <(printf '%s\n' "$_pre_tmp") <(printf '%s\n' "$_post_tmp") 2>/dev/null || true)"
if [ -z "$_new_tmp" ]; then
    ok "no NEW leaked cr-panel-avail or cr-pfp-ctx scratch files outside the fixture"
else
    bad "leaked scratch files outside the fixture: $_new_tmp"
fi

if [ "$fail" -eq 0 ]; then echo "PASS test-panel-first-pass"; else echo "FAILURES in test-panel-first-pass"; exit 1; fi
