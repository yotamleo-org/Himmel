#!/usr/bin/env bash
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
GEN="$HERE/antigravity-profiles.sh"
REAL_REGISTRY="$HERE/antigravity-profiles.json"
REAL_PLUGIN_PROFILES="$HERE/../lanes/plugin-profiles.json"
T="$(mktemp -d "${TMPDIR:-/tmp}/t3ap.XXXXXX")" || exit 1
T="$(cd "$T" && pwd -P)"
# shellcheck source=../lib/himmel-tmp.sh
. "$HERE/../lib/himmel-tmp.sh"
HT="" HT2=""
trap 'rm -rf "$T" "$HT" "$HT2"' EXIT
HT="$(himmel_tmp_mkdir t3ap-pw)" || { echo "no disk-backed himmel_tmp root"; exit 1; }
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL $1"; }
expect_ok()   { local n="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$n"; else bad "$n"; fi; }
expect_fail() { local n="$1"; shift; if "$@" >/dev/null 2>&1; then bad "$n"; else ok "$n"; fi; }
expect_eq()   { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got: $2 want: $3)"; fi; }
mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; } # gnu-ok: BSD fallback on the same line

export HOME="$T/home"
export HIMMEL_CONFIG_DIR="$T/himmel-conf"
P="$HOME/.claude/plugins"
mkdir -p "$P" "$T/mp/.claude-plugin"
mkskill() { mkdir -p "$1"; printf '# skill\n' > "$1/SKILL.md"; }

mkskill "$T/plug/a/skills/a1"; mkskill "$T/plug/a/skills/a2"
mkskill "$T/plug/b/skills/b1"; mkdir -p "$T/plug/b/.claude-plugin"
printf '{"name":"b","skills":"./skills/"}\n' > "$T/plug/b/.claude-plugin/plugin.json"
mkskill "$T/plug/g/.claude/skills/g1"; mkdir -p "$T/plug/g/.claude-plugin"
printf '{"name":"g","skills":"./.claude/skills/"}\n' > "$T/plug/g/.claude-plugin/plugin.json"
mkskill "$T/plug/c/skills/html"; mkskill "$T/plug/c/skills/design-artifact"; mkskill "$T/plug/c/skills/unlisted"
mkdir -p "$T/plug/c/.claude-plugin"
printf '{"name":"c","skills":["./skills/html","./skills/design-artifact"]}\n' > "$T/plug/c/.claude-plugin/plugin.json"
mkskill "$T/plug/d/higgsfield-generate"; mkskill "$T/plug/d/higgsfield-soul-id"; mkdir -p "$T/plug/d/notaskill"
mkskill "$T/plug/e-root"
mkdir -p "$T/plug/f"
cat > "$T/mp/.claude-plugin/marketplace.json" <<'JSON'
{"name":"mp","plugins":[
 {"name":"d","skills":["./higgsfield-generate","./higgsfield-soul-id"]},
 {"name":"e","skills":["./"]},
 {"name":"f"}
]}
JSON
cat > "$P/known_marketplaces.json" <<JSON
{"mp":{"installLocation":"$T/mp"}}
JSON
write_installed() {
    jq -n --arg r "$T/plug" '{version:2,plugins:(
      [{k:"a",p:"a"},{k:"b",p:"b"},{k:"c",p:"c"},{k:"d",p:"d"},{k:"e",p:"e-root"},{k:"f",p:"f"},{k:"g",p:"g"}]
      | map({key:(.k+"@mp"), value:[{scope:"user",installPath:($r+"/"+.p),version:"1"}]}) | from_entries)}' > "$P/installed_plugins.json"
}
write_installed
cat > "$T/plugin-profiles.json" <<'JSON'
{"profiles":{
 "design":{"enable":["a@mp","b@mp","c@mp","f@mp"]},
 "design-imagegen":{"enable":["d@mp","e@mp","a@mp","g@mp"]},
 "evilp":{"enable":["evil@mp"]}
}}
JSON

git init -q "$T/pinsrc.git" || exit 1
mkskill "$T/pinsrc.git/skills/gemini-frontend-design"
git -C "$T/pinsrc.git" add -A
git -C "$T/pinsrc.git" -c user.name=t -c user.email=t@example.invalid commit -q -m pin || exit 1
PIN="$(git -C "$T/pinsrc.git" rev-parse HEAD)"
REPO="file://$T/pinsrc.git"
write_registry() {
    jq -n --arg repo "$REPO" --arg c "$1" --argjson from "$2" \
      '{profiles:{design:{resolve:"addon",fromProfiles:$from,pinnedSkills:[{repo:$repo,commit:$c,path:"skills",include:["gemini-frontend-design"],license:"Apache-2.0"}]}}}' > "$T/registry.json"
}
write_registry "$PIN" '["design","design-imagegen"]'

cat > "$T/backstop-ok.sh" <<'STUB'
#!/usr/bin/env bash
for d in "${T3CODE_HOME:?}"/userdata/providers/antigravity/*/; do
  [ -d "$d" ] || continue
  mkdir -p "$d/config"
  f="$d/config/hooks.json"
  [ -f "$f" ] || printf '{}' > "$f"
  jq '. * {"himmel-antigravity-backstop":{}}' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
done
STUB
printf '#!/usr/bin/env bash\nexit 1\n' > "$T/backstop-fail.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$T/backstop-noop.sh"
chmod +x "$T/backstop-ok.sh" "$T/backstop-fail.sh" "$T/backstop-noop.sh"

export T3_AP_REGISTRY="$T/registry.json"
export T3_AP_PLUGIN_PROFILES="$T/plugin-profiles.json"
export T3_AP_BACKSTOP="$T/backstop-ok.sh"
N=0
fresh() { N=$((N+1)); export T3CODE_HOME="$T/t3-$N" HIMMEL_AGY_SKILL_CACHE="$T/cache-$N"; }
ID_HEX="0a26fb5900d14a0aec6070688e23bf158dc4097e2721393e4d7b746a1b54914e"
home_of() { printf '%s/userdata/providers/antigravity/%s' "$T3CODE_HOME" "$ID_HEX"; }
entry_of() { jq -c --arg p "$2" '[.entries[] | select(.path == $p) | .include_only] | first' "$1"; }

fresh
H="$(home_of)"
out="$(bash "$GEN" --apply --profile design 2>"$T/err1")"; rc=$?
expect_eq "1 apply exits 0" "$rc" 0
expect_ok "1 home exists at sha256(antigravity_design)" test -d "$H"
expect_eq "1 home is mode 700" "$(mode_of "$H")" 700
expect_ok "1 hooks.json has the backstop key" jq -e 'has("himmel-antigravity-backstop")' "$H/config/hooks.json"
expect_ok "1 skills.json is a regular file" test -f "$H/config/skills.json" -a ! -L "$H/config/skills.json"
expect_eq "1 skills.json is mode 600" "$(mode_of "$H/config/skills.json")" 600

S="$H/config/skills.json"
CACHE_DIR="$HIMMEL_AGY_SKILL_CACHE/pinsrc@$PIN"
expect_eq "2 entry count" "$(jq '.entries | length' "$S")" 7
expect_eq "2a default skills dir" "$(entry_of "$S" "$T/plug/a/skills")" '["a1","a2"]'
expect_eq "2b plugin.json dir spec" "$(entry_of "$S" "$T/plug/b/skills")" '["b1"]'
expect_eq "2b plugin.json .claude/skills dir spec" "$(entry_of "$S" "$T/plug/g/.claude/skills")" '["g1"]'
expect_eq "2c plugin.json single-skill list" "$(entry_of "$S" "$T/plug/c/skills")" '["design-artifact","html"]'
expect_eq "2d marketplace root-level single skills in one entry" "$(entry_of "$S" "$T/plug/d")" '["higgsfield-generate","higgsfield-soul-id"]'
expect_eq "2e root SKILL.md: staged under the plugin name, not the install dir name" "$(entry_of "$S" "$HIMMEL_AGY_SKILL_CACHE/plugin-roots/e@mp")" '["e"]'
expect_eq "2 pinned gemini-frontend-design entry" "$(entry_of "$S" "$CACHE_DIR/skills")" '["gemini-frontend-design"]'
expect_eq "2f plugin without skills contributes nothing" "$(jq -r '[.entries[].path | select(contains("/plug/f"))] | length' "$S")" 0
expect_eq "2 entries sorted by path" "$(jq -c '[.entries[].path]' "$S")" "$(jq -c '[.entries[].path] | sort' "$S")"
expect_eq "2 pinned cache checkout is at the pin" "$(git -C "$CACHE_DIR" rev-parse HEAD)" "$PIN"

AGY_ROOT="$T3CODE_HOME/userdata/providers/antigravity"
fence_hits=0
for p in $(jq -r '.entries[].path' "$S"); do
    rp="$(cd -P "$p" && pwd -P)"
    case "$rp/" in "$AGY_ROOT"/*) fence_hits=$((fence_hits+1)) ;; esac
    case "$p$rp" in */.agents*|*/.gemini*) fence_hits=$((fence_hits+1)) ;; esac
done
expect_eq "3 no entry under providers/antigravity or .agents/.gemini" "$fence_hits" 0

RACE="$T/pin-first-bin"; mkdir -p "$RACE"
cat > "$RACE/mv" <<STUB
#!/usr/bin/env bash
case "\$*" in *"/.fetch."*) [ -e "\$RACE_TARGET" ] || { mkdir -p "\$RACE_TARGET"; cp -R "\${RACE_FIRST:?}/." "\${RACE_TARGET:?}"; echo first > "\$RACE_TARGET/.git/first"; } ;; esac
"$(command -v mv)" "\$@"; rc=\$?
case "\$*" in *"/.fetch."*) git -C "\$RACE_TARGET" status --porcelain > "$T/race-status" 2>&1 ;; esac
exit "\$rc"
STUB
chmod +x "$RACE/mv"
RACE_FIRST="$CACHE_DIR"
fresh
out="$(RACE_FIRST="$RACE_FIRST" RACE_TARGET="$HIMMEL_AGY_SKILL_CACHE/pinsrc@$PIN" PATH="$RACE:$PATH" bash "$GEN" --apply --profile design 2>&1)"; rc=$?
expect_eq "2 another run puts the pin there first: this one ends well" "$rc" 0
expect_eq "2 and the copy that was first stays" "$(cat "$HIMMEL_AGY_SKILL_CACHE/pinsrc@$PIN/.git/first" 2>/dev/null)" first
expect_eq "2 and it is unchanged right after the move, for a run that reads it then" "$(cat "$T/race-status" 2>&1)" ""
expect_eq "2 and no second copy or temporary folder is left" "$(find "$HIMMEL_AGY_SKILL_CACHE" -maxdepth 3 -name '.fetch.*' | wc -l | tr -d ' ')" 0
fresh
expect_ok "2 control: a fetch into an empty cache" bash "$GEN" --apply --profile design
expect_eq "2 control: and it leaves the pin and no temporary folder" "$(git -C "$HIMMEL_AGY_SKILL_CACHE/pinsrc@$PIN" rev-parse HEAD):$(find "$HIMMEL_AGY_SKILL_CACHE" -maxdepth 3 -name '.fetch.*' | wc -l | tr -d ' ')" "$PIN:0"

fresh
out="$(bash "$GEN" --dry-run --profile design 2>&1)"; rc=$?
expect_eq "4 dry-run exits 0" "$rc" 0
expect_ok "4 dry-run says would fetch" grep -q "would fetch $REPO@$PIN" <<<"$out"
expect_ok "4 dry-run shows the planned pinned path" grep -q "pinsrc@$PIN/skills" <<<"$out"
expect_ok "4 dry-run names the instance" grep -q 'antigravity_design' <<<"$out"
expect_eq "4 dry-run wrote no T3 tree" "$(test -e "$T3CODE_HOME" && echo yes || echo no)" no
expect_eq "4 dry-run wrote no cache" "$(test -e "$HIMMEL_AGY_SKILL_CACHE" && echo yes || echo no)" no
out2="$(bash "$GEN" --profile design 2>&1)"
expect_eq "4 default mode is dry-run" "$out2" "$out"

fresh
write_registry "0123456789012345678901234567890123456789" '["design"]'
bash "$GEN" --apply --profile design >/dev/null 2>&1; rc=$?
expect_eq "5 unfetchable pin exits 2" "$rc" 2
expect_eq "5 no skills.json for an unfetchable pin" "$(test -e "$(home_of)/config/skills.json" && echo yes || echo no)" no
fresh
mkdir -p "$HIMMEL_AGY_SKILL_CACHE"
git clone -q "$T/pinsrc.git" "$HIMMEL_AGY_SKILL_CACHE/pinsrc@0123456789012345678901234567890123456789"
bash "$GEN" --apply --profile design >/dev/null 2>&1; rc=$?
expect_eq "5 cache checkout at another commit exits 2" "$rc" 2
expect_eq "5 no skills.json for a mismatched cache" "$(test -e "$(home_of)/config/skills.json" && echo yes || echo no)" no
write_registry "$PIN" '["design","design-imagegen"]'

fresh
cp "$P/installed_plugins.json" "$T/installed.orig"
jq 'del(.plugins["b@mp"])' "$T/installed.orig" > "$P/installed_plugins.json"
out="$(bash "$GEN" --apply --profile design 2>"$T/err6")"; rc=$?
expect_eq "6 missing plugin exits 0" "$rc" 0
expect_ok "6 warns on stderr" grep -q "skip plugin 'b@mp': not installed" "$T/err6"
expect_eq "6 other entries still present" "$(jq '.entries | length' "$(home_of)/config/skills.json")" 6
cp "$T/installed.orig" "$P/installed_plugins.json"

fresh
H="$(home_of)"
mkdir -p "$H/config" "$H/antigravity-acp"
printf '{"keep":"me"}\n' > "$H/antigravity-acp/settings.json"
cp "$H/antigravity-acp/settings.json" "$T/settings.orig"
printf '{"entries":[]}\n' > "$T/elsewhere.json"
ln -s "$T/elsewhere.json" "$H/config/skills.json"
bash "$GEN" --apply --profile design >/dev/null 2>&1; rc=$?
expect_eq "7 apply over a symlink exits 0" "$rc" 0
expect_ok "7 symlink replaced by a regular file" test -f "$H/config/skills.json" -a ! -L "$H/config/skills.json"
expect_eq "7 symlink referent untouched" "$(cat "$T/elsewhere.json")" '{"entries":[]}'
expect_ok "7 settings.json byte-identical" cmp -s "$H/antigravity-acp/settings.json" "$T/settings.orig"

fresh
for stub in fail noop; do
    rm -rf "$T3CODE_HOME"
    out="$(env T3_AP_BACKSTOP="$T/backstop-$stub.sh" bash "$GEN" --apply --profile design 2>&1)"; rc=$?
    expect_eq "8 $stub backstop exits 2" "$rc" 2
    expect_eq "8 $stub backstop leaves no skills.json" "$(test -e "$(home_of)/config/skills.json" && echo yes || echo no)" no
done

fresh
bash "$GEN" --check --profile design >/dev/null 2>&1; rc=$?
expect_eq "9 check before apply exits 1" "$rc" 1
expect_eq "9 check wrote nothing" "$(test -e "$T3CODE_HOME" && echo yes || echo no)" no
bash "$GEN" --apply --profile design >/dev/null 2>&1
bash "$GEN" --check --profile design >/dev/null 2>&1; rc=$?
expect_eq "9 check after apply exits 0" "$rc" 0
printf '{"entries":[]}\n' > "$(home_of)/config/skills.json"
bash "$GEN" --check --profile design >/dev/null 2>&1; rc=$?
expect_eq "9 check on a drifted skills.json exits 1" "$rc" 1
bash "$GEN" --apply --profile design >/dev/null 2>&1
rm -f "$(home_of)/config/hooks.json"
bash "$GEN" --check --profile design >/dev/null 2>&1; rc=$?
expect_eq "9 check without hooks.json exits 1" "$rc" 1

