#!/usr/bin/env bash
# inject-minerva-critic.sh — PreToolUse(Skill) hook.

set -uo pipefail
trap 'exit 0' ERR

[ "${MINERVA_HOOK_DISABLE:-0}" = "1" ] && exit 0

[ -t 0 ] && exit 0
payload=$(cat 2>/dev/null || true)
[ -z "$payload" ] && exit 0

skill=$(printf '%s' "$payload" | sed -n 's/.*"skill"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')

inject() {
  printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","additionalContext":"%s"}}\n' "$1"
}

case "$skill" in
  *:grilling|grilling)
    inject "minerva: grilling is minerva Stage 1a, not a separate skill: run its rounds under the Stage 1a rules of himmel-ops:minerva, then CONTINUE that pipeline (brainstorm, spec-critic, plan, plan-critic) instead of stopping at a shared understanding."
    ;;
  *brainstorming*)
    inject "minerva: a STANDALONE brainstorm (not driven by minerva) sized a small change, or outside a himmel-managed repo, finishes without minerva. A minerva-driven brainstorm always continues to Stage 2. For a project in a himmel-managed repo: after this brainstorming writes the spec, do NOT auto-handoff to writing-plans — run the minerva SPEC-CRITIC loop first (himmel-ops:minerva, Stage 2 charter), then proceed."
    ;;
  *writing-plans*)
    inject "minerva: after this plan is written, run the minerva PLAN-CRITIC loop (himmel-ops:minerva, Stage 4 charter) before implementation."
    ;;
  *)
    exit 0
    ;;
esac

exit 0
