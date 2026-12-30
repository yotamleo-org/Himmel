#!/usr/bin/env bash
# Close a pull request with its reason, and list what closing and merging left behind.
# Platform: bash 3.2-safe; needs gh, git, jq.
set -uo pipefail

marker='Closed without a merge: '
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage() {
    echo "usage: pr-close.sh close <pr> (--reason <text> | --replaced-by <pr>)" >&2
    echo "       pr-close.sh list    (read-only; run in the checkout after 'git fetch origin')" >&2
    exit 2
}

gh_read_call() {
    if [ -n "${PR_CLOSE_GH:-}" ]; then "$PR_CLOSE_GH" "$@"; else bash "$here/lib/gh-read.sh" "$@"; fi
}

close_pr() {
    local pr="${1:-}" why=""
    case "$pr" in '' | *[!0-9]*) usage ;; esac
    [ "$#" = 3 ] || usage
    case "$2" in
        --reason)
            case "$3" in *[![:space:]]*) why="$3" ;; *) usage ;; esac ;;
        --replaced-by)
            case "$3" in '' | *[!0-9]*) usage ;; esac
            [ "$3" != "$pr" ] || usage
            why="replaced by #$3" ;;
        *) usage ;;
    esac
    "${PR_CLOSE_GH:-gh}" pr close "$pr" --comment "$marker$why"
}

# shellcheck disable=SC2016
closed_query='query($owner:String!,$name:String!,$endCursor:String){repository(owner:$owner,name:$name){pullRequests(states:CLOSED,first:100,after:$endCursor){pageInfo{hasNextPage endCursor} nodes{number title headRefName closedAt comments(last:100){nodes{body createdAt author{__typename login}}}}}}}'
# shellcheck disable=SC2016
refs_query='query($owner:String!,$name:String!,$endCursor:String){repository(owner:$owner,name:$name){defaultBranchRef{name} refs(refPrefix:"refs/heads/",first:100,after:$endCursor){pageInfo{hasNextPage endCursor} nodes{name target{... on Commit{oid committedDate author{name}}} open:associatedPullRequests(states:OPEN){totalCount} associatedPullRequests(last:20){nodes{number state}}}}}}'

query() {
    gh_read_call api graphql --paginate -F owner='{owner}' -F name='{repo}' -f query="$1"
}

on_main() {
    local oid="$1" merged tree files
    git cat-file -e "$oid^{commit}" 2>/dev/null || { echo "unknown, commit not fetched"; return; }
    if git merge-base --is-ancestor "$oid" origin/main; then echo "yes, in main's history"; return; fi
    merged="$(git merge-tree --write-tree origin/main "$oid" 2>/dev/null)"
    case "$?" in
        0) ;;
        1) echo "unknown, conflicts with main"; return ;;
        *) echo "unknown, no trial merge"; return ;;
    esac
    tree="$(git rev-parse 'origin/main^{tree}')"
    if [ "$merged" = "$tree" ]; then echo "yes, merging changes nothing"; return; fi
    files="$(git diff --name-only "$tree" "$merged" | wc -l | tr -d ' ')"
    echo "no, $files file(s) differ"
}

list() {
    local closed refs silent branches name state author when oid rows=""
    git rev-parse --verify -q origin/main >/dev/null || { echo "pr-close: no origin/main here" >&2; exit 1; }
    closed="$(query "$closed_query")" || { echo "pr-close: closed pull requests not read" >&2; exit 1; }
    refs="$(query "$refs_query")" || { echo "pr-close: branches not read" >&2; exit 1; }
    silent="$(printf '%s' "$closed" | jq -r --arg marker "$marker" '
        def cell: gsub("\\|"; "/") | gsub("[\r\n]+"; " ");
        .data.repository.pullRequests.nodes[]
        | (.closedAt | fromdateiso8601) as $at
        | select([.comments.nodes[]
            | (.createdAt | fromdateiso8601) as $said
            | select((.body | test("^Superseded by #[0-9]"))
                or ($said >= $at - 600 and ((.body | startswith($marker))
                    or ((.author.__typename // "") != "Bot" and $said <= $at + 600)
                    or (.author.login == "dependabot" and $said <= $at))))] == [])
        | "| #\(.number) | \(.closedAt[0:10]) | \(.headRefName | cell) | \(.title | cell) |"')" \
        || { echo "pr-close: closed pull requests not parsed" >&2; exit 1; }
    branches="$(printf '%s' "$refs" | jq -r '
        .data.repository as $r
        | $r.refs.nodes[]
        | select(.name != $r.defaultBranchRef.name)
        | .associatedPullRequests.nodes as $prs
        | select(.open.totalCount == 0)
        | [(.name | gsub("\\|"; "/")),
           ([$prs[] | select(.state == "MERGED")] | if . != [] then "merged #\(.[-1].number)"
              elif $prs != [] then "closed #\($prs[-1].number)" else "never opened" end),
           (.target.author.name // "unknown" | gsub("\\|"; "/")), .target.committedDate[0:10], .target.oid]
        | @tsv')" || { echo "pr-close: branches not parsed" >&2; exit 1; }
    while IFS=$'\t' read -r name state author when oid; do
        [ -n "$name" ] || continue
        rows="$rows| $name | $state | $author | $when ${oid:0:10} | $(on_main "$oid") |
"
    done <<EOF
$branches
EOF
    echo "## Closed without a reason"
    echo
    echo "| pull request | closed | branch | title |"
    echo "|---|---|---|---|"
    [ -z "$silent" ] || printf '%s\n' "$silent"
    echo
    echo "## Left-over branches"
    echo
    echo "| branch | pull request | owner (last commit author) | last commit | content on main |"
    echo "|---|---|---|---|---|"
    printf '%s' "$rows"
}

case "${1:-}" in
    close) shift; close_pr "$@" ;;
    list) [ "$#" = 1 ] || usage; list ;;
    *) usage ;;
esac
