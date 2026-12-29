#!/usr/bin/env bash
# scripts/lanes/test-worker-pr-open.sh - Hermetic tests for
# worker-pr-open.sh: a GH_CMD stub records every argv line to a file, so the
# assertion that matters (the PR body text appears ONLY as the --body value
# the forge seam passes to gh, never in the Bash command a worker types) is a
# grep, not a guess. No network, no real gh/PR.
#
# Platform guard: Bash plus git (same requirements as the SUT it exercises).
set -uo pipefail
unset HIMMEL_HOLD_KEY HIMMEL_HOLD_DOC GH_REPO GH_HOST HIMMEL_WORKER_SESSION_DOC WORKER_SESSION_DOC

HERE="$(cd "$(dirname "$0")" && pwd)"
export HIMMEL_REPO="$HERE/../.."
SUT="$HERE/worker-pr-open.sh"

PASS=0
FAIL=0
TMP_ROOT=""
# shellcheck disable=SC2329,SC2317  # invoked via the EXIT trap
cleanup() {
    if [ -n "$TMP_ROOT" ] && [ -d "$TMP_ROOT" ]; then
        rm -rf "$TMP_ROOT" 2>/dev/null || true
    fi
}
trap cleanup EXIT

pass() { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; [ $# -ge 2 ] && printf '    %s\n' "$2"; FAIL=$((FAIL+1)); }
assert_eq() {
    if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "expected='$2' actual='$3'"; fi
}
contains() {
    case "$2" in *"$3"*) pass "$1" ;; *) fail "$1" "missing '$3' in: $2" ;; esac
}
not_contains() {
    case "$2" in *"$3"*) fail "$1" "unexpectedly found '$3' in: $2" ;; *) pass "$1" ;; esac
}

TMP_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/worker-pr-open-test.XXXXXX") || { echo "FAIL: mktemp -d failed" >&2; exit 1; }

REAL_HOME="$HOME"
export HOME="$TMP_ROOT/home" HANDOVER_DIR="$TMP_ROOT/h" XDG_RUNTIME_DIR="$TMP_ROOT/xdg" HIMMELCTL_CACHE_DIR="$TMP_ROOT/cache" HIMMEL_CONFIG_DIR="$TMP_ROOT/cfg"
mkdir -p "$HOME" "$HANDOVER_DIR/u/r" "$XDG_RUNTIME_DIR" "$HIMMELCTL_CACHE_DIR" "$HIMMEL_CONFIG_DIR" "$TMP_ROOT/bin"
chmod 700 "$XDG_RUNTIME_DIR"
: > "$HIMMELCTL_CACHE_DIR/.env"
unset HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_DOC HIMMEL_HOLD_KEY HIMMEL_HOLD_DOC HIMMEL_HOLD_LABEL WRITE_HOLD_OK HOLDS_QUEUE_LOCK HOLDS_GH QUEUE_LOCK_TTL_SECONDS

BARE="$TMP_ROOT/origin.git"
git init -q --bare "$BARE"
git -C "$BARE" symbolic-ref HEAD refs/heads/main
REPO="$TMP_ROOT/repo"
git init -q -b main "$REPO" 2>/dev/null || { git init -q "$REPO"; git -C "$REPO" checkout -q -b main; }
git -C "$REPO" config user.email t@t.t
git -C "$REPO" config user.name test
git -C "$REPO" remote add origin "$BARE"
echo base > "$REPO/f"; git -C "$REPO" add f; git -C "$REPO" commit -qm base
git -C "$REPO" push -q origin main
git -C "$REPO" checkout -q -b feat/acme-3031-x
echo change > "$REPO/f"; git -C "$REPO" add f; git -C "$REPO" commit -qm change
git -C "$REPO" push -q -u origin feat/acme-3031-x
HEAD_SHA=$(git -C "$REPO" rev-parse HEAD)
SUMMARY=$'## User summary\nWorkers and operators can read what this pull request changes for them.\n\n'

JIRA_LOG="$TMP_ROOT/jira.log"
FUNNEL_STUB="$TMP_ROOT/funnel-stub.sh"
cat >"$FUNNEL_STUB" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$JIRA_LOG"
exit 0
STUB
export JIRA_LOG TICKET_STATUS_FUNNEL="$FUNNEL_STUB"

TITLE_FILE="$TMP_ROOT/title.txt"
BODY_FILE="$TMP_ROOT/body.txt"
printf 'feat(lanes): [ACME-3031] worker-pr-open.sh publishes a PR from files\n' > "$TITLE_FILE"
BODY_MARKER="body-text-marker-$$-never-on-the-bash-argv-claude-typed"
printf '%s## Summary\n\n%s\n\n## Ticket coverage\n- the ask: done\n\n## diff --stat\n f | 1 +\n\nleg-burn: calls=5 avg-ctx=1.0k\n' \
    "$SUMMARY" "$BODY_MARKER" > "$BODY_FILE"

ARGV_LOG="$TMP_ROOT/argv.log"
GH_STUB="$TMP_ROOT/gh-stub.sh"
cat >"$GH_STUB" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$ARGV_LOG"
previous=""
for arg in "$@"; do
    [ "$previous" != "--body" ] || printf '%s\n' "$arg" > "${ARGV_LOG}.body"
    previous="$arg"
done
case "$* " in
    *"pr list"*"--state open"*)
        if [ -n "${STUB_FIND_OPEN_STDERR:-}" ]; then
            echo "$STUB_FIND_OPEN_STDERR" >&2
        fi
        if [ -n "${STUB_OPEN_PR:-}" ]; then
            printf '%s\n' "$STUB_OPEN_PR"
        fi
        ;;
    *"pr create"*)
        [ -z "${STUB_CREATE_FAIL:-}" ] || { echo "stub: create refused" >&2; exit 1; }
        if [ -n "${STUB_CREATE_STDERR:-}" ]; then
            echo "$STUB_CREATE_STDERR" >&2
        fi
        echo "https://github.com/owner/repo/pull/9"
        # real `gh pr create` on a repo with CodeRabbit armed is followed by
        # the seam's own CR-trigger confirmation line on stdout
        # — reproduce that here, not just the bare URL.
        echo "posted @coderabbitai review on PR #9 (owner/repo) for head $HEAD_SHA_STUB"
        [ -z "${STUB_CREATE_LONG:-}" ] || awk 'BEGIN { for (i = 0; i < 4000; i++) print "more output after the URL, longer in all than a pipe holds" }'
        ;;
    *"api --hostname github.com repos/owner/repo/pulls/"*)
        [ -z "${STUB_PARK_VIEW_FAIL:-}" ] || exit 1
        park_head="${STUB_PARK_HEAD:-$HEAD_SHA_STUB}"
        park_base="${STUB_PARK_BASE_SHA:-$(git rev-parse origin/main)}"
        park_repo="${STUB_PARK_BASE_REPO:-owner/repo}"
        park_head_repo="${STUB_PARK_HEAD_REPO:-owner/repo}"
        if [ "$(grep -c 'api --hostname github.com repos/owner/repo/pulls/' "$ARGV_LOG")" -gt 1 ]; then
            [ -z "${STUB_PARK_POST_VIEW_FAIL:-}" ] || exit 1
            park_head="${STUB_PARK_POST_HEAD:-$park_head}"
            park_repo="${STUB_PARK_POST_BASE_REPO:-$park_repo}"
        elif [ -n "${STUB_PARK_ADVANCE_BASE:-}" ]; then
            git -C "$STUB_PARK_ADVANCE_BASE" update-ref refs/heads/main "$HEAD_SHA_STUB" || exit 1
        fi
        printf '{"id":"%s","state":"%s","head":"%s","base":"main","base_sha":"%s","base_repo":"%s","head_repo":"%s"}\n' "${STUB_PARK_ID:-9}" "${STUB_PARK_STATE:-OPEN}" "$park_head" "$park_base" "$park_repo" "$park_head_repo"
        ;;
    *"pr view"*"--json number,headRefOid,baseRefName,title,state"*)
        printf '{"id":"9","state":"OPEN","head":"%s","base":"main"}\n' "$HEAD_SHA_STUB"
        ;;
    *"pr view"*)   printf '%s\n' "${STUB_PR_TITLE:-feat(lanes): [ACME-3031] existing title}" ;;
    *"pr edit"*)   exit 0 ;;
    *"repo view"*) echo "${STUB_REPO_NWO:-owner/repo}" ;;
    *) echo "stub: unhandled gh args: $*" >&2; exit 99 ;;
esac
STUB
chmod +x "$GH_STUB"

LEDGER="$REPO/.git/cr-critic-scores.jsonl"
LEDGER_ROWS=""
reset_ledger() { LEDGER_ROWS=""; printf '' > "$LEDGER"; }
stamp_review() {
    LEDGER_ROWS="${LEDGER_ROWS}$(printf '{"kind":"avail","ts":"2026-10-25T00:00:00Z","branch":"feat/acme-3031-x","head":"%s","model":"codex","status":"%s","artifact":"diff","perspective":"off"}' \
        "$1" "${2:-ok}")"$'\n'
    printf '%s' "$LEDGER_ROWS" > "$LEDGER"
}

run_sut() {
    if [ "${REVIEW_ROW:-1}" != 0 ]; then stamp_review "$(git -C "$REPO" rev-parse HEAD)"; fi
    (
        cd "$REPO" || exit 99
        FORGE=github CR_APP=0 GH_CMD="$GH_STUB" ARGV_LOG="$ARGV_LOG" \
            HEAD_SHA_STUB="$HEAD_SHA" JIRA_PROJECT_KEY=ACME \
            bash "$SUT" "$@"
    )
}

# shellcheck disable=SC2016 # Backticks in Markdown fixtures are literal data.
cert_rows() {
    local original=$1 candidate=$2 fake="$TMP_ROOT/fake-himmel" seen="$TMP_ROOT/verify-body.path" rc
    mkdir -p "$fake/scripts/cr"
    cat > "$fake/scripts/cr/pr-check-prepublish.sh" <<'FAKE'
#!/usr/bin/env bash
verify() {
    while [ $# -gt 0 ]; do
        case "$1" in
            --title-file) shift 2 ;;
            --body-file) printf '%s\n' "$2" > "$SEEN_BODY_PATH"; shift 2 ;;
            *) shift ;;
        esac
    done
}
case "$1" in active) exit 0 ;; verify) shift; verify "$@" ;; esac
FAKE
    printf '%s## Summary\nWith `bash scripts/check.sh`, ACME-3031 checks 42 rows in scripts/check.sh.\n\n## Ticket coverage\n- the ask: done\n' "$SUMMARY" > "$candidate"
    : > "$seen"
    HIMMEL_REPO="$fake" SEEN_BODY_PATH="$seen" run_sut "$TITLE_FILE" "$original" --humanized-body "$candidate" >/dev/null 2>&1; rc=$?
    assert_eq "certified humanized PR publishes" 0 "$rc"
    assert_eq "the humanized body file is the one certified" "$candidate" "$(cat "$seen")"
    : > "$seen"
    HIMMEL_REPO="$fake" SEEN_BODY_PATH="$seen" run_sut "$TITLE_FILE" "$original" >/dev/null 2>&1; rc=$?
    assert_eq "the original body file is certified without a rewrite" "$original" "$(cat "$seen")"
}

# shellcheck disable=SC2016 # Backticks in Markdown fixtures are literal data.
cert_choice_rows() {
    local original=$1 candidate=$2 fake="$TMP_ROOT/fake-himmel-choice" rc body_text
    mkdir -p "$fake/scripts/cr"
    cat > "$fake/scripts/cr/pr-check-prepublish.sh" <<'FAKE'
#!/usr/bin/env bash
verify() {
    while [ $# -gt 0 ]; do
        case "$1" in
            --title-file) shift 2 ;;
            --body-file) [ "$2" = "$CERT_BODY" ] || exit 1; shift 2 ;;
            *) shift ;;
        esac
    done
}
case "$1" in active) exit 0 ;; verify) shift; verify "$@" ;; esac
FAKE
    rm -f "${ARGV_LOG}.body"
    HIMMEL_REPO="$fake" CERT_BODY="$original" run_sut "$TITLE_FILE" "$original" --humanized-body "$candidate" >/dev/null 2>"$TMP_ROOT/choice.err"; rc=$?
    assert_eq "cert on the original publishes despite --humanized-body" 0 "$rc"
    body_text=$(cat "${ARGV_LOG}.body" 2>/dev/null)
    contains "falls back to the certified original body" "$body_text" 'ACME-3031 checks 42 rows in scripts/check.sh with'
    not_contains "uncertified humanized text is never published" "$body_text" 'With `bash scripts/check.sh`'
    contains "fallback warns on stderr" "$(cat "$TMP_ROOT/choice.err")" 'falling back to certified original body'
    rm -f "${ARGV_LOG}.body"
    HIMMEL_REPO="$fake" CERT_BODY="$candidate" run_sut "$TITLE_FILE" "$original" --humanized-body "$candidate" >/dev/null 2>&1; rc=$?
    assert_eq "cert on the humanized body publishes" 0 "$rc"
    contains "publishes the certified humanized body" "$(cat "${ARGV_LOG}.body" 2>/dev/null)" 'With `bash scripts/check.sh`'
    rm -f "${ARGV_LOG}.body"
    HIMMEL_REPO="$fake" CERT_BODY="$TMP_ROOT/neither.md" run_sut "$TITLE_FILE" "$original" --humanized-body "$candidate" >/dev/null 2>&1; rc=$?
    assert_eq "no matching cert refuses" 1 "$rc"
    assert_eq "refusal publishes nothing" "" "$(cat "${ARGV_LOG}.body" 2>/dev/null)"
}

