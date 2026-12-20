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
# Other rewrites are forwarded if decided (claudex git is dropped); undecided
# ones get "allow" if plain read-only, else drop (worker commits pass as is).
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
# could not scan resurrects the original bug. Non-find output carries no
# rewrite the guard acts on and is forwarded verbatim.
# git-env-ok: the hook runs no git; it only matches the word in command text.
set -uo pipefail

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

safe_read_only() {
    local LC_ALL=C cmd="$1" kind i w
    local -a words
    case "$cmd" in
    ''|*[!A-Za-z0-9_./\ -]*) return 1 ;;
    esac
    read -r -a words <<< "$cmd"
    case "${words[0]:-}" in
    ls|wc|head|tail) kind=plain; i=1 ;;
    git)
        case "${words[1]:-}" in
        status|diff|log) kind=git; i=2 ;;
        *) return 1 ;;
        esac
        ;;
    *) return 1 ;;
    esac
    while [ "$i" -lt "${#words[@]}" ]; do
        w=${words[$i]}
        i=$((i + 1))
        if [ "$kind" = git ]; then
            case "$w" in
            --|--stat|--numstat|--shortstat|--name-only|--name-status|--oneline) continue ;;
            --cached|--staged|--short|--porcelain|--branch|--no-color|--graph|--all|--decorate) continue ;;
            -s|-b|-sb|-n) continue ;;
            -[0-9]|-[0-9][0-9]|-[0-9][0-9][0-9]) continue ;;
            -*) return 1 ;;
            esac
        else
            case "$w" in
            --*) return 1 ;;
            -*[!A-Za-z0-9]*) return 1 ;;
            -*) continue ;;
            esac
        fi
        case "$w" in
        .) continue ;;
        /*|.*|*/.*) return 1 ;;
        *[Ee][Nn][Vv]*|*[Ss][Ee][Cc][Rr][Ee][Tt]*|*[Cc][Rr][Ee][Dd]*|*[Tt][Oo][Kk][Ee][Nn]*) return 1 ;;
        *[Kk][Ee][Yy]*|*[Pp][Aa][Ss][Ss]*|*[Aa][Uu][Tt][Hh]*|*.[Pp][Ee][Mm]|*.[Pp]12|*.[Pp][Ff][Xx]) return 1 ;;
        *id_rsa*|*id_ed25519*|*netrc*|*npmrc*) return 1 ;;
        esac
    done
    return 0
}

forward() {
    local orig new
    if grep -Eq '"permissionDecision"[[:space:]]*:' <<< "$out"; then
        printf '%s\n' "$out"
        return 0
    fi
    command -v jq >/dev/null 2>&1 || return 0
    orig=$(printf '%s' "$payload" | jq -r '.tool_input.command // empty') || return 0
    new=$(printf '%s' "$out" | jq -r '.hookSpecificOutput.updatedInput.command // empty') || return 0
    safe_read_only "$orig" || return 0
    case "$new" in
    *[!A-Za-z0-9_./\ -]*) return 0 ;;
    "rtk ls"|"rtk ls "*|"rtk wc "*|"rtk read "*) ;;
    "rtk git status"|"rtk git status "*|"rtk git diff"|"rtk git diff "*|"rtk git log"|"rtk git log "*) ;;
    *) return 0 ;;
    esac
    printf '%s' "$out" | jq -c '.hookSpecificOutput.permissionDecision = "allow"' 2>/dev/null || true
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
    if printf '%s' "$cmd" | grep -qE -- \
        '[[:space:]]-(not|exec|execdir|ok|okdir|delete|prune|o|or|a|and)([[:space:]"\\]|$)|[[:space:]]!([[:space:]"\\]|$)|\\\\?\('; then
        exit 0
    fi
    ;;
esac

forward
