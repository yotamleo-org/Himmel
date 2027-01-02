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
# canonical form, or it is under or above a listed root, or a list is unreadable.
#
# Fail direction: toward the mark. It never denies a call (PostToolUse). No lib
# beside it, or more than 256 path words, marks. A session_id outside
# ^[A-Za-z0-9-]{1,64}$, input jq cannot read, or a mark it cannot write exits 2.
# Bypass: none, it only marks; a human clears a mark by deleting the file.
#
# Bash 3.2-compatible.

[ -n "${LC_ALL:-}${LANG:-}" ] || export LANG=C
if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "phi-read-mark.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
tool='' sid='' cwd='' file='' book='' path='' pattern='' cmd=''
fields=$(jq -nr 'def s: if type == "string" then . else "" end;
    [inputs] | if length > 1 then error("more than one call") else .[] end | (.tool_input | if type == "object" then . else {} end) as $i
    | @sh "tool=\(.tool_name | s) sid=\(.session_id | s) cwd=\(.cwd | s) file=\($i.file_path | s) book=\($i.notebook_path | s) path=\($i.path | s) pattern=\($i.pattern | s) cmd=\($i.command | s)"' 2>/dev/null) \
    || { echo "phi-read-mark: unreadable hook input" >&2; exit 2; }
eval "$fields"
for v in tool sid cwd file book path pattern cmd; do
    case "${!v}" in *$'\n') printf -v "$v" %s "$(printf %s "${!v}")" ;; esac
done

case "$tool" in Read | NotebookRead | Grep | Glob | Bash | Monitor) ;; *) exit 0 ;; esac

case "$sid" in "" | *[!A-Za-z0-9-]*) echo "phi-read-mark: invalid session_id" >&2; exit 2 ;; esac
[ "${#sid}" -le 64 ] || { echo "phi-read-mark: invalid session_id" >&2; exit 2; }

mark() {
    local d="${HOME:-}/.himmel/phi-taint"
    [ -n "${HOME:-}" ] || { echo "phi-read-mark: no HOME to mark $sid in" >&2; exit 2; }
    { mkdir -p "$d" && chmod 700 "$d" && : > "$d/$sid"; } 2>/dev/null || { echo "phi-read-mark: cannot write $d/$sid" >&2; exit 2; }
    exit 0
}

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
        '[' | '[[') if [ -e "$p" ] || [ -L "$p" ]; then add "${p%/*}"; fi ;;
        *[*?[]*)
            while IFS= read -r f; do add "$f"; done < <(cd -P "$root" 2>/dev/null && matches "$rest" | while IFS= read -r f; do
                f="$root/$f"
                if [ -L "$f" ] || [ -d "$f" ]; then printf '%s\n' "$f"; else printf '%s\n' "${f%/*}"; fi
            done | awk '!seen[$0]++ { print; if (++n > 256) exit }')
            ;;
    esac
}
case "$tool" in
    Read) add "$file" ;;
    NotebookRead) add "$book" ;;
    Grep | Glob)
        add "${path:-$cwd}"
        if [ "$tool" = Glob ]; then
            case "$pattern" in /*) add "${pattern%%[*?[{]*}" ;; esac
        fi
        ;;
    Bash | Monitor)
        joined=${cmd//$'\\\n'/}
        case "$cmd$joined" in *"\$'"* | *'$"'*) mark ;; esac
        # shellcheck disable=SC2016 # an awk program, not shell text
        split='BEGIN { sep = " \t\r;|&<>()`=:,{}"; any = "[" sep "\047\"]+" }
        function out(x) { if (x != "" && !seen[x]++) print x }
        {
            n = split($0, part, any)
            for (i = 1; i <= n; i++) out(part[i])
            n = length($0)
            for (i = 1; i <= n; i++) {
                c = substr($0, i, 1)
                if (q == "\047") { if (c == q) q = ""; else w = w c; continue }
                if (c == "\\" && i < n) { i++; w = w substr($0, i, 1); continue }
                if (q == "\"") { if (c == q) q = ""; else w = w c; continue }
                if (c == "\047" || c == "\"") { q = c; continue }
                if (index(sep, c)) { out(w); w = ""; continue }
                w = w c
            }
            if (q == "") { out(w); w = "" } else w = w " "
        }
        END { out(w) }'
        if [ "$joined" = "$cmd" ]; then words=$(awk "$split" <<<"$cmd")
        else words=$(set -o pipefail; { awk "$split" <<<"$cmd" && awk "$split" <<<"$joined"; } | LC_ALL=C sort -u)
        fi || mark
        while IFS= read -r w; do
            case "$w" in /*) add "$w" ;; esac
            case "$w" in rm | mv | unlink | shred | */rm | */mv | */unlink | */shred | -delete) removes=1 ;; esac
        done <<<"$words"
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

roots=() reals=()
for name in phi-roots egress-denylist; do
    rc=0
    lists=$(_guard_phi_list_paths "$name") || rc=$?
    [ "$rc" -ne 2 ] || mark
    [ "$rc" -eq 0 ] || continue
    while IFS= read -r f; do
        entries=$(_guard_phi_list_entries "$f") || mark
        while IFS= read -r root; do
            [ -n "$root" ] || continue
            roots+=("$root")
            reals+=("$(_guard_phi_canon "$root")")
        done <<<"$entries"
    done <<<"$lists"
done

for p in "${paths[@]}"; do
    salus_above "$p" && mark
    canon=$(_guard_phi_canon "$p")
    salus_above "$canon" && mark
    for ((i = 0; i < ${#roots[@]}; i++)); do
        root=${roots[i]} real=${reals[i]}
        if _guard_phi_under "$p" "$root" || _guard_phi_under "$canon" "$root" \
            || _guard_phi_under "$p" "$real" || _guard_phi_under "$canon" "$real" \
            || _guard_phi_under "$root" "$p" || _guard_phi_under "$real" "$canon"; then mark; fi
    done
done
exit 0