fresh
REAL_BS="$HERE/../antigravity/install-antigravity-backstop.sh"
AGY_ROOT10="$T3CODE_HOME/userdata/providers/antigravity"
BARE10="$AGY_ROOT10/$(printf '%s' antigravity | { sha256sum 2>/dev/null || shasum -a 256; } | cut -d' ' -f1)"
mkdir -p "$BARE10/config" "$HOME/.gemini/config"
printf '{"custom-user-hook":{}}\n' > "$BARE10/config/hooks.json"
env T3_AP_BACKSTOP="$REAL_BS" bash "$GEN" --apply --profile design >/dev/null 2>&1; rc=$?
expect_eq "10 apply with the real installer exits 0" "$rc" 0
expect_ok "10 antigravity_design is wired with the himmel backstop" jq -e 'has("himmel-antigravity-backstop")' "$(home_of)/config/hooks.json"
expect_fail "10 the bare antigravity home is not wired by default" jq -e 'has("himmel-antigravity-backstop")' "$BARE10/config/hooks.json"
expect_ok "10 the bare home's own hook is untouched" jq -e 'has("custom-user-hook")' "$BARE10/config/hooks.json"
expect_fail "10 ~/.gemini/config/hooks.json is not written by default" test -e "$HOME/.gemini/config/hooks.json"
rm -rf "$HOME/.gemini"

fresh
bash "$GEN" --apply --profile design >/dev/null 2>&1
cp "$(home_of)/config/skills.json" "$T/skills.first"
out="$(bash "$GEN" --apply --profile design 2>&1)"; rc=$?
expect_eq "10 second apply exits 0" "$rc" 0
expect_ok "10 second apply prints UNCHANGED" grep -q UNCHANGED <<<"$out"
expect_ok "10 skills.json byte-identical" cmp -s "$(home_of)/config/skills.json" "$T/skills.first"

fresh
mkdir -p "$T3CODE_HOME/userdata/providers/antigravity/x/skills/s1"
printf '# skill\n' > "$T3CODE_HOME/userdata/providers/antigravity/x/skills/s1/SKILL.md"
ln -s "$T3CODE_HOME/userdata/providers/antigravity/x" "$T/plug/evil"
jq --arg p "$T/plug/evil" '.plugins["evil@mp"] = [{scope:"user",installPath:$p,version:"1"}]' "$T/installed.orig" > "$P/installed_plugins.json"
write_registry "$PIN" '["design","evilp"]'
out="$(bash "$GEN" --apply --profile design 2>&1)"; rc=$?
expect_eq "11 symlinked install into providers/antigravity exits 3" "$rc" 3
expect_ok "11 prints REFUSED" grep -q REFUSED <<<"$out"
expect_eq "11 nothing written" "$(test -e "$(home_of)" && echo yes || echo no)" no
out="$(bash "$GEN" --dry-run --profile design 2>&1)"; rc=$?
expect_eq "11 dry-run refuses too" "$rc" 3
cp "$T/installed.orig" "$P/installed_plugins.json"
rm -f "$T/plug/evil"

fresh
write_registry "$PIN" '["design","nope"]'
bash "$GEN" --apply --profile design >/dev/null 2>&1; rc=$?
expect_eq "12 unknown fromProfile exits 2" "$rc" 2
expect_eq "12 nothing written" "$(test -e "$T3CODE_HOME" && echo yes || echo no)" no
write_registry "$PIN" '["design","design-imagegen"]'

fresh
bash "$GEN" --bogus >/dev/null 2>&1; rc=$?
expect_eq "13 unknown flag exits 2" "$rc" 2
bash "$GEN" --dry-run --profile nosuch >/dev/null 2>&1; rc=$?
expect_eq "13 unknown --profile exits 2" "$rc" 2
printf '{"profiles":' > "$T/badreg.json"
env T3_AP_REGISTRY="$T/badreg.json" bash "$GEN" --dry-run >/dev/null 2>&1; rc=$?
expect_eq "13 malformed registry exits 2" "$rc" 2
bash "$GEN" --apply --check >/dev/null 2>&1; rc=$?
expect_eq "13 two modes exit 2" "$rc" 2

expect_ok "14 shipped registry is valid" jq -e '.profiles.design.fromProfiles | length > 0' "$REAL_REGISTRY"
for f in $(jq -r '.profiles[].fromProfiles[]' "$REAL_REGISTRY"); do
    # shellcheck disable=SC2016
    expect_ok "14 shipped fromProfile '$f' exists in plugin-profiles.json" jq -e --arg f "$f" '.profiles | has($f)' "$REAL_PLUGIN_PROFILES"
done
expect_eq "14 shipped pin is a full commit sha" "$(jq -r '.profiles.design.pinnedSkills[0].commit | test("^[0-9a-f]{40}$")' "$REAL_REGISTRY")" true
expect_eq "14 shipped HTTP servers use serverUrl, with no type or url key" "$(jq -c '[.profiles.design.mcpServers[] | select(has("serverUrl") or has("url") or has("type") or has("httpUrl")) | keys]' "$REAL_REGISTRY")" '[["serverUrl"]]'
expect_eq "14 shipped context7 URL is the anonymous endpoint (a ?client= query makes it answer 401)" "$(jq -r '.profiles.design.mcpServers.context7.serverUrl' "$REAL_REGISTRY")" "https://mcp.context7.com/mcp"

fresh
bash "$GEN" --apply --profile 'des.gn' >/dev/null 2>&1; rc=$?
expect_eq "15 a --profile that only matches as a regex exits 2" "$rc" 2
expect_eq "15 a --profile that only matches as a regex writes nothing" "$(test -e "$T3CODE_HOME" && echo yes || echo no)" no

fresh
bash "$GEN" --apply --profile design >/dev/null 2>&1; expect_eq "16 the setup apply exits 0" "$?" 0
printf '{"himmel-antigravity-backstop":null}\n' > "$(home_of)/config/hooks.json"
bash "$GEN" --check --profile design >/dev/null 2>&1; rc=$?
expect_eq "16 a null backstop key is not a ready home" "$rc" 1

fresh
bash "$GEN" --apply --profile design >/dev/null 2>&1; expect_eq "17 the setup apply exits 0" "$?" 0
mv "$(home_of)/config" "$T/cfg-moved-$N"
ln -s "$T/cfg-moved-$N" "$(home_of)/config"
bash "$GEN" --check --profile design >/dev/null 2>&1; rc=$?
expect_eq "17 a symlinked config dir is not a ready home" "$rc" 1

fresh
bash "$GEN" --apply --profile design >/dev/null 2>&1; expect_eq "18 the first setup apply exits 0" "$?" 0
printf 'x\n' >> "$HIMMEL_AGY_SKILL_CACHE/pinsrc@$PIN/skills/gemini-frontend-design/SKILL.md"
bash "$GEN" --apply --profile design >/dev/null 2>&1; rc=$?
expect_eq "18 a modified pinned checkout exits 2 on apply" "$rc" 2
bash "$GEN" --check --profile design >/dev/null 2>&1; rc=$?
expect_eq "18 a modified pinned checkout exits 2 on check" "$rc" 2

fresh
bash "$GEN" --apply --profile design >/dev/null 2>&1; rc=$?
expect_eq "18 the setup apply exits 0" "$rc" 0
printf 'garbage\n' > "$HIMMEL_AGY_SKILL_CACHE/pinsrc@$PIN/.git/index"
out="$(bash "$GEN" --apply --profile design 2>&1)"; rc=$?
expect_eq "18 a pinned checkout whose state cannot be read exits 2" "$rc" 2
expect_ok "18 the refusal says the state cannot be read" grep -q 'cannot read the state of pinned checkout' <<<"$out"

fresh
bash "$GEN" --apply --profile design >/dev/null 2>&1; expect_eq "P1 the setup apply exits 0" "$?" 0
PINDIR="$HIMMEL_AGY_SKILL_CACHE/pinsrc@$PIN"
MARK="$T/fsmonitor-ran-$N"
printf '#!/bin/sh\ntouch "%s"\nexit 0\n' "$MARK" > "$T/fsmon-$N.sh"; chmod +x "$T/fsmon-$N.sh"
git -C "$PINDIR" config core.fsmonitor "$T/fsmon-$N.sh"
git -C "$PINDIR" status --porcelain >/dev/null 2>&1
expect_ok "P1 control: the hostile core.fsmonitor does run under plain git" test -e "$MARK"
rm -f "$MARK"
bash "$GEN" --apply --profile design >/dev/null 2>&1; rc=$?
expect_eq "P1 a hostile core.fsmonitor in a cache checkout is refused on apply" "$rc" 2
expect_ok "P1 a hostile core.fsmonitor in a cache checkout runs no code" test ! -e "$MARK"
bash "$GEN" --check --profile design >/dev/null 2>&1; rc=$?
expect_eq "P1 a hostile core.fsmonitor is refused on --check" "$rc" 2
expect_ok "P1 a hostile core.fsmonitor runs no code on --check either" test ! -e "$MARK"

fresh
bash "$GEN" --apply --profile design >/dev/null 2>&1; expect_eq "P2 the setup apply exits 0" "$?" 0
PINDIR="$HIMMEL_AGY_SKILL_CACHE/pinsrc@$PIN"
MARK="$T/filter-ran-$N"
printf '#!/bin/sh\ntouch "%s"\ncat\n' "$MARK" > "$T/filt-$N.sh"; chmod +x "$T/filt-$N.sh"
git -C "$PINDIR" config filter.x.clean "$T/filt-$N.sh"
mkdir -p "$PINDIR/.git/info"
printf '* filter=x\n' > "$PINDIR/.git/info/attributes"
touch -t 200101010000 "$PINDIR/skills/gemini-frontend-design/SKILL.md" || exit 1
git -C "$PINDIR" status --porcelain >/dev/null 2>&1
expect_ok "P2 control: the planted clean filter does run under plain git" test -e "$MARK"
rm -f "$MARK"
bash "$GEN" --apply --profile design >/dev/null 2>&1; rc=$?
expect_eq "P2 a planted clean filter plus info/attributes is refused on apply" "$rc" 2
expect_ok "P2 the planted filter never runs on apply" test ! -e "$MARK"
bash "$GEN" --check --profile design >/dev/null 2>&1; rc=$?
expect_eq "P2 a planted clean filter is refused on --check" "$rc" 2
expect_ok "P2 the planted filter never runs on --check" test ! -e "$MARK"

fresh
bash "$GEN" --apply --profile design >/dev/null 2>&1; expect_eq "P3 the setup apply exits 0" "$?" 0
PINDIR="$HIMMEL_AGY_SKILL_CACHE/pinsrc@$PIN"
mkdir -p "$PINDIR/.git/info"
printf '* text\n' > "$PINDIR/.git/info/attributes"
bash "$GEN" --check --profile design >/dev/null 2>&1; rc=$?
expect_eq "P3 a non-empty info/attributes alone is refused" "$rc" 2

fresh
bash "$GEN" --apply --profile design >/dev/null 2>&1; expect_eq "P4 the setup apply exits 0" "$?" 0
PINDIR="$HIMMEL_AGY_SKILL_CACHE/pinsrc@$PIN"
MARK="$T/commondir-ran-$N"
printf '#!/bin/sh\ntouch "%s"\ncat\n' "$MARK" > "$T/cfilt-$N.sh"; chmod +x "$T/cfilt-$N.sh"
git init -q "$T/planted-$N" || exit 1
git -C "$T/planted-$N" config filter.x.clean "$T/cfilt-$N.sh"
mkdir -p "$T/planted-$N/.git/info"
printf '* filter=x\n' > "$T/planted-$N/.git/info/attributes"
printf '%s\n' "$T/planted-$N/.git" > "$PINDIR/.git/commondir"
touch -t 200101010000 "$PINDIR/skills/gemini-frontend-design/SKILL.md" || exit 1
git -C "$PINDIR" status --porcelain >/dev/null 2>&1
expect_ok "P4 control: a commondir redirect runs the planted filter under plain git" test -e "$MARK"
rm -f "$MARK"
bash "$GEN" --apply --profile design >/dev/null 2>&1; rc=$?
expect_eq "P4 a .git/commondir redirect is refused on apply" "$rc" 2
expect_ok "P4 the redirected filter never runs on apply" test ! -e "$MARK"
bash "$GEN" --check --profile design >/dev/null 2>&1; rc=$?
expect_eq "P4 a .git/commondir redirect is refused on --check" "$rc" 2
expect_ok "P4 the redirected filter never runs on --check" test ! -e "$MARK"

fresh
bash "$GEN" --apply --profile design >/dev/null 2>&1; expect_eq "P5 the setup apply exits 0" "$?" 0
PINDIR="$HIMMEL_AGY_SKILL_CACHE/pinsrc@$PIN"
MARK="$T/parent-ran-$N"
printf '#!/bin/sh\ntouch "%s"\ncat\n' "$MARK" > "$T/pfilt-$N.sh"; chmod +x "$T/pfilt-$N.sh"
git init -q "$HIMMEL_AGY_SKILL_CACHE" || exit 1
git -C "$HIMMEL_AGY_SKILL_CACHE" config filter.x.clean "$T/pfilt-$N.sh"
mkdir -p "$HIMMEL_AGY_SKILL_CACHE/.git/info"
printf '* filter=x\n' > "$HIMMEL_AGY_SKILL_CACHE/.git/info/attributes"
printf 'x\n' > "$HIMMEL_AGY_SKILL_CACHE/tracked"
git -C "$HIMMEL_AGY_SKILL_CACHE" add tracked
git -C "$HIMMEL_AGY_SKILL_CACHE" -c user.name=t -c user.email=t@example.invalid commit -q -m p || exit 1
touch -t 200101010000 "$HIMMEL_AGY_SKILL_CACHE/tracked" || exit 1
rm -f "$PINDIR/.git/HEAD"
git -C "$PINDIR" status --porcelain >/dev/null 2>&1
expect_ok "P5 control: without HEAD plain git falls through to the parent repo and runs its filter" test -e "$MARK"
rm -f "$MARK"
bash "$GEN" --apply --profile design >/dev/null 2>&1; rc=$?
expect_eq "P5 a .git without HEAD under a hostile parent repo is refused on apply" "$rc" 2
expect_ok "P5 the parent repo filter never runs on apply" test ! -e "$MARK"
bash "$GEN" --check --profile design >/dev/null 2>&1; rc=$?
expect_eq "P5 a .git without HEAD is refused on --check" "$rc" 2
expect_ok "P5 the parent repo filter never runs on --check" test ! -e "$MARK"

fresh
bash "$GEN" --apply --profile design >/dev/null 2>&1; expect_eq "P6 the setup apply exits 0" "$?" 0
PINDIR="$HIMMEL_AGY_SKILL_CACHE/pinsrc@$PIN"
MARK="$T/submodule-ran-$N"
printf '#!/bin/sh\ntouch "%s"\ncat\n' "$MARK" > "$T/sfilt-$N.sh"; chmod +x "$T/sfilt-$N.sh"
git init -q "$PINDIR/S" || exit 1
printf 'x\n' > "$PINDIR/S/f"
git -C "$PINDIR/S" add f
git -C "$PINDIR/S" -c user.name=t -c user.email=t@example.invalid commit -q -m s || exit 1
git -C "$PINDIR/S" config filter.x.clean "$T/sfilt-$N.sh"
mkdir -p "$PINDIR/S/.git/info"
printf '* filter=x\n' > "$PINDIR/S/.git/info/attributes"
git -C "$PINDIR" update-index --add --cacheinfo "160000,$(git -C "$PINDIR/S" rev-parse HEAD),S"
touch -t 200101010000 "$PINDIR/S/f" || exit 1
git -C "$PINDIR" status --porcelain >/dev/null 2>&1
expect_ok "P6 control: a submodule filter runs under plain git status" test -e "$MARK"
rm -f "$MARK"
bash "$GEN" --apply --profile design >/dev/null 2>&1; rc=$?
expect_eq "P6 a submodule entry in a cache checkout is refused on apply" "$rc" 2
expect_ok "P6 the submodule filter never runs on apply" test ! -e "$MARK"
bash "$GEN" --check --profile design >/dev/null 2>&1; rc=$?
expect_eq "P6 a submodule entry is refused on --check" "$rc" 2
expect_ok "P6 the submodule filter never runs on --check" test ! -e "$MARK"

