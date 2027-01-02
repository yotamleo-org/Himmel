#!/usr/bin/env bash
# inbox-send.sh — chief-side write for the claudex file inbox.
#
# PLATFORM GUARD: Linux-only. The claudex lane
set -uo pipefail
if type -P jq >/dev/null 2>&1; then jq() { HOME=/dev/null command jq "$@"; }; fi

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
if . "$HERE/../lib/load-dotenv.sh" 2>/dev/null; then load_dotenv HANDOVER_DIR 2>/dev/null || true; fi
# shellcheck source=../lib/handover-path.sh
. "$HERE/../lib/handover-path.sh"
# shellcheck source=../lib/session-name.sh
. "$HERE/../lib/session-name.sh"

usage() {
    printf 'usage: inbox-send.sh <session-name> (<text> | --file <path>) [--token <token>] [--doc <handover-doc>]\n' >&2
    exit 2
}

[ "$#" -ge 1 ] || usage

if [ "$1" = "--pending" ]; then
    root="$(handover_root 2>/dev/null)" || { printf 'inbox-send: cannot resolve handover root\n' >&2; exit 2; }
    inbox_dir="$root/inbox"
    [ -d "$inbox_dir" ] || exit 0
    for f in "$inbox_dir"/*.md; do
        [ -e "$f" ] || continue
        base="$(basename "$f" .md)"
        size="$(wc -c < "$f" 2>/dev/null | tr -d '[:space:]')"
        case "$size" in ''|*[!0-9]*) continue ;; esac
        cursor=0
        cursor_file="$inbox_dir/.cursor/$base"
        if [ -f "$cursor_file" ]; then
            cursor="$(cat "$cursor_file" 2>/dev/null)"
            case "$cursor" in ''|*[!0-9]*) cursor=0 ;; esac
        fi
        if [ "$size" -gt "$cursor" ]; then
            printf '%s (size=%s cursor=%s)\n' "$base" "$size" "$cursor"
        fi
    done
    exit 0
fi

session="$1"; shift

case "$session" in
    ''|*/*|*..*|*[[:space:]]*)
        printf 'inbox-send: refusing session name %s (empty, or traversal/whitespace-unsafe)\n' "$session" >&2
        exit 2
        ;;
esac

text=""
token=""
doc=""
from_file=""

while [ "$#" -gt 0 ]; do
    case "$1" in
        --file)
            [ "$#" -ge 2 ] || usage
            from_file="$2"; shift 2 ;;
        --token)
            [ "$#" -ge 2 ] || usage
            token="$2"; shift 2 ;;
        --doc)
            [ "$#" -ge 2 ] || usage
            doc="$2"; shift 2 ;;
        --)
            shift
            [ "$#" -ge 1 ] && { [ -z "$text" ] || usage; text="$1"; shift; }
            ;;
        -*)
            usage ;;
        *)
            [ -z "$text" ] || usage
            text="$1"; shift ;;
    esac
done

if [ -n "$from_file" ]; then
    [ -z "$text" ] || usage
    [ -f "$from_file" ] || { printf 'inbox-send: no such file: %s\n' "$from_file" >&2; exit 2; }
    text="$(cat "$from_file")"
fi

[ -n "$text" ] || usage

case "$text" in
    *"
"*)
        joined=""
        while IFS= read -r line || [ -n "$line" ]; do
            line="${line%$'\r'}"
            [ -n "${line//[[:space:]]/}" ] || continue
            joined="${joined:+$joined / }$line"
        done <<< "$text"
        text="$joined"
        [ -n "$text" ] || usage
        ;;
esac

root="$(handover_root_ensure)" || { printf 'inbox-send: cannot resolve handover root\n' >&2; exit 2; }

[ -z "$doc" ] || [ -f "$doc" ] || { printf 'inbox-send: --doc target not found: %s\n' "$doc" >&2; exit 2; }

inbox_dir="$root/inbox"
guard_rc=0
bash "$HERE/../lib/test-run-guard" check inbox-send "$inbox_dir/$session.md" ${doc:+"$doc"} || guard_rc=$?
[ "$guard_rc" != 77 ] || exit 77
mkdir -p "$inbox_dir" || exit 2
inbox="$inbox_dir/$session.md"

author="$(current_session_name 2>/dev/null)" || author=""
case "$(printf '%s' "${HIMMEL_CONSOLE_RELAY:-}" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')" in
    ''|0|false|off|no) is_relay=0 ;;
    *) is_relay=1 ;;
esac
stamp="$(date +%H:%M)"
if [ -n "$token" ]; then
    if [ "$is_relay" -eq 1 ]; then
        printf 'inbox-send: refusing --token from a chief relay (only the chief sends token-quoting messages)\n' >&2
        exit 3
    fi
    if [ -z "$author" ]; then
        printf 'inbox-send: refusing --token: cannot resolve the sending session name (no CLAUDE_PID / -n)\n' >&2
        exit 3
    fi
    bullet="- ${stamp} [${token}] from=${author} ${text}"
