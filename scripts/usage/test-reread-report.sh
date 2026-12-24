#!/usr/bin/env bash
# scripts/usage/test-reread-report.sh -- fixture test for reread-report.sh.
# Platform guard: pure bash 3.2-safe + jq + node.
# Promise: (what would break) a copied call is counted twice, a T3 thread loses its role, or a finished call is reported as skipped.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPORT="$HERE/reread-report.sh"
export TZ=UTC

BASE="${TMPDIR:-$HOME/himmel_tmp}"
mkdir -p "$BASE" || exit 1
ROOT="$(mktemp -d "$BASE/test-reread-report.XXXXXX")" || exit 1
trap 'chmod -R u+rwx "$ROOT" 2>/dev/null; rm -rf "$ROOT"' EXIT
PROJ="$ROOT/projects"; SLUG="$PROJ/slug"; mkdir -p "$SLUG"
FAIL=0
check() {
  if [ "$2" != "$3" ]; then echo "FAIL: $1 -- expected [$2] got [$3]" >&2; FAIL=1; else echo "ok: $1"; fi
}

arow() {
  jq -nc --arg s "$1" --arg ts "$2" --arg id "$3" --argjson i "$4" --argjson cr "$5" --argjson cc "$6" \
    '{type:"assistant",sessionId:$s,timestamp:$ts,requestId:("req_"+$id),message:{id:$id,model:"claude-opus-5-5",
      content:[{type:"text",text:"x"}],
      usage:({input_tokens:$i,output_tokens:5,cache_creation_input_tokens:$cc} + (if $cr == null then {} else {cache_read_input_tokens:$cr} end))}}'
}

W="aaaaaaaa-0000-0000-0000-000000000001"
C="bbbbbbbb-0000-0000-0000-000000000002"
U="cccccccc-0000-0000-0000-000000000003"
Z="dddddddd-0000-0000-0000-000000000004"
{
  echo '{"type":"custom-title","customTitle":"ACME-9001-N9001-thing","sessionId":"'$W'"}'
  arow $W 2026-11-04T10:00:00.000Z w1 10 1000 90
  arow $W 2026-11-04T10:00:00.000Z w1 10 1000 90
  arow $W 2026-11-04T10:30:00.000Z w2 10 2000 90
  echo '{"type":"assistant","sessionId":"'$W'","timestamp":"2026-11-04T10:31:00.000Z","message":{"usage":{"cache_read_input_tokens":'
  arow $W 2026-11-04T11:15:00.000Z w3 10 4000 0
  arow $W 2026-11-05T10:00:00.000Z w4 10 7000 0
} > "$SLUG/$W.jsonl"
mkdir -p "$SLUG/$W/subagents" || exit 1
arow $W 2026-11-04T10:45:00.000Z s1 0 500 0 > "$SLUG/$W/subagents/agent-1.jsonl"
{
  echo '{"type":"custom-title","customTitle":"HIMMEL-nextleg-chief","sessionId":"'$C'"}'
  arow $C 2026-11-04T10:20:00.000Z c1 5 900 5
} > "$SLUG/$C.jsonl"
arow $U 2026-11-04T10:40:00.000Z u1 1 100 0 > "$SLUG/$U.jsonl"
{
  echo '{"type":"custom-title","customTitle":"ACME-9002-N9002-quiet","sessionId":"'$Z'"}'
  arow $Z 2026-11-04T12:00:00.000Z z1 1 null 0
} > "$SLUG/$Z.jsonl"

P="eeeeeeee-0000-0000-0000-000000000005"
{
  echo '{"type":"custom-title","customTitle":"ACME-9003-N9003-bg","sessionId":"'$P'"}'
  arow $P 2026-11-01T09:00:00.000Z p0 1 10 0
} > "$SLUG/$P.jsonl"
touch -t 202611010900.00 "$SLUG/$P.jsonl" || exit 1
mkdir -p "$SLUG/$P/subagents" || exit 1
arow $P 2026-11-04T13:00:00.000Z p1 1 0 0 > "$SLUG/$P/subagents/agent-1.jsonl"
mkdir -p "$PROJ/locked/inner" || exit 1
chmod 000 "$PROJ/locked" || exit 1

rep() { bash "$REPORT" --projects "$PROJ" "$@"; }

