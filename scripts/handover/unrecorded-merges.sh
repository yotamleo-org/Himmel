#!/usr/bin/env bash
# unrecorded-merges.sh [--last <n>] [--dry-run] - report merges without a recorded approval to the chief.
# Exit: 0 all recorded, 1 at least one without a record, 2 usage or something was not checked.
# The trust list read is today's, for older merges too.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO="$(cd "$HERE/../.." && pwd -P)"
CP_DIR="${CP_STATE_DIR:-$HOME/.himmel/state/cp}"
STATE="$CP_DIR/unrecorded-merges.state"
TRUST_LIST=scripts/ci/ci-trust-paths.txt
GH_BIN=gh
last="" dry=0

not_checked() { echo "unrecorded-merges: NOT CHECKED: $1" >&2; exit 2; }

while [ "$#" -gt 0 ]; do
    case "$1" in
        --last) case "${2:-}" in ''|0*|*[!0-9]*) not_checked "--last needs a number" ;; esac; last=$2; shift 2 ;;
        --dry-run) dry=1; shift ;;
        *) not_checked "unknown argument: $1" ;;
    esac
done

# shellcheck source=../lib/load-dotenv.sh
. "$REPO/scripts/lib/load-dotenv.sh" && load_dotenv HANDOVER_DIR 2>/dev/null
# shellcheck source=../lib/handover-path.sh
. "$REPO/scripts/lib/handover-path.sh" || not_checked "cannot load scripts/lib/handover-path.sh"
# shellcheck source=../lib/prim.sh
. "$REPO/scripts/lib/prim.sh" || not_checked "cannot load scripts/lib/prim.sh"
# shellcheck source=../lib/go-gate.sh
. "$REPO/scripts/lib/go-gate.sh" || not_checked "cannot load scripts/lib/go-gate.sh"
cd "$REPO" || not_checked "cannot enter $REPO"

root=$(go_resolve_root "$REPO") || not_checked "cannot resolve the handover root"
go_dir="$root/.locks/go"
[ -d "$go_dir" ] && [ -r "$go_dir" ] && [ -x "$go_dir" ] || not_checked "cannot read $go_dir"

meta=$("$GH_BIN" repo view --json nameWithOwner,defaultBranchRef --jq '.nameWithOwner + " " + .defaultBranchRef.name') \
    || not_checked "cannot read the repository"
read -r nwo base <<<"$meta"
[ -n "$nwo" ] && [ -n "$base" ] || not_checked "cannot read the repository"

scan() {
cursor="" reported=""
if [ -e "$STATE" ]; then
    state=$(cat "$STATE") || not_checked "cannot read $STATE"
    cursor=$(sed -n 's/^cursor //p' <<<"$state")
    reported=$(grep '^reported ' <<<"$state")
fi
started=$(jq -rn 'now | todate') || not_checked "jq failed"

search="sort:updated-desc" limit=200
if [ -z "$last" ] && [ -n "$cursor" ]; then
    since=$(jq -rn --arg c "$cursor" '$c | fromdate - 3600 | todate') || not_checked "bad cursor in $STATE"
    search="merged:>=$since $search"
else
    last=${last:-50}
    [ "$last" -le 250 ] || not_checked "--last takes at most 250"
    limit=$((last * 4))
fi
list=$("$GH_BIN" pr list --state merged --base "$base" --limit "$limit" --search "$search" \
    --json number,headRefOid,mergedAt,updatedAt,changedFiles) || not_checked "cannot list the merged pull requests"
if [ -z "$last" ]; then
    [ "$(jq length <<<"$list")" -lt "$limit" ] || not_checked "more than $limit merges since $cursor; run with --last"
else
    jq -e --argjson n "$last" --argjson l "$limit" 'length < $l
        or (([.[].mergedAt] | sort | reverse | .[$n - 1]) >= ([.[].updatedAt] | min))' <<<"$list" >/dev/null \
        || not_checked "$limit pull requests are not enough to tell the last $last merges; ask for more with --last"
fi
rows=$(jq -r --arg n "${last:-$limit}" 'sort_by(.mergedAt) | reverse | .[:($n | tonumber)] | reverse
    | .[] | "\(.number) \(.headRefOid) \(.mergedAt) \(.changedFiles)"' <<<"$list") \
    || not_checked "cannot parse the list of merged pull requests"

patterns=$("$GH_BIN" api -H 'Accept: application/vnd.github.raw' "repos/$nwo/contents/$TRUST_LIST?ref=$base") \
    || not_checked "cannot read $TRUST_LIST"
patterns=$(sed 's/^[[:space:]]*//; s/[[:space:]]*$//; /^$/d; /^#/d' <<<"$patterns")
[ -n "$patterns" ] || not_checked "$TRUST_LIST is empty"

thread=""
if [ "$dry" -eq 0 ]; then
    thread=$(jq -r --arg n "$nwo" '[.chiefs[] | select((.nwo | ascii_downcase) == ($n | ascii_downcase)
        and .mode == "t3" and .primary == true and .state == "active") | .threadId][0] // empty' \
        "$CP_DIR/chief-target.json") || thread=""