# shellcheck disable=SC2016 # Backticks in Markdown fixtures are literal data.
humanizer_rows() {
    local original="$TMP_ROOT/original.md" candidate="$TMP_ROOT/candidate.md" output rc body_text
    printf '%s## Summary\nACME-3031 checks 42 rows in scripts/check.sh with `bash scripts/check.sh`.\n\n## Ticket coverage\n- the ask: done\n' "$SUMMARY" > "$original"
    printf '%s## Summary\nWith `bash scripts/check.sh`, ACME-3031 checks 42 rows in scripts/check.sh.\n\n## Ticket coverage\n- the ask: done\n' "$SUMMARY" > "$candidate"
    output=$(run_sut "$TITLE_FILE" "$original" --humanized-body "$candidate" 2>"$TMP_ROOT/humanizer.err"); rc=$?
    assert_eq "faithful PR rewrite publishes" 0 "$rc"
    body_text=$(cat "${ARGV_LOG}.body" 2>/dev/null)
    contains "published body uses faithful rewrite" "$body_text" 'With `bash scripts/check.sh`'
    for pair in 'ACME-3031 ACME-3032' '42 43' 'scripts/check.sh scripts/other.sh'; do
        sed "s|${pair% *}|${pair#* }|g" "$original" > "$candidate"
        output=$(run_sut "$TITLE_FILE" "$original" --humanized-body "$candidate" 2>"$TMP_ROOT/humanizer.err"); rc=$?
        assert_eq "changed ${pair% *} falls back without blocking PR" 0 "$rc"
        body_text=$(cat "${ARGV_LOG}.body" 2>/dev/null)
        contains "fallback publishes original ${pair% *}" "$body_text" 'ACME-3031 checks 42 rows in scripts/check.sh'
    done
    cert_rows "$original" "$candidate"
    cert_choice_rows "$original" "$candidate"
    output=$(run_sut "$TITLE_FILE" "$original" --humanized-body "$TMP_ROOT/missing.md" 2>"$TMP_ROOT/humanizer.err"); rc=$?
    assert_eq "missing PR candidate never blocks" 0 "$rc"
    output=$(run_sut "$TITLE_FILE" "$original" 2>"$TMP_ROOT/humanizer.err"); rc=$?
    assert_eq "skipping PR rewrite never blocks" 0 "$rc"
    contains "skip keeps one-line publication result" "$output" 'PR 9 https://github.com/owner/repo/pull/9 '
    contains "PR helper offers deterministic pass on stderr" "$(cat "$TMP_ROOT/humanizer.err")" deterministic
    not_contains "PR helper does not offer a model rewrite" "$(cat "$TMP_ROOT/humanizer.err")" /humanizer
}
humanizer_rows
if [ "${1:-}" = --humanizer-only ]; then
    echo "test summary: $PASS passed, $FAIL failed"
    [ "$FAIL" -eq 0 ]; exit $?
fi

echo "TEST: create path (no existing PR)"
: > "$ARGV_LOG"
unset STUB_OPEN_PR 2>/dev/null || true
git --git-dir="$BARE" update-ref -d refs/heads/feat/acme-3031-x || exit 1
drift_err=$(run_sut "$TITLE_FILE" "$BODY_FILE" 2>&1 >/dev/null); drift_rc=$?
assert_eq "a deleted remote head is refused despite an unchanged upstream cache" 1 "$drift_rc"
contains "the refusal names the live origin check" "$drift_err" 'Cannot confirm origin'
not_contains "a missing published branch never reaches forge create" "$(cat "$ARGV_LOG")" 'pr create'
git --git-dir="$BARE" update-ref refs/heads/feat/acme-3031-x "$HEAD_SHA" || exit 1
: > "$ARGV_LOG"
out_a=$(run_sut "$TITLE_FILE" "$BODY_FILE"); rc_a=$?
assert_eq "create path exits 0" "0" "$rc_a"
assert_eq "create path prints exactly the success line" \
    "PR 9 https://github.com/owner/repo/pull/9 $HEAD_SHA" "$out_a"
argv_a=$(cat "$ARGV_LOG")
contains "argv contains pr create" "$argv_a" "pr create"
contains "argv contains --base main" "$argv_a" "--base main"
contains "argv contains --title with the title text" "$argv_a" "--title feat(lanes): [ACME-3031]"
contains "the body text reaches gh as the --body value" "$argv_a" "$BODY_MARKER"
assert_eq "the published body has one burn footer across both spellings" "1" \
    "$(grep -Ec '^(leg|worker)-burn:' "${ARGV_LOG}.body")"
contains "the published body uses the current burn footer" "$(cat "${ARGV_LOG}.body")" "worker-burn:"
not_contains "no pr edit is called on the create path" "$argv_a" "pr edit"

err_red=$(run_sut "$TITLE_FILE" "$BODY_FILE" 2>&1 >/dev/null); rc_red=$?
assert_eq "missing RED-GREEN evidence is advisory" 0 "$rc_red"
contains "missing RED-GREEN evidence warns for a code diff" "$err_red" "PR body has no RED-then-GREEN line"
RED_GREEN_BODY="$TMP_ROOT/red-green-body.txt"
{ printf '%sRED -> GREEN: a test failed before the change and passed after it\n\n## Ticket coverage\n- the ask: done\n\n' "$SUMMARY"; awk 'BEGIN { for (i=0; i<1400; i++) print "Additional verification details appear below the evidence summary." }'; } > "$RED_GREEN_BODY"
err_green=$(run_sut "$TITLE_FILE" "$RED_GREEN_BODY" 2>&1 >/dev/null); rc_green=$?
assert_eq "RED-GREEN evidence in a long body does not refuse publication" 0 "$rc_green"
not_contains "RED-GREEN evidence in a long body avoids a false warning" "$err_green" "PR body has no RED-then-GREEN line"

# The utility's OWN invocation (what a worker's Bash tool call actually contains)
# is exactly two file paths — never the body text.
inv_args=("$TITLE_FILE" "$BODY_FILE")
assert_eq "the utility invocation is exactly two args" "2" "${#inv_args[@]}"
invocation_line="bash $SUT $TITLE_FILE $BODY_FILE"
not_contains "the utility invocation line carries no body text" "$invocation_line" "$BODY_MARKER"

echo "TEST: create path prints row.sh ready hint on stderr while keeping stdout unchanged"
: > "$ARGV_LOG"
unset STUB_OPEN_PR 2>/dev/null || true
out_rr=$(run_sut "$TITLE_FILE" "$BODY_FILE" 2>"$TMP_ROOT/rr.err"); rc_rr=$?
err_rr=$(cat "$TMP_ROOT/rr.err")
assert_eq "row-ready hint: create exits 0" "0" "$rc_rr"
assert_eq "row-ready hint: stdout is byte-for-byte unchanged" \
    "PR 9 https://github.com/owner/repo/pull/9 $HEAD_SHA" "$out_rr"
contains "row-ready hint: stderr names row.sh ready 9" "$err_rr" "row.sh ready 9"
contains "row-ready hint: stderr names exit 9 fallback" "$err_rr" "at exit 9 send READY as a message"

echo "TEST: update path (existing open PR)"
: > "$ARGV_LOG"
out_b=$(STUB_OPEN_PR=42 run_sut "$TITLE_FILE" "$BODY_FILE"); rc_b=$?
assert_eq "update path exits 0" "0" "$rc_b"
assert_eq "update path prints exactly the success line" \
    "PR 42 https://github.com/owner/repo/pull/42 $HEAD_SHA" "$out_b"
argv_b=$(cat "$ARGV_LOG")
contains "argv contains pr edit 42" "$argv_b" "pr edit 42"
contains "the body text reaches gh as the --body value on update too" "$argv_b" "$BODY_MARKER"
not_contains "no pr create is called on the update path" "$argv_b" "pr create"

echo "TEST: update path takes the first of a long list of open PRs"
: > "$ARGV_LOG"
out_many=$(STUB_OPEN_PR=$(awk 'BEGIN { print 42; for (i = 0; i < 12500; i++) print 1000000 + i }') run_sut "$TITLE_FILE" "$BODY_FILE"); rc_many=$?
assert_eq "long list of open PRs exits 0" "0" "$rc_many"
assert_eq "long list of open PRs prints exactly the success line of the first" \
    "PR 42 https://github.com/owner/repo/pull/42 $HEAD_SHA" "$out_many"

echo "TEST: refuses on main"
git -C "$REPO" checkout -q main
err_c=$(run_sut "$TITLE_FILE" "$BODY_FILE" 2>&1 >/dev/null); rc_c=$?
if [ "$rc_c" -ne 0 ]; then pass "refuses on main (rc!=0)"; else fail "refuses on main (rc!=0)" "got rc=$rc_c"; fi
contains "refusal on main names main" "$err_c" "main"
git -C "$REPO" checkout -q feat/acme-3031-x

echo "TEST: refuses when the branch has no upstream"
git -C "$REPO" checkout -q -b feat/acme-3031-no-upstream
err_d=$(run_sut "$TITLE_FILE" "$BODY_FILE" 2>&1 >/dev/null); rc_d=$?
if [ "$rc_d" -ne 0 ]; then pass "refuses with no upstream (rc!=0)"; else fail "refuses with no upstream (rc!=0)" "got rc=$rc_d"; fi
contains "refusal names upstream" "$err_d" "has no upstream"
git -C "$REPO" checkout -q feat/acme-3031-x
git -C "$REPO" branch -q -D feat/acme-3031-no-upstream

echo "TEST: refuses an empty body file"
EMPTY_BODY="$TMP_ROOT/empty-body.txt"
: > "$EMPTY_BODY"
err_e=$(run_sut "$TITLE_FILE" "$EMPTY_BODY" 2>&1 >/dev/null); rc_e=$?
if [ "$rc_e" -ne 0 ]; then pass "refuses an empty body file (rc!=0)"; else fail "refuses an empty body file (rc!=0)" "got rc=$rc_e"; fi
contains "refusal names the empty body" "$err_e" "empty"

echo "TEST: PR body contract is checked before the forge is reached"
: > "$ARGV_LOG"
unset STUB_OPEN_PR 2>/dev/null || true
PARTIAL_DOC="$TMP_ROOT/partial-brief.md"
printf '# brief\n> **Completes ticket:** no\n\n## Results\n' > "$PARTIAL_DOC"
CB_NONE="$TMP_ROOT/cb-none.txt"
printf '%s## Summary\n\nbody\n' "$SUMMARY" > "$CB_NONE"
err_cb1=$(run_sut "$TITLE_FILE" "$CB_NONE" 2>&1 >/dev/null); rc_cb1=$?
assert_eq "a body with no coverage list lines is refused" "1" "$rc_cb1"
contains "the refusal names the coverage syntax" "$err_cb1" "## Ticket coverage"
not_contains "the refused body never reaches gh" "$(cat "$ARGV_LOG")" "pr create"
CB_PARTIAL="$TMP_ROOT/cb-partial.txt"
printf '%s## Summary\n\nbody\n\n## Ticket coverage\n- slice one: done\n' "$SUMMARY" > "$CB_PARTIAL"
err_cb2=$(HIMMEL_WORKER_SESSION_DOC="$PARTIAL_DOC" run_sut "$TITLE_FILE" "$CB_PARTIAL" 2>&1 >/dev/null); rc_cb2=$?
assert_eq "a partial body with no remainder is refused" "1" "$rc_cb2"
contains "the partial refusal names the Remaining syntax" "$err_cb2" "Remaining:"
CB_HANDED="$TMP_ROOT/cb-handed.txt"
printf '%s## Summary\n\nbody\n\n## Ticket coverage\n- slice two: deferred -> ACME-9\n' "$SUMMARY" > "$CB_HANDED" || fail "write the hand-off fixture"
err_cb3=$(HIMMEL_WORKER_SESSION_DOC="$PARTIAL_DOC" run_sut "$TITLE_FILE" "$CB_HANDED" 2>&1 >/dev/null); rc_cb3=$?
assert_eq "a partial body whose every ask is handed off is refused" "1" "$rc_cb3"
contains "the hand-off refusal names the hand-off" "$err_cb3" "deferred to another ticket"
CB_REMAIN="$TMP_ROOT/cb-remain.txt"
printf '%s## Summary\n\nbody\n\n## Ticket coverage\n- slice one: done\n\nRemaining: slice two\n' "$SUMMARY" > "$CB_REMAIN"
HIMMEL_WORKER_SESSION_DOC="$PARTIAL_DOC" run_sut "$TITLE_FILE" "$CB_REMAIN" >/dev/null 2>&1; rc_cb4=$?
assert_eq "a valid partial body with Remaining: is accepted" "0" "$rc_cb4"
: > "$ARGV_LOG"
err_cb7=$(HIMMEL_WORKER_SESSION_DOC="$TMP_ROOT/no-such-brief.md" run_sut "$TITLE_FILE" "$BODY_FILE" 2>&1 >/dev/null); rc_cb7=$?
assert_eq "an unreadable session brief refuses publication" "1" "$rc_cb7"
contains "the refusal names the session brief" "$err_cb7" "cannot read the session brief"
not_contains "the refused brief never reaches gh create" "$(cat "$ARGV_LOG")" "pr create"
err_cb8=$(HIMMEL_WORKER_SESSION_DOC="$TMP_ROOT" run_sut "$TITLE_FILE" "$BODY_FILE" 2>&1 >/dev/null); rc_cb8=$?
assert_eq "a directory as the session brief refuses publication" "1" "$rc_cb8"
contains "the directory refusal names the session brief" "$err_cb8" "cannot read the session brief"
err_cb9=$(WORKER_SESSION_DOC="$PARTIAL_DOC" run_sut "$TITLE_FILE" "$CB_PARTIAL" 2>&1 >/dev/null); rc_cb9=$?
assert_eq "the launcher's WORKER_SESSION_DOC alone triggers the partial refusal" "1" "$rc_cb9"
contains "the WORKER_SESSION_DOC refusal names the remainder" "$err_cb9" "Remaining:"
err_cb10=$(HIMMEL_HOLD_DOC="$PARTIAL_DOC" run_sut "$TITLE_FILE" "$CB_PARTIAL" 2>&1 >/dev/null); rc_cb10=$?
assert_eq "the launcher's HIMMEL_HOLD_DOC alone triggers the partial refusal" "1" "$rc_cb10"
contains "the HIMMEL_HOLD_DOC refusal names the remainder" "$err_cb10" "Remaining:"
CB_BODY_NO="$TMP_ROOT/cb-body-no.txt"
printf '%s## Summary\n\nbody\n\n## Ticket coverage\n- slice one: done\n\ncompletes-ticket: no\n' "$SUMMARY" > "$CB_BODY_NO" || fail "write the body-partial fixture"
err_cb11=$(run_sut "$TITLE_FILE" "$CB_BODY_NO" 2>&1 >/dev/null); rc_cb11=$?
assert_eq "a doc-less worker's completes-ticket: no in the body triggers the partial refusal" "1" "$rc_cb11"
contains "the body-declared partial refusal names the remainder" "$err_cb11" "Remaining:"
CB_BODY_NO_OK="$TMP_ROOT/cb-body-no-ok.txt"
printf '%s## Summary\n\nbody\n\n## Ticket coverage\n- slice one: done\n\ncompletes-ticket: no\n\nRemaining: slice two\n' "$SUMMARY" > "$CB_BODY_NO_OK" || fail "write the body-partial remainder fixture"
run_sut "$TITLE_FILE" "$CB_BODY_NO_OK" >/dev/null 2>&1; rc_cb12=$?
assert_eq "a body-declared partial with Remaining: is accepted" "0" "$rc_cb12"
CB_BODY_FENCED="$TMP_ROOT/cb-body-fenced.txt"
# shellcheck disable=SC2016 # Backticks in Markdown fixtures are literal data.
printf '%s## Summary\n\nbody\n\n## Ticket coverage\n- slice one: done\n\n```\ncompletes-ticket: no\n```\n' "$SUMMARY" > "$CB_BODY_FENCED" || fail "write the fenced fixture"
run_sut "$TITLE_FILE" "$CB_BODY_FENCED" >/dev/null 2>&1; rc_cb13=$?
assert_eq "completes-ticket: no inside a fenced block is ignored" "0" "$rc_cb13"
: > "$ARGV_LOG"
HIMMEL_WORKER_SESSION_DOC="$PARTIAL_DOC" run_sut "$TITLE_FILE" "$BODY_FILE" >/dev/null 2>&1; rc_cb5=$?
assert_eq "a complete-body with no remainder is refused when the brief says partial" "1" "$rc_cb5"
run_sut "$TITLE_FILE" "$BODY_FILE" >/dev/null 2>&1; rc_cb6=$?
assert_eq "a valid complete body is accepted" "0" "$rc_cb6"

