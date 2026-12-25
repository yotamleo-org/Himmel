#!/usr/bin/env bash
# Shared head-tagged PR snapshots. CLI: <owner/repo> <ttl> <pr>...
# Platform guard: bash 3.2+. Output: gh-shaped JSON array, or
# nonzero with no stdout. REST head reads validate even TTL hits; misses use
# one aliased GraphQL query. Continuation pages never become silent truncation.
set -uo pipefail
umask 077
GH="${GH_CMD:-gh}"
files_of() (
    nwo=$1 pr=$2 head=$3
    q='"\(.head.sha)|\(.changed_files)"'
    command -v jq >/dev/null 2>&1 || exit 1
    meta=$("$GH" api "repos/$nwo/pulls/$pr" --jq "$q" 2>/dev/null) || exit 1
    [ "${meta%%|*}" = "$head" ] || exit 1
    count=${meta#*|}
    case "$count" in ''|*[!0-9]*) exit 1 ;; esac
    files=$("$GH" api --paginate "repos/$nwo/pulls/$pr/files" \
        --jq '.[] | {filename, previous_filename, status, patch} | @json' 2>/dev/null) || exit 1
    names=$(printf '%s' "$files" | jq -r '.filename') || exit 1
    listed=0
    if [ -n "$names" ]; then
        [ "$(printf '%s\n' "$names" | wc -l | tr -d ' ')" -lt 3000 ] || exit 1
        listed=$(printf '%s\n' "$names" | LC_ALL=C sort -u | wc -l | tr -d ' ')
    fi
    [ "$listed" -eq "$count" ] || exit 1
    meta=$("$GH" api "repos/$nwo/pulls/$pr" --jq "$q" 2>/dev/null) || exit 1
    [ "${meta%%|*}" = "$head" ] || exit 1
    [ -z "$files" ] || printf '%s\n' "$files"
)
if [ "${1:-}" = --files ]; then
    [ "$#" -eq 4 ] || exit 1
    files_of "$2" "$3" "$4"
    exit
fi
nwo="${1:-}"; ttl="${2:-}"; shift 2 2>/dev/null || exit 1
case "$nwo" in ''|*[!A-Za-z0-9._/-]*|*/*/*|/*|*/) exit 1 ;; */*) ;; *) exit 1 ;; esac
case "$ttl" in ''|*[!0-9]*) exit 1 ;; esac
[ "$#" -gt 0 ] || exit 1
for pr in "$@"; do
    case "$pr" in ''|0*|*[!0-9]*) exit 1 ;; esac
done
command -v jq >/dev/null 2>&1 || exit 1
dir="${GH_PR_SNAPSHOT_CACHE_DIR:-${HOME:-/tmp}/.himmel/state/pr-snapshot}"
(umask 077; mkdir -p "$dir") || exit 1
repository="${GH_HOST:-github.com}/$nwo"
key=$(printf '%s' "$repository" | cksum | awk '{print $1}')
lock="$dir/$key.lock"
lock_wait="${GH_PR_SNAPSHOT_LOCK_WAIT:-30}"
case "$lock_wait" in ''|*[!0-9]*|????*) lock_wait=30 ;; esac
lock_wait=$((10#$lock_wait))
lock_tries=$((lock_wait * 5))
# prim-ok: a bounded wait on a try-lock that fails closed; with_lock waits without bound
until mkdir "$lock" 2>/dev/null; do
    if [ "$lock_tries" -le 0 ]; then
        holder='?'; IFS= read -r holder 2>/dev/null < "$lock/pid" || holder='?'
        echo "gh-pr-snapshot: $lock still held by pid $holder after ${lock_wait} s" >&2
        exit 1
    fi
    lock_tries=$((lock_tries - 1))
    sleep 0.2
done
printf '%s\n' "$$" > "$lock/pid"
# prim-ok: the work dir sits in the cache dir beside the lock so a published snapshot is a same-filesystem mv; tmpdir would use TMPDIR
work=$(mktemp -d "$dir/.snapshot.XXXXXX") || { rm -f "$lock/pid"; rmdir "$lock"; exit 1; }
trap 'rm -rf "$work"; rm -f "$lock/pid"; rmdir "$lock" 2>/dev/null' EXIT
trap 'exit 1' HUP INT TERM
now=$(date +%s)
owner=${nwo%%/*}; repo=${nwo#*/}
# shellcheck disable=SC2016  # GraphQL variables, not shell expansions.
query='query($o:String!,$r:String!){repository(owner:$o,name:$r){'
misses=""
head_now() { "$GH" api "repos/$nwo/pulls/$1" --jq '.head.sha' 2>/dev/null; }
valid_head() { [ "${#1}" -eq 40 ] && case "$1" in *[!0-9a-f]*) return 1 ;; esac; }
validation='def valid:
    (.mergeStateStatus | type == "string") and (.body | type == "string") and
    (.commits | type == "array" and length > 0) and all(.commits[];
        (.oid | type == "string" and test("^[0-9a-f]{40}$")) and (.messageHeadline | type == "string") and
        (.messageBody == null or (.messageBody | type == "string")) and
        (.parents.totalCount | type == "number" and . >= 0 and . == floor)) and
    (.reviewThreads.nodes | type == "array") and all(.reviewThreads.nodes[]; (.isResolved | type == "boolean") and (.comments.nodes | type == "array") and (.lastComments.nodes | type == "array")) and
    (.reviewThreads.pageInfo.hasNextPage == false) and
    (.isCrossRepository | type == "boolean") and (.authorIsBot | type == "boolean") and
    (.author == null or (.author | type == "string")) and (.authorId == null or (.authorId | type == "string")) and
    (.statusCheckRollup == null or ((.statusCheckRollup | type == "array") and
        all(.statusCheckRollup[]; .__typename == "CheckRun" or .__typename == "StatusContext")));'
