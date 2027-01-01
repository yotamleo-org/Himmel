#!/usr/bin/env bash
# merge-green.sh - one round over the changes the chief handed in: merges each one that GitHub calls green at exactly the noted version.
# standalone-cli: operator — himmel-merge-green.service starts `run` and `ended`; the chief types `add`, `arm` and `disarm`
# Usage: merge-green.sh run | ended | add <pr> <full version> <reader model> <judge model> [<guard reader model>] | arm | disarm
# The folder, the note and the rules: docs/internals/merge-service.md
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
Q="$HOME/.himmel/state/merge-green"
INBOX="$HOME/.himmel/state/chief-inbox.tsv"
CP="$HOME/.himmel/state/cp"
UNITS="$HOME/.config/systemd/user"
TRUST=scripts/ci/ci-trust-paths.txt
PORTED=core/internal/guards/ported.sha256
GITHUB_SILENT=75
unread=0

say() { printf '%s\n' "merge-green: $*"; }
die() { say "$*" >&2; exit 1; }
tell() { printf 'news\t%s\t%s\tCHIEF: merge-green: %s\n' "$1" "$2" "$3" >> "$INBOX"; }
g() { git -C "$HERE" "$@"; }

repo_name() {
    local url
    url="$(g remote get-url origin)" || return 1
    url="${url#*github.com?}"
    url="${url%.git}"
    [[ $url =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] && printf '%s' "$url"
}

away() {
    [ "$(cat "$Q/$1")" = "$text" ] || { say "$1 was handed in again during this round, next round"; return 1; }
    mv "$Q/$1" "$Q/$2/$1"
}

held() { grep -qx "$1" "$Q/holds" || [ -e "$CP/off.pr-$1" ]; }

back() {
    away "$1" back || return 0
    tell "#$1" "$2" "$3"
    say "$1 back: $3"
}

# stdin: changed paths, $1: the trust list. 0: HIT is the first protected one; 1: none; 2: the list cannot be used
protected() {
    local list rc=0
    list="$(grep -vE '^[[:space:]]*(#|$)' <<< "$1")" || return 2
    HIT="$(grep -m 1 -E -f <(printf '%s\n' "$list"))" || rc=$?
    return "$rc"
}

one() {
    local pr="$1" note="$Q/$1" head who line state now merge base review counts red open good lint list files out text rc=0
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

    # gh pr checks exits 1 on a red check and 8 on a running one, so its words decide, not its code.
    counts="$(gh pr checks "$pr" --repo "$R" --json name,bucket --jq '[
        ([.[]|select(.bucket=="fail" or .bucket=="cancel")]|length),
        ([.[]|select(.bucket=="pending")]|length),
        ([.[]|select((.name=="ci-gate" or .name=="tests") and .bucket=="pass")]|length),
        ([.[]|select(.name=="lint" and .bucket=="pass")]|length)]|join(" ")')"
    read -r red open good lint <<< "$counts"
    [[ $lint =~ ^[0-9]+$ ]] && [ "$open" = 0 ] || return 0
    [ "$red" = 0 ] || { back "$pr" "$head" "$red checks are red"; return; }
    [ "$good" -ge 1 ] || return 0
    [ "$lint" -ge 1 ] || { back "$pr" "$head" "its checks are older than the lint job, join main and hand the new version in"; return; }

    if ! grep -qE '^guard reader [A-Za-z0-9][^:]*: none$' <<< "$text"; then
        list="$(gh api -H 'Accept: application/vnd.github.raw' "repos/$R/contents/$TRUST?ref=main")" \
            && files="$(gh api --paginate "repos/$R/pulls/$pr/files" --jq '.[]|.filename,(.previous_filename//empty)')" \
            && [ -n "$files" ] || { unread=1; say "$pr waits: the protected paths or its files could not be read"; return; }
        protected "$list" <<< "$files" || rc=$?
        case "$rc" in
            0) back "$pr" "$head" "changes the protected file $HIT, the line 'guard reader <model>: none' is missing"; return ;;
            1) ;;
            *) unread=1; say "$pr waits: main's list of protected paths cannot be used"; return ;;
        esac
    fi

    if held "$pr"; then back "$pr" "$head" "stands on the hold list"; return; fi
    if out="$(gh pr merge "$pr" --repo "$R" --squash --match-head-commit "$head" 2>&1)"; then
        say "$pr merged by this program"
    elif grep -q 'not mergeable' <<< "$out"; then
        say "$pr not mergeable yet, next round"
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
    mkdir -p "$Q/done" "$Q/back" || die "cannot write $Q"
    [ -r "$Q/holds" ] || die "no readable hold list $Q/holds, nothing merges"
    for f in "$Q"/*; do
        [[ -f $f && ${f##*/} =~ ^[1-9][0-9]*$ ]] && one "${f##*/}"
    done
    [ "$unread" = 0 ] || exit "$GITHUB_SILENT"
}

