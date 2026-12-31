#!/usr/bin/env bash
# Promise: the 3277, 3293, 3305, 3393 and 11717 gql, rest, burn and worker-tail rows keep running in CI, in their own suite so test-tick.sh stays under the 600 s cap.
# shellcheck disable=SC2015,SC2016,SC2059,SC2153,SC2154
set -uo pipefail
KP=HIMMEL
kp=$(printf '%s' "$KP" | tr '[:upper:]' '[:lower:]')

HERE="$(cd "$(dirname "$0")" && pwd)"
start_fixture() {
    if ! { [ -r "$HERE/tick-test-fixture.sh" ] && . "$HERE/tick-test-fixture.sh"; } 2>/dev/null; then
        printf 'FAIL - %s (tick-test-fixture.sh missing, unreadable or failing to load)\n' "$(basename "$0")"
        exit 1
    fi
}

quota_and_orphan_rows() {
gql_hm="$(date -d @1790000000 +%H:%M 2>/dev/null || date -r 1790000000 +%H:%M)"
qd() { rm -rf "$W/q-$1"; mkdir -p "$W/q-$1"; printf '%s' "$W/q-$1"; }
mkdir -p "$W/noenv"
: > "$W/gh-api.log"
gql_qd="$(qd probe)"
HIMMEL_QUOTA_DIR="$gql_qd" GH_READ_ENV_ROOT="$W/noenv" STUB_GH_API_LOG="$W/gh-api.log" bash "$SUT" >/dev/null
api_calls="$(wc -l < "$W/gh-api.log" | tr -d '[:space:]')"
if [ "$api_calls" = 2 ]; then
    pass 'a tick with no quota.tsv costs one graphql probe and one core probe'
else
    fail "a tick with no quota.tsv must cost two probes (calls=$api_calls)"
fi
contains 'the gql= probe is a real graphql call, not rate_limit' "$(cat "$W/gh-api.log")" 'graphql'
not_contains 'no probe is gh api rate_limit' "$(cat "$W/gh-api.log")" 'rate_limit'
: > "$W/gh-api.log"
HIMMEL_QUOTA_DIR="$gql_qd" GH_READ_ENV_ROOT="$W/noenv" STUB_GH_API_LOG="$W/gh-api.log" bash "$SUT" >/dev/null
api_calls="$(wc -l < "$W/gh-api.log" | tr -d '[:space:]')"
if [ "$api_calls" = 0 ]; then
    pass 'a tick under 170 s after the last reading costs no budget call'
else
    fail "a fresh quota.tsv must cost the tick no budget call (calls=$api_calls)"
fi
gql_ex_out="$(HIMMEL_QUOTA_DIR="$(qd ex)" GH_READ_ENV_ROOT="$W/noenv" STUB_GQL_OUT='HTTP/2.0 403 Forbidden\r\nX-Ratelimit-Remaining: 0\r\nX-Ratelimit-Reset: 1790000000\r\n\r\n' STUB_GQL_RC=1 bash "$SUT")"; gql_ex_rc=$?
if [ "$gql_ex_rc" -eq 0 ]; then
    contains 'an exhausted budget (gh exits 1, headers still printed) reads gql=0/<reset>' "$gql_ex_out" "gql=0/$gql_hm"
else
    fail "an exhausted budget must not fail the tick (rc=$gql_ex_rc)"
fi
gql_bad_out="$(HIMMEL_QUOTA_DIR="$(qd bad)" GH_READ_ENV_ROOT="$W/noenv" STUB_GQL_OUT='gh: connection refused\n' STUB_GQL_RC=1 bash "$SUT")"; gql_bad_rc=$?
if [ "$gql_bad_rc" -eq 0 ]; then
    contains 'unreadable headers read gql=? and never fail the tick' "$gql_bad_out" ' capacity=UNDERFILLED:7 gql=?'
else
    fail "unreadable gql headers must not fail the tick (rc=$gql_bad_rc)"
fi
gql_nores_out="$(HIMMEL_QUOTA_DIR="$(qd nores)" GH_READ_ENV_ROOT="$W/noenv" STUB_GQL_OUT='HTTP/2.0 200 OK\r\nX-Ratelimit-Remaining: 4321\r\n\r\n' bash "$SUT")"
contains 'a missing reset header reads gql=<remaining>/?' "$gql_nores_out" 'gql=4321/?'
gql_verbose="$(bash "$SUT" --verbose)"
contains '--verbose labels the graphql budget' "$gql_verbose" "gql: 4321/$gql_hm"
gql_burn="$(bash "$SUT" --burn --workers "$KP-111-legN61")"
case "$gql_burn" in
    *' burn=N61:'*" capacity=UNDERFILLED:7 gql=4321/$gql_hm "*) pass 'gql= keeps its slot under --burn with healthy orphan fields omitted' ;;
    *) fail "gql=/orphans= order under --burn (out='$gql_burn')" ;;
esac

mkdir -p "$W/readroot"
printf 'himmel_github_token_vm2=ghp_TICKTEST0123456789\n' > "$W/readroot/.env"  # gitleaks:allow fixture token
seed_rest() {
    local d="$1" main_rem="$2" read_rem="$3" now
    now="$(date +%s)"
    mkdir -p "$d"
    printf 'main\tgraphql\t4321\t5000\t1790000000\t%s\tok\nmain\tcore\t%s\t5000\t1790000000\t%s\tok\nread\tgraphql\t4321\t5000\t1790000000\t%s\tok\nread\tcore\t%s\t5000\t1790000000\t%s\tok\n' \
        "$now" "$main_rem" "$now" "$now" "$read_rem" "$now" > "$d/quota.tsv"
}
seed_rest "$W/q-rest" 4200 450
rest_out="$(HIMMEL_QUOTA_DIR="$W/q-rest" GH_READ_ENV_ROOT="$W/readroot" bash "$SUT")"
contains 'the tick shows the main token budget' "$rest_out" " rest-main=4200/5000@$gql_hm"
contains 'a read token at 9 % is flagged LOW' "$rest_out" " rest-read=450/5000@$gql_hm!LOW"
rest_v="$(HIMMEL_QUOTA_DIR="$W/q-rest" GH_READ_ENV_ROOT="$W/readroot" bash "$SUT" --verbose)"
contains '--verbose has one line per token, main' "$rest_v" "rest main: 4200/5000 reset $gql_hm"
contains '--verbose has one line per token, read with LOW' "$rest_v" "rest read: 450/5000 reset $gql_hm LOW"
seed_rest "$W/q-rest-ok" 4200 4000
rest_ok="$(HIMMEL_QUOTA_DIR="$W/q-rest-ok" GH_READ_ENV_ROOT="$W/readroot" bash "$SUT")"
case "$rest_ok" in *LOW*) fail "healthy budgets must not be flagged LOW (out='$rest_ok')" ;; *) pass 'healthy budgets carry no LOW flag' ;; esac

