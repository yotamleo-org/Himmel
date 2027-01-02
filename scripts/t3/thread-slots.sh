#!/usr/bin/env bash
# scripts/t3/thread-slots.sh - the T3 slot census: one row per classified T3 row, then `slots t3=<r> pending=<p> ciwait=<c> held=<h> idle=<i>`.
# Usage: thread-slots.sh --bucket <dir>. Row: <class>\t<manifest|->\t<doc|->\t<threadId|->\t<key|->\t<why>. Or one line: none no-t3-cli | none off-project ... (rc 0), unreadable <why> (rc 2).
# Env seams: THREAD_SLOTS_LIST (a command printing thread-list JSON, as WAITING_THREADS_LIST), JIRA_PROJECT_KEY, HIMMEL_T3_CHIEF_TITLES. Platform: bash 3.2+, jq, python3.
set -u
if type -P jq >/dev/null 2>&1; then jq() { HOME=/dev/null command jq "$@"; }; fi
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
die() { echo "unreadable $1"; exit 2; }

BUCKET=""
case "${1:-}" in
    --bucket) [ "$#" -eq 2 ] && BUCKET="$2" ;;
esac
[ -n "$BUCKET" ] || { echo "thread-slots: usage: thread-slots.sh --bucket <dir>" >&2; exit 64; }
command -v jq >/dev/null 2>&1 || die "no-jq"
[ -d "$BUCKET" ] || die "no-bucket"
BUCKET="$(cd "$BUCKET" && pwd -P)"

GITDIR="$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || die "no-primary"
PRIMARY="${GITDIR%/*}"
[ -n "$PRIMARY" ] && [ -d "$PRIMARY" ] || die "no-primary"
export T3_SEND_PROJECT="$PRIMARY"

bname="${BUCKET##*/}"; pname="${PRIMARY##*/}"
if [ "$(printf '%s' "$bname" | tr '[:upper:]' '[:lower:]')" != "$(printf '%s' "$pname" | tr '[:upper:]' '[:lower:]')" ]; then
    echo "none off-project bucket=$bname project=$pname"
    exit 0
fi

# shellcheck source=../lib/jira-project.sh
. "$HERE/../lib/jira-project.sh"
# shellcheck source=../lib/timeout-bin.sh
. "$HERE/../lib/timeout-bin.sh" 2>/dev/null || _TIMEOUT_BIN=""
[ -n "${_TIMEOUT_BIN:-}" ] || die "no-timeout"
KEY="$(jira_project_key 2>/dev/null)"
# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh" || die "no-prim"

W="$(tmpdir)" || die "no-scratch"
trap 'rm -rf "$W"' EXIT

: > "$W/rows.jsonl"; : > "$W/tombs.jsonl"
for f in "$BUCKET"/*.fleet.json; do
    [ -f "$f" ] || continue
    jq -c --arg m "$f" '
        (.t3_tombstones // [] | map(.thread? | select(type == "string"))) as $tomb
        | ((.workers // .legs // []) | map(select(type == "object" and .lane? == "t3"))[] | . as $w
           | {manifest: $m, doc: ($w.doc // ""), label: ($w.label // ""),
              thread: ($w.t3_thread | if type == "string" and . != "" then . else null end),
              tomb: (($w.t3_thread | type) == "string" and ($tomb | index($w.t3_thread)) != null)})' "$f" >> "$W/rows.jsonl" 2>/dev/null \
        || die "manifest ${f##*/}"
    jq -c '(.t3_tombstones // [])[] | .thread? | select(type == "string")' "$f" >> "$W/tombs.jsonl" 2>/dev/null || die "manifest ${f##*/}"
done

if [ -n "${THREAD_SLOTS_LIST:-}" ]; then
    "$_TIMEOUT_BIN" 5 bash -c "$THREAD_SLOTS_LIST" >"$W/list.json" 2>/dev/null </dev/null; lrc=$?
else
    also="$(jq -rs '[.[] | .thread | select(. != null and . != "pending")] | unique | join(",")' "$W/rows.jsonl")" || die "bound-ids"
    "$_TIMEOUT_BIN" 5 bash "$HERE/thread-list.sh" --census ${also:+--also "$also"} >"$W/list.json" 2>/dev/null </dev/null; lrc=$?
fi
case "$lrc" in
    0) ;;
    3) echo "none no-t3-cli"; exit 0 ;;
    4) die "no-census" ;;
    124) die "timeout" ;;
    *) die "exit $lrc" ;;
esac
jq -e '(.threads | type) == "array"' "$W/list.json" >/dev/null 2>&1 || die "bad-list"

