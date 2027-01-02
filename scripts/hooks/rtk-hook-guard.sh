#!/usr/bin/env bash
# rtk-hook-guard.sh — wrapper around `rtk hook claude`.
#
# ROOT CAUSE this kills: the rtk PreToolUse hook rewrites `find …` to
# `rtk find …`, but `rtk find` REJECTS compound predicates/actions at
# runtime ("rtk find does not support compound predicates or actions
# (e.g. -not, -exec). Use `find` directly." — verified rtk 0.40.0).
# Every LUNA runbook scan (harvest/triage/synthesize/archive-clips)
# enumerates clips with `find … -not -path '*/_synthesis/*' -not -path
# '*/_done/*' -not -name _deferred.md`, so the rewrite silently breaks
# every pipeline run.
#
# Fix: register THIS script as the PreToolUse hook
# instead of bare `rtk hook claude`. It delegates to rtk, and only when
# rtk rewrote the command to `rtk find …` AND that command uses a
# predicate rtk rejects (-not/-exec/-o/-a/-delete/!/\(…\)) or silently
# drops (-prune), it suppresses the rewrite — empty output means the
# original command runs unmodified through the normal permission flow.
# Other rewrites are forwarded only when decided (claudex git is dropped);
# undecided ones are dropped (a worker's git commit passes as is).
#
# Rejected-token set verified against rtk 0.40.0 (see
# test-rtk-hook-guard.sh). -prune is included although rtk only warns
# ("unknown flag '-prune', ignored") — silently dropping a predicate
# changes find semantics, which is worse than losing the rewrite.
#
# FAIL-OPEN (deliberate — this directory's fail-closed convention does
# not apply): rtk is a token optimizer, not a guard. rtk missing,
# crashing, or silent must never block a tool call — those paths exit 0
# with empty output (= no rewrite, no opinion). One asymmetry: when rtk
# DID emit output but the command value can't be extracted (output-shape
# drift), output that still contains an `rtk find ` rewrite is
# SUPPRESSED rather than forwarded — forwarding a rewrite this guard
# could not scan resurrects the original bug. Non-find output is forwarded
# only when it carries a permissionDecision (see above).
# git-env-ok: the hook runs no git; it only matches the word in command text.
set -uo pipefail
if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "rtk-hook-guard.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi

payload=$(cat 2>/dev/null || true)
[ -n "$payload" ] || exit 0
command -v rtk >/dev/null 2>&1 || exit 0

out=$(printf '%s' "$payload" | rtk hook claude 2>/dev/null) || exit 0
if [ -z "$out" ] && [ "${HIMMEL_CONSOLE_LEG:-}" = "1" ] && command -v jq >/dev/null 2>&1; then
    out=$(printf '%s' "$payload" | jq -c '
        select(.tool_name == "Bash")
        | select((.cwd // "") | test("/\\.claude/worktrees/"))
        | select((.tool_input.command // "") | test("^git commit( |$)"))
        | {hookSpecificOutput: {hookEventName: "PreToolUse",
            permissionDecisionReason: "RTK auto-rewrite",
            updatedInput: (.tool_input + {command: ("rtk " + .tool_input.command)}),
            permissionDecision: "allow"}}' 2>/dev/null) || out=""
fi
[ -n "$out" ] || exit 0

forward() {
    grep -Eq '"permissionDecision"[[:space:]]*:' <<< "$out" || return 0
    printf '%s\n' "$out"
}

config_dir="${CLAUDE_CONFIG_DIR:-}"
while [ "$config_dir" != "/" ] && [ "${config_dir%/}" != "$config_dir" ]; do
    config_dir="${config_dir%/}"
done
if [ "${config_dir##*/}" = ".claude-codex" ]; then
    case "$out" in
        *'"rtk git '*) exit 0 ;;
    esac
fi

case "$out" in
*git*)
    wt_cwd=""
    if command -v jq >/dev/null 2>&1; then
        wt_cwd=$(printf '%s' "$payload" | jq -r '.cwd // empty' 2>/dev/null) || wt_cwd=""
    fi
    if [ -z "$wt_cwd" ]; then
        wt_cwd=$(printf '%s' "$payload" \
            | grep -oE '"cwd"[[:space:]]*:[[:space:]]*"[^"]*"' 2>/dev/null \
            | head -n 1 \
            | sed 's/^"cwd"[[:space:]]*:[[:space:]]*"//; s/"$//') || wt_cwd=""
    fi
    case "$wt_cwd" in
    */.claude/worktrees/*|*\\.claude\\worktrees\\*|*\\\\.claude\\\\worktrees\\\\*)
        if grep -Eq '(^|[^[:alnum:]_])git($|[^[:alnum:]_])' <<< "$out" 2>/dev/null; then
            if [ "${HIMMEL_CONSOLE_LEG:-}" = "1" ] && command -v jq >/dev/null 2>&1; then
                commit_cmd=$(printf '%s' "$out" | jq -r '.hookSpecificOutput.updatedInput.command // empty')
                case "$commit_cmd" in
                *"
"*|*'&'*|*';'*|*'|'*|*'`'*|*'$'*|*'<'*|*'>'*) ;;
                "rtk git commit"|"rtk git commit "*)
                    if [ "$(grep -oE '(^|[^[:alnum:]_])git($|[^[:alnum:]_])' <<< "$commit_cmd" | wc -l)" -eq 1 ]; then
                        printf '%s\n' "$out"
                        exit 0
                    fi
                    ;;
                esac
            fi
            exit 0
        fi
        ;;
    esac
    ;;
esac

cmd=""
if command -v jq >/dev/null 2>&1; then
    cmd=$(printf '%s' "$out" \
        | jq -r '.hookSpecificOutput.updatedInput.command // empty' 2>/dev/null) || cmd=""
fi
if [ -z "$cmd" ]; then
    cmd=$(printf '%s' "$out" \
        | grep -oE '"command"[[:space:]]*:[[:space:]]*"rtk find (\\.|[^"\\])*"' 2>/dev/null \
        | head -n 1 \
        | sed 's/^"command"[[:space:]]*:[[:space:]]*"//; s/"$//') || cmd=""
fi

if [ -z "$cmd" ]; then
    case "$out" in
    *'"rtk find '*) exit 0 ;;
    esac
    forward
    exit 0
fi

case "$cmd" in
"rtk find "*)
    if grep -qE -- \
        '[[:space:]]-(not|exec|execdir|ok|okdir|delete|prune|o|or|a|and)([[:space:]"\\]|$)|[[:space:]]!([[:space:]"\\]|$)|\\\\?\(' < <(printf '%s\n' "$cmd"); then
        exit 0
    fi
    ;;
esac

forward