out="$(bash "$GEN" --list 2>"$T/err-l1")"; rc=$?
expect_eq "L1 --list exits 0" "$rc" 0
expect_eq "L1 --list prints the registry's profile names" "$out" design
expect_eq "L1 --list on the shipped registry prints the hand profiles then the generated ones" "$(env T3_AP_REGISTRY="$REAL_REGISTRY" bash "$GEN" --list 2>/dev/null | tr '\n' ' ')" "design creative worker chief design-a11y design-reference design-trial code-ui lane-impl worker-eval worker-docs worker-bus worker-vm worker-e2e worker-gcp lane-content "
env T3_AP_REGISTRY="$T/badreg.json" bash "$GEN" --list >/dev/null 2>&1; rc=$?
expect_eq "L1 --list on a malformed registry exits 2" "$rc" 2
env T3_AP_REGISTRY="$T/none.json" bash "$GEN" --list >/dev/null 2>&1; rc=$?
expect_eq "L1 --list on a missing registry exits 2" "$rc" 2
printf '{"profiles":{"design":{},"relay":{}}}\n' > "$T/reg-relay.json"
env T3_AP_REGISTRY="$T/reg-relay.json" bash "$GEN" --list >/dev/null 2>&1; rc=$?
expect_eq "L1 --list on a profile named relay exits 2" "$rc" 2
printf '{"profiles":{"design":{},"x_relay":{}}}\n' > "$T/reg-relay2.json"
env T3_AP_REGISTRY="$T/reg-relay2.json" bash "$GEN" --list >/dev/null 2>&1; rc=$?
expect_eq "L1 --list on a profile ending _relay exits 2" "$rc" 2
for role in signer maintainer-hooks maintainer-billed chief-relay t3-relay release-manager operator user console-judge; do
    jq -n --arg role "$role" '{profiles:{($role):{resolve:"addon",fromProfiles:["design"]}}}' > "$T/denied-reg.json"
    env T3_AP_REGISTRY="$T/denied-reg.json" bash "$GEN" --list >/dev/null 2>&1; rc=$?
    expect_eq "denied Antigravity registry role $role" "$rc" 2
    jq -n --arg role "$role" '{profiles:{worker:{resolve:"addon",fromProfiles:[$role]}}}' > "$T/denied-reg.json"
    env T3_AP_REGISTRY="$T/denied-reg.json" bash "$GEN" --list >/dev/null 2>&1; rc=$?
    expect_eq "denied Antigravity source role $role" "$rc" 2
    jq -n --arg role "${role}_relay" '{profiles:{worker:{resolve:"addon",fromProfiles:[$role]}}}' > "$T/denied-reg.json"
    env T3_AP_REGISTRY="$T/denied-reg.json" bash "$GEN" --list >/dev/null 2>&1; rc=$?
    expect_eq "denied Antigravity relay source role $role" "$rc" 2
done
expect_ok "worker is slim and inherits only the roles folded into it" jq -e '.profiles.worker | .fromProfiles == ["worker-impl","lane-impl","lane-content"] and .allowPluginSkills == ["obsidian-triage@himmel"] and (.skillAllow | length > 0 and length <= 22) and .mcpServers == {} and (has("pinnedSkills") | not) and (has("optionalMcpServers") | not)' "$REAL_REGISTRY"
bash "$GEN" --list --apply >/dev/null 2>&1; rc=$?
expect_eq "L1 --list with another mode exits 2" "$rc" 2

expect_eq "worker carries the 6 Minerva planning skills among exactly 16" "$(jq -c '.profiles.worker.skillAllow as $s | [($s | length), (["minerva","effort-assess","ticket-standard","grilling","brainstorming","writing-plans"] - $s)]' "$REAL_REGISTRY")" '[16,[]]'
expect_ok "every shipped profile has a purpose; among hand profiles uiProfile is design and creative only" jq -e '(.profiles | all(.[]; .purpose | type == "string" and length > 0)) and ([.profiles | to_entries[] | select(.value.uiProfile == true and .value.generated != true) | .key] == ["design","creative"])' "$REAL_REGISTRY"
out="$(env T3_AP_REGISTRY="$REAL_REGISTRY" bash "$GEN" --purposes 2>"$T/err-p1")"; rc=$?
expect_eq "P1 --purposes exits 0" "$rc" 0
expect_eq "P1 --purposes maps every shipped profile to its purpose" "$(printf '%s' "$out" | jq -cS .)" "$(jq -cS '.profiles | map_values(.purpose)' "$REAL_REGISTRY")"
env T3_AP_REGISTRY="$REAL_REGISTRY" bash "$GEN" --purposes --profile design >/dev/null 2>&1; rc=$?
expect_eq "P1 --purposes takes no --profile" "$rc" 2
for bad_field in '"purpose":""' '"purpose":"   "' '"purpose":"a|b"' '"uiProfile":"yes"'; do
    printf '{"profiles":{"design":{%s}}}\n' "$bad_field" > "$T/bad-purpose.json"
    env T3_AP_REGISTRY="$T/bad-purpose.json" bash "$GEN" --purposes >/dev/null 2>&1; rc=$?
    expect_eq "P1 --purposes refuses $bad_field" "$rc" 2
done

BARE_HEX="ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32"
TOK_REL="antigravity-acp/antigravity-oauth-token"
bare_tok() { printf '%s/userdata/providers/antigravity/%s/%s' "$T3CODE_HOME" "$BARE_HEX" "$TOK_REL"; }
mk_bare_tok() { mkdir -p "$(dirname "$(bare_tok)")"; printf 'stub-not-a-credential\n' > "$(bare_tok)"; chmod 600 "$(bare_tok)"; }

fresh
mk_bare_tok
chmod 000 "$(bare_tok)"
H="$(home_of)"
out="$(bash "$GEN" --apply --profile design 2>&1)"; rc=$?
expect_eq "19 apply with a bare login exits 0 (the unreadable stub proves no read)" "$rc" 0
expect_ok "19 the profile token is a symlink" test -L "$H/$TOK_REL"
expect_eq "19 the symlink points at the bare token" "$(readlink "$H/$TOK_REL")" "$(bare_tok)"
expect_ok "19 apply says the login is linked" grep -q "^LOGIN-LINKED " <<<"$out"
expect_eq "19 the profile antigravity-acp dir is mode 700" "$(mode_of "$H/antigravity-acp")" 700
expect_eq "19 no credential copy: the only profile entry under antigravity-acp is the link" "$(ls -A "$H/antigravity-acp")" antigravity-oauth-token
out="$(bash "$GEN" --apply --profile design 2>&1)"; rc=$?
expect_eq "19 a second apply exits 0" "$rc" 0
expect_ok "19 a second apply says LOGIN-OK" grep -q "^LOGIN-OK " <<<"$out"
chmod 600 "$(bare_tok)"
bash "$GEN" --check --profile design >/dev/null 2>&1; rc=$?
expect_eq "19 check passes with the linked login" "$rc" 0

fresh
mk_bare_tok
H="$(home_of)"
mkdir -p "$H/antigravity-acp"
printf 'own-stub\n' > "$H/$TOK_REL"
out="$(bash "$GEN" --apply --profile design 2>&1)"; rc=$?
expect_eq "20 apply over an own login exits 0" "$rc" 0
expect_ok "20 the own token stays a regular file" test -f "$H/$TOK_REL" -a ! -L "$H/$TOK_REL"
expect_eq "20 the own token content is untouched" "$(cat "$H/$TOK_REL")" own-stub
expect_ok "20 apply says LOGIN-KEPT" grep -q "^LOGIN-KEPT " <<<"$out"

fresh
H="$(home_of)"
out="$(bash "$GEN" --apply --profile design 2>&1)"; rc=$?
expect_eq "21 apply with no bare login exits 0" "$rc" 0
expect_ok "21 apply says NOLOGIN" grep -q "^NOLOGIN antigravity_design" <<<"$out"
expect_eq "21 no profile token is made" "$(test -e "$H/$TOK_REL" -o -L "$H/$TOK_REL" && echo yes || echo no)" no
bash "$GEN" --check --profile design >/dev/null 2>&1; rc=$?
expect_eq "21 check passes with no bare login to share" "$rc" 0
mk_bare_tok
bash "$GEN" --check --profile design >/dev/null 2>&1; rc=$?
expect_eq "21 check fails once a bare login exists and the profile has none" "$rc" 1
out="$(bash "$GEN" --check --profile design 2>&1)"
expect_ok "21 check says why" grep -q "login not shared" <<<"$out"
bash "$GEN" --apply --profile design >/dev/null 2>&1
bash "$GEN" --check --profile design >/dev/null 2>&1; rc=$?
expect_eq "21 check passes after apply links the login" "$rc" 0

fresh
mk_bare_tok
out="$(bash "$GEN" --dry-run --profile design 2>&1)"; rc=$?
expect_eq "22 dry-run exits 0" "$rc" 0
expect_ok "22 dry-run plans the login link" grep -q "^login: would link" <<<"$out"
expect_eq "22 dry-run made no profile home" "$(test -e "$(home_of)" && echo yes || echo no)" no

fresh
mk_bare_tok
H="$(home_of)"
mkdir -p "$H/antigravity-acp"
ln -s "$T/no-such-token" "$H/$TOK_REL"
bash "$GEN" --apply --profile design >/dev/null 2>&1; rc=$?
expect_eq "23 a dangling profile link is repaired, rc 0" "$rc" 0
expect_eq "23 the repaired link points at the bare token" "$(readlink "$H/$TOK_REL")" "$(bare_tok)"

fresh
mk_bare_tok
H="$(home_of)"
mkdir -p "$H" "$T/acp-moved-$N"
ln -s "$T/acp-moved-$N" "$H/antigravity-acp"
bash "$GEN" --apply --profile design >/dev/null 2>&1; rc=$?
expect_eq "24 a symlinked antigravity-acp dir is refused, rc 2" "$rc" 2
expect_eq "24 nothing is written through the symlinked dir" "$(find "$T/acp-moved-$N" -mindepth 1 | wc -l | tr -d ' ')" 0

fresh
mk_bare_tok
bash "$GEN" --apply --profile design >/dev/null 2>&1
H="$(home_of)"
printf 'other\n' > "$T/other-token"
ln -sfn "$T/other-token" "$H/$TOK_REL"
bash "$GEN" --check --profile design >/dev/null 2>&1; rc=$?
expect_eq "33 a login link to some other file fails check" "$rc" 1

fresh
mk_bare_tok
H="$(home_of)"
mkdir -p "$H/$TOK_REL"
bash "$GEN" --apply --profile design >/dev/null 2>&1; rc=$?
expect_eq "34 a token path that is a directory is refused, rc 2" "$rc" 2

fresh
mk_bare_tok
mv "$(bare_tok)" "$T/real-bare-token-$N"
ln -s "$T/real-bare-token-$N" "$(bare_tok)"
H="$(home_of)"
out="$(bash "$GEN" --apply --profile design 2>&1)"; rc=$?
expect_eq "35 a bare token that is a symlink exits 0" "$rc" 0
expect_ok "35 it is not shared: NOLOGIN" grep -q "^NOLOGIN antigravity_design" <<<"$out"
expect_eq "35 no profile link is made" "$(test -e "$H/$TOK_REL" -o -L "$H/$TOK_REL" && echo yes || echo no)" no

mkdir -p "$T/adp-deny" "$T/adp-allow" "$T/adp-rc1"
cat > "$T/adp-deny/antigravity-hook-adapter.sh" <<'STUB'
#!/usr/bin/env bash
in="$(cat)"
case "$in" in *antigravity-oauth-token*) printf '{"decision":"deny","reason":"stub self-protect"}\n' ;; esac
exit 0
STUB
printf '#!/usr/bin/env bash\ncat >/dev/null\nexit 0\n' > "$T/adp-allow/antigravity-hook-adapter.sh"
chmod +x "$T/adp-deny/antigravity-hook-adapter.sh" "$T/adp-allow/antigravity-hook-adapter.sh"
smoke_hooks() { SMOKE_ADAPTER="$1"; jq -n --arg c "exec bash '$1' --event PreToolUse" '{"himmel-antigravity-backstop":{PreToolUse:[{matcher:"*",hooks:[{type:"command",command:$c}]}]}}' > "$(home_of)/config/hooks.json"; }
smoke_ready() {
    fresh
    mk_bare_tok
    bash "$GEN" --apply --profile design >/dev/null 2>&1
    smoke_hooks "$T/adp-deny/antigravity-hook-adapter.sh"
    jq -n '{providerInstances:{antigravity_design:{driver:"antigravity",enabled:true}}}' > "$T3CODE_HOME/userdata/settings.json"
}
smoke() { SOUT="$(env T3_AP_ADAPTER="${SMOKE_ADAPTER:-}" bash "$GEN" --smoke --profile design 2>&1)"; SRC=$?; }

smoke_ready
smoke
expect_eq "25 smoke on a ready profile exits 0" "$SRC" 0
expect_eq "25 smoke prints five PASS lines" "$(grep -c '^PASS ' <<<"$SOUT")" 5
expect_eq "25 smoke prints no FAIL line" "$(grep -c '^FAIL ' <<<"$SOUT")" 0
expect_eq "25 smoke prints four INFO cli lines, never FAIL" "$(grep -c '^INFO cli ' <<<"$SOUT")" 4
expect_eq "25 check still passes after smoke" "$(bash "$GEN" --check --profile design >/dev/null 2>&1; echo $?)" 0

expect_ok "26 smoke ran without the optional .t3.instance_narrow list" test ! -e "$HOME/.himmel/config.json"

smoke_ready
rm -f "$T3CODE_HOME/userdata/settings.json"
smoke
expect_ok "27 a missing T3 instance FAILs by name" grep -q '^FAIL instance: ' <<<"$SOUT"

smoke_ready
smoke_hooks "$T/adp-allow/antigravity-hook-adapter.sh"
smoke
expect_eq "28 a hook that does not deny exits 1" "$SRC" 1
expect_ok "28 the FAIL says the control deny did not fire" grep -q '^FAIL hooks: .*not denied' <<<"$SOUT"
printf '#!/usr/bin/env bash\ncat >/dev/null\nprintf %%s "{\\"decision\\":\\"deny\\"}"\nexit 1\n' > "$T/adp-rc1/antigravity-hook-adapter.sh"
smoke_ready
smoke_hooks "$T/adp-rc1/antigravity-hook-adapter.sh"
smoke
expect_ok "28 a hook that denies but exits non-zero FAILs hooks" grep -q '^FAIL hooks: .*rc 1' <<<"$SOUT"
smoke_ready
jq -n '{"himmel-antigravity-backstop":{PreToolUse:[{matcher:"*",hooks:[{type:"command",command:"exec bash /bin/true --event PreToolUse"}]}]}}' > "$(home_of)/config/hooks.json"
smoke
expect_ok "28 a command that is not the backstop is not run and FAILs hooks" grep -q '^FAIL hooks: the PreToolUse command is not the himmel backstop' <<<"$SOUT"
smoke_ready
jq -n --arg c "exec bash '$T/adp-allow/antigravity-hook-adapter.sh'; touch $T/injected; echo '/x/antigravity-hook-adapter.sh' --event PreToolUse" '{"himmel-antigravity-backstop":{PreToolUse:[{matcher:"*",hooks:[{type:"command",command:$c}]}]}}' > "$(home_of)/config/hooks.json"
smoke
expect_eq "28 a command with an injected tail is never executed" "$(test -e "$T/injected" && echo yes || echo no)" no
expect_eq "28 a command with an injected tail exits 1" "$SRC" 1
expect_ok "28 a command with an injected tail FAILs hooks as not the backstop" grep -q '^FAIL hooks: the PreToolUse command is not the himmel backstop' <<<"$SOUT"
smoke_ready
jq -n --arg c "exec bash '$T/adp-deny/antigravity-hook-adapter.sh" '{"himmel-antigravity-backstop":{PreToolUse:[{matcher:"*",hooks:[{type:"command",command:$c}]}]}}' > "$(home_of)/config/hooks.json"
smoke
expect_ok "28 a command with no closing quote and no event suffix FAILs hooks" grep -q '^FAIL hooks: the PreToolUse command is not the himmel backstop' <<<"$SOUT"
smoke_ready
SOUT="$(env T3_AP_ADAPTER="$T/adp-allow/antigravity-hook-adapter.sh" bash "$GEN" --smoke --profile design 2>&1)"; SRC=$?
expect_ok "28 an adapter that is not this checkout's is not run" grep -q "^FAIL hooks: .*not this checkout's" <<<"$SOUT"
smoke_ready
printf '{}' > "$(home_of)/config/hooks.json"
smoke
expect_ok "28 a home without the backstop key FAILs hooks" grep -q '^FAIL hooks: .*lacks the himmel-antigravity-backstop' <<<"$SOUT"

