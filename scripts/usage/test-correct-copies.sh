#!/usr/bin/env bash
# scripts/usage/test-correct-copies.sh -- fixture test for correct-copies.mjs. Made-up session files only.
# Promise: a correction that loses or doubles a call, or that a stop leaves half done in the usage store, turns this red.
set -uo pipefail
unset CADENCE_USAGE_LEDGER HIMMEL_LEDGER_REGISTRY HANDOVER_DIR

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/../lib/himmel-tmp.sh" || exit 1
ROOT="$(himmel_tmp_mkdir test-correct-copies)" || exit 1
ROOT="$(cd "$ROOT" && pwd -P)" || exit 1
trap 'rm -rf "$ROOT"' EXIT
mkdir -p "$ROOT/home" "$ROOT/tmp" "$ROOT/bin"
for t in renice ionice; do printf '#!/bin/sh\nexit 0\n' > "$ROOT/bin/$t"; chmod +x "$ROOT/bin/$t"; done
export HOME="$ROOT/home" HIMMEL_TMP_ROOT="$ROOT" TMPDIR="$ROOT/tmp" TZ=UTC PATH="$ROOT/bin:$PATH"
export HIMMELCTL_CACHE_DIR="$ROOT/cache" HIMMEL_ROUTE_LEDGER="$ROOT/none.jsonl" HIMMEL_AGENTS_DIR="$ROOT/agents"
FAIL=0
check() {
  if [ "$2" != "$3" ]; then echo "FAIL: $1 -- expected [$2] got [$3]" >&2; FAIL=1; else echo "ok: $1"; fi
}

TEXT='{"type":"text","text":"x"}'
MARK=',"forkedFrom":{"sessionId":"a","messageUuid":"x"}'
title() { printf '{"type":"custom-title","customTitle":"%s"}\n' "$1"; }
call() {
  printf '{"type":"assistant","timestamp":"2026-11-%s.000Z","requestId":"req_%s","message":{"id":"%s","model":"claude-opus-5-5","content":[%s],"usage":{"input_tokens":1000000,"output_tokens":100000,"cache_read_input_tokens":5000000}}%s}\n' "$1" "$2" "$2" "$3" "${4:-}"
}
thread() {
  call 04T10:00:01 a1 "$TEXT" "${1:-}"
  call 04T10:00:02 a2 '{"type":"tool_use","id":"toolu_b","name":"Bash","input":{"command":"git commit -m x"}}' "${1:-}"
  call 04T10:00:03 a3 '{"type":"tool_use","id":"toolu_a","name":"Agent","input":{}}' "${1:-}"
}
chief_id=eeeeeeee-2222-4222-8222-000000000001
bash "$HERE/../handover/launch-record.sh" COR-next-chief chief native chief "$chief_id" || exit 1
projects() {
  local s="$1/slug"
  mkdir -p "$s/d/subagents" "$s/$chief_id/subagents"
  { title COR-1-N1-a; thread; } > "$s/a.jsonl"
  { title COR-1-N2-b; thread "$MARK"; call 04T10:00:11 b1 "$TEXT"; } > "$s/b.jsonl"
  { title COR-1-N3-c; thread "$MARK"; call 04T10:00:21 c1 "$TEXT"; } > "$s/0c.jsonl"
  { title COR-nextleg-chief; call 05T10:00:01 d1 "$TEXT"; } > "$s/d.jsonl"
  { title COR-next-chief; call 05T10:00:11 e1 "$TEXT"; } > "$s/$chief_id.jsonl"
  call 05T10:00:02 h1 "$TEXT" > "$s/d/subagents/agent-d.jsonl"
  { call 05T10:00:02 h1 "$TEXT" "$MARK"; call 05T10:00:12 h2 "$TEXT"; } > "$s/$chief_id/subagents/agent-e.jsonl"
  settle "$1"
}
settle() { find "$1" -name '*.jsonl' -exec touch -t 202611051200 {} +; }
collect() { bash "$HERE/usage-compute.sh" --projects "$2" --ledger "$ROOT/ledger.jsonl" --store "$1" --budget-seconds 0 > /dev/null 2> "$ROOT/collect.err" || { echo "FAIL: the collector stopped: $(tail -n 2 "$ROOT/collect.err")" >&2; : > "$ROOT/collector-stopped"; }; }
collect_without_the_rule() {
  local f
  rm -rf "$ROOT/unmarked"; cp -R "$2" "$ROOT/unmarked"
  find "$ROOT/unmarked" -name '*.jsonl' > "$ROOT/unmarked.txt"
  while IFS= read -r f; do sed 's/"forkedFrom"/"forkedFrxm"/' "$f" > "$ROOT/f" && mv "$ROOT/f" "$f"; done < "$ROOT/unmarked.txt"
  settle "$ROOT/unmarked"
  collect "$1" "$ROOT/unmarked"
}
fix() { node "$HERE/correct-copies.mjs" "$@"; }
must() { fix "$@" || { echo "FAIL: the correction stopped: $*" >&2; FAIL=1; }; }
rows() { bash "$HERE/usage-read.sh" --store "$1" --phase-cost | jq -cS 'select(.calls != 0)'; }
total() { rows "$1" | jq -s 'map(.calls) | add'; }
session_calls() { rows "$1" | jq -rs --arg s "$2" '[.[] | select(.session == $s) | .calls] | add // 0'; }
tickets() { bash "$HERE/usage-read.sh" --store "$1" | jq -cS 'del(.digest)'; }
phase_lines() { grep -c '"kind":"phase-cost"' "$1/records.jsonl"; }
bytes() { (cd "$1" && find . -type f ! -path './before-copies-*' ! -name '*.collect.lock' ! -path './.lock/*' | LC_ALL=C sort | xargs cksum) | cksum; }
backups() { find "$1" -maxdepth 1 -name 'before-copies-*' | wc -l | tr -d ' '; }
backup_of() { find "$1" -maxdepth 1 -name 'before-copies-*'; }
copy() { rm -rf "$ROOT/${1:?}"; mkdir "$ROOT/$1"; cp -Rp "$P" "$ROOT/$1/projects"; cp -Rp "$ROOT/old" "$ROOT/$1/store"; }

