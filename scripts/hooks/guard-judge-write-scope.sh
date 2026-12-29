#!/usr/bin/env bash
# agent_type is the subagent's name inside a subagent call (code.claude.com/docs/en/hooks, "Common input fields": "For
# subagents, the subagent's type takes precedence"; the sub-agents page: a subagent's name "is what hooks receive as
# agent_type").
# A security fence: fails closed for a judge, judge-ro, closure-writer or closure-critic payload. Bypass (single run, launching shell): JUDGE_WRITE_SCOPE_OK=1.
set -uo pipefail

[ "${JUDGE_WRITE_SCOPE_OK:-0}" != "1" ] || exit 0
closure=0

if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "guard-judge-write-scope.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
deny() {
    local pr=${2:-"<PR>"} primary here common msg reason
    here=${BASH_SOURCE[0]%/*}
    [ "$here" != "${BASH_SOURCE[0]}" ] || here=.
    unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
        GIT_PREFIX GIT_IMPLICIT_WORK_TREE GIT_GRAFT_FILE GIT_REPLACE_REF_BASE GIT_SHALLOW_FILE GIT_CONFIG \
        GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
    common=$(git -C "$here" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || common=""  # swallow-ok: no git answer names the primary checkout as a placeholder in the deny text; the deny still happens
    primary=${common%/.git}
    [ -n "$common" ] && [ -d "$primary/scripts" ] || primary="<primary checkout>"
    if [ "$closure" = 1 ]; then
        msg="guard-judge-write-scope: $1. A closure-writer edits only the paths its ticket's scope record lists under
editable, and a closure-critic writes only the verdict paths it lists under verdicts. The record is
<specs>/ledgers/spec-rounds/<KEY>/closure-scope.json, written by
    bun $primary/scripts/telegram/chief-route.ts closure-pack <KEY> <kind> --writer
Report a refused write in your reply; never re-spell it. Bypass (single run, set in the launching shell):
JUDGE_WRITE_SCOPE_OK=1"
    else
        msg="guard-judge-write-scope: $1. A judge or judge-ro writes one evidence file and nothing else: make its dir with
    bash $primary/scripts/judge-dir.sh $pr
then Write <that dir>/evidence.md (one .md or .txt file directly in it), then run the write-verdict.sh line as its own
command. Report a refused write in your reply; never re-spell it. Bypass (single run, set in the launching shell):
JUDGE_WRITE_SCOPE_OK=1"
    fi
    if command -v jq >/dev/null 2>&1 && reason=$(printf '%s' "$msg" | jq -Rs . 2>/dev/null); then  # swallow-ok: a failed encode falls to the fixed deny text below; the deny still happens
        :
    elif [ "$closure" = 1 ]; then
        reason='"guard-judge-write-scope: a closure helper write outside its scope record is refused. Bypass: JUDGE_WRITE_SCOPE_OK=1 in the launching shell"'
    else
        reason='"guard-judge-write-scope: a judge or judge-ro write outside a judge dir is refused. Bypass: JUDGE_WRITE_SCOPE_OK=1 in the launching shell"'
    fi
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":%s}}\n' "$reason"
    printf '%s\n' "$msg" >&2
    exit 2
}

if command -v cat >/dev/null 2>&1; then
    input=$(cat) || deny "the hook payload could not be read"
else
    input=""
    IFS= read -r -d '' input || true  # swallow-ok: read returns 1 at end of input with no NUL; input holds every byte read
fi

raw_names_judge() {
    case "$input" in *closure-writer*|*closure-critic*) closure=1; return 0 ;; *judge-ro*|*'"judge"'*|*':judge"'*) return 0 ;; esac
    return 1
}

command -v jq >/dev/null 2>&1 || { raw_names_judge && deny "jq is not on PATH, so a payload naming a judge or a closure helper cannot be scoped"; exit 0; }

fields=$(printf '%s' "$input" | jq -r '
    [ "x" + (if (.agent_type | type) == "string" then .agent_type else "" end),
      "x" + (if (.agent_id | type) == "string" then .agent_id else "" end),
      "x" + (if (.session_id | type) == "string" then .session_id else "" end),
      "x" + (if (.tool_name | type) == "string" then .tool_name else "" end),
      "x" + ((.tool_input.file_path // .tool_input.notebook_path // "") | if type == "string" then . else "" end)
    ] | @tsv' 2>/dev/null) || fields=""
case "$fields" in
    *$'\n'*) fields="" ;;
esac
case "$fields" in
    x*$'\t'x*$'\t'x*$'\t'x*$'\t'x*) ;;
    *) raw_names_judge && deny "the payload names a judge or a closure helper but cannot be parsed"; exit 0 ;;
esac
agent_type=${fields%%$'\t'*}; rest=${fields#*$'\t'}
aid=${rest%%$'\t'*}; rest=${rest#*$'\t'}
sid=${rest%%$'\t'*}; rest=${rest#*$'\t'}
tool=${rest%%$'\t'*}
path=${rest#*$'\t'}
agent_type=${agent_type#x}; aid=${aid#x}; sid=${sid#x}; tool=${tool#x}; path=${path#x}

bind_helper() {
    local who=${aid:-$sid} dir bind held=""
    [[ $who =~ ^[A-Za-z0-9_-][A-Za-z0-9._-]*$ ]] || deny "the payload carries no usable agent_id or session_id, so this closure helper cannot be bound to one ticket"
    case "$who" in *.lock) deny "the helper id $who ends in .lock, which names a lock and not a helper" ;; esac
    dir="$specs/ledgers/spec-rounds/.helper-keys"
    bind="$dir/$who"
    mkdir -p "$dir" 2>/dev/null  # swallow-ok: a dir that was not made leaves no binding to read, which is denied below
    if [ -L "$dir" ] || [ -L "$bind" ]; then
        deny "$bind is reached through a symlink"
    fi
    if [ -e "$bind" ] && [ ! -f "$bind" ]; then
        deny "$bind is not a regular file"
    fi
    (set -C; printf '%s\n' "$key" > "$bind") 2>/dev/null  # swallow-ok: an existing binding refuses the create and is read next
    IFS= read -r held 2>/dev/null < "$bind" || deny "$bind cannot be read, so this helper's ticket is unknown"
    [ "$held" != "$key" ] || return 0
    lock="$bind.lock"
    # prim-ok: a try-lock that denies at once, so no wait or stale reclaim
    mkdir "$lock" 2>/dev/null || deny "$bind.lock exists: another write by this helper is rebinding it; retry the write, and if none is running, remove that directory"  # swallow-ok: a failed lock is denied on this line
    trap 'rmdir "$lock"' EXIT
    IFS= read -r held 2>/dev/null < "$bind" || deny "$bind cannot be read, so this helper's ticket is unknown"
    [ "$held" != "$key" ] || return 0
    [[ $held =~ ^[A-Z][A-Z0-9]+-[0-9]+$ ]] || deny "$bind does not hold a ticket key"
    [ ! -f "$specs/ledgers/spec-rounds/$held/closure-scope.json" ] \
        || deny "helper $who is bound to $held, whose closure scope is live; it cannot write $key's files. Report the refused write so a fresh closure helper takes $key"
    rm -f "$bind"
    (set -C; printf '%s\n' "$key" > "$bind") 2>/dev/null  # swallow-ok: a lost create is caught by the read back
    IFS= read -r held 2>/dev/null < "$bind" || held=""
    [ "$held" = "$key" ] || deny "$bind could not be rebound to $key"
}

closure_scope() {
    local field=$1 name dir specs real key record listed links
    closure=1
    case "$path" in /*) ;; *) deny "$path is not an absolute path" ;; esac
    case "$path/" in */./*|*/../*|*//*) deny "$path carries a ., .. or empty segment" ;; esac
    name=${path##*/}
    dir=${path%/*}
    [[ $name =~ ^([A-Z][A-Z0-9]+-[0-9]+)[-.] ]] || deny "$path names no ticket key, so no scope record can be read"
    key=${BASH_REMATCH[1]}
    case "${dir##*/}" in designs|design|plans) ;; *) deny "$path is not in a specs designs/, design/ or plans/ folder" ;; esac
    specs=${dir%/*}
    real=$(cd -P "$dir" 2>/dev/null && pwd -P) || deny "$dir cannot be resolved"  # swallow-ok: an unresolved dir is denied on this line
    [ "$real" = "$dir" ] || deny "$dir resolves to $real; a scope record lists canonical paths only"
    record="$specs/ledgers/spec-rounds/$key/closure-scope.json"
    if [ -L "$record" ] || [ ! -f "$record" ]; then
        deny "$key has no live scope record at $record"
    fi
    listed=$(jq -r --arg k "$key" --arg f "$field" --arg p "$path" '
        if type == "object" and .key == $k and (.[$f] | type) == "array"
        then (any(.[$f][]; . == $p) | tostring) else "invalid" end' "$record" 2>/dev/null) || listed=invalid  # swallow-ok: an unread record is denied below
    case "$listed" in
        true) ;;
        false) deny "$path is not listed under $field in $record" ;;
        *) deny "$record is unreadable or not a scope record for $key" ;;
    esac
    if [ -L "$path" ] || { [ -e "$path" ] && [ ! -f "$path" ]; }; then
        deny "$path exists and is not a regular file (or is a symlink)"
    fi
    if [ -e "$path" ]; then
        links=$(stat -c %h "$path" 2>/dev/null) || links=$(stat -f %l "$path" 2>/dev/null) || links=""  # swallow-ok: an unread link count is not 1, so the write is denied
        [ "$links" = 1 ] || deny "$path has a link count of '${links:-unreadable}', not 1: a hard link can alias a file outside the scope record"
    fi
    bind_helper
    exit 0
}

case "$agent_type" in
    judge-ro|*:judge-ro|judge|*:judge) ;;
    closure-writer|*:closure-writer) closure_scope editable ;;
    closure-critic|*:closure-critic) closure_scope verdicts ;;
    '')
        [ -z "$aid" ] || deny "a subagent payload (agent_id set) with no agent_type cannot be scoped, so its $tool is refused"
        exit 0
        ;;
    *) exit 0 ;;
esac

[ "$tool" = Write ] || deny "$agent_type may use Write only, for its one evidence file; $tool is refused"

uid=$(id -u 2>/dev/null) || uid=""  # swallow-ok: an empty uid is denied on the next line
case "$uid" in ''|*[!0-9]*) deny "the hook cannot read this uid" ;; esac
tmplib=${BASH_SOURCE[0]%/*}/../lib/himmel-tmp.sh
# shellcheck source=../lib/himmel-tmp.sh
# shellcheck disable=SC1091
if ! { [ -r "$tmplib" ] && . "$tmplib"; } 2>/dev/null; then
    deny "scripts/lib/himmel-tmp.sh is unreadable, so the judge scratch root cannot be named"
fi
root=$(himmel_judge_scratch_root "$uid") || root=""  # swallow-ok: no disk root leaves only the old root accepted below
legacy=$(himmel_judge_scratch_legacy_root "$uid") || deny "the hook cannot name the judge scratch root"
rel=""
for cand in ${root:+"$root"} "$legacy"; do
    case "$path" in "$cand"/*) root=$cand; rel=${path#"$cand"/}; break ;; esac
done
[ -n "$rel" ] || deny "$path is not one .md or .txt file directly in a judge dir ${root:-$legacy}/j<PR>[a-z]"
[[ $rel =~ ^(j([0-9]+)[a-z]?)/[A-Za-z0-9][A-Za-z0-9._-]*\.(md|txt)$ ]] \
    || deny "$path is not one .md or .txt file directly in a judge dir $root/j<PR>[a-z]"
jd_name=${BASH_REMATCH[1]}
pr=${BASH_REMATCH[2]}
jd="$root/$jd_name"

if [ -L "$root" ] || [ ! -d "$root" ] || [ ! -O "$root" ]; then
    deny "$root is not a directory this uid owns (or is a symlink)" "$pr"
fi
mode=$(stat -c %a "$root" 2>/dev/null) || mode=$(stat -f %Lp "$root" 2>/dev/null) || mode=""  # swallow-ok: an unread mode is not 700, so the write is denied
modestr=$(ls -ld "$root" 2>/dev/null) || modestr=""  # swallow-ok: an unread mode string fails the match below, so the write is denied
modestr=${modestr%%[[:space:]]*}
[[ $modestr =~ ^d[-rwxsStT]{9}[.@]?$ ]] || mode=unreadable
[ "$mode" = 700 ] || deny "$root is accessible to group or other users (want 0700)" "$pr"

if [ -L "$jd" ] || [ ! -d "$jd" ] || [ ! -O "$jd" ]; then
    deny "$jd is not a judge dir this uid owns (or is a symlink)" "$pr"
fi
if [ -L "$jd/.holder" ] || [ ! -f "$jd/.holder" ] || [ ! -s "$jd/.holder" ]; then
    deny "$jd has no .holder from judge-dir.sh" "$pr"
fi
if [ -e "$jd/.verdict-written" ] || [ -L "$jd/.verdict-written" ]; then
    deny "$jd is released by a written verdict; make a fresh judge dir with another suffix" "$pr"
fi
if [ -L "$path" ] || { [ -e "$path" ] && [ ! -f "$path" ]; }; then
    deny "$path exists and is not a regular file (or is a symlink)" "$pr"
fi
if [ -e "$path" ]; then
    links=$(stat -c %h "$path" 2>/dev/null) || links=$(stat -f %l "$path" 2>/dev/null) || links=""  # swallow-ok: an unread link count is not 1, so the write is denied
    [ "$links" = 1 ] || deny "$path has a link count of '${links:-unreadable}', not 1: a hard link can alias a file outside the judge dir" "$pr"
fi
exit 0