jq -sc '[.[] | .doc] | unique' "$W/rows.jsonl" > "$W/docs.json"
python3 -I -c '
import importlib.util, json, sys
docs = json.load(open(sys.argv[2]))
out = {}
try:
    spec = importlib.util.spec_from_file_location("holds", sys.argv[1])
    holds = importlib.util.module_from_spec(spec)
    sys.modules["holds"] = holds
    spec.loader.exec_module(holds)
    marker_re = holds.MARKER_RE
except Exception:
    marker_re = None
for d in docs:
    if marker_re is None:
        out[d] = {"st": "unreadable"}
        continue
    try:
        lines = open(d, encoding="utf-8", errors="replace").read().splitlines()
    except OSError:
        out[d] = {"st": "unreadable"}
        continue
    last = None
    for l in lines:
        m = marker_re.match(l)
        if m:
            last = (m.group(1), l[m.end():].strip())
    if last is None:
        out[d] = {"st": "ok", "m": None, "flavor": ""}
        continue
    flavor = ""
    if last[0] == "LIVE":
        if last[1].startswith("QUESTION"):
            flavor = "question"
        elif "JUDGE-REQUEST" in last[1] or "PUSH-REQUEST" in last[1]:
            flavor = "request"
    out[d] = {"st": "ok", "m": last[0], "flavor": flavor}
json.dump(out, sys.stdout)
' "$HERE/../handover/chief-kit/holds.py" "$W/docs.json" > "$W/markers.json" 2>/dev/null || die "marker-helper"

