#!/usr/bin/env bash
# shellcheck shell=bash extended-analysis=false
# scripts/usage/test-usage.sh -- fixture test for usage-compute.sh and
# usage-read.sh. Synthetic transcripts and a synthetic CR ledger
# only: no real transcript, no network.
# Platform guard: pure bash 3.2-safe + jq.
set -euo pipefail
unset CADENCE_USAGE_LEDGER HANDOVER_DIR HIMMELCTL_CACHE_DIR

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMPUTE="$HERE/usage-compute.sh"
READ="$HERE/usage-read.sh"
BANK="$HERE/../lib/usage-attribution.sh"

ROOT="$(mktemp -d "${TMPDIR:?}/test-usage.XXXXXX")" || exit 1
T1=ACME-9001; T2=ACME-9002; T7=ACME-7777
trap 'chmod -R u+rwx "$ROOT" 2>/dev/null; rm -rf "$ROOT"' EXIT
PROJ="$ROOT/projects"; SLUG="$PROJ/slug"; mkdir -p "$SLUG"
NORMAL_PRIORITY="$ROOT/normal-priority"; mkdir "$NORMAL_PRIORITY"
for t in renice ionice; do printf '#!/bin/sh\nexit 0\n' > "$NORMAL_PRIORITY/$t"; chmod +x "$NORMAL_PRIORITY/$t"; done
export PATH="$NORMAL_PRIORITY:$PATH"
FAIL=0
check() {
  if [ "$2" != "$3" ]; then echo "FAIL: $1 -- expected [$2] got [$3]" >&2; FAIL=1; else echo "ok: $1"; fi
}

row() {
  printf '{"type":"assistant","sessionId":"%s","isSidechain":%s,"timestamp":"%s","requestId":"%s","message":{"usage":{"input_tokens":%s,"cache_read_input_tokens":%s,"cache_creation_input_tokens":%s,"output_tokens":%s}}}\n' "$@"
}
WORKER="aaaaaaaa-0000-0000-0000-000000000001"
CON="bbbbbbbb-0000-0000-0000-000000000002"
JDG="cccccccc-0000-0000-0000-000000000003"
{
  echo '{"type":"custom-title","customTitle":"ACME-9001-N1-thing","sessionId":"'"$WORKER"'"}'
  row "$WORKER" false 2026-01-01T00:00:02.000Z r1 10 100 5 20
  row "$WORKER" false 2026-01-01T00:00:02.000Z r1 10 100 5 20
  row "$WORKER" false 2026-01-01T00:00:03.000Z r2 11 101 6 21
  echo '{"type":"user","sessionId":"'"$WORKER"'","message":{"content":"subagent prompt SECRETSENTINEL"}}'
} > "$SLUG/$WORKER.jsonl"
mkdir -p "$SLUG/$WORKER/subagents"
row "$WORKER" true 2026-01-01T00:00:04.000Z s1 50 500 25 100 > "$SLUG/$WORKER/subagents/agent-1.jsonl"
{
  echo '{"type":"custom-title","customTitle":"HIMMEL-nextleg-chief","sessionId":"'"$CON"'"}'
  row "$CON" false 2026-01-01T00:00:02.000Z c1 3 30 2 7
} > "$SLUG/$CON.jsonl"
{
  echo '{"type":"custom-title","customTitle":"ACME-9001-judge-call","sessionId":"'"$JDG"'"}'
  row "$JDG" false 2026-01-01T00:00:02.000Z j1 4 40 3 8
} > "$SLUG/$JDG.jsonl"

LEDGER="$ROOT/ledger.jsonl"
cat > "$LEDGER" <<'L'
{"kind":"finding","ts":"2026-01-01T01:00:00Z","branch":"feat/acme-9001-thing","head":"h1","model":"codex","finding_id":"codex-1","severity":"imp","verdict":""}
{"kind":"finding","ts":"2026-01-01T01:00:00Z","branch":"feat/acme-9001-thing","head":"h1","model":"codex","finding_id":"codex-2","severity":"sug","verdict":"agreed"}
{"kind":"amend","ts":"2026-01-01T01:05:00Z","branch":"","target_head":"h1","finding_id":"codex-1","set":{"verdict":"disproved"}}
{"kind":"avail","ts":"2026-01-01T02:00:00Z","branch":"feat/acme-9001-thing","head":"h2","model":"codex","status":"ok"}
{"kind":"usage","ts":"2026-01-01T01:00:00Z","branch":"feat/acme-9001-thing","head":"h1","model":"codex","est_total_tokens":1000,"estimated":true}
{"kind":"usage","ts":"2026-01-01T02:00:00Z","branch":"feat/acme-9001-thing","head":"h2","model":"codex","est_total_tokens":500,"estimated":true}
{"kind":"avail","ts":"2026-01-01T02:00:00Z","branch":"feat/acme-9002-other","head":"h9","model":"codex","status":"ok"}
L



STORE="$ROOT/store"
run() { bash "$COMPUTE" --projects "$PROJ" --ledger "$LEDGER" --range ACME-9001..ACME-9002 "$@"; }

KP=ACME
PCH="$ROOT/pc-home"; mkdir -p "$PCH"
arow() {
  jq -nc --arg s "$1" --arg ts "$2" --arg id "$3" --arg m "$4" --argjson i "$5" --argjson o "$6" --argjson cr "$7" \
    --argjson c5 "$8" --argjson c1 "$9" --arg tn "${10:-}" --argjson ti "${11:-null}" \
    '{type:"assistant",sessionId:$s,timestamp:$ts,requestId:("req_"+$id),message:{id:$id,model:$m,
      content:(if $tn == "" then [{type:"text",text:"x"}] else [{type:"tool_use",name:$tn,input:$ti}] end),
      usage:{input_tokens:$i,output_tokens:$o,cache_read_input_tokens:$cr,cache_creation_input_tokens:($c5+$c1),
             cache_creation:{ephemeral_5m_input_tokens:$c5,ephemeral_1h_input_tokens:$c1}}}}'
}
OP=claude-opus-5-5
mkdir -p "$ROOT/win"
WL="$ROOT/win/ledger.jsonl"; : > "$WL"
GB="$ROOT/win/gatebin"; mkdir -p "$GB"
for t in cp mv; do
  { printf '#!/bin/sh\nREAL=%s\n' "$(command -v "$t")"
    cat <<'G'
"$REAL" "$@" || exit $?
d=; for a in "$@"; do d=$a; done
case "${GATE_KIND:-}" in
  window) case "$1:$d" in */ck-new.json:*/ck-in.json) ;; *) exit 0 ;; esac ;;
  file) [ "${0##*/}" = mv ] || exit 0
        case "${d%/*}" in */phase-cost-state) ;; *) exit 0 ;; esac ;;
  rows) [ "${0##*/}" = cp ] || exit 0
        case "${d%/*}" in */phase-cost-state) ;; *) exit 0 ;; esac ;;
  emitted) [ "${0##*/}" = mv ] || exit 0
        case "${d%/*}" in */phase-cost-state/emitted) ;; *) exit 0 ;; esac ;;
  checkpoint) [ "${0##*/}" = mv ] || exit 0
        case "$d" in */build-checkpoint.json) ;; *) exit 0 ;; esac ;;
  *) exit 0 ;;
esac
n="$(cat "$GATE_DIR/n" 2>/dev/null || echo 0)"; n=$((n + 1)); echo "$n" > "$GATE_DIR/n"
[ "$n" = "$GATE_N" ] || exit 0
: > "$GATE_FILE.reached"; i=0
while [ -e "$GATE_FILE" ] && [ "$i" -lt 600 ]; do sleep 0.05; i=$((i + 1)); done
exit 0
G
  } > "$GB/$t"; chmod +x "$GB/$t"
done
exec_gated_in_background() {
  local gd
  gd="$ROOT/win/gate-$(basename "$1")-${2//:/-}"
  mkdir -p "$gd"
  PATH="$GB:$PATH" GATE_KIND="${2%%:*}" GATE_N="${2##*:}" GATE_FILE="$3" GATE_DIR="$gd" exec "${@:4}"
}
M1="$ROOT/m1"; mkdir -p "$M1"
M1H="$ROOT/m1-home"; mkdir -p "$M1H"
m1run() {
  local st="$1" pj="$2"; shift 2
  HOME="$M1H" TZ="${M1TZ:-UTC}" bash "$COMPUTE" --projects "$pj" --ledger "$WL" --store "$st" --budget-seconds 0 "$@" >/dev/null 2>"$M1/err"
}
m1rows() { bash "$READ" --store "$1" --phase-cost | jq -c 'select(.calls != 0)'; }
m1touch() { find "$1" -name '*.jsonl' -exec touch -t 202611041200 {} +; }
brow() {
  jq -nc --arg s "$1" --arg ts "$2" --arg id "$3" --arg t "$4" '{type:"assistant",sessionId:$s,timestamp:$ts,requestId:("req_"+$id),message:{id:$id,model:"claude-opus-5-5",content:[{type:"text",text:$t}],usage:{input_tokens:10,output_tokens:1,cache_read_input_tokens:100,cache_creation_input_tokens:0,cache_creation:{ephemeral_5m_input_tokens:0,ephemeral_1h_input_tokens:0}}}}'
}
m1key() { m1rows "$1" | jq -r --arg k "$2" 'select("\(.day)|\(.session)|\(.phase)" == $k) | "\(.calls)/\(.out)"'; }
m1totals() { m1rows "$1" | jq -rs '"\([.[].calls] | add)/\(([.[].usd // 0] | add) * 100 | round)"'; }
LAT=aaaaaaaa-5555-4555-8555-00000000000a; LBT=aaaaaaaa-5555-4555-8555-00000000000b
LCT=aaaaaaaa-5555-4555-8555-00000000000c; LDT=aaaaaaaa-5555-4555-8555-00000000000d
m1lg_write() {
  local p="$1/projects/slug" l
  mkdir -p "$p"
  for l in $2; do
    case "$l" in
      a) { echo '{"type":"custom-title","customTitle":"ACME-9921-N1-la"}'
           arow "$LAT" 2026-11-04T10:00:00.000Z a1 "$OP" 1000000 100000 5000000 200000 100000 Read '{"file_path":"/x"}'
           arow "$LAT" 2026-11-04T10:00:05.000Z a2 "$OP" 1000000 100000 5000000 0 0; } > "$p/$LAT.jsonl"
         mkdir -p "$p/$LAT/subagents"; arow "$LAT" 2026-11-04T10:00:07.000Z as1 "$OP" 500000 50000 1000000 0 0 > "$p/$LAT/subagents/agent-la.jsonl"
         echo '{"agentType":"general-purpose"}' > "$p/$LAT/subagents/agent-la.meta.json" ;;
      b) { echo '{"type":"custom-title","customTitle":"ACME-9922-N2-lb"}'
           arow "$LBT" 2026-11-04T10:00:00.000Z b1 "$OP" 1000000 100000 5000000 0 0
           arow "$LBT" 2026-11-04T10:00:05.000Z b2 "$OP" 1000000 100000 5000000 0 0; } > "$p/$LBT.jsonl" ;;
      c) { echo '{"type":"custom-title","customTitle":"ACME-9923-N3-lc"}'
           arow "$LCT" 2026-11-04T10:00:00.000Z c1 "$OP" 1000000 100000 5000000 0 0; } > "$p/$LCT.jsonl"
         mkdir -p "$p/$LCT/subagents"; arow "$LCT" 2026-11-04T10:00:07.000Z cs1 "$OP" 500000 50000 1000000 0 0 > "$p/$LCT/subagents/agent-lc.jsonl"
         echo '{"agentType":"general-purpose"}' > "$p/$LCT/subagents/agent-lc.meta.json" ;;
      d) { echo '{"type":"custom-title","customTitle":"ACME-9924-N4-ld"}'
           arow "$LDT" 2026-11-04T10:00:00.000Z d1 "$OP" 1000000 100000 5000000 0 0; } > "$p/$LDT.jsonl" ;;
    esac
  done
  m1touch "$1/projects"
}
RJ="$HERE/fixtures/route-join"; RJH="$ROOT/rj-home"; mkdir -p "$RJH"

BK="$ROOT/bk"; mkdir -p "$BK/projects/slug" "$BK/home" "$BK/docs"
bki=0
bkpad="$(printf 'x%.0s' $(seq 1 235))"
while [ "$bki" -lt 600 ]; do
  bkname="LKB-1-N${bki}-${bkpad}"; bkname="${bkname:0:250}"
  { printf '{"type":"custom-title","customTitle":"%s","sessionId":"b%s"}\n' "$bkname" "$bki"
    row "b$bki" false 2026-01-01T00:00:02.000Z "b$bki" 1 0 0 0; } > "$BK/projects/slug/b$bki.jsonl"
  printf '# LKB-1 \xe2\x80\x94 t \xe2\x80\x94 worker N1\n\n> **Leg kind:** design\n\n> **Writes:** scripts/x/\n' > "$BK/docs/$bkname.md"
  bki=$((bki + 1))
done
BKPY="$(command -v python3)"; mkdir -p "$BK/bin"
cat > "$BK/bin/count-reads.py" <<'PY'
import atexit, os, sys, time
log, start, reads = os.environ["BK_LOG"], time.monotonic(), []
sys.addaudithook(lambda event, args: reads.append(args[0]) if event == "open" and str(args[0]).endswith(".md") else None)
def report():
    with open(log, "a") as f:
        f.write("%d %d %d\n" % (len(reads), len(set(reads)), time.monotonic() - start))
atexit.register(report)
code, sys.argv = sys.argv[1], ["-c"] + sys.argv[2:]
exec(compile(code, "<string>", "exec"), {"__name__": "__main__"})
PY
cat > "$BK/bin/python3" <<SH
#!/bin/sh
[ "\$1 \$2 \$3" = "-I -B -c" ] || exec "$BKPY" "\$@"
shift 3; exec "$BKPY" -I -B "$BK/bin/count-reads.py" "\$@"
SH
chmod +x "$BK/bin/python3"
export BK_LOG="$BK/reads.log"; : > "$BK_LOG"
bkrun() { HOME="$BK/home" PATH="$BK/bin:$PATH" bash "$COMPUTE" --projects "$BK/projects" --ledger "$LEDGER" --tickets LKB-1 --store "$BK/store" --max-units-per-commit 0 --budget-seconds 0 "$@" >/dev/null 2>&1; }
bkrun || true
bkt0="$(date +%s)"; bkrun || true
bkt1="$(date +%s)"; bkrun --handover-dir "$BK/docs" || true; bkt2="$(date +%s)"
check "600 long-named legs (over 131 KB of kinds) all classify" "600" "$(jq -s 'map(select(.ticket=="LKB-1")) | last | [.legs[]|select(.leg_kind=="design")]|length' "$BK/store/records.jsonl")"
bkextra=$(( (bkt2 - bkt1) - (bkt1 - bkt0) )); read -r bkreads bkdocs bksecs < "$BK_LOG" || true
check "reading 600 worker docs adds under 15 seconds" "ok" \
  "$([ "$bkextra" -lt 15 ] && [ "${bksecs:-15}" -lt 15 ] && [ "$(wc -l < "$BK_LOG" | tr -d ' ')/$bkreads/$bkdocs" = 1/600/600 ] && echo ok \
    || echo "slow: ${bkextra}s extra, ${bksecs:-?}s in the reader; $(wc -l < "$BK_LOG" | tr -d ' ') reader process(es), ${bkreads:-0} reads of ${bkdocs:-0} docs")"

sec_ticket_records() {
cp "$LEDGER" "$ROOT/ledger-ticket.jsonl"; LEDGER="$ROOT/ledger-ticket.jsonl"
BA="$(bash "$BANK" "$PROJ")"
ba_worker="$(printf '%s\n' "$BA" | grep -F "| $T1-N1-thing | slug" | awk -F' [|] ' '{print $4"/"$5"/"$6"/"$7"/"$8}')"
OUT="$(run --print)"
rec="$(printf '%s\n' "$OUT" | jq -c --arg t "$T1" 'select(.ticket==$t)')"
rec_worker="$(printf '%s' "$rec" | jq -r '.legs[]|select(.name=="ACME-9001-N1-thing")|"\(.turns)/\(.input)/\(.cache_read)/\(.cache_create)/\(.output)"')"
check "worker totals match bank-attribution" "$ba_worker" "$rec_worker"
check "worker totals literal (dedup'd turn)" "2/21/201/11/41" "$rec_worker"
check "subagent tokens carried" "1/50/500/25/100" "$(printf '%s' "$rec" | jq -r '.legs[]|select(.name=="ACME-9001-N1-thing")|"\(.sub_turns)/\(.sub_input)/\(.sub_cache_read)/\(.sub_cache_create)/\(.sub_output)"')"

check "judge kind separate" "judge" "$(printf '%s' "$rec" | jq -r '.legs[]|select(.name=="ACME-9001-judge-call").kind')"
check "totals.leg has no judge" "21" "$(printf '%s' "$rec" | jq -r '.totals.leg.input')"
check "totals.judge" "4" "$(printf '%s' "$rec" | jq -r '.totals.judge.input')"
check "chief not attributed to ticket" "0" "$(printf '%s' "$rec" | jq -r '.totals.console.input')"
check "chief pool record, unallocated" "3" "$(printf '%s\n' "$OUT" | jq -r 'select(.ticket=="_chief")|.totals.console.input')"

check "cr rounds" "2" "$(printf '%s' "$rec" | jq -r '.cr.rounds')"
check "cr findings by verdict" '{"agreed":1,"disproved":1}' "$(printf '%s' "$rec" | jq -c '.cr.findings')"
check "cr est tokens" "1500" "$(printf '%s' "$rec" | jq -r '.cr.est_tokens')"

MT="$ROOT/multi"; mkdir -p "$MT/projects/slug" "$MT/home"
mtsess() {
  { printf '{"type":"custom-title","customTitle":"%s","sessionId":"%s"}\n' "$2" "$1"
    row "$1" false 2026-01-01T00:00:02.000Z "$1" "$3" 0 0 0; } > "$MT/projects/slug/$1.jsonl"
}
mtsess m1 BETA-1-N1-second 2
mtsess m2 BETA-1-N1-first 3
mtsess m3 BETA-1-judge-call 5
mtsess m4 BETA-2-N1-no-findings 7
mtsess m5 BETA-4-N1-thing 11
mtsess m6 nextleg-chief 13
mtsess m7 scratch-work 17
mtf() { printf '{"kind":"finding","ts":"2026-01-01T01:00:00Z","branch":"%s","head":"%s","model":"codex","finding_id":"%s","severity":"imp","verdict":"%s"}\n' "$@"; }
{
  mtf feat/beta-1-x a1 f1 ""
  mtf feat/beta-4-x d1 f1 agreed
  mtf feat/beta-1-x a1 f2 agreed
  mtf feat/beta-3-x c1 f1 ""
  mtf feat/beta-3-x c2 f2 agreed
  mtf feat/no-ticket-here n1 f1 agreed
  mtf feat/beta-1-x a2 f3 ""
  echo '{"kind":"amend","ts":"2026-01-01T01:05:00Z","branch":"","target_head":"a2","finding_id":"f3","set":{"verdict":"disproved"}}'
} > "$MT/ledger.jsonl"
mtgot="$(HOME="$MT/home" bash "$COMPUTE" --projects "$MT/projects" --ledger "$MT/ledger.jsonl" --print \
  | jq -r 'select(has("legs")) | [.ticket, ([.legs[].name] | join(",")), "\(.totals.leg.input)/\(.totals.console.input)/\(.totals.judge.input)", .cr.rounds, (.cr.findings | tojson)] | join(" ")')"
mtwant='BETA-1 BETA-1-N1-first,BETA-1-N1-second,BETA-1-judge-call 5/0/5 2 {"agreed":1,"disproved":1,"open":1}
BETA-2 BETA-2-N1-no-findings 7/0/0 0 {}
BETA-3  0/0/0 2 {"agreed":1,"open":1}
BETA-4 BETA-4-N1-thing 11/0/0 1 {"agreed":1}
_chief nextleg-chief 0/13/0 0 {}
_unattributed scratch-work 17/0/0 0 {}'
check "multi-ticket: each record carries only its own sessions and verdicts" "$mtwant" "$mtgot"

FC="$ROOT/store-fc"
rc=0; bash "$COMPUTE" --projects "$PROJ" --ledger "$ROOT/no-such-ledger" --range ACME-9001..ACME-9002 --store "$FC" >/dev/null 2>&1 || rc=$?
check "missing explicit ledger fails closed" "1" "$rc"
rc=0; bash "$COMPUTE" --projects "$ROOT/no-such-dir" --ledger "$LEDGER" --range ACME-9001..ACME-9002 --store "$FC" >/dev/null 2>&1 || rc=$?
check "missing explicit projects fails closed" "1" "$rc"
check "fail-closed runs wrote nothing" "no" "$([ -e "$FC" ] && echo yes || echo no)"
sel() { rc=0; bash "$COMPUTE" --projects "$PROJ" --ledger "$LEDGER" --store "$FC" "$@" >/dev/null 2>&1 || rc=$?; echo "$rc"; }
check "--tickets bad key fails" "1" "$(sel --tickets 'not a key')"
check "--tickets empty element fails" "1" "$(sel --tickets "$T1,")"
check "--tickets matching nothing fails" "1" "$(sel --tickets "$T7")"
check "--tickets valid still works" "0" "$(sel --tickets "$T1" --print)"
check "--since empty fails" "1" "$(sel --since '' --print)"
check "--range with --tickets fails" "1" "$(sel --range "$T1..$T2" --tickets "$T1" --print)"
for flag in --projects --ledger --store --range --tickets --since; do
  check "$flag empty value fails" "1" "$(sel "$flag" '' --print)"
  check "$flag missing value fails" "1" "$(sel "$flag")"
done

printf '%s\n' '{"kind":"avail","ts":"2026-01-01T03:00:00Z","branch":"feat/acme-9001-thing","head":"h3","model":"codex","status":"unavailable"}' >> "$LEDGER"
check "unavailable avail not a round" "2" "$(run --print | jq -r 'select(.ticket=="ACME-9001")|.cr.rounds')"

OUT2="$(run --print)"
check "print byte-identical" "$OUT" "$OUT2"
run --store "$STORE" >/dev/null
h1="$(cksum < "$STORE/records.jsonl")"
run --store "$STORE" >/dev/null
check "store byte-identical on rerun" "$h1" "$(cksum < "$STORE/records.jsonl")"

before="$(jq -c 'select(.ticket != null)' "$STORE/records.jsonl" | wc -l | tr -d ' ')"
row "$WORKER" false 2026-01-01T00:00:09.000Z r3 1 1 1 1 >> "$SLUG/$WORKER.jsonl"
run --store "$STORE" >/dev/null
after="$(jq -c 'select(.ticket != null)' "$STORE/records.jsonl" | wc -l | tr -d ' ')"
check "changed input appends one version" "$((before + 1))" "$after"

check "read latest turns" "3" "$(bash "$READ" --store "$STORE" --ticket ACME-9001 | jq -r '.legs[]|select(.name=="ACME-9001-N1-thing").turns')"
check "read all versions" "2" "$(bash "$READ" --store "$STORE" --ticket "$T1" --all | wc -l | tr -d ' ')"

STORE2="$ROOT/store2"
run --store "$STORE2" >/dev/null & p1=$!
run --store "$STORE2" >/dev/null & p2=$!
wait "$p1"; wait "$p2"
check "concurrent runs: one record per ticket" "1" "$(jq -r 'select(.ticket=="ACME-9001")|.ticket' "$STORE2/records.jsonl" | wc -l | tr -d ' ')"
check "concurrent runs: lock released" "no" "$([ -d "$STORE2/.lock" ] && echo yes || echo no)"

check "no transcript text leaks" "0" "$(grep -c 'SECRETSENTINEL' "$STORE/records.jsonl" || true)"

STUB="$ROOT/stub"; mkdir -p "$STUB" "$ROOT/dir with space"
cat > "$STUB/gh" <<'STUBEOF'
#!/usr/bin/env bash
# logs every call; fails on GHFAIL or when -R is not GHWANT_REPO
printf '%s\n' "$*" >> "$GHLOG"
[ -z "${GHFAIL:-}" ] || { echo "gh: auth error" >&2; exit 4; }
repo=""; prev=""; search=""; branch=""
for a in "$@"; do
  [ "$prev" != "-R" ] || repo="$a"
  [ "$prev" != "--search" ] || search="$a"
  [ "$prev" != "--branch" ] || branch="$a"
  prev="$a"
done
[ "$repo" = "${GHWANT_REPO:-o/r}" ] || { echo "gh: repository not found: $repo" >&2; exit 1; }
case "$1 $2" in
  "pr list")  f="$GHFIX/pr-${search%% *}.json" ;;
  "run list") f="$GHFIX/run-$(printf '%s' "$branch" | tr '/' '_').json" ;;
  *) echo "stub: unexpected $*" >&2; exit 2 ;;
esac
if [ -f "$f" ]; then cat "$f"; else echo '[]'; fi
STUBEOF
chmod +x "$STUB/gh"; cp "$STUB/gh" "$ROOT/dir with space/gh"
export GHLOG="$ROOT/gh.log"; : > "$GHLOG"
GHFIX="$ROOT/fix"; export GHFIX; mkdir -p "$GHFIX"
cat > "$GHFIX/pr-ACME-9001.json" <<'J'
[{"number":12,"state":"CLOSED","title":"[ACME-9001] retry","headRefName":"feat/acme-9001-retry"},
 {"number":11,"state":"MERGED","title":"[ACME-9001] thing","headRefName":"feat/acme-9001-thing"},
 {"number":13,"state":"OPEN","title":"[ACME-90019] decoy","headRefName":"feat/acme-90019-decoy"}]
J
cat > "$GHFIX/run-feat_acme-9001-thing.json" <<'J'
[{"databaseId":1,"status":"completed","conclusion":"success","createdAt":"2026-01-01T00:00:00Z","startedAt":"2026-01-01T00:00:10Z","updatedAt":"2026-01-01T00:01:10Z"},
 {"databaseId":2,"status":"completed","conclusion":"failure","createdAt":"2026-01-01T00:02:00Z","startedAt":"2026-01-01T00:02:00Z","updatedAt":"2026-01-01T00:02:30Z"},
 {"databaseId":3,"status":"in_progress","conclusion":"","createdAt":"2026-01-01T00:03:00Z","startedAt":"2026-01-01T00:03:00Z","updatedAt":"2026-01-01T00:03:05Z"}]
