#!/usr/bin/env bash
set -uo pipefail

usage() {
    printf '%s\n' \
        'usage: outside-issue-search.sh --repo <owner/repo> --ticket <KEY> --query <text> [--action new|comment|link] [--limit N]' \
        '       outside-issue-search.sh --check --repo <owner/repo> --ticket <KEY> [--max-age <seconds>]' \
        'exit: 0 ok | 1 check failed or search failed | 2 bad usage | 3 hits found, rerun with --action' >&2
    exit 2
}

repo="" ticket="" query="" action="" limit=20 check=0 max_age=86400
while [ $# -gt 0 ]; do
    case "$1" in
        --repo) repo="${2:-}"; shift 2 || usage ;;
        --ticket) ticket="${2:-}"; shift 2 || usage ;;
        --query) query="${2:-}"; shift 2 || usage ;;
        --action) action="${2:-}"; shift 2 || usage ;;
        --limit) limit="${2:-}"; shift 2 || usage ;;
        --max-age) max_age="${2:-}"; shift 2 || usage ;;
        --check) check=1; shift ;;
        *) usage ;;
    esac
done

case "$repo" in
    */*/* | */ | /* | "" | *[!A-Za-z0-9._/-]*) echo "outside-issue-search: --repo must be <owner>/<repo>" >&2; exit 2 ;;
    */*) ;;
    *) echo "outside-issue-search: --repo must be <owner>/<repo>" >&2; exit 2 ;;
esac
case "$ticket" in
    "" | *[!A-Za-z0-9_-]*) echo "outside-issue-search: --ticket must be a ticket key" >&2; exit 2 ;;
esac
case "$limit" in "" | *[!0-9]*) echo "outside-issue-search: --limit is a whole number" >&2; exit 2 ;; esac
case "$max_age" in "" | *[!0-9]*) echo "outside-issue-search: --max-age is a whole number" >&2; exit 2 ;; esac
case "$action" in "" | new | comment | link) ;; *) echo "outside-issue-search: --action is new, comment or link" >&2; exit 2 ;; esac

state="${HIMMEL_STATE_DIR:-$HOME/.himmel/state}"
record="$state/outside-issue-search/$ticket/${repo/\//__}.json"

if [ "$check" -eq 1 ]; then
    [ -f "$record" ] || { echo "outside-issue-search: no record for $repo / $ticket" >&2; exit 1; }
    made=$(jq -r '.created_epoch // empty' "$record" 2>/dev/null)
    case "$made" in "" | *[!0-9]*) echo "outside-issue-search: unreadable record $record" >&2; exit 1 ;; esac
    age=$(( $(date +%s) - made ))
    if [ "$age" -lt 0 ]; then
        echo "outside-issue-search: record for $repo / $ticket is dated in the future" >&2
        exit 1
    fi
    if [ "$age" -gt "$max_age" ]; then
        echo "outside-issue-search: record for $repo / $ticket is ${age}s old (max ${max_age}s)" >&2
        exit 1
    fi
    echo "$record"
    exit 0
fi

[ -n "$query" ] || usage

pairs=$(printf '%s\n' "$query" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9_\n' ' ' | awk '
    BEGIN { split("the and for with that this from not are can has was but you your", s, " "); for (i in s) stop[s[i]] = 1 }
    { n = 0; for (i = 1; i <= NF; i++) if (length($i) >= 3 && !($i in stop)) w[++n] = $i
      for (i = 1; i < n && i <= 7; i++) print w[i] " " w[i + 1] }')
variants=$(printf '%s\n%s\n' "$query" "$pairs" | awk 'NF && !seen[$0]++' | head -8)

fields="number,title,state,url"
all="[]"
while IFS= read -r q; do
    for kind in issue pr; do
        out=$(gh search "${kind}s" --repo "$repo" --limit "$limit" --json "$fields" -- "$q") || {
            echo "outside-issue-search: gh search ${kind}s failed" >&2; exit 1; }
        all=$(jq -n --argjson a "$all" --argjson o "$out" --arg k "$kind" '$a + [$o[] | . + {kind:$k, w:(1 / ($o | length))}]') || {
            echo "outside-issue-search: unreadable gh output" >&2; exit 1; }
    done
done <<<"$variants"

hits=$(jq 'group_by([.kind, .number]) | map(.[0] + {matched: length, score: (map(.w) | add * 100 | round / 100)})
    | sort_by(-.score, -.number) | .[:15] | map({kind, number, title, state, url, matched, score})' <<<"$all") || {
    echo "outside-issue-search: unreadable gh output" >&2; exit 1; }
count=$(jq 'length' <<<"$hits")

echo "outside-issue-search: $count hit(s) in $repo for: $query"
jq -r '.[] | "  [\(.kind) #\(.number) \(.state) x\(.matched) s\(.score)] \(.title)  \(.url)"' <<<"$hits"

if [ -z "$action" ]; then
    if [ "$count" -eq 0 ]; then
        action=new
    else
        rm -f "$record" || { echo "outside-issue-search: cannot remove the previous record $record" >&2; exit 1; }
        echo "outside-issue-search: hits found; rerun with --action comment|link (or new) to record the choice" >&2
        exit 3
    fi
fi

mkdir -p "$(dirname "$record")" || exit 1
now=$(date +%s)
# shellcheck source=scripts/lib/prim.sh
. "$(dirname "${BASH_SOURCE[0]}")/prim.sh" || exit 1
jq -n --arg repo "$repo" --arg ticket "$ticket" --arg query "$query" --arg action "$action" \
    --argjson hits "$hits" --arg at "$(date -u -d "@$now" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -r "$now" +%Y-%m-%dT%H:%M:%SZ)" \
    --argjson epoch "$now" \
    '{repo:$repo, ticket:$ticket, query:$query, hits:$hits, action:$action, created_at:$at, created_epoch:$epoch}' \
    | atomic_write "$record" || exit 1
echo "outside-issue-search: recorded action=$action in $record"
