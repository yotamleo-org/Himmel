#!/usr/bin/env bash
# Promise: fresh-ci.sh never leaves a PR closed without saying so, refuses without touching it, and gives a run on today's main.
# Stubbed gh; its --jq filters run through the real jq.
set -uo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
SCRIPT="$HERE/fresh-ci.sh"
[ -f "$SCRIPT" ] || { echo "  FAIL fresh-ci.sh is missing"; exit 1; }
TMP=$(mktemp -d "${TMPDIR:-$HOME}/fresh-ci.XXXXXX") || exit 1
trap 'rm -rf "$TMP"' EXIT
mkdir "$TMP/bin" "$TMP/root" "$TMP/config"
: > "$TMP/root/.env"
export GH_READ_ENV_ROOT="$TMP/root" HIMMEL_SECRETS_KEYRING=off HIMMEL_CONFIG_DIR="$TMP/config" HIMMEL_QUOTA_DIR="$TMP/config"
unset GH_TOKEN GITHUB_TOKEN CREDENTIALS_DIRECTORY

cat > "$TMP/bin/gh" <<'STUB'
#!/usr/bin/env bash
S=$STUB_DIR
echo "$*" >> "$S/calls"
get() { cat "$S/$1" 2>/dev/null || echo "$2"; }
filter=""; prev=""
for a in "$@"; do [ "$prev" != --jq ] || filter=$a; prev=$a; done
out() { if [ -n "$filter" ]; then jq -r "$filter"; else cat; fi; }
OLD=1111111111111111111111111111111111111111
TIP=2222222222222222222222222222222222222222
HEAD=3333333333333333333333333333333333333333
NEWHEAD=4444444444444444444444444444444444444444
case "$1 $2" in
'pr view')
    n=$3
    echo "$n" > "$S/viewed"
    views=$(($(get views 0) + 1)); echo "$views" > "$S/views"
    head=$HEAD
    [ "$views" -le "$(get head_moves_after 999)" ] || head=$NEWHEAD
    auto=null; [ ! -e "$S/auto" ] || auto='{}'
    state=$(get "state$n" "$(get state OPEN)")
    [ "$views" -le "$(get merged_after 999)" ] || state=MERGED
    [ "$views" -le "$(get closed_after 999)" ] || state=CLOSED
    mc=aaaa; [ "$head" = "$HEAD" ] || mc=cccc
    [ "$(get merge fresh)" = fresh ] && [ "$views" -gt "$(get rebuild_after 0)" ] || mc=bbbb
    mergeable=$(get mergeable MERGEABLE); [ "$views" -gt "$(get unknown_views 0)" ] || mergeable=UNKNOWN
    printf '{"state":"%s","headRefOid":"%s","baseRefName":"%s","autoMergeRequest":%s,"mergeable":"'"$mergeable"'","potentialMergeCommit":{"oid":"%s"},"url":"https://github.com/o/r/pull/%s"}' \
        "$state" "$head" "$(get base main)" "$auto" "$mc" "$n" | out
    [ "$views" != "$(get close_lands_at -)" ] || echo CLOSED > "$S/state" ;;
'pr close')
    [ ! -e "$S/merged_at_close" ] || { echo MERGED > "$S/state"; exit 1; }
    [ ! -e "$S/late_close" ] || { echo "$(($(get views 0) + 1))" > "$S/close_lands_at"; exit 1; }
    echo CLOSED > "$S/state"
    [ ! -e "$S/close_errors" ] || exit 1 ;;
'pr reopen')
    [ ! -e "$S/signal" ] || { rm "$S/signal"; kill -TERM "$(cat "$S/pid")"; }
    left=$(get reopen_fails 0)
    if [ "$left" -gt 0 ]; then echo $((left - 1)) > "$S/reopen_fails"; exit 1; fi
    [ "$(get state OPEN)" != MERGED ] || exit 1
    echo OPEN > "$S/state"
    echo "$(($(get cycles 0) + 1))" > "$S/cycles"
    get merge fresh >> "$S/run_bases"
    echo fresh > "$S/merge" ;;
