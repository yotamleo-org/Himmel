#!/usr/bin/env bash
# selector: tree-scan
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REGISTRY="$HERE/antigravity-profiles.json"
PLUGIN_PROFILES="$HERE/../lanes/plugin-profiles.json"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL $1"; }
expect_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got: $2 want: $3)"; fi; }

command -v jq >/dev/null 2>&1 || { echo "jq missing"; exit 2; }

SKILLS_PER_PLUGIN_AT_2026_11_26='{
 "domain-modeling@himmel":1,"plannotator-effective-html@himmel":7,"frontend-design@claude-plugins-official":1,
 "ui-ux-pro-max@himmel":7,"cook@himmel":1,"impeccable@himmel":1,"taste-skill-core@himmel":1,"shadcn-mcp@himmel":1,
 "builder-visual@himmel":26,"unslop-ui@himmel":1,"context7@claude-plugins-official":0,
 "ai-image-prompts@himmel":1,"higgsfield-skills@himmel":8,
 "diagram-design@himmel":1,"frontend-slides@himmel":1}'
LISTED_BEFORE_AGY_DROPS_ONE_2026_11_27=56
AGY_BUILTINS=6
WORKSPACE_SKILLS=20
SPARE=8
CEILING=$((LISTED_BEFORE_AGY_DROPS_ONE_2026_11_27 - AGY_BUILTINS - WORKSPACE_SKILLS - SPARE))

count_profile() {
    local p="$1" skills
    PLUGINS="$(jq -r --arg p "$p" --slurpfile pp "$PLUGIN_PROFILES" '
        (.profiles[$p].excludePlugins // []) as $ex
        | [.profiles[$p].fromProfiles[] as $f | $pp[0].profiles[$f].enable[]]
        | reduce .[] as $x ([]; if index($x) then . else . + [$x] end)
        | map(select(. as $i | $ex | index($i) | not)) | .[]' "$REGISTRY")"
    if [ "$(jq -r --arg p "$p" '.profiles[$p] | has("skillAllow")' "$REGISTRY")" = true ]; then
        skills="$(jq -r --arg p "$p" '.profiles[$p].skillAllow | length' "$REGISTRY")"
    else
        skills="$(printf '%s\n' "$PLUGINS" | jq -R -s --argjson c "$SKILLS_PER_PLUGIN_AT_2026_11_26" 'split("\n") | map(select(length > 0) | $c[.] // error("no count for " + .)) | add // 0')" || skills=""
        case "$skills" in ''|*[!0-9]*) ;; *) skills=$((skills - $(jq -r --arg p "$p" '(.profiles[$p].excludeSkills // []) | length' "$REGISTRY"))) ;; esac
    fi
    case "$skills" in ''|*[!0-9]*) bad "$p: every plugin has a skill count"; skills=0 ;; esac
    PINNED="$(jq --arg p "$p" '[.profiles[$p].pinnedSkills[]?.include | length] | add // 0' "$REGISTRY")"
    LOCAL="$(jq --arg p "$p" '[.profiles[$p].localSkills[]?.include | length] | add // 0' "$REGISTRY")"
    TOTAL=$((skills + PINNED + LOCAL))
}

for P in design creative; do
    count_profile "$P"
    if [ "$TOTAL" -le "$CEILING" ]; then ok "$P resolves $TOTAL skills (<= $CEILING)"; else bad "$P resolves $TOTAL skills (> $CEILING)"; fi
    expect_eq "$P excludeSkills has no duplicate names (each one counts once toward the ceiling)" "$(jq -r --arg p "$P" '(.profiles[$p].excludeSkills // []) | (unique | length) == length' "$REGISTRY")" true
    for id in taste-skill-core@himmel higgsfield-skills@himmel; do
        if printf '%s\n' "$PLUGINS" | grep -qx "$id"; then ok "$P keeps $id"; else bad "$P lost $id"; fi
    done
    for id in builder-visual@himmel plannotator-effective-html@himmel domain-modeling@himmel higgsfield-prompting@himmel; do
        if printf '%s\n' "$PLUGINS" | grep -qx "$id"; then bad "$P still resolves $id"; else ok "$P excludes $id"; fi
    done
    expect_eq "$P pins gemini-frontend-design" "$(jq -r --arg p "$P" '[.profiles[$p].pinnedSkills[].include[]] | index("gemini-frontend-design") != null' "$REGISTRY")" true
    expect_eq "$P loads the gemini-prompting guide" "$(jq -r --arg p "$P" '[.profiles[$p].localSkills[].include[]] | index("gemini-prompting") != null' "$REGISTRY")" true
    expect_eq "$P loads the higgsfield-prompting guide" "$(jq -r --arg p "$P" '[.profiles[$p].localSkills[].include[]] | index("higgsfield-prompting") != null' "$REGISTRY")" true
    expect_eq "$P adds diagram-design and frontend-slides" "$(jq -r --arg p "$P" --slurpfile pp "$PLUGIN_PROFILES" '[.profiles[$p].fromProfiles[] as $f | $pp[0].profiles[$f].enable[]] | map(select(. == "diagram-design@himmel" or . == "frontend-slides@himmel")) | unique | length' "$REGISTRY")" 2
