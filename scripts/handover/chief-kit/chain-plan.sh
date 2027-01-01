#!/usr/bin/env bash
# scripts/handover/chief-kit/chain-plan.sh: the merge planner.
# Platform guard: bash, jq, awk.
# Exit: 0 plan, 1 a cycle or a --go-check refusal, 2 usage or an unreadable graph.
set -uo pipefail

case "${1:-}" in
    -h|--help)
        cat <<'HELP'
chain-plan.sh - the merge order of the open pull requests in a chain graph.

usage: chain-plan.sh --graph <file> [--ready <pr,pr>]              the plan
       chain-plan.sh --evidence --graph <file> [--ready <pr,pr>]   only its MERGE-FORWARD lines
       chain-plan.sh --go-check <pr> --graph <file>                may this pull request merge now?

<file> is the output of chain-graph.py --open --json. --ready names the pull requests that are green.
  ORDER <pr> <pr> ...               every pull request, in merge order
  HOLD <pr> for <pr>                wait for that one
  MERGE-FORWARD <pr> after <pr>     then merge main into it once and run its suites again
The go-check refuses a graph older than 30 minutes, and anything it cannot read.

exit: 0 the plan, or the go-check passes; 1 a cycle, or the go-check refuses;
      2 usage or an unreadable graph (this help too, so it never reads as a pass)
HELP
        exit 2 ;;
esac
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
for a in "$@"; do case "$a" in --evidence|--go-check) exec bash "$SCRIPT_DIR/chain-plan-core.sh" "$@" ;; esac; done
exec bash "$SCRIPT_DIR/chain-plan-core.sh" --flag-state on "$@"
