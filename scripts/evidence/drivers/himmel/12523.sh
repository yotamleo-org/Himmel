#!/usr/bin/env bash
# evidence: the claudex lane is gone: scripts/claude-codex is absent and a claudex lane request is refused, while the native lane still resolves
# not-shown: the headed worker launcher, the T3 route guard and the docs sweep
# billed-exempt: sources claude-lane.sh only to resolve a lane name; it never runs claude
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
lib="scripts/lib/claude-lane.sh"
[ -f "$lib" ] || fail "claude-lane.sh missing from the checkout"
# shellcheck source=/dev/null
. "$lib" || fail "claude-lane.sh does not load"

echo "control: the native lane"
HIMMEL_CLAUDE_LANE=native claude_lane_resolve "$PWD"
rc=$?
echo "native exit code: $rc, command: ${CLAUDE_LANE_CMD[*]:-}"
[ "$rc" -eq 0 ] || fail "the native lane did not resolve (exit $rc)"
[ "${CLAUDE_LANE_CMD[0]:-}" = claude ] || fail "the native lane does not resolve to claude"

echo "the claudex launcher file"
if [ -e scripts/claude-codex ]; then fail "scripts/claude-codex is still present"; fi
echo "scripts/claude-codex: absent"

echo "a claudex lane request"
HIMMEL_CLAUDE_LANE=claudex claude_lane_resolve "$PWD" 2>&1
rc=$?
echo "claudex exit code: $rc"
[ "$rc" -eq 2 ] || fail "a claudex lane request was not refused (exit $rc)"
echo "EVIDENCE-CLAIM holds"
exit 0