J
cat > "$GHFIX/run-feat_acme-9001-retry.json" <<'J'
[{"databaseId":1,"status":"completed","conclusion":"success","createdAt":"2026-01-01T00:00:00Z","startedAt":"2026-01-01T00:00:10Z","updatedAt":"2026-01-01T00:01:10Z"}]
J
jrun() { run --repo o/r --gh "$STUB/gh" "$@"; }
J="$(jrun --print)"
jrec="$(printf '%s\n' "$J" | jq -c --arg t "$T1" 'select(.ticket==$t)')"
check "pr facts (a decoy key with extra digits excluded, numbers sorted)" '{"closed":1,"merged":1,"numbers":[11,12],"open":0,"state":"found"}' "$(printf '%s' "$jrec" | jq -cS .pr)"
check "ci facts (runs deduped by id, secs from startedAt, in_progress not summed)" '{"basis":"startedAt","completed":2,"runs":3,"secs":90,"state":"found"}' "$(printf '%s' "$jrec" | jq -cS .ci)"
check "no PR: pr is none" '{"state":"none"}' "$(printf '%s\n' "$J" | jq -c 'select(.ticket=="ACME-9002")|.pr')"
check "no PR: ci is no-pr, not zero runs" '{"state":"no-pr"}' "$(printf '%s\n' "$J" | jq -c 'select(.ticket=="ACME-9002")|.ci')"
check "pseudo-tickets carry no pr/ci" "null" "$(printf '%s\n' "$J" | jq -c 'select(.ticket=="_chief")|.pr')"
check "no --repo: records carry no pr/ci" "null/null" "$(run --print | jq -r 'select(.ticket=="ACME-9001")|"\(.pr)/\(.ci)"')"
mkdir -p "$ROOT/fix2"
echo '[{"number":5,"state":"OPEN","title":"ACME-9001 x","headRefName":"b"}]' > "$ROOT/fix2/pr-ACME-9001.json"
check "a PR with zero runs is runs:0, not no-pr" '{"basis":"none","completed":0,"runs":0,"secs":0,"state":"found"}' "$(GHFIX="$ROOT/fix2" jrun --print | jq -cS 'select(.ticket=="ACME-9001")|.ci')"
mkdir -p "$ROOT/fix3"
echo '[{"number":6,"state":"OPEN","title":"ACME-9001 y","headRefName":"b"}]' > "$ROOT/fix3/pr-ACME-9001.json"
echo '[{"databaseId":9,"status":"completed","conclusion":"success","createdAt":"2026-01-01T00:00:00Z","startedAt":null,"updatedAt":"2026-01-01T00:00:45Z"}]' > "$ROOT/fix3/run-b.json"
check "missing startedAt falls back to createdAt and says so" '{"basis":"createdAt","completed":1,"runs":1,"secs":45,"state":"found"}' "$(GHFIX="$ROOT/fix3" jrun --print | jq -cS 'select(.ticket=="ACME-9001")|.ci')"
mkdir -p "$ROOT/fix4"
echo '[{"number":7,"state":"OPEN","title":"ACME-9001A decoy","headRefName":"b"}]' > "$ROOT/fix4/pr-ACME-9001.json"
check "a letter after the key is not the key" '{"state":"none"}' "$(GHFIX="$ROOT/fix4" jrun --print | jq -cS --arg t "$T1" 'select(.ticket==$t)|.pr')"
mkdir -p "$ROOT/fix5"
echo '[{"number":8,"state":"OPEN","title":"ACME-9001 z","headRefName":"b"}]' > "$ROOT/fix5/pr-ACME-9001.json"
echo '[{"databaseId":20,"status":"completed","conclusion":"success","createdAt":"2026-01-01T00:00:00Z","startedAt":"2026-01-01T00:01:00Z","updatedAt":"2026-01-01T00:00:50Z"},
 {"databaseId":21,"status":"completed","conclusion":"success","createdAt":"2026-01-01T00:00:00Z","startedAt":"2026-01-01T00:00:00Z","updatedAt":"2026-01-01T00:05:00Z"}]' > "$ROOT/fix5/run-b.json"

SJ="$ROOT/store-join"
jrun --store "$SJ" >/dev/null
hj="$(cksum < "$SJ/records.jsonl")"
row "$WORKER" false 2026-01-01T00:00:20.000Z r4 1 1 1 1 >> "$SLUG/$WORKER.jsonl"
frc() { rc=0; "$@" >/dev/null 2>&1 || rc=$?; echo "$rc"; }
check "gh auth failure exits non-zero" "1" "$(GHFAIL=1 frc jrun --store "$SJ")"
check "wrong repo (gh error) exits non-zero" "1" "$(GHWANT_REPO=x/y frc jrun --store "$SJ")"
check "missing gh exits non-zero" "1" "$(frc run --repo o/r --gh "$ROOT/no-such-gh" --store "$SJ")"
check "one negative run duration aborts even when the sum is positive" "1" "$(GHFIX="$ROOT/fix5" frc jrun --store "$SJ")"
check "gh failure left the store byte-identical" "$hj" "$(cksum < "$SJ/records.jsonl")"
check "failed run released the lock" "no" "$([ -d "$SJ/.lock" ] && echo yes || echo no)"
cp -R "$GHFIX" "$ROOT/fix-bad"
echo 'not json' > "$ROOT/fix-bad/pr-ACME-9001.json"
check "malformed pr JSON aborts" "1" "$(GHFIX="$ROOT/fix-bad" frc jrun --store "$SJ")"
echo '{"a":1}' > "$ROOT/fix-bad/pr-ACME-9001.json"
check "non-array pr JSON aborts" "1" "$(GHFIX="$ROOT/fix-bad" frc jrun --store "$SJ")"
cp "$GHFIX/pr-ACME-9001.json" "$ROOT/fix-bad/pr-ACME-9001.json"
echo '[{"databaseId":1}]' > "$ROOT/fix-bad/run-feat_acme-9001-thing.json"
check "run JSON missing fields aborts" "1" "$(GHFIX="$ROOT/fix-bad" frc jrun --store "$SJ")"
check "every abort left the store byte-identical" "$hj" "$(cksum < "$SJ/records.jsonl")"
SF="$ROOT/store-fresh"
check "failed run on a fresh store" "1" "$(GHFAIL=1 frc jrun --store "$SF")"
check "failed fresh run stored nothing" "no" "$([ -e "$SF/records.jsonl" ] && echo yes || echo no)"
check "good run still appends after the aborts" "0" "$(frc jrun --store "$SJ")"

: > "$GHLOG"
check "--gh path with a space works" "0" "$(frc run --repo o/r --gh "$ROOT/dir with space/gh" --print)"
mkdir -p "$ROOT/elsewhere"
(cd "$ROOT/elsewhere" && jrun --print >/dev/null)
check "gh was called" "yes" "$([ -s "$GHLOG" ] && echo yes || echo no)"
check "every gh call pinned -R o/r" "0" "$(grep -vcE '^(pr|run) list -R o/r ' "$GHLOG" || true)"
check "--gh without --repo fails" "1" "$(frc run --gh "$STUB/gh" --print)"
check "--repo malformed fails" "1" "$(frc run --repo 'not a repo' --print)"
check "--repo empty value fails" "1" "$(frc run --repo '' --print)"

mkdir "$SJ/.lock"
bash "$READ" --store "$SJ" > "$ROOT/read.out" 2>&1 & rp=$!
sleep 1
check "reader blocks while a writer holds the lock" "yes" "$(kill -0 "$rp" 2>/dev/null && echo yes || echo no)"
rmdir "$SJ/.lock"
rc=0; wait "$rp" || rc=$?
check "reader proceeds once the lock drops" "0" "$rc"
check "reader released its own lock" "no" "$([ -d "$SJ/.lock" ] && echo yes || echo no)"

RO="$ROOT/store-ro"; mkdir "$RO"; cp "$SJ/records.jsonl" "$RO/records.jsonl"; chmod 555 "$RO"
if [ -w "$RO" ]; then
  echo "skip: store stays writable for this user (privileged runner); lock-free read path not exercised"
else
  check "read-only store with an intact file is read" "0" "$(frc bash "$READ" --store "$RO")"
  chmod 755 "$RO"; printf '{"ticket":"ACME-1"}' >> "$RO/records.jsonl"; chmod 555 "$RO"
  check "read-only store with a torn last line aborts" "1" "$(frc bash "$READ" --store "$RO")"
fi
chmod 755 "$RO"

cp -R "$GHFIX" "$ROOT/fix-status"
echo '[{"databaseId":1,"status":"bogus","conclusion":"","createdAt":"2026-01-01T00:00:00Z","startedAt":null,"updatedAt":"2026-01-01T00:00:10Z"}]' > "$ROOT/fix-status/run-feat_acme-9001-thing.json"
hs="$(cksum < "$SJ/records.jsonl")"
check "unknown run status aborts" "1" "$(GHFIX="$ROOT/fix-status" frc jrun --store "$SJ")"
check "unknown run status left the store byte-identical" "$hs" "$(cksum < "$SJ/records.jsonl")"
for st in queued in_progress completed waiting requested pending; do
  echo "[{\"databaseId\":1,\"status\":\"$st\",\"conclusion\":\"\",\"createdAt\":\"2026-01-01T00:00:00Z\",\"startedAt\":null,\"updatedAt\":\"2026-01-01T00:00:10Z\"}]" > "$ROOT/fix-status/run-feat_acme-9001-thing.json"
  check "gh status $st is accepted" "0" "$(GHFIX="$ROOT/fix-status" frc jrun --print)"
done
}

sec_leg_kind() {
PKP="$ROOT/pk/projects"; mkdir -p "$PKP/slug" "$ROOT/pk/home"
PKK="$KP-10913"
PKW="dddddddd-0000-0000-0000-000000000004"
PKT="$KP-10913-N10913-chief-duty-sweep-2026-11-25"
{ echo '{"type":"custom-title","customTitle":"'"$PKT"'","sessionId":"'"$PKW"'"}'; row "$PKW" false 2026-01-01T00:00:02.000Z k1 6 60 4 9; } > "$PKP/slug/$PKW.jsonl"
PKOUT="$(HOME="$ROOT/pk/home" bash "$COMPUTE" --projects "$PKP" --ledger "$LEDGER" --tickets "$PKK" --print)"
PKREC="$(printf '%s\n' "$PKOUT" | jq -c --arg t "$PKK" 'select(.ticket==$t)')"
check "a chief-named worker is kind leg in its ticket" "leg" "$(printf '%s' "$PKREC" | jq -r --arg n "$PKT" '.legs[]|select(.name==$n).kind')"
check "a chief-named worker lands in totals.leg" "6" "$(printf '%s' "$PKREC" | jq -r '.totals.leg.input')"
check "a chief-named worker adds nothing to totals.console" "0" "$(printf '%s' "$PKREC" | jq -r '.totals.console.input')"

LK="$ROOT/lk"; mkdir -p "$LK/projects/slug" "$LK/home" "$LK/handovers/bucket"
lksess() {
  { printf '{"type":"custom-title","customTitle":"%s","sessionId":"%s"}\n' "$2" "$1"
    row "$1" false 2026-01-01T00:00:02.000Z "$1" "$3" 0 0 0; } > "$LK/projects/slug/$1.jsonl"
}
lkdoc() {
  [ -n "$3" ] || { printf '# %s \xe2\x80\x94 t \xe2\x80\x94 worker N1\n\n> **Writes:** scripts/x/\n' "$2" > "$LK/handovers/bucket/$1.md"; return 0; }
  printf '# %s \xe2\x80\x94 t \xe2\x80\x94 worker N1\n\n> **Leg kind:** %s\n\n> **Writes:** scripts/x/\n' "$2" "$3" > "$LK/handovers/bucket/$1.md"
}
lksess l1 LKA-1-N1-paper 2
lksess l2 LKA-1-N2-code 3
lksess l3 LKA-2-N1-closure 5
lksess l4 LKA-3-N1-nodoc 7
lksess l5 LKA-4-N1-nolabel 11
lksess l6 LKA-1-judge-call 13
lkdoc LKA-1-N1-paper LKA-1 design
lkdoc LKA-1-N2-code LKA-1 build
lkdoc LKA-2-N1-closure LKA-2 build
lkdoc LKA-4-N1-nolabel LKA-4 ""
lkrun() { HOME="$LK/home" bash "$COMPUTE" --projects "$LK/projects" --ledger "$LEDGER" --tickets LKA-1,LKA-2,LKA-3,LKA-4 --print "$@"; }
LKOUT="$(lkrun --handover-dir "$LK/handovers")"
lkrec() { printf '%s\n' "$LKOUT" | jq -c --arg t "$1" 'select(.ticket==$t)'; }
check "leg_kind: a design leg's doc says design" "design" "$(lkrec LKA-1 | jq -r '.legs[]|select(.name=="LKA-1-N1-paper").leg_kind')"
check "leg_kind: a build leg's doc says build" "build" "$(lkrec LKA-1 | jq -r '.legs[]|select(.name=="LKA-1-N2-code").leg_kind')"
check "totals.design holds the design leg only" "2" "$(lkrec LKA-1 | jq -r '.totals.design.input')"
check "totals.build holds the build leg only" "3" "$(lkrec LKA-1 | jq -r '.totals.build.input')"
check "totals.leg is unchanged (design plus build, no judge)" "5" "$(lkrec LKA-1 | jq -r '.totals.leg.input')"
check "leg_kind: a judge session carries no leg_kind" "null" "$(lkrec LKA-1 | jq -c '.legs[]|select(.name=="LKA-1-judge-call").leg_kind')"
check "leg_kind: a session titled closure whose doc says build is build" "build" "$(lkrec LKA-2 | jq -r '.legs[]|select(.name=="LKA-2-N1-closure").leg_kind')"
check "closure-titled build leg counts in totals.build, not totals.design" "5/0" "$(lkrec LKA-2 | jq -r '"\(.totals.build.input)/\(.totals.design.input)"')"
check "leg_kind: a leg with no doc is null" "null" "$(lkrec LKA-3 | jq -c '.legs[0].leg_kind')"
check "leg_kind: a doc with no Leg kind line is null" "null" "$(lkrec LKA-4 | jq -c '.legs[0].leg_kind')"
check "a leg with no doc counts in totals.leg and in neither new total" "7/0/0" "$(lkrec LKA-3 | jq -r '"\(.totals.leg.input)/\(.totals.design.input)/\(.totals.build.input)"')"
check "a doc with no Leg kind line counts in totals.leg only" "11/0/0" "$(lkrec LKA-4 | jq -r '"\(.totals.leg.input)/\(.totals.design.input)/\(.totals.build.input)"')"
LKNONE="$(lkrun --handover-dir "$LK/none-here" 2>/dev/null || true)"
check "no handover dir: every leg_kind is null and the run completes" "null" "$(printf '%s\n' "$LKNONE" | jq -c 'select(.ticket=="LKA-1")|.legs[0].leg_kind' 2>/dev/null)"
ln -s "$LK/handovers" "$LK/handovers-link"
LKLINK="$(lkrun --handover-dir "$LK/handovers-link")"
check "a symlinked handover dir still classifies legs" "design" "$(printf '%s\n' "$LKLINK" | jq -r 'select(.ticket=="LKA-1")|.legs[]|select(.name=="LKA-1-N1-paper").leg_kind')"
mkdir "$LK/handovers/locked" && chmod 000 "$LK/handovers/locked"
LKLOCK="$(lkrun --handover-dir "$LK/handovers" 2>/dev/null || true)"
chmod 755 "$LK/handovers/locked"
check "an unreadable subdirectory does not abort the run" "build" "$(printf '%s\n' "$LKLOCK" | jq -r 'select(.ticket=="LKA-1")|.legs[]|select(.name=="LKA-1-N2-code").leg_kind')"

LKS="$LK/store"
lkstore() { HOME="$LK/home" bash "$COMPUTE" --projects "$LK/projects" --ledger "$LEDGER" --tickets LKA-1,LKA-2,LKA-3,LKA-4 --store "$LKS" "$@" >/dev/null 2>&1; }
lkstore --handover-dir "$LK/handovers"
LKN1="$(wc -l < "$LKS/records.jsonl" | tr -d ' ')"
lkstore
lkstore
check "a run without a handover dir re-appends no classified record" "$LKN1" "$(wc -l < "$LKS/records.jsonl" | tr -d ' ')"
HANDOVER_DIR="$LK/handovers" lkstore
check "a run with HANDOVER_DIR set after one without appends nothing" "$LKN1" "$(wc -l < "$LKS/records.jsonl" | tr -d ' ')"
LKCARRY="$(lkrun --store "$LKS" | jq -r 'select(.ticket=="LKA-1")|.legs[]|select(.name=="LKA-1-N1-paper").leg_kind')"
check "a printed run without a handover dir keeps the stored leg_kind" "design" "$LKCARRY"
lkdoc LKA-1-N1-paper LKA-1 ""
lkstore --handover-dir "$LK/handovers"
LKRESET="$(lkrun --store "$LKS" | jq -c 'select(.ticket=="LKA-1")|.legs[]|select(.name=="LKA-1-N1-paper").leg_kind')"
check "a leg reset to null is not resurrected by a run without a handover dir" "null" "$LKRESET"
}

