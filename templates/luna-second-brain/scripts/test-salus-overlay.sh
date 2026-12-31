#!/usr/bin/env bash
# Hermetic test for the salus medical overlay (apply_salus_overlay).
# No real data touched: everything happens under a fresh mktemp vault.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
TEMPLATE_ROOT="$(cd "$HERE/.." && pwd)"
# shellcheck source=lib/salus-overlay.sh
# shellcheck disable=SC1091
. "$HERE/lib/salus-overlay.sh"

fails=0
ok()   { echo "  ok   - $1"; }
bad()  { echo "  FAIL - $1" >&2; fails=$((fails+1)); }
check(){ if eval "$2"; then ok "$1"; else bad "$1"; fi; }

VAULT="$(mktemp -d 2>/dev/null || mktemp -d -t salus)"
trap 'rm -rf "$VAULT"' EXIT
mkdir -p "$VAULT/_profiles"
cp -R "$TEMPLATE_ROOT/_profiles/salus" "$VAULT/_profiles/salus"
printf '# base vault _CLAUDE.md\n\nbase rules here.\n' > "$VAULT/_CLAUDE.md"

echo "== apply (scaffold-new) =="
apply_salus_overlay "$VAULT" || bad "apply returned non-zero"

check "medic skill installed"        "[ -f '$VAULT/.claude/skills/medic/SKILL.md' ]"
check "egress hook installed"        "[ -f '$VAULT/.claude/hooks/block-cloud-egress.sh' ]"
check "settings.json installed"      "[ -f '$VAULT/.claude/settings.json' ]"
check "settings wires egress hook"   "grep -q 'block-cloud-egress.sh' '$VAULT/.claude/settings.json'"
# shellcheck disable=SC2016 # compared as text
ENTRY='{ "type": "command", "command": "bash \"$CLAUDE_PROJECT_DIR/.claude/hooks/block-cloud-egress.sh\"", "timeout": 15, "onFailure": "block" }'
if grep -qF -- "$ENTRY" "$VAULT/.claude/settings.json"; then ok "14020 a new vault's entry quotes its path, times out and blocks on failure"; else bad "14020 a new vault's entry quotes its path, times out and blocks on failure"; fi
check "skin archive scaffolded"      "[ -f '$VAULT/_skin-photo-archive.md' ]"
check "derm-prep template scaffolded" "[ -f '$VAULT/_derm-visit-prep.template.md' ]"
check "media/skin gitkeep present"   "[ -f '$VAULT/_media/skin/.gitkeep' ]"
check "posture appended to _CLAUDE"  "grep -q 'salus-posture-block' '$VAULT/_CLAUDE.md'"
check "base _CLAUDE preserved"       "grep -q 'base rules here' '$VAULT/_CLAUDE.md'"
check ".salus-profile marker dropped" "[ -f '$VAULT/.salus-profile' ]"
check ".salus PHI guard marker dropped" "[ -f '$VAULT/.salus' ]"
check "posture names Antigravity/agy as a trusted interactive processor" "grep -qi 'antigravity' '$VAULT/_CLAUDE.md' && grep -q 'agy' '$VAULT/_CLAUDE.md'"
check "posture keeps API-key Gemini denied" "grep -qi 'API-key Gemini' '$VAULT/_CLAUDE.md'"
check "no repo-local .agents/hooks.json installed" "[ ! -e '$VAULT/.agents/hooks.json' ] && [ ! -d '$VAULT/.agents' ]"

_datarows="$(grep -cE '^\| 20[0-9][0-9]-' "$VAULT/_skin-photo-archive.md" 2>/dev/null || true)"
check "skin archive has ZERO data rows" "[ \"\${_datarows:-0}\" -eq 0 ]"

_denylist="${HIMMEL_LEAK_DENYLIST:-$HOME/.claude/himmel-leak-denylist.txt}"
if [ -f "$_denylist" ]; then
  _phi_hit=0
  while IFS= read -r _t || [ -n "$_t" ]; do
    _t="${_t%%$'\r'}"
    case "$_t" in ''|\#*) continue ;; esac
    if grep -rFiq -- "$_t" "$VAULT/.claude" "$VAULT/_skin-photo-archive.md" "$VAULT/.salus-profile" 2>/dev/null; then
      _phi_hit=1; break
    fi
  done < "$_denylist"
  if [ "$_phi_hit" -eq 0 ]; then ok "overlay is PHI-free (vs leak denylist)"; else bad "overlay is PHI-free (vs leak denylist)"; fi
else
  ok "overlay PHI-free check skipped (no leak denylist at $_denylist)"
fi

