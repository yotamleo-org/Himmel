#!/usr/bin/env bash
# evidence: codex-profiles.sh builds a per-profile Codex home with the Antigravity design skills, no auth.json and links to the base home, and provider-instances.sh adds codex_design on that home only once the home checks OK.
# not-shown: a real codex process listing the skills (the smoke mode does that on the station), the Codex adapter denying a read of the shadow auth.json, and a running T3 Code
set -u

. scripts/lib/prim.sh || exit 1
T="$(tmpdir)" || exit 1
trap 'rm -rf "$T"' EXIT
CP="scripts/codex/codex-profiles.sh"
PI="scripts/t3/provider-instances.sh"

if [ ! -f "$CP" ] || [ ! -f "$PI" ]; then
    echo "1. $CP is absent at this ref"
    echo "EVIDENCE-CLAIM fails: no codex-profiles.sh"
    exit 1
fi

export HOME="$T/home" CODEX_HOME="$T/home/.codex"
export HIMMEL_CODEX_PROFILE_ROOT="$T/profiles" T3CODE_HOME="$T/t3" HIMMEL_AGY_SKILL_CACHE="$T/cache"
P="$HOME/.claude/plugins"
mkdir -p "$P" "$T/mp/.claude-plugin" "$CODEX_HOME/skills/.system" "$CODEX_HOME/skills/userskill" "$CODEX_HOME/plugins" "$T/t3/userdata"
mkskill() { mkdir -p "$1"; printf -- '---\nname: %s\ndescription: x\n---\n# skill\n' "$(basename "$1")" > "$1/SKILL.md"; }
mkskill "$T/plug/a/skills/layout-craft"
mkskill "$T/plug/a/skills/motion-craft"
mkskill "$T/plug/h/higgsfield-generate"
mkskill "$T/plug/h/higgsfield-video-explainer"
cat > "$T/mp/.claude-plugin/marketplace.json" <<'JSON'
{"name":"mp","plugins":[{"name":"h","skills":["./higgsfield-generate","./higgsfield-video-explainer"]}]}
JSON
printf '{"mp":{"installLocation":"%s"}}\n' "$T/mp" > "$P/known_marketplaces.json"
jq -n --arg r "$T/plug" '{version:2,plugins:({a:"a",h:"h"} | to_entries | map({key:(.key+"@mp"), value:[{scope:"user",installPath:($r+"/"+.value),version:"1"}]}) | from_entries)}' > "$P/installed_plugins.json"
printf '{"profiles":{"design":{"enable":["a@mp","h@mp"]}}}\n' > "$T/plugin-profiles.json"
printf '{"profiles":{"design":{"fromProfiles":["design"]}}}\n' > "$T/agy-registry.json"
printf 'base config\n' > "$CODEX_HOME/config.toml"
printf 'fixture, not a credential\n' > "$CODEX_HOME/auth.json"
printf '# skill\n' > "$CODEX_HOME/skills/userskill/SKILL.md"
cat > "$T/codex-registry.json" <<'JSON'
{"profiles":{"design":{"fromAgy":"design","dropSkills":["higgsfield-generate"],
  "localSkills":[{"path":"scripts/codex/profile-skills/skills","include":["gpt-prompting"]}],
  "mcpServers":{"context7":{"url":"https://mcp.context7.com/mcp"}}}}}
JSON
export T3_CP_REGISTRY="$T/codex-registry.json" T3_AP_REGISTRY="$T/agy-registry.json" T3_AP_PLUGIN_PROFILES="$T/plugin-profiles.json"

H="$HIMMEL_CODEX_PROFILE_ROOT/design"
SET="$T/t3/userdata/settings.json"
printf '{"providerInstances":{}}\n' > "$SET"
export T3_PI_PROFILES=operator

echo "1. bash $CP --check --profile design   (home not built yet)"
out1="$(bash "$CP" --check --profile design 2>&1)"; rc1=$?
echo "   $out1 (exit $rc1)"