for pr in "$@"; do
    head=$(head_now "$pr") || exit 1
    valid_head "$head" || exit 1
    printf '%s\n' "$head" > "$work/$pr.head"
    file="$dir/$key-$pr.json"
    if jq -e --arg repository "$repository" --arg h "$head" --argjson n "$pr" --argjson now "$now" --argjson ttl "$ttl" "$validation"'
        .repository == $repository and .head == $h and .value.headRefOid == $h and .value.number == $n and (.value | valid) and
        (.at | type == "number") and ($now - .at >= 0 and $now - .at < $ttl)
    ' "$file" >/dev/null 2>&1; then
        jq '.value' "$file" > "$work/$pr.json" || exit 1
    else
        misses="$misses $pr"
        query="$query p$pr:pullRequest(number:$pr){number headRefOid mergeStateStatus reviewDecision body state title headRefName isDraft mergedAt author{__typename login ...on User{id} ...on Bot{id}} isCrossRepository commits(first:100){nodes{commit{oid messageHeadline messageBody parents{totalCount}}} pageInfo{hasNextPage endCursor}} reviewThreads(first:100){nodes{id isResolved resolvedBy{login} path line originalLine comments(first:1){nodes{author{login}}} lastComments:comments(last:5){totalCount nodes{author{__typename login}}}} pageInfo{hasNextPage endCursor}} statusCheckRollup{contexts(first:100){nodes{__typename ...on CheckRun{name status conclusion startedAt completedAt detailsUrl checkSuite{workflowRun{workflow{name}}}} ...on StatusContext{context state createdAt}} pageInfo{hasNextPage endCursor}}}}"
    fi
