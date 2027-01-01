#!/usr/bin/env bash
# scripts/usage/usage-compute.sh -- per-ticket usage records, computed once, append-only (schema: docs/internals/usage-records.md).
# Joins per-session tokens with CR ledger rounds; --repo adds gh PR/CI facts. Fails closed: a gh failure aborts before any append. Usage: [--projects <dir>] [--ledger <file>] [--store <dir>] [--range KEY-a..KEY-b | --tickets K1,K2] [--since <iso>] [--handover-dir <dir> (default $HANDOVER_DIR; where a leg's worker doc `<session name>.md` is found for its Leg kind; no doc = `leg_kind` null)] [--verdict-ledger <file> (default $CADENCE_USAGE_LEDGER, else ~/.himmel/cadence-ledger.jsonl; read only: the logins a phase-cost row's calls are stamped with)] [--repo OWNER/NAME [--gh <exe>]] [--budget-seconds <n> (default 240, 0 = no bound)] [--max-windows <n>] [--max-units-per-commit <n> (default 40, 0 = one commit per day)] [--print]; appends changed records to <store>/records.jsonl (--print writes them to stdout and touches no store); also appends `phase-cost` rows, which ignore --since and the ticket selectors.
# Platform guard: pure bash 3.2-safe + jq.
set -euo pipefail

die() { echo "usage-compute: $*" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || die "jq is required"

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh" || exit 1
BANK="$HERE/../lib/usage-attribution.sh"
# shellcheck source=../lib/py-armor.sh
. "$HERE/../lib/py-armor.sh" || exit 1
GEN_BRIEFS="$HERE/../handover/chief-kit/gen-briefs.py"

PROJECTS="${HOME}/.claude/projects"
LEDGER=""
STORE="${HIMMEL_USAGE_STORE:-${HOME}/.himmel/state/usage}"
RANGE=""
TICKETS=""
SINCE=""
PRINT=0
PROJECTS_SET=0
REPO=""
GH=""
BUDGET=240
MAXWIN=0
MAXUNITS=40
HANDOVER_ROOT="${HANDOVER_DIR:-}"
VERDICT_LEDGER="${CADENCE_USAGE_LEDGER:-${HOME}/.himmel/cadence-ledger.jsonl}"

need_val() { [ -n "${2:-}" ] || die "$1 needs a non-empty value"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --projects) need_val "$@"; PROJECTS="$2"; PROJECTS_SET=1; shift 2 ;;
    --ledger)   need_val "$@"; LEDGER="$2"; shift 2 ;;
    --store)    need_val "$@"; STORE="$2"; shift 2 ;;
    --range)    need_val "$@"; RANGE="$2"; shift 2 ;;
    --tickets)  need_val "$@"; TICKETS="$2"; shift 2 ;;
    --since)    need_val "$@"; SINCE="$2"; shift 2 ;;
    --handover-dir) need_val "$@"; HANDOVER_ROOT="$2"; shift 2 ;;
    --verdict-ledger) need_val "$@"; VERDICT_LEDGER="$2"; shift 2 ;;
    --repo)     need_val "$@"; REPO="$2"; shift 2 ;;
    --gh)       need_val "$@"; GH="$2"; shift 2 ;;
    --budget-seconds) need_val "$@"; BUDGET="$2"; shift 2 ;;
    --max-windows)    need_val "$@"; MAXWIN="$2"; shift 2 ;;
    --max-units-per-commit) need_val "$@"; MAXUNITS="$2"; shift 2 ;;
    --print)    PRINT=1; shift ;;
    *) die "unknown argument: $1" ;;
  esac
done
[[ "$BUDGET" =~ ^[0-9]+$ ]] || die "--budget-seconds must be a whole number of seconds (0 = no bound): $BUDGET"
[[ "$MAXWIN" =~ ^[0-9]+$ ]] || die "--max-windows must be a whole number (0 = no limit): $MAXWIN"
[[ "$MAXUNITS" =~ ^[0-9]+$ ]] || die "--max-units-per-commit must be a whole number (0 = one commit per day): $MAXUNITS"

