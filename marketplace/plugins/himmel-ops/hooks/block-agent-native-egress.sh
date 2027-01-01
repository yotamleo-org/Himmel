#!/usr/bin/env bash
# block-agent-native-egress.sh — PreToolUse(mcp__*agent-native*) egress fence
#
# builder-visual@himmel (design profile) registers the hosted
# OAuth MCP `agent-native-dispatch`, which sends every tool argument to
# Builder.io. scripts/guardrails/egress-matrix.json holds the cell this hook
# enforces: salus x builder-io x * = hard deny. The hook refuses an
# agent-native MCP call when the session is in salus or the payload names
# salus content.
#
# higgsfield-skills@himmel (design-imagegen add-on) carries the Higgsfield skills,
# which drive the `higgsfield` CLI through Bash; the CLI uploads local files
# and sends every prompt to Higgsfield. The same fence covers a Bash call
# whose input names higgsfield (matrix cell salus x higgsfield x * = hard
# deny): one hook, one set of salus signals.
#
# Cost: hooks.json routes EVERY Bash call here, so the first thing the script
# does is one case-insensitive substring test of the raw input for
# agent-native / agent_native / higgsfield (or a \u escape, which could hide
# one). A call with none of them exits 0 on bash builtins alone: no stdin
# subprocess, no jq, no tr, no git. The suite proves it with an empty PATH.
#
# Why a plugin-shipped hook, not a scripts/hooks/ one wired in
# .claude/settings.json: a design worker on salus runs with CLAUDE_PROJECT_DIR =
# the salus checkout. Project settings and the plugin's
# $CLAUDE_PROJECT_DIR/scripts/hooks/... entries (--optional) never fire
# there. A hook under ${CLAUDE_PLUGIN_ROOT} fires in every repo, because
# himmel-ops is in every profile's floor. For the same reason it cannot read the
# matrix at runtime (a salus session has no himmel checkout). It is
# self-contained, and test-egress-matrix.mjs pins the matrix row.
#
# Salus signals (ANY one denies):
#   1. the tool payload (tool_input, re-serialized by jq) contains "salus"
#   2. the cwd path contains "salus"
#   3. the cwd's git toplevel, git common dir, or any remote URL contains "salus"
#   4. a `.salus` marker at the cwd, the git common dir's parent, or any ancestor
#   5. the cwd sits under, or the payload contains, a root listed in
#      ~/.config/claude-glm/phi-roots or ~/.config/claude-glm/egress-denylist
#      (the same lists graphify-fence.sh reads), or a path-like payload token
#      resolves (through symlinks, relative to the cwd) under such a root.
#      A listed root of "/" covers everything; a list read error denies.
# All matching is case-insensitive. Signals 2, 4 and 5 test BOTH the cwd as
# given and its canonical (symlink-resolved) form, and signal 5 also
# canonicalizes each listed root, so a symlink in cannot dodge them.
#
# Fail closed (security fence) for everything this script decides: jq missing
# or malformed JSON that names agent-native denies, git missing denies, an
# unreadable list denies, and a payload too big to inspect inside the 15 s
# hook timeout denies (a timed-out hook is ALLOWED by the harness).
#
# Hook contract (PreToolUse): JSON on stdin; exit 0 allows, exit 2 blocks
# (stderr reaches Claude). bash 3.2-safe.
[ -n "${LC_ALL:-}${LANG:-}" ] || export LANG=C
set -uo pipefail
t0=$SECONDS

_lc() { printf '%s' "$1" | LC_ALL=C tr '[:upper:]' '[:lower:]'; }

_canon() { (cd -P -- "$1" 2>/dev/null && pwd -P) || true; }

deny() {
    {
        echo "block-agent-native-egress: refusing a hosted agent-native (Builder.io) MCP call or a Higgsfield CLI call: $1."
        echo "Tool arguments to these leave the machine for Builder.io or Higgsfield, and salus/PHI content never may"
        echo "(egress-matrix.json: salus x builder-io and salus x higgsfield = hard deny)."
        echo "Do this work without them: use the local design skills (frontend-design,"
        echo "plannotator html-*, impeccable), which keep the content on this machine. There is no bypass."
    } >&2
    exit 2
}

IFS= read -r -d '' input || true

case "$input" in
    *[Aa][Gg][Ee][Nn][Tt][-_][Nn][Aa][Tt][Ii][Vv][Ee]*|*[Hh][Ii][Gg][Gg][Ss][Ff][Ii][Ee][Ll][Dd]*|*'\u'*) ;;
    *) exit 0 ;;
esac

if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "block-agent-native-egress.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
_raw_decide() {
    case "$(_lc "$1")" in
        *agent-native*|*agent_native*|*higgsfield*) deny "the hook input could not be parsed (jq missing or malformed JSON)" ;;
        *) exit 0 ;;
    esac
}