: > "$ROOT/ledger.jsonl"
P="$ROOT/projects"
projects "$P"
collect "$ROOT/new" "$P"
collect_without_the_rule "$ROOT/old" "$P"
check "the made-up store counts copies: 16 calls for 9" "16/9" "$(total "$ROOT/old")/$(total "$ROOT/new")"

copy m; M="$ROOT/m/store"
echo 2026-11-05 > "$M/copies-counted-until"
before="$(bytes "$M")"
fix --store "$M" --projects "$P" > "$ROOT/dry"; rc=$?
check "without --apply nothing is written" "0/$before/0" "$rc/$(bytes "$M")/$(backups "$M")"
check "without --apply the change is printed per day" \
  "2026-11-04  calls 11 -> 5  cache-read 55000000 -> 25000000  usd 77.00 -> 35.00  decided by name 0
2026-11-05  calls 5 -> 4  cache-read 25000000 -> 20000000  usd 35.00 -> 28.00  decided by name 0" "$(grep '^2026' "$ROOT/dry")"
check "copied helper rows are counted" "route-call rows that repeat a helper's tool id in another session, left as they are: 2" "$(grep '^route-call' "$ROOT/dry")"
routes="$(grep -c '"kind":"route-call"' "$M/records.jsonl")"
fix --store "$M" --projects "$P" --apply > "$ROOT/apply"; rc=$?
check "--apply gives the rows of a store built with the rule" "0/$(rows "$ROOT/new")" "$rc/$(rows "$M")"
check "the backup keeps the printed day comparison" "$(grep '^2026' "$ROOT/dry")" "$(cat "$(backup_of "$M")/comparison.txt")"
check "a full correction covers the last day with copies" "2026-11-05" "$(sed -n '2p' "$M/copies-counted-until")"
check "copied helper rows stay" "$routes" "$(grep -c '"kind":"route-call"' "$M/records.jsonl")"
check "--apply leaves no lock and no commit" "no" "$([ -e "$M/.lock" ] || [ -e "$M/.commit" ] || [ -e "$M/.commit.new" ] && echo yes || echo no)"
once="$(bytes "$M")"
fix --store "$M" --projects "$P" --apply > "$ROOT/again"; rc=$?
check "a second --apply finds nothing and writes nothing" "0/$once/1/1" "$rc/$(bytes "$M")/$(backups "$M")/$(grep -c 'nothing to do' "$ROOT/again")"
cp -Rp "$M" "$ROOT/m/undone"
fix --store "$ROOT/m/undone" --undo "$(backup_of "$ROOT/m/undone")" > /dev/null; rc=$?
check "--undo gives the same bytes back" "0/$before" "$rc/$(bytes "$ROOT/m/undone")"
lines="$(phase_lines "$M")"
collect "$M" "$P"
check "the next collector run corrects the ticket totals and appends no phase-cost row" "$(tickets "$ROOT/new")/$(rows "$ROOT/new")/$lines" "$(tickets "$M")/$(rows "$M")/$(phase_lines "$M")"
late="$(bytes "$M")"
fix --store "$M" --undo "$(backup_of "$M")" > /dev/null 2> "$ROOT/err"; rc=$?
check "--undo refuses after a collector run and changes nothing" "1/$late/1" "$rc/$(bytes "$M")/$(grep -c 'has written to the store since' "$ROOT/err")"

copy g; G="$ROOT/g"
rm "$G/projects/slug/b.jsonl"
must --store "$G/store" --projects "$G/projects" --apply > /dev/null
check "a copy whose file is gone: 9 calls, the original keeps its 3" "9/3/1" "$(total "$G/store")/$(session_calls "$G/store" a)/$(session_calls "$G/store" b)"

copy o; O="$ROOT/o"
rm "$O/projects/slug/a.jsonl" "$O/projects/slug/b.jsonl"
must --store "$O/store" --projects "$O/projects" --apply > "$ROOT/apply"
first="$(jq -r 'input_filename as $f | select(.meta.session | IN("a", "b")) | "\($f) \(.meta.session)"' "$O/store/phase-cost-state"/*.json | LC_ALL=C sort | head -n 1 | sed 's/.* //')"
check "the original's file is gone too: 9 calls, 3 of them decided by name" "9/1/1" \
  "$(total "$O/store")/$(grep -c '^2026-11-04 .* decided by name 3$' "$ROOT/apply")/$(grep -c '^calls decided by name: 3;' "$ROOT/apply")"