echo "TEST: a body with no user summary is refused before the forge is reached"
CB_NOSUM="$TMP_ROOT/cb-nosum.txt"
printf '## Ticket coverage\n- the ask: done\n' > "$CB_NOSUM"
: > "$ARGV_LOG"
unset STUB_OPEN_PR 2>/dev/null || true
err_us1=$(run_sut "$TITLE_FILE" "$CB_NOSUM" 2>&1 >/dev/null); rc_us1=$?
assert_eq "an open with no user summary exits 1" "1" "$rc_us1"
contains "the open refusal carries the script prefix" "$err_us1" "ERR worker-pr-open:"
contains "the open refusal carries the reason" "$err_us1" "user-summary: no '## User summary' section"
contains "the open refusal prints the template" "$err_us1" "## User summary"
not_contains "the refused open never reaches pr create" "$(cat "$ARGV_LOG")" "pr create"
not_contains "the refused open never reaches pr edit" "$(cat "$ARGV_LOG")" "pr edit"
: > "$ARGV_LOG"
err_us2=$(STUB_OPEN_PR=42 run_sut "$TITLE_FILE" "$CB_NOSUM" 2>&1 >/dev/null); rc_us2=$?
assert_eq "an update with no user summary exits 1" "1" "$rc_us2"
contains "the update refusal carries the reason" "$err_us2" "user-summary: no '## User summary' section"
not_contains "the refused update never reaches pr edit" "$(cat "$ARGV_LOG")" "pr edit"
not_contains "the refused update never reaches pr create" "$(cat "$ARGV_LOG")" "pr create"

echo "TEST: a missing user-summary helper refuses the open"
NO_HELPER="$TMP_ROOT/no-helper"
mkdir -p "$NO_HELPER/scripts/hooks"
cp -R "$HERE" "$NO_HELPER/scripts/lanes"
cp -R "$HERE/../lib" "$NO_HELPER/scripts/lib"
cp "$HERE/../hooks/check-commit-msg.sh" "$NO_HELPER/scripts/hooks/"
rm -f "$NO_HELPER/scripts/lib/pr_user_summary.py"
: > "$ARGV_LOG"
err_us3=$(SUT="$NO_HELPER/scripts/lanes/worker-pr-open.sh" run_sut "$TITLE_FILE" "$BODY_FILE" 2>&1 >/dev/null); rc_us3=$?
assert_eq "an open without the helper exits 1" "1" "$rc_us3"
contains "the missing-helper refusal names the check" "$err_us3" "cannot run the user-summary check"
not_contains "the missing-helper open never reaches pr create" "$(cat "$ARGV_LOG")" "pr create"

echo "TEST: create path survives a stderr warning during create"
: > "$ARGV_LOG"
unset STUB_OPEN_PR 2>/dev/null || true
export STUB_CREATE_STDERR="warn: transient network/blip, retrying"
out_f=$(run_sut "$TITLE_FILE" "$BODY_FILE"); rc_f=$?
unset STUB_CREATE_STDERR
assert_eq "stderr-warning create path exits 0" "0" "$rc_f"
assert_eq "stderr-warning create path prints exactly the success line" \
    "PR 9 https://github.com/owner/repo/pull/9 $HEAD_SHA" "$out_f"

echo "TEST: create path survives long output after the URL"
: > "$ARGV_LOG"
out_long=$(STUB_CREATE_LONG=1 run_sut "$TITLE_FILE" "$BODY_FILE"); rc_long=$?
assert_eq "long create output exits 0" "0" "$rc_long"
assert_eq "long create output prints exactly the success line" \
    "PR 9 https://github.com/owner/repo/pull/9 $HEAD_SHA" "$out_long"

echo "TEST: refuses when local HEAD is unpushed relative to upstream"
echo change2 > "$REPO/f"; git -C "$REPO" add f; git -C "$REPO" commit -qm change2
err_g=$(run_sut "$TITLE_FILE" "$BODY_FILE" 2>&1 >/dev/null); rc_g=$?
if [ "$rc_g" -ne 0 ]; then pass "refuses when HEAD unpushed (rc!=0)"; else fail "refuses when HEAD unpushed (rc!=0)" "got rc=$rc_g"; fi
contains "refusal names push" "$err_g" "push"
git -C "$REPO" push -q origin feat/acme-3031-x

echo "TEST: find-open lookup survives a stderr warning on success (no open PR)"
: > "$ARGV_LOG"
unset STUB_OPEN_PR 2>/dev/null || true
export STUB_FIND_OPEN_STDERR="warn: rate limit at 4999/5000"
out_h=$(run_sut "$TITLE_FILE" "$BODY_FILE"); rc_h=$?
unset STUB_FIND_OPEN_STDERR
assert_eq "find-open-stderr path exits 0" "0" "$rc_h"
head_sha_h=$(git -C "$REPO" rev-parse HEAD)
assert_eq "find-open-stderr path prints exactly the success line (creates, not a bogus update)" \
    "PR 9 https://github.com/owner/repo/pull/9 $head_sha_h" "$out_h"
argv_h=$(cat "$ARGV_LOG")
contains "find-open-stderr path still creates (stderr warning did not fake an existing PR)" "$argv_h" "pr create"
not_contains "find-open-stderr path never edits" "$argv_h" "pr edit"

echo "TEST: PR body gets a worker-burn: line even when the caller supplied none"
: > "$ARGV_LOG"
unset STUB_OPEN_PR 2>/dev/null || true
NO_BURN_BODY="$TMP_ROOT/no-burn-body.txt"
printf '%s## Summary\n\n%s\n\n## Ticket coverage\n- the ask: done\n' "$SUMMARY" "$BODY_MARKER" > "$NO_BURN_BODY"
(
    cd "$REPO" || exit 99
    unset CLAUDE_CODE_SESSION_ID CLAUDE_PID
    FORGE=github CR_APP=0 GH_CMD="$GH_STUB" ARGV_LOG="$ARGV_LOG" \
        HEAD_SHA_STUB="$HEAD_SHA" JIRA_PROJECT_KEY=ACME \
        bash "$SUT" "$TITLE_FILE" "$NO_BURN_BODY"
) >/dev/null; rc_i=$?
assert_eq "worker-burn-insertion path exits 0" "0" "$rc_i"
argv_i=$(cat "$ARGV_LOG")
contains "gh receives a worker-burn: line though the body file had none" "$argv_i" "worker-burn:"

echo "TEST: an unresolvable worker-burn session falls back to 'unavailable', never fails the open"
: > "$ARGV_LOG"
unset STUB_OPEN_PR 2>/dev/null || true
(
    cd "$REPO" || exit 99
    unset CLAUDE_CODE_SESSION_ID CLAUDE_PID
    FORGE=github CR_APP=0 GH_CMD="$GH_STUB" ARGV_LOG="$ARGV_LOG" \
        HEAD_SHA_STUB="$HEAD_SHA" JIRA_PROJECT_KEY=ACME \
        bash "$SUT" "$TITLE_FILE" "$NO_BURN_BODY"
) >/dev/null; rc_j=$?
assert_eq "unavailable-fallback path still exits 0" "0" "$rc_j"
argv_j=$(cat "$ARGV_LOG")
contains "gh receives the unavailable-fallback worker-burn line" "$argv_j" "worker-burn: unavailable ("

echo "TEST: a resolvable-but-broken transcript falls back to a generic reason, never the local path"
: > "$ARGV_LOG"
unset STUB_OPEN_PR 2>/dev/null || true
FAKE_CLAUDE_HOME="$TMP_ROOT/fake-claude-home"
FAKE_SID="00000000-0000-0000-0000-000000000000"
mkdir -p "$FAKE_CLAUDE_HOME/projects/-fake-project"
printf 'not valid jsonl\n' > "$FAKE_CLAUDE_HOME/projects/-fake-project/$FAKE_SID.jsonl"
(
    cd "$REPO" || exit 99
    unset CLAUDE_PID
    CLAUDE_CODE_SESSION_ID="$FAKE_SID" CLAUDE_CONFIG_DIR="$FAKE_CLAUDE_HOME" \
        FORGE=github CR_APP=0 GH_CMD="$GH_STUB" ARGV_LOG="$ARGV_LOG" \
        HEAD_SHA_STUB="$HEAD_SHA" JIRA_PROJECT_KEY=ACME \
        bash "$SUT" "$TITLE_FILE" "$NO_BURN_BODY"
) >/dev/null; rc_k=$?
assert_eq "resolvable-but-broken-transcript path still exits 0" "0" "$rc_k"
argv_k=$(cat "$ARGV_LOG")
contains "gh receives a generic unavailable reason" "$argv_k" "worker-burn: unavailable (worker-burn.sh failed for"
not_contains "gh never receives the fake claude home path" "$argv_k" "$FAKE_CLAUDE_HOME"
not_contains "gh never receives the session ID as a path fragment" "$argv_k" "$FAKE_SID.jsonl"

echo "TEST: refuses a title with no conventional-commit type prefix"
: > "$ARGV_LOG"
unset STUB_OPEN_PR 2>/dev/null || true
BAD_TITLE_FILE="$TMP_ROOT/bad-title.txt"
printf '[ACME-1] foo\n' > "$BAD_TITLE_FILE"
err_l=$(JIRA_PROJECT_KEY=ACME run_sut "$BAD_TITLE_FILE" "$BODY_FILE" 2>&1 >/dev/null); rc_l=$?
if [ "$rc_l" -ne 0 ]; then pass "type-less title refused (rc!=0)"; else fail "type-less title refused (rc!=0)" "got rc=$rc_l"; fi
contains "refusal names the expected shape" "$err_l" "type(scope)"
argv_l=$(cat "$ARGV_LOG")
assert_eq "gh is never invoked when the title gate refuses" "" "$argv_l"

echo "TEST: a conventional title with a ticket still opens the PR"
: > "$ARGV_LOG"
unset STUB_OPEN_PR 2>/dev/null || true
GOOD_TITLE_FILE="$TMP_ROOT/good-title.txt"
printf 'fix(x): [ACME-3031] foo\n' > "$GOOD_TITLE_FILE"
out_m=$(JIRA_PROJECT_KEY=ACME run_sut "$GOOD_TITLE_FILE" "$BODY_FILE"); rc_m=$?
assert_eq "conventional title still opens the PR (rc=0)" "0" "$rc_m" || echo "  (out=$out_m)" >&2
argv_m=$(cat "$ARGV_LOG")
contains "gh receives the conventional title" "$argv_m" "--title fix(x): [ACME-3031] foo"

cp "$HERE/tests/fixtures/leg-burn-sample.jsonl" "$FAKE_CLAUDE_HOME/projects/-fake-project/$FAKE_SID.jsonl"
for supplied_profile in worker-impl design,design-motion '' 'bad profile' 'bad/profile'; do
    : > "$ARGV_LOG"
    (
        cd "$REPO" || exit 99
        unset CLAUDE_PID HIMMEL_WORKER_SESSION_PROFILE
        HIMMEL_WORKER_SESSION_PROFILE="$supplied_profile" CLAUDE_CODE_SESSION_ID="$FAKE_SID" CLAUDE_CONFIG_DIR="$FAKE_CLAUDE_HOME" \
            FORGE=github CR_APP=0 GH_CMD="$GH_STUB" ARGV_LOG="$ARGV_LOG" \
            HEAD_SHA_STUB="$HEAD_SHA" JIRA_PROJECT_KEY=ACME \
            bash "$SUT" "$TITLE_FILE" "$NO_BURN_BODY"
    ) >/dev/null; profile_rc=$?
    assert_eq "profile '$supplied_profile' does not block PR publication" "0" "$profile_rc"
    profile_argv=$(cat "${ARGV_LOG}.body")
    case "$supplied_profile" in
        worker-impl|design,design-motion) expected_profile="$supplied_profile" ;;
        *) expected_profile=unknown ;;
    esac
    profile_line=$(printf '%s\n' "$profile_argv" | grep '^worker-burn:')
    assert_eq "profile '$supplied_profile' is the final PR-body field" \
        "worker-burn: calls=4 avg-ctx=963 first-turn=1.2k compactions=2 cost-eq=1.6k unknown-model-calls=4 profile=$expected_profile" "$profile_line"
done
not_contains "unavailable fallback remains profile-less" "$argv_k" "profile="

printf '%s\n' \
    '{"type":"assistant","message":{"id":"k1","model":"claude-opus-5-5-20261001","content":[{"type":"text","text":"x"}],"usage":{"input_tokens":1,"cache_read_input_tokens":1000,"cache_creation_input_tokens":0,"output_tokens":1}}}' \
    '{"type":"assistant","message":{"id":"k2","model":"claude-opus-5-5-20261001","content":[{"type":"text","text":"x"}],"usage":{"input_tokens":1,"cache_read_input_tokens":1000,"cache_creation_input_tokens":0,"output_tokens":1}}}' \
    > "$FAKE_CLAUDE_HOME/projects/-fake-project/$FAKE_SID.jsonl"
: > "$ARGV_LOG"
(
    cd "$REPO" || exit 99
    unset CLAUDE_PID HIMMEL_WORKER_SESSION_PROFILE
    CLAUDE_CODE_SESSION_ID="$FAKE_SID" CLAUDE_CONFIG_DIR="$FAKE_CLAUDE_HOME" \
        FORGE=github CR_APP=0 GH_CMD="$GH_STUB" ARGV_LOG="$ARGV_LOG" \
        HEAD_SHA_STUB="$HEAD_SHA" JIRA_PROJECT_KEY=ACME \
        bash "$SUT" "$TITLE_FILE" "$NO_BURN_BODY"
) >/dev/null
known_line=$(grep '^worker-burn:' "${ARGV_LOG}.body")
contains "known-model transcript: calls= is the call count" "$known_line" "worker-burn: calls=2 "
not_contains "known-model transcript: no unknown-model note" "$known_line" "unknown-model-calls="