smoke_ready
rm -f "$(home_of)/antigravity-acp/antigravity-oauth-token"
smoke
expect_ok "29 a profile without a login link FAILs login" grep -q '^FAIL login: ' <<<"$SOUT"

smoke_ready
jq '.entries += [{path:"/nonexistent-smoke-dir",include_only:["ghost"]}]' "$(home_of)/config/skills.json" > "$T/skills.smoke"
cp "$T/skills.smoke" "$(home_of)/config/skills.json"
smoke
expect_ok "30 a skill with no SKILL.md FAILs skills and names it" grep -q '^FAIL skills: .*/nonexistent-smoke-dir/ghost' <<<"$SOUT"

smoke_ready
printf '{"mcpServers":{"nope":{"command":"no-such-mcp-cmd-xyz"}}}\n' > "$(home_of)/config/mcp_config.json"
smoke
expect_ok "31 an MCP server whose command is absent FAILs mcp" grep -q '^FAIL mcp: .*no-such-mcp-cmd-xyz' <<<"$SOUT"
printf '{"mcpServers":{"ok":{"command":"sh"}}}\n' > "$(home_of)/config/mcp_config.json"
smoke
expect_ok "31 an MCP server whose command exists PASSes mcp" grep -q '^PASS mcp: 1 MCP servers reachable' <<<"$SOUT"

fresh
smoke
expect_eq "32 smoke on a profile with no home exits 1" "$SRC" 1
expect_ok "32 the FAIL names the missing home" grep -q '^FAIL home: ' <<<"$SOUT"

REG_ORIG="$T/registry.json"
jq '.profiles.design.excludePlugins = ["b@mp"]' "$REG_ORIG" > "$T/registry-ex.json"
fresh
env T3_AP_REGISTRY="$T/registry-ex.json" bash "$GEN" --apply --profile design >/dev/null 2>&1; rc=$?
S="$(home_of)/config/skills.json"
expect_eq "36 apply with excludePlugins exits 0" "$rc" 0
expect_eq "36 the excluded plugin's skills are gone" "$(entry_of "$S" "$T/plug/b/skills")" null
expect_eq "36 the other plugins stay (entry count 6)" "$(jq '.entries | length' "$S")" 6
jq '.profiles.design.excludePlugins = "b@mp"' "$REG_ORIG" > "$T/registry-exbad.json"
env T3_AP_REGISTRY="$T/registry-exbad.json" bash "$GEN" --dry-run --profile design >/dev/null 2>&1; rc=$?
expect_eq "36 a non-list excludePlugins exits 2" "$rc" 2

names_of() { jq -r '[.entries[] | .include_only[]] | sort | join(",")' "$1"; }
jq '.profiles.design.skillAllow = ["a1","b1","ghost-skill"]' "$REG_ORIG" > "$T/registry-allow.json"
fresh
out="$(env T3_AP_REGISTRY="$T/registry-allow.json" bash "$GEN" --apply --profile design 2>&1)"; rc=$?
S="$(home_of)/config/skills.json"
expect_eq "38 apply with skillAllow exits 0" "$rc" 0
expect_eq "38 only the allowed plugin skills and the pin stay" "$(names_of "$S")" "a1,b1,gemini-frontend-design"
expect_ok "38 an allowed name that matches no skill is noted" grep -q "skillAllow name 'ghost-skill' matched no skill" <<<"$out"
jq '.profiles.design.excludeSkills = ["a2","g1"]' "$REG_ORIG" > "$T/registry-excl.json"
fresh
env T3_AP_REGISTRY="$T/registry-excl.json" bash "$GEN" --apply --profile design >/dev/null 2>&1; rc=$?
S="$(home_of)/config/skills.json"
expect_eq "38 apply with excludeSkills exits 0" "$rc" 0
expect_eq "38 excluded names are gone, others and the pin stay" "$(names_of "$S")" "a1,b1,design-artifact,e,gemini-frontend-design,higgsfield-generate,higgsfield-soul-id,html"
jq '.profiles.design.skillAllow = ["a1"] | .profiles.design.excludeSkills = ["a1"]' "$REG_ORIG" > "$T/registry-both.json"
fresh
env T3_AP_REGISTRY="$T/registry-both.json" bash "$GEN" --apply --profile design >/dev/null 2>&1
expect_eq "38 a name in both lists is excluded (the pin stays)" "$(names_of "$(home_of)/config/skills.json")" "gemini-frontend-design"
for bad in '"a1"' '[1]' '["a/b"]' '[""]'; do
    jq --argjson v "$bad" '.profiles.design.skillAllow = $v' "$REG_ORIG" > "$T/registry-allowbad.json"
    env T3_AP_REGISTRY="$T/registry-allowbad.json" bash "$GEN" --dry-run --profile design >/dev/null 2>&1; rc=$?
    expect_eq "38 skillAllow $bad exits 2" "$rc" 2
    jq --argjson v "$bad" '.profiles.design.excludeSkills = $v' "$REG_ORIG" > "$T/registry-exclbad.json"
    env T3_AP_REGISTRY="$T/registry-exclbad.json" bash "$GEN" --dry-run --profile design >/dev/null 2>&1; rc=$?
    expect_eq "38 excludeSkills $bad exits 2" "$rc" 2
done

jq '.profiles.design.localSkills = [{path:"scripts/t3/agy-skills/skills",include:["gemini-prompting"]}]' "$REG_ORIG" > "$T/registry-local.json"
fresh
env T3_AP_REGISTRY="$T/registry-local.json" bash "$GEN" --apply --profile design >/dev/null 2>&1; rc=$?
S="$(home_of)/config/skills.json"
expect_eq "39 apply with localSkills exits 0" "$rc" 0
expect_eq "39 the repo skill's directory is listed with its name" "$(entry_of "$S" "$(cd "$HERE/../.." && pwd -P)/scripts/t3/agy-skills/skills")" '["gemini-prompting"]'
jq '.profiles.design.localSkills = [{path:"scripts/t3/agy-skills/skills",include:["no-such-skill"]}]' "$REG_ORIG" > "$T/registry-localbad.json"
env T3_AP_REGISTRY="$T/registry-localbad.json" bash "$GEN" --dry-run --profile design >/dev/null 2>&1; rc=$?
expect_eq "39 a local skill with no SKILL.md exits 2" "$rc" 2
jq '.profiles.design.localSkills = [{path:"../outside",include:["x"]}]' "$REG_ORIG" > "$T/registry-localdots.json"
env T3_AP_REGISTRY="$T/registry-localdots.json" bash "$GEN" --dry-run --profile design >/dev/null 2>&1; rc=$?
expect_eq "39 a local skill path with .. exits 2" "$rc" 2
jq '.profiles.design.localSkills = [{path:"/etc",include:["x"]}]' "$REG_ORIG" > "$T/registry-localabs.json"
env T3_AP_REGISTRY="$T/registry-localabs.json" bash "$GEN" --dry-run --profile design >/dev/null 2>&1; rc=$?
expect_eq "39 an absolute local skill path exits 2" "$rc" 2
for bad in '""' '"a,b"' '"*"' '".."'; do
    jq --argjson b "$bad" '.profiles.design.localSkills = [{path:"scripts/t3/agy-skills/skills",include:[$b]}]' "$REG_ORIG" > "$T/registry-localname.json"
    env T3_AP_REGISTRY="$T/registry-localname.json" bash "$GEN" --dry-run --profile design >/dev/null 2>&1; rc=$?
    expect_eq "39 a local skill name $bad exits 2" "$rc" 2
done

jq '.mcpCatalog = {playwright:{command:"sh",args:["-c","true"]},needsrepo:{command:"npm",args:["--prefix","${HIMMEL_REPO}/x"]}}' "$T/plugin-profiles.json" > "$T/plugin-profiles-mcp.json"
jq '.profiles.design.mcpServers = {ctx:{command:"sh",args:["-c","true"]}} | .profiles.design.optionalMcpServers = ["playwright","ghost","needsrepo"]' "$REG_ORIG" > "$T/registry-mcp.json"
mcp_env() { env T3_AP_REGISTRY="$T/registry-mcp.json" T3_AP_PLUGIN_PROFILES="$T/plugin-profiles-mcp.json" "$@"; }
fresh
out="$(mcp_env bash "$GEN" --apply --profile design 2>&1)"; rc=$?
M="$(home_of)/config/mcp_config.json"
expect_eq "37 apply with MCP servers exits 0" "$rc" 0
expect_eq "37 mcp_config.json holds the own and the catalog server" "$(jq -c '.mcpServers | keys' "$M")" '["ctx","playwright"]'
expect_ok "37 an optional server missing from the catalog is skipped with a note" grep -q "skip optional MCP server 'ghost'" <<<"$out"
expect_ok "37 an optional server that needs a checkout path is skipped with a note" grep -q "skip optional MCP server 'needsrepo'" <<<"$out"
expect_eq "37 mcp_config.json is mode 600" "$(mode_of "$M")" 600
mcp_env bash "$GEN" --check --profile design >/dev/null 2>&1; rc=$?
expect_eq "37 check passes after apply" "$rc" 0
out="$(mcp_env bash "$GEN" --apply --profile design 2>&1)"
expect_ok "37 a second apply leaves mcp_config.json UNCHANGED" grep -q "^UNCHANGED .*mcp_config.json" <<<"$out"
printf '{"mcpServers":{}}\n' > "$M"
mcp_env bash "$GEN" --check --profile design >/dev/null 2>&1; rc=$?
expect_eq "37 check fails on a drifted mcp_config.json" "$rc" 1
fresh
bash "$GEN" --apply --profile design >/dev/null 2>&1
expect_eq "37 a registry with no MCP data writes no mcp_config.json" "$(test -e "$(home_of)/config/mcp_config.json" && echo yes || echo no)" no
fresh
mk_bare_tok
mcp_env bash "$GEN" --apply --profile design >/dev/null 2>&1
smoke_hooks "$T/adp-deny/antigravity-hook-adapter.sh"
jq -n '{providerInstances:{antigravity_design:{driver:"antigravity",enabled:true}}}' > "$T3CODE_HOME/userdata/settings.json"
SOUT="$(mcp_env T3_AP_ADAPTER="$T/adp-deny/antigravity-hook-adapter.sh" bash "$GEN" --smoke --profile design 2>&1)"; SRC=$?
expect_eq "38 smoke with registry MCP servers exits 0" "$SRC" 0
expect_ok "38 smoke counts the two MCP servers" grep -q '^PASS mcp: 2 MCP servers reachable' <<<"$SOUT"
cp "$(home_of)/config/mcp_config.json" "$T/mcp-copy.json"
rm -f "$(home_of)/config/mcp_config.json"
SOUT="$(mcp_env T3_AP_ADAPTER="$T/adp-deny/antigravity-hook-adapter.sh" bash "$GEN" --smoke --profile design 2>&1)"; SRC=$?
expect_eq "38 smoke with the MCP config missing exits 1" "$SRC" 1
expect_ok "38 the FAIL says the MCP config differs from the registry" grep -q '^FAIL mcp: .*differs from the registry' <<<"$SOUT"
ln -s "$T/mcp-copy.json" "$(home_of)/config/mcp_config.json"
SOUT="$(mcp_env T3_AP_ADAPTER="$T/adp-deny/antigravity-hook-adapter.sh" bash "$GEN" --smoke --profile design 2>&1)"; SRC=$?
expect_ok "38 a symlinked mcp_config.json FAILs mcp" grep -q '^FAIL mcp: config/mcp_config.json is a symlink' <<<"$SOUT"

jq '.mcpCatalog = {playwright:{command:"no-such-optional-cmd-xyz"}}' "$T/plugin-profiles.json" > "$T/plugin-profiles-opt.json"
jq '.profiles.design.mcpServers = {ctx:{command:"sh"}} | .profiles.design.optionalMcpServers = ["playwright"]' "$REG_ORIG" > "$T/registry-opt.json"
fresh
mk_bare_tok
env T3_AP_REGISTRY="$T/registry-opt.json" T3_AP_PLUGIN_PROFILES="$T/plugin-profiles-opt.json" bash "$GEN" --apply --profile design >/dev/null 2>&1
smoke_hooks "$T/adp-deny/antigravity-hook-adapter.sh"
jq -n '{providerInstances:{antigravity_design:{driver:"antigravity",enabled:true}}}' > "$T3CODE_HOME/userdata/settings.json"
SOUT="$(env T3_AP_REGISTRY="$T/registry-opt.json" T3_AP_PLUGIN_PROFILES="$T/plugin-profiles-opt.json" T3_AP_ADAPTER="$T/adp-deny/antigravity-hook-adapter.sh" bash "$GEN" --smoke --profile design 2>&1)"; SRC=$?
expect_eq "38 an optional MCP server missing from PATH does not fail smoke" "$SRC" 0
expect_ok "38 the required server still counts as reachable" grep -q '^PASS mcp: 1 MCP servers reachable' <<<"$SOUT"
expect_ok "38 the missing optional server is an INFO line" grep -q '^INFO mcp: optional servers not available: playwright(command no-such-optional-cmd-xyz' <<<"$SOUT"

jq '.mcpCatalog = {playwright:{}}' "$T/plugin-profiles.json" > "$T/plugin-profiles-opt2.json"
fresh
mk_bare_tok
env T3_AP_REGISTRY="$T/registry-opt.json" T3_AP_PLUGIN_PROFILES="$T/plugin-profiles-opt2.json" bash "$GEN" --apply --profile design >/dev/null 2>&1
smoke_hooks "$T/adp-deny/antigravity-hook-adapter.sh"
jq -n '{providerInstances:{antigravity_design:{driver:"antigravity",enabled:true}}}' > "$T3CODE_HOME/userdata/settings.json"
SOUT="$(env T3_AP_REGISTRY="$T/registry-opt.json" T3_AP_PLUGIN_PROFILES="$T/plugin-profiles-opt2.json" T3_AP_ADAPTER="$T/adp-deny/antigravity-hook-adapter.sh" bash "$GEN" --smoke --profile design 2>&1)"; SRC=$?
expect_eq "38 an optional MCP server with no command or URL still fails smoke" "$SRC" 1
expect_ok "38 the FAIL names the malformed optional server" grep -q '^FAIL mcp: not reachable: playwright(no command or url)' <<<"$SOUT"
jq '.profiles.design.mcpServers = {"team ctx":{command:"sh"}}' "$REG_ORIG" > "$T/registry-badname.json"
env T3_AP_REGISTRY="$T/registry-badname.json" bash "$GEN" --dry-run --profile design >/dev/null 2>&1; rc=$?
expect_eq "38 an MCP server name with a space exits 2" "$rc" 2
for key in mcpServers optionalMcpServers catalogMcpServers; do
    jq --arg k "$key" '.profiles.design[$k] = (if $k == "mcpServers" then {my_srv:{command:"sh"}} else ["my_srv"] end)' "$REG_ORIG" > "$T/registry-underscore.json"
    err="$(env T3_AP_REGISTRY="$T/registry-underscore.json" bash "$GEN" --dry-run --profile design 2>&1)"; rc=$?
    expect_eq "38 a name with an underscore in $key, which the hook adapter refuses at each call, exits 2" "$rc" 2
    expect_ok "38 the message for $key names the allowed letters" grep -q 'every name made of letters, digits, . -;' <<<"$err"
done

fresh
mcp_env bash "$GEN" --apply --profile design >/dev/null 2>&1
M="$(home_of)/config/mcp_config.json"
chmod 644 "$M"
mcp_env bash "$GEN" --check --profile design >/dev/null 2>&1; rc=$?
expect_eq "39 check fails on a byte-identical mcp_config.json with mode 644" "$rc" 1
out="$(mcp_env bash "$GEN" --apply --profile design 2>&1)"
expect_eq "39 apply sets mode 600 on an identical file" "$(mode_of "$M")" 600
expect_ok "39 a mode repair prints WROTE, not UNCHANGED" grep -q "^WROTE .*mcp_config.json" <<<"$out"
chmod 644 "$M"
mcp_env T3_AP_ADAPTER="$T/adp-deny/antigravity-hook-adapter.sh" bash "$GEN" --smoke --profile design 2>&1 | grep -q '^FAIL mcp: .*mode 644'
expect_eq "39 smoke FAILs a byte-identical mcp_config.json with mode 644" "$?" 0