cat > "$W/ps-orphan.txt" <<FIX
    1     0 40-00:00:01 /sbin/init
  101     1    05:00:00 claude --model claude-sonnet-5 -n ${KP}-111-legN61 work
  201   101    02:10:05 /usr/bin/zsh -c source /home/u/.claude/shell-snapshots/snapshot-zsh-1-a.sh 2>/dev/null || true && eval 'until false; do sleep 10; done'
FIX
orph_out="$(PS_FIXTURE="$W/ps-orphan.txt" bash "$SUT")"; orph_rc=$?
orph_out="$(printf '%s\n' "$orph_out" | sed 's/ reads=[^ ]*//')"
if [ "$orph_rc" -eq 0 ]; then
    contains 'a stale wrapper under a live session surfaces as orphans=<name>:<n>/<m>m, last on the line' "$orph_out" " gql=4321/$gql_hm orphans=${KP}-111-legN61:1/130m"
else
    fail "an orphan inventory must not fail the tick (rc=$orph_rc)"
fi
contains '--verbose labels the orphan inventory' "$(PS_FIXTURE="$W/ps-orphan.txt" bash "$SUT" --verbose)" 'orphans: '"$KP"'-111-legN61:1/130m'
: > "$W/ps-empty.txt"
contains 'an unreadable process table reads orphans=? and never fails the tick' "$(PS_FIXTURE="$W/ps-empty.txt" bash "$SUT")" ' orphans=?'
}

live_state_rows() {
l191=''"$KP"'-3269-N191-scorecard-discovery-2026-09-20-RESUME'
l192=''"$KP"'-3273-stop-queue-race-leg192-2026-09-20-RESUME'
printf '%s\n' '# worker' '- LIVE — working' > "$W/handover/$l191.md"
printf '%s\n' '# worker' '- LIVE — working' > "$W/handover/$l192.md"
mkcmdline 120 claude --model claude-sonnet-5 --autocompact 200000 -n $KP-3269-N191-scorecard-discovery work
mkcmdline 121 claude --model claude-sonnet-5 --autocompact 200000 -n $KP-3273-N192-stop-queue-race work
mk_pgrep_x "$W/bin-3277" 120 121
t3277() { PATH="$W/bin-3277:$PATH" bash "$SUT" --workers "$1"; }

# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
printf '%s\n' '# chief' '' '## Live state' '' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`, `N192:J-N192-3d4e5f:tok-192:121`' 'queue: none' 'last GO: none' 'acked: none' \
    > "$W/handover/chief.md"
o3277="$(t3277 "$l191 $l192")"
contains 'a template-pattern doc and a canonical doc both resolve to N<k>' "$o3277" 'workers=N191:FRESH,N192:FRESH'
contains 'both live workers are counted in procs=' "$o3277" 'procs=2'
contains 'both live workers are bucketed in models=' "$o3277" 'models=sonnet:2'
contains 'a legs: line written per chief-template.md reports no drift' "$o3277" 'livestate=ok'
case "$o3277" in
    *DRIFT*|*'procs=0'*) fail 'the shift-N pair must read neither DRIFT nor procs=0' ;;
    *) pass 'the shift-N pair must read neither DRIFT nor procs=0' ;;
esac
contains 'each doc counts only its own session' "$(t3277 "$l192")" 'procs=1'

printf '%s\n' '# worker' '- LIVE — working' > "$W/handover/${KP}-9-odd-name-2026-09-20-RESUME.md"
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
printf '%s\n' '# chief' '' '## Live state' '' \
    'workers: `'"$KP"'-9-odd-name-2026-09-20-RESUME:n:t:1` (odd doc, see `'"$KP"'-9-odd-name`)' 'queue: none' 'last GO: none' 'acked: none' \
    > "$W/handover/chief.md"
contains 'a hyphenated label span parses, trailing backticked prose and all' "$(t3277 "$KP-9-odd-name-2026-09-20-RESUME")" 'livestate=ok'

# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
printf '%s\n' '# chief' '' '## Live state' '' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`, `N199:J-N199-aaaaaa:tok-199:1`' 'queue: none' 'last GO: none' 'acked: none' \
    > "$W/handover/chief.md"
stale3277="$(t3277 "$l191 $l192")"
contains 'a genuinely stale Live state still reports DRIFT' "$stale3277" 'livestate=DRIFT:N192 '
contains 'a Live-state worker the arm omits reads workerset=unarmed, not DRIFT' "$stale3277" 'workerset=STALE:unarmed=N199'
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
printf '%s\n' '# chief' '' '## Live state' '' \
    'workers: `'"$KP"'-9-odd-name-2026-09-20-RESUME:n:t:1`, `'"$KP"'-8-gone-2026-09-20-RESUME:n:t:2`' 'queue: none' 'last GO: none' 'acked: none' \
    > "$W/handover/chief.md"
printf '%s\n' '# worker' '- LIVE — working' > "$W/handover/${KP}-8-gone-2026-09-20-RESUME.md"
contains 'a stale hyphenated label is still DRIFT, not silently dropped' "$(t3277 "$KP-9-odd-name-2026-09-20-RESUME $KP-8-gone-2026-09-20-RESUME")" "livestate=DRIFT:$KP-8-gone-2026-09-20-RESUME"

# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
printf '%s\n' '# chief' '' '## Live state' '' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`, `N192:J-N192-3d4e5f:tok-192:121` (each entry is `<worker>:<nonce>:<lock-token>:<pid>`; the `legs:` key, see `'"$KP"'-9`, and `see: this` are prose)' 'queue: none' 'last GO: none' 'acked: none' \
    > "$W/handover/chief.md"
o3280="$(t3277 "$l191 $l192")"
contains 'a backticked non-entry token on the legs: line is not a phantom worker' "$o3280" 'livestate=ok'
case "$o3280" in
    *DRIFT*|*MALFORMED*) fail "prose tokens on the legs: line must read neither DRIFT nor MALFORMED (${KP}-3280) ($o3280)" ;;
    *) pass 'prose tokens on the legs: line must read neither DRIFT nor MALFORMED' ;;
esac

# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
printf '%s\n' '# chief' '' '## Live state' '' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`, `N192:J-N192-3d4e5f:tok-192:121` (last tick `procs:2`, `bank:5h30`, was `livestate=DRIFT:N192`; `N191` reported LIVE)' 'queue: none' 'last GO: none' 'acked: none' \
    > "$W/handover/chief.md"
q3280="$(t3277 "$l191 $l192")"
contains 'quoted tick fields on the legs: line are prose, not entries' "$q3280" 'livestate=ok'
case "$q3280" in
    *DRIFT*|*MALFORMED*) fail "a non-label colon span must read neither DRIFT nor MALFORMED (${KP}-3280) ($q3280)" ;;
    *) pass 'a non-label colon span must read neither DRIFT nor MALFORMED' ;;