echo "TEST: refuses a title whose ticket is not in the branch name"
: > "$ARGV_LOG"
unset STUB_OPEN_PR 2>/dev/null || true
MISMATCH_TITLE="$TMP_ROOT/mismatch-title.txt"
printf 'fix(x): [ACME-1] foo\n' > "$MISMATCH_TITLE"
git -C "$REPO" checkout -q -b fix/acme-2-other
git -C "$REPO" push -q -u origin fix/acme-2-other
err_p=$(run_sut "$MISMATCH_TITLE" "$BODY_FILE" 2>&1 >/dev/null); rc_p=$?
assert_eq "title/branch ticket mismatch refused (rc=1)" "1" "$rc_p"
contains "refusal is an ERR worker-pr-open line" "$err_p" "ERR worker-pr-open:"
contains "refusal names the title key" "$err_p" "ACME-1"
contains "refusal names the branch" "$err_p" "fix/acme-2-other"
assert_eq "gh is never invoked on a branch mismatch" "" "$(cat "$ARGV_LOG")"
git -C "$REPO" checkout -q -b fix/acme-10-other
git -C "$REPO" push -q -u origin fix/acme-10-other
run_sut "$MISMATCH_TITLE" "$BODY_FILE" >/dev/null 2>&1; rc_p2=$?
assert_eq "title on a acme-10 branch refused (rc=1)" "1" "$rc_p2"
git -C "$REPO" checkout -q feat/acme-3031-x

echo "TEST: refuses to edit an open PR whose title cites another ticket"
: > "$ARGV_LOG"
err_q=$(STUB_OPEN_PR=42 STUB_PR_TITLE='fix(y): [ACME-7] someone else' run_sut "$TITLE_FILE" "$BODY_FILE" 2>&1 >/dev/null); rc_q=$?
assert_eq "PR-title ticket mismatch refused (rc=1)" "1" "$rc_q"
contains "refusal names the PR number" "$err_q" "42"
contains "refusal names the PR's key" "$err_q" "ACME-7"
not_contains "the PR is never edited" "$(cat "$ARGV_LOG")" "pr edit"

unset STUB_OPEN_PR 2>/dev/null || true
: > "$JIRA_LOG"
out_n=$(run_sut "$TITLE_FILE" "$BODY_FILE"); rc_n=$?
assert_eq "jira-wired open still exits 0" "0" "$rc_n"
assert_eq "jira-wired open keeps the one-line success contract" \
    "PR 9 https://github.com/owner/repo/pull/9 $(git -C "$REPO" rev-parse HEAD)" "$out_n"
assert_eq "PR open fires a pr-open event for the title's ticket" \
    "ACME-3031 --event pr-open --pr 9 --head $(git -C "$REPO" rev-parse HEAD)" "$(cat "$JIRA_LOG")"
: > "$JIRA_LOG"
WORKER_SESSION_JIRA_STATUS=0 run_sut "$TITLE_FILE" "$BODY_FILE" >/dev/null
assert_eq "WORKER_SESSION_JIRA_STATUS=0 makes no Jira call" "0" "$(wc -c < "$JIRA_LOG" | tr -d ' ')"

echo "TEST: refuses to open a PR for a head with no pr-check record"
: > "$ARGV_LOG"
unset STUB_OPEN_PR 2>/dev/null || true
reset_ledger
head_r=$(git -C "$REPO" rev-parse HEAD)
err_r=$(REVIEW_ROW=0 run_sut "$TITLE_FILE" "$BODY_FILE" 2>&1 >/dev/null); rc_r=$?
assert_eq "unreviewed head refused (rc=1)" "1" "$rc_r"
contains "refusal is an ERR worker-pr-open line" "$err_r" "ERR worker-pr-open:"
contains "refusal names /pr-check" "$err_r" "/pr-check"
contains "refusal names the head" "$err_r" "$head_r"
not_contains "no PR is created for an unreviewed head" "$(cat "$ARGV_LOG")" "pr create"

echo "TEST: a record at another head, or a non-ok record, does not count"
stamp_review "$(git -C "$REPO" rev-parse HEAD~1)"
stamp_review "$head_r" unavailable
REVIEW_ROW=0 run_sut "$TITLE_FILE" "$BODY_FILE" >/dev/null 2>&1; rc_r2=$?
assert_eq "other-head and unavailable rows do not satisfy the gate (rc=1)" "1" "$rc_r2"

echo "TEST: a pr-check record at the head lets the PR open"
: > "$ARGV_LOG"
stamp_review "$head_r"
out_r3=$(REVIEW_ROW=0 run_sut "$TITLE_FILE" "$BODY_FILE"); rc_r3=$?
assert_eq "reviewed head opens (rc=0)" "0" "$rc_r3"
assert_eq "reviewed head prints the success line" \
    "PR 9 https://github.com/owner/repo/pull/9 $head_r" "$out_r3"
contains "reviewed head reaches pr create" "$(cat "$ARGV_LOG")" "pr create"

echo "TEST: a pending cr-pending marker holds the open even with a record at the head"
: > "$ARGV_LOG"
MARKER="$REPO/.git/cr-pending/feat/acme-3031-x"
mkdir -p "$(dirname "$MARKER")"
echo "2026-10-25T00:00:00Z | $head_r" > "$MARKER"
err_m=$(REVIEW_ROW=0 run_sut "$TITLE_FILE" "$BODY_FILE" 2>&1 >/dev/null); rc_m=$?
assert_eq "pending marker refused (rc=1)" "1" "$rc_m"
contains "refusal says /pr-check is pending" "$err_m" "still pending"
not_contains "no PR is created while the marker is held" "$(cat "$ARGV_LOG")" "pr create"
rm -f "$MARKER"
REVIEW_ROW=0 run_sut "$TITLE_FILE" "$BODY_FILE" >/dev/null 2>&1; rc_m2=$?
assert_eq "cleared marker plus record opens (rc=0)" "0" "$rc_m2"

mkdir -p "$TMP_ROOT/active/scripts/cr"
# shellcheck disable=SC2016
printf '%s\n' '[ "$1" = active ]' > "$TMP_ROOT/active/scripts/cr/pr-check-prepublish.sh"
HIMMEL_REPO="$TMP_ROOT/active" run_sut "$TITLE_FILE" "$BODY_FILE" >/dev/null 2>&1; rc_active=$?
assert_eq "active repo requires a certificate" 1 "$rc_active"

echo "TEST: the gate is for opening; an existing PR's body update is not gated"
: > "$ARGV_LOG"
reset_ledger
STUB_OPEN_PR=42 REVIEW_ROW=0 run_sut "$TITLE_FILE" "$BODY_FILE" >/dev/null 2>&1; rc_r4=$?
assert_eq "update path without a record still exits 0" "0" "$rc_r4"
contains "update path edits the PR" "$(cat "$ARGV_LOG")" "pr edit 42"

echo "TEST: in a repo whose opens need a certificate, an update gets the body check the certificate holds"
BR_BODY="$TMP_ROOT/body-rules.txt"
BR_RED='RED → GREEN: the new row failed before the change and passes after it'
BR_REF="$REPO/.git/refs/remotes/origin/main"
BR_MAIN=$(git -C "$REPO" rev-parse refs/remotes/origin/main) || exit 1
BR_BLOB=$(echo certified | git -C "$REPO" hash-object -w --stdin) || exit 1
BR_TREE=$(export GIT_INDEX_FILE="$TMP_ROOT/br-index"
    git -C "$REPO" read-tree "$BR_MAIN" &&
        git -C "$REPO" update-index --add --cacheinfo "100644,$BR_BLOB,scripts/cr/pr-check-prepublish.sh" &&
        git -C "$REPO" write-tree) || exit 1
BR_CERTIFIED=$(git -C "$REPO" commit-tree -p "$BR_MAIN" -m certified "$BR_TREE") || exit 1
git -C "$REPO" update-ref refs/remotes/origin/main "$BR_CERTIFIED" || exit 1
body_update() {
    printf '%s## Ticket coverage\n%s\n\n%s\n' "$SUMMARY" "$1" "$2" > "$BR_BODY" || exit 1
    : > "$ARGV_LOG"
    err_br=$(STUB_OPEN_PR=42 run_sut "$TITLE_FILE" "$BR_BODY" 2>&1 >/dev/null); rc_br=$?
}
body_refused() {
    assert_eq "$1: the update is refused (rc=1)" "1" "$rc_br"
    contains "$1: the refusal names the fault" "$err_br" "$2"
    contains "$1: the refusal lists the rules" "$err_br" "Remaining: is a line of its own"
    not_contains "$1: the PR is not edited" "$(cat "$ARGV_LOG")" "pr edit"
}
body_update '- the ask: done' "$BR_RED"
assert_eq "a sound body: the update succeeds" "0" "$rc_br"
contains "a sound body: the PR is edited" "$(cat "$ARGV_LOG")" "pr edit 42"
body_update $'- the ask: done\n- the other ask' "$BR_RED"
body_refused "no marker" "Invalid Ticket coverage line: - the other ask"
body_update $'- the ask: done\n- Remaining: the live proof' "$BR_RED"
body_refused "bulleted Remaining" "Invalid Ticket coverage line: - Remaining: the live proof"
body_update $'- the ask: done\n- the live proof: owed → chief by 2099-01-01' "$BR_RED"
body_refused "owed in the list" "Invalid Ticket coverage line: - the live proof: owed → chief by 2099-01-01"
body_update '- the ask: done' ''
body_refused "no RED line" "Code changes need nonempty RED -> GREEN proof"
BR_ANCHOR="$HIMMEL_REPO"
for BR_VALUE in "" "$TMP_ROOT"; do
    if [ -n "$BR_VALUE" ]; then export HIMMEL_REPO="$BR_VALUE"; BR_NAME="HIMMEL_REPO without the check"; else unset HIMMEL_REPO; BR_NAME="HIMMEL_REPO unset"; fi
    body_update '- the ask: done' "$BR_RED"
    assert_eq "$BR_NAME, a sound body: the update succeeds" "0" "$rc_br"
    body_update '- the other ask' "$BR_RED"
    body_refused "$BR_NAME, no marker" "Invalid Ticket coverage line: - the other ask"
done
export HIMMEL_REPO="$BR_ANCHOR"
echo broken > "$BR_REF"
body_update '- the ask: done' "$BR_RED"
assert_eq "an unanswered question about the repo refuses the update" "1" "$rc_br"
contains "an unanswered question about the repo: the refusal says so" "$err_br" "cannot tell whether this repo certifies PR bodies (exit 2)"
not_contains "an unanswered question about the repo: the PR is not edited" "$(cat "$ARGV_LOG")" "pr edit"
echo "$BR_MAIN" > "$BR_REF"

echo "TEST: an open on a registered adopter repo needs no /pr-check record; any other repo still does"
: > "$ARGV_LOG"
reset_ledger
PR_FIXTURE_GIT=$(command -v git) || exit 1
export PR_FIXTURE_GIT
export PR_FIXTURE_REMOTE="$BARE"
export PATH="$HERE/../tests/pr-origin-bin:$PATH"
orig_url=$(git -C "$REPO" remote get-url origin)
git -C "$REPO" remote set-url origin https://github.com/yotamleo-org/himmel-voice.git
err_target=$(GH_REPO=someone/else REVIEW_ROW=0 run_sut "$TITLE_FILE" "$BODY_FILE" 2>&1 >/dev/null); rc_target=$?
assert_eq "a foreign inherited repository refuses publication" 1 "$rc_target"
contains "the refusal explains the repository selection" "$err_target" 'GH_REPO/GH_HOST'
not_contains "a foreign target is refused before PR creation" "$(cat "$ARGV_LOG")" 'pr create'

GH_REPO=yotamleo-org/himmel-voice REVIEW_ROW=0 run_sut "$TITLE_FILE" "$BODY_FILE" >/dev/null 2>&1; rc_ad=$?
assert_eq "adopter repo, no record: opens (rc=0)" "0" "$rc_ad"
contains "adopter repo, no record: pr create ran" "$(cat "$ARGV_LOG")" "pr create"
: > "$ARGV_LOG"
echo "2026-10-25T00:00:00Z | $head_r" > "$MARKER"
err_ad=$(REVIEW_ROW=0 run_sut "$TITLE_FILE" "$BODY_FILE" 2>&1 >/dev/null); rc_ad2=$?
assert_eq "adopter repo, pending marker: still refused (rc=1)" "1" "$rc_ad2"
contains "adopter repo, pending marker: says pending" "$err_ad" "still pending"
rm -f "$MARKER"
git -C "$REPO" remote set-url origin https://github.com/yotamleo-org/himmel-voice-evil.git
: > "$ARGV_LOG"
err_ad3=$(REVIEW_ROW=0 run_sut "$TITLE_FILE" "$BODY_FILE" 2>&1 >/dev/null); rc_ad3=$?
assert_eq "lookalike repo name, no record: refused (rc=1)" "1" "$rc_ad3"
contains "lookalike repo name: says no /pr-check record" "$err_ad3" "no /pr-check record"
git -C "$REPO" remote set-url origin https://github.com/yotamleo-org/Himmel.git
err_ad4=$(REVIEW_ROW=0 run_sut "$TITLE_FILE" "$BODY_FILE" 2>&1 >/dev/null); rc_ad4=$?
assert_eq "himmel itself, no record: refused (rc=1)" "1" "$rc_ad4"
contains "himmel itself: says no /pr-check record" "$err_ad4" "no /pr-check record"
git -C "$REPO" remote set-url origin https://evilgithub.com/yotamleo-org/himmel-voice.git
err_ad5=$(REVIEW_ROW=0 run_sut "$TITLE_FILE" "$BODY_FILE" 2>&1 >/dev/null); rc_ad5=$?
assert_eq "lookalike host (evilgithub.com), no record: refused (rc=1)" "1" "$rc_ad5"
contains "lookalike host: says no /pr-check record" "$err_ad5" "no /pr-check record"
git -C "$REPO" remote set-url origin "$orig_url"
not_contains "no PR is created for a refused open" "$(cat "$ARGV_LOG")" "pr create"

echo "TEST: a sync PR on a registered fork is refused in-script (the Bash hook never sees the seam's gh call)"
mkdir -p "$TMP_ROOT/hookbin"
cat > "$TMP_ROOT/hookbin/gh" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  "api repos/Graphify-Labs/graphify --jq .default_branch") echo v8 ;;
  "api repos/yotamleo-org/graphify/compare/Graphify-Labs:v8...mb0 "*) echo 0 ;;
  "api repos/yotamleo-org/graphify/compare/Graphify-Labs:v8..."*) echo "$ITS_OURS" ;;
  "api repos/yotamleo-org/graphify/compare/"*) printf '100\tmb0\n' ;;
  *) exit 1 ;;
esac
STUB
chmod +x "$TMP_ROOT/hookbin/gh"
git -C "$REPO" remote set-url origin https://github.com/yotamleo-org/graphify.git
: > "$ARGV_LOG"
err_fs=$(PATH="$TMP_ROOT/hookbin:$PATH" ITS_OURS=1 REVIEW_ROW=0 run_sut "$TITLE_FILE" "$BODY_FILE" 2>&1 >/dev/null); rc_fs=$?
assert_eq "fork sync PR: refused (rc=1)" "1" "$rc_fs"
contains "fork sync PR: names the resync replacement" "$err_fs" "resync-fork.sh --sync yotamleo-org/graphify"
not_contains "fork sync PR: no PR is created" "$(cat "$ARGV_LOG")" "pr create"
PATH="$TMP_ROOT/hookbin:$PATH" ITS_OURS=60 REVIEW_ROW=0 run_sut "$TITLE_FILE" "$BODY_FILE" >/dev/null 2>&1; rc_fo=$?
assert_eq "fork PR of our own delta: opens (rc=0)" "0" "$rc_fo"
contains "fork PR of our own delta: pr create ran" "$(cat "$ARGV_LOG")" "pr create"
git -C "$REPO" remote set-url origin "$orig_url"