'api '*)
    path=""
    for a in "$@"; do case "$a" in repos/*) path=$a ;; esac; done
    case "$path" in
    */git/ref/heads/main)
        tips=$(($(get tips 0) + 1)); echo "$tips" > "$S/tips"
        [ "$tips" -le "$(get main_moves_after 999)" ] || TIP=5555555555555555555555555555555555555555
        echo "{\"object\":{\"sha\":\"$TIP\"}}" | out ;;
    */git/commits/aaaa)
        [ ! -e "$S/unreadable" ] || exit 1
        echo "{\"parents\":[{\"sha\":\"$TIP\"},{\"sha\":\"$HEAD\"}]}" | out ;;
    */git/commits/cccc) echo "{\"parents\":[{\"sha\":\"$TIP\"},{\"sha\":\"$NEWHEAD\"}]}" | out ;;
    */git/commits/bbbb) echo "{\"parents\":[{\"sha\":\"$OLD\"},{\"sha\":\"$HEAD\"}]}" | out ;;
    */commits/$TIP) echo '{"commit":{"committer":{"date":"2030-01-02T00:00:00Z"}}}' | out ;;
    */actions/runs)
        lists=$(($(get lists 0) + 1)); echo "$lists" > "$S/lists"
        [ "$lists" -le "$(get list_fails_after 999)" ] || exit 1
        {
            i=$(get cycles 0)
            lag=$(get lag 0)
            concl=null
            if [ "$i" -gt 0 ] && [ -e "$S/cancel_later" ]; then
                [ ! -e "$S/listed" ] || concl='"cancelled"'
                : > "$S/listed"
            fi
            if [ "$i" -gt 0 ] && [ "$lag" -gt 0 ]; then echo $((lag - 1)) > "$S/lag"; i=$((i - 1)); fi
            while [ "$i" -gt 0 ]; do
                echo "{\"id\":$((100 + i)),\"run_number\":$((10 + i)),\"path\":\".github/workflows/ci.yml\",\"status\":\"in_progress\",\"conclusion\":$concl,\"created_at\":\"2030-01-03T00:00:00Z\"}"
                i=$((i - 1))
            done
            [ ! -e "$S/old_run" ] || { read -r st co cr < "$S/old_run"
                echo "{\"id\":100,\"run_number\":10,\"path\":\".github/workflows/ci.yml\",\"status\":\"$st\",\"conclusion\":$co,\"created_at\":\"$cr\"}"; }
        } | jq -s --argjson other "$(get other_run 0)" --argjson own "$(get viewed 7)" \
            '{workflow_runs: map(.pull_requests = [{number: (if .id == $other then 8 else $own end)}])}' | out ;;
    */actions/runs/*/jobs*)
        id=${path#*/actions/runs/}; id=${id%%/*}
        [ ! -e "$S/no_log" ] || { echo '{"jobs":[]}' | out; exit 0; }
        [ "$id" != "$(get no_log_id -)" ] || { echo '{"jobs":[]}' | out; exit 0; }
        echo "{\"jobs\":[{\"id\":$id,\"name\":\"plan\",\"status\":\"completed\"}]}" | out ;;
    */actions/jobs/*/logs)
        id=${path#*/actions/jobs/}; id=${id%%/*}
        base=$OLD
        if [ "$id" = 100 ]; then [ "$(get old_base old)" = old ] || base=$TIP
        else [ "$(sed -n "$((id - 100))p" "$S/run_bases")" != fresh ] || base=$TIP; fi
        echo "2030-01-03T00:00:00Z HEAD is now at abc1234 Merge $HEAD into $base" ;;
    *) echo "stub: unknown api $path" >&2; exit 1 ;;
    esac ;;
*) echo "stub: unknown $*" >&2; exit 1 ;;
esac
STUB
chmod +x "$TMP/bin/gh"

fails=0
ok() { echo "  ok   $1"; }
bad() { echo "  FAIL $1"; sed 's/^/       /' "$TMP/out"; fails=$((fails + 1)); }
check() { local name=$1; shift; if "$@"; then ok "$name"; else bad "$name"; fi; }
fresh_case() { rm -rf "$TMP/s"; mkdir "$TMP/s"; : > "$TMP/s/calls"; }
set_() { echo "$2" > "$TMP/s/$1"; }
run() {
    # shellcheck disable=SC2016
    PATH="$TMP/bin:$PATH" STUB_DIR="$TMP/s" FRESH_CI_WAIT=${FRESH_CI_WAIT_CASE:-0} FRESH_CI_TRIES=3\
        "$BASH" -c 'echo $$ > "$STUB_DIR/pid"; exec "$BASH" "$@"' _ "$SCRIPT" "$@" > "$TMP/out" 2>&1
    rc=$?
}
count() { grep -c "^$1" "$TMP/s/calls"; }
said() { grep -q -- "$1" "$TMP/out"; }
is_open() { [ "$(cat "$TMP/s/state" 2>/dev/null || echo OPEN)" = OPEN ]; }

fresh_case; set_ old_run 'completed "failure" 2030-01-01T00:00:00Z'; run 7
check "fresh merge commit: one cycle" [ "$rc:$(count 'pr close')" = 0:1 ]
check "names the run and the main commit" said 'new run 11 (id 101) tests main 2222222222222222222222222222222222222222'

fresh_case; set_ other_run 100; set_ old_base tip; set_ old_run 'in_progress null 2030-01-03T00:00:00Z'; run 7
check "a different PR on this head does not block the request" [ "$rc:$(count 'pr close')" = 0:1 ]
fresh_case; set_ other_run 101; run 7
check "a different PR's run is never reported as ours" [ "$rc:$(grep -c 'no new CI run appeared' "$TMP/out")" = 1:1 ]
fresh_case; : > "$TMP/s/unreadable"; run 7
check "an unreadable merge commit stops before closing" [ "$rc:$(count 'pr close')" = 1:0 ]
check "the unreadable merge commit is named" said 'cannot read merge commit aaaa'
fresh_case; set_ merge stale; : > "$TMP/s/unreadable"; run 7
check "an unreadable rebuilt commit stops before the second close" [ "$rc:$(count 'pr close')" = 1:1 ]
check "the failed read stops polling" [ "$(grep -c 'cannot read merge commit aaaa' "$TMP/out"):$(grep -c 'no merge commit' "$TMP/out")" = 1:0 ]

fresh_case; set_ merge stale; run 7
check "stale merge commit: two cycles" [ "$rc:$(count 'pr close')" = 0:2 ]
check "takes the second cycle's run" said 'new run 12 (id 102) tests main 2222'
check "no cancel, label or review call" [ "$(grep -cE '^(run |pr (edit|review|merge))|cancel' "$TMP/s/calls")" = 0 ]

fresh_case; set_ reopen_fails 4; run 7
check "failed reopens are retried" [ "$rc:$(count 'pr reopen')" = 0:5 ]
check "PR ends open" is_open

fresh_case; : > "$TMP/s/close_errors"; run 7
check "close that errors but closed: reported" [ "$rc" = 1 ]
check "PR ends open after it" is_open

fresh_case; : > "$TMP/s/signal"; set_ reopen_fails 2; run 7
check "TERM in the middle: PR ends open" is_open
check "TERM in the middle: reopen went on" [ "$(count 'pr reopen')" = 4 ]

fresh_case; : > "$TMP/s/signal"; set_ merge stale; run 7 8
check "TERM in the middle: no second cycle, no next PR, non-zero" [ "$rc:$(count 'pr close'):$(count 'pr view 8')" = 1:1:0 ]

fresh_case; : > "$TMP/s/no_log"; : > "$TMP/s/cancel_later"; run 7
check "new run cancelled later, none after it: not a success" [ "$rc:$(grep -c 'no new CI run appeared' "$TMP/out")" = 1:1 ]

fresh_case; set_ merge stale; set_ rebuild_after 4; set_ head_moves_after 4; run 7
check "head moved during the wait: refused before the second close" [ "$rc:$(count 'pr close'):$(grep -c 'head changed' "$TMP/out")" = 1:1:1 ]

fresh_case; : > "$TMP/s/merged_at_close"; run 7
check "merged at the close: said so, not called open" [ "$rc:$(grep -c 'merged while working' "$TMP/out"):$(grep -c 'PR is open' "$TMP/out")" = 1:1:0 ]
fresh_case; set_ merge stale; set_ rebuild_after 999; set_ merged_after 4; run 7
check "merged during the wait: stops, not waited for" [ "$rc:$(grep -c 'merged while working' "$TMP/out"):$(grep -c 'no merge commit' "$TMP/out")" = 1:1:0 ]

fresh_case; : > "$TMP/s/late_close"; run 7
check "close cut off, GitHub carries it out late: PR ends open" is_open
fresh_case; set_ closed_after 3; run 7
check "closed again after the reopen: said, with the command" said 'THE PR IS CLOSED.*gh pr reopen 7 --repo o/r'
fresh_case; : > "$TMP/s/no_log"; : > "$TMP/s/cancel_later"; set_ closed_after 4; run 7
check "closed when no run appeared: not called open" said 'THE PR IS CLOSED.*gh pr reopen 7 --repo o/r'
fresh_case; : > "$TMP/s/no_log"; set_ list_fails_after 3; run 7
check "last list of runs fails: says so, not that none appeared" [ "$rc:$(grep -c 'could not be read' "$TMP/out"):$(grep -c 'no new CI run' "$TMP/out")" = 1:1:0 ]
fresh_case; set_ merge stale; set_ lag 2; set_ main_moves_after 2; set_ no_log_id 102; run 7
check "main moves while polling: names the main of the reopen" said 'new run 12 (id 102); log not readable yet, its merge commit was on main 2222'
fresh_case; set_ merge stale; set_ rebuild_after 999; set_ head_moves_after 4; run 7
check "push without a new merge commit: head change, not a time limit" [ "$rc:$(grep -c 'head changed' "$TMP/out"):$(grep -c 'no merge commit' "$TMP/out")" = 1:1:0 ]

fresh_case; : > "$TMP/s/signal"; set_ reopen_fails 300; FRESH_CI_REOPEN_SECS=0 run 7 8
check "reopen refused for good: gives up" [ "$rc:$(count 'pr reopen')" = 1:1 ]
check "says the PR is closed, and how to reopen" said 'PR 7: THE PR IS CLOSED.*gh pr reopen 7 --repo o/r'
check "the next PR is not started" [ "$(count 'pr view 8')" = 0 ]

fresh_case; set_ merge stale; set_ lag 2; run 7
check "first cycle's run listed late: waits for the second's" [ "$rc:$(count 'pr close')" = 0:2 ]
check "names the second run" said 'new run 12 (id 102) tests main 2222'

fresh_case; FRESH_CI_WAIT_CASE=0.5 run 7
check "a wait that is not a whole number is usage" [ "$rc:$(count 'pr close')" = 64:0 ]

fresh_case; set_ unknown_views 2; set_ mergeable CONFLICTING; run 7
check "conflict GitHub has not computed yet: waits, refuses" [ "$rc:$(count 'pr close')" = 1:0 ]
fresh_case; set_ unknown_views 999; run 7
check "mergeability never computed: refuses" [ "$rc:$(count 'pr close')" = 1:0 ]
fresh_case; set_ unknown_views 1; run 7
check "mergeability computed late: goes on" [ "$rc:$(count 'pr close')" = 0:1 ]

refuses() {
    run 7
    if [ "$rc" = 1 ] && [ "$(count 'pr close')" = 0 ] && said "$2"; then ok "refuses: $1"; else bad "refuses: $1"; fi
}
fresh_case; set_ state CLOSED; refuses "not open" 'not open'
fresh_case; set_ state MERGED; refuses "merged" 'not open'
fresh_case; set_ base dev; refuses "base not main" 'not main'
fresh_case; : > "$TMP/s/auto"; refuses "auto-merge armed" 'auto-merge'
fresh_case; set_ head_moves_after 1; refuses "head moved" 'head changed'
fresh_case; set_ old_base tip; set_ old_run 'in_progress null 2030-01-03T00:00:00Z'; refuses "running on today's main" 'already running'
fresh_case; set_ old_base tip; set_ old_run 'completed "success" 2030-01-03T00:00:00Z'; refuses "green on today's main" 'already green'
fresh_case; : > "$TMP/s/no_log"; set_ old_run 'queued null 2030-01-03T00:00:00Z'; refuses "queued run with no log" 'may be on'

fresh_case; set_ old_run 'completed "success" 2030-01-03T00:00:00Z'; run 7
check "green on an older main does not refuse" [ "$rc:$(count 'pr close')" = 0:1 ]

fresh_case; set_ merge stale; run --dry-run 7
check "dry run shows the steps" said 'would close, reopen, wait'
check "dry run changes nothing" [ "$rc:$(count 'pr close'):$(count 'pr reopen')" = 0:0:0 ]

fresh_case; set_ state7 CLOSED; run 7 8
check "a refused PR does not stop the next" [ "$rc:$(count 'pr close 8')" = 1:1 ]
check "and the next gets its run" said 'PR 8: new run'

fresh_case; run x
check "bad argument is usage" [ "$rc" = 64 ]

[ "$fails" -eq 0 ] || { echo "test-fresh-ci: $fails failed"; exit 1; }
echo "test-fresh-ci: all passed"
