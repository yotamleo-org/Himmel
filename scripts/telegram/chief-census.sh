#!/usr/bin/env bash
# chief-census.sh - one TSV line per live claude session, for chief-heartbeat-watch.ts.
# PLATFORM GUARD: Linux-only.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
# shellcheck source=../lanes/lib/claude-sessions.sh
. "$REPO/scripts/lanes/lib/claude-sessions.sh"
claude_sessions --registry
exit $?