sec_ci_minutes() {
CIM="$HERE/ci-minutes.sh"
CD="$ROOT/cim"; mkdir -p "$CD/bin"
UNTIL="2026-11-05T12:00:00Z"
FROM_E="$(jq -nr '"2026-10-29T12:00:00Z" | fromdateiso8601')"
REAL='{"billable":{"UBUNTU":{"total_ms":0,"jobs":2,"job_runs":[{"job_id":125045113057,"duration_ms":0},{"job_id":125045598141,"duration_ms":0}]}},"run_duration_ms":127000}'
cat > "$CD/bin/gh" <<'STUB'
#!/bin/sh
set -u
[ "${1:-}" = api ] || exit 2
ep="$2"; shift 2
pag=0; for a in "$@"; do [ "$a" = --paginate ] && pag=1; done
echo "api $ep" >> "$CIM_LOG"
case "$ep" in
  repos/o/r/actions/runs/*/timing)
    id="${ep#repos/o/r/actions/runs/}"; id="${id%/timing}"
    [ ! -e "$CIM_FIX/timing-fail" ] || { echo "gh: Bad Gateway (HTTP 502)" >&2; exit 1; }
    if [ -e "$CIM_FIX/term-$id" ]; then
      p=$PPID
      while up="$(ps -o ppid= -p "$p" | tr -d ' ')"; ps -o args= -p "$up" | grep -q 'ci-minutes\.sh'; do p="$up"; done
      kill -TERM "$p"
    fi
    [ ! -e "$CIM_FIX/fail-$id" ] || { echo "gh: Bad Gateway (HTTP 502)" >&2; exit 1; }
    IFS= read -r known < "$CIM_FIX/timing.json"
    { [ "$known" != '{}' ] && jq -ce --arg id "$id" '.[$id]' "$CIM_FIX/timing.json" 2>/dev/null; } || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
    ;;
  repos/o/r/actions/runs\?*)
    rng="${ep##*created=}"; rng="${rng%%&*}"; from="${rng%%..*}"; to="${rng##*..}"
    jq -c --arg f "$from" --arg t "$to" --argjson pag "$pag" '
      [.[] | select(.created_at >= $f and .created_at <= $t)] as $m
      | ($m | length) as $n | $m[0:1000] as $cap | ($cap | length) as $c
      | if $pag == 1 then [range(0; ([$c, 1] | max); 100)] | map({total_count: $n, workflow_runs: $cap[.:. + 100]}) | .[]
        else {total_count: $n, workflow_runs: $cap[0:100]} end' "$CIM_FIX/runs.json"
    ;;
  *) echo "stub gh: unexpected $ep" >&2; exit 2 ;;
esac
STUB
chmod +x "$CD/bin/gh"
gen_runs() {
  jq -nc --argjson id0 "$1" --argjson n "$2" --argjson sp "$3" --argjson w "$4" --argjson base "$FROM_E" \
    '[range(0; $n) | ($base + . * $sp) as $s | {id: ($id0 + .), name: "CI", created_at: ($s | todate), run_started_at: ($s | todate), updated_at: ($s + $w | todate)}]'
}
cim() {
  local fx="$1" st="$2"; shift 2
  CIM_FIX="$fx" CIM_LOG="$CD/gh.log" bash "$CIM" "$@" --repo o/r --days 7 --until "$UNTIL" --store "$st" --gh "$CD/bin/gh"
}
nrows() { cat "$1" 2>/dev/null | wc -l | tr -d ' '; }   # read-sink-ok: callers pass only ledger paths under the suite's own mktemp dir
circ() { local rc=0; cim "$@" >/dev/null 2>&1 || rc=$?; echo "$rc"; }

race_fixture="$CD/fx-race"
race_store="$CD/store-race"
mkdir -p "$race_fixture" "$race_store/.ci-minutes.lock"
gen_runs 900000 1 1 60 > "$race_fixture/runs.json"
echo '{}' > "$race_fixture/timing.json"
printf '%s\n' first > "$race_store/.ci-minutes.lock/owner"
race_rc=$(
  export RACE_CI_MINUTES_LOCK="$race_store/.ci-minutes.lock"
  # shellcheck disable=SC2329
  mkdir() {
    if [ "$#" -eq 1 ] && [ "$1" = "$RACE_CI_MINUTES_LOCK" ]; then return 0; fi
    command mkdir "$@"
  }
  # shellcheck disable=SC2329
  sleep() { :; }
  export -f mkdir sleep
  circ "$race_fixture" "$race_store" write
)
check "ci minutes: a false mkdir success does not enter the writer" "1" "$race_rc"
check "ci minutes: the second writer adds no row" "0" "$(nrows "$race_store/ci-minutes.jsonl")"
check "ci minutes: the second writer leaves the first claim" "first" "$(cat "$race_store/.ci-minutes.lock/owner")"

F1="$CD/fx-2500"; mkdir -p "$F1"; gen_runs 100000 2500 241 60 > "$F1/runs.json"; echo '{}' > "$F1/timing.json"
S1="$CD/store-2500"; : > "$CD/gh.log"
check "2,500 runs: writer exits 0" "0" "$(circ "$F1" "$S1" write)"
check "2,500 runs: 2,500 distinct run ids stored" "2500" "$(jq -r '.run_id' "$S1/ci-minutes.jsonl" 2>/dev/null | sort -u | wc -l | tr -d ' ')"
check "2,500 runs: one row per run" "2500" "$(nrows "$S1/ci-minutes.jsonl")"
: > "$CD/gh.log"
check "rerun on the same window exits 0" "0" "$(circ "$F1" "$S1" write)"
check "rerun appends no second row for a run id" "2500" "$(nrows "$S1/ci-minutes.jsonl")"
F2="$CD/fx-40"; mkdir -p "$F2"; gen_runs 200000 40 1000 60 > "$F2/runs.json"; echo '{}' > "$F2/timing.json"
S2="$CD/store-40"; : > "$CD/gh.log"
check "40 runs: writer exits 0" "0" "$(circ "$F2" "$S2" write)"
check "40 runs: 40 rows" "40" "$(nrows "$S2/ci-minutes.jsonl")"
check "40 runs: one listing call" "1" "$(grep -c 'actions/runs?' "$CD/gh.log")"
F3="$CD/fx-dense"; mkdir -p "$F3"; gen_runs 300000 1200 0 60 > "$F3/runs.json"; echo '{}' > "$F3/timing.json"
check "1,200 runs in one second: fails closed" "1" "$(circ "$F3" "$CD/store-dense" write)"
check "truncated window stored nothing" "0" "$(nrows "$CD/store-dense/ci-minutes.jsonl")"

F4="$CD/fx-bill"; mkdir -p "$F4"
jq -nc '[{id: 7001, name: "CI", created_at: "2026-11-01T10:00:00Z", run_started_at: "2026-11-01T10:00:00Z", updated_at: "2026-11-01T10:04:00Z"},
         {id: 7002, name: "CI", created_at: "2026-11-02T10:00:00Z", run_started_at: "2026-11-02T10:00:00Z", updated_at: "2026-11-02T10:05:00Z"},
         {id: 7003, name: "CI", created_at: "2026-11-03T10:00:00Z", run_started_at: "2026-11-03T10:00:00Z", updated_at: "2026-11-03T10:03:00Z"},
         {id: 7004, name: "CI", created_at: "2026-11-04T10:00:00Z", run_started_at: "2026-11-04T10:00:00Z", updated_at: "2026-11-04T10:02:00Z"}]' > "$F4/runs.json"
jq -nc --argjson real "$REAL" '{"7001": ($real | .billable.UBUNTU.total_ms = 420000), "7002": ($real | .billable.UBUNTU.total_ms = 720000), "7004": $real}' > "$F4/timing.json"
S4="$CD/store-bill"
check "billing run: writer exits 0" "0" "$(circ "$F4" "$S4" write)"
LG="$S4/ci-minutes.jsonl"
check "run A: billed 7 beside wall 4" "7/4" "$(jq -r 'select(.run_id==7001) | "\(.billed_min)/\(.wall_min)"' "$LG")"
check "run B: billed 12 beside wall 5" "12/5" "$(jq -r 'select(.run_id==7002) | "\(.billed_min)/\(.wall_min)"' "$LG")"
check "A+B billed sum 19, wall sum 9" "19/9" "$(jq -rs '[.[] | select(.run_id==7001 or .run_id==7002)] | "\(map(.billed_min) | add)/\(map(.wall_min) | add)"' "$LG")"
check "run with no billing answer is the string unknown, not 0" '"unknown"' "$(jq -c 'select(.run_id==7003) | .billed_min' "$LG")"
check "real answer of 0 billed ms stays the number 0" "0" "$(jq -c 'select(.run_id==7004) | .billed_min' "$LG")"

REP="$(CIM_FIX="$F4" CIM_LOG="$CD/gh.log" bash "$CIM" report --repo o/r --days 7 --until "$UNTIL" --store "$S4" --gh "$CD/bin/gh" 2>&1)" || REP="rc=$? $REP"
check "report: minutes line, billed beside wall" "yes" "$(grep -qx 'minutes: billed=19 wall=14' <<<"$REP" && echo yes || echo no)"
check "report: unknown runs on their own line" "yes" "$(grep -qx 'billed_unknown_runs: 1' <<<"$REP" && echo yes || echo no)"
check "report: run count beside gh total_count" "yes" "$(grep -qx 'runs: 4  gh_total_count: 4' <<<"$REP" && echo yes || echo no)"
F5="$CD/fx-502"; mkdir -p "$F5"; gen_runs 400000 3 1000 60 > "$F5/runs.json"; echo '{}' > "$F5/timing.json"; : > "$F5/timing-fail"
check "non-404 timing failure aborts the run" "1" "$(circ "$F5" "$CD/store-502" write)"
check "non-404 timing failure stored no unknown row" "0" "$(nrows "$CD/store-502/ci-minutes.jsonl")"
F8="$CD/fx-part"; mkdir -p "$F8"; gen_runs 500000 3 1000 60 > "$F8/runs.json"; echo '{}' > "$F8/timing.json"; : > "$F8/fail-500002"
check "timing failure on the third run aborts" "1" "$(circ "$F8" "$CD/store-part" write)"
check "runs answered before the failure are stored" "500000 500001" "$(jq -r '.run_id' "$CD/store-part/ci-minutes.jsonl" 2>/dev/null | sort | paste -sd ' ' -)"
F9="$CD/fx-term"; mkdir -p "$F9"; gen_runs 600000 3 1000 60 > "$F9/runs.json"; echo '{}' > "$F9/timing.json"; : > "$F9/term-600001"
jq -nc --argjson real "$REAL" '{"600000": $real, "600001": $real, "600002": $real}' > "$F9/timing.json"
check "a signal during a timing call stops the run" "130" "$(circ "$F9" "$CD/store-term" write)"
check "a signal keeps the answered runs, the current one included" "600000 600001" "$(jq -r '.run_id' "$CD/store-term/ci-minutes.jsonl" 2>/dev/null | sort | paste -sd ' ' -)"
: > "$F9/fail-600001"
check "a signal that also kills the timing call still exits 130" "130" "$(circ "$F9" "$CD/store-term-fail" write)"
check "that run keeps the earlier answer" "600000" "$(jq -r '.run_id' "$CD/store-term-fail/ci-minutes.jsonl" 2>/dev/null)"
F6="$CD/fx-rerun"; mkdir -p "$F6"
jq -nc '[{id: 8001, name: "CI", run_attempt: 1, created_at: "2026-11-01T10:00:00Z", run_started_at: "2026-11-01T10:00:00Z", updated_at: "2026-11-01T10:04:00Z"},
         {id: 8002, name: "CI", run_attempt: 1, created_at: "2026-11-02T10:00:00Z", run_started_at: "2026-11-02T10:00:00Z", updated_at: "2026-11-02T10:05:00Z"}]' > "$F6/runs.json"
jq -nc --argjson real "$REAL" '{"8001": ($real | .billable.UBUNTU.total_ms = 420000), "8002": ($real | .billable.UBUNTU.total_ms = 300000)}' > "$F6/timing.json"
S6="$CD/store-rerun"; LR="$S6/ci-minutes.jsonl"
check "rerun fixture: first write exits 0" "0" "$(circ "$F6" "$S6" write)"
check "attempt 1 stored: billed 7 beside wall 4, attempt 1" "7/4/1" "$(jq -r 'select(.run_id==8001) | "\(.billed_min)/\(.wall_min)/\(.run_attempt)"' "$LR")"
jq -nc '[{id: 8001, name: "CI", run_attempt: 2, created_at: "2026-11-01T10:00:00Z", run_started_at: "2026-11-01T11:00:00Z", updated_at: "2026-11-01T11:06:00Z"},
         {id: 8002, name: "CI", run_attempt: 1, created_at: "2026-11-02T10:00:00Z", run_started_at: "2026-11-02T10:00:00Z", updated_at: "2026-11-02T10:05:00Z"}]' > "$F6/runs.json"
jq -nc --argjson real "$REAL" '{"8001": ($real | .billable.UBUNTU.total_ms = 900000), "8002": ($real | .billable.UBUNTU.total_ms = 999000)}' > "$F6/timing.json"
: > "$CD/gh.log"
RERUN_OUT="$(cim "$F6" "$S6" write 2>&1)"; rerun_rc=$?
check "rerun listed again: writer exits 0" "0" "$rerun_rc"
check "rerun-only summary distinguishes refreshed from appended" "yes" "$(grep -qF 'appended 0 run(s), refreshed 1 run(s)' <<<"$RERUN_OUT" && echo yes || echo no)"
check "rerun: the run id is stored once" "" "$(jq -r '.run_id' "$LR" | sort | uniq -d)"
check "rerun: two runs, two rows" "2" "$(nrows "$LR")"
check "rerun: the row carries the new attempt's minutes" "15/6/2" "$(jq -r 'select(.run_id==8001) | "\(.billed_min)/\(.wall_min)/\(.run_attempt)"' "$LR")"
check "same attempt listed again keeps its stored minutes" "5/5/1" "$(jq -r 'select(.run_id==8002) | "\(.billed_min)/\(.wall_min)/\(.run_attempt)"' "$LR")"
check "same attempt is not re-fetched, the rerun is" "1" "$(grep -c 'timing' "$CD/gh.log")"
REP6="$(CIM_FIX="$F6" CIM_LOG="$CD/gh.log" bash "$CIM" report --repo o/r --days 7 --until "$UNTIL" --store "$S6" --gh "$CD/bin/gh" 2>&1)" || REP6="rc=$? $REP6"
check "report counts the rerun run once" "yes" "$(grep -qx 'minutes: billed=20 wall=11' <<<"$REP6" && grep -qx 'runs: 2  gh_total_count: 2' <<<"$REP6" && echo yes || echo no)"
S7="$CD/store-legacy"; mkdir -p "$S7"
printf '%s\n' '{"schema":1,"repo":"o/r","run_id":8001,"workflow":"CI","created_at":"2026-11-01T10:00:00Z","wall_min":4,"billed_min":7}' > "$S7/ci-minutes.jsonl"
MIX_OUT="$(cim "$F6" "$S7" write 2>&1)"; mix_rc=$?
check "legacy row (no run_attempt): rerun writer exits 0" "0" "$mix_rc"
check "mixed summary distinguishes appended and refreshed" "yes" "$(grep -qF 'appended 1 run(s), refreshed 1 run(s)' <<<"$MIX_OUT" && echo yes || echo no)"
check "legacy row refreshed by a rerun" "15/6/2" "$(jq -r 'select(.run_id==8001) | "\(.billed_min)/\(.wall_min)/\(.run_attempt)"' "$S7/ci-minutes.jsonl")"
check "legacy row: the run id is stored once" "" "$(jq -r '.run_id' "$S7/ci-minutes.jsonl" | sort | uniq -d)"
check "no --repo is refused" "1" "$(CIM_FIX="$F4" CIM_LOG="$CD/gh.log" bash "$CIM" write --store "$CD/store-x" --gh "$CD/bin/gh" >/dev/null 2>&1; echo $?)"

RJ="$HERE/release-judge-reconcile.sh"
RJD="$ROOT/rj"; mkdir -p "$RJD/projects/-tmp-rm-run-judge-AAA" "$RJD/logs"
rj_tr() {
  { printf '{"type":"user","timestamp":"%s","message":{"content":"x"}}\n' "$2"
    printf '{"type":"assistant","timestamp":"%s"}\n' "$3"
    printf '{"type":"cost-state","sessionId":"%s","totalCostUSD":%s}\n' "$1" "$4"; } > "$RJD/projects/-tmp-rm-run-judge-AAA/$1.jsonl"
}
S1=11111111-1111-4111-8111-111111111111; S2=22222222-2222-4222-8222-222222222222
S3=33333333-3333-4333-8333-333333333333; S4=44444444-4444-4444-8444-444444444444
rj_tr "$S1" 2026-11-04T10:00:00.000Z 2026-11-04T10:01:00.000Z 1.5
rj_tr "$S2" 2026-11-04T11:00:00.000Z 2026-11-04T11:00:30.500Z 1.3725738
rj_tr "$S3" 2026-11-04T12:00:00.000Z 2026-11-04T12:00:01.000Z 0
rj_tr "$S4" 2026-11-04T13:00:00.000Z 2026-11-04T13:01:00.000Z 2
printf 'headed-arm-worker: profile=bare lane=native model=opus role=release-manager session=rm-judge-44444444 session_id=%s launched=2026-11-04T13:00:00Z\n' "$S4" > "$RJD/logs/rm-judge-44444444.log"
{
  printf '{"ts":"2026-11-04T10:01:01Z","kind":"judge","lane":"native","session_id":"%s","sub_cost_usd":"1.500000","cost_usd":""}\n' "$S1"
  printf '{"ts":"2026-11-04T11:00:31Z","kind":"judge","lane":"sub-fallback","sub_cost_usd":"1.372574","cost_usd":""}\n'
  printf '{"ts":"2026-11-04T12:00:02Z","kind":"judge","lane":"api","cost_usd":"0.000000"}\n'
  printf '{"ts":"2026-11-04T14:00:00Z","kind":"judge","lane":"sub-fallback","sub_cost_usd":"9.990000","cost_usd":""}\n'
  printf '{"ts":"2026-11-04T10:01:02Z","kind":"critic","lane":"api","cost_usd":"1.500000"}\n'
  echo null
} > "$RJD/launches.jsonl"
rj() { bash "$RJ" --launches "$RJD/launches.jsonl" --launch-logs "$RJD/logs" --projects "$RJD/projects" "$@"; }
RJ1="$(rj --tolerance 2)"
check "reconcile: rows and transcripts counted, the critic row and the null line ignored" "yes" \
  "$(grep -qxF "launch rows (kind=judge): 4  total \$12.86" <<<"$RJ1" && grep -qxF "transcripts: 4  total \$4.87" <<<"$RJ1" && echo yes || echo no)"
check "reconcile: matched by session id and by cost and time (a zero-cost row too)" "yes" \
  "$(grep -qx 'matched: 3  (by session id 1, by cost and time 2)' <<<"$RJ1" && echo yes || echo no)"
check "reconcile: the transcript with no row is counted, priced, and shows its launch-log line" "yes" \
  "$(grep -qxF "transcripts with no launch row: 1  total \$2  (with a launch-log line: 1)" <<<"$RJ1" && echo yes || echo no)"
check "reconcile: the row with no transcript is counted" "yes" "$(grep -qx 'launch rows with no transcript: 1' <<<"$RJ1" && echo yes || echo no)"
check "reconcile: class totals are far apart and the verdict says so" "yes" \
  "$(grep -qx 'OUTSIDE TOLERANCE 2%' <<<"$RJ1" && echo yes || echo no)"
RJU="$(rj --until 2026-11-04T13:00:00Z)"
check "reconcile: --until bounds both sides (the 13:00 transcript and the 14:00 row drop out)" "yes" \
  "$(grep -qxF "transcripts with no launch row: 0  total \$0  (with a launch-log line: 0)" <<<"$RJU" && echo yes || echo no)"
grep -v '9.990000' "$RJD/launches.jsonl" > "$RJD/launches.green"; mv "$RJD/launches.green" "$RJD/launches.jsonl"
printf '{"ts":"2026-11-04T13:01:01Z","kind":"judge","lane":"native","session_id":"%s","sub_cost_usd":"2.000000","cost_usd":""}\n' "$S4" >> "$RJD/launches.jsonl"
RJ2="$(rj --tolerance 2)"
check "reconcile green: no unmatched transcript, all four matched" "yes" \
  "$(grep -qxF "matched: 4  (by session id 2, by cost and time 2)" <<<"$RJ2" && grep -qxF "transcripts with no launch row: 0  total \$0  (with a launch-log line: 0)" <<<"$RJ2" && echo yes || echo no)"
check "reconcile green: the class totals agree inside the tolerance" "yes" \
  "$(grep -qx 'WITHIN TOLERANCE 2%' <<<"$RJ2" && grep -q 'difference 0%' <<<"$RJ2" && echo yes || echo no)"
SUM1="$(cksum < "$RJD/launches.jsonl")"; RJ3="$(rj --tolerance 2)"
check "reconcile is read-only and repeatable: ledger bytes and output unchanged" "yes" \
  "$([ "$SUM1" = "$(cksum < "$RJD/launches.jsonl")" ] && [ "$RJ2" = "$RJ3" ] && echo yes || echo no)"
S5=55555555-5555-4555-8555-555555555555
RJE="$ROOT/rj-early"; mkdir -p "$RJE/projects/-tmp-rm-run-judge-BBB"
{ printf '{"type":"user","timestamp":"2026-11-04T15:00:00.000Z"}\n{"type":"assistant","timestamp":"2026-11-04T15:00:30.000Z"}\n'
  printf '{"type":"cost-state","sessionId":"%s","totalCostUSD":3}\n' "$S5"; } > "$RJE/projects/-tmp-rm-run-judge-BBB/$S5.jsonl"
printf '{"ts":"2026-11-04T15:00:10Z","kind":"judge","lane":"sub-fallback","sub_cost_usd":"3.000000","cost_usd":""}\n' > "$RJE/launches.jsonl"
RJEO="$(bash "$RJ" --launches "$RJE/launches.jsonl" --launch-logs "$RJE/none" --projects "$RJE/projects")"
check "reconcile: a row stamped 20s before the run ended does not match it" "yes" \
  "$(grep -qx "matched: 0  (by session id 0, by cost and time 0)" <<<"$RJEO" && grep -qxF "launch rows with no transcript: 1" <<<"$RJEO" && echo yes || echo no)"
RJB="$ROOT/rj-bad"; mkdir -p "$RJB/projects/-tmp-rm-run-judge-CCC"
cp "$RJD/projects/-tmp-rm-run-judge-AAA/$S1.jsonl" "$RJB/projects/-tmp-rm-run-judge-CCC/$S1.jsonl"
printf '{"type":"assistant","timestamp":"2026-11-04T10:00:00.000Z"}\n{"type":"cost-st' > "$RJB/projects/-tmp-rm-run-judge-CCC/$S2.jsonl"
printf '{"ts":"2026-11-04T10:01:01Z","kind":"judge","lane":"native","session_id":"%s","sub_cost_usd":"1.500000","cost_usd":""}\n' "$S1" > "$RJB/launches.jsonl"
RJBO="$(bash "$RJ" --launches "$RJB/launches.jsonl" --launch-logs "$RJB/none" --projects "$RJB/projects" --tolerance 2 2>/dev/null)" && RJBRC=0 || RJBRC=$?
check "reconcile: an unreadable transcript gives INCOMPLETE, never WITHIN TOLERANCE, and exit 1" "yes" \
  "$([ "$RJBRC" = 1 ] && grep -qxF "unreadable transcripts skipped: 1  (not in any count or total above)" <<<"$RJBO" && grep -q '^INCOMPLETE: 1 transcript' <<<"$RJBO" && ! grep -q 'WITHIN TOLERANCE' <<<"$RJBO" && echo yes || echo no)"
bash "$RJ" --launches "$RJD/launches.jsonl" --launch-logs "$RJD/logs" --projects "$RJD/projects" --tolerance abc >/dev/null 2>&1 && RJTRC=0 || RJTRC=$?
check "reconcile: a failing report (a malformed --tolerance) exits non-zero, never 0" "yes" "$([ "$RJTRC" -ne 0 ] && echo yes || echo no)"
RJD2="$(HIMMEL_API_CREDIT_STATE="$RJD/ledger.json" bash "$RJ" --launch-logs "$RJD/logs" --projects "$RJD/projects" --tolerance 2)"
check "reconcile: with no --launches the ledger is the one beside HIMMEL_API_CREDIT_STATE" "$RJ3" "$RJD2"
}

sec_phase_cost() {
PCP="$ROOT/pc/projects"; PCS="$PCP/slug"; mkdir -p "$PCS"
PCW=11111111-1111-4111-8111-111111111111; PCC=22222222-2222-4222-8222-222222222222
PCU=33333333-3333-4333-8333-333333333333
{
  echo '{"type":"custom-title","customTitle":"ACME-9999-N1-pc","sessionId":"'"$PCW"'"}'
  arow "$PCW" 2026-11-04T10:00:00.000Z m1 "$OP" 1000 100 10000 2000 1000
  arow "$PCW" 2026-11-04T10:00:01.000Z m1 "$OP" 1000 100 10000 2000 1000 Bash '{"command":"bash scripts/cr/pr-check-context.sh"}'
  arow "$PCW" 2026-11-04T10:00:05.000Z m2 "$OP" 2000 200 20000 0 0 Read '{"file_path":"/x"}'
  arow "$PCW" 2026-11-04T10:00:10.000Z m3 "$OP" 500 50 5000 0 0 Bash '{"command":"git commit -m x"}'
  arow "$PCW" 2026-11-05T09:00:00.000Z m4 "$OP" 100 10 1000 0 0
} > "$PCS/$PCW.jsonl"
mkdir -p "$PCS/$PCW/subagents"
arow "$PCW" 2026-11-04T10:00:07.000Z j1 claude-sonnet-5-5 1000 100 0 0 0 > "$PCS/$PCW/subagents/agent-j1.jsonl"
echo '{"agentType":"judge"}' > "$PCS/$PCW/subagents/agent-j1.meta.json"
{
  echo '{"type":"custom-title","customTitle":"ACME-9998-N2-codex","sessionId":"'"$PCC"'"}'
  arow "$PCC" 2026-11-04T11:00:00.000Z g1 gpt-6.1-sol 1000 100 10000 0 0
} > "$PCS/$PCC.jsonl"
{
  echo '{"type":"custom-title","customTitle":"ACME-9997-N3-mystery","sessionId":"'"$PCU"'"}'
  arow "$PCU" 2026-11-04T12:00:00.000Z u1 mystery-model-9 1000 100 10000 0 0
} > "$PCS/$PCU.jsonl"
PCSTORE="$ROOT/pc-store"
pcstart() {
  HIMMELCTL_CACHE_DIR="$PCH/.claude/himmel" bash "$HERE/../handover/launch-record.sh" "run-$1" "$2" native "$2" "$1"
}
pcstart "$PCW" worker
pcrun() { HOME="$PCH" TZ=UTC bash "$COMPUTE" --projects "$PCP" --ledger "$LEDGER" --store "$PCSTORE"; }
PCBIN="$ROOT/pc-bin"; mkdir -p "$PCBIN"
for t in renice ionice nice; do printf '#!/bin/sh\necho "%s $*" >> "%s/idle.log"\nexit 0\n' "$t" "$PCBIN" > "$PCBIN/$t"; chmod +x "$PCBIN/$t"; done
pcphase() { jq -c 'select(.kind=="phase-cost")' "$PCSTORE/records.jsonl" 2>/dev/null || true; }
PATH="$PCBIN:$PATH" pcrun >/dev/null
PC1="$(pcphase)"
check "phase-cost: one row per (day, session, phase), 4 for the worker" "4" \
  "$(printf '%s\n' "$PC1" | jq -rs --arg s "$PCW" '[.[] | select(.session==$s)] | length')"
check "phase-cost: the rows exist for the worker, codex, mystery and judge sessions (7)" "7" "$(printf '%s\n' "$PC1" | jq -s 'length')"
check "phase-cost: the review row, every field" \
  '{"kind":"phase-cost","day":"2026-11-04","session":"'"$PCW"'","parent":null,"lane":"claude","class":"worker","model":"claude-opus-5-5","phase":"review","account":"unknown","phase_rule":"v1","role_rule":"launch-record-v3","usage_rule":"final-v2","calls":1,"in":2000,"out":200,"cache_read":20000,"cc_5m":0,"cc_1h":0,"usd":0.016,"mark":"derived"}' \
  "$(printf '%s\n' "$PC1" | jq -c --arg s "$PCW" 'select(.session==$s and .phase=="review")')"
check "phase-cost: the day changes the row (ship on 11-05)" "2026-11-05" \
  "$(printf '%s\n' "$PC1" | jq -r --arg s "$PCW" 'select(.session==$s and .phase=="ship") | .day')"
check "phase-cost: calls before any tool are boot" "1" \
  "$(printf '%s\n' "$PC1" | jq -r --arg s "$PCW" 'select(.session==$s and .phase=="boot") | .calls')"
check "phase-cost: a streamed message (two rows, one id) is one call with the cache-write split" \
  "1/2000/1000" "$(printf '%s\n' "$PC1" | jq -r --arg s "$PCW" 'select(.session==$s and .phase=="boot") | "\(.calls)/\(.cc_5m)/\(.cc_1h)"')"
check "phase-cost: the judge subagent has its own session, the worker as parent, class judge, counted" \
  "agent-j1/$PCW/judge/judge/counted/0.003" \
  "$(printf '%s\n' "$PC1" | jq -r 'select(.class=="judge") | "\(.session)/\(.parent)/\(.class)/\(.phase)/\(.mark)/\(.usd)"')"
check "phase-cost: the worker's priced total reconciles to the fixture (0.0468)" "0.0468" \
  "$(printf '%s\n' "$PC1" | jq -rs --arg s "$PCW" '[.[] | select(.session==$s) | .usd] | add | . * 1000000 | round / 1000000')"
check "phase-cost: a gpt-6.1-sol session is codex lane at its own price (0.004, not the Opus 0.008)" \
  "codex/gpt-6.1-sol/0.004/derived" \
  "$(printf '%s\n' "$PC1" | jq -r --arg s "$PCC" 'select(.session==$s) | "\(.lane)/\(.model)/\(.usd)/\(.mark)"')"
check "phase-cost: a model with no price row is usd null and marked unpriced" "null/unpriced" \
  "$(printf '%s\n' "$PC1" | jq -r --arg s "$PCU" 'select(.session==$s) | "\(.usd)/\(.mark)"')"
check "phase-cost: the run asked for idle cpu and io priority" "yes" \
  "$(grep -q 'renice -n 19' "$PCBIN/idle.log" 2>/dev/null && grep -q 'ionice -c3' "$PCBIN/idle.log" 2>/dev/null && echo yes || echo no)"
rc=0; PCREAD="$(bash "$READ" --store "$PCSTORE" 2>"$ROOT/pc-read.err")" || rc=$?
check "usage-read with no --ticket works with phase-cost rows present" "0" "$rc"
check "usage-read returns only ticket records" "0" "$(printf '%s\n' "$PCREAD" | jq -s '[.[] | select(.kind=="phase-cost")] | length')"
pc_h="$(cksum < "$PCSTORE/records.jsonl")"
pcrun >/dev/null
check "phase-cost: a second run adds nothing (store byte-identical)" "$pc_h" "$(cksum < "$PCSTORE/records.jsonl")"
pc_n="$(pcphase | wc -l | tr -d ' ')"
{ arow "$PCW" 2026-11-05T09:00:00.500Z m4 "$OP" 100 10 1000 0 0
  arow "$PCW" 2026-11-05T09:30:00.000Z m5 "$OP" 100 10 1000 0 0; } >> "$PCS/$PCW.jsonl"
pcrun >/dev/null
check "phase-cost: new bytes append exactly one changed row" "$((pc_n + 1))" "$(pcphase | wc -l | tr -d ' ')"
check "phase-cost: the changed row counts the repeated id once and the new call once (2 calls, 200 in)" "2/200" \
  "$(pcphase | jq -sr --arg s "$PCW" '[.[] | select(.session==$s and .phase=="ship")] | last | "\(.calls)/\(.in)"')"
check "phase-cost: the unchanged rows were not re-counted (review still 1 call)" "1" \
  "$(pcphase | jq -sr --arg s "$PCW" '[.[] | select(.session==$s and .phase=="review")] | last | .calls')"
PCPRINT="$(HOME="$PCH" TZ=UTC bash "$COMPUTE" --projects "$PCP" --ledger "$LEDGER" --print | jq -c 'select(.kind=="phase-cost")' | wc -l | tr -d ' ')"
check "phase-cost: --print shows the rows and writes no store" "7/no" "$PCPRINT/$([ -e "$PCH/.himmel" ] && echo yes || echo no)"

PC4P="$ROOT/pc4/projects"; PC4S="$PC4P/slug"; mkdir -p "$PC4S"
PC4STORE="$ROOT/pc4-store"; PC4V="$ROOT/pc4-verdict.jsonl"
LGA=aaaaaaaaaaaaaaaa; LGB=bbbbbbbbbbbbbbbb
PCX=44444444-4444-4444-8444-444444444444; PCE=55555555-5555-4555-8555-555555555555
{ echo '{"type":"custom-title","customTitle":"ACME-9990-N1-switch","sessionId":"'"$PCX"'"}'
  arow "$PCX" 2026-11-04T10:00:00.000Z x1 "$OP" 10 1 100 0 0; arow "$PCX" 2026-11-04T10:00:02.000Z x2 "$OP" 10 1 100 0 0
  arow "$PCX" 2026-11-04T10:00:06.000Z x3 "$OP" 10 1 100 0 0; } > "$PC4S/$PCX.jsonl"
{ echo '{"type":"custom-title","customTitle":"ACME-9991-N2-early","sessionId":"'"$PCE"'"}'
  arow "$PCE" 2026-11-04T08:00:00.000Z e1 "$OP" 10 1 100 0 0; } > "$PC4S/$PCE.jsonl"
printf '%s\n' '{"ts":"2026-11-04T09:00:00.250Z","account":"'"$LGA"'","seven_day":"20"}' '{"ts":"2026-11-04T09:30:00Z","account":7}' '{"ts":"2026-11-04T09:31:00Z","account":"'"$LGA"'"}' '{"ts":"2026-11-04T10:00:04Z","account":"'"$LGB"'","seven_day":"1"}' > "$PC4V"
pc4run() { HOME="$PCH" TZ=UTC bash "$COMPUTE" --projects "$PC4P" --ledger "$LEDGER" --store "$PC4STORE" --verdict-ledger "$PC4V" >/dev/null; }
pc4() { jq -sr --arg s "$1" '[.[] | select(.kind=="phase-cost" and .session==$s)] | group_by(.account) | map(last) | map("\(.account)/\(.calls)") | join(",")' "$PC4STORE/records.jsonl"; }
pc4run
check "phase-cost: a session whose calls span a switch splits into two rows, one per login" "$LGA/2,$LGB/1" "$(pc4 "$PCX")"
check "phase-cost: a call before any ledger interval is account unknown" "unknown/1" "$(pc4 "$PCE")"
check "phase-cost: usage-read keeps one row per login for the split session" "2" \
  "$(bash "$READ" --store "$PC4STORE" --phase-cost | jq -sr --arg s "$PCX" '[.[] | select(.session==$s)] | length')"
pc4_h="$(cksum < "$PC4STORE/records.jsonl")"; pc4run
check "phase-cost: a second run with the logins stamped adds nothing" "$pc4_h" "$(cksum < "$PC4STORE/records.jsonl")"
PC4X="$(HOME="$PCH" TZ=UTC bash "$COMPUTE" --projects "$PC4P" --ledger "$LEDGER" --verdict-ledger "$ROOT/no-such-verdict.jsonl" --print | jq -sr --arg s "$PCX" '[.[] | select(.kind=="phase-cost" and .session==$s)] | map("\(.account)/\(.calls)") | join(",")')"
check "phase-cost: with no verdict ledger every call is account unknown and the session stays one row" "unknown/3" "$PC4X"

PC2P="$ROOT/pc2/projects"; PC2S="$PC2P/slug"; mkdir -p "$PC2S"
PC2STORE="$ROOT/pc2-store"
pc2run() { HOME="$PCH" TZ=UTC bash "$COMPUTE" --projects "$PC2P" --ledger "$LEDGER" --store "$PC2STORE" >/dev/null; }
pc2() {
  jq -sr --arg s "$1" '[.[] | select(.kind=="phase-cost" and .session==$s)] | group_by(.phase) | map(last) | map("\(.class)/\(.phase)/\(.mark)/\(.calls)") | join(",")' "$PC2STORE/records.jsonl"
}
uprow() { jq -nc --arg t "$1" '{type:"user",message:{content:$t}}'; }
SCH=aaaaaaaa-2222-4222-8222-000000000001; SW2=aaaaaaaa-2222-4222-8222-000000000002; SCR=aaaaaaaa-2222-4222-8222-000000000003
SRM=aaaaaaaa-2222-4222-8222-000000000004; SNA=aaaaaaaa-2222-4222-8222-000000000005; SPL=aaaaaaaa-2222-4222-8222-000000000006
SSH=aaaaaaaa-2222-4222-8222-000000000007; SCL=aaaaaaaa-2222-4222-8222-000000000008; SLG=aaaaaaaa-2222-4222-8222-000000000009
T=2026-11-04T10:00
{ echo '{"type":"custom-title","customTitle":"Notes"}'; arow "$SCH" "$T":00.000Z h1 "$OP" 10 1 100 0 0 Read '{"file_path":"/x"}'; } > "$PC2S/$SCH.jsonl"
mkdir -p "$PC2S/$SCH/subagents"
arow "$SCH" "$T":05.000Z h2 "$OP" 10 1 100 0 0 > "$PC2S/$SCH/subagents/agent-c1.jsonl"; echo '{"agentType":"general-purpose"}' > "$PC2S/$SCH/subagents/agent-c1.meta.json"
{ echo '{"type":"custom-title","customTitle":"Notes"}'; arow "$SW2" "$T":00.000Z w1 "$OP" 10 1 100 0 0; } > "$PC2S/$SW2.jsonl"
mkdir -p "$PC2S/$SW2/subagents"
arow "$SW2" "$T":05.000Z w2 "$OP" 10 1 100 0 0 > "$PC2S/$SW2/subagents/agent-w1.jsonl"; echo '{"agentType":"general-purpose"}' > "$PC2S/$SW2/subagents/agent-w1.meta.json"
arow "$SW2" "$T":06.000Z w3 "$OP" 10 1 100 0 0 > "$PC2S/$SW2/subagents/agent-b1.jsonl"; echo '{"agentType":"brief-drafter"}' > "$PC2S/$SW2/subagents/agent-b1.meta.json"
{ uprow "Read ./review-prompt.md SECRETSENTINEL2"; arow "$SCR" "$T":00.000Z r1 "$OP" 10 1 100 0 0; } > "$PC2S/$SCR.jsonl"
{ uprow "You are the release manager for SECRETSENTINEL2"; arow "$SRM" "$T":00.000Z m1 "$OP" 10 1 100 0 0; } > "$PC2S/$SRM.jsonl"
SCS=aaaaaaaa-2222-4222-8222-00000000000a
{ uprow "[critic-first-pass]
You are the first-pass code reviewer SECRETSENTINEL2"; arow "$SCS" "$T":00.000Z r2 "$OP" 10 1 100 0 0; } > "$PC2S/$SCS.jsonl"
{ echo '{"type":"custom-title","customTitle":"ACME-9995-N5-na"}'
  arow "$SNA" "$T":00.000Z n1 "$OP" 10 1 100 0 0 Read '{"file_path":"/x"}'; arow "$SNA" "$T":01.000Z n2 "$OP" 10 1 100 0 0
  arow "$SNA" "$T":02.000Z n1 "$OP" 10 1 100 0 0; } > "$PC2S/$SNA.jsonl"
{ echo '{"type":"custom-title","customTitle":"ACME-9994-N6-pl"}'; arow "$SPL" "$T":00.000Z p1 "$OP" 10 1 100 0 0; } > "$PC2S/$SPL.jsonl"
{ echo '{"type":"custom-title","customTitle":"ACME-9993-N7-sh"}'; arow "$SSH" "$T":00.000Z s1 "$OP" 10 1 100 0 0; arow "$SSH" "$T":01.000Z s2 "$OP" 10 1 100 0 0; } > "$PC2S/$SSH.jsonl"
arow "$SCL" "$T":00.000Z c1 "$OP" 10 1 100 0 0 > "$PC2S/$SCL.jsonl"
SDS=aaaaaaaa-2222-4222-8222-00000000000b; SDF=aaaaaaaa-2222-4222-8222-00000000000c; SNL=aaaaaaaa-2222-4222-8222-00000000000d
{ echo '{"type":"custom-title","customTitle":"'"$KP"'-10913-N10913-chief-duty-sweep-2026-11-25"}'; arow "$SDS" "$T":00.000Z d1 "$OP" 10 1 100 0 0; } > "$PC2S/$SDS.jsonl"
{ echo '{"type":"custom-title","customTitle":"Notes"}'; arow "$SDF" "$T":00.000Z f1 "$OP" 10 1 100 0 0; } > "$PC2S/$SDF.jsonl"
{ echo '{"type":"custom-title","customTitle":"HIMMEL-nextleg-2026-11-28FL-recovery-chief"}'; arow "$SNL" "$T":00.000Z n1 "$OP" 10 1 100 0 0; } > "$PC2S/$SNL.jsonl"
LONGSLUG="$(printf '%0190d' 0 | tr 0 a)"; mkdir -p "$PC2P/$LONGSLUG/$SLG/subagents"
arow "$SLG" "$T":00.000Z l1 "$OP" 10 1 100 0 0 > "$PC2P/$LONGSLUG/$SLG/subagents/agent-aaaaaaaaaaaaaaaaa.jsonl"
pcstart "$SCH" chief
pcstart "$SDF" judge
pcstart "$SCR" worker
SRC=aaaaaaaa-2222-4222-8222-00000000000f
arow "$SRC" "$T":00.000Z rc1 "$OP" 10 1 100 0 0 > "$PC2S/$SRC.jsonl"
HIMMELCTL_CACHE_DIR="$PCH/.claude/himmel" bash "$HERE/../handover/launch-record.sh" "run-$SRC" lane-review native worker "$SRC"
SRP=aaaaaaaa-2222-4222-8222-00000000000e
arow "$SRP" "$T":00.000Z rp1 "$OP" 10 1 100 0 0 > "$PC2S/$SRP.jsonl"
HIMMELCTL_CACHE_DIR="$PCH/.claude/himmel" bash "$HERE/../handover/launch-record.sh" "run-$SRP" release-manager native worker "$SRP"
for sid in "$SW2" "$SNA" "$SPL" "$SSH" "$SDS"; do pcstart "$sid" worker; done
rc=0; pc2run || rc=$?
check "phase-cost: a path of about 270 characters does not fail the run" "0" "$rc"
check "phase-cost: a subagent under a 190-character project slug is priced" "1" \
  "$(jq -sr '[.[] | select(.kind=="phase-cost" and .session=="agent-aaaaaaaaaaaaaaaaa")] | length' "$PC2STORE/records.jsonl")"
check "phase-cost: a chief session is all chief-turns, counted" "chief/chief-turns/counted/1" "$(pc2 "$SCH")"
check "phase-cost: a chief's subagent goes to chief-turns, counted" "subagent/chief-turns/counted/1" "$(pc2 agent-c1)"
check "phase-cost: a worker with a neutral title uses the launch role" "worker/boot/derived/1" "$(pc2 "$SW2")"
check "phase-cost: a worker's subagent is phase agent, counted" "subagent/agent/counted/1" "$(pc2 agent-w1)"
check "phase-cost: a brief-drafter is chief-turns, counted" "brief-drafter/chief-turns/counted/1" "$(pc2 agent-b1)"
check "phase-cost: a critic (first prompt Read ./review-prompt.md) is its own phase, counted" "critic/critic/counted/1" "$(pc2 "$SCR")"
check "phase-cost: a tool-free critic (first prompt opens [critic-first-pass], the prompt on stdin) is its own phase, counted" "critic/critic/counted/1" "$(pc2 "$SCS")"
check "phase-cost: a review profile specializes the worker role" "critic/critic/counted/1" "$(pc2 "$SRC")"
check "phase-cost: a release-manager profile specializes the worker role" "release-mgr/release-mgr/counted/1" "$(pc2 "$SRP")"
check "phase-cost: a release manager (first prompt) is its own phase, counted" "release-mgr/release-mgr/counted/1" "$(pc2 "$SRM")"
check "phase-cost: a worker titled with the word chief is class worker" "worker/boot/derived/1" "$(pc2 "$SDS")"
check "phase-cost: a judge with a neutral title uses the launch role" "judge/judge/counted/1" "$(pc2 "$SDF")"
check "phase-cost: a chief title without a recorded start is unknown" "unknown/boot/derived/1" "$(pc2 "$SNL")"
check "phase-cost: rows carry the launch-record role rule" "launch-record-v3" \
  "$(jq -sr '[.[] | select(.kind=="phase-cost") | .role_rule] | unique | join(",")' "$PC2STORE/records.jsonl")"
check "phase-cost: a message id repeated non-adjacently counts once" "worker/boot/derived/1,worker/build/derived/1" "$(pc2 "$SNA")"
r2="$(arow "$SPL" "$T":05.000Z p2 "$OP" 10 1 100 0 0)"
printf '%s' "$r2" >> "$PC2S/$SPL.jsonl"
pc2run
check "phase-cost: a last line with no newline is not read yet" "worker/boot/derived/1" "$(pc2 "$SPL")"
printf '\n' >> "$PC2S/$SPL.jsonl"
pc2run
check "phase-cost: once its newline arrives the line is counted, once" "worker/boot/derived/2" "$(pc2 "$SPL")"
{ echo '{"type":"custom-title","customTitle":"ACME-9993-N7-sh"}'; arow "$SSH" "$T":00.000Z s9 "$OP" 10 1 100 0 0; } > "$PC2S/$SSH.jsonl"
pc2run
check "phase-cost: a file that shrank is read again, not skipped" "worker/boot/derived/1" "$(pc2 "$SSH")"
check "phase-cost: a session without a start is unknown" "unknown/boot/derived/1" "$(pc2 "$SCL")"
echo '{"type":"custom-title","customTitle":"ACME-9992-chief"}' >> "$PC2S/$SCL.jsonl"
pc2run
check "phase-cost: a later title leaves the role alone" "unknown/boot/derived/1" "$(pc2 "$SCL")"
pcstart "$SCL" chief
arow "$SCL" "$T":01.000Z c1 "$OP" 10 1 100 0 0 >> "$PC2S/$SCL.jsonl"
pc2run
check "phase-cost: a late launch record moves the calls and closes the old row with zero" "unknown/boot/derived/0,chief/chief-turns/counted/1" "$(pc2 "$SCL")"
check "phase-cost: the closed row has zero tokens and zero dollars" "0/0" \
  "$(jq -sr --arg s "$SCL" '[.[] | select(.kind=="phase-cost" and .session==$s and .phase=="boot")] | last | "\(.in)/\(.usd)"' "$PC2STORE/records.jsonl")"
check "phase-cost: the state directory holds no title and no message text" "0" \
  "$(grep -rlE 'N4-w|N5-na|SECRETSENTINEL2' "$PC2STORE/phase-cost-state" | wc -l | tr -d ' ')"
check "phase-cost: the store holds no message text" "0" "$(grep -c 'SECRETSENTINEL2' "$PC2STORE/records.jsonl" || true)"

PC3P="$ROOT/pc3/projects"; PC3S="$PC3P/slug"; mkdir -p "$PC3S"
SQ=aaaaaaaa-3333-4333-8333-000000000001
{ echo '{"type":"custom-title","customTitle":"ACME-9991-N8-q"}'
  arow "$SQ" 2026-11-04T10:00:00.000Z q1 "$OP" 1000000 100000 5000000 200000 100000 Read '{"file_path":"/x"}'
  arow "$SQ" 2026-11-04T10:00:01.000Z q2 claude-sonnet-5-5 2000000 50000 1000000 0 400000
  arow "$SQ" 2026-11-04T10:00:02.000Z q1 "$OP" 1000000 100000 5000000 200000 100000
  arow "$SQ" 2026-11-04T10:00:03.000Z q3 gpt-6.1-sol 3000000 30000 0 0 0; } > "$PC3S/$SQ.jsonl"
mkdir -p "$PC3S/$SQ/subagents"
arow "$SQ" 2026-11-04T10:00:04.000Z q4 "$OP" 500000 20000 2500000 0 300000 > "$PC3S/$SQ/subagents/agent-q.jsonl"
PC3STORE="$ROOT/pc3-store"
HOME="$PCH" TZ=UTC bash "$COMPUTE" --projects "$PC3P" --ledger "$LEDGER" --store "$PC3STORE" >/dev/null
MP_CENTS="$(node "$HERE/../lanes/model-price.mjs" transcripts "$PC3P" | sed -n 's/^total usd=\([0-9]*\)\.\([0-9][0-9]\).*/\1\2/p')"
check "phase-cost: the dollars equal model-price.mjs on the same directory, in cents (non-adjacent repeat included)" "$((10#$MP_CENTS))" \
  "$(jq -sr '[.[] | select(.kind=="phase-cost") | .usd] | add | . * 100 | round' "$PC3STORE/records.jsonl")"
}

