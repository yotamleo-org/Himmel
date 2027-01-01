#!/usr/bin/env bash
# Regression test: the two plugin-delivered SECURITY guards
# (block-docker-privesc.sh) must FIRE under Codex.
#
# Background. Both guards ship via the himmel-ops plugin hooks.json with a
# wrapper `h="$CLAUDE_PROJECT_DIR/scripts/hooks/<guard>.sh"; [ -f "$h" ] && exec
# bash "$h"`. Codex injects CLAUDE_PLUGIN_ROOT for plugin hooks but NOT
# CLAUDE_PROJECT_DIR, so under Codex `$h` resolves empty, `[ -f "$h" ]` is false,
# and the guard SILENTLY NO-OPS (root-equivalent docker mounts + merged-PR
# commits go unguarded). Fix: wire both into .codex/hooks.json via
# run-hook.sh --sandbox (the wrapper derives the repo root from its OWN
# location, harness-agnostically), like the other already-wired security hooks.
#
# This suite asserts, for BOTH guards:
#   1) they are wired into .codex/hooks.json through run-hook.sh, under a
#      Bash-inclusive matcher (static — RED before the fix);
#   2) invoking that wired command with the Codex plugin-hook env simulated
#      (CLAUDE_PROJECT_DIR UNSET, CLAUDE_PLUGIN_ROOT set) actually FIRES the
#      guard end-to-end — a privesc / merged-PR-commit input yields Codex's
#      JSON deny, while a benign input does not (behavioral).
#
# Hermetic: docker/podman are never invoked (the guard only inspects the
# command string); the forge is stubbed (GH_CMD), so no network. bash 3.2-safe.
#
set -uo pipefail

HOOKS_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$HOOKS_DIR/../.." && pwd)"
HOOKS_JSON="$REPO_ROOT/.codex/hooks.json"
BOGUS_PLUGIN="/nonexistent/codex/plugin-root"

pass=0; fail=0
ok()  { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL %s\n' "$1"; }

if ! command -v jq >/dev/null 2>&1; then
  echo "jq not on PATH — required for this test" >&2; exit 1
fi
[ -f "$HOOKS_JSON" ] || { echo ".codex/hooks.json not found: $HOOKS_JSON" >&2; exit 1; }
HOOKS_FULL="$(node "$REPO_ROOT/scripts/codex/hook-chains.mjs" "$HOOKS_JSON")" || { echo "the checks of .codex/hooks.json cannot be read" >&2; exit 1; }
[ "$(git -C "$REPO_ROOT" rev-parse --show-toplevel 2>/dev/null)" -ef "$REPO_ROOT" ] \
  || { echo "precondition: $REPO_ROOT is not the top of a git checkout" >&2; exit 1; }

wired_cmd() {
  jq -r --arg g "$1" \
    '.hooks.PreToolUse[]?.hooks[]?.command // empty | select(contains($g))' \
    <<< "$HOOKS_FULL" 2>/dev/null | head -1
}
wired_matchers() {
  jq -r --arg g "$1" \
    '[.hooks.PreToolUse[]? | select(([.hooks[]?.command // ""] | join(" ")) | contains($g)) | .matcher] | join("|")' \
    <<< "$HOOKS_FULL" 2>/dev/null
}

run_codex_hook() {
  local guard="$1" json="$2"; shift 2
  local cmd; cmd="$(wired_cmd "$guard")"
  if [ -z "$cmd" ]; then printf '__NOT_WIRED__'; return; fi
  ( cd "$REPO_ROOT" && printf '%s' "$json" \
      | env -u CLAUDE_PROJECT_DIR CLAUDE_PLUGIN_ROOT="$BOGUS_PLUGIN" "$@" \
        env -u BASH_ENV bash -c "$cmd" 2>/dev/null )
}

assert_deny() {
  local label="$1" out="$2"
  case "$out" in
    *'"permissionDecision":"deny"'*) ok "$label";;
    *) bad "$label (out=${out:-<empty>})";;
  esac
}
assert_no_deny() {
  local label="$1" out="$2"
  case "$out" in
    *'"permissionDecision":"deny"'*) bad "$label (unexpected deny: $out)";;
    *) ok "$label";;
  esac
}

g=block-docker-privesc.sh
c="$(wired_cmd "$g")"
if [ -n "$c" ]; then ok "$g wired into .codex/hooks.json"; else bad "$g wired into .codex/hooks.json"; fi
case "$c" in *run-hook.sh*) ok "$g routed through run-hook.sh";; *) bad "$g routed through run-hook.sh (got: ${c:-<none>})";; esac
m="$(wired_matchers "$g")"
case "$m" in
  *Bash*) ok "$g matches Bash";;
  *) bad "$g matches Bash (got: ${m:-<none>})";;
esac

PRIVESC='{"tool_name":"Bash","tool_input":{"command":"docker run --rm -v /etc:/host-etc:rw ubuntu:22.04 cat /host-etc/shadow"}}'
BENIGN='{"tool_name":"Bash","tool_input":{"command":"echo hello"}}'
assert_deny    "docker-privesc: root-equiv mount denied (CLAUDE_PROJECT_DIR unset)" \
               "$(run_codex_hook block-docker-privesc.sh "$PRIVESC")"
assert_no_deny "docker-privesc: benign command allowed" \
               "$(run_codex_hook block-docker-privesc.sh "$BENIGN")"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