NOTE_LOG="$TMP_ROOT/note.log"
NOTE_STUB="$TMP_ROOT/size-note-stub.sh"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "$NOTE_LOG"\n' > "$NOTE_STUB"
chmod +x "$NOTE_STUB"
export NOTE_LOG SIZE_NOTE_SH="$NOTE_STUB"
size_branch() {
    git -C "$REPO" checkout -q -b "$1" origin/main
    local d="$REPO/sz-$1" i
    mkdir -p "$d"
    for ((i = 1; i <= $2; i++)); do seq "$3" > "$d/f$i"; done
    git -C "$REPO" add "sz-$1"
    git -C "$REPO" commit -qm "size fixture $1"
    git -C "$REPO" push -q -u origin "$1"
}
size_grow() {
    local d="$REPO/sz-grow" i
    mkdir -p "$d"
    for ((i = 1; i <= $1; i++)); do seq "$2" > "$d/f$i"; done
    git -C "$REPO" add sz-grow
    git -C "$REPO" commit -qm "size fixture grow"
    git -C "$REPO" push -q
}
body_sent() { cat "${ARGV_LOG}.body" 2>/dev/null; }  # read-sink-ok: the stub's capture under the test mktemp dir
note_calls() { grep -c . "$NOTE_LOG" 2>/dev/null || true; }

echo "TEST: a branch of 301 changed files opens, with a coderabbit-band real row for the chief"
reset_ledger
size_branch feat/acme-3031-files301 301 1
: > "$ARGV_LOG"; : > "$NOTE_LOG"
err_s1=$(run_sut "$TITLE_FILE" "$BODY_FILE" 2>&1 >/dev/null); rc_s1=$?
assert_eq "301 files: opens (rc=0)" "0" "$rc_s1"
not_contains "301 files: no SIZE-REFUSE" "$err_s1" "SIZE-REFUSE"
contains "301 files: SIZE-WARN names the count" "$err_s1" "SIZE-WARN lines=301 files=301"
contains "301 files: pr create ran" "$(cat "$ARGV_LOG")" "pr create"
contains "301 files: the body carries the real count" "$(body_sent)" "pr-size: files=301 lines=301"
assert_eq "301 files: one real row" "1" "$(note_calls)"
contains "301 files: the row is a real note, band coderabbit, for this branch, trust unknown" "$(cat "$NOTE_LOG")" "note real ACME-3031 nolabel --files 301 --trust unknown --band coderabbit --ref feat/acme-3031-files301 --detail"

echo "TEST: 300 files opens with a hard-band real row"
size_branch feat/acme-3031-files300 300 1
: > "$ARGV_LOG"; : > "$NOTE_LOG"
err_s2=$(run_sut "$TITLE_FILE" "$BODY_FILE" 2>&1 >/dev/null); rc_s2=$?
assert_eq "300 files: opens (rc=0)" "0" "$rc_s2"
not_contains "300 files: no SIZE-REFUSE" "$err_s2" "SIZE-REFUSE"
contains "300 files: warns on the file count" "$err_s2" "SIZE-WARN lines=300 files=300"
contains "300 files: pr create ran" "$(cat "$ARGV_LOG")" "pr create"
contains "300 files: the body carries the real count" "$(body_sent)" "pr-size: files=300 lines=300"
assert_eq "300 files: one real row" "1" "$(note_calls)"
contains "300 files: the row names band hard" "$(cat "$NOTE_LOG")" "--files 300 --trust unknown --band hard --ref feat/acme-3031-files300"

echo "TEST: a PR of 45 real files whose brief projected fewer opens with a hard-band real row"
size_branch feat/acme-3031-files45 45 1
: > "$ARGV_LOG"; : > "$NOTE_LOG"
err_s7=$(run_sut "$TITLE_FILE" "$BODY_FILE" 2>&1 >/dev/null); rc_s7=$?
assert_eq "45 files: opens (rc=0)" "0" "$rc_s7"
contains "45 files: SIZE-WARN" "$err_s7" "SIZE-WARN lines=45 files=45"
contains "45 files: the body carries the real count" "$(body_sent)" "pr-size: files=45 lines=45"
assert_eq "45 files: one real row" "1" "$(note_calls)"
contains "45 files: the row names band hard" "$(cat "$NOTE_LOG")" "--files 45 --trust unknown --band hard --ref feat/acme-3031-files45"

echo "TEST: a PR between the soft and hard bands warns and writes no row"
size_branch feat/acme-3031-files25 25 1
: > "$ARGV_LOG"; : > "$NOTE_LOG"
err_s8=$(run_sut "$TITLE_FILE" "$BODY_FILE" 2>&1 >/dev/null); rc_s8=$?
assert_eq "25 files: opens (rc=0)" "0" "$rc_s8"
contains "25 files: SIZE-WARN" "$err_s8" "SIZE-WARN lines=25 files=25"
contains "25 files: the body carries the real count" "$(body_sent)" "pr-size: files=25 lines=25"
assert_eq "25 files: no real row" "0" "$(note_calls)"

echo "TEST: a PR within the bands opens with its count and nothing else (the control)"
size_branch feat/acme-3031-files10 10 1
: > "$ARGV_LOG"; : > "$NOTE_LOG"
err_s9=$(run_sut "$TITLE_FILE" "$BODY_FILE" 2>&1 >/dev/null); rc_s9=$?
assert_eq "10 files: opens (rc=0)" "0" "$rc_s9"
not_contains "10 files: no SIZE- line" "$err_s9" "SIZE-"
contains "10 files: the body carries the real count" "$(body_sent)" "pr-size: files=10 lines=10"
assert_eq "10 files: no real row" "0" "$(note_calls)"

echo "TEST: a 900-line branch warns and still opens"
size_branch feat/acme-3031-lines900 1 900
: > "$ARGV_LOG"; : > "$NOTE_LOG"
out_s3=$(run_sut "$TITLE_FILE" "$BODY_FILE" 2>"$TMP_ROOT/size.err"); rc_s3=$?
assert_eq "900 lines: opens (rc=0)" "0" "$rc_s3"
contains "900 lines: SIZE-WARN names lines and files" "$(cat "$TMP_ROOT/size.err")" "SIZE-WARN lines=900 files=1"
contains "900 lines: stdout stays the one PR line" "$out_s3" "PR 9 "
contains "900 lines: pr create ran" "$(cat "$ARGV_LOG")" "pr create"
assert_eq "900 lines: no real row (the hard band is 1500 lines)" "0" "$(note_calls)"

echo "TEST: a branch inside the target band prints no size line"
size_branch feat/acme-3031-lines800 1 800
: > "$ARGV_LOG"
err_s4=$(run_sut "$TITLE_FILE" "$BODY_FILE" 2>&1 >/dev/null); rc_s4=$?
assert_eq "800 lines: opens (rc=0)" "0" "$rc_s4"
not_contains "800 lines: no SIZE- line" "$err_s4" "SIZE-"

echo "TEST: a PR create that fails leaves no real row"
git -C "$REPO" checkout -q feat/acme-3031-files45
: > "$ARGV_LOG"; : > "$NOTE_LOG"
STUB_CREATE_FAIL=1 run_sut "$TITLE_FILE" "$BODY_FILE" >/dev/null 2>&1; rc_s13=$?
assert_eq "failed create: the open fails (rc=1)" "1" "$rc_s13"
assert_eq "failed create: no real row was written" "0" "$(note_calls)"

echo "TEST: a real-row write that fails warns and never fails the open"
printf '#!/usr/bin/env bash\nexit 1\n' > "$TMP_ROOT/size-note-fail.sh"; chmod +x "$TMP_ROOT/size-note-fail.sh"
git -C "$REPO" checkout -q feat/acme-3031-files45
: > "$ARGV_LOG"
err_s10=$(SIZE_NOTE_SH="$TMP_ROOT/size-note-fail.sh" run_sut "$TITLE_FILE" "$BODY_FILE" 2>&1 >/dev/null); rc_s10=$?
assert_eq "failed row write: opens (rc=0)" "0" "$rc_s10"
contains "failed row write: one warning" "$err_s10" "WARN worker-pr-open: could not write the SIZE-ESCALATE row"
contains "failed row write: pr create ran" "$(cat "$ARGV_LOG")" "pr create"

echo "TEST: the update path measures too: a PR that grew is re-measured and its pr-size line is replaced in place"
size_branch feat/acme-3031-grow 10 1
: > "$ARGV_LOG"; : > "$NOTE_LOG"
run_sut "$TITLE_FILE" "$BODY_FILE" >/dev/null 2>&1
contains "grow: the open writes files=10" "$(body_sent)" "pr-size: files=10 lines=10"
size_grow 35 1
git -C "$REPO" checkout -q feat/acme-3031-grow
: > "$ARGV_LOG"; : > "$NOTE_LOG"
err_s11=$(STUB_OPEN_PR=9 run_sut "$TITLE_FILE" "$BODY_FILE" 2>&1 >/dev/null); rc_s11=$?
assert_eq "grown to 45 files: the update succeeds (rc=0)" "0" "$rc_s11"
contains "grown to 45 files: SIZE-WARN on the update" "$err_s11" "SIZE-WARN lines=45 files=45"
contains "grown to 45 files: the update path edits the body" "$(cat "$ARGV_LOG")" "pr edit"
contains "grown to 45 files: the body's pr-size line now says files=45" "$(body_sent)" "pr-size: files=45 lines=45"
not_contains "grown to 45 files: no stale files=10 line" "$(body_sent)" "files=10"
assert_eq "grown to 45 files: exactly one pr-size line" "1" "$(body_sent | grep -c '^pr-size:')"
assert_eq "grown to 45 files: one real row, band hard" "1" "$(note_calls)"
contains "grown to 45 files: the row names band hard for this branch" "$(cat "$NOTE_LOG")" "--files 45 --trust unknown --band hard --ref feat/acme-3031-grow"

echo "TEST: the update path with the base not fetched writes pr-size: unmeasured and refuses nothing"
: > "$ARGV_LOG"; : > "$NOTE_LOG"
err_s12=$(STUB_OPEN_PR=9 run_sut "$TITLE_FILE" "$BODY_FILE" --base no-such-base 2>&1 >/dev/null); rc_s12=$?
assert_eq "update, base not fetched: succeeds (rc=0)" "0" "$rc_s12"
contains "update, base not fetched: the body says unmeasured" "$(body_sent)" "pr-size: unmeasured (origin/no-such-base is not fetched)"
assert_eq "update, base not fetched: no real row" "0" "$(note_calls)"
not_contains "update, base not fetched: no refusal" "$err_s12" "ERR worker-pr-open: could not measure"

echo "TEST: a diff that cannot be measured is refused on the open, never read as zero files"
git -C "$REPO" checkout -q --orphan feat/acme-3031-nomergebase
git -C "$REPO" rm -rfq --cached . >/dev/null
echo orphan > "$REPO/orphan-file"
git -C "$REPO" add orphan-file
git -C "$REPO" commit -qm "no merge base with origin/main"
git -C "$REPO" push -q -u origin feat/acme-3031-nomergebase
: > "$ARGV_LOG"; : > "$NOTE_LOG"
err_s5=$(run_sut "$TITLE_FILE" "$BODY_FILE" 2>&1 >/dev/null); rc_s5=$?
assert_eq "no merge base: refused (rc=1)" "1" "$rc_s5"
contains "no merge base: says the size could not be measured" "$err_s5" "could not measure"
not_contains "no merge base: no pr create call" "$(cat "$ARGV_LOG")" "pr create"
assert_eq "no merge base: no real row" "0" "$(note_calls)"

echo "TEST: a base ref that is not fetched is refused on the open, never read as within the bands"
: > "$ARGV_LOG"
err_s6=$(run_sut "$TITLE_FILE" "$BODY_FILE" --base no-such-base 2>&1 >/dev/null); rc_s6=$?
assert_eq "unfetched base: refused (rc=1)" "1" "$rc_s6"
contains "unfetched base: says the size could not be measured" "$err_s6" "could not measure"
not_contains "unfetched base: no pr create call" "$(cat "$ARGV_LOG")" "pr create"

HOLDS_PY="$HERE/../handover/chief-kit/holds.py"
QL="$HERE/../handover/queue-lock.sh"
printf '#!/usr/bin/env bash\nexit 1\n' > "$TMP_ROOT/bin/gh-fail"
chmod +x "$TMP_ROOT/bin/gh-fail"
H_BARE="$TMP_ROOT/h-origin.git"
H_REPO="$TMP_ROOT/h-repo"
git init -q --bare "$H_BARE"
git -C "$H_BARE" symbolic-ref HEAD refs/heads/main
git init -q -b main "$H_REPO" 2>/dev/null || { git init -q "$H_REPO"; git -C "$H_REPO" checkout -q -b main; }
git -C "$H_REPO" config user.email t@t.t
git -C "$H_REPO" config user.name test
git -C "$H_REPO" remote add origin "$H_BARE"
mkdir -p "$H_REPO/scripts/dir"
for f in a b c; do echo base > "$H_REPO/scripts/$f.sh"; done
echo base > "$H_REPO/scripts/dir/seed.sh"
git -C "$H_REPO" add -A
git -C "$H_REPO" commit -qm base
git -C "$H_REPO" push -q origin main
H_COMMON=$(git -C "$H_REPO" rev-parse --path-format=absolute --git-common-dir)
H_PRIMARY="${H_COMMON%/.git}"
H_LEDGER="$H_COMMON/cr-critic-scores.jsonl"
H_DIR="$H_REPO"
H_REG="$HOME/.himmel/state/holds"