echo "== idempotency: re-apply must NOT overwrite operator content =="
printf '| 2026-01-02 | hands | active | x | **eczema** | note |\n' >> "$VAULT/_skin-photo-archive.md"
printf '{"_sentinel":"do-not-clobber"}\n' > "$VAULT/.claude/settings.json"
printf 'operator-customized\n' > "$VAULT/.salus"
apply_salus_overlay "$VAULT" || bad "re-apply returned non-zero"
check "operator data row preserved"  "grep -q '2026-01-02 | hands' '$VAULT/_skin-photo-archive.md'"
check "existing settings NOT clobbered" "grep -q 'do-not-clobber' '$VAULT/.claude/settings.json'"
_hint="$(apply_salus_overlay "$VAULT" 2>&1 >/dev/null)"
if printf '%s\n' "$_hint" | grep -qF -- "$ENTRY"; then ok "14020 the hint for an existing settings file prints the entry"; else bad "14020 the hint for an existing settings file prints the entry"; fi
check "14020 the hint says what a missing entry costs" "printf '%s\\n' \"\$_hint\" | grep -qF 'Without this entry, a broken check lets calls through'"
check "14020 the hint leaves the settings file as it was" "[ \"\$(cat '$VAULT/.claude/settings.json')\" = '{\"_sentinel\":\"do-not-clobber\"}' ]"
check "posture appended ONCE (idempotent)" "[ \"\$(grep -c 'salus-posture-block' '$VAULT/_CLAUDE.md')\" -eq 1 ]"
check "existing .salus NOT clobbered" "grep -q 'operator-customized' '$VAULT/.salus'"
check "trusted-processor text present ONCE after re-apply" "[ \"\$(grep -c 'salus-posture-agy' '$VAULT/_CLAUDE.md')\" -eq 1 ]"
OLDV="$(mktemp -d 2>/dev/null || mktemp -d -t saluso)"
[ -d "$OLDV" ] || { bad "mktemp for the older-block vault failed"; exit 1; }
mkdir -p "$OLDV/_profiles"; cp -R "$TEMPLATE_ROOT/_profiles/salus" "$OLDV/_profiles/salus"
printf '# base\n\n<!-- salus-posture-block -->\nold posture\n\noperator rule\n' > "$OLDV/_CLAUDE.md"
apply_salus_overlay "$OLDV" || bad "apply on an older-block vault returned non-zero"
apply_salus_overlay "$OLDV" || bad "re-apply on an older-block vault returned non-zero"
check "older block gets the update appended once" "[ \"\$(grep -c 'salus-posture-agy' '$OLDV/_CLAUDE.md')\" -eq 1 ] && grep -qi 'antigravity' '$OLDV/_CLAUDE.md'"
check "older block and operator rule preserved" "grep -q 'old posture' '$OLDV/_CLAUDE.md' && grep -q 'operator rule' '$OLDV/_CLAUDE.md'"
rm -rf "$OLDV"

mkdir -p "$VAULT/.agents"; printf '{}\n' > "$VAULT/.agents/hooks.json"
_warn="$(apply_salus_overlay "$VAULT" 2>&1 >/dev/null)"
check "a stray repo-local .agents/hooks.json is reported" "printf '%s' \"\$_warn\" | grep -q 'agents/hooks.json'"
check "a stray .agents/hooks.json is left untouched" "[ -f '$VAULT/.agents/hooks.json' ]"
rm -rf "$VAULT/.agents"