command -v jq >/dev/null 2>&1 || _raw_decide "$input"
printf '%s' "$input" | jq empty >/dev/null 2>&1 || _raw_decide "$input"

tool_lc=$(_lc "$(printf '%s' "$input" | jq -r '.tool_name // empty' 2>/dev/null)")
case "$tool_lc" in
    mcp__*agent-native*|mcp__*agent_native*) ;;
    bash)
        case "$(_lc "$(printf '%s' "$input" | jq -c '.tool_input // {}' 2>/dev/null)")" in
            *higgsfield*) ;;
            *) exit 0 ;;
        esac
        ;;
    *) exit 0 ;;
esac

command -v git >/dev/null 2>&1 || deny "git is not on PATH, so the session repo cannot be checked"

cwd=$(printf '%s' "$input" | jq -r '.cwd // empty' 2>/dev/null)
[ -n "$cwd" ] || cwd="$PWD"
cwd_lc=$(_lc "$cwd")
cwd_real=$(_canon "$cwd")
real_lc=$(_lc "$cwd_real")
args_lc=$(_lc "$(printf '%s' "$input" | jq -c '.tool_input // {}' 2>/dev/null)")

case "$args_lc" in *salus*) deny "the tool payload names salus" ;; esac

case "$cwd_lc" in *salus*) deny "the session cwd ($cwd) is a salus path" ;; esac
case "$real_lc" in *salus*) deny "the session cwd ($cwd) resolves to a salus path ($cwd_real)" ;; esac

unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR
top=$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null || true)
common=$(git -C "$cwd" rev-parse --git-common-dir 2>/dev/null || true)
case "$common" in
    ""|/*) ;;
    *) common="$cwd/$common" ;;
esac
remotes=$(git -C "$cwd" remote -v 2>/dev/null || true)
case "$(_lc "$top")" in *salus*) deny "the session repo ($top) is salus" ;; esac
case "$(_lc "$common")" in *salus*) deny "the session repo's git dir ($common) is salus" ;; esac
case "$(_lc "$remotes")" in *salus*) deny "the session repo has a salus remote" ;; esac

_salus_marked() {
    local d="$1" prev="x"
    [ -d "$d" ] || d="${d%/*}"
    d="${d%/}"
    while [ "$d" != "$prev" ]; do
        if [ -e "$d/.salus" ]; then return 0; fi
        prev="$d"
        d="${d%/*}"
    done
    return 1
}
_salus_marked "$cwd" && deny "a .salus marker covers the session cwd ($cwd)"
if [ -n "$cwd_real" ]; then
    _salus_marked "$cwd_real" && deny "a .salus marker covers the session cwd ($cwd -> $cwd_real)"
fi
if [ -n "$common" ]; then
    _salus_marked "${common%/}/.." && deny "a .salus marker covers the session repo ($common)"
fi

phi_roots=""
if [ -n "${HOME:-}" ]; then
    for name in phi-roots egress-denylist; do
        list="$HOME/.config/claude-glm/$name"
        if [ -L "$list" ] && [ ! -e "$list" ]; then deny "the PHI root list $list is a dangling symlink (unreadable)"; fi
        [ -e "$list" ] || continue
        { [ -f "$list" ] && [ -r "$list" ]; } || deny "the PHI root list $list is unreadable"
        roots=$(cat -- "$list") || deny "the PHI root list $list could not be read"
        while IFS= read -r root || [ -n "$root" ]; do
            root="${root%$'\r'}"
            root="${root#"${root%%[![:space:]]*}"}"
            root="${root%"${root##*[![:space:]]}"}"
            case "$root" in ""|\#*) continue ;; esac
            case "$root" in *[!/]*) ;; *) deny "the PHI root list $list lists /, which covers every path" ;; esac
            root="${root%/}"
            root_real=$(_canon "$root")
            for r in "$root" "$root_real"; do
                r_lc=$(_lc "${r%/}")
                [ -n "$r_lc" ] || continue
                for c in "$cwd_lc" "$real_lc"; do
                    [ -n "$c" ] || continue
                    case "$c/" in "$r_lc/"*) deny "the session cwd is under the PHI root $root ($name)" ;; esac
                done
                case "$args_lc" in *"$r_lc"*) deny "the tool payload names the PHI root $root ($name)" ;; esac
                phi_roots="$phi_roots$r_lc
"
            done
        done <<< "$roots"
    done
fi

payload_budget=262144
path_cap=256
walk_cap=128
strip_cap=8
hook_budget=10
case "${EGRESS_HOOK_BUDGET_S:-}" in
    ""|*[!0-9]*) ;;
    *) [ "$EGRESS_HOOK_BUDGET_S" -lt "$hook_budget" ] && hook_budget=$EGRESS_HOOK_BUDGET_S ;;
esac

_over_budget() {
    [ $((SECONDS - t0)) -lt "$hook_budget" ] \
        || deny "the path checks ran past the $hook_budget s wall-clock budget; cannot inspect all of the payload"
}

_resolve_leaf() {
    local p="$1" hops=0 t dir
    while [ -L "$p" ]; do
        hops=$((hops + 1))
        [ "$hops" -le 40 ] || return 0
        t=$(readlink -- "$p") || return 0
        case "$t" in /*) p="$t" ;; *) p="${p%/*}/$t" ;; esac
    done
    if [ -d "$p" ]; then _canon "$p"; return; fi
    dir="${p%/*}"
    dir=$(_canon "${dir:-/}")
    [ -n "$dir" ] && printf '%s/%s' "${dir%/}" "${p##*/}"
}

