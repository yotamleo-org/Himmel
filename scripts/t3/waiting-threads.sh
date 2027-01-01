#!/usr/bin/env bash
# scripts/t3/waiting-threads.sh - the T3 work threads whose last run ended, whose title names a not-Done ticket of this
# project, that the chief's manifests do not watch and whose run no chief has retired.
# Platform: bash 3.2+, jq, flock (util-linux) for --retire.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
die() { echo "waiting-threads: $2" >&2; exit "$1"; }
usage() { echo "waiting-threads: usage: waiting-threads.sh --doc <chief doc> [--siblings <TICKET> | --retire <threadId> <runId>]" >&2; exit 64; }

ID_RE='^[A-Za-z0-9][A-Za-z0-9:._-]{0,127}$'
RUN_RE='^[A-Za-z0-9:%._-]{1,512}$'
TAB="$(printf '\t')"

case "${1:-}" in
    -h|--help)
        cat <<'USAGE'
waiting-threads.sh - list the project's T3 threads that wait for a reply on an open ticket and that no
fleet manifest beside the chief doc watches.

Usage:
  waiting-threads.sh --doc <chief doc>                              <TICKET> <threadId> <runId> <updatedAt>
  waiting-threads.sh --doc <chief doc> --siblings <TICKET>          <threadId> <state> of each thread naming it
  waiting-threads.sh --doc <chief doc> --retire <threadId> <runId>  stop listing that run
Rows are tab-separated. Snoozed and imported threads and a run retired in t3-waiting.retired beside the doc are
left out. It never sends to, starts or settles a thread.

Environment: HIMMEL_T3_CHIEF_TITLES (titles of chief threads, which are left out), JIRA_PROJECT_KEY,
HIMMEL_JIRA_MIRROR (folder of the Jira copy that says which tickets are Done), WAITING_THREADS_LIST and
WAITING_THREADS_PROJECT (commands that print the thread list and the project path instead of thread-list.sh).
Exit codes: 0 done, 2 something unreadable or not writable, 3 no T3 CLI, 4 the doc's folder does not
belong to this project, 5 --retire refused, 64 usage.
USAGE
        exit 0 ;;
esac
[ "${1:-}" = "--doc" ] && [ -f "${2:-}" ] || usage
DOC="$2"; shift 2
MODE=default; SIB=""; RID=""; RRUN=""
case "${1:-}" in
    "") [ "$#" -eq 0 ] || usage ;;
    --siblings) [ "$#" -eq 2 ] || usage; MODE=siblings; SIB="$2" ;;
    --retire)
        [ "$#" -eq 3 ] || usage
        MODE=retire; RID="$2"; RRUN="$3"
        [[ "$RID" =~ $ID_RE ]] && [[ "$RRUN" =~ $RUN_RE ]] || usage ;;
    *) usage ;;
esac

command -v jq >/dev/null 2>&1 || die 2 "jq is required"

DOCDIR="$(cd "$(dirname "$DOC")" && pwd)"
BUCKET="${DOCDIR##*/}"
if [ -n "${WAITING_THREADS_PROJECT:-}" ]; then
    PROJECT="$(bash -c "$WAITING_THREADS_PROJECT" </dev/null 2>/dev/null)" || die 2 "project path unreadable"
else
    PROJECT="$(bash "$HERE/thread-list.sh" --project </dev/null 2>/dev/null)" || die 2 "project path unreadable"
fi
PROJECT="${PROJECT%/}"
PNAME="${PROJECT##*/}"
[ -n "$PNAME" ] || die 2 "project path unreadable"
if [ "$(printf '%s' "$BUCKET" | tr '[:upper:]' '[:lower:]')" != "$(printf '%s' "$PNAME" | tr '[:upper:]' '[:lower:]')" ]; then
    echo "off bucket=$BUCKET project=$PNAME"
    exit 4
fi

# shellcheck source=../lib/jira-project.sh
. "$HERE/../lib/jira-project.sh"
# shellcheck source=../lib/flock.sh
. "$HERE/../lib/flock.sh" || exit 2
KEY="$(jira_project_key 2>/dev/null)"
MIRROR="$(jira_mirror_dir 2>/dev/null)"

if [ "$MODE" = siblings ]; then
    [[ "$SIB" =~ ^${KEY}-[0-9]+$ ]] || usage
fi

if [ -n "${WAITING_THREADS_LIST:-}" ]; then
    LIST="$(bash -c "$WAITING_THREADS_LIST" </dev/null 2>/dev/null)"; lrc=$?
else
    LIST="$(bash "$HERE/thread-list.sh" --no-procs </dev/null 2>/dev/null)"; lrc=$?
fi
[ "$lrc" -ne 3 ] || die 3 "the T3 CLI is not installed"
[ "$lrc" -eq 0 ] || die 2 "thread list unreadable"
printf '%s' "$LIST" | jq -e '(.threads | type) == "array"' >/dev/null 2>&1 || die 2 "thread list unreadable"

if [ "$MODE" = siblings ]; then
    printf '%s' "$LIST" | jq -r --arg tok "$SIB" '
        .threads[] | select(type == "object")
        | select((.threadId | type) == "string" and (.threadId | test("\\A[A-Za-z0-9][A-Za-z0-9:._-]{0,127}\\z")))
        | select((.title | type) == "string" and (.title | test("(\\A|[^A-Za-z0-9_])" + $tok + "(\\z|[^A-Za-z0-9_])")))
        | [.threadId, (.state | tostring)] | @tsv' 2>/dev/null || die 2 "thread list unreadable"
    exit 0
fi

