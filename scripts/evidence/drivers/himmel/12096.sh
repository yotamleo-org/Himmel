#!/usr/bin/env bash
# evidence: codex-profiles.sh installs the Antigravity design skills once in the shared Codex home and leaves its sign-in file alone, and provider-instances.sh adds codex_design with launch arguments only, once the installed skills check OK.
# mutate: scripts/codex/codex-profiles.sh::mv "$out/skills/$n" "$WORK/shared/$n"
# not-shown: a real codex process listing the skills (test-codex-skill-switch.sh does that), and a running T3 Code (https://github.com/pingdotgg/t3code)
set -u

. scripts/lib/prim.sh || exit 1
T="$(tmpdir)" || exit 1
trap 'rm -rf "$T"' EXIT
T="$(cd "$T" && pwd -P)" || exit 1
CP="scripts/codex/codex-profiles.sh"
PI="scripts/t3/provider-instances.sh"
tree="$PWD"

if [ ! -f "$CP" ] || [ ! -f "$PI" ]; then
    echo "1. $CP is absent at this ref"
    echo "EVIDENCE-CLAIM fails: no codex-profiles.sh"
    exit 1
fi

BASE="$T/base"
PLUG="$T/plug"
MP="$T/mp"
MD="$MP/.claude-plugin"
CX="$BASE/.codex"
CL="$BASE/.claude/plugins"
export HOME="$BASE"
unset HIMMEL_CODEX_PROFILE_ROOT HIMMEL_AGY_SKILL_CACHE CODEX_HOME
unset T3_AP_PLUGIN_PROFILES T3_CP_REGISTRY T3_AP_REGISTRY
export T3CODE_HOME="$T/t3"
R="$T/repo"
mkdir -p "$R/scripts/himmelctl" || exit 1
for d in lib lanes t3 codex guardrails antigravity hooks himmelctl/lib; do
    cp -R "$tree/scripts/$d" "$R/scripts/$d" || exit 1
done
cp "$tree/scripts/chokepoints.json" "$R/scripts/chokepoints.json" || exit 1
git -C "$R" init -q || exit 1
mkdir -p "$CL" "$MD" "$CX/skills/.system" "$CX/skills/userskill" "$CX/plugins" "$T/t3/userdata"
mkskill() {
    mkdir -p "$1"
    printf -- '---\nname: %s\ndescription: x\n---\n# skill\n' "$(basename "$1")" > "$1/SKILL.md"
}
mkskill "$PLUG/a/skills/layout-craft"
mkskill "$PLUG/a/skills/motion-craft"
mkskill "$PLUG/h/higgsfield-generate"
mkskill "$PLUG/h/higgsfield-video-explainer"
cat > "$MD/marketplace.json" <<'JSON'
{"name":"mp","plugins":[{"name":"h","skills":["./higgsfield-generate","./higgsfield-video-explainer"]}]}
JSON
printf '{"mp":{"installLocation":"%s"}}\n' "$MP" > "$CL/known_marketplaces.json"
jq -n --arg r "$PLUG" '{version:2,plugins:({a:"a",h:"h"} | to_entries
    | map({key:(.key+"@mp"), value:[{scope:"user",installPath:($r+"/"+.value),version:"1"}]})
    | from_entries)}' > "$CL/installed_plugins.json"
reg() { jq "$2" "$tree/scripts/$1" > "$R/scripts/$1" || exit 1; }
reg lanes/plugin-profiles.json '.profiles.design.enable = ["a@mp","h@mp"]'
reg t3/antigravity-profiles.json '.profiles = {design: {fromProfiles: ["design"], resolve: "addon"}}'
printf 'model = "fixture"\n' > "$CX/config.toml"
printf 'fixture, not a credential\n' > "$CX/auth.json"
cp "$CX/auth.json" "$T/auth.before"
printf '# skill\n' > "$CX/skills/userskill/SKILL.md"
cat > "$R/scripts/codex/codex-profiles.json" <<'JSON'
{"profiles":{"design":{"fromAgy":"design","dropSkills":["higgsfield-generate"],
  "localSkills":[{"path":"scripts/codex/profile-skills/skills","include":["gpt-prompting"]}],
  "mcpServers":{"context7":{"url":"https://mcp.context7.com/mcp"}}}}}
JSON
SET="$T/t3/userdata/settings.json"
printf '{"providerInstances":{}}\n' > "$SET"
export T3_PI_PROFILES="operator"

inst() { jq -r --arg i codex_design '.providerInstances[$i]'"$1" "$SET"; }

echo "1. bash $CP --check --profile design   (nothing installed yet)"
out1="$(bash "$R/$CP" --check --profile design 2>&1)"; rc1=$?
echo "   $out1 (exit $rc1)"

echo "2. bash $PI --apply   (nothing installed yet)"
bash "$R/$PI" --apply --settings-file "$SET" >/dev/null 2>&1
rc2=$?
early="$(jq -r '.providerInstances | has("codex_design")' "$SET")"
echo "   exit $rc2, codex_design entry: $early"

echo "3. bash $CP --apply --profile design"
bash "$R/$CP" --apply --profile design >/dev/null 2>&1
echo "   exit $?"
out4="$(bash "$R/$CP" --check --profile design 2>&1)"; rc4=$?
echo "4. bash $CP --check --profile design"
echo "   $out4 (exit $rc4)"

H="$CX/skills/himmel-roles"
got_skills="$(find "$H" -mindepth 1 -maxdepth 1 -type d -exec basename {} \; | LC_ALL=C sort | paste -sd' ' -)"
echo "5. the shared Codex home"
echo "   role skills: $got_skills"
if cmp -s "$CX/auth.json" "$T/auth.before" && [ "$(find "$BASE" "$T/t3" -name 'auth.json*' | grep -c .)" = 1 ]; then auth=yes; else auth=no; fi
echo "   the one sign-in file is unchanged and has no copy: $auth"

echo "6. bash $PI --apply   (installed)"
bash "$R/$PI" --apply --settings-file "$SET" >/dev/null 2>&1
echo "   codex_design entry: $(jq -r '.providerInstances | has("codex_design")' "$SET")"
echo "   driver: $(inst .driver)"
echo "   config keys: $(inst '.config | keys | join(" ")')"
echo "   launchArgs: $(inst .config.launchArgs)"
echo "   built-in codex entry: $(jq -r '.providerInstances | has("codex")' "$SET")"

want_skills="gpt-prompting higgsfield-video-explainer layout-craft motion-craft"
want_paths="$(for n in $want_skills; do printf '{path="%s/%s/SKILL.md",enabled=true}\n' "$H" "$n"; done | paste -sd, -)"
want_args="-c 'skills.config=[$want_paths]' -c 'mcp_servers.context7.url=\"https://mcp.context7.com/mcp\"'"
bad=""
[ "$rc1" -eq 1 ] || bad="$bad check-before-apply"
[ "$rc2" -eq 0 ] && [ "$early" = false ] || bad="$bad early-registration"
[ "$rc4" -eq 0 ] && [ "$out4" = "OK codex_design" ] || bad="$bad check-after-apply"
[ "$got_skills" = "$want_skills" ] || bad="$bad skills"
[ "$auth" = yes ] || bad="$bad auth-json"
[ "$(inst '.config | keys | join(" ")')" = launchArgs ] || bad="$bad config-keys"
[ "$(inst .driver)" = codex ] || bad="$bad driver"
[ "$(inst .config.launchArgs)" = "$want_args" ] || bad="$bad launchArgs"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