if [ -n "$GH" ] && [ -z "$REPO" ]; then die "--gh needs --repo"; fi
if [ -n "$REPO" ]; then
  [[ "$REPO" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || die "--repo must be OWNER/NAME: $REPO"
  [ -n "$GH" ] || GH="gh"
  command -v "$GH" >/dev/null 2>&1 || die "gh not found or not executable (one path, no arguments): $GH"
fi

if [ "$PROJECTS_SET" = 1 ]; then
  if [ ! -d "$PROJECTS" ] || [ ! -r "$PROJECTS" ]; then die "--projects is not a readable directory: $PROJECTS"; fi
elif [ ! -d "$PROJECTS" ]; then
  echo "usage-compute: note: default projects dir absent ($PROJECTS); no sessions" >&2
  PROJECTS=""
fi
if [ -n "$LEDGER" ]; then
  if [ ! -f "$LEDGER" ] || [ ! -r "$LEDGER" ]; then die "--ledger is not a readable file: $LEDGER"; fi
else
  LEDGER="$(git rev-parse --git-common-dir 2>/dev/null || true)/cr-critic-scores.jsonl"
  [ -f "$LEDGER" ] || echo "usage-compute: note: default CR ledger absent ($LEDGER); no CR data" >&2
fi

SEL='{}'
if [ -n "$RANGE" ] && [ -n "$TICKETS" ]; then die "--range and --tickets are exclusive"; fi
if [ -n "$RANGE" ]; then
  if ! [[ "$RANGE" =~ ^([A-Z][A-Z0-9]*)-([0-9]+)\.\.([A-Z][A-Z0-9]*)-([0-9]+)$ ]] \
    || [ "${BASH_REMATCH[1]}" != "${BASH_REMATCH[3]}" ]; then
    die "--range must be KEY-a..KEY-b with one key prefix: $RANGE"
  fi
  SEL="$(jq -nc --arg p "${BASH_REMATCH[1]}" --argjson lo "${BASH_REMATCH[2]}" --argjson hi "${BASH_REMATCH[4]}" '{prefix:$p,lo:$lo,hi:$hi}')"
elif [ -n "$TICKETS" ]; then
  if ! jq -ne --arg l "$TICKETS" '($l | split(",") | length > 0 and all(.[]; test("^[A-Z][A-Z0-9]*-[0-9]+$")))' >/dev/null; then
    die "--tickets must be comma-separated KEY-n entries: $TICKETS"
  fi
  SEL="$(jq -nc --arg l "$TICKETS" '{list: ($l | split(","))}')"
fi

# shellcheck source=../lib/resolve-node.sh
. "$HERE/../lib/resolve-node.sh" || exit 1
NODE="$(resolve_node)" || die "node is required for the phase-cost pass and was not found (PATH, well-known locations, nvm, fnm)"

renice -n 19 -p $$ >/dev/null 2>&1 || true
if command -v ionice >/dev/null 2>&1; then ionice -c3 -p $$ >/dev/null 2>&1 || true; fi

WORK="$(tmpdir)"
trap 'rm -rf "$WORK"' EXIT
[ -n "$PROJECTS" ] || { PROJECTS="$WORK/noprojects"; mkdir "$PROJECTS"; }
PROJECTS="$(cd "$PROJECTS" && pwd)" || die "cannot enter $PROJECTS"

LEDGER_REGISTRY="${HIMMEL_LEDGER_REGISTRY:-$HERE/../observability/ledgers.json}"
canon_path() {
  local p="$1" n=0 t d
  while [ -L "$p" ]; do
    n=$((n + 1)); [ "$n" -le 40 ] || return 1
    t="$(readlink "$p")" || return 1
    case "$t" in /*) p="$t" ;; *) p="$(dirname "$p")/$t" ;; esac
  done
  [ "$n" -eq 0 ] || [ -e "$p" ] || return 1
  d="$(cd "$(dirname "$p")" 2>/dev/null && pwd -P)" || return 1
  printf '%s/%s\n' "$d" "$(basename "$p")"
}
CF="$STORE/records.jsonl"; CD="$STORE"
recover_compaction() {
  [ -e "$CF.journal.json" ] || return 0
  HIMMEL_USAGE_STORE="$STORE" "$NODE" "$HERE/../observability/compact-ledgers.mjs" --registry "$LEDGER_REGISTRY" --id usage-records --recover >&2 \
    || die "an interrupted compaction journal for $CF did not recover; refusing to append"
}
if [ "$PRINT" != 1 ]; then
  mkdir -p "$STORE"
  CF="$(canon_path "$STORE/records.jsonl")" || die "$STORE/records.jsonl is a dangling or looping symlink"
  CD="$(dirname "$CF")"
  recover_compaction
  LOCK="$CD/.lock"; n=0
  tries=600
  # prim-ok: readers share this directory lock and PID claim; preserve the 300-second deadline.
  until mkdir "$LOCK" 2>/dev/null && ( set -C; : > "$LOCK/pid" ) 2>/dev/null; do
    n=$((n + 1))
    if [ "$n" -ge "$tries" ]; then
      owner="owner unknown"; op="$(cat "$LOCK/pid" 2>/dev/null || true)"
      if [[ "$op" =~ ^[0-9]+$ ]]; then
        if ps -p "$op" >/dev/null 2>&1; then owner="owner pid $op, running"; else owner="owner pid $op, not running"; fi
      fi
      die "store locked: $LOCK ($owner; remove it with rm -r if no run is active)"
    fi
    sleep 0.5
  done
  trap 'rm -f "$LOCK/pid"; rmdir "$LOCK" 2>/dev/null || true; rm -rf "$WORK"' EXIT
  printf '%s\n' "$$" >| "$LOCK/pid" || die "cannot write the lock owner for $LOCK"
  [ ! -e "$CF.journal.json" ] || die "a compaction journal appeared for $CF; rerun to recover it"
  if command -v flock >/dev/null 2>&1; then
    COLLECT_LOCK="$CF.collect.lock"
    exec 9>>"$COLLECT_LOCK" || die "cannot open $COLLECT_LOCK"
    # prim-ok: shares the kernel collect lock the ledger archive engine takes; prim.sh has no fd-held primitive.
    flock -w 300 9 || die "store collect lock busy: $COLLECT_LOCK"
  fi
fi
trap 'exit 130' INT TERM HUP

: > "$WORK/ledger.jsonl"
[ ! -f "$LEDGER" ] || cp "$LEDGER" "$WORK/ledger.jsonl" || die "cannot read ledger: $LEDGER"
echo '[]' > "$WORK/intervals.json"
if [ -f "$VERDICT_LEDGER" ]; then
  # shellcheck disable=SC2016  # jq's own $vars
  jq -Rn '[inputs | fromjson? | select(type == "object") | { t: (try (.ts | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601) catch null), a: (if ((.account // "") | tostring | test("^[0-9a-f]{16}$")) then .account else "?" end) } | select(.t != null)]
    | sort_by(.t) | reduce .[] as $r ([]; if length > 0 and .[-1].a == $r.a then . else . + [{ a: $r.a, from: $r.t }] end)
    | . as $runs | [ range(0; length) as $i | $runs[$i] | select(.a != "?") | [.from, ($runs[$i + 1].from // null), .a] ]' "$VERDICT_LEDGER" > "$WORK/intervals.json" \
    || die "cannot read the verdict ledger: $VERDICT_LEDGER"
fi

# shellcheck disable=SC2016  # jq's own $vars
BASE_PROGRAM='
def tk($s): ($s // "" | ascii_upcase | [match("[A-Z][A-Z0-9]*-[0-9]+"; "g").string][0]);
def keyof($s): ([$s | capture("^(?<k>[A-Z][A-Z0-9]*-[0-9]+)").k] | .[0]);
def num($k): ($k | capture("-(?<n>[0-9]+)$").n | tonumber);
def selected($k):
  if $sel.list then ($sel.list | index($k)) != null
  elif $sel.prefix then ($k | startswith($sel.prefix + "-")) and (num($k) >= $sel.lo) and (num($k) <= $sel.hi)
  else true end;
def zero: {turns:0,input:0,cache_read:0,cache_create:0,output:0,sub_turns:0,sub_input:0,sub_cache_read:0,sub_cache_create:0,sub_output:0};
def addz($a; $b): reduce (zero | keys[]) as $f ($a; .[$f] += ($b[$f] // 0));

( [ $table | split("\n")[]
    | select(startswith("| ") and (startswith("| session |") | not) and (startswith("| **total") | not))
    | .[2:-2] | split(" | ")
    | { name: .[0], n: (.[3]|tonumber), i: (.[4]|tonumber), cr: (.[5]|tonumber), cc: (.[6]|tonumber), o: (.[7]|tonumber) } ]
  | reduce .[] as $r ({};
      ($r.name | endswith(" (subagents)")) as $sub
      | ($r.name | sub(" \\(subagents\\)$"; "")) as $nm
      | .[$nm] = ((.[$nm] // zero)
          | if $sub then (.sub_turns += $r.n | .sub_input += $r.i | .sub_cache_read += $r.cr | .sub_cache_create += $r.cc | .sub_output += $r.o)
            else (.turns += $r.n | .input += $r.i | .cache_read += $r.cr | .cache_create += $r.cc | .output += $r.o) end))
  | to_entries
  | map(. as $e | $e.key as $name
        | (if ($name | test("-N[0-9]+[a-z]?-") | not) and (($name | test("console"; "i")) or ($name | test("-chief$"))) then "console" elif ($name | test("judge"; "i")) then "judge" else "leg" end) as $kind
        | (keyof($name)) as $k
        | ({name: $name, kind: $kind, leg_kind: (if $kind == "leg" then ($kinds[0][$name] // null) else null end), ticket: (if $k != null then $k elif $kind == "console" then "_chief" else "_unattributed" end)} + $e.value))
) as $sessions

| ( [ $ledger[] ] ) as $L
| ( reduce ($L[] | select(.kind == "finding")) as $f ({};
      ($f.head + "|" + $f.finding_id) as $key
      | if has($key) then . else .[$key] = {ticket: tk($f.branch), verdict: ($f.verdict // "")} end) ) as $f0
| ( reduce ($L[] | select(.kind == "amend")) as $a ($f0;
      ($a.target_head + "|" + $a.finding_id) as $key
      | if has($key) and ($a.set.verdict != null) then .[$key].verdict = $a.set.verdict else . end) ) as $fin
| ( [ $L[] | select(.kind == "finding" or .kind == "avail" or .kind == "score" or .kind == "usage")
      | select(.kind != "avail" or .status == "ok")
      | select(tk(.branch) != null) | {t: tk(.branch), head: .head, est: (if .kind == "usage" then (.est_total_tokens // 0) else 0 end)} ]
    | group_by(.t) | map({key: .[0].t, value: {rounds: ([.[].head] | unique | length), est_tokens: ([.[].est] | add)}}) | from_entries ) as $crt

| ( ([$sessions[] | select(.ticket | startswith("_") | not) | .ticket] + [$crt | keys[]]) | unique | map(select(selected(.))) ) as $tickets
| ( $tickets + ["_chief", "_unattributed"] ) as $all
| ($sessions | group_by(.ticket) | map({key: .[0].ticket, value: .}) | from_entries) as $byT
| ([ $fin[] | select(.ticket != null) ] | group_by(.ticket) | map({key: .[0].ticket, value: map(if .verdict == "" then "open" else .verdict end)}) | from_entries) as $vT
| [ $all[] as $t
    | (($byT[$t] // []) | sort_by(.name)) as $ss
    | select(($ss | length) > 0 or ($crt[$t] != null))
    | def tot($kind): reduce ($ss[] | select(.kind == $kind)) as $s (zero; addz(.; $s));
      def totk($lk): reduce ($ss[] | select(.kind == "leg" and .leg_kind == $lk)) as $s (zero; addz(.; $s));
      ( ($vT[$t] // [])
        | group_by(.) | map({key: .[0], value: length}) | from_entries ) as $fc
      | { schema: 1, ticket: $t,
          legs: ($ss | map(del(.ticket))),
          totals: {leg: tot("leg"), design: totk("design"), build: totk("build"), console: tot("console"), judge: tot("judge")},
          cr: {rounds: ($crt[$t].rounds // 0), findings: $fc, est_tokens: ($crt[$t].est_tokens // 0)} } ]
'

gh_json() {
  local out
  if ! out="$("$GH" "$@" 2>"$WORK/gh.err")"; then
    die "gh $1 $2 failed: $(head -c 200 "$WORK/gh.err" | tr '\n' ' ')"
  fi
  printf '%s' "$out"
}

# shellcheck disable=SC2016  # jq's own $vars
join_ticket() {
  local t="$1" prs mine branches b runs all="[]" n
  prs="$(gh_json pr list -R "$REPO" --search "$t in:title" --state all --json number,state,title,headRefName --limit 100)"
  jq -e 'type == "array" and all(.[]; (.number | type == "number") and (.state | IN("OPEN","CLOSED","MERGED")) and (.title | type == "string") and (.headRefName | type == "string" and length > 0 and (startswith("-") | not)))' <<<"$prs" >/dev/null 2>&1 \
    || die "gh pr list returned an unexpected shape for $t"
  [ "$(jq 'length' <<<"$prs")" -lt 100 ] || die "gh pr list hit its 100-row limit for $t; refusing a truncated join"
  mine="$(jq -c --arg t "$t" '[.[] | select(.title | test("(^|[^A-Z0-9])" + $t + "($|[^A-Z0-9])"; "i"))]' <<<"$prs")"
  if [ "$(jq 'length' <<<"$mine")" = 0 ]; then
    PRJ='{"state":"none"}'; CIJ='{"state":"no-pr"}'; return 0
  fi
  PRJ="$(jq -c '{state: "found", numbers: ([.[].number] | sort), merged: ([.[] | select(.state == "MERGED")] | length), open: ([.[] | select(.state == "OPEN")] | length), closed: ([.[] | select(.state == "CLOSED")] | length)}' <<<"$mine")"
  branches="$(jq -r '[.[].headRefName] | unique | .[]' <<<"$mine")"
  while IFS= read -r b; do
    runs="$(gh_json run list -R "$REPO" --branch "$b" --limit 100 --json databaseId,status,conclusion,createdAt,startedAt,updatedAt)"
    jq -e 'type == "array" and all(.[]; (.databaseId | type == "number") and (.status | IN("queued","in_progress","completed","waiting","requested","pending")) and (.createdAt | type == "string") and (.updatedAt | type == "string") and (.startedAt == null or (.startedAt | type == "string")))' <<<"$runs" >/dev/null 2>&1 \
      || die "gh run list returned an unexpected shape for $t on $b"
    n="$(jq 'length' <<<"$runs")"
    [ "$n" -lt 100 ] || die "gh run list hit its 100-row limit for $t on $b; refusing a truncated join"
    all="$(jq -c --argjson r "$runs" '. + $r' <<<"$all")"
  done <<<"$branches"
  CIJ="$(jq -c 'unique_by(.databaseId) | [.[] | select(.status == "completed")] as $c
    | (if ($c | length) == 0 then "none" elif all($c[]; .startedAt != null) then "startedAt" else "createdAt" end) as $b
    | [$c[] | (.updatedAt | fromdateiso8601) - ((if $b == "startedAt" then .startedAt else .createdAt end) | fromdateiso8601)] as $d
    | if any($d[]; . < 0) then error("negative ci duration") else . end
    | {state: "found", runs: 0, completed: ($c | length), basis: $b, secs: ($d | add // 0)}' <<<"$all")" || die "cannot compute ci seconds for $t"
  CIJ="$(jq -c --argjson n "$(jq 'unique_by(.databaseId) | length' <<<"$all")" '.runs = $n' <<<"$CIJ")"
}

LEG_KINDS_PY='
import importlib.util, json, os, sys
root, names_file, gen_briefs = sys.argv[1:4]
with open(names_file, encoding="utf-8") as f:
    want = {ln.rstrip("\n") for ln in f if ln.strip()}
best = {}
rootdepth = root.rstrip("/").count("/")
for d, dirs, files in os.walk(root):
    if d.rstrip("/").count("/") - rootdepth >= 5:
        dirs[:] = []
    for fn in files:
        b = fn[:-3]
        p = os.path.join(d, fn)
        if fn.endswith(".md") and b in want and not os.path.islink(p) and (b not in best or p < best[b]):
            best[b] = p
spec = importlib.util.spec_from_file_location("gen_briefs", gen_briefs)
gb = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gb)
kinds = {}
for name, doc in best.items():
    try:
        k = gb.writer_keys_of_doc(doc).get("leg_kind")
    except (SystemExit, Exception):
        continue
    if k in ("design", "build"):
        kinds[name] = k
json.dump(kinds, sys.stdout, sort_keys=True)
'

read_kinds() {
  echo '{}' > "$WORK/kinds.json"
  [ -f "$CF" ] || return 0
  { env LC_ALL=C grep -a '"leg_kind":' "$CF" || [ $? -eq 1 ]; } \
    | jq -c 'select(.legs != null) | .legs[] | {key: .name, value: .leg_kind}' 2>/dev/null \
    | jq -sc 'from_entries | with_entries(select(.value != null))' > "$WORK/kinds.json" || die "cannot read the stored leg kinds in $CF"
}

leg_kinds() {
  echo '{}' > "$WORK/kinds.json"
  if [ -z "$HANDOVER_ROOT" ] || [ ! -d "$HANDOVER_ROOT" ]; then
    if [ "$PRINT" != 1 ] && [ "$(record_stamp)" = "$KNOWN" ]; then
      jq -c '.kinds' "$WORK/ck-new.json" > "$WORK/kinds.json" || die "cannot read the saved leg kinds"
    else read_kinds; fi
    return 0
  fi
  [ -f "$GEN_BRIEFS" ] && command -v python3 >/dev/null 2>&1 || return 0
  # shellcheck disable=SC2016  # jq's own $vars
  jq -Rr 'select(startswith("| ") and (startswith("| session |") | not) and (startswith("| **total") | not)) | .[2:-2] | split(" | ") | .[0] | sub(" \\(subagents\\)$"; "")' "$WORK/bank.md" | LC_ALL=C sort -u > "$WORK/leg-names.txt"
  [ -s "$WORK/leg-names.txt" ] || return 0
  PY_ARMOR_TIMEOUT=120 py_armor_capture -I -B -c "$LEG_KINDS_PY" "$HANDOVER_ROOT" "$WORK/leg-names.txt" "$GEN_BRIEFS" 2>/dev/null || return 0
  printf '%s\n' "$PY_ARMOR_OUT" | jq -c . > "$WORK/kinds.json" 2>/dev/null || echo '{}' > "$WORK/kinds.json"
}

build_tickets() {
  jq -r '[.units[].rows[]] | join("\n")' "$1" > "$WORK/bank.md"
  leg_kinds
  jq -n -S --rawfile table "$WORK/bank.md" --slurpfile ledger "$WORK/ledger.jsonl" --argjson sel "$SEL" --slurpfile kinds "$WORK/kinds.json" \
    "$BASE_PROGRAM" > "$WORK/base.json"
  if [ -n "$TICKETS" ] && [ "$(jq '[.[] | select(.ticket | startswith("_") | not)] | length' "$WORK/base.json")" = 0 ]; then die "--tickets matched no session or CR row: $TICKETS"; fi
  jq -cS '.[]' "$WORK/base.json" > "$WORK/recs.jsonl"
  : > "$WORK/recs2.jsonl"; : > "$WORK/digests"
  local t rec
  while IFS= read -r rec <&4; do
    if [ -n "$REPO" ]; then
      t="$(jq -r .ticket <<<"$rec")"
      if [ "${t#_}" = "$t" ]; then
        join_ticket "$t"
        rec="$(printf '%s' "$rec" | jq -cS --argjson pr "$PRJ" --argjson ci "$CIJ" '. + {pr: $pr, ci: $ci}')"
      fi
    fi
    printf '%s\n' "$rec" >> "$WORK/recs2.jsonl"
    if command -v sha256sum >/dev/null 2>&1; then printf '%s' "$rec" | sha256sum | cut -d' ' -f1 >> "$WORK/digests"
    else printf '%s' "$rec" | shasum -a 256 | cut -d' ' -f1 >> "$WORK/digests"; fi
  done 4< "$WORK/recs.jsonl"
  # shellcheck disable=SC2016  # jq's own $vars
  jq -cS -n --rawfile d "$WORK/digests" '($d | split("\n")) as $ds | foreach inputs as $r (-1; . + 1; $r + {digest: $ds[.]})' \
    "$WORK/recs2.jsonl" > "$WORK/records.jsonl" || die "cannot attach the record digests"
}

PRICES_TSV="$HERE/../lanes/lib/model-prices.tsv"
[ -r "$PRICES_TSV" ] || die "price table not readable: $PRICES_TSV"

if [ "$PRINT" = 1 ]; then CK="$WORK/ck"; PSTATE="$WORK/phase-state"; else CK="$STORE"; PSTATE="$STORE/phase-cost-state"; fi
EMDIR="$PSTATE/emitted"
CHECKPOINT="$CK/build-checkpoint.json"
FILE="$STORE/records.jsonl"
mkdir -p "$CK" "$EMDIR"

put() {
  if ! cp "$1" "${2%/*}/.${2##*/}.new" || ! mv "${2%/*}/.${2##*/}.new" "$2"; then die "cannot save $2"; fi
}

if stat -L -c '%s' / >/dev/null 2>&1; then RFMT=(-L -c '%s %d %i %y %z'); else RFMT=(-L -f '%z %d %i %Fm %Fc'); fi
KNOWN=""; ROUTE_SAVE=0
STAMP=""
[ "$PRINT" = 1 ] || STAMP="$(cd "$STORE" && pwd -P).record-stamp"
record_stamp() {
  if [ -f "$FILE" ]; then stat "${RFMT[@]}" "$FILE"; else echo "0 absent"; fi
  if [ -f "$CHECKPOINT" ] && [ -f "$STORE/route-call-state.json" ]; then
    stat "${RFMT[@]}" "$CHECKPOINT" "$STORE/route-call-state.json"
  fi
}
saved_map() {
  jq -es "length == 1 and (.[0] | $1 | type == \"object\" and all(.[]; type == \"string\"))" "$2" >/dev/null 2>&1
}
read_routes() {
  if [ -f "$FILE" ]; then
    # shellcheck disable=SC2016  # jq's own $vars
    { env LC_ALL=C grep -a '"kind":"route-call"' "$FILE" || [ $? -eq 1 ]; } \
      | jq -cn 'reduce (inputs | select(.kind == "route-call")) as $r ({}; .[$r.session + "|" + $r.tool_use_id] = ($r | tojson))' > "$WORK/rlast.json" \
      || die "cannot read the stored route-call rows in $FILE"
  else echo '{}' > "$WORK/rlast.json"; fi
}
read_digests() {
  if [ -f "$FILE" ]; then
    # shellcheck disable=SC2016  # jq's own $vars
    { env LC_ALL=C grep -a '"digest"' "$FILE" || [ $? -eq 1 ]; } \
      | jq -cn 'reduce (inputs | select(.ticket != null and .digest != null)) as $r ({}; .[$r.ticket] = $r.digest)' > "$WORK/last.json" \
      || die "cannot read the stored digests in $FILE"
  else echo '{}' > "$WORK/last.json"; fi
}
keep_state() {
  [ "$PRINT" != 1 ] || return 0
  if [ -s "$WORK/tappend.jsonl" ]; then
    # shellcheck disable=SC2016  # jq's own $vars
    jq --slurpfile a "$WORK/tappend.jsonl" '.digests += ($a | map({ key: .ticket, value: .digest }) | from_entries)
      | reduce ($a[] | .legs[]?) as $l (.; if $l.leg_kind == null then del(.kinds[$l.name]) else .kinds[$l.name] = $l.leg_kind end)' "$WORK/ck-new.json" > "$WORK/ck-tmp.json" \
      || die "cannot keep the stored digests"
    mv "$WORK/ck-tmp.json" "$WORK/ck-new.json" || die "cannot install the updated ticket digests"
  fi
  if [ -s "$WORK/rrows.jsonl" ]; then
    # shellcheck disable=SC2016  # jq's own $vars
    jq -c --slurpfile n "$WORK/rrows.jsonl" '. + ($n | map({ key: (.session + "|" + .tool_use_id), value: tojson }) | from_entries)' "$WORK/rlast.json" > "$WORK/rlast.tmp" \
      || die "cannot keep the stored route-call rows"
    mv "$WORK/rlast.tmp" "$WORK/rlast.json" || die "cannot install the updated route-call rows"
    ROUTE_SAVE=1
  fi
}
apply_commit() {
  local c="$CD/.commit" base cur len p st original="$KNOWN" dev ino
  base="$(cat "$c/base")"
  if [ ! -f "$FILE" ]; then
    : >> "$FILE"
    if [ "${KNOWN%%$'\n'*}" = "0 absent" ]; then original="$(stat "${RFMT[@]}" "$FILE")"; fi
  fi
  cur="$(wc -c < "$FILE" | tr -d ' ')"; len="$(wc -c < "$c/append.jsonl" | tr -d ' ')"
  if [ "$cur" -lt "$base" ] || [ "$cur" -gt $((base + len)) ]; then
    die "$FILE is $cur bytes, outside the pending commit's $base + $len; refusing to apply $c"
  fi
  rm -f "$STAMP" 2>/dev/null || true
  [ "$cur" -eq $((base + len)) ] || tail -c +$((cur - base + 1)) "$c/append.jsonl" >> "$FILE" || die "cannot append to $FILE"
  for p in "$c"/states/*.json; do [ ! -f "$p" ] || put "$p" "$PSTATE/${p##*/}"; done
  for p in "$c"/emitted/*.json; do [ ! -f "$p" ] || put "$p" "$EMDIR/${p##*/}"; done
  [ ! -f "$c/route-call-state.json" ] || put "$c/route-call-state.json" "$STORE/route-call-state.json"
  put "$c/checkpoint.json" "$CHECKPOINT"
  [ ! -f "$c/copies-counted-until" ] || put "$c/copies-counted-until" "$CK/copies-counted-until"
  if [ -f "$c/trusted" ]; then
    st="$(record_stamp)"
    read -r _ dev ino _ <<< "$original"
    if [[ "$st" == "$((base + len)) $dev $ino "* ]]; then
      printf '%s\n' "$st" > "$c/record-stamp"
      if [ ! -e "$STAMP" ] && mv "$c/record-stamp" "$STAMP" 2>/dev/null; then KNOWN="$st"; fi
    fi
  fi
  mv "$c" "$CD/.commit.done" || die "cannot retire the applied commit $c"
  rm -rf "$CD/.commit.done"
}
commit() {
  local s="$CD/.commit.new"
  if [ "$PRINT" = 1 ]; then
    cat "$WORK/append.jsonl" >> "$WORK/print.jsonl"
    cp -R "$WORK/wst/." "$PSTATE/"; cp -R "$WORK/wem/." "$EMDIR/"
    cp "$WORK/ck-new.json" "$CHECKPOINT"; return 0
  fi
  rm -rf "$s"; mkdir -p "$s/emitted" "$s/states"
  cp "$WORK/append.jsonl" "$s/append.jsonl"; cp "$WORK/ck-new.json" "$s/checkpoint.json"
  cp -R "$WORK/wst/." "$s/states/"; cp -R "$WORK/wem/." "$s/emitted/"
  if [ -f "$FILE" ]; then wc -c < "$FILE" | tr -d ' ' > "$s/base"; else echo 0 > "$s/base"; fi
  [ "$ROUTE_SAVE" != 1 ] || cp "$WORK/rlast.json" "$s/route-call-state.json"
  [ "$(record_stamp)" != "$KNOWN" ] || : > "$s/trusted"
  mv "$s" "$CD/.commit" || die "cannot stage the window commit"
  apply_commit
  ROUTE_SAVE=0
}
if [ "$PRINT" != 1 ]; then
  rm -rf "$CD/.commit.new" "$CD/.commit.done"
  if [ -d "$CD/.commit" ]; then rm -f "$CD/.commit/trusted"; apply_commit; echo "usage-compute: note: applied the commit a stopped run left" >&2; fi
  if [ ! -f "$CK/copies-counted-until" ]; then
    { if [ -s "$FILE" ]; then date +%F; else echo 0000-00-00; fi; } > "$WORK/until" && put "$WORK/until" "$CK/copies-counted-until"
  fi
