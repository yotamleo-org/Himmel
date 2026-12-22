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
  # prim-ok: readers share this directory lock; preserve the 300-second writer deadline instead of with_lock's blocking file protocol.
  until mkdir "$LOCK" 2>/dev/null; do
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
  echo "$$" > "$LOCK/pid"
  trap 'rm -f "$LOCK/pid"; rmdir "$LOCK" 2>/dev/null; rm -rf "$WORK"' EXIT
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

leg_kinds() {
  echo '{}' > "$WORK/kinds.json"
  if [ -z "$HANDOVER_ROOT" ] || [ ! -d "$HANDOVER_ROOT" ]; then
    [ -f "$CF" ] || return 0
    { LC_ALL=C grep -a '"leg_kind":' "$CF" || [ $? -eq 1 ]; } \
      | jq -c 'select(.legs != null) | .legs[] | {key: .name, value: .leg_kind}' 2>/dev/null \
      | jq -sc 'from_entries | with_entries(select(.value != null))' > "$WORK/kinds.json" || echo '{}' > "$WORK/kinds.json"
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

# shellcheck disable=SC2016  # jq's own $vars
PHASE_EMIT_JQ='
def toplevel_class($s):
  if $s.fp == "critic" then "critic" elif $s.fp == "release-mgr" then "release-mgr" else ($s.role // $s.tc_class // $s.tc // $s.ac_class // $s.ac // "other") end;
def zero: { calls: 0, i: 0, o: 0, cr: 0, c5: 0, c1: 0, nano: 0, unp: 0, models: {} };
def ekey: "\(.day)|\(.session)|\(.phase)" + (if (.account // "unknown") == "unknown" then "" else "|\(.account)" end);
[inputs] as $all
| ( $all | map(select(.meta.parent == null) | { key: .meta.session, value: toplevel_class(.) }) | from_entries ) as $top
| ( [ $all[] | . as $s | $s.meta.parent as $par
      | ( if $par == null then toplevel_class($s)
          elif ($s.meta.agent_type | IN("judge", "judge-ro")) then "judge"
          elif $s.meta.agent_type == "brief-drafter" then "brief-drafter"
          else "subagent" end ) as $class
      | ( if $class | IN("chief", "brief-drafter") then "chief-turns"
          elif $class == "judge" then "judge"
          elif $class | IN("critic", "release-mgr", "graph-eval", "bots") then $class
          elif $class == "subagent" then (if $top[$par] == "chief" then "chief-turns" else "agent" end)
          else null end ) as $whole
      | $s.agg | to_entries[] | (.key | split("|")) as $kp
      | { day: $kp[0], session: $s.meta.session, parent: $par, class: $class, phase: ($whole // $kp[1]), account: ($kp[2] // "unknown"), whole: ($whole != null), v: .value } ]
    | group_by([.day, .session, .phase, .account])
    | map( . as $g | $g[0] as $h
        | ( reduce $g[].v as $v (zero;
              reduce ("calls", "i", "o", "cr", "c5", "c1", "nano", "unp") as $f (.; .[$f] += $v[$f])
              | .models += ($v.models)) ) as $t
        | ( $t.models | keys ) as $ms
        | { kind: "phase-cost", day: $h.day, session: $h.session, parent: $h.parent,
            lane: (if ($ms | all(startswith("claude-"))) then "claude" elif ($ms | all(startswith("gpt-"))) then "codex" else "other" end),
            class: $h.class, model: ($ms | join(",")), phase: $h.phase, account: $h.account, phase_rule: "v1", role_rule: "launch-shape-v2", usage_rule: "final-v2",
            calls: $t.calls, in: $t.i, out: $t.o, cache_read: $t.cr, cc_5m: $t.c5, cc_1h: $t.c1,
            usd: (if $t.unp == $t.calls then null else ($t.nano / 1000000000) end),
            mark: (if $t.unp > 0 then "unpriced" elif $h.whole then "counted" else "derived" end) } ) ) as $rows
| ( $rows | map({ key: ekey, value: . }) | from_entries ) as $now
| $em[0] as $prev
| ( $prev | to_entries | map(select(($now[.key]) == null) | (.value | fromjson) | select(.calls != 0)
      | .calls = 0 | .in = 0 | .out = 0 | .cache_read = 0 | .cc_5m = 0 | .cc_1h = 0 | .usd = (if .usd == null then null else 0 end)) ) as $closed
| ( ($rows + $closed) | map(select(($prev[ekey]) != tojson)) ) as $changed
| { rows: $changed, emitted: ($prev + ($changed | map({ key: ekey, value: tojson }) | from_entries)) }'

if [ "$PRINT" = 1 ]; then CK="$WORK/ck"; PSTATE="$WORK/phase-state"; else CK="$STORE"; PSTATE="$STORE/phase-cost-state"; fi
EMDIR="$PSTATE/emitted"
CHECKPOINT="$CK/build-checkpoint.json"
FILE="$STORE/records.jsonl"
mkdir -p "$CK" "$EMDIR"

put() {
  if ! cp "$1" "${2%/*}/.${2##*/}.new" || ! mv "${2%/*}/.${2##*/}.new" "$2"; then die "cannot save $2"; fi
}

apply_commit() {
  local c="$CD/.commit" base cur len p
  base="$(cat "$c/base")"; [ -f "$FILE" ] || : > "$FILE"
  cur="$(wc -c < "$FILE" | tr -d ' ')"; len="$(wc -c < "$c/append.jsonl" | tr -d ' ')"
  if [ "$cur" -lt "$base" ] || [ "$cur" -gt $((base + len)) ]; then
    die "$FILE is $cur bytes, outside the pending commit's $base + $len; refusing to apply $c"
  fi
  [ "$cur" -eq $((base + len)) ] || tail -c +$((cur - base + 1)) "$c/append.jsonl" >> "$FILE" || die "cannot append to $FILE"
  for p in "$c"/states/*.json; do [ ! -f "$p" ] || put "$p" "$PSTATE/${p##*/}"; done
  for p in "$c"/emitted/*.json; do [ ! -f "$p" ] || put "$p" "$EMDIR/${p##*/}"; done
  put "$c/checkpoint.json" "$CHECKPOINT"
  mv "$c" "$CD/.commit.done" || die "cannot retire the applied commit $c"
  rm -rf "$CD/.commit.done"
}
commit() {
  local s="$CD/.commit.new" p
  if [ "$PRINT" = 1 ]; then
    cat "$WORK/append.jsonl" >> "$WORK/print.jsonl"
    for p in "$WORK/wst"/*.json; do [ ! -f "$p" ] || cp "$p" "$PSTATE/"; done
    for p in "$WORK/wem"/*.json; do [ ! -f "$p" ] || cp "$p" "$EMDIR/"; done
    cp "$WORK/ck-new.json" "$CHECKPOINT"; return 0
  fi
  rm -rf "$s"; mkdir -p "$s/emitted" "$s/states"
  cp "$WORK/append.jsonl" "$s/append.jsonl"; cp "$WORK/ck-new.json" "$s/checkpoint.json"
  for p in "$WORK/wst"/*.json; do [ ! -f "$p" ] || cp "$p" "$s/states/"; done
  for p in "$WORK/wem"/*.json; do [ ! -f "$p" ] || cp "$p" "$s/emitted/"; done
  if [ -f "$FILE" ]; then wc -c < "$FILE" | tr -d ' ' > "$s/base"; else echo 0 > "$s/base"; fi
  mv "$s" "$CD/.commit" || die "cannot stage the window commit"
  apply_commit
}
if [ "$PRINT" != 1 ]; then
  rm -rf "$CD/.commit.new" "$CD/.commit.done"
  if [ -d "$CD/.commit" ]; then apply_commit; echo "usage-compute: note: applied the commit a stopped run left" >&2; fi
fi

if [ -f "$CHECKPOINT" ]; then cp "$CHECKPOINT" "$WORK/ck-in.json"; else echo '{"schema":1,"since":"","units":{}}' > "$WORK/ck-in.json"; fi
jq -c --arg s "$SINCE" 'if .since != $s then {schema: 1, since: $s, units: {}} else . end' "$WORK/ck-in.json" > "$WORK/ck-tmp.json" \
  || die "cannot read the checkpoint $CHECKPOINT"
mv "$WORK/ck-tmp.json" "$WORK/ck-in.json"

shopt -s nullglob
TFILES=("$PROJECTS"/*/*.jsonl "$PROJECTS"/*/*/subagents/*.jsonl)
shopt -u nullglob
: > "$WORK/inv.txt"
if [ "${#TFILES[@]}" -gt 0 ]; then
  if stat -L -c '%s' / >/dev/null 2>&1; then SFMT=(-L -c '%s %Y %n'); else SFMT=(-L -f '%z %m %N'); fi
  printf '%s\0' "${TFILES[@]}" | xargs -0 stat "${SFMT[@]}" > "$WORK/inv.txt" || die "cannot read the transcripts' sizes"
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
{ cat "$RLAUNCH"/*.log 2>/dev/null || true; } | jq -Rn '[inputs | select(test("session_id=[0-9a-f-]{36}"))
  | { sid: capture("session_id=(?<s>[0-9a-f-]{36})").s, route_id: (capture("route_id=(?<r>[0-9a-f]{12}|none)").r // "none"),
      asked_effort: (capture("asked_effort=(?<e>[a-z]+)").e // null), launched: (capture(" launched=(?<t>[0-9TZ:-]+)").t // null), model: (capture(" model=(?<m>[^ ]+)").m // null) }]
  | reduce .[] as $r ({}; .[$r.sid] = $r)' > "$WORK/rj-launch.json" || die "cannot read the launch records in $RLAUNCH"
: > "$WORK/pins.tsv"
for p in "$RAGENTS"/*.md; do
  [ -f "$p" ] || continue
  pm=""; pe=""; pin=0
  while IFS= read -r pl || [ -n "$pl" ]; do
    if [ "$pl" = "---" ]; then pin=$((pin + 1)); [ "$pin" -lt 2 ] || break; continue; fi
    [ "$pin" = 1 ] || continue
    case "$pl" in model:*) pm="${pl#model:}" ;; effort:*) pe="${pl#effort:}" ;; esac
  done < "$p"
  printf '%s\t%s\t%s\n' "$(basename "$p" .md)" "$(printf '%s' "$pm" | tr -d ' \r')" "$(printf '%s' "$pe" | tr -d ' \r')" >> "$WORK/pins.tsv"
done
jq -Rn '[inputs | split("\t") | { key: .[0], value: { m: (if .[1] == "" then null else .[1] end), e: (if .[2] == "" then null else .[2] end) } }] | from_entries' \
  "$WORK/pins.tsv" > "$WORK/rj-pins.json" || die "cannot read the agent definitions in $RAGENTS"
if [ "$PRINT" != 1 ] && [ -f "$FILE" ]; then
  # shellcheck disable=SC2016  # jq's own $vars
  { LC_ALL=C grep -a '"kind":"route-call"' "$FILE" || [ $? -eq 1 ]; } \
    | jq -n 'reduce (inputs | select(.kind == "route-call")) as $r ({}; .[$r.session + "|" + $r.tool_use_id] = ($r | tojson))' > "$WORK/rlast.json" \
    || die "cannot read the stored route-call rows in $FILE"
else echo '{}' > "$WORK/rlast.json"; fi

last_eff() {
  local out
  out="$({ grep -a '"type":"assistant"' "$1" || true; } | tail -n 40 \
    | jq -Rc 'fromjson? | select((.message | type) == "object" and .message.model != null and .message.model != "<synthetic>") | { m: .message.model, e: (.effort // .perTurnEffort // null), ts: (.timestamp // "") }' \
    | tail -n 1)"
  [ -n "$out" ] || out=null
  printf '%s' "$out"
}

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

helper_counts() {
  { grep -a '"type":"assistant"' "$1" || true; } | jq -Rsc '[split("\n")[] | fromjson? | select((.message | type) == "object" and .message.id != null and .message.model != "<synthetic>")]
    | group_by(.message.id) | map(last | .message.usage // {}) as $u
    | if ($u | length) == 0 then null
      else { n: ($u | length), o: ([ $u[] | select(((.input_tokens // 0) + (.cache_read_input_tokens // 0) + (.cache_creation_input_tokens // 0)) > 100000) ] | length) } end'
}

route_unit() {
  local u="$1" top base c id agent meta eff atype first cnt
  top="$(jq -r --arg u "$u" '.[] | select(.unit == $u) | .files[] | select(.sub | not) | .rel' "$WORK/wunits.json" | head -n 1)"
  [ -n "$top" ] && [ -f "$PROJECTS/$top" ] || return 0
  base="$PROJECTS/${top%.jsonl}/subagents"
  # shellcheck disable=SC2016  # jq's own $vars
  { grep -a -E '"name":"(Agent|Task)"|"agentId"' "$PROJECTS/$top" || true; } | jq -Rn '[inputs | fromjson?] as $es
    | ( [ $es[] | select(.type == "assistant") | . as $e | (.message.content | arrays)[] | select(type == "object" and .type == "tool_use" and (.name == "Agent" or .name == "Task"))
          | { id: .id, st: (.input.subagent_type // null), model: (.input.model // null), effort: (.input.effort // null), ts: ($e.timestamp // "") } ] ) as $uses
    | ( [ $es[] | . as $e | (.toolUseResult | objects | .agentId) as $a | select($a != null) | (.message.content | arrays)[] | select(type == "object" and .type == "tool_result")
          | { key: .tool_use_id, value: $a } ] | from_entries ) as $res
    | [ $uses[] | . + { agent: ($res[.id] // null) } ]' > "$WORK/rcalls.json" || die "cannot read the helper calls in $top"
  : > "$WORK/rcalls2.jsonl"
  while IFS= read -r c; do
    id="$(jq -r .id <<<"$c")"; agent="$(jq -r '.agent // ""' <<<"$c")"; eff=null; atype=""; cnt=null
    meta="$base/agent-$agent.meta.json"
    if [[ "$agent" =~ ^[A-Za-z0-9_-]+$ ]] && [ -f "$meta" ] && [ -f "$base/agent-$agent.jsonl" ] \
      && [ "$(jq -r '.toolUseId // ""' "$meta" 2>/dev/null || true)" = "$id" ]; then
      eff="$(last_eff "$base/agent-$agent.jsonl")"
      cnt="$(helper_counts "$base/agent-$agent.jsonl")"
      [ -n "$cnt" ] || cnt=null
      atype="$(jq -r '.agentType // ""' "$meta" 2>/dev/null || true)"
    fi
    jq -c --argjson e "$eff" --arg t "$atype" --argjson n "$cnt" '. + { eff: $e, meta_type: $t, n: $n.n, o: $n.o }' <<<"$c" >> "$WORK/rcalls2.jsonl"
  done < <(jq -c '.[]' "$WORK/rcalls.json")
  first="$(grep -a -m 1 -o '"timestamp":"[^"]*"' "$PROJECTS/$top" | head -n 1 | cut -d'"' -f4 || true)"
  jq -nc --arg session "$u" --arg first "$first" --argjson top "$(last_eff "$PROJECTS/$top")" --slurpfile calls "$WORK/rcalls2.jsonl" \
    --slurpfile led "$WORK/rj-ledger.json" --slurpfile launch "$WORK/rj-launch.json" --slurpfile pinsf "$WORK/rj-pins.json" \
    '$led[0] as $led | $launch[0] as $launch | $pinsf[0] as $pins | $calls as $calls | '"$ROUTE_ROWS_JQ" >> "$WORK/rrows-raw.jsonl" \
    || die "cannot build the route-call rows of $u"
}

route_window() {
  local u
  : > "$WORK/rrows-raw.jsonl"
  while IFS= read -r u; do route_unit "$u"; done < <(jq -r '.[].unit' "$WORK/wunits.json")
  # shellcheck disable=SC2016  # jq's own $vars
  jq -c --slurpfile last "$WORK/rlast.json" 'select($last[0][.session + "|" + .tool_use_id] != tojson)' "$WORK/rrows-raw.jsonl" > "$WORK/rrows.jsonl" \
    || die "cannot compare the route-call rows"
}

added=0; kept=0; phase_added=0
: > "$WORK/print.jsonl"
build_window() {
  local win="$1" last="$2" day nu nread=0 u rel f ck tl key st sch off size consumed stem par atype fp k j nrows rc AD
  day="$(jq -r .day <<<"$win")"; nu="$(jq '.units | length' <<<"$win")"
  jq -c '.units' <<<"$win" > "$WORK/wunits.json"; jq -c '.gone' <<<"$win" > "$WORK/wgone.json"
  if jq -e 'any(.[]; .ukey == null)' "$WORK/wunits.json" >/dev/null; then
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
    ck="$(printf '%s' "$rel" | cksum | tr ' ' _)"; tl="${rel//[^A-Za-z0-9._-]/_}"; key="${ck}_${tl: -60}"
    st="0 0"
    if [ -f "$PSTATE/$key.json" ]; then st="$(jq -r '"\(.schema // 1) \(.off // 0)"' "$PSTATE/$key.json")" || die "cannot read the saved state of $rel"; fi
    printf '%s\t%s\t%s\t%s\n' "$u" "$rel" "$key" "${st// /$'\t'}" >> "$WORK/wfiles.tsv"
  done < <(jq -r '.[] | .unit as $u | .files[] | "\($u)\t\(.rel)"' "$WORK/wunits.json")
  : > "$WORK/pending.txt"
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

  rm -rf "$WORK/shim"; mkdir -p "$WORK/shim"; : > "$WORK/wtable.md"; echo '[]' > "$WORK/unreadable.json"
  if [ "$nu" -gt 0 ]; then
    jq -r 'to_entries[] | .key as $i | .value.unit as $u | .value.files[]
      | (.rel | split("/") | last) as $b
      | "u\($i)-\(.j)/\(if .sub then "\($u)/subagents/" else "" end)\($b)\t\(.rel)"' "$WORK/wunits.json" > "$WORK/shimlist"
    while IFS=$'\t' read -r k rel; do
      mkdir -p "$WORK/shim/${k%/*}"; ln -s "$PROJECTS/$rel" "$WORK/shim/$k"
    done < "$WORK/shimlist"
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

  rm -rf "$WORK/wst"; mkdir "$WORK/wst"
  : > "$WORK/wkeys"
  while IFS=$'\t' read -r u rel key sch off; do
    if grep -qxF -- "$u" "$WORK/pending.txt"; then continue; fi
    f="$PROJECTS/$rel"
    [ -f "$f" ] || continue
    echo "$key" >> "$WORK/wkeys"
    size="$(wc -c < "$f" | tr -d ' ')"
    if [ "$sch" = 0 ] || { [ "$sch" = 2 ] && [ "$size" -lt "$off" ]; }; then sch=0; off=0; fi
    [ "$sch" = 1 ] || [ "$size" -gt "$off" ] || continue
    st="$PSTATE/$key.json"; [ "$sch" != 0 ] || st=""
    if [ "$sch" = 1 ]; then
      st=""; off=0
      [ "$size" -gt 0 ] || continue
    fi
    tail -c +"$((off + 1))" "$f" | head -c "$((size - off))" > "$WORK/chunk"
    consumed=$((size - off))
    if [ -n "$(tail -c 1 "$WORK/chunk")" ]; then consumed=$((consumed - $(tail -n 1 "$WORK/chunk" | wc -c | tr -d ' '))); fi
    [ "$consumed" -gt 0 ] || continue
    stem="$(basename "$f" .jsonl)"; par=""; atype=""
    if [ "$(basename "$(dirname "$f")")" = subagents ]; then
      par="$(basename "$(dirname "$(dirname "$f")")")"
      [ ! -f "${f%.jsonl}.meta.json" ] || atype="$(jq -r '.agentType // ""' "${f%.jsonl}.meta.json" 2>/dev/null || true)"
    fi
    fp=""
    if [ -z "$st" ] || [ "$(jq -r '.fp // ""' "$st")" = "" ]; then
      fp="$(grep -a -m1 '"type":"user"' "$f" | jq -r 'select(.type == "user") | (.message.content | if type == "string" then . else ([.[]? | select(.type == "text") | .text] | first // "") end) as $t
        | if ($t | startswith("[critic-first-pass]") or startswith("Read ./review-prompt.md")) then "critic" elif ($t | startswith("You are the release manager")) then "release-mgr" else "none" end' 2>/dev/null || true)"
    fi
    jq -nc --arg s "$stem" --arg p "$par" --arg a "$atype" --arg fp "$fp" '{session: $s, parent: (if $p == "" then null else $p end), agent_type: $a, fp: $fp}' > "$WORK/meta.json"
    AD=(--chunk "$WORK/chunk" --start-offset "$off" --end-offset "$((off + consumed))" --meta "$WORK/meta.json" --intervals "$WORK/intervals.json")
    [ -z "$st" ] || AD=(--state "$st" "${AD[@]}")
    rc=0
    "$NODE" "$HERE/phase-call-state.mjs" "${AD[@]}" > "$WORK/pnew.json" 2> "$WORK/adapter.err" || rc=$?
    [ "$rc" = 0 ] || die "phase-cost pass failed on $f (exit $rc): $(head -c 200 "$WORK/adapter.err" | tr '\n' ' ')"
    cp "$WORK/pnew.json" "$WORK/wst/$key.json"
    nread=$((nread + 1))
  done < "$WORK/wfiles.tsv"
  rm -f "$WORK/chunk"

  : > "$WORK/pall.jsonl"
  while IFS= read -r key; do
    f="$PSTATE/$key.json"; [ ! -f "$WORK/wst/$key.json" ] || f="$WORK/wst/$key.json"
    [ ! -f "$f" ] || { cat "$f"; echo; } >> "$WORK/pall.jsonl"
  done < "$WORK/wkeys"
  : > "$WORK/em-parts"
  while IFS= read -r k; do [ ! -f "$EMDIR/$k.json" ] || cat "$EMDIR/$k.json" >> "$WORK/em-parts"; done < <(jq -r '.[].ukey' "$WORK/wunits.json")
  jq -sc 'add // {}' "$WORK/em-parts" > "$WORK/em.json" || die "cannot read the emitted maps in window $day"
  jq -nc --slurpfile em "$WORK/em.json" "$PHASE_EMIT_JQ" "$WORK/pall.jsonl" > "$WORK/phase-out.json" \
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
      if [ -f "$FILE" ]; then
        { LC_ALL=C grep -a '"digest"' "$FILE" || [ $? -eq 1 ]; } \
          | jq -n 'reduce (inputs | select(.ticket != null and .digest != null)) as $r ({}; .[$r.ticket] = $r.digest)' > "$WORK/last.json" \
          || die "cannot read the stored digests in $FILE"
      else echo '{}' > "$WORK/last.json"; fi
      jq -c --slurpfile last "$WORK/last.json" 'select($last[0][.ticket] != .digest)' "$WORK/records.jsonl" > "$WORK/tappend.jsonl"
      j="$(wc -l < "$WORK/tappend.jsonl" | tr -d ' ')"
      added=$((added + j)); kept=$((kept + $(wc -l < "$WORK/records.jsonl" | tr -d ' ') - j))
    fi
  fi
  route_window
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
