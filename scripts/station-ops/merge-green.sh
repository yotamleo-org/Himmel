#!/usr/bin/env bash
# merge-green.sh - one round over the changes the chief handed in: merges each one that GitHub calls green at exactly the noted version.
# standalone-cli: operator — himmel-merge-green.service starts `run` and `ended`; the chief types `add`, `arm` and `disarm`
# Usage: merge-green.sh run | ended | add <pr> <full version> [<reader model> <judge model> [<guard reader model>]] | wait <pr> | arm | disarm
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
Q="$HOME/.himmel/state/merge-green"
INBOX="$HOME/.himmel/state/chief-inbox.tsv"
CP="$HOME/.himmel/state/cp"
REVIEWS="$HOME/.himmel/state/reviews"
UNITS="$HOME/.config/systemd/user"
TRUST=scripts/ci/ci-trust-paths.txt
PORTED=core/internal/guards/ported.sha256
GITHUB_SILENT=75
unread=0

say() { printf '%s\n' "merge-green: $*"; }
die() { say "$*" >&2; exit 1; }
tell() { printf 'news\t%s\t%s\t%s\n' "$1" "$2" "$3" >> "$INBOX"; }
g() { git -C "$HERE" "$@"; }

repo_name() {
    local url
    url="$(g remote get-url origin)" || return 1
    url="${url#*github.com?}"
    url="${url%.git}"
    [[ $url =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] && printf '%s' "$url"
}

retry() {
    local why
    why="$(grep -m 1 -oE 'not mergeable|rate limit' <<< "$2")" && say "$1 waits for the next round, GitHub says: $why"
}

queue_on() { [ -e "$Q/github-queue" ]; }

queue_id() {
    gh api graphql -f o="${R%/*}" -f r="${R#*/}" -f query="query(\$o:String!,\$r:String!){repository(owner:\$o,name:\$r){mergeQueue(branch:\"main\"){id}}}" \
        --jq '.data.repository|if .mergeQueue then .mergeQueue.id else "none" end'
}

queue_look() {
    gh api graphql -f o="${R%/*}" -f r="${R#*/}" -F n="$1" -f query="query(\$o:String!,\$r:String!,\$n:Int!){repository(owner:\$o,name:\$r){pullRequest(number:\$n){
        id isInMergeQueue timelineItems(last:1,itemTypes:[REMOVED_FROM_MERGE_QUEUE_EVENT]){nodes{... on RemovedFromMergeQueueEvent{createdAt reason}}}}}}" \
        --jq '.data.repository.pullRequest|[.id,.isInMergeQueue,(.timelineItems.nodes[0]|.createdAt // "-",.reason // "-")]|map(tostring)|join(" ")'
}

queue_put() {
    local id since
    id="$(queue_look "$1" | cut -d' ' -f1)" && [ -n "$id" ] || { unread=1; return 0; }
    if since="$(gh api graphql -f i="$id" -f h="$2" -f query="mutation(\$i:ID!,\$h:GitObjectID!){enqueuePullRequest(input:{pullRequestId:\$i,expectedHeadOid:\$h}){mergeQueueEntry{enqueuedAt}}}" \
        --jq '.data.enqueuePullRequest.mergeQueueEntry.enqueuedAt' 2>&1)"; then
        printf '%s %s\n' "$2" "$since" > "$Q/queued/$1" && say "$1 is in GitHub's queue"
    elif retry "$1" "$since"; then
        :
    else
        back "$1" "$2" "GitHub's queue refused: $(tail -n 1 <<< "$since" | tr '\t' ' ' | cut -c1-200)"
    fi
}

queue_leave() {
    local id in
    [ -e "$Q/queued/$1" ] || queue_on || return 0
    read -r id in _ <<< "$(queue_look "$1")"
    case "$in" in
        true) gh api graphql -f i="$id" -f query="mutation(\$i:ID!){dequeuePullRequest(input:{id:\$i}){clientMutationId}}" > /dev/null || return 1 ;;
        false) ;;
        *) return 1 ;;
    esac
}

