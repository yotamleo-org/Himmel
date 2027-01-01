#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO_REAL="$(cd "$HERE/../../.." && pwd)"
W="$HERE/../chief-load-row.sh"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/chief-load-row.XXXXXX")" || exit 1
trap 'rm -rf "$tmp"' EXIT
KP=HIMMEL
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); fi; }
unset CLAUDE_CODE_SESSION_ID CLAUDE_CONFIG_DIR T3_CTX_DB T3_CTX_CACHE XDG_STATE_HOME
export HOME="$tmp/home" CP_STATE_DIR="$tmp/cp"
mkdir -p "$HOME" "$CP_STATE_DIR"

sid=11266bbb-0000-4000-8000-000000000002
cfg="$tmp/cfg"; mkdir -p "$cfg/projects/p"
transcript() {
    printf '{"type":"custom-title","customTitle":"%s","sessionId":"%s"}\n' "$1" "$sid"
    printf '{"type":"assistant","timestamp":"2026-01-01T00:00:00Z","message":{"id":"m0","usage":{"input_tokens":90000},"content":[{"type":"tool_use","id":"t0","name":"Bash","input":{"command":"grep -n wake scripts/handover/chief-kit/chief-wait.sh"}}]}}\n'
    printf '{"type":"assistant","timestamp":"2026-01-01T00:00:00Z","message":{"id":"m00","usage":{"input_tokens":95000},"content":[{"type":"tool_use","id":"t00","name":"Bash","input":{"command":"echo '"'"';'"'"' bash chief-wait.sh '"'"'a; bash chief-wait.sh'"'"'"}}]}}\n'
    printf '{"type":"assistant","timestamp":"2026-01-01T00:00:00Z","message":{"id":"m1","usage":{"input_tokens":100000},"content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"  cd /opt/kit \\u0026\\u0026 bash \\"./chief-wait.sh\\" --doc x"}}]}}\n'
    printf '{"type":"user","timestamp":"2026-01-01T00:05:00Z","message":{"role":"user","content":"<task-notification>w</task-notification>"}}\n'
    printf '{"type":"assistant","timestamp":"2026-01-01T00:05:10Z","isSidechain":true,"message":{"id":"s1","usage":{"input_tokens":900000},"content":[]}}\n'
    printf '{"type":"assistant","timestamp":"2026-01-01T00:30:00Z","message":{"id":"m2","usage":{"input_tokens":%s},"content":[]}}\n' "$2"
}
B="$tmp/bucket"; mkdir -p "$B"; rec="$B/chief-load.jsonl"
transcript S-A 460000 > "$cfg/projects/p/$sid.jsonl"
write() { CLAUDE_CONFIG_DIR="$cfg" CLAUDE_CODE_SESSION_ID="$sid" bash "$W" --bucket "$B" "$@"; }

rc=0; write --shift S-A --next-shift S-B --workers-end 12 --rulings 2 --spans-unknown 3 >/dev/null 2>&1 || rc=$?
check "a row is appended (exit 0)" "$rc" "0"
check "one row in the record" "$(wc -l < "$rec" | tr -d ' ')" "1"
check "the transcript is read" "$(jq -r '.transcript' "$rec")" "read"
check "a sidechain call is not the shift's context, a command that only names or quotes chief-wait.sh is not the arm, a chained quoted run is" "$(jq -r '"\(.ctx_start) \(.ctx_end)"' "$rec")" "100000 460000"
check "the arguments land in the row" "$(jq -r '"\(.workers_end) \(.rulings) \(.spans_unknown)"' "$rec")" "12 2 3"
check "the first row of a chain has no workers_start; mean and peak are the end" "$(jq -r '"\(.workers_start) \(.workers_mean == 12) \(.workers_peak)"' "$rec")" "null true 12"
check "an end context at the 45 % fill gives reason fill" "$(jq -r '.reason' "$rec")" "fill"
check "the row's keys come in the fixed order" "$(jq -r 'keys_unsorted | .[0:3] | join(",")' "$rec")" "schema,shift,next_shift"

transcript S-B 300000 > "$cfg/projects/p/$sid.jsonl"
printf '[]\nnull\n{"partial' >> "$rec"
rc=0; write --shift S-B --next-shift S-C --workers-end 20 --rulings 0 --spans-unknown 0 >/dev/null 2>&1 || rc=$?
check "the second shift's row is appended (exit 0)" "$rc" "0"
check "a line that is JSON but no object, or a partial last line, does not stop the next append or join it" "$(tail -n 1 "$rec" | jq -r '.shift')" "S-B"
check "workers_start is the previous shift's workers_end" "$(tail -n 1 "$rec" | jq -r '"\(.workers_start) \(.workers_mean == 16) \(.workers_peak)"')" "12 true 20"
check "an end context under the fill gives reason unstated" "$(tail -n 1 "$rec" | jq -r '.reason')" "unstated"

rc=0; write --shift S-OTHER --next-shift S-D --workers-end 1 --rulings 0 --spans-unknown 0 --reason operator-asked >/dev/null 2>&1 || rc=$?
check "a row with an unreadable transcript is still appended (exit 0)" "$rc" "0"
check "a transcript titled for another session is not read" "$(tail -n 1 "$rec" | jq -r '"\(.transcript) \(.ctx_end) \(.hours)"')" "unavailable null null"
check "--reason is recorded as given" "$(tail -n 1 "$rec" | jq -r '.reason')" "operator-asked"

rc=0; bash "$W" --bucket "$B" --shift S-E --next-shift S-F --workers-end 1 --rulings 0 --spans-unknown 0 >/dev/null 2>&1 || rc=$?
check "a row with no session id is appended (exit 0)" "$rc" "0"
check "no session id still writes a row, transcript unavailable" "$(tail -n 1 "$rec" | jq -r '.shift + " " + .transcript')" "S-E unavailable"
check "four rows after four handovers" "$(grep -c '"schema"' "$rec")" "4"
rc=0; bash "$W" --bucket "$B" --shift S-E --next-shift S-G --workers-end 1 --rulings 0 --spans-unknown 0 >/dev/null 2>&1 || rc=$?
check "a second row for the same shift is skipped (exit 0, still four rows)" "$rc $(grep -c '"schema"' "$rec")" "0 4"
B3="$tmp/bucket3"; mkdir -p "$B3"; mkfifo "$B3/chief-load.jsonl"
rc=0; bash "$W" --bucket "$B3" --shift S-A --next-shift S-B --workers-end 1 --rulings 0 --spans-unknown 0 >/dev/null 2>&1 || rc=$?
check "a FIFO in the record's place is refused with exit 3, without blocking" "$rc" "3"

B2="$tmp/bucket2"; mkdir -p "$B2"; : > "$tmp/elsewhere"; ln -s "$tmp/elsewhere" "$B2/chief-load.jsonl"
rc=0; bash "$W" --bucket "$B2" --shift S-A --next-shift S-B --workers-end 1 --rulings 0 --spans-unknown 0 >/dev/null 2>&1 || rc=$?
check "a symlinked record is refused with exit 3" "$rc" "3"
check "the symlink's target is not written" "$(wc -c < "$tmp/elsewhere" | tr -d ' ')" "0"

rc=0; bash "$W" --bucket "$B" --shift S-A >/dev/null 2>&1 || rc=$?
check "a missing argument is a usage error" "$rc" "2"
rc=0; bash "$W" --bucket "$B" --shift S-A --next-shift S-B --workers-end x --rulings 0 --spans-unknown 0 >/dev/null 2>&1 || rc=$?
check "a non-numeric count is a usage error" "$rc" "2"