done
query="$query }}"
if [ -n "$misses" ]; then
    "$GH" api graphql -f "query=$query" -f o="$owner" -f r="$repo" > "$work/reply" 2>/dev/null || exit 1
    jq -e '(.errors // [] | length) == 0 and (.data.repository | type == "object")' "$work/reply" >/dev/null 2>&1 || exit 1
    for pr in $misses; do
        jq -e ".data.repository.p$pr" "$work/reply" > "$work/$pr.raw" || exit 1
        head=$(cat "$work/$pr.head")
        jq -e --arg h "$head" --argjson n "$pr" '
            .number == $n and .headRefOid == $h and
            (.mergeStateStatus | type == "string") and (.body | type == "string") and
            (.commits.nodes | type == "array" and length > 0) and
            all(.commits.nodes[].commit; (.oid | type == "string" and test("^[0-9a-f]{40}$")) and
                (.messageHeadline | type == "string") and (.messageBody == null or (.messageBody | type == "string")) and
                (.parents.totalCount | type == "number" and . >= 0 and . == floor)) and
            (.reviewThreads.nodes | type == "array") and all(.reviewThreads.nodes[]; (.isResolved | type == "boolean")) and
            (.isCrossRepository | type == "boolean") and
            (.author == null or ((.author | type == "object") and (.author.__typename | type == "string") and (.author.login | type == "string"))) and
            (.statusCheckRollup == null or ((.statusCheckRollup.contexts.nodes | type == "array") and
                all(.statusCheckRollup.contexts.nodes[]; .__typename == "CheckRun" or .__typename == "StatusContext")))
        ' "$work/$pr.raw" >/dev/null 2>&1 || exit 1
        for field in commits reviewThreads statusCheckRollup; do
            case "$field" in
                commits) path='.commits'; selection='nodes{commit{oid messageHeadline messageBody parents{totalCount}}}'; connection='commits' ;;
                reviewThreads) path='.reviewThreads'; selection='nodes{id isResolved resolvedBy{login} path line originalLine comments(first:1){nodes{author{login}}} lastComments:comments(last:5){totalCount nodes{author{__typename login}}}}'; connection='reviewThreads' ;;
                statusCheckRollup) path='.statusCheckRollup.contexts'; selection='nodes{__typename ...on CheckRun{name status conclusion startedAt completedAt detailsUrl checkSuite{workflowRun{workflow{name}}}} ...on StatusContext{context state createdAt}}'; connection='contexts' ;;
            esac
            [ "$field" != statusCheckRollup ] || ! jq -e '.statusCheckRollup == null' "$work/$pr.raw" >/dev/null || continue
            pages=1; seen='|'
            while :; do
                more=$(jq -r "$path.pageInfo.hasNextPage" "$work/$pr.raw") || exit 1
                case "$more" in false) break ;; true) ;; *) exit 1 ;; esac
                cursor=$(jq -er "$path.pageInfo.endCursor | select(type == \"string\" and length > 0)" "$work/$pr.raw") || exit 1
                case "$seen" in *"|$cursor|"*) exit 1 ;; esac
                seen="$seen$cursor|"; pages=$((pages + 1))
                [ "$pages" -le 50 ] || exit 1
                chunk="$connection(first:100,after:\$c){$selection pageInfo{hasNextPage endCursor}}"
                [ "$field" != statusCheckRollup ] || chunk="statusCheckRollup{$chunk}"
                q="query(\$o:String!,\$r:String!,\$n:Int!,\$c:String!){repository(owner:\$o,name:\$r){pullRequest(number:\$n){headRefOid $chunk}}}"
                "$GH" api graphql -f "query=$q" -f o="$owner" -f r="$repo" -F n="$pr" -f c="$cursor" > "$work/page" 2>/dev/null || exit 1
                jq -e --arg h "$head" '(.errors // [] | length) == 0 and .data.repository.pullRequest.headRefOid == $h' "$work/page" >/dev/null 2>&1 || exit 1
                jq --slurpfile page "$work/page" "$path as \$old | (\$page[0].data.repository.pullRequest $path) as \$new | if (\$new.nodes | type) != \"array\" then error(\"unreadable page\") else $path = {nodes:(\$old.nodes + \$new.nodes),pageInfo:\$new.pageInfo} end" "$work/$pr.raw" > "$work/next" || exit 1
                mv "$work/next" "$work/$pr.raw" || exit 1
            done
        done
        jq '{number,headRefOid,mergeStateStatus,reviewDecision,body,state,title,headRefName,isDraft,mergedAt,isCrossRepository,
            author:(if .author == null then null elif .author.__typename == "Bot" then "app/" + .author.login else .author.login end),
            authorIsBot:(.author != null and .author.__typename == "Bot"), authorId:(.author.id // null),
            commits:[.commits.nodes[].commit], reviewThreads:.reviewThreads,
            statusCheckRollup:(if .statusCheckRollup == null then null else [.statusCheckRollup.contexts.nodes[] |
                if .__typename == "CheckRun" then . + {workflowName:(.checkSuite.workflowRun.workflow.name // "")} | del(.checkSuite) else . end] end)}' "$work/$pr.raw" > "$work/$pr.json" || exit 1
        jq -e "$validation valid" "$work/$pr.json" >/dev/null 2>&1 || exit 1
    done
fi
for pr in "$@"; do
    head=$(cat "$work/$pr.head")
    head_after=$(head_now "$pr") || exit 1
    [ "$head_after" = "$head" ] || exit 1
done
for pr in $misses; do
    head=$(cat "$work/$pr.head")
    jq -n --arg repository "$repository" --arg head "$head" --argjson at "$now" --slurpfile v "$work/$pr.json" '{repository:$repository,head:$head,at:$at,value:$v[0]}' > "$work/cache" || exit 1
    mv "$work/cache" "$dir/$key-$pr.json" || exit 1
done
set -- "$@"
files=()
for pr in "$@"; do files[${#files[@]}]="$work/$pr.json"; done
jq -s '.' "${files[@]}"
