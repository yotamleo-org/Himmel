#!/usr/bin/env bash
# scripts/t3/chief-threads-check.sh - find settled chief-role T3 Code threads, and unsettled
# ones that hold an open linked PR (T3 settles a thread when its linked PR merges).
# Platform: POSIX bash 3.2+, jq.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
BIN="${T3_SEND_BIN:-$HOME/.t3/bin/t3}"
PROJECT="${T3_SEND_PROJECT:-$(cd "$HERE/../.." && pwd -P)}"
TITLES="${HIMMEL_T3_CHIEF_TITLES-Manage T3 Code Sync}"
HOURS="${T3_CHIEF_CHECK_WINDOW_HOURS:-24}"
WAKE=0
die() { echo "chief-threads-check: $2" >&2; exit "$1"; }

[ $# -le 1 ] || die 2 "usage: chief-threads-check.sh [--wake]"
case "${1:-}" in
    "") ;;
    --wake) WAKE=1 ;;
    -h|--help)
        cat <<'USAGE'
chief-threads-check.sh - list chief threads that T3 settled, and unsettled ones that hold a linked PR.

Usage: chief-threads-check.sh [--wake]
  --wake  send a wake message to the settled threads named in HIMMEL_T3_CHIEF_TITLES

A chief thread has a title that ends in -chief or -console, or one listed in
HIMMEL_T3_CHIEF_TITLES (one per line, default "Manage T3 Code Sync"). Imported threads are left out.
Prints: SETTLED <id> <title> <settledAt>
        LINKED-PR <id> <title> linked=<n> open=<m>     (T3 settles a thread that holds a merged PR)
T3_CHIEF_CHECK_WINDOW_HOURS (default 24): older settled threads are left out.
T3_SEND_BIN, T3_SEND_PROJECT: as for t3-send.sh.
Exit codes: 0 nothing to report, 1 something reported, 2 usage or an unreadable thread list.
USAGE
        exit 0 ;;
    *) die 2 "usage: chief-threads-check.sh [--wake]" ;;
esac
case "$HOURS" in ""|*[!0-9]*) die 2 "T3_CHIEF_CHECK_WINDOW_HOURS must be a whole number" ;; esac
command -v jq >/dev/null 2>&1 || die 2 "jq is required"

LIST="$("$BIN" thread list --json --project "$PROJECT" 2>&1)" || die 2 "thread list failed: $LIST"
printf '%s' "$LIST" | jq -e 'type == "array"' >/dev/null 2>&1 || die 2 "thread list did not print a JSON array"

ROWS="$(printf '%s' "$LIST" | jq -r --arg extra "$TITLES" --argjson hours "$HOURS" '
    ($extra | split("\n") | map(gsub("^\\s+|\\s+$"; "")) | map(select(. != ""))) as $names
    | (now - ($hours * 3600)) as $since
    | .[] | select(.settled == true)
    | select((.threadId | startswith("import:")) | not)
    | select((.settledAt // "") != "" and ((.settledAt | sub("\\.[0-9]+"; "") | fromdateiso8601) >= $since))
    | (.title // "") as $t | ($t | gsub("^\\s+|\\s+$"; "")) as $tt
    | ($names | index($tt) != null) as $listed
    | select($listed or ($tt | ascii_downcase | test("-(chief|console)$")))
    | [.threadId, $t, .settledAt, (if $listed then "1" else "0" end)] | @tsv')" || die 2 "could not filter the thread list (bad settledAt or thread entry)"

PRROWS="$(printf '%s' "$LIST" | jq -r --arg extra "$TITLES" '
    ($extra | split("\n") | map(gsub("^\\s+|\\s+$"; "")) | map(select(. != ""))) as $names
    | .[] | select(.settled != true)
    | select((.threadId | startswith("import:")) | not)
    | select((.pullRequestCount // 0) > 0)
    | (.title // "") as $t | ($t | gsub("^\\s+|\\s+$"; "")) as $tt
    | select(($names | index($tt) != null) or ($tt | ascii_downcase | test("-(chief|console)$")))
    | [.threadId, $t, (.pullRequestCount | tostring), ((.openPullRequestCount // 0) | tostring)] | @tsv')" || die 2 "could not filter the thread list (bad thread entry)"

[ -n "$ROWS" ] || [ -n "$PRROWS" ] || exit 0
MSG="A chief-role thread was settled (T3 closed its process). You are woken by chief-threads-check; resume your role and tell your chief you are back."
while IFS="$(printf '\t')" read -r id title at listed; do
    [ -n "$id" ] || continue
    if [ "$listed" = 1 ]; then
        echo "SETTLED $id $title $at"
        if [ "$WAKE" = 1 ]; then
            printf '%s\n' "$MSG" | "$HERE/t3-send.sh" "$id" - >/dev/null 2>&1
            echo "  wake-send rc=$?"
        fi
    else
        echo "SETTLED $id $title $at (report only: not in HIMMEL_T3_CHIEF_TITLES)"
    fi
done <<EOF2
$ROWS
EOF2
while IFS="$(printf '\t')" read -r id title n open; do
    [ -n "$id" ] && echo "LINKED-PR $id $title linked=$n open=$open"
done <<EOF3
$PRROWS
EOF3
exit 1