asst() {
    printf '{"type":"assistant","timestamp":"2026-01-02T%sZ","message":{"id":"%s","usage":{"input_tokens":1000},"content":[{"type":"tool_use","id":"%s","name":"%s","input":%s}]}}\n' "$1" "$2" "${5:-u$2}" "$3" "$4"
}
usr() {
    printf '{"type":"user","timestamp":"2026-01-02T%sZ","message":{"role":"user","content":%s}}\n' "$1" "$2"
}
res() {
    printf '{"type":"user","timestamp":"2026-01-02T%sZ","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"%s","content":%s}]}}\n' "$1" "$2" "$(jq -Rs . <<<"$3")"
}
peer() {
    usr "$1" "$(jq -Rs . <<<"<cross-session-message from=\"uds:/x\" from-name=\"W\">
$2
</cross-session-message>")"
}
sha=1111111111111111111111111111111111111111
nf() { usr "$1" "$(jq -Rs . <<<"<task-notification><task-id>$2</task-id><tool-use-id>$3</tool-use-id><status>completed</status><summary>Background command completed</summary></task-notification>")"; }
fx() {
    printf '{"type":"custom-title","customTitle":"%s","sessionId":"%s"}\n' "$1" "$sid"
    asst 00:00:00 a1 Bash '{"command":"ls"}'
    asst 00:00:10 a2 Bash '{"command":"bash /k/chief-wait.sh --doc d"}' tw1
    nf 00:01:00 b1 tw1
    asst 00:01:05 a3 Bash '{"command":"tail -n 5 /tmp/x/tasks/b1.output"}' r1
    res 00:01:06 r1 $'1:WAKE tick changed=tasks\nDUTY go-owed '"$KP"$'-1 pr 5'
    asst 00:01:10 a4 Bash '{"command":"grep -n WAKE /tmp/x/tasks/b1.output"}' r2
    res 00:01:11 r2 '1:WAKE tick changed=tasks'
    usr 00:02:00 "$(jq -Rs . <<<'<task-notification><task-id>m1</task-id><summary>Monitor event: "waiter"</summary><event>WAKE tick changed=usage</event></task-notification>')"
    nf 00:03:00 b2 tw1
    asst 00:03:05 a5 Bash '{"command":"grep -n WAKE /tmp/x/tasks/b2.output"}' r3
    res 00:03:06 r3 $'1:WAKE chief-duty dispatch-owed\n2:DUTY go-owed '"$KP"$'-2 pr 6'
    peer 00:04:00 "READY 100 $sha GREEN"
    asst 00:04:30 a6 SendMessage "{\"to\":\"w\",\"message\":\"GO 100 $sha token\"}"
    peer 00:06:00 "MERGED #100 → abc"
    peer 00:10:00 "READY 200 $sha GREEN"
    asst 00:12:00 a6c SendMessage "{\"to\":\"w\",\"message\":\"GO 200 $sha token\"}"
    peer 00:13:00 "FINDING the sky is green"
    peer 00:14:00 "WRAPPED pr 100"
    peer 00:15:00 "hello there"
    peer 00:16:00 "JUDGE-REQUEST 100 $sha"
    asst 00:16:10 a7 Bash '{"command":"x"}'
    asst 00:16:20 a8 Bash '{"command":"y"}'
    asst 00:16:30 a9 Bash '{"command":"z"}'
    asst 00:16:40 a10 Agent '{"subagent_type":"judge","prompt":"p"}'
    asst 00:20:00 a11 Bash '{"command":"bash /k/chief.sh next --doc d --session S"}'
    asst 00:20:10 a12 Bash '{"command":"echo a"}'
    asst 00:20:20 a13 Bash '{"command":"echo b"}'
}
bad_writes=""
nw() {
    local s="$1"; shift
    CLAUDE_CONFIG_DIR="$N" CLAUDE_CODE_SESSION_ID="$s" bash "$W" "$@" >/dev/null 2>&1 || bad_writes="$bad_writes $s"
}
N="$tmp/cfg-n"; mkdir -p "$N/projects/p"; NB="$tmp/bucket-n"; mkdir -p "$NB"; nrec="$NB/chief-load.jsonl"
sidn=11754aaa-0000-4000-8000-000000000001; sido=11754aaa-0000-4000-8000-000000000002
sid=$sidn; fx S-N1 > "$N/projects/p/$sidn.jsonl"
nw $sidn --bucket "$NB" --shift S-N1 --next-shift S-N2 --workers-end 3 --rulings 0 --spans-unknown 0
check "schema 2 with every field in the row" "$(jq -r '"\(.schema) \(has("wakes_by_kind")) \(has("boot_calls")) \(has("prev_tail_calls")) \(has("ready_to_go_min")) \(has("go_to_merge_min")) \(has("go_owed_lines")) \(has("milestone_msgs")) \(has("judge_prep_calls"))"' "$nrec")" "2 true true true true true true true true"
check "wakes_by_kind counts two WAKE tick (a read output file, a Monitor event) and one WAKE chief-duty, a repeat read of one wake once" "$(jq -c '.wakes_by_kind' "$nrec")" '{"tick":2,"chief-duty":1}'
check "boot_calls counts the main-loop calls up to and including the first waiter arm" "$(jq -r '.boot_calls' "$nrec")" "2"
check "the first shift has no predecessor row, so prev_tail_calls is null" "$(jq -r '.prev_tail_calls' "$nrec")" "null"
check "ready_to_go_min is the median of READY to GO per PR (two messages)" "$(jq -r '.ready_to_go_min' "$nrec")" "1.2"
check "go_to_merge_min is the median of GO to MERGED, a PR with no merge seen left out" "$(jq -r '.go_to_merge_min' "$nrec")" "1.5"
check "go_owed_lines counts the DUTY go-owed lines of the waiter reads" "$(jq -r '.go_owed_lines' "$nrec")" "2"
check "milestone_msgs counts worker messages that start with a milestone marker" "$(jq -r '.milestone_msgs' "$nrec")" "4"
check "judge_prep_calls counts the chief calls between the request and its dispatch" "$(jq -r '.judge_prep_calls' "$nrec")" "3"
sid=$sido; fx S-N2 > "$N/projects/p/$sido.jsonl"
nw $sido --bucket "$NB" --shift S-N2 --next-shift S-N3 --workers-end 3 --rulings 0 --spans-unknown 0
check "prev_tail_calls is the predecessor transcript's calls after its chief.sh next" "$(tail -n 1 "$nrec" | jq -r '"\(.shift) \(.prev_tail_calls)"')" "S-N2 2"
rm "$N/projects/p/$sido.jsonl" "$N/projects/p/$sidn.jsonl"
sidp=11754aaa-0000-4000-8000-000000000003; sid=$sidp; fx S-N3 > "$N/projects/p/$sidp.jsonl"
nw $sidp --bucket "$NB" --shift S-N3 --next-shift S-N4 --workers-end 3 --rulings 0 --spans-unknown 0
check "prev_tail_calls is null when the predecessor's transcript cannot be found" "$(tail -n 1 "$nrec" | jq -r '"\(.shift) \(.prev_tail_calls)"')" "S-N3 null"
check "a transcript with no waiter arm, no next and no events gives null counts, not zero guesses" "$(rm "$N/projects/p/$sidp.jsonl"; printf '{"type":"custom-title","customTitle":"S-N4","sessionId":"%s"}\n' "$sidp" > "$N/projects/p/$sidp.jsonl"; asst 00:00:00 z1 Bash '{"command":"ls"}' >> "$N/projects/p/$sidp.jsonl"; CLAUDE_CONFIG_DIR="$N" CLAUDE_CODE_SESSION_ID="$sidp" bash "$W" --bucket "$NB" --shift S-N4 --next-shift S-N5 --workers-end 3 --rulings 0 --spans-unknown 0 >/dev/null 2>&1; tail -n 1 "$nrec" | jq -r '"\(.wakes_by_kind) \(.boot_calls) \(.ready_to_go_min) \(.judge_prep_calls) \(.milestone_msgs) \(.go_owed_lines)"')" "{} null null null 0 0"

sidw=11754aaa-0000-4000-8000-000000000004; sid=$sidw
{
    printf '{"type":"custom-title","customTitle":"S-W","sessionId":"%s"}\n' "$sid"
    asst 00:00:00 w1 Bash '{"command":"bash /k/chief-wait.sh"}'
    asst 00:00:50 w2 Bash '{"command":"cat /tmp/x/tasks/b1.output"}' q1
    res 00:01:00 q1 $'WAKE worker-ready lab pr=7 head=abc'
    asst 00:01:50 w3 Bash '{"command":"cat /tmp/x/tasks/b2.output"}' q2
    res 00:02:00 q2 "WAKE ready 8 $sha ready-check=PASS ci=GREEN"
    asst 00:03:00 w4 SendMessage "{\"to\":\"w\",\"message\":\"EL GO PR 7 at $sha (token x)\"}"
    asst 00:03:00 w5 Bash "{\"command\":\"bash /k/go.sh --contract yes 8 $sha\"}"
    asst 00:03:10 w6 Bash '{"command":"bash /k/auto-go.sh 9 1111111"}'
    asst 00:04:50 w7 Bash '{"command":"grep -n absorbed /tmp/x/tasks/b3.output"}' q3
    res 00:05:00 q3 $'11:absorbed since last wake: wraps=1 (N11272) merged=1 (#8)'
} > "$N/projects/p/$sidw.jsonl"
NW="$tmp/bucket-w"; mkdir -p "$NW"
nw $sidw --bucket "$NW" --shift S-W --next-shift S-X --workers-end 1 --rulings 0 --spans-unknown 0
check "READY from WAKE worker-ready pr=7 and WAKE ready 8 lines, GO from a 'EL GO PR 7 at' send and a go.sh call (auto-go.sh is not one), merge from a merged=1 (#8) line; each WAKE kind counted" "$(jq -c '[.ready_to_go_min, .go_to_merge_min, .wakes_by_kind]' "$NW/chief-load.jsonl")" '[1.5,2,{"worker-ready":1,"ready":1}]'