queue_failed() {
    local run
    run="$(gh api "repos/$R/actions/runs?event=merge_group&status=failure&per_page=100" \
        --jq "[.workflow_runs[]|select((.head_branch|contains(\"/pr-$1-\")) and .created_at >= \"$2\")][0]|select(.)|\"\(.id) \(.html_url)\"")" && [ -n "$run" ] || return 0
    printf ': %s, see %s' "$(gh api "repos/$R/actions/runs/${run%% *}/jobs?per_page=100" --jq '[.jobs[]|select(.conclusion=="failure").name]|join(", ")' | cut -c1-200)" "${run#* }"
}

queue_waits() {
    local head since in when reason
    read -r _ in when reason <<< "$(queue_look "$1")"
    case "$in" in
        true) return 0 ;;
        false) ;;
        *) unread=1; return 0 ;;
    esac
    [ -e "$Q/queued/$1" ] || return 1
    read -r head since < "$Q/queued/$1"
    [ "$head" = "$2" ] || return 1
    [[ $when != - && ! $when < $since ]] || return 0
    case "$reason" in
        merged) ;;
        merge_conflict) back "$1" "$2" "clashes with a change that reached main before it, join main and hand the new version in" ;;
        failed_checks) back "$1" "$2" "failed together with main in GitHub's queue$(queue_failed "$1" "$since")" ;;
        *) back "$1" "$2" "GitHub's queue put it out: $reason" ;;
    esac
}

away() {
    [ "$(cat "$Q/$1")" = "$text" ] || { say "$1 was handed in again during this round, next round"; return 1; }
    mv "$Q/$1" "$Q/$2/$1" && rm -f "$Q/queued/$1"
}

held() { grep -qx "$1" "$Q/holds" || [ -e "$CP/off.pr-$1" ]; }

back() {
    queue_leave "$1" || { unread=1; say "$1 could not be taken out of GitHub's queue, next round"; return 0; }
    away "$1" back || return 0
    printf 'back: %s\n' "$3" >> "$Q/back/$1"
    tell "#$1" "$2" "merge-green: $3"
    say "$1 back: $3"
}

protected() {
    local list rc=0
    list="$(grep -vE '^[[:space:]]*(#|$)' <<< "$1")" || return 2
    HIT="$(grep -m 1 -E -f <(printf '%s\n' "$list"))" || rc=$?
    return "$rc"
}

checks_of() {
    gh api graphql --paginate -f o="${R%/*}" -f r="${R#*/}" -f h="$1" -f query="query(\$o:String!,\$r:String!,\$h:GitObjectID!,\$endCursor:String){repository(owner:\$o,name:\$r){object(oid:\$h){... on Commit{statusCheckRollup{
        contexts(first:100,after:\$endCursor){pageInfo{hasNextPage endCursor} nodes{... on StatusContext{context state createdAt} ... on CheckRun{name status conclusion startedAt checkSuite{workflowRun{event workflow{name}}}}}}}}}}}" \
        --jq '.data.repository.object.statusCheckRollup.contexts.nodes[]?
            |{at: (.startedAt // .createdAt // "9"), name: (.context // .name), from: (.checkSuite.workflowRun|"\(.workflow.name)/\(.event)"),
              word: (if .context then .state elif .status=="COMPLETED" then .conclusion else "" end)}
            |[.at, "\(.name)/\(.from)",
              (if .word=="SUCCESS" then "1 pass" elif .word=="SKIPPED" or .word=="NEUTRAL" then "0 skip" elif .word|IN("FAILURE","ERROR","TIMED_OUT","ACTION_REQUIRED","STARTUP_FAILURE","CANCELLED") then "3 red" else "2 open" end), .name]|@tsv' \
        | LC_ALL=C sort | awk -F'\t' '{ is[$2] = $3; name[$2] = $4 } END { for (k in is) { red += is[k] == "3 red"; open += is[k] == "2 open"; if (is[k] == "1 pass") { good += name[k] == "ci-gate" || name[k] == "tests"; lint += name[k] == "lint" } } print red + 0, open + 0, good + 0, lint + 0 }'
}

