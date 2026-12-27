#!/usr/bin/env bash
# PreToolUse hook - blocks RAW `codex exec` dispatches.
#
# WHY: scripts/codex/dispatch-codex-exec.sh is the codex-exec lane's mandatory
# chokepoint (ACL preflight, gpt-5.5 + sandbox pins, --background refusal,
# worktree containment, job registry + fleet reap, and the
# watchdog timebox + flow-run-ledger rows). A raw `codex exec` bypasses all of
# it - including the watchdog, so it is exactly the invisible-hang shape
# is about.
#
# Fail posture (sized for a Bash|PowerShell-wide matcher - a missing dep
# must never brick every shell call):
#   1. Raw-substring prefilter, NO jq needed: stdin JSON without both
#      "codex"+"exec" skips the typed-command check.
#   2. Tokens present + jq -> precise parse of tool_input.command:
#      codex/codex.exe in COMMAND POSITION + an `exec` verb -> exit 2.
#      Tokens inside quoted string data (commit messages, grep patterns) do
#      NOT block.
#   3. Tokens present + jq missing/parse failure -> fail CLOSED (exit 2).
#
set -uo pipefail

INPUT="$(cat 2>/dev/null || true)"

_WG_RAW_CHOKEPOINT=
_to_ask=0
if [ -r "${BASH_SOURCE[0]%/*}/../lib/workflow-guards.sh" ]; then
    # shellcheck source=../lib/workflow-guards.sh
    . "${BASH_SOURCE[0]%/*}/../lib/workflow-guards.sh"
    _to_ask=1
fi
_ask_chokepoint() {
    [ -z "$_WG_RAW_CHOKEPOINT" ] || return 0
    _WG_RAW_CHOKEPOINT=1
    if [ "$_to_ask" = 1 ] && command -v workflow_guard_enabled >/dev/null 2>&1 && ! workflow_guard_enabled rogue_codex_exec </dev/null; then
        _WG_RAW_CHOKEPOINT=0
    fi
    [ "${CODEX_EXEC_RAW_OK:-0}" != "1" ] || _WG_RAW_CHOKEPOINT=0
}
HAVE_TOKENS=1
case "$INPUT" in
    *[Cc][Oo][Dd][Ee][Xx]*) : ;;
    *) HAVE_TOKENS=0 ;;
esac
case "$INPUT" in
    *[Ee][Xx][Ee][Cc]*) : ;;
    *) HAVE_TOKENS=0 ;;
esac

_block() {
    echo "block-rogue-codex-exec: raw 'codex exec' refused${1:+ (found in script $1)} - dispatch through the chokepoint: bash scripts/codex/dispatch-codex-exec.sh --worktree <path> [--shared-branch <branch>] [args...] (ACL preflight, model/sandbox pins, job registry, watchdog timebox + flow-run-ledger rows). Bypass for a deliberate one-off: CODEX_EXEC_RAW_OK=1 in the launching shell." >&2
    exit 2
}

if ! [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] || ! command -v jq >/dev/null 2>&1; then _ask_chokepoint; fi
if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "block-rogue-codex-exec.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
if ! command -v jq >/dev/null 2>&1; then
    [ "$HAVE_TOKENS" = "1" ] || exit 0
    echo "block-rogue-codex-exec: jq missing while the command carries codex+exec tokens - failing closed (install jq)" >&2
    exit 2
fi

CMD="$(printf '%s' "$INPUT" | jq -r '.tool_input.command // empty' 2>/dev/null)" || {
    [ "$HAVE_TOKENS" = "1" ] || exit 0
    _ask_chokepoint
    echo "block-rogue-codex-exec: hook stdin unparseable while carrying codex+exec tokens - failing closed" >&2
    exit 2
}
[ -n "$CMD" ] || exit 0


