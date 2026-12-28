#!/usr/bin/env bash
# rulings-inbox.sh - words of the operator that a session hands in wait, unchanged, in <bucket>/specs/decisions/inbox/ until the chief has written them down.
# It takes no decision number and never touches the numbered list. `rulings-inbox.sh help` prints the use.
# Platform guard: bash 3.2+ on Linux and macOS.
set -uo pipefail
unset CDPATH

HERE="$(cd "$(dirname "$0")" && pwd)"

usage() {
    cat >&2 <<'USAGE'
usage: rulings-inbox.sh add --words-file <file> --line <one line> [--session <id>] [--for us|repo:<path>|users] [--note <id>] [--bucket <dir>]
       rulings-inbox.sh list [--bucket <dir>]
       rulings-inbox.sh done <file> (--as <decision number> | --reason <text>) [--bucket <dir>]

add   puts the words, byte for byte, into a new file in the inbox and prints its path. --session names
      the session that heard them; without it, that is the session that runs this command.
list  prints the waiting files, oldest first.
done  keeps the words in <file>.done with what they became and takes the file off the list: --as for a
      rule, --reason for something that is none.

The folder is --bucket, else HIMMEL_BUCKET_DIR, else the one chief.sh works in for this checkout.
Exit: 0 done, 1 refused or not written, 2 usage.
USAGE
    exit 2
}

die() { printf 'rulings-inbox: %s\n' "$1" >&2; exit 1; }

not_handed_in() {
    # shellcheck disable=SC2016
    printf 'rulings-inbox: %s, so the words are NOT handed in. Put them, unchanged, into your report under `Operator rule:`, with the id `%s`; whoever gets the report runs this command with `--session %s`.\n' "$1" "$session" "$session" >&2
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
words="" line="" for_whom="?" note="" bucket="" how="" as="" file=""
session="$(printf '%s' "${CLAUDE_CODE_SESSION_ID:-${T3_THREAD_ID:-unknown}}" | tr -d '\r\n')"
while [ "$#" -gt 0 ]; do
    case "$1" in
        --words-file|--line|--session|--for|--note|--bucket|--as|--reason)
            [ "$#" -ge 2 ] || usage
            case "$verb:$1" in
                add:--words-file) words="$2" ;;
                add:--line) line="$2" ;;
                add:--session) one_line "$2" || die "--session takes one line that is not empty"; session="$2" ;;
                add:--for) case "$2" in us|users|repo:?*) one_line "$2" ;; *) false ;; esac || die "--for takes us, repo:<path> or users in one line; if you are not sure, leave --for out, the chief decides"; for_whom="$2" ;;
                add:--note) case "$2" in ''|*[![:graph:]]*) die "--note takes one short id without spaces" ;; esac; [ "${#2}" -le 80 ] || die "--note takes one short id"; note="$2" ;;
                "done:--as"|"done:--reason") [ -z "$how" ] || die "done takes one --as or one --reason, not both"; how="$1"; as="$2" ;;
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
    case "$how" in
        --as) case "$as" in ''|0*|*[!0-9]*) die "--as takes a decision number; for something that is not a rule use --reason <text>" ;; esac ;;
        --reason)
            one_line "$as" || die "--reason takes one line of text"
            case "${as//[[:space:]]/}" in *[!0-9]*) ;; *) die "--reason is only a number; for a decision number use --as" ;; esac ;;
        *) die "done needs --as <decision number> for a rule, or --reason <text> for something that is none" ;;
    esac
fi

[ -n "$bucket" ] || bucket="${HIMMEL_BUCKET_DIR:-}"
if [ -z "$bucket" ] && ! bucket="$(default_bucket)"; then
    [ "$verb" = add ] && not_handed_in "the chief's folder cannot be found"
    die "the chief's folder cannot be found; name it with --bucket"
fi
inbox="$bucket/specs/decisions/inbox"

cmd_add() {
    local said name n=1
    [ -d "$bucket" ] || not_handed_in "the chief's folder $bucket is not there"
    { mkdir -p "$inbox" 2>/dev/null && [ -d "$inbox" ]; } || not_handed_in "$inbox cannot be made"
    { said="$(date -u +%Y-%m-%dT%H:%M:%SZ)" && [ -n "$said" ]; } || not_handed_in "the time cannot be read"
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
            if ln "$tmp" "$inbox/$name-$n.txt" 2>/dev/null; then
                { [ -e "$inbox/$name-$n.txt.done" ] || [ -L "$inbox/$name-$n.txt.done" ]; } || break
                ! kept "$tmp" "$inbox/$name-$n.txt.done" || break
                rm -f "$inbox/$name-$n.txt" || not_handed_in "$inbox cannot be written"
            else
                taken "$inbox/$name-$n.txt" || not_handed_in "$inbox cannot be written"
            fi
        fi
        n=$((n + 1))
    done
    printf '%s\n' "$inbox/$name-$n.txt"
}