hesc() { local s="${1//%/%25}"; printf '%s' "${s//\//%2F}"; }
hfile() { printf '%s/%s/%s' "$H_REG" "$(hesc "$H_PRIMARY")" "$(hesc "$1")"; }
hrow() { cat "$(hfile "$1")" 2>/dev/null; }
trow() { printf '%s\t%s\t%s\t%s\t%s' "$@"; }
hreset() { rm -rf "$H_REG"; : > "$ARGV_LOG"; }
age_file() { python3 -I -c 'import os, sys, time; t = time.time() - 7200; os.utime(sys.argv[1], (t, t))' "$1"; }
put_hrow() {
    local f
    f=$(hfile "$1")
    mkdir -p "$(dirname "$f")"
    printf '%s\t%s\t%s\t%s\t%s\n' "$2" "$3" "$4" "$5" "$6" > "$f"
    age_file "$f"
}
hdoc() {
    local f="$HANDOVER_DIR/u/r/$1"
    { printf '# worker doc\n\n> **Writes:** %s\n' "$2"; [ -z "${3:-}" ] || printf '\n%s\n' "$3"; } > "$f"
    printf '%s' "$f"
}
hbranch() {
    local br="$1" f
    shift
    git -C "$H_REPO" checkout -q -b "$br" origin/main
    for f in "$@"; do mkdir -p "$(dirname "$H_REPO/$f")"; echo "change $br" >> "$H_REPO/$f"; done
    git -C "$H_REPO" add -A
    git -C "$H_REPO" commit -qm "fixture $br"
    git -C "$H_REPO" push -q -u origin "$br"
}
run_h() {
    local head
    head=$(git -C "$H_DIR" rev-parse HEAD)
    printf '{"kind":"avail","ts":"2026-10-25T00:00:00Z","branch":"b","head":"%s","model":"codex","status":"ok","artifact":"diff","perspective":"off"}\n' "$head" >> "$H_LEDGER"
    (
        cd "$H_DIR" || exit 99
        FORGE=github CR_APP=0 GH_CMD="$GH_STUB" ARGV_LOG="$ARGV_LOG" HEAD_SHA_STUB="$head" JIRA_PROJECT_KEY=ACME \
            HOLDS_GH="$TMP_ROOT/bin/gh-fail" bash "$SUT" "$TITLE_FILE" "${H_BODY:-$BODY_FILE}" "$@"
    )
}
ow_line() { grep '^outside-writes:' "${ARGV_LOG}.body" || true; }

H_KEY=ACME-8801
D1=$(hdoc ACME-8801-w.md "scripts/a.sh")
export HIMMEL_HOLD_KEY="$H_KEY" HIMMEL_HOLD_DOC="$D1" HIMMEL_HOLD_LABEL=N1
DR=$(hdoc ACME-9999-r.md "scripts/a.sh")
bash "$QL" acquire "$DR" sess-rival >/dev/null 2>&1
H_RIVAL=ACME-9999
put_rival() {
    put_hrow "$1" "$H_RIVAL" rival "$DR" brief ""
}

echo "TEST: PR claim — a claim outside Writes is named and stays claim (I6); a PR file with no row gets one"
hreset
D1=$(hdoc ACME-8801-w.md "scripts/a.sh")
put_hrow scripts/b.sh "$H_KEY" N1 "$D1" claim ""
hbranch feat/acme-3031-h1 scripts/a.sh scripts/b.sh
out_h1=$(run_h 2>"$TMP_ROOT/h.err"); rc_h1=$?
assert_eq "claim: the open exits 0" "0" "$rc_h1"
assert_eq "claim: stdout stays the one PR line" "PR 9 https://github.com/owner/repo/pull/9 $(git -C "$H_REPO" rev-parse HEAD)" "$out_h1"
assert_eq "claim: the body names the file outside Writes" "outside-writes: scripts/b.sh" "$(ow_line)"
assert_eq "claim: the claim row stays claim and takes the PR" "$(trow "$H_KEY" N1 "$D1" claim 9)" "$(hrow scripts/b.sh)"
assert_eq "claim: a file with no earlier row gets a pr row with the doc and label" "$(trow "$H_KEY" N1 "$D1" pr 9)" "$(hrow scripts/a.sh)"

echo "TEST: PR claim — a file inside a tree in Writes is not on the line"
hreset
D1=$(hdoc ACME-8801-w.md "scripts/dir/ scripts/a.sh")
hbranch feat/acme-3031-h2 scripts/dir/new.sh scripts/a.sh
run_h >/dev/null 2>"$TMP_ROOT/h.err"; rc_h2=$?
assert_eq "tree: the open exits 0" "0" "$rc_h2"
assert_eq "tree: nothing is outside Writes" "outside-writes: none" "$(ow_line)"

echo "TEST: PR claim — a seeded file unchanged in the PR is freed (I12: the new row carries its doc)"
hreset
D1=$(hdoc ACME-8801-w.md "scripts/a.sh scripts/c.sh")
put_hrow scripts/a.sh "$H_KEY" N1 "$D1" brief ""
put_hrow scripts/c.sh "$H_KEY" N1 "$D1" brief ""
hbranch feat/acme-3031-h3 scripts/a.sh
run_h >/dev/null 2>"$TMP_ROOT/h.err"; rc_h3=$?
assert_eq "freed: the open exits 0" "0" "$rc_h3"
assert_eq "freed: the unchanged seeded file has no row" "" "$(hrow scripts/c.sh)"
assert_eq "freed: the changed seeded file becomes the PR's row" "$(trow "$H_KEY" N1 "$D1" pr 9)" "$(hrow scripts/a.sh)"
bash "$QL" acquire "$D1" sess-self >/dev/null 2>&1
age_file "$(hfile scripts/a.sh)"
alive_h3=$(HOLDS_GH="$TMP_ROOT/bin/gh-fail" python3 -I "$HOLDS_PY" alive --repo "$H_PRIMARY" scripts/a.sh 2>/dev/null)
assert_eq "I12: the row aged past the grace, its holder's lock held, reads alive" "alive" "$alive_h3"
D2=$(hdoc ACME-8802-w.md "scripts/c.sh")
hbranch feat/acme-3031-h3b scripts/c.sh
HIMMEL_HOLD_KEY=ACME-8802 HIMMEL_HOLD_DOC="$D2" run_h >/dev/null 2>"$TMP_ROOT/h.err"
age_file "$(hfile scripts/c.sh)"
alive_h3b=$(HOLDS_GH="$TMP_ROOT/bin/gh-fail" python3 -I "$HOLDS_PY" alive --repo "$H_PRIMARY" scripts/c.sh 2>/dev/null)
if [ "$alive_h3b" = alive ]; then fail "I12: a row whose holder's lock is not held does not read alive" "got $alive_h3b"; else pass "I12: a row whose holder's lock is not held does not read alive"; fi

echo "TEST: PR claim — a row whose PR is CLOSED reads dead first, even with its holder's lock held (replaces the plan's CLOSED-stub I12 row)"
hreset
put_hrow scripts/a.sh "$H_RIVAL" rival "$DR" pr 55
printf '#!/usr/bin/env bash\necho CLOSED\n' > "$TMP_ROOT/bin/gh-closed"
chmod +x "$TMP_ROOT/bin/gh-closed"
alive_closed=$(HOLDS_GH="$TMP_ROOT/bin/gh-closed" python3 -I "$HOLDS_PY" alive --repo "$H_PRIMARY" scripts/a.sh 2>/dev/null)
if [ "$alive_closed" = alive ]; then fail "closed PR: the row does not read alive though its holder's lock is held" "got $alive_closed"; else pass "closed PR: the row does not read alive though its holder's lock is held"; fi
alive_closed_c=$(HOLDS_GH="$TMP_ROOT/bin/gh-fail" python3 -I "$HOLDS_PY" alive --repo "$H_PRIMARY" scripts/a.sh 2>/dev/null)
assert_eq "closed PR: control: the same row with a failing gh reads alive" "alive" "$alive_closed_c"

echo "TEST: PR claim — a rival row that cannot be read or judged prints unavailable, never 'none'"
hreset
D1=$(hdoc ACME-8801-w.md "scripts/a.sh")
mkdir -p "$(dirname "$(hfile scripts/a.sh)")"
printf 'garbage\n' > "$(hfile scripts/a.sh)"
hbranch feat/acme-3031-h5u scripts/a.sh
run_h >/dev/null 2>"$TMP_ROOT/h.err"
contains "unparseable rival row: the line is unavailable" "$(ow_line)" "outside-writes: unavailable ("
hreset
DRN=$(hdoc ACME-9998-r.md "scripts/a.sh")
put_hrow scripts/a.sh ACME-9998 rival2 "$DRN" pr 55
hbranch feat/acme-3031-h5v scripts/a.sh
run_h >/dev/null 2>"$TMP_ROOT/h.err"
contains "unproven holder liveness (gh failing, no lock held): the line is unavailable" "$(ow_line)" "outside-writes: unavailable ("

echo "TEST: PR claim — no hold doc opens the PR with 'unavailable (no hold key)' and publishes no row"
hreset
hbranch feat/acme-3031-h5 scripts/a.sh
HIMMEL_HOLD_DOC='' run_h >/dev/null 2>"$TMP_ROOT/h.err"; rc_h5=$?
assert_eq "no doc: the open exits 0" "0" "$rc_h5"
assert_eq "no doc: the body says why" "outside-writes: unavailable (no hold key)" "$(ow_line)"
assert_eq "no doc: no row is published" "" "$(hrow scripts/a.sh)"

echo "TEST: PR claim — a PR file another worker holds warns with the file and opens; a write in one tree still refuses"
hreset
D1=$(hdoc ACME-8801-w.md "scripts/a.sh")
put_rival scripts/a.sh
hbranch feat/acme-3031-h6 scripts/a.sh
err_h6=$(run_h 2>&1 >/dev/null); rc_h6=$?
assert_eq "rival: the open is not refused (rc=0)" "0" "$rc_h6"
contains "rival: stderr warns with the file and holder" "$err_h6" "WARN holds: scripts/a.sh is also held by ACME-9999"
contains "rival: the PR is created" "$(cat "$ARGV_LOG")" "pr create"
assert_eq "rival: the rival's row is untouched" "$(trow "$H_RIVAL" rival "$DR" brief '')" "$(hrow scripts/a.sh)"
not_contains "rival: no deny event, so no grant ask" "$(cat "$H_REG/events.log")" "$(printf '\tdeny\t')"
err_h6h=$(printf '{"tool_input":{"file_path":"%s"},"cwd":"%s"}' "$H_REPO/scripts/a.sh" "$H_REPO" \
    | HIMMEL_CONSOLE_LEG=1 HOLDS_GH="$TMP_ROOT/bin/gh-fail" bash "$HERE/../hooks/check-write-hold.sh" 2>&1 >/dev/null); rc_h6h=$?
assert_eq "rival: the same file in one tree is still refused at write time (rc=2)" "2" "$rc_h6h"
contains "rival: the write refusal names the holder" "$err_h6h" "scripts/a.sh is held by ACME-9999"

echo "TEST: PR claim — a doc with no Writes line warns on a rival's file and claims the PR's other files (F2)"
hreset
D1="$HANDOVER_DIR/u/r/ACME-8801-w.md"
printf '# worker doc, no Writes line\n' > "$D1"
put_rival scripts/a.sh
hbranch feat/acme-3031-h6w scripts/a.sh scripts/b.sh
err_h6w=$(run_h 2>&1 >/dev/null); rc_h6w=$?
assert_eq "no Writes, rival: the open exits 0" "0" "$rc_h6w"
contains "no Writes, rival: stderr names the holder" "$err_h6w" "WARN holds: scripts/a.sh is also held by ACME-9999"
assert_eq "no Writes: the line is unavailable" "outside-writes: unavailable (no Writes line)" "$(ow_line)"
assert_eq "no Writes: the PR's unheld file gets a pr row" "$(trow "$H_KEY" N1 "$D1" pr 9)" "$(hrow scripts/b.sh)"

echo "TEST: PR claim — a PR past CodeRabbit's 300 files is not refused for size"
hreset
D1=$(hdoc ACME-8801-w.md "scripts/a.sh scripts/c.sh")
put_hrow scripts/a.sh "$H_KEY" N1 "$D1" brief ""
put_hrow scripts/c.sh "$H_KEY" N1 "$D1" brief ""
many=()
for ((i = 1; i <= 301; i++)); do many+=("scripts/many/f$i"); done
many+=(scripts/a.sh)
hbranch feat/acme-3031-h7 "${many[@]}"
err_h7=$(run_h 2>&1 >/dev/null); rc_h7=$?
assert_eq "size: opens (rc=0)" "0" "$rc_h7"
not_contains "size: no SIZE-REFUSE" "$err_h7" "SIZE-REFUSE"
contains "size: the PR body carries the real count" "$(cat "${ARGV_LOG}.body")" "pr-size: files=302"

echo "TEST: PR claim — a merge-forward with a third party's file in main's delta claims nothing"
hreset
D1=$(hdoc ACME-8801-w.md "scripts/own.sh")
git -C "$H_REPO" checkout -q -b feat/acme-3031-h8 origin/main
echo own > "$H_REPO/scripts/own.sh"
git -C "$H_REPO" add -A
git -C "$H_REPO" commit -qm "own file"
git -C "$H_REPO" push -q -u origin feat/acme-3031-h8
git -C "$H_REPO" checkout -q main
echo third > "$H_REPO/scripts/third.sh"
git -C "$H_REPO" add -A
git -C "$H_REPO" commit -qm "third party"
git -C "$H_REPO" push -q origin main
git -C "$H_REPO" checkout -q feat/acme-3031-h8
git -C "$H_REPO" merge -q --no-edit main >/dev/null 2>&1
git -C "$H_REPO" push -q origin feat/acme-3031-h8
run_h >/dev/null 2>"$TMP_ROOT/h.err"; rc_h8=$?
assert_eq "merge-forward: the open exits 0" "0" "$rc_h8"
assert_eq "merge-forward: only the worker's file is claimed" "$(trow "$H_KEY" N1 "$D1" pr 9)" "$(hrow scripts/own.sh)"
assert_eq "merge-forward: the third party's file has no row" "" "$(hrow scripts/third.sh)"
assert_eq "merge-forward: the line does not name it" "outside-writes: none" "$(ow_line)"

echo "TEST: PR claim — an update of an open PR prints the line once, and a rival's later row refuses nothing"
hreset
D1=$(hdoc ACME-8801-w.md "scripts/a.sh")
OW_BODY="$TMP_ROOT/ow-body.txt"
{ cat "$BODY_FILE"; echo "outside-writes: stale"; } > "$OW_BODY"
hbranch feat/acme-3031-h9 scripts/a.sh scripts/b.sh
put_rival scripts/b.sh
for _ in 1 2; do
    : > "$ARGV_LOG"
    H_BODY="$OW_BODY" STUB_OPEN_PR=42 run_h >/dev/null 2>"$TMP_ROOT/h.err"; rc_h9=$?
    assert_eq "update: the body update exits 0 with a rival holding a PR file" "0" "$rc_h9"
    assert_eq "update: exactly one outside-writes line, the fresh one" "outside-writes: scripts/b.sh" "$(ow_line)"
done
contains "update: the PR is edited, not created" "$(cat "$ARGV_LOG")" "pr edit 42"
not_contains "update: no pr create" "$(cat "$ARGV_LOG")" "pr create"
assert_eq "update: the rival's row is untouched" "$(trow "$H_RIVAL" rival "$DR" brief '')" "$(hrow scripts/b.sh)"
assert_eq "update: the worker's row takes the PR number" "$(trow "$H_KEY" N1 "$D1" pr 42)" "$(hrow scripts/a.sh)"

