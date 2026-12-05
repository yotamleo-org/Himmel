#!/usr/bin/env bash
# Print what one run's session actually loaded, from its init event.
# usage: init_report.sh <run dir>
jq -r 'select(.type == "system" and .subtype == "init")
  | "model=\(.model) perm=\(.permissionMode) mcp=\(.mcp_servers | length)",
    "plugins=\([.plugins[]?.name] | join(","))",
    "agents=\(.agents | join(","))",
    "skills(\(.skills | length))=\(.skills | join(","))",
    "slash_commands=\(.slash_commands | length)"' "$1/transcript.jsonl"
cat "$1/isolation.txt" 2>/dev/null
jq -r 'select(.type == "result") | .result' "$1/transcript.jsonl" | cut -c1-700
