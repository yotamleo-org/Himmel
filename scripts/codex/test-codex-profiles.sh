#!/usr/bin/env bash
# Promise: a Codex profile home that carries the wrong skills, a login, or a link outside the base home would pass --check unnoticed.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO="$(cd "$HERE/../.." && pwd -P)"
CP="$HERE/codex-profiles.sh"
AGY="$REPO/scripts/t3/antigravity-profiles.sh"
. "$REPO/scripts/lib/prim.sh" || exit 1
T="$(tmpdir)" || exit 1
T="$(cd "$T" && pwd -P)"
trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL $1"; }
expect_ok()   { local n="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$n"; else bad "$n"; fi; }
expect_fail() { local n="$1"; shift; if "$@" >/dev/null 2>&1; then bad "$n"; else ok "$n"; fi; }
expect_eq()   { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got: $2 want: $3)"; fi; }
mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; } # gnu-ok: BSD fallback on the same line

[ -f "$CP" ] || { bad "codex-profiles.sh exists"; echo "pass=$PASS fail=$FAIL"; exit 1; }

export HOME="$T/home"
export CODEX_HOME="$HOME/.codex"
P="$HOME/.claude/plugins"
mkdir -p "$P" "$T/mp/.claude-plugin"
mkskill() { mkdir -p "$1"; printf -- '---\nname: %s\ndescription: x\n---\n# skill\n' "$(basename "$1")" > "$1/SKILL.md"; }

mkskill "$T/plug/a/skills/a1"; mkskill "$T/plug/a/skills/a2"
mkskill "$T/plug/c/skills/taste-skill"
sed -i.bak 's/^name: taste-skill$/name: design-taste-frontend/' "$T/plug/c/skills/taste-skill/SKILL.md" && rm -f "$T/plug/c/skills/taste-skill/SKILL.md.bak"
mkdir -p "$T/plug/c/skills/taste-skill/scripts" "$T/plug/c/.claude-plugin"
cat > "$T/plug/c/skills/taste-skill/scripts/note.md" <<'NOTE'
run ${CLAUDE_PLUGIN_ROOT}/skills/taste-skill/scripts/gate.mjs then $CLAUDE_SKILL_DIR/x
NOTE
printf '{"name":"c","skills":"./skills/"}\n' > "$T/plug/c/.claude-plugin/plugin.json"
mkskill "$T/plug/h/higgsfield-generate"; mkskill "$T/plug/h/higgsfield-faceless-video"; mkskill "$T/plug/h/higgsfield-video-explainer"
cat > "$T/mp/.claude-plugin/marketplace.json" <<'JSON'
{"name":"mp","plugins":[{"name":"h","skills":["./higgsfield-generate","./higgsfield-faceless-video","./higgsfield-video-explainer"]}]}
JSON
printf '{"mp":{"installLocation":"%s"}}\n' "$T/mp" > "$P/known_marketplaces.json"
jq -n --arg r "$T/plug" '{version:2,plugins:({a:"a",c:"c",h:"h"} | to_entries | map({key:(.key+"@mp"), value:[{scope:"user",installPath:($r+"/"+.value),version:"1"}]}) | from_entries)}' > "$P/installed_plugins.json"
printf '{"profiles":{"design":{"enable":["a@mp","c@mp","h@mp"]},"creative":{"enable":["a@mp","c@mp","h@mp"]}}}\n' > "$T/plugin-profiles.json"

git init -q "$T/pinsrc" || exit 1
mkskill "$T/pinsrc/skills/gemini-frontend-design"
git -C "$T/pinsrc" add -A
git -C "$T/pinsrc" -c user.name=t -c user.email=t@example.invalid commit -q -m pin || exit 1
PIN="$(git -C "$T/pinsrc" rev-parse HEAD)"
jq -n --arg repo "file://$T/pinsrc" --arg c "$PIN" '{profiles:{
  design:{resolve:"addon",fromProfiles:["design"],localSkills:[{path:"scripts/t3/agy-skills/skills",include:["gemini-prompting"]}]},
  creative:{resolve:"addon",fromProfiles:["design"],pinnedSkills:[{repo:$repo,commit:$c,path:"skills",include:["gemini-frontend-design"],license:"Apache-2.0"}]}}}' > "$T/agy-registry.json"

mkdir -p "$CODEX_HOME/skills/.system/imagegen" "$CODEX_HOME/skills/userskill" "$CODEX_HOME/plugins/cache"
printf '[plugins."himmel-ops@himmel"]\nenabled = true\n' > "$CODEX_HOME/config.toml"
printf '{}\n' > "$CODEX_HOME/hooks.json"
printf 'fixture, never a real credential\n' > "$CODEX_HOME/auth.json"
printf '# skill\n' > "$CODEX_HOME/skills/userskill/SKILL.md"

cat > "$T/codex-reg.json" <<'JSON'
{"profiles":{
 "design":{"fromAgy":"design","dropSkills":["gemini-prompting","higgsfield-generate","higgsfield-faceless-video"],
   "localSkills":[{"path":"scripts/codex/profile-skills/skills","include":["gpt-prompting"]}],
   "mcpServers":{"context7":{"url":"https://mcp.context7.com/mcp"},"shadcn":{"command":"npx","args":["-y","shadcn@4.21.0","mcp"]}}},
 "creative":{"fromAgy":"creative","localSkills":[{"path":"scripts/codex/profile-skills/skills","include":["gpt-prompting"]}]}}}
JSON

export T3_CP_REGISTRY="$T/codex-reg.json"
export T3_CP_AGY_PROFILES="$AGY"
export T3_AP_REGISTRY="$T/agy-registry.json"
export T3_AP_PLUGIN_PROFILES="$T/plugin-profiles.json"
N=0
fresh() { N=$((N+1)); export HIMMEL_CODEX_PROFILE_ROOT="$T/pr-$N" T3CODE_HOME="$T/t3-$N" HIMMEL_AGY_SKILL_CACHE="$T/cache-$N"; H="$HIMMEL_CODEX_PROFILE_ROOT/design"; }
names_in() { find "$1" -mindepth 1 -maxdepth 1 ! -name '.*' -type d ! -type l -exec basename {} \; | LC_ALL=C sort | tr '\n' ' '; }