one() {
    local pr="$1" note="$Q/$1" head who line state now merge base review counts red open good lint list files points out text rc=0
    text="$(cat "$note")" || return 0
    head="$(head -n 1 <<< "$text" | tr -d '[:space:]')"
    [[ $head =~ ^[0-9a-f]{40}$ ]] || { back "$pr" - "the note does not start with a full version"; return; }
    for who in reader judge; do
        grep -qE "^$who [^:]+: none$" <<< "$text" || { back "$pr" "$head" "the line '$who <model>: none' for exactly this version is missing"; return; }
    done
    if held "$pr"; then back "$pr" "$head" "stands on the hold list"; return; fi
    if [ -s "$Q/only" ] && ! grep -qx "$pr" "$Q/only"; then return; fi

    line="$(gh pr view "$pr" --repo "$R" --json state,headRefOid,mergeable,baseRefName,reviewDecision \
        --jq '[.state,.headRefOid,.mergeable,.baseRefName,.reviewDecision]|join(" ")')" || { unread=1; return; }
    read -r state now merge base review <<< "$line"
    case "$state" in
        OPEN) ;;
        MERGED) away "$pr" "done" && say "$pr MERGED"; return ;;
        CLOSED) back "$pr" "$head" "is closed"; return ;;
        *) unread=1; return ;;
    esac
    [ "$now" = "$head" ] || { back "$pr" "$head" "has a new version $now, hand that one in"; return; }
    [ "$base" = main ] || { back "$pr" "$head" "goes to $base, not to main"; return; }
    [ "$review" != CHANGES_REQUESTED ] || { back "$pr" "$head" "a review asks for changes"; return; }
    [ "$merge" != CONFLICTING ] || { back "$pr" "$head" "clashes with main, join and hand the new version in"; return; }

    counts="$(checks_of "$head")" || { unread=1; return; }
    read -r red open good lint <<< "$counts"
    [ "$open" = 0 ] || { [ "$red" != 0 ] && [ -e "$Q/queued/$pr" ]; } || return 0
    [ "$red" = 0 ] || { back "$pr" "$head" "$red checks are red"; return; }
    if queue_on && queue_waits "$pr" "$head"; then return; fi
    [ "$good" -ge 1 ] || return 0
    [ "$lint" -ge 1 ] || queue_on || { back "$pr" "$head" "its checks are older than the lint job, join main and hand the new version in"; return; }

    if ! grep -qE '^guard reader [A-Za-z0-9][^:]*: none$' <<< "$text"; then
        list="$(gh api -H 'Accept: application/vnd.github.raw' "repos/$R/contents/$TRUST?ref=main")" \
            && files="$(gh api "repos/$R/compare/main...$head" --jq '(.files|length),(.files[]|.filename,(.previous_filename//empty))')" \
            && [ "${files%%$'\n'*}" -gt 0 ] || { unread=1; say "$pr waits: the protected paths or its files could not be read"; return; }
        [ "${files%%$'\n'*}" -lt 300 ] || { back "$pr" "$head" "has more files than GitHub lists, so it needs the line 'guard reader <model>: none'"; return; }
        protected "$list" <<< "${files#*$'\n'}" || rc=$?
        case "$rc" in
            0) back "$pr" "$head" "changes the protected file $HIT, the line 'guard reader <model>: none' is missing"; return ;;
            1) rc=0 ;;
            *) unread=1; say "$pr waits: main's list of protected paths cannot be used"; return ;;
        esac
    fi

    points="$(node "$HERE/../cr/coderabbit-green.mjs" open "$pr" "$head")" || rc=$?
    case "$rc:${points:+some}" in
        0:) ;;
        1:some) back "$pr" "$head" "CodeRabbit's points are neither repaired nor answered: $(tr '\t' ' ' <<< "${points//$'\n'/; }" | cut -c1-400)"; return ;;
        *) unread=1; say "$pr waits: CodeRabbit's points could not be read"; return ;;
    esac

    if held "$pr"; then back "$pr" "$head" "stands on the hold list"; return; fi
    if queue_on; then queue_put "$pr" "$head"; return; fi
    out="$(queue_id)" && [ -n "$out" ] || { unread=1; return; }
    [ "$out" = none ] || { back "$pr" "$head" "main has a merge queue, and the service's switch for it is off"; return; }
    if out="$(gh pr merge "$pr" --repo "$R" --squash --match-head-commit "$head" 2>&1)"; then
        say "$pr merged by this program"
    elif retry "$pr" "$out"; then
        :
    elif grep -q 'part of a stack' <<< "$out" && out="$(gh api -X PUT "repos/$R/pulls/$pr/merge-async" -f merge_method=squash -f sha="$head" 2>&1)"; then
        say "$pr stack merge asked by this program"
    elif grep -q 'already pending' <<< "$out"; then
        say "$pr stack merge still pending, next round"
    else
        back "$pr" "$head" "GitHub refused: $(tail -n 1 <<< "$out" | tr '\t' ' ' | cut -c1-200)"
    fi
}