check "then the state with the smallest name among the gone ones has them" "yes" "$([ "$(session_calls "$O/store" "$first")" -ge 3 ] && echo yes || echo no)"
collect "$O/store" "$O/projects"
check "and the next collector run keeps the 9 calls" "9" "$(total "$O/store")"

copy h; H="$ROOT/h"
rm "$H/projects/slug/$chief_id/subagents/agent-e.jsonl"
must --store "$H/store" --projects "$H/projects" --apply > /dev/null
check "a copied helper file is gone: 9 calls, its own call stays in the phase of a chief's helper" "9/chief-turns 1" \
  "$(total "$H/store")/$(rows "$H/store" | jq -r 'select(.session == "agent-e") | "\(.phase) \(.calls)"')"

copy z; Z="$ROOT/z"
mkdir -p "$Z/projects/slug/a/subagents"
call 04T10:00:04 ah "$TEXT" > "$Z/projects/slug/a/subagents/agent-a.jsonl"
rm "$Z/projects/slug/a.jsonl"
za="$(jq -r 'select(.meta.session == "a") | input_filename' "$Z/store/phase-cost-state"/*.json)"
mv "$za" "$ROOT/za.json"
collect_without_the_rule "$Z/store" "$Z/projects"
mv "$ROOT/za.json" "$za"
check "the collector closed the rows of a deleted file" "0/14" "$(session_calls "$Z/store" a)/$(total "$Z/store")"
must --store "$Z/store" --projects "$Z/projects" --apply > /dev/null
check "a state whose rows are closed is not taken as the original: 9 calls and the helper's" "0/10" "$(session_calls "$Z/store" a)/$(total "$Z/store")"

