#!/usr/bin/env bash
# evidence: operator autocompact defaults resolve from the shipped registry: T3 limits Claude 400000, Codex 258400, Antigravity 500000, and the design profile stays standard/200000 with 400000 Opus and Sonnet 5.5 ceilings.
# not-shown: the design-* sibling profiles (pinned by profile-context-ceiling.test.mjs); a live thread compacting at the new limits (needs a signed-in station)
# mutate: scripts/lanes/plugin-profiles.json::"codex_worker": 258400,
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

pp=scripts/lanes/plugin-profiles.mjs
w="$(mktemp -d "${TMPDIR:?}/ev-compact.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
bad=""

echo "1. design profile context"
ctx="$(HIMMEL_CONFIG_DIR="$w" node "$pp" design --context 2>/dev/null | jq -c '{contextMode, autocompact, opusAutocompact, sonnetAutocompact}')"
echo "   design --context: ${ctx:-none}"
[ "$ctx" = '{"contextMode":"standard","autocompact":200000,"opusAutocompact":400000,"sonnetAutocompact":400000}' ] || bad="$bad design-context"

echo "2. T3 effective role limits"
lim="$(HIMMEL_CONFIG_DIR="$w" node "$pp" --t3-effective-limits 2>/dev/null | jq -c '.t3RoleLimits | [.design, .claude_standard, .claude_worker, .codex_worker, .antigravity_worker]' 2>/dev/null)"
echo "   [design, claude_standard, claude_worker, codex_worker, antigravity_worker]: ${lim:-none}"
[ "$lim" = '[400000,400000,400000,258400,500000]' ] || bad="$bad effective-limits"

[ -z "$bad" ] || fail "$bad"
echo "EVIDENCE-CLAIM holds"