sec_windows() {
PCH="$ROOT/win-home"; mkdir -p "$PCH"
WP="$ROOT/win/projects"; WS="$WP/slug"; mkdir -p "$WS"
WX1=bbbbbbbb-1111-4111-8111-000000000001; WX2=bbbbbbbb-1111-4111-8111-000000000002; WX3=bbbbbbbb-1111-4111-8111-000000000003
{ echo '{"type":"custom-title","customTitle":"ACME-9001-N1-w1"}'
  row "$WX1" false 2026-11-02T10:00:00.000Z x1 10 100 5 20; arow "$WX1" 2026-11-02T10:00:01.000Z y1 "$OP" 10 1 100 0 0; } > "$WS/$WX1.jsonl"
{ echo '{"type":"custom-title","customTitle":"HIMMEL-nextleg-chief"}'
  row "$WX2" false 2026-11-03T10:00:00.000Z x2 11 101 6 21; arow "$WX2" 2026-11-03T10:00:01.000Z y2 "$OP" 10 1 100 0 0; } > "$WS/$WX2.jsonl"
{ echo '{"type":"custom-title","customTitle":"ACME-9002-N2-w3"}'
  row "$WX3" false 2026-11-04T10:00:00.000Z x3 12 102 7 22; arow "$WX3" 2026-11-04T10:00:01.000Z y3 "$OP" 10 1 100 0 0; } > "$WS/$WX3.jsonl"
mkdir -p "$WS/$WX3/subagents"
arow "$WX3" 2026-11-04T10:00:02.000Z y4 "$OP" 10 1 100 0 0 > "$WS/$WX3/subagents/agent-w3.jsonl"
TZ=UTC touch -t 202611021200 "$WS/$WX1.jsonl"; TZ=UTC touch -t 202611031200 "$WS/$WX2.jsonl"
TZ=UTC touch -t 202611041200 "$WS/$WX3.jsonl" "$WS/$WX3/subagents/agent-w3.jsonl"
wrun() {
  local st="$1"; shift
  HOME="$PCH" TZ=UTC bash "$COMPUTE" --projects "$WP" --ledger "$WL" --store "$st" "$@" 2>"$ROOT/win/err"
}
wdays() { jq -r 'select(.kind=="phase-cost") | .day' "$1/records.jsonl" 2>/dev/null | sort -u | tr '\n' ' '; }
wkill() {
  local st="$1" pf="$ROOT/win/pause-$2" i=0 pid
  : > "$pf"
  HOME="$PCH" TZ=UTC exec_gated_in_background "$st" "$2" "$pf" \
    bash "$COMPUTE" --projects "$WP" --ledger "$WL" --store "$st" >/dev/null 2>&1 & pid=$!
  while [ ! -e "$pf.reached" ] && [ "$i" -lt 200 ]; do sleep 0.1; i=$((i + 1)); done
  kill -9 "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true
  rm -f "$pf"
  [ -e "$pf.reached" ] && echo reached || echo "never reached"
}

WA="$ROOT/win/store-a"
rc=0; wrun "$WA" --max-windows 1 >/dev/null || rc=$?
check "windows (a): a run stopped after window 1 exits 0" "0" "$rc"
check "windows (a): the newest day's phase rows are stored while two windows are pending" "2026-11-04 " "$(wdays "$WA")"
check "windows (a): the run names the windows that remain" "yes" "$(grep -q '2 window(s) remain' "$ROOT/win/err" && echo yes || echo no)"
check "windows (a): no ticket record while windows remain (no partial totals)" "0" \
  "$(jq -s '[.[] | select(.ticket != null)] | length' "$WA/records.jsonl" 2>/dev/null || echo missing)"

WB="$ROOT/win/store-b"; PB="$ROOT/win/pause-b"; : > "$PB"
HOME="$PCH" TZ=UTC exec_gated_in_background "$WB" window:1 "$PB" \
  bash "$COMPUTE" --projects "$WP" --ledger "$WL" --store "$WB" --budget-seconds 1 >/dev/null 2>"$ROOT/win/err-b" & bp=$!
i=0; while [ ! -e "$PB.reached" ] && [ "$i" -lt 200 ]; do sleep 0.1; i=$((i + 1)); done
sleep 2; rm -f "$PB"
rc=0; wait "$bp" || rc=$?
check "windows (b): a run past its budget exits 0" "0" "$rc"
check "windows (b): it stops after the window in flight and says 2 remain" "yes" "$(grep -q 'budget' "$ROOT/win/err-b" && grep -q '2 window(s) remain' "$ROOT/win/err-b" && echo yes || echo no)"
check "windows (b): only the first window's rows were stored" "2026-11-04 " "$(wdays "$WB")"
check "windows (b): the budget run released the store lock" "no" "$([ -d "$WB/.lock" ] && echo yes || echo no)"

WU="$ROOT/win/store-u"
rc=0; wrun "$WU" --budget-seconds 0 >/dev/null || rc=$?
check "windows: one uninterrupted run exits 0 with all three days" "0/2026-11-02 2026-11-03 2026-11-04 " "$rc/$(wdays "$WU")"
check "windows: the uninterrupted run appends the ticket records at its end" "3" \
  "$(jq -s '[.[] | select(.ticket != null)] | length' "$WU/records.jsonl")"
WBA="$(bash "$BANK" "$WP" | grep -F "| $T1-N1-w1 |" | awk -F' [|] ' '{print $4"/"$5"/"$6"/"$7"/"$8}')"
check "windows: attribution on the real root counts the session (fixture guard)" "2/20/200/5/21" "$WBA"
check "windows: a session read through the symlinked window root keeps its rows (equal to attribution on the real root)" "$WBA" \
  "$(bash "$READ" --store "$WU" --ticket ACME-9001 2>/dev/null | jq -r '.legs[0] | "\(.turns)/\(.input)/\(.cache_read)/\(.cache_create)/\(.output)"')"

WC="$ROOT/win/store-c"
check "windows (c): the run reached the pause after window 1" "reached" "$(wkill "$WC" window:1)"
check "windows (c): a SIGKILL leaves the store lock (no trap runs)" "yes" "$([ -d "$WC/.lock" ] && echo yes || echo no)"
check "windows (c): the left lock names the killed run's pid" "yes" "$([ -s "$WC/.lock/pid" ] && echo yes || echo no)"
rm -f "$WC/.lock/pid"; rmdir "$WC/.lock"
rc=0; wrun "$WC" --budget-seconds 0 >/dev/null || rc=$?
check "windows (c): the rerun exits 0" "0" "$rc"
check "windows (c): the rerun did not rebuild window 1 (2026-11-04)" "no" "$(grep -q 'window 2026-11-04' "$ROOT/win/err" && echo yes || echo no)"
check "windows (c): the rerun built the two windows left" "2" "$(grep -c '^usage-compute: window .* done' "$ROOT/win/err" || true)"
check "windows (c): killed then resumed ends byte-identical to one uninterrupted run" "same" \
  "$(cmp -s "$WC/records.jsonl" "$WU/records.jsonl" && echo same || echo differ)"

wc_h="$(cksum < "$WC/records.jsonl")"
rc=0; wrun "$WC" >/dev/null || rc=$?
check "windows (d): a rerun with nothing new exits 0 and appends nothing" "0/$wc_h" "$rc/$(cksum < "$WC/records.jsonl")"
check "windows (d): it says no window is left to build" "yes" "$(grep -q '0 window(s) to build' "$ROOT/win/err" && echo yes || echo no)"

WE="$ROOT/win/store-e"
check "windows (e): the run reached the pause after the first state copy of window 1" "reached" "$(wkill "$WE" file:1)"
check "windows (e): no state is saved before its window is committed; the commit carries both states (staged/2)" "staged/2" \
  "$([ -d "$WE/.commit" ] && echo staged || echo none)/$(n=0; for p in "$WE/.commit/states"/*.json; do [ ! -f "$p" ] || n=$((n + 1)); done; echo "$n")"
rm -f "$WE/.lock/pid"; rmdir "$WE/.lock"
rc=0; wrun "$WE" --budget-seconds 0 >/dev/null || rc=$?
check "windows (e): the rerun applies the staged window and does not read it again" "yes" \
  "$(grep -q 'applied the commit a stopped run left' "$ROOT/win/err" && ! grep -q '^usage-compute: window 2026-11-04 done' "$ROOT/win/err" && echo yes || echo no)"
check "windows (e): the rerun ends byte-identical to one uninterrupted run" "same" \
  "$(cmp -s "$WE/records.jsonl" "$WU/records.jsonl" && echo same || echo differ)"

WLG="$ROOT/win/store-legacy"; cp -R "$WU" "$WLG"
rm -rf "$WLG/build-checkpoint.json" "$WLG/phase-cost-state/emitted"; echo '{}' > "$WLG/phase-cost-state/emitted.json"
n0="$(jq -s '[.[] | select(.kind=="phase-cost")] | length' "$WLG/records.jsonl")"
rc=0; wrun "$WLG" --budget-seconds 0 >/dev/null || rc=$?
check "windows: a legacy store's rerun exits 0 and re-emits each phase row once" "0/$((n0 * 2))" \
  "$rc/$(jq -s '[.[] | select(.kind=="phase-cost")] | length' "$WLG/records.jsonl")"
check "windows: the re-emitted rows read back as the same rows, calls not doubled" \
  "$(bash "$READ" --store "$WU" --phase-cost | jq -s '[length, (map(.calls) | add)]' | tr -d ' \n')" \
  "$(bash "$READ" --store "$WLG" --phase-cost | jq -s '[length, (map(.calls) | add)]' | tr -d ' \n')"

WO="$ROOT/win/odd/projects"; mkdir -p "$WO/slug"
arow odd 2026-11-04T10:00:00.000Z o1 "$OP" 10 1 100 0 0 > "$WO/slug/odd name+1.jsonl"
rc=0; HOME="$PCH" TZ=UTC bash "$COMPUTE" --projects "$WO" --ledger "$WL" --store "$ROOT/win/store-odd" >/dev/null 2>&1 || rc=$?
check "windows: a session named outside the plain set builds (rc 0, one phase row)" "0/1" \
  "$rc/$(jq -s '[.[] | select(.kind=="phase-cost" and .session=="odd name+1")] | length' "$ROOT/win/store-odd/records.jsonl" 2>/dev/null || echo none)"

LP="$(printf '%0160d' 0 | tr 0 x)+"; WO2="$ROOT/win/odd2/projects"; mkdir -p "$WO2/slug"
{ arow a 2026-11-03T10:00:00.000Z la1 "$OP" 10 1 100 0 0; arow a 2026-11-04T10:00:00.000Z la2 "$OP" 10 1 100 0 0; } > "$WO2/slug/${LP}a.jsonl"
arow b 2026-11-04T10:00:00.000Z lb1 "$OP" 10 1 100 0 0 > "$WO2/slug/${LP}b.jsonl"
wo2() { HOME="$PCH" TZ=UTC bash "$COMPUTE" --projects "$WO2" --ledger "$WL" --store "$ROOT/win/store-odd2" >/dev/null 2>&1; }
wo2; n1="$(jq -s '[.[] | select(.kind=="phase-cost")] | length' "$ROOT/win/store-odd2/records.jsonl")"
arow a 2026-11-04T11:00:00.000Z la3 "$OP" 10 1 100 0 0 >> "$WO2/slug/${LP}a.jsonl"
rc=0; wo2 || rc=$?
check "windows: two names alike for 160 bytes keep their own emitted maps (3 rows, then one more)" "3/0/4" \
  "$n1/$rc/$(jq -s '[.[] | select(.kind=="phase-cost")] | length' "$ROOT/win/store-odd2/records.jsonl")"

mkdir -p "$WU/.commit.done/emitted"; echo 7 > "$WU/.commit.done/base"
wu_h="$(cksum < "$WU/records.jsonl")"
rc=0; wrun "$WU" >/dev/null || rc=$?
check "windows: a half-removed applied commit is dropped, not replayed (rc 0, store unchanged, leftover gone)" "0/$wu_h/no" \
  "$rc/$(cksum < "$WU/records.jsonl")/$([ -e "$WU/.commit.done" ] && echo yes || echo no)"

WK="$ROOT/win/store-lock"; mkdir -p "$WK"; WKP="$(cd "$WK" && pwd -P)"
lockwait() {
  mkdir -p "$WK/$1/.lock"; [ -z "$2" ] || echo "$2" > "$WK/$1/.lock/pid"
  ( sleep() { :; }; export -f sleep
    HOME="$PCH" TZ=UTC bash "$COMPUTE" --projects "$WP" --ledger "$WL" --store "$WK/$1" >/dev/null 2>"$WK/$1.err" ) || true
}
lockwait dead 999999 & lw1=$!; lockwait live $$ & lw2=$!; lockwait reader "" & lw3=$!
wait "$lw1" "$lw2" "$lw3"
lockmsg() { grep -qF "store locked: $WKP/$1/.lock ($2" <<<"$(tail -n 1 "$WK/$1.err")" && echo yes || echo no; }
check "lock: a dead owner pid is named as not running" "yes" "$(lockmsg dead "owner pid 999999, not running")"
check "lock: a live owner pid is named as running" "yes" "$(lockmsg live "owner pid $$, running")"
check "lock: a lock with no pid says the owner is unknown" "yes" "$(lockmsg reader "owner unknown")"
for contender in read write; do
  store="$WKP/double-mkdir-$contender"
  mkdir -p "$store/.lock"
  printf '%s\n' "$$" > "$store/.lock/pid"
  printf '%s\n' '{"ticket":"ACME-9001"}' > "$store/records.jsonl"
  rc=0
  (
    export EXISTING_USAGE_LOCK="$store/.lock"
    mkdir() {
      if [ "$#" -eq 1 ] && [ "$1" = "$EXISTING_USAGE_LOCK" ]; then return 0; fi
      command mkdir "$@"
    }
    sleep() { :; }
    export -f mkdir sleep
    case "$contender" in
      read) bash "$READ" --store "$store" ;;
      write) HOME="$PCH" TZ=UTC bash "$COMPUTE" --projects "$WP" --ledger "$WL" --store "$store" ;;
    esac
  ) > "$store/out" 2> "$store/err" || rc=$?
  check "lock: a false mkdir success does not let a $contender caller in" "1/$$/yes/empty" \
    "$rc/$(cat "$store/.lock/pid" 2>/dev/null || true)/$(grep -q 'store locked:' "$store/err" && echo yes || echo no)/$([ ! -s "$store/out" ] && echo empty || echo output)"
done
check "usage-compute.sh carries no test seam (env-driven lock tries or pause hook)" "0" \
  "$(grep -c -E 'USAGE_COMPUTE_TEST_|test_pause' "$COMPUTE" || true)"
}