done
CREATIVE_PLUGINS="$(jq -r --slurpfile pp "$PLUGIN_PROFILES" '[.profiles.creative.fromProfiles[] as $f | $pp[0].profiles[$f].enable[]] | .[]' "$REGISTRY")"
for id in emilkowalski-skills@himmel gsap-skills@himmel lottie-motion-design@himmel motion-lexicon@himmel threejs-skills@himmel; do
    if printf '%s\n' "$CREATIVE_PLUGINS" | grep -qx "$id"; then ok "creative draws on $id"; else bad "creative lost $id"; fi
done
MARKETPLACE="$HERE/../../marketplace/.claude-plugin/marketplace.json"
expect_eq "design drops ui-styling to make room for cook (still <= the ceiling)" "$(jq -r '.profiles.design.excludeSkills | index("ui-styling") != null' "$REGISTRY")" true
expect_eq "cook is pinned in the marketplace at the reviewed full sha" "$(jq -r '.plugins[] | select(.name == "cook") | .source.sha' "$MARKETPLACE")" "b23cac6fd9439dfddcab61b14808e7bf72549b46"
expect_eq "design inherits cook from the plugin-profiles design core" "$(jq -r --slurpfile pp "$PLUGIN_PROFILES" '[.profiles.design.fromProfiles[] as $f | $pp[0].profiles[$f].enable[]] | index("cook@himmel") != null' "$REGISTRY")" true
expect_eq "creative allows the cook skill" "$(jq -r '.profiles.creative.skillAllow | index("cook") != null' "$REGISTRY")" true
expect_eq "creative pins the remotion skills at a full sha" "$(jq -r '[.profiles.creative.pinnedSkills[] | select(.repo | test("remotion-dev/skills")) | .commit | test("^[0-9a-f]{40}$")] | [length, all] | @csv' "$REGISTRY")" "1,true"
expect_eq "creative does not pin ffmpeg-skill (its static scan said CRITICAL / DO_NOT_INSTALL, above the ticket's LOW bar)" "$(jq -r '[.profiles.creative.pinnedSkills[].repo | select(test("ffmpeg-skill"))] | length' "$REGISTRY")" 0
expect_eq "creative does not pin watch (its static scan said DO_NOT_INSTALL: it uploads video and reads API keys)" "$(jq -r '[.profiles.creative.pinnedSkills[].repo | select(test("claude-video"))] | length' "$REGISTRY")" 0
expect_eq "the guide states the Higgsfield codec rule" "$(grep -c 'grok_video_v15\|libx264 -pix_fmt yuv420p' "$HERE/agy-skills/skills/gemini-prompting/SKILL.md")" 2
for P in worker chief; do
    count_profile "$P"
    if [ "$TOTAL" -le "$CEILING" ]; then ok "$P resolves $TOTAL skills (<= $CEILING)"; else bad "$P resolves $TOTAL skills (> $CEILING)"; fi
    expect_eq "$P loads the gemini-prompting guide" "$(jq -r --arg p "$P" '[.profiles[$p].localSkills[]?.include[]] | index("gemini-prompting") != null' "$REGISTRY")" true
done
for ref in gemini-4 antigravity-image-generator; do
    if [ -s "$HERE/agy-skills/skills/gemini-prompting/references/$ref.md" ] && grep -Fq "(references/$ref.md)" "$HERE/agy-skills/skills/gemini-prompting/SKILL.md"; then
        ok "gemini-prompting links references/$ref.md"
    else
        bad "gemini-prompting missing or unlinked references/$ref.md"
    fi