esac

# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
printf '%s\n' '# chief' '' '## Live state' '' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`, `N199:J-N199-aaaaaa:tok-199:1` (the `legs:` key)' 'queue: none' 'last GO: none' 'acked: none' \
    > "$W/handover/chief.md"
stale3280="$(t3277 "$l191 $l192")"
contains 'a stale Live state with prose on the line is DRIFT naming only real workers' "$stale3280" 'livestate=DRIFT:N192 '
contains 'the unarmed worker is named, with no phantom worker beside it' "$stale3280" 'workerset=STALE:unarmed=N199'

# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
printf '%s\n' '# chief' '' '## Live state' '' \
    'workers: `N191:J-N191-0a1b2c:tok-191`, `N192:J-N192-3d4e5f:tok-192:121`' 'queue: none' 'last GO: none' 'acked: none' \
    > "$W/handover/chief.md"
m3280="$(t3277 "$l191 $l192")"
contains 'a 3-field span reads MALFORMED naming its worker' "$m3280" 'livestate=MALFORMED:N191 '
case "$m3280" in
    *'livestate=ok'*|*DRIFT*) fail "a malformed span must read neither ok nor DRIFT (${KP}-3280) ($m3280)" ;;
    *) pass 'a malformed span must read neither ok nor DRIFT' ;;
esac
case "$m3280" in
    *J-N191-0a1b2c*|*tok-191*) fail 'MALFORMED must not print the span, which carries a nonce and lock token' ;;
    *) pass 'MALFORMED must not print the span, which carries a nonce and lock token' ;;
esac
for bad in 'N191:' 'N191:J-N191-0a1b2c' 'N191:J-N191-0a1b2c:tok-191:120:extra' 'N191::tok-191:120' 'N191:J-N191-0a1b2c::120' 'N191:J-N191-0a1b2c:tok-191:'; do
    printf '%s\n' '# chief' '' '## Live state' '' \
        "workers: \`$bad\`, \`N192:J-N192-3d4e5f:tok-192:121\`" 'queue: none' 'last GO: none' 'acked: none' \
        > "$W/handover/chief.md"
    contains "malformed span '$bad' reads MALFORMED, not ok" "$(t3277 "$l191 $l192")" 'livestate=MALFORMED:N191 '
done
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
printf '%s\n' '# chief' '' '## Live state' '' \
    'workers: `N191:J-N191-0a1b2c:tok-191`, `N199:J-N199-aaaaaa:tok-199:1`' 'queue: none' 'last GO: none' 'acked: none' \
    > "$W/handover/chief.md"
contains 'a malformed span and a stale worker both surface' "$(t3277 "$l191 $l192")" 'livestate=MALFORMED:N191;DRIFT:N192 '

wrap_case() {
    local desc="$1" want="$2" out
    shift 2
    printf '%s\n' '# chief' '' '## Live state' '' "$@" > "$W/handover/chief.md"
    out="$(t3277 "$l191 $l192")"
    contains "$desc: both locks are held (precondition)" "$out" 'workers=N191:FRESH,N192:FRESH'
    contains "$desc" "$out" "$want"
}
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
wrap_case 'a second legs: line is read' 'livestate=ok ' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`' \
    'workers: `N192:J-N192-3d4e5f:tok-192:121`' 'queue: none' 'last GO: none' 'acked: none'
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
wrap_case 'an indented continuation line is read' 'livestate=ok ' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`' \
    '  `N192:J-N192-3d4e5f:tok-192:121`' 'queue: none' 'last GO: none' 'acked: none'
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
wrap_case 'an unindented continuation line is read' 'livestate=ok ' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`,' \
    '`N192:J-N192-3d4e5f:tok-192:121` (wrapped by hand)' 'queue: none' 'last GO: none' 'acked: none'
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
wrap_case 'a wrapped block ended by a blank line is read' 'livestate=ok ' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`' \
    '  `N192:J-N192-3d4e5f:tok-192:121`' '' 'queue: none' 'last GO: none' 'acked: none'
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
wrap_case 'a malformed span on a continuation line reads MALFORMED' 'livestate=MALFORMED:N192 ' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`' \
    '  `N192:J-N192-3d4e5f:tok-192`' 'queue: none' 'last GO: none' 'acked: none'
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
wrap_case 'a worker on a continuation line the arm omits reads workerset=unarmed' 'workerset=STALE:unarmed=N199' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`, `N192:J-N192-3d4e5f:tok-192:121`' \
    '  `N199:J-N199-aaaaaa:tok-199:1`' 'queue: none' 'last GO: none' 'acked: none'
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
wrap_case 'a span after the blank line is not an entry (detail bullets may quote one)' 'livestate=DRIFT:N192 ' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`' '' \
    '- N192 detail: `N192:J-N192-3d4e5f:tok-192:121`' 'queue: none' 'last GO: none' 'acked: none'
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
wrap_case 'a span on the next field: line is not an entry' 'livestate=DRIFT:N192 ' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`' \
    'queue: '"$KP"'-1 (`N192:J-N192-3d4e5f:tok-192:121`)' 'last GO: none' 'acked: none'
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
wrap_case 'prose bullets directly under legs: (no blank line) are not entries or MALFORMED' 'livestate=ok ' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`, `N192:J-N192-3d4e5f:tok-192:121`' \
    '- **N192** BLOCKED — see `stuck-playbook.md:408`, `tick.sh:234`, worktree `.claude/worktrees/fix+'"$kp"'-3273-stop-queue-race`, head `798a4bda26487e04140d0b7aee715be51c7e7247`' \
    'queue: none' 'last GO: none' 'acked: none'
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
wrap_case 'a seeded stub with a decisions: pointer reads no MALFORMED' 'livestate=ok ' \
    '> **Authority-bearing state, not a summary.** One `<worker>:<nonce>:<lock-token>:<pid>` span per worker.' \
    '> Format and optional fields: `chief-sections/live-state.md`.' '' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120` `N192:J-N192-3d4e5f:tok-192:121`' \
    'queue: none' 'last GO: none' 'acked: none' 'board: none yet' 'tracker: none' \
    'decisions: specs/decisions/chief-decisions-2026-10-20.md (latest #91)'
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
wrap_case 'a .md:line cite on the legs: line is prose, not a malformed worker' 'livestate=ok ' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`, `N192:J-N192-3d4e5f:tok-192:121` (see `stuck-playbook.md:408`)' \
    'queue: none' 'last GO: none' 'acked: none'
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
wrap_case 'a .sh:line cite on the legs: line is prose' 'livestate=ok ' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`, `N192:J-N192-3d4e5f:tok-192:121` (see `tick.sh:234`)' \
    'queue: none' 'last GO: none' 'acked: none'
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
wrap_case 'a worktree path and a bare sha on the legs: line are prose' 'livestate=ok ' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`, `N192:J-N192-3d4e5f:tok-192:121` (worktree `.claude/worktrees/fix+'"$kp"'-3273-stop-queue-race`, head `798a4bda26487e04140d0b7aee715be51c7e7247`)' \
    'queue: none' 'last GO: none' 'acked: none'
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
wrap_case 'a worker-doc .md:line cite on the legs: line is prose' 'livestate=ok ' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`, `N192:J-N192-3d4e5f:tok-192:121` (see `'"$KP"'-3273-N192-stop-queue-race-2026-09-20-RESUME.md:12`)' \
    'queue: none' 'last GO: none' 'acked: none'
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
wrap_case 'all four cite shapes together on the legs: line are prose' 'livestate=ok ' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`, `N192:J-N192-3d4e5f:tok-192:121` (`stuck-playbook.md:408`, `tick.sh:234`, `.claude/worktrees/fix+'"$kp"'-3273-stop-queue-race`, `798a4bda26487e04140d0b7aee715be51c7e7247`)' \
    'queue: none' 'last GO: none' 'acked: none'
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
wrap_case 'a truncated entry under a real label still reads MALFORMED beside a .md cite' 'livestate=MALFORMED:N199 ' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`, `N192:J-N192-3d4e5f:tok-192:121`, `N199:O-N199-9a03e6f1:120` (see `stuck-playbook.md:408`)' \
    'queue: none' 'last GO: none' 'acked: none'
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
wrap_case 'a truncated entry under a real label reads MALFORMED with no cite on the line' 'livestate=MALFORMED:N199 ' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`, `N192:J-N192-3d4e5f:tok-192:121`, `N199:O-N199-9a03e6f1:120`' \
    'queue: none' 'last GO: none' 'acked: none'
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
wrap_case 'a truncated entry under a lettered successor label still reads MALFORMED' 'livestate=MALFORMED:N38b ' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`, `N192:J-N192-3d4e5f:tok-192:121`, `N38b:O-N38b-9a03e6f1:120` (see `chief-template.md:105`)' \
    'queue: none' 'last GO: none' 'acked: none'
for marker in '- ' '* ' '+ ' '1. ' '  - ' '> ' '# '; do
    # shellcheck disable=SC2016  # backtick worker spans, literal fixture text
    wrap_case "a '$marker' line ends the block" 'livestate=DRIFT:N192 ' \
        'workers: `N191:J-N191-0a1b2c:tok-191:120`' \
        "${marker}N192 detail: \`N192:J-N192-3d4e5f:tok-192:121\`" 'queue: none' 'last GO: none' 'acked: none'
done
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
wrap_case 'a one-line block with prose still reads ok' 'livestate=ok ' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`, `N192:J-N192-3d4e5f:tok-192:121` (the `legs:` key)' 'queue: none' 'last GO: none' 'acked: none'