sec_phase_state() {
m1usd() { m1rows "$1" | jq -r --arg k "$2" 'select("\(.day)|\(.session)|\(.phase)" == $k) | .usd'; }
m1state_schemas() { for p in "$1/phase-cost-state"/*.json; do [ ! -f "$p" ] || jq -r '.schema // "legacy"' "$p"; done | sort -u | tr '\n' ' '; }
m1kill() {
  local st="$1" i=0 pid pf
  pf="$M1/pause-$(basename "$1")"
  : > "$pf"
  HOME="$M1H" TZ=UTC exec_gated_in_background "$st" "$3" "$pf" \
    bash "$COMPUTE" --projects "$2" --ledger "$WL" --store "$st" --budget-seconds 0 >/dev/null 2>&1 & pid=$!
  while [ ! -e "$pf.reached" ] && [ "$i" -lt 200 ]; do sleep 0.1; i=$((i + 1)); done
  kill -9 "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true
  rm -f "$pf"
  [ -e "$pf.reached" ] && echo reached || echo "never reached"
}

MAP="$M1/a/projects"; mkdir -p "$MAP/slug"; MAST="$M1/a/store"
SA=aaaaaaaa-4444-4444-8444-0000000000a1
{ echo '{"type":"custom-title","customTitle":"ACME-9910-N1-fix"}'
  arow "$SA" 2026-11-04T10:00:00.000Z q1 "$OP" 1000000 100000 5000000 200000 100000; } > "$MAP/slug/$SA.jsonl"
m1run "$MAST" "$MAP"
check "phase-cost: changed usage across runs replaces once: the first run counts the call (1/100000)" "1/100000" "$(m1key "$MAST" "2026-11-04|$SA|boot")"
arow "$SA" 2026-11-04T10:00:01.000Z q1 "$OP" 1000000 1000000 5000000 200000 100000 >> "$MAP/slug/$SA.jsonl"
m1run "$MAST" "$MAP"
check "phase-cost: changed usage across runs replaces once: the corrected usage replaces it (1 call, out 1000000)" "1/1000000" "$(m1key "$MAST" "2026-11-04|$SA|boot")"
FA="$M1/a2/projects"; mkdir -p "$FA/slug"
{ echo '{"type":"custom-title","customTitle":"ACME-9910-N1-fix"}'
  arow "$SA" 2026-11-04T10:00:00.000Z q1 "$OP" 1000000 1000000 5000000 200000 100000; } > "$FA/slug/$SA.jsonl"
m1run "$M1/a2/store" "$FA"
check "phase-cost: changed usage across runs replaces once: the dollars equal a collector that only saw the final usage" "$(m1usd "$M1/a2/store" "2026-11-04|$SA|boot")" "$(m1usd "$MAST" "2026-11-04|$SA|boot")"
arow "$SA" 2026-11-04T10:00:02.000Z q1 "$OP" 1000000 400000 5000000 200000 100000 >> "$MAP/slug/$SA.jsonl"
m1run "$MAST" "$MAP"
check "phase-cost: changed usage across runs replaces once: a legitimate decrease wins too" "1/400000" "$(m1key "$MAST" "2026-11-04|$SA|boot")"

MBP="$M1/b/projects"; mkdir -p "$MBP/slug"; SB=aaaaaaaa-4444-4444-8444-0000000000b1
{ echo '{"type":"custom-title","customTitle":"ACME-9911-N2-syn"}'
  arow "$SB" 2026-11-04T10:00:00.000Z z1 '<synthetic>' 0 0 0 0 0
  arow "$SB" 2026-11-04T10:00:00.500Z z1 '<synthetic>' 0 0 0 0 0
  arow "$SB" 2026-11-04T10:00:01.000Z z2 '<synthetic>' 0 7 0 0 0
  arow "$SB" 2026-11-04T10:00:02.000Z u1 mystery-model-9 0 0 0 0 0
  arow "$SB" 2026-11-04T10:00:03.000Z m1 "$OP" 1000000 100000 5000000 200000 100000
  arow "$SB" 2026-11-04T10:00:04.000Z m1 "$OP" 1000000 3000000 5000000 200000 100000
  arow "$SB" 2026-11-04T10:00:05.000Z g1 gpt-6.1-sol 3000000 30000 0 0 0; } > "$MBP/slug/$SB.jsonl"
m1run "$M1/b/store" "$MBP"
MPB="$(node "$HERE/../lanes/model-price.mjs" transcripts "$MBP")"
MPB_CALLS="$(printf '%s\n' "$MPB" | jq -Rs '[split("\n")[] | select(test("^(malformed|excluded|opus-priced)") | not) | capture("calls=(?<n>[0-9]+)")? | .n | tonumber] | add')"
MPB_CENTS="$(printf '%s\n' "$MPB" | sed -n 's/^total usd=\([0-9]*\)\.\([0-9][0-9]\).*/\1\2/p')"
check "phase-cost: synthetic parity: the collector's calls and cents equal model-price.mjs (a zero synthetic and a refused nonzero one are not calls)" \
  "$MPB_CALLS/$((10#$MPB_CENTS))" "$(m1totals "$M1/b/store")"

MCP="$M1/c/projects"; mkdir -p "$MCP/slug"; SC=aaaaaaaa-4444-4444-8444-0000000000c1
{ echo '{"type":"custom-title","customTitle":"ACME-9912-N3-mid"}'
  arow "$SC" 2026-11-04T22:59:59.000Z c1 "$OP" 1000000 100000 5000000 200000 100000
  arow "$SC" 2026-11-04T23:00:05.000Z c1 "$OP" 1000000 900000 5000000 200000 100000; } > "$MCP/slug/$SC.jsonl"
M1TZ=Europe/Berlin m1run "$M1/c/store" "$MCP"
check "phase-cost: first attribution midnight: one call on the first usage's Berlin day, final usage" "2026-11-04/1/900000" \
  "$(m1rows "$M1/c/store" | jq -rs 'map("\(.day)/\(.calls)/\(.out)") | join(",")')"

MHP="$M1/h/projects"; mkdir -p "$MHP/slug"; SH=aaaaaaaa-4444-4444-8444-0000000000d1
{ echo '{"type":"custom-title","customTitle":"ACME-9913-N4-late"}'
  arow "$SH" 2026-11-04T10:00:00.000Z l1 "$OP" 1000000 100000 5000000 0 0 Bash '{"command":"bash scripts/cr/pr-check-context.sh"}'
  arow "$SH" 2026-11-04T10:00:05.000Z l2 "$OP" 1000000 20000 5000000 0 0; } > "$MHP/slug/$SH.jsonl"
m1run "$M1/h/store" "$MHP"
check "first-attribution-late-correction: before the correction l2 is one review call (1/20000)" "1/20000" "$(m1key "$M1/h/store" "2026-11-04|$SH|review")"
{ arow "$SH" 2026-11-05T09:00:00.000Z l3 "$OP" 1000000 30000 5000000 0 0 Bash '{"command":"git commit -m x"}'
  arow "$SH" 2026-11-05T09:00:05.000Z l2 "$OP" 1000000 2000000 5000000 0 0; } >> "$MHP/slug/$SH.jsonl"
m1run "$M1/h/store" "$MHP"
check "first-attribution-late-correction: the later-day final usage stays on the first day and phase, still one call" "1/2000000" "$(m1key "$M1/h/store" "2026-11-04|$SH|review")"
check "first-attribution-late-correction: the correction adds no call and no ship row on the later day (3 calls, days 11-04 and 11-05, no ship)" "3/yes" \
  "$(m1rows "$M1/h/store" | jq -rs '"\(map(.calls) | add)/\(if any(.[]; .phase == "ship") then "no" else "yes" end)"')"

FPP="$M1/f/projects"; mkdir -p "$FPP/slug"; FSA=aaaaaaaa-4444-4444-8444-0000000000f1; FSB=aaaaaaaa-4444-4444-8444-0000000000f2
{ echo '{"type":"custom-title","customTitle":"ACME-9914-N5-fa"}'
  arow "$FSA" 2026-11-04T10:00:00.000Z f1 "$OP" 1000000 100000 5000000 200000 100000 Read '{"file_path":"/x"}'
  arow "$FSA" 2026-11-04T10:00:05.000Z f2 "$OP" 1000000 100000 5000000 0 0
  arow "$FSA" 2026-11-04T10:00:06.000Z f2 "$OP" 1000000 700000 5000000 0 0; } > "$FPP/slug/$FSA.jsonl"
mkdir -p "$FPP/slug/$FSA/subagents"
arow "$FSA" 2026-11-04T10:00:07.000Z fs1 "$OP" 500000 50000 1000000 0 0 > "$FPP/slug/$FSA/subagents/agent-f1.jsonl"
echo '{"agentType":"general-purpose"}' > "$FPP/slug/$FSA/subagents/agent-f1.meta.json"
{ echo '{"type":"custom-title","customTitle":"HIMMEL-nextleg-chief"}'; arow "$FSB" 2026-11-04T10:00:08.000Z fc1 "$OP" 100000 10000 100000 0 0; } > "$FPP/slug/$FSB.jsonl"
m1touch "$FPP"
FPU="$M1/f/store-uninterrupted"
m1run "$FPU" "$FPP"
check "phase-cost: commit-states-boundary: the uninterrupted run keeps one schema 2 state per transcript (3)" "2/3" \
  "$(m1state_schemas "$FPU" | tr -d ' ')/$(n=0; for p in "$FPU/phase-cost-state"/*.json; do [ ! -f "$p" ] || n=$((n + 1)); done; echo "$n")"
check "phase-cost: commit-states-boundary: the uninterrupted run counts f2 once at its final usage" "1/700000" "$(m1key "$FPU" "2026-11-04|$FSA|build")"
for b in rows:1 file:1 file:2 file:3 emitted:1 emitted:2 checkpoint:1; do
  FPK="$M1/f/store-kill-${b/:/-}"
  r="$(m1kill "$FPK" "$FPP" "$b")"
  staged="$([ -d "$FPK/.commit" ] && echo staged || echo none)"
  rm -f "$FPK/.lock/pid"; rmdir "$FPK/.lock" 2>/dev/null || true
  m1run "$FPK" "$FPP"
  check "phase-cost: commit-states-boundary: a kill after piece $b (rows = the row append, file = a state copy) leaves a staged commit and the rerun equals the uninterrupted run" "reached/staged/same" \
    "$r/$staged/$(diff -r -q "$FPU" "$FPK" >/dev/null 2>&1 && echo same || echo differ)"
done

m1lg_grow() {
  local p="$1/projects/slug" l
  for l in $2; do
    case "$l" in
      a) arow "$LAT" 2026-11-04T11:00:00.000Z a1 "$OP" 1000000 900000 5000000 200000 100000 >> "$p/$LAT.jsonl"
         arow "$LAT" 2026-11-04T11:00:01.000Z a3 "$OP" 100000 10000 100000 0 0 >> "$p/$LAT.jsonl" ;;
      b) arow "$LBT" 2026-11-04T11:00:00.000Z b3 "$OP" 1000000 50000 5000000 0 0 >> "$p/$LBT.jsonl" ;;
      c) rm -f "$p/$LCT/subagents/agent-lc.jsonl" "$p/$LCT/subagents/agent-lc.meta.json" ;;
    esac
  done
}
m1_to_legacy() {
  local f
  for f in "$1/phase-cost-state"/*.json; do
    [ -f "$f" ] || continue
    jq -c 'del(.schema, .role, .refused) | .tc = (.tc // .tc_class // null) | .ac = (.ac // .ac_class // null) | del(.tc_class, .ac_class) | .seen = (.seen | with_entries(.value = 1))' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
  done
}
m1sess_rows() {
  local st="$1"; shift
  m1rows "$st" | jq -cS --argjson s "$(printf '%s\n' "$@" | jq -Rn '[inputs]')" 'select(.session as $x | $s | index($x))' | sort
}
m1state_of() {
  local f
  for f in "$1/phase-cost-state"/*.json; do
    [ ! -f "$f" ] || [ "$(jq -r '.meta.session' "$f")" != "$2" ] || { echo "${f##*/}"; return 0; }
  done
}
m1schema_of() {
  local st="$1" s; shift
  for s in "$@"; do jq -r '.schema // "legacy"' "$st/phase-cost-state/$(m1state_of "$st" "$s")"; done | sort -u | tr -d '\n'
}
m1state_same() {
  local a="$1" b="$2" s f n=0; shift 2
  for s in "$@"; do
    f="$(m1state_of "$a" "$s")"
    [ -z "$f" ] || [ ! -f "$b/phase-cost-state/$f" ] || [ "$(jq -S . "$a/phase-cost-state/$f")" != "$(jq -S . "$b/phase-cost-state/$f")" ] || n=$((n + 1))
  done
  echo "$n"
}

LG="$M1/lg"; mkdir -p "$LG"
m1lg_write "$LG" "a b c d"
LGB="$LG/store"
m1run "$LGB" "$LG/projects"
m1_to_legacy "$LGB"
LG_C_BEFORE="$(m1sess_rows "$LGB" "$LCT" agent-lc)"
m1lg_grow "$LG" "a b c"
rc=0; m1run "$LGB" "$LG/projects" || rc=$?
LGF="$LG/fresh"; m1run "$LGF" "$LG/projects"
check "phase-cost: legacy-state-growing-unit: the run with a present growing legacy unit and a missing source exits 0" "0" "$rc"
check "phase-cost: legacy-state-growing-unit: the rebuilt present units' rows equal a fresh v2 collector's (a, its subagent and b)" "$(m1sess_rows "$LGF" "$LAT" agent-la "$LBT")" "$(m1sess_rows "$LGB" "$LAT" agent-la "$LBT")"
check "phase-cost: legacy-state-growing-unit: the rebuilt present units' states equal fresh v2 states (3 of 3, schema 2)" "3/2" \
  "$(m1state_same "$LGF" "$LGB" "$LAT" agent-la "$LBT")/$(m1schema_of "$LGB" "$LAT" agent-la "$LBT")"
check "phase-cost: legacy-state-growing-unit: the corrected earlier call counts once in the rebuilt unit (a1 at 900000, a2 100000, a3 10000)" "1010000" \
  "$(m1rows "$LGB" | jq -rs --arg s "$LAT" '[.[] | select(.session == $s) | .out] | add')"
check "phase-cost: legacy-state-growing-unit: exactly one unit stays pending, and the checkpoint says so" "1" "$(jq -r '.pending_legacy_files' "$LGB/build-checkpoint.json")"
check "phase-cost: legacy-state-growing-unit: the pending unit keeps its last rows and its legacy states" "yes/legacy" \
  "$([ "$(m1sess_rows "$LGB" "$LCT" agent-lc)" = "$LG_C_BEFORE" ] && echo yes || echo no)/$(m1schema_of "$LGB" "$LCT" agent-lc)"
check "phase-cost: legacy-state-growing-unit: an unchanged legacy unit (d) is left as it was" "legacy" "$(m1schema_of "$LGB" "$LDT")"
check "phase-cost: legacy-state-growing-unit: the run keeps no lock" "no" "$([ -d "$LGB/.lock" ] && echo yes || echo no)"

MS="$M1/ms"; mkdir -p "$MS"
m1lg_write "$MS" "b c"
MSB="$MS/store"
m1run "$MSB" "$MS/projects"
m1_to_legacy "$MSB"
m1lg_grow "$MS" "b c"
rc=0; m1run "$MSB" "$MS/projects" || rc=$?
MSF="$MS/fresh"; m1run "$MSF" "$MS/projects"
check "missing-source-skips-one-unit: the run continues (rc 0), exactly one unit is pending" "0/1" "$rc/$(jq -r '.pending_legacy_files // 0' "$MSB/build-checkpoint.json")"
check "missing-source-skips-one-unit: the present growing unit equals a fresh v2 collector's rows and state" "$(m1sess_rows "$MSF" "$LBT")/1" "$(m1sess_rows "$MSB" "$LBT")/$(m1state_same "$MSF" "$MSB" "$LBT")"
check "missing-source-skips-one-unit: the unit with the missing source keeps its calls (no zero row closes them)" "1/1" \
  "$(m1rows "$MSB" | jq -rs --arg t "$LCT" '"\([.[] | select(.session == "agent-lc" and .calls == 1)] | length)/\([.[] | select(.session == $t and .calls == 1)] | length)"')"

MTP="$M1/t/projects"; mkdir -p "$MTP/slug"; ST1=aaaaaaaa-4444-4444-8444-0000000000e1
{ echo '{"type":"custom-title","customTitle":"ACME-9915-N6-TITLESENTINEL"}'
  echo '{"type":"ai-title","aiTitle":"AITITLESENTINEL"}'
  jq -nc '{type:"user",message:{content:"prompt BODYSENTINEL"}}'
  brow "$ST1" 2026-11-04T10:00:00.000Z t1 "reply BODYSENTINEL"; } > "$MTP/slug/$ST1.jsonl"
mkdir -p "$MTP/slug/$ST1/subagents"
{ jq -nc '{type:"user",message:{content:"subagent prompt BODYSENTINEL"}}'; brow "$ST1" 2026-11-04T10:00:05.000Z t2 "sub BODYSENTINEL"; } > "$MTP/slug/$ST1/subagents/agent-t1.jsonl"
echo '{"agentType":"general-purpose"}' > "$MTP/slug/$ST1/subagents/agent-t1.meta.json"
m1touch "$MTP"
MTS="$M1/t/store"
check "phase-cost: state-has-no-text: the run paused after the row append reached" "reached" "$(m1kill "$MTS" "$MTP" rows:1)"
check "phase-cost: state-has-no-text: the staged journal carries states and emitted maps (2 states, 1 emitted map)" "2/1" \
  "$(n=0; for p in "$MTS/.commit/states"/*.json; do [ ! -f "$p" ] || n=$((n + 1)); done; echo "$n")/$(n=0; for p in "$MTS/.commit/emitted"/*.json; do [ ! -f "$p" ] || n=$((n + 1)); done; echo "$n")"
check "phase-cost: state-has-no-text: no title in the staged v2 states, emitted maps or phase-cost rows" "0" \
  "$({ cat "$MTS/.commit/states"/*.json "$MTS/.commit/emitted"/*.json 2>/dev/null; jq -c 'select(.kind == "phase-cost")' "$MTS/.commit/append.jsonl"; } | grep -c 'TITLESENTINEL' || true)"
check "phase-cost: state-has-no-text: no message text anywhere in the staged journal" "0" "$(grep -rc 'BODYSENTINEL' "$MTS/.commit" | grep -vc ':0$' || true)"
rm -f "$MTS/.lock/pid"; rmdir "$MTS/.lock" 2>/dev/null || true
m1run "$MTS" "$MTP"
check "phase-cost: state-has-no-text: no message text anywhere in the store" "0" "$(grep -rl 'BODYSENTINEL' "$MTS" | wc -l | tr -d ' ')"
check "phase-cost: state-has-no-text: no title in the new v2 states, emitted maps or phase-cost rows" "0" \
  "$({ cat "$MTS/phase-cost-state"/*.json "$MTS/phase-cost-state/emitted"/*.json; jq -c 'select(.kind == "phase-cost")' "$MTS/records.jsonl"; } | grep -c 'TITLESENTINEL' || true)"
check "phase-cost: state-has-no-text: the legacy checkpoint name column and the per-ticket record keep the title" "yes/yes" \
  "$(grep -q 'TITLESENTINEL' "$MTS/build-checkpoint.json" && echo yes || echo no)/$([ "$(jq -c 'select(.ticket != null) | .legs[].name' "$MTS/records.jsonl" | grep -c 'TITLESENTINEL' || true)" -gt 0 ] && echo yes || echo no)"

