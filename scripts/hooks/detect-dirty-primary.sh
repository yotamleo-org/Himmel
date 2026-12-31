#!/usr/bin/env bash
# PostToolUse (Bash matcher) hook. Companion to
# record-primary-baseline.sh: reports, promptly, when the PRIMARY checkout's
# tracked working tree goes dirty in a way block-edit-on-main.sh never sees —
# a Bash-mediated write (`cat >`, `sed -i`, a python heredoc) bypasses the
# Edit/Write/MultiEdit/NotebookEdit matcher that hook is wired on. The
# motivating incident: a dispatched subagent wrote four files into the
# primary checkout via Bash while it was on main, and nothing noticed for 18
# minutes. This hook is the DETECTION half; a sibling script,
# block-write-into-main-checkout.sh, is the PREVENTION half (a destination-
# write fence).
#
# Platform guard: any POSIX bash 3.2+, same as record-primary-baseline.sh:
# nothing here touches a platform-specific API.
#
# DELIBERATELY UNGATED by any worker marker. An earlier draft gated this on
# HIMMEL_WORKER=1; that was withdrawn. HIMMEL_WORKER is exported only by the
# telegram lanes (scripts/telegram/glm-env.ts, scripts/telegram/
# spawn-claudex.ts); scripts/lib/claude-headless.sh never sets it, and an
# Agent-tool subagent inherits the parent's environment. The incident worker
# carried NO marker, so a marker-gated detector would never have fired on the
# very shape it exists to catch.
#
# Cost: `git --no-optional-locks -C <primary> status --porcelain -uno`
# measures single-digit milliseconds on a normal checkout — affordable on
# every Bash PostToolUse. Note the spelling: --no-optional-locks is a GLOBAL
# git option and goes BEFORE the subcommand.
#
# A failed status invocation is never interpreted: no output is not "clean".
# On failure this hook produces no verdict, logs the failure ONCE per session
# (a marker file beside the baseline — never on every call), and exits 0.
#
# Baseline-aware: a file already dirty when the session started is never
# reported. Only lines PRESENT in the current porcelain output and ABSENT
# from the recorded baseline are reported, so a status-code change on an
# already-dirty file (" M" -> "MM") still counts as new — it is a different
# line. On a report, the baseline is rewritten to the CURRENT output, so the
# same new path is reported once, not on every subsequent Bash call for the
# rest of the session; a later, different change is still new relative to
# the rewritten baseline and is still caught.
#
# Exit: 0 nothing to report (including every fail-open path); 2 something
# new is dirty in the primary — message on stderr. This is the PostToolUse
# advisory convention in this repo: the tool already ran, so exit 2 informs
# the model rather than blocking anything — see
# scripts/hooks/check-hook-file-parse.sh.
[ -n "${LC_ALL:-}${LANG:-}" ] || export LANG=C
set -uo pipefail

CLAUDE_PROJECT_DIR="${CLAUDE_PROJECT_DIR:-}"
[ -n "$CLAUDE_PROJECT_DIR" ] || exit 0
if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "detect-dirty-primary.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
command -v jq >/dev/null 2>&1 || exit 0
command -v git >/dev/null 2>&1 || exit 0

payload="$(cat)"

tool="$(printf '%s' "$payload" | jq -r '.tool_name // empty' 2>/dev/null)"
case "$tool" in
    Bash) ;;
    *) exit 0 ;;
esac

session_id="$(printf '%s' "$payload" | jq -r '.session_id // empty' 2>/dev/null)"
[ -n "$session_id" ] || exit 0
case "$session_id" in
    *[!A-Za-z0-9_-]*) exit 0 ;;
esac

out_dir="${HIMMEL_PRIMARY_BASELINE_DIR:-$HOME/.claude/himmel/primary-baseline}"
baseline_file="$out_dir/$session_id.primary-baseline"
[ -f "$baseline_file" ] || exit 0

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../guardrails/lib.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../guardrails/lib.sh" 2>/dev/null || exit 0
# shellcheck source=../lib/prim.sh
# shellcheck disable=SC1091
{ [ -r "$SCRIPT_DIR/../lib/prim.sh" ] && . "$SCRIPT_DIR/../lib/prim.sh"; } 2>/dev/null || exit 0

primary="$(primary_checkout_root "$CLAUDE_PROJECT_DIR" 2>/dev/null)" || exit 0
[ -n "$primary" ] || exit 0

current_out="$(git --no-optional-locks -C "$primary" status --porcelain -uno 2>/dev/null)"
rc=$?
if [ "$rc" -ne 0 ]; then
    mkdir -p "$out_dir" 2>/dev/null || true
    fail_marker="$out_dir/$session_id.status-failed"
    if [ ! -f "$fail_marker" ]; then
        : > "$fail_marker" 2>/dev/null || true
    fi
    exit 0
fi

baseline_out="$(cat "$baseline_file" 2>/dev/null)"

new_lines="$(env LC_ALL=C comm -13 \
    <(printf '%s\n' "$baseline_out" | env LC_ALL=C sort) \
    <(printf '%s\n' "$current_out" | env LC_ALL=C sort) \
    2>/dev/null | sed '/^$/d')"

if [ "$current_out" != "$baseline_out" ]; then
    printf '%s' "$current_out" | atomic_write "$baseline_file" 2>/dev/null || true
fi

[ -n "$new_lines" ] || exit 0

{
    printf 'detect-dirty-primary: the PRIMARY checkout at %s went dirty during\n' "$primary"
    printf 'this session in a way block-edit-on-main.sh never saw — a Bash-mediated\n'
    printf 'write (cat >, sed -i, a python heredoc) bypasses the Edit/Write/MultiEdit/\n'
    printf 'NotebookEdit matcher that hook is wired on.\n\n'
    printf 'New dirty path(s) since the session baseline:\n'
    printf '%s\n' "$new_lines" | while IFS= read -r line; do
        [ -n "$line" ] || continue
        printf '  %s\n' "$line"
    done
    printf '\nThe write belonged in a worktree, not the primary checkout. Check whether\n'
    printf 'a dispatched worker/subagent was handed an absolute PRIMARY-checkout path\n'
    printf 'instead of its own worktree path.\n'
} >&2
exit 2