echo "2. bash $PI --apply   (home not built yet)"
bash "$PI" --apply --settings-file "$SET" >/dev/null 2>&1
rc2=$?
early="$(jq -r '.providerInstances | has("codex_design")' "$SET")"
echo "   exit $rc2, codex_design entry: $early"

echo "3. bash $CP --apply --profile design"
bash "$CP" --apply --profile design >/dev/null 2>&1
echo "   exit $?"
out4="$(bash "$CP" --check --profile design 2>&1)"; rc4=$?
echo "4. bash $CP --check --profile design"
echo "   $out4 (exit $rc4)"

echo "5. the home"
echo "   skills: $(find "$H/skills" -mindepth 1 -maxdepth 1 -type d ! -type l -exec basename {} \; | LC_ALL=C sort | paste -sd' ' -)"
echo "   linked base entries: $(find "$H" "$H/skills" -mindepth 1 -maxdepth 1 -type l -exec basename {} \; | LC_ALL=C sort | paste -sd' ' -)"
if [ -e "$H/auth.json" ] || [ -L "$H/auth.json" ]; then auth=yes; else auth=no; fi
echo "   auth.json in the home: $auth"
if [ -n "$(find "$H" -maxdepth 0 -perm 700)" ]; then perm=owner-only; else perm=open; fi
echo "   home permissions: $perm"

echo "6. bash $PI --apply   (home built)"
bash "$PI" --apply --settings-file "$SET" >/dev/null 2>&1
home_ok=no
[ "$(jq -r '.providerInstances.codex_design.config.homePath' "$SET")" = "$H" ] && home_ok=yes
echo "   codex_design entry: $(jq -r '.providerInstances | has("codex_design")' "$SET")"
echo "   driver: $(jq -r '.providerInstances.codex_design.driver' "$SET")"
echo "   homePath is the profile home: $home_ok"
shadow_ok=no
[ "$(jq -r '.providerInstances.codex_design.config.shadowHomePath' "$SET")" = "$T/t3/userdata/providers/codex/codex_design/shadow" ] && shadow_ok=yes
echo "   shadowHomePath is this instance's T3 provider shadow: $shadow_ok"
echo "   launchArgs: $(jq -r '.providerInstances.codex_design.config.launchArgs' "$SET")"
echo "   built-in codex entry: $(jq -r '.providerInstances | has("codex")' "$SET")"

want_skills="gpt-prompting higgsfield-video-explainer layout-craft motion-craft"
want_links="config.toml plugins userskill"
got_skills="$(find "$H/skills" -mindepth 1 -maxdepth 1 -type d ! -type l -exec basename {} \; | LC_ALL=C sort | paste -sd' ' -)"
got_links="$(find "$H" "$H/skills" -mindepth 1 -maxdepth 1 -type l -exec basename {} \; | LC_ALL=C sort | paste -sd' ' -)"
bad=""
[ "$rc1" -eq 1 ] || bad="$bad check-before-apply"
[ "$rc2" -eq 0 ] && [ "$early" = false ] || bad="$bad early-registration"
[ "$rc4" -eq 0 ] && [ "$out4" = "OK codex_design" ] || bad="$bad check-after-apply"
[ "$got_skills" = "$want_skills" ] || bad="$bad skills"
[ "$got_links" = "$want_links" ] || bad="$bad links"
[ "$auth" = no ] || bad="$bad auth-json"
[ "$perm" = owner-only ] || bad="$bad mode"
[ "$home_ok" = yes ] || bad="$bad homePath"
[ "$shadow_ok" = yes ] || bad="$bad shadowHomePath"
[ "$(jq -r '.providerInstances.codex_design.driver' "$SET")" = codex ] || bad="$bad driver"
[ "$(jq -r '.providerInstances.codex_design.config.launchArgs' "$SET")" = "-c 'mcp_servers.context7.url=\"https://mcp.context7.com/mcp\"'" ] || bad="$bad launchArgs"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
