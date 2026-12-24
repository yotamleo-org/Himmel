#!/usr/bin/env bash
# rulings-inbox.sh - words of the operator that a session hands in wait, unchanged, in <bucket>/specs/decisions/inbox/ until the chief has written them down.
# It takes no decision number and never touches the numbered list. `rulings-inbox.sh help` prints the use.
# Platform guard: bash 3.2+ on Linux and macOS.
set -uo pipefail
unset CDPATH

HERE="$(cd "$(dirname "$0")" && pwd)"

usage() {
    cat >&2 <<'USAGE'
usage: rulings-inbox.sh add --words-file <file> --line <one line> [--for us|repo:<path>|users] [--note <id>] [--bucket <dir>]
       rulings-inbox.sh list [--bucket <dir>]
       rulings-inbox.sh done <file> --as <decision number or reason> [--bucket <dir>]

add   puts the words, byte for byte, into a new file in the inbox and prints its path.
list  prints the waiting files, oldest first.
done  keeps the words in <file>.done with what they became and takes the file off the list.

The folder is --bucket, else HIMMEL_BUCKET_DIR, else the one chief.sh works in for this checkout.
Exit: 0 done, 1 refused or not written, 2 usage.
USAGE
    exit 2
}

die() { printf 'rulings-inbox: %s\n' "$1" >&2; exit 1; }

not_handed_in() {
    # shellcheck disable=SC2016
    printf 'rulings-inbox: %s, so the words are NOT handed in. Put them, unchanged, into your report under `Operator rule:`; whoever gets the report runs this command.\n' "$1" >&2
    exit 1
}

one_line() { case "$1" in *$'\n'*|*$'\r'*) return 1 ;; *[![:space:]]*) return 0 ;; esac; return 1; }

default_bucket() (
    # shellcheck source=../../lib/load-dotenv.sh
    . "$HERE/../../lib/load-dotenv.sh" || exit 1
    # shellcheck source=../../lib/user-slug.sh
    . "$HERE/../../lib/user-slug.sh" || exit 1
    # shellcheck source=../../lib/git-clean.sh
    . "$HERE/../../lib/git-clean.sh" || exit 1
    # shellcheck source=../../lib/handover-path.sh
    . "$HERE/../../lib/handover-path.sh" || exit 1
    git_env_scrub
    if common="$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)"; then  # swallow-ok: outside a git checkout the script's own tree is the primary, as in chief.sh
        cd "$(dirname "$common")" || exit 1
    else
        cd "$HERE/../../.." || exit 1
    fi
    primary="$(pwd)"
    load_dotenv --root "$primary" HANDOVER_DIR USER_SLUG || exit 1
    root="$(handover_root)" || exit 1
    slug="$(user_slug)" || exit 1
    name="$(printf '%s' "${CHIEF_BUCKET:-${primary##*/}}" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')"
    [ -n "$name" ] || exit 1
    printf '%s/%s/%s\n' "$root" "$slug" "$name"
)

tmp=""
trap '[ -z "$tmp" ] || rm -f "$tmp"' EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

[ "$#" -ge 1 ] || usage
verb="$1"; shift
words="" line="" for_whom="?" note="" bucket="" as="" file=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --words-file|--line|--for|--note|--bucket|--as)
            [ "$#" -ge 2 ] || usage
            case "$verb:$1" in
                add:--words-file) words="$2" ;;
                add:--line) line="$2" ;;
                add:--for) case "$2" in us|users|repo:?*) one_line "$2" || die "--for takes one line"; for_whom="$2" ;; *) die "--for takes us, repo:<path> or users" ;; esac ;;
                add:--note) case "$2" in ''|*[![:graph:]]*) die "--note takes one short id without spaces" ;; esac; [ "${#2}" -le 80 ] || die "--note takes one short id"; note="$2" ;;
                "done:--as") as="$2" ;;
                *:--bucket) [ -n "$2" ] || usage; bucket="$2" ;;
                *) usage ;;
            esac
            shift 2 ;;
        -*) usage ;;
        *) { [ "$verb" = "done" ] && [ -z "$file" ] && [ -n "$1" ]; } || usage; file="$1"; shift ;;
    esac
done
case "$verb" in add|list|"done") ;; *) usage ;; esac