sidd=11754aaa-0000-4000-8000-000000000005; sid=$sidd
{
    printf '{"type":"custom-title","customTitle":"S-D1","sessionId":"%s"}\n' "$sid"
    asst 00:00:00 d1 Bash '{"command":"bash /k/chief-wait.sh"}'
    peer 00:00:30 "READY 8 $sha GREEN"
    peer 00:01:30 "READY 9 $sha GREEN"
    asst 00:01:50 d2 Bash '{"command":"cat /tmp/x/tasks/c1.output"}' c1
    res 00:01:51 c1 "WAKE tick changed=a"
    asst 00:01:52 d3 Bash '{"command":"cat /tmp/x/tasks/c2.output"}' c2
    res 00:01:53 c2 "WAKE tick changed=a"
    usr 00:01:55 '"an unrelated operator line"'
    asst 00:01:56 d4 Bash '{"command":"cat /tmp/x/tasks/c1.output"}' c3
    res 00:01:57 c3 "WAKE tick changed=a"
    asst 00:01:58 d5 Bash '{"command":"cat /tmp/build.output"}' c4
    res 00:01:59 c4 "WAKE tick changed=z"
    asst 00:02:00 d6 Bash "{\"command\":\"bash /k/auto-go.sh 9 1111111 && bash /k/go.sh 8 $sha\"}"
} > "$N/projects/p/$sidd.jsonl"
ND="$tmp/bucket-d"; mkdir -p "$ND"
nw $sidd --bucket "$ND" --shift S-D1 --next-shift S-D2 --workers-end 1 --rulings 0 --spans-unknown 0
check "a WAKE line counts once per waiter output file (two files, one text: two; a reread after another turn: not again; a .output outside tasks/ is no waiter output)" "$(jq -c '.wakes_by_kind' "$ND/chief-load.jsonl")" '{"tick":2}'
check "a go.sh call chained after auto-go.sh is the GO of its own PR" "$(jq -r '.ready_to_go_min' "$ND/chief-load.jsonl")" "1.5"
check "the fixture puts a FIFO named like a transcript under projects" "$(mkfifo "$N/projects/p/fifo.jsonl" && echo made)" "made"
to="$(command -v timeout || command -v gtimeout || true)"
if [ -z "$to" ]; then
    echo "skip - a FIFO named like a transcript does not block the predecessor search: neither timeout nor gtimeout exists on this host"
else
rc=0; CLAUDE_CONFIG_DIR="$N" "$to" 30 bash "$W" --bucket "$ND" --shift S-D2 --next-shift S-D3 --workers-end 1 --rulings 0 --spans-unknown 0 >/dev/null 2>&1 || rc=$?
check "a FIFO named like a transcript under projects does not block the predecessor search" "$rc $(tail -n 1 "$ND/chief-load.jsonl" | jq -r '"\(.shift) \(.prev_tail_calls)"')" "0 S-D2 null"
fi
rm "$N/projects/p/fifo.jsonl"

side=11754aaa-0000-4000-8000-000000000006; sid=$side
{
    printf '{"type":"custom-title","customTitle":"S-E1","sessionId":"%s"}\n' "$sid"
    asst 00:00:00 e1 Bash '{"command":"bash /k/chief-wait.sh"}'
    asst 00:00:10 e2 Bash '{"command":"cat /tmp/p1/tasks/a.output"}' f1
    res 00:00:11 f1 "WAKE tick x"
    asst 00:00:20 e3 Bash '{"command":"cat /tmp/p1/tasks/a.output /tmp/p1/tasks/b.output"}' f2
    res 00:00:21 f2 $'WAKE tick x\nWAKE tick y'
    asst 00:00:30 e4 Bash '{"command":"cat /tmp/pa/tasks/b1.output"}' f3
    res 00:00:31 f3 "WAKE doctor ok"
    asst 00:00:40 e5 Bash '{"command":"cat /tmp/pb/tasks/b1.output"}' f4
    res 00:00:41 f4 "WAKE doctor ok"
    asst 00:00:50 e6 Bash '{"command":"cat /tmp/p1/tasks/a.output.bak"}' f5
    res 00:00:51 f5 "WAKE bak x"
} > "$N/projects/p/$side.jsonl"
NE="$tmp/bucket-e"; mkdir -p "$NE"
nw $side --bucket "$NE" --shift S-E1 --next-shift S-E2 --workers-end 1 --rulings 0 --spans-unknown 0
check "a line a single-file read gave is not counted again by a later read of that file with another; the same id in two directories is two files; a name that only starts like an output file is none" "$(jq -c '.wakes_by_kind' "$NE/chief-load.jsonl")" '{"tick":2,"doctor":2}'

check "wakes_read counts the waiter wakes whose output was read, against wakes_waiter" "$(jq -r '"\(.wakes_read) \(.wakes_waiter)"' "$nrec" | head -n 1)" "3 3"
sidu=11754aaa-0000-4000-8000-000000000007; sid=$sidu
{
    printf '{"type":"custom-title","customTitle":"S-U1","sessionId":"%s"}\n' "$sid"
    asst 00:00:00 u1 Bash '{"command":"bash /k/chief-wait.sh"}' tw1
    nf 00:01:00 b1 tw1
    nf 00:02:00 b2 tw1
} > "$N/projects/p/$sidu.jsonl"
NU="$tmp/bucket-u"; mkdir -p "$NU"
nw $sidu --bucket "$NU" --shift S-U1 --next-shift S-U2 --workers-end 1 --rulings 0 --spans-unknown 0
check "waiter wakes with no WAKE line seen leave the floor fields null, not a measured zero, and wakes_read says none was read" "$(jq -c '[.wakes_waiter, .wakes_read, .wakes_by_kind, .go_owed_lines]' "$NU/chief-load.jsonl")" '[2,0,null,null]'

sidv=11754aaa-0000-4000-8000-000000000008; sid=$sidv
{
    printf '{"type":"custom-title","customTitle":"S-V1","sessionId":"%s"}\n' "$sid"
    asst 00:00:00 v1 Bash '{"command":"bash /k/chief-wait.sh"}'
    usr 00:00:30 '"an operator line"'
    asst 00:00:40 v2 Bash '{"command":"cat /tmp/x/tasks/d1.output"}' g1
    res 00:00:41 g1 "WAKE tick changed=a"
    nf 00:01:00 b1 tw1
} > "$N/projects/p/$sidv.jsonl"
NV="$tmp/bucket-v"; mkdir -p "$NV"
nw $sidv --bucket "$NV" --shift S-V1 --next-shift S-V2 --workers-end 1 --rulings 0 --spans-unknown 0
check "a WAKE line read outside a waiter turn, with the waiter wakes unread, leaves the floor fields null as wakes_read 0 says" "$(jq -c '[.wakes_waiter, .wakes_read, .wakes_by_kind, .go_owed_lines]' "$NV/chief-load.jsonl")" '[1,0,null,null]'

sidx=11754aaa-0000-4000-8000-000000000009; sid=$sidx
{
    printf '{"type":"custom-title","customTitle":"S-X1","sessionId":"%s"}\n' "$sid"
    asst 00:00:00 x1 Bash '{"command":"bash /k/chief-wait.sh"}' tw1
    nf 00:01:00 b1 tw1
    asst 00:01:10 x2 Bash '{"command":"cat /tmp/x/tasks/a.output"}' h1
    res 00:01:11 h1 "WAKE tick changed=a"
    nf 00:02:00 b2 tw1
    asst 00:02:10 x3 Bash '{"command":"cat /tmp/x/tasks/a.output"}' h2
    res 00:02:11 h2 "WAKE tick changed=a"
} > "$N/projects/p/$sidx.jsonl"
NX="$tmp/bucket-x"; mkdir -p "$NX"
nw $sidx --bucket "$NX" --shift S-X1 --next-shift S-X2 --workers-end 1 --rulings 0 --spans-unknown 0
check "a reread of an older wake's output does not make the newer wake read" "$(jq -c '[.wakes_waiter, .wakes_read, .wakes_by_kind]' "$NX/chief-load.jsonl")" '[2,1,{"tick":1}]'

