#!/usr/bin/env bash
# phi-read-mark.sh — PostToolUse and PostToolUseFailure hook (matcher "*"): a tool
# call that touches a path under a salus-marked or PHI-listed root marks the
# session with ~/.himmel/phi-taint/<session_id>; scripts/peer-bridge/tell.ts
# refuses a marked session.
#
# Delivered by the himmel-ops PLUGIN lane; scripts/hooks/phi-read-mark.sh is a
# byte-identical copy for the Codex lane. It sources phi-egress-lib.sh beside it
# (the plugin's vendored copy), else ../guardrails/phi-egress-lib.sh.
#
# Paths checked, each made absolute against the payload cwd:
#   Read file_path, NotebookRead notebook_path, Grep path, Glob path and the part
#   of an absolute Glob pattern before its first wildcard (Grep and Glob with no
#   path: the cwd).
#   Bash and Monitor command: every word that starts with "/", or names a cwd or "~/" entry, folder or wildcard match,
#   in either of two splits of the text: on unquoted, unescaped blanks and shell punctuation, quotes
#   and backslashes honoured as a shell reads them; and on every blank, quote and
#   shell punctuation character. Both run on the text as given and with every
#   backslash-newline removed. A command holding $'...' or $"..." quoting marks.
# A path is PHI when a .salus or .salus-profile marker sits at or above its raw or
# canonical form, or _guard_phi_decision returns 1 (listed) or 2 (unreadable).
#
# Fail direction: toward the mark. It never denies a call (PostToolUse). No lib
# beside it, or more than 256 path words, marks. A session_id outside
# ^[A-Za-z0-9-]{1,64}$, input jq cannot read, or a mark it cannot write exits 2.
# Bypass: none, it only marks; a human clears a mark by deleting the file.
#
# Bash 3.2-compatible.

[ -n "${LC_ALL:-}${LANG:-}" ] || export LANG=C
if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "phi-read-mark.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
input=$(cat && printf x) || { echo "phi-read-mark: unreadable hook input" >&2; exit 2; }
input=${input%x}
str() { jq -r "$1 | if type == \"string\" then . else \"\" end" <<<"$input" 2>/dev/null; }

tool=$(str '.tool_name // ""') || { echo "phi-read-mark: unreadable hook input" >&2; exit 2; }
case "$tool" in Read | NotebookRead | Grep | Glob | Bash | Monitor) ;; *) exit 0 ;; esac

sid=$(str '.session_id // ""') || { echo "phi-read-mark: unreadable hook input" >&2; exit 2; }
case "$sid" in "" | *[!A-Za-z0-9-]*) echo "phi-read-mark: invalid session_id" >&2; exit 2 ;; esac
[ "${#sid}" -le 64 ] || { echo "phi-read-mark: invalid session_id" >&2; exit 2; }

mark() {
    local d="${HOME:-}/.himmel/phi-taint"
    [ -n "${HOME:-}" ] || { echo "phi-read-mark: no HOME to mark $sid in" >&2; exit 2; }
    { mkdir -p "$d" && chmod 700 "$d" && : > "$d/$sid"; } 2>/dev/null || { echo "phi-read-mark: cannot write $d/$sid" >&2; exit 2; }
    exit 0
}

