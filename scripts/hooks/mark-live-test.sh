#!/usr/bin/env bash
# mark-live-test.sh — UserPromptSubmit hook: a brief's "Live test: jira" line marks the session for the Jira guard.
set -uo pipefail
if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "mark-live-test.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi

LINE_RE='^> \*\*Live test:\*\* jira [A-Z][A-Z0-9]+ own='

refuse() {
    echo "mark-live-test: refusing this prompt: its brief is a live test and the mark could not be written ($1)." >&2
    exit 2
}

input=$(cat 2>/dev/null || true)  # swallow-ok: an unreadable stdin is an empty payload, which carries no brief
[ -n "$input" ] || exit 0
if ! command -v jq >/dev/null 2>&1; then
    case "$input" in *'Live test:** jira '*) refuse "jq is missing" ;; esac
    exit 0
fi
unreadable() {
    case "$input" in *'Live test:** jira '*) refuse "the hook payload is not JSON" ;; esac
    exit 0
}
sid=$(printf '%s' "$input" | jq -r '.session_id | strings') || unreadable
prompt=$(printf '%s' "$input" | jq -r '.prompt | strings') || unreadable

dir="${HIMMEL_CONFIG_DIR:-${HOME:-}/.himmel}/state/live-test"
file="$dir/$sid"
[[ "$sid" =~ ^[A-Za-z0-9-]+$ ]] || file=""

text="$prompt"
if [ -n "$file" ] && [ ! -e "$file" ]; then
    cwd=$(printf '%s' "$input" | jq -r '.cwd | strings') || unreadable
    while IFS= read -r brief; do
        case "$brief" in
            /*) ;;
            \~/* | \$HOME/* | \$\{HOME\}/*) brief="${HOME:-}/${brief#*/}" ;;
            *) brief="${cwd:-$PWD}/$brief" ;;
        esac
        [ -f "$brief" ] && [ -r "$brief" ] || continue
        text+=$'\n'$(grep -E "$LINE_RE" "$brief")
    done < <({
        printf '%s\n' "$prompt" | grep -oE "(^|[][:space:]\`\"'()<>:=,*[])/[^][:space:]\`\"'()<>*[]+\.md" | sed 's/^[^/]//'
        printf '%s\n' "$prompt" | grep -oE "[^][:space:]\`\"'()<>*[@]+\.md"
    } | sort -u)
fi

marks=$(printf '%s\n' "$text" | grep -E "$LINE_RE")
values=""
[ -z "$marks" ] || values=$(printf '%s\n' "$marks" | sed -E 's/^.* own=([^ ]*).*$/\1/; s/^$/invalid/')

if [ -z "$file" ]; then
    [ -z "$values" ] || refuse "no usable session id"
    exit 0
fi
if ! { mkdir -p "$dir" && printf '%s' "${values:+$values$'\n'}" >>"$file"; } 2>/dev/null; then
    [ -z "$values" ] || refuse "$file is not writable"
fi
exit 0
