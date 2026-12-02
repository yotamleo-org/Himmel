#!/usr/bin/env bash
# scripts/t3/relay-launch.sh - print the launch block for ONE on-demand slim T3 relay, refusing a second live relay.
#
# Usage: relay-launch.sh [--brief <file>] [--title <title>]
# The chief sends the block through the guarded mcp__t3-code__ launch tool; this script never starts, sends to or
# settles a thread: its only T3 call is the read-only `thread list`.
# The block is `provider:`, `model:`, `title:`, `project:` and `brief:` lines, then `--- first message ---` and the
# brief verbatim (the thread's first message). The provider is claudeAgent_t3-relay, the instance
# provider-instances.sh generates from the `t3-relay` registry profile (docs/internals/t3-relay.md).
# Brief default: the one specs/status/t3-relay-brief.md under <handover root>/<user>/<project>/ (handover_root, so an unset
# HANDOVER_DIR resolves as everywhere else; none or several: pass --brief).
# Live relay: a thread with the relay's exact title that is not settled.
# rc 0 block printed; rc 2 usage or unreadable brief; rc 3 a relay is already live (its id is printed, no block);
# rc 4 `thread list` failed, printed no JSON array, or could not be read, so "no live relay" is unproven and nothing is printed.
# Env seams: T3_SEND_BIN (default $HOME/.t3/bin/t3), T3_SEND_PROJECT (default: this repo's root),
# T3_RELAY_MODEL (default: the model of router rule W9, `route.mjs ask --kind relay --record`, one ledger row for the cost page: Haiku at low; the profile denies Agent
# and Task, so the relay has no spawn tool).
# Platform: POSIX bash 3.2+, jq, node.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
BIN="${T3_SEND_BIN:-$HOME/.t3/bin/t3}"
PROJECT="${T3_SEND_PROJECT:-$(cd "$HERE/../.." && pwd -P)}"
MODEL="${T3_RELAY_MODEL:-}"
PROVIDER="claudeAgent_t3-relay"
TITLE="T3 relay (slim)"
BRIEF=""
die() { echo "relay-launch: $2" >&2; exit "$1"; }

while [ $# -gt 0 ]; do
    case "$1" in
        --brief) [ $# -ge 2 ] || die 2 "--brief needs a path"; BRIEF="$2"; shift 2 ;;
        --title) [ $# -ge 2 ] || die 2 "--title needs a value"; TITLE="$2"; shift 2 ;;
        *) die 2 "usage: relay-launch.sh [--brief <file>] [--title <title>] (got '$1')" ;;
    esac
done
[ -n "$TITLE" ] || die 2 "empty title"
command -v jq >/dev/null 2>&1 || die 2 "jq is required"

if [ -z "$BRIEF" ]; then
    # shellcheck source=../lib/handover-path.sh
    . "$HERE/../lib/handover-path.sh" || die 2 "cannot load scripts/lib/handover-path.sh"
    HROOT="$(handover_root)" || die 2 "no handover root; pass --brief <file>"
    n=0
    for f in "$HROOT"/*/*/specs/status/t3-relay-brief.md; do
        [ -f "$f" ] || continue
        n=$((n + 1)); BRIEF="$f"
    done
    [ "$n" -eq 1 ] || die 2 "found $n specs/status/t3-relay-brief.md under HANDOVER_DIR; pass --brief <file>"
fi
{ [ -f "$BRIEF" ] && [ -r "$BRIEF" ]; } || die 2 "brief not readable: $BRIEF"

LIST="$("$BIN" thread list --json --project "$PROJECT" 2>&1)" || die 4 "thread list failed, cannot prove no relay is live: $LIST"
printf '%s' "$LIST" | jq -e 'type == "array"' >/dev/null 2>&1 || die 4 "thread list did not print a JSON array"
LIVE="$(printf '%s' "$LIST" | jq -r --arg t "$TITLE" '.[] | select(((.title // "") | gsub("^\\s+|\\s+$"; "")) == $t and (.settled // false) != true) | "\(.threadId) [\(.status // "?")]"')" \
    || die 4 "could not read the thread list"
if [ -n "$LIVE" ]; then
    echo "relay-launch: a relay is already live, refusing a second:" >&2
    printf '  %s\n' "$LIVE" >&2
    exit 3
fi

if [ -z "$MODEL" ]; then
    command -v node >/dev/null 2>&1 || die 2 "node is required for the model router (or set T3_RELAY_MODEL)"
    ASK="$(node "$HERE/../lanes/route.mjs" ask --kind relay --record 2>&1)" || die 2 "the model router refused the relay ask (rule W9): $ASK"
    MODEL="$(printf '%s' "$ASK" | jq -r '.model // empty' 2>/dev/null)"
    [ -n "$MODEL" ] || die 2 "the model router returned no model for the relay (rule W9)"
fi

printf 'provider: %s\nmodel: %s\ntitle: %s\nproject: %s\nbrief: %s\n--- first message ---\n' "$PROVIDER" "$MODEL" "$TITLE" "$PROJECT" "$BRIEF"
cat "$BRIEF"
