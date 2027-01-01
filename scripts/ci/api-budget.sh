#!/usr/bin/env bash
# api-budget.sh — one read-only line for a console
set -uo pipefail

out=$(gh api rate_limit --jq '.resources | "\(.core.remaining) \(.core.reset) \(.graphql.remaining) \(.core.limit) \(.graphql.limit)"' 2>/dev/null) || out=""
# shellcheck disable=SC2086
set -- $out
case "${1:-}${2:-}${3:-}" in ''|*[!0-9]*) echo "gh-api: unavailable"; exit 1 ;; esac
rem="$1"; reset="$2"; gql="$3"; lim="${4:-5000}"; glim="${5:-5000}"
case "$lim" in ''|*[!0-9]*) lim=5000 ;; esac
case "$glim" in ''|*[!0-9]*) glim=5000 ;; esac
human=$(date -u -d "@$reset" +%H:%MZ 2>/dev/null || date -u -r "$reset" +%H:%MZ 2>/dev/null || echo "epoch$reset")
echo "gh-api: remaining=$rem/$lim reset=$human graphql=$gql/$glim"