fresh
out="$(bash "$CP" --list 2>&1)"; rc=$?
expect_eq "1 list exits 0" "$rc" 0
expect_eq "1 list prints the profiles, one per line" "$out" "$(printf 'design\ncreative')"
bash "$CP" --list --profile design >/dev/null 2>&1; expect_eq "1 list takes no --profile" "$?" 2
bash "$CP" --bogus >/dev/null 2>&1; expect_eq "1 unknown option exits 2" "$?" 2
bash "$CP" --apply --check >/dev/null 2>&1; expect_eq "1 two modes exit 2" "$?" 2
jq '.profiles.relay = .profiles.design' "$T/codex-reg.json" > "$T/reg-relay.json"
T3_CP_REGISTRY="$T/reg-relay.json" bash "$CP" --list >/dev/null 2>&1; expect_eq "1 a profile named relay exits 2" "$?" 2
jq '.profiles.design_relay = .profiles.design' "$T/codex-reg.json" > "$T/reg-relay2.json"
T3_CP_REGISTRY="$T/reg-relay2.json" bash "$CP" --list >/dev/null 2>&1; expect_eq "1 a profile ending _relay exits 2" "$?" 2
jq '.profiles.operator = .profiles.design' "$T/codex-reg.json" > "$T/reg-denied.json"
T3_CP_REGISTRY="$T/reg-denied.json" bash "$CP" --list >/dev/null 2>&1; expect_eq "1 a denied role name exits 2" "$?" 2
printf '{"profiles":[]}' > "$T/reg-bad.json"
T3_CP_REGISTRY="$T/reg-bad.json" bash "$CP" --list >/dev/null 2>&1; expect_eq "1 a malformed registry exits 2" "$?" 2

fresh
out="$(bash "$CP" --dry-run --profile design 2>&1)"; rc=$?
expect_eq "2 dry-run exits 0" "$rc" 0
expect_ok "2 dry-run names the home" grep -qF "$H" <<<"$out"
expect_ok "2 dry-run lists gpt-prompting" grep -q "gpt-prompting" <<<"$out"
expect_ok "2 dry-run lists a1" grep -q "a1" <<<"$out"
expect_ok "2 dry-run writes nothing" test ! -e "$HIMMEL_CODEX_PROFILE_ROOT"
bash "$CP" --check --profile design >/dev/null 2>&1; expect_eq "2 check before apply exits 1" "$?" 1
expect_ok "2 check names NOT OK" grep -q "^NOT OK codex_design" <(bash "$CP" --check --profile design 2>&1)
jq '.profiles.design.requireSkills = ["absent-skill"]' "$T3_CP_REGISTRY" > "$T/reg-req.json"
out="$(T3_CP_REGISTRY="$T/reg-req.json" bash "$CP" --check --profile design 2>/dev/null)"; rc=$?
expect_eq "2 an unprovisioned home whose skills do not resolve is not ready, not an error" "$rc:$out" "1:NOT OK codex_design; home missing"
T3_CP_REGISTRY="$T/reg-req.json" bash "$CP" --apply --profile design >/dev/null 2>&1; expect_eq "2 apply still fails on the missing skill" "$?" 2

fresh
out="$(bash "$CP" --apply --profile design 2>&1)"; rc=$?
expect_eq "3 apply exits 0" "$rc" 0
expect_eq "3 home is mode 700" "$(mode_of "$H")" 700
expect_eq "3 generated skills = the Antigravity design set minus the dropped plus gpt-prompting" "$(names_in "$H/skills")" "a1 a2 gpt-prompting higgsfield-video-explainer taste-skill "
expect_ok "3 gemini-prompting is not carried" test ! -e "$H/skills/gemini-prompting"
expect_ok "3 the dropped CLI skills are not carried" test ! -e "$H/skills/higgsfield-generate" -a ! -e "$H/skills/higgsfield-faceless-video"
expect_ok "3 gpt-prompting is a real directory" test -f "$H/skills/gpt-prompting/SKILL.md" -a ! -L "$H/skills/gpt-prompting"
expect_eq "3 a base skill entry is linked" "$(readlink "$H/skills/userskill")" "$CODEX_HOME/skills/userskill"
expect_ok "3 the base .system skill dir is not linked" test ! -e "$H/skills/.system"
for e in config.toml hooks.json plugins; do
    expect_eq "3 $e links to the base" "$(readlink "$H/$e")" "$CODEX_HOME/$e"
done
expect_ok "3 no auth.json in the profile home" test ! -e "$H/auth.json" -a ! -L "$H/auth.json"
expect_eq "3 no hooks directory and no hooks file of its own" "$(find "$H" -maxdepth 2 \( -iname 'hooks*' \) ! -type l | wc -l | tr -d ' ')" 0
expect_ok "3 CLAUDE_PLUGIN_ROOT is rewritten to the home" grep -qF "run $H/skills/taste-skill/scripts/gate.mjs then $H/skills/taste-skill/x" "$H/skills/taste-skill/scripts/note.md"
expect_ok "3 no CLAUDE_PLUGIN_ROOT remains" test -z "$(grep -rl CLAUDE_PLUGIN_ROOT "$H/skills" 2>/dev/null)"
expect_ok "3 the source skill is untouched" grep -q 'CLAUDE_PLUGIN_ROOT' "$T/plug/c/skills/taste-skill/scripts/note.md"
expect_ok "3 the other profile's home is not created" test ! -e "$HIMMEL_CODEX_PROFILE_ROOT/creative"
expect_ok "3 the base home is untouched (no new entry)" test "$(find "$CODEX_HOME" -mindepth 1 -maxdepth 1 -exec basename {} \; | LC_ALL=C sort | tr '\n' ' ')" = "auth.json config.toml hooks.json plugins skills "

