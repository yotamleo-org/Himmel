#!/usr/bin/env bash
# Usage: profile-e2e.sh [--quiet] [--lanes <codex,antigravity>]
# Platform: POSIX bash 3.2+, jq, node.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$HERE/../.." && pwd -P)"
PLUGIN_PROFILES="${T3_PE_PLUGIN_PROFILES:-$REPO_ROOT/scripts/lanes/plugin-profiles.mjs}"
AGY="${T3_PE_AGY:-$HERE/antigravity-profiles.sh}"
CODEX="${T3_PE_CODEX:-$REPO_ROOT/scripts/codex/codex-profiles.sh}"
MCP_STARTS="${T3_PE_MCP_STARTS:-$HERE/mcp-starts.mjs}"
CODEX_REGISTRY="${T3_PE_CODEX_REGISTRY:-$REPO_ROOT/scripts/codex/codex-profiles.json}"
QUIET=0
LANES=codex,antigravity
while [ "$#" -gt 0 ]; do
    case "$1" in
        --quiet) QUIET=1; shift ;;
        --lanes) [ "$#" -ge 2 ] || { echo "profile-e2e: --lanes needs a list" >&2; exit 2; }; LANES="$2"; shift 2 ;;
        *) echo "usage: profile-e2e.sh [--quiet] [--lanes <codex,antigravity>]" >&2; exit 2 ;;
    esac
done
case ",$LANES," in
    ,,|,codex,|,antigravity,|,codex,antigravity,|,antigravity,codex,) ;;
    *) echo "profile-e2e: --lanes takes codex and antigravity, got: $LANES" >&2; exit 2 ;;
esac
command -v jq >/dev/null 2>&1 || { echo "profile-e2e: jq is required" >&2; exit 2; }
command -v node >/dev/null 2>&1 || { echo "profile-e2e: node is required" >&2; exit 2; }

n_pass=0; n_fail=0
pass() { n_pass=$((n_pass+1)); [ "$QUIET" = 1 ] || echo "PASS $1"; }
fail() { n_fail=$((n_fail+1)); echo "FAIL $1: $2"; }
chosen() { case ",$LANES," in *",$1,"*) return 0 ;; *) return 1 ;; esac; }
first_line() { printf '%s\n' "$1" | grep -v '^$' | tail -n 1; }

out="$(node "$PLUGIN_PROFILES" --validate 2>&1)"; rc=$?
if [ "$rc" = 0 ]; then pass claude_registry; else fail claude_registry "rc=$rc $(first_line "$out")"; fi

out="$(node "$MCP_STARTS" "${T3CODE_HOME:-$HOME/.t3}/userdata/settings.json" 2>&1)"; rc=$?
[ "$rc" = 0 ] || fail claude_servers "rc=$rc $(first_line "$out")"
while read -r state server why; do
    case "$state" in
        ok) pass "claude_server_$server" ;;
        no) fail "claude_server_$server" "$why" ;;
    esac
done <<< "$out"

names=""; rc=0
if chosen antigravity; then names="$(bash "$AGY" --list 2>&1)"; rc=$?; fi
if [ "$rc" != 0 ]; then fail antigravity_list "rc=$rc $(first_line "$names")"; names=""; fi
for p in $names; do
    out="$(bash "$AGY" --resolve --profile "$p" 2>&1 >/dev/null)"; rc=$?
    if [ "$rc" = 0 ]; then pass "antigravity_$p"; else fail "antigravity_$p" "rc=$rc $(first_line "$out")"; fi
done

names=""; rc=0
if chosen codex; then names="$(bash "$CODEX" --list 2>&1)"; rc=$?; fi
if [ "$rc" != 0 ]; then fail codex_list "rc=$rc $(first_line "$names")"; names=""; fi
for p in $names; do
    out="$(bash "$CODEX" --dry-run --profile "$p" 2>&1 >/dev/null)"; rc=$?
    if [ "$rc" = 0 ]; then pass "codex_$p"; else fail "codex_$p" "rc=$rc $(first_line "$out")"; continue; fi
    missing=""
    for c in $(jq -r --arg p "$p" '(.profiles[$p].mcpServers // {}) | .[] | .command // empty' "$CODEX_REGISTRY" 2>/dev/null | sort -u); do
        command -v "$c" >/dev/null 2>&1 || missing="$missing $c"
    done
    if [ -z "$missing" ]; then pass "codex_${p}_mcp"; else fail "codex_${p}_mcp" "MCP command not on PATH:$missing"; fi
done

echo "profile-e2e: $n_pass passed, $n_fail failed"
[ "$n_fail" = 0 ]
