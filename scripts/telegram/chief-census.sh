#!/usr/bin/env bash
# scripts/telegram/chief-census.sh - TSV bridge for chief-heartbeat-watch.ts's censusSessionAlive(): pid<TAB>name<TAB>model<TAB>autocompact per live claude session, via claude_sessions() (scripts/lanes/lib/claude-sessions.sh).
# Exit is claude_sessions()'s own (0 clean, 3 degraded scan, >1 pgrep failure); callers treat a broken census as "no match", never a false "alive". Test seams CLAUDE_SESSIONS_PROC / _PGREP are inherited.
# PLATFORM GUARD: Linux-only (/proc dependency); bash 3.2-safe.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
# shellcheck source=../lanes/lib/claude-sessions.sh
. "$REPO/scripts/lanes/lib/claude-sessions.sh"
claude_sessions
exit $?