mk_pgrep_x "$W/bin-3277-none" 103
g3277="$(PATH="$W/bin-3277-none:$PATH" bash "$SUT" --workers "$l191 $l192")"
contains 'held workers matching no census row read procs=unknown' "$g3277" 'procs=unknown'
contains 'held workers matching no census row read models=unknown' "$g3277" 'models=unknown'
case "$g3277" in
    *'procs=0'*|*'models=none'*) fail 'a matched-nothing filter must not render procs=0 / models=none' ;;
    *) pass 'a matched-nothing filter must not render procs=0 / models=none' ;;
esac
mk_pgrep_x "$W/bin-3277-half" 120
half3277="$(PATH="$W/bin-3277-half:$PATH" bash "$SUT" --workers "$l191 $l192")"
contains 'one live + one dead held worker reads a count plus the named unmatched worker' "$half3277" 'procs=1,unmatched=N192 '
contains 'one live + one dead held worker still buckets the live model' "$half3277" 'models=sonnet:1 '
l194=''"$KP"'-3277-tick-worker-identity-legN194-2026-09-20-RESUME'
printf '%s\n' '# worker' '- LIVE — working' > "$W/handover/$l194.md"
mkcmdline 123 claude --model claude-sonnet-5 --autocompact 200000 -n $KP-3277-N194-tick-worker-identity work
mk_pgrep_x "$W/bin-3277-194" 123
o194="$(PATH="$W/bin-3277-194:$PATH" bash "$SUT" --workers "$l194")"
contains 'a -legN<k>- doc with -worker- in its slug resolves to N<k> and its session is counted' "$o194" 'workers=N194:FRESH'
contains 'a -legN<k>- doc is counted in procs= against the <TICKET>-N<k>-<slug> session' "$o194" 'procs=1 '
mkcmdline 122 claude --model claude-sonnet-5 --autocompact 200000 -n $KP-3269-worker-of-scorecard work
mk_pgrep_x "$W/bin-3277-odd" 122
contains 'a live session under an underivable name reads procs=unknown' "$(PATH="$W/bin-3277-odd:$PATH" bash "$SUT" --workers "$l191")" 'procs=unknown'
not_contains 'a wrapped (FREE) worker with no session omits the zero procs count' "$(PATH="$W/bin-3277-none:$PATH" bash "$SUT" --workers "$KP-7-N77-wrapped-2026-09-20-RESUME" 2>/dev/null)" 'procs='
}