fresh
bash "$GEN" --apply --profile design >/dev/null 2>&1
chmod 644 "$(home_of)/config/skills.json"
bash "$GEN" --check --profile design >/dev/null 2>&1; rc=$?
expect_eq "39 check fails on a byte-identical skills.json with mode 644" "$rc" 1
bash "$GEN" --apply --profile design >/dev/null 2>&1
expect_eq "39 apply sets mode 600 on an identical skills.json" "$(mode_of "$(home_of)/config/skills.json")" 600

jq '.profiles.design.mcpServers = {}' "$REG_ORIG" > "$T/registry-mcp-empty.json"
fresh
mkdir -p "$(home_of)/config"
printf '{"mcpServers":{"stale":{"command":"sh"}}}\n' > "$(home_of)/config/mcp_config.json"
env T3_AP_REGISTRY="$T/registry-mcp-empty.json" bash "$GEN" --apply --profile design >/dev/null 2>&1
expect_eq "39 an explicit empty mcpServers removes a stale server" "$(jq -c '.mcpServers' "$(home_of)/config/mcp_config.json")" '{}'

jq '.profiles.design.excludePlugins = false' "$REG_ORIG" > "$T/registry-bad1.json"
jq '.profiles.design.mcpServers = false' "$REG_ORIG" > "$T/registry-bad2.json"
jq '.profiles.design.optionalMcpServers = false' "$REG_ORIG" > "$T/registry-bad3.json"
jq '.profiles.design.mcpServers = {x:"notanobject"}' "$REG_ORIG" > "$T/registry-bad4.json"
for b in 1 2 3 4; do
    env T3_AP_REGISTRY="$T/registry-bad$b.json" bash "$GEN" --dry-run --profile design >/dev/null 2>&1; rc=$?
    expect_eq "39 a malformed profile field (case $b) exits 2" "$rc" 2
done

jq '.profiles.design.mcpEnv = {playwright:{TMPDIR:"/tmp"},ctx:{ADDED:"1"},ghost:{TMPDIR:"/tmp"}} | .profiles.design.mcpServers.ctx.env = {KEPT:"yes"}' "$T/registry-mcp.json" > "$T/registry-mcpenv.json"
fresh
env T3_AP_REGISTRY="$T/registry-mcpenv.json" T3_AP_PLUGIN_PROFILES="$T/plugin-profiles-mcp.json" bash "$GEN" --apply --profile design >/dev/null 2>&1; rc=$?
M="$(home_of)/config/mcp_config.json"
expect_eq "40 apply with mcpEnv exits 0" "$rc" 0
expect_eq "40 mcpEnv sets TMPDIR on the catalog server" "$(jq -c '.mcpServers.playwright.env' "$M")" '{"TMPDIR":"/tmp"}'
expect_eq "40 mcpEnv leaves the catalog command and args" "$(jq -c '.mcpServers.playwright | [.command, .args]' "$M")" '["sh",["-c","true"]]'
expect_eq "40 mcpEnv merges with a server's own env" "$(jq -cS '.mcpServers.ctx.env' "$M")" '{"ADDED":"1","KEPT":"yes"}'
expect_eq "40 mcpEnv for a skipped server adds no entry" "$(jq -c '.mcpServers | keys' "$M")" '["ctx","playwright"]'
n=0
for bad_env in 'false' '{playwright:"TMPDIR=/tmp"}' '{playwright:{TMPDIR:1}}' '{playwright:{"BAD NAME":"x"}}'; do
    n=$((n+1))
    jq ".profiles.design.mcpEnv = $bad_env" "$T/registry-mcp.json" > "$T/registry-mcpenv-bad.json"
    env T3_AP_REGISTRY="$T/registry-mcpenv-bad.json" T3_AP_PLUGIN_PROFILES="$T/plugin-profiles-mcp.json" bash "$GEN" --dry-run --profile design >/dev/null 2>&1; rc=$?
    expect_eq "40 a malformed mcpEnv (case $n) exits 2" "$rc" 2
done

T3_LONG_TMPDIR="$(printf '/%066d' 0)"
chrome_sock_len() { local s="$1/com.google.Chrome.XXXXXX/SingletonSocket"; echo "${#s}"; }
jq --slurpfile real "$HERE/antigravity-profiles.json" '.profiles.design.mcpEnv = ($real[0].profiles.design.mcpEnv // {})' "$T/registry-mcp.json" > "$T/registry-sock.json"
fresh
env HIMMEL_TMP_ROOT="$HT" T3_AP_REGISTRY="$T/registry-sock.json" T3_AP_PLUGIN_PROFILES="$T/plugin-profiles-mcp.json" bash "$GEN" --apply --profile design >/dev/null 2>&1; rc=$?
expect_eq "41 apply with the design mcpEnv exits 0" "$rc" 0
expect_eq "41 the token resolves under himmel_tmp_root" "$(jq -r '.mcpServers.playwright.env.TMPDIR' "$(home_of)/config/mcp_config.json")" "$HT/pw"
expect_ok "41 apply creates the TMPDIR directory" test -d "$HT/pw"
jq '.profiles.design.optionalMcpServers -= ["playwright"] | .profiles.design.catalogMcpServers = ["playwright"]' "$T/registry-sock.json" > "$T/registry-sock-cat.json"
fresh
env HIMMEL_TMP_ROOT="$HT" T3_AP_REGISTRY="$T/registry-sock-cat.json" T3_AP_PLUGIN_PROFILES="$T/plugin-profiles-mcp.json" bash "$GEN" --apply --profile design >/dev/null 2>&1; rc=$?
expect_eq "41 apply with a catalogMcpServers server exits 0" "$rc" 0
expect_eq "41 the token resolves for a catalogMcpServers server" "$(jq -r '.mcpServers.playwright.env.TMPDIR' "$(home_of)/config/mcp_config.json")" "$HT/pw"
env HIMMEL_TMP_ROOT="$HT" HIMMEL_TMP_FSTYPE_UNKNOWN=1 T3_AP_REGISTRY="$T/registry-sock.json" T3_AP_PLUGIN_PROFILES="$T/plugin-profiles-mcp.json" bash "$GEN" --dry-run --profile design >/dev/null 2>&1; rc=$?
expect_eq "41 a RAM-backed himmel_tmp root exits 2" "$rc" 2
HT2="$(himmel_tmp_mkdir t3ap-sym)"; sym_ok=no
if [ -n "$HT2" ] && ln -s "$T" "$HT2/pw"; then sym_ok=yes; fi
expect_eq "41 the symlink fixture was created" "$sym_ok" yes
out="$(env HIMMEL_TMP_ROOT="$HT2" T3_AP_REGISTRY="$T/registry-sock.json" T3_AP_PLUGIN_PROFILES="$T/plugin-profiles-mcp.json" bash "$GEN" --apply --profile design 2>&1 >/dev/null)"; rc=$?
expect_eq "41 a symlinked <root>/pw exits 2" "$rc" 2
expect_ok "41 the symlink refusal says symlink" grep -q "symlink" <<<"$out"
rm -rf "$HT2"; HT2=""
LONGROOT="$HT/$(printf 'a%.0s' $(seq 1 70))"
out="$(env HIMMEL_TMP_ROOT="$LONGROOT" T3_AP_REGISTRY="$T/registry-sock.json" T3_AP_PLUGIN_PROFILES="$T/plugin-profiles-mcp.json" bash "$GEN" --dry-run --profile design 2>&1 >/dev/null)"; rc=$?
expect_eq "41 a himmel_tmp root that overflows Chrome's socket path exits 2" "$rc" 2
expect_ok "41 the overflow refusal names the socket path" grep -q "socket path" <<<"$out"
jq '.profiles.design.mcpEnv = {ghost:{TMPDIR:"@HIMMEL_TMP@/pw"}}' "$T/registry-mcp.json" > "$T/registry-ghost.json"
env HIMMEL_TMP_ROOT="$HT" HIMMEL_TMP_FSTYPE_UNKNOWN=1 T3_AP_REGISTRY="$T/registry-ghost.json" T3_AP_PLUGIN_PROFILES="$T/plugin-profiles-mcp.json" bash "$GEN" --dry-run --profile design >/dev/null 2>&1; rc=$?
expect_eq "41 a token on a server the profile does not enable needs no temp root" "$rc" 0
jq '.profiles.design.mcpEnv = {ctx:{TMPDIR:"@HIMMEL_TMP@/pw"}}' "$T/registry-mcp.json" > "$T/registry-ctxtok.json"
env HIMMEL_TMP_ROOT="$HT" HIMMEL_TMP_FSTYPE_UNKNOWN=1 T3_AP_REGISTRY="$T/registry-ctxtok.json" T3_AP_PLUGIN_PROFILES="$T/plugin-profiles-mcp.json" bash "$GEN" --dry-run --profile design >/dev/null 2>&1; rc=$?
expect_eq "41 control: a token on an enabled server still needs a usable temp root" "$rc" 2
sock_tmp="$(jq -r --arg inherited "$T3_LONG_TMPDIR" '.mcpServers.playwright.env.TMPDIR // $inherited' "$(home_of)/config/mcp_config.json")"
expect_eq "41 the generated config yields a TMPDIR to measure" "$([ -n "$sock_tmp" ] && echo yes || echo no)" yes
sock_len="$(chrome_sock_len "$sock_tmp")"
expect_eq "41 control: T3's inherited TMPDIR overflows Chrome's socket path" "$([ "$(chrome_sock_len "$T3_LONG_TMPDIR")" -ge 107 ] && echo over || echo under)" over
expect_eq "41 playwright's socket path stays under 107 bytes (got $sock_len)" "$([ "$sock_len" -lt 107 ] && echo under || echo over)" under

write_registry "$PIN" '["design","design-imagegen"]'
cp "$T/installed.orig" "$P/installed_plugins.json"
fresh
bash "$GEN" --apply --profile design >/dev/null 2>&1; rc=$?
expect_eq "U1 apply exits 0" "$rc" 0
mkskill "$T/plug/d-v2/higgsfield-generate"; mkskill "$T/plug/d-v2/higgsfield-soul-id"
jq --arg p "$T/plug/d-v2" '.plugins["d@mp"] = [{scope:"user",installPath:$p,version:"2"}]' "$T/installed.orig" > "$P/installed_plugins.json"
out="$(bash "$GEN" --check --profile design 2>/dev/null)"; rc=$?
expect_eq "U1 check after a plugin version move exits 1" "$rc" 1
expect_ok "U1 the check line names skills.json differs" grep -q '^NOT OK antigravity_design;.*skills.json differs' <<<"$out"
out="$(bash "$GEN" --apply --profile design 2>&1)"
expect_ok "U1 apply prints WROTE for skills.json" grep -q '^WROTE .*skills.json' <<<"$out"
expect_eq "U1 skills.json names the new install path" "$(entry_of "$(home_of)/config/skills.json" "$T/plug/d-v2")" '["higgsfield-generate","higgsfield-soul-id"]'
bash "$GEN" --check --profile design >/dev/null 2>&1; rc=$?
expect_eq "U1 check after the re-apply exits 0" "$rc" 0
cp "$T/installed.orig" "$P/installed_plugins.json"

fresh
mkskill "$HOME/.agents/skills/hx/higgsfield-generate"; mkskill "$HOME/.agents/skills/hx/higgsfield-soul-id"
ln -s "$HOME/.agents/skills/hx" "$T/plug/agents-link"
jq --arg p "$T/plug/agents-link" '.plugins["d@mp"] = [{scope:"user",installPath:$p,version:"1"}]' "$T/installed.orig" > "$P/installed_plugins.json"
out="$(bash "$GEN" --apply --profile design 2>&1)"; rc=$?
expect_eq "H2 an install path symlinked into ~/.agents/skills exits 3" "$rc" 3
expect_ok "H2 prints REFUSED" grep -q REFUSED <<<"$out"
expect_eq "H2 nothing written" "$(test -e "$(home_of)" && echo yes || echo no)" no
bash "$GEN" --dry-run --profile design >/dev/null 2>&1; rc=$?
expect_eq "H2 dry-run refuses too" "$rc" 3
cp "$T/installed.orig" "$P/installed_plugins.json"
rm -f "$T/plug/agents-link"

fresh
out="$(bash "$GEN" --check --profile design 2>/dev/null)"; rc=$?
expect_eq "C1 check on a missing home exits 1" "$rc" 1
expect_eq "C1 the first line's first reason is home missing" "$(printf '%s\n' "$out" | head -n 1 | cut -d';' -f1-2)" "NOT OK antigravity_design; home missing"

CHOKEPOINTS="$HERE/../chokepoints.json"
CSG_LIB="$HERE/../lib/chokepoint-seam-guard.sh"
# shellcheck source=scripts/lib/chokepoint-seam-guard.sh
. "$CSG_LIB" || { bad "cannot load $CSG_LIB"; exit 1; }
SEAM_EXCLUDE="T3_PI_BUILTIN_RELAY T3CODE_HOME"
AP_KEY="scripts/t3/antigravity-profiles.sh"
AP_SEAMS="HIMMEL_AGY_SKILL_CACHE T3_AP_ADAPTER T3_AP_BACKSTOP T3_AP_PLUGIN_PROFILES T3_AP_REGISTRY"
AP_SCAN="$GEN"
BS_KEY="scripts/antigravity/install-antigravity-backstop.sh"
BS_SEAMS="HIMMEL_PRIMARY_ROOT"
BS_SCAN="$HERE/../antigravity/install-antigravity-backstop.sh"
seam_list() {
    local label="$1" key="$2" fixed="$3" got n scan rc missing=""
    shift 3
    got="$(jq -r --arg k "$key" '.[$k].seam_env_vars | sort | join(" ")' "$CHOKEPOINTS" 2>/dev/null)"
    expect_eq "S-LIST $label: $key equals the fixed list" "$got" "$fixed"
    scan="$(grep -ohE '\$\{(T3_AP_|T3_PI_|HIMMEL_AGY_SKILL_CACHE|HIMMEL_PRIMARY_ROOT|HIMMEL_PROFILE_|PLUGIN_PROFILES_)[A-Z_]*' "$@")"; rc=$?
    expect_eq "S-LIST $label: the scan read its sources and matched" "$rc" 0
    while IFS= read -r n; do
        [ -n "$n" ] || continue
        case " $SEAM_EXCLUDE $got " in *" $n "*) ;; *) missing="$missing $n" ;; esac
    done <<< "$(printf '%s\n' "$scan" | sed 's/^.*\${//' | sort -u)"
    expect_eq "S-LIST $label: every seam its script reads is in $key" "$missing" ""
}
seam_gate() {
    local label="$1" key="$2" fixed="$3" got n out rc
    got="$(_csg_registry_seams "$CHOKEPOINTS" "$key" | tr ' ' '\n' | sort | tr '\n' ' ')"
    expect_eq "S-GATE $label: _csg_registry_seams $key equals the fixed list" "${got% }" "$fixed"
    for n in $fixed; do
        out="$(unset "$n"; env -0 > "$T/csg-base"; export "$n=x"; _csg_verdict "$T/csg-base" "$T" "$T" "$fixed")"; rc=$?
        expect_eq "S-GATE $label: $n set after launch is refused by name" "$rc|$out" "1|$n"
        out="$(export "$n=x"; env -0 > "$T/csg-base"; _csg_verdict "$T/csg-base" "$T" "$T" "$fixed")"; rc=$?
        expect_eq "S-GATE $label: $n equal to the launch value is allowed" "$rc|$out" "0|"
    done
}
seam_list ap "$AP_KEY" "$AP_SEAMS" "$AP_SCAN"
seam_list backstop "$BS_KEY" "$BS_SEAMS" "$BS_SCAN"
seam_gate ap "$AP_KEY" "$AP_SEAMS"
seam_gate backstop "$BS_KEY" "$BS_SEAMS"

