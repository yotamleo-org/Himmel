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
#      "codex"+"exec" skips the typed-command check; it still reaches the
#      script-file scan below, which needs jq and fails OPEN without it.
#   2. Tokens present + jq -> precise parse of tool_input.command:
#      codex/codex.exe in COMMAND POSITION + an `exec` verb -> exit 2.
#      Tokens inside quoted string data (commit messages, grep patterns) do
#      NOT block.
#   3. Tokens present + jq missing/parse failure -> fail CLOSED (exit 2).
#
# SCOPE: this hook is the TEXT backstop. The structural refusal is the codex
# shim (scripts/codex/codex-exec-shim.sh, linked as codex first on a worker's
# PATH by worker-claude-launcher.sh): `codex exec` fails
# there unless the dispatcher set HIMMEL_CODEX_DISPATCH, whoever started it.
# The same TEXTUAL command-position heuristic runs on the typed command and on
# the text of a script file a command runs (`bash f`, `source f`, a path),
# one level deep. It catches `VAR=value`, timeout/nohup/sudo/time/if/! prefixes
# and an `exec` verb ended by a shell metacharacter; it does NOT close
# `env -S` spellings, a quoted verb or obfuscation, and its parse limits are
# ceilings in the ledger. CODEX_EXEC_RAW_OK is the documented bypass.
#
# Bypass: CODEX_EXEC_RAW_OK=1 (set in the LAUNCHING shell).
set -uo pipefail

# Drain stdin BEFORE any early exit - exiting with the pipe unread sends the
# writer a SIGPIPE (surfaces as rc 141 under pipefail harnesses).
INPUT="$(cat 2>/dev/null || true)"

[ "${CODEX_EXEC_RAW_OK:-0}" = "1" ] && exit 0
# Case-INSENSITIVE token match: Windows executable names are case-insensitive
# (Codex.exe == codex.exe), so an uppercased raw dispatch must not slip the
# prefilter. The original INPUT is preserved for the jq parse below.
INPUT_LC="$(printf '%s' "$INPUT" | tr '[:upper:]' '[:lower:]')"
HAVE_TOKENS=1
case "$INPUT_LC" in
    *codex*) : ;;
    *) HAVE_TOKENS=0 ;;
esac
case "$INPUT_LC" in
    *exec*) : ;;
    *) HAVE_TOKENS=0 ;;
esac

_block() {
    echo "block-rogue-codex-exec: raw 'codex exec' refused${1:+ (found in script $1)} - dispatch through the chokepoint: bash scripts/codex/dispatch-codex-exec.sh --worktree <path> [--shared-branch <branch>] [args...] (ACL preflight, model/sandbox pins, job registry, watchdog timebox + flow-run-ledger rows). Bypass for a deliberate one-off: CODEX_EXEC_RAW_OK=1 in the launching shell." >&2
    exit 2
}

if ! command -v jq >/dev/null 2>&1; then
    [ "$HAVE_TOKENS" = "1" ] || exit 0
    echo "block-rogue-codex-exec: jq missing while the command carries codex+exec tokens - failing closed (install jq, or CODEX_EXEC_RAW_OK=1 for a deliberate raw run)" >&2
    exit 2
fi

CMD="$(printf '%s' "$INPUT" | jq -r '.tool_input.command // empty' 2>/dev/null)" || {
    [ "$HAVE_TOKENS" = "1" ] || exit 0
    echo "block-rogue-codex-exec: hook stdin unparseable while carrying codex+exec tokens - failing closed" >&2
    exit 2
}
[ -n "$CMD" ] || exit 0

# NO chokepoint-substring exemption (sibling's lesson): `# dispatch-codex-exec.sh`
# in a comment must not whitelist a raw dispatch. A genuine chokepoint
# invocation is `bash .../dispatch-codex-exec.sh ...` - codex is never in
# command position there (the `codex` inside the DIRECTORY name is followed by
# `/`, and the one inside the script NAME by `-`, so neither ends a token),
# so the command-position rule below already allows it.