# systemd calls this after each round, also after one it had to stop, with SERVICE_RESULT and EXIT_STATUS set.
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
        tell - - "GitHub has not answered fully for 15 minutes, changes may wait (journalctl --user -u himmel-merge-green)"
    else
        tell - - "a round failed (${SERVICE_RESULT:-unknown}, ${EXIT_STATUS:-no code}), nothing merges until it is repaired (journalctl --user -u himmel-merge-green)"
    fi
    touch "$Q/told-stuck"
}

# How many files of a tree no longer have the sum the Go program was compared with.
worse_sums() {
    local sum blob file bad=0
    while read -r sum blob file; do
        [ "$(g rev-parse -q --verify "$1:$file")" = "$blob" ] && [ "$(g show "$1:$file" | sha256sum | cut -d' ' -f1)" = "$sum" ] \
            || { bad=$((bad + 1)); say "sum differs: $file" >&2; }
    done < <(g show "$1:$PORTED" | awk 'NF == 3')
    printf '%s' "$bad"
}

add() {
    local pr="$1" head="$2" now tree new rc=0 not="$1 not handed in:"
    [[ $pr =~ ^[1-9][0-9]*$ && $head =~ ^[0-9a-f]{40}$ ]] || die "add needs the number and the full version"
    g fetch -q origin +refs/heads/main:refs/remotes/origin/main "+refs/pull/$pr/head:refs/tmp/pr$pr" || die "$not GitHub does not give its version"
    now="$(g rev-parse "refs/tmp/pr$pr")"
    [ "$now" = "$head" ] || die "$not its version is $now"
    g diff --stat "origin/main...$head" | tail -n 14
    tree="$(g merge-tree --write-tree origin/main "$head")" || die "$not it clashes with main"
    [ "$(worse_sums "$tree")" -le "$(worse_sums origin/main 2>/dev/null)" ] || die "$not the sums of the Go program's checks are worse than main's"
    if [ -z "${5:-}" ]; then
        protected "$(g show "origin/main:$TRUST")" < <(g -c core.quotePath=false diff --no-renames --name-only "origin/main...$head") || rc=$?
        [ "$rc" != 0 ] || die "$not the protected file $HIT needs a guard reader"
        [ "$rc" = 1 ] || die "$not main's list of protected paths cannot be used"
    fi
    mkdir -p "$Q/back" || die "cannot write $Q"
    new="$Q/.$pr.new"
    { printf '%s\n' "$head" "reader $3: none" "judge $4: none"; [ -z "${5:-}" ] || printf 'guard reader %s: none\n' "$5"; } > "$new" \
        && mv "$new" "$Q/$pr" && rm -f "$Q/back/$pr" && say "$pr handed in"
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
    add:5 | add:6) shift; add "$@" ;;
    *) die "usage: merge-green.sh run | ended | add <pr> <full version> <reader model> <judge model> [<guard reader model>] | arm | disarm" ;;
esac