if [ "$verb" = add ]; then
    { [ -f "$words" ] && [ -r "$words" ] && [ -s "$words" ]; } || die "--words-file must name a readable file that is not empty"
    one_line "$line" || die "--line must be one line of text"
fi
if [ "$verb" = "done" ]; then
    [ -n "$file" ] || usage
    one_line "$as" || die "--as must say in one line what the words became: a decision number or a reason"
fi

[ -n "$bucket" ] || bucket="${HIMMEL_BUCKET_DIR:-}"
if [ -z "$bucket" ] && ! bucket="$(default_bucket)"; then
    [ "$verb" = add ] && not_handed_in "the chief's folder cannot be found"
    die "the chief's folder cannot be found; name it with --bucket"
fi
inbox="$bucket/specs/decisions/inbox"

cmd_add() {
    local session said name n=1
    [ -d "$bucket" ] || not_handed_in "the chief's folder $bucket is not there"
    { mkdir -p "$inbox" 2>/dev/null && [ -d "$inbox" ]; } || not_handed_in "$inbox cannot be made"
    session="$(printf '%s' "${CLAUDE_CODE_SESSION_ID:-${T3_THREAD_ID:-unknown}}" | tr -d '\r\n')"
    said="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    name="${said//[-:]/}"
    tmp="$(mktemp "$inbox/.$name.XXXXXX")" || { tmp=""; not_handed_in "$inbox cannot be written"; }
    {
        printf 'session: %s\nsaid: %s\nfor: %s\nline: %s\n' "$session" "$said" "$for_whom" "$line" &&
        { [ -z "$note" ] || printf 'note: %s\n' "$note"; } &&
        printf '\n' &&
        cat < "$words"
    } > "$tmp" || not_handed_in "$inbox cannot be written"
    while :; do
        if ! taken "$inbox/$name-$n.txt"; then
            ln "$tmp" "$inbox/$name-$n.txt" 2>/dev/null && break
            taken "$inbox/$name-$n.txt" || not_handed_in "$inbox cannot be written"
        fi
        n=$((n + 1))
    done
    printf '%s\n' "$inbox/$name-$n.txt"
}

taken() { [ -e "$1" ] || [ -L "$1" ] || [ -e "$1.done" ] || [ -L "$1.done" ]; }

cmd_list() {
    local f
    [ -d "$bucket" ] || printf 'rulings-inbox: there is no folder %s\n' "$bucket" >&2
    [ -d "$inbox" ] || return 0
    { [ -r "$inbox" ] && [ -x "$inbox" ]; } || die "$inbox cannot be read"
    for f in "$inbox"/*.txt; do
        if [ -f "$f" ] && [ ! -L "$f" ] && [ ! -e "$f.done" ]; then printf '%s\n' "${f##*/}"; fi
    done | LC_ALL=C sort -t - -k1,1 -k2,2n | while IFS= read -r f; do printf '%s/%s\n' "$inbox" "$f"; done
}

cmd_done() {
    local name="${file##*/}" real own gap
    case "$name" in .*) name="" ;; *.txt) ;; *) name="" ;; esac
    real="$(cd -P "$(dirname "$file")" && pwd -P)" || real=""
    own="$(cd -P "$inbox" && pwd -P)" || own=""
    { [ -n "$name" ] && [ -n "$own" ] && [ "$real" = "$own" ] && [ -f "$file" ] && [ ! -L "$file" ]; } || die "$file is not a waiting file directly in $inbox"
    file="$own/$name"
    if [ ! -e "$file.done" ] && [ ! -L "$file.done" ]; then
        gap="$(LC_ALL=C grep -a -n -m 1 '^$' "$file" | cut -d: -f1)" || gap=""
        [ "${gap:-0}" -ge 2 ] || die "$file has no head lines, so it was not written by add"
        tmp="$(mktemp "$own/.$name.XXXXXX")" || { tmp=""; die "$own cannot be written; $name still waits"; }
        {
            head -n "$((gap - 1))" "$file" &&
            printf 'kept as: %s\n' "$as" &&
            tail -n "+$gap" "$file"
        } > "$tmp" || die "$own cannot be written; $name still waits"
        ln "$tmp" "$file.done" 2>/dev/null || [ -f "$file.done" ] || die "$own cannot be written; $name still waits"
    fi
    rm -f "$file" || die "$file is kept, but cannot be removed; run done again"
    printf '%s\n' "$file.done"
}

"cmd_$verb"