fi

if [ -f "$CHECKPOINT" ]; then cp "$CHECKPOINT" "$WORK/ck-in.json"; else echo '{"schema":1,"since":"","units":{}}' > "$WORK/ck-in.json"; fi
jq -c --arg s "$SINCE" 'if .since != $s then {schema: 1, since: $s, units: {}} + (if has("digests") then {digests} else {} end) + (if has("kinds") then {kinds} else {} end) else . end' "$WORK/ck-in.json" > "$WORK/ck-tmp.json" \
  || die "cannot read the checkpoint $CHECKPOINT"
mv "$WORK/ck-tmp.json" "$WORK/ck-in.json"

shopt -s nullglob
TFILES=("$PROJECTS"/*/*.jsonl "$PROJECTS"/*/*/subagents/*.jsonl)
shopt -u nullglob
: > "$WORK/inv.txt"
if [ "${#TFILES[@]}" -gt 0 ]; then
  if stat -L -c '%s' / >/dev/null 2>&1; then SFMT=(-L -c '%s %Y %n'); else SFMT=(-L -f '%z %m %N'); fi
  if ! printf '%s\0' "${TFILES[@]}" | xargs -0 stat "${SFMT[@]}" > "$WORK/inv.txt"; then
    printf '%s\n' "${TFILES[@]}" | { grep -vxF -f <(cut -d' ' -f3- "$WORK/inv.txt") || [ $? -eq 1 ]; } > "$WORK/unsized.txt" \
      || die "cannot read the transcripts' sizes"
    while IFS= read -r f; do
      d="${f%/*}"
      while [ -n "$d" ] && [ ! -d "$d" ]; do d="${d%/*}"; done
      if [ -e "$f" ] || [ -L "$f" ] || [ ! -x "${d:-/}" ]; then die "cannot read the transcripts' sizes: $f"; fi
    done < "$WORK/unsized.txt"
  fi
fi
# shellcheck disable=SC2016  # jq's own $vars
jq -nRc --slurpfile ck "$WORK/ck-in.json" --arg root "$PROJECTS" --argjson cap "$MAXUNITS" --argjson single "$([ "$PRINT" = 1 ] || [ -n "$REPO" ] && echo true || echo false)" '
def ukey: if test("^[A-Za-z0-9.-][A-Za-z0-9._-]{0,99}$") then . else null end;
[ inputs | capture("^(?<s>[0-9]+) (?<m>[0-9]+) (?<p>.*)$")
  | (.p | ltrimstr($root + "/")) as $rel | ($rel | split("/")) as $c
  | { rel: $rel, size: (.s | tonumber), m: (.m | tonumber), slug: $c[0],
      sub: (($c | length) == 4), unit: (if ($c | length) == 4 then $c[1] else ($c[1] | sub("\\.jsonl$"; "")) end) } ]
| group_by(.unit)
| map( . as $fs | ($fs | map(.slug) | unique) as $slugs
    | { unit: $fs[0].unit, ukey: ($fs[0].unit | ukey), fp: "\($fs | length):\($fs | map(.size) | add)",
        day: ($fs | map(.m) | max | localtime | strftime("%Y-%m-%d")),
        files: ($fs | sort_by(.rel) | map(. as $f | { rel, sub, j: ($slugs | index($f.slug)) })) } ) as $units
| ($ck[0].units) as $done
| [ $units[] | select($done[.unit].fp != .fp) ] as $dirty
| (($done | keys) - ($units | map(.unit))) as $gone
| ( if $single then [ { day: "all", units: ($dirty | sort_by(.unit)) } | select((.units | length) > 0) ]
    else ($dirty | group_by(.day) | reverse
          | map({ day: .[0].day, units: sort_by(.unit) }
                | if $cap > 0 then . as $w | [ range(0; ($w.units | length); $cap) as $i | { day: $w.day, units: $w.units[$i:$i + $cap] } ] else [.] end)
          | add // []) end ) as $wins
| ( if ($wins | length) == 0 and ($gone | length) > 0 then [ { day: "removed", units: [] } ] else $wins end )
| to_entries[] | .value + { gone: (if .key == 0 then $gone else [] end) }' "$WORK/inv.txt" > "$WORK/windows.jsonl" \
  || die "cannot plan the windows"

RLEDGER="${HIMMEL_ROUTE_LEDGER:-$STORE/route-ledger.jsonl}"
RLAUNCH="${HIMMELCTL_CACHE_DIR:-${HOME}/.claude/himmel}/launch-logs"
RAGENTS="${HIMMEL_AGENTS_DIR:-$HERE/../../.claude/agents}"
echo '{"by_tool":{},"by_route":{}}' > "$WORK/rj-ledger.json"
if [ -f "$RLEDGER" ]; then
  # shellcheck disable=SC2016  # jq's own $vars
  jq -Rn '[inputs | fromjson? | select(type == "object" and .event == "ask" and (.route_id | type) == "string")] as $a
    | { by_tool: ($a | map(select((.tool_use_id // "") != "") | { key: .tool_use_id, value: { route_id, rule, model, effort } }) | from_entries),
        by_route: ($a | map({ key: .route_id, value: { rule, model, effort } }) | from_entries) }' "$RLEDGER" > "$WORK/rj-ledger.json" \
    || die "cannot read the route ledger $RLEDGER"
fi
{ cat "$RLAUNCH"/*.log 2>/dev/null || true; } > "$WORK/rj-launch.log"
echo '{}' > "$WORK/rj-launch.json"
[ ! -s "$WORK/rj-launch.log" ] || jq -Rn '[inputs | select(test("session_id=[0-9a-f-]{36}"))
  | { role: (if test("^headed-arm-worker: profile=release-manager .* role=worker ") then "release-manager"
               elif test("^headed-arm-worker: profile=lane-review .* role=worker ") then "critic"
               elif test("^headed-arm(-worker)?: ") then (capture(" role=(?<r>chief|worker|judge|critic|release-manager)( |$)").r // null) else null end),
      sid: capture("session_id=(?<s>[0-9a-f-]{36})").s, route_id: (capture("route_id=(?<r>[0-9a-f]{12}|none)").r // "none"),
      asked_effort: (capture("asked_effort=(?<e>[a-z]+)").e // null), launched: (capture(" launched=(?<t>[0-9TZ:-]+)").t // null), model: (capture(" model=(?<m>[^ ]+)").m // null) }]
  | reduce .[] as $r ({}; .[$r.sid] = $r)' "$WORK/rj-launch.log" > "$WORK/rj-launch.json" || die "cannot read the launch records in $RLAUNCH"
: > "$WORK/pins.tsv"
for p in "$RAGENTS"/*.md; do
  [ -f "$p" ] || continue
  pm=""; pe=""; pin=0
  while IFS= read -r pl || [ -n "$pl" ]; do
    if [ "$pl" = "---" ]; then pin=$((pin + 1)); [ "$pin" -lt 2 ] || break; continue; fi
    [ "$pin" = 1 ] || continue
    case "$pl" in model:*) pm="${pl#model:}" ;; effort:*) pe="${pl#effort:}" ;; esac
  done < "$p"
  p="${p##*/}"; pm=${pm//[ $'\r']/}; pe=${pe//[ $'\r']/}
  printf '%s\t%s\t%s\n' "${p%.md}" "$pm" "$pe" >> "$WORK/pins.tsv"
