#!/usr/bin/env bash
# PreToolUse hook for Bash/PowerShell.
#
# Blocks a tool call that registers an OS scheduler job which launches claude
# WITHOUT routing through the sanctioned arming tools — the exact shape that bit
# us once: a session hand-rolled
#     schtasks /create /tn HIMMEL-Arm-640-detector /tr <temp.bat> /sc ONCE ...
# where the .bat was just `"claude.exe" "load <handover> overnight mode"` — no
# `cd /d`, no Start In. schtasks fires a task with its DEFAULT cwd
# `C:\Windows\System32`, so claude relaunched from System32: a stray
# ~/.claude/projects/C--Windows-System32 project got registered, block-edit-on-
# main couldn't find .git, and relative handover paths broke. Two autonomous
# runs were wasted and had to be restarted by hand.
#
# The fix is to force scheduled claude relaunches back through the tools that
# already do it right:
#   - scripts/handover/arm-resume.sh   (emits `cd /d "$RESUME_CWD" || exit /b 1`,
#                                       pre-trusts the cwd, dedups,
#                                       names tasks HIMMEL-Resume-*, self-cleans)
#   - scripts/luna/pipeline-cadence.sh (same cwd + trust handling for the
#                                       recurring clip-pipeline cadence)
#   - scripts/handover/schedule-resume.sh (prints the command for review)
#
# Detection model (single tool-call command text, case-insensitive):
#   BLOCK when the command BOTH
#     (a) registers a scheduler job — `schtasks /create`,
#         `Register-ScheduledTask`/`Register-ScheduledJob`, a `crontab` write,
#         or `at <time>`, AND
#     (b) launches the claude EXECUTABLE (claude.exe/.cmd/.ps1, a `/claude`
#         or `\claude` binary path, or a bare `claude "<prompt>"` at command
#         position) — but NOT a mere `.claude/` directory reference,
#   UNLESS the command routes through a sanctioned arming script (allow).
#
# Known limitation (consciously accepted — like block-read-secrets, this guard
# targets the accidental shape, not a determined bypass): if the rogue arm is
# SPLIT across two tool calls (write the .bat in call 1, `schtasks /create
# /tr that.bat` in call 2), call 2 carries no `claude` token and is not caught.
# The incident did both in ONE PowerShell call, which IS caught.
#
# Hook input arrives on stdin as JSON. Exit codes:
#   0 — allow (default)
#   2 — block; stderr is shown to Claude and the user
#
# Bypass: set ROGUE_SCHEDULE_OK=1 in the shell that launched Claude Code
# (Claude cannot inject env vars into hooks). Session-sticky; restart to
# re-enable. Or comment the hook in .claude/settings.json.
set -euo pipefail

asked=0
exit_if_switched_off() {
    [ "$asked" = 0 ] || return 0
    asked=1
    if [ -r "${BASH_SOURCE[0]%/*}/../lib/workflow-guards.sh" ]; then
        # shellcheck source=../lib/workflow-guards.sh
        . "${BASH_SOURCE[0]%/*}/../lib/workflow-guards.sh"
        if command -v workflow_guard_enabled >/dev/null 2>&1 && ! workflow_guard_enabled rogue_claude_schedule; then exit 0; fi
    fi
}

if ! [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] || ! command -v jq >/dev/null 2>&1 || ! command -v tr >/dev/null 2>&1; then exit_if_switched_off; fi
if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "block-rogue-claude-schedule.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
if ! command -v jq >/dev/null 2>&1; then
    echo "block-rogue-claude-schedule: jq not on PATH — refusing to evaluate; install jq or comment the hook in .claude/settings.json" >&2
    exit 2
fi

input=""
IFS= read -r -d '' input 2>/dev/null || true
result=$(jq -r '(.tool_name // "") + "\n" + (.tool_input.command // "")' <<<"$input" 2>/dev/null || true)
tool="${result%%$'\n'*}"
tool="${tool%$'\r'}"
cmd="${result#*$'\n'}"

case "$tool" in
    Bash|PowerShell) ;;
    *) exit 0 ;;
esac

[ -z "$cmd" ] && exit 0

cmd_lc=$(printf '%s' "$cmd" | tr '[:upper:]\n\r' '[:lower:]  ')

SANCTIONED_ARM_RE='arm-resume\.sh|pipeline-cadence\.sh|schedule-resume\.sh'
if [[ $cmd_lc =~ $SANCTIONED_ARM_RE ]]; then
    exit 0
fi

is_scheduler_create() {
    local c="$1" re
    if [[ $c == *schtasks* && $c == */create* ]]; then
        return 0
    fi
    re='register-scheduled(task|job)'
    if [[ $c =~ $re ]]; then return 0; fi
    re='(^|[[:space:];|&(])crontab([[:space:]]|$)'
    if [[ $c =~ $re ]]; then return 0; fi
    re='([;&|(]|^)[[:space:]]*at[[:space:]]+(-[a-z]|now|noon|midnight|[0-9])'
    if [[ $c =~ $re ]]; then return 0; fi
    return 1
}

launches_claude() {
    local c="$1" re
    re='claude\.(exe|cmd|ps1)'
    if [[ $c =~ $re ]]; then return 0; fi
    re='[/\]claude([[:space:]"'\''`]|$)'
    if [[ $c =~ $re ]]; then return 0; fi
    re='(^|[[:space:];|&("'\''])claude[[:space:]"'\'']'
    if [[ $c =~ $re ]]; then return 0; fi
    return 1
}

if is_scheduler_create "$cmd_lc" && launches_claude "$cmd_lc"; then
    exit_if_switched_off
    [ "${ROGUE_SCHEDULE_OK:-0}" = "1" ] && exit 0
    {
        echo "⛔ block-rogue-claude-schedule: refusing a raw scheduler-arm of claude."
        echo "    A hand-rolled schtasks/crontab/at job that launches claude fires with"
        echo "    its DEFAULT cwd (C:\\Windows\\System32 on Windows), so the relaunch runs"
        echo "    OUTSIDE the repo — wasting the run and registering a stray System32"
        echo "    project."
        echo ""
        echo "    Use the sanctioned tool, which sets cwd, pre-trusts it, dedups and"
        echo "    self-cleans:"
        echo "        bash scripts/handover/arm-resume.sh --time <HH:MM|smart|auto> \\"
        echo "             --handover <path> [--worktree <type/slug>]"
        echo "    or, for the recurring clip-pipeline cadence:"
        echo "        bash scripts/luna/pipeline-cadence.sh arm"
        echo ""
        echo "    To bypass intentionally, set ROGUE_SCHEDULE_OK=1 in the shell that"
        echo "    launched Claude Code (env vars can't be injected per-call):"
        echo "        ROGUE_SCHEDULE_OK=1 claude"
        echo "    Session-sticky. Restart without it to re-enable the guard."
    } >&2
    exit 2
fi

exit 0