cwd=$(str '.cwd // ""')
case "$cwd" in /*) ;; *) cwd=$PWD ;; esac
paths=()
add() { case "$1" in "") ;; /*) paths+=("$1") ;; *) paths+=("$cwd/$1") ;; esac; }
removes=
matches() {
    local w="$1"
    while compgen -G "$w"; [ -n "$removes" ]; do
        case "$w" in */*) w=${w%/*} ;; *) break ;; esac
        case "$w" in *[*?[]*) ;; *) break ;; esac
    done
}
relative() {
    local root="$cwd" rest="$1" p f
    case "$1" in \~/*) root=${HOME:-} rest=${1#??} ;; esac
    rest=${rest#"${rest%%[!/]*}"}
    p="$root/$rest"
    if [ -e "$p" ] || [ -L "$p" ]; then add "$p"
    else case "$1" in */*) if [ -d "$root/${rest%%/*}" ]; then add "$p"; fi ;; esac
    fi
    case "$rest" in
        *[*?[]*)
            while IFS= read -r f; do add "$f"; done < <(cd -P "$root" 2>/dev/null && matches "$rest" | while IFS= read -r f; do
                f="$root/$f"
                if [ -L "$f" ] || [ -d "$f" ]; then printf '%s\n' "$f"; else printf '%s\n' "${f%/*}"; fi
            done | awk '!seen[$0]++ { print; if (++n > 256) exit }')
            ;;
    esac
}
case "$tool" in
    Read) add "$(str '.tool_input.file_path // ""')" ;;
    NotebookRead) add "$(str '.tool_input.notebook_path // ""')" ;;
    Grep | Glob)
        p=$(str '.tool_input.path // ""')
        add "${p:-$cwd}"
        if [ "$tool" = Glob ]; then
            p=$(str '.tool_input.pattern // ""')
            case "$p" in /*) add "${p%%[*?[{]*}" ;; esac
        fi
        ;;
    Bash | Monitor)
        cmd=$(str '.tool_input.command // ""')
        joined=${cmd//$'\\\n'/}
        case "$cmd$joined" in *"\$'"* | *'$"'*) mark ;; esac
        plain=$(printf '%s\n%s\n' "$cmd" "$joined" | tr -s " \t\r;|&<>()'\"\`=:,{}" '\n')
        # shellcheck disable=SC2016 # an awk program, not shell text
        shell='BEGIN { sep = " \t\r;|&<>()`=:,{}" }
        {
            n = length($0)
            for (i = 1; i <= n; i++) {
                c = substr($0, i, 1)
                if (q == "\047") { if (c == q) q = ""; else w = w c; continue }
                if (c == "\\" && i < n) { i++; w = w substr($0, i, 1); continue }
                if (q == "\"") { if (c == q) q = ""; else w = w c; continue }
                if (c == "\047" || c == "\"") { q = c; continue }
                if (index(sep, c)) { if (w != "") print w; w = ""; continue }
                w = w c
            }
            if (q == "") { if (w != "") print w; w = "" } else w = w " "
        }
        END { if (w != "") print w }'
        words=$(printf '%s\n' "$cmd" | awk "$shell"; printf '%s\n' "$joined" | awk "$shell")
        words=$(printf '%s\n%s\n' "$plain" "$words" | LC_ALL=C sort -u)
        while IFS= read -r w; do
            case "$w" in /*) add "$w" ;; esac
        done <<<"$words"
        if grep -qxE -e '(.*/)?(rm|mv|unlink|shred)|-delete' <<<"$words"; then removes=1; fi
        while IFS= read -r w; do
            case "$w" in /* | "") ;; *) relative "$w" ;; esac
        done <<<"$words"
        if [ -n "$removes" ]; then add "$cwd"; fi
        ;;
esac
[ "${#paths[@]}" -gt 0 ] || exit 0
[ "${#paths[@]}" -le 256 ] || mark

lib=${BASH_SOURCE[0]%/*}/phi-egress-lib.sh
[ -r "$lib" ] || lib=${BASH_SOURCE[0]%/*}/../guardrails/phi-egress-lib.sh
# shellcheck source=/dev/null
if ! { [ -r "$lib" ] && . "$lib"; } 2>/dev/null; then mark; fi

salus_above() {
    local d="$1" prev=x
    while [ "$d" != "$prev" ]; do
        if [ -e "$d/.salus" ] || [ -e "$d/.salus-profile" ]; then return 0; fi
        prev=$d
        d=${d%/*}
    done
    return 1
}

for p in "${paths[@]}"; do
    salus_above "$p" && mark
    salus_above "$(_guard_phi_canon "$p")" && mark
    rc=0
    _guard_phi_decision "$p" || rc=$?
    case "$rc" in 1 | 2) mark ;; esac
done
exit 0