done
jq -Rn '[inputs | split("\t") | { key: .[0], value: { m: (if .[1] == "" then null else .[1] end), e: (if .[2] == "" then null else .[2] end) } }] | from_entries' \
  "$WORK/pins.tsv" > "$WORK/rj-pins.json" || die "cannot read the agent definitions in $RAGENTS"
echo '{}' > "$WORK/rlast.json"
if [ "$PRINT" != 1 ]; then
  KNOWN="$(record_stamp)"; saved=0
  if [ -f "$STAMP" ] && [ ! -L "$STAMP" ] && [ "$(cat "$STAMP")" = "$KNOWN" ]; then saved=1; fi
  if [ "$saved" = 1 ] && saved_map . "$STORE/route-call-state.json"; then
    cp "$STORE/route-call-state.json" "$WORK/rlast.json"
  else
    read_routes; ROUTE_SAVE=1
  fi
  if [ "$saved" != 1 ] || ! saved_map .digests "$WORK/ck-in.json"; then
    read_digests
    # shellcheck disable=SC2016  # jq's own $vars
    jq -c --slurpfile d "$WORK/last.json" '.digests = $d[0]' "$WORK/ck-in.json" > "$WORK/ck-tmp.json" || die "cannot keep the stored digests"
    mv "$WORK/ck-tmp.json" "$WORK/ck-in.json"
  fi
  if [ "$saved" != 1 ] || ! saved_map .kinds "$WORK/ck-in.json"; then
    read_kinds
    # shellcheck disable=SC2016  # jq's own $vars
    jq -c --slurpfile k "$WORK/kinds.json" '.kinds = $k[0]' "$WORK/ck-in.json" > "$WORK/ck-tmp.json" || die "cannot keep the stored leg kinds"
    mv "$WORK/ck-tmp.json" "$WORK/ck-in.json"
  fi