RETIRED_FILE="$DOCDIR/t3-waiting.retired"
if [ "$MODE" = retire ]; then
    cur="$(printf '%s' "$LIST" | jq -r --arg id "$RID" '
        [.threads[] | select(type == "object" and .threadId == $id)] | .[0] // empty
        | [(.latestRunId // "" | tostring), ((.state // "" | tostring) + ":" + (.waitingOn // "" | tostring))] | @tsv' 2>/dev/null)" || die 2 "thread list unreadable"
    [ -n "$cur" ] || die 2 "thread not in the list"
    cur_run="${cur%%"$TAB"*}"; cur_state="${cur#*"$TAB"}"
    if [ "$cur_run" != "$RRUN" ] || [ "$cur_state" != waiting:reply ]; then
        echo "waiting-threads: refused: the thread's current run is not $RRUN, or it is not waiting on a reply" >&2
        exit 5
    fi
    # prim-ok: a 5 s bounded flock on fd 9; the append is one short write.
    ( himmel_flock -w 5 9 || exit 2
      grep -qxF "$RID $RRUN" "$RETIRED_FILE" 2>/dev/null || printf '%s %s\n' "$RID" "$RRUN" >> "$RETIRED_FILE"
    ) 9>>"$RETIRED_FILE.lock" || die 2 "cannot write the retired file"
    echo "retired $RID $RRUN"
    exit 0
fi

STEM="${DOC##*/}"; STEM="${STEM%.md}"
ACC=""
for f in "$DOCDIR"/*.fleet.json "$DOCDIR"/*.fleet.moved.json; do
    [ -f "$f" ] || continue
    base="${f##*/}"
    own=0
    case "$base" in "$STEM.fleet.json"|"$STEM.fleet.moved.json") own=1 ;; esac
    m="$(jq -ce --argjson own "$own" '
        (.workers // .legs // []) as $rows
        | {bound: [$rows[] | .t3_thread? | select(type == "string" and . != "pending")],
           tomb: [(.t3_tombstones // [])[] | .thread? | select(type == "string")],
           lane: (if $own == 1
                  then [$rows[] | select(.lane? == "t3") | (.doc? | if type == "string" then . else "" end)
                        | split("/") | last | capture("^(?<t>[A-Z][A-Z0-9_]*-[0-9]+)(?![A-Za-z0-9_])") | .t]
                  else [] end)}' "$f" 2>/dev/null)" || die 2 "fleet manifest unreadable: $base"
    ACC="$ACC$m
"
done
MJSON="$(printf '%s' "$ACC" | jq -sc '{bound: (map(.bound) | add // []), tomb: (map(.tomb) | add // []), lane: (map(.lane) | add // [])}')" \
    || die 2 "fleet manifest unreadable"

RETIRED="[]"
if [ -e "$RETIRED_FILE" ]; then
    { [ -f "$RETIRED_FILE" ] && [ -r "$RETIRED_FILE" ]; } || die 2 "retired file unreadable"
    RETIRED="$(jq -Rsc 'split("\n") | map(select(length > 0))' "$RETIRED_FILE" 2>/dev/null)" || die 2 "retired file unreadable"
fi

mirror_done() {
    local st
    [ -r "$MIRROR/$1.md" ] || return 1
    st="$(awk -F'"' '/^---$/ { if (++n == 2) exit; next } n == 1 && /^status: "/ { print $2; exit }' "$MIRROR/$1.md" 2>/dev/null)"
    [ "$st" = Done ]
}

ROWS="$(printf '%s' "$LIST" | jq -r --arg key "$KEY" --arg titles "${HIMMEL_T3_CHIEF_TITLES-Manage T3 Code Sync}" \
    --argjson m "$MJSON" --argjson retired "$RETIRED" '
    ($titles | split("\n") | map(gsub("^\\s+|\\s+$"; "")) | map(select(. != ""))) as $names
    | ("(\\A|[^A-Za-z0-9_])(?<t>" + $key + "-[0-9]+)(\\z|[^A-Za-z0-9_])") as $re
    | .threads[] | select(type == "object")
    | (.title | if type == "string" then . else "" end) as $title
    | ($title | gsub("^\\s+|\\s+$"; "")) as $tt
    | ($title | capture($re) | .t) as $ticket
    | .threadId as $id | .latestRunId as $run
    | select(.state == "waiting" and .waitingOn == "reply")
    | select((.latestRunId | type) == "string" and (.latestRunId | test("\\A[A-Za-z0-9:%._-]{1,512}\\z")))
    | select((.threadId | type) == "string" and (.threadId | test("\\A[A-Za-z0-9][A-Za-z0-9:._-]{0,127}\\z"))
             and (.threadId | startswith("import:") | not))
    | select(.snoozed != true)
    | select(($names | index($tt)) == null and ($tt | ascii_downcase | test("-(chief|console)\\z") | not))
    | select((.updatedAt | type) == "string"
             and (.updatedAt | test("\\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\\.[0-9]+)?Z\\z")))
    | select(($m.bound | index($id)) == null and ($m.tomb | index($id)) == null)
    | select(($m.lane | index($ticket)) == null)
    | select(($retired | index($id + " " + $run)) == null)
    | [$ticket, .threadId, .latestRunId, .updatedAt] | @tsv' 2>/dev/null)" || die 2 "thread list unreadable"

while IFS="$TAB" read -r tk id run upd; do
    [ -n "$tk" ] || continue
    mirror_done "$tk" && continue
    printf '%s\t%s\t%s\t%s\n' "$tk" "$id" "$run" "$upd"
done <<EOF
$ROWS
EOF
exit 0
