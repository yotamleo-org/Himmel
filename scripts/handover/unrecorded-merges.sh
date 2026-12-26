#!/usr/bin/env bash
# standalone-cli: chief — check merges for recorded approvals between handovers
# Exit: 0 all recorded, 1 at least one without a record, 2 usage or something was not checked.
# The trust list read is today's, for older merges too.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO="$(cd "$HERE/../.." && pwd -P)"
CP_DIR="${CP_STATE_DIR:-$HOME/.himmel/state/cp}"
STATE="$CP_DIR/unrecorded-merges.state"
TRUST_LIST=scripts/ci/ci-trust-paths.txt
GH_READ_BIN="$REPO/scripts/lib/gh-read.sh"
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

meta=$("$GH_READ_BIN" repo view --json nameWithOwner,defaultBranchRef,isPrivate --jq '.nameWithOwner + " " + .defaultBranchRef.name + " " + (.isPrivate | tostring)') \
    || not_checked "cannot read the repository"
read -r nwo base private <<<"$meta"
[ -n "$nwo" ] && [ -n "$base" ] || not_checked "cannot read the repository"
[ "$private" = false ] || GH_READ_BIN=gh  # gh-main-ok: another account gets an empty merge search for a private repository, not a refusal

list_merges() {
    "$GH_READ_BIN" pr list --state merged --base "$base" --limit "$1" --search "$2" \
        --json number,headRefOid,mergedAt,updatedAt,changedFiles </dev/null
}

daily_merges() {
    local window batch
    while read -r window; do
        batch=$(list_merges 1000 "merged:$window") || not_checked "cannot list merges in $window"
        jq -e 'type == "array" and length < 1000' <<<"$batch" >/dev/null \
            || not_checked "invalid list or 1000 results in $window"
        printf '%s\n' "$batch"
    done
}

scan() {
cursor="" reported="" since="" ahead=""
if [ -e "$STATE" ]; then
    state=$(cat "$STATE") || not_checked "cannot read $STATE"
    cursor=$(sed -n 's/^cursor //p' <<<"$state")
    reported=$(grep '^reported ' <<<"$state")
fi
started=$(jq -rn 'now | todate') || not_checked "jq failed"
[ -z "$cursor" ] || since=$(jq -rn --arg c "$cursor" '$c | fromdate - 3600 | todate') || not_checked "bad cursor in $STATE"
[[ ! "$cursor" > "$started" ]] || ahead=1
[ -z "$ahead" ] || [ -n "$last" ] || not_checked "the saved time $cursor lies after now; run --last <n> by hand, with n back to the last good run, and it sets the time right"

if [ -z "$last" ] && [ -n "$cursor" ]; then
    list=$(jq -rn --arg start "$since" --arg until_utc "$started" '
        ($until_utc | fromdate) as $stop |
        range(($start | fromdate); $stop; 86400) as $t |
        "\($t | todate)..\([$t + 86400, $stop] | min | todate)"' \
        | daily_merges | jq -s 'add // [] | unique_by(.number)') \
        || not_checked "cannot complete the daily merge searches"
else
    last=${last:-50}
    [ "$last" -le 250 ] || not_checked "--last takes at most 250"
    limit=$((last * 4))
    list=$(list_merges "$limit" "sort:updated-desc") || not_checked "cannot list the merged pull requests"
    jq -e --argjson n "$last" --argjson l "$limit" 'length < $l
        or (([.[].mergedAt] | sort | reverse | .[$n - 1]) >= ([.[].updatedAt] | min))' <<<"$list" >/dev/null \
        || not_checked "$limit pull requests are not enough to identify the last $last merges"
fi
rows=$(jq -r --arg n "$last" 'sort_by(.mergedAt)
    | if $n == "" then . else reverse | .[:($n | tonumber)] | reverse end
    | .[] | "\(.number) \(.headRefOid) \(.mergedAt) \(.changedFiles)"' <<<"$list") \
    || not_checked "cannot parse the list of merged pull requests"

patterns=$("$GH_READ_BIN" api -H 'Accept: application/vnd.github.raw' "repos/$nwo/contents/$TRUST_LIST?ref=$base") \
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
        if ! files=$("$GH_READ_BIN" api --paginate "repos/$nwo/pulls/$pr/files" --jq '.[] | [.filename, .previous_filename // ""] | @tsv') \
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
    if [ "$unchecked" -eq 0 ] && { [ -z "$last" ] || [ -z "$cursor" ] || [ -n "$ahead" ]; }; then
        cursor=$started
    fi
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