fi

# shellcheck disable=SC2016  # jq's own $vars
ROUTE_ROWS_JQ='
def lc: ascii_downcase;
def drift($am; $ae; $em; $ee):
  if $em == "unknown" or ($ae != null and $ee == "unknown") then "unknown"
  elif $am == null and $ae == null then "unasked"
  else (($am != null) and (($em | lc | contains($am | lc)) | not)) as $md
    | (($ae != null) and ($ee != $ae)) as $ed
    | if $md and $ed then "both" elif $md then "model" elif $ed then "effort" else "none" end end;
def tier: lc | if contains("haiku") then "haiku" elif contains("sonnet") then "sonnet" elif contains("opus") then "opus" elif contains("fable") then "fable" else null end;
def rank: { haiku: 1, sonnet: 2, opus: 3, fable: 4 }[.];
def pin_drift($pt; $em):
  ($em | if . == "unknown" then null else tier end) as $et
  | if $pt == null or $et == null then null elif ($et | rank) > ($pt | rank) then "over" elif ($et | rank) < ($pt | rank) then "under" else "none" end;
def mk($day; $tu; $call; $at; $src; $rid; $rule; $am; $ae; $pm; $eff):
  ($eff.m // "unknown") as $em | ($eff.e // "unknown") as $ee
  | ($pm | if . == null then null else tier end) as $pt
  | { kind: "route-call", day: $day, session: $session, tool_use_id: $tu, call: $call }
    + (if $at then { agent_type: $at } else {} end)
    + { ask_source: $src, route_id: $rid }
    + (if $rule then { rule: $rule } else {} end)
    + (if $am then { asked_model: $am } else {} end) + (if $ae then { asked_effort: $ae } else {} end)
    + { effective_model: $em, effective_effort: $ee, drift: drift($am; $ae; $em; $ee) }
    + (if $pt then { pin_tier: $pt } else {} end)
    + { pin_drift: pin_drift($pt; $em) };
( $launch[$session] ) as $l
| ( if $l != null and $l.launched != null then $l.launched[0:10] else ((if $first == "" then null else $first end) // $top.ts // "")[0:10] end ) as $sday
| ( if $l == null or $l.model == null or $l.model == "default" then null else $l.model end ) as $lm
| ( if $l != null and $l.route_id != "none" then $led.by_route[$l.route_id] else null end ) as $lr
| ( if $lr != null then mk($sday; ""; "session"; null; "ledger"; $l.route_id; $lr.rule; $lr.model; $lr.effort; null; $top)
    else mk($sday; ""; "session"; null; (if $l then "launch" else "none" end); ($l.route_id // "none"); null; $lm; ($l.asked_effort // null); null; $top) end ),
  ( $calls[] as $c
    | ( $led.by_tool[$c.id // ""] ) as $r
    | ( $pins[($c.st // $c.meta_type // "")] ) as $pin
    | ( $c.st // (if $c.meta_type == "" then null else $c.meta_type end) ) as $at
    | (if $c.n != null then { calls: $c.n, calls_over_100k: $c.o } else {} end) as $cnt
    | ( if $r != null then mk($c.ts[0:10]; $c.id; "helper"; $at; "ledger"; $r.route_id; $r.rule; $r.model; $r.effort; $pin.m; $c.eff)
        elif $c.model != null or $c.effort != null then mk($c.ts[0:10]; $c.id; "helper"; $at; "call"; "none"; null; $c.model; $c.effort; $pin.m; $c.eff)
        elif $pin != null then mk($c.ts[0:10]; $c.id; "helper"; $at; "pin"; "none"; null; $pin.m; $pin.e; $pin.m; $c.eff)
        else mk($c.ts[0:10]; $c.id; "helper"; $at; "none"; "none"; null; null; null; null; $c.eff) end ) + $cnt )'

route_window() {
  : > "$WORK/rrows.jsonl"
  [ -s "$WORK/routes.jsonl" ] || return 0
  # shellcheck disable=SC2016  # jq's own $vars
  jq -c --slurpfile led "$WORK/rj-ledger.json" --slurpfile launch "$WORK/rj-launch.json" --slurpfile pinsf "$WORK/rj-pins.json" \
    '$led[0] as $led | $launch[0] as $launch | $pinsf[0] as $pins | .session as $session | .first as $first | .top as $top | .calls as $calls | '"$ROUTE_ROWS_JQ" \
    "$WORK/routes.jsonl" > "$WORK/rrows-raw.jsonl" || die "cannot build the route-call rows"
  # shellcheck disable=SC2016  # jq's own $vars
  jq -c --slurpfile last "$WORK/rlast.json" 'select($last[0][.session + "|" + .tool_use_id] != tojson)' "$WORK/rrows-raw.jsonl" > "$WORK/rrows.jsonl" \
    || die "cannot compare the route-call rows"
}

added=0; kept=0; phase_added=0
: > "$WORK/print.jsonl"
window_pass() { "$NODE" "$HERE/window-pass.mjs" "$@" 2> "$WORK/pass.err"; }
pass_err() { head -c 1000 "$WORK/pass.err" | tr '\n' ' '; }
build_window() {
  local win="$1" last="$2" day nu nread=0 u rel f tl key k j nrows rc
  local head units gone unkeyed
  head="$(jq -r '.day, (.units | length), any(.units[]; .ukey == null), (.units | tojson), (.gone | tojson)' <<<"$win")" || die "cannot read a planned window"
  { IFS= read -r day; IFS= read -r nu; IFS= read -r unkeyed; IFS= read -r units; IFS= read -r gone; } <<<"$head"
  printf '%s\n' "$units" > "$WORK/wunits.json"; printf '%s\n' "$gone" > "$WORK/wgone.json"
  if [ "$unkeyed" = true ]; then
    : > "$WORK/ukeys.tsv"
    while IFS= read -r k; do
      tl="${k//[^A-Za-z0-9._-]/_}"
      printf '%s\t_%s_%s\n' "$k" "$(printf '%s' "$k" | cksum | tr ' ' _)" "${tl: -60}" >> "$WORK/ukeys.tsv"
    done < <(jq -r '.[] | select(.ukey == null) | .unit' "$WORK/wunits.json")
    # shellcheck disable=SC2016  # jq's own $vars
    jq -c --rawfile m "$WORK/ukeys.tsv" '($m | split("\n") | map(select(length > 0) | split("\t") | { key: .[0], value: .[1] }) | from_entries) as $k
      | map(if .ukey == null then .ukey = $k[.unit] else . end)' "$WORK/wunits.json" > "$WORK/wunits.tmp" || die "cannot key the sessions in window $day"
    mv "$WORK/wunits.tmp" "$WORK/wunits.json"
  fi

  : > "$WORK/wfiles.tsv"
  while IFS=$'\t' read -r u rel; do
    tl="${rel//[^A-Za-z0-9._-]/_}"; printf '%s\t%s\t%s\n' "$u" "$rel" "${tl: -60}"
  done < <(jq -r '.[] | .unit as $u | .files[] | "\($u)\t\(.rel)"' "$WORK/wunits.json") > "$WORK/wnames.tsv"
  : > "$WORK/pending.txt"; echo '[]' > "$WORK/pending.json"
  rm -rf "$WORK/wst"; mkdir "$WORK/wst"; : > "$WORK/wkeys"; : > "$WORK/routes.jsonl"
  rm -rf "$WORK/shim"; mkdir -p "$WORK/shim"; : > "$WORK/wtable.md"; echo '[]' > "$WORK/unreadable.json"
  local pass_args=(--launches "$WORK/rj-launch.json" --projects "$PROJECTS" --units "$WORK/wunits.json" --files "$WORK/wfiles.tsv" --pending "$WORK/pending.txt" --states "$PSTATE" --emitted "$EMDIR"
    --intervals "$WORK/intervals.json" --shim "$WORK/shim" --out-states "$WORK/wst" --out-keys "$WORK/wkeys" --out-routes "$WORK/routes.jsonl")
  nread=""
  if [ -s "$WORK/wnames.tsv" ]; then
    nread="$(window_pass window --names "$WORK/wnames.tsv" "${pass_args[@]}")" || die "$(pass_err)"
  fi
  if [ "$nread" = legacy ]; then
    while IFS= read -r u; do
      k="$(jq -r --arg u "$u" '.[] | select(.unit == $u) | .ukey' "$WORK/wunits.json")"
      [ -f "$EMDIR/$k.json" ] || continue
      # shellcheck disable=SC2016  # jq's own $vars
      if [ -n "$(jq -r --arg u "$u" --slurpfile wu "$WORK/wunits.json" '
          ($wu[0][] | select(.unit == $u) | [.files[].rel | split("/") | last | sub("\\.jsonl$"; "")]) as $have
          | [ .[] | fromjson | select(.calls != 0) | .session ] | unique | map(select(. as $s | $have | index($s) | not)) | .[]' "$EMDIR/$k.json")" ]; then
        printf '%s\n' "$u" >> "$WORK/pending.txt"
      fi
    done < <(jq -Rr 'split("\t") | select(.[3] == "1") | .[0]' "$WORK/wfiles.tsv" | sort -u)
    jq -nRc '[inputs]' "$WORK/pending.txt" > "$WORK/pending.json"
    if [ -s "$WORK/pending.txt" ]; then
      jq -c --slurpfile p "$WORK/pending.json" 'map(select(.unit as $u | $p[0] | index($u) | not))' "$WORK/wunits.json" > "$WORK/wunits.tmp" \
        || die "cannot set the pending units aside in window $day"
      mv "$WORK/wunits.tmp" "$WORK/wunits.json"
      nu="$(jq 'length' "$WORK/wunits.json")"
      echo "usage-compute: note: $(wc -l < "$WORK/pending.txt" | tr -d ' ') unit(s) pending in window $day: a transcript of an old-format state is gone, their rows stay as they were" >&2
    fi
  fi
  if [ "$nu" -gt 0 ]; then
    if [ -z "$nread" ] || [ "$nread" = legacy ]; then
      nread="$(window_pass read "${pass_args[@]}")" || die "$(pass_err)"
    fi
    BA_ARGS=("$WORK/shim")
    [ -z "$SINCE" ] || BA_ARGS+=(--since "$SINCE")
    rc=0
    bash "$BANK" "${BA_ARGS[@]}" > "$WORK/wtable.md" 2> "$WORK/bank.err" || rc=$?
    cat "$WORK/bank.err" >&2
    if [ "$rc" = 2 ]; then
      { grep -a '^bank-attribution: skipped unreadable' "$WORK/bank.err" || true; } > "$WORK/unr-lines.txt"
      sed -n 's|.*/shim/u\([0-9][0-9]*\)-.*|\1|p' "$WORK/unr-lines.txt" > "$WORK/unr.txt"
      if [ ! -s "$WORK/unr.txt" ] || [ "$(wc -l < "$WORK/unr-lines.txt" | tr -d ' ')" != "$(wc -l < "$WORK/unr.txt" | tr -d ' ')" ]; then
        die "bank-attribution skipped a transcript it did not name in window $day (incomplete totals refused)"
      fi
      jq -Rn --slurpfile wu "$WORK/wunits.json" '[inputs | tonumber | $wu[0][.].unit] | unique' "$WORK/unr.txt" > "$WORK/unreadable.json" \
        || die "cannot name the unreadable sessions in window $day"
      echo "usage-compute: note: $(jq 'length' "$WORK/unreadable.json") session(s) with an unreadable transcript in window $day: their ticket totals leave that transcript out, their phase-cost rows are kept" >&2
    elif [ "$rc" != 0 ]; then
      die "bank-attribution failed in window $day (incomplete totals refused)"
    fi
  fi
  # shellcheck disable=SC2016  # jq's own $vars
  jq -n --rawfile table "$WORK/wtable.md" --slurpfile ck "$WORK/ck-in.json" --slurpfile wu "$WORK/wunits.json" \
    --slurpfile gone "$WORK/wgone.json" --slurpfile pend "$WORK/pending.json" --slurpfile unr "$WORK/unreadable.json" --arg day "$day" '
    $wu[0] as $units
    | ( [ $table | split("\n")[] | select(startswith("| ") and (startswith("| session |") | not) and (startswith("| **total") | not))
          | . as $l | (.[2:-2] | split(" | ")[1] | capture("^u(?<i>[0-9]+)-").i | tonumber) as $i | { u: $units[$i].unit, l: $l } ]
        | group_by(.u) | map({ key: .[0].u, value: map(.l) }) | from_entries ) as $rows
    | $ck[0]
    | .units = ((.units | delpaths([ $gone[0][] | [.] ])) + ($units | map({ key: .unit, value: { fp: .fp, rows: ($rows[.unit] // []) } }) | from_entries))
    | .pending_legacy = ((((.pending_legacy // []) - ($units | map(.unit)) - $gone[0]) + $pend[0]) | unique)
    | .pending_legacy_files = (.pending_legacy | length)
    | .unreadable = ((((.unreadable // []) - ($units | map(.unit)) - $gone[0]) + $unr[0]) | unique)
    | .unreadable_files = (.unreadable | length)
    | if $day == "none" then . else .last_window = $day end' > "$WORK/ck-new.json" || die "cannot update the checkpoint in window $day"

  : > "$WORK/pall.jsonl"
  while IFS= read -r key; do
    f="$PSTATE/$key.json"; [ ! -f "$WORK/wst/$key.json" ] || f="$WORK/wst/$key.json"
    [ ! -f "$f" ] || printf '%s\0' "$f"
  done < "$WORK/wkeys" > "$WORK/pall.list"
  [ ! -s "$WORK/pall.list" ] || xargs -0 cat < "$WORK/pall.list" > "$WORK/pall.jsonl" || die "cannot read the call states in window $day"
  : > "$WORK/em-parts"
  while IFS= read -r k; do [ ! -f "$EMDIR/$k.json" ] || printf '%s\0' "$EMDIR/$k.json"; done < <(jq -r '.[].ukey' "$WORK/wunits.json") > "$WORK/em.list"
  if [ -s "$WORK/em.list" ]; then
    xargs -0 cat < "$WORK/em.list" > "$WORK/em-parts" || die "cannot read the emitted maps in window $day"
    jq -sc 'add // {}' "$WORK/em-parts" > "$WORK/em.json" || die "cannot read the emitted maps in window $day"
  else echo '{}' > "$WORK/em.json"; fi
  jq -nc --slurpfile em "$WORK/em.json" -f "$HERE/phase-emit.jq" "$WORK/pall.jsonl" > "$WORK/phase-out.json" \
    || die "cannot build the phase-cost rows in window $day"
  jq -c '.rows[]' "$WORK/phase-out.json" > "$WORK/wrows.jsonl"
  rm -rf "$WORK/wem"; mkdir "$WORK/wem"
  # shellcheck disable=SC2016  # jq's own $vars
  jq -r --slurpfile wu "$WORK/wunits.json" '($wu[0] | map({ key: .unit, value: .ukey }) | from_entries) as $uk
    | .emitted | to_entries | group_by(.value | fromjson | (.parent // .session))[]
    | (.[0].value | fromjson | (.parent // .session)) as $u
    | if $uk[$u] == null then error("an emitted row outside the window: \($u)") else "\($uk[$u])\t\(from_entries | tojson)" end' \
    "$WORK/phase-out.json" > "$WORK/wem.tsv" || die "cannot split the emitted map in window $day"
  while IFS=$'\t' read -r k j; do printf '%s\n' "$j" > "$WORK/wem/$k.json"; done < "$WORK/wem.tsv"

  : > "$WORK/tappend.jsonl"
  if [ "$last" = 1 ]; then
    build_tickets "$WORK/ck-new.json"
    if [ "$PRINT" = 1 ]; then
      cp "$WORK/records.jsonl" "$WORK/tappend.jsonl"
    else
      if [ "$(record_stamp)" = "$KNOWN" ]; then
        jq -c '.digests' "$WORK/ck-new.json" > "$WORK/last.json" || die "cannot read the saved digests"
      else read_digests; fi
      jq -c --slurpfile last "$WORK/last.json" 'select($last[0][.ticket] != .digest)' "$WORK/records.jsonl" > "$WORK/tappend.jsonl"
      j="$(wc -l < "$WORK/tappend.jsonl" | tr -d ' ')"
      added=$((added + j)); kept=$((kept + $(wc -l < "$WORK/records.jsonl" | tr -d ' ') - j))
    fi
  fi
  route_window
  keep_state
  cat "$WORK/tappend.jsonl" "$WORK/wrows.jsonl" "$WORK/rrows.jsonl" > "$WORK/append.jsonl"
  commit
  cp "$WORK/ck-new.json" "$WORK/ck-in.json"
  nrows="$(wc -l < "$WORK/wrows.jsonl" | tr -d ' ')"; phase_added=$((phase_added + nrows))
  [ "$day" = none ] || echo "usage-compute: window $day done: $nu sessions, $nread transcripts read, $nrows phase rows" >&2
}

W="$(wc -l < "$WORK/windows.jsonl" | tr -d ' ')"
echo "usage-compute: $W window(s) to build" >&2
k=0; stop=""
while IFS= read -r win <&3; do
  if [ "$k" -gt 0 ]; then
    if [ "$MAXWIN" -gt 0 ] && [ "$k" -ge "$MAXWIN" ]; then stop="window limit"; break; fi
    if [ "$BUDGET" -gt 0 ] && [ "$SECONDS" -ge "$BUDGET" ]; then stop="budget of ${BUDGET}s"; break; fi
  fi
  k=$((k + 1))
  build_window "$win" "$([ "$k" -eq "$W" ] && echo 1 || echo 0)"
done 3< "$WORK/windows.jsonl"
[ "$W" != 0 ] || build_window '{"day":"none","units":[],"gone":[]}' 1

if [ "$PRINT" = 1 ]; then
  cat "$WORK/print.jsonl"
  exit 0
fi
[ -z "$stop" ] || echo "usage-compute: stopped by the $stop after $k window(s), $((W - k)) window(s) remain; rerun to continue" >&2
echo "usage-compute: appended $added, unchanged $kept, phase-cost rows $phase_added ($FILE)"