J="$(rep --day 2026-11-04 --json)" || exit 1
cell() { printf '%s' "$J" | jq -r --arg s "$1" --arg h "$2" ".rows[] | select(.session == \$s and .hour == \$h and .role != \"helper\") | $3"; }
hcell() { printf '%s' "$J" | jq -r --arg s "$1" --arg h "$2" ".rows[] | select(.session == \$s and .hour == \$h and .role == \"helper\") | $3"; }

check "the report script exists and prints JSON" "2026-11-04" "$(printf '%s' "$J" | jq -r '.day')"
check "a duplicated message counts once: turns of the worker hour 10, helpers apart" "2" "$(cell $W '2026-11-04 10' .turns)"
check "cache-read tokens of the worker hour 10 (duplicate dropped, helper apart)" "3000" "$(cell $W '2026-11-04 10' .cache_read)"
check "average context per turn of the worker hour 10" "1600" "$(cell $W '2026-11-04 10' .avg_context)"
check "the helper of the worker hour 10 has a row of its own" "1 500" "$(hcell $W '2026-11-04 10' '"\(.turns) \(.cache_read)"')"
check "a second hour is its own row" "4000" "$(cell $W '2026-11-04 11' .cache_read)"
check "a worker title maps to role worker" "worker" "$(cell $W '2026-11-04 10' .role)"
check "a chief title maps to role chief" "chief" "$(cell $C '2026-11-04 10' .role)"
check "a session with no title prints role unknown" "unknown" "$(cell $U '2026-11-04 10' .role)"
check "a session with no cache-read line prints zero" "0" "$(cell $Z '2026-11-04 12' .cache_read)"
check "a session with no cache-read line still counts its turn" "1" "$(cell $Z '2026-11-04 12' .turns)"
check "--day leaves the next day out" "0" "$(printf '%s' "$J" | jq '[.rows[] | select(.hour | startswith("2026-11-05"))] | length')"
check "a malformed line is skipped and counted" "1" "$(printf '%s' "$J" | jq -r '.totals.skipped_malformed')"
check "a parent file older than the day still names its recent helper turn" "ACME-9003-N9003-bg" "$(hcell $P '2026-11-04 13' .name)"
if [ "$(id -u)" != 0 ]; then
  check "an unreadable project directory is counted, not silently empty" "1" "$(printf '%s' "$J" | jq -r '.totals.unreadable')"
fi
check "the day total of cache reads" "8500" "$(printf '%s' "$J" | jq -r '.totals.cache_read')"
check "rows run biggest cache-read first" "$W" "$(printf '%s' "$J" | jq -r '.rows[0].session')"
check "by_role names the worker share of the day" "82.4" "$(printf '%s' "$J" | jq -r '.by_role[] | select(.role == "worker") | .share')"
check "by_role names the helper share of the day" "5.9" "$(printf '%s' "$J" | jq -r '.by_role[] | select(.role == "helper") | .share')"
check "by_role gives the worker session-hours, tokens per hour and context per call" "3 2333 1803" "$(printf '%s' "$J" | jq -r '.by_role[] | select(.role == "worker") | "\(.hours) \(.cache_read_per_hour) \(.avg_context)"')"
check "by_role names the chief share of the day" "10.6" "$(printf '%s' "$J" | jq -r '.by_role[] | select(.role == "chief") | .share')"

ALL="$(rep --json)" || exit 1
check "no --day reads every day" "2026-11-05 10" "$(printf '%s' "$ALL" | jq -r '.rows[] | select(.cache_read == 7000) | .hour')"

TXT="$(rep --day 2026-11-04)" || exit 1
check "the text table names the worker hour row" "1" "$(printf '%s\n' "$TXT" | grep -c "$(printf '%s' "$W" | cut -c1-8).*2026-11-04 10.*worker")"
check "the text report names the top source line" "1" "$(printf '%s\n' "$TXT" | grep -c '^top sources')"
check "the top sources are the worker, the chief and the untitled session" "$W,$C,$U" "$(printf '%s' "$J" | jq -r '[.top_sources[].session] | join(",")')"
check "the top sources carry their cache-read totals" "7500,900,100" "$(printf '%s' "$J" | jq -r '[.top_sources[].cache_read] | join(",")')"

check "an unknown flag is refused" "2" "$(rep --nope >/dev/null 2>&1 && echo 0 || echo $?)"
check "a bad day is refused" "2" "$(rep --day tomorrow >/dev/null 2>&1 && echo 0 || echo $?)"
check "an impossible calendar date is refused" "2" "$(rep --day 2026-02-31 >/dev/null 2>&1 && echo 0 || echo $?)"
check "a leap day is accepted" "0" "$(rep --day 2028-02-29 >/dev/null 2>&1 && echo 0 || echo $?)"