NR="$M1/nr"; mkdir -p "$NR/bin" "$NR/fixnode"
for t in jq bash cat cp mv mkdir rm rmdir tail head wc tr cut sed grep sort uniq cksum stat xargs basename dirname ls sleep ps ln date mktemp renice ionice sha256sum shasum env uname chmod printf; do
  p="$(command -v "$t" 2>/dev/null || true)"; case "$p" in /*) ln -s "$p" "$NR/bin/$t" ;; esac
done
printf '#!/bin/sh\necho ran >> "%s/node.log"\nexec "%s" "$@"\n' "$NR" "$(command -v node)" > "$NR/fixnode/node"; chmod +x "$NR/fixnode/node"
NRP="$M1/a/projects"
rc=0; HOME="$M1H" TZ=UTC PATH="$NR/bin" RESOLVE_NODE_PROBE_DIRS="$NR/fixnode" "$NR/bin/bash" "$COMPUTE" --projects "$NRP" --ledger "$WL" --store "$NR/store-ok" --budget-seconds 0 >/dev/null 2>"$NR/ok.err" || rc=$?
check "node-resolver-without-path: a PATH without node still builds the rows through the resolver's absolute node" "0/yes/1" \
  "$rc/$([ -s "$NR/node.log" ] && echo yes || echo no)/$(HOME="$M1H" bash "$READ" --store "$NR/store-ok" --phase-cost 2>/dev/null | jq -s '[.[] | select(.calls != 0)] | length')"
rc=0; HOME="$M1H" TZ=UTC PATH="$NR/bin" RESOLVE_NODE_PROBE_DIRS="" "$NR/bin/bash" "$COMPUTE" --projects "$NRP" --ledger "$WL" --store "$NR/store-none" --budget-seconds 0 >/dev/null 2>"$NR/none.err" || rc=$?
check "node-resolver-without-path: no node at all fails closed (rc 1) before the store, its lock or any write" "1/no" "$rc/$([ -e "$NR/store-none" ] && echo yes || echo no)"
check "node-resolver-without-path: the refusal names node" "yes" "$(grep -qi 'node' "$NR/none.err" && echo yes || echo no)"
}

sec_route_call() {
RJSTORE="$ROOT/rj-store"
RJW=66666666-6666-4666-8666-666666666666; RJC=77777777-7777-4777-8777-777777777777
rjrun() { HOME="$RJH" TZ=UTC HIMMELCTL_CACHE_DIR="$RJ/cache" HIMMEL_ROUTE_LEDGER="$RJ/route-ledger.jsonl" HIMMEL_AGENTS_DIR="$RJ/agents" \
  bash "$COMPUTE" --projects "$RJ/projects" --ledger "$LEDGER" "$@"; }
rjrows() { jq -c 'select(.kind == "route-call")' "$RJSTORE/records.jsonl"; }
rjshow() {
  rjrows | jq -r --arg s "$1" --arg t "$2" 'select(.session == $s and .tool_use_id == $t)
    | "\(.call)/\(.ask_source)/\(.route_id)/\(.rule // "-")/\(.asked_model // "-")/\(.asked_effort // "-")/\(.effective_model)/\(.effective_effort)/\(.drift)"'
}
rjrun --store "$RJSTORE" >/dev/null 2>&1 || true
check "route-call: one row per session and per helper call (7)" "7" "$(rjrows | wc -l | tr -d ' ')"
check "route-call: a helper with no ask, no pin and no join is unknown, never unasked or no drift" \
  "helper/none/none/-/-/-/unknown/unknown/unknown" "$(rjshow "$RJW" toolu_rj4)"
check "route-call: a launch whose route id the ledger knows is asked what the ledger says, not what the launch line says" \
  "session/ledger/aaaaaaaaaaaa/F-J1/claude-opus-5-5/high/claude-opus-5-5/high/none" "$(rjshow 88888888-8888-4888-8888-888888888888 '')"
check "route-call: a session with no launch route is unasked, never no drift" "session/none/none/-/-/-/claude-opus-5-5/high/unasked" "$(rjshow "$RJW" '')"
check "route-call: a helper with no ledger row and no pinned call shows its agent definition's pin against what ran (both drift)" \
  "helper/pin/none/-/sonnet/medium/claude-opus-5-5/high/both" "$(rjshow "$RJW" toolu_rj1)"
check "route-call: a helper joined by agentId and meta toolUseId takes the ledger ask row (route id, rule, asked), no drift" \
  "helper/ledger/aaaaaaaaaaaa/F-J1/claude-opus-5-5/high/claude-opus-5-5/high/none" "$(rjshow "$RJW" toolu_rj2)"
check "route-call: a helper with no meta file is unknown, never no drift, and a refusal row gives it no route" \
  "helper/call/none/-/opus/high/unknown/unknown/unknown" "$(rjshow "$RJW" toolu_rj3)"
check "route-call: a console's launch record gives route id and asked effort; the effort that ran differs" \
  "session/launch/bbbbbbbbbbbb/-/opus/xhigh/claude-opus-5-5/high/effort" "$(rjshow "$RJC" '')"
check "route-call: the agent type is kept on a helper row" "brief-drafter" "$(rjrows | jq -r 'select(.tool_use_id == "toolu_rj1") | .agent_type')"
check "route-call: no prompt text in the store" "0" "$(grep -c 'RJPROMPTSENTINEL' "$RJSTORE/records.jsonl" || true)"
rj_h="$(cksum < "$RJSTORE/records.jsonl")"
rj_rc=0; rjrun --store "$RJSTORE" >/dev/null 2>&1 || rj_rc=$?
check "route-call: a second run succeeds" "0" "$rj_rc"
check "route-call: a second run adds nothing (store byte-identical)" "$rj_h" "$(cksum < "$RJSTORE/records.jsonl")"
check "route-call: --print shows the rows and writes no store" "7/no" \
  "$(rjrun --print 2>/dev/null | jq -c 'select(.kind == "route-call")' | wc -l | tr -d ' ')/$([ -e "$RJH/.himmel" ] && echo yes || echo no)"
check "route-call: usage-read still returns only ticket records" "0" "$(bash "$READ" --store "$RJSTORE" | jq -s '[.[] | select(.kind == "route-call")] | length')"

RM="$M1/rm"; mkdir -p "$RM/projects/slug" "$RM/cache/launch-logs" "$RM/agents"
RMA=aaaaaaaa-7777-4777-8777-00000000000a; RMB=aaaaaaaa-7777-4777-8777-00000000000b; RMC=aaaaaaaa-7777-4777-8777-00000000000c
{ brow "$RMA" 2026-11-04T23:50:00.000Z ma1 "first"; brow "$RMA" 2026-11-05T00:10:00.000Z ma2 "after midnight"; } > "$RM/projects/slug/$RMA.jsonl"
{ brow "$RMB" 2026-11-04T23:55:00.000Z mb1 "first"; brow "$RMB" 2026-11-05T00:20:00.000Z mb2 "after midnight"; } > "$RM/projects/slug/$RMB.jsonl"
{ brow "$RMC" 2026-11-04T23:57:00.000Z mc1 "first"; brow "$RMC" 2026-11-05T00:30:00.000Z mc2 "after midnight"; } | sed 's/"timestamp":"/"timestamp": "/' > "$RM/projects/slug/$RMC.jsonl"
echo "headed-arm-worker: profile=chief lane=native model=opus role=chief session=rm-a session_id=$RMA launched=2026-11-03T23:49:00Z route_id=none" > "$RM/cache/launch-logs/rm-a.log"
HOME="$RJH" TZ=UTC HIMMELCTL_CACHE_DIR="$RM/cache" HIMMEL_ROUTE_LEDGER="$RM/none.jsonl" HIMMEL_AGENTS_DIR="$RM/agents" \
  bash "$COMPUTE" --projects "$RM/projects" --ledger "$LEDGER" --store "$RM/store" >/dev/null 2>&1 || true
rmday() { jq -r --arg s "$1" 'select(.kind == "route-call" and .session == $s and .call == "session") | .day' "$RM/store/records.jsonl"; }
check "route-call: a session that crosses midnight is dated by its launch record's day, not its first or last turn" "2026-11-03" "$(rmday "$RMA")"
check "route-call: a session with no launch record is dated by its first turn, not its last" "2026-11-04" "$(rmday "$RMB")"
check "route-call: a session whose first turn cannot be read is dated by its last turn" "2026-11-05" "$(rmday "$RMC")"

RO="$M1/ro"; mkdir -p "$RO/projects/slug" "$RO/cache/launch-logs" "$RO/agents"
ROS=aaaaaaaa-8888-4888-8888-00000000000a; ROD="$RO/projects/slug/$ROS"; mkdir -p "$ROD/subagents"
{ jq -nc --arg s "$ROS" '{type:"assistant",sessionId:$s,timestamp:"2026-11-04T10:00:00.000Z",requestId:"req_ro",message:{id:"msg_ro",model:"claude-opus-5-5",
    content:[range(1;7) | {type:"tool_use",id:("toolu_ro"+tostring),name:"Agent",input:{subagent_type:"judge",description:"d"}}],usage:{input_tokens:1,output_tokens:1}}}'
  for n in 1 2 3 4 6; do jq -nc --arg s "$ROS" --arg n "$n" '{type:"user",sessionId:$s,timestamp:"2026-11-04T10:00:20.000Z",message:{content:[{type:"tool_result",tool_use_id:("toolu_ro"+$n),content:"done"}]},toolUseResult:{agentId:("r"+$n),status:"completed"}}'; done
} > "$RO/projects/slug/$ROS.jsonl"
for n in 1 2 3 4 6; do echo '{"agentType":"judge","toolUseId":"toolu_ro'"$n"'"}' > "$ROD/subagents/agent-r$n.meta.json"; done
{ arow "$ROS" 2026-11-04T10:00:05.000Z ro1a claude-haiku-5-5 99000 1 0 0 0; arow "$ROS" 2026-11-04T10:00:06.000Z ro1b claude-haiku-5-5 1000 1 50000 0 51000; } > "$ROD/subagents/agent-r1.jsonl"
arow "$ROS" 2026-11-04T10:00:05.000Z ro2a claude-haiku-5-5 50000 1 50000 0 0 > "$ROD/subagents/agent-r2.jsonl"
arow "$ROS" 2026-11-04T10:00:05.000Z ro3a claude-haiku-5-5 0 1 0 0 0 > "$ROD/subagents/agent-r3.jsonl"
: > "$ROD/subagents/agent-r4.jsonl"
{ arow "$ROS" 2026-11-04T10:00:05.000Z ro6a claude-haiku-5-5 1000 1 0 0 0; arow "$ROS" 2026-11-04T10:00:06.000Z ro6a claude-haiku-5-5 101000 9 0 0 0; arow "$ROS" 2026-11-04T10:00:07.000Z ro6b claude-haiku-5-5 10 1 0 0 0; } > "$ROD/subagents/agent-r6.jsonl"
ro_rc=0
HOME="$RJH" TZ=UTC HIMMELCTL_CACHE_DIR="$RO/cache" HIMMEL_ROUTE_LEDGER="$RO/none.jsonl" HIMMEL_AGENTS_DIR="$RO/agents" \
  bash "$COMPUTE" --projects "$RO/projects" --ledger "$LEDGER" --store "$RO/store" >/dev/null 2>&1 || ro_rc=$?
check "route-call: the helper-calls compute run exits 0" "0" "$ro_rc"
rocalls() { jq -r --arg t "$1" 'select(.kind == "route-call" and .tool_use_id == $t) | "\(if has("calls") then .calls else "absent" end)/\(if has("calls_over_100k") then .calls_over_100k else "absent" end)"' "$RO/store/records.jsonl"; }
check "route-call: a helper with a 99,000 and a 101,000 prompt turn has 2 calls, 1 over 100k" "2/1" "$(rocalls toolu_ro1)"
check "route-call: exactly 100,000 prompt tokens is not over 100k" "1/0" "$(rocalls toolu_ro2)"
check "route-call: a helper turn with a tiny prompt counts as a call, not over" "1/0" "$(rocalls toolu_ro3)"
check "route-call: a helper with an empty transcript has neither field" "absent/absent" "$(rocalls toolu_ro4)"
check "route-call: a helper whose transcript is missing has neither field" "absent/absent" "$(rocalls toolu_ro5)"
check "route-call: a message id repeated in a transcript counts once, from its last row" "2/1" "$(rocalls toolu_ro6)"
check "route-call: the session row has neither field" "absent/absent" "$(jq -r 'select(.kind == "route-call" and .call == "session") | "\(if has("calls") then .calls else "absent" end)/\(if has("calls_over_100k") then .calls_over_100k else "absent" end)"' "$RO/store/records.jsonl")"

check "pin drift: a helper whose agent pin is sonnet and that was asked and ran opus has drift both and pin_drift over, the existing drift kept" \
  "both/sonnet/over" "$(rjrows | jq -r 'select(.tool_use_id == "toolu_rj1") | "\(.drift)/\(.pin_tier)/\(.pin_drift)"')"
check "pin drift: a helper with no agent definition has no pin_tier and a null pin_drift, never none" "none/null/null" \
  "$(rjrows | jq -r 'select(.tool_use_id == "toolu_rj2") | "\(.drift)/\(.pin_tier // "null")/\(.pin_drift)"')"
check "pin drift: a session row carries a null pin_drift" "null" "$(rjrows | jq -r 'select(.tool_use_id == "" and .session == "'"$RJW"'") | .pin_drift')"

PD="$M1/pd"; mkdir -p "$PD/projects/slug" "$PD/cache/launch-logs" "$PD/agents"
PDS=aaaaaaaa-9999-4999-8999-00000000000a; PDD="$PD/projects/slug/$PDS"; mkdir -p "$PDD/subagents"
printf -- '---\nname: brief-drafter\nmodel: sonnet\n---\n' > "$PD/agents/brief-drafter.md"
printf -- '---\nname: judge\nmodel: opus\n---\n' > "$PD/agents/judge.md"
printf -- '---\nname: inheritor\nmodel: inherit\n---\n' > "$PD/agents/inheritor.md"
{ jq -nc --arg s "$PDS" '{type:"assistant",sessionId:$s,timestamp:"2026-11-04T10:00:00.000Z",requestId:"req_pd",message:{id:"msg_pd",model:"claude-opus-5-5",
    content:[ {type:"tool_use",id:"toolu_pd1",name:"Agent",input:{subagent_type:"brief-drafter",model:"opus"}},
              {type:"tool_use",id:"toolu_pd2",name:"Agent",input:{subagent_type:"brief-drafter",model:"sonnet"}},
              {type:"tool_use",id:"toolu_pd3",name:"Agent",input:{subagent_type:"judge",model:"sonnet"}},
              {type:"tool_use",id:"toolu_pd4",name:"Agent",input:{subagent_type:"inheritor",model:"opus"}} ],usage:{input_tokens:1,output_tokens:1}}}'
  for n in 1 2 3 4; do jq -nc --arg s "$PDS" --arg n "$n" '{type:"user",sessionId:$s,timestamp:"2026-11-04T10:00:20.000Z",message:{content:[{type:"tool_result",tool_use_id:("toolu_pd"+$n),content:"done"}]},toolUseResult:{agentId:("p"+$n),status:"completed"}}'; done
} > "$PD/projects/slug/$PDS.jsonl"
n=0
for spec in brief-drafter:claude-opus-5-5 brief-drafter:claude-sonnet-5-5 judge:claude-sonnet-5-5 inheritor:claude-opus-5-5; do
  n=$((n + 1))
  echo '{"agentType":"'"${spec%%:*}"'","toolUseId":"toolu_pd'"$n"'"}' > "$PDD/subagents/agent-p$n.meta.json"
  arow "$PDS" 2026-11-04T10:00:05.000Z "pd$n" "${spec##*:}" 1 1 0 0 0 > "$PDD/subagents/agent-p$n.jsonl"
done
HOME="$RJH" TZ=UTC HIMMELCTL_CACHE_DIR="$PD/cache" HIMMEL_ROUTE_LEDGER="$PD/none.jsonl" HIMMEL_AGENTS_DIR="$PD/agents" \
  bash "$COMPUTE" --projects "$PD/projects" --ledger "$LEDGER" --store "$PD/store" >/dev/null 2>&1 || true
pdshow() { jq -r --arg t "$1" 'select(.kind == "route-call" and .tool_use_id == $t) | "\(.drift)/\(.pin_tier // "null")/\(.pin_drift)"' "$PD/store/records.jsonl"; }
check "pin drift: asked opus and ran opus on a sonnet pin is drift none and pin_drift over (the two differ)" "none/sonnet/over" "$(pdshow toolu_pd1)"
check "pin drift: asked sonnet and ran sonnet on a sonnet pin is drift none and pin_drift none (neither set)" "none/sonnet/none" "$(pdshow toolu_pd2)"
check "pin drift: an opus pin that ran sonnet is pin_drift under" "none/opus/under" "$(pdshow toolu_pd3)"
check "pin drift: a pin of inherit has no tier, so pin_drift is null and drift stays what was asked against what ran" "none/null/null" "$(pdshow toolu_pd4)"

CH="$M1/ch"; mkdir -p "$CH"
rjrun --store "$CH/one" --max-units-per-commit 1 >/dev/null 2>"$CH.one.err" || true
rjrun --store "$CH/all" --max-units-per-commit 0 >/dev/null 2>"$CH.all.err" || true
check "chunking: --max-units-per-commit 1 plans one window per unit (3), 0 plans one per day (1)" "3/1" \
  "$(sed -n 's/^usage-compute: \([0-9]*\) window(s) to build$/\1/p' "$CH.one.err")/$(sed -n 's/^usage-compute: \([0-9]*\) window(s) to build$/\1/p' "$CH.all.err")"
check "chunking: the chunked run stores the same rows as the one-window run, and stores some" "$(sort "$CH/all/records.jsonl" | cksum)/yes" \
  "$(sort "$CH/one/records.jsonl" | cksum)/$([ "$(wc -l < "$CH/one/records.jsonl" | tr -d ' ')" -gt 0 ] && echo yes || echo no)"
check "chunking: --max-units-per-commit rejects a non-number" "1" "$(rjrun --store "$CH/bad" --max-units-per-commit x >/dev/null 2>&1; echo $?)"

LK="$M1/lk"; mkdir -p "$LK/bad"; echo 'not json' > "$LK/bad/build-checkpoint.json"
lk_rc=0; rjrun --store "$LK/bad" >/dev/null 2>&1 || lk_rc=$?
check "lock: a run that dies after taking the lock (unreadable checkpoint) exits non-zero and leaves no lock" "yes/no" \
  "$([ "$lk_rc" -ne 0 ] && echo yes || echo no)/$([ -d "$LK/bad/.lock" ] && echo yes || echo no)"
rjrun --store "$LK/rd" >/dev/null 2>&1 || true
chmod 000 "$LK/rd/records.jsonl"
lk_rc=0; rjrun --store "$LK/rd" >/dev/null 2>&1 || lk_rc=$?
chmod 600 "$LK/rd/records.jsonl"
check "store read: a records.jsonl that cannot be read stops the run (non-zero), never an empty index that appends duplicates" "yes" \
  "$([ "$lk_rc" -ne 0 ] || [ "$(id -u)" = 0 ] && echo yes || echo no)"
check "lock: a clean run leaves no lock" "0/no" "$(rjrun --store "$LK/ok" >/dev/null 2>&1; echo $?)/$([ -d "$LK/ok/.lock" ] && echo yes || echo no)"
}

sec_phase_classes() {
M1="$ROOT/m1-read"; M1H="$ROOT/m1-read-home"; mkdir -p "$M1" "$M1H"
UR="$M1/u"; mkdir -p "$UR/projects/slug"
UA=aaaaaaaa-6666-4666-8666-00000000000a; UB=aaaaaaaa-6666-4666-8666-00000000000b
{ echo '{"type":"custom-title","customTitle":"ACME-9931-N1-ok"}'; arow "$UA" 2026-11-04T10:00:00.000Z a1 "$OP" 10 1 100 0 0; } > "$UR/projects/slug/$UA.jsonl"
{ echo '{"type":"custom-title","customTitle":"ACME-9932-N2-cut"}'
  printf '%s\n' '{"type":"assistant","sessionId":"x","timesta'
  arow "$UB" 2026-11-04T10:00:01.000Z b1 "$OP" 10 1 100 0 0; } > "$UR/projects/slug/$UB.jsonl"
m1touch "$UR/projects"
rc=0; m1run "$UR/store" "$UR/projects" || rc=$?
check "unreadable-transcript: a run with one half-written transcript exits 0" "0" "$rc"
check "unreadable-transcript: both sessions keep their phase-cost row (the node pass skips only the bad line)" "$UA,$UB" \
  "$(m1rows "$UR/store" | jq -rs '[.[] | select(.calls == 1) | .session] | sort | join(",")')"
check "unreadable-transcript: the readable session's ticket record is stored with its turn" "1/1" \
  "$(jq -s '[.[] | select((.ticket // "") | endswith("-9931"))] | length' "$UR/store/records.jsonl")/$(jq -r 'select((.ticket // "") | endswith("-9931")) | .legs[0].turns' "$UR/store/records.jsonl")"
check "unreadable-transcript: the unreadable session has no ticket record (its totals are not guessed)" "0" \
  "$(jq -s '[.[] | select((.ticket // "") | endswith("-9932"))] | length' "$UR/store/records.jsonl")"
check "unreadable-transcript: the run reports the session" "yes" "$(grep -q '1 session(s) with an unreadable transcript' "$M1/err" && echo yes || echo no)"
check "unreadable-transcript: the checkpoint names the unit" "1/$UB" "$(jq -r '"\(.unreadable_files)/\(.unreadable | join(","))"' "$UR/store/build-checkpoint.json")"
ur_h="$(cksum < "$UR/store/records.jsonl")"
rc=0; m1run "$UR/store" "$UR/projects" || rc=$?
check "unreadable-transcript: a rerun exits 0 and appends nothing" "0/$ur_h" "$rc/$(cksum < "$UR/store/records.jsonl")"
{ echo '{"type":"custom-title","customTitle":"ACME-9932-N2-cut"}'; arow "$UB" 2026-11-04T10:00:01.000Z b1 "$OP" 10 1 100 0 0; } > "$UR/projects/slug/$UB.jsonl"
m1touch "$UR/projects"
m1run "$UR/store" "$UR/projects"
check "unreadable-transcript: once the transcript is whole it is counted and the checkpoint clears" "0/1" \
  "$(jq -r '.unreadable_files' "$UR/store/build-checkpoint.json")/$(jq -s '[.[] | select((.ticket // "") | endswith("-9932"))] | length' "$UR/store/records.jsonl")"

US="$M1/us"; mkdir -p "$US/projects/slug"
UC=aaaaaaaa-6666-4666-8666-00000000000c; UD=aaaaaaaa-6666-4666-8666-00000000000d; UE=aaaaaaaa-6666-4666-8666-00000000000e
{ echo '{"type":"custom-title","customTitle":"ACME-9933-N3-sub"}'; arow "$UC" 2026-11-04T10:00:00.000Z c1 "$OP" 10 1 100 0 0; } > "$US/projects/slug/$UC.jsonl"
mkdir -p "$US/projects/slug/$UC/subagents"
{ printf '%s\n' '{"type":"assistant","sessionId":"x","timesta'; arow "$UC" 2026-11-04T10:00:02.000Z c2 "$OP" 10 1 100 0 0; } > "$US/projects/slug/$UC/subagents/agent-cut.jsonl"
echo '{"agentType":"general-purpose"}' > "$US/projects/slug/$UC/subagents/agent-cut.meta.json"
m1touch "$US/projects"
rc=0; m1run "$US/store" "$US/projects" || rc=$?
check "unreadable-subagent: a run whose only bad file is a truncated subagent transcript exits 0" "0" "$rc"
check "unreadable-subagent: the checkpoint names the session; its ticket counts the top-level turn and no subagent turn" "1/$UC/1/0" \
  "$(jq -r '"\(.unreadable_files)/\(.unreadable | join(","))"' "$US/store/build-checkpoint.json")/$(jq -r 'select((.ticket // "") | endswith("-9933")) | "\(.legs[0].turns)/\(.legs[0].sub_turns)"' "$US/store/records.jsonl")"
{ echo '{"type":"custom-title","customTitle":"ACME-9934-N4-both"}'; printf '%s\n' '{"type":"assistant","sessionId":"x","timesta'; arow "$UD" 2026-11-04T10:00:01.000Z d1 "$OP" 10 1 100 0 0; } > "$US/projects/slug/$UD.jsonl"
{ echo '{"type":"custom-title","customTitle":"ACME-9935-N5-ok"}'; arow "$UE" 2026-11-04T10:00:03.000Z e1 "$OP" 10 1 100 0 0; } > "$US/projects/slug/$UE.jsonl"
m1touch "$US/projects"
rc=0; m1run "$US/store-mixed" "$US/projects" || rc=$?
check "unreadable-subagent: one window with a bad top-level and a bad subagent transcript lists both sessions and not the good one" "0/2/$UC,$UD" \
  "$rc/$(jq -r '.unreadable_files' "$US/store-mixed/build-checkpoint.json")/$(jq -r '.unreadable | join(",")' "$US/store-mixed/build-checkpoint.json")"

CL="$M1/cl"; mkdir -p "$CL/projects/slug"
m1cls() { m1rows "$1" | jq -rs --arg s "$2" '[.[] | select(.session == $s) | "\(.class)/\(.phase)/\(.mark)/\(.calls)"] | sort | join(",")'; }
CW=aaaaaaaa-7777-4777-8777-000000000001; CC1=aaaaaaaa-7777-4777-8777-000000000002; CC2=aaaaaaaa-7777-4777-8777-000000000003
CAI=aaaaaaaa-7777-4777-8777-000000000004; CAC=aaaaaaaa-7777-4777-8777-000000000005; CPR=aaaaaaaa-7777-4777-8777-000000000006
CPH=aaaaaaaa-7777-4777-8777-000000000007; CSY=aaaaaaaa-7777-4777-8777-000000000008; CUN=aaaaaaaa-7777-4777-8777-000000000009
CNO=aaaaaaaa-7777-4777-8777-00000000000a
{ echo '{"type":"custom-title","customTitle":"ACME-9941-N1-cw"}'; arow "$CW" 2026-11-04T10:00:00.000Z w1 "$OP" 10 1 100 0 0; } > "$CL/projects/slug/$CW.jsonl"
mkdir -p "$CL/projects/slug/$CW/subagents"
for a in jr:judge-ro jd:judge gp:general-purpose; do
  arow "$CW" 2026-11-04T10:00:05.000Z "s-${a%%:*}" "$OP" 10 1 100 0 0 > "$CL/projects/slug/$CW/subagents/agent-${a%%:*}.jsonl"
  echo "{\"agentType\":\"${a##*:}\"}" > "$CL/projects/slug/$CW/subagents/agent-${a%%:*}.meta.json"
done
{ echo '{"type":"custom-title","customTitle":"ACME-9942-N2-cc1"}'
  arow "$CC1" 2026-11-04T10:00:00.000Z k1 "$OP" 10 1 100 0 0 Read '{"file_path":"/x"}'
  echo '{"type":"system","subtype":"compact_boundary"}'
  arow "$CC1" 2026-11-04T10:00:05.000Z k2 "$OP" 10 1 100 0 0; } > "$CL/projects/slug/$CC1.jsonl"
{ echo '{"type":"custom-title","customTitle":"ACME-9943-N3-cc2"}'
  arow "$CC2" 2026-11-04T10:00:00.000Z k3 "$OP" 10 1 100 0 0 Read '{"file_path":"/x"}'
  echo '{"type":"user","isCompactSummary":true,"message":{"content":"x"}}'
  arow "$CC2" 2026-11-04T10:00:05.000Z k4 "$OP" 10 1 100 0 0; } > "$CL/projects/slug/$CC2.jsonl"
{ echo '{"type":"ai-title","aiTitle":"ACME-9944-N4-ai"}'; arow "$CAI" 2026-11-04T10:00:00.000Z i1 "$OP" 10 1 100 0 0; } > "$CL/projects/slug/$CAI.jsonl"
{ echo '{"type":"ai-title","aiTitle":"ACME-9945-N5-ai"}'; echo '{"type":"custom-title","customTitle":"HIMMEL-nextleg-chief"}'
  arow "$CAC" 2026-11-04T10:00:00.000Z i2 "$OP" 10 1 100 0 0; } > "$CL/projects/slug/$CAC.jsonl"
{ echo '{"type":"custom-title","customTitle":"ACME-9946-N6-pr"}'; arow "$CPR" 2026-11-04T10:00:00.000Z i3 "$OP" 10 1 100 0 0; } > "$CL/projects/slug/$CPR.jsonl"
{ echo '{"type":"custom-title","customTitle":"ACME-9947-N7-ph"}'
  n=0
  while IFS=$'\t' read -r tn ti; do
    n=$((n + 1)); arow "$CPH" "2026-11-04T10:00:$(printf '%02d' "$n").000Z" "p$n" "$OP" 10 "$n" 100 0 0 "$tn" "$ti" | jq -c --arg id "toolu_ph$n" '.message.content[0].id = $id'
  done <<'PH'
Bash	{"command":"gh pr checks 12"}
Bash	{"command":"jira create --type Task"}
Bash	{"command":"jira get X-1"}
Bash	{"command":"bash scripts/quiet-run.sh suite -- bash t.sh"}
SendMessage	{"to":"x"}
Bash	{"command":"qmd query x"}
Bash	{"command":"bash scripts/vm/up.sh"}
Skill	{"skill":"himmel-ops:pr-check"}
Skill	{"skill":"loop"}
ToolSearch	{"query":"x"}
Agent	{"prompt":"x"}
Bash	{"command":"git push"}
Bash	{"command":"ls"}
PH
  arow "$CPH" 2026-11-04T10:00:30.000Z p99 "$OP" 10 14 100 0 0; } > "$CL/projects/slug/$CPH.jsonl"
{ echo '{"type":"custom-title","customTitle":"ACME-9948-N8-sy"}'
  arow "$CSY" 2026-11-04T10:00:00.000Z y1 "$OP" 10 1 100 0 0
  arow "$CSY" 2026-11-04T10:00:01.000Z y2 '<synthetic>' 0 0 0 0 0
  arow "$CSY" 2026-11-04T10:00:02.000Z y3 '<synthetic>' 0 7 0 0 0; } > "$CL/projects/slug/$CSY.jsonl"
{ echo '{"type":"custom-title","customTitle":"ACME-9949-N9-un"}'; arow "$CUN" 2026-11-04T10:00:00.000Z u1 claude-opus-4-1 10 1 100 0 0; } > "$CL/projects/slug/$CUN.jsonl"
{ arow "$CNO" 2026-11-04T10:00:00.000Z n1 "$OP" 10 1 100 0 0; } > "$CL/projects/slug/$CNO.jsonl"
m1touch "$CL/projects"
tree_fp() { python3 -I -c 'import os, stat, sys
r = os.lstat(sys.argv[1])
print(sys.argv[1], stat.S_IFMT(r.st_mode), r.st_size, r.st_mtime_ns)
for d, ds, fs in os.walk(sys.argv[1]):
    for n in ds + fs:
        p = os.path.join(d, n)
        s = os.lstat(p)
        print(p, stat.S_IFMT(s.st_mode), s.st_size, s.st_mtime_ns)' "$1" | sort | cksum; }
cl_before="$(tree_fp "$CL/projects")"
rc=0; m1run "$CL/store" "$CL/projects" || rc=$?
check "classes: the run on the input root exits 0" "0" "$rc"
check "input root: nothing under the input root was created, changed or removed" "$cl_before" "$(tree_fp "$CL/projects")"
check "input root: the rows and the states the run wrote are in the store" "yes" \
  "$([ -s "$CL/store/records.jsonl" ] && [ -d "$CL/store/phase-cost-state" ] && echo yes || echo no)"
check "classes: a judge-ro subagent is the judge phase, counted" "judge/judge/counted/1" "$(m1cls "$CL/store" agent-jr)"
check "classes: a judge subagent is the judge phase, counted" "judge/judge/counted/1" "$(m1cls "$CL/store" agent-jd)"
check "classes: a general-purpose subagent of a worker is not a judge" "subagent/agent/counted/1" "$(m1cls "$CL/store" agent-gp)"
check "compaction: the call after a compact boundary is in the compaction phase" "unknown/boot/derived/1,unknown/compaction/derived/1" "$(m1cls "$CL/store" "$CC1")"
check "compaction: the call after a compact summary is in the compaction phase" "unknown/boot/derived/1,unknown/compaction/derived/1" "$(m1cls "$CL/store" "$CC2")"
check "ai-title: a worker title alone leaves the role unknown" "unknown/boot/derived/1" "$(m1cls "$CL/store" "$CAI")"
check "ai-title: neither title supplies a missing start" "unknown/boot/derived/1" "$(m1cls "$CL/store" "$CAC")"
check "ai-title: a session with no title at all is unknown" "unknown/boot/derived/1" "$(m1cls "$CL/store" "$CNO")"
check "phase words: each tool's phase word is taken by the next call (phase:index of that call, 14 calls)" \
  "agent:12,boot:1,build:14,ci:2,comms:6,retrieval:7,review:9,ship:13,skill:10,tests:5,ticket-filing:3,ticket-read:4,tool-load:11,vm:8" \
  "$(m1rows "$CL/store" | jq -rs --arg s "$CPH" '[.[] | select(.session == $s and .calls == 1) | "\(.phase):\(.out)"] | sort | join(",")')"
check "synthetic filter: a zero and a nonzero synthetic message are no call (one call, one row)" "unknown/boot/derived/1" "$(m1cls "$CL/store" "$CSY")"
check "synthetic filter: the model that ran is the last real model, never <synthetic>" "claude-opus-5-5" \
  "$(jq -r --arg s "$CSY" 'select(.kind == "route-call" and .session == $s and .call == "session") | .effective_model' "$CL/store/records.jsonl")"
check "unpriced: a model with no price row is marked unpriced with usd null, never another model's rate" "unpriced/null" \
  "$(m1rows "$CL/store" | jq -rs --arg s "$CUN" '.[] | select(.session == $s) | "\(.mark)/\(.usd)"')"
}

sec_archive() {
RJH="$ROOT/archive-home"; mkdir -p "$RJH"
CLI="$HERE/../observability/compact-ledgers.mjs"
ROOT="$(cd "$ROOT" && pwd -P)" || exit 1
AR="$ROOT/archive"; mkdir -p "$AR/home"
ARREG="$AR/registry.json"
jq '{ledgers: [.ledgers[] | select(.id == "usage-records") | .rotation_active = true | .rotation = "key-latest-plus-window-zst"]}' "$HERE/../observability/ledgers.json" > "$ARREG"
NOW=2027-01-01T00:00:00Z
arcompact() { HOME="$AR/home" HIMMEL_TMP_ROOT="$ROOT" HIMMEL_USAGE_STORE="$1" node "$CLI" --registry "$ARREG" --id usage-records --apply --now "$NOW"; }
arread() { HIMMEL_LEDGER_REGISTRY="$ARREG" bash "$READ" --store "$1" "${@:2}"; }
arcompute() { HOME="$RJH" TZ=UTC HIMMELCTL_CACHE_DIR="$RJ/cache" HIMMEL_ROUTE_LEDGER="$RJ/route-ledger.jsonl" HIMMEL_AGENTS_DIR="$RJ/agents" \
  HIMMEL_LEDGER_REGISTRY="$ARREG" bash "$COMPUTE" --projects "$RJ/projects" --ledger "$LEDGER" --store "$1"; }
arwr() {
  local t="$1" d="$2" c="$3"
  printf '{"v":1,"ticket":"%s","day":"%s","digest":"d%s%s","totals":{"console":{"input":%s},"leg":{"input":%s},"judge":{}}}\n' "$t" "$d" "$t" "$c" "$c" "$c"
}
AS="$AR/store"; mkdir -p "$AS"
ar_rc=0; arcompute "$AS" >/dev/null 2>&1 || ar_rc=$?
check "archive: the fixture usage-compute fills the store" "0" "$ar_rc"
{
  arwr ACME-OLD 2026-01-01 1; arwr ACME-OLD 2026-02-01 2; arwr ACME-OLD 2026-03-01 3; arwr ACME-TWO 2026-02-02 7
  printf '{"v":1,"kind":"phase-cost","day":"2026-01-02","session":"s-old","phase":"build","calls":1}\n'
  printf '{"v":1,"kind":"phase-cost","day":"2026-01-02","session":"s-old","phase":"build","calls":2}\n'
} >> "$AS/records.jsonl"
cp -R "$AS" "$AR/pristine"
bread() { bash "$READ" --store "$AR/pristine" "$@" 2>&1; }
ROLL="$AR/rollup.py"
printf 'import importlib.util, json, sys, pathlib\nspec = importlib.util.spec_from_file_location("wr", sys.argv[1])\nwr = importlib.util.module_from_spec(spec)\nspec.loader.exec_module(wr)\nrecs = wr.load_usage(pathlib.Path(sys.argv[2]) / "records.jsonl")\ncols, why = wr.usage_cols(["ACME-OLD", "ACME-TWO"], recs)\nprint(json.dumps([cols, why, sorted(recs)], sort_keys=True))\n' > "$ROLL"
python3 "$ROLL" "$HERE/../eval/weekly-rollup.py" "$AR/pristine" > "$AR/before.rollup"
ar_hot_before="$(wc -l < "$AS/records.jsonl" | tr -d ' ')"
ar_rc=0; arcompact "$AS" >"$AR/compact.out" 2>"$AR/compact.err" || ar_rc=$?
check "archive: compaction of the usage store with a rotating registry succeeds" "0" "$ar_rc"
check "archive: compaction moved rows out of the hot file but kept the latest per ticket" "yes/2" \
  "$([ "$(wc -l < "$AS/records.jsonl" | tr -d ' ')" -lt "$ar_hot_before" ] && echo yes || echo no)/$(jq -c 'select(.ticket == "ACME-OLD" or .ticket == "ACME-TWO")' "$AS/records.jsonl" | wc -l | tr -d ' ')"
check "archive: the latest route-call per (session, tool_use_id) stays hot regardless of age" "7" "$(jq -c 'select(.kind == "route-call")' "$AS/records.jsonl" | wc -l | tr -d ' ')"
check "archive: the latest phase-cost per (day, session, phase) older than 30 days stays hot while its superseded version moves to the archive" "2/2" \
  "$(jq -r 'select(.session == "s-old") | .calls' "$AS/records.jsonl" | tr "\n" "/" | sed "s/\/$//")/$(arread "$AS" --phase-cost --all | jq -s '[.[] | select(.session == "s-old")] | length')"
check "archive: usage-read --all returns the same JSONL after compaction" "$(bread --all)" "$(arread "$AS" --all 2>&1)"
check "archive: usage-read --ticket returns the same JSONL after compaction" "$(bread --ticket ACME-OLD)" "$(arread "$AS" --ticket ACME-OLD 2>&1)"
check "archive: usage-read --phase-cost returns the same JSONL after compaction" "$(bread --phase-cost)" "$(arread "$AS" --phase-cost 2>&1)"
check "archive: usage-read --phase-cost --all returns the same JSONL after compaction" "$(bread --phase-cost --all)" "$(arread "$AS" --phase-cost --all 2>&1)"
check "archive: usage-read --phase-cost --day returns the same JSONL after compaction" "$(bread --phase-cost --day 2026-01-02)" "$(arread "$AS" --phase-cost --day 2026-01-02 2>&1)"
check "archive: usage-read (latest per ticket) returns the same JSONL after compaction" "$(bread)" "$(arread "$AS" 2>&1)"
check "archive: weekly-rollup usage columns are identical after compaction" "$(cat "$AR/before.rollup")" \
  "$(HIMMEL_LEDGER_REGISTRY="$ARREG" python3 "$ROLL" "$HERE/../eval/weekly-rollup.py" "$AS" 2>&1)"
jq '.ledgers[0] |= (.rotation = "none" | .rotation_active = false)' "$ARREG" > "$AR/disabled.json"
ar_rc=0; HIMMEL_LEDGER_REGISTRY="$AR/disabled.json" bash "$READ" --store "$AS" --all >/dev/null 2>&1 || ar_rc=$?
check "archive: a reader whose registry does not rotate this ledger refuses rather than return the hot rows alone" "yes" "$([ "$ar_rc" -ne 0 ] && echo yes || echo no)"

ar_hot="$(cksum < "$AS/records.jsonl")"; ar_all="$(arread "$AS" --all 2>&1 | cksum)"
rm -f "$AS/build-checkpoint.json"
ar_rc=0; arcompute "$AS" >"$AR/rerun.out" 2>"$AR/rerun.err" || ar_rc=$?
check "archive: usage-compute reruns on a compacted store" "0" "$ar_rc"
check "archive: a >30d route-call and a >30d ticket digest with their sources still on disk append zero rows after compaction" "$ar_hot" "$(cksum < "$AS/records.jsonl")"
check "archive: the logical stream is unchanged by that rerun" "$ar_all" "$(arread "$AS" --all 2>&1 | cksum)"

ar_hold="$(cksum < "$AS/records.jsonl")"; mkdir "$AS/.lock"
ar_rc=0; arcompact "$AS" >/dev/null 2>"$AR/busy.err" || ar_rc=$?
rmdir "$AS/.lock"
check "archive: a compaction against a locked store refuses with the rows untouched" "yes/$ar_hold" "$([ "$ar_rc" -ne 0 ] && echo yes || echo no)/$(cksum < "$AS/records.jsonl")"

AP="$AR/pending"; mkdir -p "$AP"
ap_rc=0; arcompute "$AP" >/dev/null 2>&1 || ap_rc=$?
check "archive: the pending-commit fixture store is seeded" "0" "$ap_rc"
printf '{"v":1,"ticket":"ACME-MARK","day":"2026-01-05","totals":{"console":{"input":9},"leg":{},"judge":{}}}\n' > "$AR/marker.jsonl"
mkdir -p "$AP/.commit"; wc -c < "$AP/records.jsonl" | tr -d ' ' > "$AP/.commit/base"
cp "$AR/marker.jsonl" "$AP/.commit/append.jsonl"; echo '{"schema":1,"since":"","units":{}}' > "$AP/.commit/checkpoint.json"
ap_hot="$(cksum < "$AP/records.jsonl")"; ap_rc=0
arcompact "$AP" >/dev/null 2>"$AR/pending.err" || ap_rc=$?
check "archive: a compaction refuses while a usage commit is pending and leaves the store and the commit intact" "yes/$ap_hot/yes" \
  "$([ "$ap_rc" -ne 0 ] && echo yes || echo no)/$(cksum < "$AP/records.jsonl")/$([ -d "$AP/.commit" ] && echo yes || echo no)"
ap_rc=0; arcompute "$AP" >/dev/null 2>&1 || ap_rc=$?
check "archive: the next usage-compute replays the pending commit exactly once and clears it" "0/1/no" \
  "$ap_rc/$(grep -c ACME-MARK "$AP/records.jsonl" || true)/$([ -d "$AP/.commit" ] && echo yes || echo no)"
check "archive: that replay leaves no duplicated row in the store" "0" "$(sort "$AP/records.jsonl" | uniq -d | wc -l | tr -d ' ')"
ap_rc=0; arcompact "$AP" >/dev/null 2>&1 || ap_rc=$?
check "archive: once the commit is replayed the store compacts" "0" "$ap_rc"

LB="$AR/linkB"; LA="$AR/linkA"; mkdir -p "$LB" "$LA"
cp "$AR/pristine/records.jsonl" "$LB/actual.jsonl"; ln -s "$LB/actual.jsonl" "$LA/records.jsonl"
ln_all="$(arread "$LA" --all 2>&1 | cksum)"; ln_roll="$(HIMMEL_LEDGER_REGISTRY="$ARREG" python3 "$ROLL" "$HERE/../eval/weekly-rollup.py" "$LA" 2>&1 | cksum)"
ar_rc=0; arcompact "$LA" >/dev/null 2>"$AR/link.err" || ar_rc=$?
set -- "$LB"/actual.jsonl.g*.jsonl.zst
check "archive: a symlinked store compacts and the generations land beside the link target" "0/yes/no" \
  "$ar_rc/$([ -e "$1" ] && echo yes || echo no)/$(compgen -G "$LA/records.jsonl.*" >/dev/null && echo yes || echo no)"
check "archive: usage-read follows a store whose records.jsonl links to a differently named file" "$ln_all" "$(arread "$LA" --all 2>&1 | cksum)"
check "archive: weekly-rollup follows that link too" "$ln_roll" "$(HIMMEL_LEDGER_REGISTRY="$ARREG" python3 "$ROLL" "$HERE/../eval/weekly-rollup.py" "$LA" 2>&1 | cksum)"
ar_rc=0; arcompute "$LA" >"$AR/linkc.out" 2>"$AR/linkc.err" || ar_rc=$?
check "archive: usage-compute on the symlinked store runs and keeps the link" "0/yes" "$ar_rc/$([ -L "$LA/records.jsonl" ] && echo yes || echo no)"
ln -sf "$LB/missing.jsonl" "$LA/records.jsonl"
ar_rc=0; arread "$LA" --all >/dev/null 2>&1 || ar_rc=$?
check "archive: a dangling records.jsonl link is refused" "yes" "$([ "$ar_rc" -ne 0 ] && echo yes || echo no)"

set -- "$AS"/records.jsonl.g*.jsonl.zst; ac="$1"
printf 'x' >> "$ac"
ar_rc=0; arread "$AS" --all >/dev/null 2>"$AR/corrupt.err" || ar_rc=$?
check "archive: a corrupt archive generation fails usage-read closed" "yes" "$([ "$ar_rc" -ne 0 ] && echo yes || echo no)"
ar_rc=0; HIMMEL_LEDGER_REGISTRY="$ARREG" python3 "$ROLL" "$HERE/../eval/weekly-rollup.py" "$AS" >/dev/null 2>&1 || ar_rc=$?
check "archive: a corrupt archive generation fails weekly-rollup's usage read closed" "yes" "$([ "$ar_rc" -ne 0 ] && echo yes || echo no)"
head -c 20 "$ac" > "$ac.t"; mv "$ac.t" "$ac"
ar_rc=0; arread "$AS" --ticket ACME-OLD >/dev/null 2>&1 || ar_rc=$?
check "archive: a truncated archive generation fails usage-read closed" "yes" "$([ "$ar_rc" -ne 0 ] && echo yes || echo no)"

IX="$ROOT/ix"; IXP="$IX/projects/slug"; IXA="$IX/ixa"; IXB="$IX/ixb"
mkdir -p "$IXP" "$IX/home" "$IX/bin" "$IX/agents" "$IX/handovers"
for t in grep jq cat tail head sed awk; do
  { printf "#!/bin/sh\nREAL='%s'\nREADS='%s'\n" "$(command -v "$t")" "$IX/reads"
    cat <<'G'
for a in "$@"; do case "${0##*/}:$a" in
  *:*/ix/ixa/records.jsonl) echo read >> "$READS" ;;
  grep:*/ix/ixb/records.jsonl) echo "${LC_ALL:-unset}" >> "$READS.locale" ;;