T="$ROOT/two"; mkdir -p "$T/projects/slug"
call 04T10:00:05 x1 "$TEXT" > "$T/projects/slug/ta.jsonl"
{ call 04T10:00:01 x0 "$TEXT"; call 04T10:00:05 x1 "$TEXT"; } > "$T/projects/slug/tb.jsonl"
call 04T10:00:05 y1 "$TEXT" > "$T/projects/slug/tc.jsonl"
call 04T10:00:05 y1 "$TEXT" > "$T/projects/slug/td.jsonl"
call 04T10:00:05 w1 "$TEXT" > "$T/projects/slug/te.jsonl"
settle "$T/projects"; collect "$T/store" "$T/projects"
for f in "$T/store/phase-cost-state"/*_te.jsonl.json "$T/store/phase-cost-state"/*.json; do
  [ "$(jq -r .meta.session "$f")" != te ] || { jq -c 'del(.schema)' "$f" > "$ROOT/f" && mv "$ROOT/f" "$f"; break; }
done 2> /dev/null
must --store "$T/store" --projects "$T/projects" --apply > "$ROOT/apply"
check "two files without a mark: the one with the earlier first call keeps it, then the smaller path" "0/2/1/0" \
  "$(session_calls "$T/store" ta)/$(session_calls "$T/store" tb)/$(session_calls "$T/store" tc)/$(session_calls "$T/store" td)"
check "a state in the old format is named and keeps its call" "1/1" "$(grep -c '^states in the old format, left as they are: 1$' "$ROOT/apply")/$(session_calls "$T/store" te)"

V="$ROOT/v"; mkdir -p "$V/projects/one" "$V/projects/two" "$V/projects/three"
call 04T10:00:01 v1 "$TEXT" > "$V/projects/one/va.jsonl"
settle "$V/projects"; collect "$V/store" "$V/projects"
{ cat "$V/projects/one/va.jsonl"; call 04T10:00:02 v2 "$TEXT"; } > "$V/projects/two/va.jsonl"
rm "$V/projects/one/va.jsonl"
call 04T10:00:03 v3 "$TEXT" > "$V/projects/two/vb.jsonl"
settle "$V/projects"; collect "$V/store" "$V/projects"
mv "$V/projects/two/va.jsonl" "$V/projects/three/va.jsonl"
fix --store "$V/store" --projects "$V/projects" > "$ROOT/dry"
check "a session file that moved twice is no copy: nothing to do" "1/3" "$(grep -c 'nothing to do' "$ROOT/dry")/$(total "$V/store")"
collect "$V/store" "$V/projects"
check "and the collector counts its calls once at the new place" "3" "$(total "$V/store")"

copy w; W="$ROOT/w"
mkdir "$W/projects/other"; mv "$W/projects/slug/a.jsonl" "$W/projects/other/a.jsonl"
must --store "$W/store" --projects "$W/projects" --apply > "$ROOT/apply"
check "the original's file moved since the last collector run: it keeps its 3, none decided by name" "9/3/1" \
  "$(total "$W/store")/$(session_calls "$W/store" a)/$(grep -c '^calls decided by name: 0$' "$ROOT/apply")"
collect "$W/store" "$W/projects"
check "and the collector then counts it once at its new place" "9/3" "$(total "$W/store")/$(session_calls "$W/store" a)"

copy l; L="$ROOT/l"
rm -r "$L/store"; mv "$L/projects/slug/a.jsonl" "$L/a.jsonl"
collect_without_the_rule "$L/store" "$L/projects"
must --store "$L/store" --projects "$L/projects" --apply > "$ROOT/apply"
check "the original was never read: its 3 calls are decided by name" "9/0/1" "$(total "$L/store")/$(session_calls "$L/store" a)/$(grep -c '^calls decided by name: 3;' "$ROOT/apply")"
mv "$L/a.jsonl" "$L/projects/slug/a.jsonl"
collect "$L/store" "$L/projects"
check "the original arrives after the correction and is counted too" "12/3" "$(total "$L/store")/$(session_calls "$L/store" a)"
must --store "$L/store" --projects "$L/projects" --apply > /dev/null
check "a second correction then leaves its 3 calls only in the original" "9/3/$(rows "$ROOT/new")" "$(total "$L/store")/$(session_calls "$L/store" a)/$(rows "$L/store")"

copy u; U="$ROOT/u"
day() { rows "$1" | jq -c --arg d "$2" 'select(.day == $d)'; }
stored_day() { grep "\"day\":\"$2\"" "$1/records.jsonl" | cksum; }
seen_day() { jq -cS --arg d "$2" '[.meta.session, (.seen | with_entries(select((.value.attr // "") | startswith($d)))), (.agg | with_entries(select(.key | startswith($d))))]' "$1/phase-cost-state"/*.json | cksum; }
later="$(stored_day "$U/store" 2026-11-05)/$(seen_day "$U/store" 2026-11-05)"
echo 2026-11-05 > "$U/store/copies-counted-until"
must --store "$U/store" --projects "$U/projects" --until 2026-11-04 --apply > "$ROOT/apply"
check "a partial correction covers only the requested days" "2026-11-04" "$(sed -n '2p' "$U/store/copies-counted-until")"
check "--until corrects the day it names" "$(day "$ROOT/new" 2026-11-04)" "$(day "$U/store" 2026-11-04)"
check "and a later day stays byte for byte as it was" "$later/0" "$(stored_day "$U/store" 2026-11-05)/$(seen_day "$U/store" 2026-11-05)/$(grep -c '^2026-11-05' "$ROOT/apply")"
collect "$U/store" "$U/projects"
check "the collector then keeps both days" "$(day "$ROOT/new" 2026-11-04)/5" "$(day "$U/store" 2026-11-04)/$(day "$U/store" 2026-11-05 | jq -s 'map(.calls) | add')"
must --store "$U/store" --projects "$U/projects" --apply > /dev/null
check "a later run without --until corrects the rest" "$(rows "$ROOT/new")" "$(rows "$U/store")"

B="$ROOT/both"; mkdir -p "$B/projects/slug"
{ title COR-1-N5-s; call 04T10:00:01 s1 "$TEXT"; call 05T10:00:01 s2 "$TEXT"; } > "$B/projects/slug/sa.jsonl"
{ title COR-1-N6-s; call 04T10:00:01 s1 "$TEXT" "$MARK"; call 05T10:00:01 s2 "$TEXT" "$MARK"; call 05T10:00:02 s3 "$TEXT"; } > "$B/projects/slug/sb.jsonl"
settle "$B/projects"; collect "$B/new" "$B/projects"
collect_without_the_rule "$B/store" "$B/projects"; before="$(tickets "$B/store")"
must --store "$B/store" --projects "$B/projects" --until 2026-11-04 --apply > "$ROOT/apply"
collect "$B/store" "$B/projects"
check "copied calls on both sides of --until: the day rows keep the later ones and so does the ticket total" "1/3/1/$before" \
  "$(day "$B/store" 2026-11-04 | jq -s 'map(.calls) | add')/$(day "$B/store" 2026-11-05 | jq -s 'map(.calls) | add')/$(grep -c '^ticket totals: 1 sessions wait' "$ROOT/apply")/$(tickets "$B/store")"
must --store "$B/store" --projects "$B/projects" --apply > /dev/null
collect "$B/store" "$B/projects"
check "a later run without --until corrects both" "$(rows "$B/new")/$(tickets "$B/new")" "$(rows "$B/store")/$(tickets "$B/store")"

N="$ROOT/alone"; mkdir -p "$N/projects/slug/nc/subagents"
{ title COR-1-N1-n; call 04T10:00:01 n1 "$TEXT"; } > "$N/projects/slug/na.jsonl"
{ title COR-1-N2-n; call 04T10:00:01 n1 "$TEXT" "$MARK"; call 05T10:00:01 n2 "$TEXT" "$MARK"; } > "$N/projects/slug/nb.jsonl"
{ title COR-1-N3-n; call 04T10:00:01 n1 "$TEXT" "$MARK"; call 05T10:00:02 n3 "$TEXT"; } > "$N/projects/slug/nc.jsonl"
call 05T10:00:03 n4 "$TEXT" "$MARK" > "$N/projects/slug/nc/subagents/agent-nc.jsonl"
{ title COR-1-N4-n; call 04T10:00:01 n1 "$TEXT" "$MARK"; call 05T10:00:04 n5 "$TEXT"; } > "$N/projects/slug/nd.jsonl"
turns() { tickets "$1" | jq -r '.legs[] | "\(.name[6:8]):\(.turns)+\(.sub_turns)"' | LC_ALL=C sort | paste -sd ' ' -; }
collect_without_the_rule "$N/store" "$N/projects"
check "the ticket totals before the correction" "N1:1+0 N2:2+0 N3:2+1 N4:2+0" "$(turns "$N/store")"
must --store "$N/store" --projects "$N/projects" --until 2026-11-04 --apply > "$ROOT/apply"
collect "$N/store" "$N/projects"
check "a later copied call that stands in no other file, in the session's own file or a helper's: its ticket total waits too" \
  "1/4/1/1/N1:1+0 N2:2+0 N3:2+1 N4:1+0" \
  "$(day "$N/store" 2026-11-04 | jq -s 'map(.calls) | add')/$(day "$N/store" 2026-11-05 | jq -s 'map(.calls) | add')/$(grep -c '^ticket totals: 2 sessions wait' "$ROOT/apply")/$(grep -c '^ticket totals: 1 sessions are read again' "$ROOT/apply")/$(turns "$N/store")"
days="$(day "$N/store" 2026-11-04)/$(day "$N/store" 2026-11-05)"; before="$(bytes "$N/store")"
must --store "$N/store" --projects "$N/projects" --until 2026-11-04 --apply > "$ROOT/again"
check "the same --until again finds nothing, and the two sessions go on waiting" "1/$before" "$(grep -c 'nothing to do' "$ROOT/again")/$(bytes "$N/store")"
cp -Rp "$N/store" "$N/wider"
must --store "$N/wider" --projects "$N/projects" --until 2026-11-05 --apply > "$ROOT/wider"
must --store "$N/store" --projects "$N/projects" --apply > "$ROOT/apply"
collect "$N/wider" "$N/projects"
collect "$N/store" "$N/projects"
check "a later --until, or none, sends the waiting sessions back to the collector, though it takes out no call: their ticket totals fall, the day rows stay" \
  "1/1/N1:1+0 N3:1+0 N4:1+0/N1:1+0 N3:1+0 N4:1+0/$days" \
  "$(grep -c '^ticket totals: 2 sessions are read again' "$ROOT/wider")/$(grep -c '^ticket totals: 2 sessions are read again' "$ROOT/apply")/$(turns "$N/wider")/$(turns "$N/store")/$(day "$N/store" 2026-11-04)/$(day "$N/store" 2026-11-05)"
must --store "$N/store" --projects "$N/projects" --apply > "$ROOT/again"
check "and then nothing is left to do" "1" "$(grep -c 'nothing to do' "$ROOT/again")"

I="$ROOT/interim"; mkdir -p "$I/projects/slug"
{ title COR-1-N7-i; call 04T10:00:01 i1 "$TEXT" | sed 's/"output_tokens":100000/"output_tokens":1/'; } > "$I/projects/slug/ia.jsonl"
{ title COR-1-N8-i; call 04T10:00:01 i1 "$TEXT" "$MARK"; call 04T10:00:02 i2 "$TEXT"; } > "$I/projects/slug/ib.jsonl"
collect_without_the_rule "$I/store" "$I/projects"
cp -Rp "$I/store" "$I/present"; cp -Rp "$I/projects" "$I/read"
rm "$I/projects/slug/ia.jsonl"
must --store "$I/store" --projects "$I/projects" --apply > /dev/null
check "the original is gone and only its first usage was collected: it keeps the call with the copy's final usage" "1/1/200000/14" \
  "$(session_calls "$I/store" ia)/$(session_calls "$I/store" ib)/$(rows "$I/store" | jq -s 'map(.out) | add')/$(rows "$I/store" | jq -s 'map(.usd) | add')"
must --store "$I/store" --projects "$I/projects" --apply > "$ROOT/again"
check "and a second correction finds nothing" "1" "$(grep -c 'nothing to do' "$ROOT/again")"
must --store "$I/present" --projects "$I/read" --apply > /dev/null
check "an original that is still there keeps what its own file says" "100001" "$(rows "$I/present" | jq -s 'map(.out) | add')"

J="$ROOT/split"; mkdir -p "$J/projects/slug"
written() { sed "s/\"cache_read_input_tokens\":5000000/&,\"cache_creation_input_tokens\":1000000$1/"; }
call 04T10:00:01 j1 "$TEXT" | written '' > "$J/projects/slug/ja.jsonl"
call 04T10:00:01 j1 "$TEXT" "$MARK" | written ',"cache_creation":{"ephemeral_5m_input_tokens":0,"ephemeral_1h_input_tokens":1000000}' > "$J/projects/slug/jb.jsonl"
collect_without_the_rule "$J/store" "$J/projects"
rm "$J/projects/slug/ja.jsonl"
must --store "$J/store" --projects "$J/projects" --apply > /dev/null
check "equal token sums, and only the copy has the final split of the cache writes: the kept call takes it" "1/0/1000000" \
  "$(session_calls "$J/store" ja)/$(rows "$J/store" | jq -s 'map(.cc_5m) | add')/$(rows "$J/store" | jq -s 'map(.cc_1h) | add')"

copy r; R="$ROOT/r/store"; before="$(bytes "$R")"
check "a day in another form is refused" "1/$before" "$(fix --store "$R" --projects "$P" --until 4.11. --apply > /dev/null 2>&1; echo "$?/$(bytes "$R")")"
mkdir "$ROOT/empty"
refused() { fix "$@" > /dev/null 2> "$ROOT/err"; echo "$?/$(bytes "$R")"; }
check "a wrong --projects folder is refused" "1/$before" "$(refused --store "$R" --projects "$ROOT/empty" --apply)"
mkdir "$R/.lock"
check "a locked store is refused, with and without --apply" "1/$before 1/$before" "$(refused --store "$R" --projects "$P" --apply) $(refused --store "$R" --projects "$P")"
check "and the lock of the other run stays" "yes" "$([ -d "$R/.lock" ] && echo yes || echo no)"

cat > "$ROOT/stop.cjs" <<'JS'
const fs = require('node:fs');
const rename = fs.renameSync;
fs.renameSync = (from, to) => {
  rename(from, to);
  if (String(to).endsWith(process.env.STOP_AFTER)) process.kill(process.pid, process.env.STOP_SIGNAL);
};
require('node:module').syncBuiltinESMExports();
JS
cat > "$ROOT/gone.cjs" <<'JS'
const fs = require('node:fs');
const open = fs.openSync;
fs.openSync = (path, ...rest) => {
  if (String(path).endsWith('records.jsonl') && fs.existsSync(process.env.GONE)) {
    if (process.env.MOVED_TO) fs.renameSync(process.env.GONE, process.env.MOVED_TO); else fs.rmSync(process.env.GONE);
  }
  return open(path, ...rest);
};
require('node:module').syncBuiltinESMExports();
JS
cat > "$ROOT/meanwhile.cjs" <<'JS'
const fs = require('node:fs');
const open = fs.openSync;
const at = process.env.CHECKPOINT;
fs.openSync = (path, ...rest) => {
  if (String(path).endsWith('records.jsonl')) { fs.copyFileSync(at, `${at}.new`); fs.renameSync(`${at}.new`, at); }
  return open(path, ...rest);
};
require('node:module').syncBuiltinESMExports();
JS
copy q
CHECKPOINT="$ROOT/q/store/build-checkpoint.json" node --require "$ROOT/meanwhile.cjs" "$HERE/correct-copies.mjs" --store "$ROOT/q/store" --projects "$P" > "$ROOT/dry" 2> "$ROOT/err"; rc=$?
check "a collector run that commits while the change is only printed: no figure is shown" "1/0/1" "$rc/$(wc -l < "$ROOT/dry" | tr -d ' ')/$(grep -c 'wrote to the store meanwhile' "$ROOT/err")"

copy q; Q="$ROOT/q"; mkdir "$P/a"
GONE="$Q/projects/slug/a.jsonl" node --require "$ROOT/gone.cjs" "$HERE/correct-copies.mjs" --store "$Q/store" --projects "$Q/projects" --apply > /dev/null; rc=$?
check "a session file that disappears during the run counts as gone: 9 calls, it keeps its 3" "0/no/9/3" "$rc/$([ -e "$Q/projects/slug/a.jsonl" ] && echo yes || echo no)/$(total "$Q/store")/$(session_calls "$Q/store" a)"

copy q
GONE="$Q/projects/slug/a.jsonl" MOVED_TO="$Q/projects/a/a.jsonl" node --require "$ROOT/gone.cjs" "$HERE/correct-copies.mjs" --store "$Q/store" --projects "$Q/projects" --apply > "$ROOT/apply"; rc=$?
check "a session file that moves during the run is read at its new place" "0/yes/9/3/1" "$rc/$([ -e "$Q/projects/a/a.jsonl" ] && echo yes || echo no)/$(total "$Q/store")/$(session_calls "$Q/store" a)/$(grep -c '^calls decided by name: 0$' "$ROOT/apply")"

copy x; X="$ROOT/x"
mkdir "$X/projects/other"; mv "$X/projects/slug/b.jsonl" "$X/projects/other/b.jsonl"
must --store "$X/store" --projects "$X/projects" --apply > /dev/null
collect "$X/store" "$X/projects"
check "a copy that moved before the correction: the ticket totals are those of the rule" "$(tickets "$ROOT/new")" "$(tickets "$X/store")"

copy q
GONE="$Q/projects/slug/b.jsonl" MOVED_TO="$Q/projects/a/b.jsonl" node --require "$ROOT/gone.cjs" "$HERE/correct-copies.mjs" --store "$Q/store" --projects "$Q/projects" --apply > /dev/null
collect "$Q/store" "$Q/projects"
check "a copy that moves during the run: the ticket totals are those of the rule" "$(tickets "$ROOT/new")" "$(tickets "$Q/store")"

two_parents() {
  local d="$ROOT/$1"
  local s="$d/projects/slug"
  mkdir -p "$s/a/subagents"
  call 04T10:00:01 a1 "$TEXT" > "$s/a.jsonl"
  { call 04T10:00:02 x1 "$TEXT"; call 04T10:00:03 x2 "$TEXT"; } > "$s/a/subagents/agent-x.jsonl"
  collect_without_the_rule "$d/store" "$d/projects"
  mkdir -p "$s/b/subagents"
  { call 04T10:00:01 a1 "$TEXT" "$MARK"; call 04T10:00:04 b1 "$TEXT"; } > "$s/b.jsonl"
  { call 04T10:00:02 x1 "$TEXT" "$MARK"; call 04T10:00:03 x2 "$TEXT" "$MARK"; } > "$s/b/subagents/agent-x.jsonl"
  if [ -n "${2:-}" ]; then
    mkdir -p "$s/c/subagents"
    call 04T10:00:05 c1 "$TEXT" > "$s/c.jsonl"
    call 04T10:00:02 x1 "$TEXT" "$MARK" > "$s/c/subagents/agent-y.jsonl"
  fi
  collect_without_the_rule "$d/store" "$d/projects"
}
correct_collect_correct() {
  local d="$ROOT/$1"
  fix --store "$d/store" --projects "$d/projects" --apply > "$d/apply" || printf 'refused '
  printf '%s' "$(total "$d/store")"
  collect "$d/store" "$d/projects"
  printf '/%s' "$(total "$d/store")"
  fix --store "$d/store" --projects "$d/projects" --apply > /dev/null || printf 'refused '
  printf '/%s' "$(total "$d/store")"
}
two_parents n; N="$ROOT/n"; before="$(bytes "$N/store")"
cp -Rp "$N/store" "$N/undone"
must --store "$N/undone" --projects "$N/projects" --apply > /dev/null
fix --store "$N/undone" --undo "$(backup_of "$N/undone")" > /dev/null
undone="$?/$([ "$before" = "$(bytes "$N/undone")" ] && echo same || echo changed)"
kept="$(correct_collect_correct n)"
check "a helper name under two parents: 4 calls stay, it is named as left out, --undo gives the bytes back" \
  "4/4/4 1 0/same" "$kept $(grep -c '^helper names under two parents, left as they are: 1$' "$N/apply") $undone"
two_parents y third
echo 2026-11-05 > "$ROOT/y/store/copies-counted-until"
check "its call also in a third helper file of another name: counted twice, none lost" "6/6/6" "$(correct_collect_correct y)"
check "an unresolved helper copy keeps the warning" "2026-11-05" "$(cat "$ROOT/y/store/copies-counted-until")"

state_order() { printf '%s %s\n' "$(printf '%s' "slug/$1.jsonl" | cksum | tr ' ' _)" "$1"; }
vanished() {
  local d="$ROOT/$1"
  local s="$d/projects/slug"
  mkdir -p "$s" "$d/projects/other"
  thread "${4:-}" > "$s/$2.jsonl"
  { thread "$MARK"; call 04T10:00:11 m1 "$TEXT"; } > "$s/$3.jsonl"
  call 04T10:00:31 z1 "$TEXT" > "$s/stays.jsonl"
  collect_without_the_rule "$d/store" "$d/projects"
  [ -n "${4:-}" ] || rm "$s/$2.jsonl"
  mv "$s/$3.jsonl" "$d/projects/other/$3.jsonl"
  fix --store "$d/store" --projects "$d/projects" --apply > /dev/null || printf 'refused '
  call 04T10:00:12 m2 "$TEXT" >> "$d/projects/other/$3.jsonl"
  collect "$d/store" "$d/projects"
  printf '%s' "$(total "$d/store")"
  fix --store "$d/store" --projects "$d/projects" --apply > /dev/null || printf 'refused '
  printf '/%s' "$(total "$d/store")"
}
lower="$({ state_order oa; state_order ob; } | LC_ALL=C sort | head -n 1 | sed 's/.* //')"
higher=oa; [ "$lower" != oa ] || higher=ob
check "the original is gone and its copy moved and grows: no call is lost, in both orders of the state names" \
  "6/6 6/6" "$(vanished j "$higher" "$lower") $(vanished i "$lower" "$higher")"
check "no run read the original, one of two copies moved and grows: no call is lost, in both orders of the state names" \
  "6/6 6/6" "$(vanished unread1 "$higher" "$lower" "$MARK") $(vanished unread2 "$lower" "$higher" "$MARK")"

stopped() { STOP_AFTER="$2" STOP_SIGNAL="$3" node --require "$ROOT/stop.cjs" "$HERE/correct-copies.mjs" --store "$1" --projects "$P" --apply > /dev/null 2>&1; }
unlock() { rm -f "$1/.lock/pid"; rmdir "$1/.lock"; }
copy k; K="$ROOT/k/store"
cat > "$ROOT/claim-race.cjs" <<'EOF'
const fs = require('node:fs');
const { syncBuiltinESMExports } = require('node:module');
const mkdir = fs.mkdirSync;
fs.mkdirSync = (path, ...args) => {
  mkdir(path, ...args);
  if (path === process.env.RACE_USAGE_LOCK) fs.writeFileSync(`${path}/pid`, 'shell owner\n', { flag: 'wx' });
};
syncBuiltinESMExports();
EOF
RACE_USAGE_LOCK="$K/.lock" node --require "$ROOT/claim-race.cjs" "$HERE/correct-copies.mjs" \
  --store "$K" --projects "$P" --apply > "$ROOT/claim-race.out" 2>&1
rc=$?
check "copy correction refuses when a shell caller claims its freshly created directory" "1/shell owner/yes" \
  "$rc/$(cat "$K/.lock/pid" 2>/dev/null)/$(grep -q 'store locked:' "$ROOT/claim-race.out" && echo yes || echo no)"
for at in Z:apply /.commit:apply /.commit:collector .json:apply build-checkpoint.json:collector .commit.done:apply; do
  copy k; K="$ROOT/k/store"
  stopped "$K" "${at%%:*}" SIGKILL 2> /dev/null; rc=$?
  check "the run was killed after the rename to *${at%%:*} and its lock is left" "137/yes" "$rc/$([ -d "$K/.lock" ] && echo yes || echo no)"
  unlock "$K"
  [ "$at" != Z:apply ] || check "a stop before the staged commit leaves the old rows, states and checkpoint" \
    "$(rows "$ROOT/old" | cksum)/$(cat "$ROOT/old/phase-cost-state"/*.json "$ROOT/old/build-checkpoint.json" | cksum)" "$(rows "$K" | cksum)/$(cat "$K/phase-cost-state"/*.json "$K/build-checkpoint.json" | cksum)"
  [ "$at" != /.commit:apply ] || head -c 100 "$K/.commit/append.jsonl" >> "$K/records.jsonl"
  [ "$at" != Z:apply ] || mkdir "$K/before-copies-1.part"
  if [ "${at##*:}" = collector ]; then collect "$K" "$P"; else fix --store "$K" --projects "$P" --apply > /dev/null; fi
  check "a stop after the rename to *${at%%:*}, finished by the next ${at##*:} run, is complete" "$(rows "$ROOT/new" | cksum)/0/no" \
    "$(rows "$K" | cksum)/$(grep '"phase-cost"' "$K/records.jsonl" | sort | uniq -d | wc -l | tr -d ' ')/$([ -e "$K/.commit" ] || [ -e "$K/.commit.new" ] && echo yes || echo no)"
  [ "$at" != Z:apply ] || check "a half backup of a stopped run is removed" "no" "$([ -e "$K/before-copies-1.part" ] && echo yes || echo no)"
done
copy k; K="$ROOT/k/store"; before="$(bytes "$K")"
stopped "$K" /.commit SIGKILL 2> /dev/null; unlock "$K"
fix --store "$K" --undo "$(backup_of "$K")" > /dev/null
check "--undo after a stop gives the same bytes back" "$before" "$(bytes "$K")"
stopped_undo() {
  copy k
  fix --store "$K" --projects "$P" --apply > /dev/null
  STOP_AFTER="$1" STOP_SIGNAL=SIGKILL node --require "$ROOT/stop.cjs" "$HERE/correct-copies.mjs" --store "$K" --undo "$(backup_of "$K")" > /dev/null 2>&1
}
stopped_undo .json 2> /dev/null; rc=$?; unlock "$K"
collect "$K" "$P"
check "an --undo killed after its first state, finished by the next collector run: the store from before the correction" \
  "137/$(rows "$ROOT/old" | cksum)/$(tickets "$ROOT/old" | cksum)/no" "$rc/$(rows "$K" | cksum)/$(tickets "$K" | cksum)/$([ -e "$K/.commit" ] && echo yes || echo no)"
stopped_undo /.commit 2> /dev/null; unlock "$K"; late="$(bytes "$K")"
bash "$HERE/usage-compute.sh" --projects "$P" --ledger "$ROOT/ledger.jsonl" --store "$K" --budget-seconds 0 > /dev/null 2>&1; rc=$?
check "an --undo killed before the rows are cut: the collector refuses and changes nothing" "refused/$late" "$([ "$rc" -ne 0 ] && echo refused || echo ran)/$(bytes "$K")"
fix --store "$K" --undo "$(backup_of "$K")" > /dev/null
check "and --undo run again gives the same bytes back" "$before" "$(bytes "$K")"
copy k; stopped "$K" Z SIGTERM
check "a stop by SIGTERM leaves no lock and a complete store" "no/$(rows "$ROOT/new" | cksum)" "$([ -e "$K/.lock" ] && echo yes || echo no)/$(rows "$K" | cksum)"

C="$ROOT/cont"; mkdir -p "$C/projects/slug/b/subagents"
{ title COR-1-N1-c; thread; } > "$C/projects/slug/a.jsonl"
{ title COR-1-N2-c; thread "$MARK"; call 04T10:00:11 b1 "$TEXT"; } > "$C/projects/slug/b.jsonl"
call 04T10:00:12 bh1 "$TEXT" > "$C/projects/slug/b/subagents/agent-b.jsonl"
settle "$C/projects"; collect "$C/store" "$C/projects"
rm "$C/projects/slug/b.jsonl"
call 04T10:00:13 bh2 "$TEXT" >> "$C/projects/slug/b/subagents/agent-b.jsonl"
collect "$C/store" "$C/projects"
check "a continued T3 thread's file is deleted and its session goes on: its own call stays and no copied call comes back" "6/3/1/2" \
  "$(total "$C/store")/$(session_calls "$C/store" a)/$(session_calls "$C/store" b)/$(session_calls "$C/store" agent-b)"

check "no collector run stopped, also none inside a helper" "no" "$([ -e "$ROOT/collector-stopped" ] && echo yes || echo no)"
if [ "$FAIL" -eq 0 ]; then echo "PASS"; else echo "FAILED" >&2; exit 1; fi