out="$(bash "$CP" --check --profile design 2>&1)"; rc=$?
expect_eq "4 check after apply exits 0" "$rc" 0
expect_eq "4 check prints exactly OK codex_design" "$out" "OK codex_design"
bash "$CP" --check --profile design --profile design >/dev/null 2>&1; expect_eq "4 check twice names the profile once" "$?" 0
printf 'edited\n' >> "$H/skills/gpt-prompting/SKILL.md"
bash "$CP" --check --profile design >/dev/null 2>&1; expect_eq "4 check fails on an edited generated skill" "$?" 1
bash "$CP" --apply --profile design >/dev/null 2>&1
bash "$CP" --check --profile design >/dev/null 2>&1; expect_eq "4 apply repairs the edited skill" "$?" 0
mkdir "$H/skills/stale-skill"; printf 'x\n' > "$H/skills/stale-skill/SKILL.md"
bash "$CP" --check --profile design >/dev/null 2>&1; expect_eq "4 check fails on a stale generated skill" "$?" 1
bash "$CP" --apply --profile design >/dev/null 2>&1
expect_ok "4 apply removes the stale generated skill" test ! -e "$H/skills/stale-skill"
expect_ok "4 apply keeps the base links" test -L "$H/skills/userskill"
rm "$H/config.toml"
bash "$CP" --check --profile design >/dev/null 2>&1; expect_eq "4 check fails when the config.toml link is gone" "$?" 1
bash "$CP" --apply --profile design >/dev/null 2>&1
bash "$CP" --check --profile design >/dev/null 2>&1; expect_eq "4 apply restores the config.toml link" "$?" 0
ln -s "$CODEX_HOME/auth.json" "$H/auth.json"
bash "$CP" --check --profile design >/dev/null 2>&1; expect_eq "4 check fails on an auth.json link in the home" "$?" 1
rm "$H/auth.json"
mkdir -p "$CODEX_HOME/skills/newskill"; printf '# s\n' > "$CODEX_HOME/skills/newskill/SKILL.md"
bash "$CP" --check --profile design >/dev/null 2>&1; expect_eq "4 check fails when a base skill has no link yet" "$?" 1
out="$(bash "$CP" --apply --profile design 2>&1)"
expect_ok "4 apply links the new base skill" test -L "$H/skills/newskill"
expect_ok "4 second apply reports UNCHANGED" grep -q "^UNCHANGED" <<<"$(bash "$CP" --apply --profile design 2>&1)"
rm -rf "$CODEX_HOME/skills/newskill"
bash "$CP" --check --profile design >/dev/null 2>&1; expect_eq "4 check fails on a dangling base skill link" "$?" 1
bash "$CP" --apply --profile design >/dev/null 2>&1
expect_ok "4 apply removes the dangling link" test ! -e "$H/skills/newskill" -a ! -L "$H/skills/newskill"

fresh
out="$(bash "$CP" --instance design 2>&1)"; rc=$?
expect_eq "5 instance exits 0" "$rc" 0
expect_eq "5 instance homePath" "$(printf '%s' "$out" | jq -r .homePath)" "$H"
want="-c 'mcp_servers.context7.url=\"https://mcp.context7.com/mcp\"' -c 'mcp_servers.shadcn.command=\"npx\"' -c 'mcp_servers.shadcn.args=[\"-y\",\"shadcn@4.21.0\",\"mcp\"]'"
expect_eq "5 instance launchArgs line is exact" "$(printf '%s' "$out" | jq -r .launchArgs)" "$want"
expect_eq "5 instance carries homePath, shadowHomePath and launchArgs" "$(printf '%s' "$out" | jq -c 'keys')" '["homePath","launchArgs","shadowHomePath"]'
expect_eq "5 the shadow home is the T3 provider state of this instance" "$(printf '%s' "$out" | jq -r .shadowHomePath)" "$T3CODE_HOME/userdata/providers/codex/codex_design/shadow"
expect_ok "5 instance writes nothing" test ! -e "$HIMMEL_CODEX_PROFILE_ROOT"
expect_eq "5 a profile with no MCP servers has empty launchArgs" "$(bash "$CP" --instance creative | jq -r .launchArgs)" ""
bash "$CP" --instance nope >/dev/null 2>&1; expect_eq "5 instance of an unknown profile exits 2" "$?" 2
bash "$CP" --instance >/dev/null 2>&1; expect_eq "5 instance needs a profile" "$?" 2

fresh
bash "$CP" --apply --profile creative >"$T/cr.out" 2>"$T/cr.err"; rc=$?
expect_eq "6 apply of a profile with an unfetched pin exits 2" "$rc" 2
expect_ok "6 the message names the Antigravity apply that fetches it" grep -q "antigravity-profiles.sh --apply --profile creative" "$T/cr.err"
expect_ok "6 nothing was written" test ! -e "$HIMMEL_CODEX_PROFILE_ROOT/creative"
out="$(bash "$CP" --check --profile creative 2>&1)"; rc=$?
expect_eq "6 check of an unfetched pin exits 1" "$rc" 1
expect_ok "6 check names the pin" grep -q "NOT OK codex_creative.*pinned" <<<"$out"