# shellcheck disable=SC2016 # regex fragment: the ` and $ are ERE metachars, not shell expansion.
# shellcheck disable=SC2016 # regex fragment: the ` and $ are ERE metachars, not shell expansion.
_SEP='(^[[:space:]]*|[|;&(`][[:space:]]*)'
# shellcheck disable=SC2016
_ENVPFX='(([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*|timeout|nohup|sudo|time|command|exec|nice|if|then|do|while|until|!|-[ugCDhpRTU][[:space:]]+[A-Za-z0-9_.:/-]+|-[A-Za-z0-9=,._/-]+|[0-9.]+[smhd]?)[[:space:]]+)*'
# shellcheck disable=SC2016
_CODEX_BASE='([^[:space:]|;&()`]*[/\\])?(codex|codex\.exe)'
_VERB='([[:space:]]+[^|;&]*)?[[:space:]]exec([[:space:];&|<>()]|$)'
_strip_lookup() {
    printf '%s' "$1" | sed -E "s/(^|[^A-Za-z0-9_])command[[:space:]]+(-p[[:space:]]+)?-[vV][^;&|\"'\$()\`<>]*/\1/g"
}
_raw_in_text() {
    local text stripped
    text="$(_strip_lookup "$1")" || text="$1"
    stripped="$(printf '%s' "$text" | sed -e 's/"[^"]*"//g' -e "s/'[^']*'//g")"
    grep -Eiq "${_SEP}${_ENVPFX}${_CODEX_BASE}${_VERB}" <<<"$stripped" \
        || grep -Eiq "${_SEP}${_ENVPFX}'${_CODEX_BASE}'${_VERB}" <<<"$text" \
        || grep -Eiq "${_SEP}${_ENVPFX}\"${_CODEX_BASE}\"${_VERB}" <<<"$text"
}

_simple_commands() {
    printf '%s\n' "$1" | awk -v sq="'" '
        function endword() { if (has[d]) { if (skip[d]) skip[d] = 0; else { gsub(/[\n\036]/, " ", w[d]); cmd[d] = cmd[d] w[d] "\n" } } w[d] = ""; has[d] = 0 }
        function endcmd() { endword(); if (cmd[d] != "") printf "%s\036\n", cmd[d]; cmd[d] = ""; skip[d] = 0 }
        function push(c) { has[d] = 1; d++; w[d] = ""; has[d] = 0; q[d] = ""; cmd[d] = ""; skip[d] = 0; closer[d] = c }
        function pop() { endcmd(); d-- }
        function add(c) { w[d] = w[d] c; has[d] = 1 }
        { text = text $0 "\n" }
        END {
            n = length(text); d = 0
            for (i = 1; i <= n; i++) {
                c = substr(text, i, 1); nx = substr(text, i + 1, 1)
                if (q[d] == sq) { if (c == sq) q[d] = ""; else add(c) }
                else if (c == "\\") { if (nx != "\n") add(nx); i++ }
                else if (c == "$" && nx == "(") { push(")"); i++ }
                else if (c == "`") { if (d > 0 && closer[d] == "`") pop(); else push("`") }
                else if (q[d] == "\"") { if (c == "\"") q[d] = ""; else add(c) }
                else if (c == sq || c == "\"") { q[d] = c; has[d] = 1 }
                else if (c == "#" && !has[d]) { while (i < n && substr(text, i + 1, 1) != "\n") i++ }
                else if (c == " " || c == "\t") endword()
                else if (c == "(") push(")")
                else if (c == ")") { if (d > 0 && closer[d] == ")") pop(); else endcmd() }
                else if (c == "&" && nx == ">") endword()
                else if (c == "<" || c == ">") {
                    if (w[d] ~ /^([0-9]+|[{][A-Za-z_][A-Za-z0-9_]*[}])$/) { w[d] = ""; has[d] = 0 } else endword()
                    while (substr(text, i + 1, 1) != "" && index("<>&|", substr(text, i + 1, 1))) i++
                    if (substr(text, i + 1, 1) != "(") skip[d] = 1
                }
                else if (c == ";" || c == "|" || c == "&" || c == "\n") endcmd()
                else add(c)
            }
            while (d > 0) pop()
            endcmd()
        }'
}
_unsafe_in_commands() {
    local word base seen=0 verb=0 i=0
    local args words
    args=()
    if ! words="$(_simple_commands "$1")"; then
        echo "block-rogue-codex-exec: cannot tokenize the command (awk missing or failed) - refusing raw 'codex exec' (fail closed)" >&2
        exit 2
    fi
    while IFS= read -r word; do
        if [ "$word" = $'\036' ]; then
            if [ "$verb" = 1 ] && codex_unsafe_bypass_flag "${args[@]}"; then return 0; fi
            seen=0; verb=0; i=0; args=()
            continue
        fi
        if [ "$seen" = 1 ]; then
            args[i]="$word"; i=$((i + 1))
            case "$word" in exec|e) verb=1 ;; esac
            continue
        fi
        base="${word##*[/\\]}"
        case "$base" in
            [Cc][Oo][Dd][Ee][Xx]|[Cc][Oo][Dd][Ee][Xx].[Ee][Xx][Ee]) seen=1 ;;
        esac
    done <<<"$words"
    return 1
}
_has_unsafe_codex_flags() {
    local line joined
    _unsafe_in_commands "$1" && return 0
    joined="${1//\\$'\n'/ }"
    while IFS= read -r line; do
        case "$line" in *[Cc][Oo][Dd][Ee][Xx]*) : ;; *) continue ;; esac
        _unsafe_in_commands "$line" && return 0
    done <<<"$joined"
    return 1
}
_judge() {
    _ask_chokepoint
    # shellcheck source=../lib/codex-unsafe-flags.sh
    if ! { [ -r "$(dirname "${BASH_SOURCE[0]}")/../lib/codex-unsafe-flags.sh" ] && . "$(dirname "${BASH_SOURCE[0]}")/../lib/codex-unsafe-flags.sh" && command -v codex_unsafe_bypass_flag >/dev/null; }; then
        echo "block-rogue-codex-exec: cannot load lib/codex-unsafe-flags.sh - refusing raw 'codex exec' (fail closed)" >&2
        exit 2
    fi
    if _has_unsafe_codex_flags "$1"; then
        echo "block-rogue-codex-exec: raw 'codex exec' with sandbox/trust-widening flag '$CAF_UNSAFE_FLAG' refused${2:+ (found in script $2)} - run codex exec sandboxed without it (CODEX_EXEC_RAW_OK=1 does not waive this)." >&2
        exit 2
    fi
    [ "$_WG_RAW_CHOKEPOINT" != "1" ] || _block ${2:+"$2"}
}