fresh
jq -n '{floor:["a@mp"],base:["b@mp"],profiles:{"worker-impl":{enable:[]}}}' > "$T/worker-plugin-profiles.json"
jq -n '{profiles:{worker:{resolve:"role",fromProfiles:["worker-impl"],skillAllow:["a1","b1"],mcpServers:{}}}}' > "$T/worker-registry.json"
worker_env() { env T3_AP_REGISTRY="$T/worker-registry.json" T3_AP_PLUGIN_PROFILES="$T/worker-plugin-profiles.json" "$@"; }
worker_hex="455aa9657cbf7f0ca824078f3fab17bb18da1b015be20e690508f262c0a5a6e1"
worker_home="$T3CODE_HOME/userdata/providers/antigravity/$worker_hex"
expect_ok "worker apply uses inherited operational plugins" worker_env bash "$GEN" --apply --profile worker
expect_eq "worker resolves only allowed operational skills" "$(jq -c '[.entries[].include_only[]] | sort' "$worker_home/config/skills.json")" '["a1","b1"]'
expect_eq "worker materializes an explicit empty external MCP config" "$(jq -c . "$worker_home/config/mcp_config.json")" '{"mcpServers":{}}'
expect_ok "worker home passes check" worker_env bash "$GEN" --check --profile worker
jq '.profiles.worker.skillAllow = ["a1"] | .profiles.worker.allowPluginSkills = ["b@mp"]' "$T/worker-registry.json" > "$T/worker-registry-along.json"
for n in $(seq 22); do mkskill "$T/plug/b/skills/many-$n"; done
fresh
worker_home="$T3CODE_HOME/userdata/providers/antigravity/$worker_hex"
expect_ok "worker apply takes along the skills of an allowed plugin" worker_env T3_AP_REGISTRY="$T/worker-registry-along.json" bash "$GEN" --apply --profile worker
expect_eq "a fresh worker home has its listed skill and all 23 of the allowed plugin" "$(jq -c '[.entries[].include_only[]] | [contains(["a1","b1","many-22"]), length]' "$worker_home/config/skills.json")" '[true,24]'
expect_ok "worker home with an allowed plugin passes check" worker_env T3_AP_REGISTRY="$T/worker-registry-along.json" bash "$GEN" --check --profile worker
jq '.profiles.worker.skillAllow += ["missing-mandatory"]' "$T/worker-registry-along.json" > "$T/worker-registry-along-missing.json"
worker_env T3_AP_REGISTRY="$T/worker-registry-along-missing.json" bash "$GEN" --check --profile worker >/dev/null 2>&1; rc=$?
expect_eq "worker with an allowed plugin and a missing listed skill does not qualify" "$rc" 1
rm -rf "$T/plug/b/skills/many-"*
if jq '.profiles.worker.skillAllow += ["missing-mandatory"]' "$T/worker-registry.json" > "$T/worker-registry-new.json" &&
    mv "$T/worker-registry-new.json" "$T/worker-registry.json"; then
    out="$(worker_env bash "$GEN" --check --profile worker 2>/dev/null)"; rc=$?
    expect_eq "worker with missing operational skill does not qualify" "$rc" 1
    expect_ok "missing worker skill gets the expected NOT OK diagnosis" grep -q '^NOT OK antigravity_worker;.*worker operational skills are missing' <<<"$out"
else
    bad "cannot prepare missing worker skill fixture"
fi

CHIEF_SKILLS="effort-assess,handover,minerva,pr-check,qmd,release-manager,stuck-playbook,ticket-standard"
CHIEF_RESOLVED="effort-assess,gemini-prompting,handover,minerva,pr-check,qmd,release-manager,stuck-playbook,ticket-standard"
for sk in $(printf '%s' "$CHIEF_SKILLS" | tr ',' ' '); do mkskill "$T/plug/h/skills/$sk"; done
jq --arg r "$T/plug" '.plugins["h@mp"] = [{scope:"user",installPath:($r+"/h"),version:"1"}]' "$P/installed_plugins.json" > "$T/installed-chief.json" && cp "$T/installed-chief.json" "$P/installed_plugins.json"
jq -n --slurpfile real "$REAL_PLUGIN_PROFILES" '{profiles:{chief:{enable:["h@mp"]}},mcpCatalog:($real[0].mcpCatalog + {probe:{command:"npm",args:["--prefix","${HIMMEL_REPO}/probe"]}})}' > "$T/pp-chief.json"
jq '{deniedRoles: .deniedRoles, profiles: {chief: (.profiles.chief + {catalogMcpServers: ["probe"]})}}' "$REAL_REGISTRY" > "$T/chief-registry.json"
chief_env() { env T3_AP_REGISTRY="${CHIEF_REG:-$T/chief-registry.json}" T3_AP_PLUGIN_PROFILES="${CHIEF_PP:-$T/pp-chief.json}" "$@"; }
chief_hex="$(printf '%s' antigravity_chief | { sha256sum 2>/dev/null || shasum -a 256; } | cut -d' ' -f1)"

chief_h="$T/chief-t3"
env T3CODE_HOME="$chief_h" T3_AP_BACKSTOP="$REAL_BS" HIMMEL_AGY_SKILL_CACHE="$T/chief-cache" T3_AP_REGISTRY="$T/chief-registry.json" T3_AP_PLUGIN_PROFILES="$T/pp-chief.json" bash "$GEN" --apply --profile chief >/dev/null 2>&1; rc=$?
expect_eq "11 antigravity_chief applies with the real installer" "$rc" 0
expect_ok "11 antigravity_chief stays wired with the himmel backstop" jq -e 'has("himmel-antigravity-backstop")' "$chief_h/userdata/providers/antigravity/$chief_hex/config/hooks.json"
expect_eq "11 only the chief home exists under providers/antigravity" "$(find "$chief_h/userdata/providers/antigravity" -name hooks.json | wc -l | tr -d ' ')" 1
expect_eq "chief-not-denied: chief is not in the shipped deniedRoles" "$(jq -c '.deniedRoles | index("chief")' "$REAL_REGISTRY")" null
expect_eq "chief-not-denied: the shipped registry names a chief profile" "$(jq -r '.profiles | has("chief")' "$REAL_REGISTRY")" true
expect_eq "chief-not-denied: --list on the shipped registry names it" "$(env T3_AP_REGISTRY="$REAL_REGISTRY" bash "$GEN" --list 2>/dev/null | tr '\n' ' ')" "design creative worker chief design-a11y design-reference design-trial code-ui lane-impl worker-eval worker-docs worker-bus worker-vm worker-e2e worker-gcp lane-content "
jq -n '{profiles:{chief:{resolve:"addon",fromProfiles:["design"]}}}' > "$T/chief-ok-reg.json"
env T3_AP_REGISTRY="$T/chief-ok-reg.json" bash "$GEN" --list >/dev/null 2>&1; rc=$?
expect_eq "chief-not-denied: a registry role chief is accepted" "$rc" 0
expect_eq "denied-kept: deniedRoles is the base list minus chief" "$(jq -c '.deniedRoles' "$REAL_REGISTRY")" '["signer","maintainer-hooks","chief-relay","t3-relay","release-manager","operator","user","console-judge"]'
for role in signer maintainer-hooks maintainer-billed chief-relay t3-relay release-manager operator user console-judge chief_relay; do
    jq -n --arg role "$role" '{profiles:{worker:{resolve:"addon",fromProfiles:[$role]}}}' > "$T/denied-kept.json"
    env T3_AP_REGISTRY="$T/denied-kept.json" bash "$GEN" --list >/dev/null 2>&1; rc=$?
    expect_eq "denied-kept: $role as a fromProfile" "$rc" 2
    jq -n --arg role "$role" '{profiles:{($role):{resolve:"addon",fromProfiles:["design"]}}}' > "$T/denied-kept.json"
    env T3_AP_REGISTRY="$T/denied-kept.json" bash "$GEN" --list >/dev/null 2>&1; rc=$?
    expect_eq "denied-kept: $role as a registry role" "$rc" 2
done
jq -n '{profiles:{worker:{resolve:"addon",fromProfiles:["signer"]}}}' > "$T/denied-kept.json"
env T3_AP_REGISTRY="$T/denied-kept.json" bash "$GEN" --list >/dev/null 2>&1; rc=$?
expect_eq "denied-kept: signer in fromProfiles" "$rc" 2
for prof in design creative worker other; do
    jq -n --arg p "$prof" '{profiles:{($p):{resolve:"addon",fromProfiles:["chief"]}}}' > "$T/chief-only.json"
    env T3_AP_REGISTRY="$T/chief-only.json" bash "$GEN" --list >/dev/null 2>&1; rc=$?
    expect_eq "chief-only: profile '$prof' with fromProfiles chief is refused" "$rc" 2
    jq --arg p "$prof" '.profiles[$p] = {resolve:"addon",fromProfiles:["chief"]}' "$REAL_REGISTRY" > "$T/chief-only-real.json"
    env T3_AP_REGISTRY="$T/chief-only-real.json" bash "$GEN" --list >/dev/null 2>&1; rc=$?
    expect_eq "chief-only: the shipped registry plus '$prof' fromProfiles chief is refused" "$rc" 2
done
jq '.profiles.design.fromProfiles += ["chief"]' "$REAL_REGISTRY" > "$T/chief-only-design.json"
env T3_AP_REGISTRY="$T/chief-only-design.json" bash "$GEN" --list >/dev/null 2>&1; rc=$?
expect_eq "chief-only: the shipped design profile gaining fromProfiles chief is refused" "$rc" 2
jq -n '{profiles:{chief:{resolve:"addon",fromProfiles:["chief"]}}}' > "$T/chief-only.json"
env T3_AP_REGISTRY="$T/chief-only.json" bash "$GEN" --list >/dev/null 2>&1; rc=$?
expect_eq "chief-only: the profile named chief may use fromProfiles chief" "$rc" 0
jq -n '{profiles:{chief:{resolve:"addon",fromProfiles:["chief","signer"]}}}' > "$T/chief-only.json"
env T3_AP_REGISTRY="$T/chief-only.json" bash "$GEN" --list >/dev/null 2>&1; rc=$?
expect_eq "chief-only: the chief profile still refuses a denied role beside chief" "$rc" 2

fresh
chief_home="$T3CODE_HOME/userdata/providers/antigravity/$chief_hex"
chief_env bash "$GEN" --apply --profile chief >/dev/null 2>"$T/chief-err"; rc=$?
expect_eq "chief-skills: apply exits 0" "$rc" 0
expect_eq "chief-skills: the home carries the eight chief skills plus local gemini-prompting" "$(names_of "$chief_home/config/skills.json")" "$CHIEF_RESOLVED"
expect_eq "chief-skills: gemini-prompting resolves from the repo localSkills directory" "$(entry_of "$chief_home/config/skills.json" "$(cd "$HERE/../.." && pwd -P)/scripts/t3/agy-skills/skills")" '["gemini-prompting"]'
jq '.profiles.chief.skillAllow -= ["qmd"]' "$T/chief-registry.json" > "$T/chief-registry-drop.json"
fresh
chief_home="$T3CODE_HOME/userdata/providers/antigravity/$chief_hex"
CHIEF_REG="$T/chief-registry-drop.json" chief_env bash "$GEN" --apply --profile chief >/dev/null 2>&1; expect_eq "chief-skills mutation: the drop apply exits 0" "$?" 0
dropped="$(names_of "$chief_home/config/skills.json")"
# shellcheck disable=SC2015  # A && B || C is a pass/fail row here
[ "$dropped" != "$CHIEF_RESOLVED" ] && ok "chief-skills mutation: a registry that drops one skill is caught by the exact-list row" || bad "chief-skills mutation: dropping qmd did not change the resolved set"
jq '.profiles.chief.skillAllow += ["gemini-prompting"]' "$T/chief-registry.json" > "$T/chief-registry-dup.json"
mkskill "$T/plug/h/skills/gemini-prompting"
fresh
CHIEF_REG="$T/chief-registry-dup.json" chief_env bash "$GEN" --apply --profile chief >/dev/null 2>&1; rc=$?
expect_eq "chief-skills duplicate: plugin+local duplicate name is refused (rc 2)" "$rc" 2
rm -rf "$T/plug/h/skills/gemini-prompting"
fresh
chief_home="$T3CODE_HOME/userdata/providers/antigravity/$chief_hex"
chief_env bash "$GEN" --apply --profile chief >/dev/null 2>&1; expect_eq "chief-mcp: the apply exits 0" "$?" 0
REPO_PHYS="$(cd "$HERE/../.." && pwd -P)"
expect_eq "chief-mcp: mcp_config.json holds only the catalog server with the repo path filled" "$(jq -S -c . "$chief_home/config/mcp_config.json" 2>/dev/null)" "$(jq -n -S -c --arg r "$REPO_PHYS" '{mcpServers:{probe:{command:"npm",args:["--prefix",($r+"/probe")]}}}')"
# shellcheck disable=SC2016  # a grep pattern: its $ is literal
expect_eq "chief-mcp: no placeholder is left in the file" "$(grep -c '\${' "$chief_home/config/mcp_config.json" 2>/dev/null)" 0
chief_env bash "$GEN" --check --profile chief >/dev/null 2>&1; rc=$?
expect_eq "chief-mcp: --check passes after apply" "$rc" 0
chief_bad() {
    local name="$1" reg="$2" pp="$3" rc
    CHIEF_REG="$reg" CHIEF_PP="$pp" chief_env bash "$GEN" --dry-run --profile chief >/dev/null 2>&1; rc=$?
    expect_eq "catalog-bad: $name exits 2" "$rc" 2
}
jq '.profiles.chief.catalogMcpServers = ["no-such-server"]' "$T/chief-registry.json" > "$T/chief-reg-unknown.json"
chief_bad "an unknown catalog name" "$T/chief-reg-unknown.json" "$T/pp-chief.json"
jq '.profiles.chief.catalogMcpServers = "probe"' "$T/chief-registry.json" > "$T/chief-reg-string.json"
chief_bad "a string instead of a list" "$T/chief-reg-string.json" "$T/pp-chief.json"
jq '.mcpCatalog.probe.args[1] = "${OTHER}/x"' "$T/pp-chief.json" > "$T/pp-chief-other.json"
chief_bad "a placeholder other than HIMMEL_REPO" "$T/chief-registry.json" "$T/pp-chief-other.json"
jq '.profiles.chief.catalogMcpServers = ["bad name"]' "$T/chief-registry.json" > "$T/chief-reg-space.json"
chief_bad "a name with a space" "$T/chief-reg-space.json" "$T/pp-chief.json"

jq '.deniedRoles += ["chief"] | del(.profiles.chief)' "$REAL_REGISTRY" > "$T/reg-base-equiv.json"
jq -n '{floor:["a@mp"],base:["b@mp"],profiles:{"worker-impl":{enable:[]},"lane-impl":{enable:[]},"lane-content":{enable:[]}}}' > "$T/others-pp.json"
for sk in $(jq -r '.profiles.worker.skillAllow[]' "$REAL_REGISTRY"); do mkskill "$T/plug/a/skills/$sk"; done
for variant in shipped base-equiv; do
    fresh
    reg="$REAL_REGISTRY"; [ "$variant" = base-equiv ] && reg="$T/reg-base-equiv.json"
    env T3_AP_REGISTRY="$reg" T3_AP_PLUGIN_PROFILES="$T/others-pp.json" bash "$GEN" --apply --profile worker >/dev/null 2>&1; expect_eq "others-unchanged: the $variant worker apply exits 0" "$?" 0
    (cd "$T3CODE_HOME" && find . -type f | LC_ALL=C sort | while IFS= read -r f; do printf '%s %s\n' "$f" "$(cksum < "$f")"; done) > "$T/others-$variant.sum"
done
expect_eq "others-unchanged: the worker home is byte-identical with and without the chief profile in the registry" "$(cksum < "$T/others-shipped.sum")" "$(cksum < "$T/others-base-equiv.sum")"
expect_eq "shipped worker resolves 17 skills (16 operational plus local gemini-prompting)" "$(jq '[.entries[].include_only[]] | length' "$T3CODE_HOME/userdata/providers/antigravity/$worker_hex/config/skills.json")" 17
expect_eq "shipped worker loads gemini-prompting from the repo localSkills directory" "$(entry_of "$T3CODE_HOME/userdata/providers/antigravity/$worker_hex/config/skills.json" "$REPO_PHYS/scripts/t3/agy-skills/skills")" '["gemini-prompting"]'
# shellcheck disable=SC2015  # A && B || C is a pass/fail row here
[ -s "$T/others-shipped.sum" ] && ok "others-unchanged: the worker home was written" || bad "others-unchanged: the worker apply wrote nothing"
write_installed

