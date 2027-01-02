#!/usr/bin/env bash
# tracker-github.sh — GitHub issues backend for the tracker seam, through the user's own gh sign-in.

_TRACKER_GITHUB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/nwo.sh
# shellcheck disable=SC1091
. "$_TRACKER_GITHUB_DIR/nwo.sh"
# shellcheck source=scripts/lib/timeout-bin.sh
# shellcheck disable=SC1091
. "$_TRACKER_GITHUB_DIR/timeout-bin.sh"

_tracker_github_node() { node "$_TRACKER_GITHUB_DIR/tracker.mjs" "$@"; }

_tracker_github_run() {
    local cmd="${GH_CMD:-gh}" repo err rc said
    local -a bound=()
    command -v "$cmd" >/dev/null 2>&1 || {
        echo "GitHub's tool \"gh\" is not installed. Get it at cli.github.com, then try again." >&2
        return 1
    }
    repo=$(_cmg_local_nwo) || { echo "This project has no address on GitHub, so it has no GitHub issues." >&2; return 1; }
    [ -z "$_TIMEOUT_BIN" ] || bound=("$_TIMEOUT_BIN" -k 2 "${TRACKER_GITHUB_TIMEOUT_SECS:-30}")
    err=$(mktemp "${TMPDIR:-/tmp}/tracker-github-err.XXXXXX") || return 1
    GH_PROMPT_DISABLED=1 ${bound[@]+"${bound[@]}"} "$cmd" "$@" --repo "$repo" </dev/null 2>"$err"
    rc=$?
    said=$(cat "$err"); rm -f "$err"
    [ "$rc" -ne 0 ] || return 0
    case "$rc $said" in
        4\ *|*"gh auth login"*) echo "You are not signed in to GitHub. Run: gh auth login" >&2 ;;
        124\ *|137\ *) echo "GitHub did not answer in time. Try again." >&2 ;;
        *"disabled issues"*) echo "Issues are turned off for this project. Turn them on in the project's settings on GitHub, or choose another ticket system." >&2 ;;
        *"Could not resolve to an issue or pull request"*) return 3 ;;
        *) printf 'tracker(github): %s\n' "$said" >&2 ;;
    esac
    return 1
}

_tracker_github_number() {
    local n="${1#\#}"
    case "$n" in
        ''|0*|*[!0-9]*) echo "tracker(github): '$1' is not an issue number (like #12)" >&2; return 2 ;;
    esac
    printf '%s\n' "$n"
}

_tracker_github_id_pattern() { project_mode_id_pattern; }

_tracker_github_id_new() {
    local out n
    if [ -n "${3:-}" ]; then
        out=$(_tracker_github_run issue create --title "$2" --body-file "$3") || return 1
    else
        out=$(_tracker_github_run issue create --title "$2" --body "") || return 1
    fi
    n=$(printf '%s\n' "$out" | sed -n 's#^https://.*/issues/\([0-9][0-9]*\)$#\1#p' | tail -n 1)
    [ -n "$n" ] || { echo "tracker(github): gh printed no address of the new issue" >&2; return 1; }
    printf '#%s\n' "$n"
}

_tracker_github_view() {
    local n raw
    n=$(_tracker_github_number "$1") || return $?
    raw=$(_tracker_github_run issue view "$n" --json number,title,state,labels,milestone,url,body) || return $?
    printf '%s' "$raw" | _tracker_github_node github-is-issue || return 3
    printf '%s\n' "$raw"
}

_tracker_github_get() {
    local raw
    raw=$(_tracker_github_view "$1") || return $?
    printf '%s' "$raw" | _tracker_github_node normalize-github
}

_tracker_github_title() {
    local j
    j=$(_tracker_github_get "$1") || return $?
    printf '%s' "$j" | _tracker_github_node field title
}

_tracker_github_transition() {
    local raw cur back=0 n target="$2" labels plan add make drop
    local -a change=()
    [ "${3:-}" = --allow-back ] && back=1
    n=$(_tracker_github_number "$1") || return $?
    raw=$(_tracker_github_view "$1") || return $?
    cur=$(printf '%s' "$raw" | _tracker_github_node normalize-github | _tracker_github_node field status)
    [ "$target" != "IN CI" ] || target="In Review"
    [ "$cur $target" = "Done Done" ] || _tracker_should_move "$cur" "$target" "$back" || return 0
    if [ "$target" = Done ] && [ "$cur" != Done ]; then _tracker_github_run issue close "$n" >/dev/null || return 1; fi
    labels=$(_tracker_github_run label list --limit 1000 --json name) || return 1
    plan=$(printf '%s\n%s\n' "$raw" "$labels" | _tracker_github_node github-labels "$target") || return 1
    { IFS= read -r add; IFS= read -r make; IFS= read -r drop; } <<EOF
$plan
EOF
    if [ -n "$make" ]; then
        _tracker_github_run label create "$make" --description "Set by Himmel while an agent works on the issue" >/dev/null || return 1
    fi
    [ -z "$add" ] || change+=(--add-label "$add")
    [ -z "$drop" ] || change+=(--remove-label "$drop")
    [ "${#change[@]}" -gt 0 ] || return 0
    _tracker_github_run issue edit "$n" "${change[@]}" >/dev/null
}

_tracker_github_comment() {
    local n
    n=$(_tracker_github_number "$1") || return $?
    _tracker_github_view "$1" >/dev/null || return $?
    _tracker_github_run issue comment "$n" --body-file "$2" >/dev/null
}

_tracker_github_link() {
    local f rc
    f=$(mktemp "${TMPDIR:-/tmp}/tracker-link.XXXXXX") || return 1
    printf 'Link: %s\n' "$2" > "$f"
    _tracker_github_comment "$1" "$f"; rc=$?
    rm -f "$f"
    return $rc
}

_tracker_github_sector() { return 4; }

_tracker_github_query() {
    local a raw state=all
    for a in "$@"; do
        case "$a" in
            status=Done) state=closed ;;
            status=*) state=open ;;
            epic=*) echo "tracker(github): an issue has no epic" >&2; return 4 ;;
        esac
    done
    raw=$(_tracker_github_run issue list --state "$state" --limit 1000 --json number,title,state,labels,milestone) || return 1
    printf '%s' "$raw" | _tracker_github_node github-rows "$@"
}