sidy=11754aaa-0000-4000-8000-00000000000a; sid=$sidy
{
    printf '{"type":"custom-title","customTitle":"S-Y1","sessionId":"%s"}\n' "$sid"
    asst 00:00:00 y1 Bash '{"command":"bash /k/chief-wait.sh"}' tw1
    nf 00:01:00 b1 tw1
    asst 00:01:10 y2 Bash '{"command":"cat /tmp/x/tasks/a.output"}' k1
    res 00:01:11 k1 "WAKE tick changed=a"
    nf 00:02:00 b2 tw1
    asst 00:02:10 y3 Bash '{"command":"cat /tmp/x/tasks/a.output /tmp/x/tasks/b.output"}' k2
    res 00:02:11 k2 $'WAKE tick changed=a\nWAKE tick changed=b'
} > "$N/projects/p/$sidy.jsonl"
NY="$tmp/bucket-y"; mkdir -p "$NY"
nw $sidy --bucket "$NY" --shift S-Y1 --next-shift S-Y2 --workers-end 1 --rulings 0 --spans-unknown 0
check "a read of an old output beside a new one credits no wake, so wakes_read stays a lower bound" "$(jq -c '[.wakes_waiter, .wakes_read, .wakes_by_kind]' "$NY/chief-load.jsonl")" '[2,1,{"tick":2}]'

NF="$tmp/bucket-bf"; mkdir -p "$NF"; bf="$NF/chief-load-backfill.jsonl"
sid=$sidn; fx S-BF > "$tmp/old-chief.jsonl"
rc=0; bash "$W" --bucket "$NF" --backfill --transcript "$tmp/old-chief.jsonl" >/dev/null 2>&1 || rc=$?
check "a backfill row is appended to the backfill file without --shift or --next-shift (exit 0)" "$rc $(wc -l < "$bf" | tr -d ' ')" "0 1"
check "a backfill row carries backfill true and the fields the transcript gives" "$(jq -c '[.schema, .backfill, .shift, .boot_calls, .wakes_by_kind, .judge_prep_calls, .hours]' "$bf")" '[2,true,"S-BF",2,{"tick":2,"chief-duty":1},3,0.339]'
check "a backfill row is null for what a transcript cannot give" "$(jq -c '[.next_shift, .workers_start, .workers_end, .workers_mean, .workers_peak, .ctx_window, .rulings, .spans_unknown, .host_load, .reason, .prev_tail_calls]' "$bf")" '[null,null,null,null,null,null,null,null,null,null,null]'
check "a backfill run does not create or touch the live record" "$(test -e "$NF/chief-load.jsonl" && echo present || echo absent)" "absent"
rc=0; bash "$W" --bucket "$NF" --backfill --transcript "$tmp/old-chief.jsonl" >/dev/null 2>&1 || rc=$?
check "a second backfill of the same shift appends nothing (exit 0, still one row)" "$rc $(wc -l < "$bf" | tr -d ' ')" "0 1"
printf '{"schema":2,"shift":"S-LIVE"}\n' > "$NF/chief-load.jsonl"; live_before="$(cksum < "$NF/chief-load.jsonl")"
sid=$sido; fx S-BG > "$tmp/old-chief2.jsonl"
bash "$W" --bucket "$NF" --backfill --transcript "$tmp/old-chief2.jsonl" >/dev/null 2>&1
check "a backfill of another shift leaves an existing live record byte for byte as it was" "$(cksum < "$NF/chief-load.jsonl") $(wc -l < "$bf" | tr -d ' ')" "$live_before 2"
rc=0; bash "$W" --bucket "$NF" --backfill --transcript "$tmp/none.jsonl" >/dev/null 2>&1 || rc=$?
check "a backfill with no transcript at the path is a usage error" "$rc" "2"
rc=0; bash "$W" --bucket "$NF" --backfill --transcript "$tmp/old-chief.jsonl" --shift S-Z >/dev/null 2>&1 || rc=$?
check "a backfill given the live-only arguments is a usage error" "$rc" "2"
rc=0; bash "$W" --bucket "$NF" --transcript "$tmp/old-chief.jsonl" --shift S-Z --next-shift S-Y --workers-end 1 --rulings 0 --spans-unknown 0 >/dev/null 2>&1 || rc=$?
check "--transcript without --backfill is a usage error" "$rc" "2"
printf '{"type":"assistant","timestamp":"2026-01-01T00:00:00Z","message":{"id":"x","content":[]}}\n' > "$tmp/untitled.jsonl"
rc=0; bash "$W" --bucket "$NF" --backfill --transcript "$tmp/untitled.jsonl" >/dev/null 2>&1 || rc=$?
check "a transcript with no custom title is not backfilled (exit 1, no row)" "$rc $(wc -l < "$bf" | tr -d ' ')" "1 2"

sidr=11754aaa-0000-4000-8000-00000000000b; sid=$sidr
{
    printf '{"type":"custom-title","customTitle":"S-R1","sessionId":"%s"}\n' "$sid"
    asst 00:00:00 r1 Bash '{"command":"bash /k/chief-wait.sh"}'
    peer 00:00:30 "READY 1 $sha GREEN"
    peer 00:00:40 "MERGED #1 done"
    peer 00:00:50 "CHECKPOINT at 10"
    peer 00:01:00 "FINDING the sky"
    peer 00:01:10 "BLOCKED on x"
    peer 00:01:20 "CONSULT y"
    peer 00:01:30 "MAIN-RED ci"
    peer 00:01:40 "ORPHAN pr 3"
    peer 00:01:50 "READYX not a marker"
    peer 00:02:00 "LIVE-x not a refused marker"
} > "$N/projects/p/$sidr.jsonl"
NR="$tmp/bucket-r"; mkdir -p "$NR"
nw $sidr --bucket "$NR" --shift S-R1 --next-shift S-R2 --workers-end 1 --rulings 0 --spans-unknown 0
check "refused_milestone_msgs counts READY, MERGED and CHECKPOINT, never FINDING, BLOCKED, CONSULT, MAIN-RED, ORPHAN or a word that only starts like a marker" "$(jq -c '.refused_milestone_msgs' "$NR/chief-load.jsonl")" "3"
check "milestone_msgs keeps its own list and count beside it" "$(jq -c '.milestone_msgs' "$NR/chief-load.jsonl")" "8"
check "the new key is the last of the row, so the earlier keys keep their place" "$(jq -r 'keys_unsorted | last' "$NR/chief-load.jsonl")" "refused_milestone_msgs"
sidq=11754aaa-0000-4000-8000-00000000000c; sid=$sidq
{
    printf '{"type":"custom-title","customTitle":"S-R3","sessionId":"%s"}\n' "$sid"
    asst 00:00:00 q1 Bash '{"command":"bash /k/chief-wait.sh"}'
    peer 00:01:00 "FINDING the sky"
    peer 00:01:10 "BLOCKED on x"
} > "$N/projects/p/$sidq.jsonl"
nw $sidq --bucket "$NR" --shift S-R3 --next-shift S-R4 --workers-end 1 --rulings 0 --spans-unknown 0
check "a transcript with only FINDING and BLOCKED is a measured zero, milestone_msgs 2" "$(tail -n 1 "$NR/chief-load.jsonl" | jq -c '[.refused_milestone_msgs, .milestone_msgs]')" "[0,2]"
nw $sidq --bucket "$NR" --shift S-R5 --next-shift S-R6 --workers-end 1 --rulings 0 --spans-unknown 0
check "a row with no readable transcript has refused_milestone_msgs null, not 0" "$(tail -n 1 "$NR/chief-load.jsonl" | jq -c '[.shift, .refused_milestone_msgs]')" '["S-R5",null]'
printf '{"schema":2,"shift":"S-OLD","hours":1,"workers_mean":2,"ctx_start":1000,"ctx_end":5000,"reason":"fill"}\n' > "$NR/old.jsonl"
cat "$NR/old.jsonl" "$NR/chief-load.jsonl" > "$NR/mixed.jsonl"
check "an old row without the key is excluded by select(.refused_milestone_msgs != null), not counted as 0" "$(jq -c 'select(.refused_milestone_msgs != null) | .shift' "$NR/mixed.jsonl" | tr '\n' ' ')" '"S-R1" "S-R3" '
rout="$(python3 "$HERE/chief-load-report.py" "$NR/mixed.jsonl" 2>&1)"
check "the report counts the field over the rows that carry it and names the rows without it as null" "$(printf '%s\n' "$rout" | grep '^refused milestone messages')" "refused milestone messages: 3 over 2 shifts that carry the field, 2 shifts null (no field)"
check "a record whose rows all lack the field reports null, not 0" "$(python3 "$HERE/chief-load-report.py" "$NR/old.jsonl" 2>&1 | grep '^refused milestone messages')" "refused milestone messages: null (no shift carries the field)"