esac; done
exec "$REAL" "$@"
G
  } > "$IX/bin/$t"; chmod +x "$IX/bin/$t"
done
IX1=aaaaaaaa-1212-4111-8111-000000000001; IX2=aaaaaaaa-1212-4111-8111-000000000002
IX3=aaaaaaaa-1212-4111-8111-000000000003
ixsess() { { echo '{"type":"custom-title","customTitle":"'"$2"'"}'; arow "$1" 2026-11-04T10:00:00.000Z "$1" "$OP" 10 1 100 0 0; } > "$IXP/$1.jsonl"; }
ixturn() { arow "$1" "2026-11-04T10:$2:00.000Z" "$1-$2" "$OP" 10 1 100 0 0 >> "$IXP/$1.jsonl"; }
ixrun() {
  local st="$1"; shift
  HOME="$IX/home" TZ=UTC HIMMELCTL_CACHE_DIR="$IX/cache" HIMMEL_ROUTE_LEDGER="$IX/none.jsonl" HIMMEL_AGENTS_DIR="$IX/agents" \
    bash "$COMPUTE" --projects "$IX/projects" --ledger "$WL" --store "$st" --handover-dir "$IX/handovers" "$@" >/dev/null 2>"$IX/err"
}
ixforget() {
  rm -f "$1.record-stamp" "$1/route-call-state.json"
  [ ! -f "$1/build-checkpoint.json" ] || { jq 'del(.digests)' "$1/build-checkpoint.json" > "$IX/ck.tmp" && cp "$IX/ck.tmp" "$1/build-checkpoint.json"; }
}
ixsame() { cmp -s "$IXA/records.jsonl" "$IXB/records.jsonl" && echo same || echo differ; }
ixstep() {
  local ra=0 rb=0
  ixforget "$IXB"; ixrun "$IXB" "$@" || rb=$?
  : > "$IX/reads"; PATH="$IX/bin:$PATH" ixrun "$IXA" "$@" || ra=$?
  echo "$ra/$rb/$(ixsame)"
}
ixread() { [ -s "$IX/reads" ] && echo read || echo unread; }
ixn() { jq -s --arg t "$1" '[.[] | select(.ticket == $t)] | length' "$IXA/records.jsonl"; }
ixr() { jq -s --arg s "$1" '[.[] | select(.kind == "route-call" and .session == $s)] | length' "$IXA/records.jsonl"; }
ixsaved() {
  local want got
  want="$(jq -cSn '[inputs] | [ (reduce (.[] | select(.ticket != null and .digest != null)) as $r ({}; .[$r.ticket] = $r.digest)), (reduce (.[] | select(.kind == "route-call")) as $r ({}; .[$r.session + "|" + $r.tool_use_id] = ($r | tojson))) ]' "$IXA/records.jsonl")"
  got="$({ jq -c '.digests' "$IXA/build-checkpoint.json"; cat "$IXA/route-call-state.json" 2>/dev/null || echo null; } | jq -cSs .)"
  [ "$want" = "$got" ] && echo yes || echo no
}
ixsess "$IX1" ACME-9951-N1-a; ixsess "$IX2" ACME-9952-N2-b
printf '# ACME-9951 \xe2\x80\x94 t \xe2\x80\x94 worker N1\n\n> **Leg kind:** design\n\n> **Writes:** scripts/x/\n' > "$IX/handovers/ACME-9951-N1-a.md"
check "saved state: a first run exits 0 and equals a full-read run (control)" "0/0/same" "$(ixstep)"
check "saved state: the first ticket has a classified leg" "design" "$(jq -r 'select(.ticket=="ACME-9951") | .legs[0].leg_kind' "$IXA/records.jsonl")"
mv "$IX/handovers" "$IX/docs"
check "saved state: the checkpoint and the route-call state hold what a full read of the file gives" "yes" "$(ixsaved)"
ixh="$(cksum < "$IXA/records.jsonl")"
check "saved state: a run with nothing new equals a full-read run (control)" "0/0/same" "$(ixstep)"
check "saved state: a run with nothing new does not read the record file" "unread" "$(ixread)"
check "saved state: a run with nothing new appends nothing (control)" "$ixh" "$(cksum < "$IXA/records.jsonl")"
printf 'unset LC_ALL\nreadonly LC_ALL\n' > "$IX/locale.sh"
ixforget "$IXB"; : > "$IX/reads.locale"
ixrc=0; BASH_ENV="$IX/locale.sh" PATH="$IX/bin:$PATH" ixrun "$IXB" || ixrc=$?
check "saved state: a full read gives grep the C locale without changing the shell locale" "0/same/C" \
  "$ixrc/$(ixsame)/$(sort -u "$IX/reads.locale")"
ixturn "$IX1" 01; ixsess "$IX3" ACME-9953-N3-c
check "saved state: a changed ticket and a new session equal a full-read run (control)" "0/0/same" "$(ixstep)"
check "saved state: a normal run with new rows does not read the record file" "unread" "$(ixread)"
check "saved state: the changed ticket is appended once (control)" "2" "$(ixn ACME-9951)"
check "saved state: the new route-call row is appended once (control)" "1/1" "$(ixr "$IX3")/$(ixr "$IX1")"
check "saved state: after those appends the saved state still matches the file" "yes" "$(ixsaved)"
check "saved state: without the directory the appended record keeps its leg kind" "design" "$(jq -rs '[.[] | select(.ticket=="ACME-9951")] | last | .legs[0].leg_kind' "$IXA/records.jsonl")"

rm -f "$IXA/route-call-state.json"; ixturn "$IX1" 02
check "saved state: a missing route-call state gives a full-read run's figures (control)" "0/0/same" "$(ixstep)"
check "saved state: a missing route-call state is read from the file again (control)" "read" "$(ixread)"
check "saved state: and is saved again" "yes" "$(ixsaved)"
jq 'del(.digests)' "$IXA/build-checkpoint.json" > "$IX/ck.tmp"; cp "$IX/ck.tmp" "$IXA/build-checkpoint.json"; ixturn "$IX1" 03
check "saved state: missing digests give a full-read run's figures (control)" "0/0/same" "$(ixstep)"
check "saved state: missing digests are read from the file again (control)" "read" "$(ixread)"
echo 'not json' > "$IXA/route-call-state.json"; ixturn "$IX1" 04
check "saved state: a damaged route-call state gives a full-read run's figures (control)" "0/0/same" "$(ixstep)"
check "saved state: a damaged route-call state is read from the file again (control)" "read" "$(ixread)"
check "saved state: and the damaged state is replaced" "yes" "$(ixsaved)"
jq '.digests = "x"' "$IXA/build-checkpoint.json" > "$IX/ck.tmp"; cp "$IX/ck.tmp" "$IXA/build-checkpoint.json"; ixturn "$IX1" 05
check "saved state: damaged digests give a full-read run's figures (control)" "0/0/same" "$(ixstep)"
: > "$IXA.record-stamp"; ixturn "$IX1" 06
check "saved state: a damaged file stamp gives a full-read run's figures (control)" "0/0/same" "$(ixstep)"
check "saved state: a damaged file stamp is read from the file again (control)" "read" "$(ixread)"
check "saved state: the run after a repair does not read the record file" "0/0/same/unread" "$(ixstep)/$(ixread)"
echo '{}' > "$IXA/route-call-state.json"
check "saved state: a valid but emptied map is rebuilt before the next append" "0/0/same/read/yes" "$(ixstep)/$(ixread)/$(ixsaved)"

for b in rows:1 checkpoint:1; do
  if [ "$b" = rows:1 ]; then ixturn "$IX2" 16; else ixturn "$IX2" 17; fi
  ixsess "$IX3" "ACME-9953-N3-c-${b%%:*}"
  ixforget "$IXB"; ixrun "$IXB"
  ixpf="$IX/pause-${b%%:*}"; : > "$ixpf"
  HOME="$IX/home" TZ=UTC HIMMELCTL_CACHE_DIR="$IX/cache" HIMMEL_ROUTE_LEDGER="$IX/none.jsonl" HIMMEL_AGENTS_DIR="$IX/agents" \
    exec_gated_in_background "$IXA" "$b" "$ixpf" bash "$COMPUTE" --projects "$IX/projects" --ledger "$WL" --store "$IXA" --handover-dir "$IX/handovers" >/dev/null 2>&1 & ixpid=$!
  i=0; while [ ! -e "$ixpf.reached" ] && [ "$i" -lt 200 ]; do sleep 0.1; i=$((i + 1)); done
  kill -9 "$ixpid" 2>/dev/null || true; wait "$ixpid" 2>/dev/null || true
  rm -f "$ixpf" "$IXA/.lock/pid"; rmdir "$IXA/.lock" 2>/dev/null || true
  ixstaged="$([ -e "$ixpf.reached" ] && [ -d "$IXA/.commit" ] && echo staged || echo none)"
  ixrc=0; ixrun "$IXA" || ixrc=$?
  check "saved state: a run stopped after piece $b and resumed equals an uninterrupted run (control)" "staged/0/same" "$ixstaged/$ixrc/$(ixsame)"
  check "saved state: after the resume of $b the saved state matches the file" "yes" "$(ixsaved)"
  check "saved state: the run after the resume of $b does not read the record file" "0/0/same/unread" "$(ixstep)/$(ixread)"
done

ixturn "$IX1" 07
check "saved state: a run with another --since equals a full-read run (control)" "0/0/same" "$(ixstep --since 2026-11-01T00:00:00Z)"
check "saved state: another --since starts the checkpoint afresh and keeps the saved state" "yes/unread" "$(ixsaved)/$(ixread)"
check "saved state: back without --since equals a full-read run and reads nothing" "0/0/same/unread" "$(ixstep)/$(ixread)"
mv "$IX/docs" "$IX/handovers"
rm "$IX/handovers/ACME-9951-N1-a.md"
check "saved state: removing a classification matches a full read" "0/0/same" "$(ixstep)"
mv "$IX/handovers" "$IX/docs"
check "saved state: without the directory a cleared kind stays cleared" "0/0/same/unread" "$(ixstep)/$(ixread)"
mv "$IX/docs" "$IX/handovers"

ixdrop() {
  jq -cn --arg s "$IX1" '[inputs] as $a | ([$a | to_entries[] | select(.value.ticket == "ACME-9951") | .key] | last) as $t
    | $a | to_entries[] | select(.key != $t and (.value.kind != "route-call" or .value.session != $s)) | .value' "$1/records.jsonl" > "$IX/new.jsonl"
  mv "$IX/new.jsonl" "$1/records.jsonl"
}
ixturn "$IX1" 08; ixdrop "$IXA"; ixdrop "$IXB"
check "saved state: a replaced file that lost rows is appended to as a full read says (control)" "0/0/same" "$(ixstep)"
check "saved state: the replaced file is read in full (control)" "read" "$(ixread)"
check "saved state: the run after it does not read the record file" "0/0/same/unread" "$(ixstep)/$(ixread)"
ixswap() { sed 's/"digest":"./"digest":"Z/g' "$1/records.jsonl" > "$IX/new.jsonl"; mv "$IX/new.jsonl" "$1/records.jsonl"; }
ixz="$(wc -c < "$IXA/records.jsonl" | tr -d ' ')"; ixn0="$(ixn ACME-9952)"
ixswap "$IXA"; ixswap "$IXB"
check "saved state: the same-size replacement keeps the size (control)" "$ixz" "$(wc -c < "$IXA/records.jsonl" | tr -d ' ')"
check "saved state: a same-size replacement equals a full-read run (control)" "0/0/same" "$(ixstep)"
check "saved state: a same-size replacement is noticed and the ticket appended again (control)" "$((ixn0 + 1))" "$(ixn ACME-9952)"

ixswap "$IXB"
FAULT=replace PATH="$ROOT/fault:$PATH" ixrun "$IXA"
check "saved state: a replacement during commit forces a rebuild" "0/0/same/read/yes" "$(ixstep)/$(ixread)/$(ixsaved)"
ixturn "$IX2" 23
ixrc=0; FAULT=rename PATH="$ROOT/fault:$PATH" ixrun "$IXA" || ixrc=$?
check "saved state: a failed digest rename stops the commit and a retry appends once" "1/0/0/same/yes" "$ixrc/$(ixstep)/$(ixsaved)"

mkdir -p "$IX/badgrep"
# shellcheck disable=SC2016  # the shim's own $vars
printf '#!/bin/sh\ncase "$*" in *leg_kind*) exit 2 ;; esac\nexec "%s" "$@"\n' "$(command -v grep)" > "$IX/badgrep/grep"
chmod +x "$IX/badgrep/grep"
rm -f "$IXA.record-stamp"; ixturn "$IX2" 24
ixrc=0; PATH="$IX/badgrep:$PATH" ixrun "$IXA" || ixrc=$?
check "saved state: a failed leg kind read stops the run" "1" "$ixrc"
check "saved state: and the next run equals a full-read run" "0/0/same" "$(ixstep)"

ixc=0; arcompact "$IXA" >/dev/null 2>&1 || ixc=$?; arcompact "$IXB" >/dev/null 2>&1 || ixc=$?
ixh="$(cksum < "$IXA/records.jsonl")"
check "saved state: after a real compaction the run equals a full-read run and appends nothing (control)" "0/0/0/same/$ixh" "$ixc/$(ixstep)/$(cksum < "$IXA/records.jsonl")"
check "saved state: a compacted file is read in full again (control)" "read" "$(ixread)"

ixforeign() {
  jq -c --arg s "$IX1" 'select(.kind == "route-call" and .session == $s)' "$1/records.jsonl" | tail -n 1 | jq -c '.effective_model = "foreign"' > "$IX/foreign.jsonl"
  printf '{"schema":1,"ticket":"ACME-9952","digest":"foreign"}\n' >> "$IX/foreign.jsonl"
  cat "$IX/foreign.jsonl" >> "$1/records.jsonl"
}
ixn0="$(ixn ACME-9952)"; ixr0="$(ixr "$IX1")"
ixforeign "$IXA"; ixforeign "$IXB"; echo '{"type":"system"}' >> "$IXP/$IX1.jsonl"
check "saved state: a foreign append between two runs equals a full-read run (control)" "0/0/same" "$(ixstep)"
check "saved state: after it our ticket and route-call rows are appended again (control)" "$((ixn0 + 2))/$((ixr0 + 2))" "$(ixn ACME-9952)/$(ixr "$IX1")"
check "saved state: after the foreign append the saved state matches the file" "yes" "$(ixsaved)"