rootskill() { mkdir -p "$1/references"; printf -- '---\nname: %s\ndescription: x\n---\n# skill\n' "$2" > "$1/SKILL.md"; printf 'ref\n' > "$1/references/r.md"; }
rootskill "$T/plug/h/1796674a0e73" "root-skill-name # shown in the skill list"
rootskill "$T/plug/h/2222222222ab" "root-skill-name # shown in the skill list"
rootskill "$T/plug/k/aaaaaaaaaaaa" "bad name!"
rootskill "$T/plug/m/named" "named"
jq '.plugins += [{"name":"h","skills":["./"]},{"name":"k","skills":["./"]},{"name":"m","skills":["./"]}]' "$T/mp/.claude-plugin/marketplace.json" > "$T/mp-roots.json" && mv "$T/mp-roots.json" "$T/mp/.claude-plugin/marketplace.json"
write_installed_roots() {
    jq -n --arg r "$T/plug" --arg h "${1:-h/1796674a0e73}" '{version:2,plugins:({
      "h@mp":[{scope:"user",installPath:($r+"/"+$h),version:"1"}],
      "k@mp":[{scope:"user",installPath:($r+"/k/aaaaaaaaaaaa"),version:"1"}],
      "m@mp":[{scope:"user",installPath:($r+"/m/named"),version:"1"}]})}' > "$P/installed_plugins.json"
}
printf '{"profiles":{"roots":{"enable":["h@mp","k@mp","m@mp"]}}}\n' > "$T/pp-roots.json"
jq -n '{profiles:{design:{resolve:"addon",fromProfiles:["roots"]}}}' > "$T/reg-roots.json"
roots_gen() { env T3_AP_REGISTRY="$T/reg-roots.json" T3_AP_PLUGIN_PROFILES="$T/pp-roots.json" bash "$GEN" "$@"; }

write_installed_roots
fresh
RLINKS="$HIMMEL_AGY_SKILL_CACHE/plugin-roots"
out="$(roots_gen --dry-run --profile design 2>&1)"; rc=$?
expect_eq "R1 dry-run exits 0" "$rc" 0
expect_ok "R1 dry-run lists no bare 12-hex include_only name" test -z "$(printf '%s\n' "$out" | grep -E '^ +"[0-9a-f]{12}"')"
expect_ok "R1 dry-run names the real skill name" grep -q '"root-skill-name"' <<<"$out"
expect_ok "R1 dry-run says it would link" grep -q "would link $RLINKS/h@mp/root-skill-name -> $T/plug/h/1796674a0e73" <<<"$out"
expect_ok "R1 dry-run creates no cache" test ! -e "$HIMMEL_AGY_SKILL_CACHE"
roots_gen --apply --profile design >/dev/null 2>&1; rc=$?
expect_eq "R2 apply exits 0" "$rc" 0
RS="$(home_of)/config/skills.json"
expect_eq "R2 hash-dir root skill: staged parent, include the SKILL.md name" "$(entry_of "$RS" "$RLINKS/h@mp")" '["root-skill-name"]'
expect_eq "R2 an unusable SKILL.md name falls back to the plugin name" "$(entry_of "$RS" "$RLINKS/k@mp")" '["k"]'
expect_eq "R2 a root dir already named like its skill keeps the plain entry" "$(entry_of "$RS" "$T/plug/m")" '["named"]'
expect_eq "R2 no include_only is a bare 12-hex name" "$(jq -r '[.entries[].include_only[] | select(test("^[0-9a-f]{12}$"))] | length' "$RS")" 0
expect_eq "R3 the staged name is a link to the version dir" "$(readlink "$RLINKS/h@mp/root-skill-name")" "$T/plug/h/1796674a0e73"
expect_ok "R3 the skill and its files are readable through the staged name" test -f "$RLINKS/h@mp/root-skill-name/SKILL.md" -a -f "$RLINKS/h@mp/root-skill-name/references/r.md"
roots_gen --check --profile design >/dev/null 2>&1; expect_eq "R4 check passes after apply" "$?" 0
roots_gen --apply --profile design >/dev/null 2>&1; expect_eq "R4 a second apply exits 0" "$?" 0
write_installed_roots h/2222222222ab
roots_gen --check --profile design >/dev/null 2>&1; expect_eq "R5 check fails when the plugin moved to a new version dir" "$?" 1
roots_gen --apply --profile design >/dev/null 2>&1; expect_eq "R5 apply after a plugin update exits 0" "$?" 0
expect_eq "R5 the staged name now follows the new version dir" "$(readlink "$RLINKS/h@mp/root-skill-name")" "$T/plug/h/2222222222ab"
roots_gen --check --profile design >/dev/null 2>&1; expect_eq "R5 check passes after the re-link" "$?" 0
rm "$RLINKS/h@mp/root-skill-name"
roots_gen --check --profile design >/dev/null 2>&1; expect_eq "R6 check fails when the staged link is missing" "$?" 1
mkdir "$RLINKS/h@mp/root-skill-name"
roots_gen --apply --profile design >/dev/null 2>&1; expect_eq "R6 apply refuses a real directory at the staged name" "$?" 2
rmdir "$RLINKS/h@mp/root-skill-name"
roots_gen --apply --profile design >/dev/null 2>&1; expect_eq "R6 apply restores the staged link" "$?" 0
write_installed_roots
fresh
env GIT_TEMPLATE_DIR= T3_AP_REGISTRY="$T/reg-roots.json" T3_AP_PLUGIN_PROFILES="$T/pp-roots.json" bash "$GEN" --apply --profile design >/dev/null 2>&1; expect_eq "R7 apply with an empty GIT_TEMPLATE_DIR exits 0" "$?" 0
expect_eq "R7 the root skill is staged under its name with an empty GIT_TEMPLATE_DIR" "$(entry_of "$(home_of)/config/skills.json" "$HIMMEL_AGY_SKILL_CACHE/plugin-roots/h@mp")" '["root-skill-name"]'
fresh
jq '.profiles.design.excludeSkills = ["root-skill-name"]' "$T/reg-roots.json" > "$T/reg-roots-ex.json"
mkdir -p "$HIMMEL_AGY_SKILL_CACHE/plugin-roots/h@mp"
mkdir "$HIMMEL_AGY_SKILL_CACHE/plugin-roots/h@mp/root-skill-name"
rex() { env T3_AP_REGISTRY="$T/reg-roots-ex.json" T3_AP_PLUGIN_PROFILES="$T/pp-roots.json" bash "$GEN" "$@"; }
rex --dry-run --profile design > "$T/rex.out" 2>&1; expect_eq "R8 dry-run with the root skill excluded exits 0" "$?" 0
expect_ok "R8 an excluded root skill plans no link" test -z "$(grep 'would link .*root-skill-name' "$T/rex.out")"
rex --apply --profile design >/dev/null 2>&1; expect_eq "R8 apply is not blocked by a directory at an excluded skill's link path" "$?" 0
rex --check --profile design >/dev/null 2>&1; expect_eq "R8 check ignores an excluded root skill's link" "$?" 0
expect_ok "R8 the excluded skill's directory is left alone" test -d "$HIMMEL_AGY_SKILL_CACHE/plugin-roots/h@mp/root-skill-name" -a ! -L "$HIMMEL_AGY_SKILL_CACHE/plugin-roots/h@mp/root-skill-name"

fresh
mkdir -p "$HIMMEL_AGY_SKILL_CACHE" "$T/elsewhere-$N"
ln -s "$T/elsewhere-$N" "$HIMMEL_AGY_SKILL_CACHE/plugin-roots"
roots_gen --apply --profile design >/dev/null 2>&1; expect_eq "R9 apply refuses a symlinked plugin-roots" "$?" 2
expect_ok "R9 nothing was created through the symlinked plugin-roots" test -z "$(ls -A "$T/elsewhere-$N")"
write_installed

write_installed
fresh
out="$(bash "$GEN" --resolve --profile design 2>"$T/rs.err")"; rc=$?
expect_eq "RS1 resolve exits 0" "$rc" 0
expect_ok "RS1 every stdout line is dir TAB name" test -z "$(printf '%s\n' "$out" | awk -F'\t' 'NF != 2')"
expect_ok "RS1 a default skills dir pair" grep -qxF "$(printf '%s\t%s' "$T/plug/a/skills" a1)" <<<"$out"
expect_ok "RS1 a marketplace root-level pair" grep -qxF "$(printf '%s\t%s' "$T/plug/d" higgsfield-generate)" <<<"$out"
expect_ok "RS1 an unfetched pin is named on stderr" grep -q "would fetch" "$T/rs.err"
expect_ok "RS1 resolve writes nothing under T3 home" test ! -e "$T3CODE_HOME"
expect_ok "RS1 resolve fetched no pin" test ! -e "$HIMMEL_AGY_SKILL_CACHE/pinsrc@$PIN"
bash "$GEN" --apply --profile design >/dev/null 2>&1
out="$(bash "$GEN" --resolve --profile design 2>"$T/rs.err")"; rc=$?
expect_eq "RS2 resolve after apply exits 0" "$rc" 0
expect_ok "RS2 the pinned skill is listed" grep -qxF "$(printf '%s\t%s' "$HIMMEL_AGY_SKILL_CACHE/pinsrc@$PIN/skills" gemini-frontend-design)" <<<"$out"
expect_ok "RS2 stderr is empty once the pin is fetched" test ! -s "$T/rs.err"
miss=0
while read -r d n; do [ -f "$d/$n/SKILL.md" ] || miss=$((miss+1)); done <<<"$out"
expect_eq "RS2 every printed dir/name has a SKILL.md" "$miss" 0
bash "$GEN" --resolve >/dev/null 2>&1; expect_eq "RS3 resolve without --profile exits 2" "$?" 2

jq '.profiles.second = .profiles.design | .profiles.broken = (.profiles.design + {skillAllow: ["nowhere-skill"]})' "$T/registry.json" > "$T/reg-each.json"
mkdir -p "$T/count-bin" "$T/each-resolve" "$T/each-check"
cat > "$T/count-bin/jq" <<STUB
#!/bin/sh
printf '%s\n' "\$*" >> "$T/jq-calls"
exec "$(command -v jq)" "\$@"
STUB
chmod +x "$T/count-bin/jq"
each_env() { env T3_AP_REGISTRY="$T/reg-each.json" "$@"; }
for mode in resolve check; do
    : > "$T/jq-calls"
    each_env PATH="$T/count-bin:$PATH" bash "$GEN" "--$mode" --each "$T/each-$mode" >/dev/null 2>&1; expect_eq "RS4 --$mode --each exits 0" "$?" 0
    expect_eq "RS4 --$mode --each reads a plugin once for three profiles" "$(grep -cF "$T/plug/b/.claude-plugin/plugin.json" "$T/jq-calls")" 1
    for p in design second broken; do
        each_env bash "$GEN" "--$mode" --profile "$p" >"$T/single.out" 2>"$T/single.err"; rc=$?
        expect_eq "RS4 --$mode --each gives $p the exit code of its own run" "$(cat "$T/each-$mode/$p.rc")" "$rc"
        expect_ok "RS4 --$mode --each gives $p the answer of its own run" cmp "$T/single.out" "$T/each-$mode/$p.out"
        expect_ok "RS4 --$mode --each gives $p the messages of its own run" cmp "$T/single.err" "$T/each-$mode/$p.err"
    done
done
expect_eq "RS4 a broken profile keeps its own error" "$(cat "$T/each-resolve/broken.rc")" 2
bash "$GEN" --apply --each "$T/each-check" >/dev/null 2>&1; expect_eq "RS4 --each with --apply exits 2" "$?" 2
bash "$GEN" --check --each "$T/no-such-folder" >/dev/null 2>&1; expect_eq "RS4 --each without its folder exits 2" "$?" 2
bash "$GEN" --resolve --profile design --profile design >/dev/null 2>&1; expect_eq "RS3 resolve with two profiles exits 2" "$?" 2
bash "$GEN" --resolve --apply --profile design >/dev/null 2>&1; expect_eq "RS3 resolve with --apply exits 2" "$?" 2
bash "$GEN" --resolve --profile nope >/dev/null 2>&1; expect_eq "RS3 resolve of an unknown profile exits 2" "$?" 2
write_installed_roots
fresh
out="$(roots_gen --resolve --profile design 2>/dev/null)"; rc=$?
expect_eq "RS4 resolve of root skills exits 0" "$rc" 0
expect_ok "RS4 a root skill is listed by its SKILL.md name under the staging dir" grep -qxF "$(printf '%s\t%s' "$HIMMEL_AGY_SKILL_CACHE/plugin-roots/h@mp" root-skill-name)" <<<"$out"
expect_ok "RS4 the staging link exists so the pair resolves" test -f "$HIMMEL_AGY_SKILL_CACHE/plugin-roots/h@mp/root-skill-name/SKILL.md"
write_installed

git init -q "$T/rootsrc.git" || exit 1
printf -- '---\nname: rootsk\ndescription: a root skill\n---\n# root\n' > "$T/rootsrc.git/SKILL.md"
mkdir -p "$T/rootsrc.git/scripts"; printf 'x\n' > "$T/rootsrc.git/scripts/run.sh"
git -C "$T/rootsrc.git" add -A
git -C "$T/rootsrc.git" -c user.name=t -c user.email=t@example.invalid commit -q -m root || exit 1
RPIN="$(git -C "$T/rootsrc.git" rev-parse HEAD)"
jq -n --arg repo "file://$T/rootsrc.git" --arg c "$RPIN" \
  '{profiles:{design:{resolve:"addon",fromProfiles:["design"],skillAllow:["a1","rootsk"],rootPinnedSkills:[{repo:$repo,commit:$c,name:"rootsk",license:"MIT"}]}}}' > "$T/reg-rootpin.json"
rp() { env T3_AP_REGISTRY="$T/reg-rootpin.json" bash "$GEN" "$@"; }
fresh
out="$(rp --resolve --profile design 2>"$T/rp.err")"; rc=$?
expect_eq "RP1 resolve before the fetch exits 0" "$rc" 0
expect_ok "RP1 the root pin is named as a fetch to come" grep -q "would fetch" "$T/rp.err"
expect_ok "RP1 the root skill is listed under its staging dir" grep -qxF "$(printf '%s\t%s' "$HIMMEL_AGY_SKILL_CACHE/plugin-roots/rootsrc@$RPIN" rootsk)" <<<"$out"
rp --apply --profile design >/dev/null 2>&1; expect_eq "RP2 apply fetches the root pin: rc 0" "$?" 0
out="$(rp --resolve --profile design 2>"$T/rp.err")"; rc=$?
expect_eq "RP2 resolve after the fetch exits 0" "$rc" 0
expect_ok "RP2 stderr is empty" test ! -s "$T/rp.err"
expect_ok "RP2 the staged skill reaches the pinned SKILL.md" test -f "$HIMMEL_AGY_SKILL_CACHE/plugin-roots/rootsrc@$RPIN/rootsk/SKILL.md"
expect_ok "RP2 and the pinned checkout's other files" test -f "$HIMMEL_AGY_SKILL_CACHE/plugin-roots/rootsrc@$RPIN/rootsk/scripts/run.sh"
rp --check --profile design >/dev/null 2>&1; expect_eq "RP2 check is OK after apply" "$?" 0
jq '.profiles.design.rootPinnedSkills[0].name = "othername" | .profiles.design.skillAllow = ["a1","othername"]' "$T/reg-rootpin.json" > "$T/reg-rootpin-bad.json"
env T3_AP_REGISTRY="$T/reg-rootpin-bad.json" bash "$GEN" --resolve --profile design >/dev/null 2>"$T/rp.err"; expect_eq "RP3 a root pin whose SKILL.md names another skill: rc 2" "$?" 2
expect_ok "RP3 and says so" grep -q "is not 'othername'" "$T/rp.err"
jq '.profiles.design.rootPinnedSkills[0].commit = "abc"' "$T/reg-rootpin.json" > "$T/reg-rootpin-bad2.json"
env T3_AP_REGISTRY="$T/reg-rootpin-bad2.json" bash "$GEN" --resolve --profile design >/dev/null 2>&1; expect_eq "RP3 a root pin without a full sha: rc 2" "$?" 2
jq '.profiles.design.skillAllow = ["a1","nowhere-skill"] | del(.profiles.design.rootPinnedSkills)' "$T/reg-rootpin.json" > "$T/reg-missing.json"
out="$(env T3_AP_REGISTRY="$T/reg-missing.json" bash "$GEN" --resolve --profile design 2>"$T/rp.err")"; rc=$?
expect_eq "RP4 resolve of an allowed skill that is on no disk: rc 2" "$rc" 2
expect_ok "RP4 and names it" grep -q "nowhere-skill" "$T/rp.err"
expect_eq "RP4 and prints no partial list" "$out" ""
env T3_AP_REGISTRY="$T/reg-missing.json" bash "$GEN" --dry-run --profile design >/dev/null 2>&1; expect_eq "RP4 dry-run keeps warning only: rc 0" "$?" 0