done
if node "$HERE/../lanes/skill-cost.mjs" --max-desc 120 --model-max-desc 250 "$HERE/agy-skills/skills/gemini-prompting/SKILL.md" >/dev/null 2>&1; then
    ok "gemini-prompting description passes skill-cost lint (<= 250 chars with when clause)"
else
    bad "gemini-prompting description failed skill-cost lint"
fi

expect_eq "design declares context7 on the anonymous https endpoint" "$(jq -r '.profiles.design.mcpServers.context7.serverUrl // ""' "$REGISTRY")" "https://mcp.context7.com/mcp"
expect_eq "context7 uses agy's serverUrl key only" "$(jq -c '.profiles.design.mcpServers.context7 | keys' "$REGISTRY")" '["serverUrl"]'
expect_eq "shadcn runs through npx" "$(jq -r '.profiles.design.mcpServers.shadcn.command // ""' "$REGISTRY")" "npx"
expect_eq "design declares shadcn pinned and starts its mcp server" "$(jq -c '.profiles.design.mcpServers.shadcn.args // []' "$REGISTRY")" '["-y","shadcn@4.21.0","mcp"]'
expect_eq "design names playwright as optional" "$(jq -c '.profiles.design.optionalMcpServers // []' "$REGISTRY")" '["playwright"]'
expect_eq "playwright is in the plugin-profiles mcpCatalog" "$(jq -r '.mcpCatalog.playwright.args[1] // ""' "$PLUGIN_PROFILES")" "@playwright/mcp@0.0.83"
expect_eq "agent-native-dispatch is not wired" "$(jq -r '[.profiles.design.mcpServers // {} | keys[] | select(test("agent-native"))] | length' "$REGISTRY")" "0"
expect_eq "every npx mcp server pins an exact version" "$(jq -r '[.profiles.design.mcpServers // {} | .[] | select(.command == "npx") | .args[1] | select(test("@[0-9]+[.][0-9]+[.][0-9]+$") | not)] | length' "$REGISTRY")" "0"
expect_eq "design pins a short TMPDIR for playwright (Chrome's socket path limit)" "$(jq -c '.profiles.design.mcpEnv.playwright // {}' "$REGISTRY")" '{"TMPDIR":"@HIMMEL_TMP@/pw"}'
expect_eq "the shared mcpCatalog carries no literal env for playwright" "$(jq -r '.mcpCatalog.playwright | has("env")' "$PLUGIN_PROFILES")" "false"

ROOT="$(cd "$HERE/../.." && pwd -P)"
ACTIVE=$(( $(git -C "$ROOT" ls-files '.agents/skills/*/SKILL.md' | wc -l) - $(jq '.exclude | length' "$ROOT/.agents/skills.json") ))
if [ "$ACTIVE" -le "$WORKSPACE_SKILLS" ]; then ok "checkout lists $ACTIVE workspace skills (<= $WORKSPACE_SKILLS)"; else bad "checkout lists $ACTIVE workspace skills (> $WORKSPACE_SKILLS)"; fi
for s in minerva:himmel-ops effort-assess:himmel-ops ticket-standard:himmel-ops grilling:lean-skills brainstorming:lean-skills writing-plans:lean-skills; do
    md="$ROOT/marketplace/plugins/${s#*:}/skills/${s%:*}/SKILL.md"
    expect_eq "worker Minerva skill ${s%:*} exists, is model-invocable and not excluded" \
        "$([ -f "$md" ] && ! grep -q '^disable-model-invocation: *true' <<< "$(sed -n '2,/^---$/p' "$md")" &&jq -e --arg n "${s%:*}" '.exclude | index($n) | not' "$ROOT/.agents/skills.json" >/dev/null && echo ok)" ok
done
WORKER_N="$(jq -r '.profiles.worker.skillAllow | length' "$REGISTRY")"
WORST=$((AGY_BUILTINS + WORKSPACE_SKILLS + SPARE + WORKER_N))
if [ "$WORKER_N" = 16 ] && [ "$WORST" -le "$LISTED_BEFORE_AGY_DROPS_ONE_2026_11_27" ]; then ok "worker worst-case listing $WORST <= $LISTED_BEFORE_AGY_DROPS_ONE_2026_11_27"; else bad "worker lists $WORKER_N skills, worst case $WORST"; fi

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