template_and_owner_rows() {
tpl3287="$HERE/../../../docs/handover/chief-template.md"
awk '/^## Live state$/ { keep = 1 } /^## Compact instructions$/ { keep = 0 } keep' "$tpl3287" > "$W/handover/chief.md"
contains 'the template Live state section was extracted' "$(cat "$W/handover/chief.md")" 'workers: '
o3287="$(bash "$SUT" --workers '')"
contains 'the chief template'"'"'s own legs: placeholder reads livestate=ok on a chief with no workers' "$o3287" 'livestate=ok '
case "$o3287" in
    *MALFORMED*|*DRIFT*) fail "the template placeholder must read neither MALFORMED nor DRIFT (${KP}-3287) ($o3287)" ;;
    *) pass 'the template placeholder must read neither MALFORMED nor DRIFT' ;;
esac
tick3287="$(grep -F '| tick |' "$HERE/../../../docs/handover/chief-sections/monitors.md")"
step3287="$(awk '/^10\. / { keep = 1 } /^11\. / { keep = 0 } keep' "$tpl3287")"
contains 'the tick row runs inside the step-10 waiter' "$tick3287" 'Runs inside the step-10 waiter'
case "$tick3287" in
    *'re-arms on each expiry notice'*) fail 'the tick row no longer arms a Monitor re-arm loop' ;;
    *) pass 'the tick row no longer arms a Monitor re-arm loop' ;;
esac
contains 'ACTION ZERO step 10 starts chief-wait.sh' "$step3287" 'chief-wait.sh'
contains 'ACTION ZERO step 10 retains the default one-shot arm' "$step3287" 'run_in_background: true'
contains 'ACTION ZERO step 10 documents the gated Monitor stream arm' "$step3287" '--stream --since prev-arm'
contains 'ACTION ZERO step 10 says how to verify the waiter is live' "$step3287" '<inbox>.wait'
case "$tick3287$step3287" in
    *'60 min'*) fail 'neither the tick row nor step 10 may still say 60 min' ;;
    *) pass 'neither the tick row nor step 10 may still say 60 min' ;;
esac
contains 'the --workers example uses absolute paths' "$tick3287" '--workers "<state dir>/<leg1>.md <state dir>/<leg2>.md"'
contains 'the row says why bare worker doc names fail' "$tick3287" 'resolves against the handover ROOT'
mkdir -p "$W/handover/bucket3287"
l3287=''"$KP"'-3287-N287-bucketed-2026-09-20-RESUME.md'
printf '%s\n' '# worker' '- LIVE — working' > "$W/handover/bucket3287/$l3287"
contains 'an absolute --workers path to a bucketed worker doc resolves, not NOTFOUND' "$(bash "$SUT" --workers "$W/handover/bucket3287/$l3287")" 'workers=N287:FREE'
contains 'a bare --workers name of a bucketed worker doc reads NOTFOUND' "$(bash "$SUT" --workers "$l3287" 2>/dev/null)" 'workers=N287:NOTFOUND'
next3287="$(grep -F '/chief next --doc' "$tpl3287")"
contains "the /chief next line quotes --model" "$next3287" "--model '{{MODEL}}'"
case "$next3287" in
    *'--model {{MODEL}}'*) fail 'the /chief next line must not carry an unquoted --model {{MODEL}}' ;;
    *) pass 'the /chief next line must not carry an unquoted --model {{MODEL}}' ;;
esac

w3293="${KP}-3300-N300-wrapped-2026-09-20-RESUME"
a3293="${KP}-3301-N301-alpha-2026-09-20-RESUME"
printf '%s\n' '# worker' '- 12:00 LIVE — working' '- 12:30 WRAPPED — released' > "$W/handover/$w3293.md"
printf '%s\n' '# worker' '- 12:00 LIVE — working' > "$W/handover/$a3293.md"
mkcmdline 130 claude --model claude-sonnet-5 --autocompact 200000 -n $KP-3301-N301-alpha work
mkcmdline 131 claude --model claude-opus-5 --autocompact 200000 -n $KP-3302-N302-beta work
mkcmdline 132 claude --model claude-sonnet-5 --autocompact 200000 -n $KP-3303-N303-gamma work
mkcmdline 133 claude --model claude-opus-5 -n HIMMEL-nextleg-2026-09-20R-chief work
mk_pgrep_x "$W/bin-3293" 130 131 132 133
t3293() { PATH="$W/bin-3293:$PATH" bash "$SUT" --workers "$1"; }
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
printf '%s\n' '# chief' '' '## Live state' '' \
    'workers: `N301:J-N301-0a1b2c:tok-301:130`, `N302:J-N302-3d4e5f:tok-302:131`, `N303:J-N303-6a7b8c:tok-303:132`' 'queue: none' 'last GO: none' 'acked: none' \
    > "$W/handover/chief.md"
o3293="$(t3293 "$W/handover/$w3293.md $W/handover/$a3293.md")"
contains 'a worker dispatched after the arm is not livestate=DRIFT' "$o3293" 'livestate=ok '
case "$o3293" in
    *DRIFT*) fail "a stale arm must not read as worker DRIFT (${KP}-3293) ($o3293)" ;;
    *) pass 'a stale arm must not read as worker DRIFT' ;;
esac
contains 'the disagreement is reported as an input problem, both directions' "$o3293" 'workerset=STALE:unarmed=N302+N303;unlisted=N300'
contains 'live workers outside the arm are surfaced in procs=, not dropped' "$o3293" 'procs=1,unwatched=N302+N303 '
contains 'a wrapped worker reads WRAPPED, distinct from a lost lock' "$o3293" 'workers=N300:WRAPPED,N301:FRESH '
p3293="$(printf '%s\n' "$o3293" | sed -E 's/.* procs=([^ ]*) .*/\1/')"
case "$p3293" in
    *N301*|*N300*|*nextleg*|*chief*) fail "the armed worker and the chief must not read unwatched (${KP}-3293) ($p3293)" ;;
    *) pass 'the armed worker and the chief session are not unwatched' ;;
