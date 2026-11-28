#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO_REAL="$(cd "$HERE/../../.." && pwd)"
W="$HERE/chief-load-row.sh"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/chief-load-row.XXXXXX")" || exit 1
trap 'rm -rf "$tmp"' EXIT
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); fi; }
unset CLAUDE_CODE_SESSION_ID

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
    res 00:01:06 r1 $'1:WAKE tick changed=tasks\nDUTY go-owed HIMMEL-1 pr 5'
    asst 00:01:10 a4 Bash '{"command":"grep -n WAKE /tmp/x/tasks/b1.output"}' r2
    res 00:01:11 r2 '1:WAKE tick changed=tasks'
    usr 00:02:00 "$(jq -Rs . <<<'<task-notification><task-id>m1</task-id><summary>Monitor event: "waiter"</summary><event>WAKE tick changed=usage</event></task-notification>')"
    nf 00:03:00 b2 tw1
    asst 00:03:05 a5 Bash '{"command":"grep -n WAKE /tmp/x/tasks/b2.output"}' r3
    res 00:03:06 r3 $'1:WAKE chief-duty dispatch-owed\n2:DUTY go-owed HIMMEL-2 pr 6'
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
N="$tmp/cfg-n"; mkdir -p "$N/projects/p"; NB="$tmp/bucket-n"; mkdir -p "$NB"; nrec="$NB/chief-load.jsonl"
sidn=11754aaa-0000-4000-8000-000000000001; sido=11754aaa-0000-4000-8000-000000000002
sid=$sidn; fx S-N1 > "$N/projects/p/$sidn.jsonl"
CLAUDE_CONFIG_DIR="$N" CLAUDE_CODE_SESSION_ID="$sidn" bash "$W" --bucket "$NB" --shift S-N1 --next-shift S-N2 --workers-end 3 --rulings 0 --spans-unknown 0 >/dev/null 2>&1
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
CLAUDE_CONFIG_DIR="$N" CLAUDE_CODE_SESSION_ID="$sido" bash "$W" --bucket "$NB" --shift S-N2 --next-shift S-N3 --workers-end 3 --rulings 0 --spans-unknown 0 >/dev/null 2>&1
check "prev_tail_calls is the predecessor transcript's calls after its chief.sh next" "$(tail -n 1 "$nrec" | jq -r '"\(.shift) \(.prev_tail_calls)"')" "S-N2 2"
rm "$N/projects/p/$sido.jsonl" "$N/projects/p/$sidn.jsonl"
sidp=11754aaa-0000-4000-8000-000000000003; sid=$sidp; fx S-N3 > "$N/projects/p/$sidp.jsonl"
CLAUDE_CONFIG_DIR="$N" CLAUDE_CODE_SESSION_ID="$sidp" bash "$W" --bucket "$NB" --shift S-N3 --next-shift S-N4 --workers-end 3 --rulings 0 --spans-unknown 0 >/dev/null 2>&1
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
CLAUDE_CONFIG_DIR="$N" CLAUDE_CODE_SESSION_ID="$sidw" bash "$W" --bucket "$NW" --shift S-W --next-shift S-X --workers-end 1 --rulings 0 --spans-unknown 0 >/dev/null 2>&1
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
CLAUDE_CONFIG_DIR="$N" CLAUDE_CODE_SESSION_ID="$sidd" bash "$W" --bucket "$ND" --shift S-D1 --next-shift S-D2 --workers-end 1 --rulings 0 --spans-unknown 0 >/dev/null 2>&1
check "a WAKE line counts once per waiter output file (two files, one text: two; a reread after another turn: not again; a .output outside tasks/ is no waiter output)" "$(jq -c '.wakes_by_kind' "$ND/chief-load.jsonl")" '{"tick":2}'
check "a go.sh call chained after auto-go.sh is the GO of its own PR" "$(jq -r '.ready_to_go_min' "$ND/chief-load.jsonl")" "1.5"
check "the fixture puts a FIFO named like a transcript under projects" "$(mkfifo "$N/projects/p/fifo.jsonl" && echo made)" "made"
rc=0; CLAUDE_CONFIG_DIR="$N" timeout 30 bash "$W" --bucket "$ND" --shift S-D2 --next-shift S-D3 --workers-end 1 --rulings 0 --spans-unknown 0 >/dev/null 2>&1 || rc=$?
check "a FIFO named like a transcript under projects does not block the predecessor search" "$rc $(tail -n 1 "$ND/chief-load.jsonl" | jq -r '"\(.shift) \(.prev_tail_calls)"')" "0 S-D2 null"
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
CLAUDE_CONFIG_DIR="$N" CLAUDE_CODE_SESSION_ID="$side" bash "$W" --bucket "$NE" --shift S-E1 --next-shift S-E2 --workers-end 1 --rulings 0 --spans-unknown 0 >/dev/null 2>&1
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
CLAUDE_CONFIG_DIR="$N" CLAUDE_CODE_SESSION_ID="$sidu" bash "$W" --bucket "$NU" --shift S-U1 --next-shift S-U2 --workers-end 1 --rulings 0 --spans-unknown 0 >/dev/null 2>&1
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
CLAUDE_CONFIG_DIR="$N" CLAUDE_CODE_SESSION_ID="$sidv" bash "$W" --bucket "$NV" --shift S-V1 --next-shift S-V2 --workers-end 1 --rulings 0 --spans-unknown 0 >/dev/null 2>&1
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
CLAUDE_CONFIG_DIR="$N" CLAUDE_CODE_SESSION_ID="$sidx" bash "$W" --bucket "$NX" --shift S-X1 --next-shift S-X2 --workers-end 1 --rulings 0 --spans-unknown 0 >/dev/null 2>&1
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
CLAUDE_CONFIG_DIR="$N" CLAUDE_CODE_SESSION_ID="$sidy" bash "$W" --bucket "$NY" --shift S-Y1 --next-shift S-Y2 --workers-end 1 --rulings 0 --spans-unknown 0 >/dev/null 2>&1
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

writers="$(git -C "$REPO_REAL" grep -l -F 'chief-load.jsonl' -- scripts marketplace ':!*.md' ':!*/test-*.sh' | sort | tr '\n' ' ')"
check "no script but the writer and its reader names the record (one writer)" "$writers" \
    "scripts/handover/chief-kit/chief-load-report.py scripts/handover/chief-kit/chief-load-row.sh "
bwriters="$(git -C "$REPO_REAL" grep -l -F 'chief-load-backfill.jsonl' -- scripts marketplace ':!*.md' ':!*/test-*.sh' | sort | tr '\n' ' ')"
check "no script but the writer and its reader names the backfill record (one writer)" "$bwriters" \
    "scripts/handover/chief-kit/chief-load-report.py scripts/handover/chief-kit/chief-load-row.sh "
check "the reader opens the record read-only" "$(grep -cE "open\([^)]*['\"][aw+]" "$HERE/chief-load-report.py")" "0"

if [ "$fails" -eq 0 ]; then echo "ALL PASS"; else echo "$fails FAILED"; exit 1; fi