run() {
    local f
    R="$(repo_name)" || die "cannot read which GitHub repository this is"
    mkdir -p "$Q/done" "$Q/back" "$Q/queued" || die "cannot write $Q"
    [ -r "$Q/holds" ] || die "no readable hold list $Q/holds, nothing merges"
    for f in "$Q"/*; do
        [[ -f $f && ${f##*/} =~ ^[1-9][0-9]*$ ]] && one "${f##*/}"
    done
    python3 "$HERE/whose-red.py" round || say "nobody could say whose red it is, next try in 10 minutes"
    [ "$unread" = 0 ] || exit "$GITHUB_SILENT"
}

ended() {
    mkdir -p "$Q" || die "cannot write $Q"
    if [ "${SERVICE_RESULT:-}" = success ]; then
        touch "$Q/last-round" && rm -f "$Q/told-stuck"
        return
    fi
    [ ! -e "$Q/told-stuck" ] || return 0
    if [ "${EXIT_STATUS:-}" = "$GITHUB_SILENT" ]; then
        [ -e "$Q/last-round" ] || touch "$Q/last-round"
        [ -n "$(find "$Q/last-round" -mmin +15)" ] || return 0
        tell - - "CHIEF: merge-green: GitHub has not answered fully for 15 minutes, changes may wait (journalctl --user -u himmel-merge-green)"
    else
        tell - - "CHIEF: merge-green: a round failed (${SERVICE_RESULT:-unknown}, ${EXIT_STATUS:-no code}), nothing merges until it is repaired (journalctl --user -u himmel-merge-green)"
    fi
    touch "$Q/told-stuck"
}

worse_sums() {
    local sums sum blob file
    sums="$(g show "$1:$PORTED")" || return 1
    while read -r sum blob file; do
        [ "$(g rev-parse -q --verify "$1:$file")" = "$blob" ] && [ "$(g show "$1:$file" | sha256sum | cut -d' ' -f1)" = "$sum" ] \
            || printf '%s\n' "$file $sum"
    done < <(awk 'NF == 3' <<< "$sums")
}

looked() { awk -F'\t' -v who="$2" '$1 == who { name = $2 } END { print name }' "$REVIEWS/$1"; }