echo "TEST: PR claim — a second PR on one key keeps the first PR's rows"
hreset
D1=$(hdoc ACME-8801-w.md "scripts/a.sh scripts/c.sh")
hbranch feat/acme-3031-h10a scripts/a.sh
run_h >/dev/null 2>"$TMP_ROOT/h.err"
hbranch feat/acme-3031-h10b scripts/c.sh
STUB_OPEN_PR=10 run_h >/dev/null 2>"$TMP_ROOT/h.err"; rc_h10=$?
assert_eq "second PR: exits 0" "0" "$rc_h10"
assert_eq "second PR: the first PR's row stays" "$(trow "$H_KEY" N1 "$D1" pr 9)" "$(hrow scripts/a.sh)"
assert_eq "second PR: its own file is its row" "$(trow "$H_KEY" N1 "$D1" pr 10)" "$(hrow scripts/c.sh)"

echo "TEST: PR claim — a PR file that cannot be registered leaves the unchanged rows in place"
hreset
D1=$(hdoc ACME-8801-w.md "scripts/a.sh scripts/c.sh")
put_hrow scripts/c.sh "$H_KEY" N1 "$D1" brief ""
long_name="scripts/$(printf '%0250d' 0).sh"
hbranch feat/acme-3031-h16 scripts/a.sh "$long_name"
run_h >/dev/null 2>"$TMP_ROOT/h.err"; rc_h16=$?
assert_eq "unregistrable file: the open exits 0" "0" "$rc_h16"
assert_eq "unregistrable file: the registrable file is the PR's row" "$(trow "$H_KEY" N1 "$D1" pr 9)" "$(hrow scripts/a.sh)"
assert_eq "unregistrable file: the unchanged seeded row is not freed" "$(trow "$H_KEY" N1 "$D1" brief '')" "$(hrow scripts/c.sh)"
contains "unregistrable file: the line still names it" "$(ow_line)" "$long_name"

echo "TEST: PR claim — a doc with a Series line frees nothing"
hreset
D1=$(hdoc ACME-8801-w.md "scripts/a.sh scripts/c.sh" "> **Series:** s1 $TMP_ROOT/ledger.md - read it")
put_hrow scripts/a.sh "$H_KEY" N1 "$D1" brief ""
put_hrow scripts/c.sh "$H_KEY" N1 "$D1" brief ""
hbranch feat/acme-3031-h11 scripts/a.sh
run_h >/dev/null 2>"$TMP_ROOT/h.err"; rc_h11=$?
assert_eq "series: exits 0" "0" "$rc_h11"
assert_eq "series: the unchanged seeded file keeps its row" "$(trow "$H_KEY" N1 "$D1" brief '')" "$(hrow scripts/c.sh)"
assert_eq "series: the changed file is still claimed for the PR" "$(trow "$H_KEY" N1 "$D1" pr 9)" "$(hrow scripts/a.sh)"

echo "TEST: PR claim — from a linked worktree the diff is the worker's, and the rows are the primary's"
hreset
D1=$(hdoc ACME-8801-w.md "scripts/a.sh scripts/c.sh")
put_hrow scripts/c.sh "$H_KEY" N1 "$D1" brief ""
git -C "$H_REPO" checkout -q main
git -C "$H_REPO" worktree add -q -b feat/acme-3031-h12 "$TMP_ROOT/h-wt" origin/main
echo wt >> "$TMP_ROOT/h-wt/scripts/a.sh"
git -C "$TMP_ROOT/h-wt" add -A
git -C "$TMP_ROOT/h-wt" commit -qm "worktree change"
git -C "$TMP_ROOT/h-wt" push -q -u origin feat/acme-3031-h12
H_DIR="$TMP_ROOT/h-wt" run_h >/dev/null 2>"$TMP_ROOT/h.err"; rc_h12=$?
assert_eq "worktree: exits 0" "0" "$rc_h12"
h_wt_tag="%T$(printf '%s' "$(cd -P "$TMP_ROOT/h-wt" && pwd)" | git -C / hash-object --stdin | cut -c1-12)"
assert_eq "worktree: the worker's file is the PR's row, under the tree's name" "$(trow "$H_KEY" N1 "$D1" pr 9)" "$(cat "$(hfile scripts/a.sh)$h_wt_tag" 2>/dev/null)"
assert_eq "worktree: the unchanged seeded file is freed" "" "$(hrow scripts/c.sh)"
assert_eq "worktree: nothing outside Writes" "outside-writes: none" "$(ow_line)"

echo "TEST: PR claim — an empty diff frees nothing and prints unavailable"
hreset
D1=$(hdoc ACME-8801-w.md "scripts/c.sh")
put_hrow scripts/c.sh "$H_KEY" N1 "$D1" brief ""
git -C "$H_REPO" checkout -q -b feat/acme-3031-h13 origin/main
git -C "$H_REPO" push -q -u origin feat/acme-3031-h13
run_h >/dev/null 2>"$TMP_ROOT/h.err"; rc_h13=$?
assert_eq "empty diff: exits 0" "0" "$rc_h13"
contains "empty diff: the line is unavailable" "$(ow_line)" "outside-writes: unavailable ("
assert_eq "empty diff: the seeded row stays" "$(trow "$H_KEY" N1 "$D1" brief '')" "$(hrow scripts/c.sh)"

echo "TEST: PR claim — OFF, WRITE_HOLD_OK=1 and the marker each open the PR with a rival's file; the line is still printed"
hreset
D1=$(hdoc ACME-8801-w.md "scripts/c.sh")
put_rival scripts/a.sh
hbranch feat/acme-3031-h14 scripts/a.sh scripts/c.sh
run_h >/dev/null 2>"$TMP_ROOT/h.err"
contains "bypass control: without a bypass the rival is warned" "$(cat "$TMP_ROOT/h.err")" "WARN holds: scripts/a.sh"
mkdir -p "$H_REG"
: > "$H_REG/OFF"
run_h >/dev/null 2>"$TMP_ROOT/h.err"; rc_h14a=$?
rm -f "$H_REG/OFF"
assert_eq "OFF: opens (rc=0)" "0" "$rc_h14a"
assert_eq "OFF: the line is still printed" "outside-writes: scripts/a.sh" "$(ow_line)"
WRITE_HOLD_OK=1 run_h >/dev/null 2>"$TMP_ROOT/h.err"; rc_h14b=$?
assert_eq "WRITE_HOLD_OK=1: opens (rc=0)" "0" "$rc_h14b"
: > "$H_PRIMARY/.single-writer"
run_h >/dev/null 2>"$TMP_ROOT/h.err"; rc_h14c=$?
rm -f "$H_PRIMARY/.single-writer"
assert_eq "the .single-writer marker: opens (rc=0)" "0" "$rc_h14c"

echo "TEST: PR claim — an unreadable register still opens the PR, unavailable"
hreset
D1=$(hdoc ACME-8801-w.md "scripts/a.sh")
hbranch feat/acme-3031-h15 scripts/a.sh
mkdir -p "$HOME/.himmel/state"
rm -rf "$H_REG"
: > "$H_REG"
run_h >/dev/null 2>"$TMP_ROOT/h.err"; rc_h15=$?
rm -f "$H_REG"
assert_eq "unreadable register: the PR opens (rc=0)" "0" "$rc_h15"
contains "unreadable register: the line is unavailable" "$(ow_line)" "outside-writes: unavailable ("

echo "TEST: explicit PR park records the exact open PR/head only after all changed files are registered"
git -C "$H_REPO" config --local "url.file://$H_BARE.insteadOf" https://github.com/owner/repo.git || exit 1
git -C "$H_REPO" remote set-url origin https://github.com/owner/repo.git || exit 1
hreset
D1=$(hdoc ACME-8801-w.md "scripts/a.sh scripts/c.sh" "## Results")
put_hrow scripts/a.sh "$H_KEY" N1 "$D1" brief ""
put_hrow scripts/c.sh "$H_KEY" N1 "$D1" brief ""
hbranch feat/acme-3031-park scripts/a.sh
phead=$(git -C "$H_REPO" rev-parse HEAD)
WORKER_SESSION_JIRA_STATUS=0 run_h >/dev/null 2>"$TMP_ROOT/h.err"
not_contains "normal PR open does not park" "$(cat "$D1")" "PR-OPEN-PARKED"
hreset
put_hrow scripts/a.sh "$H_KEY" N1 "$D1" brief ""
bash "$QL" acquire "$D1" sess-self >/dev/null 2>&1
put_hrow scripts/c.sh "$H_KEY" N1 "$D1" brief ""
D2=$(hdoc ACME-8801-sibling.md "scripts/b.sh")
put_hrow scripts/b.sh "$H_KEY" N2 "$D2" brief ""
put_hrow scripts/dir/seed.sh "$H_KEY" N1 "$D1" pr 8
WORKER_SESSION_JIRA_STATUS=0 run_h --pr-park >/dev/null 2>"$TMP_ROOT/h.err"; rc_park=$?
assert_eq "park: new PR opens" "0" "$rc_park"
contains "park: doc records the exact PR and head" "$(cat "$D1")" "LIVE — PR-OPEN-PARKED pr=9 head=$phead"
assert_eq "park: changed file remains held at the PR" "$(trow "$H_KEY" N1 "$D1" pr 9)" "$(hrow scripts/a.sh)"
assert_eq "park: unrelated seed remains unchanged" "$(trow "$H_KEY" N1 "$D1" brief '')" "$(hrow scripts/c.sh)"
assert_eq "park: sibling seed remains unchanged" "$(trow "$H_KEY" N2 "$D2" brief '')" "$(hrow scripts/b.sh)"
assert_eq "park: other PR hold remains unchanged" "$(trow "$H_KEY" N1 "$D1" pr 8)" "$(hrow scripts/dir/seed.sh)"
bash "$QL" status "$D1" >/dev/null 2>&1; rc_lock=$?
assert_eq "park: does not release the worker's active lock" "11" "$rc_lock"

D1=$(hdoc ACME-8801-w.md "scripts/a.sh scripts/c.sh" "## Results")
WORKER_SESSION_JIRA_STATUS=0 STUB_OPEN_PR=9 run_h --pr-park >/dev/null 2>"$TMP_ROOT/h.err"; rc_park=$?
assert_eq "park: update exits 0" "0" "$rc_park"
contains "park: update also records the exact PR/head" "$(cat "$D1")" "LIVE — PR-OPEN-PARKED pr=9 head=$phead"

WORKER_SESSION_JIRA_STATUS=0 STUB_OPEN_PR=9 STUB_PARK_VIEW_FAIL=1 run_h --pr-park >/dev/null 2>"$TMP_ROOT/h.err"; rc_park=$?
assert_eq "park: failed repeat update still exits 0" "0" "$rc_park"
contains "park: failed repeat supersedes the preceding park marker" "$(grep '^- ' "$D1" | tail -n 1)" "LIVE — PR-OPEN-PARK-PENDING"

D1=$(hdoc ACME-8801-w.md "scripts/a.sh scripts/c.sh" "## Results")
WORKER_SESSION_JIRA_STATUS=0 STUB_CREATE_FAIL=1 run_h --pr-park >/dev/null 2>"$TMP_ROOT/h.err"; rc_park=$?
assert_eq "park: failed publication still fails" "1" "$rc_park"
not_contains "park: failed publication does not park" "$(cat "$D1")" "PR-OPEN-PARKED"

base_before_park=$(git -C "$H_REPO" rev-parse origin/main)
for scenario in fault series mismatch wrong-pr lookup bypass rival closed missing-doc wrong-base-repo wrong-head-repo wrong-base-sha wrong-url-repo post-repo post-mismatch post-lookup post-base; do
    hreset
    D1=$(hdoc ACME-8801-w.md "scripts/a.sh scripts/c.sh" "## Results")
    put_hrow scripts/c.sh "$H_KEY" N1 "$D1" brief ""
    case "$scenario" in
        fault) printf 'garbage\n' > "$(hfile scripts/a.sh)" ;;
        series) printf '\n> **Series:** s1 %s/ledger.md - read it\n' "$TMP_ROOT" >> "$D1" ;;
        rival) put_rival scripts/a.sh ;;
    esac
    park_args=()
    case "$scenario" in
        mismatch) park_args+=(STUB_PARK_HEAD=0000000000000000000000000000000000000000) ;;
        wrong-pr) park_args+=(STUB_PARK_ID=10) ;;
        lookup) park_args+=(STUB_PARK_VIEW_FAIL=1) ;;
        bypass) park_args+=(WRITE_HOLD_OK=1) ;;
        closed) park_args+=(STUB_PARK_STATE=CLOSED) ;;
        missing-doc) park_args+=(HIMMEL_HOLD_DOC=) ;;
        wrong-base-repo) park_args+=(STUB_PARK_BASE_REPO=other/repo) ;;
        wrong-head-repo) park_args+=(STUB_PARK_HEAD_REPO=other/repo) ;;
        wrong-base-sha) park_args+=(STUB_PARK_BASE_SHA=0000000000000000000000000000000000000000) ;;
        wrong-url-repo) park_args+=(STUB_REPO_NWO=other/repo) ;;
        post-repo) park_args+=(STUB_PARK_POST_BASE_REPO=other/repo) ;;
        post-mismatch) park_args+=(STUB_PARK_POST_HEAD=0000000000000000000000000000000000000000) ;;
        post-lookup) park_args+=(STUB_PARK_POST_VIEW_FAIL=1) ;;
        post-base) park_args+=(STUB_PARK_ADVANCE_BASE="$H_BARE") ;;
    esac
    ([ "${#park_args[@]}" -eq 0 ] || export "${park_args[@]}"; WORKER_SESSION_JIRA_STATUS=0 STUB_OPEN_PR=9 run_h --pr-park >/dev/null 2>"$TMP_ROOT/h.err"); rc_park=$?
    git -C "$H_BARE" update-ref refs/heads/main "$base_before_park" || exit 1
    assert_eq "$scenario: PR update still succeeds" "0" "$rc_park"
    not_contains "$scenario: no parked marker on unsuccessful or unproven registration" "$(cat "$D1")" "PR-OPEN-PARKED"
    assert_eq "$scenario: broader hold is unchanged" "$(trow "$H_KEY" N1 "$D1" brief '')" "$(hrow scripts/c.sh)"
    case "$scenario" in
        mismatch|wrong-pr|lookup|closed|wrong-base-repo|wrong-head-repo|wrong-base-sha|wrong-url-repo)
            assert_eq "$scenario: no registration for unverified initial PR" "" "$(hrow scripts/a.sh)" ;;
        post-mismatch|post-lookup|post-base|post-repo)
            assert_eq "$scenario: changed-file reservation remains after revalidation failure" "$(trow "$H_KEY" N1 "$D1" pr 9)" "$(hrow scripts/a.sh)" ;;
    esac
done