fi

checked=0 missed=0 unchecked=0
while read -r pr head at changed <&3; do
    [ -n "$pr" ] || continue
    why=""
    go="$go_dir/$pr.$head"
    if [ ! -e "$go" ]; then
        why="no approval file for the merged head"
    elif ! body=$(cat "$go"); then
        echo "not checked: #$pr: cannot read $go"; unchecked=$((unchecked + 1)); continue
    elif ! grep -qxF "head=$head" <<<"$body"; then
        why="the approval file does not name the merged head"
    elif ! grep -q '^trust-reviewed=.*[^[:space:]]' <<<"$body"; then
        if ! files=$("$GH_BIN" api --paginate "repos/$nwo/pulls/$pr/files" --jq '.[] | [.filename, .previous_filename // ""] | @tsv') \
            || [ "$(grep -c . <<<"$files")" -ne "$changed" ]; then
            echo "not checked: #$pr: cannot read its changed files"; unchecked=$((unchecked + 1)); continue
        fi
        names=$(tr '\t' '\n' <<<"$files" | sed '/^$/d')
        hit=$(grep -E -f <(printf '%s\n' "$patterns") <<<"$names")
        rc=$?
        hit=${hit%%$'\n'*}
        if [ "$rc" -gt 1 ]; then
            echo "not checked: #$pr: cannot match $TRUST_LIST"; unchecked=$((unchecked + 1)); continue
        fi
        [ "$rc" -ne 0 ] || why="changes $hit, and the approval has no judge line"
    fi
    checked=$((checked + 1))
    [ -n "$why" ] || continue
    if grep -qxF "reported $pr $head" <<<"$reported"; then missed=$((missed + 1)); continue; fi
    msg="Merge without a recorded approval: #$pr in $nwo (head ${head:0:12}, merged $at): $why."
    echo "$msg"
    if [ "$dry" -eq 0 ]; then
        if [ -z "$thread" ] || ! bash "$REPO/scripts/t3/t3-send.sh" --idempotency-key "unrecorded-$pr-${head:0:12}" "$thread" - <<<"$msg"; then
            echo "not sent: #$pr: no message reached the chief's thread"; unchecked=$((unchecked + 1)); continue
        fi
        reported+=$'\n'"reported $pr $head"
    fi
    missed=$((missed + 1))
done 3<<<"$rows"

echo "unrecorded-merges: $checked checked, $missed without a recorded approval, $unchecked not checked"
if [ "$dry" -eq 0 ]; then
    short=0
    if [ -n "$last" ] && [ -n "$cursor" ]; then
        read -r _ _ oldest _ <<<"$rows"
        since=$(jq -rn --arg c "$cursor" '$c | fromdate - 3600 | todate') || not_checked "bad cursor in $STATE"
        [ "$(grep -c . <<<"$rows")" -lt "$last" ] || [[ ! $oldest > $since ]] || short=1
    fi
    [ "$unchecked" -gt 0 ] || [ "$short" -eq 1 ] || cursor=$started
    body=$(grep '^reported ' <<<"$reported")
    [ -z "$cursor" ] || body="cursor $cursor"$'\n'"$body"
    if ! { mkdir -p "$CP_DIR" && staged=$(mktemp "$STATE.XXXXXX") \
        && printf '%s\n' "$body" >"$staged" && mv "$staged" "$STATE"; }; then
        not_checked "cannot write $STATE"
    fi
fi
[ "$unchecked" -eq 0 ] || exit 2
[ "$missed" -eq 0 ] || exit 1
}

if [ "$dry" -eq 1 ]; then scan; exit; fi
mkdir -p "$CP_DIR" || not_checked "cannot create $CP_DIR"
with_lock "$STATE.lock" scan
