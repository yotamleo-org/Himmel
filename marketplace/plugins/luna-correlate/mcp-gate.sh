#!/usr/bin/env bash
# mcp-gate.sh — opt-in launch gate for an OPTIONAL plugin MCP server, so a session
# that never uses the server does not hold its process.
set -u

gate_vars="${1:-}"; shift || true

opted=0
# shellcheck disable=SC2086  # deliberate word-split: gate_vars is a space list of NAMES
for _v in $gate_vars; do
    _val="${!_v:-}"
    if [ -n "$_val" ] && [ "$_val" != "0" ]; then opted=1; break; fi
done

if [ "$opted" != 1 ]; then
    exit 0
fi

exec "$@"