LB="$tmp/bucket-live"; mkdir -p "$LB"; : > "$LB/chief-zeta.md"
LC="$tmp/cfg-live"; mkdir -p "$LC/projects/p"
T3DB="$tmp/t3/statev2.sqlite"; mkdir -p "$tmp/t3"
python3 -I - "$T3DB" <<'PYT3'
import datetime, sqlite3, sys
db = sqlite3.connect(sys.argv[1])
db.executescript("""
CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, project_id TEXT NOT NULL, title TEXT NOT NULL,
  created_at TEXT NOT NULL, updated_at TEXT NOT NULL, archived_at TEXT, deleted_at TEXT);
CREATE TABLE orchestration_v2_projection_runs (run_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL);
CREATE TABLE orchestration_v2_projection_messages (message_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, role TEXT NOT NULL);
""")
now = datetime.datetime.now(datetime.timezone.utc)
f = lambda h: (now - datetime.timedelta(hours=h)).strftime("%Y-%m-%dT%H:%M:%S.000Z")
rows = [("t-alpha", "chief-alpha", 5, 0.1, None), ("t-zeta", "Zeta lane (chief-zeta)", 4, 0.2, None),
        ("t-old", "chief-old", 90, 80, None), ("t-arch", "chief-arch", 9, 0.1, f(1)),
        ("t-work", "build a thing", 3, 0.1, None), ("t-cap", "Chief-kit skip rows", 3, 0.1, None)]
for tid, title, c, u, arch in rows:
    db.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,?,?,?,?,NULL)", (tid, "p", title, f(c), f(u), arch))
db.execute("INSERT INTO orchestration_v2_projection_runs VALUES ('r1','t-alpha'),('r2','t-alpha')")
db.execute("INSERT INTO orchestration_v2_projection_messages VALUES ('m1','t-alpha','user'),('m2','t-alpha','assistant'),('m3','t-alpha','assistant')")
db.commit()
PYT3
sidl=11754aaa-0000-4000-8000-00000000000d
{
    printf '{"type":"custom-title","customTitle":"chief-live","sessionId":"%s"}\n' "$sidl"
    asst 00:00:00 l1 Bash '{"command":"bash /k/chief-wait.sh"}'
    peer 00:01:00 "READY 5 $sha GREEN"
    peer 00:02:00 "FINDING x"
} > "$LC/projects/p/$sidl.jsonl"
sidm=11754aaa-0000-4000-8000-00000000000e
{
    printf '{"type":"custom-title","customTitle":"a-worker","sessionId":"%s"}\n' "$sidm"
    asst 00:00:00 w1 Bash '{"command":"ls"}'
} > "$LC/projects/p/$sidm.jsonl"
db_sum="$(cksum < "$T3DB")"
live() { CLAUDE_CONFIG_DIR="$LC" bash "$W" --bucket "$LB" --live-checkpoint --t3-db "$T3DB"; }
rc=0; live >/dev/null 2>&1 || rc=$?
check "--live-checkpoint writes chief-load-live.json (exit 0)" "$rc $(test -f "$LB/chief-load-live.json" && echo file || echo none)" "0 file"
check "the T3 chief threads are the open ones titled chief-* or named by a bucket chief-*.md, never a worker, an archived or a stale thread, or a title that only starts with a capital Chief-" "$(jq -r '[.sessions[] | select(.source=="t3") | .title] | sort | join("|")' "$LB/chief-load-live.json")" "Zeta lane (chief-zeta)|chief-alpha"
check "a T3 session carries its run and message counts, never a text" "$(jq -c '.sessions[] | select(.title=="chief-alpha") | [.runs, .messages, (keys | index("text"))]' "$LB/chief-load-live.json")" "[2,3,null]"
check "the Claude chief transcript is listed beside the T3 threads, a transcript of another title is not" "$(jq -r '[.sessions[] | select(.source=="claude") | .title] | join("|")' "$LB/chief-load-live.json")" "chief-live"
check "the checkpoint's own counts: refused and milestone messages of the Claude session" "$(jq -c '.sessions[] | select(.source=="claude") | [.refused_milestone_msgs, .milestone_msgs]' "$LB/chief-load-live.json")" "[1,2]"
check "the first checkpoint closes nothing: no chief-load.jsonl row" "$(test -e "$LB/chief-load.jsonl" && echo present || echo absent)" "absent"
check "the T3 database is read-only: bytes unchanged and no journal or wal beside it" "$(cksum < "$T3DB") $(find "$tmp/t3" -type f | wc -l | tr -d ' ')" "$db_sum 1"
rc=0; CLAUDE_CONFIG_DIR="$LC" bash "$W" --bucket "$LB" --live-checkpoint --t3-db "$tmp/t3/absent.sqlite" >/dev/null 2>&1 || rc=$?
check "a missing T3 database leaves the Claude half written, says so, keeps the T3 sessions it last saw and closes none (exit 0, no row)" "$rc $(jq -c '[.t3.available, ([.sessions[] | .source] | unique)]' "$LB/chief-load-live.json") $(test -e "$LB/chief-load.jsonl" && echo present || echo absent)" '0 [false,["claude","t3"]] absent'
live >/dev/null 2>&1
python3 -I - "$T3DB" <<'PYT3'
import sqlite3, sys
db = sqlite3.connect(sys.argv[1])
db.execute("UPDATE orchestration_v2_projection_threads SET archived_at='2026-12-09T00:00:00.000Z' WHERE thread_id='t-alpha'")
db.commit()
PYT3
python3 -I -c 'import os, sys, time; t = time.time() - 172800; os.utime(sys.argv[1], (t, t))' "$LC/projects/p/$sidl.jsonl"
rc=0; live >/dev/null 2>&1 || rc=$?
check "a thread archived since the last checkpoint gets a shift row, a Claude chief gone quiet gets none (chief.sh next owns its row) (exit 0, one row)" "$rc $(wc -l < "$LB/chief-load.jsonl" | tr -d ' ')" "0 1"
check "the T3 close row is keyed t3:<thread id>@<its last activity>, its transcript fields null, never 0" "$(jq -c 'select(.shift | startswith("t3:t-alpha@")) | [.transcript, .ctx_end, .workers_end, .refused_milestone_msgs, .milestone_msgs]' "$LB/chief-load.jsonl")" '["unavailable",null,null,null,null]'
check "the closed or quiet sessions are no longer listed" "$(jq -r '[.sessions[] | .title] | join("|")' "$LB/chief-load-live.json")" "Zeta lane (chief-zeta)"
rc=0; live >/dev/null 2>&1 || rc=$?
check "a further checkpoint appends nothing (exit 0, still one row)" "$rc $(wc -l < "$LB/chief-load.jsonl" | tr -d ' ')" "0 1"
python3 -I - "$T3DB" <<'PYT3'
import datetime, sqlite3, sys
db = sqlite3.connect(sys.argv[1])
back = (datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(minutes=5)).strftime("%Y-%m-%dT%H:%M:%S.000Z")
db.execute("UPDATE orchestration_v2_projection_threads SET archived_at=NULL, updated_at=? WHERE thread_id='t-alpha'", (back,))
db.commit()
PYT3
live >/dev/null 2>&1
python3 -I - "$T3DB" <<'PYT3'
import sqlite3, sys
db = sqlite3.connect(sys.argv[1])
db.execute("UPDATE orchestration_v2_projection_threads SET archived_at='2026-12-09T00:00:00.000Z' WHERE thread_id='t-alpha'")
db.commit()
PYT3
rc=0; live >/dev/null 2>&1 || rc=$?
check "a thread that resumed and closed again gets a second row of its own, hours null as a thread's span is no shift's hours (exit 0, two rows)" "$rc $(jq -r 'select(.shift | startswith("t3:t-alpha@")) | .shift' "$LB/chief-load.jsonl" | sort -u | wc -l | tr -d ' ') $(jq -c 'select(.shift | startswith("t3:t-alpha@")) | .hours' "$LB/chief-load.jsonl" | sort -u | tr '\n' ' ')" "0 2 null "
LF="$tmp/bucket-fail"; mkdir -p "$LF"; : > "$LF/chief-zeta.md"
livef() { CLAUDE_CONFIG_DIR="$LC" bash "$W" --bucket "$LF" --live-checkpoint --t3-db "$T3DB"; }
livef >/dev/null 2>&1
python3 -I - "$T3DB" <<'PYT3'
import sqlite3, sys
db = sqlite3.connect(sys.argv[1])
db.execute("UPDATE orchestration_v2_projection_threads SET archived_at='2026-12-09T00:00:00.000Z' WHERE thread_id='t-zeta'")
db.commit()
PYT3
: > "$tmp/elsewhere2"; ln -s "$tmp/elsewhere2" "$LF/chief-load.jsonl"
rc=0; livef >/dev/null 2>&1 || rc=$?
check "a close row that cannot be written exits 1, appends nothing and keeps the session listed" "$rc $(wc -c < "$tmp/elsewhere2" | tr -d ' ') $(jq -r '[.sessions[] | .title] | join("|")' "$LF/chief-load-live.json")" "1 0 Zeta lane (chief-zeta)"
rm "$LF/chief-load.jsonl"
rc=0; livef >/dev/null 2>&1 || rc=$?
check "the next checkpoint writes that close row once and drops the session (exit 0)" "$rc $(wc -l < "$LF/chief-load.jsonl" | tr -d ' ') $(jq -c '.sessions | length' "$LF/chief-load-live.json")" "0 1 0"
rc=0; livef >/dev/null 2>&1 || rc=$?
check "and one more checkpoint adds no second one" "$rc $(wc -l < "$LF/chief-load.jsonl" | tr -d ' ')" "0 1"
if [ -z "$to" ]; then
    echo "skip - a close row whose write fails releases the record lock: neither timeout nor gtimeout exists on this host"
