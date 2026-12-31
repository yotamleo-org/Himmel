#!/usr/bin/env bash
# scripts/t3/relay-launch.sh - print the launch block for ONE on-demand slim T3 relay, refusing a second live relay.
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
usage() {
    cat <<'EOF'
relay-launch.sh — print the launch block for ONE on-demand slim T3 relay,
refusing a second live relay with the same --title (other titles are not
checked).

Read-only with respect to T3: its only T3 call is `thread list`; it never
starts, sends to, or settles a thread.

Usage:
  relay-launch.sh [--brief <file>] [--title <title>]

Options:
  --brief <file>   brief file verbatim as first message (default: the single
                   specs/status/t3-relay-brief.md under handover_root)
  --title <title>  exact relay thread title (default: "T3 relay (slim)")
  -h, --help       show this help and exit 0

Output:
  Prints `provider: claudeAgent_t3-relay`, `model:`, `title:`, `project:`,
  `brief:`, `--- first message ---`, and the brief verbatim.

Environment:
  T3_SEND_BIN      t3 CLI binary (default: $HOME/.t3/bin/t3)
  T3_SEND_PROJECT  project root (default: this repo's root)
  T3_RELAY_MODEL   model override (default: routed via scripts/lanes/route.mjs rule W9)

Exit codes:
  0  launch block printed
  2  usage error, missing jq/node/router, or unreadable/missing/ambiguous brief
  3  a relay with the same exact title is already live (unsettled; nothing printed)
  4  `thread list` failed, returned non-array JSON, or could not be read
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        -h|--help) usage; exit 0 ;;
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
    ASK="$(node "$HERE/../lanes/route.mjs" ask --kind relay --record)" || die 2 "the model router refused the relay ask (rule W9): $ASK"
    MODEL="$(printf '%s' "$ASK" | jq -r '.model // empty' 2>/dev/null)"
    [ -n "$MODEL" ] || die 2 "the model router returned no model for the relay (rule W9)"
fi

printf 'provider: %s\nmodel: %s\ntitle: %s\nproject: %s\nbrief: %s\n--- first message ---\n' "$PROVIDER" "$MODEL" "$TITLE" "$PROJECT" "$BRIEF"
cat "$BRIEF"