if [ "$HAVE_TOKENS" = "1" ] && _raw_in_text "$CMD"; then
    _judge "$CMD"
fi

# shellcheck disable=SC2016
_OPERAND='("[^"[:space:]]+"|'"'"'[^'"'"'[:space:]]+'"'"'|[^[:space:]|;&()<>"'"'"'`]+)'
# shellcheck disable=SC2016
_INTERP='((([^[:space:]|;&()`]*/)?env[[:space:]]+)?([^[:space:]|;&()`]*/)?(bash|sh|zsh|dash|ksh)|source|\.)([[:space:]]+([-+][oO][[:space:]]+[^[:space:]|;&()<>-][^[:space:]|;&()<>]*|-[^[:space:]|;&()<>]+|[0-9]*[<>]+&?[^[:space:]|;&()<>]*))*[[:space:]]+'
# shellcheck disable=SC2016
_DIRECT='[^[:space:]|;&()<>"'"'"'`]*/[^[:space:]|;&()<>"'"'"'`]+'
_scan_script() {
    local f="$1" body
    case "$f" in
        \"*\") f="${f#\"}"; f="${f%\"}" ;;
        \'*\') f="${f#\'}"; f="${f%\'}" ;;
    esac
    # shellcheck disable=SC2088,SC2016 # the hook sees the RAW text, so ~ and $HOME are literal patterns to expand by hand.
    case "$f" in
        '~/'*) f="$HOME/${f#\~/}" ;;
        '$HOME/'*) f="$HOME/${f#\$HOME/}" ;;
        '${HOME}/'*) f="$HOME/${f#\$\{HOME\}/}" ;;
    esac
    case "$f" in *'$'*) return 1 ;; esac
    [ -f "$f" ] && [ -r "$f" ] || return 1
    [ "$(wc -c < "$f")" -le 262144 ] || return 1
    LC_ALL=C grep -Iq . "$f" || return 1
    body="$(sed -e '/^[[:space:]]*#/d' "$f")" || return 1
    case "$(printf '%s' "$body" | tr '[:upper:]' '[:lower:]')" in *codex*exec*) : ;; *) return 0 ;; esac
    if _raw_in_text "$body"; then
        _judge "$body" "$f"
    fi
    return 0
}

CMD_OPS="$CMD"
case "$CMD" in *command*) CMD_OPS="$(_strip_lookup "$CMD")" || CMD_OPS="$CMD" ;; esac
OPERANDS="$(printf '%s\n' "$CMD_OPS" | grep -Eio "${_SEP}${_ENVPFX}${_INTERP}${_OPERAND}"
    case "$CMD_OPS" in */*) printf '%s\n' "$CMD_OPS" | grep -Eio "${_SEP}${_ENVPFX}${_DIRECT}" ;; esac)"
_n=0
_t=0
while IFS= read -r _m; do
    [ -n "$_m" ] || continue
    _t=$((_t + 1))
    [ "$_t" -le 64 ] || break
    [ "$_n" -lt 8 ] || break
    if _scan_script "${_m##*[[:space:]]}"; then
        _n=$((_n + 1))
    fi
done <<EOF_OPERANDS
$OPERANDS
EOF_OPERANDS
exit 0