else
    bullet="- ${stamp} from=${author:-unknown} ${text}"
fi

ledger_base="${HIMMEL_CONSOLE_RUNDIR:-}"
if [ -z "$ledger_base" ]; then
    if [ -n "${XDG_RUNTIME_DIR:-}" ] && [ -d "$XDG_RUNTIME_DIR" ] && [ -O "$XDG_RUNTIME_DIR" ]; then
        ledger_base="$XDG_RUNTIME_DIR/himmel-chief"
    else
        ledger_base="${TMPDIR:-/tmp}/himmel-chief-$(id -u)"
    fi
fi
ledger_dir="$ledger_base/${author:-unknown}"
# shellcheck disable=SC2174 # Only the final, per-sender directory is ours.
if ! mkdir -m 700 -p "$ledger_dir" || [ -L "$ledger_base" ] || [ ! -O "$ledger_base" ] \
    || [ -L "$ledger_dir" ] || [ ! -O "$ledger_dir" ] || ! chmod 700 "$ledger_dir"; then
    printf 'inbox-send: NOT sent — cannot secure ledger directory %s\n' "$ledger_dir" >&2
    exit 4
fi
tok_field="-"
if [ -n "$token" ]; then
    tok_field="$(printf '%s' "$token" | sha256sum)" || {
        printf 'inbox-send: NOT sent — cannot hash the token\n' >&2
        exit 4
    }
    tok_field="sha256:${tok_field%% *}"
fi
sha="$(printf '%s' "$bullet" | sha256sum)" || {
    printf 'inbox-send: NOT sent — cannot hash the bullet\n' >&2
    exit 4
}
sha="${sha%% *}"
if [ -L "$ledger_dir/inbox-sent.log" ] || ! { printf '%s %s %s %s %s\n' "$stamp" "${author:-unknown}" "$tok_field" "$sha" "$session" >> "$ledger_dir/inbox-sent.log" \
    && chmod 600 "$ledger_dir/inbox-sent.log"; }; then
    printf 'inbox-send: NOT sent — cannot write ledger %s\n' "$ledger_dir/inbox-sent.log" >&2
    exit 4
fi

if [ -n "$doc" ]; then
    if [ ! -e "$doc" ]; then
        printf 'inbox-send: --doc %s: No such file or directory\n' "$doc" >&2
        exit 2
    fi
    # prim-ok: canon_path resolves directories only; the doc is a file whose own symlink is followed, and the result is also the write target
    doc="$(realpath -- "$doc")" || exit 2
    # shellcheck source=scripts/handover/chief-kit/worker-doc-lock.sh
    . "$HERE/chief-kit/worker-doc-lock.sh"
    lock_rc=0; doc_lock "$doc" inbox-send || lock_rc=$?
    if [ "$lock_rc" -ne 0 ]; then
        [ "$lock_rc" -eq 3 ] && printf 'inbox-send: cannot lock %s: flock not installed\n' "$doc" >&2
        exit 2
    fi
    if grep -q '^## Chief Rulings' "$doc"; then
        tmp=""
        if ! tmp="$(mktemp "$doc.tmp.XXXXXX")" || ! cp -p "$doc" "$tmp"; then
            [ -n "$tmp" ] && rm -f "$tmp"
            printf 'inbox-send: failed to update %s\n' "$doc" >&2
            exit 2
        fi
        if ! bullet="$bullet" awk '
            BEGIN { in_section = 0; inserted = 0; bullet = ENVIRON["bullet"] }
            /^## Chief Rulings/ { if (!inserted) in_section = 1; print; next }
            in_section && /^## / {
                print bullet
                inserted = 1
                in_section = 0
                print
                next
            }
            { print }
            END { if (in_section && !inserted) print bullet }
        ' "$doc" > "$tmp"
        then
            rm -f "$tmp"
            printf 'inbox-send: failed to update %s\n' "$doc" >&2
            exit 2
        fi
        # prim-ok: the temp is cp -p'd from the doc to keep its mode; atomic_write would publish it 0600
        if ! mv -f "$tmp" "$doc"; then
            rm -f "$tmp"
            printf 'inbox-send: failed to update %s\n' "$doc" >&2
            exit 2
        fi
    else
        {
            printf '\n## Chief Rulings (newest at the bottom)\n'
            printf '%s\n' "$bullet"
        } >> "$doc" || { printf 'inbox-send: failed to update %s\n' "$doc" >&2; exit 2; }
    fi
    exec 9>&-
fi

printf '%s\n' "$bullet" >> "$inbox" || exit 2

printf 'inbox-send: appended to %s\n' "$inbox"