echo "== egress floor BEHAVIOR (the structural PHI floor must actually DENY, not just exist) =="
HOOK="$VAULT/.claude/hooks/block-cloud-egress.sh"
egress_exit() { printf '%s' "$1" | bash "$HOOK" >/dev/null 2>&1; echo $?; }
e_web="$(egress_exit '{"tool_name":"WebFetch"}')"
e_push="$(egress_exit '{"tool_name":"Bash","tool_input":{"command":"git push origin main"}}')"
e_curl="$(egress_exit '{"tool_name":"Bash","tool_input":{"command":"curl https://example.com"}}')"
e_iwr="$(egress_exit '{"tool_name":"Bash","tool_input":{"command":"Invoke-WebRequest https://example.com"}}')"
e_cloud="$(egress_exit '{"tool_name":"mcp__claude_ai_Gmail__x"}')"
e_skill="$(egress_exit '{"tool_name":"Skill","tool_input":{"command":"research"}}')"
e_qmd="$(egress_exit '{"tool_name":"mcp__plugin_qmd_qmd__query"}')"
e_obs="$(egress_exit '{"tool_name":"mcp__obsidian-vault__obsidian_simple_search"}')"
e_skillok="$(egress_exit '{"tool_name":"Skill","tool_input":{"command":"obsidian-daily"}}')"
e_benign="$(egress_exit '{"tool_name":"Bash","tool_input":{"command":"cp a b"}}')"
e_gsub="$(egress_exit '{"tool_name":"gemini-subagent"}')"
check "egress DENIES WebFetch (exit 2)"   "[ '$e_web' = 2 ]"
check "egress DENIES git push (exit 2)"   "[ '$e_push' = 2 ]"
check "egress DENIES curl (exit 2)"       "[ '$e_curl' = 2 ]"
check "egress DENIES Invoke-WebRequest (exit 2)" "[ '$e_iwr' = 2 ]"
check "egress DENIES cloud MCP (exit 2)"  "[ '$e_cloud' = 2 ]"
check "egress DENIES research Skill (exit 2)" "[ '$e_skill' = 2 ]"
check "egress ALLOWS local qmd (exit 0)"  "[ '$e_qmd' = 0 ]"
check "egress DENIES a user's own obsidian-vault server (exit 2)" "[ '$e_obs' = 2 ]"
check "egress ALLOWS benign Skill (exit 0)" "[ '$e_skillok' = 0 ]"
check "egress ALLOWS benign bash (exit 0)" "[ '$e_benign' = 0 ]"
check "egress DENIES the gemini-subagent tool (exit 2)" "[ '$e_gsub' = 2 ]"

echo "== which floor loads for which harness =="
check "O1 the floors addendum is appended once and names the agy floor" "[ \"\$(grep -c 'salus-posture-floors' '$VAULT/_CLAUDE.md')\" -eq 1 ] && grep -q 'block-agy-salus-egress.sh' '$VAULT/_CLAUDE.md'"
FLV="$(mktemp -d 2>/dev/null || mktemp -d -t salusf)"
[ -d "$FLV" ] || { bad "mktemp for the floors vault failed"; exit 1; }
mkdir -p "$FLV/_profiles"; cp -R "$TEMPLATE_ROOT/_profiles/salus" "$FLV/_profiles/salus"
printf '# base\n\n<!-- salus-posture-block -->\nold posture\n\n<!-- salus-posture-agy -->\nold agy update\n' > "$FLV/_CLAUDE.md"
apply_salus_overlay "$FLV" || bad "apply on a vault holding the agy block returned non-zero"
apply_salus_overlay "$FLV" || bad "re-apply on a vault holding the agy block returned non-zero"
check "O2 a vault holding the agy block gets the floors addendum once, with its supersedes line" "[ \"\$(grep -c 'salus-posture-floors' '$FLV/_CLAUDE.md')\" -eq 1 ] && grep -q 'This supersedes' '$FLV/_CLAUDE.md'"
rm -rf "$FLV"
check "O3 the installed egress hook drops the Claude-only prose" "! grep -q 'ONLY processor' '$HOOK' && ! grep -q 'non-Anthropic' '$HOOK'"
check "O3 the installed egress hook names the agy floor in its header" "sed -n '1,/^set /p' '$HOOK' | grep -q 'block-agy-salus-egress.sh'"
e_ws="$(egress_exit '{"tool_name":"WebSearch"}')"
e_curlx="$(egress_exit '{"tool_name":"Bash","tool_input":{"command":"curl x"}}')"
check "O3 the egress hook still DENIES WebSearch and curl (exit 2)" "[ '$e_ws' = 2 ] && [ '$e_curlx' = 2 ]"
check "O4 the medic skill points at the floors addendum, no non-Anthropic wording" "grep -q '_CLAUDE.salus-floors.md' '$VAULT/.claude/skills/medic/SKILL.md' && ! grep -q 'non-Anthropic' '$VAULT/.claude/skills/medic/SKILL.md'"
check "O5 the overlay README lists the floors addendum" "grep -q '_CLAUDE.salus-floors.md' '$TEMPLATE_ROOT/_profiles/salus/README.md'"
check "O6 the HARD-BLOCKS bullet says it is for Claude sessions" "grep 'HARD-BLOCKS' '$VAULT/_CLAUDE.md' | grep -q 'for Claude sessions'"

echo "== error path: apply against a dir with no overlay must fail =="
NOOV="$(mktemp -d 2>/dev/null || mktemp -d -t noov)"
if apply_salus_overlay "$NOOV" >/dev/null 2>&1; then bad "apply on a non-template dir should have failed"; else ok "apply on a non-template dir returns non-zero"; fi
rm -rf "$NOOV"

echo ""
if [ "$fails" -eq 0 ]; then echo "PASS — salus overlay hermetic test"; else echo "FAIL — $fails check(s)"; exit 1; fi