add() {
    local pr="$1" head="$2" now tree new ours theirs worse rc=0 not="$1 not handed in:"
    [[ $pr =~ ^[1-9][0-9]*$ && $head =~ ^[0-9a-f]{40}$ ]] || die "add needs the number and the full version"
    if [ $# = 2 ]; then
        [ -r "$REVIEWS/$head" ] || die "$not there is no record of its reviewers"
        set -- "$pr" "$head" "$(looked "$head" reader)" "$(looked "$head" judge)" "$(looked "$head" "guard reader")"
        [ -n "$3" ] && [ -n "$4" ] || die "$not reader or judge is missing in the record"
    fi
    g fetch -q origin +refs/heads/main:refs/remotes/origin/main "+refs/pull/$pr/head:refs/tmp/pr$pr" || die "$not GitHub does not give its version"
    now="$(g rev-parse "refs/tmp/pr$pr")"
    [ "$now" = "$head" ] || die "$not its version is $now"
    g diff --stat "origin/main...$head" | tail -n 14
    tree="$(g merge-tree --write-tree origin/main "$head")" || die "$not it clashes with main"
    { ours="$(worse_sums origin/main)" && theirs="$(worse_sums "$tree")"; } || die "$not $PORTED cannot be read"
    worse="$(grep -vxF "$ours" <<< "$theirs")"
    [ -z "$worse" ] || die "$not the sums of the Go program's checks are worse than main's: ${worse//$'\n'/ }"
    if [ -z "${5:-}" ]; then
        protected "$(g show "origin/main:$TRUST")" < <(g -c core.quotePath=false diff --no-renames --name-only "origin/main...$head") || rc=$?
        [ "$rc" != 0 ] || die "$not the protected file $HIT needs a guard reader"
        [ "$rc" = 1 ] || die "$not main's list of protected paths cannot be used"
    fi
    mkdir -p "$Q/back" || die "cannot write $Q"
    new="$Q/.$pr.new"
    { printf '%s\n' "$head" "reader $3: none" "judge $4: none"; [ -z "${5:-}" ] || printf 'guard reader %s: none\n' "$5"; } > "$new" \
        && mv "$new" "$Q/$pr" && rm -f "$Q/back/$pr" "$Q/done/$pr" && say "$pr handed in"
}

wait_for() {
    [[ $1 =~ ^[1-9][0-9]*$ ]] || die "wait needs the number"
    local answer="$HOME/.himmel/state/whose-red/answers/$1.json" why head looks=0
    while :; do
        while [ -e "$Q/$1" ]; do looks=0; sleep "${MERGE_GREEN_LOOK:-20}"; done
        [ -e "$Q/back/$1" ] || break
        why="$(tail -n 1 "$Q/back/$1")" head="$(head -n 1 "$Q/back/$1")"
        if [[ $why =~ ^back:\ [0-9]+\ checks\ are\ red$ ]] && [ "$looks" -lt 60 ]; then
            if ! grep -qsF "$head" "$answer"; then
                looks=$((looks + 1))
            elif ! grep -qF '"waits": true' "$answer"; then
                looks=60
            fi
            [ "$looks" = 60 ] || { sleep "${MERGE_GREEN_LOOK:-20}"; continue; }
        fi
        say "$1 came $why"
        ! grep -qsF "$head" "$answer" || python3 "$HERE/whose-red.py" say "$1"
        exit 1
    done
    [ -e "$Q/done/$1" ] || die "$1 is not handed in"
    say "$1 is on main"
}

arm() {
    local root u
    [ "$(uname -s)" = Linux ] || die "Linux with systemd only"
    root="$(g rev-parse --path-format=absolute --git-common-dir)" || die "cannot find the main checkout"
    root="$(dirname "$root")"
    [[ $root =~ ^/[A-Za-z0-9._/@+-]+$ ]] || die "a unit cannot carry the path $root"
    mkdir -p "$Q" "$UNITS" || die "cannot write $Q or $UNITS"
    for u in service timer; do
        sed "s|@HIMMEL_ROOT@|$root|g" "$HERE/units/himmel-merge-green.$u" > "$UNITS/himmel-merge-green.$u" || die "cannot write the $u file"
    done
    { systemctl --user daemon-reload && systemctl --user enable --now himmel-merge-green.timer; } || die "the timer did not start"
    [ -r "$Q/holds" ] || say "write the hold list $Q/holds (it may be empty): without it nothing merges"
    [ "$(loginctl show-user "$(id -u)" -p Linger --value)" = yes ] || say "after a restart it waits until you sign in; to change that: loginctl enable-linger"
    say "armed"
}

disarm() {
    systemctl --user disable --now himmel-merge-green.timer || die "the timer did not stop, nothing removed"
    rm -f "$UNITS/himmel-merge-green.service" "$UNITS/himmel-merge-green.timer"
    systemctl --user daemon-reload
    say "disarmed; a round that is running still ends"
}

case "${1:-}:$#" in
    run:1 | ended:1 | arm:1 | disarm:1) "$1" ;;
    add:3 | add:5 | add:6) shift; add "$@" ;;
    wait:2) wait_for "$2" ;;
    *) die "usage: merge-green.sh run | ended | add <pr> <full version> [<reader model> <judge model> [<guard reader model>]] | wait <pr> | arm | disarm" ;;
esac