esac
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
printf '%s\n' '# chief' '' '## Live state' '' \
    'workers: `N300:J-N300-aaaaaa:tok-300:1`, `N302:J-N302-3d4e5f:tok-302:131`' 'queue: none' 'last GO: none' 'acked: none' \
    > "$W/handover/chief.md"
d3293="$(t3293 "$W/handover/$w3293.md $W/handover/$a3293.md")"
contains 'an armed wrapped worker Live state still names is DRIFT' "$d3293" 'livestate=DRIFT:N300,N301 '
contains 'a Live-state worker outside the arm is unarmed, not drift, beside real drift' "$d3293" 'workerset=STALE:unarmed=N302'
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
printf '%s\n' '# chief' '' '## Live state' '' \
    'workers: `N301:J-N301-0a1b2c:tok-301:130`, `N302:J-N302-3d4e5f:tok-302:131`, `N303:J-N303-6a7b8c:tok-303:132`' 'queue: none' 'last GO: none' 'acked: none' \
    > "$W/handover/chief.md"
n3293="$(PATH="$W/bin-3293:$PATH" bash "$SUT" --workers '')"
contains 'no --workers: every Live-state worker is unarmed, none is DRIFT' "$n3293" 'livestate=ok '
contains 'no --workers: legset names all three as unarmed' "$n3293" 'workerset=STALE:unarmed=N301+N302+N303'
contains 'no --workers: procs=unknown still surfaces the live workers' "$n3293" 'procs=unknown,unwatched=N301+N302+N303 '
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
printf '%s\n' '# chief' '' '## Live state' '' \
    'workers: `N301:J-N301-0a1b2c:tok-301:130`' 'queue: none' 'last GO: none' 'acked: none' \
    > "$W/handover/chief.md"
agree3293="$(t3293 "$W/handover/$a3293.md")"
contains 'an arm that agrees with Live state reads workerset=ok' "$agree3293" 'workerset=ok'
contains 'an agreeing arm still surfaces the live workers outside it' "$agree3293" 'procs=1,unwatched=N302+N303 '
printf '%s\n' '# chief' '' 'no Live state section in this doc at all' > "$W/handover/chief.md"
contains 'a chief doc with no Live state section reads workerset=unknown' "$(t3293 "$W/handover/$a3293.md")" 'workerset=unknown'

r8424="${KP}-8304-N4304b-resumed-2026-10-31-RESUME"
printf '%s\n' '# worker' '- 12:00 LIVE — working' > "$W/handover/$r8424.md"
printf '%s\n' '# chief' '' 'no Live state section in this doc at all' > "$W/handover/chief.md"
mkcmdline 140 claude --model claude-sonnet-5 --autocompact 200000 -n $KP-8304-N4304-resumed-2026-10-31-RESUME work
mk_pgrep_x "$W/bin-8424" 140
o8424="$(PATH="$W/bin-8424:$PATH" bash "$SUT" --workers "$W/handover/$r8424.md")"
contains '8424: a live <orig label>-RESUME session counts as the worker process (procs=1)' "$o8424" ' procs=1 '
contains '8424: the resumed worker reads FRESH' "$o8424" 'workers=N4304b:FRESH '
rm -rf "$W/proc/140"
mkcmdline 141 claude --model claude-sonnet-5 --autocompact 200000 -n "$r8424" work
mk_pgrep_x "$W/bin-8424" 141
o8424="$(PATH="$W/bin-8424:$PATH" bash "$SUT" --workers "$W/handover/$r8424.md")"
contains '8424: a live full-doc-stem session counts as the worker process (procs=1)' "$o8424" ' procs=1 '
rm -rf "$W/proc/141"
mkcmdline 142 claude --model claude-sonnet-5 --autocompact 200000 -n $KP-8304-N4399-other-2026-10-31-RESUME work
mk_pgrep_x "$W/bin-8424" 142
o8424="$(PATH="$W/bin-8424:$PATH" bash "$SUT" --workers "$W/handover/$r8424.md")"
contains '8424: an unrelated -RESUME session stays unwatched' "$o8424" 'unwatched=N4399'
rm -rf "$W/proc/142"

mkcmdline 134 claude --model claude-opus-5 -n other-chief work
mk_pgrep_x "$W/bin-7811" 130 131 132 133 134
printf 'HOME=/x\0HIMMEL_CONSOLE_NAME=other-chief\0' > "$W/proc/131/environ"
printf 'HOME=/x\0HIMMEL_CONSOLE_NAME=chief\0' > "$W/proc/132/environ"
o7811="$(PATH="$W/bin-7811:$PATH" bash "$SUT" --doc "$W/handover/chief.md" --workers "$W/handover/$a3293.md")"
contains "(7811) another live chief's worker is not unwatched, this chief's is" "$o7811" 'procs=1,unwatched=N303 '
mkcmdline 135 claude --model claude-opus-5 -n chief work
mk_pgrep_x "$W/bin-7811b" 130 131 132 133 134 135
o7811="$(PATH="$W/bin-7811b:$PATH" bash "$SUT" --doc "$W/handover/chief.md" --workers "$W/handover/$a3293.md")"
contains "(7811) this chief's own worker stays unwatched while this chief is a live session" "$o7811" 'unwatched=N303 '
rm -f "$W/proc/135/cmdline"
printf 'HOME=/x\0HIMMEL_CONSOLE_NAME=gone-chief\0' > "$W/proc/131/environ"
o7811="$(PATH="$W/bin-7811:$PATH" bash "$SUT" --doc "$W/handover/chief.md" --workers "$W/handover/$a3293.md")"
contains '(7811) a worker whose named chief is gone stays unwatched (inherited)' "$o7811" 'procs=1,unwatched=N302+N303 '
rm -f "$W/proc/131/environ" "$W/proc/132/environ" "$W/proc/134/cmdline"
o7811="$(PATH="$W/bin-3293:$PATH" bash "$SUT" --doc "$W/handover/chief.md" --workers "$W/handover/$a3293.md")"
contains '(7811) a worker with no readable owner stays unwatched (fail open)' "$o7811" 'procs=1,unwatched=N302+N303 '

