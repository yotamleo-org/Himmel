#!/usr/bin/env bash
# evidence: A message with mode "steer" starts no t3 command, a wait on an Agent id is still refused, and the check is wired for the wait alone.
# verify: fix
# not-shown: What T3 Code does with a steer on a thread that is not running (https://github.com/pingdotgg/t3code/pull/64639).
# mutate: marketplace/plugins/himmel-ops/hooks/hooks.json::"matcher": "mcp__t3-code__t3_background_wait",
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

hook="${EVIDENCE_REPO:-.}/marketplace/plugins/himmel-ops/hooks/steer-t3-tool-calls.sh"
[ -f "$hook" ] || { echo "setup: the hook is missing" >&2; exit 2; }
w="$(mktemp -d "${HOME:?}/ev-14183.XXXXXX")" || exit 2 # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
export STARTS="$w/starts"
# shellcheck disable=SC2016
printf '%s\n' '#!/bin/sh' 'echo start >>"$STARTS"' 'echo "[]"' >"$w/t3"
chmod +x "$w/t3"

echo '{"tool_name":"mcp__t3-code__t3_thread_send","cwd":"/","tool_input":{"threadId":"t-1","message":"hi","mode":"steer"}}' \
    | env T3_STEER_BIN="$w/t3" T3_STEER_PROJECT="$w" bash "$hook" 2>/dev/null
rc=$?
starts=0
[ ! -f "$STARTS" ] || starts=$(grep -c . "$STARTS")
echo "steer: exit $rc, t3 started $starts times"
[ "$rc $starts" = "0 0" ] || fail "a steer started the t3 command"

echo '{"tool_name":"mcp__t3-code__t3_background_wait","tool_input":{"taskIds":["a839ea3b49cc59393"]}}' | bash "$hook" 2>/dev/null
rc=$?
echo "wait on an Agent id: exit $rc"
[ "$rc" = 2 ] || fail "a wait on an Agent id passed"
wired=$(jq -r '.hooks.PreToolUse[] | select(any(.hooks[]; .command | contains("steer-t3-tool-calls.sh"))) | .matcher' "${hook%/*}/hooks.json")
[ "$wired" = mcp__t3-code__t3_background_wait ] || fail "the check is not wired for the wait alone"
echo "wired for: the wait alone"
echo 'EVIDENCE-CLAIM holds'