else
LG="$tmp/bucket-full"; mkdir -p "$LG"; : > "$LG/chief-g1.md"; : > "$LG/chief-g2.md"
python3 -I - "$T3DB" <<'PYT3'
import datetime, sqlite3, sys
db = sqlite3.connect(sys.argv[1])
now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")
for tid in ("t-g1", "t-g2"):
    db.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,?,?,?,NULL,NULL)", (tid, "p", "lane " + tid.replace("t-", "chief-"), now, now))
db.commit()
PYT3
liveg() { CLAUDE_CONFIG_DIR="$LC" "$to" 30 bash "$W" --bucket "$LG" --live-checkpoint --t3-db "$T3DB"; }
liveg >/dev/null 2>&1
python3 -I - "$T3DB" <<'PYT3'
import sqlite3, sys
db = sqlite3.connect(sys.argv[1])
db.execute("UPDATE orchestration_v2_projection_threads SET archived_at='2026-12-09T00:00:00.000Z' WHERE thread_id IN ('t-g1','t-g2')")
db.commit()
PYT3
printf '{"pad":"%s"}\n' "$(head -c 2100 /dev/zero | tr '\0' x)" > "$LG/chief-load.jsonl"
rc=0; (ulimit -f 2; liveg >/dev/null 2>&1) || rc=$?
check "a close row whose write fails does not hold the record lock: the next close is tried, both sessions stay listed (exit 1, not a hang)" "$rc $(jq -c '.sessions | length' "$LG/chief-load-live.json")" "1 2"
fi
rc=0; bash "$W" --bucket "$LB" --live-checkpoint --shift S-X >/dev/null 2>&1 || rc=$?
check "--live-checkpoint with a shift argument is a usage error" "$rc" "2"

NP="$tmp/bucket-prefix"; mkdir -p "$NP"
n=15
while IFS='|' read -r label body want; do
    sidp2="11754aaa-0000-4000-8000-0000000000$(printf '%02x' "$n")"; n=$((n+1)); sid=$sidp2
    {
        printf '{"type":"custom-title","customTitle":"S-%s","sessionId":"%s"}\n' "$label" "$sid"
        asst 00:00:00 p1 Bash '{"command":"bash /k/chief-wait.sh"}'
        peer 00:01:00 "$body"
    } > "$N/projects/p/$sidp2.jsonl"
    nw "$sidp2" --bucket "$NP" --shift "S-$label" --next-shift "S-$label-next" --workers-end 1 --rulings 0 --spans-unknown 0
    check "refused_milestone_msgs of the message [$body] is $want" "$(jq -r --arg s "S-$label" 'select(.shift == $s) | .refused_milestone_msgs' "$NP/chief-load.jsonl")" "$want"
done <<'ROWS'
TS|12:30 READY 7188|1
DASH|- MERGED 7187|1
EMD|— WRAPPED pr 7|1
COLON|: CHECKPOINT at 10|1
TSFIND|12:30 FINDING x|0
DASHBLK|- BLOCKED y|0
TSREADYX|12:30 READYX z|0
ROWS

LN="$tmp/cfg-nextleg"; mkdir -p "$LN/projects/p"; LH="$tmp/bucket-nextleg"; mkdir -p "$LH"
n=32
for title in HIMMEL-nextleg-2026-12-10a-roadmap-chief mychiefs Chief-roadmap; do
    sidn2="11754aaa-0000-4000-8000-0000000000$(printf '%02x' "$n")"; n=$((n+1))
    {
        printf '{"type":"custom-title","customTitle":"%s","sessionId":"%s"}\n' "$title" "$sidn2"
        asst 00:00:00 n1 Bash '{"command":"ls"}'
    } > "$LN/projects/p/$sidn2.jsonl"
done
CLAUDE_CONFIG_DIR="$LN" bash "$W" --bucket "$LH" --live-checkpoint --t3-db "$tmp/t3/absent.sqlite" >/dev/null 2>&1
check "a Claude chief session named <prefix>-...-chief is listed, a title that only contains or capitalises the word is not" "$(jq -r '[.sessions[] | .title] | join("|")' "$LH/chief-load-live.json")" "HIMMEL-nextleg-2026-12-10a-roadmap-chief"

TDB="$tmp/t3ctx/statev2.sqlite"; mkdir -p "$tmp/t3ctx"
python3 -I - "$TDB" <<'PYT3'
import datetime, sqlite3, sys
db = sqlite3.connect(sys.argv[1])
db.executescript("""
CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, project_id TEXT, title TEXT, active_provider_thread_id TEXT,
  created_at TEXT, updated_at TEXT, archived_at TEXT, deleted_at TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT PRIMARY KEY, provider TEXT, driver TEXT, provider_instance_id TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_provider_turns (provider_turn_id TEXT PRIMARY KEY, provider_thread_id TEXT, ordinal INTEGER, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_runs (run_id TEXT PRIMARY KEY, thread_id TEXT, provider_thread_id TEXT, status TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_turn_items (turn_item_id TEXT PRIMARY KEY, run_id TEXT, provider_thread_id TEXT, type TEXT, status TEXT);
CREATE TABLE orchestration_v2_projection_messages (message_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, role TEXT NOT NULL);
""")
now = datetime.datetime.now(datetime.timezone.utc)
f = lambda h: (now - datetime.timedelta(hours=h)).strftime("%Y-%m-%dT%H:%M:%S.000Z")
for tid, title, pid, driver in (("sc-a", "sub-chief a", "pa", "claudeAgent"), ("ch-x", "chief-x", "px", "claudeAgent"),
                                ("sc-n", "sub-chief n", "pn", "grok")):
    db.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,?,?,?,?,NULL,NULL,'{}')", (tid, "p", title, pid, f(9), f(0.1)))
    db.execute("INSERT INTO orchestration_v2_projection_provider_threads VALUES (?,?,?,NULL,'{}')", (pid, driver, driver))
db.execute("""INSERT INTO orchestration_v2_projection_provider_turns VALUES ('x1','px',1,'{"tokenUsage":{"usedTokens":99000}}'),
              ('n1','pn',1,'{"turnTokenUsage":{"usageStatus":"unavailable"}}')""")