fresh
mkskill "$T3CODE_HOME/userdata/providers/codex/other/shadow/skills/leak"
jq -n --arg r "$T3CODE_HOME/userdata/providers/codex/other/shadow" '{version:2,plugins:{"leak@mp":[{scope:"user",installPath:$r,version:"1"}]}}' > "$T/installed-leak.json"
cp "$P/installed_plugins.json" "$T/installed-orig.json"
cp "$T/installed-leak.json" "$P/installed_plugins.json"
printf '{"profiles":{"design":{"enable":["leak@mp"]}}}\n' > "$T/pp-leak.json"
T3_AP_PLUGIN_PROFILES="$T/pp-leak.json" bash "$CP" --apply --profile design >/dev/null 2>"$T/leak.err"; rc=$?
expect_eq "7 a skill under providers/codex exits 3" "$rc" 3
expect_ok "7 the refusal says REFUSED" grep -q REFUSED "$T/leak.err"
expect_ok "7 nothing was written" test ! -e "$HIMMEL_CODEX_PROFILE_ROOT"
mkskill "$CODEX_HOME/leakplug/skills/leak2"
jq -n --arg r "$CODEX_HOME/leakplug" '{version:2,plugins:{"leak@mp":[{scope:"user",installPath:$r,version:"1"}]}}' > "$P/installed_plugins.json"
T3_AP_PLUGIN_PROFILES="$T/pp-leak.json" bash "$CP" --apply --profile design >/dev/null 2>&1; expect_eq "7 a skill under the base Codex home exits 3" "$?" 3
rm -rf "$CODEX_HOME/leakplug"
cp "$T/installed-orig.json" "$P/installed_plugins.json"

fresh
export T3_CP_AGY_PROFILES="$T/agy-fail.sh"
printf '#!/usr/bin/env bash\necho boom >&2\nexit 2\n' > "$T/agy-fail.sh"
bash "$CP" --apply --profile design >/dev/null 2>"$T/af.err"; rc=$?
expect_eq "8 a failing Antigravity resolve exits 2" "$rc" 2
expect_ok "8 nothing was written" test ! -e "$HIMMEL_CODEX_PROFILE_ROOT"
export T3_CP_AGY_PROFILES="$AGY"
printf '{"profiles":{"design":{"fromAgy":"nope","localSkills":[]}}}' > "$T/reg-nofrom.json"
T3_CP_REGISTRY="$T/reg-nofrom.json" bash "$CP" --apply --profile design >/dev/null 2>&1; expect_eq "8 an unknown fromAgy profile exits 2" "$?" 2
printf '{"profiles":{"design":{"fromAgy":"design","localSkills":[{"path":"../x","include":["y"]}]}}}' > "$T/reg-dots.json"
T3_CP_REGISTRY="$T/reg-dots.json" bash "$CP" --apply --profile design >/dev/null 2>&1; expect_eq "8 a local skills path with .. exits 2" "$?" 2
printf '{"profiles":{"design":{"fromAgy":"design","mcpServers":{"bad name":{"url":"https://x"}}}}}' > "$T/reg-mcp.json"
T3_CP_REGISTRY="$T/reg-mcp.json" bash "$CP" --apply --profile design >/dev/null 2>&1; expect_eq "8 an MCP server name that is not a bare key exits 2" "$?" 2
printf '{"profiles":{"design":{"fromAgy":"design","mcpServers":{"ok":{"command":"it'"'"'s"}}}}}' > "$T/reg-mcp2.json"
T3_CP_REGISTRY="$T/reg-mcp2.json" bash "$CP" --instance design >/dev/null 2>&1; expect_eq "8 an MCP value with a single quote exits 2" "$?" 2
HIMMEL_CODEX_PROFILE_ROOT="$T/with space" bash "$CP" --apply --profile design >/dev/null 2>&1; expect_eq "8 a profile root with a space exits 2" "$?" 2
bash "$CP" --apply --profile nope >/dev/null 2>&1; expect_eq "8 an unknown --profile exits 2" "$?" 2

mkdir -p "$T/bin"
cat > "$T/bin/codex" <<'STUB'
#!/usr/bin/env bash
[ "${1:-}" = debug ] && [ "${2:-}" = prompt-input ] || { echo "stub codex: unexpected args: $*" >&2; exit 2; }
printf '%s\n' "$PWD" >> "${STUB_CWD_LOG:?}"
skills="${CODEX_HOME:?}/skills"
[ -n "${STUB_BUDGET:-}" ] && printf 'Host skills omitted: skills context budget was exceeded\n' >&2
{
  printf '<skills_instructions>\n### Available skills\n'
  for d in "$skills"/*/; do
      [ -f "${d}SKILL.md" ] || continue
      n="$(basename "$d")"
      case " ${STUB_HIDE:-} " in *" $n "*) continue ;; esac
      ln="$(awk -F': ' '/^name:/ { print $2; exit }' "${d}SKILL.md")"
      printf -- '- %s: (file: x/%s/SKILL.md)\n' "${ln:-$n}" "$n"
  done
  if grep -q 'himmel-ops@himmel' "$CODEX_HOME/config.toml" 2>/dev/null; then
      for d in "${STUB_REPO:?}"/marketplace/plugins/himmel-ops/skills/*/; do
          n="$(basename "$d")"
          case " ${STUB_HIDE:-} " in *" $n "*) continue ;; esac
          printf -- '- himmel-ops:%s: (file: x/%s/SKILL.md)\n' "$n" "$n"
      done
  fi
  printf '</skills_instructions>\n'
} | jq -Rs '[{role:"developer",content:[{type:"input_text",text:.}]}]'
STUB
chmod +x "$T/bin/codex"
fresh
bash "$CP" --apply --profile design >/dev/null 2>&1
mkdir -p "$T3CODE_HOME/userdata"
jq -n --argjson c "$(bash "$CP" --instance design)" '{providerInstances:{codex_design:{driver:"codex",enabled:true,config:$c}}}' > "$T3CODE_HOME/userdata/settings.json"
export STUB_CWD_LOG="$T/cwd.log" STUB_REPO="$REPO"; : > "$STUB_CWD_LOG"
out="$(PATH="$T/bin:$PATH" bash "$CP" --smoke --profile design 2>&1)"; rc=$?
expect_eq "9 smoke exits 0 on a good profile" "$rc" 0
for k in home skills isolation hooks auth instance mcp; do
    expect_ok "9 smoke PASS $k" grep -q "^PASS $k" <<<"$out"