IX4=aaaaaaaa-1212-4111-8111-000000000004; IXH="$IXP/$IX4/subagents"
ixhelp() { arow "$IX4" 2026-11-04T10:00:02.000Z "$1" "$OP" 10 1 100 0 0 > "$IXH/agent-$1.jsonl"; }
ixkept() { jq -s --arg s "agent-$1" '[.[] | select(.kind == "phase-cost" and .session == $s)] | last | .calls' "$IXA/records.jsonl"; }
mkdir -p "$IXH" "$IX/gone"; ixsess "$IX4" ACME-9954-N4-d; ixhelp ixd; ixhelp ixm
check "saved state: a session with two helpers equals a full-read run (control)" "0/0/same" "$(ixstep)"
rm "$IXH/agent-ixd.jsonl"; ixturn "$IX4" 20
check "saved state: a deleted file keeps its calls and the run does not read the record file" "0/0/same/unread/1" \
  "$(ixstep)/$(ixread)/$(ixkept ixd)"
printf '#!/bin/sh\ncase "$*" in *"window-pass.mjs window "*) rm -f "%s" ;; esac\nexec "%s" "$@"\n' \
  "$IXH/agent-ixm.jsonl" "$(command -v node)" > "$IX/gone/node"; chmod +x "$IX/gone/node"
cp -p "$IXH/agent-ixm.jsonl" "$IX/held"; ixturn "$IX4" 21
ixforget "$IXB"; ixrb=0; PATH="$IX/gone:$PATH" ixrun "$IXB" || ixrb=$?
ixgb="$([ -e "$IXH/agent-ixm.jsonl" ] && echo there || echo gone)"; cp -p "$IX/held" "$IXH/agent-ixm.jsonl"
: > "$IX/reads"; ixra=0; PATH="$IX/gone:$IX/bin:$PATH" ixrun "$IXA" || ixra=$?
ixga="$([ -e "$IXH/agent-ixm.jsonl" ] && echo there || echo gone)"
check "saved state: a file deleted during the run keeps its calls and the record file stays unread" "0/0/gone/gone/same/unread/1" \
  "$ixra/$ixrb/$ixgb/$ixga/$(ixsame)/$(ixread)/$(ixkept ixm)"
}

sec_copied_calls() {
M1="$ROOT/m1-copied"; M1H="$ROOT/m1-copied-home"; mkdir -p "$M1" "$M1H"
CP="$M1/cp"
CPA=aaaaaaaa-8888-4888-8888-00000000000a; CPB=aaaaaaaa-8888-4888-8888-00000000000b; CPC=aaaaaaaa-8888-4888-8888-00000000000c
CPD=aaaaaaaa-8888-4888-8888-00000000000d; CPE=aaaaaaaa-8888-4888-8888-00000000000e
cpmark() { jq -c --arg s "$CPA" '. + {forkedFrom: {sessionId: $s, messageUuid: "x"}}'; }
cpcall() { arow "$1" "2026-11-04T10:00:$2.000Z" "$3" "$OP" 1000000 100000 5000000 0 0 "${@:4}"; }
cpfirst() {
  jq -nc '{type:"user",timestamp:"2026-11-04T10:00:00.000Z",message:{content:"start"}}'
  cpcall "$CPA" 01 cp1
  cpcall "$CPA" 02 cp2 Bash '{"command":"git commit -m x"}'
  cpcall "$CPA" 03 cp3 Agent '{"subagent_type":"general-purpose"}' | jq -c '.message.content[0].id = "toolu_cp"'
}
cptitle() { printf '{"type":"custom-title","customTitle":"ACME-9951-%s"}\n' "$1"; }
cpfile() {
  mkdir -p "$1/slug"
  case "$2" in
    a) { cptitle N1-a; cpfirst; } > "$1/slug/$CPA.jsonl" ;;
    b) { cptitle N2-b; cpfirst | cpmark; cpcall "$CPB" 11 cp4; } > "$1/slug/$CPB.jsonl" ;;
    c) { cptitle N3-c; cpfirst | cpmark; cpcall "$CPC" 21 cp5; } > "$1/slug/$CPC.jsonl" ;;
  esac
  m1touch "$1"
}
cpusd() { m1rows "$1" | jq -rs '"\(map(.calls) | add)/\((map(.usd) | add) * 100 | round)"'; }
for f in a b c; do cpfile "$CP/projects" "$f"; done
m1run "$CP/one" "$CP/projects"
CPWANT="5/$(($(m1rows "$CP/one" | jq -s --arg s "$CPA" '[.[] | select(.session == $s and .phase == "ship")][0].usd * 100 | round') * 5))"
check "copied calls: a thread continued twice is 5 calls at their price, not 11" "$CPWANT" "$(cpusd "$CP/one")"
for order in "a b c" "c b a"; do
  CPO="$CP/order-${order// /}"
  for f in $order; do cpfile "$CPO/projects" "$f"; m1run "$CPO/store" "$CPO/projects"; done
  check "copied calls: files read in runs of their own in the order $order give the same 5 calls" "$CPWANT" "$(cpusd "$CPO/store")"
done
cpfirst="$(cat "$CP/one/copies-counted-until")"
cp -R "$CP/one" "$CP/old"; rm -f "$CP/old/copies-counted-until"; m1run "$CP/old" "$CP/projects"
cpday="$(cat "$CP/old/copies-counted-until")"
echo 2026-11-04 > "$CP/old/copies-counted-until"; m1run "$CP/old" "$CP/projects"
check "copied calls: a new store has no day with copies; a filled store names the first run's day and keeps it" "0000-00-00/yes/2026-11-04" \
  "$cpfirst/$([ "$cpday" = "$(date +%F)" ] && echo yes || echo "$cpday")/$(cat "$CP/old/copies-counted-until")"
check "copied calls: the first new call has the phase of the last copied tool call" "1/100000" "$(m1key "$CP/one" "2026-11-04|$CPB|agent")"
check "copied calls: the ticket totals of the three files are 5 calls" "5/5000000" \
  "$(jq -r 'select((.ticket // "") | endswith("-9951")) | "\(.totals.leg.turns)/\(.totals.leg.input)"' "$CP/one/records.jsonl")"
check "copied calls: a copied answer has answered its prompt, so the first new call is no first response" "0/0/0" \
  "$(bash "$BANK" "$CP/projects" | awk -F' [|] ' '/N2-b/ {print $11}' | tr -d ' |')"
check "copied calls: a copied Agent call is one helper row, the original's" "$CPA" \
  "$(jq -r 'select(.kind == "route-call" and .tool_use_id == "toolu_cp") | .session' "$CP/one/records.jsonl")"
check "copied calls: a state counts the copied records it left out, and has no counter when there are none" "$CPA/none $CPB/3 $CPC/3" \
  "$(jq -r '"\(.meta.session)/\(if has("copies") then .copies else "none" end)"' "$CP/one/phase-cost-state"/*.json | sort | tr '\n' ' ' | sed 's/ $//')"

CPS="$CP/sub/projects/slug"; mkdir -p "$CPS/$CPD/subagents" "$CPS/$CPE/subagents"
cpcall "$CPD" 01 cd1 > "$CPS/$CPD.jsonl"; cpcall "$CPD" 02 cd2 > "$CPS/$CPD/subagents/agent-cd.jsonl"
{ cptitle N5-e; cpcall "$CPD" 01 cd1 | cpmark; cpcall "$CPE" 11 ce1; } > "$CPS/$CPE.jsonl"
{ cpcall "$CPD" 02 cd2 | cpmark; cpcall "$CPE" 12 ce2; } > "$CPS/$CPE/subagents/agent-ce.jsonl"
m1touch "$CP/sub/projects"; m1run "$CP/sub/store" "$CP/sub/projects"
check "copied calls: a helper file's copied call is in neither its rows nor the ticket's helper totals" "1/1/1" \
  "$(m1rows "$CP/sub/store" | jq -s '[.[] | select(.session == "agent-ce") | .calls] | add')/$(jq -r 'select((.ticket // "") | endswith("-9951")) | "\(.totals.leg.turns)/\(.totals.leg.sub_turns)"' "$CP/sub/store/records.jsonl")"

CPT="$CP/twin/projects/slug"; mkdir -p "$CPT"
cpcall "$CPA" 01 tw1 > "$CPT/$CPA.jsonl"
{ cpcall "$CPB" 01 tw2; cpcall "$CPB" 01 tw3 | jq -c 'del(.requestId, .message.id)'; } > "$CPT/$CPB.jsonl"
m1touch "$CP/twin/projects"; m1run "$CP/twin/store" "$CP/twin/projects"
check "copied calls: three equal calls of one second with no mark all count, also the one without an id" "3" "$(m1totals "$CP/twin/store" | cut -d/ -f1)"
}

sec_deleted_files() {
M1="$ROOT/m1-deleted"; M1H="$ROOT/m1-deleted-home"; mkdir -p "$M1" "$M1H"
DF="$M1/df"; DFP="$DF/projects/slug"; DFN=0
dfgrow() {
  DFN=$((DFN + 1))
  arow "$LAT" "2026-11-05T10:00:0$DFN.000Z" "d$DFN" "$OP" 1000 100 5000 0 0 >> "$1"
  m1touch "$DF/projects"; m1run "$DF/store" "$DF/projects"
}
dfday() { m1rows "$DF/store" | jq -cS --arg d "$1" 'select(.day == $d)' | sort; }
dfcalls() { m1rows "$DF/store" | jq -s --arg d "$1" '[.[] | select(.day == $d) | .calls] | add // 0'; }
m1lg_write "$DF" a
arow "$LAT" 2026-11-04T10:00:08.000Z as2 "$OP" 500000 50000 1000000 0 0 > "$DFP/$LAT/subagents/agent-ld.jsonl"
m1touch "$DF/projects"; m1run "$DF/store" "$DF/projects"
df_before="$(dfday 2026-11-04)"
check "deleted file: the finished day starts with four calls" "4" "$(dfcalls 2026-11-04)"
rm "$DFP/$LAT/subagents/agent-la.jsonl" "$DFP/$LAT/subagents/agent-la.meta.json"
dfgrow "$DFP/$LAT.jsonl"
check "deleted file: a helper's file is deleted and its session goes on: the finished day keeps every row, the new day has its call" "$df_before/1" "$(dfday 2026-11-04)/$(dfcalls 2026-11-05)"
dfgrow "$DFP/$LAT.jsonl"
check "deleted file: the next run keeps the day too" "$df_before/2" "$(dfday 2026-11-04)/$(dfcalls 2026-11-05)"
mkdir -p "$DF/projects/moved/$LAT"; mv "$DFP/$LAT.jsonl" "$DF/projects/moved/"; mv "$DFP/$LAT/subagents" "$DF/projects/moved/$LAT/"
dfgrow "$DF/projects/moved/$LAT.jsonl"
check "deleted file: files that moved to another project folder are not counted twice" "$df_before/3" "$(dfday 2026-11-04)/$(dfcalls 2026-11-05)"
rm "$DF/projects/moved/$LAT.jsonl"
dfgrow "$DF/projects/moved/$LAT/subagents/agent-ld.jsonl"
check "deleted file: the session's own file is deleted and a helper goes on: the finished day keeps every row" "$df_before/4" "$(dfday 2026-11-04)/$(dfcalls 2026-11-05)"
df_all="$(m1rows "$DF/store" | jq -cS . | sort)"
rm -r "$DF/projects/moved"; m1run "$DF/store" "$DF/projects"
check "deleted file: a session deleted as a whole keeps its rows" "$df_all" "$(m1rows "$DF/store" | jq -cS . | sort)"
DF="$M1/rop"; DFP="$DF/projects/slug"
m1lg_write "$DF" a
mkdir -p "$DF/old/store" "$DF/new/store"
m1run "$DF/old/store" "$DF/projects"
arow "$LAT" 2026-11-04T10:00:20.000Z ro1 "$OP" 1000 100 5000 0 0 >> "$DFP/$LAT.jsonl"
m1touch "$DF/projects"
chmod a-w "$DF/old" "$DF/new"
ro_old=0; FAULT=denied PATH="$ROOT/fault:$PATH" m1run "$DF/old/store" "$DF/projects" || ro_old=$?
ro_new=0; FAULT=denied PATH="$ROOT/fault:$PATH" m1run "$DF/new/store" "$DF/projects" || ro_new=$?
check "saved state: the unwritable parent prevents stamp installation even as root" "absent" \
  "$([ -e "$DF/new/store.record-stamp" ] && echo installed || echo absent)"
chmod u+w "$DF/old" "$DF/new"
check "saved state: a folder above the store that cannot be written stops no run, with an old stamp or none" "0/4 0/4" \
  "$ro_old/$(m1totals "$DF/old/store" | cut -d/ -f1) $ro_new/$(m1totals "$DF/new/store" | cut -d/ -f1)"
DF="$M1/dfs"; DFP="$DF/projects/slug"
m1lg_write "$DF" a
arow "$LAT" 2026-11-04T10:00:09.000Z sh1 "$OP" 500000 50000 1000000 0 0 > "$DFP/$LAT/subagents/agent-ls.jsonl"
cp "$DFP/$LAT/subagents/agent-ls.jsonl" "$DF/short"
arow "$LAT" 2026-11-04T10:00:10.000Z sh2 "$OP" 500000 50000 1000000 0 0 >> "$DFP/$LAT/subagents/agent-ls.jsonl"
m1touch "$DF/projects"; m1run "$DF/store" "$DF/projects"
check "deleted file: the helper has two calls before its file moves" "2" "$(dfday 2026-11-04 | jq -s '[.[] | select(.session == "agent-ls") | .calls] | add')"
mkdir -p "$DF/projects/moved/$LAT/subagents"; mv "$DFP/$LAT.jsonl" "$DF/projects/moved/"
rm "$DFP/$LAT/subagents/agent-ls.jsonl"; mv "$DF/short" "$DF/projects/moved/$LAT/subagents/agent-ls.jsonl"
dfgrow "$DF/projects/moved/$LAT.jsonl"
df_before="$(dfday 2026-11-04)"
rm "$DF/projects/moved/$LAT/subagents/agent-ls.jsonl"
dfgrow "$DF/projects/moved/$LAT.jsonl"
check "deleted file: a file that got shorter at its new place is remembered with its last rows" "$df_before/1" \
  "$(dfday 2026-11-04)/$(dfday 2026-11-04 | jq -s '[.[] | select(.session == "agent-ls") | .calls] | add')"
DF="$M1/dfc"; DFP="$DF/projects/slug"
m1lg_write "$DF" a
{ arow "$LAT" 2026-11-04T10:00:09.000Z co1 "$OP" 400000 40000 1000000 0 0; echo '{"type":"custom-title","customTitle":"a line that only the first file has"}'; } > "$DFP/$LAT/subagents/agent-lc.jsonl"
m1touch "$DF/projects"; m1run "$DF/store" "$DF/projects"
mkdir -p "$DF/projects/moved/$LAT/subagents"; mv "$DFP/$LAT.jsonl" "$DF/projects/moved/"
rm "$DFP/$LAT/subagents/agent-lc.jsonl"
arow "$LAT" 2026-11-04T10:00:09.000Z co1 "$OP" 500000 50000 1000000 0 0 > "$DF/projects/moved/$LAT/subagents/agent-lc.jsonl"
dfgrow "$DF/projects/moved/$LAT.jsonl"
df_before="$(dfday 2026-11-04)"
rm "$DF/projects/moved/$LAT/subagents/agent-lc.jsonl"
dfgrow "$DF/projects/moved/$LAT.jsonl"
check "deleted file: a shorter file with as many calls and corrected tokens is remembered with its last rows" "$df_before/500000" \
  "$(dfday 2026-11-04)/$(dfday 2026-11-04 | jq -s '[.[] | select(.session == "agent-lc") | .in] | add')"
df_orders=""
for to in moved moved-b moved-c moved-d; do
  DF="$M1/dfp-$to"; DFP="$DF/projects/slug"
  m1lg_write "$DF" a
  arow "$LAT" 2026-11-04T10:00:09.000Z pr1 "$OP" 400000 40000 1000000 0 0 > "$DFP/$LAT/subagents/agent-lp.jsonl"
  m1touch "$DF/projects"; m1run "$DF/store" "$DF/projects"
  df_old="$(jq -r 'select(.meta.session == "agent-lp") | input_filename' "$DF/store/phase-cost-state"/*.json)"
  mkdir -p "$DF/projects/$to/$LAT"; mv "$DFP/$LAT.jsonl" "$DF/projects/$to/"; mv "$DFP/$LAT/subagents" "$DF/projects/$to/$LAT/"
  dfgrow "$DF/projects/$to/$LAT.jsonl"
  df_first="$(jq -r 'select(.meta.session == "agent-lp") | input_filename' "$DF/store/phase-cost-state"/*.json | LC_ALL=C sort | head -n 1)"
  df_orders="$df_orders$([ "$df_first" = "$df_old" ] && echo old || echo new) "
  jq -c '.agg |= map_values(.nano *= 2)' "$df_old" > "$DF/priced.json"; cp "$DF/priced.json" "$df_old"
  df_before="$(dfday 2026-11-04)"
  rm "$DF/projects/$to/$LAT/subagents/agent-lp.jsonl"
  dfgrow "$DF/projects/$to/$LAT.jsonl"
  check "deleted file: of two equally long states of a moved file the one with the stored cost counts ($to)" "$df_before" "$(dfday 2026-11-04)"
done
check "deleted file: these moves cover both orders of the two states' names" "new/old" \
  "$(tr ' ' '\n' <<< "$df_orders" | grep . | sort -u | paste -sd/ -)"
DF="$M1/dfz"; DFP="$DF/projects/slug"
m1lg_write "$DF" a; m1run "$DF/store" "$DF/projects"
rm "$DFP/$LAT/subagents/agent-la.jsonl"
jq -c 'map_values(fromjson | if .session == "agent-la" then .calls = 0 | .usd = 0 else . end | tojson)' "$DF/store/phase-cost-state/emitted/$LAT.json" > "$DF/closed.json"
cp "$DF/closed.json" "$DF/store/phase-cost-state/emitted/$LAT.json"
dfgrow "$DFP/$LAT.jsonl"
check "deleted file: rows that were closed before do not come back" "0" \
  "$(jq '[.[] | fromjson | select(.session == "agent-la") | .calls] | add' "$DF/store/phase-cost-state/emitted/$LAT.json")"
DF="$M1/dfg"; DFP="$DF/projects/slug"; DFN=0; mkdir -p "$DF/bin"
m1lg_write "$DF" a; m1run "$DF/store" "$DF/projects"
dfsum() { dfday 2026-11-04 | jq -rs '[.[] | "\(.session):\(.calls):\(.usd)"] | sort | join(",")'; }
df_before="$(dfsum)"
printf '#!/usr/bin/env bash\ncase "$*" in *"window-pass.mjs window "*) rm -f "%s" ;; esac\nexec "%s" "$@"\n' \
  "$DFP/$LAT/subagents/agent-la.jsonl" "$(command -v node)" > "$DF/bin/node"; chmod +x "$DF/bin/node"
PATH="$DF/bin:$PATH" dfgrow "$DFP/$LAT.jsonl"
check "deleted file: a file deleted after the list was made and before it was read keeps its calls" "gone/$df_before/1" \
  "$([ -e "$DFP/$LAT/subagents/agent-la.jsonl" ] && echo there || echo gone)/$(dfsum)/$(dfcalls 2026-11-05)"
dfgrow "$DFP/$LAT.jsonl"
check "deleted file: the run after that keeps them too" "$df_before/2" "$(dfsum)/$(dfcalls 2026-11-05)"

DF="$M1/dfv"; DFP="$DF/projects/slug"; mkdir -p "$DF/bin"
# shellcheck disable=SC2016  # the stub's own $vars
printf '#!/usr/bin/env bash\ncase "$*" in *"%%s %%Y %%n"*|*"%%z %%m %%N"*) [ -z "${VANISH:-}" ] || rm -f "$VANISH"; [ -z "${NOSIZE:-}" ] || exit 1; [ -z "${LOCKDIR:-}" ] || chmod a-x "$LOCKDIR" ;; esac\nexec "%s" "$@"\n' \
  "$(command -v stat)" > "$DF/bin/stat"; chmod +x "$DF/bin/stat"
m1lg_write "$DF" a
dfv=0; NOSIZE='' LOCKDIR='' VANISH="$DFP/$LAT/subagents/agent-la.jsonl" PATH="$DF/bin:$PATH" m1run "$DF/store" "$DF/projects" || dfv=$?
check "vanished file: one removed between the listing and the size read is skipped" "0/gone/yes" \
  "$dfv/$([ -e "$DFP/$LAT/subagents/agent-la.jsonl" ] && echo there || echo gone)/$([ "$(dfcalls 2026-11-04)" -gt 0 ] && echo yes || echo no)"
dfv=0; VANISH='' LOCKDIR='' NOSIZE=1 PATH="$DF/bin:$PATH" m1run "$DF/present" "$DF/projects" || dfv=$?
check "vanished file: a present file whose size cannot be read still fails the run" "failed/yes" \
  "$([ "$dfv" = 0 ] && echo passed || echo failed)/$(grep -q "cannot read the transcripts' sizes" "$M1/err" && echo yes || echo no)"
dfwant="failed/yes"; [ "$(id -u)" != 0 ] || dfwant="passed/no"
dfv=0; VANISH='' NOSIZE='' LOCKDIR="$DF/projects" PATH="$DF/bin:$PATH" m1run "$DF/locked" "$DF/projects" || dfv=$?
chmod u+x "$DF/projects"
check "vanished file: a folder above that loses search permission still fails the run" "$dfwant" \
  "$([ "$dfv" = 0 ] && echo passed || echo failed)/$(grep -q "cannot read the transcripts' sizes" "$M1/err" && echo yes || echo no)"
mkdir -p "$DF/away"; arow "$LAT" 2026-11-04T10:00:11.000Z ln1 "$OP" 10 1 100 0 0 > "$DF/away/t.jsonl"
ln -s "$DF/away/t.jsonl" "$DFP/linked.jsonl"
dfv=0; VANISH='' NOSIZE='' LOCKDIR="$DF/away" PATH="$DF/bin:$PATH" m1run "$DF/linked" "$DF/projects" || dfv=$?
chmod u+x "$DF/away"; rm "$DFP/linked.jsonl"
check "vanished file: a linked transcript whose folder cannot be searched still fails the run" "$dfwant" \
  "$([ "$dfv" = 0 ] && echo passed || echo failed)/$(grep -q "cannot read the transcripts' sizes" "$M1/err" && echo yes || echo no)"
rm "$DF/bin/stat"

cat > "$DF/vanish.cjs" <<'V'
const fs = require('node:fs');
const { syncBuiltinESMExports } = require('node:module');
const open = fs.openSync;
const real = (p) => { try { return fs.realpathSync(p); } catch { return null; } };
const target = real(process.env.VANISH);
let seen = 0;
fs.openSync = (path, ...rest) => {
  if (target && real(String(path)) === target && ++seen === Number(process.env.VANISH_AT)) fs.rmSync(path);
  return open(path, ...rest);
};
syncBuiltinESMExports();
V
printf '#!/usr/bin/env bash\ncase "$*" in *"window-pass.mjs window "*) exec "%s" --require "%s" "$@" ;; esac\nexec "%s" "$@"\n' \
  "$(command -v node)" "$DF/vanish.cjs" "$(command -v node)" > "$DF/bin/node"; chmod +x "$DF/bin/node"
for case in "session:$LAT:1" "session:$LAT:4" "helper:$LAT/subagents/agent-la:4"; do
  IFS=: read -r what rel at <<< "$case"
  DF2="$DF/$what$at"; DFP2="$DF2/projects/slug"; m1lg_write "$DF2" a
  { arow "$LAT" 2026-11-04T10:00:06.000Z a3 "$OP" 10 1 100 0 0 Agent '{"subagent_type":"general-purpose"}' | jq -c '.message.content[0].id = "toolu_v"'
    jq -nc '{type:"user",message:{content:[{type:"tool_result",tool_use_id:"toolu_v"}]},toolUseResult:{agentId:"la"}}'; } >> "$DFP2/$LAT.jsonl"
  echo '{"agentType":"general-purpose","toolUseId":"toolu_v"}' > "$DFP2/$LAT/subagents/agent-la.meta.json"
  dfv=0; VANISH="$DFP2/$rel.jsonl" VANISH_AT="$at" PATH="$DF/bin:$PATH" m1run "$DF2/store" "$DF2/projects" || dfv=$?
  check "vanished file: a $what file removed at its open number $at in the window pass is skipped" "0/gone" \
    "$dfv/$([ -e "$DFP2/$rel.jsonl" ] && echo there || echo gone)"
  [ "$what" != helper ] || check "vanished file: the session of a removed helper file is still counted" "true" \
    "$(m1rows "$DF2/store" | jq -s --arg s "$LAT" '[.[] | select(.session == $s) | .calls] | add > 0')"
done
}

MAX_SECTIONS="$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)"
[ "$MAX_SECTIONS" -le 4 ] || MAX_SECTIONS=4
SECTIONS=""
section() {
  while [ "$(jobs -pr | wc -l)" -ge "$MAX_SECTIONS" ]; do sleep 0.2; done
  ( FAIL=0; "$2"; if [ "$FAIL" -eq 0 ]; then : > "$ROOT/$1.ok"; fi ) >"$ROOT/$1.out" 2>&1 &
  SECTIONS="$SECTIONS $1"
}
section_report() {
  local n
  for n in $SECTIONS; do
    cat "$ROOT/$n.out"
    [ -e "$ROOT/$n.ok" ] || { echo "FAIL: section $n" >&2; FAIL=1; }
  done
}
stop_tree() {
  local c
  kill -STOP "$1" 2>/dev/null || return 0
  for c in $(pgrep -P "$1" 2>/dev/null || true); do stop_tree "$c"; done
  kill -TERM "$1" 2>/dev/null || true
  kill -CONT "$1" 2>/dev/null || true
}
interrupted() {
  local p
  trap '' INT TERM HUP
  for p in $(jobs -p); do stop_tree "$p"; done
  wait 2>/dev/null || true
  section_report
  echo "FAILED: interrupted" >&2
  exit "$1"
}
trap 'interrupted 129' HUP
trap 'interrupted 130' INT
trap 'interrupted 143' TERM

mkdir "$ROOT/fault"
{ printf "#!/bin/sh\nREAL='%s'\n" "$(command -v mv)"
  cat <<'G'
case "$FAULT:$2" in
  rename:*/ck-new.json) exit 1 ;;
  replace:*/build-checkpoint.json)
    f="${2%/*}/records.jsonl"
    sed 's/"digest":"./"digest":"Z/g' "$f" > "$f.swap" && "$REAL" "$f.swap" "$f" || exit 1 ;;
  denied:*.record-stamp) exit 1 ;;
esac
exec "$REAL" "$@"
G
} > "$ROOT/fault/mv"; chmod +x "$ROOT/fault/mv"

section phase-state sec_phase_state
section ci-minutes sec_ci_minutes
section ticket-records sec_ticket_records
section copied-calls sec_copied_calls
section deleted-files sec_deleted_files
section windows sec_windows
section route-call sec_route_call
section phase-classes sec_phase_classes
section archive sec_archive
section leg-kind sec_leg_kind
section phase-cost sec_phase_cost
wait
section_report

if [ "$FAIL" -eq 0 ]; then echo "PASS"; else echo "FAILED" >&2; exit 1; fi