hreset
D1=$(hdoc ACME-8801-w.md "scripts/a.sh scripts/c.sh" "## Results")
put_hrow scripts/c.sh "$H_KEY" N1 "$D1" brief ""
base_before_park=$(git -C "$H_REPO" rev-parse origin/main)
git -C "$H_BARE" update-ref refs/heads/main "$phead" || exit 1
WORKER_SESSION_JIRA_STATUS=0 STUB_OPEN_PR=9 run_h --pr-park >/dev/null 2>"$TMP_ROOT/h.err"; rc_park=$?
git -C "$H_BARE" update-ref refs/heads/main "$base_before_park" || exit 1
assert_eq "stale base: PR update still succeeds" "0" "$rc_park"
not_contains "stale base: no parked marker" "$(cat "$D1")" "PR-OPEN-PARKED"
assert_eq "stale base: broad hold is retained" "$(trow "$H_KEY" N1 "$D1" brief '')" "$(hrow scripts/c.sh)"
assert_eq "stale base: no registration for unverified initial base" "" "$(hrow scripts/a.sh)"

hreset
D1=$(hdoc ACME-8801-w.md "scripts/a.sh scripts/c.sh" "## Results")
put_rival scripts/a.sh
put_hrow scripts/c.sh "$H_KEY" N1 "$D1" brief ""
WORKER_SESSION_JIRA_STATUS=0 STUB_OPEN_PR=9 run_h >/dev/null 2>"$TMP_ROOT/h.err"; rc_park=$?
assert_eq "ordinary update with refused PR-file registration still succeeds" "0" "$rc_park"
assert_eq "ordinary update: registration refusal retains broader hold" "$(trow "$H_KEY" N1 "$D1" brief '')" "$(hrow scripts/c.sh)"
assert_eq "ordinary update: registration refusal retains rival hold" "$(trow "$H_RIVAL" rival "$DR" brief '')" "$(hrow scripts/a.sh)"

echo "TEST: PR claim — no row of this run reached the real register"
real_hits=$(grep -rl -- "$TMP_ROOT" "$REAL_HOME/.himmel/state/holds" 2>/dev/null || true)
assert_eq "the real register holds nothing of this run" "" "$real_hits"

echo "TEST: --notify-ready refuses before publishing when no chief wake target is reachable"
printf 'feat(x): wake check\n' > "$TMP_ROOT/nr-title"
printf '## User summary\nx\n' > "$TMP_ROOT/nr-body"
env -u T3_DELEGATED_CHILD -u T3_PARENT_THREAD_ID -u HIMMEL_CHIEF_THREAD_ID \
    bash "$SUT" "$TMP_ROOT/nr-title" "$TMP_ROOT/nr-body" --notify-ready >"$TMP_ROOT/nr.out" 2>"$TMP_ROOT/nr.err"; rc_nr=$?
assert_eq "no wake target exits 2" "2" "$rc_nr"
contains "no wake target says so" "$(cat "$TMP_ROOT/nr.err")" "READY-WAKE REFUSED: no chief wake target reachable"
env -u T3_DELEGATED_CHILD -u T3_PARENT_THREAD_ID -u HIMMEL_CHIEF_THREAD_ID \
    bash "$SUT" "$TMP_ROOT/nr-title" "$TMP_ROOT/nr-body" --chief-thread 'bad id' >/dev/null 2>&1; rc_bad=$?
assert_eq "invalid chief thread exits 2" "2" "$rc_bad"
bash "$SUT" "$TMP_ROOT/nr-title" "$TMP_ROOT/nr-body" --chief-thread >/dev/null 2>&1; rc_arg=$?
assert_eq "--chief-thread without a value is a usage error" "1" "$rc_arg"

echo "TEST: core: the open refuses a core change with no signed spec"
CB="$TMP_ROOT/c-origin.git"
C="$TMP_ROOT/c-repo"
CH="$TMP_ROOT/c-himmel"
CLOG="$TMP_ROOT/c-jira.log"
CM="$HOME/.himmel/state/jira-mirror/ACME"
mkdir -p "$CH/scripts/jira/dist" "$CH/scripts/cr" "$CM"
cp "$HERE/../tests/core-spec-cli-stub.js" "$CH/scripts/jira/dist/index.js"
# shellcheck disable=SC2016
echo 'case "$1" in active|verify) exit 0 ;; esac' >"$CH/scripts/cr/pr-check-prepublish.sh"
git init -q --bare "$CB"
git -C "$CB" symbolic-ref HEAD refs/heads/main
git init -q "$C"
git -C "$C" checkout -q -b main 2>/dev/null || true
git -C "$C" config user.email t@t.t
git -C "$C" config user.name test
git -C "$C" remote add origin "$CB"
cput() { mkdir -p "$C/$(dirname "$1")"; echo "$2" >> "$C/$1"; git -C "$C" add -A; git -C "$C" commit -qm "c $1"; }
mkdir -p "$C/scripts/ci"
printf '^core/\n' > "$C/scripts/ci/core-paths.txt"
cput core/loop.sh base
cput core/doomed.sh base
git -C "$C" push -q origin main
git -C "$C" checkout -q -b stack
cput core/parent.sh parent
git -C "$C" push -q origin stack
git -C "$C" checkout -q -b feat/acme-3031-child
cput note.txt child
git -C "$C" push -q -u origin feat/acme-3031-child
git -C "$C" checkout -q -b feat/acme-3031-core main
cput core/loop.sh change
git -C "$C" push -q -u origin feat/acme-3031-core
git -C "$C" checkout -q -b feat/acme-3031-plain main
cput note.txt plain
git -C "$C" push -q -u origin feat/acme-3031-plain

cstate() { printf '%s\n' "$1" > "$CM/ACME-3031.gate"; }
copen() {
    : > "$ARGV_LOG"
    : > "$CLOG"
    printf '{"kind":"avail","head":"%s","status":"ok"}\n' "$(git -C "$C" rev-parse HEAD)" > "$C/.git/cr-critic-scores.jsonl"
    c_out=$(cd "$C" && FORGE=github CR_APP=0 GH_CMD="$GH_STUB" ARGV_LOG="$ARGV_LOG" HEAD_SHA_STUB="$(git rev-parse HEAD)" \
        JIRA_PROJECT_KEY=ACME WORKER_SESSION_JIRA_STATUS=0 HIMMEL_REPO="${C_ANCHOR:-$CH}" LOG="$CLOG" \
        bash "${C_SUT:-$SUT}" "$TITLE_FILE" "$BODY_FILE" "$@" 2>&1)
    c_rc=$?
}
copens() {
    assert_eq "$1 (rc=0)" "0" "$c_rc"
    contains "$1: pr create ran" "$(cat "$ARGV_LOG")" "pr create"
}
crefused() {
    assert_eq "$1 (rc=1)" "1" "$c_rc"
    not_contains "$1: no pr create" "$(cat "$ARGV_LOG")" "pr create"
}

git -C "$C" checkout -q feat/acme-3031-core
cstate OK; copen
copens "core: SPEC ok opens"
cstate SPEC-STALE; copen
crefused "core: a spec that went stale after check refuses the open"
contains "core: stale: names the line" "$c_out" "core spec gate: FAIL ACME-3031 core/loop.sh has no signed spec (SPEC-STALE)"
contains "core: stale: names spec-check" "$c_out" "release spec-check --mirror $CM ACME-3031"
contains "core: stale: supersedes the record" "$c_out" "--supersedes"
cstate NO-SPEC; copen
crefused "core: NO-SPEC refuses the open"
contains "core: NO-SPEC: names the line" "$c_out" "core spec gate: FAIL ACME-3031 core/loop.sh has no signed spec (NO-SPEC)"
contains "core: NO-SPEC: who must sign" "$c_out" "release signer-check --mirror $CM"
contains "core: NO-SPEC: the chief's form" "$c_out" "--decision <n> --verbatim-file"
contains "core: NO-SPEC: the operator's form" "$c_out" '--decision <n> --signer operator --words'
not_contains "core: NO-SPEC: no review-only route" "$c_out" "spec-review <release>"

cstate BYPASS-NEEDS-SPEC; copen
crefused "core: BYPASS-NEEDS-SPEC refuses"
contains "core: BYPASS-NEEDS-SPEC: the review route" "$c_out" "release sign-check --route spec-review"
contains "core: BYPASS-NEEDS-SPEC: the record" "$c_out" "release operator spec-review <release>"
for answer in BYPASS-OPERATOR SPEC-NEEDS-OPERATOR; do
    cstate "$answer"; copen
    crefused "core: $answer refuses"
    contains "core: $answer: supersedes the spec's ID" "$c_out" "--signer operator --words \"<words that name every key>\" --supersedes O-1"
    not_contains "core: $answer: no review route" "$c_out" "spec-review"
    not_contains "core: $answer: no chief form" "$c_out" "--verbatim-file"
done
for answer in BYPASS-SIGNER SPEC-SIGNER-UNKNOWN; do
    cstate "$answer"; copen
    crefused "core: $answer refuses"
    contains "core: $answer: signer-check" "$c_out" "release signer-check --mirror $CM ACME-3031"
    not_contains "core: $answer: no signing command" "$c_out" "release operator"
done
cstate UNKNOWN; copen
crefused "core: UNKNOWN refuses"
contains "core: UNKNOWN: names the mirror command" "$c_out" "jira mirror --root $CM"
not_contains "core: UNKNOWN: no signing command" "$c_out" "release operator"
cstate OK
CORE_FAULT=wrong-key; export CORE_FAULT; copen
crefused "core: another key's answer refuses"
contains "core: another key's answer: the cause" "$c_out" "answered: NOT-CORE ZZZ-9"
CORE_FAULT=ok-nonzero; copen
crefused "core: SPEC ok with a nonzero exit refuses"
contains "core: SPEC ok nonzero: the cause" "$c_out" "exited 1: SPEC ok"
unset CORE_FAULT
mv "$CH/scripts/jira/dist/index.js" "$TMP_ROOT/c-cli.js"; copen
crefused "core: a missing CLI refuses"
contains "core: missing CLI: names the file" "$c_out" "no jira CLI at $CH/scripts/jira/dist/index.js"
contains "core: missing CLI: names the build" "$c_out" "npm run build"
mv "$TMP_ROOT/c-cli.js" "$CH/scripts/jira/dist/index.js"
cp -R "$HERE/.." "$TMP_ROOT/c-tree"
C_SUT="$TMP_ROOT/c-tree/lanes/worker-pr-open.sh"
printf 'core_spec_lines() { echo "FAIL one-reader-mark"; }\n' >> "$TMP_ROOT/c-tree/lib/core-spec-gate.sh"
copen
crefused "core: one reader"
contains "core: one reader: the mark" "$c_out" "core spec gate: FAIL one-reader-mark"
rm "$TMP_ROOT/c-tree/lib/core-spec-gate.sh"; copen
crefused "core: a missing library refuses"
contains "core: missing library: the cause" "$c_out" "cannot load"
unset C_SUT

cstate NO-SPEC
: > "$ARGV_LOG"
STUB_OPEN_PR=42; export STUB_OPEN_PR; copen
unset STUB_OPEN_PR
assert_eq "core: an open PR's body update is not gated" "0" "$c_rc"
assert_eq "core: the update asks no core question" "" "$(cat "$CLOG")"

git -C "$C" checkout -q feat/acme-3031-plain
copen
copens "core: NOT-CORE opens"
git -C "$C" checkout -q feat/acme-3031-core
cstate BYPASS; copen
copens "core: BYPASS opens"
cstate 'NO-SPEC label'
git -C "$C" checkout -q feat/acme-3031-plain
copen
crefused "core: a ticket that is core by label only is refused"

git -C "$C" checkout -q feat/acme-3031-child
cstate NO-SPEC
copen --base stack
copens "core: the PR base decides"
contains "core: the PR base decides: only the child's path" "$(cat "$CLOG")" "--paths note.txt "
copen
crefused "core: the same branch against the default base is refused"

C2="$TMP_ROOT/c-other"
git clone -q "$CB" "$C2"
git -C "$C2" config user.email t@t.t
git -C "$C2" config user.name test
git -C "$C2" checkout -q stack
git -C "$C2" reset -q --hard origin/main
git -C "$C2" push -q -f origin stack
copen --base stack
crefused "core: a rewritten base is read fresh"
contains "core: rewritten base: the parent path is judged" "$(cat "$CLOG")" "core/parent.sh"

git -C "$C2" checkout -q main
printf '^note\n' >> "$C2/scripts/ci/core-paths.txt"
git -C "$C2" commit -qam 'wider list'
git -C "$C2" push -q origin main
git -C "$C" config remote.origin.fetch '+refs/heads/feat/*:refs/remotes/origin/feat/*'
git -C "$C" checkout -q feat/acme-3031-plain
copen
crefused "core: a list that changed on origin decides, with a narrow refspec"
git -C "$C" config remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*'

git -C "$C" config --add remote.origin.fetch '+refs/heads/main:refs/heads/main'
git -C "$C" worktree add -q "$TMP_ROOT/c-main" main
main_before=$(git -C "$C" rev-parse main)
cstate OK; copen
copens "core: a refspec that maps local heads moves none"
assert_eq "core: local main did not move" "$main_before" "$(git -C "$C" rev-parse main)"
git -C "$C" config --unset remote.origin.fetch 'refs/heads/main$'

git -C "$C2" push -q origin origin/main:refs/heads/release/v2
git -C "$CB" symbolic-ref HEAD refs/heads/release/v2
copen
crefused "core: a changed default branch refuses the open"
contains "core: changed default: the fetch" "$c_out" "git fetch --refmap= origin +refs/heads/release/v2:refs/remotes/origin/release/v2"
contains "core: changed default: set-head" "$c_out" "git remote set-head origin -a"
git -C "$C" fetch -q origin
git -C "$C" remote set-head origin -a >/dev/null
copen --base main
copens "core: a default branch with a slash in its name works"
git -C "$CB" symbolic-ref HEAD refs/heads/main
git -C "$C" remote set-head origin -a >/dev/null

git -C "$C" remote set-url origin "$TMP_ROOT/c-gone.git"
copen
crefused "core: an unreadable remote refuses the open"
contains "core: unreadable remote: says what was not read" "$c_out" "could not measure the change against origin/main"
git -C "$C" remote set-url origin "$CB"

git -C "$C" checkout -q feat/acme-3031-core
mkdir -p "$C/sub"
cstate NO-SPEC
range=$(cd "$C/sub" && git -c diff.relative=true rev-parse HEAD >/dev/null && git config diff.relative true && LOG="$CLOG" HIMMEL_REPO="$CH" JIRA_PROJECT_KEY=ACME \
    bash -c '. "$1"; core_spec_gate_range "[ACME-3031] x" origin/main origin/main' _ "$HERE/../lib/core-spec-gate.sh")
contains "core: a subfolder with diff.relative is judged whole" "$range" "FAIL ACME-3031 core/loop.sh"
git -C "$C" config --unset diff.relative


echo
echo "===================================="
echo "test summary: $PASS passed, $FAIL failed"
echo "===================================="
[ "$FAIL" -gt 0 ] && exit 1
exit 0