row() { arow "$@" | jq -c .; }
noid() { arow "$@" | jq -c 'del(.requestId, .message.id)'; }
split() { arow "$1" "$2" "$3" 10 1000 "$4" | jq -c --argjson o "$5" '.message.usage.output_tokens = $o | .message.usage.cache_creation = {ephemeral_5m_input_tokens: 0, ephemeral_1h_input_tokens: 500}'; }
title() { jq -nc --arg s "$1" --arg t "$2" '{type:"custom-title",customTitle:$t,sessionId:$s}'; }
q() { printf '%s' "$R" | jq -r "$1"; }
run() { R="$(bash "$REPORT" --projects "$1" --day 2026-11-04 --json)" || exit 1; }
owners() { q '[.rows | group_by(.session)[] | "\(.[0].session):\(map(.turns) | add)"] | join(" ")'; }

history() {
  row "$1" 2026-11-04T10:00:00.000Z h1 10 1000 0
  row "$1" 2026-11-04T10:10:00.000Z h2 10 1000 0
}

for pair in "0001 0002" "0002 0001"; do
  O="${pair% *}"; K="${pair#* }"; D="$ROOT/copy-$O/slug"; mkdir -p "$D" || exit 1
  history "$O" > "$D/$O.jsonl"
  sleep 0.1
  { history "$K"; row "$K" 2026-11-04T11:00:00.000Z k1 10 1000 0; } > "$D/$K.jsonl"
  run "${D%/slug}"
  check "original $O, copy $K with rewritten session ids: each call once, on the file made first" \
    "$(printf '%s\n%s\n' "$O:2" "$K:1" | sort | tr '\n' ' ' | sed 's/ $//')" "$(owners)"
  check "original $O: the copies left out are counted" "2" "$(q .totals.copies_left_out)"
done

D="$ROOT/verbatim/slug"; mkdir -p "$D" || exit 1
history 0009 > "$D/0001.jsonl"
sleep 0.1
history 0009 > "$D/0009.jsonl"
run "$ROOT/verbatim"
check "a copy that keeps the old session id loses even when its file is the older one" "0009:2" "$(owners)"

D="$ROOT/partial/slug"; mkdir -p "$D" || exit 1
row 0001 2026-11-04T10:10:00.000Z h2 10 1000 0 > "$D/0001.jsonl"
sleep 0.1
history 0002 > "$D/0002.jsonl"
run "$ROOT/partial"
check "a partial copy loses to the file whose calls start earlier" "0002:2" "$(owners)"

D="$ROOT/control/slug"; mkdir -p "$D" || exit 1
{ row 0001 2026-11-04T10:00:00.000Z x 10 1000 0; row 0001 2026-11-04T10:00:00.000Z y 10 1000 0
  noid 0001 2026-11-04T10:01:00.000Z n 10 1000 0; noid 0001 2026-11-04T10:01:00.000Z n 10 1000 0; } > "$D/0001.jsonl"
noid 0002 2026-11-04T10:01:00.000Z n 10 1000 0 > "$D/0002.jsonl"
run "$ROOT/control"
check "equal figures under two ids stay two calls, and calls without an id swallow none" "0001:4 0002:1" "$(owners)"
check "nothing of the control is a copy" "0" "$(q .totals.copies_left_out)"

D="$ROOT/cut/slug"; mkdir -p "$D" || exit 1
{ split 0001 2026-11-04T10:00:00.000Z f 0 0; split 0001 2026-11-04T10:00:00.000Z f 500 5; split 0001 2026-11-04T10:00:00.000Z g 0 0; } > "$D/0001.jsonl"
split 0002 2026-11-04T10:00:00.000Z g 500 5 > "$D/0002.jsonl"
run "$ROOT/cut"
check "an unfinished line with its finished line, here or in another file, is not skipped" "2 0" "$(q '"\(.totals.turns) \(.totals.skipped_malformed)"')"
split 0001 2026-11-04T10:00:00.000Z lost 0 0 > "$D/0001.jsonl"
cp "$D/0001.jsonl" "$D/0003.jsonl" || exit 1
rm "$D/0002.jsonl"
run "$ROOT/cut"
check "an unfinished line alone is one lost call, named by its reason" "0 1 1" "$(q '"\(.totals.turns) \(.totals.skipped_malformed) \(.totals.skipped_by_reason["cache-split-mismatch"])"')"

