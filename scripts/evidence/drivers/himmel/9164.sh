#!/usr/bin/env bash
# evidence: A message to somebody whose name only ends in the letters of "chief" is no report, so the idle worker gets its reminder; a message to the chief still counts.
# verify: fix
# not-shown: A live Claude Code session (https://code.claude.com/docs/en/hooks), and the rows for a command that only names the append script and for two reports in one command; the test file holds them.
# mutate: scripts/hooks/guard-worker-cache-ttl.sh::elif .name == "SendMessage" and
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

hook="${EVIDENCE_REPO:-.}/scripts/hooks/guard-worker-cache-ttl.sh"
[ -f "$hook" ] || { echo "setup: the hook is missing" >&2; exit 2; }
w="$(mktemp -d "${HOME:?}/ev-9164.XXXXXX")" || exit 2 # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
export HANDOVER_DIR="$w/h" XDG_RUNTIME_DIR="$w/run"
doc="$w/h/worker.md"
lock="$w/h/.locks/queue/w.lock"
held="$w/run/himmel-queue-lock"
mkdir -p "$lock" "$held"
echo worker >"$doc"
jq -n --arg d "$doc" '{handover: $d}' >"$lock/owner.json"
digest="$(printf '%s' "s-1|$doc" | { sha256sum 2>/dev/null || shasum -a 256; } | cut -d' ' -f1)"
echo held >"$held/$digest.1"

stop_after_message_to() {
    jq -nc --arg to "$1" '{type: "assistant", message: {content: [{type: "tool_use", id: "m1", name: "SendMessage", input: {to: $to, message: "FINDING one"}}]}},
        {type: "user", message: {content: [{type: "tool_result", tool_use_id: "m1", content: "Message sent"}]}}' >"$w/session.jsonl"
    jq -n --arg t "$w/session.jsonl" '{session_id: "s-1", stop_hook_active: false, hook_event_name: "Stop", transcript_path: $t}' \
        | env HIMMEL_CONSOLE_LEG=1 bash "$hook" | jq -r '.decision // "none"' | grep . || echo allowed
}

chief="$(stop_after_message_to roadmap-chief)"
other="$(stop_after_message_to mischief)"
echo "after a message to the chief: $chief"
echo "after a message to mischief: $other"
[ "$chief" = allowed ] || fail "a report to the chief no longer counts"
[ "$other" = block ] || fail "a message to somebody else counts as a report"
echo 'EVIDENCE-CLAIM holds'