db.commit()
PYT3
addturn() {
    python3 -I -c 'import sqlite3, sys; db = sqlite3.connect(sys.argv[1]); db.execute("INSERT INTO orchestration_v2_projection_provider_turns VALUES (?,?,?,?)", (sys.argv[2] + sys.argv[3], sys.argv[2], int(sys.argv[3]), "{\"tokenUsage\":{\"usedTokens\":%s}}" % sys.argv[4])); db.commit()' "$TDB" "$@"
}
TB="$tmp/bucket-t3ctx"; mkdir -p "$TB"; : > "$TB/chief-x.md"
gs=$(( $(date +%s) - 3600 ))
turn() { bash "$W" --bucket "$TB" --live-checkpoint --t3-db "$TDB" --thread "$1" --gen "$2" --gen-start "$3" --role subchief --slots 10 --workers "$4" "${@:5}"; }
sclive="$TB/chief-load-live.sc-a.json"
addturn pa 1 40000
check "a per-turn call prints the thread's figure" "$(turn sc-a 1 "$gs" 10 2>/dev/null)" "ctx=40000 known=1 turns=1"
addturn pa 2 55000; turn sc-a 1 "$gs" 10 >/dev/null 2>&1
addturn pa 3 70000
check "the figure rises turn by turn" "$(turn sc-a 1 "$gs" 10 2>/dev/null)" "ctx=70000 known=1 turns=3"
check "a per-turn call rewrites only that thread's live file: no record row, no bucket-wide or other thread's live file" "$(find "$TB" -mindepth 1 -exec basename {} \; | sort | tr '\n' ' ')" "chief-load-live.sc-a.json chief-x.md "
check "the live file holds the generation key, its start figure and its peak, never another chief thread's figure" "$(jq -c '[.key, .ctx_start, .ctx_peak, .ctx_end]' "$sclive")" '["t3:sc-a#gen1",40000,70000,70000]'
rc=0; turn sc-a 1 "$gs" 10 --close >/dev/null 2>&1 || rc=$?
check "--close appends one row and deletes the live file (exit 0)" "$rc $(wc -l < "$TB/chief-load.jsonl" | tr -d ' ') $(test -e "$sclive" && echo kept || echo gone)" "0 1 gone"
check "the close row is schema 3, keyed t3:<id>#gen<g>, with every Design 8 field" "$(jq -c '[.schema, .shift, .role, .slots, .gen, .runs, .ctx_start, .ctx_end, .ctx_peak, .context_known, .workers_end, (.workers_mean == 10), .provider, .closed_by]' "$TB/chief-load.jsonl")" '[3,"t3:sc-a#gen1","subchief",10,1,3,40000,70000,70000,1,10,true,"claudeAgent","close"]'
check "hours run from --gen-start, not the thread's creation 9 hours back" "$(jq -r '.hours >= 0.99 and .hours <= 1.05' "$TB/chief-load.jsonl")" "true"
check "the started_at of the row is --gen-start" "$(jq -r '.started_at' "$TB/chief-load.jsonl")" "$(date -u -d "@$gs" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || python3 -I -c 'import datetime, sys; print(datetime.datetime.fromtimestamp(int(sys.argv[1]), datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"))' "$gs")"
check "the schema 3 keys come after every schema 2 key" "$(jq -r 'keys_unsorted | (index("refused_milestone_msgs") < index("role")) and (index("role") < index("closed_by"))' "$TB/chief-load.jsonl")" "true"
rc=0; turn sc-a 1 "$gs" 10 --close >/dev/null 2>&1 || rc=$?
check "a second --close appends nothing and leaves no live file (exit 0)" "$rc $(wc -l < "$TB/chief-load.jsonl" | tr -d ' ') $(test -e "$sclive" && echo kept || echo gone)" "0 1 gone"
gs2=$(( $(date +%s) - 3600 ))
addturn pa 4 20000
turn sc-a 2 "$gs2" 2 >/dev/null 2>&1
addturn pa 5 35000
turn sc-a 2 "$gs2" 8 >/dev/null 2>&1
jq --argjson g "$gs2" '.last_call = $g + 1200 | .worker_seconds = 2400' "$sclive" > "$tmp/l.json" && mv "$tmp/l.json" "$sclive"
rc=0; turn sc-a 2 "$gs2" 8 --close >/dev/null 2>&1 || rc=$?
check "generation 2 of the same thread gets its own row (exit 0, two rows)" "$rc $(jq -r '.shift' "$TB/chief-load.jsonl" | tr '\n' ' ')" "0 t3:sc-a#gen1 t3:sc-a#gen2 "
check "untimed turns on the same provider count from generation 2's first checkpoint" \
    "$(jq -c 'select(.gen == 2) | [.ctx_start, .ctx_end, .runs]' "$TB/chief-load.jsonl")" '[20000,35000,2]'
check "workers_mean is time-weighted: 2 for 20 minutes, then 8 for 40, is 6, not the mean of the ends" "$(jq -r 'select(.gen == 2) | (.workers_mean >= 5.95 and .workers_mean <= 6.05) and .workers_start == 2 and .workers_peak == 8 and .workers_end == 8' "$TB/chief-load.jsonl")" "true"
check "a provider with no figure prints ctx=- known=0" "$(turn sc-n 1 "$gs" 3 2>/dev/null)" "ctx=- known=0 turns=1"
turn sc-n 1 "$gs" 3 --close >/dev/null 2>&1
check "its close row has null context, never 0, and real hours, runs and workers" "$(jq -c 'select(.shift == "t3:sc-n#gen1") | [.context_known, .ctx_start, .ctx_end, .ctx_peak, .runs, (.workers_mean == 3), (.hours > 0.9)]' "$TB/chief-load.jsonl")" '[0,null,null,null,1,true,true]'
gs3=$(( $(date +%s) - 10800 ))
addturn pa 6 70000
turn sc-a 3 "$gs3" 4 >/dev/null 2>&1
rows_before="$(wc -l < "$TB/chief-load.jsonl" | tr -d ' ')"
rc=0; bash "$W" --bucket "$TB" --live-checkpoint --t3-db "$TDB" >/dev/null 2>&1 || rc=$?
check "the bucket-wide checkpoint leaves a fresh per-thread live file alone (exit 0, no row)" "$rc $(test -e "$sclive" && echo kept || echo gone) $(wc -l < "$TB/chief-load.jsonl" | tr -d ' ')" "0 kept $rows_before"
stale=$(( $(date +%s) - 7300 ))
jq --argjson t "$stale" '.last_call = $t | .worker_seconds = ($t - .gen_start) * .workers_end' "$sclive" > "$tmp/l.json" && mv "$tmp/l.json" "$sclive"
rc=0; bash "$W" --bucket "$TB" --live-checkpoint --t3-db "$TDB" >/dev/null 2>&1 || rc=$?
check "the bucket-wide checkpoint closes a per-thread live file 2 hours stale, closed_by pulse, ended at its last call (exit 0)" "$rc $(test -e "$sclive" && echo kept || echo gone) $(jq -c 'select(.shift == "t3:sc-a#gen3") | [.closed_by, (.hours > 0.9 and .hours < 1.0)]' "$TB/chief-load.jsonl")" '0 gone ["pulse",true]'
check "the bucket-wide checkpoint still writes its own live file" "$(test -f "$TB/chief-load-live.json" && echo file || echo none)" "file"
addturn pa 7 60000
sqlite3 "$TDB" "UPDATE orchestration_v2_projection_provider_turns
    SET payload_json = json_set(payload_json, '$.startedAt', strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
    WHERE provider_turn_id = 'pa7';"
check "a timestamped turn resumes the pulse-closed generation after an untimed turn" "$(turn sc-a 3 "$gs3" 2 2>/dev/null)" "ctx=60000 known=1 turns=2"
rc=0
turn sc-a 3 "$gs3" 2 --close >/dev/null 2>&1 || rc=$?
turn sc-a 3 "$gs3" 2 --close >/dev/null 2>&1 || rc=$?
check "the resumed close and retry succeed and leave no live file" "$rc $(test -e "$sclive" && echo kept || echo gone)" "0 gone"
check "a resumed close and retry preserve the earlier peak and all turns exactly once" \
    "$(jq -sc '[.[] | select(.gen == 3) | [.closed_by, .runs, .ctx_start, .ctx_end, .ctx_peak, .workers_start, .workers_end]]' "$TB/chief-load.jsonl")" \
    '[["pulse",1,70000,70000,70000,4,4],["close",2,70000,60000,70000,4,2]]'
check "the last worker count carries through the idle interval" \
    "$(jq -r 'select(.gen == 3 and .closed_by == "close") | .workers_mean > 3.99 and .workers_mean <= 4' "$TB/chief-load.jsonl")" "true"
check "the report counts only the resumed close for generation 3" \
    "$(python3 "$HERE/chief-load-report.py" "$TB" | grep '^shift t3:sc-a#gen3' | awk '{print $10}')" "60000"
sqlite3 "$TDB" "UPDATE orchestration_v2_projection_provider_turns
    SET payload_json = json_set(payload_json, '$.startedAt', datetime($gs - 1, 'unixepoch'))
    WHERE provider_thread_id = 'px';"
check "a new generation with no turns does not inherit context" "$(turn ch-x 2 "$gs" 2 2>/dev/null)" "ctx=- known=0 turns=0"
addturn px 2 22000
addturn px 3 33000
sqlite3 "$TDB" "UPDATE orchestration_v2_projection_provider_turns
    SET payload_json = json_set(payload_json, '$.startedAt', strftime('%Y-%m-%dT%H:%M:%fZ', $gs + ordinal - 2, 'unixepoch'))
    WHERE provider_thread_id = 'px' AND ordinal >= 2;"
turn ch-x 2 "$gs" 2 --close >/dev/null 2>&1
check "the generation includes the turn at its start and later turns, even between checkpoints" \
    "$(jq -c 'select(.shift == "t3:ch-x#gen2") | [.ctx_start, .ctx_end, .runs]' "$TB/chief-load.jsonl")" '[22000,33000,2]'
rc=0; turn sc-a 4 "$(( $(date +%s) + 3600 ))" 2 >/dev/null 2>&1 || rc=$?
check "a future generation start is rejected without creating live state" "$rc $(test -e "$sclive" && echo kept || echo gone)" "2 gone"
for bad in "--workers 3" "--close" "--thread sc-a --gen 1 --gen-start $gs --role boss --slots 1 --workers 1" \
           "--thread sc-a --gen-start $gs --role chief --slots 1 --workers 1" "--thread a/b --gen 1 --gen-start $gs --role chief --slots 1 --workers 1" \
           "--thread sc-a --gen 1 --gen-start $gs --role chief --slots 1 --workers 1 --workers-end 2"; do
    rc=0; read -r -a bad_args <<< "$bad"; bash "$W" --bucket "$TB" --live-checkpoint --t3-db "$TDB" "${bad_args[@]}" >/dev/null 2>&1 || rc=$?
    check "--live-checkpoint $bad is a usage error" "$rc" "2"
done
rc=0; bash "$W" --bucket "$TB" --shift S-1 --next-shift S-2 --workers-end 1 --rulings 0 --spans-unknown 0 --thread sc-a >/dev/null 2>&1 || rc=$?
check "--thread outside --live-checkpoint is a usage error" "$rc" "2"

RDB="$tmp/t3role/statev2.sqlite"; mkdir -p "$tmp/t3role"
python3 -I - "$RDB" <<'PYT3'
import datetime, json, sqlite3, sys
db = sqlite3.connect(sys.argv[1])
db.executescript("""
CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, project_id TEXT NOT NULL, title TEXT NOT NULL,
  created_at TEXT NOT NULL, updated_at TEXT NOT NULL, archived_at TEXT, deleted_at TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_runs (run_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL);
CREATE TABLE orchestration_v2_projection_messages (message_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, role TEXT NOT NULL);
""")
now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")
rows = [("r-chief", "Epoch 16 chief priorities", None, "claudeAgent"),
        ("r-sub", "E16 T1 Sub-Chief: ship line", "r-chief", "claudeAgent"),
        ("r-build", "E16 T1 builder: lane-test-chief-wait-stream", "r-sub", "claudeAgent_worker-impl"),
        ("r-reg", "Epoch 17 line", None, "claudeAgent"),
        ("r-inst", "Epoch 18 line", None, "claudeAgent_chief"),
        ("r-plain", "tidy the notes", None, "claudeAgent"),
        ("r-help", "read one file", "r-plain", "claudeAgent")]
for tid, title, parent, instance in rows:
    payload = {"providerInstanceId": instance, "lineage": {"parentThreadId": parent, "relationshipToParent": "subagent" if parent else None}}
    db.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,?,?,?,NULL,NULL,?)", (tid, "p", title, now, now, json.dumps(payload)))
