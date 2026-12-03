#!/usr/bin/env bash
# shellcheck disable=SC2015  # A && B || C is intentional in the pass/fail reporting lines, as in test-brief-lint.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SUT="${NEXT_DISPATCH:-$HERE/next-dispatchable.sh}"
KP=HIMMEL
HOLDS_PY="$HERE/holds.py"
# shellcheck source=scripts/lib/git-clean.sh
. "$HERE/../../lib/git-clean.sh" || exit 1
git_env_scrub
# shellcheck source=scripts/lib/prim.sh
. "$HERE/../../lib/prim.sh" || exit 1
WORK=$1
fixture_mirror="$WORK/jira-mirror/$KP"
REAL_HOME=$2
fails=$3
M=$4
CGM=$5
WORKER=$6
sf1=$7
TAB=$'\t'
# shellcheck source=scripts/handover/chief-kit/testlib-next-dispatchable-fixtures.sh
. "$HERE/testlib-next-dispatchable-fixtures.sh" || exit 1

Q6="$WORK/q6"; mkdir -p "$Q6/realbin" "$Q6/envroot"
printf '{"schema":1,"workers":[]}\n' > "$Q6/fleet.json"
printf '#!/usr/bin/env bash\necho reached >> "%s"\nexit 1\n' "$Q6/real-gh-reached" > "$Q6/realbin/gh"
cat > "$WORK/gh-q" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$Q_LOG"
mode="${Q_MODE:-healthy}"
probe=0; case "$*" in *rateLimit* | "api -i user"*) probe=1 ;; esac
bucket=graphql; [ "$1" = api ] && case "$*" in *graphql*) ;; *) bucket=core ;; esac
if [ "$probe" = 1 ]; then
    [ "$mode" = hung ] && exec -a "q6-sleep-${Q_TAG:-none}" sleep 60
    rem=4000
    case "$mode:$bucket" in gql-out:graphql | rest-out:core | secondary:*) rem=0 ;; esac
    printf 'HTTP/2.0 200 OK\r\nX-Ratelimit-Remaining: %s\r\nX-Ratelimit-Reset: %s\r\n' "$rem" "${Q_RESET:-$(($(date +%s) + 1800))}"
    [ "$mode" != secondary ] || printf 'Retry-After: 60\r\n'
    printf '\r\n{}\n'
    [ "$rem" != 0 ] || exit 1
    exit 0
fi
calls=$(grep -cv -e rateLimit -e 'api -i user' "$Q_LOG")
case "$mode" in
    gql-out | secondary) [ "$bucket" = graphql ] && { echo 'GraphQL: API rate limit already exceeded for user ID 1.' >&2; exit 1; } ;;
    rest-out) [ "$bucket" = core ] && { echo 'gh: API rate limit exceeded for user ID 1. (HTTP 403)' >&2; exit 1; } ;;
    hung-after-probe) exec -a "q6-sleep-${Q_TAG:-none}" sleep 60 ;;
    files-out) case "$*" in */files*) echo 'gh: API rate limit exceeded for user ID 1. (HTTP 403)' >&2; exit 1 ;; esac ;;
    view-out) [ "$1 $2" = "pr view" ] && { echo 'GraphQL: API rate limit already exceeded for user ID 1.' >&2; exit 1; } ;;
    from-third) [ "$calls" -ge 3 ] && { echo 'GraphQL: API rate limit already exceeded for user ID 1.' >&2; exit 1; } ;;
    files-one) case "$*" in
        */pulls/4602/files*) echo 'gh: boom' >&2; exit 1 ;;
        *merged*) ;;
        *headRefName*) printf '4603\tfix(x): a late change\tfix/q6-late\n' ;;
    esac ;;
esac
case "$1 $2" in
    "pr list") case "$*" in
        *merged*) case "$*" in *"--search ${Q_MERGED:-none} "*) printf 'fix(x): [%s] done\tfix/done\n' "$Q_MERGED" ;; esac ;;
        *headRefName*) printf '4601\tfix(x): an open change\tfix/q6-open\n4602\tfix(x): another open change\tfix/q6-other\n' ;;
        *) if [ "$mode" = files-out ]; then
               printf '%s\n' 4601 4602 4603 4604 4605 4606 4607 4608 4609
           else printf '4601\n4602\n'; fi ;;
    esac ;;
    "api "*) echo scripts/q6/pr-file.sh ;;
esac
exit 0
EOF
cat > "$WORK/classify-q" <<'EOF'
#!/usr/bin/env bash
[ -z "${Q_CLASSIFY_LOG:-}" ] || printf '%s\n' "$*" >> "$Q_CLASSIFY_LOG"
if [ "${Q_CLASSIFY:-ok}" = refuse ]; then echo 'GraphQL: API rate limit already exceeded for user ID 1.' >&2; exit 0; fi
[ "${Q_CLASSIFY:-ok}" != hang ] || exec sleep 60
for k in "$@"; do printf '%s\tLOCAL-NATIVE\tstub\n' "$k"; done
EOF
chmod +x "$WORK/gh-q" "$WORK/classify-q" "$Q6/realbin/gh" || exit 1
Q6M="$WORK/q6m/HIMMEL"; mkdir -p "$Q6M"
M_SAVE="$M"; M="$Q6M"
mk HIMMEL-9801 "To Do" High '[]' '["v1.0.1"]' '[]' "a free pool ticket" "Edit scripts/q6/free-a.sh only."
mk HIMMEL-9802 "In Progress" High '[]' '["v1.0.1"]' '[]' "in work, nobody holds it" "Edit scripts/q6/resume-b.sh only."
M="$M_SAVE"
cp "$fixture_mirror.versions.tsv" "$WORK/q6m/HIMMEL.versions.tsv"
q6run() {
    local mode="$1" t0 envs=()
    shift
    while [ "$#" -gt 0 ] && [ "$1" != -- ]; do envs+=("$1"); shift; done
    [ "${1:-}" != -- ] || shift
    Q6Q="$(TMPDIR="$Q6" tmpdir)" || { fail "T6: could not create the quota directory"; return 1; }; : > "$Q6/log"; : > "$Q6/classify.log"; rm -f "$Q6/real-gh-reached"
    t0=$(date +%s)
    Q6_OUT="$(env -u himmel_github_token_vm2 PATH="$Q6/realbin:$PATH" HIMMEL_QUOTA_DIR="$Q6Q" GH_READ_ENV_ROOT="$Q6/envroot" GHQ_PROBE_TIMEOUT=2 \
        Q_MODE="$mode" Q_LOG="$Q6/log" Q_CLASSIFY_LOG="$Q6/classify.log" NEXT_DISPATCH_MIRROR="$Q6M" NEXT_DISPATCH_GH_CMD="$WORK/gh-q" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify-q" \
        ${envs[@]+"${envs[@]}"} timeout -k 2 40 bash "$SUT" --top 4 --workers-from "$Q6/fleet.json" "$@" 2>/dev/null)"; Q6_RC=$?  # gnu-ok: the chief kit is Linux-only
    Q6_SECS=$(( $(date +%s) - t0 ))
}
q6_paused() {
    [ "$Q6_RC" = 0 ] && pass "T6 $1: rc 0" || fail "T6 $1: rc 0 (got $Q6_RC after ${Q6_SECS}s)"
    has "T6 $1: line 1 is # $2" "$(printf '%s\n' "$Q6_OUT" | sed -n 1p)" "# $2 "
    lacks "T6 $1: no POOL-EMPTY" "$Q6_OUT" "POOL-EMPTY"
    lacks "T6 $1: no RESUME row" "$Q6_OUT" "HIMMEL-9802"
    [ ! -e "$Q6/real-gh-reached" ] && pass "T6 $1: no real gh on PATH was reached" || fail "T6 $1: a gh on PATH was reached"
}
q6run rest-out -- --priority-pool-only
q6_paused "rest-out (core probe at 0)" quota-pause
has "T6 rest-out: the line names the core bucket" "$Q6_OUT" "QUOTA-PAUSE github core token=main"
require_ok "core pause log" grep_matches -vxF -e 'api -i user' -e 'api -i graphql -f query={rateLimit{remaining}}' "$Q6/log" || exit 1
check "T6 I2 rest-out: a paused run makes no call but the probes" "" "$RESULT_OUT"
q6run gql-out -- --priority-pool-only
q6_paused "gql-out (graphql probe at 0)" quota-pause
has "T6 gql-out: the line names the graphql bucket" "$Q6_OUT" "QUOTA-PAUSE github graphql token=main"
[ "$(grep -cv -e rateLimit -e 'api -i user' "$Q6/log")" = 0 ] && pass "T6 I2 gql-out: a paused run makes no call but the probes" || fail "T6 I2 gql-out: a paused run makes no call but the probes ($(grep -v -e rateLimit -e 'api -i user' "$Q6/log" | head -3))"
q6run secondary -- --priority-pool-only
q6_paused "secondary (Retry-After at the probe)" quota-pause
has "T6 secondary: the first refused gate's line is the one printed" "$(printf '%s\n' "$Q6_OUT" | sed -n 1p)" "QUOTA-PAUSE github graphql "
q6run hung -- --priority-pool-only
q6_paused "hung (a probe times out)" gh-stall
[ "$Q6_SECS" -le 15 ] && pass "T6 hung: a timed-out probe pauses at once (${Q6_SECS}s)" || fail "T6 hung: a timed-out probe pauses at once (${Q6_SECS}s)"
q6run hung-after-probe NEXT_DISPATCH_GH_TIMEOUT=2 -- --priority-pool-only
q6_paused "hung-after-probe (a list read times out)" gh-stall
[ "$Q6_SECS" -le 15 ] && pass "T6 hung-after-probe: the stalled run ends inside its bound (${Q6_SECS}s)" || fail "T6 hung-after-probe: the stalled run ends inside its bound (${Q6_SECS}s)"
q6run hung-after-probe NEXT_DISPATCH_DEADLINE=4 -- --priority-pool-only
q6_paused "hung-after-probe cut by NEXT_DISPATCH_DEADLINE" gh-stall
[ "$Q6_SECS" -le 15 ] && pass "T6 deadline: a scaled NEXT_DISPATCH_DEADLINE cuts the run (${Q6_SECS}s)" || fail "T6 deadline: a scaled NEXT_DISPATCH_DEADLINE cuts the run (${Q6_SECS}s)"
q6run from-third -- --priority-pool-only
q6_paused "a gh that refuses from its third call" quota-pause
q6run healthy Q_CLASSIFY=refuse -- --priority-pool-only
q6_paused "a refusal only during classification" quota-pause
q6run healthy Q_CLASSIFY=hang NEXT_DISPATCH_GH_TIMEOUT=2 -- --priority-pool-only
q6_paused "a classification that times out" gh-stall
q6run gql-out -- --resume-only
q6_paused "gql-out --resume-only" quota-pause
check "T6 gql-out --resume-only: stdout is one line" 1 "$(printf '%s\n' "$Q6_OUT" | grep -c .)"
q6run files-out -- --priority-pool-only
q6_paused "a refused PR files read with nine open PRs" quota-pause
q6_after_refusal() {
    awk -v last="$1" '
        $0 == "api -i user" || $0 == "api -i graphql -f query={rateLimit{remaining}}" { next }
        /\/files([[:space:]]|$)/ {
            pr = $0; sub(/^.*\/pulls\//, "", pr); sub(/\/files.*$/, "", pr)
            if (pr !~ /^460[1-8]$/ || pr + 0 > last || seen[pr]++) print
            refused = 1
            next
        }
        refused { print }
        END { if (!refused) print "no PR files request reached the refusing stub" }
    ' "$Q6/log"
}
q6_after=$(q6_after_refusal 4608) || exit 1
q6_original_sut=$SUT
awk '
    /^HERE=/ && sub(/\$\{BASH_SOURCE\[0\]\}/, "${Q6_ORIGINAL_SUT:?}") { here++ }
    $0 == "        with ThreadPoolExecutor(max_workers=min(8, len(pr_nums))) as pool:" {
        sub(/min\(8, len\(pr_nums\)\)/, "1"); pool++
    }
    { print }
    END { if (here != 1 || pool != 1) exit 1 }
' "$SUT" > "$Q6/serial-dispatch.sh" || { fail "could not isolate the PR files pool"; exit 1; }
SUT="$Q6/serial-dispatch.sh" q6run files-out Q6_ORIGINAL_SUT="$q6_original_sut" -- --priority-pool-only || exit 1
q6_serial_after=$(q6_after_refusal 4601) || exit 1
if [ "$Q6_RC" = 0 ] && [[ "$Q6_OUT" == '# quota-pause QUOTA-PAUSE '* ]] && [ ! -e "$Q6/real-gh-reached" ] && [ -z "$q6_after$q6_serial_after" ]; then
    pass "T6 fail-fast: no other gh read follows a refused PR files read"
else
    fail "T6 fail-fast: no other gh read follows a refused PR files read (parallel: $q6_after; serial: $q6_serial_after; rc=$Q6_RC)"
fi
mkdir -p "$Q6/state/workers"
printf '{"ts":"t","event":"merge","key":"HIMMEL-9802","pr":"4700","contract":"no","result":"noop"}\n' > "$Q6/state/status-events.jsonl"
q6run view-out -- --priority-pool-only --workers-dir "$Q6/state/workers"
q6_paused "a refused merged-PR body read" quota-pause
[ ! -s "$Q6/classify.log" ] && pass "T6 classification is skipped once a read was refused" || fail "T6 classification is skipped once a read was refused (classifier ran: $(head -2 "$Q6/classify.log"))"
q6run healthy -- --priority-pool-only --workers-dir "$Q6/state/workers"
[ -s "$Q6/classify.log" ] && pass "T6 RED control: with no refusal the classifier runs" || fail "T6 RED control: with no refusal the classifier runs"
q6_tree() { local c; for c in $(pgrep -P "$1" 2> /dev/null); do printf '%s\n' "$c"; q6_tree "$c"; done; }
Q6T="q6term$$"
Q6Q="$(TMPDIR="$Q6" tmpdir)" || fail "T6: could not create the quota directory"
env -u himmel_github_token_vm2 PATH="$Q6/realbin:$PATH" HIMMEL_QUOTA_DIR="$Q6Q" GH_READ_ENV_ROOT="$Q6/envroot" GHQ_PROBE_TIMEOUT=2 \
    Q_MODE=hung-after-probe Q_TAG="$Q6T" Q_LOG="$Q6/log" NEXT_DISPATCH_MIRROR="$Q6M" NEXT_DISPATCH_GH_CMD="$WORK/gh-q" \
    NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify-q" NEXT_DISPATCH_DEADLINE=120 bash "$SUT" --top 4 --workers-from "$Q6/fleet.json" > /dev/null 2>&1 &
q6pid=$!
for _ in $(seq 50); do pgrep -f "q6-sleep-$Q6T" > /dev/null && break; sleep 0.2; done
q6_kids="$(q6_tree "$q6pid")"
pgrep -f "q6-sleep-$Q6T" > /dev/null && [ -n "$q6_kids" ] && pass "T6 TERM control: the run reached its hung gh read" || fail "T6 TERM control: the run reached its hung gh read"
kill -TERM "$q6pid" 2> /dev/null; wait "$q6pid" 2> /dev/null
sleep 3
q6_alive=""
for q6k in $q6_kids; do kill -0 "$q6k" 2> /dev/null && q6_alive="$q6_alive $q6k"; done
[ -z "$q6_alive" ] && ! pgrep -f "q6-sleep-$Q6T" > /dev/null && pass "T6 TERM: a killed run leaves no gh read and no python behind" || fail "T6 TERM: a killed run leaves no gh read and no python behind (still alive:$q6_alive)"
for q6k in $q6_alive; do kill "$q6k" 2> /dev/null; done
pkill -f "q6-sleep-$Q6T" 2> /dev/null
Q6H="$WORK/q6home"; mkdir -p "$Q6H"
env -u HIMMEL_QUOTA_DIR -u himmel_github_token_vm2 PATH="$Q6/realbin:$PATH" HOME="$Q6H" GH_READ_ENV_ROOT="$Q6/envroot" Q_LOG="$Q6/log" NEXT_DISPATCH_MIRROR="$Q6M" \
    NEXT_DISPATCH_GH_CMD="$WORK/gh-q" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify-q" bash "$SUT" --top 4 --workers-from "$Q6/fleet.json" > /dev/null || { fail "T6: substitute gh run exited $?"; exit 1; }
[ ! -e "$Q6H/.himmel/state/quota" ] && pass "T6 a run on a substitute gh writes no quota state under HOME" || fail "T6 a run on a substitute gh writes no quota state under HOME ($(find "$Q6H/.himmel/state/quota" 2>&1 | head -3))"
q6run healthy NEXT_DISPATCH_GH_TIMEOUT=abc -- --priority-pool-only
has "T6 a non-integer NEXT_DISPATCH_GH_TIMEOUT keeps each read's own bound" "$Q6_OUT" "LOCAL	HIMMEL-9801"
q6run healthy -- --priority-pool-only
lacks "T6 RED control: a healthy stub prints no quota-pause line" "$Q6_OUT" "# quota-pause"
lacks "T6 RED control: a healthy stub prints no gh-stall line" "$Q6_OUT" "# gh-stall"
has "T6 RED control: a healthy stub lists the pool row" "$Q6_OUT" "LOCAL	HIMMEL-9801"
has "T6 RED control: a healthy stub lists the RESUME row" "$Q6_OUT" "RESUME	HIMMEL-9802"
q6_healthy="$Q6_OUT"
q6run healthy -- --priority-pool-only
[ "$Q6_OUT" = "$q6_healthy" ] && pass "T6 RED control: two healthy runs print the same bytes" || fail "T6 RED control: two healthy runs print the same bytes"

Q7="$WORK/q7"; Q7M="$WORK/q7m/HIMMEL"; mkdir -p "$Q7" "$Q7M"
M_SAVE="$M"; M="$Q7M"
mk HIMMEL-9811 "To Do" High '[]' '["v1.0.1"]' '[]' "stale a" "Edit scripts/q7/a.sh only."
mk HIMMEL-9812 "To Do" High '[]' '["v1.0.1"]' '[]' "stale b" "Edit scripts/q7/b.sh only."
mk HIMMEL-9813 "To Do" High '[]' '["v1.0.1"]' '[]' "stale c" "Edit scripts/q7/c.sh only."
mk HIMMEL-9814 "To Do" High '[]' '["v1.0.1"]' '[]' "no scope" "Do something nice."
mk HIMMEL-9815 "In Progress" High '[]' '["v1.0.1"]' '[]' "in work" "Edit scripts/q7/d.sh only."
mk HIMMEL-9816 "IN CI" High '[]' '["v1.0.1"]' '[]' "in ci" "Edit scripts/q7/e.sh only."
mk HIMMEL-9817 "To Do" High '[]' '["v1.0.1"]' '["blocked by HIMMEL-9815"]' "blocked in the mirror" "Edit scripts/q7/f.sh only."
M="$M_SAVE"
cp "$fixture_mirror.versions.tsv" "$WORK/q7m/HIMMEL.versions.tsv"
q7run() { local mode="$1"; shift; q6run "$mode" NEXT_DISPATCH_MIRROR="$Q7M" "$@"; }
q7line() { printf '%s\n' "$Q6_OUT" | sed -n "$1p"; }
q7rows() { printf '%s\n' "$Q6_OUT" | grep -c "$(printf '\tstale-gh$')"; }
q7keys() { printf '%s\n' "$Q6_OUT" | grep "$(printf '\tstale-gh$')" | cut -f2 | sort | tr '\n' ' '; }
Q7_THREE='HIMMEL-9811 HIMMEL-9812 HIMMEL-9813 '
Q7_SKIPPED='# stale-gh rows=3 skipped=open-prs,merged-prs,merge-rows,classify,resume,live-blockers prs=none'
q7_three() {
    check "10222 $1: rc 0" 0 "$Q6_RC"
    check "10222 $1: line 2 names the stale pass" "$Q7_SKIPPED" "$(q7line 2)"
    check "10222 $1: exactly the three startable tickets" "$Q7_THREE" "$(q7keys)"
}
q7_one() {
    check "10222 $1: rc 0" 0 "$Q6_RC"
    check "10222 $1: one line" "$2" "$Q6_OUT"
}
q7_never() {
    local w body
    body="$(printf '%s\n' "$Q6_OUT" | sed 1d | grep -v '^# stale-gh ')"
    for w in RESUME MERGED-NOT-CLOSED RESUME-HELD HANDED-OFF OWED NEEDS-CHIEF-NOTE SERIES-ORPHAN STACKABLE 'SERIES ' POOL-EMPTY NEXT-TIER '# next-dispatchable:' '# pool=' '# resume=' '# intake' '# dropped from' '# disposition' '# scope-batch' 'open PRs unknown'; do
        lacks "10222 $1: no $w" "$body" "$w"
    done
}

q7_stall_line='# gh-stall GH-STALL github read timed out after 2s token=main caller=next-dispatchable nothing-was-judged'
q7_quota_line='# quota-pause QUOTA-PAUSE github graphql token=main remaining=0 floor=500 reset=unknown caller=next-dispatchable nothing-was-judged'
q7run hung-after-probe NEXT_DISPATCH_GH_TIMEOUT=2 NEXT_DISPATCH_STALE_BUDGET=0 -- --priority-pool-only
check "10222 stale-off: budget 0 prints exactly today's one line" "$q7_stall_line" "$Q6_OUT"
q7run hung-after-probe NEXT_DISPATCH_GH_TIMEOUT=2 -- --priority-pool-only
q7_three stale-stall
check "10222 stale-stall: line 1 keeps its bytes" "$q7_stall_line" "$(q7line 1)"
check "10222 stale-stall: three rows end stale-gh" 3 "$(q7rows)"
has "10222 stale-stall: a LOCAL? row" "$Q6_OUT" "LOCAL?	HIMMEL-9811	"
check "10222 stale-noscope: no scope and a mirror blocker list nothing, the scoped tickets list" "$Q7_THREE" "$(q7keys)"
check "10222 stale-order: line 3 is the mirror age" '# source mirror_age_min=' "$(q7line 3 | sed 's/[-0-9]*$//')"
check "10222 stale-order: one stale-gh header line" 1 "$(printf '%s\n' "$Q6_OUT" | grep -c '^# stale-gh ')"
check "10222 stale-nogh: no gh call after the stalled one" 1 "$(grep -cv -e rateLimit -e 'api -i user' "$Q6/log")"
[ ! -s "$Q6/classify.log" ] && pass "10222 stale-nogh: the classifier never ran" || fail "10222 stale-nogh: the classifier never ran ($(head -2 "$Q6/classify.log"))"
require_ok tick_counts bash "$HERE/tick.sh" --pool-dispositions <<< "$Q6_OUT" || exit 1
tick_counts=$RESULT_OUT
has "10222 stale-tick: the tick reads no counts from a stale output" "$tick_counts" "# pool-counts ?"
q7run hung-after-probe NEXT_DISPATCH_GH_TIMEOUT=2 -- --priority-pool-only --dispositions
q7_never stale-noresume
check "10222 stale-noresume: the IN CI ticket is not listed" "$Q7_THREE" "$(q7keys)"
q7run hung-after-probe NEXT_DISPATCH_GH_TIMEOUT=2 -- --priority-pool-only --queue
q7_three "11191 QS stale-queue"
lacks "11191 QS stale-queue: a stale pass prints no queue line" "$Q6_OUT" "# queue"
q7run healthy Q_MERGED=HIMMEL-9816 -- --priority-pool-only
has "10222 stale-noresume control: a healthy run calls it merged-not-closed" "$Q6_OUT" "MERGED-NOT-CLOSED	HIMMEL-9816"
lacks "10222 stale-negative: a healthy run has no stale-gh" "$Q6_OUT" "stale-gh"

q7run gql-out Q_RESET=1 NEXT_DISPATCH_STALE_BUDGET=0 -- --priority-pool-only
check "10222 stale-off: the quota line is today's one line too" "$q7_quota_line" "$Q6_OUT"
mkdir -p "$Q7/no-tmp"
q7run gql-out Q_RESET=1 TMPDIR="$Q7/no-tmp/missing" -- --priority-pool-only
q7_one stale-no-tmp "$q7_quota_line"
q7run gql-out Q_RESET=1 -- --priority-pool-only
q7_three stale-quota
check "10222 stale-quota: line 1 keeps its bytes" "$q7_quota_line" "$(q7line 1)"
check "10222 stale-quota: no gh call but the probes" 0 "$(grep -cv -e rateLimit -e 'api -i user' "$Q6/log")"

q7run hung-after-probe NEXT_DISPATCH_DEADLINE=20 NEXT_DISPATCH_STALE_BUDGET=8 -- --priority-pool-only --dispositions --scope-batch "$Q7/batch-cut.txt"
q7_three stale-cut
[ ! -e "$Q7/batch-cut.txt" ] && pass "10222 stale-cut: a run cut at the PR read wrote no batch" || fail "10222 stale-cut: a run cut at the PR read wrote no batch"
has "10222 stale-cut: the cut names the GitHub pass's bound" "$(q7line 1)" "after 12s"
[ "$Q6_SECS" -le 25 ] && pass "10222 stale-cut: ends inside 25s (${Q6_SECS}s)" || fail "10222 stale-cut: ends inside 25s (${Q6_SECS}s)"
q7run hung-after-probe NEXT_DISPATCH_DEADLINE=10 -- --priority-pool-only
has "10222 stale-small: a 10s deadline cuts the GitHub pass at 5s" "$(q7line 1)" "after 5s"
[ "$Q6_SECS" -le 12 ] && pass "10222 stale-small: ends inside 12s (${Q6_SECS}s)" || fail "10222 stale-small: ends inside 12s (${Q6_SECS}s)"
q7run hung-after-probe NEXT_DISPATCH_DEADLINE=21 NEXT_DISPATCH_STALE_BUDGET=20 -- --priority-pool-only
has "10222 stale-monotonic: a budget over half is halved" "$(q7line 1)" "after 11s"
q7run hung-after-probe NEXT_DISPATCH_DEADLINE=09 -- --priority-pool-only
has "10222 stale-leading-zero: a deadline of 09 is nine seconds" "$(q7line 1)" "after 5s"
q7run hung-after-probe NEXT_DISPATCH_DEADLINE=2 -- --priority-pool-only
has "10222 stale-floor: d=2 cuts at 1s" "$(q7line 1)" "after 1s"
q7run hung-after-probe NEXT_DISPATCH_DEADLINE=1 -- --priority-pool-only
has "10222 stale-floor: d=1 never cuts below 1s" "$(q7line 1)" "after 1s"
check "10222 stale-floor: d=1 has no time for a stale pass" 1 "$(printf '%s\n' "$Q6_OUT" | grep -c .)"
q7run gql-out Q_RESET=1 NEXT_DISPATCH_DEADLINE=0 -- --priority-pool-only
q7_three stale-nodeadline
q7run gql-out Q_RESET=1 -- --priority-pool-only --dispositions --scope-batch "$Q7/batch-pre.txt"
q7_three stale-dispo-pre
q7_never stale-dispo-pre
[ ! -e "$Q7/batch-pre.txt" ] && pass "10222 stale-dispo-pre: the stale pass writes no batch" || fail "10222 stale-dispo-pre: the stale pass writes no batch"
q7run hung-after-probe NEXT_DISPATCH_GH_TIMEOUT=2 -- --priority-pool-only --dispositions --scope-batch "$Q7/batch-mid.txt"
q7_three stale-dispo-mid
q7_never stale-dispo-mid
[ -e "$Q7/batch-mid.txt" ] && pass "10222 stale-dispo-mid: the flagged GitHub pass had written its batch, as before" || fail "10222 stale-dispo-mid: the flagged GitHub pass had written its batch"
q7run hung-after-probe NEXT_DISPATCH_GH_TIMEOUT=2 -- --why-ticket HIMMEL-9811
lacks "10222 stale-why-ticket: --why-ticket has no stale pass" "$Q6_OUT" "stale-gh"

Q7D="$WORK/q7d/HIMMEL"; mkdir -p "$Q7D"; cp "$WORK/q7m/HIMMEL.versions.tsv" "$WORK/q7d/HIMMEL.versions.tsv"
M_SAVE="$M"; M="$Q7D"; mk HIMMEL-9820 "To Do" High '[]' '["v1.0.1"]' '[]' "core stale" "Edit scripts/q7/core.sh only."; M="$M_SAVE"
printf 'CORE HIMMEL-9820 label core\n' > "$CG/core/HIMMEL-9820"; printf 'NO-SPEC HIMMEL-9820\n' > "$CG/spec/HIMMEL-9820"; rm -f "$CG/mode"
q6run hung-after-probe NEXT_DISPATCH_GH_TIMEOUT=2 NEXT_DISPATCH_MIRROR="$Q7D" NEXT_DISPATCH_JIRA_CLI="$WORK/cg-stub/index.js" -- --priority-pool-only
has "10222 stale-design: a DESIGN row" "$Q6_OUT" "DESIGN	HIMMEL-9820	NO-SPEC	"
check "10222 stale-design: and it ends stale-gh" 1 "$(q7rows)"

Q7S="$WORK/q7s/HIMMEL"; mkdir -p "$Q7S"; cp "$WORK/q7m/HIMMEL.versions.tsv" "$WORK/q7s/HIMMEL.versions.tsv"
M_SAVE="$M"; M="$Q7S"
for n in 9831 9832; do
    mk "HIMMEL-$n" "To Do" High '[]' '["v1.0.1"]' '[]' "family $n" "Edit scripts/q7fam/f$n.sh only."
    sed 's/^type: "Task"/type: "Sub-task"/; s/^parent: null/parent: "HIMMEL-9830"/' "$Q7S/HIMMEL-$n.md" > "$Q7S/HIMMEL-$n.tmp" && mv "$Q7S/HIMMEL-$n.tmp" "$Q7S/HIMMEL-$n.md"
done
M="$M_SAVE"
q6run healthy HIMMEL_FLAG_STACKED_SERIES=1 NEXT_DISPATCH_MIRROR="$Q7S" -- --priority-pool-only
has "10222 stale-series control: a healthy run offers the family" "$Q6_OUT" "SERIES FAMILY "
q6run hung-after-probe NEXT_DISPATCH_GH_TIMEOUT=2 HIMMEL_FLAG_STACKED_SERIES=1 NEXT_DISPATCH_MIRROR="$Q7S" -- --priority-pool-only
has "10222 stale-series: a stale pass ran" "$(q7line 2)" "# stale-gh rows=0 "
lacks "10222 stale-series: and offers no series" "$Q6_OUT" "SERIES "

mkdir -p "$Q7/hold" "$Q7/crash"
cat > "$Q7/hold/index.js" <<'JSEOF'
require('child_process').spawnSync('bash', ['-c', 'exec -a "q7-stale-' + process.env.Q7_TAG + '" sleep 60'], { stdio: 'ignore' });
JSEOF
printf '%s\n' "process.kill(process.ppid, 'SIGKILL');" > "$Q7/crash/index.js"
q7run gql-out Q_RESET=1 NEXT_DISPATCH_STALE_BUDGET=2 Q7_TAG="cut$$" NEXT_DISPATCH_JIRA_CLI="$Q7/hold/index.js" -- --priority-pool-only
q7_one stale-fail-cut "$q7_quota_line"
[ "$Q6_SECS" -le 10 ] && pass "10222 stale-fail-cut: ends inside 10s (${Q6_SECS}s)" || fail "10222 stale-fail-cut: ends inside 10s (${Q6_SECS}s)"
pkill -f "q7-stale-cut$$" 2> /dev/null
q7run gql-out Q_RESET=1 NEXT_DISPATCH_JIRA_CLI="$Q7/crash/index.js" -- --priority-pool-only
q7_one stale-fail-crash "$q7_quota_line"
Q7T="term$$"
Q6Q="$(TMPDIR="$Q6" tmpdir)" || fail "10222: could not create the quota directory"
env -u himmel_github_token_vm2 PATH="$Q6/realbin:$PATH" HIMMEL_QUOTA_DIR="$Q6Q" GH_READ_ENV_ROOT="$Q6/envroot" GHQ_PROBE_TIMEOUT=2 \
    Q_MODE=gql-out Q_RESET=1 Q7_TAG="$Q7T" Q_LOG="$Q6/log" NEXT_DISPATCH_MIRROR="$Q7M" NEXT_DISPATCH_GH_CMD="$WORK/gh-q" \
    NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify-q" NEXT_DISPATCH_JIRA_CLI="$Q7/hold/index.js" NEXT_DISPATCH_DEADLINE=120 \
    bash "$SUT" --top 4 --workers-from "$Q6/fleet.json" > /dev/null 2>&1 &
q7pid=$!
for _ in $(seq 50); do pgrep -f "q7-stale-$Q7T" > /dev/null && break; sleep 0.2; done
pgrep -f "q7-stale-$Q7T" > /dev/null && pass "10222 stale-term: the stale pass is running" || fail "10222 stale-term: the stale pass is running"
q7_kids="$(q6_tree "$q7pid")"
kill -TERM "$q7pid" 2> /dev/null; wait "$q7pid" 2> /dev/null; q7rc=$?
check "10222 stale-term: rc 143" 143 "$q7rc"
for _ in $(seq 50); do pgrep -f "q7-stale-$Q7T" > /dev/null || break; sleep 0.2; done
q7_alive=""; for q7k in $q7_kids; do kill -0 "$q7k" 2> /dev/null && q7_alive="$q7_alive $q7k"; done
[ -z "$q7_alive" ] && ! pgrep -f "q7-stale-$Q7T" > /dev/null && pass "10222 stale-term: nothing is left behind" || fail "10222 stale-term: nothing is left behind (alive:$q7_alive)"
pkill -f "q7-stale-$Q7T" 2> /dev/null

mkdir -p "$Q7/mr/mirror" "$Q7/mr/state/workers"; cp "$Q7M"/*.md "$Q7/mr/mirror/"; cp "$WORK/q7m/HIMMEL.versions.tsv" "$Q7/mr/mirror.versions.tsv"
M_SAVE="$M"; M="$Q7/mr/mirror"; mk HIMMEL-9818 "To Do" High '[]' '["v1.0.1"]' '[]' "pre-merge" "Edit scripts/q7/g.sh only."; M="$M_SAVE"
printf '{"ts":"t","event":"merge","key":"HIMMEL-9818","pr":"4801","head":"abc","contract":"yes","stage":"pre-merge","result":"pending"}\n' > "$Q7/mr/state/status-events.jsonl"
printf '#!/usr/bin/env bash\necho "$*" >> "%s"\necho "OPEN abc"\n' "$Q7/mr/calls" > "$Q7/mr/rows-gh"; chmod +x "$Q7/mr/rows-gh"
: > "$Q7/mr/calls"
q6run gql-out Q_RESET=1 NEXT_DISPATCH_MIRROR="$Q7/mr/mirror" MERGE_ROWS_GH="$Q7/mr/rows-gh" -- --priority-pool-only --why --workers-dir "$Q7/mr/state/workers"
check "10222 stale-mergerows: the other startable tickets list" "$Q7_THREE" "$(q7keys)"
has "10222 stale-mergerows: the unconfirmed key is withheld, by name" "$Q6_OUT" "# drop HIMMEL-9818 unconfirmed merge"
check "10222 stale-mergerows: the stale pass asked the helper's gh nothing" "" "$(cat "$Q7/mr/calls")"
q6run healthy NEXT_DISPATCH_MIRROR="$Q7/mr/mirror" MERGE_ROWS_GH="$Q7/mr/rows-gh" -- --priority-pool-only --workers-dir "$Q7/mr/state/workers"
check "10222 stale-mergerows control: a healthy run asks once" 1 "$(grep -c . "$Q7/mr/calls")"

printf '{"schema":1,"workers":[{"label":"N1","doc":"%s/no-such-doc.md"}]}\n' "$Q7" > "$Q7/fleet-bad.json"
q7run hung-after-probe NEXT_DISPATCH_GH_TIMEOUT=2 -- --priority-pool-only --why --workers-from "$Q7/fleet-bad.json"
has "10222 stale-named-unknown: a stale pass still ran" "$(q7line 2)" "# stale-gh rows=0 "
has "10222 stale-named-unknown: it says why" "$Q6_OUT" "# drop HIMMEL-9811 "
lacks "10222 stale-named-unknown: not as an unread PR list" "$Q6_OUT" "open PRs unknown"

# shellcheck disable=SC2016  # the stub body is literal text, expanded when the stub runs
printf '#!/usr/bin/env bash\necho "$*" >> "%s"\nprintf "%%s\\tTask\\tDone\\tx\\n" "$2"\n' "$Q7/jira.calls" > "$Q7/jira-live"; chmod +x "$Q7/jira-live"
: > "$Q7/jira.calls"
q7run gql-out Q_RESET=1 NEXT_DISPATCH_JIRA_CMD="$Q7/jira-live" -- --priority-pool-only
check "10222 stale-nojira: the mirror's blocker holds" "$Q7_THREE" "$(q7keys)"
check "10222 stale-nojira: no live read" "" "$(cat "$Q7/jira.calls")"
q7run healthy NEXT_DISPATCH_JIRA_CMD="$Q7/jira-live" -- --priority-pool-only
has "10222 stale-nojira control: a healthy run reads the blocker" "$(cat "$Q7/jira.calls")" "HIMMEL-9815"

Q7E="$WORK/q7e/HIMMEL"; mkdir -p "$Q7E"; cp "$WORK/q7m/HIMMEL.versions.tsv" "$WORK/q7e/HIMMEL.versions.tsv"; cp "$Q7M/HIMMEL-9814.md" "$Q7E/"
q6run hung-after-probe NEXT_DISPATCH_GH_TIMEOUT=2 NEXT_DISPATCH_MIRROR="$Q7E" -- --priority-pool-only
has "10222 stale-empty: rows=0" "$(q7line 2)" "# stale-gh rows=0 "
q7_never stale-empty
q6run healthy NEXT_DISPATCH_MIRROR="$Q7E" -- --priority-pool-only
has "10222 stale-empty control: a healthy run prints POOL-EMPTY" "$Q6_OUT" "POOL-EMPTY"

SNAP="$Q7/open-prs.json"
snapget() { python3 -I -c 'import json, sys, time
d = json.load(open(sys.argv[1]))
print(eval(sys.argv[2], {"d": d, "p": {str(x["number"]): x for x in d["prs"]}, "time": time}))' "$SNAP" "$1" 2>/dev/null; }
fixture_repo=$(jq -ser 'map(.repo // empty) | unique | if length == 1 then .[0] else error("expected one fixture repository") end' \
    "$HERE/fixtures/wave2-2026-11-09/status-events.jsonl") || exit 1
snapput() {
    python3 -I -c 'import json, sys, time
def pr(n, title, files):
    return {"number": n, "title": title, "head": "fix/h%d" % n, "cross": False, "updatedAt": "2026-01-01T00:00:00Z", "files": files}
prs = [pr(4601, "fix: [HIMMEL-9811] open", []), pr(4602, "fix: other", ["scripts/q7/b.sh"]), pr(4603, "fix: unread", None)]
json.dump({"schema": 1, "at": time.time() - float(sys.argv[2]), "repo": sys.argv[3], "prs": prs}, open(sys.argv[1], "w"))' "$SNAP" "$1" "${2:-$fixture_repo}"; }
rm -f "$SNAP"
q7run healthy NEXT_DISPATCH_PR_SNAPSHOT="$SNAP" -- --priority-pool-only
check "10222 snap-write: schema and repo" "1 $fixture_repo" "$(snapget '"%s %s" % (d["schema"], d["repo"])')"
check "10222 snap-write: both PRs with their files" "['scripts/q6/pr-file.sh'] ['scripts/q6/pr-file.sh']" "$(snapget '"%s %s" % (p["4601"]["files"], p["4602"]["files"])')"
check "10222 snap-write: stamped no later than now" True "$(snapget 'd["at"] <= time.time()')"
snapput -1800; q7at="$(snapget 'd["at"]')"
q7run healthy NEXT_DISPATCH_PR_SNAPSHOT="$SNAP" NEXT_DISPATCH_NOW="$(($(date +%s) + 3600))" -- --priority-pool-only
check "10222 snap-newer: a newer snapshot is left alone" "$q7at" "$(snapget 'd["at"]')"
rm -f "$SNAP"
q7run files-one NEXT_DISPATCH_PR_SNAPSHOT="$SNAP" -- --priority-pool-only
check "10222 snap-null: an unread PR keeps its title with null files" "None fix(x): another open change" "$(snapget '"%s %s" % (p["4602"]["files"], p["4602"]["title"])')"
check "10222 snap-null: a title-list PR the number list lacks has null files" None "$(snapget 'p["4603"]["files"]')"
rm -f "$SNAP"
q7run healthy Q_CLASSIFY=hang NEXT_DISPATCH_GH_TIMEOUT=2 NEXT_DISPATCH_PR_SNAPSHOT="$SNAP" -- --priority-pool-only
has "10222 snap-flagged: the run was flagged" "$(q7line 1)" "# gh-stall"
check "10222 snap-flagged: and still wrote the list" "['4601', '4602']" "$(snapget 'sorted(p)')"
snapput -3600; q7at="$(snapget 'd["at"]')"
q7run healthy NEXT_DISPATCH_PR_SNAPSHOT="$SNAP" -- --priority-pool-only
check "10222 snap-skewed: a file stamped ahead of the clock is replaced" True "$(snapget "d['at'] < $q7at")"
snapput 60; cp "$SNAP" "$Q7/snap-before"
rm -f "$Q7/locked"
command -v flock >/dev/null || { fail "snap-locked requires flock"; exit 1; }
mkfifo "$Q7/unlock" || exit 1
exec 8<> "$Q7/unlock" || exit 1
hold_snapshot_lock() {
    : > "$Q7/locked" && IFS= read -r -t 60 _ <&8
}
with_lock "$SNAP.lock" hold_snapshot_lock &
q7lockpid=$!
for _ in $(seq 50); do [ -e "$Q7/locked" ] && break; sleep 0.2; done
[ -e "$Q7/locked" ] || fail "snap-locked: the holder did not acquire the snapshot lock"
q7run healthy NEXT_DISPATCH_PR_SNAPSHOT="$SNAP" -- --priority-pool-only
check "10222 snap-locked: a held lock leaves the file byte for byte" same "$(cmp -s "$SNAP" "$Q7/snap-before" && echo same || echo changed)"
check "10222 snap-locked: and the run still ends 0" 0 "$Q6_RC"
printf '\n' >&8
wait "$q7lockpid" || fail "snap-locked: the holder did not release the snapshot lock cleanly"
exec 8>&-
q7at="$(snapget 'd["at"]')"
q7run healthy NEXT_DISPATCH_PR_SNAPSHOT="$SNAP" -- --priority-pool-only
check "10222 snap-replace: with the lock free a newer run replaces it" True "$(snapget "d['at'] > $q7at")"
snapput 60
q7run hung-after-probe NEXT_DISPATCH_GH_TIMEOUT=2 NEXT_DISPATCH_PR_SNAPSHOT="$SNAP" -- --priority-pool-only --dispositions
check "10222 snap-own: the key an open PR names is not listed" "HIMMEL-9812 HIMMEL-9813 " "$(q7keys)"
check "10222 snap-own: line 2 says the snapshot's age" 1 "$(q7line 2 | grep -cE 'prs=snapshot:[0-9]+s$')"
q7_never snap-noresume
has "10222 snap-overlap: the snapshot's files overlap" "$Q6_OUT" "# overlap HIMMEL-9812 scripts/q7/b.sh with open PR 4602"
has "10222 snap-overlap: a PR with unread files is named" "$Q6_OUT" "# overlap unknown for PR 4603"
lacks "10222 snap-overlap: no blanket unknown with a fresh file" "$Q6_OUT" "# overlap unknown for open PRs"
for q7case in old future corrupt repo noprs; do
    case "$q7case" in old) snapput 1801 ;; future) snapput -600 ;; corrupt) printf '{nope\n' > "$SNAP" ;; repo) snapput 60 other/repo ;; noprs) printf '{"schema":1,"at":%s,"repo":"%s","prs":{}}\n' "$(date +%s)" "$fixture_repo" > "$SNAP" ;; esac
    q7run hung-after-probe NEXT_DISPATCH_GH_TIMEOUT=2 NEXT_DISPATCH_PR_SNAPSHOT="$SNAP" -- --priority-pool-only
    has "10222 snap-old $q7case: no snapshot is used" "$Q6_OUT" "# overlap unknown for open PRs (no PR snapshot younger than 1800s)"
    has "10222 snap-old $q7case: prs=none" "$(q7line 2)" "prs=none"
done
Q7H="$WORK/q7home"; mkdir -p "$Q7H"
q7run healthy HOME="$Q7H" -- --priority-pool-only
[ "$Q6_RC" = 0 ] || { fail "10222 snap-home: substitute gh run exited $Q6_RC"; exit 1; }
[ ! -e "$Q7H/.himmel/state/next-dispatchable/open-prs.json" ] && pass "10222 snap-home: a substitute gh writes no snapshot under HOME" || fail "10222 snap-home: a substitute gh writes no snapshot under HOME"


T11B="$WORK/t11bin"; mkdir -p "$T11B" "$WORK/t11root"
printf 'himmel_github_token_vm2=ghp_NDREAD0123456789\n' > "$WORK/t11root/.env"
cat > "$T11B/gh" <<'EOF'
#!/usr/bin/env bash
[ "${2:-}" = -i ] || printf '%s %s %s\n' "${GH_TOKEN:-main}" "$1" "$2" >> "$T11_LOG"
if [ -n "${GH_TOKEN:-}" ] && [ -n "${T11_READ401:-}" ]; then echo 'HTTP 401: Bad credentials (https://api.github.com/graphql)' >&2; exit 1; fi
if [ -z "${GH_TOKEN:-}" ] && [ -n "${T11_MAIN_LOW:-}" ] && [ "${2:-}" = -i ]; then
    printf 'HTTP/2.0 200 OK\r\nX-Ratelimit-Remaining: 100\r\nX-Ratelimit-Reset: %s\r\n\r\n{}\n' "$(($(date +%s) + 1800))"
    exit 0
fi
exec "$T11_NEXT" "$@"
EOF
chmod +x "$T11B/gh"
t11run() {
    local root="$1" mode="$2"
    shift 2
    Q6Q="$(TMPDIR="$Q6" tmpdir)" || { fail "T11: could not create the quota directory"; return 1; }; : > "$Q6/log"; : > "$WORK/t11.log"
    T11_OUT="$(env -u himmel_github_token_vm2 -u NEXT_DISPATCH_GH_CMD PATH="$T11B:$PATH" HIMMEL_QUOTA_DIR="$Q6Q" GH_READ_ENV_ROOT="$root" GHQ_PROBE_TIMEOUT=2 \
        Q_MODE="$mode" Q_LOG="$Q6/log" T11_LOG="$WORK/t11.log" T11_NEXT="$WORK/gh-q" NEXT_DISPATCH_MIRROR="$Q6M" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify-q" \
        "$@" timeout -k 2 40 bash "$SUT" --top 4 --workers-from "$Q6/fleet.json" --priority-pool-only 2>/dev/null)"  # gnu-ok: the chief kit is Linux-only
}
t11run "$WORK/t11root" healthy
has "T11: a run with a read token lists the pool row" "$T11_OUT" "LOCAL	HIMMEL-9801"
has "T11: its PR list goes out on the read token" "$(cat "$WORK/t11.log")" "ghp_NDREAD0123456789 pr list"
lacks "T11: and no read rides main" "$(cat "$WORK/t11.log")" "main "
t11run "$WORK/t11root" gql-out
has "T11: the scan gate pauses on the read token's row" "$T11_OUT" "# quota-pause QUOTA-PAUSE github graphql token=read"
[ ! -s "$WORK/t11.log" ] && pass "T11: a paused run makes no read" || fail "T11: a paused run makes no read ($(head -3 "$WORK/t11.log"))"
t11run "$WORK/t11root" from-third
has "T11: a read refused mid-run names the read token" "$T11_OUT" "# quota-pause QUOTA-PAUSE github core token=read"
lacks "T11: and is not retried on main (a scan)" "$(cat "$WORK/t11.log")" "main "
T11T="t11hung$$"
t11run "$WORK/t11root" hung-after-probe Q_TAG="$T11T" NEXT_DISPATCH_GH_TIMEOUT=3
has "T11: a hung read on the read token ends as a gh-stall (the router's bound speaks first)" "$T11_OUT" "# gh-stall GH-STALL github"
sleep 1
! pgrep -f "q6-sleep-$T11T" > /dev/null && pass "T11: and leaves no gh read behind" || fail "T11: and leaves no gh read behind ($(pgrep -af "q6-sleep-$T11T" | head -2))"
pkill -f "q6-sleep-$T11T" 2> /dev/null
t11run "$WORK/t11root" healthy T11_READ401=1 T11_MAIN_LOW=1
has "T11: a read token answering 401 gates on main's row, and main under the floor pauses the run" "$T11_OUT" "# quota-pause QUOTA-PAUSE github graphql token=main remaining=100"
lacks "T11: and no read drains main" "$(cat "$WORK/t11.log")" "main "
t11run "$WORK/t11root" healthy T11_READ401=1
has "T11: with main healthy a 401 read token still lists the pool row" "$T11_OUT" "LOCAL	HIMMEL-9801"
has "T11: its reads go straight out on main" "$(cat "$WORK/t11.log")" "main pr list"
lacks "T11: and no read is first tried on the refused read token" "$(cat "$WORK/t11.log")" "ghp_"
t11run "$Q6/envroot" healthy
has "T11 RED control: with no read token configured the run lists the pool row" "$T11_OUT" "LOCAL	HIMMEL-9801"
has "T11 RED control: its PR list goes out on main, as today" "$(cat "$WORK/t11.log")" "main pr list"
lacks "T11 RED control: no read rides a read token" "$(cat "$WORK/t11.log")" "ghp_"
t11run "$Q6/envroot" gql-out
has "T11 RED control: with no read token the gate pauses on main's row" "$T11_OUT" "# quota-pause QUOTA-PAUSE github graphql token=main"
cat > "$T11B/cr-gh" <<'EOF'
#!/usr/bin/env bash
printf '%s %s %s\n' "${GH_TOKEN:-main}" "$1" "$2" >> "$T11_CR_LOG"
echo '[]'
EOF
chmod +x "$T11B/cr-gh"
: > "$WORK/t11cr.log"
t11run "$WORK/t11root" healthy T11_MAIN_LOW=1 NEXT_DISPATCH_CLASSIFY_CMD= CLOUD_ROUTE_GH_CMD="$T11B/cr-gh" T11_CR_LOG="$WORK/t11cr.log" CLOUD_ROUTE_JIRA_CMD=false
has "T11: with the real classifier on, main under the floor pauses the run although the read rows are ok" "$T11_OUT" "# quota-pause QUOTA-PAUSE github graphql token=main remaining=100"
[ ! -s "$WORK/t11cr.log" ] && pass "T11: and the classifier makes no main read" || fail "T11: and the classifier makes no main read ($(head -3 "$WORK/t11cr.log"))"
: > "$WORK/t11cr.log"
t11run "$WORK/t11root" healthy NEXT_DISPATCH_CLASSIFY_CMD= CLOUD_ROUTE_GH_CMD="$T11B/cr-gh" T11_CR_LOG="$WORK/t11cr.log" CLOUD_ROUTE_JIRA_CMD=false
has "T11 RED control: with main healthy the real classifier runs" "$(cat "$WORK/t11cr.log")" "main pr list"

RK="$WORK/rk"; mkdir -p "$RK/conf" "$RK/cache" "$HOME/.himmel/state/jira-mirror/CONFKEY"
printf 'JIRA_PROJECT_KEY=CONFKEY\n' > "$RK/conf/himmel.conf"
: > "$RK/cache/.env"
rk_save="$M"; M="$HOME/.himmel/state/jira-mirror/CONFKEY"
mk CONFKEY-1 "To Do" Medium '[]' '["v1.0.1"]' '[]' "a ticket of the configured project" "Edit scripts/lib/alpha.sh only."
M="$RK/ovr/OVR"; mkdir -p "$M"
mk OVR-1 "To Do" Medium '[]' '["v1.0.1"]' '[]' "a ticket of the override mirror" "Edit scripts/lib/beta.sh only."
M="$rk_save"
printf 'v1.0.1\tfalse\t\n' > "$HOME/.himmel/state/jira-mirror/CONFKEY.versions.tsv"
printf 'v1.0.1\tfalse\t\n' > "$RK/ovr/OVR.versions.tsv"
rkrun() { env -u NEXT_DISPATCH_MIRROR HIMMEL_JIRA_MIRROR= JIRA_PROJECT_KEY= HIMMEL_CONFIG_DIR="$RK/conf" HIMMELCTL_CACHE_DIR="$RK/cache" \
    NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify" "$@" bash "$SUT" 2>/dev/null; }
out="$(rkrun)"
has "a himmel.conf key and no override reads jira-mirror/<that key>" "$out" "CONFKEY-1	"
out="$(rkrun NEXT_DISPATCH_MIRROR="$RK/ovr/OVR")"
lacks "NEXT_DISPATCH_MIRROR still wins over the resolver" "$out" "CONFKEY-1	"
has "NEXT_DISPATCH_MIRROR still wins: its own rows list" "$out" "OVR-1	"

P="$WORK/predicate"; mkdir -p "$P/mirror" "$P/state/workers" "$P/bucket" "$P/bin"
P_MAIN_KEY="HIMMEL-$((11000 + 1))"
M="$P/mirror"
printf 'v1.0.1\tfalse\t\nv1.0.2\tfalse\t\nv1.0.0\ttrue\t2026-01-01\n' > "$P/mirror.versions.tsv"
printf '# chief\n\n## Live state\npriority: HIMMEL-11001\n' > "$P/bucket/chief.md"
cat > "$P/bin/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$P_GH_LOG"
case "$1 $2" in
    'pr list') exit 0 ;;
    'pr view') cat "$P_BODIES/$3" 2>/dev/null; exit $? ;;
esac
exit 1
EOF
chmod +x "$P/bin/gh"
export P_GH_LOG="$P/gh.log" P_BODIES="$P/bodies"
mkdir -p "$P_BODIES"; : > "$P_GH_LOG"
P_CLI="$WORK/notcore-stub/index.js"
p_reset() {
    rm -f "$M"/*.md "$P/state/workers"/*.json "$P/bucket/owed.jsonl" "$P/bucket/owed.jsonl.lock" "$P/cache.json"
    : > "$P/state/status-events.jsonl"
    : > "$P_GH_LOG"
    P_CLI="$WORK/notcore-stub/index.js"
    P_SUT="$SUT"; P_JIRA=""; P_LIMIT=400; P_PATH="$PATH"; P_LIVE=0; P_GH="$P/bin/gh"; P_READER=""
}
p_mk() { mk "$1" "${2:-To Do}" Medium '[]' '["v1.0.1"]' '[]' 'predicate fixture' "${3:-Writes: scripts/lib/alpha.sh}"; }
p_part() {
    printf '{"event":"merge","result":"moved","key":"%s","pr":"%s","contract":"no","remainder":"%s","owed":"%s","owed_due":"2026-11-30"}\n' "$1" "$2" "$3" "${4:-}" >> "$P/state/status-events.jsonl"
    case "$3" in
        remaining) printf 'Remaining: edit scripts/lib/rem.sh\n' > "$P_BODIES/$2" ;;
        owed) printf '## Ticket coverage\n- check: owed -> %s by 2026-11-30\n' "${4:-chief}" > "$P_BODIES/$2" ;;
    esac
}
p_run() {
    local offline=--no-classify
    [ "$P_LIVE" = 0 ] || offline=""
    P_OUT="$(PATH="$P_PATH" NEXT_DISPATCH_DEADLINE="$P_LIMIT" NEXT_DISPATCH_JIRA_CLI="$P_CLI" NEXT_DISPATCH_MIRROR="$M" NEXT_DISPATCH_BODY_CACHE="${P_CACHE:-$P/cache.json}" NEXT_DISPATCH_READER="$P_READER" NEXT_DISPATCH_GH_CMD="$P_GH" NEXT_DISPATCH_JIRA_CMD="$P_JIRA" \
        bash "$P_SUT" $offline --workers-dir "$P/state/workers" "$@" 2> "$P/stderr")"; P_RC=$?
}
p_list() { p_run --why --dispositions --top 100 --doc "$P/bucket/chief.md"; }
p_owed() { bash "$HERE/owe.sh" "$@" --bucket "$P/bucket"; }
p_validation() { p_owed add --chief fixture --kind proof --key "$1" --text validate --metadata '{"actor":"chief","action":"validate-proof"}'; }
p_step() {
    p_owed add --chief fixture --kind step --key "$1" --text "${4:-Fix scripts/lib/next.sh}" \
        --metadata "{\"actor\":\"$3\",\"action\":\"next-step\",\"source_id\":\"$2\",\"due\":\"2026-11-30\",\"wake\":\"fixture\",\"capability\":\"fixture\"}" >/dev/null
}
p_reset
p_mk HIMMEL-11001
p_mk HIMMEL-11002 'To Do' 'No readable scope'
printf '{"state":"wrapped","resume_brief":"fixture-brief.md"}\n' > "$P/state/workers/HIMMEL-11002.json"
p_mk HIMMEL-11003; p_part HIMMEL-11003 7001 remaining
p_mk HIMMEL-11004 'In Progress'; p_mk HIMMEL-11005 'In Review'
p_mk HIMMEL-11006 'IN CI'; p_mk HIMMEL-11007 Done
p_mk HIMMEL-11008; retype "$M/HIMMEL-11008.md" Epic; p_part HIMMEL-11008 7002 remaining
p_mk HIMMEL-11009; p_part HIMMEL-11009 7003 owed proof
p_mk HIMMEL-11010; p_mk HIMMEL-11011
for pair in HIMMEL-11010:chief HIMMEL-11011:operator; do
    pv="$(p_validation "${pair%%:*}")"; p_step "${pair%%:*}" "$pv" "${pair##*:}"
    p_owed close --id "$pv" --key KEEP >/dev/null
done
p_list
[ "$P_RC" = 0 ] && pass 'P21(a) listing exits successfully' || fail "P21(a) listing rc=$P_RC"
has 'P21(a) ordinary To Do is executable' "$P_OUT" $'LOCAL?\tHIMMEL-11001'
for pk in 11002 11003 11004 11005 11006 11009; do has "P21(a) role $pk is RESUME" "$P_OUT" "$(printf 'RESUME\tHIMMEL-%s' "$pk")"; done
lacks 'P21(a) terminal is absent' "$P_OUT" $'RESUME\tHIMMEL-11007'
has 'P21(a) Epic live partial retains type refusal' "$P_OUT" '# drop HIMMEL-11008 type Epic'
has 'P21(a) proof-only scope writes nothing' "$(printf '%s\n' "$P_OUT" | grep $'^RESUME\tHIMMEL-11009')" 'files=-'
for pk in 11010 11011; do has "P21(a) next-step owner $pk is OWED" "$P_OUT" "OWED HIMMEL-$pk:"; lacks "P21(a) next-step owner $pk is not executable" "$P_OUT" "$(printf 'LOCAL?\tHIMMEL-%s' "$pk")"; done
P_PROOF_KEY="HIMMEL-$((11000 + 9))"
pv="$(p_validation "$P_PROOF_KEY")"
p_list
lacks 'P21(a) pending validation suppresses proof-only executable membership' "$P_OUT" $'RESUME\tHIMMEL-11009'
has 'P21(a) pending proof validation names chief' "$P_OUT" "OWED HIMMEL-11009: owed action $pv owes chief"

p_unknown() {
    [ "$P_RC" = 3 ] && pass "$1 rc3" || fail "$1 rc=$P_RC: $P_OUT"
    [ "$(printf '%s\n' "$P_OUT" | grep -c "^UNKNOWN $P_MAIN_KEY:")" = 1 ] && pass "$1 one UNKNOWN" || fail "$1 UNKNOWN: $P_OUT"
    if printf '%s\n' "$P_OUT" | grep -Eq '^(READY|GATE) '; then fail "$1 partial verdict: $P_OUT"; else pass "$1 no partial verdict"; fi
    lacks "$1 no traceback" "$(cat "$P/stderr")" Traceback
}
p_tree() {
    PT="$P/tree-$1"; mkdir -p "$PT/scripts/handover" "$PT/marketplace/plugins/himmel-ops"
    cp -R "$HERE" "$PT/scripts/handover/chief-kit"
    cp -R "$HERE/../../lib" "$PT/scripts/lib"
    cp -R "$HERE/../../../marketplace/plugins/himmel-ops/scripts" "$PT/marketplace/plugins/himmel-ops/scripts"
    P_SUT="$PT/scripts/handover/chief-kit/next-dispatchable.sh"
}
p_reset; p_mk HIMMEL-11001
p_run --why-ticket HIMMEL-11099
[ "$P_RC" = 3 ] && has 'P8(b) absent key reason' "$P_OUT" 'not in the mirror or the body file' || fail "P8(b) rc=$P_RC: $P_OUT"
p_run --why-ticket HIMMEL-11001 --body-file "$P/missing-body"; p_unknown 'P8(c) unreadable body'
printf -- '---\nkey: HIMMEL-11002\n---\nWrites: scripts/lib/alpha.sh\n' > "$P/body"
p_run --why-ticket HIMMEL-11001 --body-file "$P/body"; p_unknown 'P8(d) body key mismatch'
has 'P8(d) named key mismatch' "$P_OUT" 'body file key HIMMEL-11002 differs'
p_run --why-ticket HIMMEL-11001 --mirror "$P/missing-mirror"; p_unknown 'P8(e) missing mirror'
if [ "$(id -u)" = 0 ]; then pass 'P8(f) unreadable directory SKIP root'; else
    mkdir "$P/unreadable"; chmod 000 "$P/unreadable"
    p_run --why-ticket HIMMEL-11001 --mirror "$P/unreadable"; chmod 700 "$P/unreadable"; p_unknown 'P8(f) unreadable mirror'
fi
printf -- '---\nkey: HIMMEL-11001\n' > "$M/HIMMEL-11001.md"
p_run --why-ticket HIMMEL-11001; p_unknown 'P8(g) malformed mirror'
has 'P8(g) absent key reason' "$P_OUT" 'not in the mirror or the body file'
for missing in platform-dropped.re pr_remainder.py proof_staging.py; do
    p_reset; p_mk HIMMEL-11001; p_tree "$missing"
    case "$missing" in pr_remainder.py) rm "$PT/scripts/lib/$missing" ;; *) rm "$PT/scripts/handover/chief-kit/$missing" ;; esac
    p_run --why-ticket HIMMEL-11001; p_unknown "P8(h/i/m) missing $missing"
done
p_reset; p_mk HIMMEL-11001
P_REAL_PY="$(command -v python3)"; export P_REAL_PY
mkdir -p "$P/python-bin"
cat > "$P/python-bin/python3" <<'EOF'
#!/usr/bin/env bash
if [ "$*" = '-I -' ]; then cat >/dev/null; exit "$P_STUB_RC"; fi
exec "$P_REAL_PY" "$@"
EOF
chmod +x "$P/python-bin/python3"
for P_STUB_RC in 0 1 3 5; do
    export P_STUB_RC; P_PATH="$P/python-bin:$PATH"
    p_run --why-ticket HIMMEL-11001; p_unknown "P8(j/k) empty body exit $P_STUB_RC"
    has "P8(j/k) unexpected exit $P_STUB_RC" "$P_OUT" "unexpected exit $P_STUB_RC"
done
p_reset
mk HIMMEL-11001 'To Do' Medium '[]' '["v1.0.1"]' '["HIMMEL-11002"]' fixture 'Writes: scripts/lib/alpha.sh'
p_mk HIMMEL-11002
cat > "$P/slow-jira" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$P_JIRA_LOG"
sleep 20
EOF
chmod +x "$P/slow-jira"; export P_JIRA_LOG="$P/jira.log"; : > "$P_JIRA_LOG"
P_JIRA="$P/slow-jira"; P_LIMIT=3; P_LIVE=1
p_run --why-ticket HIMMEL-11001; p_unknown 'P8(a) deadline'
has 'P8(a) reached real blocker stub' "$(cat "$P_JIRA_LOG")" 'get HIMMEL-11002'  # read-sink-ok: P_JIRA_LOG is this suite's own stub log under its scratch dir
has 'P8(a) deadline reason' "$P_OUT" 'timed out after 3s'
for flag in top why dispositions priority-pool-only resume-only owners workers-from held; do
    p_reset; p_mk HIMMEL-11001
    case "$flag" in top) set -- --top 3 ;; owners) set -- --owners HIMMEL-11002 ;; workers-from|held) set -- "--$flag" "$P/missing" ;; *) set -- "--$flag" ;; esac
    p_run --why-ticket HIMMEL-11001 "$@"
    [ "$P_RC" = 2 ] && pass "P12 refuses --$flag" || fail "P12 accepts --$flag rc=$P_RC"
done
for key in bad-key AB2-5; do p_run --why-ticket "$key"; [ "$P_RC" = 2 ] && pass "P12 bad key $key" || fail "P12 key $key rc=$P_RC"; done
p_run --body-file "$P/body"; [ "$P_RC" = 2 ] && pass 'P12 body-file requires predicate' || fail "P12 body alone rc=$P_RC"

p_verdict() {
    [ "$P_RC" = "$2" ] && pass "$1 rc$2" || fail "$1 rc=$P_RC expected $2: $P_OUT"
    if [ "$2" = 0 ]; then has "$1 READY" "$P_OUT" 'READY HIMMEL-11001'; else lacks "$1 no READY" "$P_OUT" 'READY '; fi
    lacks "$1 no UNKNOWN" "$P_OUT" 'UNKNOWN '
}
p_reset; MK_BARE=1 p_mk HIMMEL-11001 'To Do' 'Nothing is scoped'
p_run --why-ticket HIMMEL-11001; p_verdict P1 1
has 'P1 all gates no-scope' "$P_OUT" 'GATE HIMMEL-11001 no-scope:'
has 'P1 all gates no-proof' "$P_OUT" 'GATE HIMMEL-11001 no-proof: missing DoD, Proof'
p_reset; p_mk HIMMEL-11001
cat > "$P/fail-gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$P_GH_LOG"
exit 1
EOF
mkdir -p "$P/no-gh"
cat > "$P/no-gh/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$P_PATH_GH_LOG"
exit 1
EOF
chmod +x "$P/fail-gh" "$P/no-gh/gh"
export P_PATH_GH_LOG="$P/path-gh.log"; : > "$P_PATH_GH_LOG"
P_GH="$P/fail-gh"; P_PATH="$P/no-gh:$PATH"
printf '{"event":"merge","stage":"pre-merge","result":"pending","key":"HIMMEL-11002","pr":"7101","head":"other","repo":"other/repo","contract":"no"}\n' > "$P/state/status-events.jsonl"
p_run --why-ticket HIMMEL-11001; p_verdict P2 0
[ ! -s "$P_GH_LOG" ] && [ ! -s "$P_PATH_GH_LOG" ] && pass 'P2 both gh logs empty' || fail 'P2 reached GitHub'
cat >> "$P/state/status-events.jsonl" <<'EOF'
{"event":"merge","stage":"pre-merge","result":"pending","key":"HIMMEL-11001","pr":"7102","head":"dangling","contract":"no"}
{"event":"merge","stage":"pre-merge","result":"pending","key":"HIMMEL-11001","pr":"7101","head":"settled","contract":"no"}
{"event":"merge","result":"not-merged","key":"HIMMEL-11001","pr":"7101","head":"settled"}
EOF
p_run --why-ticket HIMMEL-11001; p_verdict P2b 1
has 'P2b own dangling row refused' "$P_OUT" 'drop: merge of PR #7102 unconfirmed'
lacks 'P2b other-key warning never pairs with settled own PR' "$P_OUT" 'PR #7101'
[ ! -s "$P_GH_LOG" ] && [ ! -s "$P_PATH_GH_LOG" ] && pass 'P2b both gh logs empty' || fail 'P2b reached GitHub'
mkdir -p "$P/core"
cat > "$P/core/index.js" <<'EOF'
const fs = require('fs'), a = process.argv.slice(2);
fs.appendFileSync(process.env.P_CORE_LOG, a.join(' ') + (a[1] === 'core-check-batch' ? ' ' + fs.readFileSync(a[2], 'utf8') : '') + '\n');
if (a[1] === 'core-check-batch') {
  if (process.env.P_CORE_VERB === 'FAIL') { console.error('fixture refused'); process.exit(5); }
  JSON.parse(fs.readFileSync(a[2], 'utf8')).forEach((g, i) => { console.log('== ' + (i + 1)); for (const k of g.keys) console.log((process.env.P_CORE_VERB || 'CORE') + ' ' + k + ' fixture'); });
} else if (a[1] === 'core-check') {
  if (process.env.P_CORE_VERB === 'FAIL') { console.error('fixture refused'); process.exit(5); }
  for (const k of a.slice(a.indexOf('--key') + 1)) console.log((process.env.P_CORE_VERB || 'CORE') + ' ' + k + ' fixture');
} else for (const k of a.filter(x => /^HIMMEL-\d+$/.test(x))) console.log((process.env.P_SPEC_VERB || 'NO-SPEC') + ' ' + k + ' fixture');
EOF
export P_CORE_LOG="$P/core.log" P_CORE_VERB=CORE P_SPEC_VERB=NO-SPEC
for status in 'To Do' 'In Progress'; do
    p_reset; MK_BARE=1 p_mk HIMMEL-11001 "$status"; p_mk HIMMEL-11002
    P_CLI="$P/core/index.js"; : > "$P_CORE_LOG"
    p_run --why-ticket HIMMEL-11001
    if [ "$status" = 'To Do' ]; then
        p_verdict 'P6(a)' 1; has 'P6(a) core spec gate' "$P_OUT" 'core-no-spec: NO-SPEC'; has 'P6(a) proof gate' "$P_OUT" 'no-proof:'
    else p_verdict 'P6(b)' 0; lacks 'P6(b) no To Do gates' "$P_OUT" 'core-no-spec:'; lacks 'P6(b) no proof gate' "$P_OUT" 'no-proof:'; fi
    [ "$(grep -c '^release core-check-batch ' "$P_CORE_LOG")" = 1 ] && [ "$(grep -c '^release core-check ' "$P_CORE_LOG")" = 0 ] && pass "P6 $status one core read" || fail "P6 $status core count"
    lacks "P6 $status no other key" "$(cat "$P_CORE_LOG")" HIMMEL-11002
    has "P6 $status key-only core argv" "$(cat "$P_CORE_LOG")" '"keys": ["HIMMEL-11001"]'
done
for verb in UNKNOWN FAIL BYPASS-NEEDS-SPEC; do
    p_reset; p_mk HIMMEL-11001; P_CLI="$P/core/index.js"; P_CORE_VERB="$verb"
    p_run --why-ticket HIMMEL-11001; p_verdict "Q3 core $verb" 1
    has "Q3 $verb fail closed" "$P_OUT" 'core-no-spec:'
done
P_CORE_VERB=CORE; P_SPEC_VERB=SPEC-STALE
p_run --why-ticket HIMMEL-11001; p_verdict 'Q3 stale spec' 1; has 'Q3 SPEC-STALE' "$P_OUT" 'core-no-spec: SPEC-STALE'
P_SPEC_VERB=NO-SPEC
p_reset; p_mk HIMMEL-11001
printf '\377' >> "$M/HIMMEL-11001.md"
p_run --why-ticket HIMMEL-11001; p_verdict 'P8(l) mirror replacement UTF8' 0
cp "$M/HIMMEL-11001.md" "$P/utf8-body"
p_run --why-ticket HIMMEL-11001 --body-file "$P/utf8-body"; p_verdict 'P8(l) body replacement UTF8' 0
mkdir -p "$P/body-core"
cat > "$P/body-core/index.js" <<'EOF'
const fs = require('fs'), path = require('path'), a = process.argv.slice(2), m = a[a.indexOf('--mirror')+1];
fs.writeFileSync(process.env.P_TEMP_LOG, m);
if (!fs.readFileSync(path.join(m, 'HIMMEL-11001.md'), 'utf8').includes('Writes: scripts/lib/alpha.sh')) process.exit(4);
console.log('NOT-CORE HIMMEL-11001');
EOF
export P_TEMP_LOG="$P/temp.log"
p_reset; p_mk HIMMEL-11001; cp "$M/HIMMEL-11001.md" "$P/body"; rm "$M/HIMMEL-11001.md"
P_CLI="$P/body-core/index.js"
p_run --why-ticket HIMMEL-11001 --body-file "$P/body"; p_verdict 'P15(a) unmirrored body' 0
[ ! -d "$(cat "$P_TEMP_LOG")" ] && pass 'P15(a) temporary mirror removed' || fail 'P15(a) temporary mirror leaked'
printf 'Writes: scripts/lib/alpha.sh\n\nProof\n- check\n' > "$P/body"
P_CLI="$WORK/notcore-stub/index.js"
p_run --why-ticket HIMMEL-11001 --body-file "$P/body"; p_verdict 'P15(b) description-only body' 1
has 'P15(b) actual body proof checker' "$P_OUT" 'no-proof: missing DoD'
for status in 'IN CI' Done; do
    p_reset; p_mk HIMMEL-11001 "$status"; p_run --why-ticket HIMMEL-11001; p_verdict "P16 $status" 1
    case "$status" in 'IN CI') has 'P16 IN CI needs GitHub' "$P_OUT" 'drop: IN CI (whether a merged PR already closes it needs a GitHub read)' ;; *) has 'P16 terminal status' "$P_OUT" 'drop: status Done' ;; esac
done
for role in ordinary wrapped partial progress review epic subtask; do
    p_reset
    case "$role" in progress) status='In Progress' ;; review) status='In Review' ;; *) status='To Do' ;; esac
    p_mk HIMMEL-11001 "$status"
    case "$role" in
        wrapped) MK_BARE=1 p_mk HIMMEL-11001 'To Do' 'No readable scope'; printf '{"state":"wrapped","resume_brief":"fixture.md"}\n' > "$P/state/workers/HIMMEL-11001.json" ;;
        partial|epic)
            p_part HIMMEL-11001 7001 remaining
            printf '\n## Comments\n\n### chief — 2026-11-17T00:00:00Z\nPR #7001 (fixture/repo) merged @ abc as a partial merge; the ticket is not complete. Remaining: edit scripts/lib/rem.sh\n' >> "$M/HIMMEL-11001.md"
            [ "$role" != epic ] || retype "$M/HIMMEL-11001.md" Epic ;;
        subtask) retype "$M/HIMMEL-11001.md" Sub-task ;;
    esac
    p_run --why-ticket HIMMEL-11001
    case "$role" in epic|subtask) p_verdict "P21(b)/P19 $role" 1; has "P19 $role type" "$P_OUT" 'drop: type ' ;; *) p_verdict "P21(b) $role" 0 ;; esac
done
for variant in done-pending parked-title parked-label platform cloud residual; do
    p_reset; p_mk HIMMEL-11001
    case "$variant" in
        done-pending) printf '{"event":"merge","result":"moved","key":"HIMMEL-11001","pr":"7001","contract":"yes"}\n' > "$P/state/status-events.jsonl"; want='drop: done-pending' ;;
        parked-title) mk HIMMEL-11001 'To Do' Medium '[]' '[]' '[]' 'parked: later' 'Writes: scripts/lib/alpha.sh'; want='held-label: title parked:' ;;
        parked-label) mk HIMMEL-11001 'In Progress' Medium '["parked-later"]' '[]' '[]' fixture 'Writes: scripts/lib/alpha.sh'; want='held-label: labels parked-later' ;;
        platform) mk HIMMEL-11001 'To Do' Medium '[]' '[]' '[]' 'fix the wsl path' 'Writes: scripts/lib/alpha.sh'; want='drop: platform (dropped-platform title)' ;;
        cloud) printf '# chief\n\n## Live state\npriority: HIMMEL-11001(CLOUD)\n' > "$P/bucket/cloud.md"; want='drop: cloud-only on the priority line' ;;
        residual) mk HIMMEL-11001 'To Do' Medium '["residual-depth-2"]' '[]' '[]' fixture 'Writes: scripts/lib/alpha.sh'; want='drop: residual-depth 2' ;;
    esac
    if [ "$variant" = cloud ]; then p_run --why-ticket HIMMEL-11001 --doc "$P/bucket/cloud.md"; else p_run --why-ticket HIMMEL-11001; fi
    p_verdict "P19 $variant" 1; has "P19 $variant reason" "$P_OUT" "$want"
done
p_reset
for status in 'To Do' 'In Progress'; do
    mk HIMMEL-11001 "$status" Medium '[]' '[]' '["HIMMEL-11002","HIMMEL-11003"]' fixture 'Writes: scripts/lib/alpha.sh'
    p_mk HIMMEL-11002; p_mk HIMMEL-11003
    cat > "$P/live-jira" <<'EOF'
#!/usr/bin/env bash
[ "$2" != HIMMEL-11003 ] || exit 1
printf '%s\tTask\tTo Do\tfixture\n' "$2"
EOF
    chmod +x "$P/live-jira"; P_JIRA="$P/live-jira"; P_LIVE=1
    p_run --why-ticket HIMMEL-11001; p_verdict "P13d/e $status blocker" 1
    has "P13d/e $status blocker detail" "$P_OUT" 'open-blocker: HIMMEL-11002 (To Do, live), HIMMEL-11003 (unreadable)'
done

p_reset; p_mk HIMMEL-11001
mkdir -p "$P/status-unreadable/workers" "$P/merged-git"
mkdir -p "$P/status-unreadable/status-events.jsonl"
git -C "$P/merged-git" init -q -b main
git -C "$P/merged-git" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q --allow-empty -m 'fixture [HIMMEL-11001]'
P_OUT="$(NEXT_DISPATCH_GIT_DIR="$P/merged-git" NEXT_DISPATCH_MAIN_REF=main NEXT_DISPATCH_JIRA_CLI="$P_CLI" NEXT_DISPATCH_MIRROR="$M" NEXT_DISPATCH_GH_CMD="$P/fail-gh" bash "$SUT" --no-classify --why-ticket "$P_MAIN_KEY" --workers-dir "$P/status-unreadable/workers" 2> "$P/stderr")"; P_RC=$?
p_verdict 'P19 status-unreadable merged local key' 1
has 'P19 status-unreadable exact refusal' "$P_OUT" 'drop: status-events.jsonl unreadable and the key has a merge on main'
p_reset
mk HIMMEL-11001 'To Do' Medium '[]' '[]' '["HIMMEL-11002"]' fixture 'Writes: scripts/lib/alpha.sh'
p_mk HIMMEL-11002; cp "$M/HIMMEL-11001.md" "$P/deadline-body"
mkdir -p "$P/temp"
P_JIRA="$P/slow-jira"; P_LIMIT=3; P_LIVE=1
TMPDIR="$P/temp" p_run --why-ticket HIMMEL-11001 --body-file "$P/deadline-body"
p_unknown 'P8/P15 body deadline cleanup'
require_ok "deadline temp scan" find "$P/temp" -name 'prim.*' -print || exit 1
if [ -n "$RESULT_OUT" ]; then fail 'P8/P15 deadline leaked temp mirror'; else pass 'P8/P15 deadline removes temp mirror'; fi
p_reset
mk HIMMEL-11001 'To Do' Medium '[]' '[]' '["HIMMEL-11002"]' fixture 'Writes: scripts/lib/alpha.sh'
p_mk HIMMEL-11002 Done; P_JIRA="$P/live-jira"
p_run --why-ticket HIMMEL-11001; p_verdict 'P13e no-classify uses mirror despite configured Jira reader' 0

p_comment() { printf '\n## Comments\n\n### chief — 2026-11-17T00:00:00Z\n%s\n' "$1" >> "$M/HIMMEL-11001.md"; }
p_breadcrumb() { p_comment "PR #$1 ($fixture_repo) merged @ abc as a partial merge; the ticket is not complete. Remaining: $2"; }
p_reset; p_mk HIMMEL-11001 'To Do' 'Scope needs a ruling'
p_comment $'readiness: scoped by chief\nWrites: scripts/lib/rd.sh'
p_run --why-ticket HIMMEL-11001; p_verdict P3 0; has 'P3 predicate readiness scope' "$P_OUT" 'readiness comment'; has 'P3 predicate path' "$P_OUT" 'scripts/lib/rd.sh'
p_list; has 'P3 listing readiness scope' "$P_OUT" 'files=scripts/lib/rd.sh'
for marker in $'Readiness ruling: scoped\nWrites: scripts/lib/rd.sh' $'ordinary note\nWrites: scripts/lib/rd.sh'; do
    p_reset; p_mk HIMMEL-11001 'To Do' 'Scope needs a ruling'; p_comment "$marker"
    p_run --why-ticket HIMMEL-11001; p_verdict "P4(a/b) predicate $marker" 1; has 'P4(a/b) predicate no scope' "$P_OUT" 'no-scope:'
    p_list; has 'P4(a/b) listing guard' "$P_OUT" 'NEEDS-CHIEF-NOTE HIMMEL-11001'
done
p_reset; p_mk HIMMEL-11001 'To Do' 'Scope needs a ruling'
p_comment $'readiness: old\nWrites: scripts/lib/old.sh'
printf '\n### chief — 2026-11-17T01:00:00Z\nreadiness: new\nWrites: scripts/lib/new.sh\n' >> "$M/HIMMEL-11001.md"
p_run --why-ticket HIMMEL-11001; p_verdict 'P4(c) predicate' 0; has 'P4(c) predicate newest' "$P_OUT" 'scripts/lib/new.sh'; lacks 'P4(c) predicate ignores older' "$P_OUT" 'scripts/lib/old.sh'
p_list; has 'P4(c) listing newest' "$P_OUT" 'files=scripts/lib/new.sh'
for mode in breadcrumb cache; do
    p_reset; p_mk HIMMEL-11001 'In Progress' 'Writes: scripts/lib/desc.sh'; p_part HIMMEL-11001 7001 remaining
    p_comment $'readiness: scoped\nWrites: scripts/lib/rd.sh'; p_breadcrumb 7001 'edit scripts/lib/rem.sh'
    if [ "$mode" = cache ]; then p_list; has 'P7c listing remainder wins' "$P_OUT" 'files=scripts/lib/rem.sh'; fi
    p_run --why-ticket HIMMEL-11001; p_verdict "P7/P7c $mode" 0
    has "P7/P7c $mode source" "$P_OUT" '# scope HIMMEL-11001 remainder of PR #7001: scripts/lib/rem.sh'
done
for variant in owed missing not-recorded; do
    p_reset; p_mk HIMMEL-11001 'In Progress'; p_part HIMMEL-11001 7002 remaining
    case "$variant" in
        owed) printf '{"event":"merge","result":"moved","key":"HIMMEL-11001","pr":"7002","contract":"no"}\n' > "$P/state/status-events.jsonl"; p_breadcrumb 7002 'the live check: owed → chief by 2026-11-30'; want='remainder kind of PR #7002 unknown without GitHub' ;;
        missing) want='remainder of PR #7002 not yet in the mirror' ;;
        not-recorded) printf '{"event":"merge","result":"moved","key":"HIMMEL-11001","pr":"7002","contract":"no"}\n' > "$P/state/status-events.jsonl"; p_breadcrumb 7002 'not recorded in the PR body, see PR #7002.'; want='remainder of PR #7002 not recorded (no GitHub read)' ;;
    esac
    p_run --why-ticket HIMMEL-11001; p_verdict "P7b $variant" 1; has "P7b $variant reason" "$P_OUT" "$want"
done
p_reset; p_mk HIMMEL-11001 'In Progress'; p_part HIMMEL-11001 7001 remaining; p_breadcrumb 7001 'edit scripts/lib/rem.sh'
P_GH="$P/fail-gh"; P_PATH="$P/no-gh:$PATH"; : > "$P_PATH_GH_LOG"
p_run --why-ticket HIMMEL-11001; p_verdict 'P17(a) real reader no gh' 0
[ ! -s "$P_GH_LOG" ] && [ ! -s "$P_PATH_GH_LOG" ] && pass 'P17(a) both gh logs empty' || fail 'P17(a) reached GitHub'
P_READER="$P/missing-reader.py"
p_run --why-ticket HIMMEL-11001; p_unknown 'P17(b) missing reader'; has 'P17(b) reader reason' "$P_OUT" 'pr_remainder.py'
P_READER=''; p_tree raising
printf '\ndef live_answers(answers):\n    raise RuntimeError("fixture")\n' >> "$PT/scripts/lib/pr_remainder.py"
p_run --why-ticket HIMMEL-11001; p_unknown 'P17(c) actual internal error'; has 'P17(c) framed RuntimeError' "$P_OUT" 'internal error RuntimeError'
p_reset; p_mk HIMMEL-11001 'In Progress'; p_part HIMMEL-11001 7003 owed chief
p_run --why-ticket HIMMEL-11001; p_verdict 'P19(h) owed chief' 1; has 'P19(h) named debt' "$P_OUT" 'drop: merged PR #7003 owes chief by 2026-11-30'
p_reset; p_mk HIMMEL-11001 'In Progress'; p_part HIMMEL-11001 7004 remaining
printf '## Ticket coverage\n- first: deferred -> HIMMEL-1\n- second: deferred -> HIMMEL-2\n' > "$P_BODIES/7004"
p_list
p_run --why-ticket HIMMEL-11001; p_verdict 'P19(i) handed-off cached' 1; has 'P19(i) hand-off owner' "$P_OUT" 'drop: remainder on HIMMEL-1, HIMMEL-2'
P_KEY="HIMMEL-$((11000 + 1))"
for actor in worker chief operator; do
    p_reset; p_mk HIMMEL-11001 'In Progress' 'Writes: scripts/lib/desc.sh'; p_part HIMMEL-11001 7001 remaining
    p_comment $'readiness: scoped\nWrites: scripts/lib/rd.sh'; p_breadcrumb 7001 'edit scripts/lib/rem.sh'
    pv="$(p_validation "$P_KEY")"; p_owed close --id "$pv" --key KEEP >/dev/null; p_step "$P_KEY" "$pv" "$actor"
    p_list
    if [ "$actor" = worker ]; then has 'P20 listing KEEP worker scope wins' "$P_OUT" 'files=scripts/lib/next.sh'; else has "P20 listing $actor holds" "$P_OUT" "owes $actor by 2026-11-30"; lacks "P20 listing $actor not executable" "$P_OUT" $'RESUME\tHIMMEL-11001'; fi
    p_run --why-ticket HIMMEL-11001 --doc "$P/bucket/chief.md"
    if [ "$actor" = worker ]; then p_verdict 'P20 predicate KEEP worker' 0; has 'P20 predicate KEEP scope wins' "$P_OUT" 'owed next step'; has 'P20 predicate actual worker scope' "$P_OUT" 'scripts/lib/next.sh'; else p_verdict "P20/P21(c) predicate $actor holds" 1; has "P20 predicate $actor refusal" "$P_OUT" "drop: owned next step: $actor"; fi
done
for variant in proof pending discharged code older wrong; do
    p_reset; p_mk HIMMEL-11001 'To Do'; p_part HIMMEL-11001 7001 owed proof
    case "$variant" in
        pending|discharged|code) pv="$(p_validation "$P_KEY")" ;;
        older) pv="$(p_validation "$P_KEY")"; p_owed close --id "$pv" --key KEEP >/dev/null; p_step "$P_KEY" "$pv" worker; p_validation "$P_KEY" >/dev/null ;;
        wrong) other="HIMMEL-$((11000 + 2))"; pv="$(p_validation "$other")"; p_owed close --id "$pv" --key KEEP >/dev/null; p_step "$P_KEY" "$pv" worker ;;
    esac
    case "$variant" in
        discharged) p_owed close --id "$pv" --key MET >/dev/null ;;
        code) p_part HIMMEL-11001 7002 remaining; p_breadcrumb 7002 'edit scripts/lib/rem.sh' ;;
    esac
    p_list
    case "$variant" in pending|older) lacks "P20 listing $variant proof withheld" "$P_OUT" $'RESUME\tHIMMEL-11001'; has "P20 listing $variant names chief" "$P_OUT" 'owes chief' ;; *) has "P20 listing $variant executable" "$P_OUT" $'RESUME\tHIMMEL-11001' ;; esac
    p_run --why-ticket HIMMEL-11001 --doc "$P/bucket/chief.md"
    case "$variant" in
        pending|older) p_verdict "P20/P21(c) predicate $variant" 1; has "P20 predicate $variant named owner" "$P_OUT" 'drop: owned next step: chief' ;;
        *) p_verdict "P20/P21(c) predicate $variant" 0 ;;
    esac
    case "$variant" in code) has 'P20 unrelated code scope preserved' "$P_OUT" 'scripts/lib/rem.sh' ;; wrong|older) lacks "P20 $variant source never supplies scope" "$P_OUT" 'scripts/lib/next.sh' ;; esac
done
p_reset; p_mk HIMMEL-11001
p_run --why-ticket HIMMEL-11001; p_verdict 'P20 no-doc legacy' 0; has 'P20 explicit missing context' "$P_OUT" '# owed-ledger not read (no --doc)'
p_run --why-ticket HIMMEL-11001 --doc "$P/bucket/chief.md"; p_verdict 'P20 resolved missing ledger legacy' 0
printf '{not json}\n' > "$P/bucket/owed.jsonl"
p_run --why-ticket HIMMEL-11001 --doc "$P/bucket/chief.md"; p_unknown 'P20 corrupt existing ledger'

for variant in 'done' open released no-label bad-on unmoved; do
    p_reset
    labels='["held"]'; [ "$variant" != no-label ] || labels='[]'
    mk HIMMEL-11001 'To Do' Medium "$labels" '[]' '[]' fixture 'Writes: scripts/lib/alpha.sh'
    p_mk HIMMEL-11002 Done
    [ "$variant" != open ] || p_mk HIMMEL-11002 'To Do'
    on=HIMMEL-11002; [ "$variant" != bad-on ] || on=bad
    result=moved; [ "$variant" != unmoved ] || result=refused
    printf '{"event":"hold","result":"%s","key":"HIMMEL-11001","on":"%s"}\n' "$result" "$on" > "$P/state/status-events.jsonl"
    [ "$variant" != released ] || printf '{"event":"hold-release","result":"moved","key":"HIMMEL-11001"}\n' >> "$P/state/status-events.jsonl"
    p_run --why-ticket HIMMEL-11001
    if [ "$variant" = 'done' ]; then has 'P5(a) stale hold' "$P_OUT" 'stale-hold: held on HIMMEL-11002 (Done); release:'; has 'P5(a) held label detail' "$P_OUT" 'held-label: labels held'; else lacks "P5 $variant negative" "$P_OUT" 'stale-hold:'; fi
done
for prose in "Depends on P4-02 (HIMMEL-$((8524)))." "- Depends on T-1.2 (HIMMEL-$((8524)))" "Depends on HIMMEL-$((8524)) and HIMMEL-$((1)) (the seam)." "BLOCKED-BY: HIMMEL-$((8524)). Now unblocked by HIMMEL-$((9))." "Depends on HIMMEL-$((8524)), HIMMEL-$((1)), and HIMMEL-$((2))." "Depends  on HIMMEL-$((8524))" "BLOCKED-BY:HIMMEL-$((8524))" "Blocked by: HIMMEL-$((8524))" "Links: relates to HIMMEL-$((9)), blocked by HIMMEL-$((8524))" "**Blocked by:** HIMMEL-$((8524))" "- Depends on P4-02 (HIMMEL-$((8524)), HIMMEL-$((1)))"; do
    p_reset; p_mk HIMMEL-11001 'To Do' "$(printf 'Writes: scripts/lib/alpha.sh\n%s' "$prose")"; p_mk HIMMEL-8524
    p_run --why-ticket HIMMEL-11001; p_verdict "P9/P9b $prose" 1
    has "P9/P9b actual tracker superset $prose" "$P_OUT" 'prose-dependency: HIMMEL-8524'
    lacks 'P9 no plan label as key' "$P_OUT" 'prose-dependency: P4-02'
done
for prose in "This does not depend on HIMMEL-$((8524))." "- after HIMMEL-$((8524))" "run it after HIMMEL-$((8524)) merges" "Blocked by: none (HIMMEL-$((8524)))" "Blocked by: nothing (HIMMEL-$((8524)))" "Blocked by: n/a (HIMMEL-$((8524)))"; do
    p_reset; p_mk HIMMEL-11001 'To Do' "$(printf 'Writes: scripts/lib/alpha.sh\n%s' "$prose")"; p_mk HIMMEL-8524
    p_run --why-ticket HIMMEL-11001; p_verdict "P9 negative $prose" 0; lacks 'P9 negative no advisory' "$P_OUT" 'prose-dependency:'
done
for variant in blocks blocked-by edges wrong-side 'done' self missing relates; do
    p_reset; p_mk HIMMEL-11001 'To Do' $'Writes: scripts/lib/alpha.sh\nDepends on P4-02 (HIMMEL-8524).'; p_mk HIMMEL-8524
    case "$variant" in
        blocks) sed 's/blocks: \[\]/blocks: ["HIMMEL-8524"]/' "$M/HIMMEL-11001.md" > "$P/linked"; mv "$P/linked" "$M/HIMMEL-11001.md" ;;
        blocked-by) sed 's/blocked_by: \[\]/blocked_by: ["HIMMEL-8524"]/' "$M/HIMMEL-11001.md" > "$P/linked"; mv "$P/linked" "$M/HIMMEL-11001.md" ;;
        relates) sed 's/relates: \[\]/relates: ["HIMMEL-8524"]/' "$M/HIMMEL-11001.md" > "$P/linked"; mv "$P/linked" "$M/HIMMEL-11001.md" ;;
        edges) printf 'Edges: HIMMEL-8524 blocks HIMMEL-11001 (soft)\n' >> "$M/HIMMEL-11001.md" ;;
        wrong-side) printf 'Edges: HIMMEL-11001 blocks HIMMEL-8524 (soft)\n' >> "$M/HIMMEL-11001.md" ;;
        done) p_mk HIMMEL-8524 Done ;;
        self) p_mk HIMMEL-11001 'To Do' $'Writes: scripts/lib/alpha.sh\nDepends on HIMMEL-11001' ;;
        missing) rm "$M/HIMMEL-8524.md" ;;
    esac
    p_run --why-ticket HIMMEL-11001
    case "$variant" in missing|relates) has "P9 $variant still diagnosed" "$P_OUT" 'prose-dependency: HIMMEL-8524' ;; *) lacks "P9 $variant declared/done/self suppression (wrong-side A12 ceiling)" "$P_OUT" 'prose-dependency:' ;; esac
    [ "$variant" != missing ] || has 'P9 missing target named' "$P_OUT" '(not in mirror)'
done
for variant in shared type backlog parent-later released later live-done; do
    p_reset
    parent='["v1.0.1"]'; blocker='[]'; labels='[]'
    [ "$variant" != parent-later ] || parent='["v1.0.2"]'
    [ "$variant" != released ] || blocker='["v1.0.0"]'
    [ "$variant" != later ] || blocker='["v1.0.2"]'
    [ "$variant" != backlog ] || labels='["backlog"]'
    mk HIMMEL-11001 'To Do' Medium '[]' "$parent" '["HIMMEL-11002"]' fixture 'Writes: scripts/lib/alpha.sh'
    mk HIMMEL-11002 'To Do' Medium "$labels" "$blocker" '[]' fixture 'Writes: scripts/lib/other.sh'
    [ "$variant" != type ] || retype "$M/HIMMEL-11002.md" Epic
    if [ "$variant" = live-done ]; then
        # shellcheck disable=SC2016  # the generated fixture script expands its own positional argument
        printf '#!/usr/bin/env bash\nprintf "%%s\\tTask\\tDone\\tfixture\\n" "$2"\n' > "$P/live-done"; chmod +x "$P/live-done"
        P_JIRA="$P/live-done"; P_LIVE=1
    fi
    p_run --why-ticket HIMMEL-11001
    case "$variant" in
        live-done) p_verdict 'P13e-v live Done mirror open' 0; lacks 'P13e-v live Done no standalone diagnostic' "$P_OUT" 'blocker-no-version:' ;;
        later) p_verdict 'P13c later unreleased blocker' 1; lacks 'P13c later unreleased no diagnostic' "$P_OUT" 'blocker-no-version:' ;;
        *) p_verdict "P13/P13b/P13e-v $variant" 1; has "P13e-v diagnostic $variant" "$P_OUT" 'blocker-no-version: HIMMEL-11002 (no fixVersion)' ;;
    esac
    if [ "$variant" != live-done ]; then
        printf '{"workers":[]}\n' > "$P/empty-fleet.json"
        va="$(VSA_GH_CMD="$P/bin/gh" bash "$HERE/version-status-audit.sh" --mirror "$M" --workers-from "$P/empty-fleet.json" 2> "$P/audit-stderr")"
        if [ "$variant" = shared ]; then has 'P13e-v shared actual audit positive' "$va" $'BLOCKER-NO-VERSION\tHIMMEL-11002'; else lacks "P13e-v named audit divergence/control $variant" "$va" $'BLOCKER-NO-VERSION\tHIMMEL-11002'; fi
    fi
done
p_reset; p_mk HIMMEL-11001; p_tree tracker; rm "$PT/scripts/handover/chief-kit/tracker.py"
p_run --why-ticket HIMMEL-11001; p_unknown P18; has 'P18 tracker load reason' "$P_OUT" 'tracker.py'
mkdir -p "$P/drift-bin" "$P/drift-docs" "$P/emptyroot" "$P/snapshot"
cat > "$P/drift-bin/gh" <<'EOF'
#!/usr/bin/env bash
case "$1 $2" in
    'api rate_limit') printf '5000\t9999999999\t5000\n' ;;
    'pr list') printf '[]\n' ;;
    *) printf '[]\n' ;;
esac
EOF
cat > "$P/drift-jira" <<'EOF'
#!/usr/bin/env bash
case "$1" in
    list) printf 'HIMMEL-11001\tTask\t%s\tfixture\n' "$P_DRIFT_STATUS" ;;
    get) printf '{"fields":{"status":{"name":"%s"},"issuetype":{"name":"Task"},"labels":["held"]}}\n' "$P_DRIFT_STATUS" ;;
    versions) exit 0 ;;
    comments) printf '[]\n' ;;
    *) exit 1 ;;
esac
EOF
chmod +x "$P/drift-bin/gh" "$P/drift-jira"
printf '[]\n' > "$P/snapshot/prs.json"; : > "$P/snapshot/threads.tsv"
export P_DRIFT_STATUS
for variant in 'done' open todo closed; do
    p_reset; P_DRIFT_STATUS='In Progress'; target=Done
    [ "$variant" != todo ] || P_DRIFT_STATUS='To Do'
    [ "$variant" != open ] || target='To Do'
    [ "$variant" != closed ] || target=Closed
    mk HIMMEL-11001 "$P_DRIFT_STATUS" Medium '["held"]' '[]' '[]' fixture 'Writes: scripts/lib/alpha.sh'; p_mk HIMMEL-11002 "$target"
    python3 -I -c 'import datetime,json,sys; now=datetime.datetime.now(datetime.timezone.utc); row=dict(ts=now.strftime("%Y-%m-%dT%H:%M:%SZ"),event="hold",result="moved",key="HIMMEL-11001",owner="operator",until=(now+datetime.timedelta(days=1)).strftime("%Y-%m-%d"),on="HIMMEL-11002",reason="fixture"); open(sys.argv[1],"w").write(json.dumps(row)+"\n")' "$P/state/status-events.jsonl"
    printf 'HIMMEL-11001\tTask\t%s\tfixture\n' "$P_DRIFT_STATUS" > "$P/snapshot/jira.tsv"
    drift="$(PATH="$P/drift-bin:$PATH" GH_READ_ENV_ROOT="$P/emptyroot" TICKET_STATUS_STATE_DIR="$P/state" TICK_TRACKER_MIRROR_DIR="$M" WORKER_SESSION_JIRA_CLI="$P/drift-jira" HIMMEL_RELEASE_STATE_DIR="$P/release" bash "$HERE/status-drift.sh" --docs-dir "$P/drift-docs" --snapshot "$P/snapshot" 2> "$P/drift-stderr")"
    p_run --why-ticket HIMMEL-11001
    case "$variant" in
        done) has 'P11 actual drift positive nonvacuous' "$drift" 'HOLD-STALE HIMMEL-11001 on HIMMEL-11002 (Done)'; has 'P11 one-way predicate parity' "$P_OUT" 'stale-hold:' ;;
        open) lacks 'P11 actual drift open control' "$drift" 'HOLD-STALE '; lacks 'P11 predicate open control' "$P_OUT" 'stale-hold:' ;;
        todo) lacks 'P11b actual drift ranks To Do zero (known divergence)' "$drift" 'HOLD-STALE '; has 'P11b predicate To Do stale hold' "$P_OUT" 'stale-hold:' ;;
        closed) lacks 'P11c actual drift matches Done only (known divergence)' "$drift" 'HOLD-STALE '; has 'P11c predicate Done-category Closed' "$P_OUT" 'stale-hold:' ;;
    esac
done

p_reset
printf -- '---\nkey: HIMMEL-11001\n---\nWrites: scripts/lib/alpha.sh\n\nDoD\n- ready\n\nProof\n- control\n' > "$P/front-matter-draft"
p_run --why-ticket HIMMEL-11001 --body-file "$P/front-matter-draft"; p_verdict 'P15(c) partial front matter with direct description' 0
p_reset; p_mk HIMMEL-11001
cat > "$P/python-bin/python3" <<'EOF'
#!/usr/bin/env bash
if [ "$*" = '-I -' ]; then cat >/dev/null; cat "$P_STUB_OUTPUT"; exit "$P_STUB_RC"; fi  # read-sink-ok: the stub replays the output file this suite wrote under its scratch dir
exec "$P_REAL_PY" "$@"
EOF
chmod +x "$P/python-bin/python3"; export P_STUB_OUTPUT="$P/stub-output"
for variant in foreign-ready bad-gate mixed empty-unknown; do
    P_PATH="$P/python-bin:$PATH"
    case "$variant" in
        foreign-ready) P_STUB_RC=0; printf 'READY HIMMEL-11002\n' > "$P_STUB_OUTPUT" ;;
        bad-gate) P_STUB_RC=1; printf 'GATE HIMMEL-11001 invented: wrong grammar\n' > "$P_STUB_OUTPUT" ;;
        mixed) P_STUB_RC=0; printf 'READY HIMMEL-11001\nGATE HIMMEL-11001 no-proof: missing\n' > "$P_STUB_OUTPUT" ;;
        empty-unknown) P_STUB_RC=3; printf 'UNKNOWN HIMMEL-11001: \n' > "$P_STUB_OUTPUT" ;;
    esac
    p_run --why-ticket HIMMEL-11001; p_unknown "P8 malformed $variant"; has "P8 malformed $variant wrapper refusal" "$P_OUT" "unexpected exit $P_STUB_RC"
done
p_reset; p_mk HIMMEL-11001 'In Progress'; p_part HIMMEL-11001 7001 remaining; p_breadcrumb 7001 'edit scripts/lib/rem.sh'
printf 'print("malformed reader answer")\n' > "$P/malformed-reader.py"; P_READER="$P/malformed-reader.py"
p_run --why-ticket HIMMEL-11001; p_unknown 'P17 malformed reader'
printf '' > "$P/empty-reader.py"; P_READER="$P/empty-reader.py"
p_run --why-ticket HIMMEL-11001; p_unknown 'P17 empty reader'

p_reset; p_mk HIMMEL-11001
TMPDIR="$P/missing-temp-root" p_run --why-ticket HIMMEL-11001
p_unknown 'review F1 unavailable TMPDIR'
P_REAL_MKTEMP="$(command -v mktemp)"; export P_REAL_MKTEMP
for P_TMP_PHASE in quota out flags predicate; do
    p_reset; p_mk HIMMEL-11001
    mkdir -p "$P/failing-temp-bin" "$P/temp-$P_TMP_PHASE"
    export P_TMP_PHASE P_TMP_COUNT="$P/temp-count"
    printf '0\n' > "$P_TMP_COUNT"
    cat > "$P/failing-temp-bin/mktemp" <<'EOF'
#!/usr/bin/env bash
case "$*" in
    *next-dispatch-out*) [ "$P_TMP_PHASE" != out ] || exit 1 ;;
    *next-dispatch-flags*) [ "$P_TMP_PHASE" != flags ] || exit 1 ;;
esac
if [ "$1" = -d ]; then
    read -r n < "$P_TMP_COUNT"  # read-sink-ok: the stub's own counter file, created by this suite under its scratch dir
    n=$((n + 1)); printf '%s\n' "$n" > "$P_TMP_COUNT"
    [ "$P_TMP_PHASE" != quota ] || exit 1
    if [ "$P_TMP_PHASE" = predicate ] && [ "$n" -ge 2 ]; then exit 1; fi
fi
exec "$P_REAL_MKTEMP" "$@"
EOF
    chmod +x "$P/failing-temp-bin/mktemp"
    P_PATH="$P/failing-temp-bin:$PATH"
    TMPDIR="$P/temp-$P_TMP_PHASE" HIMMEL_QUOTA_DIR='' p_run --why-ticket HIMMEL-11001
    p_unknown "review F1 $P_TMP_PHASE allocation"
    require_ok "allocation failure temp scan" find "$P/temp-$P_TMP_PHASE" -mindepth 1 -print || exit 1
    if [ -n "$RESULT_OUT" ]; then
        fail "review F1 $P_TMP_PHASE leaked scratch"
    else pass "review F1 $P_TMP_PHASE removed scratch"; fi
done

p_reset; p_mk HIMMEL-11001
printf '\n{truncated\nnull\n[]\n{"event":"merge","stage":"pre-merge","result":"pending","key":"HIMMEL-11001","pr":"7119","head":"unconfirmed","contract":"no"}\n' > "$P/state/status-events.jsonl"
p_run --why-ticket HIMMEL-11001; p_verdict 'review F2 valid rows survive non-records' 1
has 'review F2 real target event remains a gate' "$P_OUT" 'merge of PR #7119 unconfirmed'

for order in no-code-first path-first; do
    p_reset; p_mk HIMMEL-11001 'To Do' 'No description scope'
    if [ "$order" = no-code-first ]; then
        p_comment $'readiness: scoped\nWrites: no code\nWrites: scripts/lib/alpha.sh'
    else p_comment $'readiness: scoped\nWrites: scripts/lib/alpha.sh\nWrites: no code'; fi
    p_run --why-ticket HIMMEL-11001; p_verdict "review F4 $order" 0
    has "review F4 $order retains the written path" "$P_OUT" 'readiness comment 2026-11-17T00:00:00Z: scripts/lib/alpha.sh'
done

p_reset; p_mk HIMMEL-11001; p_tree proof-scratch
export P_PROOF_DRAFT="$P/proof-draft-seen"
cat > "$PT/marketplace/plugins/himmel-ops/scripts/ticket-standard-check.sh" <<'EOF'
#!/usr/bin/env bash
previous=''
for argument in "$@"; do
    [ "$previous" != --draft ] || printf '%s\n' "$argument" > "$P_PROOF_DRAFT"
    previous="$argument"
done
sleep 20
EOF
mkdir -p "$P/proof-temp"; P_LIMIT=4
TMPDIR="$P/proof-temp" p_run --why-ticket HIMMEL-11001
p_unknown 'review F3 proof-check deadline'
if [ -s "$P_PROOF_DRAFT" ]; then
    read -r draft < "$P_PROOF_DRAFT"
    [ ! -e "${draft%/*}" ] && pass 'review F3 proof draft removed on timeout' || fail 'review F3 leaked proof draft directory'
else fail 'review F3 proof checker never reached'; fi

U8="$WORK/u8"; mkdir -p "$U8"
u8_root="$(cd "$(dirname "$SUT")/../../.." && pwd)"
U8T="$U8/tree"; mkdir -p "$U8T/scripts/handover"
cp -R "$u8_root/scripts/handover/chief-kit" "$U8T/scripts/handover/chief-kit"
cp -R "$u8_root/scripts/lib" "$U8T/scripts/lib"
mkdir -p "$U8T/marketplace/plugins/himmel-ops"
cp -R "$u8_root/marketplace/plugins/himmel-ops/scripts" "$U8T/marketplace/plugins/himmel-ops/scripts"
cat > "$U8T/scripts/lib/fleet_runtime.py" <<'PYEOF'
"""Fixture stand-in for fleet_runtime.py: the real module's source, run as this file, with every worker_state call, every
disposition subprocess and every open of a *.fleet.json file logged to $FR_COUNT_LOG. FR_NO_BATCH=1 turns the batch off."""
import os, sys
_source = open(os.environ['FR_REAL_SOURCE'], encoding='utf-8').read()
_guard = "if __name__ == '__main__':"
assert _source.count(_guard) == 1
exec(compile(_source.replace(_guard, 'if False:'), __file__, 'exec'))
_log = os.environ.get('FR_COUNT_LOG')


def _note(*fields):
    if _log:
        with open(_log, 'a') as stream:
            stream.write('\t'.join(str(f) for f in fields) + '\n')


def _hook(event, args):
    if event == 'open' and isinstance(args[0], (str, bytes, os.PathLike)) and os.fsdecode(args[0]).endswith('.fleet.json'):
        frames, frame = [], sys._getframe(1)
        while frame and len(frames) < 14:
            frames.append(frame.f_code.co_name)
            frame = frame.f_back
        _note('open', os.fsdecode(args[0]), ','.join(frames))


sys.addaudithook(_hook)
_worker_state = worker_state


def worker_state(doc, *args, **kwargs):
    disposition = kwargs.get('disposition', args[1] if len(args) > 1 else None)
    _note('worker_state', doc, 'single' if disposition is None else 'batch')
    return _worker_state(doc, *args, **kwargs)


if os.environ.get('FR_NO_BATCH') and 'WorkerStates' in globals():
    WorkerStates.batched = lambda self, doc: None
if __name__ == '__main__':
    _note('main', *sys.argv[1:])
    sys.exit(main())
PYEOF
cat > "$U8/lock.sh" <<'EOF'
#!/usr/bin/env bash
# queue-lock.sh status, by the doc's name: -live a fresh lock, -stale a held lock whose owner is gone, anything else free
case "$2" in
    *-live.md) printf '{\n  "heartbeat": "%s"\n}\nstatus: FRESH\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"; exit 11 ;;
    *-stale.md) printf 'status: STALE-DEAD (owner pid gone)\n'; exit 12 ;;
    *) echo free; exit 0 ;;
esac
EOF
chmod +x "$U8/lock.sh"
U8B="$U8/bucket"; U8H="$U8/home"; mkdir -p "$U8B" "$U8H/.himmel"
python3 -I - "$U8B" "$U8H" <<'PYEOF'
import json, os, sys
bucket, home = sys.argv[1:3]
anchor = os.path.join(bucket, 'fleet-control.json')


def doc(name, *lines):
    path = os.path.join(bucket, name)
    with open(path, 'w') as stream:
        stream.write('# worker\n' + ''.join(line + '\n' for line in lines))
    return path


D = dict(
    wrapped=doc('HIMMEL-101-N1-wrapped.md', '- 10:00 WRAPPED - done'),
    halted=doc('HIMMEL-102-N1-halted.md', '- 10:00 HALTED - stopped'),
    live=doc('HIMMEL-103-N1-live.md', '- 10:00 LIVE - working'),
    stale=doc('HIMMEL-104-N1-stale.md', '- 10:00 LIVE - working'),
    unknown=doc('HIMMEL-105-N1-unknown.md'),
    pending=doc('HIMMEL-107-N1-pending.md'),
    committed=doc('HIMMEL-108-N1-committed.md'),
    attempt_unknown=doc('HIMMEL-109-N1-attempt-unknown.md'),
    refused=doc('HIMMEL-110-N1-refused.md'),
    resumed=doc('HIMMEL-111-N1-resumed.md', '- 10:00 WRAPPED - done', '- 12:30 RESUMED - by hand'),
    rereg=doc('HIMMEL-112-N1-rereg.md'),
    legs_live=doc('HIMMEL-113-N1-legs-live.md', '- 10:00 LIVE - working'),
    legs_wrapped=doc('HIMMEL-114-N1-legs-wrapped.md', '- 10:00 WRAPPED - done'),
)
control = {'family': 'fam', 'anchor': anchor}


def rows(*names, pending=(), added='2026-11-18T08:00:00Z'):
    out = [dict(doc=D[n], label='N%d' % (i + 1), added=added, lane='native') for i, n in enumerate(names)]
    out += [dict(doc=D[n], label='P%d' % (i + 1), added=added, lane='native', registration='pending') for i, n in enumerate(pending)]
    return out


def manifest(name, workers):
    with open(os.path.join(bucket, name), 'w') as stream:
        json.dump({'schema': 1, 'workers': workers, 'control': control}, stream)


chain = 'HIMMEL-nextleg-2026-11-%s-roadmap-chief.fleet.json'
manifest(chain % '18A', rows('wrapped', 'live', 'unknown'))
manifest(chain % '17B', rows('wrapped', 'halted', 'stale', 'live', pending=('pending', 'committed', 'attempt_unknown', 'refused', 'resumed')))
manifest(chain % '17A', rows('wrapped', 'halted', 'stale', 'unknown', 'live'))
manifest(chain % '16C', rows('wrapped', 'halted', 'live', 'stale', 'unknown'))
manifest(chain % '16A', rows('wrapped', 'halted', 'live', 'stale', 'unknown', pending=('pending',)))
manifest(chain % '15A', rows('wrapped', 'halted', 'live', 'stale', 'unknown', pending=('rereg', 'refused')))
manifest('HIMMEL-nextleg-2026-11-17A-other-chief.fleet.json', rows('wrapped', 'live'))
# a manifest still written with the pre-rename array: the docs only it names are answered the same way
with open(os.path.join(bucket, chain % '15B'), 'w') as stream:
    json.dump({'schema': 1, 'legs': rows('legs_live', 'legs_wrapped'), 'control': control}, stream)
attempts = {}
for key, phase in (('pending', 'pending'), ('committed', 'committed'), ('attempt_unknown', 'unknown')):
    attempts['a-' + key] = dict(attempt_id='a-' + key, phase=phase, doc=D[key], name=os.path.basename(D[key])[:-3])
with open(anchor, 'w') as stream:
    json.dump({'family': 'fam', 'mode': 'active', 'generation': 1, 'target': 4, 'attempts': attempts}, stream)


def receipt(attempt, key, outcome, ts):
    return dict(v=2, kind='launch-attempt', ts=ts, attempt_id=attempt, name=os.path.basename(D[key])[:-3], doc=D[key], family='fam', outcome=outcome)


with open(os.path.join(home, '.himmel', 'launch-refusals.jsonl'), 'w') as stream:
    for row in (receipt('r1', 'refused', 'refused', '2026-11-18T09:00:00Z'), receipt('r2', 'resumed', 'complete', '2026-11-18T09:00:00Z'),
                receipt('r3', 'rereg', 'refused', '2026-11-18T07:00:00Z')):
        stream.write(json.dumps(row) + '\n')
PYEOF
U8M="$U8/mirror/HIMMEL"; mkdir -p "$U8M"
M_SAVE="$M"; M="$U8M"
for n in 101 102 103 104 105 107 108 109 110 111 112 113 114 120; do
    mk "HIMMEL-$n" "To Do" Medium '[]' '["v1.0.1"]' '[]' "u8 fixture $n" "Edit scripts/lib/u8-$n.sh only."
done
M="$M_SAVE"
printf 'v1.0.1\tfalse\t\n' > "$U8/mirror/HIMMEL.versions.tsv"
U8OWN="$U8B/HIMMEL-nextleg-2026-11-18A-roadmap-chief.fleet.json"
u8_nd() {
    local label="$1" nobatch="$2" rc=0; shift 2
    : > "$U8/count.$label"
    env HOME="$U8H" TICKET_STATUS_QUEUE_LOCK="$U8/lock.sh" TICKET_STATUS_STATE_DIR="$U8/state" FR_REAL_SOURCE="$u8_root/scripts/lib/fleet_runtime.py" \
        FR_COUNT_LOG="$U8/count.$label" ${nobatch:+FR_NO_BATCH=1} NEXT_DISPATCH_MIRROR="$U8M" NEXT_DISPATCH_GH_CMD="$WORK/gh" \
        bash "$U8T/scripts/handover/chief-kit/next-dispatchable.sh" --no-classify --workers-from "$U8OWN" "$@" > "$U8/out.$label" 2> "$U8/err.$label" || rc=$?
    printf '%s\n' "$rc" > "$U8/rc.$label" || exit 1
    if [ "$rc" -ne 0 ]; then fail "(U8) $label: dispatcher exited $rc"; exit 1; fi
}
u8_modes=("list|--top 40" "resume|--resume-only --top 40" "why|--why --top 40" "dispositions|--dispositions --top 40")
for mode in "${u8_modes[@]}"; do
    name="${mode%%|*}"; args="${mode#*|}"
    # shellcheck disable=SC2086  # the mode's arguments are word-split on purpose
    u8_nd "$name" "" $args
    # shellcheck disable=SC2086
    u8_nd "$name.single" 1 $args
    [ "$(cat "$U8/rc.$name")" = 0 ] && pass "(U8) $name: the dispatcher exits 0" || fail "(U8) $name: rc $(cat "$U8/rc.$name"): $(head -c 300 "$U8/err.$name")"
    cmp -s "$U8/out.$name" "$U8/out.$name.single" && pass "(U8) $name: the batched read prints the same bytes as one read per doc" \
        || fail "(U8) $name: the batched read differs from one read per doc: $(diff "$U8/out.$name" "$U8/out.$name.single" | head -5)"
    [ -s "$U8/out.$name" ] && pass "(U8) $name: the dispatcher printed something" || fail "(U8) $name: the dispatcher printed nothing"
    [ -z "${ND_U8_EVIDENCE:-}" ] || { mkdir -p "$ND_U8_EVIDENCE"; cp "$U8/out.$name" "$ND_U8_EVIDENCE/out.$name"; }
done
u8_list="$(cat "$U8/out.list")"
for key in 101 102 110 114 120; do has "(U8) a ticket no live worker holds is offered: HIMMEL-$key" "$u8_list" "${TAB}HIMMEL-$key${TAB}"; done
for key in 103 104 105 107 108 109 112 113; do lacks "(U8) a ticket a worker in doubt or alive holds is withheld: HIMMEL-$key" "$u8_list" "${TAB}HIMMEL-$key${TAB}"; done
cl="$U8/count.list"
u8_max_per_doc="$(awk -F'\t' '$1 == "worker_state" { c[$2]++ } END { m = 0; for (d in c) if (c[d] > m) m = c[d]; print m + 0 }' "$cl")"
u8_docs="$(awk -F'\t' '$1 == "worker_state" { c[$2]++ } END { n = 0; for (d in c) n++; print n }' "$cl")"
u8_single="$(awk -F'\t' '$1 == "worker_state" && $3 == "single" { n++ } END { print n + 0 }' "$cl")"
u8_subproc="$(awk -F'\t' '$1 == "main" { n++ } END { print n + 0 }' "$cl")"
u8_scan_max="$(awk -F'\t' '$1 == "open" && $3 ~ /read_directory/ { c[$2]++ } END { m = 0; for (p in c) if (c[p] > m) m = c[p]; print m + 0 }' "$cl")"
u8_scan_paths="$(awk -F'\t' '$1 == "open" && $3 ~ /read_directory/ { c[$2] = 1 } END { n = 0; for (p in c) n++; print n }' "$cl")"
u8_single_reads="$(awk -F'\t' '$1 == "open" && $3 ~ /(disposition|protected)/ { n++ } END { print n + 0 }' "$cl")"
[ "$u8_docs" -ge 10 ] && pass "(U8) the run asked about the fixture's docs ($u8_docs unique)" || fail "(U8) the run asked about $u8_docs docs only"
u8_eq() { [ "$2" = "$3" ] && pass "$1" || fail "$1 (want '$3', got '$2')"; }
u8_eq "(U8) count: worker_state is evaluated once per unique doc, never twice" "$u8_max_per_doc" 1
u8_eq "(U8) count: every evaluation took its disposition from the one batch read" "$u8_single" 0
u8_eq "(U8) count: no disposition subprocess started" "$u8_subproc" 0
u8_eq "(U8) count: no manifest was opened by the one-doc disposition" "$u8_single_reads" 0
u8_eq "(U8) count: each manifest of the directory was read once by the batch" "$u8_scan_max" 1
u8_eq "(U8) count: the batch read every manifest of the directory" "$u8_scan_paths" "$(find "$U8B" -maxdepth 1 -name '*.fleet.json' | grep -c .)"
printf '{not json' > "$U8B/zz-broken.fleet.json"
u8_nd broken ""  --top 40
u8_nd broken.single 1 --top 40
cmp -s "$U8/out.broken" "$U8/out.broken.single" && pass "(U8) a manifest the batch cannot read: the output is the one-doc output" \
    || fail "(U8) a manifest the batch cannot read changed the output: $(diff "$U8/out.broken" "$U8/out.broken.single" | head -5)"
u8_eq "(U8) a manifest the batch cannot read: no doc is answered from the batch" "$(awk -F'\t' '$1 == "worker_state" && $3 == "batch" { n++ } END { print n + 0 }' "$U8/count.broken")" 0
u8_eq "(U8) a manifest the batch cannot read: each doc is still evaluated once" \
    "$(awk -F'\t' '$1 == "worker_state" { c[$2]++ } END { m = 0; for (d in c) if (c[d] > m) m = c[d]; print m + 0 }' "$U8/count.broken")" 1
rm -f "$U8B/zz-broken.fleet.json"
U8B2="$U8/bucket2"; U8H2="$U8/home2"; mkdir -p "$U8H2"; cp -R "$U8B" "$U8B2"; rm -f "$U8B2/fleet-control.json"
for f in "$U8B2"/*.fleet.json; do sed "s#$U8B#$U8B2#g" "$f" > "$f.tmp" && mv "$f.tmp" "$f"; done
U8B_SAVE="$U8B"; U8OWN_SAVE="$U8OWN"; U8H_SAVE="$U8H"
U8B="$U8B2"; U8OWN="$U8B2/HIMMEL-nextleg-2026-11-18A-roadmap-chief.fleet.json"; U8H="$U8H2"
for mode in "${u8_modes[@]}"; do
    name="${mode%%|*}"; args="${mode#*|}"
    # shellcheck disable=SC2086
    u8_nd "plain-$name" "" $args
    # shellcheck disable=SC2086
    u8_nd "plain-$name.single" 1 $args
    cmp -s "$U8/out.plain-$name" "$U8/out.plain-$name.single" && pass "(U8) no anchor, $name: the batched read prints the same bytes as one read per doc" \
        || fail "(U8) no anchor, $name: the batched read differs from one read per doc: $(diff "$U8/out.plain-$name" "$U8/out.plain-$name.single" | head -5)"
    [ -s "$U8/out.plain-$name" ] && pass "(U8) no anchor, $name: the dispatcher printed something" || fail "(U8) no anchor, $name: the dispatcher printed nothing"
    [ -z "${ND_U8_EVIDENCE:-}" ] || cp "$U8/out.plain-$name" "$ND_U8_EVIDENCE/out.plain-$name"
done
cl="$U8/count.plain-list"
u8_eq "(U8) no anchor, count: worker_state is evaluated once per unique doc" "$(awk -F'\t' '$1 == "worker_state" { c[$2]++ } END { m = 0; for (d in c) if (c[d] > m) m = c[d]; print m + 0 }' "$cl")" 1
u8_eq "(U8) no anchor, count: every evaluation took its disposition from the one batch read" "$(awk -F'\t' '$1 == "worker_state" && $3 == "single" { n++ } END { print n + 0 }' "$cl")" 0
u8_eq "(U8) no anchor, count: no disposition subprocess started" "$(awk -F'\t' '$1 == "main" { n++ } END { print n + 0 }' "$cl")" 0
u8_eq "(U8) no anchor, count: each manifest was read once by the batch" "$(awk -F'\t' '$1 == "open" && $3 ~ /read_directory/ { c[$2]++ } END { m = 0; for (p in c) if (c[p] > m) m = c[p]; print m + 0 }' "$cl")" 1
U8B="$U8B_SAVE"; U8OWN="$U8OWN_SAVE"; U8H="$U8H_SAVE"

U8B4="$U8/bucket4"; mkdir -p "$U8B4"
U8MISS="$U8B4/HIMMEL-106-N1-missing.md"
for stamp in 18A 17A 16C 16A 15A; do
    printf '{"schema":1,"workers":[{"doc":"%s","label":"N1"}]}\n' "$U8MISS" > "$U8B4/HIMMEL-nextleg-2026-11-$stamp-recovery-chief.fleet.json"
done
U8M4="$U8/mirror4/HIMMEL"; mkdir -p "$U8M4"
M_SAVE="$M"; M="$U8M4"; mk HIMMEL-106 "To Do" Medium '[]' '["v1.0.1"]' '[]' "u8 a doc nobody can open" "Edit scripts/lib/u8-106.sh only."; M="$M_SAVE"
printf 'v1.0.1\tfalse\t\n' > "$U8/mirror4/HIMMEL.versions.tsv"
U8M_SAVE="$U8M"; U8OWN_SAVE="$U8OWN"
U8M="$U8M4"; U8OWN="$U8B4/HIMMEL-nextleg-2026-11-18A-recovery-chief.fleet.json"
for mode in "${u8_modes[@]}"; do
    name="${mode%%|*}"; args="${mode#*|}"
    # shellcheck disable=SC2086
    u8_nd "missing-$name" "" $args
    # shellcheck disable=SC2086
    u8_nd "missing-$name.single" 1 $args
    [ "$(cat "$U8/rc.missing-$name")" = 0 ] && pass "(U8) a doc nobody can open, $name: the dispatcher exits 0" || fail "(U8) a doc nobody can open, $name: rc $(cat "$U8/rc.missing-$name"): $(head -c 300 "$U8/err.missing-$name")"
    cmp -s "$U8/out.missing-$name" "$U8/out.missing-$name.single" && pass "(U8) a doc nobody can open, $name: the batched read prints the same bytes as one read per doc" \
        || fail "(U8) a doc nobody can open, $name: the batched read differs from one read per doc: $(diff "$U8/out.missing-$name" "$U8/out.missing-$name.single" | head -5)"
    [ -z "${ND_U8_EVIDENCE:-}" ] || cp "$U8/out.missing-$name" "$ND_U8_EVIDENCE/out.missing-$name"
done
lacks "(U8) a doc nobody can open: its own ticket is not offered" "$(cat "$U8/out.missing-list")" "${TAB}HIMMEL-106${TAB}"
u8_eq "(U8) a doc nobody can open: it gets one worker-state answer though five manifests name it" "$(awk -F'\t' '$1 == "worker_state" { c[$2]++ } END { m = 0; for (d in c) if (c[d] > m) m = c[d]; print m + 0 }' "$U8/count.missing-list")" 1
u8_eq "(U8) a doc nobody can open: it is the one doc asked about" "$(awk -F'\t' '$1 == "worker_state" { c[$2]++ } END { n = 0; for (d in c) n++; print n }' "$U8/count.missing-list")" 1
U8M="$U8M_SAVE"; U8OWN="$U8OWN_SAVE"

cp "$U8T/scripts/lib/ticket-status.sh" "$U8/ticket-status.good"
printf 'exit 1\n' > "$U8T/scripts/lib/ticket-status.sh"
u8_nd failing "" --top 40
cp "$U8/ticket-status.good" "$U8T/scripts/lib/ticket-status.sh"
u8_failing="$(cat "$U8/out.failing")"
[ "$(cat "$U8/rc.failing")" = 0 ] && pass "(U8) a helper that fails: the dispatcher still exits 0" || fail "(U8) a helper that fails: rc $(cat "$U8/rc.failing")"
for key in 101 102 114; do lacks "(U8) a helper that fails reads unknown, so a ticket whose doc is not proven wrapped is withheld: HIMMEL-$key" "$u8_failing" "${TAB}HIMMEL-$key${TAB}"; done
for key in 110 120; do has "(U8) a helper that fails does not hide a ticket no worker row names: HIMMEL-$key" "$u8_failing" "${TAB}HIMMEL-$key${TAB}"; done
U8B3="$U8/bucket3"; mkdir -p "$U8B3/sub1" "$U8B3/sub2"
printf '# worker\n- 10:00 WRAPPED - done\n' > "$U8B3/sub1/HIMMEL-115-N1-live.md"
printf '# worker\n- 10:00 LIVE - working\n' > "$U8B3/sub2/HIMMEL-115-N1-live.md"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N1"}]}\n' "$U8B3/sub1/HIMMEL-115-N1-live.md" > "$U8B3/HIMMEL-nextleg-2026-11-18A-roadmap-chief.fleet.json"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N2"}]}\n' "$U8B3/sub2/HIMMEL-115-N1-live.md" > "$U8B3/HIMMEL-nextleg-2026-11-17A-roadmap-chief.fleet.json"
M_SAVE="$M"; M="$U8M"; mk HIMMEL-115 "To Do" Medium '[]' '["v1.0.1"]' '[]' "u8 one basename in two directories" "Edit scripts/lib/u8-115.sh only."; M="$M_SAVE"
U8OWN_SAVE="$U8OWN"; U8OWN="$U8B3/HIMMEL-nextleg-2026-11-18A-roadmap-chief.fleet.json"
u8_nd samebase "" --top 40
U8OWN="$U8OWN_SAVE"
u8_same="$(cat "$U8/out.samebase")"
lacks "(U8) two docs with one basename keep their own states: the live one holds its ticket although the wrapped one was asked first" "$u8_same" "${TAB}HIMMEL-115${TAB}"
has "(U8) two docs with one basename: a ticket no worker holds is still offered" "$u8_same" "${TAB}HIMMEL-120${TAB}"
u8_eq "(U8) two docs with one basename are each evaluated once" "$(awk -F'\t' '$1 == "worker_state" { c[$2]++ } END { n = 0; for (d in c) n++; print n }' "$U8/count.samebase")" 2

OW="$WORK/ow9335"; mkdir -p "$OW"
ow_mirror() {
    OW_M="$OW/$1/HIMMEL"; mkdir -p "$OW_M"
    local M="$OW_M"
    mk HIMMEL-60 "In Progress" High '[]' '["v1.0.1"]' '[]' "orphan with a scope" "Edit scripts/lib/s1.sh only."
    mk HIMMEL-63 "In Progress" High '[]' '["v1.0.1"]' '[]' "bundle sibling with no PR" "Edit scripts/lib/s3.sh only."
    mk HIMMEL-65 "IN CI" High '[]' '["v1.0.1"]' '[]' "in CI with no merged PR" "Edit scripts/lib/s5.sh only."
    mk HIMMEL-90 "To Do" High '[]' '["v1.0.1"]' '[]' "free to do" "Edit scripts/lib/x.sh only."
    printf 'v1.0.1\tfalse\t\n' > "$OW/$1/HIMMEL.versions.tsv"
}
ow_mk() { local M="$OW_M"; mk "$@"; }
ow_run() { NEXT_DISPATCH_MIRROR="$OW_M" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify2" bash "$SUT" "$@" 2>/dev/null; }
ow_run2() { NEXT_DISPATCH_MIRROR="$OW_M" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify2" bash "$SUT" "$@" 2>&1; }
ow_err() { { NEXT_DISPATCH_MIRROR="$OW_M" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify2" bash "$SUT" "$@" > /dev/null; } 2>&1; }
ow_oracle() {
    HOME="${2:-$HOME}" bash -c '. "$1/ticket-status.sh"; ts_worker_state "$2"' fleet-runtime "$HERE/../../lib" "$1" 2>/dev/null
}
ow_n() { printf '%s\n' "$1" | grep -c -E "$2" || true; }
ow_tree_sum() { find "$OW" "$HOME" "$HANDOVER_DIR" "$TICKET_STATUS_STATE_DIR" -type f -exec cksum {} + 2>/dev/null | LC_ALL=C sort | cksum; }
ow_doc() { printf '# worker\n\n## Results\n%s\n' "$2" > "$1"; }
ow_lockstub() {
    { printf '#!/usr/bin/env bash\n'; printf 'printf "%%s\\n" "$*" >> "%s/qlock.log"\n' "$OW"; [ -z "$2" ] || printf 'echo "%s"\n' "$2"; printf 'exit %s\n' "$3"; } > "$1"
    chmod +x "$1"
}

mkdir -p "$OW/x6a/HIMMEL" "$OW/x6b/HIMMEL"
OW_M="$OW/x6a/HIMMEL"; ow_mk HIMMEL-420 "In Progress" Low '["must-v1.0.1"]' '[]' '[]' "only a worker-less pool ticket" "Edit scripts/lib/t1.sh only."
printf 'v1.0.1\tfalse\t\n' > "$OW/x6a/HIMMEL.versions.tsv"
OW_M="$OW/x6b/HIMMEL"; ow_mk HIMMEL-160 "To Do" Highest '[]' '["v1.0.1"]' '[]' "only tier5" "Edit scripts/lib/w1.sh only."
S1_LINE='^# owner unknown: the fleet \(no worker source named\); withheld: RESUME, IN CI, STACKABLE, SERIES FAMILY, To Do, DESIGN, NEXT-TIER; reconcile: pass --workers-from <manifest> or --owners <keys>$'
OW_M="$OW/x6a/HIMMEL"
ow_x6n_out="$(ow_run --priority-pool-only)"; ow_x6n_err="$(ow_err --priority-pool-only)"
has "10557 S1: the n12 shape says on stderr that it has no worker source" "$ow_x6n_err" "no worker source"
lacks "10557 S1: the n12 shape offers no RESUME row" "$ow_x6n_out" "RESUME${TAB}"
check "10557 S1: the n12 shape prints one owner-unknown line for the fleet" "1" "$(ow_n "$ow_x6n_out" "$S1_LINE")"
has "10557 S1: the n12 shape prints POOL-EMPTY" "$ow_x6n_out" "POOL-EMPTY"
OW_M="$OW/x6b/HIMMEL"
ow_x6e_out="$(ow_run --priority-pool-only)"; ow_x6e_err="$(ow_err --priority-pool-only)"
has "10557 S1: the e8 shape says on stderr that it has no worker source" "$ow_x6e_err" "no worker source"
check "10557 S1: the e8 shape prints one owner-unknown line for the fleet" "1" "$(ow_n "$ow_x6e_out" "$S1_LINE")"
has "10557 S1: the e8 shape prints POOL-EMPTY" "$ow_x6e_out" "POOL-EMPTY"
lacks "10557 S1: the e8 shape lists no next-tier candidate" "$ow_x6e_out" "NEXT-TIER${TAB}"
lacks "10557 S1: the e8 shape lists no To Do row" "$ow_x6e_out" "HIMMEL-160${TAB}"
lacks "10557 S1: the e8 shape lists no DESIGN row" "$ow_x6e_out" "DESIGN${TAB}"
has "10557 S1.ctl: a core ticket with no signed spec lists DESIGN when a worker source is named" "$(runcg "$CGM" --priority-pool-only --owners "$KP-999")" "DESIGN${TAB}HIMMEL-901${TAB}NO-SPEC"
lacks "10557 S1: with no worker source the same core ticket lists no DESIGN row" "$(runcg "$CGM" --priority-pool-only)" "DESIGN${TAB}"
ow_x6t_out="$(ow_run --priority-pool-only --top 8)"; ow_x6t_err="$(ow_err --priority-pool-only --top 8)"
has "10557 S1: the e10 shape says on stderr that it has no worker source" "$ow_x6t_err" "no worker source"
check "10557 S1: the e10 shape prints one owner-unknown line for the fleet" "1" "$(ow_n "$ow_x6t_out" "$S1_LINE")"
has "10557 S1: the e10 shape prints pool=0/8,LOW" "$ow_x6t_out" "pool=0/8,LOW"
lacks "10557 S1: the e10 shape lists no next-tier candidate" "$ow_x6t_out" "NEXT-TIER${TAB}"
mkdir -p "$OW/x6c/HIMMEL"; printf 'v1.0.1\tfalse\t\n' > "$OW/x6c/HIMMEL.versions.tsv"
OW_M="$OW/x6c/HIMMEL"; ow_mk HIMMEL-430 "To Do" High '["must-v1.0.1"]' '["v1.0.1"]' '[]' "a pool To Do" "Edit scripts/lib/t2.sh only."
ow_x6d_out="$(ow_run --priority-pool-only --dispositions)"
check "10557 S1: with --dispositions one owner-unknown line for the fleet" "1" "$(ow_n "$ow_x6d_out" "$S1_LINE")"
lacks "10557 S1: with --dispositions the pool To Do is not listed" "$ow_x6d_out" "HIMMEL-430${TAB}"
has "10557 S1: with --dispositions the To Do disposition names no worker source" "$ow_x6d_out" "# disposition HIMMEL-430 owner unknown: no worker source named (see the # owner unknown line)"
OW_M="$OW/x6a/HIMMEL"
has "10557 S1.ctl: with an --owners key the same pool lists the worker-less ticket" "$(ow_run --priority-pool-only --owners "$KP-999")" "RESUME${TAB}HIMMEL-420"

ow_mirror x2
mkfleet "$OW/fleet-x2.json" "N1:$WORKER"
ow_x2_set="$( export WORKERS_FROM="$OW/fleet-x2.json"; ow_run --why-ticket "$KP-90" )"
ow_x2_unset="$( unset WORKERS_FROM; ow_run --why-ticket "$KP-90" )"
check "9335 X2: --why-ticket answers the same with and without WORKERS_FROM in the environment" "$ow_x2_unset" "$ow_x2_set"
has "9335 X2.ans: the --why-ticket answer is a verdict for the ticket" "$ow_x2_unset" "HIMMEL-90"
ow_run --why-ticket "$KP-90" --workers-from "$OW/fleet-x2.json" > /dev/null; ow_x2_rc=$?
check "9335 X2.rc: --why-ticket with --workers-from exits 2" "2" "$ow_x2_rc"

ow_mirror u10
mkdir -p "$OW/u10"
ow_doc "$OW/u10/HIMMEL-63-N10-done.md" "- 10:30 WRAPPED - done"
mkfleet "$OW/u10/fleet-w.json" "N10:$OW/u10/HIMMEL-63-N10-done.md"
ow_u10w="$(ow_run --resume-only --workers-from "$OW/u10/fleet-w.json")"
has "9335 U10: a WRAPPED own doc frees its ticket: RESUME HIMMEL-63 lists" "$ow_u10w" "RESUME${TAB}HIMMEL-63"
lacks "9335 U10: a WRAPPED own doc prints no owner-unknown line" "$ow_u10w" "# owner unknown"
ow_doc "$OW/u10/HIMMEL-63-N10-live.md" "- 10:00 LIVE - started"
mkfleet "$OW/u10/fleet-l.json" "N10:$OW/u10/HIMMEL-63-N10-live.md"
ow_u10l="$(ow_run --resume-only --workers-from "$OW/u10/fleet-l.json")"
lacks "9335 U10.ctl: the same doc ending LIVE holds the ticket" "$ow_u10l" "RESUME${TAB}HIMMEL-63"

ow_mirror sb3
mkdir -p "$OW/sb3"
ow_doc "$OW/sb3/HIMMEL-71-N14-own.md" "- 10:00 LIVE - started"
mkfleet "$OW/sb3/HIMMEL-nextleg-2026-11-18B-ow.fleet.json" "N14:$OW/sb3/HIMMEL-71-N14-own.md"
ow_doc "$OW/sb3/HIMMEL-63-N15-sib.md" "- 10:30 WRAPPED - done"
mkfleet "$OW/sb3/HIMMEL-nextleg-2026-11-17A-ow.fleet.json" "N15:$OW/sb3/HIMMEL-63-N15-sib.md"
ow_sb3="$(ow_run --resume-only --workers-from "$OW/sb3/HIMMEL-nextleg-2026-11-18B-ow.fleet.json")"
has "9335 SB3: a sibling doc that ends WRAPPED frees its ticket: RESUME HIMMEL-63 lists" "$ow_sb3" "RESUME${TAB}HIMMEL-63"
lacks "9335 SB3: a sibling doc that ends WRAPPED prints no owner-unknown line" "$ow_sb3" "# owner unknown"
ow_doc "$OW/sb3/HIMMEL-63-N15-sib.md" "- 10:00 LIVE - started"
ow_sb3l="$(ow_run --resume-only --workers-from "$OW/sb3/HIMMEL-nextleg-2026-11-18B-ow.fleet.json")"
lacks "9335 SB3.ctl: the same sibling doc ending LIVE holds the ticket" "$ow_sb3l" "RESUME${TAB}HIMMEL-63"

ow_mirror p1
mkdir -p "$OW/p1"
for ow_pm in READY:71 LIVE:72 WRAPPED:73 HALTED:74 PARKED-USAGE:75; do
    ow_mark="${ow_pm%%:*}"; ow_key="${ow_pm##*:}"
    ow_ok="$(printf '%s' "$ow_mark" | tr '[:upper:]' '[:lower:]')"
    ow_mk "HIMMEL-$ow_key" "In Progress" High '[]' '["v1.0.1"]' '[]' "marker $ow_mark" "Edit scripts/lib/p$ow_key.sh only."
    ow_pdoc="$OW/p1/HIMMEL-$ow_key-N$ow_key-$ow_ok.md"
    ow_doc "$ow_pdoc" "- 10:00 $ow_mark - marker under test"
    mkfleet "$OW/p1/fleet-$ow_key.json" "N$ow_key:$ow_pdoc"
    ow_orc="$(ow_oracle "$ow_pdoc")"
    case "$ow_mark" in WRAPPED|HALTED) ow_want=wrapped ;; *) ow_want=held ;; esac
    [ "$ow_orc" = wrapped ] || ow_orc=held
    check "9335 P1: the oracle answers $ow_want for a doc whose newest marker is $ow_mark" "$ow_want" "$ow_orc"
    ow_pl="$(ow_run --resume-only --workers-from "$OW/p1/fleet-$ow_key.json")"
    if [ "$ow_want" = wrapped ]; then
        has "9335 P1: a doc ending $ow_mark frees its ticket" "$ow_pl" "RESUME${TAB}HIMMEL-$ow_key"
    else
        lacks "9335 P1: a doc ending $ow_mark holds its ticket" "$ow_pl" "RESUME${TAB}HIMMEL-$ow_key"
    fi
done

ow_mirror p2
mkdir -p "$OW/p2"
ow_mk HIMMEL-76 "In Progress" High '[]' '["v1.0.1"]' '[]' "live doc under a lock stub" "Edit scripts/lib/p76.sh only."
ow_doc "$OW/p2/HIMMEL-76-N76-live.md" "- 10:00 LIVE - started"
mkfleet "$OW/p2/fleet.json" "N76:$OW/p2/HIMMEL-76-N76-live.md"
for ow_ls in "dead:status: STALE-DEAD:12" "stale:status: STALE (age 9999s >= ttl 1800s):12" "free::0"; do
    ow_lname="${ow_ls%%:*}"; ow_rest="${ow_ls#*:}"; ow_lline="${ow_rest%:*}"; ow_lrc="${ow_rest##*:}"
    ow_lockstub "$OW/p2/lock-$ow_lname.sh" "$ow_lline" "$ow_lrc"
    : > "$OW/qlock.log"
    ow_p2="$(TICKET_STATUS_QUEUE_LOCK="$OW/p2/lock-$ow_lname.sh" ow_run --resume-only --workers-from "$OW/p2/fleet.json")"
    lacks "9335 P2: a $ow_lname lock over a LIVE doc leaves the ticket owned" "$ow_p2" "RESUME${TAB}HIMMEL-76"
    [ -s "$OW/qlock.log" ] && pass "9335 P2: the $ow_lname lock stub was asked (the lock stage was reached)" || fail "9335 P2: the $ow_lname lock stub was never asked"
done

ow_mirror p3
mkdir -p "$OW/p3"
ow_mk HIMMEL-77 "In Progress" High '[]' '["v1.0.1"]' '[]' "old live doc under a held lock" "Edit scripts/lib/p77.sh only."
ow_lockstub "$OW/p3/lock-held.sh" "status: FRESH" 11
mkfleet "$OW/p3/fleet.json" "N77:$OW/p3/HIMMEL-77-N77-live.md"
for ow_age in old fresh; do
    ow_doc "$OW/p3/HIMMEL-77-N77-live.md" "- 08:00 LIVE - started"
    [ "$ow_age" = old ] && ago "$OW/p3/HIMMEL-77-N77-live.md" 48
    : > "$OW/qlock.log"
    ow_p3="$(TICKET_STATUS_QUEUE_LOCK="$OW/p3/lock-held.sh" ow_run --resume-only --workers-from "$OW/p3/fleet.json")"
    lacks "9335 P3: the $ow_age LIVE doc under a held lock leaves the ticket owned" "$ow_p3" "RESUME${TAB}HIMMEL-77"
    [ -s "$OW/qlock.log" ] && pass "9335 P3: the $ow_age run asked the lock stub" || fail "9335 P3: the $ow_age run never asked the lock stub"
done


ow_go() { ow_run "$@" > "$OW/last.out"; OW_RC=$?; OW_OUT="$(cat "$OW/last.out")"; }
ow_go2() { ow_run2 "$@" > "$OW/last.out"; OW_RC=$?; OW_OUT="$(cat "$OW/last.out")"; }
ow_forged() { printf '%s\n' "$1" | grep -cE "^LOCAL${TAB}${KP}-9([^0-9]|\$)" || true; }
ow_norm() { sed 's/live worker [A-Za-z0-9._-]*/live worker L/; s/chief on [^ ]*/chief on S/; s/mirror_age_min=[0-9]*/mirror_age_min=N/'; }

ow_mirror m1
M1_LINE_TAIL='withheld: RESUME, IN CI, STACKABLE, SERIES FAMILY, To Do, DESIGN, NEXT-TIER; reconcile: repair the manifest file by hand (fleet-manifest.sh refuses an invalid one) or pass a readable --workers-from manifest'
m1_case() {
    printf '%s\n' "$2" > "$OW/m1/m1$1.fleet.json"
    ow_go2 --resume-only --workers-from "$OW/m1/m1$1.fleet.json"
    check "10557 M1 ($1): exit 0" "0" "$OW_RC"
    lacks "10557 M1 ($1): no Traceback" "$OW_OUT" "Traceback"
    require_ok match_count grep_matches -cxF "# owner unknown: the fleet (manifest m1$1.fleet.json malformed); $M1_LINE_TAIL" <<< "$OW_OUT" || exit 1
    match_count=$RESULT_OUT
    check "10557 M1 ($1): one owner-unknown line names the malformed manifest" "1" "$match_count"
}
m1_case a '{"schema":1,"workers":[7]}'
m1_case b '{"schema":1,"workers":[{"doc":7,"label":"N1"}]}'
m1_case c '{"schema":1,"workers":null,"legs":[{"doc":"/x/HIMMEL-63-N1-a.md","label":"N1"}]}'
m1_case d '[{"doc":"/x/HIMMEL-63-N1-a.md","label":"N1"}]'
m1_case e '{"schema":1,"workers":[{"doc":null,"label":"N1"}]}'
m1_case f '{"schema":1,"workers":[{"doc":"/x/HIMMEL-63-N1-a.md","label":["N1"]}]}'
m1_case g '{"schema":1,"workers":[{"doc":"/x/HIMMEL-63-N1-a.md","label":{"n":1}}]}'
printf '# worker\n> **Writes:** scripts/lib/s3.sh\n\n## Results\n- 10:00 LIVE - started\n' > "$OW/m1/HIMMEL-63-N1-ctl.md"
mkfleet "$OW/m1/m1ctl.fleet.json" "N1:$OW/m1/HIMMEL-63-N1-ctl.md"
ow_go2 --resume-only --workers-from "$OW/m1/m1ctl.fleet.json"
lacks "10557 M1.ctl: a valid manifest prints no owner-unknown line" "$OW_OUT" "# owner unknown"
lacks "10557 M1.ctl: its readable worker holds its ticket" "$OW_OUT" "RESUME${TAB}HIMMEL-63"
has "10557 M1.ctl: the orphan lists" "$OW_OUT" "RESUME${TAB}HIMMEL-60"

ow_mirror p10557
P1D="$OW/p10557"
printf '# worker\n\n## Results\n- 10:00 LIVE - started\n' > "$P1D/HIMMEL-63-N1-p1.md"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N\\ud800"}]}\n' "$P1D/HIMMEL-63-N1-p1.md" > "$P1D/p1.fleet.json"
ow_go --workers-from "$P1D/p1.fleet.json"
check "10557 P1: a lone surrogate in an own label: ND exits 0" "0" "$OW_RC"
has "10557 P1: the overlap note shows the surrogate escaped" "$OW_OUT" '# overlap unknown for live worker N\ud800'
printf '{"schema":1,"workers":[{"doc":"%s","label":"N1\\nRESUME\\tHIMMEL-5"}]}\n' "$P1D/HIMMEL-63-N1-p1.md" > "$P1D/p1nl.fleet.json"
ow_go --workers-from "$P1D/p1nl.fleet.json"
check "10557 P1.nl: a newline in an own label: ND exits 0" "0" "$OW_RC"
check "10557 P1.nl: no stdout line is a RESUME row split out of the label" "0" "$(ow_n "$OW_OUT" "^RESUME${TAB}HIMMEL-5(${TAB}|\$)")"
has "10557 P1.nl: the overlap note shows the label escaped" "$OW_OUT" '# overlap unknown for live worker N1\nRESUME\tHIMMEL-5'
printf '# worker\n> **Writes:** scripts/lib/x.sh\n\n## Results\n- 10:00 LIVE - started\n' > "$P1D/HIMMEL-63-N1-p1w.md"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N1\\nRESUME\\tHIMMEL-5"}]}\n' "$P1D/HIMMEL-63-N1-p1w.md" > "$P1D/p1ov.fleet.json"
ow_go --workers-from "$P1D/p1ov.fleet.json"
check "10557 P1.ov: a newline label in an overlap line splits out no RESUME row" "0" "$(ow_n "$OW_OUT" "^RESUME${TAB}HIMMEL-5(${TAB}|\$)")"
has "10557 P1.ov: the overlap line shows the label escaped" "$OW_OUT" '# overlap HIMMEL-90 scripts/lib/x.sh with live worker N1\nRESUME\tHIMMEL-5'
printf '{"schema":1,"workers":[{"doc":"%s","label":7}]}\n' "$P1D/HIMMEL-63-N1-p1w.md" > "$P1D/p1num.fleet.json"
ow_go --workers-from "$P1D/p1num.fleet.json"
check "10557 P1.num: a numeric label on a scoped worker: ND exits 0" "0" "$OW_RC"
has "10557 P1.num: the overlap line shows the number" "$OW_OUT" "# overlap HIMMEL-90 scripts/lib/x.sh with live worker 7"
OW_LINE_TAIL="withheld: RESUME, IN CI, STACKABLE, SERIES FAMILY, To Do, DESIGN, NEXT-TIER; reconcile: restore the doc, record the worker's end, or fleet-manifest.sh remove"

ow_mirror u1
ow_u1m="$OW_M"
mkfleet "$OW/fleet-u1.json" "N11:$OW/HIMMEL-62-N11-gone.md"
ow_u1="$(ow_run --resume-only --workers-from "$OW/fleet-u1.json")"
lacks "9335 U1: an own doc that cannot be opened withholds the orphan HIMMEL-60" "$ow_u1" "RESUME${TAB}HIMMEL-60"
lacks "9335 U1: an own doc that cannot be opened withholds the bundle sibling HIMMEL-63" "$ow_u1" "RESUME${TAB}HIMMEL-63"
lacks "9335 U1: an own doc that cannot be opened withholds the IN CI ticket HIMMEL-65" "$ow_u1" "RESUME${TAB}HIMMEL-65"
has "9335 U1: the line names the worker, the doc, the key it still holds, the withheld lists and the remedy" "$ow_u1" "# owner unknown: live worker N11 (doc HIMMEL-62-N11-gone.md unreadable; keys held: HIMMEL-62); $OW_LINE_TAIL"
check "9335 U1: exactly one owner-unknown line prints" "1" "$(ow_n "$ow_u1" '^# owner unknown:')"
has "9335 U1: the header still says live workers unknown" "$ow_u1" "live workers unknown"
printf '# live\nno scope named here\n' > "$OW/HIMMEL-62-N11-readable.md"
mkfleet "$OW/fleet-u1c.json" "N11:$OW/HIMMEL-62-N11-readable.md"
ow_u1c="$(ow_run --resume-only --workers-from "$OW/fleet-u1c.json")"
has "9335 U1.ctl: the same worker with a readable scope-less doc lists the orphan HIMMEL-60" "$ow_u1c" "RESUME${TAB}HIMMEL-60"
lacks "9335 U1.ctl: a readable doc prints no owner-unknown line" "$ow_u1c" "# owner unknown"
mkfleet "$OW/fleet-u1dup.json" "N11:$OW/HIMMEL-62-N11-gone.md" "N11:$OW/HIMMEL-62-N11-gone.md"
ow_u1d="$(ow_run --resume-only --workers-from "$OW/fleet-u1dup.json")"
check "9335 U1: the same own row twice prints its line once" "1" "$(ow_n "$ow_u1d" '^# owner unknown:')"

ow_mirror u1h9c
ow_mk HIMMEL-62 "To Do" High '[]' '["v1.0.1"]' '[]' "To Do whose key an absent doc holds" "Edit scripts/lib/s62.sh only."
mkdir -p "$OW/u1h9c"
printf '%s\n' '{"schema":1,"workers":[{"label":"N9\nLOCAL\tHIMMEL-9","doc":"/x/HIMMEL-62-N9-gone.md"}]}' > "$OW/u1h9c/fleet.json"
ow_go2 --why --workers-from "$OW/u1h9c/fleet.json"
check "9335 U1.h9c: ND exits 0" "0" "$OW_RC"
check "9335 U1.h9c: exactly one owner-unknown line prints" "1" "$(ow_n "$OW_OUT" '^# owner unknown:')"
has "9335 U1.h9c: the line shows the label escaped" "$OW_OUT" "# owner unknown: live worker N9\\nLOCAL\\tHIMMEL-9 (doc ${KP}-62-N9-gone.md unreadable; keys held: ${KP}-62)"
has "9335 U1.h9c: the overlap line shows the label escaped" "$OW_OUT" "# overlap unknown for live worker N9\\nLOCAL\\tHIMMEL-9"
has "9335 U1.h9c: the drop line shows the label escaped" "$OW_OUT" "# drop HIMMEL-62 owned by live worker N9\\nLOCAL\\tHIMMEL-9"
check "9335 U1.h9c: no output line is the forged row for the key HIMMEL-9" "0" "$(ow_forged "$OW_OUT")"
printf '%s\n' '{"schema":1,"workers":[{"label":"N9b","doc":"/x/HIMMEL-62-N9b-a\nLOCAL\tHIMMEL-9-gone.md"}]}' > "$OW/u1h9c/fleet-doc.json"
ow_go2 --why --workers-from "$OW/u1h9c/fleet-doc.json"
has "9335 U1.h9c: a doc name holding a line break is escaped in the line" "$OW_OUT" "(doc ${KP}-62-N9b-a\\nLOCAL\\t${KP}-9-gone.md unreadable; keys held: ${KP}-62,${KP}-9)"
check "9335 U1.h9c: that doc name forges no row for the key HIMMEL-9" "0" "$(ow_forged "$OW_OUT")"

OW_M="$ow_u1m"
: > "$GH_ARGS"
ow_run --workers-from "$OW/fleet-u1.json" > /dev/null
require_ok search_count grep_matches -c 'pr list.*merged' "$GH_ARGS" || exit 1
search_count=$RESULT_OUT
check "9335 U4: the unknown fleet runs no merged-PR search" "0" "$search_count"
ow_doc "$OW/HIMMEL-71-N12-clean.md" "- 10:00 LIVE - started"
mkfleet "$OW/fleet-u4c.json" "N12:$OW/HIMMEL-71-N12-clean.md"
: > "$GH_ARGS"
ow_run --workers-from "$OW/fleet-u4c.json" > /dev/null
require_ok search_count grep_matches -c 'pr list.*merged' "$GH_ARGS" || exit 1
search_count=$RESULT_OUT
check "9335 U4.ctl: a clean fleet's run searches the merged PRs for HIMMEL-65" "1" "$search_count"

ow_mirror u7
mkdir -p "$OW/u7x" "$OW/u7y" "$OW/u7emptyhome" "$HOME/.himmel"
ow_u7doc="$OW/u7y/HIMMEL-62-N11-gone.md"
printf '{"family":"F9335","attempts":{}}\n' > "$OW/u7y/fleet-control.json"
printf '{"v":2,"kind":"launch-attempt","attempt_id":"u7-r1","doc":"%s","outcome":"refused","name":"u7-none","ts":"2026-01-01T00:00:00Z"}\n' "$ow_u7doc" > "$HOME/.himmel/launch-refusals.jsonl"
check "9335 U7.oracle: with the receipt the oracle answers wrapped for the absent doc" "wrapped" "$(ow_oracle "$ow_u7doc")"
ow_u7e="$(ow_oracle "$ow_u7doc" "$OW/u7emptyhome")"; [ "$ow_u7e" = wrapped ] || ow_u7e=not-wrapped
check "9335 U7.oracle: with an empty home the oracle does not answer wrapped" "not-wrapped" "$ow_u7e"
mkfleet "$OW/u7x/fleet.json" "N11:$ow_u7doc"
ow_u7="$(ow_run --resume-only --workers-from "$OW/u7x/fleet.json")"
lacks "9335 U7: a refusal receipt does not free an unreadable own doc: HIMMEL-60 is withheld" "$ow_u7" "RESUME${TAB}HIMMEL-60"
has "9335 U7: the line holds the key of the doc's file name" "$ow_u7" "keys held: HIMMEL-62"
check "9335 U7.ctl: the run without the receipt prints the same rows" "$(printf '%s\n' "$ow_u1" | ow_norm)" "$(printf '%s\n' "$ow_u7" | ow_norm)"
rm -f "$HOME/.himmel/launch-refusals.jsonl"

for ow_ph in pending committed unknown launched; do
    ow_mirror "u11-$ow_ph"
    ow_d="$OW/u11-$ow_ph"; ow_d11="$ow_d/HIMMEL-62-N11-gone.md"
    printf '{"family":"F9335","attempts":{"u11a":{"attempt_id":"u11a","doc":"%s","name":"N11","phase":"%s","family":"HIMMEL-77","owner":"HIMMEL-77","session":"HIMMEL-77","committer":"HIMMEL-77","reservation":"HIMMEL-77","manifest":"%s/HIMMEL-77.fleet.json","cause":"HIMMEL-77"}}}\n' "$ow_d11" "$ow_ph" "$ow_d" > "$ow_d/fleet-control.json"
    printf '{"schema":1,"workers":[{"doc":"%s","label":"N11"}],"control":{"family":"F9335","anchor":"%s/fleet-control.json"}}\n' "$ow_d11" "$ow_d" > "$ow_d/fleet.json"
    ow_u11="$(ow_run --resume-only --workers-from "$ow_d/fleet.json")"
    lacks "9335 U11: an attempt in phase $ow_ph leaves HIMMEL-60 withheld" "$ow_u11" "RESUME${TAB}HIMMEL-60"
    lacks "9335 U11: an attempt in phase $ow_ph leaves HIMMEL-63 withheld" "$ow_u11" "RESUME${TAB}HIMMEL-63"
    has "9335 U11: an attempt in phase $ow_ph: the line holds only the key of the file name" "$ow_u11" "# owner unknown: live worker N11 (doc HIMMEL-62-N11-gone.md unreadable; keys held: HIMMEL-62); withheld:"
    lacks "9335 U11: an attempt in phase $ow_ph: the key written in the attempt is not read" "$ow_u11" "HIMMEL-77"
done

OW_M="$ow_u1m"
ow_u12="$(ow_run --dispositions --workers-from "$OW/fleet-u1.json")"
has "9335 U12: HIMMEL-60 reads the unowned In Progress tail" "$ow_u12" "# disposition HIMMEL-60 unowned In Progress (no worker, no open PR; not listed: held, blocked, parked or unread)"
has "9335 U12: HIMMEL-63 reads the unowned In Progress tail" "$ow_u12" "# disposition HIMMEL-63 unowned In Progress (no worker, no open PR; not listed: held, blocked, parked or unread)"
lacks "9335 U12: no ticket reads listed RESUME" "$ow_u12" "listed RESUME"

OW_M="$ow_u1m"
mkdir -p "$OW/u13"
printf '{"schema":1,"workers":[{"label":"N9"}]}\n' > "$OW/u13/fleet.json"
ow_u13="$(ow_run --resume-only --workers-from "$OW/u13/fleet.json")"
has "9335 U13: an own row with no doc prints the line, with no keys held" "$ow_u13" "# owner unknown: live worker N9 (doc (none) unreadable); withheld:"
lacks "9335 U13: an own row with no doc withholds HIMMEL-60" "$ow_u13" "RESUME${TAB}HIMMEL-60"
printf '{"schema":1,"workers":[{"label":7,"doc":"/x/HIMMEL-62-N8-gone.md"}]}\n' > "$OW/u13/fleet-num.json"
ow_go2 --resume-only --workers-from "$OW/u13/fleet-num.json"
check "9335 U13: a numeric label does not raise: ND exits 0" "0" "$OW_RC"
has "9335 U13: a numeric label prints as the number" "$OW_OUT" "# owner unknown: live worker 7 (doc HIMMEL-62-N8-gone.md unreadable; keys held: HIMMEL-62); withheld:"
check "9335 U13.ctl: an own row with a readable doc prints no line (the same as U10)" "0" "$(ow_n "$ow_u1c" '^# owner unknown:')"

ow_mirror sb2
d="$OW/sb2"; mkdir -p "$d"
ow_doc "$d/HIMMEL-71-N14-own.md" "- 10:00 LIVE - started"
mkfleet "$d/HIMMEL-nextleg-2026-11-18B-ow.fleet.json" "N14:$d/HIMMEL-71-N14-own.md"
mkfleet "$d/HIMMEL-nextleg-2026-11-18A-ow.fleet.json" "N15:$d/HIMMEL-72-N15-gone.md"
mkfleet "$d/HIMMEL-nextleg-2026-10-10A-ow.fleet.json" "N16:$d/HIMMEL-73-N16-gone.md"
ago "$d/HIMMEL-nextleg-2026-10-10A-ow.fleet.json" 800
ow_sb2="$(ow_run --resume-only --workers-from "$d/HIMMEL-nextleg-2026-11-18B-ow.fleet.json")"
has "9335 SB2: a sibling row with an absent doc prints its line" "$ow_sb2" "# owner unknown: live worker N15 of the chief on HIMMEL-nextleg-2026-11-18A-ow (doc HIMMEL-72-N15-gone.md unreadable; keys held: HIMMEL-72); withheld:"
has "9335 SB2: an older sibling manifest prints its line too (no age rule)" "$ow_sb2" "# owner unknown: live worker N16 of the chief on HIMMEL-nextleg-2026-10-10A-ow (doc HIMMEL-73-N16-gone.md unreadable; keys held: HIMMEL-73); withheld:"
lacks "9335 SB2: the sibling unknown withholds HIMMEL-60" "$ow_sb2" "RESUME${TAB}HIMMEL-60"
rm -f "$d/HIMMEL-nextleg-2026-10-10A-ow.fleet.json"
ow_sb2b="$(ow_run --resume-only --workers-from "$d/HIMMEL-nextleg-2026-11-18B-ow.fleet.json")"
lacks "9335 SB2: with the older manifest gone its line is gone" "$ow_sb2b" "HIMMEL-nextleg-2026-10-10A-ow"
has "9335 SB2: with the older manifest gone the other line stays" "$ow_sb2b" "# owner unknown: live worker N15 of the chief on HIMMEL-nextleg-2026-11-18A-ow"
ow_doc "$d/HIMMEL-72-N15-gone.md" "- 10:00 LIVE - started"
ow_sb2c="$(ow_run --resume-only --workers-from "$d/HIMMEL-nextleg-2026-11-18B-ow.fleet.json")"
lacks "9335 SB2.ctl: with the sibling doc readable the sibling prints no line" "$ow_sb2c" "# owner unknown"
has "9335 SB2.ctl: with the sibling doc readable the orphan lists" "$ow_sb2c" "RESUME${TAB}HIMMEL-60"

ow_mirror sb2wr
ow_mk HIMMEL-62 "In Progress" High '[]' '["v1.0.1"]' '[]' "owned only by a wrapped sibling doc" "Edit scripts/lib/s62.sh only."
d="$OW/sb2wr"; mkdir -p "$d/x" "$d/y"
ow_swdoc="$d/y/HIMMEL-62-N16-gone.md"
printf '{"family":"F9335","attempts":{}}\n' > "$d/y/fleet-control.json"
printf '{"v":2,"kind":"launch-attempt","attempt_id":"sw-r1","doc":"%s","outcome":"refused","name":"sw-none","ts":"2026-01-01T00:00:00Z"}\n' "$ow_swdoc" > "$HOME/.himmel/launch-refusals.jsonl"
check "9335 SB2.wr: the oracle answers wrapped for the sibling's absent doc" "wrapped" "$(ow_oracle "$ow_swdoc")"
ow_doc "$d/x/HIMMEL-71-N14-own.md" "- 10:00 LIVE - started"
mkfleet "$d/x/HIMMEL-nextleg-2026-11-18B-ow.fleet.json" "N14:$d/x/HIMMEL-71-N14-own.md"
mkfleet "$d/x/HIMMEL-nextleg-2026-11-17A-ow.fleet.json" "N16:$ow_swdoc"
ow_sbw="$(ow_run --resume-only --workers-from "$d/x/HIMMEL-nextleg-2026-11-18B-ow.fleet.json")"
lacks "9335 SB2.wr: a wrapped sibling doc prints no owner-unknown line" "$ow_sbw" "# owner unknown"
has "9335 SB2.wr: a wrapped sibling doc frees its ticket" "$ow_sbw" "RESUME${TAB}HIMMEL-62"
rm -f "$HOME/.himmel/launch-refusals.jsonl"

ow_mirror sb2h9
ow_sibdir() {
    local sd="$OW/$1"; mkdir -p "$sd"
    ow_doc "$sd/HIMMEL-71-N14-own.md" "- 10:00 LIVE - started"
    mkfleet "$sd/HIMMEL-nextleg-2026-11-18B-ow.fleet.json" "N14:$sd/HIMMEL-71-N14-own.md"
    printf '%s\n' "$2" > "$sd/HIMMEL-nextleg-2026-11-18A-ow.fleet.json"
    OW_OWN="$sd/HIMMEL-nextleg-2026-11-18B-ow.fleet.json"
}
ow_sibdir sb2h9 '{"schema":1,"workers":[{"doc":"/x/HIMMEL-62-N16-\u0000.md","label":"N16"}]}'
ow_go2 --resume-only --workers-from "$OW_OWN"
check "9335 SB2.h9: a NUL in a sibling doc path: ND exits 0" "0" "$OW_RC"
lacks "9335 SB2.h9: a NUL in a sibling doc path: no traceback" "$OW_OUT" "Traceback"
has "9335 SB2.h9: a NUL in a sibling doc path is N1, the NUL shown as \\x00" "$OW_OUT" "# owner unknown: live worker N16 of the chief on HIMMEL-nextleg-2026-11-18A-ow (doc HIMMEL-62-N16-\\x00.md unreadable; keys held: HIMMEL-62); withheld: RESUME"
lacks "9335 SB2.h9: a NUL in a sibling doc path is not a malformed manifest" "$OW_OUT" "malformed"
ow_sibdir sb2h9p '{"schema":1,"workers":[{"doc":"/x/HIMMEL-62-N16-gone.md","label":"N16"}]}'
ow_go2 --resume-only --workers-from "$OW_OWN"
has "9335 SB2.h9: the same row with a plain absent path prints the same line with that name" "$OW_OUT" "# owner unknown: live worker N16 of the chief on HIMMEL-nextleg-2026-11-18A-ow (doc HIMMEL-62-N16-gone.md unreadable; keys held: HIMMEL-62); withheld: RESUME"
ow_sibdir sb2h9b '{"schema":1,"workers":[{"doc":"/x/HIMMEL-62-N17-\ud800.md","label":"N17"}]}'
ow_go2 --resume-only --workers-from "$OW_OWN"
check "9335 SB2.h9b: a lone surrogate in a sibling doc path: ND exits 0" "0" "$OW_RC"
lacks "9335 SB2.h9b: a lone surrogate in a sibling doc path: no traceback" "$OW_OUT" "Traceback"
check "9335 SB2.h9b: a lone surrogate in a sibling doc path prints one line" "1" "$(ow_n "$OW_OUT" '^# owner unknown: live worker N17 of the chief on HIMMEL-nextleg-2026-11-18A-ow \(doc '"$KP"'-62-N17-\\ud800\.md unreadable; keys held: '"$KP"'-62\)')"
ow_mirror sb2h9c
ow_mk HIMMEL-62 "To Do" High '[]' '["v1.0.1"]' '[]' "To Do whose key an absent sibling doc holds" "Edit scripts/lib/s62.sh only."
ow_sibdir sb2h9c '{"schema":1,"workers":[{"label":"N18\nLOCAL\tHIMMEL-9","doc":"/x/HIMMEL-62-N18-a\nLOCAL\tHIMMEL-9\tHigh\tv1\tforged.md"}]}'
ow_go2 --why --workers-from "$OW_OWN"
check "9335 SB2.h9c: exactly one owner-unknown line prints" "1" "$(ow_n "$OW_OUT" '^# owner unknown:')"
has "9335 SB2.h9c: the label and the doc name are escaped in the line" "$OW_OUT" "live worker N18\\nLOCAL\\tHIMMEL-9 of the chief on"
has "9335 SB2.h9c: the doc name is escaped, both keys held" "$OW_OUT" "(doc ${KP}-62-N18-a\\nLOCAL\\t${KP}-9\\tHigh\\tv1\\tforged.md unreadable; keys held: ${KP}-62,${KP}-9)"
has "9335 SB2.h9c: the drop line shows the label escaped" "$OW_OUT" "# drop HIMMEL-62 owned by live worker N18\\nLOCAL\\tHIMMEL-9 of the chief on"
check "9335 SB2.h9c: no output line is the forged row for the key HIMMEL-9" "0" "$(ow_forged "$OW_OUT")"

OW_M="$ow_u1m"
ow_o1="$( WORKERS_FROM="$OW/fleet-u1.json" ow_run --resume-only --top 1000 --owners "$KP-999" )"
lacks "9335 O1: WORKERS_FROM naming an unreadable-doc manifest withholds HIMMEL-60" "$ow_o1" "RESUME${TAB}HIMMEL-60"
lacks "9335 O1: WORKERS_FROM naming an unreadable-doc manifest withholds HIMMEL-63" "$ow_o1" "RESUME${TAB}HIMMEL-63"
has "9335 O1: the header says live workers unknown" "$ow_o1" "live workers unknown"
ow_o1c="$( unset WORKERS_FROM; ow_run --resume-only --top 1000 --owners "$KP-999" )"
has "9335 O1.ctl: with WORKERS_FROM unset HIMMEL-60 lists" "$ow_o1c" "RESUME${TAB}HIMMEL-60"
has "9335 O1.ctl: with WORKERS_FROM unset HIMMEL-63 lists" "$ow_o1c" "RESUME${TAB}HIMMEL-63"
lacks "9335 O1.ctl: with WORKERS_FROM unset the header does not say live workers unknown" "$ow_o1c" "live workers unknown"

OW_M="$ow_u1m"
ow_x3a="$(ow_tree_sum)"
ow_run --workers-from "$OW/fleet-u1.json" > /dev/null
ow_x3b="$(ow_tree_sum)"
check "9335 X3: a run over an unreadable-doc fleet writes nothing" "$ow_x3a" "$ow_x3b"

ow_x4_build() {
    local xd="$1"; mkdir -p "$xd"
    ow_doc "$xd/HIMMEL-73-N12-live.md" "- 10:00 LIVE - started"
    if [ "$2" = 1 ]; then
        mkfleet "$xd/HIMMEL-nextleg-2026-11-18B-ow.fleet.json" "N12:$xd/HIMMEL-73-N12-live.md" "N11:$xd/HIMMEL-62-N11-gone.md"
    else
        mkfleet "$xd/HIMMEL-nextleg-2026-11-18B-ow.fleet.json" "N11:$xd/HIMMEL-62-N11-gone.md" "N12:$xd/HIMMEL-73-N12-live.md"
    fi
    if [ "$3" = 1 ]; then
        mkfleet "$xd/HIMMEL-nextleg-2026-11-17A-ow.fleet.json" "N16:$xd/HIMMEL-72-N16-sib.md"
        mkfleet "$xd/HIMMEL-nextleg-2026-11-16A-ow.fleet.json" "N15:$xd/HIMMEL-71-N15-sib.md"
    else
        mkfleet "$xd/HIMMEL-nextleg-2026-11-17A-ow.fleet.json" "N15:$xd/HIMMEL-71-N15-sib.md"
        mkfleet "$xd/HIMMEL-nextleg-2026-11-16A-ow.fleet.json" "N16:$xd/HIMMEL-72-N16-sib.md"
    fi
}
ow_mirror x4
ow_x4_ref_rows=""; ow_x4_ref_lines=""; ow_x4_i=0
for ow_x4_arr in "0 0" "1 0" "0 1" "1 1"; do
    ow_x4_i=$((ow_x4_i + 1))
    # shellcheck disable=SC2086  # the two arrangement flags are words
    ow_x4_build "$OW/x4-$ow_x4_i" $ow_x4_arr
    ow_x4_out="$(ow_run --why --dispositions --top 20 --workers-from "$OW/x4-$ow_x4_i/HIMMEL-nextleg-2026-11-18B-ow.fleet.json")"
    ow_x4_rows="$(printf '%s\n' "$ow_x4_out" | grep -v '^# owner unknown:' | ow_norm | LC_ALL=C sort)"
    ow_x4_lines="$(printf '%s\n' "$ow_x4_out" | grep '^# owner unknown:' | ow_norm | LC_ALL=C sort)"
    if [ "$ow_x4_i" = 1 ]; then ow_x4_ref_rows="$ow_x4_rows"; ow_x4_ref_lines="$ow_x4_lines"; fi
    check "9335 X4.rows: arrangement $ow_x4_i lists the same rows as the original" "$ow_x4_ref_rows" "$ow_x4_rows"
    check "9335 X4.lines: arrangement $ow_x4_i prints the same lines as the original, as a sorted set" "$ow_x4_ref_lines" "$ow_x4_lines"
    check "9335 X4.once: arrangement $ow_x4_i prints exactly 3 owner-unknown lines" "3" "$(ow_n "$ow_x4_out" '^# owner unknown:')"
    duplicates=$(awk '/^# owner unknown:/ && ++seen[$0] == 2 { n++ } END { print n+0 }' <<< "$ow_x4_out") || { fail "could not read duplicates (rc=$?)"; exit 1; }
    check "9335 X4.once: arrangement $ow_x4_i prints no owner-unknown line twice" "0" "$duplicates"
done


ow_kindrows() { printf '%s\n' "$1" | grep -cE "^$2${TAB}.*${KP}-(90|91)([^0-9]|\$)" || true; }
ow_u3() { CG="$OW/u3cg" NEXT_DISPATCH_JIRA_CLI="$WORK/cg-stub/index.js" ow_run "$@"; }

ow_mirror u3
ow_mk HIMMEL-91 "To Do" High '["core"]' '["v1.0.1"]' '[]' "core ticket without a signed spec" "Edit scripts/lib/c91.sh only."
mkdir -p "$OW/u3cg/core" "$OW/u3cg/spec"
printf 'CORE HIMMEL-91 label core\n' > "$OW/u3cg/core/HIMMEL-91"
printf 'NO-SPEC HIMMEL-91\n' > "$OW/u3cg/spec/HIMMEL-91"
ow_u3m="$OW_M"
ow_u3out="$(ow_u3 --top 20 --dispositions --workers-from "$OW/fleet-u1.json")"
for ow_kind in 'LOCAL' 'LOCAL\?' 'CLOUD' 'DESIGN' 'SERIES'; do
    check "9335 U3: no $ow_kind row names HIMMEL-90 or HIMMEL-91 while the fleet is unknown" "0" "$(ow_kindrows "$ow_u3out" "$ow_kind")"
done
has "9335 U3: the header counts 0 collision-free" "$ow_u3out" "0 collision-free"
has "9335 U3: the dropped line counts the owner group" "$ow_u3out" "owner 2"
has "9335 U3: the disposition of HIMMEL-90 says owner unknown" "$ow_u3out" "# disposition HIMMEL-90 owner unknown"
ow_u3c="$(ow_u3 --top 20 --dispositions --workers-from "$OW/fleet-u4c.json")"
has "9335 U3.ctl: a clean fleet lists HIMMEL-90" "$ow_u3c" "LOCAL${TAB}HIMMEL-90${TAB}"
has "9335 U3.ctl: a clean fleet lists HIMMEL-91 as a DESIGN row" "$ow_u3c" "DESIGN${TAB}HIMMEL-91${TAB}NO-SPEC"

OW_M="$ow_u1m"
ow_u1d="$(ow_run --why --workers-from "$OW/fleet-u1.json")"
lacks "9335 U1.d: an unreadable own doc withholds the To Do row HIMMEL-90" "$ow_u1d" "HIMMEL-90${TAB}"
has "9335 U1.d: the drop reason is owner unknown" "$ow_u1d" "# drop HIMMEL-90 owner unknown"
ow_u13d="$(ow_run --why --workers-from "$OW/u13/fleet.json")"
lacks "9335 U13.d: an own row with no doc withholds the To Do row HIMMEL-90" "$ow_u13d" "HIMMEL-90${TAB}"
has "9335 U13.d: the drop reason is owner unknown" "$ow_u13d" "# drop HIMMEL-90 owner unknown"
ow_mirror sb2d
d="$OW/sb2d"; mkdir -p "$d"
ow_doc "$d/HIMMEL-71-N14-own.md" "- 10:00 LIVE - started"
mkfleet "$d/HIMMEL-nextleg-2026-11-18B-ow.fleet.json" "N14:$d/HIMMEL-71-N14-own.md"
mkfleet "$d/HIMMEL-nextleg-2026-11-18A-ow.fleet.json" "N15:$d/HIMMEL-72-N15-gone.md"
mkfleet "$d/HIMMEL-nextleg-2026-10-10A-ow.fleet.json" "N16:$d/HIMMEL-73-N16-gone.md"
ow_sb2d="$(ow_run --why --workers-from "$d/HIMMEL-nextleg-2026-11-18B-ow.fleet.json")"
lacks "9335 SB2.d: unreadable sibling docs withhold the To Do row HIMMEL-90" "$ow_sb2d" "HIMMEL-90${TAB}"
has "9335 SB2.d: the drop reason is owner unknown" "$ow_sb2d" "# drop HIMMEL-90 owner unknown"

OW_M="$ow_u1m"
ow_mk HIMMEL-92 "To Do" High '[]' '["v1.0.1"]' '[]' "To Do whose body names no file" "Nothing in this body names a file."
ow_h3a="$(ow_run --why --workers-from "$OW/fleet-u1.json")"
has "9335 U3.h3a: a ticket with no scope keeps the no-scope reason" "$ow_h3a" "# drop HIMMEL-92 no-scope"
lacks "9335 U3.h3a: a ticket with no scope is not dropped as owner unknown" "$ow_h3a" "# drop HIMMEL-92 owner unknown"
ow_mk HIMMEL-62 "To Do" High '[]' '["v1.0.1"]' '[]' "To Do whose key an absent doc holds" "Edit scripts/lib/s62.sh only."
ow_h3b="$(ow_run --why --workers-from "$OW/fleet-u1.json")"
has "9335 U3.h3b: a key held by the doc's file name keeps its owned reason" "$ow_h3b" "# drop HIMMEL-62 owned by live worker N11"
OW_M="$ow_u3m"
: > "$GH_FAIL"
ow_h3c="$(ow_u3 --why --workers-from "$OW/fleet-u1.json")"
rm -f "$GH_FAIL"
OW_M="$ow_u1m"
has "9335 U3.h3c: with gh failing HIMMEL-90 keeps the open-PRs-unknown reason" "$ow_h3c" "# drop HIMMEL-90 open PRs unknown"
lacks "9335 U3.h3c: with gh failing HIMMEL-90 is not dropped as owner unknown" "$ow_h3c" "# drop HIMMEL-90 owner unknown"
has "9335 U3.h3c2: with gh failing the DESIGN ticket HIMMEL-91 keeps the open-PRs-unknown reason" "$ow_h3c" "# drop HIMMEL-91 open PRs unknown"
lacks "9335 U3.h3c2: with gh failing the DESIGN ticket HIMMEL-91 is not dropped as owner unknown" "$ow_h3c" "# drop HIMMEL-91 owner unknown"
mkdir -p "$OW/h3d/bucket"; printf '# chief\n\n## Live state\n\n- priority: \n' > "$OW/h3d/bucket/chief.md"
ow_mk HIMMEL-93 "To Do" High '[]' '["v1.0.1"]' '[]' "To Do with an owed next step" "Edit scripts/lib/s93.sh only."
ow_h3d_pv="$(bash "$HERE/owe.sh" add --chief fixture --kind proof --key "$KP-93" --text validate --metadata '{"actor":"chief","action":"validate-proof"}' --bucket "$OW/h3d/bucket")"
bash "$HERE/owe.sh" add --chief fixture --kind step --key "$KP-93" --text "Fix scripts/lib/next.sh" --bucket "$OW/h3d/bucket" \
    --metadata "{\"actor\":\"chief\",\"action\":\"next-step\",\"source_id\":\"$ow_h3d_pv\",\"due\":\"2026-11-30\",\"wake\":\"fixture\",\"capability\":\"fixture\"}" > /dev/null
bash "$HERE/owe.sh" close --id "$ow_h3d_pv" --key KEEP --bucket "$OW/h3d/bucket" > /dev/null
ow_h3d="$(ow_run --why --doc "$OW/h3d/bucket/chief.md" --workers-from "$OW/fleet-u1.json")"
has "9335 U3.h3d: a ticket with an owed next step keeps the owed reason" "$ow_h3d" "# drop HIMMEL-93 owned next step:"
lacks "9335 U3.h3d: a ticket with an owed next step is not dropped as owner unknown" "$ow_h3d" "# drop HIMMEL-93 owner unknown"

ow_m_save="$M"
newmir ows
APP='Edit scripts/config-ui/app.js please.'
mk HIMMEL-851 "To Do" High '[]' '["v1.0.1"]' '[]' "wants app.js" "$APP"
mk HIMMEL-853 "To Do" High '[]' '["v1.0.1"]' '[]' "free ticket" "Edit scripts/lib/free-s.sh."
ow_ows="$M"; M="$ow_m_save"
mkdoc "$OW/HIMMEL-790-N5-series.md" 2 ""
mkfleet "$OW/fleet-u5.json" "N5:$OW/HIMMEL-790-N5-series.md" "N11:$OW/HIMMEL-62-N11-gone.md"
mkfleet "$OW/fleet-u5c.json" "N5:$OW/HIMMEL-790-N5-series.md"
ow_u5="$(runs "$ow_ows" 1 --workers-from "$OW/fleet-u5.json" --why)"
check "9335 U5: no STACKABLE row while a worker doc is unreadable" "0" "$(ow_n "$ow_u5" '^STACKABLE ')"
check "9335 U5: no SERIES FAMILY row while a worker doc is unreadable" "0" "$(ow_n "$ow_u5" '^SERIES FAMILY ')"
lacks "9335 U5: the candidate is not listed plain either" "$ow_u5" "LOCAL${TAB}HIMMEL-851${TAB}"
ow_u5c="$(runs "$ow_ows" 1 --workers-from "$OW/fleet-u5c.json" --why)"
has "9335 U5.ctl: with the series worker alone the candidate is STACKABLE" "$ow_u5c" "STACKABLE HIMMEL-851"
[ "$(ow_n "$ow_u5c" '^STACKABLE ')" -ge 1 ] && pass "9335 U5.ctl: the STACKABLE row form is a line that starts with STACKABLE" || fail "9335 U5.ctl: no line starts with STACKABLE in the control run"
[ "$(ow_n "$sf1" '^SERIES FAMILY ')" -ge 1 ] && pass "9335 U5.ctl: the SERIES FAMILY row form is a line that starts with SERIES FAMILY" || fail "9335 U5.ctl: no line starts with SERIES FAMILY in the family run"

OW_M="$OW/x6b/HIMMEL"
ow_u6="$(ow_run --priority-pool-only --workers-from "$OW/fleet-u1.json")"
has "9335 U6: an unknown fleet still prints POOL-EMPTY" "$ow_u6" "POOL-EMPTY"
check "9335 U6: an unknown fleet prints no NEXT-TIER row" "0" "$(ow_n "$ow_u6" "^NEXT-TIER${TAB}")"
ow_u6c="$(ow_run --priority-pool-only --workers-from "$OW/u10/fleet-w.json")"
has "9335 U6.ctl: a fleet whose doc ends WRAPPED prints the NEXT-TIER row" "$ow_u6c" "NEXT-TIER${TAB}HIMMEL-160"
[ "$(ow_n "$ow_u6c" "^NEXT-TIER${TAB}")" -ge 1 ] && pass "9335 U6.ctl: the NEXT-TIER row form is a line that starts with NEXT-TIER and a tab" || fail "9335 U6.ctl: no line starts with NEXT-TIER and a tab in the control run"


OW_FLEET_TAIL="withheld: RESUME, IN CI, STACKABLE, SERIES FAMILY, To Do, DESIGN, NEXT-TIER; reconcile: restore or pass a readable --workers-from manifest"

ow_mirror x1
ow_x1="$(ow_run --why --workers-from "$OW/no-such-fleet.json")"
has "9335 X1: the line names the missing manifest, the withheld lists and the remedy" "$ow_x1" "# owner unknown: the fleet (manifest no-such-fleet.json missing); $OW_FLEET_TAIL"
lacks "9335 X1: a missing manifest withholds the To Do row HIMMEL-90" "$ow_x1" "HIMMEL-90${TAB}"
has "9335 X1: the drop reason is owner unknown" "$ow_x1" "# drop HIMMEL-90 owner unknown"
ow_x1c="$(ow_run --why --workers-from "$OW/fleet-u4c.json")"
has "9335 X1.ctl: with the manifest present HIMMEL-90 lists" "$ow_x1c" "LOCAL${TAB}HIMMEL-90${TAB}"

mkdir -p "$OW/x5i" "$OW/x5ii"
printf 'not json\n' > "$OW/x5i/fleet.json"
ow_x5i="$(ow_run --why --workers-from "$OW/x5i/fleet.json")"
has "9335 X5.i: a manifest that is not JSON prints the unreadable line" "$ow_x5i" "# owner unknown: the fleet (manifest fleet.json unreadable); $OW_FLEET_TAIL"
lacks "9335 X5.i: a manifest that is not JSON withholds the To Do row HIMMEL-90" "$ow_x5i" "HIMMEL-90${TAB}"
ow_doc "$OW/x5ii/HIMMEL-71-N14-own.md" "- 10:00 LIVE - started"
mkfleet "$OW/x5ii/fleet.json" "N14:$OW/x5ii/HIMMEL-71-N14-own.md"
printf '{"family":"F9335","attempts":{}}\n' > "$OW/x5ii/real-control.json"
ln -s "$OW/x5ii/real-control.json" "$OW/x5ii/fleet-control.json"
ow_x5ii="$(ow_run --why --workers-from "$OW/x5ii/fleet.json")"
has "9335 X5.ii: an anchor that is a symlink prints the unreadable line" "$ow_x5ii" "# owner unknown: the fleet (manifest fleet.json unreadable); $OW_FLEET_TAIL"
lacks "9335 X5.ii: an anchor that is a symlink withholds the To Do row HIMMEL-90" "$ow_x5ii" "HIMMEL-90${TAB}"
mkdir -p "$OW/x5c"
ow_doc "$OW/x5c/HIMMEL-71-N14-own.md" "- 10:00 LIVE - started"
mkfleet "$OW/x5c/fleet.json" "N14:$OW/x5c/HIMMEL-71-N14-own.md"
ow_x5c="$(ow_run --why --workers-from "$OW/x5c/fleet.json")"
has "9335 X5.ctl: a readable manifest lists HIMMEL-90" "$ow_x5c" "LOCAL${TAB}HIMMEL-90${TAB}"
lacks "9335 X5.ctl: a readable manifest prints no owner-unknown line" "$ow_x5c" "# owner unknown"

mkdir -p "$OW/x5h9"
printf '%s\n' '{"schema":1,"workers":[{"doc":"/x/HIMMEL-62-N9-\u0000.md","label":"N9"}]}' > "$OW/x5h9/fleet.json"
ow_go2 --why --workers-from "$OW/x5h9/fleet.json"
check "9335 X5.h9: a NUL in an own doc path: ND exits 0" "0" "$OW_RC"
lacks "9335 X5.h9: a NUL in an own doc path: no traceback" "$OW_OUT" "Traceback"
has "9335 X5.h9: a NUL in an own doc path prints the unreadable line for the manifest" "$OW_OUT" "# owner unknown: the fleet (manifest fleet.json unreadable); withheld:"
lacks "9335 X5.h9: a NUL in an own doc path withholds the To Do row HIMMEL-90" "$OW_OUT" "HIMMEL-90${TAB}"

OW_X1H9="$OW/no-such"$'\n'"LOCAL${TAB}HIMMEL-9"$'\n'"x.json"
ow_go2 --why --workers-from "$OW_X1H9"
check "9335 X1.h9c: exactly one owner-unknown line prints" "1" "$(ow_n "$OW_OUT" '^# owner unknown:')"
has "9335 X1.h9c: the manifest name is escaped in the line" "$OW_OUT" "(manifest no-such\\nLOCAL\\t${KP}-9\\nx.json missing)"
check "9335 X1.h9c: no output line is the forged row for the key HIMMEL-9" "0" "$(ow_forged "$OW_OUT")"


ow_sbdir() {
    OW_SD="$OW/$1"; mkdir -p "$OW_SD"
    ow_doc "$OW_SD/HIMMEL-71-N14-own.md" "- 10:00 LIVE - started"
    mkfleet "$OW_SD/HIMMEL-nextleg-2026-11-18B-ow.fleet.json" "N14:$OW_SD/HIMMEL-71-N14-own.md"
    OW_OWN="$OW_SD/HIMMEL-nextleg-2026-11-18B-ow.fleet.json"
    OW_SIB="$OW_SD/HIMMEL-nextleg-2026-11-17A-ow.fleet.json"
}
ow_anchor() { printf '{"family":"F9335","attempts":{}}\n' > "$OW_SD/fleet-control.json"; }
ow_sbn2() {
    ow_go2 --why --workers-from "$OW_OWN"
    check "9335 $1: ND exits 0" "0" "$OW_RC"
    check "9335 $1: one owner-unknown line names the sibling manifest as $2" "1" "$(ow_n "$OW_OUT" "^# owner unknown: the chief on HIMMEL-nextleg-2026-11-17A-ow \(manifest HIMMEL-nextleg-2026-11-17A-ow\.fleet\.json $2\); withheld: ")"
    lacks "9335 $1: the orphan HIMMEL-60 is withheld" "$OW_OUT" "RESUME${TAB}HIMMEL-60"
    lacks "9335 $1: the To Do row HIMMEL-90 is withheld" "$OW_OUT" "HIMMEL-90${TAB}"
}
ow_sbnone() {
    ow_go2 --why --workers-from "$OW_OWN"
    lacks "9335 $1: no owner-unknown line" "$OW_OUT" "# owner unknown"
    has "9335 $1: the orphan HIMMEL-60 lists" "$OW_OUT" "RESUME${TAB}HIMMEL-60"
    has "9335 $1: the To Do row HIMMEL-90 lists" "$OW_OUT" "LOCAL${TAB}HIMMEL-90${TAB}"
}
ow_mirror sb5

ow_sbdir sb1a; printf 'not json\n' > "$OW_SIB"; ow_sbn2 SB1.a unreadable
ow_sbdir sb1b; mkdir "$OW_SIB"; ow_sbn2 SB1.b unreadable
ow_sbdir sb1c; printf '{"schema":1,"workers":[]}\n' > "$OW_SD/real-sibling.json"; ln -s "$OW_SD/real-sibling.json" "$OW_SIB"; ow_sbn2 SB1.c malformed
ow_sbdir sb1d; printf '%100000s' '' | tr ' ' '[' > "$OW_SIB"; ow_sbn2 SB1.d unreadable
ow_sbdir sb1x; printf 'not json\n' > "$OW_SD/HIMMEL-nextleg-2026-11-17A-other.fleet.json"; ow_sbnone SB1.ctl

for ow_anc in absent present; do
    ow_sbdir "sb4a-$ow_anc"; [ "$ow_anc" = absent ] || ow_anchor; printf '[]\n' > "$OW_SIB"; ow_sbn2 SB4.a malformed
    ow_sbdir "sb4b-$ow_anc"; [ "$ow_anc" = absent ] || ow_anchor
    for ow_top in '"a string"' '7' 'null'; do
        printf '%s\n' "$ow_top" > "$OW_SIB"; ow_sbn2 SB4.b malformed
    done
    ow_sbdir "sb4c-$ow_anc"; [ "$ow_anc" = absent ] || ow_anchor; printf '{"schema":1,"workers":{"doc":"x"}}\n' > "$OW_SIB"; ow_sbn2 SB4.c malformed
done
ow_sbdir sb4x; printf '%s\n' '{"schema":1,"workers":[1,"x",null,{"doc":null},{"doc":7},{"label":"z"}]}' > "$OW_SIB"; ow_sbnone SB4.ctl

ow_sbdir sb5a; printf '{"attempts":{}}\n' > "$OW_SD/fleet-control.json"
mkfleet "$OW_SIB" "N15:$OW_SD/HIMMEL-72-N15-sib.md"; rm -f "$OW_OWN"
ow_go2 --why --workers-from "$OW_OWN"
check "9335 SB5.a: an anchor with no family, own manifest missing: ND exits 0" "0" "$OW_RC"
check "9335 SB5.a: one owner-unknown line names the sibling manifest as malformed" "1" "$(ow_n "$OW_OUT" "^# owner unknown: the chief on HIMMEL-nextleg-2026-11-17A-ow \(manifest HIMMEL-nextleg-2026-11-17A-ow\.fleet\.json malformed\); withheld: ")"
check "9335 SB5.a: the missing own manifest prints its own line beside it" "1" "$(ow_n "$OW_OUT" '^# owner unknown: the fleet \(manifest HIMMEL-nextleg-2026-11-18B-ow\.fleet\.json missing\)')"
ow_sbdir sb5b
printf '{"family":"F9335","attempts":{"a1":{"attempt_id":"a1","doc":"%s/HIMMEL-72-N15-sib.md","name":"N15","phase":"launched"}}}\n' "$OW_SD" > "$OW_SD/fleet-control.json"
printf '{"schema":1,"workers":[{"label":"nodoc"}],"control":{"family":"F9335","anchor":"%s/fleet-control.json"}}\n' "$OW_SD" > "$OW_SIB"
ow_sbn2 SB5.b malformed
ow_sbdir sb5c1
printf '{"family":"F9335","attempts":{"a1":{"attempt_id":"a1","doc":"%s/HIMMEL-72-N15-sib.md","name":"N15","phase":"launched"}}}\n' "$OW_SD" > "$OW_SD/fleet-control.json"
printf '{"schema":1,"workers":[1],"control":{"family":"F9335","anchor":"%s/fleet-control.json"}}\n' "$OW_SD" > "$OW_SIB"
ow_sbn2 SB5.c1 malformed
ow_sbdir sb5c2
printf '{"family":"F9335","attempts":{}}\n' > "$OW_SD/fleet-control.json"
printf '{"schema":1,"workers":[1],"control":{"family":"F9335","anchor":"%s/fleet-control.json"}}\n' "$OW_SD" > "$OW_SIB"
ow_sbn2 SB5.c2 malformed
ow_sbdir sb5d
printf '{"family":"F9335","attempts":{}}\n' > "$OW_SD/fleet-control.json"
printf '{"schema":1,"workers":[{"label":"nodoc"}],"control":{"family":"OTHER","anchor":"%s/fleet-control.json"}}\n' "$OW_SD" > "$OW_SIB"
ow_sbnone SB5.d
ow_sbdir sb5dd; printf '{"attempts":{}}\n' > "$OW_SD/fleet-control.json"
ow_go2 --workers-from "$OW_OWN"
check "9335 SB5.d: an anchor with no family and a readable own manifest exits 0" "0" "$OW_RC"
check "9335 SB5.d: one owner-unknown line names the own manifest as malformed" "1" "$(ow_n "$OW_OUT" "^# owner unknown: .*\(manifest HIMMEL-nextleg-2026-11-18B-ow\.fleet\.json malformed\)")"

for ow_anc in absent present; do
    ow_sbdir "sb6-$ow_anc"; [ "$ow_anc" = absent ] || ow_anchor; printf '{"schema":1,"workers":null}\n' > "$OW_SIB"; ow_sbn2 SB6 malformed
    ow_sbdir "sb7-$ow_anc"; [ "$ow_anc" = absent ] || ow_anchor
    printf '{"schema":1,"workers":null,"legs":[{"doc":"%s/HIMMEL-63-N17-legs.md","label":"N17"}]}\n' "$OW_SD" > "$OW_SIB"; ow_sbn2 SB7 malformed
done
ow_sbdir sb6x; printf '{"schema":1,"workers":[]}\n' > "$OW_SIB"; ow_sbnone SB6.ctl
ow_sbdir sb7x; ow_doc "$OW_SD/HIMMEL-63-N17-legs.md" "- 10:00 LIVE - started"
printf '{"schema":1,"legs":[{"doc":"%s/HIMMEL-63-N17-legs.md","label":"N17"}]}\n' "$OW_SD" > "$OW_SIB"
ow_go2 --why --workers-from "$OW_OWN"
lacks "9335 SB7.ctl: a legs-only sibling passes the guard" "$OW_OUT" "malformed"
lacks "9335 SB7.ctl: the reader read the legs row, so its ticket is held" "$OW_OUT" "RESUME${TAB}HIMMEL-63"

ow_sbdir sb8
for ow_body in '"workers":[],"legs":"x"' '"workers":[],"legs":{}' '"workers":[],"legs":null' '"workers":"x"' '"workers":7'; do
    printf '{"schema":1,%s}\n' "$ow_body" > "$OW_SIB"; ow_sbn2 SB8 malformed
done
ow_sbdir sb8x; printf '{"schema":1,"workers":[],"legs":[]}\n' > "$OW_SIB"; ow_sbnone SB8.ctl

FU_KEY="HIMMEL-$((11000 + 1))"
FU_READER="$HERE/../../lib/pr_remainder.py"
fu_cache() { python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); e=d.get(sys.argv[2]); print("absent" if e is None else "%s %s" % (e.get("schema", "legacy"), ",".join(sorted(e["ans"])) if isinstance(e.get("ans"), dict) else "array"))' "$P/cache.json" "7001:$FU_KEY" 2>/dev/null || echo unreadable; }
fu_legacy() {
    python3 -I -c 'import json,sys,time; json.dump({"7001:" + sys.argv[2]: {"at": time.time() - float(sys.argv[4]), "ans": json.loads(sys.argv[3])}}, open(sys.argv[1], "w"))' "$P/cache.json" "$FU_KEY" "$1" "${2:-0}"
}
FU_FIELDS='chief_invalid,chief_owed,handed,kind,nowrite,owed_lines,text'
fu_views() { grep -c -e "pr view $1 " "$P_GH_LOG"; }

test_full_units_cache_and_legacy_refetch() {
    local id=test_full_units_cache_and_legacy_refetch
    p_reset; P_CACHE=""; p_mk "$FU_KEY" 'In Progress'; p_part "$FU_KEY" 7001 remaining
    p_list
    has "$id fresh: the remainder lists" "$P_OUT" 'files=scripts/lib/rem.sh'
    [ "$(fu_views 7001)" = 1 ] && pass "$id fresh: the body is read once" || fail "$id fresh views=$(fu_views 7001)"
    [ "$(fu_cache)" = "1 $FU_FIELDS" ] && pass "$id the listing writes a complete schema-1 entry" || fail "$id cache entry: $(fu_cache)"
    : > "$P_GH_LOG"; p_list
    has "$id complete hit: the remainder lists" "$P_OUT" 'files=scripts/lib/rem.sh'
    [ "$(fu_views 7001)" = 0 ] && pass "$id complete hit: no body read" || fail "$id complete hit views=$(fu_views 7001)"
    fu_legacy '["remaining", [], "edit scripts/lib/rem.sh", false, []]'
    : > "$P_GH_LOG"; p_list
    [ "$(fu_views 7001)" = 1 ] && pass "$id a legacy entry is a listing miss: the body is read again" || fail "$id legacy views=$(fu_views 7001)"
    [ "$(fu_cache)" = "1 $FU_FIELDS" ] && pass "$id and the refetch upgrades it to schema 1" || fail "$id after refetch: $(fu_cache)"
    : > "$P_GH_LOG"; NEXT_DISPATCH_BODY_TTL=0 p_list
    [ "$(fu_views 7001)" = 1 ] && pass "$id TTL=0 reads the body again" || fail "$id TTL=0 views=$(fu_views 7001)"
    : > "$P_GH_LOG"; P_CACHE=off; p_list; p_list; P_CACHE=""
    [ "$(fu_views 7001)" = 2 ] && pass "$id cache off reads each run" || fail "$id off views=$(fu_views 7001)"
    rm -f "$P/cache.json"; P_READER="$P/missing-reader.py"; p_list; P_READER=""
    has "$id a reader that cannot run leaves the PR unread" "$P_OUT" "NEEDS-CHIEF-NOTE $FU_KEY: merged PR #7001 body could not be read"
    [ "$(fu_cache)" != "1 $FU_FIELDS" ] && pass "$id and caches nothing" || fail "$id a failed read was cached"
    : > "$P/not-a-dir"; P_CACHE="$P/not-a-dir/cache.json"; p_list; P_CACHE=""
    has "$id an unwritable cache still lists the fresh answer" "$P_OUT" 'files=scripts/lib/rem.sh'
}

test_incomplete_metadata_not_empty() {
    local id=test_incomplete_metadata_not_empty
    p_reset; P_CACHE=""; p_mk "$FU_KEY" 'In Progress'; p_part "$FU_KEY" 7001 owed proof
    printf 'import json, sys\nsys.stdout.write(json.dumps({"schema": 1, "answer": {"kind": "owed", "handed": ["proof", "2026-11-30"], "text": "check", "nowrite": True, "chief_owed": [], "chief_invalid": []}}) + "\\n")\n' > "$P/no-units-reader.py"
    P_READER="$P/no-units-reader.py"; p_list; P_READER=""
    has "$id an answer without owed_lines leaves the PR unread" "$P_OUT" "NEEDS-CHIEF-NOTE $FU_KEY: merged PR #7001 body could not be read"
    lacks "$id and lists no proof row" "$P_OUT" "$(printf 'RESUME\t%s' "$FU_KEY")"
    rm -f "$P_BODIES/7001"
    fu_legacy '["owed", ["proof", "2026-11-30"], "check: owed -> proof by 2026-11-30", true, []]'
    p_list
    has "$id an old five-value proof entry with an unreadable body withholds" "$P_OUT" "NEEDS-CHIEF-NOTE $FU_KEY: merged PR #7001 body could not be read"
    lacks "$id and never lists a bare proof row from it" "$P_OUT" "$(printf 'RESUME\t%s' "$FU_KEY")"
    python3 -I -c 'import json,sys,time; json.dump({"7001:" + sys.argv[2]: {"schema": 1, "at": time.time(), "ans": {"kind": "owed", "handed": ["proof", "2026-11-30"], "text": "check", "nowrite": True, "chief_owed": [], "chief_invalid": []}}}, open(sys.argv[1], "w"))' "$P/cache.json" "$FU_KEY"
    p_list
    has "$id a schema-1 entry without owed_lines is a miss" "$P_OUT" "NEEDS-CHIEF-NOTE $FU_KEY: merged PR #7001 body could not be read"
    lacks "$id and lists no proof row" "$P_OUT" "$(printf 'RESUME\t%s' "$FU_KEY")"
}

cat > "$WORK/fu-matrix.py" <<'EOF'
import copy, json, subprocess, sys, time
reader, body, key, pr, out = sys.argv[1:6]
base = json.loads(subprocess.run([sys.executable, '-I', reader, '--full-units', key], stdin=open(body, 'rb'), capture_output=True, check=True).stdout)['answer']
now = time.time()
ck = '%s:%s' % (pr, key)

def mut(f):
    a = copy.deepcopy(base)
    f(a)
    return a

def env(a):
    return json.dumps({'schema': 1, 'answer': a}).encode()

def entry(ans_text, schema='1', at=None):
    return ('{"%s": {"schema": %s, "at": %s, "ans": %s}}' % (ck, schema, repr(now) if at is None else at, ans_text)).encode('utf-8')

valid = json.dumps(base)
rows = [
    ('V01-empty', b'', entry('""')),
    ('V02-utf8', b'\xff' + env(base), entry(valid.replace('"owed"', '"o\\u00ff"', 1)).replace(b'\\u00ff', b'\xff')),
    ('V03-duplicate', ('{"schema": 1, "answer": {"kind": "owed", %s' % valid[1:]).encode(), entry('{"kind": "owed", ' + valid[1:])),
    ('V04-nan', env(base).replace(b'"nowrite": false', b'"nowrite": NaN'), entry(valid.replace('"nowrite": false', '"nowrite": NaN'))),
    ('V05-version', json.dumps({'schema': 2, 'answer': base}).encode(), entry(valid, schema='2')),
    ('V06-bool-schema', json.dumps({'schema': True, 'answer': base}).encode(), entry(valid, schema='true')),
    ('V07-missing', env(mut(lambda a: a.pop('owed_lines'))), None),
    ('V07-extra', env(mut(lambda a: a.update(extra=1))), None),
    ('V08-row-type', env(mut(lambda a: a['owed_lines'][0].update(due=7))), None),
    ('V08-list-type', env(mut(lambda a: a.update(chief_owed=[1]))), None),
    ('V09-kind', env(mut(lambda a: a.update(kind='later'))), None),
    ('V09-owner', env(mut(lambda a: a['owed_lines'][0].update(who='nobody'))), None),
    ('V10-shape', env(mut(lambda a: a.update(handed=['chief']))), None),
    ('V11-impossible', env(mut(lambda a: (a.update(handed=['chief', '2026-13-40']), a['owed_lines'][0].update(due='2026-13-40')))), None),
    ('V11-noncanonical', env(mut(lambda a: (a.update(handed=['chief', '20261130']), a['owed_lines'][0].update(due='20261130')))), None),
    ('V12-empty-handoff', env(mut(lambda a: a.update(kind='handed-off', handed=[]))), None),
    ('V13-remaining-handed', env(mut(lambda a: a.update(kind='remaining', handed=['HIMMEL-1']))), None),
    ('V14-owner', env(mut(lambda a: a.update(handed=['operator', a['handed'][1]]))), None),
    ('V15-due', env(mut(lambda a: a.update(handed=['chief', '2026-12-01']))), None),
    ('V16-oversize', env(mut(lambda a: a.update(text='x' * (1 << 20)))), None),
]
for name, fresh, cache in rows:
    if cache is None:
        cache = entry(json.dumps(json.loads(fresh)['answer']))
    open('%s/%s.fresh' % (out, name), 'wb').write(fresh)
    open('%s/%s.cache' % (out, name), 'wb').write(cache)
    print(name, 'both')
for name, at in (('V17-no-at', None), ('V17-text-at', '"x"'), ('V17-nan-at', 'NaN'), ('V17-future', repr(now + 1000)), ('V17-expired', repr(now - 7200)), ('V17-huge-at', '1' + '0' * 400)):
    text = entry(valid, at=at) if at else ('{"%s": {"schema": 1, "ans": %s}}' % (ck, valid)).encode()
    open('%s/%s.cache' % (out, name), 'wb').write(text)
    print(name, 'cache')
EOF

test_full_units_rejection_matrix() {
    local id=test_full_units_rejection_matrix MX="$P/matrix" row kinds
    fu_fixture() { p_reset; P_CACHE=""; p_mk "$FU_KEY" 'In Progress'; p_part "$FU_KEY" 7001 owed chief; }
    fu_fixture; rm -rf "$MX"; mkdir -p "$MX"
    python3 -I "$WORK/fu-matrix.py" "$FU_READER" "$P_BODIES/7001" "$FU_KEY" 7001 "$MX" > "$MX/rows" || fail "$id the matrix fixture could not be built"
    printf 'import sys\nsys.stdout.buffer.write(open(sys.argv[0].rsplit("/", 1)[0] + "/current.fresh", "rb").read())\n' > "$MX/reader.py"
    while read -r row kinds; do
        if [ "$kinds" = both ]; then
            fu_fixture; cp "$MX/$row.fresh" "$MX/current.fresh"; P_READER="$MX/reader.py"; p_list; P_READER=""
            has "$id $row fresh: the PR is unread" "$P_OUT" "NEEDS-CHIEF-NOTE $FU_KEY: merged PR #7001 body could not be read"
            lacks "$id $row fresh: no OWED line from it" "$P_OUT" "OWED $FU_KEY:"
            [ ! -e "$P/cache.json" ] || [ "$(fu_cache)" = absent ] && pass "$id $row fresh: nothing cached" || fail "$id $row fresh cached: $(fu_cache)"
        fi
        fu_fixture; cp "$MX/$row.cache" "$P/cache.json"; p_list
        [ "$(fu_views 7001)" = 1 ] && pass "$id $row cache: a rejected entry is a miss, the body is read" || fail "$id $row cache views=$(fu_views 7001)"
        has "$id $row cache: the real body's answer lists" "$P_OUT" "OWED $FU_KEY: merged PR #7001 owes chief by 2026-11-30"
    done < "$MX/rows"
    [ "$(grep -c . "$MX/rows")" = 26 ] && pass "$id all 26 matrix rows ran" || fail "$id matrix rows: $(cat "$MX/rows")"
    fu_fixture; printf '## Ticket coverage\n- a\tb: owed -> chief by 2026-11-30\n' > "$P_BODIES/7001"
    p_list
    has "POS1 $id fresh: a TAB unit is accepted by owner and date" "$P_OUT" "OWED $FU_KEY: merged PR #7001 owes chief by 2026-11-30"
    [ "$(python3 -I -c 'import json,sys; a=json.load(open(sys.argv[1]))[sys.argv[2]]["ans"]; print("\t" in a["owed_lines"][0]["text"], "\t" in a["text"])' "$P/cache.json" "7001:$FU_KEY")" = "False False" ] \
        && pass "POS1 $id the cached row and the answer text are both TAB-free" || fail "POS1 $id cache: $(cat "$P/cache.json")"
    : > "$P_GH_LOG"; p_list
    has "POS1 $id cache: the TAB entry is a hit" "$P_OUT" "OWED $FU_KEY: merged PR #7001 owes chief by 2026-11-30"
    [ "$(fu_views 7001)" = 0 ] && pass "POS1 $id cache: no body read" || fail "POS1 $id cache views=$(fu_views 7001)"
    p_reset; P_CACHE=""; p_mk "$FU_KEY" 'In Progress'; p_part "$FU_KEY" 7001 remaining; p_list
    has "POS2 $id fresh: an ordinary answer with no owed rows lists" "$P_OUT" 'files=scripts/lib/rem.sh'
    : > "$P_GH_LOG"; p_list
    has "POS2 $id cache: it lists from the cache" "$P_OUT" 'files=scripts/lib/rem.sh'
    [ "$(fu_views 7001)" = 0 ] && pass "POS2 $id cache: no body read" || fail "POS2 $id cache views=$(fu_views 7001)"
}

test_cache_upgrade_preserves_other_legacy_entry() {
    local id=test_cache_upgrade_preserves_other_legacy_entry before after
    p_reset; P_CACHE=""; p_mk "$FU_KEY" 'In Progress'; p_part "$FU_KEY" 7001 remaining
    python3 -I -c 'import json,sys,time; n=time.time(); json.dump({"7001:" + sys.argv[2]: {"at": n, "ans": ["remaining", [], "edit scripts/lib/rem.sh", False, []]}, "7002:HIMMEL-11050": {"at": n - 5, "ans": ["handed-off", ["HIMMEL-9"], "rest", False, ["x"]]}}, open(sys.argv[1], "w"))' "$P/cache.json" "$FU_KEY"
    fu_b() { python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print(len(d), json.dumps(d.get("7002:HIMMEL-11050"), sort_keys=True, separators=(",", ":")))' "$P/cache.json"; }
    before="$(fu_b)"; p_list; after="$(fu_b)"
    [ "$after" = "$before" ] && pass "$id the other live legacy entry is byte-identical after the upgrade" || fail "$id other entry: before '$before' after '$after'"
    [ "$(fu_cache)" = "1 $FU_FIELDS" ] && pass "$id only the fetched entry is upgraded" || fail "$id fetched entry: $(fu_cache)"
}

test_predicate_contract_unchanged_no_network() {
    local id=test_predicate_contract_unchanged_no_network arm
    fu_pred() { p_reset; P_CACHE=""; p_mk "$FU_KEY" 'In Progress' 'Writes: scripts/lib/desc.sh'; p_part "$FU_KEY" 7001 remaining; p_breadcrumb 7001 'edit scripts/lib/rem.sh'; }
    for arm in cold off expired copied; do
        fu_pred
        case "$arm" in
            off) P_CACHE=off ;;
            expired) python3 -I -c 'import json,sys,time; json.dump({"7001:" + sys.argv[2]: {"schema": 1, "at": time.time() - 7200, "ans": {"kind": "remaining", "handed": [], "text": "edit scripts/lib/stale.sh", "nowrite": False, "chief_owed": [], "chief_invalid": [], "owed_lines": []}}}, open(sys.argv[1], "w"))' "$P/cache.json" "$FU_KEY" ;;
            copied) p_tree "fu-copied" ;;
        esac
        p_run --why-ticket "$FU_KEY"; p_verdict "$id $arm" 0
        has "$id $arm source is the breadcrumb remainder" "$P_OUT" "# scope $FU_KEY remainder of PR #7001: scripts/lib/rem.sh"
        lacks "$id $arm an expired entry is not read" "$P_OUT" 'stale.sh'
        [ ! -s "$P_GH_LOG" ] && pass "$id $arm zero GitHub calls" || fail "$id $arm reached GitHub: $(cat "$P_GH_LOG")"
        P_CACHE=""
    done
    p_reset; p_mk "$FU_KEY" 'In Progress'; p_part "$FU_KEY" 7003 owed chief
    p_run --why-ticket "$FU_KEY"; p_verdict "$id owed chief" 1; has "$id owed chief named debt" "$P_OUT" 'drop: merged PR #7003 owes chief by 2026-11-30'
    [ ! -s "$P_GH_LOG" ] && pass "$id owed chief zero GitHub calls" || fail "$id owed chief reached GitHub"
    p_reset; p_mk "$FU_KEY" 'In Progress'; p_part "$FU_KEY" 7004 remaining
    printf '## Ticket coverage\n- first: deferred -> HIMMEL-1\n- second: deferred -> HIMMEL-2\n' > "$P_BODIES/7004"
    p_list; : > "$P_GH_LOG"
    p_run --why-ticket "$FU_KEY"; p_verdict "$id handed-off from a listing-written cache" 1; has "$id hand-off owner" "$P_OUT" 'drop: remainder on HIMMEL-1, HIMMEL-2'
    [ ! -s "$P_GH_LOG" ] && pass "$id handed-off zero GitHub calls" || fail "$id handed-off reached GitHub"
    p_reset; p_mk "$FU_KEY" 'In Progress' 'Writes: scripts/lib/desc.sh'; p_part "$FU_KEY" 7005 none; p_part "$FU_KEY" 7001 remaining; p_breadcrumb 7001 'edit scripts/lib/rem.sh'
    p_run --why-ticket "$FU_KEY"; p_verdict "$id an older none beside a newer answer" 0
    [ ! -s "$P_GH_LOG" ] && pass "$id none arm zero GitHub calls" || fail "$id none arm reached GitHub"
    p_reset; p_mk "$FU_KEY" 'In Progress'; printf '{"event":"merge","result":"moved","key":"%s","pr":"7002","contract":"no"}\n' "$FU_KEY" > "$P/state/status-events.jsonl"
    p_breadcrumb 7002 'not recorded in the PR body, see PR #7002.'
    p_run --why-ticket "$FU_KEY"; p_verdict "$id not recorded" 1; has "$id not recorded reason" "$P_OUT" 'remainder of PR #7002 not recorded (no GitHub read)'
}

test_predicate_reads_new_and_legacy_cache_without_fallback() {
    local id=test_predicate_reads_new_and_legacy_cache_without_fallback
    fu_nr() {
        p_reset; P_CACHE=""; p_mk "$FU_KEY" 'In Progress' 'Writes: scripts/lib/desc.sh'
        printf '{"event":"merge","result":"moved","key":"%s","pr":"7001","contract":"no"}\n' "$FU_KEY" > "$P/state/status-events.jsonl"
        printf 'Remaining: edit scripts/lib/rem.sh\n' > "$P_BODIES/7001"
        p_breadcrumb 7001 'not recorded in the PR body, see PR #7001.'
    }
    fu_nr; p_list
    [ "$(fu_cache)" = "1 $FU_FIELDS" ] && pass "$id the listing wrote a schema-1 entry" || fail "$id listing entry: $(fu_cache)"
    : > "$P_GH_LOG"; p_run --why-ticket "$FU_KEY"; p_verdict "$id listing-written schema-1 hit" 0
    has "$id the schema-1 hit is the source" "$P_OUT" "# scope $FU_KEY remainder of PR #7001: scripts/lib/rem.sh"
    [ ! -s "$P_GH_LOG" ] && pass "$id schema-1 hit zero GitHub calls" || fail "$id schema-1 hit reached GitHub"
    fu_nr; python3 -I -c 'import json,sys,time; json.dump({"7001:" + sys.argv[2]: {"schema": 1, "at": time.time(), "ans": {"kind": "remaining", "handed": [], "text": "edit scripts/lib/rem.sh", "nowrite": False, "chief_owed": [], "chief_invalid": [], "owed_lines": []}}}, open(sys.argv[1], "w"))' "$P/cache.json" "$FU_KEY"
    p_run --why-ticket "$FU_KEY"; p_verdict "$id a schema-1 entry" 0
    has "$id a schema-1 entry is the source" "$P_OUT" "# scope $FU_KEY remainder of PR #7001: scripts/lib/rem.sh"
    fu_nr; fu_legacy '["remaining", [], "edit scripts/lib/rem.sh", false, []]'
    p_run --why-ticket "$FU_KEY"; p_verdict "$id a legacy five-value entry" 0
    has "$id the legacy entry is the source" "$P_OUT" "# scope $FU_KEY remainder of PR #7001: scripts/lib/rem.sh"
    fu_nr; p_run --why-ticket "$FU_KEY"; p_verdict "$id cache miss control" 1
    has "$id the miss takes the breadcrumb gate" "$P_OUT" 'remainder of PR #7001 not recorded (no GitHub read)'
    [ ! -s "$P_GH_LOG" ] && pass "$id predicate arms zero GitHub calls" || fail "$id a predicate arm reached GitHub"
}

test_owed_next_preserves_pr_staging() {
    local id=test_owed_next_preserves_pr_staging pv body tag
    for tag in credential mixed; do
        p_reset; P_CACHE=""; p_mk "$FU_KEY" 'In Progress'; p_part "$FU_KEY" 7001 owed proof
        body='- run proof with a guest credential: owed -> proof by 2026-11-30'
        [ "$tag" = mixed ] && body="- sign the spec: owed -> chief by 2026-11-30
$body"
        printf '## Ticket coverage\n%s\n' "$body" > "$P_BODIES/7001"
        if [ "$tag" = credential ]; then
            p_list
            [ "$(printf '%s\n' "$P_OUT" | grep "^RESUME	$FU_KEY" | awk -F'\t' '{print $NF}')" = proof-staging=guest-credential ] \
                && pass "$id credential without a next step holds" || fail "$id credential without next: $P_OUT"
        fi
        pv="$(p_validation "$FU_KEY")"; p_step "$FU_KEY" "$pv" proof 'rerun the proof'; p_owed close --id "$pv" --key KEEP >/dev/null
        p_list
        [ "$(printf '%s\n' "$P_OUT" | grep "^RESUME	$FU_KEY" | awk -F'\t' '{print $NF}')" = proof-staging=guest-credential ] \
            && pass "$id $tag with a proof next step keeps the PR's staging need" || fail "$id $tag with next: $(printf '%s\n' "$P_OUT" | grep "$FU_KEY")"
    done
}

test_full_units_cache_and_legacy_refetch
test_incomplete_metadata_not_empty
test_full_units_rejection_matrix
test_cache_upgrade_preserves_other_legacy_entry
test_predicate_contract_unchanged_no_network
test_predicate_reads_new_and_legacy_cache_without_fallback
test_owed_next_preserves_pr_staging
P_CACHE=""

ZD="$WORK/nd10557"; mkdir -p "$ZD"
z_mirror() {
    Z_DIR="$ZD/$1/w"; Z_M="$ZD/$1/m/HIMMEL"; mkdir -p "$Z_DIR" "$Z_M"; shift
    local M="$Z_M" p
    mk HIMMEL-80 "In Progress" Medium '[]' '[]' '[]' "unrelated orphan" "Edit scripts/lib/z-80.sh."
    for p in "$@"; do mk "${p%%:*}" "${p#*:}" Medium '[]' '[]' '[]' "10557 fixture ${p%%:*}" "Edit scripts/lib/z-${p%%:*}.sh."; done
}
z_run() { NEXT_DISPATCH_MIRROR="$Z_M" NEXT_DISPATCH_GH_CMD="$WORK/gh" bash "$SUT" --resume-only --top 40 "$@" 2>/dev/null; }
z_orphan() {
    has "10557 $1: the unrelated orphan still lists" "$2" "RESUME${TAB}HIMMEL-80"
    lacks "10557 $1: no owner-unknown line" "$2" "# owner unknown"
}
z_parses() { grep -c '^parse$' "$ZD/q1.log" || true; }
: > "$ZD/q1.log"
cat > "$ZD/holds-fail.py" <<'EOF'
import os, sys
with open(os.environ['HOLDS_LOG'], 'a') as f:
    f.write(sys.argv[1] + '\n')
sys.exit(1)
EOF

z_mirror z1 "$KP-81:In Progress" "$KP-82:In Progress"
Z1D="$Z_DIR/HIMMEL-81-N21-zero-2026-11-22.md"
printf '# N21 — HIMMEL-81\n\n> **Writes:** (none yet)\n\nTicket HIMMEL-81 with HIMMEL-82\n' > "$Z1D"
mkfleet "$Z_DIR/fleet.json" "N21:$Z1D"
z1="$(HOLDS_LOG="$ZD/q1.log" STUB_REAL_HOLDS="$HOLDS_PY" ND_HOLDS="$WORK/holds-log.py" z_run --workers-from "$Z_DIR/fleet.json")"
lacks "10557 Z1: a zero-path worker holds its Ticket-line sibling" "$z1" "RESUME${TAB}HIMMEL-82"
z_orphan Z1 "$z1"
check "10557 Q1: one holds.py parse for the one own live row (Z1)" "1" "$(z_parses)"
printf '# N21 — HIMMEL-81\n\n> **Writes:** none named\n\nTicket HIMMEL-81 with HIMMEL-82\n' > "$Z1D"
has "10557 Z1.ctl: a none named worker does not hold its Ticket-line sibling" "$(z_run --workers-from "$Z_DIR/fleet.json")" "RESUME${TAB}HIMMEL-82"
printf '# N21 — HIMMEL-81\n\n> **Writes:** scripts/lib/z1.sh\n\nTicket HIMMEL-81 with HIMMEL-82\n' > "$Z1D"
has "10557 Z1.ctl: a scoped worker does not hold its Ticket-line sibling" "$(z_run --workers-from "$Z_DIR/fleet.json")" "RESUME${TAB}HIMMEL-82"

z_mirror z4 "$KP-88:In Progress" "$KP-89:In Progress"
Z4D="$Z_DIR/HIMMEL-88-N24-z4-2026-11-22.md"
printf '# N24 — HIMMEL-88\n\n> **Writes:** scripts/lib/z4.sh\n\nTicket HIMMEL-88 with HIMMEL-89\n' > "$Z4D"
mkfleet "$Z_DIR/fleet.json" "N24:$Z4D"
z4="$(HOLDS_LOG="$ZD/q1.log" ND_HOLDS="$ZD/holds-fail.py" z_run --workers-from "$Z_DIR/fleet.json")"
lacks "10557 Z4: a failed parse holds the Ticket-line sibling" "$z4" "RESUME${TAB}HIMMEL-89"
has "10557 Z4: a failed parse is still told overlap unknown" "$z4" "# overlap unknown for live worker N24"
z_orphan Z4 "$z4"
check "10557 Q1: one holds.py parse for the one own live row (Z4's failing stub)" "2" "$(z_parses)"

z_mirror z7 HIMMEL-95:"In Progress"
Z7D="$Z_DIR/N26-z7-2026-11-22.md"
printf '# N26 resume\n\n> **Owns:** HIMMEL-95\n' > "$Z7D"
mkfleet "$Z_DIR/fleet.json" "N26:$Z7D"
z7="$(z_run --workers-from "$Z_DIR/fleet.json")"
lacks "10557 Z7: a scope-less worker holds its Owns key" "$z7" "RESUME${TAB}HIMMEL-95"
z_orphan Z7 "$z7"
printf '# N26 resume\n\n> **Writes:** scripts/lib/z7.sh\n> **Owns:** HIMMEL-95\n' > "$Z7D"
has "10557 Z7.lim: a scoped worker does not hold its Owns key (L5)" "$(z_run --workers-from "$Z_DIR/fleet.json")" "RESUME${TAB}HIMMEL-95"
z_mirror z7h1 "$KP-97:In Progress" "$KP-98:In Progress"
Z7HD="$Z_DIR/HIMMEL-98-N28-h1-2026-11-22.md"
printf '# N28 — HIMMEL-98\n\nnotes\n\n# HIMMEL-97 follow-up\n' > "$Z7HD"
mkfleet "$Z_DIR/fleet.json" "N28:$Z7HD"
z7h="$(z_run --workers-from "$Z_DIR/fleet.json")"
lacks "10557 Z7.h1: a scope-less worker holds the key of its second # title" "$z7h" "RESUME${TAB}HIMMEL-97"
z_orphan Z7.h1 "$z7h"
printf '# N28 — HIMMEL-98\n\nnotes\n\n## Results\n\n# HIMMEL-97 follow-up\n' > "$Z7HD"
has "10557 Z7.h1: a # title under Results is no gate key" "$(z_run --workers-from "$Z_DIR/fleet.json")" "RESUME${TAB}HIMMEL-97"
z_mirror z7enc "$KP-95:In Progress" "$KP-98:In Progress"
Z7ED="$Z_DIR/HIMMEL-98-N27-enc-2026-11-22.md"
printf '# N27 resume \377\n\n> **Owns:** HIMMEL-95\n' > "$Z7ED"
mkfleet "$Z_DIR/fleet.json" "N27:$Z7ED"
z7e="$(NEXT_DISPATCH_MIRROR="$Z_M" NEXT_DISPATCH_GH_CMD="$WORK/gh" bash "$SUT" --resume-only --top 40 --workers-from "$Z_DIR/fleet.json" 2>&1)"
has "10557 Z7.enc: a non-UTF-8 scope-less doc is an owner unknown naming its file-name keys" "$z7e" "# owner unknown: live worker N27 (doc $KP-98-N27-enc-2026-11-22.md unreadable; keys held: $KP-98)"
require_ok unknown_count grep_matches -c '^# owner unknown' <<< "$z7e" || exit 1
unknown_count=$RESULT_OUT
check "10557 Z7.enc: exactly one owner-unknown line" "1" "$unknown_count"
lacks "10557 Z7.enc: no traceback" "$z7e" "Traceback"
lacks "10557 Z7.enc: no manifest-unreadable line" "$z7e" "manifest fleet.json unreadable"
lacks "10557 Z7.enc: the Owns key does not list" "$z7e" "RESUME${TAB}HIMMEL-95"
lacks "10557 Z7.enc: the withhold is intended: the orphan does not list" "$z7e" "RESUME${TAB}HIMMEL-80"
z_mirror z7sib HIMMEL-94:"In Progress"
Z7SD="$Z_DIR/N29-sib-2026-11-22.md"
printf '# N29 resume\n\n> **Owns:** HIMMEL-94\n' > "$Z7SD"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N29"}]}\n' "$Z7SD" > "$Z_DIR/HIMMEL-nextleg-2026-11-22ZA-z-chief.fleet.json"
printf '{"schema":1,"workers":[]}\n' > "$Z_DIR/HIMMEL-nextleg-2026-11-22ZB-z-chief.fleet.json"
z7s="$(z_run --workers-from "$Z_DIR/HIMMEL-nextleg-2026-11-22ZB-z-chief.fleet.json")"
lacks "10557 Z7.sib: a chain sibling's scope-less doc holds its Owns key" "$z7s" "RESUME${TAB}HIMMEL-94"
z_orphan Z7.sib "$z7s"

z_mirror z2 "$KP-83:In Progress" "$KP-84:In Progress" "$KP-85:In Progress"
Z2D="$Z_DIR/HIMMEL-85-N22b-z2-RESUME-2026-11-22.md"
printf '# RESUME — HIMMEL-85 — worker N22b\n\nContinues from HIMMEL-83-N22-z2-2026-11-21.md.\n' > "$Z2D"
printf '# bundle — HIMMEL-83 / 84\n' > "$Z_DIR/HIMMEL-83-N22-z2-2026-11-21.md"
mkfleet "$Z_DIR/fleet.json" "N22b:$Z2D"
z2="$(HOLDS_LOG="$ZD/q1.log" STUB_REAL_HOLDS="$HOLDS_PY" ND_HOLDS="$WORK/holds-log.py" z_run --workers-from "$Z_DIR/fleet.json")"
lacks "10557 Z2: a scope-less worker holds its named predecessor's title key" "$z2" "RESUME${TAB}HIMMEL-84"
z_orphan Z2 "$z2"
check "10557 Q1: one holds.py parse for the one own live row (Z2)" "3" "$(z_parses)"
mkdir -p "$Z_DIR/old"; mv "$Z_DIR/HIMMEL-83-N22-z2-2026-11-21.md" "$Z_DIR/old/"
has "10557 Z2.lim: a predecessor only in a subfolder is not family" "$(z_run --workers-from "$Z_DIR/fleet.json")" "RESUME${TAB}HIMMEL-84"
mv "$Z_DIR/old/HIMMEL-83-N22-z2-2026-11-21.md" "$Z_DIR/"
printf '# RESUME — HIMMEL-85 — worker N22b\n\n## Results\n\nContinues from HIMMEL-83-N22-z2-2026-11-21.md.\n' > "$Z2D"
has "10557 Z2.lim: a predecessor named only under Results is not family" "$(z_run --workers-from "$Z_DIR/fleet.json")" "RESUME${TAB}HIMMEL-84"
z_mirror z2res "$KP-83:In Progress" "$KP-84:In Progress" "$KP-85:In Progress" "$KP-86:In Progress"
Z2RD="$Z_DIR/HIMMEL-85-N22c-z2res-2026-11-22.md"
printf '# N22c — HIMMEL-85\n\n## Results\n\nTicket HIMMEL-86 picked up\nContinues from HIMMEL-83-N22-z2-2026-11-21.md.\n' > "$Z2RD"
printf '# bundle — HIMMEL-83 / 84\n' > "$Z_DIR/HIMMEL-83-N22-z2-2026-11-21.md"
mkfleet "$Z_DIR/fleet.json" "N22c:$Z2RD"
z2r="$(z_run --workers-from "$Z_DIR/fleet.json")"
lacks "10557 Z2.res: a Ticket line under Results still holds its key" "$z2r" "RESUME${TAB}HIMMEL-86"
has "10557 Z2.res: a doc named only under Results is not family" "$z2r" "RESUME${TAB}HIMMEL-84"

z_mirror z5 "$KP-90:In Progress" "$KP-91:In Progress" "$KP-92:In Progress" "$KP-93:In Progress"
Z5D="$Z_DIR/HIMMEL-90-N25b-z5-2026-11-22.md"
printf '# N25b — HIMMEL-90\n\n> **Writes:** scripts/lib/z5.sh\n\nTicket HIMMEL-90 with HIMMEL-91\nContinues from HIMMEL-93-N25-z5.md.\n' > "$Z5D"
printf '# HIMMEL-93 / 92\n' > "$Z_DIR/HIMMEL-93-N25-z5.md"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N25b"}]}\n' "$Z5D" > "$Z_DIR/HIMMEL-nextleg-2026-11-22ZA-z-chief.fleet.json"
printf '{"schema":1,"workers":[]}\n' > "$Z_DIR/HIMMEL-nextleg-2026-11-22ZB-z-chief.fleet.json"
z5="$(z_run --workers-from "$Z_DIR/HIMMEL-nextleg-2026-11-22ZB-z-chief.fleet.json")"
lacks "10557 Z5: a scoped chain sibling holds its Ticket-line key" "$z5" "RESUME${TAB}HIMMEL-91"
lacks "10557 Z5: a scoped chain sibling holds its named doc's title key" "$z5" "RESUME${TAB}HIMMEL-92"
z_orphan Z5 "$z5"

z_mirror z3 "$KP-86:In Progress" "$KP-87:In Progress" "$KP-97:In Progress" "$KP-99:In Progress"
Z3D="$Z_DIR/HIMMEL-86-N23b-z3-RESUME-2026-11-22.md"
printf '# RESUME — HIMMEL-86 — worker N23b\n\nno doc named here\n' > "$Z3D"
printf '# bundle — HIMMEL-86 / 87\n' > "$Z_DIR/HIMMEL-86-N23-z3-2026-11-21.md"
printf '# HIMMEL-99 / 97\n' > "$Z_DIR/HIMMEL-99-N9-x-RESUME-2026-11-20.md"
mkfleet "$Z_DIR/fleet.json" "N23b:$Z3D"
z3="$(HOLDS_LOG="$ZD/q1.log" STUB_REAL_HOLDS="$HOLDS_PY" ND_HOLDS="$WORK/holds-log.py" z_run --workers-from "$Z_DIR/fleet.json")"
lacks "10557 Z3: a scope-less worker holds the title keys of a folder doc named for its seed" "$z3" "RESUME${TAB}HIMMEL-87"
has "10557 Z3: the RESUME-2026 token seeds no family" "$z3" "RESUME${TAB}HIMMEL-97"
z_orphan Z3 "$z3"
check "10557 Q1: one holds.py parse for the one own live row (Z3)" "4" "$(z_parses)"
mkdir -p "$Z_DIR/old"; mv "$Z_DIR/HIMMEL-86-N23-z3-2026-11-21.md" "$Z_DIR/old/"
has "10557 Z3.lim: a seed doc only in a subfolder is not family" "$(z_run --workers-from "$Z_DIR/fleet.json")" "RESUME${TAB}HIMMEL-87"
mv "$Z_DIR/old/HIMMEL-86-N23-z3-2026-11-21.md" "$Z_DIR/"
rm -f "$Z_M/HIMMEL-86.md"
has "10557 Z3.nomirror: a seed missing from the mirror seeds no family" "$(z_run --workers-from "$Z_DIR/fleet.json")" "RESUME${TAB}HIMMEL-87"
z_mirror z9 "$KP-71:In Progress" "$KP-72:In Progress" "$KP-73:In Progress"
Z9D="$Z_DIR/HIMMEL-71-N29-z9-2026-11-23.md"
printf '# HIMMEL-72 elsewhere\n' > "$Z_DIR/README.md"
printf '# HIMMEL-73 prior\n' > "$Z_DIR/HIMMEL-70-N9-z9.md"
printf '# N29 — HIMMEL-71\n\nSee docs/README.md and %s/HIMMEL-70-N9-z9.md.\n' "$Z_DIR" > "$Z9D"
mkfleet "$Z_DIR/fleet.json" "N29:$Z9D"
z9="$(z_run --workers-from "$Z_DIR/fleet.json")"
has "10557 Z9: a doc named by a path into another folder is not family" "$z9" "RESUME${TAB}HIMMEL-72"
lacks "10557 Z9: a doc named by a path into its own folder is family" "$z9" "RESUME${TAB}HIMMEL-73"
z_orphan Z9 "$z9"
z_mirror z2neg "$KP-84:In Progress" "$KP-85:In Progress" "$KP-99:In Progress"
Z2ND="$Z_DIR/HIMMEL-85-N22b-z2-RESUME-2026-11-22.md"
printf '# RESUME — HIMMEL-85 — worker N22b\n\nno doc named here\n' > "$Z2ND"
printf '# HIMMEL-99 / 84\n' > "$Z_DIR/HIMMEL-99-N9-z2-2026-11-22.md"
printf '# HIMMEL-85 / 84\n' > "$Z_DIR/xHIMMEL-85-N1.md"
mkfleet "$Z_DIR/fleet.json" "N22b:$Z2ND"
has "10557 Z2.neg: a doc named for another key, or for a refused match, is not family" "$(z_run --workers-from "$Z_DIR/fleet.json")" "RESUME${TAB}HIMMEL-84"
z_mirror z2neg85a "$KP-85:In Progress" "$KP-850:In Progress" "$KP-851:In Progress"
printf '# HIMMEL-850\n\nTicket HIMMEL-850 with HIMMEL-851\n' > "$Z_DIR/HIMMEL-850-N1.md"
printf '# HIMMEL-85\n' > "$Z_DIR/HIMMEL-85-N2.md"
mkfleet "$Z_DIR/fleet.json" "N1:$Z_DIR/HIMMEL-850-N1.md"
z85a="$(z_run --workers-from "$Z_DIR/fleet.json")"
has "10557 Z2.neg85: a HIMMEL-850 worker does not hold a HIMMEL-85 doc's key" "$z85a" "RESUME${TAB}HIMMEL-85${TAB}"
lacks "10557 Z2.neg85: control: the HIMMEL-850 worker holds its Ticket-line sibling" "$z85a" "RESUME${TAB}HIMMEL-851"
z_orphan Z2.neg85 "$z85a"
z_mirror z2neg85b "$KP-85:In Progress" "$KP-850:In Progress" "$KP-86:In Progress"
printf '# HIMMEL-85\n\nTicket HIMMEL-85 with HIMMEL-86\n' > "$Z_DIR/HIMMEL-85-N2.md"
printf '# HIMMEL-850\n' > "$Z_DIR/HIMMEL-850-N1.md"
mkfleet "$Z_DIR/fleet.json" "N2:$Z_DIR/HIMMEL-85-N2.md"
z85b="$(z_run --workers-from "$Z_DIR/fleet.json")"
has "10557 Z2.neg85: a HIMMEL-85 worker does not hold a HIMMEL-850 doc's key" "$z85b" "RESUME${TAB}HIMMEL-850"
lacks "10557 Z2.neg85: control: the HIMMEL-85 worker holds its Ticket-line sibling" "$z85b" "RESUME${TAB}HIMMEL-86"
z_orphan Z2.neg85.conv "$z85b"
z_mirror z6 "$KP-86:In Progress" "$KP-87:In Progress"
Z6D="$Z_DIR/HIMMEL-86-N23b-z3-RESUME-2026-11-22.md"
printf '# RESUME — HIMMEL-86 — worker N23b\n\nno doc named here\n' > "$Z6D"
printf '# bundle — HIMMEL-86 / 87\n' > "$Z_DIR/HIMMEL-86-N23-z3-2026-11-21.md"
ln -s "$Z_DIR/no-such-target.md" "$Z_DIR/HIMMEL-86-N23x.md"
mkfleet "$Z_DIR/fleet.json" "N23b:$Z6D"
z6="$(z_run --workers-from "$Z_DIR/fleet.json")"
check "10557 Z6: one owner-unknown line names the unreadable family doc and its file-name key" "1" "$(printf '%s\n' "$z6" | grep -c '^# owner unknown: live worker N23b (family doc HIMMEL-86-N23x.md unreadable; keys held: HIMMEL-86); withheld: ')"
lacks "10557 Z6: no RESUME row at all" "$z6" "RESUME${TAB}"
z_mirror z6dir "$KP-86:In Progress" "$KP-87:In Progress"
Z6R="$Z_DIR/HIMMEL-86-N23b-z3-RESUME-2026-11-22.md"
printf '# RESUME — HIMMEL-86 — worker N23b\n\nno doc named here\n' > "$Z6R"
mkfleet "$ZD/z6dir/fleet.json" "N23b:$Z6R"
if [ "$(id -u)" = 0 ]; then pass '10557 Z6.dir: unlistable family folder skipped as root'; else
    chmod 0111 "$Z_DIR"
    z6d="$(z_run --workers-from "$ZD/z6dir/fleet.json")"
    chmod 0755 "$Z_DIR"
    check "10557 Z6.dir: one owner-unknown line names the unlistable family folder" "1" "$(printf '%s\n' "$z6d" | grep -c "^# owner unknown: live worker N23b (family folder $Z_DIR unreadable; keys held: HIMMEL-86); withheld: ")"
    lacks "10557 Z6.dir: no RESUME row at all" "$z6d" "RESUME${TAB}"
fi
z_mirror z8 "$KP-95:In Progress" "$KP-96:In Progress"
Z8D="$Z_DIR/HIMMEL-95-N28-lim-2026-11-22.md"
printf '# N28 — HIMMEL-95\n\n> **Writes:** (none yet)\n\nTicket HIMMEL-95 with HIMMEL-96\n' > "$Z8D"
mkfleet "$Z_DIR/HIMMEL-nextleg-2026-11-22ZB-other-chief.fleet.json" "N28:$Z8D"
mkfleet "$Z_DIR/HIMMEL-nextleg-2026-11-22ZA-own-chief.fleet.json"
z8="$(z_run --workers-from "$Z_DIR/HIMMEL-nextleg-2026-11-22ZA-own-chief.fleet.json")"
has "10557 Z8.lim: another chain's scope-less worker does not hold its Ticket-line key here" "$z8" "RESUME${TAB}HIMMEL-96"
z_orphan Z8.lim "$z8"

PD="$WORK/nd10257"; PDM="$PD/m/HIMMEL"; PDB="$PD/b"; mkdir -p "$PDM" "$PDB" "$PD/rel"
printf 'v1.0.1\tfalse\t\n' > "$PD/m/HIMMEL.versions.tsv"
(
    M="$PDM"
    mk "$KP-9701" "In Progress" Highest '[]' '["v1.0.1"]' '[]' "owed proof only" "Edit scripts/lib/pd-9701.sh."
    mk "$KP-9702" "In Progress" Highest '[]' '["v1.0.1"]' '[]' "gated on a chief question" "Edit scripts/lib/pd-9702.sh."
    mk "$KP-9703" "In Progress" High '[]' '["v1.0.1"]' '[]' "done on main" "Edit scripts/lib/pd-9703.sh."
    mk "$KP-9704" "In Progress" High '[]' '["v1.0.1"]' '[]' "true remainder" "Edit scripts/lib/pd-9704.sh."
    mk "$KP-9705" "In Progress" Medium '[]' '["v1.0.1"]' '[]' "gated by a readiness c row" "Edit scripts/lib/pd-9705.sh."
    mk "$KP-9706" "To Do" Medium '[]' '["v1.0.1"]' '[]' "the open blocker of 9705" "Edit scripts/lib/pd-9706.sh."
    mk "$KP-9707" "In Progress" Low '[]' '["v1.0.1"]' '[]' "owed proof plus a remainder" "Edit scripts/lib/pd-9707.sh."
)
printf '# chief\n\n## Live state\n\npool-disposition: %s question decision 977\n' "$KP-9702" > "$PDB/chief.md"
mkfleet "$PDB/fleet.json"
bash "$HERE/owe.sh" add --bucket "$PDB" --chief fixture --kind proof --key "$KP-9701" --text 'run the 11-16 replay' >/dev/null \
    || fail "10257: could not seed the owed proof of 9701"
bash "$HERE/owe.sh" add --bucket "$PDB" --chief fixture --kind proof --key "$KP-9707" --text 'run the reader replay' >/dev/null \
    || fail "10257: could not seed the owed proof of 9707"
mkdir -p "$PD/st/workers" "$PD/state"
printf '{"ts":"t","event":"merge","key":"%s","pr":"5707","contract":"no","result":"noop"}\n' "$KP-9707" > "$PD/st/status-events.jsonl"
printf 'Slice one.\n\nRemaining: the reader half\n' > "$PR_BODY_DIR/5707"
HIMMEL_RELEASE_STATE_DIR="$PD/rel" bash "$HERE/readiness.sh" append v1.0.1 "$KP-9705" c --evidence fixture --blocker "$KP-9706" --by fixture --mirror "$PDM" >/dev/null 2>&1 \
    || fail "10257: could not seed the readiness c row"
PDG="$PD/git"; mkdir -p "$PDG"
git -C "$PDG" init -q -b main && git -C "$PDG" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q --allow-empty -m "fix(x): [$KP-9703] the last slice" \
    || fail "10257: could not build the fixture main"
cat > "$PD/jira" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$PD_JIRA_LOG"
[ "$1" = get ] && printf '%s\tTask\tTo Do\tstub\n' "$2"
EOF
chmod +x "$PD/jira"; export PD_JIRA_LOG="$PD/jira.log"; : > "$PD_JIRA_LOG"
pd_run() { HIMMEL_RELEASE_STATE_DIR="${PD_REL:-$PD/rel}" TICK_STATE_DIR="$PD/state" NEXT_DISPATCH_GIT_DIR="$PDG" NEXT_DISPATCH_JIRA_CMD="$PD/jira" NEXT_DISPATCH_MIRROR="$PDM" NEXT_DISPATCH_GH_CMD="$WORK/gh" \
    bash "$SUT" --resume-only --top 40 --doc "$PDB/chief.md" --workers-from "$PDB/fleet.json" --workers-dir "$PD/st/workers" 2>/dev/null; }
pd_hash() { python3 -I -c 'import hashlib, sys; print(hashlib.sha256(sys.argv[1].encode()).hexdigest()[:12])' "$1"; }
pd_live() { printf '# chief\n\n## Live state\n\n' > "$PDB/chief.md"; printf 'pool-disposition: %s\n' "$@" >> "$PDB/chief.md"; }
pd0="$(pd_run)"
has "10257: an owed proof on a ticket with nothing on main stays RESUME" "$pd0" "RESUME${TAB}$KP-9701${TAB}"
git -C "$PDG" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q --allow-empty -m "fix(x): [$KP-9701] the code slice" \
    || fail "10257: could not land the owed ticket's slice"
pd1="$(pd_run)"
has "10257: the true remainder is RESUME" "$pd1" "RESUME${TAB}$KP-9704${TAB}"
has "10257: an owed proof on a ticket with a recorded remainder stays RESUME" "$pd1" "RESUME${TAB}$KP-9707${TAB}"
lacks "10257: an owed-proof-only ticket fills no RESUME slot" "$pd1" "RESUME${TAB}$KP-9701${TAB}"
lacks "10257: a ticket gated on a chief question fills no RESUME slot" "$pd1" "RESUME${TAB}$KP-9702${TAB}"
lacks "10257: a done-on-main ticket fills no RESUME slot" "$pd1" "RESUME${TAB}$KP-9703${TAB}"
lacks "10257: a ticket a live readiness c row gates fills no RESUME slot" "$pd1" "RESUME${TAB}$KP-9705${TAB}"
check "10257: the owed-proof ticket prints as # pool-owed" "1" "$(printf '%s\n' "$pd1" | grep -c "^# pool-owed $KP-9701 open owed proof o1: run the 11-16 replay\$")"
check "10257: the chief question prints as # pool-gated with its gate named" "1" "$(printf '%s\n' "$pd1" | grep -c "^# pool-gated $KP-9702 pool-disposition question decision 977\$")"
check "10257: the readiness c row prints as # pool-gated with its blocker named" "1" "$(printf '%s\n' "$pd1" | grep -c "^# pool-gated $KP-9705 readiness c blocker=$KP-9706\$")"
check "10257: the done-on-main ticket prints as # pool-done-candidate" "1" "$(printf '%s\n' "$pd1" | grep -c "^# pool-done-candidate $KP-9703 ")"
lacks "10257: the dispatcher writes no Jira status" "$(cat "$PD/jira.log")" "transition"
printf '# chief\n\n## Live state\n\nlegs: none\n' > "$PDB/chief.md"
pd2="$(pd_run)"
lacks "10257: a cleared gate leaves no # pool-gated line" "$pd2" "# pool-gated $KP-9702"
check "10257: a cleared gate returns the ticket to RESUME at its old rank, ahead of the lower-priority remainder" \
    "$KP-9702 $KP-9704 $KP-9707" "$(printf '%s\n' "$pd2" | awk -F'\t' '$1 == "RESUME" {printf "%s%s", s, $2; s=" "}')"
pd_live "$KP-9702 question decision 977" "$KP-9702 slice PR 5800"
has "10257: the newest pool-disposition line of a key replaces its older gate" "$(pd_run)" "RESUME${TAB}$KP-9702${TAB}"
pd_live "$KP-9702 hold until the release settles"
has "10257: a hold line naming no ticket, PR or decision gates nothing" "$(pd_run)" "RESUME${TAB}$KP-9702${TAB}"
printf '{"rows":[{"key":"%s","line":"%s","class":"authority"}]}\n' "$KP-9702" "$(pd_hash "$KP-9702 hold until the release settles")" > "$PD/state/pool-holds-chief.json"
check "10257: a hold line the tick's holds run grants authority gates the ticket" "1" \
    "$(pd_run | grep -c "^# pool-gated $KP-9702 pool-disposition hold until the release settles\$")"
printf '{"rows":[{"key":"%s","line":"%s","class":"no-authority"}]}\n' "$KP-9702" "$(pd_hash "$KP-9702 hold until the release settles")" > "$PD/state/pool-holds-chief.json"
has "10257: a hold line the tick's holds run finds without authority gates nothing" "$(pd_run)" "RESUME${TAB}$KP-9702${TAB}"
printf 'not json\n' > "$PD/state/pool-holds-chief.json"
has "10257: an unreadable holds file grants no authority" "$(pd_run)" "RESUME${TAB}$KP-9702${TAB}"
rm -f "$PD/state/pool-holds-chief.json"
pd_live "$KP-9702 hold waits on PR 5801"
check "10257: a hold on an open PR gates the ticket" "1" "$(pd_run | grep -c "^# pool-gated $KP-9702 pool-disposition hold waits on PR 5801\$")"
printf '{"rows":[{"key":"%s","line":"%s","class":"no-authority"}]}\n' "$KP-9702" "$(pd_hash "$KP-9702 hold waits on PR 5801")" > "$PD/state/pool-holds-chief.json"
has "10257: a hold on an open PR the tick's holds run finds without authority gates nothing" "$(pd_run)" "RESUME${TAB}$KP-9702${TAB}"
rm -f "$PD/state/pool-holds-chief.json"
pd_live "$KP-9702 question decision 977"
printf 'CLOSE-OR-DISPATCH %s fixture drift\n' "$KP-9702" > "$PDB/focus-drift.txt"
has "10257: a sole question decision on a key with a CLOSE-OR-DISPATCH drift row gates nothing" "$(pd_run)" "RESUME${TAB}$KP-9702${TAB}"
rm -f "$PDB/focus-drift.txt"
mkdir -p "$PD/rel-dec"
HIMMEL_RELEASE_STATE_DIR="$PD/rel-dec" bash "$HERE/readiness.sh" append v1.0.1 "$KP-9705" c --evidence fixture --blocker 977 --by fixture --mirror "$PDM" >/dev/null 2>&1 \
    || fail "10257: could not seed the decision-blocker readiness row"
check "10257: a readiness c row naming a bare decision gates the ticket" "1" "$(PD_REL="$PD/rel-dec" pd_run | grep -c "^# pool-gated $KP-9705 readiness c blocker=977\$")"
printf 'CLOSE-OR-DISPATCH %s fixture drift\n' "$KP-9705" > "$PDB/focus-drift.txt"
has "10257: a readiness row naming a bare decision on a key with a CLOSE-OR-DISPATCH drift row gates nothing" "$(PD_REL="$PD/rel-dec" pd_run)" "RESUME${TAB}$KP-9705${TAB}"
rm -f "$PDB/focus-drift.txt"
pd_live "$KP-9702 hold waits on PR 5801"
printf '# mirror=%s\nSTALE-DISPOSITION %s line=%s PR5801=merged\n' "$(cd "$PDM" && pwd -P)" "$KP-9702" "$(pd_hash "$KP-9702 hold waits on PR 5801")" > "$PD/state/tick-pool-stale-1.out"
has "10257: a hold the tick reads stale (its PR merged) gates nothing" "$(pd_run)" "RESUME${TAB}$KP-9702${TAB}"
printf '# mirror=%s/other\nSTALE-DISPOSITION %s line=%s PR5801=merged\n' "$PD" "$KP-9702" "$(pd_hash "$KP-9702 hold waits on PR 5801")" > "$PD/state/tick-pool-stale-1.out"
check "10257: a stale file of another mirror lifts no gate" "1" "$(pd_run | grep -c "^# pool-gated $KP-9702 ")"
pd_own="$PD/state/tick-pool-stale-$(printf '%s\n%s' "$(cd "$PDB" && pwd -P)/chief.md" "$(cd "$PDM" && pwd -P)" | cksum | cut -d' ' -f1).out"
printf '# mirror=%s\n' "$(cd "$PDM" && pwd -P)" > "$pd_own"
printf '# mirror=%s\nSTALE-DISPOSITION %s line=%s PR5801=merged\n' "$(cd "$PDM" && pwd -P)" "$KP-9702" "$(pd_hash "$KP-9702 hold waits on PR 5801")" > "$PD/state/tick-pool-stale-1.out"
check "10257: the doc's own stale file wins over a newer stale file of the same mirror" "1" "$(pd_run | grep -c "^# pool-gated $KP-9702 ")"
rm -f "$PD/state/tick-pool-stale-1.out" "$pd_own"
pd_live "$KP-9702 hold blocked by $KP-9706"
check "10257: a hold blocked by an open ticket gates the ticket" "1" "$(pd_run | grep -c "^# pool-gated $KP-9702 pool-disposition hold blocked by $KP-9706\$")"
has "10257: a failed readiness read gates nothing" "$(PD_REL="$PD/no-release" pd_run)" "RESUME${TAB}$KP-9705${TAB}"
( M="$PDM"; mk "$KP-9706" "Done" Medium '[]' '["v1.0.1"]' '[]' "the closed blocker of 9705" "Edit scripts/lib/pd-9706.sh." )
sed 's/^statusCategory: "x"/statusCategory: "Done"/' "$PDM/$KP-9706.md" > "$PDM/$KP-9706.md.tmp" && mv "$PDM/$KP-9706.md.tmp" "$PDM/$KP-9706.md"
pd3="$(pd_run)"
has "10257: a hold whose blocker is Done gates nothing" "$pd3" "RESUME${TAB}$KP-9702${TAB}"
has "10257: a readiness c row whose blocker is Done is stale and gates nothing" "$pd3" "RESUME${TAB}$KP-9705${TAB}"
OWE_JIRA_CLI="$HERE/fixtures/jira-comments-stub.sh" OWE_STUB_DIR="$WORK" bash "$HERE/owe.sh" close --bucket "$PDB" --id o1 --key fixture-closed --proof-result PASS --proof-artifact doc:1 >/dev/null \
    || fail "10257: could not close the owed proof of 9701"
pd4="$(pd_run)"
lacks "10257: a closed owed proof no longer names the ticket # pool-owed" "$pd4" "# pool-owed $KP-9701 "
check "10257: with its proof closed and its slice on main the ticket is a # pool-done-candidate" "1" "$(printf '%s\n' "$pd4" | grep -c "^# pool-done-candidate $KP-9701 ")"

M107="$WORK/m107/HIMMEL"; mkdir -p "$M107" "$WORK/s107/workers"; cp "$fixture_mirror.versions.tsv" "$WORK/m107/HIMMEL.versions.tsv"
LONG107="$(printf 'z%.0s' $(seq 1 700))"
(
    M="$M107"
    for n in $(seq 1 26); do mk "$KP-107$(printf '%02d' "$n")" "To Do" Medium '[]' '["v1.0.1"]' '[]' "no scope $n" "Keep the thing going $n."; done
    mk "$KP-10700" "In Progress" High '[]' '["v1.0.1"]' '[]' "in work, no scope" "$LONG107"
)
run107() { NEXT_DISPATCH_MIRROR="$M107" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify" bash "$SUT" --top 60 --workers-dir "$WORK/s107/workers" --workers-from "$WORK/fleet5.json" "$@" 2>/dev/null; }
B107="$WORK/b107"; mkdir -p "$B107"
require_ok "scope batch listing" run107 --why || exit 1
want107=$(awk '/^NEEDS-CHIEF-NOTE / && n < 25 { split($2, k, ":"); print k[1]; n++ }' <<< "$RESULT_OUT") || exit 1
b1="$(run107 --scope-batch "$B107/batch.jsonl")"; b1rc=$?
check "10774 B1: --scope-batch exits 0" "0" "$b1rc"
has "10774 B1: prints the written line" "$b1" "# scope-batch 25 written to $B107/batch.jsonl"
batch_keys=$(jq -r .key "$B107/batch.jsonl") || { fail "could not read batch_keys (rc=$?)"; exit 1; }
check "10774 B1: 25 rows, the keys in the order the listing prints them" "$want107" "$batch_keys"
require_ok expected_ranks seq 1 25 || exit 1
expected_ranks=$RESULT_OUT
batch_ranks=$(jq -r .rank "$B107/batch.jsonl") || { fail "could not read batch_ranks (rc=$?)"; exit 1; }
check "10774 B1: ranks run 1 to 25" "$expected_ranks" "$batch_ranks"
batch_ids=$(jq -sr --arg first "${want107%%$'\n'*}" '
    [.[].batch] | "\([.[] | select(test("^[0-9]{8}T[0-9]{4}-" + $first + "$"))] | length) \(unique | length)"
' "$B107/batch.jsonl") || { fail "could not read batch_ids (rc=$?)"; exit 1; }
check "10774 B1: one batch id on every row, <UTC yyyymmddThhmm>-<first key>" "25 1" "$batch_ids"
valid_rows=$(jq -sr '[.[] | select(keys == ["batch","excerpt","key","rank","title"])] | length' "$B107/batch.jsonl") || { fail "could not read valid_rows (rc=$?)"; exit 1; }
check "10774 B1: each row carries exactly the five fields" "25" "$valid_rows"
in_work_rows=$(jq -sr --arg k "$KP-10700" '[.[] | select(.key == $k)] | length' "$B107/batch.jsonl") || { fail "could not read in_work_rows (rc=$?)"; exit 1; }
check "10774 B1: the in-work ticket is in the batch by its rank" "1" "$in_work_rows"
excerpt=$(jq -r --arg k "$KP-10700" 'select(.key == $k) | .excerpt' "$B107/batch.jsonl") || { fail "could not read excerpt (rc=$?)"; exit 1; }
check "10774 B1: its excerpt is the first 600 characters of the description" $'\n'"${LONG107:0:599}" "$excerpt"
batch_title=$(jq -r --arg k "$KP-10701" 'select(.key == $k) | .title' "$B107/batch.jsonl") || { fail "could not read batch_title (rc=$?)"; exit 1; }
check "10774 B1: the title is the ticket title" "no scope 1" "$batch_title"
rm -f "$B107/batch.jsonl"
b1n="$(run107 --scope-batch "$B107/n3.jsonl" --batch-size 3)" || exit 1
require_ok batch_count grep_matches -c . "$B107/n3.jsonl" || exit 1
batch_count=$RESULT_OUT
check "10774 B1: --batch-size 3 writes 3 rows" "3" "$batch_count"
has "10774 B1: and says so" "$b1n" "# scope-batch 3 written to $B107/n3.jsonl"
BASE_ND="$HERE/.nd-base-$$.sh"
trap 'rm -rf "$BASE_ND"' EXIT
if git -C "$HERE" show origin/main:scripts/handover/chief-kit/next-dispatchable.sh > "$BASE_ND" 2>/dev/null && [ -s "$BASE_ND" ]; then
    require_ok ctl_new run107 --why || exit 1
    ctl_new=$RESULT_OUT
    NEXT_DISPATCH_MIRROR="$M107" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify" require_ok ctl_base bash "$BASE_ND" --top 60 --workers-dir "$WORK/s107/workers" --workers-from "$WORK/fleet5.json" --why || exit 1
    ctl_base=$RESULT_OUT
    norm107() { sed -e 's/, or batch it: --scope-batch FILE (docs\/handover\/chief-sections\/scope-helper.md)//' -e 's/ (a unique file name or Writes: specs\/\.\.\. also count)//' -e's/^\(# source mirror_age_min=\).*/\1/' -e '/^# resume=[0-9]*$/d'; }
    require_ok norm_base norm107 <<< "$ctl_base" || exit 1
    norm_base=$RESULT_OUT
    require_ok norm_new norm107 <<< "$ctl_new" || exit 1
    norm_new=$RESULT_OUT
    check "10774 B1.ctl: without the flag the listing is the base listing, the remedy suffix aside" "$norm_base" "$norm_new"
else
    echo "SKIP: 10774 B1.ctl: no origin/main ref to read the base script from"
fi
rm -f "$BASE_ND"
find "$M107" "$WORK/s107" "$B107" | LC_ALL=C sort > "$B107.before"
run107 --scope-batch "$B107/b6.jsonl" > /dev/null
find "$M107" "$WORK/s107" "$B107" | LC_ALL=C sort > "$B107.after"
check "10774 B6: the only new path is FILE" "$B107/b6.jsonl" "$(comm -13 "$B107.before" "$B107.after")"
printf 'keep\n' > "$B107/exists.jsonl"
run107 --scope-batch "$B107/exists.jsonl" > "$B107/b2.out"; b2rc=$?
check "10774 B2: an existing FILE exits 2" "2" "$b2rc"
check "10774 B2: and stays unchanged" "keep" "$(cat "$B107/exists.jsonl")"
check "10774 B2: and nothing was listed" "0" "$(grep -c . "$B107/b2.out")"
run107 --why-ticket "$KP-10701" --scope-batch "$B107/b3.jsonl" > /dev/null; b3rc=$?
check "10774 B3: --why-ticket with --scope-batch exits 2" "2" "$b3rc"
check "10774 B3: and writes no file" "no" "$([ -e "$B107/b3.jsonl" ] && echo yes || echo no)"
has "10774 B4: the no-scope row prints the remedy suffix" "$(run107 | grep -m1 '^NEEDS-CHIEF-NOTE ')" "to clear it add a Writes: line to the ticket (a unique file name or Writes: specs/... also count), or say no code, or batch it: --scope-batch FILE (docs/handover/chief-sections/scope-helper.md)"
for bs in 0 51 abc 007; do
    run107 --scope-batch "$B107/b5-$bs.jsonl" --batch-size "$bs" > /dev/null; b5rc=$?
    check "10774 B5: --batch-size $bs exits 2" "2" "$b5rc"
done
run107 --batch-size 5 > /dev/null; check "10774 B5: --batch-size without --scope-batch exits 2" "2" "$?"
check "10774 B5: and no refused run wrote a file" "0" "$(find "$B107" -name 'b5-*' | grep -c .)"

V69='[]'
nm69() {
    M="$WORK/s69-$1/HIMMEL"; mkdir -p "$M"
    if [ "$2" = ver ]; then printf 'v1.0.1\tfalse\t\n' > "$WORK/s69-$1/HIMMEL.versions.tsv"; V69='["v1.0.1"]'; else V69='[]'; fi
}
ip69() { mk "HIMMEL-$1" "${3:-In Progress}" Medium "${4:-[]}" "$V69" '[]' "t$1" "Edit ${2:-scripts/lib/f69-$1.sh} only."; }
td69() { mk "HIMMEL-$1" "To Do" Medium "${3:-[]}" "$V69" '[]' "t$1" "Edit ${2:-scripts/lib/f69-$1.sh} only."; }
cat > "$WORK/classify69" <<'EOF'
#!/usr/bin/env bash
[ -n "${CLASSIFY69_LOG:-}" ] && printf 'call %s\n' "$#" >> "$CLASSIFY69_LOG"
for k in "$@"; do
    [ -n "${CLASSIFY69_LOG:-}" ] && printf 'key %s\n' "$k" >> "$CLASSIFY69_LOG"
    case " ${BLOCK69:-} " in *" $k "*) printf '%s\tBLOCKED\tstub\n' "$k" ;; *) printf '%s\tLOCAL-NATIVE\tstub\n' "$k" ;; esac
done
EOF
chmod +x "$WORK/classify69"
export CLASSIFY69_LOG="$WORK/classify69.log" BLOCK69=""
r69() {
    local mir="$1"; shift
    NEXT_DISPATCH_MIRROR="$mir" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify69" bash "$SUT" --workers-from "$WORK/fleet5.json" "$@" 2>/dev/null
}
k69() { grep -v '^#' | cut -f1,2 | tr '\t' ':' | paste -sd, -; }
pri69() { printf '# chief\n\n## Live state\n\npriority: %s\n' "$2" > "$1"; }
: > "$MERGED_TSV"; printf '4310\tfix(x): [HIMMEL-71] open\tfix/himmel-71-o\n' > "$PRS_TSV"

nm69 p nover; ip69 6901; ip69 6902; ip69 6903; td69 6904; td69 6905; td69 6906; MP69="$M"
p1="$(r69 "$MP69" --no-classify --top 3)"
check "10769 T-P1: top 3 over 3 RESUME and 3 To Do lists 2 RESUME then a fresh row" "RESUME:HIMMEL-6901,RESUME:HIMMEL-6902,LOCAL?:HIMMEL-6904" "$(printf '%s\n' "$p1" | k69)"
has "10769 T-P1: and prints # resume=2" "$p1" "# resume=2"
p2="$(r69 "$MP69" --no-classify --top 6)"
check "10769 T-P2: top 6 lists every row, RESUME first" "RESUME:HIMMEL-6901,RESUME:HIMMEL-6902,RESUME:HIMMEL-6903,LOCAL?:HIMMEL-6904,LOCAL?:HIMMEL-6905,LOCAL?:HIMMEL-6906" "$(printf '%s\n' "$p2" | k69)"
has "10769 T-P2: and prints # resume=3" "$p2" "# resume=3"

nm69 m nover; ip69 6911; ip69 6912 scripts/lib/f69-6912.sh "IN CI"; ip69 6913; td69 6914; td69 6915; MM69="$M"
printf '4320\tfix(x): [HIMMEL-6912] merged\tfix/himmel-6912-m\n' > "$MERGED_TSV"
m1="$(r69 "$MM69" --no-classify --top 3)"
check "10769 T-M1: top 3 lists RESUME, MERGED-NOT-CLOSED, then a fresh row; the second RESUME row waits" "RESUME:HIMMEL-6911,MERGED-NOT-CLOSED:HIMMEL-6912,LOCAL?:HIMMEL-6914" "$(printf '%s\n' "$m1" | k69)"
has "10769 T-M1: # resume= counts the MERGED-NOT-CLOSED row" "$m1" "# resume=2"
: > "$MERGED_TSV"

nm69 o ver; ip69 7011; ip69 7012; ip69 7013 scripts/lib/f69-shared.sh; td69 7014 scripts/lib/f69-shared.sh; MO69="$M"
o2="$(r69 "$MO69" --no-classify --top 3)"
check "10769 T-O2: plain top 3 lists X, W and the fresh row" "RESUME:HIMMEL-7011,RESUME:HIMMEL-7012,LOCAL?:HIMMEL-7014" "$(printf '%s\n' "$o2" | k69)"
lacks "10769 T-O2: and no overlap note, the sharing RESUME row is not listed" "$o2" "# overlap"
o2b="$(r69 "$MO69" --no-classify --top 4)"
check "10769 T-O2: plain top 4 lists the backfilled RESUME row last" "RESUME:HIMMEL-7011,RESUME:HIMMEL-7012,LOCAL?:HIMMEL-7014,RESUME:HIMMEL-7013" "$(printf '%s\n' "$o2b" | k69)"
has "10769 T-O2: and the note is on the RESUME row, once" "$o2b" "# overlap HIMMEL-7013 scripts/lib/f69-shared.sh with listed HIMMEL-7014"
check "10769 T-O2: exactly one overlap note" "1" "$(printf '%s\n' "$o2b" | grep -c '^# overlap')"
DO69="$WORK/chief-o69.md"; pri69 "$DO69" "7011 7012 7013 7014"
o1="$(r69 "$MO69" --no-classify --top 3 --doc "$DO69" --priority-pool-only)"
check "10769 T-O1: pool top 3 lists X, W and the fresh row" "RESUME:HIMMEL-7011,RESUME:HIMMEL-7012,LOCAL?:HIMMEL-7014" "$(printf '%s\n' "$o1" | k69)"
lacks "10769 T-O1: and no overlap note" "$o1" "# overlap"
o1b="$(r69 "$MO69" --no-classify --top 4 --doc "$DO69" --priority-pool-only)"
check "10769 T-O1: pool top 4 backfills the RESUME row after the fresh row" "RESUME:HIMMEL-7011,RESUME:HIMMEL-7012,LOCAL?:HIMMEL-7014,RESUME:HIMMEL-7013" "$(printf '%s\n' "$o1b" | k69)"
has "10769 T-O1: and the note is on the RESUME row" "$o1b" "# overlap HIMMEL-7013 scripts/lib/f69-shared.sh with listed HIMMEL-7014"

nm69 q1 ver; ip69 6931; ip69 6932; ip69 6933; td69 6934; td69 6935; td69 6936; MQ1="$M"
DQ1="$WORK/chief-q1-69.md"; pri69 "$DQ1" "6931 6932 6933 6934 6935 6936"
q1="$(r69 "$MQ1" --no-classify --top 4 --doc "$DQ1" --priority-pool-only)"
check "10769 T-Q1: pool top 4 lists 2 RESUME then 2 fresh rows" "RESUME:HIMMEL-6931,RESUME:HIMMEL-6932,LOCAL?:HIMMEL-6934,LOCAL?:HIMMEL-6935" "$(printf '%s\n' "$q1" | k69)"
has "10769 T-Q1: # pool=4/4" "$q1" "# pool=4/4"
lacks "10769 T-Q1: the pool prints no # resume= line" "$q1" "# resume="

nm69 q2 ver; ip69 6941; ip69 6942; ip69 6943; td69 6944; MQ2="$M"
DQ2="$WORK/chief-q2-69.md"; pri69 "$DQ2" "6941 6942 6943 6944"
q2="$(r69 "$MQ2" --no-classify --top 4 --doc "$DQ2" --priority-pool-only)"
check "10769 T-Q2: R, R, F, then the skipped RESUME row" "RESUME:HIMMEL-6941,RESUME:HIMMEL-6942,LOCAL?:HIMMEL-6944,RESUME:HIMMEL-6943" "$(printf '%s\n' "$q2" | k69)"
has "10769 T-Q2: # pool=4/4" "$q2" "# pool=4/4"

nm69 q3 ver; ip69 6951; td69 6952; MQ3="$M"
DQ3="$WORK/chief-q3-69.md"; pri69 "$DQ3" "6951 6952"
check "10769 T-Q3: top 1 lists the RESUME row" "RESUME:HIMMEL-6951" "$(r69 "$MQ3" --no-classify --top 1 --doc "$DQ3" --priority-pool-only | k69)"

nm69 q4 ver; ip69 6961; ip69 6962; MQ4="$M"
DQ4="$WORK/chief-q4-69.md"; pri69 "$DQ4" "6961 6962"
q4="$(r69 "$MQ4" --no-classify --top 2 --doc "$DQ4" --priority-pool-only)"
check "10769 T-Q4: both RESUME rows" "RESUME:HIMMEL-6961,RESUME:HIMMEL-6962" "$(printf '%s\n' "$q4" | k69)"
has "10769 T-Q4: # pool=2/2" "$q4" "# pool=2/2"

nm69 q5 ver; ip69 6971; ip69 6972; td69 6973; td69 6974
ip69 6975 "" "In Progress" '["operator-directed"]'; ip69 6976 "" "In Progress" '["operator-directed"]'; td69 6977 "" '["operator-directed"]'; td69 6978 "" '["operator-directed"]'; MQ5="$M"
DQ5="$WORK/chief-q5-69.md"; pri69 "$DQ5" "6971 6972 6973 6974"
check "10769 T-Q5: tier 1 R, R, F, F; tier 2 starts with 2 slots: R, F" "RESUME:HIMMEL-6971,RESUME:HIMMEL-6972,LOCAL?:HIMMEL-6973,LOCAL?:HIMMEL-6974,RESUME:HIMMEL-6975,LOCAL?:HIMMEL-6977" "$(r69 "$MQ5" --no-classify --top 6 --doc "$DQ5" --priority-pool-only | k69)"

nm69 q6 ver; ip69 6981; ip69 6982; ip69 6983; ip69 6984; td69 6985; td69 6986; MQ6="$M"
DQ6="$WORK/chief-q6-69.md"; pri69 "$DQ6" "6981 6982 6983 6984"
check "10769 T-Q6: the tier-1 backfill precedes tier 4" "RESUME:HIMMEL-6981,RESUME:HIMMEL-6982,RESUME:HIMMEL-6983,RESUME:HIMMEL-6984" "$(r69 "$MQ6" --no-classify --top 4 --doc "$DQ6" --priority-pool-only | k69)"

nm69 b1 ver; ip69 6991; td69 6992; td69 6993; MB1="$M"
DB1="$WORK/chief-b1-69.md"; pri69 "$DB1" "6991 6992 6993"
BLOCK69="$KP-6992"
check "10769 T-B1: the BLOCKED row is dropped and the next fresh row takes the slot" "RESUME:HIMMEL-6991,LOCAL:HIMMEL-6993" "$(r69 "$MB1" --top 2 --doc "$DB1" --priority-pool-only | k69)"
nm69 b2 ver; ip69 7001; ip69 7002; td69 7003; MB2="$M"
DB2="$WORK/chief-b2-69.md"; pri69 "$DB2" "7001 7002 7003"
BLOCK69="$KP-7003"
b2="$(r69 "$MB2" --top 2 --doc "$DB2" --priority-pool-only)"
BLOCK69=""
check "10769 T-B2: BLOCKED fresh rows use up the slots: the backfill lists the second RESUME row" "RESUME:HIMMEL-7001,RESUME:HIMMEL-7002" "$(printf '%s\n' "$b2" | k69)"
has "10769 T-B2: # pool=2/2" "$b2" "# pool=2/2"

r1p="$(r69 "$MP69" --resume-only --top 3 | grep -v '^# source ')"
r1q="$(r69 "$MQ1" --resume-only --top 3 --doc "$DQ1" --priority-pool-only | grep -v '^# source ')"
gold69() {
    local v="$1" n="$2" k
    printf '# next-dispatchable: 3 To Do candidate(s), 3 collision-free, 3 RESUME (in work, no worker, no open PR)\n'
    for k in $n $((n + 1)) $((n + 2)); do printf 'RESUME\tHIMMEL-%s\tMedium\t%s\tt%s\tfiles=scripts/lib/f69-%s.sh\tstatus=In Progress\tlast=-\n' "$k" "$v" "$k" "$k"; done
    for k in $n $((n + 1)) $((n + 2)); do printf '# warn: HIMMEL-%s names scripts/lib/f69-%s.sh (not in the repo: a new file, or the collision check is blind)\n' "$k" "$k"; done
}
GOLD_R1P="$(gold69 - 6901)"
GOLD_R1Q="$(gold69 v1.0.1 6931)"
check "10769 T-R1: plain --resume-only is byte-identical to the base" "$GOLD_R1P" "$r1p"
check "10769 T-R1: pool --resume-only is byte-identical to the base" "$GOLD_R1Q" "$r1q"

nm69 s ver; ip69 7021; ip69 7022; ip69 7023; ip69 7024 scripts/lib/f69-s.sh; td69 7025 scripts/lib/f69-s.sh; td69 7026 scripts/lib/f69-s.sh; MS69="$M"
DS69="$WORK/chief-s69.md"; pri69 "$DS69" "7021 7022 7023 7024 7025 7026"
for s69 in plain pool; do
    if [ "$s69" = plain ]; then s69args=(--no-classify --top 6); else s69args=(--no-classify --top 6 --doc "$DS69" --priority-pool-only); fi
    ss="$(HIMMEL_FLAG_STACKED_SERIES=1 r69 "$MS69" ${s69args[@]+"${s69args[@]}"})"
    check "10769 T-S($s69): 6 rows, none a SERIES row" "6:0" "$(printf '%s\n' "$ss" | grep -vc '^#'):$(printf '%s\n' "$ss" | grep -c '^SERIES')"
    check "10769 T-S($s69): the fresh rows come before the held-back RESUME row" "HIMMEL-7021,HIMMEL-7022,HIMMEL-7023,HIMMEL-7025,HIMMEL-7026,HIMMEL-7024" "$(printf '%s\n' "$ss" | grep -v '^#' | cut -f2 | paste -sd, -)"
done

cl69() {
    : > "$CLASSIFY69_LOG"; r69 "$1" --top "$2" > "$WORK/cl69.out"
    printf '%s %s\n' "$(grep -c '^call ' "$CLASSIFY69_LOG")" "$(grep -c '^key ' "$CLASSIFY69_LOG")"
}
nm69 c1 nover; for n in 7031 7032 7033; do ip69 $n; done; for n in 7041 7042 7043 7044 7045 7046 7047 7048 7049 7050; do td69 $n; done; MC1="$M"
c1="$(cl69 "$MC1" 4)"; c1keys="${c1#* }"
[ "$c1keys" -le 4 ] && pass "10769 T-C1: top 4 over 3 RESUME and 10 To Do classifies at most 4 keys ($c1)" || fail "10769 T-C1: classified $c1 (calls keys), want at most 4 keys"
nm69 c3 nover; for n in 7051 7052 7053 7054 7055 7056; do ip69 $n; done; for n in 7061 7062 7063 7064 7065 7066 7067 7068 7069 7070; do td69 $n; done; MC3="$M"
c3="$(cl69 "$MC3" 4)"
check "10769 T-C3: RESUME rows fill --top and the prefetch still runs: 2 calls, 4 keys" "2 4" "$c3"
check "10769 T-C3: and the listing ends in 2 fresh rows" "RESUME:HIMMEL-7051,RESUME:HIMMEL-7052,LOCAL:HIMMEL-7061,LOCAL:HIMMEL-7062" "$(k69 < "$WORK/cl69.out")"
nm69 c2 nover; for n in 7071 7072 7073; do ip69 $n; done; for n in 7081 7082 7083 7084 7085 7086; do td69 $n; done; MC2="$M"
BLOCK69="$KP-7081 $KP-7082 $KP-7083 $KP-7084"
c2="$(cl69 "$MC2" 4)"
check "10769 T-C2: 4 BLOCKED fresh rows: 2 RESUME and the 2 unblocked fresh rows" "RESUME:HIMMEL-7071,RESUME:HIMMEL-7072,LOCAL:HIMMEL-7085,LOCAL:HIMMEL-7086" "$(k69 < "$WORK/cl69.out")"
check "10769 T-C2: the classify call count is pinned" "3 6" "$c2"
BLOCK69=""
M="$fixture_mirror"

nm91() {
    M="$WORK/s91391-$1/HIMMEL"; mkdir -p "$M"
    printf 'v1.1.3\tfalse\t\nv1.1.4\tfalse\t\n' > "$WORK/s91391-$1/HIMMEL.versions.tsv"
}
mk91() {
    mk "HIMMEL-$1" "$2" "$3" "$4" "[\"$5\"]" '[]' "t$1" "Edit scripts/lib/f91-$1.sh only."
}
k91() { awk -F'\t' 'NF>1 {print $1 ":" $2}' | paste -sd, -; }
proof91() {
    local key
    for key in "$@"; do mk91 "$key" "In Progress" Medium '[]' v1.1.3; p_part "HIMMEL-$key" "$key" owed proof; done
}
run91p() { p_run --workers-from "$WORK/fleet5.json" "$@"; }

nm91 r1; mk91 9101 "To Do" High '[]' v1.1.3; mk91 9102 "To Do" Medium '[]' v1.1.4
D91="$WORK/chief-r1-91.md"; pri69 "$D91" "9102"
check "11391 R1: a High v1.1.3 row outranks a Medium v1.1.4 priority-line row at --top 1" "LOCAL?:$KP-9101" "$(r69 "$M" --no-classify --top 1 --doc "$D91" | k91)"

p_reset; nm91 r2; proof91 9201 9202 9203
for key in 9204 9205 9206; do mk91 "$key" "To Do" High '[]' v1.1.3; done
run91p --top 3
check "11391 R2: proof rows take no build slot" "LOCAL?:$KP-9204,LOCAL?:$KP-9205,LOCAL?:$KP-9206,RESUME:$KP-9201,RESUME:$KP-9202" "$(printf '%s\n' "$P_OUT" | k91)"
has "11391 R2: the proof line names the budget and the cut" "$P_OUT" "# proof=2/2,cut=1"

run91p --top 3 --priority-pool-only
check "11391 R3: the pool gives proof rows no build slot" "LOCAL?:$KP-9204,LOCAL?:$KP-9205,LOCAL?:$KP-9206,RESUME:$KP-9201,RESUME:$KP-9202" "$(printf '%s\n' "$P_OUT" | k91)"
has "11391 R3: the proof line" "$P_OUT" "# proof=2/2,cut=1"
has "11391 R3: # pool= counts build rows" "$P_OUT" "# pool=3/3"

run91p --top 3 --resume-only
check "11391 R7: --resume-only keeps one uncapped list in rank order" "RESUME:$KP-9201,RESUME:$KP-9202,RESUME:$KP-9203" "$(printf '%s\n' "$P_OUT" | k91)"
lacks "11391 R7: and prints no proof line" "$P_OUT" "# proof="

run91p --top 3 --why --dispositions
has "11391 R9: --why names the cut proof row" "$P_OUT" "# proof-cut $KP-9203 past the proof budget 2"
has "11391 R9: --dispositions calls it proof-cut" "$P_OUT" "# disposition $KP-9203 proof-cut past the proof budget 2"

nm91 r4; mk91 9401 "To Do" Medium '["operator-directed"]' v1.1.3; mk91 9402 "To Do" High '[]' v1.1.3
check "11391 R4: the pool lists a tier-4 High before a tier-2 Medium" "LOCAL?:$KP-9402" "$(r69 "$M" --no-classify --top 1 --priority-pool-only | k91)"

nm91 r5; mk91 9501 "In Progress" Medium '["operator-directed"]' v1.1.3; mk91 9502 "To Do" Medium '["operator-directed"]' v1.1.3; mk91 9503 "To Do" High '[]' v1.1.3
check "11391 R5: tier 2's build RESUME row keeps its lead, the High fresh row goes before the Medium one" "RESUME:$KP-9501,LOCAL?:$KP-9503,LOCAL?:$KP-9502" "$(r69 "$M" --no-classify --top 3 --priority-pool-only | k91)"

p_reset; nm91 r6; proof91 9601
run91p --top 1 --priority-pool-only
check "11391 R6: a lone proof row lists" "RESUME:$KP-9601" "$(printf '%s\n' "$P_OUT" | k91)"
has "11391 R6: under the proof budget" "$P_OUT" "# proof=1/2"
has "11391 R6: and no build slot is used" "$P_OUT" "# pool=0/1,LOW"
lacks "11391 R6: a pool that printed a proof row is not empty" "$P_OUT" "POOL-EMPTY"

p_reset; nm91 r8; mk91 9801 "In Progress" Medium '[]' v1.1.3; p_part $KP-9801 9801 owed proof
pv="$(p_validation $KP-9801)"; p_step $KP-9801 "$pv" worker 'Fix scripts/lib/next.sh'; p_owed close --id "$pv" --key KEEP >/dev/null
run91p --top 2 --doc "$P/bucket/chief.md"
has "11391 R8: a proof replaced by a worker step is a build RESUME row" "$(printf '%s\n' "$P_OUT" | grep "^RESUME	$KP-9801")" "files=scripts/lib/next.sh"
lacks "11391 R8: and no proof line counts it" "$P_OUT" "# proof="

p_reset; nm91 r10; proof91 9001 9002 9003 9004
run91p --top 4
check "11391 R10: every proof row lists" "RESUME:$KP-9001,RESUME:$KP-9002,RESUME:$KP-9003,RESUME:$KP-9004" "$(printf '%s\n' "$P_OUT" | k91)"
has "11391 R10: the empty build slots go to the proofs" "$P_OUT" "# proof=4/6"

row91() { printf '%s\tHIMMEL-%s\tMedium\t%s\tt%s\tfiles=scripts/lib/f69-%s.sh' "$1" "$2" "$3" "$2" "$2"; [ "$1" != RESUME ] || printf '\tstatus=In Progress\tlast=-'; printf '\n'; }
warn91() { local key; for key in "$@"; do printf '# warn: HIMMEL-%s names scripts/lib/f69-%s.sh (not in the repo: a new file, or the collision check is blind)\n' "$key" "$key"; done; }
head91="$(printf '%s\n' '# WARN CORE-CHECK-BATCH-FALLBACK exit' '# next-dispatchable: 3 To Do candidate(s), 3 collision-free, 3 RESUME (in work, no worker, no open PR)')"
gold91_plain="$(printf '%s\n' "$head91"; row91 RESUME 6901 -; row91 RESUME 6902 -; row91 'LOCAL?' 6904 -; printf '# resume=2\n'; warn91 6901 6902 6904)"
gold91_pool="$(printf '%s\n' "$head91"; row91 RESUME 6931 v1.0.1; row91 RESUME 6932 v1.0.1; row91 'LOCAL?' 6934 v1.0.1; row91 'LOCAL?' 6935 v1.0.1; printf '# pool=4/4\n'; warn91 6931 6932 6934 6935; printf '# dropped from v1.0.1: 1 of 3 To Do (below 1)\n')"
check "11391 R11: one band and no proof row: the plain output is the base output" "$gold91_plain" "$(r69 "$MP69" --no-classify --top 3 | grep -v '^# source ')"
check "11391 R12: one band and no proof row: the pool output is the base output" "$gold91_pool" "$(r69 "$MQ1" --no-classify --top 4 --doc "$DQ1" --priority-pool-only | grep -v '^# source ')"

M="$P/mirror"; p_reset; p_mk $KP-11009; p_part $KP-11009 7003 owed proof; p_list
has "11391 R13: a partial-merge proof row is a RESUME row" "$P_OUT" "RESUME	$KP-11009"
has "11391 R13: counted by the proof line" "$P_OUT" "# proof=1/150"
has "11391 R13: dispositioned as listed" "$P_OUT" "# disposition $KP-11009 listed RESUME"
lacks "11391 R13: and not dropped" "$P_OUT" "# drop $KP-11009 "
M="$fixture_mirror"

W69="$HERE/../../../docs/handover/chief-sections/waiter.md"
for n in '> <file> 2>&1; echo "rc=$?"' 'rounded up' 'enforcement.md'; do
    grep -qF -- "$n" "$W69" && pass "10769 T-D1: waiter.md holds $n" || fail "10769 T-D1: waiter.md lacks $n"
done

SG="$WORK/git10944"; mkdir -p "$SG/scripts/handover/chief-kit" "$SG/scripts/a" "$SG/scripts/b"
for f in handover/chief-kit/zz-arm-worker.sh handover/chief-kit/tick.sh a/dup.sh b/dup.sh a/dup.c b/dup.c; do : > "$SG/scripts/$f"; done
git -C "$SG" init -q -b main && git -C "$SG" add -A && git -C "$SG" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q -m "init" \
    || fail "10944: could not build the fixture tree"
M44="$WORK/m10944/HIMMEL"; mkdir -p "$M44"
printf 'v1.0.1\tfalse\t\n' > "$WORK/m10944/HIMMEL.versions.tsv"
M="$M44"
t44() { mk "$KP-$1" "To Do" Medium '[]' '["v1.0.1"]' '[]' "scope row $1" "$2"; }
t44 4401 "The arm path is wrong in zz-arm-worker.sh."
t44 4402 "The arm path is wrong in dup.sh."
t44 4403 "The arm path is wrong in zz-nowhere.sh."
t44 4404 "The arm path is wrong in ick.sh."
t44 4405 "The arm path is wrong in chief-kit/tick.sh."
t44 4406 "To see it, run bash tick.sh"
t44 4407 "Follow-up of X Writes: specs/audits/x.md"
t44 4408 "Follow-up of X files: specs/audits/x.md"
t44 4409 "Files: specs/audits/x.md"
t44 4410 "Writes: specs/audits/x.md"
t44 4411 "Background is in specs/audits/x.md for the reader."
t44 4412 "Follow-up of X Writes: none (no code)"
t44 4413 "The reader holds this ticket."
t44 4414 "The reader holds this ticket too."
printf '\n## Comments\n\n### chief — 2026-11-27T10:00\n\nreadiness: ruled Writes: scripts/lib/a.sh\n' >> "$M44/$KP-4413.md"
printf '\n## Comments\n\n### chief — 2026-11-27T11:00\n\nreadiness: ruled Writes: specs/audits/x.md\n' >> "$M44/$KP-4414.md"
t44 4417 "Writes: specs/audits/x.md and dup.sh"
t44 4418 "The reader holds this ticket as well."
t44 4419 "The error names tick.sh.123456789 only."
printf '\n## Comments\n\n### chief — 2026-11-27T12:00\n\nreadiness: ruled Writes: specs/audits/x.md and dup.sh\n' >> "$M44/$KP-4418.md"
t44 4420 "Writes: specs/audits/x.md and new-worker.sh"
t44 4421 $'Writes: specs/audits/x.md\n\nWrites: dup.sh'
t44 4422 "The reader holds this ticket too, as well."
printf '\n## Comments\n\n### chief — 2026-11-27T13:00\n\nreadiness: ruled Writes: specs/audits/x.md\nWrites: dup.sh\n' >> "$M44/$KP-4422.md"
t44 4423 "Writes: specs/audits/x.md, e.g. the v1.1.3 audit"
t44 4424 "Writes: specs/audits/x.md and new-tool.go"
t44 4425 "Writes: specs/audits/x.md and dup.c"
t44 4426 "Fix scripts/lib/a.sh; the audit Writes: specs/audits/x.md"
t44 4427 "The reader holds this ticket also."
printf '\n## Comments\n\n### chief — 2026-11-27T14:00\n\nreadiness: after scripts/hooks/ lands Writes: specs/audits/x.md\n' >> "$M44/$KP-4427.md"
t44 4428 "Follow-up of X writes: specs/audits/x.md"
t44 4429 "Background is in specs/audits/x.md. Writes: the reader"
M="$fixture_mirror"
s44() { NEXT_DISPATCH_GIT_DIR="${GD44:-$SG}" NEXT_DISPATCH_MIRROR="$M44" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify" bash "$SUT" "$@" 2>/dev/null; }
l44="$(s44 --top 100)"
w44() { s44 --why-ticket "$KP-$1"; }
row44() { printf '%s\n' "$l44" | grep -F "	$KP-$1	"; }
note44() { printf '%s\n' "$2" | grep -F "NEEDS-CHIEF-NOTE $KP-$1: no readable scope"; }
CK44=scripts/handover/chief-kit
has "10944 N1: a basename present once on main is the ticket's file" "$(row44 4401)" "files=$CK44/zz-arm-worker.sh"
has "10944 N1.ctl: a basename present twice stays held" "$(note44 4402 "$l44")" "$KP-4402"
has "10944 N1.none: a basename present nowhere stays held" "$(note44 4403 "$l44")" "$KP-4403"
has "10944 N1.bnd: a suffix off a / boundary stays held" "$(note44 4404 "$l44")" "$KP-4404"
has "10944 N1.sub: a partial path resolves to the full path" "$(row44 4405)" "files=$CK44/tick.sh"
has "10944 N5: a basename the text only runs is a read, not a write" "$(w44 4406)" "# scope $KP-4406 description: - reads=$CK44/tick.sh"
l44bad="$(GD44="$WORK/no-such-git-dir" s44 --top 100)"
check "10944 N6: a failing git prints one warn line" "1" "$(printf '%s\n' "$l44bad" | grep -cF '# warn: path-suffix resolution off (git ls-tree failed)')"
has "10944 N6: and the basename ticket stays held" "$(note44 4401 "$l44bad")" "$KP-4401"
has "10944 N2: a mid-line Writes: naming a specs/ path is a state-repo write" "$(w44 4407)" "# scope $KP-4407 Writes: line (state repo): - reads=-"
has "10944 N2.ctl: a mid-line lowercase files: is no marker" "$(note44 4408 "$l44")" "$KP-4408"
has "10944 N2.files: a Files: line with only a specs/ path stays held" "$(note44 4409 "$l44")" "$KP-4409"
has "10944 N3: a Writes: line naming a specs/ path is a state-repo write" "$(w44 4410)" "# scope $KP-4410 Writes: line (state repo): - reads=-"
has "10944 N3.ctl: a specs/ path in prose only stays held" "$(note44 4411 "$l44")" "$KP-4411"
has "10944 N4: a mid-line Writes: none (no code) is the ticket's own statement" "$(w44 4412)" "# scope $KP-4412 Writes: line: - reads=-"
has "10944 N8: a one-line readiness: ruled Writes: reads" "$(w44 4413)" "# scope $KP-4413 readiness comment 2026-11-27T10:00: scripts/lib/a.sh reads=-"
has "10944 N8.state: a readiness comment's specs/ path is a no-write scope" "$(w44 4414)" "# scope $KP-4414 readiness comment 2026-11-27T11:00: - reads=-"
for n in 4401 4407 4410 4412 4413 4414; do
    lacks "10944 N7: --why-ticket $KP-$n raises no no-scope gate" "$(w44 $n)" " no-scope:"
    has "10944 N7: the listing lists $KP-$n" "$(row44 $n)" "$KP-$n"
done
has "10944 N11: an ambiguous name beside a specs/ path stays held" "$(note44 4417 "$l44")" "$KP-4417"
has "10944 N11.rd: and so does a readiness comment naming the same" "$(note44 4418 "$l44")" "$KP-4418"
has "10944 N12: a longer extension is not cut back to a shorter file name" "$(note44 4419 "$l44")" "$KP-4419"
has "10944 N11.new: a not-yet-existing file beside a specs/ path stays held" "$(note44 4420 "$l44")" "$KP-4420"
has "10944 N11.split: an unresolved name on a second Writes: line stays held" "$(note44 4421 "$l44")" "$KP-4421"
has "10944 N11.rd2: and so does one on a second readiness line" "$(note44 4422 "$l44")" "$KP-4422"
has "10944 N11.ext: a name of any extension beside a specs/ path stays held" "$(note44 4424 "$l44")" "$KP-4424"
has "10944 N11.amb: an ambiguous one-letter-extension name stays held" "$(note44 4425 "$l44")" "$KP-4425"
has "10944 N13: a repo path before a mid-line Writes: keeps the ticket on that path" "$(w44 4426)" "# scope $KP-4426 description: scripts/lib/a.sh reads=-"
has "10944 N13.rd: and a readiness line naming one before the marker is no state-repo write" "$(note44 4427 "$l44")" "$KP-4427"
has "10944 N2.low: a mid-line lowercase writes: is no marker" "$(note44 4428 "$l44")" "$KP-4428"
has "10944 N3.mid: a specs/ path in prose before a marker stays held" "$(note44 4429 "$l44")" "$KP-4429"
has "10944 N11.ctl: prose dots on a specs/ line leave it a state-repo write" "$(w44 4423)" "# scope $KP-4423 Writes: line (state repo): - reads=-"
has "10944 N11.git: with git failing, a name beside a specs/ path still holds" "$(note44 4417 "$l44bad")" "$KP-4417"
B44="$WORK/b10944"
mkdir -p "$B44" "$WORK/st10944/workers"
mkfleet "$B44/fleet.json"
M="$M44"
mk "$KP-4415" "In Progress" Medium '[]' '["v1.0.1"]' '[]' "remainder names a basename" "Writes: scripts/lib/rem44.sh"
mk "$KP-4416" "In Progress" Medium '[]' '["v1.0.1"]' '[]' "owed step names a basename" "Writes: scripts/lib/owed44.sh"
M="$fixture_mirror"
printf 'Slice one.\n\nRemaining: compare the numbers with zz-arm-worker.sh\n' > "$PR_BODY_DIR/5944"
printf '{"ts":"t","event":"merge","key":"%s","pr":"5944","contract":"no","result":"noop"}\n' "$KP-4415" > "$WORK/st10944/status-events.jsonl"
v44="$(bash "$HERE/owe.sh" add --bucket "$B44" --chief fixture --kind proof --key "$KP-4416" --text validate --metadata '{"actor":"chief","action":"validate-proof"}')" \
    && bash "$HERE/owe.sh" add --bucket "$B44" --chief fixture --kind step --key "$KP-4416" --text 'Fix what zz-arm-worker.sh reports' --metadata "{\"actor\":\"worker\",\"action\":\"next-step\",\"source_id\":\"$v44\",\"capability\":\"code worker\",\"due\":\"2026-11-20\",\"wake\":\"worker free\"}" >/dev/null \
    && bash "$HERE/owe.sh" close --bucket "$B44" --id "$v44" --key KEEP >/dev/null \
    || fail "10944: could not seed the owed next step"
r44="$(s44 --why --top 100 --workers-dir "$WORK/st10944/workers" --workers-from "$B44/fleet.json")"
has "10944 N9: a basename in a merged PR's Remaining: text does not replace the ticket's scope" "$(printf '%s\n' "$r44" | grep -F "# scope $KP-4415 ")" "Writes: line: scripts/lib/rem44.sh"
has "10944 N10: a basename in an owed next step is not read as its file" "$(note44 4416 "$r44")" "$KP-4416"

S43="$WORK/git11430"; mkdir -p "$S43/scripts/lib" "$S43/scripts/ci"
for f in lib/c2-cited.sh lib/c4-cited.sh lib/k1.sh lib/j1-b.sh ci/ci-trust-paths.txt; do : > "$S43/scripts/$f"; done
git -C "$S43" init -q -b main && git -C "$S43" add -A && git -C "$S43" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q -m "init" \
    || fail "11430: could not build the fixture tree"
M43="$WORK/m11430/HIMMEL"; mkdir -p "$M43"
printf 'v1.0.1\tfalse\t\n' > "$WORK/m11430/HIMMEL.versions.tsv"
M="$M43"
t43() { mk "$KP-$1" "To Do" Medium '[]' '["v1.0.1"]' '[]' "scope row $1" "$2"; }
t43 4301 $'Edit scripts/lib/c1-own.sh.\nFollow-up of HIMMEL-1 (PR 5 carries scripts/lib/c1-cited.sh).'
t43 4302 $'Edit scripts/lib/c2-own.sh.\nFollow-up of HIMMEL-1 (PR 5 carries c2-cited.sh).'
t43 4303 'Files: scripts/lib/c3-own.sh; scripts/lib/c3-cited.sh reads the marker (no change expected there).'
t43 4304 $'Files: gen-briefs and its suite; c4-cited.sh reads the marker (no change expected there).\nThe field that writes the marker c4-cited.sh reads.'
t43 4305 'Edit scripts/lib/c5-own.sh. Trust path: scripts/lib/c5-own.sh is in scripts/ci/ci-trust-paths.txt, so this needs a trust judge.'
t43 4306 'Edit scripts/lib/c6-own.sh. It is in ci-trust-paths.txt, so this needs a trust judge.'
t43 4307 'Follow-up of HIMMEL-1 (PR 5 carries scripts/lib/c7.sh).'
t43 4308 'Follow-up of HIMMEL-1, which was chief-run (PR 5 carries scripts/lib/c7b.sh).'
t43 4309 $'Files: scripts/lib/c8-cited.sh (no change expected).\nEdit scripts/lib/c8-prose.sh.'
t43 4310 $'Files: scripts/lib/c8b-a.sh\nWrites: scripts/lib/c8b-b.sh (no change expected)'
t43 4311 $'Writes: specs/designs/x.md (a follow-up of HIMMEL-1).\nEdit scripts/lib/c8c.sh.'
t43 4312 $'Make k1.sh install it.\n1. scripts/lib/k1.sh: install the exporter.\n- run k1.sh install'
t43 4313 'Design-only ticket, no code. Writes: the state repo bucket specs/designs/x.md only. Read-only inputs: scripts/lib/j1-a.sh (read through gh; never clone), j1-b.sh. Suites: none.'
t43 4314 'Design-only ticket, no code. Writes: the state repo bucket specs/designs/HIMMEL-<this>-x.md only. Read-only inputs: scripts/lib/j1-a.sh (read through gh; never clone), j1-b.sh. Suites: none.'
t43 4315 'Writes: scripts/lib/j2-own.sh. Read-only inputs: scripts/lib/j2-in.sh.'
t43 4316 'Follow-up of HIMMEL-1: fix scripts/lib/c1c.sh.'
t43 4317 'scripts/lib/c3c.sh: no change to the API; refactor the parser in scripts/lib/c3c.sh.'
t43 4318 'Follow-up of HIMMEL-1 (PR 5 carries scripts/lib/c9-old.sh) Files: scripts/lib/c9-own.sh'
t43 4319 $'Edit scripts/lib/c10-own.sh.\nFollow-up to HIMMEL-1 (PR 5 carries scripts/lib/c10.sh). It still fails on a joined line.'
t43 4320 $'Read-only inputs:\n- scripts/lib/c11.sh'
t43 4321 'Writes: scripts/lib/jc.sh. Suites: scripts/lib/test-jc.sh.'
t43 4322 'Run scripts/lib/g3-core.sh twice; scripts/lib/g3-other.sh needs no change.'
t43 4323 $'- scripts/lib/k3.sh:12 -- the registry\n- run scripts/lib/k3.sh'
t43 4325 'scripts/lib/c13.sh specifies the "aborted - no changes made" check and repeats it.'
t43 4326 'Follow-up of HIMMEL-1 (the finding is at scripts/lib/c14.sh).'
t43 4327 'Follow-up of HIMMEL-1 (the code is at scripts/lib/c14b.sh:42).'
t43 4324 'Writes: scripts/lib/c12-a.sh scripts/lib/c12-b.sh Follow-up of HIMMEL-11798 (PR 6371). Trust path: needs a trust-reviewed GO.'
M="$fixture_mirror"
s43() { NEXT_DISPATCH_GIT_DIR="$S43" NEXT_DISPATCH_MAIN_REF=main NEXT_DISPATCH_MIRROR="$M43" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify" bash "$SUT" "$@" 2>/dev/null; }
w43() { s43 --why-ticket "$KP-$1"; }
sc43() { w43 "$1" | grep -F "# scope $KP-$1 "; }
has "11430 C1: a path a follow-up line only cites is no write" "$(sc43 4301)" "# scope $KP-4301 description: scripts/lib/c1-own.sh reads=-"
has "11430 C2: a bare name a follow-up line only cites is no write" "$(sc43 4302)" "# scope $KP-4302 description: scripts/lib/c2-own.sh reads=-"
has "11430 C3: a Files: value's no-change clause is no write" "$(sc43 4303)" "# scope $KP-4303 Files: line: scripts/lib/c3-own.sh reads=-"
has "11430 C4: a Files: line that only cites leaves the ticket no-scope" "$(w43 4304)" "GATE $KP-4304 no-scope:"
has "11430 C5: a path named as a trust-list reason is no write" "$(sc43 4305)" "# scope $KP-4305 description: scripts/lib/c5-own.sh reads=-"
has "11430 C6: a trust-list file by bare name is no write" "$(sc43 4306)" "# scope $KP-4306 description: scripts/lib/c6-own.sh reads=-"
has "11430 C7: a ticket that only cites prior work is no-scope" "$(w43 4307)" "GATE $KP-4307 no-scope:"
has "11430 C7b: a no-write phrase inside the cite does not make it a no-write ticket" "$(w43 4308)" "GATE $KP-4308 no-scope:"
has "11430 C8: a wholly cited Files: line never falls through to a prose path" "$(w43 4309)" "GATE $KP-4309 no-scope:"
lacks "11430 C8: and no prose path is its file" "$(sc43 4309)" "c8-prose.sh"
has "11430 C8b: one wholly cited marker line voids no other marker line" "$(sc43 4310)" "# scope $KP-4310 Files: line: scripts/lib/c8b-a.sh reads=-"
has "11430 C8c: a state-repo verdict lost inside a cite leaves it no-scope" "$(w43 4311)" "GATE $KP-4311 no-scope:"
lacks "11430 C8c: and no prose path is its file" "$(sc43 4311)" "c8c.sh"
has "11430 K1: a file a step is headed by is a write, so a later run line does not make it a read" "$(sc43 4312)" "# scope $KP-4312 description: scripts/lib/k1.sh reads=-"
has "11430 K3: a list item that points at path:line is no headed step, so a run line keeps the path a read" "$(sc43 4323)" "# scope $KP-4323 description: - reads=scripts/lib/k3.sh"
has "11430 C13: a quoted 'no changes made' is no no-change remark, so the file named beside it stays held" "$(sc43 4325)" "# scope $KP-4325 description: scripts/lib/c13.sh reads=-"
has "11430 C14: a prior-work clause that names a finding stays a write" "$(sc43 4326)" "# scope $KP-4326 description: scripts/lib/c14.sh reads=-"
has "11430 C14b: a prior-work clause that points at path:line stays a write" "$(sc43 4327)" "# scope $KP-4327 description: scripts/lib/c14b.sh reads=-"
has "11430 C12: a follow-up cue after the paths of a Writes: value cites only what follows it" "$(sc43 4324)" "# scope $KP-4324 Writes: line: scripts/lib/c12-a.sh,scripts/lib/c12-b.sh reads=-"
has "11430 J1: a joined Writes: line takes no read-only input as a write" "$(sc43 4313)" "# scope $KP-4313 Writes: line (state repo): - reads=-"
has "11430 J1b: and a state-repo value with a name in it is a no-write Writes: line" "$(sc43 4314)" "# scope $KP-4314 Writes: line: - reads=-"
has "11430 J2: a read-only clause after a Writes: path is no write" "$(sc43 4315)" "# scope $KP-4315 Writes: line: scripts/lib/j2-own.sh reads=-"
has "11430 C1.ctl: an edit word beside the cue keeps the file" "$(sc43 4316)" "# scope $KP-4316 description: scripts/lib/c1c.sh reads=-"
has "11430 C3.ctl: a no-change remark does not drop a file the next clause edits" "$(sc43 4317)" "# scope $KP-4317 description: scripts/lib/c3c.sh reads=-"
has "11430 C9: a Files: marker after a follow-up cue keeps its value" "$(sc43 4318)" "# scope $KP-4318 Files: line: scripts/lib/c9-own.sh reads=-"
has "11430 C10: an edit word in the clause after the cue keeps the cited file" "$(sc43 4319)" "# scope $KP-4319 description: scripts/lib/c10-own.sh,scripts/lib/c10.sh reads=-"
has "11430 C11: a label alone on its line cites nothing on the next line" "$(sc43 4320)" "# scope $KP-4320 description: scripts/lib/c11.sh reads=-"
has "11430 J1.ctl: a Suites: path after a Writes: path stays a write" "$(sc43 4321)" "# scope $KP-4321 Writes: line: scripts/lib/jc.sh,scripts/lib/test-jc.sh reads=-"
g43() { : > "$CG/calls.log"; NEXT_DISPATCH_JIRA_CLI="$WORK/cg-stub/index.js" HIMMEL_CORE_CHECK_BATCH=off s43 --why-ticket "$KP-$1" >/dev/null; grep -F 'release core-check --paths' "$CG/calls.log"; }
g1="$(g43 4301)"
has "11430 G1: the core gate still gets the cited path" "$g1" "scripts/lib/c1-cited.sh"
has "11430 G1: and the file the ticket edits" "$g1" "scripts/lib/c1-own.sh"
has "11430 G2: a ticket that only cites still sends its cited path to the core gate" "$(g43 4307)" "scripts/lib/c7.sh"
has "11430 G3: a path a blanked clause turned into a read still reaches the core gate" "$(g43 4322)" "scripts/lib/g3-core.sh"

HO="$WORK/ho"; mkdir -p "$HO/workers" "$HO/mirror/HIMMEL"
HOM="$HO/mirror/HIMMEL"
holder_of() {
    awk -v h="$2" '{ print } /^parent: /{ print "holder: \"" h "\"" }' "$M/$1.md" > "$M/$1.md.tmp" && mv "$M/$1.md.tmp" "$M/$1.md"
}
M_SAVE="$M"; M="$HOM"
printf 'v1.0.1\tfalse\t\n' > "$HO/mirror/HIMMEL.versions.tsv"
mk HIMMEL-9801 "To Do" Medium '[]' '["v1.0.1"]' '[]' "to do held by another" "Edit scripts/lib/ho1.sh."
mk HIMMEL-9802 "To Do" Medium '[]' '["v1.0.1"]' '[]' "to do held by the fleet" "Edit scripts/lib/ho2.sh."
mk HIMMEL-9803 "To Do" Medium '[]' '["v1.0.1"]' '[]' "to do with no holder line" "Edit scripts/lib/ho3.sh."
mk HIMMEL-9804 "In Progress" Medium '[]' '["v1.0.1"]' '[]' "in work held by another" "Edit scripts/lib/ho4.sh."
mk HIMMEL-9805 "In Progress" Medium '[]' '["v1.0.1"]' '[]' "in work held by the fleet" "Edit scripts/lib/ho5.sh."
mk HIMMEL-9806 "To Do" Medium '[]' '["v1.0.1"]' '[]' "wrapped, held by another" "Edit scripts/lib/ho6.sh."
mk HIMMEL-9807 "To Do" Medium '[]' '["v1.0.1"]' '[]' "wrapped, held by the fleet" "Edit scripts/lib/ho7.sh."
mk HIMMEL-9808 "In Progress" Medium '[]' '["v1.0.1"]' '[]' "partial merge, held by another" "Edit scripts/lib/ho8.sh."
mk HIMMEL-9809 "In Progress" Medium '[]' '["v1.0.1"]' '[]' "partial merge, held by the fleet" "Edit scripts/lib/ho9.sh."
holder_of HIMMEL-9801 other; holder_of HIMMEL-9802 fleet
holder_of HIMMEL-9804 other; holder_of HIMMEL-9805 fleet
holder_of HIMMEL-9806 other; holder_of HIMMEL-9807 fleet
holder_of HIMMEL-9808 other; holder_of HIMMEL-9809 fleet
M="$M_SAVE"
printf '{"key":"HIMMEL-9806","state":"wrapped","resume_brief":"/x/HIMMEL-9806-RESUME.md"}\n' > "$HO/workers/HIMMEL-9806.json"
printf '{"key":"HIMMEL-9807","state":"wrapped","resume_brief":"/x/HIMMEL-9807-RESUME.md"}\n' > "$HO/workers/HIMMEL-9807.json"
printf 'Remaining: the other half\n' > "$PR_BODY_DIR/5301"
printf 'Remaining: the other half\n' > "$PR_BODY_DIR/5302"
printf '{"ts":"t","event":"merge","key":"HIMMEL-9808","pr":"5301","contract":"no","result":"noop"}\n{"ts":"t","event":"merge","key":"HIMMEL-9809","pr":"5302","contract":"no","result":"noop"}\n' > "$HO/status-events.jsonl"
ho_run() { NEXT_DISPATCH_MIRROR="$HOM" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify" bash "$SUT" --workers-dir "$HO/workers" --workers-from "$WORK/fleet5.json" --top 20 "$@" 2>/dev/null; }
ho_why() { NEXT_DISPATCH_MIRROR="$HOM" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify" bash "$SUT" --workers-dir "$HO/workers" "$@" 2>/dev/null; }
ho="$(ho_run)"
lacks "11836: a To Do ticket another contributor holds is not listed" "$ho" "LOCAL	HIMMEL-9801"
has "11836: it is dropped with the held-by reason" "$(ho_run --why)" "# drop HIMMEL-9801 held-by another contributor"
has "11836: a To Do ticket the fleet holds stays listed" "$ho" "LOCAL	HIMMEL-9802"
has "11836: a To Do ticket with no holder line stays listed" "$ho" "LOCAL	HIMMEL-9803"
lacks "11836: an In Progress ticket another contributor holds gets no RESUME row" "$ho" "RESUME	HIMMEL-9804"
has "11836: an In Progress ticket the fleet holds still gets its RESUME row" "$ho" "RESUME	HIMMEL-9805"
lacks "11836: a wrapped ticket another contributor holds gets no RESUME row" "$ho" "RESUME	HIMMEL-9806"
has "11836: a wrapped ticket the fleet holds keeps its RESUME row with the brief" "$(printf '%s\n' "$ho" | grep "$KP-9807	")" "brief=/x/HIMMEL-9807-RESUME.md"
lacks "11836: a partial-merge ticket another contributor holds gets no RESUME row" "$ho" "RESUME	HIMMEL-9808"
has "11836: a partial-merge ticket the fleet holds keeps its RESUME row" "$(printf '%s\n' "$ho" | grep "$KP-9809	")" "partial=PR #5302 merged"
has "11836: --why-ticket names the held-by-person gate" "$(ho_why --why-ticket "$KP-9801")" "GATE $KP-9801 held-by-person:"
has "11836: --why-ticket names the gate for a RESUME ticket too" "$(ho_why --why-ticket "$KP-9804")" "GATE $KP-9804 held-by-person:"
has "11836: --why-ticket on a fleet ticket reads READY" "$(ho_why --why-ticket "$KP-9802")" "READY $KP-9802"

DN="$WORK/dn"; DA="$DN/a"; mkdir -p "$DA/m/HIMMEL" "$DA/b" "$DA/st/workers" "$DA/git" "$DN/state" "$DN/rel"
printf 'v1.0.1\tfalse\t\n' > "$DA/m/HIMMEL.versions.tsv"
dn_git() { git -C "$1" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false -c core.hooksPath=/dev/null "${@:2}"; }
dn_commit() {
    local repo="$1" subject="$2" body="$3"; shift 3
    local p
    for p in "$@"; do mkdir -p "$(dirname "$repo/$p")"; printf 'x\n' >> "$repo/$p"; git -C "$repo" add "$p"; done
    if [ -n "$body" ]; then dn_git "$repo" commit -q -m "$subject" -m "$body"; else dn_git "$repo" commit -q -m "$subject"; fi \
        || fail "dn: could not commit $subject"
}
dn_cov() { printf '## Ticket coverage\n\n- %s\n' "$1"; }
dn_mk() { ( M="$DA/m/HIMMEL"; mk "$@" ); }
dn_fold() { printf '\n## Comments\n\n### Someone — 2026-11-23T10:00:00.000+0100\n\n%s\n' "$2" >> "$DA/m/HIMMEL/$1.md"; }
dn_git "$DA/git" init -q -b main
dn_git "$DA/git" commit -q --allow-empty -m init
dn_mk "$KP-9890" "Done" Medium '[]' '["v1.0.1"]' '[]' "the delivering ticket" "Edit scripts/lib/dn-9890.sh."
dn_mk "$KP-9811" "In Progress" High '[]' '["v1.0.1"]' '[]' "folded into a Done ticket" "Edit scripts/lib/dn-9811.sh."
dn_fold "$KP-9811" "folded into $KP-9890"
for dn_k in 9801 9808 9809 9813; do dn_mk "$KP-$dn_k" "To Do" High '[]' '["v1.0.1"]' '[]' "partial $dn_k" "Edit scripts/lib/dn-$dn_k.sh."; done
for dn_k in 9802 9804 9805 9806 9807 9810 9812; do dn_mk "$KP-$dn_k" "In Progress" High '[]' '["v1.0.1"]' '[]' "partial $dn_k" "Edit scripts/lib/dn-$dn_k.sh and docs/y.md."; done
dn_mk "$KP-9820" "To Do" High '[]' '["v1.0.1"]' '[]' "a merged PR names it" "Edit scripts/lib/dn-9820.sh."
dn_mk "$KP-9821" "To Do" High '[]' '["v1.0.1"]' '[]' "no merged PR" "Edit scripts/lib/dn-9821.sh."
dn_mk "$KP-9898" "In Progress" Low '[]' '["v1.0.1"]' '[]' "an open ticket a hold waits on" "Edit scripts/lib/dn-9898.sh."
dn_mk "$KP-9899" "Done" Low '[]' '["v1.0.1"]' '[]' "a closed ticket a hold waited on" "Edit scripts/lib/dn-9899.sh."
for dn_pair in 9801:7001:docs/a.md 9802:7003:docs/c.md 9804:7004:docs/d.md 9805:7005:docs/f5.md 9806:7006:docs/f6.md 9807:7007:docs/f7.md \
            9808:7008:docs/g.md 9809:7009:docs/e.md 9810:7010:docs/h.md 9812:7012:docs/y.md 9813:7013:docs/z.md; do
    dn_k="${dn_pair%%:*}"; dn_rest="${dn_pair#*:}"; dn_pr="${dn_rest%%:*}"; dn_path="${dn_rest#*:}"
    dn_commit "$DA/git" "fix(x): [$KP-$dn_k] slice one (#$dn_pr)" "" "$dn_path"
    printf '{"ts":"t","event":"merge","key":"%s","pr":"%s","contract":"no","result":"noop"}\n' "$KP-$dn_k" "$dn_pr" >> "$DA/st/status-events.jsonl"
    printf 'Slice one.\n\nRemaining: edit %s\n' "$dn_path" > "$PR_BODY_DIR/$dn_pr"
done
printf 'Slice one.\n\nRemaining: finish the CLI half\n' > "$PR_BODY_DIR/7012"
printf 'Slice one.\n\nRemaining: edit docs/e.md\n\n## Ticket coverage\n\n- run the replay: owed -> proof by 2026-12-02\n' > "$PR_BODY_DIR/7009"
dn_mk "$KP-9814" "To Do" High '[]' '["v1.0.1"]' '[]' "partial 9814" "Edit scripts/lib/dn-9814.sh."
dn_commit "$DA/git" "fix(x): [$KP-9814] slice one (#7014)" "" docs/m14.md
printf '{"ts":"t","event":"merge","key":"%s","pr":"7014","contract":"no","result":"noop"}\n' "$KP-9814" >> "$DA/st/status-events.jsonl"
printf 'Slice one.\n\nRemaining: compare the numbers with k12.md\n' > "$PR_BODY_DIR/7014"
dn_commit "$DA/git" "fix: [OTHER-6] an unrelated edit (#7106)" "$(dn_cov "$KP-9814 paragraph of docs/k12.md: done")" docs/k12.md
dn_mk "$KP-9815" "To Do" High '[]' '["v1.0.1"]' '[]' "partial 9815" "Edit scripts/lib/dn-9815.sh."
dn_commit "$DA/git" "fix(x): [$KP-9815] slice one (#7015)" "" docs/a15.md docs/b15.md
printf '{"ts":"t","event":"merge","key":"%s","pr":"7015","contract":"no","result":"noop"}\n' "$KP-9815" >> "$DA/st/status-events.jsonl"
printf 'Slice one.\n\nRemaining: edit docs/a15.md and b15.md\n' > "$PR_BODY_DIR/7015"
dn_commit "$DA/git" "fix: [OTHER-7] an unrelated edit (#7107)" "$(dn_cov "$KP-9815 paragraph of docs/a15.md: done")" docs/a15.md
dn_commit "$DA/git" "fix(x): [$KP-9820] the fix (#7020)" "" docs/k20.md
dn_commit "$DA/git" "fix: [OTHER-1] a wide change (#7002)" "$(dn_cov "$KP-9801 paragraph of docs/a.md: done"; printf -- '- %s paragraph of docs/c.md: done\n- %s paragraph of docs/g.md: done\n- %s paragraph of docs/e.md: done\n- %s paragraph of docs/h.md: done\n' "$KP-9802" "$KP-9808" "$KP-9809" "$KP-9810")" docs/a.md docs/c.md docs/g.md docs/e.md docs/h.md
dn_commit "$DA/git" "fix: [OTHER-2] later edit (#7101)" "$(dn_cov "$KP-9805 paragraph of docs/f5.md: deferred -> $KP-9805: done")" docs/f5.md
dn_commit "$DA/git" "fix: [OTHER-3] later edit (#7102)" "$(dn_cov "$KP-9806 the run: owed -> proof by 2026-12-01: done")" docs/f6.md
dn_commit "$DA/git" "fix: [OTHER-4] later edit (#7103)" "$(printf '## Not in scope\n\n- %s paragraph of docs/f7.md: done\n' "$KP-9807")" docs/f7.md
printf '# chief\n\n## Live state\n\n' > "$DA/b/chief.md"
printf '{"schema":1,"legs":[]}\n' > "$DA/b/fleet.json"
bash "$HERE/owe.sh" add --bucket "$DA/b" --chief fixture --kind proof --key "$KP-9810" --text 'run the replay' >/dev/null || fail "dn: could not seed the owed proof of 9810"
dn_run() { HIMMEL_RELEASE_STATE_DIR="$DN/rel" TICK_STATE_DIR="$DN/state" NEXT_DISPATCH_JIRA_CMD="$PD/jira" NEXT_DISPATCH_MIRROR="$DA/m/HIMMEL" NEXT_DISPATCH_GH_CMD="$WORK/gh" \
    NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify" NEXT_DISPATCH_GIT_DIR="${DN_GIT:-$DA/git}" bash "$SUT" ${DN_RO:+--resume-only} --top 40 --doc "$DA/b/chief.md" --workers-from "$DA/b/fleet.json" --workers-dir "$DA/st/workers" 2>/dev/null; }
dn_line() { printf '%s\n' "$2" | grep "^# pool-done-candidate $1 delivered:" || true; }
dn_set() { printf '# chief\n\n## Live state\n\n' > "$DA/b/chief.md"; [ "$#" -gt 0 ] && printf 'pool-disposition: %s\n' "$@" >> "$DA/b/chief.md"; return 0; }
dn0="$(dn_run)"
has "11235 DN1: a fold comment naming a Done key prints # pool-done-candidate delivered: comment" "$(dn_line "$KP-9811" "$dn0")" "delivered: comment 2026-11-23T10:00:00.000+0100 says \"folded into $KP-9890\" and $KP-9890 is Done"
lacks "11235 DN1: and no RESUME row" "$dn0" "RESUME${TAB}$KP-9811${TAB}"
has "11235 DN2: a To Do partial whose file a later commit changed and marked done prints delivered: docs/a.md" "$(dn_line "$KP-9801" "$dn0")" "delivered: docs/a.md changed by "
lacks "11235 DN2: and no RESUME row" "$dn0" "RESUME${TAB}$KP-9801${TAB}"
has "11235 DN2b: the same for an In Progress partial" "$(dn_line "$KP-9802" "$dn0")" "delivered: docs/c.md changed by "
lacks "11235 DN2b: and no RESUME row" "$dn0" "RESUME${TAB}$KP-9802${TAB}"
has "11235 DN4: a partial with no later commit stays a RESUME row" "$dn0" "RESUME${TAB}$KP-9804${TAB}"
check "11235 DN4: and prints no delivered line" "" "$(dn_line "$KP-9804" "$dn0")"
for dn_k in 9805 9806 9807; do has "11235 DN5: $dn_k, whose later commit's line is a deferral, an owed step or out of scope, stays a RESUME row" "$dn0" "RESUME${TAB}$KP-$dn_k${TAB}"; done
has "11235 DN8: a pathless Remaining never reads the description's file" "$dn0" "RESUME${TAB}$KP-9812${TAB}"
has "11235 DN9: a remainder file nothing changed stays a RESUME row" "$dn0" "RESUME${TAB}$KP-9813${TAB}"
has "11235 DN13: a remainder naming one changed path and one bare file name no commit changed stays a RESUME row" "$dn0" "RESUME${TAB}$KP-9815${TAB}"
has "11235 DN12: a bare file name in the remainder text is no write path, so the ticket stays a RESUME row" "$dn0" "RESUME${TAB}$KP-9814${TAB}"
has "11235 DN7: an owed proof step in the PR coverage is named in the tail" "$(dn_line "$KP-9809" "$dn0")" "a proof is still owed (2026-12-02): route it to a proof leg, then close"
has "11235 DN7b: an open owed proof row is named by its id" "$(dn_line "$KP-9810" "$dn0")" "a proof is still owed (o1): route it to a proof leg, then close"
has "11235 DN1b: with no proof owed the tail names the chief's two ways out" "$(dn_line "$KP-9811" "$dn0")" ": the chief closes it, or records pool-disposition: $KP-9811 slice"
require_ok done_row grep_matches "^# pool-done-candidate $KP-9820 " <<< "$dn0" || exit 1
done_row=$RESULT_OUT
has "11235 56615: a To Do ticket a merged PR names is a pool-done-candidate, not a build row" "$done_row" "merged"
lacks "11235 56615: and it has no LOCAL row" "$dn0" "LOCAL${TAB}$KP-9820"
has "11235 56615.ctl: a To Do ticket no merged PR names is still offered" "$dn0" "LOCAL${TAB}$KP-9821"
dn_set "$KP-9801 slice PR 7002 left the CLI half" "$KP-9811 slice $KP-9890 left the CLI half"
dn3="$(dn_run)"
has "11235 DN3: a slice line naming a PR clears the To Do partial to a RESUME row" "$dn3" "RESUME${TAB}$KP-9801${TAB}"
has "11235 DN3: a slice line naming a key clears the folded ticket to a RESUME row" "$dn3" "RESUME${TAB}$KP-9811${TAB}"
dn_set "$KP-9801 slice decision 1377 left the CLI half"
has "11235 R3-H5: a slice line naming a decision clears it too" "$(dn_run)" "RESUME${TAB}$KP-9801${TAB}"
dn_set "$KP-9801 slice PR 7002 left the CLI half" "$KP-9801 hold $KP-9899"
check "11235 DN3b: a later hold on a Done ticket gates nothing and the delivered line returns" "1" "$(dn_run | grep -c "^# pool-done-candidate $KP-9801 delivered:")"
dn_set "$KP-9801 slice the CLI half"
check "11235 DN3c: a slice line with no key or PR target clears nothing" "1" "$(dn_run | grep -c "^# pool-done-candidate $KP-9801 delivered:")"
dn_set "$KP-9811 slice $KP-9890 left it" "$KP-9811 question $KP-9898"
has "11235 DN3: a newer question on an open ticket prints # pool-gated" "$(dn_run)" "# pool-gated $KP-9811 pool-disposition question $KP-9898"
dn_set "$KP-9808 hold $KP-9898"
dn6="$(dn_run)"
check "11235 DN6: a To Do partial a chief hold gates prints no delivered line" "" "$(dn_line "$KP-9808" "$dn6")"
has "11235 DN6: and stays a RESUME row" "$dn6" "RESUME${TAB}$KP-9808${TAB}"
dn_set
HIMMEL_RELEASE_STATE_DIR="$DN/rel" bash "$HERE/readiness.sh" append v1.0.1 "$KP-9802" c --evidence fixture --blocker "$KP-9898" --by fixture --mirror "$DA/m/HIMMEL" >/dev/null 2>&1 \
    || fail "11235: could not seed the readiness c row"
dn6b="$(dn_run)"
check "11235 DN6b: an In Progress partial a live readiness c row gates prints no delivered line" "" "$(dn_line "$KP-9802" "$dn6b")"
has "11235 DN6b: and stays a RESUME row" "$dn6b" "RESUME${TAB}$KP-9802${TAB}"
dn11="$(DN_GIT="$WORK/not-a-repo" dn_run)"; dn11rc=$?
check "11235 DN11: an unreadable git prints no delivered line for a partial" "" "$(dn_line "$KP-9801" "$dn11")"
has "11235 DN11: the partial lists as a RESUME row" "$dn11" "RESUME${TAB}$KP-9801${TAB}"
check "11235 DN11: rc 0" "0" "$dn11rc"
DNC="$DN/c"; mkdir -p "$DNC/m/HIMMEL" "$DNC/b" "$DNC/st/workers" "$DNC/git"
printf 'v1.0.1\tfalse\t\n' > "$DNC/m/HIMMEL.versions.tsv"
printf '# chief\n\n## Live state\n\n' > "$DNC/b/chief.md"; printf '{"schema":1,"legs":[]}\n' > "$DNC/b/fleet.json"
dn_git "$DNC/git" init -q -b main; dn_git "$DNC/git" commit -q --allow-empty -m init
dn_body=""
for dn_n in $(seq 1 21); do
    dn_k="$KP-97$(printf '%02d' "$dn_n")"; dn_pr="78$(printf '%02d' "$dn_n")"
    ( M="$DNC/m/HIMMEL"; mk "$dn_k" "In Progress" High '[]' '["v1.0.1"]' '[]' "capped $dn_n" "Edit scripts/lib/dn-c$dn_n.sh." )
    dn_commit "$DNC/git" "fix(x): [$dn_k] slice one (#$dn_pr)" "" "docs/c$dn_n.md"
    printf '{"ts":"t","event":"merge","key":"%s","pr":"%s","contract":"no","result":"noop"}\n' "$dn_k" "$dn_pr" >> "$DNC/st/status-events.jsonl"
    printf 'Slice one.\n\nRemaining: edit docs/c%s.md\n' "$dn_n" > "$PR_BODY_DIR/$dn_pr"
    dn_body="$dn_body- $dn_k paragraph of docs/c$dn_n.md: done
"
done
dn_paths=()
for dn_n in $(seq 1 21); do dn_paths+=("docs/c$dn_n.md"); done
dn_commit "$DNC/git" "fix: [OTHER-1] a wide change (#7900)" "## Ticket coverage

$dn_body" "${dn_paths[@]}"
dn10="$(HIMMEL_RELEASE_STATE_DIR="$DN/rel" TICK_STATE_DIR="$DN/state" NEXT_DISPATCH_JIRA_CMD="$PD/jira" NEXT_DISPATCH_MIRROR="$DNC/m/HIMMEL" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_GIT_DIR="$DNC/git" \
    bash "$SUT" --resume-only --top 40 --doc "$DNC/b/chief.md" --workers-from "$DNC/b/fleet.json" --workers-dir "$DNC/st/workers" 2>/dev/null)"
check "11235 DN10: the 21 rows print 20 delivered lines" "20" "$(printf '%s\n' "$dn10" | grep -c "^# pool-done-candidate .* delivered:")"
check "11235 DN10: the 21st lists as a RESUME row" "1" "$(printf '%s\n' "$dn10" | grep -c "^RESUME${TAB}")"
has "11235 DN10: the sole RESUME row names the 21st key" "$dn10" "RESUME${TAB}$KP-9721${TAB}"
check "11235 DN10: the 21st key is the one the cap skipped" "0" "$(printf '%s\n' "$dn10" | grep -c "^# pool-done-candidate $KP-9721 ")"
check "11235 DN10: one note line says the check was capped at 20 rows" "1" "$(printf '%s\n' "$dn10" | grep -c "^# note delivered check capped at 20 rows\$")"
check "11235: delivered_elsewhere has one definition and one call site" "2" "$(grep -c "delivered_elsewhere(" "$SUT")"
dn_commit "$DA/git" "fix(x): [$KP-9811] the slice (#7030)" "" docs/k11.md
dn_set "$KP-9811 slice $KP-9890 left the CLI half"
dn_sl="$(dn_run)"
has "11235 DN3d: a slice line also clears the cited-on-main done candidate to a RESUME row" "$dn_sl" "RESUME${TAB}$KP-9811${TAB}"
check "11235 DN3d: and prints no done candidate for it" "0" "$(printf '%s\n' "$dn_sl" | grep -c "^# pool-done-candidate $KP-9811 ")"
( M="$DNC/m/HIMMEL"; mk "$KP-9898" "In Progress" Low '[]' '["v1.0.1"]' '[]' "an open ticket a hold waits on" "Edit scripts/lib/dn-c98.sh." )
printf '# chief\n\n## Live state\n\n' > "$DNC/b/chief.md"
for dn_n in $(seq 1 20); do printf 'pool-disposition: %s hold %s\n' "$KP-97$(printf '%02d' "$dn_n")" "$KP-9898" >> "$DNC/b/chief.md"; done
dn_held="$(HIMMEL_RELEASE_STATE_DIR="$DN/rel" TICK_STATE_DIR="$DN/state" NEXT_DISPATCH_JIRA_CMD="$PD/jira" NEXT_DISPATCH_MIRROR="$DNC/m/HIMMEL" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_GIT_DIR="$DNC/git" \
    bash "$SUT" --resume-only --top 40 --doc "$DNC/b/chief.md" --workers-from "$DNC/b/fleet.json" --workers-dir "$DNC/st/workers" 2>/dev/null)"
check "11235 DN10b: twenty held partials spend none of the delivered-check budget" "1" "$(printf '%s\n' "$dn_held" | grep -c "^# pool-done-candidate $KP-9721 delivered:")"
mkdir -p "$WORK/gitshim"
cat > "$WORK/gitshim/git" <<'GITSHIM'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GIT_SHIM_LOG"
exec "$GIT_SHIM_REAL" "$@"
GITSHIM
chmod +x "$WORK/gitshim/git"
GIT_SHIM_REAL="$(command -v git)"
export GIT_SHIM_REAL GIT_SHIM_LOG="$WORK/gitshim.log"
: > "$GIT_SHIM_LOG"
dn_perf="$(PATH="$WORK/gitshim:$PATH" dn_run)"
check "11235 perf: the cited keys are read in one git log, never one grep per To Do key" "0" "$(grep -c -e "--grep=\[$KP-9820\]" -e "--grep=\[$KP-9821\]" "$GIT_SHIM_LOG")"
check "11235 perf: one unfiltered subject read for the whole run" "1" "$(grep -c -e ' log main --format=%s$' "$GIT_SHIM_LOG")"
has "11235 perf: the one read still demotes a To Do ticket a merged PR names" "$dn_perf" "# pool-done-candidate $KP-9820 "
: > "$GIT_SHIM_LOG"
dn_perf_ro="$(PATH="$WORK/gitshim:$PATH" DN_RO=1 dn_run)"
check "11235 perf: the shimmed --resume-only run lists its RESUME rows" "1" "$(printf '%s\n' "$dn_perf_ro" | grep -c "^RESUME${TAB}$KP-9804${TAB}")"
check "11235 perf: --resume-only reads no unfiltered subjects" "0" "$(grep -c -e ' log main --format=%s$' "$GIT_SHIM_LOG")"
check "11235 perf: --resume-only prints no To Do done candidate" "0" "$(printf '%s\n' "$dn_perf_ro" | grep -c "^# pool-done-candidate $KP-9820 ")"

FOD="$WORK/fo12097"; mkdir -p "$FOD"
mkrec() {
    python3 -I - "$1" "$2" <<'PYEOF'
import hashlib, json, sys
out, src = sys.argv[1], sys.argv[2]
prev, lines = '', []
for n, r in enumerate(json.load(open(src)), 1):
    canon = json.dumps({'plan': r['plan'], 'overlay': r.get('overlay')}, sort_keys=True, separators=(',', ':'), ensure_ascii=False)
    conf = hashlib.sha256(('%d\n%s' % (n - 1, canon)).encode()).hexdigest()[:12]
    row = {'rev': n, 'prev': prev, 'confirm': conf, 'at': '2026-12-02T00:00:00Z', 'by': 'fixture', 'decision': 1000 + n,
           'words': 'fixture words', 'yes': 'fixture yes', 'plan': r['plan'], 'overlay': r.get('overlay')}
    text = json.dumps(row, separators=(',', ':'), ensure_ascii=False)
    lines.append(text)
    prev = hashlib.sha256(text.encode()).hexdigest()
open(out, 'w').write('\n'.join(lines) + '\n')
PYEOF
}
fo_doc() { printf '# chief\n\n## Live state\n\nlegs: none\nfill-order: %s r1\n\n## Later\n\nfill-order: /nowhere/ignored r9\n' "$2" > "$1"; }
fo_run() { local mir="$1"; shift; NEXT_DISPATCH_MIRROR="$mir" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify-s" bash "$SUT" "$@" 2>/dev/null; }
fo_keys() { awk -F'\t' '!/^#/ && $2 ~ /^HIMMEL-90[0-9][0-9]$/ { print $2 }' | paste -sd, -; }
fo_only() { tr ',' '\n' | grep -xFf "$FOD/reckeys.txt" | paste -sd, -; }
fo_row() { printf '%s\n' "$1" | awk -F'\t' -v k="$2" '!/^#/ && $2 == k { print $1 }'; }
fo_before() { python3 -I -c 'import sys
l = sys.argv[1].split(",")
a, b = sys.argv[2:4]
sys.exit(0 if a in l and b in l and l.index(a) < l.index(b) else 1)' "$@"; }
fo_last() { printf '%s\n' "$1" | tail -n 1; }
printf 'HIMMEL-9001\nHIMMEL-9002\nHIMMEL-9006\nHIMMEL-9011\nHIMMEL-9012\n' > "$FOD/reckeys.txt"
: > "$MERGED_TSV"; rm -f "$MERGED_FAIL" "$GH_FAIL"; : > "$PRS_TSV"

newmir fo
FO="$WORK/s-fo/HIMMEL"
mk HIMMEL-9001 "To Do" Medium '[]' '["v1.0.1"]' '[]' "fo record a" "Edit scripts/lib/fo-a.sh only."
mk HIMMEL-9002 "To Do" Medium '[]' '["v1.0.1"]' '[]' "fo record b" "Edit scripts/lib/fo-b.sh only."
mk HIMMEL-9003 "To Do" High '[]' '["v1.0.1"]' '[]' "fo outside high bug" "Edit scripts/lib/fo-c.sh only."
retype "$FO/HIMMEL-9003.md" Bug
mk HIMMEL-9004 "To Do" Highest '[]' '["v1.0.1"]' '[]' "fo outside highest" "Edit scripts/lib/fo-d.sh only."
mk HIMMEL-9005 "To Do" Low '[]' '["v1.0.1"]' '[]' "fo outside low" "Edit scripts/lib/fo-e.sh only."
mk HIMMEL-9006 "To Do" High '[]' '["v1.0.1"]' '[]' "fo record in band 0" "Edit scripts/lib/fo-f.sh only."
mk HIMMEL-9011 "In Progress" Low '[]' '["v1.0.1"]' '[]' "fo record resume a" "Edit scripts/lib/fo-r1.sh only."
mk HIMMEL-9012 "In Progress" Low '[]' '["v1.0.1"]' '[]' "fo record resume b" "Edit scripts/lib/fo-r2.sh only."
mk HIMMEL-9013 "In Progress" High '[]' '["v1.0.1"]' '[]' "fo outside resume" "Edit scripts/lib/fo-r3.sh only."
newmir fo2
FO2="$WORK/s-fo2/HIMMEL"
mk HIMMEL-9003 "To Do" High '[]' '["v1.0.1"]' '[]' "fo outside high bug" "Edit scripts/lib/fo-c.sh only."
retype "$FO2/HIMMEL-9003.md" Bug
mk HIMMEL-9004 "To Do" Highest '[]' '["v1.0.1"]' '[]' "fo outside highest" "Edit scripts/lib/fo-d.sh only."
mk HIMMEL-9005 "To Do" Low '[]' '["v1.0.1"]' '[]' "fo outside low" "Edit scripts/lib/fo-e.sh only."
mk HIMMEL-9013 "In Progress" High '[]' '["v1.0.1"]' '[]' "fo outside resume" "Edit scripts/lib/fo-r3.sh only."
cat > "$FOD/rev-ab.json" <<'JSON'
{"plan":{"buckets":[{"id":"a","title":"A","waves":[["HIMMEL-9001","HIMMEL-9011"],["HIMMEL-9006"]]},{"id":"b","title":"B","waves":[["HIMMEL-9002","HIMMEL-9012"]]}]},"overlay":null}
JSON
cat > "$FOD/rev-ba.json" <<'JSON'
{"plan":{"buckets":[{"id":"b","title":"B","waves":[["HIMMEL-9002","HIMMEL-9012"]]},{"id":"a","title":"A","waves":[["HIMMEL-9001","HIMMEL-9011"],["HIMMEL-9006"]]}]},"overlay":null}
JSON
cat > "$FOD/rev-ov.json" <<'JSON'
{"plan":{"buckets":[{"id":"a","title":"A","waves":[["HIMMEL-9001","HIMMEL-9011"],["HIMMEL-9006"]]}]},"overlay":{"kind":"emergency","title":"Stop the burn","opened":"2026-12-02","buckets":[{"id":"ov","title":"Overlay","waves":[["HIMMEL-9002","HIMMEL-9012"]]}]}}
JSON
printf '[%s]\n' "$(cat "$FOD/rev-ab.json")" > "$FOD/revs1.json"
printf '[%s,%s]\n' "$(cat "$FOD/rev-ab.json")" "$(cat "$FOD/rev-ba.json")" > "$FOD/revs2.json"
printf '[%s,%s]\n' "$(cat "$FOD/rev-ba.json")" "$(cat "$FOD/rev-ov.json")" > "$FOD/revs3.json"
mkrec "$FOD/rec1.jsonl" "$FOD/revs1.json"; mkrec "$FOD/rec2.jsonl" "$FOD/revs2.json"; mkrec "$FOD/rec3.jsonl" "$FOD/revs3.json"
fo_doc "$FOD/doc1.md" "$FOD/rec1.jsonl"; fo_doc "$FOD/doc2.md" "$FOD/rec2.jsonl"; fo_doc "$FOD/doc3.md" "$FOD/rec3.jsonl"
fo_inv() {
    local mir="$1" doc="$2"; shift 2
    printf 'plain=%s\n' "$(fo_run "$mir" --top 20 --doc "$doc" --owners "$KP-999" "$@" | fo_keys | fo_only)"
    printf 'pool=%s\n' "$(fo_run "$mir" --top 20 --doc "$doc" --owners "$KP-999" --priority-pool-only "$@" | fo_keys | fo_only)"
    printf 'resume=%s\n' "$(fo_run "$mir" --doc "$doc" --owners "$KP-999" --resume-only "$@" | fo_keys | fo_only)"
    printf 'poolres=%s\n' "$(fo_run "$mir" --doc "$doc" --owners "$KP-999" --priority-pool-only --resume-only "$@" | fo_keys | fo_only)"
}
AB_FRESH='HIMMEL-9001,HIMMEL-9006,HIMMEL-9002'
inv1="$(fo_inv "$FO" "$FOD/doc1.md")"
check "12097 fill-order-reorder: r1 plain lists the record RESUME rows then the fresh rows, each in record order" "plain=HIMMEL-9011,HIMMEL-9012,$AB_FRESH" "$(printf '%s\n' "$inv1" | grep '^plain=')"
check "12097 fill-order-reorder: r1 pool follows the record" "pool=HIMMEL-9011,HIMMEL-9012,$AB_FRESH" "$(printf '%s\n' "$inv1" | grep '^pool=')"
check "12097 fill-order-reorder: r1 plain --resume-only follows the record" "resume=HIMMEL-9011,HIMMEL-9012" "$(printf '%s\n' "$inv1" | grep '^resume=')"
check "12097 fill-order-reorder: r1 pool --resume-only follows the record" "poolres=HIMMEL-9011,HIMMEL-9012" "$(printf '%s\n' "$inv1" | grep '^poolres=')"
inv2="$(fo_inv "$FO" "$FOD/doc2.md")"
BA_FRESH='HIMMEL-9002,HIMMEL-9001,HIMMEL-9006'
check "12097 fill-order-reorder: with the buckets swapped plain follows r2" "plain=HIMMEL-9012,HIMMEL-9011,$BA_FRESH" "$(printf '%s\n' "$inv2" | grep '^plain=')"
check "12097 fill-order-reorder: with the buckets swapped pool follows r2" "pool=HIMMEL-9012,HIMMEL-9011,$BA_FRESH" "$(printf '%s\n' "$inv2" | grep '^pool=')"
check "12097 fill-order-reorder: with the buckets swapped plain --resume-only follows r2" "resume=HIMMEL-9012,HIMMEL-9011" "$(printf '%s\n' "$inv2" | grep '^resume=')"
check "12097 fill-order-reorder: with the buckets swapped pool --resume-only follows r2" "poolres=HIMMEL-9012,HIMMEL-9011" "$(printf '%s\n' "$inv2" | grep '^poolres=')"
inv3="$(fo_inv "$FO" "$FOD/doc3.md")"
check "12097 fill-order-reorder: an overlay key lists before every plan key" "plain=HIMMEL-9012,HIMMEL-9011,HIMMEL-9002,HIMMEL-9001,HIMMEL-9006" "$(printf '%s\n' "$inv3" | grep '^plain=')"
inv_flag="$(fo_inv "$FO" "$FOD/doc1.md" --fill-order "$FOD/rec2.jsonl")"
check "12097 fill-order-reorder: --fill-order wins over the doc line" "plain=HIMMEL-9012,HIMMEL-9011,$BA_FRESH" "$(printf '%s\n' "$inv_flag" | grep '^plain=')"
inv_nodoc="$(fo_run "$FO" --top 20 --owners "$KP-999" --fill-order "$FOD/rec2.jsonl" | fo_keys | fo_only)"
check "12097 fill-order-reorder: --fill-order alone, with no doc, ranks" "HIMMEL-9012,HIMMEL-9011,$BA_FRESH" "$inv_nodoc"
full1="$(fo_run "$FO" --top 20 --doc "$FOD/doc1.md" --owners "$KP-999" | fo_keys)"
fo_before "$full1" HIMMEL-9001 HIMMEL-9003 && pass "12097 fill-order-reorder: a Medium record key ranks above a High bug" || fail "12097 fill-order-reorder: a Medium record key ranks above a High bug (got $full1)"
fo_before "$full1" HIMMEL-9001 HIMMEL-9004 && pass "12097 fill-order-reorder: a Medium record key ranks above a Highest outside key" || fail "12097 fill-order-reorder: a Medium record key ranks above a Highest outside key (got $full1)"

fo_outside() { fo_run "$1" "${@:2}" | awk -F'\t' '!/^#/ && $2 ~ /^HIMMEL-90[0-9][0-9]$/ { print $2 }' | grep -vxFf "$FOD/reckeys.txt" | paste -sd, -; }
for inv in "--top 20 --owners $KP-999" "--top 20 --owners $KP-999 --priority-pool-only" "--owners $KP-999 --resume-only" "--owners $KP-999 --priority-pool-only --resume-only"; do
    # shellcheck disable=SC2086  # the words of $inv are separate arguments by design
    check "12097 fill-order-outside-unchanged: outside keys keep their order with the record on ($inv)" "$(fo_outside "$FO2" $inv)" "$(fo_outside "$FO" --doc "$FOD/doc1.md" $inv)"
done
base_in="$(fo_run "$FO" --top 20 --owners "$KP-999" | fo_keys | fo_only)"
[ "$base_in" != "$(fo_run "$FO" --top 20 --doc "$FOD/doc1.md" --owners "$KP-999" | fo_keys | fo_only)" ] && pass "12097 fill-order-outside-unchanged: the record keys lead (the red half)" || fail "12097 fill-order-outside-unchanged: the record keys lead (the red half)"

rp=""
if [ -f "$HERE/priority.sh" ]; then
    require_ok rp env -u HIMMEL_FILL_ORDER USER_SLUG=tester bash "$HERE/priority.sh" path || exit 1
    rp=$RESULT_OUT
fi
if [ -n "$rp" ]; then mkdir -p "$(dirname "$rp")"; cp "$FOD/rec2.jsonl" "$rp"; fi
for inv in "--top 20 --owners $KP-999" "--top 20 --owners $KP-999 --priority-pool-only" "--owners $KP-999 --resume-only" "--owners $KP-999 --priority-pool-only --resume-only"; do
    # shellcheck disable=SC2086
    check "12097 fill-order-absent: a valid record at the resolved path and HIMMEL_FILL_ORDER, with no line or flag, changes nothing ($inv)" "$(fo_run "$FO" $inv)" "$(HIMMEL_FILL_ORDER="$FOD/rec2.jsonl" fo_run "$FO" $inv)"
done
fo_run "$FO" --top 20 --owners "$KP-999" > "$FOD/golden-plain.txt"
check "12097 fill-order-absent: the plain output with no line has no fill-order header" "0" "$(grep -c 'fill-order' "$FOD/golden-plain.txt")"
fo_doc "$FOD/doc-missing.md" "$FOD/no-such-record.jsonl"
miss="$(fo_run "$FO" --top 20 --doc "$FOD/doc-missing.md" --owners "$KP-999")"
check "12097 fill-order-absent: a path with no file ranks nothing" "$(fo_run "$FO" --top 20 --owners "$KP-999" | fo_keys)" "$(printf '%s\n' "$miss" | fo_keys)"
check "12097 fill-order-absent: the header says absent" "# fill-order absent $FOD/no-such-record.jsonl" "$(fo_last "$miss")"

check "12097 fill-order-header-place: plain" "# fill-order r1 $FOD/rec1.jsonl overlay=none" "$(fo_last "$(fo_run "$FO" --top 20 --doc "$FOD/doc1.md" --owners "$KP-999")")"
check "12097 fill-order-header-place: pool" "# fill-order r1 $FOD/rec1.jsonl overlay=none" "$(fo_last "$(fo_run "$FO" --top 20 --doc "$FOD/doc1.md" --owners "$KP-999" --priority-pool-only)")"
check "12097 fill-order-header-place: plain --resume-only" "# fill-order r1 $FOD/rec1.jsonl overlay=none" "$(fo_last "$(fo_run "$FO" --doc "$FOD/doc1.md" --owners "$KP-999" --resume-only)")"
check "12097 fill-order-header-place: pool --resume-only" "# fill-order r1 $FOD/rec1.jsonl overlay=none" "$(fo_last "$(fo_run "$FO" --doc "$FOD/doc1.md" --owners "$KP-999" --priority-pool-only --resume-only)")"
check "12097 fill-order-header-place: with --dispositions the header still ends the listing" "# fill-order r1 $FOD/rec1.jsonl overlay=none" "$(fo_last "$(fo_run "$FO" --top 20 --doc "$FOD/doc1.md" --owners "$KP-999" --dispositions)")"
check "12097 fill-order-header-place: the overlay kind is named" "# fill-order r2 $FOD/rec3.jsonl overlay=emergency" "$(fo_last "$(fo_run "$FO" --top 20 --doc "$FOD/doc3.md" --owners "$KP-999")")"
q7run hung-after-probe NEXT_DISPATCH_GH_TIMEOUT=2 -- --priority-pool-only --doc "$FOD/doc1.md"
has "12097 fill-order-header-place control: the stale pass keeps its # stale-gh rows= line at line 2" "$(q7line 2)" "# stale-gh rows="
lacks "12097 fill-order-header-place control: a stale pass prints no header" "$Q6_OUT" "# fill-order"
q7run hung-after-probe NEXT_DISPATCH_GH_TIMEOUT=2 NEXT_DISPATCH_STALE_BUDGET=0 -- --priority-pool-only --doc "$FOD/doc1.md"
has "12097 fill-order-header-place control: a stall output is the stall line" "$Q6_OUT" "# gh-stall"
lacks "12097 fill-order-header-place control: a stall output prints no header" "$Q6_OUT" "# fill-order"
q7run gql-out Q_RESET=1 NEXT_DISPATCH_STALE_BUDGET=0 -- --priority-pool-only --doc "$FOD/doc1.md"
lacks "12097 fill-order-header-place control: a pause output prints no header" "$Q6_OUT" "# fill-order"

newmir fb
FB="$WORK/s-fb/HIMMEL"
for n in 9031 9032 9033 9034; do mk "HIMMEL-$n" "In Progress" Low '[]' '["v1.0.1"]' '[]' "fb record resume $n" "Edit scripts/lib/fb-$n.sh only."; done
mk HIMMEL-9035 "To Do" Low '[]' '["v1.0.1"]' '[]' "fb record fresh" "Edit scripts/lib/fb-35.sh only."
mk HIMMEL-9036 "To Do" Highest '[]' '["v1.0.1"]' '[]' "fb outside fresh" "Edit scripts/lib/fb-36.sh only."
mk HIMMEL-9037 "In Progress" High '[]' '["v1.0.1"]' '[]' "fb outside resume" "Edit scripts/lib/fb-37.sh only."
cat > "$FOD/revs-fb.json" <<'JSON'
[{"plan":{"buckets":[{"id":"x","title":"X","waves":[["HIMMEL-9031","HIMMEL-9032","HIMMEL-9033","HIMMEL-9034","HIMMEL-9035"]]}]},"overlay":null}]
JSON
mkrec "$FOD/rec-fb.jsonl" "$FOD/revs-fb.json"; fo_doc "$FOD/doc-fb.md" "$FOD/rec-fb.jsonl"
fb="$(fo_run "$FB" --top 4 --doc "$FOD/doc-fb.md" --owners "$KP-999" --priority-pool-only | fo_keys)"
check "12097 fill-order-pool-budget: half_up(top) record RESUME rows, the record fresh row, then the skipped RESUME row" "HIMMEL-9031,HIMMEL-9032,HIMMEL-9035,HIMMEL-9033" "$fb"

newmir fp
FP="$WORK/s-fp/HIMMEL"
mk HIMMEL-9101 "In Progress" Medium '[]' '["v1.0.1"]' '[]' "fp parked resume" "Edit scripts/lib/fp-1.sh only."
mk HIMMEL-9102 "IN CI" Medium '[]' '["v1.0.1"]' '[]' "fp parked in ci" "Edit scripts/lib/fp-2.sh only."
mk HIMMEL-9103 "IN CI" Medium '[]' '["v1.0.1"]' '[]' "fp parked merged in ci" "Edit scripts/lib/fp-3.sh only."
mk HIMMEL-9104 "To Do" High '[]' '["v1.0.1"]' '[]' "fp parked design" "Edit scripts/lib/fp-4.sh only."
mk HIMMEL-9105 "To Do" Medium '[]' '["v1.0.1"]' '[]' "fp parked no scope" "Do something nice."
mk HIMMEL-9106 "To Do" High '[]' '["v1.0.1"]' '[]' "fp parked stackable" "$APP"
mk HIMMEL-9107 "To Do" High '[]' '["v1.0.1"]' '[]' "fp parked series sub-task" "Edit docs/handover/fp-7.md."
mk HIMMEL-9108 "To Do" High '[]' '["v1.0.1"]' '[]' "fp series sub-task two" "Edit docs/handover/fp-8.md."
mk HIMMEL-9109 "To Do" High '[]' '["v1.0.1"]' '[]' "fp series sub-task three" "Edit docs/handover/fp-9.md."
for n in 9107 9108 9109; do retype "$FP/HIMMEL-$n.md" "Sub-task"; reparent "$FP/HIMMEL-$n.md" HIMMEL-9190; done
mk HIMMEL-9110 "To Do" Medium '[]' '["v1.0.1"]' '[]' "fp parked plain to do" "Edit scripts/lib/fp-10.sh only."
mk HIMMEL-9111 "In Progress" Medium '[]' '["v1.0.1"]' '[]' "fp parked, owned by a worker" "Edit scripts/lib/fp-11.sh only."
mk HIMMEL-9112 "In Progress" Medium '[]' '["v1.0.1"]' '[]' "fp parked, owned by a PR" "Edit scripts/lib/fp-12.sh only."
mk HIMMEL-9113 "To Do" Medium '[]' '["v1.0.1"]' '[]' "fp parked to do, owned by a PR" "Edit scripts/lib/fp-13.sh only."
mk HIMMEL-9120 "To Do" Medium '[]' '["v1.0.1"]' '[]' "fp outside to do" "Edit scripts/lib/fp-20.sh only."
mk HIMMEL-9199 "To Do" Low '[]' '["v1.0.1"]' '[]' "fp the ticket the hold waits on" "Edit scripts/lib/fp-99.sh only."
printf 'CORE HIMMEL-9104 label core\n' > "$CG/core/HIMMEL-9104"; printf 'NO-SPEC HIMMEL-9104\n' > "$CG/spec/HIMMEL-9104"
cat > "$FOD/revs-fp.json" <<'JSON'
[{"plan":{"buckets":[{"id":"base","title":"Base","waves":[["HIMMEL-9199"]]},{"id":"held","title":"Held","hold":["bucket:base"],"waves":[["HIMMEL-9101","HIMMEL-9102","HIMMEL-9103","HIMMEL-9104","HIMMEL-9105","HIMMEL-9106","HIMMEL-9107","HIMMEL-9110","HIMMEL-9111","HIMMEL-9112","HIMMEL-9113"]]}]},"overlay":null}]
JSON
mkrec "$FOD/rec-fp.jsonl" "$FOD/revs-fp.json"; fo_doc "$FOD/doc-fp.md" "$FOD/rec-fp.jsonl"
printf '4901\tfix(x): [HIMMEL-9112] wip\tfix/himmel-9112-x\n4903\tfix(x): [HIMMEL-9113] wip\tfix/himmel-9113-x\n' > "$PRS_TSV"
printf '4902\tfix(x): [HIMMEL-9103] merged\tfix/himmel-9103-m\n' > "$MERGED_TSV"
WHY1='held by fill-order r1: bucket held (waits on bucket:base)'
fp="$(runcg "$FP" --top 20 --doc "$FOD/doc-fp.md" --owners "$KP-9111" --dispositions)"
for n in 9101 9102 9103 9104 9105 9106 9107 9110; do
    check "12097 fill-order-parked: parked HIMMEL-$n is listed in no row" "" "$(fo_row "$fp" "HIMMEL-$n")"
done
has "12097 fill-order-parked: an unowned In Progress key is # pool-gated" "$fp" "# pool-gated HIMMEL-9101 $WHY1"
has "12097 fill-order-parked: an unowned IN CI key is # pool-gated" "$fp" "# pool-gated HIMMEL-9102 $WHY1"
has "12097 fill-order-parked: an unowned merged IN CI key is # pool-gated" "$fp" "# pool-gated HIMMEL-9103 $WHY1"
lacks "12097 fill-order-parked: the merged IN CI key is not MERGED-NOT-CLOSED" "$fp" "MERGED-NOT-CLOSED${TAB}HIMMEL-9103"
lacks "12097 fill-order-parked: a parked design key prints no DESIGN row" "$fp" "DESIGN${TAB}HIMMEL-9104"
lacks "12097 fill-order-parked: a parked no-scope key asks no NEEDS-CHIEF-NOTE question" "$fp" "NEEDS-CHIEF-NOTE HIMMEL-9105"
for n in 9104 9105 9110; do
    has "12097 fill-order-parked: dropped To Do HIMMEL-$n carries the parked reason" "$fp" "# disposition HIMMEL-$n $WHY1"
done
for n in 9101 9102 9103; do
    has "12097 fill-order-parked: gated HIMMEL-$n carries the same reason in --dispositions" "$fp" "# disposition HIMMEL-$n $WHY1"
done
lacks "12097 fill-order-parked control: a key a live worker owns is not gated" "$fp" "# pool-gated HIMMEL-9111"
lacks "12097 fill-order-parked control: a key an open PR owns is not gated" "$fp" "# pool-gated HIMMEL-9112"
lacks "12097 fill-order-parked control: an owned key keeps its owner as the disposition" "$fp" "# disposition HIMMEL-9111 held by fill-order"
lacks "12097 fill-order-parked control: a PR-owned key keeps its owner as the disposition" "$fp" "# disposition HIMMEL-9112 held by fill-order"
fp_k3=HIMMEL-9113
lacks "12097 fill-order-parked control: a parked To Do key an open PR owns keeps its owner as the disposition" "$fp" "# disposition $fp_k3 held by fill-order"
has "12097 fill-order-parked control: the outside To Do key is listed" "$fp" "LOCAL${TAB}HIMMEL-9120${TAB}"
fp_ro="$(fo_run "$FP" --doc "$FOD/doc-fp.md" --owners "$KP-9111" --resume-only)"
has "12097 fill-order-parked: plain --resume-only gates the unowned In Progress key too" "$fp_ro" "# pool-gated HIMMEL-9101 $WHY1"
fp_k1=HIMMEL-9101; fp_k2=HIMMEL-9110
check "12097 fill-order-parked: plain --resume-only lists no parked RESUME row" "" "$(fo_row "$fp_ro" "$fp_k1")"
fp_pool="$(fo_run "$FP" --top 20 --doc "$FOD/doc-fp.md" --owners "$KP-9111" --priority-pool-only)"
has "12097 fill-order-parked: the pool gates the unowned IN CI key" "$fp_pool" "# pool-gated HIMMEL-9102 $WHY1"
fp_why="$(fo_run "$FP" --why-ticket "$fp_k2" --doc "$FOD/doc-fp.md" --no-classify)"
has "12097 fill-order-parked: --why-ticket names the gate" "$fp_why" "GATE HIMMEL-9110 fill-order-parked: $WHY1"
NEXT_DISPATCH_MIRROR="$FP" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify-s" require_ok fp_unk bash "$SUT" --top 20 --doc "$FOD/doc-fp.md" --resume-only --workers-from "$WORK/no-such-fleet.json" || exit 1
fp_unk=$RESULT_OUT
lacks "12097 fill-order-parked: with the owners unknown nothing is gated" "$fp_unk" "# pool-gated"
mkdoc "$WORK/HIMMEL-790-N5-series.md" 2 ""; mkfleet "$WORK/fleet-s.json" "N5:$WORK/HIMMEL-790-N5-series.md"
fp_s="$(runs "$FP" 1 --top 20 --doc "$FOD/doc-fp.md" --workers-from "$WORK/fleet-s.json")"
lacks "12097 fill-order-parked: a parked stackable key is offered no STACKABLE row" "$fp_s" "STACKABLE HIMMEL-9106"
has "12097 fill-order-parked: a parked series sub-task leaves its family row" "$fp_s" "SERIES FAMILY docs/handover HIMMEL-9108,HIMMEL-9109"
lacks "12097 fill-order-parked: the family row names no parked sub-task" "$fp_s" "HIMMEL-9107"
fp_s0="$(runs "$FP" 1 --top 20 --workers-from "$WORK/fleet-s.json")"
has "12097 fill-order-parked control: with no record the stackable key is offered" "$fp_s0" "STACKABLE HIMMEL-9106"
has "12097 fill-order-parked control: with no record the family row has all three sub-tasks" "$fp_s0" "SERIES FAMILY docs/handover HIMMEL-9107,HIMMEL-9108,HIMMEL-9109"
mk HIMMEL-9199 "Done" Low '[]' '["v1.0.1"]' '[]' "fp the ticket the hold waits on" "Edit scripts/lib/fp-99.sh only."
fp_w="$(runcg "$FP" --top 20 --doc "$FOD/doc-fp.md" --owners "$KP-9111" --dispositions)"
lacks "12097 fill-order-parked control: once the wake fires nothing is held by fill-order" "$fp_w" "held by fill-order r"
has "12097 fill-order-parked control: once the wake fires the To Do key lists" "$fp_w" "LOCAL${TAB}HIMMEL-9110${TAB}"
has "12097 fill-order-parked control: once the wake fires the In Progress key is a RESUME row" "$fp_w" "RESUME${TAB}HIMMEL-9101${TAB}"
: > "$MERGED_TSV"; : > "$PRS_TSV"

cat > "$FOD/revs-op.json" <<'JSON'
[{"plan":{"buckets":[{"id":"held","title":"Held","hold":"operator","waves":[["HIMMEL-9110"]]}]},"overlay":null}]
JSON
mkrec "$FOD/rec-op.jsonl" "$FOD/revs-op.json"; fo_doc "$FOD/doc-op.md" "$FOD/rec-op.jsonl"
has "12097 fill-order-parked: an operator hold names the operator as the wake" "$(fo_run "$FP" --top 20 --doc "$FOD/doc-op.md" --owners "$KP-999" --dispositions)" "# disposition HIMMEL-9110 held by fill-order r1: bucket held (waits on operator)"

cp "$FOD/rec2.jsonl" "$FOD/rec-bad.jsonl"; printf '{not json\n' >> "$FOD/rec-bad.jsonl"
fo_doc "$FOD/doc-bad.md" "$FOD/rec-bad.jsonl"
bad="$(fo_run "$FO" --top 20 --doc "$FOD/doc-bad.md" --owners "$KP-999")"
check "12097 fill-order-header: a stale record still ranks by the newest valid revision" "HIMMEL-9012,HIMMEL-9011,$BA_FRESH" "$(printf '%s\n' "$bad" | fo_keys | fo_only)"
has "12097 fill-order-header: the header names the stale state and the revision in force" "$(fo_last "$bad")" "# fill-order stale r2 $FOD/rec-bad.jsonl overlay=none"
: > "$FOD/rec-empty.jsonl"; fo_doc "$FOD/doc-empty.md" "$FOD/rec-empty.jsonl"
has "12097 fill-order-header: a file with no valid line is unreadable" "$(fo_last "$(fo_run "$FO" --top 20 --doc "$FOD/doc-empty.md" --owners "$KP-999")")" "# fill-order unreadable $FOD/rec-empty.jsonl"

QF="$HERE/fixtures/queue-lines"
QM="$QF/mirror/HIMMEL"
QDOC="$QF/chief-doc.md"
QOWN="$KP-103 $KP-107"
QPRS="$WORK/q-prs.tsv" QMERGED="$WORK/q-merged.tsv"
printf '5105\tfeat(x): [HIMMEL-105] q\tfeat/himmel-105-q\n' > "$QPRS"
: > "$QMERGED"
qrun() {
    local qm="$1"; shift
    env -u WORKERS_FROM NEXT_DISPATCH_MIRROR="$qm" NEXT_DISPATCH_GH_CMD="$WORK/gh" PRS_TSV="$QPRS" MERGED_TSV="$QMERGED" bash "$SUT" --no-classify "$@" 2>/dev/null
}
qlines() { printf '%s\n' "$1" | grep -E "^# queue(-head)?${TAB}"; }
qkeys() { printf '%s\n' "$1" | grep "^# queue${TAB}" | cut -f3 | paste -sd, -; }
qfield() {
    printf '%s\n' "$1" | grep "^# queue${TAB}" | awk -F '\t' -v k="$2" -v f="$3" '$3 == k { print $f }'
}
Q_ORDER="HIMMEL-103,HIMMEL-104,HIMMEL-105,HIMMEL-101,HIMMEL-102,HIMMEL-106,HIMMEL-108,HIMMEL-107,HIMMEL-109,HIMMEL-110"
q1="$(qrun "$QM" --dispositions --queue --doc "$QDOC" --owners "$QOWN")"
check "11191 Q1: the head names the version, N, the doc, the priority-line hash and known owners" "$(head -n 1 "$QF/expected.txt")" "$(qlines "$q1" | head -n 1)"
check "11191 Q1: the ten open v9 tickets run in ranked() order" "$Q_ORDER" "$(qkeys "$q1")"
check "11191 Q1: the numbers run 1..10" "1,2,3,4,5,6,7,8,9,10" "$(printf '%s\n' "$q1" | grep "^# queue${TAB}" | cut -f2 | paste -sd, -)"
check "11191 Q1: the Epic, the Sub-task, the Done and the later-version ticket carry no number" "" "$(qlines "$q1" | grep -E "${TAB}$KP-11[1-4]${TAB}")"
check "11191 Q8: the queue lines equal expected.txt byte for byte" "$(cat "$QF/expected.txt")" "$(qlines "$q1")"
check "11191 Q2: a null priority reads no priority" "no priority" "$(qfield "$q1" "$KP-109" 4)"
check "11191 Q2: a missing priority line reads no priority" "no priority" "$(qfield "$q1" "$KP-110" 4)"
q2_low="$(qfield "$q1" "$KP-107" 2)"; q2_nul="$(qfield "$q1" "$KP-109" 2)"; q2_non="$(qfield "$q1" "$KP-110" 2)"
[ "${q2_nul:-0}" -gt "${q2_low:-99}" ] && [ "${q2_non:-0}" -gt "${q2_low:-99}" ] && pass "11191 Q2: no priority ranks after Lowest" || fail "11191 Q2: no priority ranks after Lowest (lowest=$q2_low null=$q2_nul none=$q2_non)"
q3="$(qrun "$QM" --dispositions --queue --doc "$QDOC")"
has "11191 Q3: no worker source makes the head say owners=unknown" "$(qlines "$q3" | head -n 1)" "${TAB}owners=unknown"
check "11191 Q3: with no worker source an unheld ticket reads owner-unknown" "owner-unknown" "$(qfield "$q3" "$KP-104" 5)"
check "11191 Q3: a ticket held by an open PR still reads in-flight" "in-flight" "$(qfield "$q3" "$KP-105" 5)"
check "11191 Q3: an --owners key reads in-flight" "in-flight" "$(qfield "$q1" "$KP-107" 5)"
check "11191 Q3: an unheld ticket with a named fleet reads incoming" "incoming" "$(qfield "$q1" "$KP-104" 5)"
q3e="$(qrun "$QM" --dispositions --queue --doc "$QDOC" --owners "")"
has "11191 Q3: an empty --owners is a named empty fleet" "$(qlines "$q3e" | head -n 1)" "${TAB}owners=known"
q3p="$(qrun "$QM" --priority-pool-only --top 50 --queue --doc "$QDOC" --owners "")"
has "11191 Q3: an empty --owners is a named empty fleet on the pool listing too" "$(qlines "$q3p" | head -n 1)" "${TAB}owners=known"
q3n="$(qrun "$QM" --priority-pool-only --top 50 --queue --doc "$QDOC")"
has "11191 Q3: the pool listing with no worker source stays owners=unknown" "$(qlines "$q3n" | head -n 1)" "${TAB}owners=unknown"
WORKERS_FROM="$WORK/fleet.json" NEXT_DISPATCH_MIRROR="$QM" NEXT_DISPATCH_GH_CMD="$WORK/gh" PRS_TSV="$QPRS" MERGED_TSV="$QMERGED" require_ok q3w bash "$SUT" --no-classify --dispositions --queue --doc "$QDOC" || exit 1
q3w=$RESULT_OUT
has "11191 Q3: the WORKERS_FROM environment names a worker source" "$(qlines "$q3w" | head -n 1)" "${TAB}owners=known"
: > "$GH_FAIL"
q3f="$(qrun "$QM" --dispositions --queue --doc "$QDOC" --owners "$QOWN")"
rm -f "$GH_FAIL"
has "11191 Q3: a failed open-PR list makes the head say owners=unknown" "$(qlines "$q3f" | head -n 1)" "${TAB}owners=unknown"
QM4="$WORK/q4-mirror/HIMMEL"; mkdir -p "$QM4"; cp "$QM"/*.md "$QM4/"; cp "$QF/mirror/HIMMEL.versions.tsv" "$WORK/q4-mirror/"
sed 's/^statusCategory: .*/statusCategory: "Done"/; s/^status: .*/status: "Done"/' "$QM/HIMMEL-104.md" > "$QM4/HIMMEL-104.md"
q4="$(qrun "$QM4" --dispositions --queue --doc "$QDOC" --owners "$QOWN")"
check "11191 Q4: closing a ticket moves every later one up by one" "1:HIMMEL-103,2:HIMMEL-105,3:HIMMEL-101,4:HIMMEL-102,5:HIMMEL-106,6:HIMMEL-108,7:HIMMEL-107,8:HIMMEL-109,9:HIMMEL-110" "$(printf '%s\n' "$q4" | grep "^# queue${TAB}" | awk -F '\t' '{ print $2 ":" $3 }' | paste -sd, -)"
q4o="$(qrun "$QM" --dispositions --queue --doc "$QDOC" --owners "$QOWN $KP-104")"
check "11191 Q4: dispatching a ticket renumbers nothing" "$(printf '%s\n' "$q1" | grep "^# queue${TAB}" | cut -f2-3)" "$(printf '%s\n' "$q4o" | grep "^# queue${TAB}" | cut -f2-3)"
q5="$(qrun "$QM" --dispositions --queue --owners "$QOWN")"
has "11191 Q5: with no --doc the head says doc=none pline=none" "$(qlines "$q5" | head -n 1)" "${TAB}doc=none${TAB}pline=none${TAB}"
check "11191 Q5: with no --doc the priority-line ticket takes its tier-4 place" "HIMMEL-103,HIMMEL-104,HIMMEL-105,HIMMEL-102,HIMMEL-101,HIMMEL-106,HIMMEL-108,HIMMEL-107,HIMMEL-109,HIMMEL-110" "$(qkeys "$q5")"
q6="$(qrun "$QM" --dispositions --doc "$QDOC" --owners "$QOWN")"
check "11191 Q6: a run without --queue prints no queue line" "" "$(qlines "$q6")"
check "11191 Q6: removing the queue lines leaves the run without --queue" "$(printf '%s\n' "$q6" | grep -v '^# source mirror_age_min=')" "$(printf '%s\n' "$q1" | grep -vE "^# queue(-head)?${TAB}|^# source mirror_age_min=")"
bash "$SUT" --queue --resume-only >/dev/null 2>&1; rc=$?
check "11191 Q7: --queue with --resume-only is a usage error" 2 "$rc"
bash "$SUT" --why-ticket HIMMEL-101 --queue >/dev/null 2>&1; rc=$?
check "11191 Q7: --queue with --why-ticket is a usage error" 2 "$rc"
q9="$(qrun "$QM" --queue --doc "$QDOC" --owners "$QOWN")"
check "11191 Q9: --queue on the plain listing prints the same queue lines" "$(cat "$QF/expected.txt")" "$(qlines "$q9")"
q10_args=()
read -r -a q10_words < "$QF/tick-args.txt"
for a in "${q10_words[@]}"; do
    case "$a" in '<doc>') q10_args+=("$QDOC") ;; '<keys>') q10_args+=("$QOWN") ;; *) q10_args+=("$a") ;; esac
done
q10t="$(qrun "$QM" "${q10_args[@]}")"
q10f_args=()
read -r -a q10f_words < "$QF/focus-args.txt"
for a in "${q10f_words[@]}"; do
    case "$a" in '<doc>') q10f_args+=("$QDOC") ;; '<mirror>') q10f_args+=("$QM") ;; *) q10f_args+=("$a") ;; esac
done
q10f="$(qrun "$QM" "${q10f_args[@]}")"
check "11191 Q10: the tick's and focus-refresh's reads name the same version, doc and pline" "$(qlines "$q10t" | head -n 1 | cut -f2,4,5)" "$(qlines "$q10f" | head -n 1 | cut -f2,4,5)"
check "11191 Q10: the tick's and focus-refresh's reads print the same (n, key, priority)" "$(printf '%s\n' "$q10t" | grep "^# queue${TAB}" | cut -f2-4)" "$(printf '%s\n' "$q10f" | grep "^# queue${TAB}" | cut -f2-4)"
check "11191 Q10: the tick's read covers all ten numbered tickets" "$Q_ORDER" "$(qkeys "$q10t")"

require_ok real_hits hold_file_count "$REAL_HOME/.himmel/state/holds" "$WORK" || exit 1
real_hits=$RESULT_OUT
[ "$real_hits" = 0 ] && pass "no row of this run reached the real ~/.himmel/state/holds" || fail "$real_hits file(s) of the real ~/.himmel/state/holds name this run's temp path"

printf '\n%d failure(s)\n' "$fails"
[ "$fails" -eq 0 ]