# Command-position detection composed from shared fragments
# (case-INSENSITIVE, Codex.exe == codex.exe on Windows):
#   _SEP        opener: line start (+ leading whitespace), or a separator
#               (| ; & && ||) / group / command-subst opener ( or backtick,
#               each optionally followed by whitespace. NOT bare whitespace -
#               that would block benign `echo codex exec`.
#   _ENVPFX     an optional run of shell VAR=value assignments between the
#               opener and the command name. `CODEX_HOME=... codex exec` is a
#               NATURAL raw shape, not an evasion, and without this arm it
#               slipped the command-position rule entirely (panel codex-1).
#               Deliberately narrow: only bare `NAME=value` words, so `env -S`
#               and friends stay on the documented not-closed list above (the
#               enumeration trap).
#   _CODEX_BASE the codex basename, path-qualified via an optional leading run
#               ending in / or \ (/path/codex, C:\...\codex.exe).
#   _END        token end (whitespace or end of line).
# shellcheck disable=SC2016 # regex fragment: the ` and $ are ERE metachars, not shell expansion.
#   _VERB      the `exec` verb in CODEX'S OWN segment: optional flags that
#              cannot cross a separator (`[^|;&]*`), then the verb, then a
#              token end that also accepts a shell metacharacter (`codex
#              exec;`, `codex exec|cat`, `codex exec>out` are real dispatches
#              an ([[:space:]]|$) tail let through). The leading `[[:space:]]`
#              is inside the optional group's alternative, so a bare
#              `codex exec` matches with no flags.
#
# ONE regex, not two greps (panel r3): matching command position and the verb
# INDEPENDENTLY was wrong in both directions. It false-blocked
# `codex --version && echo codex exec` (the opener matched the first codex,
# the verb matched a later benign one), and it let `'codex' exec` through (the
# opener accepted the quoted name on $CMD while the verb ran on $STRIPPED,
# where quote-stripping had already erased that name). Requiring both halves
# in a SINGLE match closes both: the verb has to belong to the same
# command-position codex that opened the match.
# shellcheck disable=SC2016 # regex fragment: the ` and $ are ERE metachars, not shell expansion.
_SEP='(^[[:space:]]*|[|;&(`][[:space:]]*)'
# shellcheck disable=SC2016
_ENVPFX='(([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*|timeout|nohup|sudo|time|exec|nice|if|then|do|while|until|!|-[ugCDhpRTU][[:space:]]+[A-Za-z0-9_.:/-]+|-[A-Za-z0-9=,._/-]+|[0-9.]+[smhd]?)[[:space:]]+)*'
# shellcheck disable=SC2016
_CODEX_BASE='([^[:space:]|;&()`]*[/\\])?(codex|codex\.exe)'
_VERB='([[:space:]]+[^|;&]*)?[[:space:]]exec([[:space:];&|<>()]|$)'
_raw_in_text() {
    local text="$1" stripped
    stripped="$(printf '%s' "$text" | sed -e 's/"[^"]*"//g' -e "s/'[^']*'//g")"
    grep -Eiq "${_SEP}${_ENVPFX}${_CODEX_BASE}${_VERB}" <<<"$stripped" \
        || grep -Eiq "${_SEP}${_ENVPFX}'${_CODEX_BASE}'${_VERB}" <<<"$text" \
        || grep -Eiq "${_SEP}${_ENVPFX}\"${_CODEX_BASE}\"${_VERB}" <<<"$text"
}

if [ "$HAVE_TOKENS" = "1" ] && _raw_in_text "$CMD"; then
    _block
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
        _block "$f"
    fi
    return 0
}

OPERANDS="$(printf '%s\n' "$CMD" | grep -Eio "${_SEP}${_ENVPFX}${_INTERP}${_OPERAND}"; printf '%s\n' "$CMD" | grep -Eio "${_SEP}${_ENVPFX}${_DIRECT}")"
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