done
expect_ok "9 smoke runs from the repo root" grep -qxF "$REPO" "$STUB_CWD_LOG"
out="$(STUB_HIDE=a1 PATH="$T/bin:$PATH" bash "$CP" --smoke --profile design 2>&1)"; rc=$?
expect_eq "9 smoke exits 1 when a profile skill is missing from the list" "$rc" 1
expect_ok "9 smoke names the missing skill" grep -q "^FAIL skills.*a1" <<<"$out"
out="$(STUB_BUDGET=1 PATH="$T/bin:$PATH" bash "$CP" --smoke --profile design 2>&1)"; rc=$?
expect_eq "9 smoke exits 1 on a budget-omission warning" "$rc" 1
expect_ok "9 smoke names the budget warning" grep -q "^FAIL skills.*budget" <<<"$out"
mkdir -p "$T/bin3"
for dir in /usr/bin /bin; do
    for tp in "$dir"/*; do
        [ -x "$tp" ] || continue
        tool="$(basename "$tp")"
        [ "$tool" != codex ] || continue
        [ -e "$T/bin3/$tool" ] || ln -s "$tp" "$T/bin3/$tool"
    done
done
tp="$(command -v jq)"; [ -e "$T/bin3/jq" ] || ln -s "$tp" "$T/bin3/jq"
out="$(PATH="$T/bin3" bash "$CP" --smoke --profile design 2>&1)"; rc=$?
expect_eq "9 smoke without a codex binary exits 1" "$rc" 1
expect_ok "9 smoke names the missing codex binary" grep -q "^FAIL skills: no codex binary" <<<"$out"
jq -n --arg h "$H" '{providerInstances:{codex_design:{driver:"codex",enabled:true,config:{homePath:$h,launchArgs:"-c old=1"}}}}' > "$T3CODE_HOME/userdata/settings.json"
out="$(PATH="$T/bin:$PATH" bash "$CP" --smoke --profile design 2>&1)"; rc=$?
expect_eq "9 smoke with a stale launchArgs exits 1" "$rc" 1
expect_ok "9 smoke FAILs the instance on stale launchArgs" grep -q "^FAIL instance" <<<"$out"
jq -n --arg h "$H" --arg a "$(bash "$CP" --instance design | jq -r .launchArgs)" '{providerInstances:{codex_design:{driver:"codex",enabled:true,config:{homePath:$h,launchArgs:$a}}}}' > "$T3CODE_HOME/userdata/settings.json"
out="$(PATH="$T/bin:$PATH" bash "$CP" --smoke --profile design 2>&1)"; rc=$?
expect_eq "9 smoke with an instance that has no shadowHomePath exits 1" "$rc" 1
expect_ok "9 smoke FAILs the instance without a shadow home" grep -q "^FAIL instance" <<<"$out"
expect_ok "9 smoke says how to sign in" grep -q "^NOTE login: codex_design is not signed in.*codex login" <<<"$out"
mkdir -p "$T3CODE_HOME/userdata/providers/codex/codex_design/shadow"; : > "$T3CODE_HOME/userdata/providers/codex/codex_design/shadow/auth.json"
out="$(PATH="$T/bin:$PATH" bash "$CP" --smoke --profile design 2>&1)"
expect_ok "9 smoke notes a sign-in once the shadow has an auth.json" grep -q "^NOTE login: codex_design has a sign-in" <<<"$out"
rm -rf "$T3CODE_HOME/userdata/providers"
rm "$T3CODE_HOME/userdata/settings.json"
out="$(PATH="$T/bin:$PATH" bash "$CP" --smoke --profile design 2>&1)"; rc=$?
expect_eq "9 smoke without the T3 instance exits 1" "$rc" 1
expect_ok "9 smoke FAILs the instance" grep -q "^FAIL instance" <<<"$out"
fresh
out="$(PATH="$T/bin:$PATH" bash "$CP" --smoke --profile design 2>&1)"; rc=$?
expect_eq "9 smoke before apply exits 1" "$rc" 1
expect_ok "9 smoke FAILs the home" grep -q "^FAIL home" <<<"$out"

fresh
for bad_name in .. . .hidden; do
    jq --arg n "$bad_name" '.profiles[$n] = .profiles.design' "$T/codex-reg.json" > "$T/reg-dots2.json"
    T3_CP_REGISTRY="$T/reg-dots2.json" bash "$CP" --list >/dev/null 2>&1; expect_eq "10 a profile named '$bad_name' exits 2" "$?" 2
done
jq '.profiles.design.mcpServers.context7.url = null' "$T/codex-reg.json" > "$T/reg-null.json"
T3_CP_REGISTRY="$T/reg-null.json" bash "$CP" --list >/dev/null 2>&1; expect_eq "10 a null MCP url exits 2" "$?" 2
jq '.profiles.design.mcpServers.shadcn.args = ["x", null]' "$T/codex-reg.json" > "$T/reg-null2.json"
T3_CP_REGISTRY="$T/reg-null2.json" bash "$CP" --list >/dev/null 2>&1; expect_eq "10 a null MCP arg exits 2" "$?" 2

fresh
ln -s "$T/home/.claude/plugins/known_marketplaces.json" "$T/plug/a/skills/a1/link"
bash "$CP" --apply --profile design >/dev/null 2>"$T/sl.err"; rc=$?
expect_eq "10 a skill holding a symlink exits 3" "$rc" 3
expect_ok "10 the refusal names the symlink" grep -q "holds a symlink" "$T/sl.err"
expect_ok "10 nothing was written" test ! -e "$HIMMEL_CODEX_PROFILE_ROOT"
out="$(bash "$CP" --check --profile design 2>/dev/null)"; rc=$?
expect_eq "10 check of a never-applied profile with a symlinked skill is NOT OK, not a stop" "$rc:$out" "1:NOT OK codex_design; home missing"
rm "$T/plug/a/skills/a1/link"

fresh
bash "$CP" --apply --profile design >/dev/null 2>&1
mv "$CODEX_HOME/hooks.json" "$T/hooks.keep"
bash "$CP" --apply --profile design >/dev/null 2>&1; expect_eq "11 apply drops the link when the base lost the file" "$?" 0
expect_ok "11 and the link is gone" test ! -e "$H/hooks.json" -a ! -L "$H/hooks.json"
printf 'own\n' > "$H/hooks.json"
bash "$CP" --apply --profile design >/dev/null 2>"$T/rf.err"; expect_eq "11 apply refuses a real hooks.json the base lacks: rc 2" "$?" 2
expect_ok "11 and names it" grep -q "not in the base home" "$T/rf.err"
bash "$CP" --check --profile design >/dev/null 2>&1; expect_eq "11 and check agrees: rc 1" "$?" 1
rm -f "$H/hooks.json"; mv "$T/hooks.keep" "$CODEX_HOME/hooks.json"

fresh
bash "$CP" --apply --profile design >/dev/null 2>&1
rm -rf "$CODEX_HOME/skills/userskill"
bash "$CP" --apply --profile design >/dev/null 2>&1
bash "$CP" --check --profile design >/dev/null 2>&1; expect_eq "10 check is OK after apply removed the link of a deleted base skill" "$?" 0
mkdir -p "$CODEX_HOME/skills/userskill"; printf '# skill\n' > "$CODEX_HOME/skills/userskill/SKILL.md"
bash "$CP" --apply --profile design >/dev/null 2>&1
mv "$CODEX_HOME/skills/userskill" "$T/userskill.away"; ln -s "$T/nowhere" "$CODEX_HOME/skills/userskill"
bash "$CP" --apply --profile design >/dev/null 2>&1
bash "$CP" --check --profile design >/dev/null 2>&1; expect_eq "10 check is OK after apply with a dangling base skill link" "$?" 0
rm "$CODEX_HOME/skills/userskill"; mv "$T/userskill.away" "$CODEX_HOME/skills/userskill"

fresh
bash "$CP" --apply --profile design >/dev/null 2>&1
mv "$CODEX_HOME/hooks.json" "$T/hooks.away"
out="$(bash "$CP" --check --profile design 2>&1)"; rc=$?
expect_eq "10 check fails when the home links a file the base lacks" "$rc" 1
expect_ok "10 check names the file" grep -q "hooks.json is in the profile home but not in the base home" <<<"$out"
bash "$CP" --apply --profile design >/dev/null 2>&1
bash "$CP" --check --profile design >/dev/null 2>&1; expect_eq "10 apply removes the link and check is OK again" "$?" 0
mv "$T/hooks.away" "$CODEX_HOME/hooks.json"

fresh
jq '.profiles.design.requireSkills = ["nope-skill"]' "$T/codex-reg.json" > "$T/reg-req1.json"
T3_CP_REGISTRY="$T/reg-req1.json" bash "$CP" --check --profile design >/dev/null 2>"$T/rq.err"; expect_eq "12 a required skill the profile does not resolve, home never applied: check rc 1" "$?" 1
expect_ok "12 and names it" grep -q "required skill 'nope-skill'" "$T/rq.err"
T3_CP_REGISTRY="$T/reg-req1.json" bash "$CP" --apply --profile design >/dev/null 2>&1; expect_eq "12 apply refuses too: rc 2" "$?" 2
expect_ok "12 and writes nothing" test ! -e "$HIMMEL_CODEX_PROFILE_ROOT"
jq '.profiles.design.requireSkills = ["a1", "gpt-prompting"] | .profiles.design.requireSkills += ["bad name"]' "$T/codex-reg.json" > "$T/reg-req2.json"
T3_CP_REGISTRY="$T/reg-req2.json" bash "$CP" --list >/dev/null 2>&1; expect_eq "12 a requireSkills entry that is not a skill name: rc 2" "$?" 2
jq '.profiles.design.requireSkills = ["a1", "gpt-prompting"]' "$T/codex-reg.json" > "$T/reg-req3.json"
T3_CP_REGISTRY="$T/reg-req3.json" bash "$CP" --apply --profile design >/dev/null 2>&1; expect_eq "12 apply with every required skill resolved: rc 0" "$?" 0
T3_CP_REGISTRY="$T/reg-req3.json" bash "$CP" --check --profile design >/dev/null 2>&1; expect_eq "12 check is OK" "$?" 0
T3_CP_REGISTRY="$T/reg-req1.json" bash "$CP" --check --profile design >/dev/null 2>&1; expect_eq "12 a required skill the profile does not resolve, home applied: check rc 2" "$?" 2
rm -rf "$H/skills/a1"
out="$(T3_CP_REGISTRY="$T/reg-req3.json" bash "$CP" --check --profile design 2>&1)"; rc=$?
expect_eq "12 a required skill missing from the home: check rc 1" "$rc" 1
expect_ok "12 and names it" grep -q "skill a1 missing" <<<"$out"
jq -e '.profiles.creative.requireSkills == ["cook","gpt-prompting","higgsfield-generate","higgsfield-faceless-video","higgsfield-prompting"] and (.profiles.design.requireSkills | index("higgsfield-generate") != null and index("higgsfield-faceless-video") != null and index("higgsfield-prompting") != null and index("gpt-prompting") != null)' "$HERE/codex-profiles.json" >/dev/null 2>&1
expect_eq "12 the shipped registry requires cook, the Higgsfield skills (including higgsfield-prompting) and gpt-prompting" "$?" 0
jq -e '[.profiles[].dropSkills[]] | all(.[]; startswith("higgsfield") | not)' "$HERE/codex-profiles.json" >/dev/null 2>&1
expect_eq "12 the shipped registry drops no Higgsfield skill" "$?" 0

fresh
mkdir -p "$T/plug/c/skills/taste-skill/.git"; printf 'ref: x\n' > "$T/plug/c/skills/taste-skill/.git/HEAD"
bash "$CP" --apply --profile design >/dev/null 2>&1; expect_eq "13 apply of a skill that carries git metadata: rc 0" "$?" 0
expect_ok "13 the copy drops the .git directory" test ! -e "$H/skills/taste-skill/.git"
expect_ok "13 and keeps the skill" test -f "$H/skills/taste-skill/SKILL.md"
bash "$CP" --check --profile design >/dev/null 2>&1; expect_eq "13 check is OK" "$?" 0
rm -rf "$T/plug/c/skills/taste-skill/.git"

fresh
bash "$CP" --apply --profile design >/dev/null 2>&1
mkdir "$H/skills/a1/.in_use"
out="$(bash "$CP" --check --profile design 2>&1)"; rc=$?
expect_eq "15 check ignores an empty .in_use dir Claude Code adds inside a skill" "$rc:$out" "0:OK codex_design"
expect_ok "15 apply leaves a skill with only an .in_use dir UNCHANGED" grep -qxF "UNCHANGED $H/skills/a1" <<<"$(bash "$CP" --apply --profile design 2>&1)"
printf 'edited\n' >> "$H/skills/a1/SKILL.md"
bash "$CP" --check --profile design >/dev/null 2>&1; expect_eq "15 check still fails on a real difference beside the .in_use dir" "$?" 1

expect_ok "14 every shipped profile has a purpose, and every hand one is uiProfile" jq -e '.profiles | all(.[]; (.purpose | type == "string" and length > 0) and (.generated == true or .uiProfile == true))' "$HERE/codex-profiles.json"
out="$(T3_CP_REGISTRY="$HERE/codex-profiles.json" bash "$CP" --purposes 2>&1)"; rc=$?
expect_eq "14 --purposes exits 0" "$rc" 0
expect_eq "14 --purposes maps every shipped profile to its purpose" "$(printf '%s' "$out" | jq -cS .)" "$(jq -cS '.profiles | map_values(.purpose)' "$HERE/codex-profiles.json")"
for bad_field in '.purpose = ""' '.purpose = "a|b"' '.uiProfile = "yes"'; do
    jq ".profiles.design |= ($bad_field)" "$HERE/codex-profiles.json" > "$T/reg-purpose.json"
    T3_CP_REGISTRY="$T/reg-purpose.json" bash "$CP" --purposes >/dev/null 2>&1
    expect_eq "14 --purposes refuses $bad_field" "$?" 2
done

FR="$T/repo"
mkdir -p "$FR/scripts/codex" "$FR/scripts/t3/lib" "$FR/scripts/lanes"
cp "$CP" "$FR/scripts/codex/"; cp -R "$HERE/profile-skills" "$FR/scripts/codex/"
cp -R "$REPO/scripts/lib" "$FR/scripts/lib"; cp "$REPO/scripts/chokepoints.json" "$FR/scripts/"
cp "$REPO/scripts/t3/antigravity-profiles.json" "$FR/scripts/t3/"
cp "$REPO/scripts/t3/lib/profile-skills.sh" "$FR/scripts/t3/lib/"
FCP="$FR/scripts/codex/codex-profiles.sh"
mkdir -p "$T/plug/dna/.claude-plugin"; printf '{"name":"design-dna","skills":"./"}\n' > "$T/plug/dna/.claude-plugin/plugin.json"
mkskill "$T/plug/dna"; sed -i.bak 's/^name: dna$/name: design-dna/' "$T/plug/dna/SKILL.md" && rm -f "$T/plug/dna/SKILL.md.bak"
jq --arg r "$T/plug" '.plugins["design-dna@himmel"] = [{scope:"user",installPath:($r+"/dna"),version:"1"}]' "$T/installed-orig.json" > "$P/installed_plugins.json"
cat > "$FR/scripts/lanes/plugin-profiles.json" <<'JSON'
{"base":["a@mp"],"floor":[],"profiles":{"auditor":{"enable":["c@mp"]},"rooted":{"enable":["design-dna@himmel"]},"pinned":{"enable":[]}}}
JSON
jq -n --arg repo "file://$T/pinsrc" --arg c "$PIN" '
  def e($r): {generated:true,fromProfiles:[$r],resolve:"role",dropSkills:["gemini-prompting"],requireSkills:["gpt-prompting"],
      localSkills:[{path:"scripts/codex/profile-skills/skills",include:["gpt-prompting"]}],mcpServers:{}};
  {profiles:{
    auditor:(e("auditor") + {skillAllow:["a1"],allowPluginSkills:["c@mp"],sandbox:"read-only"}),
    rooted:e("rooted"),
    pinned:(e("pinned") + {pinnedSkills:[{repo:$repo,commit:$c,path:"skills",include:["gemini-frontend-design"],license:"Apache-2.0"}]})}}' > "$T/gen-reg.json"
printf '#!/usr/bin/env bash\necho called >> "%s"\nexit 2\n' "$T/agy.calls" > "$T/agy-record.sh"
export T3_CP_REGISTRY="$T/gen-reg.json" T3_CP_AGY_PROFILES="$T/agy-record.sh"
rm -f "$T/agy.calls"

fresh
bash "$FCP" --apply --profile auditor >"$T/g.out" 2>"$T/g.err"; rc=$?
expect_eq "20 fromProfiles without fromAgy applies" "$rc" 0
H2="$HIMMEL_CODEX_PROFILE_ROOT/auditor"
expect_eq "20 skills = the role set through skillAllow and allowPluginSkills, plus gpt-prompting" "$(names_in "$H2/skills")" "a1 gpt-prompting taste-skill "
expect_ok "20 antigravity-profiles.sh is never called" test ! -e "$T/agy.calls"
bash "$FCP" --check --profile auditor >/dev/null 2>"$T/g2.err"; expect_eq "20 check is OK after apply" "$?" 0
expect_eq "20 no unbound variable under set -u" "$(cat "$T/g.err" "$T/g2.err" | grep -c 'unbound variable')" 0
jq '.profiles.auditor.fromAgy = "design"' "$T/gen-reg.json" > "$T/gen-both.json"
T3_CP_REGISTRY="$T/gen-both.json" bash "$FCP" --list >/dev/null 2>&1; expect_eq "20 both fromAgy and fromProfiles exits 2" "$?" 2
jq 'del(.profiles.auditor.resolve)' "$T/gen-reg.json" > "$T/gen-nores.json"
T3_CP_REGISTRY="$T/gen-nores.json" bash "$FCP" --list >/dev/null 2>&1; expect_eq "20 fromProfiles without resolve exits 2" "$?" 2
expect_eq "21 read-only sandbox launch arg" "$(bash "$FCP" --instance auditor 2>/dev/null | jq -r .launchArgs)" "-c 'sandbox_mode=\"read-only\"'"
jq '.profiles.auditor.sandbox = "danger-full-access"' "$T/gen-reg.json" > "$T/gen-bad.json"
T3_CP_REGISTRY="$T/gen-bad.json" bash "$FCP" --list >/dev/null 2>&1; expect_eq "21 a sandbox other than read-only exits 2" "$?" 2
jq '.profiles.auditor.mcpServers = {"himmel-bus":{command:"npm",args:["--prefix","${HIMMEL_REPO}/x"]}}' "$T/gen-reg.json" > "$T/gen-repo.json"
expect_ok "21 the HIMMEL_REPO placeholder in an MCP arg is this checkout" grep -qF "[\"--prefix\",\"$FR/x\"]" <<<"$(T3_CP_REGISTRY="$T/gen-repo.json" bash "$FCP" --instance auditor 2>/dev/null | jq -r .launchArgs)"
for q in auditor rooted pinned; do
    expect_eq "22 no grant env in --instance $q" "$(bash "$FCP" --instance "$q" 2>/dev/null | jq -r 'has("environment") | tostring')" false
done
expect_eq "22 apply writes nothing under the checkout" "$(find "$FR" -path '*/auditor/*' | wc -l | tr -d ' ')" 0

fresh
out="$(bash "$FCP" --check --profile pinned 2>/dev/null)"; rc=$?
expect_eq "23 check of an unfetched pin exits 1" "$rc" 1
expect_ok "23 check names the Codex apply" grep -qF "pinned skill checkout not fetched (run: bash scripts/codex/codex-profiles.sh --apply --profile pinned)" <<<"$out"
bash "$FCP" --apply --profile pinned >/dev/null 2>"$T/pin.err"; expect_eq "23 apply fetches the pin" "$?" 0
expect_ok "23 the checkout is under the shared seam" test -d "$HIMMEL_AGY_SKILL_CACHE/pinsrc@$PIN"
bash "$FCP" --check --profile pinned >/dev/null 2>&1; expect_eq "23 the second check passes" "$?" 0
fresh
( unset HIMMEL_AGY_SKILL_CACHE; bash "$FCP" --apply --profile pinned >/dev/null 2>&1 )
expect_ok "24 without the seam the cache is under HOME" test -d "$HOME/.himmel/cache/agy-skills/pinsrc@$PIN"
expect_ok "24 the chokepoint registry lists HIMMEL_AGY_SKILL_CACHE on codex-profiles.sh" jq -e '."scripts/codex/codex-profiles.sh".seam_env_vars | index("HIMMEL_AGY_SKILL_CACHE") != null' "$REPO/scripts/chokepoints.json"

fresh
out="$(bash "$FCP" --check --profile rooted 2>&1)"
expect_ok "25 a never-applied root-skill profile is not ready, not an error" grep -q '^NOT OK codex_rooted' <<<"$out"
mkdir -p "$HIMMEL_CODEX_PROFILE_ROOT/rooted"
out="$(bash "$FCP" --check --profile rooted 2>&1)"; rc=$?
expect_eq "25 check before the link exits 1" "$rc" 1
expect_ok "25 check names the root link" grep -qF "root skill link missing or stale (run: bash scripts/codex/codex-profiles.sh --apply --profile rooted)" <<<"$out"
bash "$FCP" --apply --profile rooted >/dev/null 2>"$T/root.err"; expect_eq "25 apply exits 0" "$?" 0
expect_ok "25 apply links the root skill" test -L "$HIMMEL_AGY_SKILL_CACHE/plugin-roots/design-dna@himmel/design-dna"
expect_ok "25 and stages it" test -f "$HIMMEL_CODEX_PROFILE_ROOT/rooted/skills/design-dna/SKILL.md"
bash "$FCP" --check --profile rooted >/dev/null 2>&1; expect_eq "25 the second check passes" "$?" 0

fresh
mkskill "$HIMMEL_CODEX_PROFILE_ROOT/plugleak/skills/leak"
jq --arg r "$HIMMEL_CODEX_PROFILE_ROOT/plugleak" '.plugins["c@mp"][0].installPath = $r' "$P/installed_plugins.json" > "$T/inst-fence.json"
cp "$P/installed_plugins.json" "$T/installed-keep.json"; cp "$T/inst-fence.json" "$P/installed_plugins.json"
bash "$FCP" --apply --profile auditor >/dev/null 2>"$T/fence.err"; expect_eq "26 the Codex fence still runs after sourcing the lib: rc 3" "$?" 3
expect_ok "26 with the codex-profiles text" grep -q '^codex-profiles: REFUSED' "$T/fence.err"
cp "$T/installed-keep.json" "$P/installed_plugins.json"

expect_ok "27 the shipped hand entries keep fromAgy and carry no generated mark" jq -e '[.profiles.design, .profiles.creative] | all(.[]; has("fromAgy") and (has("generated") | not) and (has("fromProfiles") | not))' "$HERE/codex-profiles.json"
expect_ok "27 the shipped auditor and lane-review are generated and read-only" jq -e '[.profiles.auditor, .profiles["lane-review"]] | all(.[]; .generated == true and .sandbox == "read-only")' "$HERE/codex-profiles.json"

echo "pass=$PASS fail=$FAIL"
[ "$FAIL" = 0 ]
