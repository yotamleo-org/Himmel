#!/usr/bin/env bash
# Regression test: the three ADVISORY SessionStart hooks
# (inject-initiative, inject-where-are-we, inject-doc-freshness) must FIRE under
# Codex.
#
# Background. inject-initiative ships via .claude/settings.json; inject-where-are-we
# + inject-doc-freshness ship via the himmel-ops plugin hooks.json with a wrapper
# `h="$CLAUDE_PROJECT_DIR/scripts/hooks/<h>.sh"; [ -f "$h" ] && exec bash "$h"`.
# Codex injects CLAUDE_PLUGIN_ROOT for plugin hooks but NOT CLAUDE_PROJECT_DIR
# (and nothing for project hooks), so under Codex `$h` resolves empty,
# `[ -f "$h" ]` is false, and the hook SILENTLY NO-OPS — initiative / overnight
# mode, the where-are-we ledger, and the doc-freshness nudge never fire. Fix:
# wire all three into .codex/hooks.json SessionStart via run-hook.sh --sandbox
# (the wrapper derives the repo root from its OWN location, harness-agnostically),
# exactly like check-update-available (the existing advisory SessionStart hook)
# and the security guards.
#
# This suite asserts:
#   1) STATIC WIRING — each of the 3 hooks (+ retained check-update-available) is
#      wired into .codex/hooks.json SessionStart through run-hook.sh; no raw
#      $CLAUDE_PROJECT_DIR/bare-bash path remains; the file parses and carries
#      ONLY a top-level `hooks` key (Codex's deny_unknown_fields strict schema).
#   2) BEHAVIORAL (advisory passthrough, end-to-end) — running the WIRED
#      inject-initiative command through run-hook.sh (bash branch) with the Codex
#      env simulated (CLAUDE_PROJECT_DIR UNSET) emits its <system-reminder> on
#      STDOUT and exits 0 when the gate is ON, and emits nothing (exit 0) when the
#      gate is OFF. inject-initiative is pure local env+prose (no node/network),
#      so this is hermetic and proves a real advisory SessionStart hook fires
#      through the adapter under Codex.
#   3) SMOKE — inject-where-are-we + inject-doc-freshness run through their wired
#      command without crashing the wrapper (rc 0), tolerating empty output (their
#      full inject behavior is covered by their own test-inject-*.sh under Claude).
#
# Hermetic: no network, no .env required (process env wins via load_dotenv's
# non-clobber). bash 3.2-safe.
set -uo pipefail

HOOKS_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$HOOKS_DIR/../.." && pwd)"
HOOKS_JSON="$REPO_ROOT/.codex/hooks.json"

pass=0; fail=0
ok()  { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL %s\n' "$1"; }

if ! command -v jq >/dev/null 2>&1; then
  echo "jq not on PATH — required for this test" >&2; exit 1
fi
[ -f "$HOOKS_JSON" ] || { echo ".codex/hooks.json not found: $HOOKS_JSON" >&2; exit 1; }
HOOKS_FULL="$(node "$REPO_ROOT/scripts/codex/hook-chains.mjs" "$HOOKS_JSON")" || { echo "the checks of .codex/hooks.json cannot be read" >&2; exit 1; }
command -v git >/dev/null 2>&1 || { echo "git not on PATH — required for this test" >&2; exit 1; }
[ "$(git -C "$REPO_ROOT" rev-parse --show-toplevel 2>/dev/null)" -ef "$REPO_ROOT" ] \
  || { echo "precondition: $REPO_ROOT is not the top of a git checkout" >&2; exit 1; }

wired_cmd() {
  jq -r --arg h "$1" \
    '.hooks.SessionStart[]?.hooks[]?.command // empty | select(contains($h))' \
    <<< "$HOOKS_FULL" 2>/dev/null | head -1
}

HOOK_ENV_CLEAN=(-u CLAUDE_PROJECT_DIR)
run_codex_hook() {
  local hook="$1"; shift
  local cmd; cmd="$(wired_cmd "$hook")"
  if [ -z "$cmd" ]; then printf '__NOT_WIRED__'; return; fi
  ( cd "$REPO_ROOT" && printf '{"hook_event_name":"SessionStart"}' \
      | env "${HOOK_ENV_CLEAN[@]}" "$@" env -u BASH_ENV bash -c "$cmd" 2>/dev/null )
}

for h in inject-initiative.sh inject-where-are-we.sh inject-doc-freshness.sh check-update-available.sh; do
  c="$(wired_cmd "$h")"
  if [ -n "$c" ]; then ok "$h wired into .codex/hooks.json SessionStart"; else bad "$h wired into .codex/hooks.json SessionStart"; fi
  case "$c" in *run-hook.sh*) ok "$h routed through run-hook.sh";; *) bad "$h routed through run-hook.sh (got: ${c:-<none>})";; esac
  case "$c" in *--sandbox*) ok "$h uses --sandbox mode";; *) bad "$h uses --sandbox mode (got: ${c:-<none>})";; esac