OPEN='[]'
if [ -f "$BUCKET/fill-ledger.jsonl" ]; then
    OPEN="$(jq -R -s -c '
        [split("\n")[] | (fromjson? // empty) | select(type == "object" and (.run_id | type) == "string")] as $rows
        | ($rows | map(select((.state | type) == "string" and (.state | test("\\A(full|supply-short|plan|attached|expired|stopped:.*)\\z"))) | .run_id)) as $done
        | [$rows[] | select((.run_id as $r | $done | index($r)) == null)
           | .run_id[0:8] as $r8 | (.label?, (.picks? // [])[].label?)
           | select(type == "string") | $r8 + ":" + .] | unique' "$BUCKET/fill-ledger.jsonl" 2>/dev/null)" || OPEN='[]'
fi

jq -r --arg key "$KEY" --arg titles "${HIMMEL_T3_CHIEF_TITLES-Manage T3 Code Sync}" \
    --slurpfile rows "$W/rows.jsonl" --slurpfile tombs "$W/tombs.jsonl" --slurpfile mk "$W/markers.json" --argjson open "$OPEN" '
    ($titles | split("\n") | map(gsub("^\\s+|\\s+$"; "")) | map(select(. != ""))) as $names
    | $mk[0] as $markers
    | def tkey($t): ([$t | capture("(\\A|[^A-Za-z0-9_])(?<t>" + $key + "-[0-9]+)(\\z|[^A-Za-z0-9_])")] | .[0].t // null);
      def dockey($d): ([($d | split("/") | last) | capture("(?<t>[A-Z][A-Z0-9]*-[0-9]+)")] | .[0].t // "-");
      def livewait: .state == "waiting" and (.waitingOn == "thread" or ((.backgroundTasks // 0) != 0));
      def child: .relationshipToParent == "subagent";
      def starting: .state == "running" or (.state == "waiting" and .latestRunId == null and (child | not));
      def rank: {"occupied": 4, "ci-wait": 3, "held": 2, "idle": 1}[.c] // 0;
      def ctitle: .tt as $x | (($x | ascii_downcase | test("-(chief|console)\\z")) or (($names | index($x)) != null) or ($x | test("\\A(sub-?chief|lane-chief)"; "i")));
    [.threads[] | select(type == "object" and (.threadId | type) == "string")
     | (.title | if type == "string" then . else "" end) as $t
     | . + {t: $t, tt: ($t | gsub("^\\s+|\\s+$"; ""))}
     | . + {key: tkey(.t), chief: ctitle,
            tok: ([.t | capture("\\[fill:(?<r>[A-Za-z0-9]+):(?<l>[A-Za-z0-9_.-]+)\\]")] | .[0] | if . then .r + ":" + .l else null end)}] as $threads
    | ($threads | map({key: .threadId, value: .}) | from_entries) as $byid
    | ([$threads[] | .pendingBackgroundTasks // [] | .[] | .childThreadId | select(type == "string")] | unique) as $kids
    | def listed: .threadId | IN($kids[]);
      def holds_now: .state != "settled" and (starting or livewait or listed);
    ($rows | map(select(.thread != null and .thread != "pending") | .thread)) as $bound
    | ($rows | to_entries | map(.value + {i: .key})) as $r0
    | [$r0[] | . as $r
       | ($markers[$r.doc] // {st: "unreadable"}) as $mk
       | (if $r.thread != null and $r.thread != "pending" then $byid[$r.thread] else null end) as $th
       | (if $r.tomb or ($th != null and $th.state == "settled") then {c: "free", w: ""}
          elif $r.thread != null and $r.thread != "pending" and $th == null then {c: "occupied", w: "absent"}
          elif $mk.m == "WRAPPED" and ($th == null or (($th.state | IN("waiting", "blocked")) and ($th | holds_now | not))) then {c: "free", w: ""}
          elif $r.thread == "pending" then {c: "occupied", w: "pending"}
          elif $r.thread == null then {c: "occupied", w: "unbound-row"}
          elif ($th | starting) then {c: "occupied", w: ""}
          elif $mk.m == "WRAPPED" then {c: "occupied", w: "stale-wrapped"}
          elif $th.state == "blocked" then {c: "held", w: ""}
          elif $th.state != "waiting" then {c: "occupied", w: "failclosed"}
          elif ($mk.m | IN("BLOCKED", "HALTED", "PARKED-BANK", "PARKED-USAGE")) or $mk.flavor == "question" then {c: "held", w: ""}
          elif $mk.m == "READY" or $mk.flavor == "request" then {c: "ci-wait", w: ""}
          elif ($th | livewait or listed) then {c: "occupied", w: ""}
          elif $th.pullRequests == 0 and $mk.st == "ok" then {c: "idle", w: ""}
          else {c: "occupied", w: "failclosed"} end) as $c
       | $r + {c: $c.c, w: $c.w}] as $rowclass
    | ([$rowclass
        | group_by(if .thread != null and .thread != "pending" then ["t", .thread] elif .doc != "" then ["r", .doc, .label] else ["i", .i] end)[]
        | . as $g
        | ($g | sort_by([-rank, (if .w == "pending" then 0 else 1 end), .i]) | .[0]) as $best
        | if $best.thread != null and $best.thread != "pending" and ([$g[] | select(.c != "free") | .manifest] | unique | length) > 1
          then $best + {w: "conflict"} else $best end] | sort_by(.i)) as $classed
    | ([$threads[] | select((.threadId | IN($bound[])) | not)
       | select((.threadId | IN($tombs[])) | not)
       | select(.chief | not) | select(holds_now) | select(.key != null or child or listed)]
      + [$kids[] | select($byid[.] == null) | select((IN($bound[]) or IN($tombs[])) | not) | {threadId: ., key: null, tok: null}]) as $unb
    | [$classed[] | select(.w == "pending" and .c == "occupied")] as $pend
    | (reduce ($unb | map(select(.tok != null and (.tok | IN($open[])))) | group_by(.tok) | map(sort_by(.createdAt // "") | .[0]))[] as $t
         ({used: [], pairs: []};
          . as $s
          | ($t.tok | sub("^[^:]*:"; "")) as $l
          | ([$pend[] | select(.label == $l and ((.i | IN($s.used[])) | not))] | .[0]) as $x
          | if $x == null then $s else {used: ($s.used + [$x.i]), pairs: ($s.pairs + [{t: $t, r: $x}])} end)) as $pr
    | ($pr.pairs | map(.t.threadId)) as $paired
    | ([$classed[] | select((.i | IN($pr.used[])) | not)
        | [.c, .manifest, (if .doc == "" then "-" else .doc end), (if .thread == null or .thread == "pending" then "-" else .thread end), dockey(.doc), .w]]
       + ($pr.pairs | map(["occupied", .r.manifest, .r.doc, .t.threadId, .t.key // "-", ""]))
       + [$unb[] | select((.threadId | IN($paired[])) | not) | ["unbound", "-", "-", .threadId, .key // "-", ""]]) as $out
    | ($out[] | @tsv),
      "slots t3=\([$out[] | select((.[0] == "occupied" and .[5] != "pending") or .[0] == "unbound")] | length)"
      + " pending=\([$out[] | select(.[0] == "occupied" and .[5] == "pending")] | length)"
      + " ciwait=\([$out[] | select(.[0] == "ci-wait")] | length)"
      + " held=\([$out[] | select(.[0] == "held")] | length)"
      + " idle=\([$out[] | select(.[0] == "idle")] | length)"' "$W/list.json" || die "classify"
exit 0