mkdir -p "$W/other-root"
printf 'HOME=/x\0HANDOVER_DIR=%s\0' "$W/other-root" > "$W/proc/131/environ"
printf 'HOME=/x\0HANDOVER_DIR=%s/\0' "$W/handover" > "$W/proc/132/environ"
o11717="$(PATH="$W/bin-3293:$PATH" bash "$SUT" --workers "$W/handover/$a3293.md")"
contains '(11717) a session under another handover root (a suite stub) is not unwatched' "$o11717" 'procs=1,unwatched=N303 '
contains '(11717) a real unregistered worker under this root still raises unwatched' "$o11717" 'unwatched=N303 '
rm -f "$W/proc/131/environ" "$W/proc/132/environ"
o11717="$(PATH="$W/bin-3293:$PATH" bash "$SUT" --workers "$W/handover/$a3293.md")"
contains '(11717) a worker with no readable HANDOVER_DIR stays unwatched (fail open)' "$o11717" 'procs=1,unwatched=N302+N303 '
}

tail_and_postmortem_rows() {
d3305="$W/handover/$KP-3305-N305-resolved-2026-09-20-RESUME.md"
tail3305() {
    printf '%s\n' '# worker' '- 19:40 LIVE — working' "$@" > "$d3305"
    bash "$SUT" --workers "$d3305" 2>/dev/null | sed -E 's/.* tails=([^ ]*) .*/\1/'
}
open3305='- 19:51 FINDING premises refuted (the chief has not answered yet)'
res3305='- 19:52 RESOLVED — FINDING accepted by the chief, back to work'
contains 'an open FINDING still reads FINDING' "$(tail3305 "$open3305")" 'N305:FINDING'
contains 'a resolved FINDING reads RESOLVED, not FINDING' "$(tail3305 "$open3305" "$res3305")" 'N305:RESOLVED'
contains 'a LIVE bullet after the resolution reads LIVE' "$(tail3305 "$open3305" "$res3305" '- 20:05 LIVE — PR open, CI running')" 'N305:LIVE'
contains 'a second FINDING after a resolved one reads FINDING' "$(tail3305 "$open3305" "$res3305" '- 20:20 FINDING the base moved under the diff')" 'N305:FINDING'
contains 'RESOLVED before FINDING and LIVE reads RESOLVED' "$(tail3305 '- 20:10 RESOLVED FINDING, back to LIVE')" 'N305:RESOLVED'
contains 'LIVE before FINDING and RESOLVED reads LIVE, the leading marker' "$(tail3305 '- 20:10 LIVE again, FINDING RESOLVED')" 'N305:LIVE'
contains 'READY first reads READY though the text names BLOCKED' "$(tail3305 '- 20:30 READY 999 abc GREEN (was BLOCKED)')" 'N305:READY'
contains 'BLOCKED first reads BLOCKED though the text names READY' "$(tail3305 '- 20:30 BLOCKED cleared, now READY 999 abc GREEN')" 'N305:BLOCKED'
contains 'WRAPPED first reads WRAPPED though the text names READY' "$(tail3305 '- 21:00 WRAPPED — merged after READY and GO')" 'N305:WRAPPED'
contains 'UNRESOLVED is not the RESOLVED marker' "$(tail3305 '- 20:00 LIVE — 2 UNRESOLVED threads')" 'N305:LIVE'
contains 'a coined SHIPPED bullet is invisible to the tick' "$(tail3305 "$open3305" '- 20:05 SHIPPED to PR 999')" 'N305:FINDING'
contains 'a LIVE bullet is how a worker between GREEN and READY reports' "$(tail3305 "$open3305" '- 20:05 LIVE — SHIPPED to PR 999, watching CI')" 'N305:LIVE'
repo3305="$(cd "$HERE/../../.." && pwd)"
for pref3305 in worker-preface.md worker-preface-claudex.md; do
    # shellcheck disable=SC2016  # backtick-quoted marker, literal doc text
    contains "$pref3305 tells a worker to report RESOLVED" "$(cat "$repo3305/docs/handover/$pref3305")" '`RESOLVED`'
done
# shellcheck disable=SC2016  # backtick-quoted markers, literal doc text
contains 'worker-preface.md says SHIPPED and MERGED are not markers' "$(cat "$repo3305/docs/handover/worker-preface.md")" '`SHIPPED` and `MERGED` are deliberately not in the'

d3393="$W/handover/${KP}-3393-N393-leading-token-2026-09-21-RESUME.md"
tail3393() {
    printf '%s\n' '# worker' '- 23:00 LIVE — working' "$@" > "$d3393"
    bash "$SUT" --workers "$d3393" 2>/dev/null | sed -E 's/.* tails=([^ ]*) .*/\1/'
}
contains 'a LIVE bullet saying "not a FINDING" reads LIVE' "$(tail3393 '- 23:47 LIVE — PR 1 open. Judgment call, not a FINDING: the ticket says so')" 'N393:LIVE'
contains 'a LIVE bullet that mentions READY reads LIVE' "$(tail3393 '- 23:47 LIVE — send READY at green')" 'N393:LIVE'
contains 'a LIVE bullet that mentions BLOCKED and WRAPPED reads LIVE' "$(tail3393 '- 23:47 LIVE — was BLOCKED, then WRAPPED nothing')" 'N393:LIVE'
contains 'a leading PARKED-BANK reads PARKED-BANK, not the earlier LIVE' "$(tail3393 '- 23:47 PARKED-BANK — committed, waiting for RESUME')" 'N393:PARKED-BANK'
contains 'a leading PARKED-USAGE reads PARKED-USAGE, not the earlier LIVE' "$(tail3393 '- 23:47 PARKED-USAGE — committed, waiting for RESUME')" 'N393:PARKED-USAGE'
contains 'a leading FINDING still reads FINDING' "$(tail3393 '- 23:47 FINDING — needs a ruling')" 'N393:FINDING'
contains 'a FINDING retired by a leading RESOLVED reads RESOLVED' "$(tail3393 '- 23:47 FINDING — needs a ruling' '- 23:50 RESOLVED — ruled, back to work')" 'N393:RESOLVED'
contains 'a leading RESOLVED that names FINDING and LIVE reads RESOLVED' "$(tail3393 '- 23:50 RESOLVED — FINDING accepted, back to LIVE')" 'N393:RESOLVED'
contains 'a bullet without a time still reads its leading marker' "$(tail3393 '- FINDING — no time stamp')" 'N393:FINDING'
contains 'a bold leading marker reads as that marker' "$(tail3393 '- **WRAPPED.** merged, lock released')" 'N393:WRAPPED'
contains 'a bullet leading with prose is invisible to the tick' "$(tail3393 '- 23:47 FINDING — needs a ruling' '- 23:48 Sent the FINDING to the chief, will report READY once it rules')" 'N393:FINDING'
contains 'a marker glued to a longer word is not a marker' "$(tail3393 '- 23:47 FINDINGS pending, no marker here')" 'N393:LIVE'

sha6154=0123456789abcdef0123456789abcdef01234567
contains 'a LIVE bullet "holding at READY" reads READY' "$(tail3393 '- 23:47 LIVE — holding at READY for GO')" 'N393:READY'
contains 'a LIVE bullet naming READY <pr> <full head> reads READY' "$(tail3393 "- 23:47 LIVE — sent READY 3002 $sha6154 GREEN, waiting")" 'N393:READY'
contains 'a plain LIVE fix-pushed bullet stays LIVE' "$(tail3393 '- 23:47 LIVE — fix pushed')" 'N393:LIVE'
contains 'a WRAPPED bullet naming READY <pr> <head> stays WRAPPED' "$(tail3393 "- 23:47 WRAPPED — merged after READY 3002 $sha6154")" 'N393:WRAPPED'
contains 'a LIVE bullet "no longer holding at READY" stays LIVE' "$(tail3393 '- 23:47 LIVE — no longer holding at READY; fixing review findings')" 'N393:LIVE'
contains 'a LIVE bullet "not currently holding at READY" stays LIVE' "$(tail3393 '- 23:47 LIVE — not currently holding at READY; fixing findings')" 'N393:LIVE'
contains 'a LIVE bullet "no longer READY <pr> <head>" stays LIVE' "$(tail3393 "- 23:47 LIVE — no longer READY 3002 $sha6154; fixing findings")" 'N393:LIVE'
contains 'a LIVE bullet "nothing blocking, holding at READY" reads READY' "$(tail3393 '- 23:47 LIVE — nothing blocking, holding at READY for GO')" 'N393:READY'
contains 'a LIVE bullet "cannot send READY <pr> <head> yet" stays LIVE' "$(tail3393 "- 23:47 LIVE — cannot send READY 3002 $sha6154 yet: CI red")" 'N393:LIVE'
contains 'a LIVE bullet "Holding at READY" (capitalised) reads READY' "$(tail3393 '- 23:47 LIVE — Holding at READY for GO')" 'N393:READY'
contains 'a LIVE bullet "never READY <pr> <head>" stays LIVE' "$(tail3393 "- 23:47 LIVE — never READY 3002 $sha6154 on this head")" 'N393:LIVE'
contains 'a LIVE bullet "without READY" stays LIVE' "$(tail3393 '- 23:47 LIVE — without holding at READY, fixing')" 'N393:LIVE'
contains 'a LIVE bullet "isn'"'"'t holding at READY" stays LIVE' "$(tail3393 "- 23:47 LIVE — isn't holding at READY, fixing")" 'N393:LIVE'
contains 'a newer prose-leading bullet naming holding at READY does not promote the earlier LIVE' "$(tail3393 '- 23:48 Still holding at READY, waiting on the chief')" 'N393:LIVE'
contains 'READY held then a newer plain LIVE bullet reads LIVE' "$(tail3393 '- 23:47 LIVE — holding at READY for GO' '- 23:50 LIVE — fixing a review finding')" 'N393:LIVE'

cat > "$W/redmain-probe" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' 'red-main run 900 #102 scripts/test-b.sh suite in its impacted list: yes' 'red-main run 900 #101 scripts/test-c.sh suite in its impacted list: no'
STUB
out="$(TICK_REDMAIN_PROBE="$W/redmain-probe" bash "$SUT")"
contains 'a red main run prints its yes postmortem line as an ACTION row' "$out" 'ACTION red-main-postmortem red-main run 900 #102 scripts/test-b.sh suite in its impacted list: yes'
contains 'a red main run prints its no postmortem line as an ACTION row' "$out" 'ACTION red-main-postmortem red-main run 900 #101 scripts/test-c.sh suite in its impacted list: no'
out="$(TICK_REDMAIN_PROBE="$W/redmain-probe" bash "$SUT" --verbose)"
contains 'verbose shows the postmortem lines' "$out" 'red-main postmortem: red-main run 900 #102 scripts/test-b.sh suite in its impacted list: yes'
out="$(TICK_REDMAIN_PROBE="$W/no-redmain-probe" bash "$SUT")"
if grep -Fq 'red-main' <<< "$out"; then fail 'a missing probe printed a postmortem row'; else pass 'a missing probe prints no postmortem row'; fi
printf '#!/usr/bin/env bash\nexit 1\n' > "$W/redmain-bad"
out="$(TICK_REDMAIN_PROBE="$W/redmain-bad" bash "$SUT")"
if grep -Fq 'red-main' <<< "$out"; then fail 'a failing probe printed a postmortem row'; else pass 'a failing probe prints no postmortem row'; fi
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "red-main run 900 #102 scripts/test-b.sh suite in its impacted list: yes"\nexit 124\n' > "$W/redmain-late"
out="$(TICK_REDMAIN_PROBE="$W/redmain-late" bash "$SUT")"
contains 'a probe killed after it printed keeps its lines' "$out" 'ACTION red-main-postmortem red-main run 900 #102 scripts/test-b.sh suite in its impacted list: yes'
}

( start_fixture; quota_and_orphan_rows; template_and_owner_rows; exit "$fails" ) &
owners=$!
( start_fixture; live_state_rows; exit "$fails" ) &
live=$!
( start_fixture; tail_and_postmortem_rows; exit "$fails" ) &
tails=$!

fails=0
for pid in "$owners" "$live" "$tails"; do
    wait "$pid" || fails=$((fails + $?))
done

if [ "$fails" -eq 0 ]; then
    printf '%s\n' 'PASS - test-tick-workers.sh'
    exit 0
fi
printf 'FAIL - test-tick-workers.sh (%s failure(s))\n' "$fails"
exit 1