done

raw="$(jq -r '.hooks.SessionStart[]?.hooks[]?.command // empty | select(contains("CLAUDE_PROJECT_DIR"))' "$HOOKS_JSON" 2>/dev/null)"
if [ -z "$raw" ]; then ok "no raw \$CLAUDE_PROJECT_DIR path in any SessionStart command"; else bad "raw \$CLAUDE_PROJECT_DIR path present: $raw"; fi

if jq -e . "$HOOKS_JSON" >/dev/null 2>&1; then ok ".codex/hooks.json is valid JSON"; else bad ".codex/hooks.json is valid JSON"; fi
if jq -e 'keys == ["hooks"]' "$HOOKS_JSON" >/dev/null 2>&1; then
  ok "strict schema: only top-level 'hooks' key"
else
  bad "strict schema: only top-level 'hooks' key (got: $(jq -rc 'keys' "$HOOKS_JSON" 2>/dev/null))"
fi

on_out="$(run_codex_hook inject-initiative.sh HIMMEL_INITIATIVE=all)"
if printf '%s' "$on_out" | jq -e '.hookSpecificOutput.hookEventName == "SessionStart"' >/dev/null 2>&1; then
  ok "inject-initiative: gate ON → emitted as SessionStart additionalContext JSON"
else
  bad "inject-initiative: gate ON → SessionStart additionalContext JSON (got: ${on_out:-<empty>})"
fi
if printf '%s' "$on_out" | jq -e '.hookSpecificOutput.additionalContext | contains("is active")' >/dev/null 2>&1; then
  ok "inject-initiative: gate ON → additionalContext carries the directive"
else
  bad "inject-initiative: gate ON → additionalContext carries the directive (got: ${on_out:-<empty>})"
fi

off_out="$(run_codex_hook inject-initiative.sh HIMMEL_INITIATIVE=off)"
case "$off_out" in
  *"is active. Active steps:"*) bad "inject-initiative: gate OFF → no directive (got: $off_out)";;
  *) ok "inject-initiative: gate OFF → no directive";;
esac
off_cmd="$(wired_cmd inject-initiative.sh)"
if [ -z "$off_cmd" ]; then off_rc=127; else
( cd "$REPO_ROOT" && printf '{"hook_event_name":"SessionStart"}' | env "${HOOK_ENV_CLEAN[@]}" HIMMEL_INITIATIVE=off env -u BASH_ENV bash -c "$off_cmd" >/dev/null 2>&1 ); off_rc=$?
fi
if [ "$off_rc" -eq 0 ]; then ok "inject-initiative: gate OFF → exit 0 (advisory, never blocks)"; else bad "inject-initiative: gate OFF → exit 0 (got rc=$off_rc)"; fi

for h in inject-where-are-we.sh inject-doc-freshness.sh; do
  h_cmd="$(wired_cmd "$h")"
  if [ -z "$h_cmd" ]; then bad "$h: not wired (cannot run)"; continue; fi
  ( cd "$REPO_ROOT" && printf '{"hook_event_name":"SessionStart"}' | env "${HOOK_ENV_CLEAN[@]}" env -u BASH_ENV bash -c "$h_cmd" >/dev/null 2>&1 ); rc=$?
  if [ "$rc" -eq 0 ]; then ok "$h: runs through run-hook.sh, exit 0 (advisory)"; else bad "$h: runs through run-hook.sh, exit 0 (got rc=$rc)"; fi
done

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