db.execute("INSERT INTO orchestration_v2_projection_threads VALUES ('r-bad','p','a broken payload',?,?,NULL,NULL,'{')", (now, now))
db.execute("UPDATE orchestration_v2_projection_threads SET payload_json='{' WHERE thread_id='r-reg'")
db.commit()
PYT3
printf '{"v":1,"chiefs":{"e17":{"state":"active","threadId":"r-reg"}}}\n' > "$CP_STATE_DIR/chief-target.json"
RB="$tmp/bucket-role"; mkdir -p "$RB"; RC="$tmp/cfg-role"; mkdir -p "$RC/projects"
liver() { CLAUDE_CONFIG_DIR="$RC" bash "$W" --bucket "$RB" --live-checkpoint --t3-db "$RDB"; }
rc=0; rout1="$(liver 2>/dev/null)" || rc=$?
check "the role checkpoint exits 0 beside a thread with a broken payload" "$rc" "0"
listed="$(jq -r '[.sessions[].id] | sort | join(" ")' "$RB/chief-load-live.json")"
check "the live list holds the chief, the sub-chief, the registered chief and the chief-instance thread, never a builder or an ordinary delegating thread" "$listed" "r-chief r-inst r-reg r-sub"
check "the checkpoint says why an active session has no record row yet" "$(printf '%s\n' "$rout1" | grep -c 'record row once it leaves the active list')" "1"
python3 -I - "$RDB" <<'PYT3'
import sqlite3, sys
db = sqlite3.connect(sys.argv[1])
db.execute("UPDATE orchestration_v2_projection_threads SET archived_at='2026-12-09T00:00:00.000Z'")
db.commit()
PYT3
rc=0; liver >/dev/null 2>&1 || rc=$?
check "the checkpoint that writes the rows exits 0" "$rc" "0"
rrows() { jq -r --arg p "t3:$1@" 'select(.shift | startswith($p)) | .shift' "$RB/chief-load.jsonl" 2>/dev/null | wc -l | tr -d ' '; }
check "a chief titled 'Epoch 16 chief priorities' gets a row" "$(rrows r-chief)" "1"
check "a sub-chief titled 'E16 T1 Sub-Chief: ship line' gets a row" "$(rrows r-sub)" "1"
check "a registered chief with a broken payload gets a row" "$(rrows r-reg)" "1"
check "a builder whose title contains test-chief-wait-stream gets no row" "$(rrows r-build)" "0"
rm -f "$CP_STATE_DIR/chief-target.json"

check "every live writer call of the new fixtures exits 0" "${bad_writes# }" ""
writers="$(git -C "$REPO_REAL" grep -l -F 'chief-load.jsonl' -- scripts marketplace ':!*.md' ':!*/test-*.sh' | sort | tr '\n' ' ')"
check "no script but the writer and its reader names the record (one writer)" "$writers" \
    "scripts/handover/chief-kit/chief-load-report.py scripts/handover/chief-load-row.sh "
bwriters="$(git -C "$REPO_REAL" grep -l -F 'chief-load-backfill.jsonl' -- scripts marketplace ':!*.md' ':!*/test-*.sh' | sort | tr '\n' ' ')"
check "no script but the writer and its reader names the backfill record (one writer)" "$bwriters" \
    "scripts/handover/chief-kit/chief-load-report.py scripts/handover/chief-load-row.sh "
check "the reader opens the record read-only" "$(grep -cE "open\([^)]*['\"][aw+]" "$HERE/chief-load-report.py")" "0"

FB="$tmp/fwd-bucket"; mkdir -p "$FB"
fwd_rc=0; bash "$HERE/chief-load-row.sh" --bucket "$FB" --shift S-FWD --next-shift S-NEXT --workers-end 3 --rulings 1 --spans-unknown 0 >/dev/null 2>&1 || fwd_rc=$?
check "old chief-kit/chief-load-row.sh forwarder appends a row cleanly" "0:S-FWD" "$fwd_rc:$(jq -r '.shift' "$FB/chief-load.jsonl" 2>/dev/null)"

mkdir -p "$tmp/fwd/chief-kit"
cp "$HERE/chief-load-row.sh" "$tmp/fwd/chief-kit/chief-load-row.sh"
cat > "$tmp/fwd/chief-load-row.sh" <<'EOF'
#!/usr/bin/env bash
IFS='|'; printf 'forwarded:%s\n' "$*"
exit 42
EOF
chmod +x "$tmp/fwd/chief-load-row.sh"
fwd_rc=0; fwd_out="$(bash "$tmp/fwd/chief-kit/chief-load-row.sh" --bucket "/dir with space" --live-checkpoint 2>&1)" || fwd_rc=$?
check "old chief-kit/chief-load-row.sh delegates to ../chief-load-row.sh with args and exit intact" "42:forwarded:--bucket|/dir with space|--live-checkpoint" "$fwd_rc:$fwd_out"

if [ "$fails" -eq 0 ]; then echo "ALL PASS"; else echo "$fails FAILED"; exit 1; fi