_deepest_dir() {
    local rest="${1#/}" acc="/" comp head k=0
    while [ -n "$rest" ]; do
        k=$((k + 1))
        [ "$k" -le "$walk_cap" ] || return 2
        _over_budget
        head="${rest:0:256}"
        case "$head" in
            */*) comp="${head%%/*}"; rest="${rest:$((${#comp} + 1))}" ;;
            *)
                [ "${#rest}" -le 255 ] || break
                comp="$rest"; rest=""
                ;;
        esac
        [ -n "$comp" ] || continue
        if [ -d "${acc%/}/$comp" ]; then acc="${acc%/}/$comp"; else break; fi
    done
    printf '%s' "$acc"
}

payload_text=$(printf '%s' "$input" | jq -r '[.tool_input // {} | .. | strings] | join("\n")' 2>/dev/null) \
    || deny "the payload text could not be extracted (jq failed), so it cannot be inspected"
payload_bytes=$(printf '%s' "$payload_text" | wc -c | tr -d ' ')
[ "${payload_bytes:-0}" -le "$payload_budget" ] \
    || deny "the tool payload is $payload_bytes bytes, over the $payload_budget-byte inspection budget; cannot inspect all of it"
n=0
set -f
for tok in $payload_text; do
    bare=1
    case "$tok" in
        */*)
            bare=0
            n=$((n + 1))
            [ "$n" -le "$path_cap" ] || deny "the tool payload has more than $path_cap path-like tokens; cannot inspect all"
            ;;
    esac
    _over_budget
    k=0
    while [ "$k" -lt "$strip_cap" ]; do
        case "$tok" in \"*|\'*|\`*|\(*|\<*|\[*) tok="${tok#?}" ;; *) break ;; esac
        k=$((k + 1))
    done
    k=0
    while [ "$k" -lt "$strip_cap" ]; do
        case "$tok" in
            */) [ "${#tok}" -gt 1 ] || break; tok="${tok%?}" ;;
            *\"|*\'|*\`|*\)|*\>|*\]|*,|*.|*\;|*:) tok="${tok%?}" ;;
            *) break ;;
        esac
        k=$((k + 1))
    done
    if [ "$k" -ge "$strip_cap" ]; then
        case "$tok" in
            ?*/|*\"|*\'|*\`|*\)|*\>|*\]|*,|*.|*\;|*:) deny "a path token has more than $strip_cap trailing strippable characters; cannot inspect it" ;;
        esac
    fi
    [ -n "$tok" ] || continue
    if [ "$bare" = 1 ]; then
        case "$tok" in */*) ;; *) [ -L "$cwd/$tok" ] || continue ;; esac
    fi
    case "$tok" in
        \~/*) p="${HOME:-}/${tok#\~/}" ;;
        /*) p="$tok" ;;
        *) p="$cwd/$tok" ;;
    esac
    case "$p" in /*) ;; *) continue ;; esac
    leaf=""
    if [ -L "$p" ]; then
        leaf=$(_resolve_leaf "$p")
        [ -n "$leaf" ] || deny "the tool payload path $tok is a symlink that cannot be resolved"
    fi
    p=$(_deepest_dir "$p") || deny "a tool payload path has more than $walk_cap components or ran past the time budget; cannot inspect it"
    d=$(_canon "$p")
    [ -n "$d" ] || deny "the tool payload path $tok names an existing directory that cannot be canonicalized"
    for c in "$d" "$leaf"; do
        [ -n "$c" ] || continue
        c_lc=$(_lc "$c")
        case "$c_lc" in *salus*) deny "the tool payload path $tok resolves to a salus path ($c)" ;; esac
        while IFS= read -r r; do
            [ -n "$r" ] || continue
            case "$c_lc/" in "$r/"*) deny "the tool payload path $tok resolves under the PHI root $r" ;; esac
        done <<< "$phi_roots"
    done
done
set +f
_over_budget

exit 0
