#!/usr/bin/env bash
# scripts/handover/chief-kit/chain-plan.sh: the merge planner.
# Platform guard: bash, jq, awk.
# Exit: 0 plan, 1 a cycle or a --go-check refusal, 2 usage or an unreadable graph.
set -uo pipefail

case "${1:-}" in
    -h|--help)
        cat <<'HELP'
chain-plan.sh - the merge order of the open pull requests in a chain graph.

usage: chain-plan.sh --graph <file> [--ready <pr,pr>]       ORDER, HOLD and MERGE-FORWARD lines
       chain-plan.sh --evidence --graph <file>              the plan with its evidence
       chain-plan.sh --go-check <pr> --graph <file>         may this pull request merge now?

exit: 0 the plan, or the go-check passes; 1 a cycle, or the go-check refuses;
      2 usage or an unreadable graph (this help too, so it never reads as a pass)
HELP
        exit 2 ;;
esac
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
for a in "$@"; do case "$a" in --evidence|--go-check) exec bash "$SCRIPT_DIR/chain-plan-core.sh" "$@" ;; esac; done
exec bash "$SCRIPT_DIR/chain-plan-core.sh" --flag-state on "$@"
