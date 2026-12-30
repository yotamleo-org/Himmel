#!/usr/bin/env bash
# evidence: the PreToolUse guard refuses os.walk, find without -maxdepth and grep -r over the himmel_tmp root with the probe-first steer, and passes ls, ls -la, find -maxdepth 1 and a one-ticket-directory read
# not-shown: a live Claude Code session dispatching the wired chain, and a real multi-gigabyte himmel_tmp tree; the guard reads command text only, so no directory is walked
# mutate: scripts/hooks/block-unbounded-tmp-walk.sh::echo "  grep -rn PATTERN ~/himmel_tmp/<TICKET>/                (aim at one subdirectory or file)"::+2
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

hook="$PWD/scripts/hooks/block-unbounded-tmp-walk.sh"
[ -f "$hook" ] || fail "scripts/hooks/block-unbounded-tmp-walk.sh is absent"
command -v jq >/dev/null 2>&1 || fail "jq is missing"

payload() { jq -nc --arg c "$1" '{hook_event_name: "PreToolUse", tool_name: "Bash", tool_input: {command: $c}}'; }

denied() {
    local out rc=0
    out=$(payload "$2" | bash "$hook" 2>&1) || rc=$?
    [ "$rc" = 2 ] || fail "$1 was not refused (exit $rc)"
    case $out in *"ls ~/himmel_tmp | wc -l"*"find ~/himmel_tmp -maxdepth 1"*) ;; *) fail "$1 was refused without the probe-first steer" ;; esac
}

allowed() {
    local out rc=0
    out=$(payload "$2" | bash "$hook" 2>&1) || rc=$?
    [ "$rc" = 0 ] || fail "$1 was refused (exit $rc): $out"
}

denied "python os.walk of the root" "python3 -c \"import os; list(os.walk(os.path.expanduser('~/himmel_tmp')))\""
denied "find of the root" "find ~/himmel_tmp -name '*.log'"
denied "grep -r of the root" "grep -r TODO ~/himmel_tmp"

allowed "ls of the root" "ls ~/himmel_tmp"
allowed "find -maxdepth 1" "find ~/himmel_tmp -maxdepth 1"
allowed "ls -la of the root" "ls -la ~/himmel_tmp"
allowed "grep -r in one ticket directory" "grep -rn TODO ~/himmel_tmp/ticket-a/"

echo "EVIDENCE-CLAIM holds"