CLI_TOK="$HOME/.gemini/antigravity-acp/antigravity-oauth-token"
rm -rf "$HOME/.gemini"
fresh
mk_bare_tok
chmod 000 "$(bare_tok)"
out="$(bash "$GEN" --apply --profile design 2>&1)"; rc=$?
expect_eq "D1 apply links the agy CLI login without reading it (the unreadable stub proves no read)" "$rc" 0
expect_ok "D1 the CLI token is a symlink" test -L "$CLI_TOK"
expect_eq "D1 it points at the bare T3 token" "$(readlink "$CLI_TOK")" "$(bare_tok)"
expect_ok "D1 apply says the CLI login is linked" grep -q "^LOGIN-LINKED $CLI_TOK" <<<"$out"
expect_eq "D1 the CLI antigravity-acp dir is mode 700" "$(mode_of "$HOME/.gemini/antigravity-acp")" 700
expect_ok "D1 no token byte reaches the output" test -z "$(grep -F stub-not-a-credential <<<"$out")"
out="$(bash "$GEN" --apply --profile design 2>&1)"; rc=$?
expect_ok "D2 a second apply says LOGIN-OK for the CLI link" grep -q "^LOGIN-OK $CLI_TOK" <<<"$out"
chmod 600 "$(bare_tok)"
bash "$GEN" --dry-run --profile design >/dev/null 2>&1
expect_eq "D3 dry-run writes no CLI link" "$(rm -rf "$HOME/.gemini"; bash "$GEN" --dry-run --profile design >/dev/null 2>&1; test -e "$HOME/.gemini" && echo yes || echo no)" no

rm -rf "$HOME/.gemini"; mkdir -p "$HOME/.gemini/antigravity-acp"
printf 'cli-own-stub\n' > "$CLI_TOK"
out="$(bash "$GEN" --apply --profile design 2>&1)"; rc=$?
expect_eq "D4 apply over an agy CLI login of its own exits 0" "$rc" 0
expect_ok "D4 it prints LOGIN-KEPT for the CLI token" grep -q "^LOGIN-KEPT $CLI_TOK" <<<"$out"
expect_eq "D4 the CLI token content is untouched" "$(cat "$CLI_TOK")" cli-own-stub
expect_ok "D4 and stays a regular file" test -f "$CLI_TOK" -a ! -L "$CLI_TOK"

rm -rf "$HOME/.gemini"
fresh
out="$(bash "$GEN" --apply --profile design 2>&1)"; rc=$?
expect_eq "D5 apply with no bare login still exits 0" "$rc" 0
expect_ok "D5 it says NOLOGIN for the CLI" grep -q "^NOLOGIN agy-cli" <<<"$out"
expect_ok "D5 and links nothing" test ! -e "$HOME/.gemini"

rm -rf "$HOME/.gemini"; mkdir -p "$HOME/.gemini/antigravity-acp"
ln -s "$T/missing-token" "$CLI_TOK"
fresh
mk_bare_tok
out="$(bash "$GEN" --apply --profile design 2>&1)"; rc=$?
expect_eq "D6 a dangling CLI link is kept" "$(readlink "$CLI_TOK")" "$T/missing-token"
expect_ok "D6 and it is named" grep -q "^LOGIN-KEPT $CLI_TOK (a link to nothing" <<<"$out"
rm -rf "$HOME/.gemini"

rm -rf "$HOME/.gemini"
fresh
mk_bare_tok
mkdir -p "$T/race-bin"
# shellcheck disable=SC2016
printf '#!/bin/sh\n%s "$@" || exit\nfor a in "$@"; do case "$a" in */.gemini/antigravity-acp) printf "cli-new-stub\\n" > "$a/antigravity-oauth-token" ;; esac; done\n' "$(command -v mkdir)" > "$T/race-bin/mkdir"
chmod +x "$T/race-bin/mkdir"
out="$(PATH="$T/race-bin:$PATH" bash "$GEN" --apply --profile design 2>&1)"; rc=$?
expect_eq "D7 a CLI token that appears while applying is not replaced" "$(cat "$CLI_TOK")" cli-new-stub
expect_eq "D7 and the refusal exits 2" "$rc" 2
rm -rf "$HOME/.gemini"

write_installed
printf '%s\n' '{"base":["c@mp","b@mp"],"floor":["g@mp"],"profiles":{"worker-docs":{"drop":["b@mp"],"enable":["d@mp"]},"signer":{}}}' > "$T/pp-resolve.json"
res() { env T3_AP_REGISTRY="$1" T3_AP_PLUGIN_PROFILES="$T/pp-resolve.json" bash "$GEN" --resolve --profile "$2" 2>/dev/null | cut -f2 | LC_ALL=C sort | tr '\n' ' '; }
printf '%s\n' '{"profiles":{"zeta":{"resolve":"role","fromProfiles":["worker-docs"]},"worker":{"resolve":"addon","fromProfiles":["worker-docs"]}}}' > "$T/reg-resolve.json"
fresh
expect_eq "role resolve by field: resolve role is base minus drop, plus enable, plus floor" "$(res "$T/reg-resolve.json" zeta)" "design-artifact g1 higgsfield-generate higgsfield-soul-id html "
expect_eq "role resolve by field: an addon entry named worker resolves enable only" "$(res "$T/reg-resolve.json" worker)" "higgsfield-generate higgsfield-soul-id "
jq 'del(.profiles.worker.resolve)' "$T/reg-resolve.json" > "$T/reg-old.json"
env T3_AP_REGISTRY="$T/reg-old.json" T3_AP_PLUGIN_PROFILES="$T/pp-resolve.json" bash "$GEN" --resolve --profile worker >"$T/old.out" 2>"$T/old.err"; expect_eq "a registry from before the resolve key is refused" "$?" 2
expect_ok "a registry from before the resolve key: the refusal names the profile and the key" grep -q 'worker.*resolve' "$T/old.err"
expect_eq "a registry from before the resolve key: no partial skill list" "$(cat "$T/old.out")" ""
expect_eq "shipped hand entries carry an explicit resolve" "$(jq -rc '[.profiles | to_entries[] | select(.value.generated != true) | "\(.key)=\(.value.resolve)"] | sort' "$REAL_REGISTRY")" '["chief=role","creative=addon","design=addon","worker=role"]'

jq '.profiles.zeta += {skillAllow:["html"],allowPluginSkills:["d@mp"],generated:true}' "$T/reg-resolve.json" > "$T/reg-allow.json"
fresh
expect_eq "allowPluginSkills: the named plugin's skills pass the skillAllow filter" "$(res "$T/reg-allow.json" zeta)" "higgsfield-generate higgsfield-soul-id html "

cp "$T/plug/c/.claude-plugin/plugin.json" "$T/c-plugin.keep"
mkskill "$T/plug/c/skills/higgsfield-generate"
printf '{"name":"c","skills":["./skills/html","./skills/design-artifact","./skills/higgsfield-generate"]}\n' > "$T/plug/c/.claude-plugin/plugin.json"
fresh
expect_eq "allowPluginSkills: a same-named skill of another plugin stays out" "$(res "$T/reg-allow.json" zeta)" "higgsfield-generate higgsfield-soul-id html "
expect_eq "allowPluginSkills: the admitted copy is the named plugin's" "$(env T3_AP_REGISTRY="$T/reg-allow.json" T3_AP_PLUGIN_PROFILES="$T/pp-resolve.json" bash "$GEN" --resolve --profile zeta 2>/dev/null | awk -F'\t' '$2 == "higgsfield-generate" { print $1 }')" "$(cd "$T/plug/d" && pwd -P)"
cp "$T/c-plugin.keep" "$T/plug/c/.claude-plugin/plugin.json"; rm -rf "$T/plug/c/skills/higgsfield-generate"

git init -q "$T/clean-co" || exit 1
fresh
(cd "$T/clean-co" && env T3_AP_REGISTRY="$T/reg-allow.json" T3_AP_PLUGIN_PROFILES="$T/pp-resolve.json" bash "$GEN" --apply --profile zeta >/dev/null 2>&1); expect_eq "no untracked profile file: apply of a generated entry exits 0" "$?" 0
expect_eq "no untracked profile file: the checkout stays clean" "$(git -C "$T/clean-co" status --porcelain --untracked-files=all)" ""
expect_eq "no untracked profile file: the home is under T3CODE_HOME" "$(find "$T3CODE_HOME" -name skills.json | wc -l | tr -d ' ')" 1

vrow() {
    local rc
    jq "$2" "$T/reg-allow.json" > "$T/reg-v.json"
    env T3_AP_REGISTRY="$T/reg-v.json" bash "$GEN" --list >/dev/null 2>&1; rc=$?
    expect_eq "validator: $1" "$rc" "$3"
}
vrow "generated, resolve and allowPluginSkills pass" '.' 0
vrow "resolve other exits 2" '.profiles.zeta.resolve = "other"' 2
vrow "a non-boolean generated exits 2" '.profiles.zeta.generated = "yes"' 2
vrow "a string allowPluginSkills exits 2" '.profiles.zeta.allowPluginSkills = "d@mp"' 2
vrow "a generated entry without fromProfiles exits 2" 'del(.profiles.zeta.fromProfiles)' 2
vrow "a generated entry without resolve exits 2" 'del(.profiles.zeta.resolve)' 2
vrow "denied generated entry refused" '.profiles.zeta.fromProfiles = ["signer"]' 2

M="$T/mirror"
mkdir -p "$M/scripts/lanes" "$M/scripts/t3" "$M/scripts/codex" "$M/scripts/verify" "$M/scripts/docs" "$M/.agents/skills"
printf '#!/usr/bin/env bash\nexit 0\n' > "$M/scripts/docs/gen-profiles-catalog.sh"
printf 'TC_VERSION="1"\n' > "$M/scripts/verify/t3code-on-vm.sh"
printf 'w\n' > "$M/wiring"
printf '{"exclude":[]}\n' > "$M/.agents/skills.json"
printf '%s\n' '{"lanes":[{"id":"antigravity-t3","models":[{"id":"m"}]},{"id":"codex-t3","models":[{"id":"m"}]}]}' > "$M/scripts/lanes/lanes.json"
printf '%s\n' '{"base":["a@mp"],"floor":["b@mp"],"profiles":{"design":{"purpose":"d","enable":["d@mp","g@mp"]},"worker-impl":{"purpose":"w","enable":["d@mp"]},"worker-docs":{"purpose":"wd","enable":["d@mp"]}}}' > "$M/scripts/lanes/plugin-profiles.json"
jq -n '
  def hv($lane; $emit): {emit:$emit,version:"1",sweepModel:"m",lane:$lane,wiringFiles:["wiring"],restrictionMap:{}};
  def row($s): {skills:$s,claudeOnly:[],mcp:[]};
  def off: {state:"not-applicable",reason:"r"};
  {harnesses:{antigravity:hv("antigravity-t3"; true), codex:hv("codex-t3"; false)},
   decisions:{design:{antigravity:{state:"hand",via:"design"},codex:off},
              "worker-impl":{antigravity:{state:"hand",via:"worker"},codex:off},
              "worker-docs":{antigravity:{state:"generate",resolve:"role"},codex:off}},
   pluginPortability:{"a@mp":row(["a1","a2"]),"b@mp":row(["b1"]),"d@mp":row(["higgsfield-generate","higgsfield-soul-id"]),"g@mp":row(["g1"])}}' > "$M/scripts/lanes/profile-matrix.json"
printf '%s\n' '{"deniedRoles":["signer"],"profiles":{"design":{"resolve":"addon","fromProfiles":["design"],"excludeSkills":["higgsfield-soul-id"],"localSkills":[{"path":"scripts/t3/agy-skills/skills","include":["gemini-prompting"]}]},"worker":{"resolve":"role","fromProfiles":["worker-impl"],"skillAllow":["a1","b1"],"localSkills":[{"path":"scripts/t3/agy-skills/skills","include":["gemini-prompting"]}]}}}' > "$M/scripts/t3/antigravity-profiles.json"
printf '{"profiles":{}}\n' > "$M/scripts/codex/codex-profiles.json"
node "$HERE/../lanes/profile-matrix.mjs" --write --root "$M" >/dev/null 2>"$T/mirror.err"; expect_eq "generator mirror equals resolver: the fixture matrix writes" "$?" 0
node "$HERE/../lanes/profile-matrix.mjs" --json --root "$M" > "$T/mirror.json" 2>>"$T/mirror.err"
for pair in design:design worker-impl:worker worker-docs:worker-docs; do
    cell="${pair%%:*}" entry="${pair#*:}"
    fresh
    staged="$(env T3_AP_REGISTRY="$M/scripts/t3/antigravity-profiles.json" T3_AP_PLUGIN_PROFILES="$M/scripts/lanes/plugin-profiles.json" bash "$GEN" --resolve --profile "$entry" 2>/dev/null | cut -f2 | LC_ALL=C sort -u | tr '\n' ' ')"
    want="$(jq -r --arg p "$cell" --arg e "$entry" --slurpfile reg "$M/scripts/t3/antigravity-profiles.json" '[(.cells[] | select(.profile == $p and .harness == "antigravity") | .expected.skills[]), ($reg[0].profiles[$e] | (.localSkills[]?.include[]), (.pinnedSkills[]?.include[]))] | unique | .[]' "$T/mirror.json" | LC_ALL=C sort -u | tr '\n' ' ')"
    expect_eq "generator mirror equals resolver: $entry" "$staged" "$want"
done

cat > "$T/lib-stub.sh" <<'STUB'
set -u
die() { echo "stub: $2" >&2; exit "$1"; }
fence_check() { :; }
REPO_ROOT="$1" REGISTRY="$2" PLUGIN_PROFILES="$3" WORK="$4" MODE=apply PS_NAME=stub
INSTALLED_PLUGINS="$HOME/.claude/plugins/installed_plugins.json"
KNOWN_MARKETPLACES="$HOME/.claude/plugins/known_marketplaces.json"
case "$5" in */scripts/t3/lib/profile-skills.sh) . "$5" || exit 9 ;; *) exit 9 ;; esac
CACHE_ROOT="$(ps_cache_root)"
resolve_plugins p "$WORK/pairs"
keep_listed_links "$WORK/pairs" "$WORK/pairs.links"
link_root_skills "$WORK/pairs.links"
: > "$WORK/notes"
resolve_pins p "$WORK/pairs" "$WORK/notes"
resolve_root_pins p "$WORK/pairs" "$WORK/notes"
link_root_skills "$WORK/pairs.links"
resolve_locals p "$WORK/pairs"
for f in die canon fence_check valid_name; do declare -F "$f" >/dev/null && echo "has $f"; done
exit 0
STUB
fresh
mkdir -p "$T/lib-work"
printf '{"profiles":{"p":{"resolve":"role","fromProfiles":["r"]}}}\n' > "$T/reg-lib.json"
printf '{"profiles":{"r":{"enable":["e@mp"]}}}\n' > "$T/pp-lib.json"
out="$(bash "$T/lib-stub.sh" "$T" "$T/reg-lib.json" "$T/pp-lib.json" "$T/lib-work" "$HERE/lib/profile-skills.sh" 2>"$T/lib.err")"; rc=$?
expect_eq "lib contract under set -u: the fixed order runs" "$rc" 0
expect_eq "lib contract under set -u: no unbound variable" "$(grep -c 'unbound variable' "$T/lib.err")" 0
expect_ok "lib contract under set -u: the root skill is linked" test -f "$HIMMEL_AGY_SKILL_CACHE/plugin-roots/e@mp/e/SKILL.md"
expect_eq "lib contract under set -u: the lib defines no caller function" "$(printf '%s' "$out" | tr '\n' ' ')" "has die has fence_check"
# shellcheck disable=SC2016  # the inner bash expands these
expect_eq "the folder above a path with a double slash is the one dirname names" "$(bash -c '. "$1"; for f in /x//y //y /x/y y; do parent_of "$f"; printf "%s " "$PARENT"; done' _ "$HERE/lib/profile-skills.sh")" "/x / /x . "

echo "pass=$PASS fail=$FAIL"
[ "$FAIL" = 0 ]
