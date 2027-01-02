#!/usr/bin/env bash
# chief-census.sh - one TSV line per live claude session, for chief-heartbeat-watch.ts.
# PLATFORM GUARD: Linux-only.
set -u
if ! { [ -r "${BASH_SOURCE[0]%/*}/../hooks/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/../hooks/lib/hook-jq.sh"; } 2>/dev/null; then echo "chief-census: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
# shellcheck source=../lanes/lib/claude-sessions.sh
. "$REPO/scripts/lanes/lib/claude-sessions.sh"
claude_sessions --registry
exit $?