D="$ROOT/roles/slug"; mkdir -p "$D" || exit 1
n=0; WANT=""
while IFS='|' read -r want name; do
  n=$((n + 1))
  { title "r$n" "$name"; row "r$n" 2026-11-04T10:00:00.000Z "r$n" 10 1000 0; } > "$D/r$n.jsonl"
  WANT="${WANT}r$n=$want "
done <<'ROLES'
sub-chief|E15 T9 Sub-Chief: fleet
chief|Epoch 16 chief priorities
judge|E16 Trust Judge: a head
judge|E16 T2 critic: a spec
worker|E16 T7 worker fix the report
worker|Linux Ship ACME-9001
worker|E16 GCP Builder: a runner
worker|T12-F: a follow-up
worker|T3 builder: a gate
other|T3 Code (background compaction)
other|Fix the judge gate
other|Fix the judge gate: handle missing results
judge|Judge 13300: second look
judge|Trust Judge: second look
sub-chief|Sub-Chief: a queue
ROLES
n=$((n + 1))
{ jq -nc --arg s "r$n" '{type:"ai-title",aiTitle:"E16 T7 worker: ai named",sessionId:$s}'; row "r$n" 2026-11-04T10:00:00.000Z "r$n" 10 1000 0; } > "$D/r$n.jsonl"
WANT="${WANT}r$n=worker "
run "$ROOT/roles"
for w in $WANT; do
  check "role of title ${w%=*}" "${w#*=}" "$(q ".rows[] | select(.session == \"${w%=*}\") | .role")"
done

D="$ROOT/folder"; T="$D/-home-x--t3-worktrees-repo-t3-1"; mkdir -p "$T" "$D/-home-x-repo" || exit 1
row w4 2026-11-04T10:00:00.000Z w4 10 1000 0 > "$T/w4.jsonl"
for n in "$T/w1|Faster final check" "$T/w2|E16 Trust Judge: a head" "$D/-home-x-repo/w3|Faster final check"; do
  f="${n%%|*}"; s="${f##*/}"
  { title "$s" "${n#*|}"; row "$s" 2026-11-04T10:00:00.000Z "$s" 10 1000 0; } > "$f.jsonl"
done
run "$D"
check "a T3 worktree makes a worker of a title without a role and of no title, and a named role stays" "w1=worker w2=judge w3=other w4=worker" \
  "$(q '[.rows | sort_by(.session)[] | "\(.session)=\(.role)"] | join(" ")')"

D="$ROOT/helpers/slug"; mkdir -p "$D/0001/subagents" || exit 1
row 0001 2026-11-04T10:00:00.000Z m 10 1000 0 > "$D/0001.jsonl"
for n in 1 2; do row 0001 2026-11-04T10:0$n:00.000Z "a$n" 10 1000 0 > "$D/0001/subagents/agent-$n.jsonl"; done
row 0001 2026-11-04T10:09:00.000Z a3 10 1000 0 >> "$D/0001/subagents/agent-2.jsonl"
run "$ROOT/helpers"
check "two helpers of one parent in one hour are two session-hours" "2 3 1500" "$(q '.by_role[] | select(.role == "helper") | "\(.hours) \(.turns) \(.cache_read_per_hour)"')"

for out in "1 9" "9 9"; do
  D="$ROOT/midnight-${out% *}/slug"; mkdir -p "$D" || exit 1
  row 0001 2026-11-04T23:59:59.000Z z 10 1000 0 | jq -c --argjson o "${out% *}" '.message.usage.output_tokens = $o' > "$D/0001.jsonl"
  row 0002 2026-11-05T00:00:01.000Z z 10 1000 0 | jq -c --argjson o "${out#* }" '.message.usage.output_tokens = $o' > "$D/0002.jsonl"
  for want in "2026-11-04 " "2026-11-05 0001:1"; do
    R="$(bash "$REPORT" --projects "${D%/slug}" --day "${want%% *}" --json)" || exit 1
    check "a call finished after midnight in a copy counts on the day it ended, output $out, ${want%% *}" "${want#* }" "$(owners)"
  done
done

chmod 700 "$PROJ/locked"
BEFORE="$(cd "$PROJ" && find . -type f -exec cksum {} + | sort)"
rep --day 2026-11-04 --json >/dev/null || exit 1
check "transcripts are unchanged by a run" "$BEFORE" "$(cd "$PROJ" && find . -type f -exec cksum {} + | sort)"

if [ "$FAIL" -ne 0 ]; then echo "FAILED" >&2; exit 1; fi
echo "all ok"
