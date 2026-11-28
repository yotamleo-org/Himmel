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
#      "codex"+"exec" -> exit 0 (the ~100% fast path).
#   2. Tokens present + jq -> precise parse of tool_input.command:
#      codex/codex.exe in COMMAND POSITION + an `exec` verb -> exit 2.
#      Tokens inside quoted string data (commit messages, grep patterns) do
#      NOT block.
#   3. Tokens present + jq missing/parse failure -> fail CLOSED (exit 2).
#
# SCOPE: the same TEXTUAL command-position heuristic as the WSL sibling, with
# its limits (tracks shell-aware tokenization for both). It DOES
# catch a bare `VAR=value ... codex exec` env-assignment prefix and an `exec`
# verb terminated by a shell metacharacter (`codex exec;`, `codex exec|cat`,
# `codex exec>out`). It does NOT close deliberate evasions a textual matcher
# fundamentally cannot (command-prefix wrappers `command/env/sudo codex`,
# `env -S` spellings, a quoted verb, arbitrary obfuscation). The ENFORCED
# boundary is the chokepoint - a raw dispatch that never reaches it gets no
# preflight/pins/registry/ledger/watchdog - and CODEX_EXEC_RAW_OK is the
# documented bypass.
#
# Bypass: CODEX_EXEC_RAW_OK=1 (set in the LAUNCHING shell).
set -uo pipefail

INPUT="$(cat 2>/dev/null || true)"

[ "${CODEX_EXEC_RAW_OK:-0}" = "1" ] && exit 0
INPUT_LC="$(printf '%s' "$INPUT" | tr '[:upper:]' '[:lower:]')"
case "$INPUT_LC" in
    *codex*) : ;;
    *) exit 0 ;;
esac
case "$INPUT_LC" in
    *exec*) : ;;
    *) exit 0 ;;
esac

_block() {
    echo "block-rogue-codex-exec: raw 'codex exec' refused - dispatch through the chokepoint: bash scripts/codex/dispatch-codex-exec.sh --worktree <path> [--shared-branch <branch>] [args...] (ACL preflight, model/sandbox pins, job registry, watchdog timebox + flow-run-ledger rows). Bypass for a deliberate one-off: CODEX_EXEC_RAW_OK=1 in the launching shell." >&2
    exit 2
}

if ! command -v jq >/dev/null 2>&1; then
    echo "block-rogue-codex-exec: jq missing while the command carries codex+exec tokens - failing closed (install jq, or CODEX_EXEC_RAW_OK=1 for a deliberate raw run)" >&2
    exit 2
fi

CMD="$(printf '%s' "$INPUT" | jq -r '.tool_input.command // empty' 2>/dev/null)" || {
    echo "block-rogue-codex-exec: hook stdin unparseable while carrying codex+exec tokens - failing closed" >&2
    exit 2
}
[ -n "$CMD" ] || exit 0

STRIPPED="$(printf '%s' "$CMD" | sed -e 's/"[^"]*"//g' -e "s/'[^']*'//g")"

# shellcheck disable=SC2016 # regex fragment: the ` and $ are ERE metachars, not shell expansion.
# shellcheck disable=SC2016 # regex fragment: the ` and $ are ERE metachars, not shell expansion.
_SEP='(^[[:space:]]*|[|;&(`][[:space:]]*)'
# shellcheck disable=SC2016
_ENVPFX='([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+)*'
# shellcheck disable=SC2016
_CODEX_BASE='([^[:space:]|;&()`]*[/\\])?(codex|codex\.exe)'
_VERB='([[:space:]]+[^|;&]*)?[[:space:]]exec([[:space:];&|<>()]|$)'
if printf '%s' "$STRIPPED" | grep -Eiq "${_SEP}${_ENVPFX}${_CODEX_BASE}${_VERB}" \
   || printf '%s' "$CMD" | grep -Eiq "${_SEP}${_ENVPFX}'${_CODEX_BASE}'${_VERB}" \
   || printf '%s' "$CMD" | grep -Eiq "${_SEP}${_ENVPFX}\"${_CODEX_BASE}\"${_VERB}"; then
    _block
fi
exit 0