taken() { [ -e "$1" ] || [ -L "$1" ] || [ -e "$1.done" ] || [ -L "$1.done" ]; }

head_lines() {
    local gap
    gap="$(LC_ALL=C grep -a -n -m 1 '^$' "$1" | cut -d: -f1)" || return 1
    [ "${gap:-0}" -ge 2 ] || return 1
    printf '%s\n' "$((gap - 1))"
}

kept() {
    [ -e "$2" ] || return 1
    case "$(python3 -I -c '
import errno, os, stat, sys
def answer(kept):
    print("kept" if kept else "other")
    sys.exit()
def read(path):
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    if not stat.S_ISREG(os.fstat(fd).st_mode): answer(False)
    with open(fd, "rb") as f: return f.read()
try: words, done = read(sys.argv[1]), read(sys.argv[2])
except OSError as e:
    if e.errno == errno.ELOOP: answer(False)
    sys.exit("cannot compare")
head, gap, text = words.partition(b"\n\n")
mark = head + b"\nkept as: "
said, end, rest = done[len(mark):].partition(b"\n")
answer(gap and done.startswith(mark) and said.strip() and end and rest == b"\n" + text)
' "$1" "$2" 2>/dev/null)" in kept) return 0 ;; other) return 1 ;; *) return 2 ;; esac  # swallow-ok: no answer is 2, cannot tell
}

cmd_list() {
    local f
    [ -d "$bucket" ] || printf 'rulings-inbox: there is no folder %s\n' "$bucket" >&2
    for f in "$bucket" "$bucket/specs" "$bucket/specs/decisions"; do
        [ ! -d "$f" ] || [ -x "$f" ] || die "$f cannot be read"
    done
    [ -d "$inbox" ] || return 0
    { [ -r "$inbox" ] && [ -x "$inbox" ]; } || die "$inbox cannot be read"
    for f in "$inbox"/*.txt; do
        if [ -f "$f" ] && [ ! -L "$f" ] && ! kept "$f" "$f.done"; then printf '%s\n' "${f##*/}"; fi
    done | LC_ALL=C sort -t - -k1,1 -k2,2n | while IFS= read -r f; do printf '%s/%s\n' "$inbox" "$f"; done
}

cmd_done() {
    local name="${file##*/}" real own n state
    case "$name" in .*) name="" ;; *.txt) ;; *) name="" ;; esac
    real="$(cd -P "$(dirname "$file")" && pwd -P)" || real=""
    own="$(cd -P "$inbox" && pwd -P)" || own=""
    { [ -n "$name" ] && [ -n "$own" ] && [ "$real" = "$own" ] && [ -f "$file" ] && [ ! -L "$file" ]; } || die "$file is not a waiting file directly in $inbox"
    file="$own/$name"
    n="$(head_lines "$file")" || die "$file has no head lines, so it was not written by add"
    kept "$file" "$file.done"; state=$?
    if [ "$state" -eq 1 ]; then
        { [ ! -e "$file.done" ] && [ ! -L "$file.done" ]; } || die "$file.done is there already and does not hold these words; $name still waits"
        tmp="$(mktemp "$own/.$name.XXXXXX")" || { tmp=""; die "$own cannot be written; $name still waits"; }
        {
            head -n "$n" "$file" &&
            printf 'kept as: %s\n' "$as" &&
            tail -n "+$((n + 1))" "$file"
        } > "$tmp" || die "$own cannot be written; $name still waits"
        kept "$file" "$tmp"; state=$?
        if [ "$state" -eq 0 ]; then
            ln "$tmp" "$file.done" 2>/dev/null
            kept "$file" "$file.done"; state=$?
        fi
        [ "$state" -ne 1 ] || die "$own cannot be written; $name still waits"
    fi
    [ "$state" -eq 0 ] || die "$file.done cannot be compared with the words: python3 does not work here, or a file cannot be read; $name still waits"
    rm -f "$file" || die "$file is kept, but cannot be removed; run done again"
    printf '%s\n' "$file.done"
}

"cmd_$verb"
