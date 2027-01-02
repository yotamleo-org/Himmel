#!/usr/bin/env bash
# Exercise the shared Codex installer with disposable home directories.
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
run "${CLAUDE_PLUGIN_ROOT}"/skills/taste-skill/scripts/gate.mjs
run "$CLAUDE_PLUGIN_ROOT"/skills/taste-skill/scripts/gate.mjs
tool --config=$CLAUDE_SKILL_DIR/config.toml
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
fresh() {
    N=$((N+1))
    export CODEX_HOME="$T/codex-$N" T3CODE_HOME="$T/t3-$N"
    export HIMMEL_CODEX_PROFILE_ROOT="$T/old-$N" HIMMEL_AGY_SKILL_CACHE="$T/cache-$N"
    H="$CODEX_HOME/skills/himmel-roles"
    mkdir -p "$CODEX_HOME/skills"
}
names_in() { find "$1" -mindepth 1 -maxdepth 1 -type d -exec basename {} \; | LC_ALL=C sort | tr '\n' ' '; }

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
out="$(bash "$CP" --check --profile creative 2>&1)"; rc=$?
expect_eq "unfetched inherited pin is not ready" "$rc" 1
expect_ok "the check names the pin and its fetch command" grep -q 'NOT OK codex_creative.*pinned.*antigravity-profiles.sh --apply --profile creative' <<<"$out"
expect_fail "apply needs all registry roles even with --profile" bash "$CP" --apply --profile design
expect_ok "the unfetched pin leaves no shared folder" test ! -e "$H"
expect_ok "the inherited Antigravity pin is fetched outside the Codex home" bash "$AGY" --apply --profile creative

printf 'model = "test"\n# keep this\n[features]\n# keep EOF\nshell_snapshot = true' > "$T/before"
cp "$T/before" "$CODEX_HOME/config.toml"
chmod 640 "$CODEX_HOME/config.toml"
out="$(bash "$CP" --dry-run --profile design 2>&1)"
expect_ok "dry run prints the activation arguments" grep -q '^launchArgs:.*skills.config=' <<<"$out"
expect_ok "dry run leaves the config byte for byte" cmp -s "$T/before" "$CODEX_HOME/config.toml"
expect_ok "dry run leaves the shared folder absent" test ! -e "$H"
expect_ok "shared apply succeeds even when the caller names one role" bash "$CP" --apply --profile design
expect_eq "all roles share one copy of each resolved directory" "$(names_in "$H")" "a1 a2 gemini-frontend-design gpt-prompting higgsfield-faceless-video higgsfield-generate higgsfield-video-explainer taste-skill "
expect_eq "config mode stays" "$(mode_of "$CODEX_HOME/config.toml")" 640
expect_ok "shared config disables the absolute skill path" grep -qxF "path = \"$H/taste-skill/SKILL.md\"" "$CODEX_HOME/config.toml"
expect_ok "root references point into the shared copy" grep -qF "run $H/taste-skill/scripts/gate.mjs then $H/taste-skill/x" "$H/taste-skill/scripts/note.md"
expect_eq "11 both quoted roots point to the shared copy" "$(grep -cFx "run \"$H\"/taste-skill/scripts/gate.mjs" "$H/taste-skill/scripts/note.md")" 2
expect_ok "plugin source retains its root references" grep -qF 'CLAUDE_PLUGIN_ROOT' "$T/plug/c/skills/taste-skill/scripts/note.md"
space_home="$T/Application Support/Codex"
expect_ok "install under a path with spaces" env CODEX_HOME="$space_home" bash "$CP" --apply
space_root="$space_home/skills/himmel-roles"
expect_ok "unquoted command roots stay one shell word" grep -Fxq "run \"$space_root\"/taste-skill/scripts/gate.mjs then \"$space_root/taste-skill\"/x" "$space_root/taste-skill/scripts/note.md"
expect_eq "quoted command roots are quoted once" "$(grep -cFx "run \"$space_root\"/taste-skill/scripts/gate.mjs" "$space_root/taste-skill/scripts/note.md")" 2
amp_home="$T/R&D"
expect_ok "install under a path with ampersand" env CODEX_HOME="$amp_home" bash "$CP" --apply
amp_root="$amp_home/skills/himmel-roles"
expect_ok "shell metacharacters stay quoted" grep -Fxq "tool --config=\"$amp_root/taste-skill\"/config.toml" "$amp_root/taste-skill/scripts/note.md"
expect_ok "option value stays one shell word" grep -Fxq "tool --config=\"$space_root/taste-skill\"/config.toml" "$space_root/taste-skill/scripts/note.md"
expect_eq "exact check status for a current role" "$(bash "$CP" --check --profile design)" 'OK codex_design'
out="$(HIMMEL_AGY_SKILL_CACHE="$T/missing-cache" bash "$CP" --check --profile design 2>&1)"; rc=$?
expect_eq "7 design checks without the creative pin" "$rc:$out" '0:OK codex_design'
out="$(HIMMEL_AGY_SKILL_CACHE="$T/missing-cache" bash "$CP" --smoke --profile design 2>&1)"; rc=$?
expect_eq "a selected smoke reaches the entry check without another role pin" "$rc:$out" '1:NOT OK codex_design; installed; no enabled T3 entry with the expected launchArgs'
printf 'edited\n' >> "$H/a1/SKILL.md"
out="$(HIMMEL_AGY_SKILL_CACHE="$T/missing-cache" bash "$CP" --check --profile design 2>&1)"; rc=$?
expect_eq "7 design detects its own stale skill" "$rc" 1
expect_ok "7 design names its own drift" grep -q 'NOT OK codex_design.*differs' <<<"$out"
cp "$T/plug/a/skills/a1/SKILL.md" "$H/a1/SKILL.md"
ln -s "$H/a1/SKILL.md" "$H/a1/link"
expect_fail "7 design refuses a link in its installed skill" bash "$CP" --check --profile design
rm "$H/a1/link"
mkskill "$H/stray"
out="$(HIMMEL_AGY_SKILL_CACHE="$T/missing-cache" bash "$CP" --check --profile design 2>&1)"; rc=$?
expect_eq "7 design refuses a shared skill the config block does not switch off" "$rc:$out" '1:NOT OK codex_design; installed; shared skill folder or config block differs'
rm "$H/stray/SKILL.md"; rmdir "$H/stray"
expect_eq "7 design is right again without it" "$(bash "$CP" --check --profile design)" 'OK codex_design'
expect_eq "instance only carries launchArgs" "$(bash "$CP" --instance design | jq -c 'keys')" '["launchArgs"]'
want="-c 'skills.config=[{path=\"$H/a1/SKILL.md\",enabled=true},{path=\"$H/a2/SKILL.md\",enabled=true},{path=\"$H/gpt-prompting/SKILL.md\",enabled=true},{path=\"$H/higgsfield-video-explainer/SKILL.md\",enabled=true},{path=\"$H/taste-skill/SKILL.md\",enabled=true}]' -c 'mcp_servers.context7.url=\"https://mcp.context7.com/mcp\"' -c 'mcp_servers.shadcn.command=\"npx\"' -c 'mcp_servers.shadcn.args=[\"-y\",\"shadcn@4.21.0\",\"mcp\"]'"
expect_eq "T3 gets the role's own skills and the MCP arguments" "$(bash "$CP" --instance design | jq -r .launchArgs)" "$want"
mkdir "$T/unused"
out="$(cd "$T" && CODEX_HOME="./unused/../${CODEX_HOME##*/}/./" bash "$CP" --instance design | jq -r .launchArgs)"
expect_eq "10 instance uses the clean absolute home" "$out" "$want"
cp "$CODEX_HOME/config.toml" "$T/applied"
mkdir "$H/a1/.in_use"
expect_ok "a second apply is a no-op, including for a skill with .in_use" grep -q '^UNCHANGED ' <(bash "$CP" --apply)
expect_ok "apply twice keeps all config bytes" cmp -s "$T/applied" "$CODEX_HOME/config.toml"
expect_eq "one backup was made" "$(find "$CODEX_HOME" -maxdepth 1 -name 'config.toml.bak.*' | wc -l | tr -d ' ')" 1
expect_ok "the backup has the original contents" cmp -s "$T/before" "$CODEX_HOME"/config.toml.bak.*
expect_eq "the backup has the original mode" "$(mode_of "$CODEX_HOME"/config.toml.bak.*)" 640
printf 'edited\n' >> "$H/a1/SKILL.md"
expect_fail "an edited generated skill fails check" bash "$CP" --check --profile design
expect_ok "apply repairs the edited skill" bash "$CP" --apply
mkdir -p "$H/stale"
out="$(bash "$CP" --apply 2>&1)"; rc=$?
expect_eq "apply prunes stale generated directories ($out)" "$rc" 0
expect_ok "the stale directory is gone" test ! -e "$H/stale"
mkdir -p "$HIMMEL_CODEX_PROFILE_ROOT/design"
expect_ok "check names the old home" grep -q 'old profile home' <(bash "$CP" --check --profile design 2>&1)
expect_ok "remove succeeds" bash "$CP" --remove
expect_ok "remove restores all original bytes, including missing EOF newline" cmp -s "$T/before" "$CODEX_HOME/config.toml"
expect_ok "remove takes out the generated folder" test ! -e "$H"
expect_ok "the old home is still there" test -d "$HIMMEL_CODEX_PROFILE_ROOT/design"
expect_fail "remove only takes the whole shared install" bash "$CP" --remove --profile design

export T3_CP_AGY_PROFILES="$T/resolve.sh"
cat > "$T/resolve.sh" <<'STUB'
if [ "${MUTATE_CONFIG:-}" = yes ]; then printf '# an external write\n' >> "$CODEX_HOME/config.toml"; fi
printf '%s\t%s\n' "${0%/*}/simple" "$3"
STUB
mkdir -p "$T/simple"
mkskill "$T/simple/alpha"; mkskill "$T/simple/beta"
printf '%s\n' '{"profiles":{"alpha":{"fromAgy":"alpha"},"beta":{"fromAgy":"beta","sandbox":"read-only"}}}' > "$T/simple.json"
export T3_CP_REGISTRY="$T/simple.json"

for last in 'model = "test"' '# keep EOF'; do
    fresh
    printf '%s' "$last" > "$CODEX_HOME/config.toml"
    expect_ok "1 apply with final line $last" bash "$CP" --apply
    printf '[mcp_servers.foo]\ncommand = "npx"\n' >> "$CODEX_HOME/config.toml"
    expect_ok "1 remove with final line $last" bash "$CP" --remove
    printf '%s\n[mcp_servers.foo]\ncommand = "npx"\n' "$last" > "$T/joined"
    expect_ok "1 remove keeps the table after $last" cmp -s "$T/joined" "$CODEX_HOME/config.toml"
    expect_ok "1 the joined table parses after $last" python3 -I -c '
import sys
try:
    import tomllib
except ModuleNotFoundError:
    import tomli as tomllib
with open(sys.argv[1], "rb") as f:
    assert tomllib.load(f)["mcp_servers"]["foo"]["command"] == "npx"
' "$CODEX_HOME/config.toml"
done

fresh
expect_ok "1 apply when the config originally does not exist" bash "$CP" --apply
{
    printf 'model = "test"'
    cat "$CODEX_HOME/config.toml"
    printf '[mcp_servers.foo]\ncommand = "npx"\n'
} > "$T/edited-config"
cp "$T/edited-config" "$CODEX_HOME/config.toml"
expect_ok "1 remove with edits around the block of an originally missing config" bash "$CP" --remove
printf 'model = "test"\n[mcp_servers.foo]\ncommand = "npx"\n' > "$T/joined"
expect_ok "1 originally missing config keeps the separator between edits" cmp -s "$T/joined" "$CODEX_HOME/config.toml"

fresh
printf 'model = "test"\n' > "$CODEX_HOME/config.toml"
expect_ok "1 apply before an invalid external edit" bash "$CP" --apply
printf '[broken\n' >> "$CODEX_HOME/config.toml"
cp "$CODEX_HOME/config.toml" "$T/invalid"
out="$(bash "$CP" --remove 2>&1)"; rc=$?
expect_eq "1 invalid joined TOML refuses remove" "$rc" 2
expect_ok "1 invalid joined TOML leaves the config untouched" cmp -s "$T/invalid" "$CODEX_HOME/config.toml"
expect_ok "1 invalid joined TOML leaves skills installed" test -f "$H/alpha/SKILL.md"

fresh
mkdir -p "$H"
printf 'mine\n' > "$H/local"
for action in --remove --check --apply; do
    out="$(bash "$CP" "$action" 2>&1)"; rc=$?
    expect_eq "2 $action refuses the foreign folder" "$rc" 2
    expect_ok "2 $action names the folder" grep -qF "$H" <<<"$out"
    expect_ok "2 $action tells the operator to move it away" grep -qi 'move it away' <<<"$out"
    expect_eq "2 $action keeps the foreign file" "$(cat "$H/local")" mine
    expect_ok "2 $action does not create config" test ! -e "$CODEX_HOME/config.toml"
done

fresh
cp -R "$T/simple/." "$H"
out="$(bash "$CP" --apply 2>&1)"; rc=$?
expect_eq "2 apply adopts byte-identical skills" "$rc:$out" "0:UNCHANGED $H"
expect_ok "2 adopting the same skills adds the block" grep -qF 'BEGIN HIMMEL CODEX ROLE SKILLS' "$CODEX_HOME/config.toml"

fresh
expect_ok "3 fixture is installed before backup pruning fails" bash "$CP" --apply
mkdir -p "$T/fault-bin"
REAL_PYTHON="$(command -v python3)"
export REAL_PYTHON
cat > "$T/fault-bin/python3" <<'STUB'
#!/usr/bin/env bash
[ "$2" != -c ] || exec "$REAL_PYTHON" "$@"
exec "$REAL_PYTHON" -I -c '
import errno, os, pathlib, runpy, sys
script, action = sys.argv[1:3]
sys.argv = sys.argv[1:]
unlink, rename, replace, link = os.unlink, os.rename, os.replace, os.link
fault = os.environ.get("TEST_FAULT")
def test_unlink(path, *args, **kwargs):
    if "config.toml.bak.2000" in os.fspath(path) and fault == "prune":
        if "20000101T" in os.fspath(path):
            unlink(path, *args, **kwargs)
            return unlink(path, *args, **kwargs)
        raise PermissionError(errno.EACCES, "fixture denies pruning", path)
    if pathlib.Path(path).name == "config.toml" and fault == "edit":
        pathlib.Path(path).write_text("# last moment edit\n")
    unlink(path, *args, **kwargs)
    if pathlib.Path(path).name == "config.toml" and fault == "foreign":
        pathlib.Path(path).write_text("# a foreign write\n")
def test_replace(src, dst, *args, **kwargs):
    if pathlib.Path(dst).name == "config.toml" and fault == "edit":
        pathlib.Path(dst).write_text("# last moment edit\n")
    replace(src, dst, *args, **kwargs)
    if pathlib.Path(src).name == "config.toml" and fault == "foreign":
        pathlib.Path(src).write_text("# a foreign write\n")
def test_link(src, dst, *args, **kwargs):
    target = pathlib.Path(dst)
    if target.suffix == ".restore":
        if fault == "edit-again":
            target.with_name("config.toml").write_text("# second edit\n")
    elif "config.toml.bak.pending-" in target.name:
        live = target.with_name("config.toml")
        live.write_text(("# keep block\n" + live.read_text()) if fault == "keep-block" else "# last moment edit\n")
    link(src, dst, *args, **kwargs)
def test_rename(src, dst, *args, **kwargs):
    if os.path.basename(src) == "new" and fault == "refresh":
        pathlib.Path(os.environ["CODEX_HOME"], "config.toml").write_text("# concurrent save\n")
        return rename(src, dst, *args, **kwargs)
    if os.path.basename(src) == "new":
        raise OSError(errno.EIO, "fixture denies publication", dst)
    return rename(src, dst, *args, **kwargs)
if action == "remove" and fault in ("prune", "foreign"):
    os.unlink = test_unlink
    os.replace = test_replace
if action in ("apply", "remove") and fault in ("edit", "edit-again", "keep-block"):
    os.unlink = test_unlink
    os.link = test_link
    os.replace = test_replace
if action == "apply" and fault in ("rename", "refresh"):
    os.rename = test_rename
runpy.run_path(script, run_name="__main__")
' "${@:2}"
STUB
chmod +x "$T/fault-bin/python3"
for i in 1 2 3 4 5 6; do
    cp "$CODEX_HOME/config.toml" "$CODEX_HOME/config.toml.bak.2000010${i}T000000.000000Z"
done
out="$(TEST_FAULT=prune PATH="$T/fault-bin:$PATH" bash "$CP" --remove 2>&1)"; rc=$?
expect_eq "3 prune failure after remove is non-fatal" "$rc" 0
expect_ok "3 prune failure is a warning" grep -qi 'warning.*fixture denies pruning' <<<"$out"
expect_fail "3 an already missing backup produces no warning" grep -q 'warning.*20000101T' <<<"$out"
expect_ok "3 failed pruning never restores the old skills" test ! -e "$H"

fresh
expect_ok "3 fixture is installed before a post-publication write" bash "$CP" --apply
out="$(TEST_FAULT=foreign PATH="$T/fault-bin:$PATH" bash "$CP" --remove 2>&1)"; rc=$?
expect_eq "3 a foreign write after publication is reported" "$rc" 2
expect_ok "3 the post-publication diagnostic is shown" grep -qF 'changed while publishing' <<<"$out"
expect_eq "3 the foreign write stays" "$(cat "$CODEX_HOME/config.toml")" '# a foreign write'
expect_ok "3 a foreign write after publication never restores the old skills" test ! -e "$H"

for op in apply remove; do
    fresh
    if [ "$op" = remove ]; then
        expect_ok "install before testing a concurrent removal" bash "$CP" --apply
    else
        printf '# original\n' > "$CODEX_HOME/config.toml"
    fi
    out="$(TEST_FAULT=edit PATH="$T/fault-bin:$PATH" bash "$CP" "--$op" 2>&1)"; rc=$?
    expect_eq "$op detects the last moment write" "$rc" 2
    expect_ok "$op identifies the preserved file" grep -Fq 'config.toml.bak.' <<<"$out"
    expect_eq "$op saves the actual displaced file" "$(cat "$CODEX_HOME"/config.toml.bak.*)" '# last moment edit'
    expect_eq "$op restores the live edit" "$(cat "$CODEX_HOME/config.toml")" '# last moment edit'
done

fresh
printf '# original\n' > "$CODEX_HOME/config.toml"
out="$(TEST_FAULT=edit-again PATH="$T/fault-bin:$PATH" bash "$CP" --apply 2>&1)"; rc=$?
expect_eq "a second concurrent edit stops recovery" "$rc" 2
expect_eq "recovery leaves the newer edit live" "$(cat "$CODEX_HOME/config.toml")" '# second edit'
expect_eq "the first edit survives in its backup" "$(cat "$CODEX_HOME"/config.toml.bak.*)" '# last moment edit'

fresh
expect_ok "install before testing a retained block" bash "$CP" --apply
out="$(TEST_FAULT=keep-block PATH="$T/fault-bin:$PATH" bash "$CP" --remove 2>&1)"; rc=$?
expect_eq "the interrupted remove reports the conflict" "$rc" 2
expect_ok "restored config and installed skills still agree" bash "$CP" --check
expect_ok "restored config retains the edit" grep -q '^# keep block' "$CODEX_HOME/config.toml"

fresh
expect_ok "install before testing skill-only refresh" bash "$CP" --apply
printf 'stale\n' >> "$H/alpha/SKILL.md"
out="$(TEST_FAULT=refresh PATH="$T/fault-bin:$PATH" bash "$CP" --apply 2>&1)"; rc=$?
expect_eq "skill-only refresh detects a simultaneous config save" "$rc" 2
expect_eq "skill-only refresh leaves the edit intact" "$(cat "$CODEX_HOME/config.toml")" '# concurrent save'

fresh
expect_ok "4 fixture is installed before a failed rename" bash "$CP" --apply
printf 'existing\n' >> "$H/alpha/SKILL.md"
out="$(TEST_FAULT=rename PATH="$T/fault-bin:$PATH" bash "$CP" --apply 2>&1)"; rc=$?
expect_eq "4 apply fails when the new folder rename fails" "$rc" 2
expect_ok "4 the previous skill is restored" grep -qx 'existing' "$H/alpha/SKILL.md"

fresh
expect_ok "apply creates an absent config file" bash "$CP" --apply
expect_eq "a new config is mode 600" "$(mode_of "$CODEX_HOME/config.toml")" 600
expect_eq "read-only follows the skill switch" "$(bash "$CP" --instance beta | jq -r .launchArgs)" "-c 'skills.config=[{path=\"$H/beta/SKILL.md\",enabled=true}]' -c 'sandbox_mode=\"read-only\"'"
expect_fail "an unknown role is refused" bash "$CP" --instance missing
cp "$CODEX_HOME/config.toml" "$T/valid"
awk '/^enabled = false/ && !seen++ {print "[foreign]"; print "keep = true"} {print}' "$T/valid" > "$CODEX_HOME/config.toml"
cp "$CODEX_HOME/config.toml" "$T/foreign"
for action in --apply --remove; do
    out="$(bash "$CP" "$action" 2>&1)"; rc=$?
    expect_eq "$action refuses a foreign table inside the block" "$rc" 2
    expect_ok "$action identifies the unexpected lines and gives repair instructions" grep -q 'unexpected lines .*Move foreign lines outside the block' <<<"$out"
    expect_ok "$action preserves every byte of the changed file" cmp -s "$T/foreign" "$CODEX_HOME/config.toml"
    expect_ok "$action leaves the installed skills alone" cmp -s "$T/simple/alpha/SKILL.md" "$H/alpha/SKILL.md"
done
for action in --check --dry-run --smoke; do
    bash "$CP" "$action" --profile alpha > "$T/status.out" 2> "$T/status.err"; rc=$?
    expect_eq "5 $action passes on the damaged block exit code" "$rc" 2
    expect_ok "5 $action reports the damaged block on stderr" grep -qF 'managed block changed' "$T/status.err"
done
python3 -I -c '
import hashlib, sys
body = b"skills = 3"
mark = hashlib.sha256(body).hexdigest().encode()
with open(sys.argv[1], "wb") as f:
    f.write(b"\n# BEGIN HIMMEL CODEX ROLE SKILLS missing " + mark + b"\n" + body + b" # END HIMMEL CODEX ROLE SKILLS\n")
' "$CODEX_HOME/config.toml"
bash "$CP" --check --profile alpha > "$T/status.out" 2> "$T/status.err"; rc=$?
expect_eq "5 a crash of the config program is no OK" "$rc:$(cat "$T/status.out")" 2:
expect_ok "5 a crash of the config program is named" grep -qF 'failed without a reason' "$T/status.err"
mkdir -p "$T/else/deep"; ln -s "$T/else/deep" "$T/linked"
expect_ok "10 a home behind a linked folder is the one the system opens" grep -qF "$T/else/moved/skills/himmel-roles/alpha/SKILL.md" <(CODEX_HOME="$T/linked/../moved" bash "$CP" --instance alpha)
ln -s "$T/deleted" "$T/dangling"
for path in dangling/../moved dangling/home absent/../moved; do
    CODEX_HOME="$T/$path" bash "$CP" --instance alpha > "$T/status.out" 2> "$T/status.err"; rc=$?
    expect_eq "10 $path is refused like the system refuses it" "$rc:$(cat "$T/status.out")" 2:
done
expect_ok "10 a home whose parent folder does not exist yet is taken" grep -qF "$T/not/yet/home/skills/himmel-roles/alpha/SKILL.md" <(CODEX_HOME="$T/not/yet/home" bash "$CP" --instance alpha)
cp "$T/valid" "$CODEX_HOME/config.toml"
expect_ok "remove deletes a config that was originally absent" bash "$CP" --remove
expect_ok "original absence is restored" test ! -e "$CODEX_HOME/config.toml"

fresh
printf '# first\n' > "$CODEX_HOME/config.toml"
out="$(MUTATE_CONFIG=yes bash "$CP" --apply 2>&1)"; rc=$?
expect_eq "an external edit after the snapshot is refused" "$rc" 2
expect_ok "the concurrent write is named" grep -q 'changed while preparing role skills' <<<"$out"
expect_eq "only the external edits reached config" "$(cat "$CODEX_HOME/config.toml")" "$(printf '# first\n# an external write\n# an external write')"
expect_ok "no skills after the concurrent write" test ! -e "$H"
expect_fail "no backup after the concurrent write" compgen -G "$CODEX_HOME/config.toml.bak.*"

fresh
for bad in 'skills = { config = [] }' 'skills = []' 'skills.config = []'; do
    printf '%s\n' "$bad" > "$CODEX_HOME/config.toml"
    cp "$CODEX_HOME/config.toml" "$T/inline"
    expect_fail "incompatible config is refused ($bad)" bash "$CP" --apply
    expect_ok "incompatible config stays byte for byte" cmp -s "$T/inline" "$CODEX_HOME/config.toml"
    expect_ok "no skills after the incompatible config" test ! -e "$H"
done
rm "$CODEX_HOME/config.toml"
ln -s "$T/inline" "$CODEX_HOME/config.toml"
expect_fail "a symlinked config is refused" bash "$CP" --apply
for action in --check --smoke; do
    bash "$CP" "$action" --profile alpha > "$T/status.out" 2> "$T/status.err"; rc=$?
    expect_eq "5 $action keeps unreadable snapshots at rc 1" "$rc" 1
    expect_ok "5 $action reports the unreadable snapshot on stdout" grep -qxF 'NOT OK codex_alpha; config.toml cannot be read' "$T/status.out"
done
expect_eq "the config link stays" "$(readlink "$CODEX_HOME/config.toml")" "$T/inline"
expect_eq "the config link target stays" "$(cat "$T/inline")" 'skills.config = []'
expect_ok "no skills after the symlink" test ! -e "$H"
mkdir -p "$H"
out="$(bash "$CP" --check --profile alpha 2>/dev/null)"; rc=$?
expect_eq "unreadable config on an installed role signals failed refresh" "$rc:$out" '1:NOT OK codex_alpha; installed; config.toml cannot be read'

fresh
mkskill "$CODEX_HOME/skills/user/custom"
sed -i.bak 's/name: custom/name: alpha/' "$CODEX_HOME/skills/user/custom/SKILL.md"
cp "$CODEX_HOME/skills/user/custom/SKILL.md" "$T/user-skill"
expect_ok "a user's skill with the same name is accepted" bash "$CP" --apply
expect_ok "the user's skill stays untouched" cmp -s "$T/user-skill" "$CODEX_HOME/skills/user/custom/SKILL.md"
expect_ok "remove before testing an existing config entry" bash "$CP" --remove
printf '[[skills.config]]\npath = "%s/alpha/SKILL.md"\nenabled = true\n' "$H" > "$CODEX_HOME/config.toml"
cp "$CODEX_HOME/config.toml" "$T/path-conflict"
expect_fail "a user entry for an owned path is refused" bash "$CP" --apply
expect_ok "path conflict leaves the config unchanged" cmp -s "$T/path-conflict" "$CODEX_HOME/config.toml"
expect_ok "path conflict publishes no skills" test ! -e "$H"
rm "$CODEX_HOME/config.toml"
out="$(python3 -I -c 'import runpy, sys; sys.modules.update(tomllib=None, tomli=None); sys.argv = sys.argv[1:]; runpy.run_path(sys.argv[0], run_name="__main__")' "$HERE/profile-config.py" check-home "$CODEX_HOME" "$HIMMEL_CODEX_PROFILE_ROOT" "$T3CODE_HOME" 2>&1)"; rc=$?
expect_eq "missing TOML reader exits 2" "$rc" 2
expect_eq "missing TOML reader has one actionable line" "$out" "codex-profiles: Python 3.11+ or the tomli module is required"
expect_ok "missing TOML reader writes nothing" test ! -e "$H" -a ! -e "$CODEX_HOME/config.toml"
expect_ok "apply works with a TOML reader" bash "$CP" --apply
jq 'del(.profiles.beta)' "$T/simple.json" > "$T/only-alpha.json"
expect_ok "removing a role prunes its skill after publishing the config" env T3_CP_REGISTRY="$T/only-alpha.json" bash "$CP" --apply
expect_ok "the removed role no longer has a copy or a config entry" test ! -e "$H/beta"
expect_fail "stale disable entries are removed" grep -qF "$H/beta/SKILL.md" "$CODEX_HOME/config.toml"

fresh
mkdir -p "$T/other"
mkskill "$T/other/alpha"
printf 'different body\n' >> "$T/other/alpha/SKILL.md"
cat > "$T/resolve-collision.sh" <<'STUB'
root="${0%/*}/simple"
[ "$3" != beta ] || root="${0%/*}/other"
printf '%s\talpha\n' "$root"
STUB
out="$(T3_CP_AGY_PROFILES="$T/resolve-collision.sh" bash "$CP" --apply 2>&1)"; rc=$?
expect_eq "different content under the same folder is refused" "$rc" 2
expect_ok "the folder conflict names both roles" grep -qF "skill 'alpha' conflicts between profiles 'alpha' and 'beta'" <<<"$out"
expect_ok "the folder conflict writes nothing" test ! -e "$H" -a ! -e "$CODEX_HOME/config.toml"
cp "$T/simple/alpha/SKILL.md" "$T/other/alpha/SKILL.md"
expect_ok "two roles can share identical content in the same folder" env T3_CP_AGY_PROFILES="$T/resolve-collision.sh" bash "$CP" --apply
expect_eq "identical skill folders are copied once" "$(names_in "$H")" "alpha "
mkdir "$T/other/alpha/.in_use"
expect_ok "empty runtime directory does not conflict" env T3_CP_AGY_PROFILES="$T/resolve-collision.sh" bash "$CP" --apply

fresh
chmod 500 "$CODEX_HOME/skills"
if [ ! -w "$CODEX_HOME/skills" ]; then
    expect_fail "skill publication can fail after config commits" bash "$CP" --apply
    expect_ok "failed publication leaves the roles switched off" grep -q '^enabled = false$' "$CODEX_HOME/config.toml"
    expect_ok "failed publication exposes no staged directory under skills" test -z "$(ls -A "$CODEX_HOME/skills")"
    expect_ok "a committed block without skills is recognized as installed" grep -q '^NOT OK codex_alpha; installed;' <(bash "$CP" --check --profile alpha)
fi
chmod 700 "$CODEX_HOME/skills"
expect_ok "retry finishes publishing the disabled skills" bash "$CP" --apply

mkdir -p "$T/bin" "$T3CODE_HOME/userdata"
cat > "$T/bin/codex" <<'STUB'
#!/usr/bin/env bash
[ "$1 $2" = "debug prompt-input" ] || exit 2
if [ "${STUB_REAL:-}" = yes ]; then
    [ "$PWD" = "$STUB_REPO" ] && [ -L "$CODEX_HOME/skills" ] &&
        [ -L "$CODEX_HOME/config.toml" ] && [ -L "$CODEX_HOME/plugins" ] &&
        [ "$(find "$CODEX_HOME" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')" = 3 ] || exit 9
fi
args="$*"
[ -z "${STUB_BUDGET:-}" ] || echo 'Host skills omitted: skills context budget exceeded' >&2
{
    printf -- '- `r0` = `%s/skills`\n' "$CODEX_HOME"
    printf -- '- alpha: user copy (file: r0/user/alpha/SKILL.md)\n'
    if [ "${STUB_PLUGIN:-}" = yes ]; then
        for skill in "$CODEX_HOME"/plugins/cache/himmel/himmel-ops/fixture/skills/*/SKILL.md; do
            [ -f "$skill" ] || continue
            printf -- '- plugin: description (file: %s)\n' "$skill"
        done
    fi
    for folder in "$CODEX_HOME"/skills/himmel-roles/*/; do
        n="$(basename "$folder")"
        case "$args" in
            *"/himmel-roles/$n/SKILL.md\""*) [ "${STUB_HIDE:-}" = "$n" ] || printf -- '- %s: description (file: r0/himmel-roles/%s/SKILL.md)\n' "$n" "$n" ;;
        esac
    done
} | jq -Rs '[{role:"developer",content:[{type:"input_text",text:.}]}]'
STUB
chmod +x "$T/bin/codex"
cfg="$(bash "$CP" --instance alpha)"
jq -n --argjson c "$cfg" '{providerInstances:{codex_alpha:{driver:"codex",enabled:true,config:$c}}}' > "$T3CODE_HOME/userdata/settings.json"
out="$(PATH="$T/bin:$PATH" bash "$CP" --smoke --profile alpha 2>&1)"; rc=$?
expect_eq "smoke renders plain and role prompts and checks the T3 entry ($out)" "$rc" 0
expect_ok "smoke checks the hook adapter" grep -q '^PASS auth:' <<<"$out"
jq -n --argjson c "$cfg" '{providerInstances:{codex_alpha:{driver:"codex",config:($c | .launchArgs += " --sandbox read-only --ask-for-approval on-request")}}}' > "$T3CODE_HOME/userdata/settings.json"
expect_ok "smoke accepts the managed arguments with operator policy" env PATH="$T/bin:$PATH" bash "$CP" --smoke --profile alpha
expect_ok "smoke preserves the installed skill folder" test -f "$H/alpha/SKILL.md"
expect_fail "smoke refuses a missing prompt skill" env STUB_HIDE=alpha PATH="$T/bin:$PATH" bash "$CP" --smoke --profile alpha
out="$(STUB_BUDGET=1 PATH="$T/bin:$PATH" bash "$CP" --smoke --profile alpha 2>&1)"; rc=$?
expect_eq "8 smoke refuses a skill budget omission" "$rc" 1
expect_ok "8 smoke names the budget omission" grep -qF 'skill budget omission' <<<"$out"
printf '\n[plugins."himmel-ops@himmel"]\nenabled = true\n' >> "$CODEX_HOME/config.toml"
out="$(PATH="$T/bin:$PATH" bash "$CP" --smoke --profile alpha 2>&1)"; rc=$?
expect_eq "8 smoke refuses missing himmel-ops skills" "$rc" 1
expect_ok "8 smoke names missing himmel-ops skills" grep -qF 'himmel-ops skills are not listed' <<<"$out"
cache="$CODEX_HOME/plugins/cache/himmel/himmel-ops/fixture/skills"
mkdir -p "$cache"
for skill in "$REPO"/marketplace/plugins/himmel-ops/skills/*/SKILL.md; do
    mkskill "$cache/$(basename "$(dirname "$skill")")"
done
for name in auth.json .credentials.json state_5.sqlite history.jsonl; do echo fixture > "$CODEX_HOME/$name"; done
expect_ok "8 smoke sees installed plugin paths from the repository and links no sign-in or state file" env STUB_REAL=yes STUB_REPO="$REPO" STUB_PLUGIN=yes PATH="$T/bin:$PATH" bash "$CP" --smoke --profile alpha
sed -i.bak '/^enabled = true$/d' "$CODEX_HOME/config.toml"
jq -n --argjson c "$cfg" '{providerInstances:{codex_alpha:{driver:"codex",enabled:true,config:($c + {homePath:null,shadowHomePath:""})}}}' > "$T3CODE_HOME/userdata/settings.json"
expect_ok "9 empty and null homes are shared entries" env PATH="$T/bin:$PATH" bash "$CP" --smoke --profile alpha
for field in homePath shadowHomePath; do
    jq -n --argjson c "$cfg" --arg field "$field" '{providerInstances:{codex_alpha:{driver:"codex",config:($c + {($field):"/own/codex"})}}}' > "$T3CODE_HOME/userdata/settings.json"
    expect_fail "9 a non-empty $field identifies a legacy entry" env PATH="$T/bin:$PATH" bash "$CP" --smoke --profile alpha
done
jq -n --argjson c "$cfg" '{providerInstances:{codex_alpha:{driver:"codex",config:($c + {enabled:false})}}}' > "$T3CODE_HOME/userdata/settings.json"
expect_fail "9 an entry disabled in config is off" env PATH="$T/bin:$PATH" bash "$CP" --smoke --profile alpha
jq -n --argjson c "$cfg" '{providerInstances:{codex_alpha:{driver:"codex",config:$c}}}' > "$T3CODE_HOME/userdata/settings.json"
REAL_JQ="$(command -v jq)"
export REAL_JQ
cat > "$T/bin/jq" <<'STUB'
#!/usr/bin/env bash
case "$*" in *'map($root + "/" + . + "/SKILL.md")'*)
    echo 'fixture cannot list owners' >&2
    exit 7 ;;
esac
exec "$REAL_JQ" "$@"
STUB
chmod +x "$T/bin/jq"
out="$(PATH="$T/bin:$PATH" bash "$CP" --smoke --profile alpha 2>&1)"; rc=$?
expect_eq "12 owner-list failure stops smoke" "$rc" 2
expect_ok "12 owner-list failure is reported" grep -qF 'fixture cannot list owners' <<<"$out"
expect_fail "12 owner-list failure prints no PASS" grep -q '^PASS' <<<"$out"
rm "$T3CODE_HOME/userdata/settings.json" "$T/bin/jq"
out="$(PATH="$T/bin:$PATH" bash "$CP" --smoke --profile alpha 2>&1)"; rc=$?
expect_eq "smoke requires the matching T3 entry" "$rc:$out" '1:NOT OK codex_alpha; installed; no enabled T3 entry with the expected launchArgs'

fresh
ln -s "$T/simple/beta/SKILL.md" "$T/simple/alpha/link"
bash "$CP" --apply > "$T/unsafe.out" 2> "$T/unsafe.err"; rc=$?
expect_eq "a source skill with a symlink is refused" "$rc" 3
expect_ok "the refusal names the source symlink" grep -q 'holds a symlink' "$T/unsafe.err"
expect_ok "source symlink refusal writes nothing" test ! -e "$H" -a ! -e "$CODEX_HOME/config.toml"
rm "$T/simple/alpha/link"
printf 'printf "%%s\\talpha\\n" "%s"\n' "$T3CODE_HOME/userdata/providers/codex/old/shadow/skills" > "$T/bad-resolver.sh"
mkdir -p "$T3CODE_HOME/userdata/providers/codex/old/shadow/skills"
mkskill "$T3CODE_HOME/userdata/providers/codex/old/shadow/skills/alpha"
T3_CP_AGY_PROFILES="$T/bad-resolver.sh" bash "$CP" --apply > "$T/unsafe.out" 2> "$T/unsafe.err"; rc=$?
expect_eq "Codex state is fenced from skill sources" "$rc" 3
expect_ok "the state fence is named" grep -q '^codex-profiles: REFUSED' "$T/unsafe.err"

FR="$T/repo"
mkdir -p "$FR/scripts/codex" "$FR/scripts/t3/lib" "$FR/scripts/lanes"
cp "$CP" "$HERE/profile-config.py" "$FR/scripts/codex/"
cp -R "$HERE/profile-skills" "$FR/scripts/codex/"
cp -R "$REPO/scripts/lib" "$FR/scripts/lib"
cp "$REPO/scripts/chokepoints.json" "$FR/scripts/"
cp "$REPO/scripts/t3/antigravity-profiles.json" "$FR/scripts/t3/"
cp "$REPO/scripts/t3/lib/profile-skills.sh" "$FR/scripts/t3/lib/"
printf '%s\n' '{"base":["a@mp"],"floor":[],"profiles":{"auditor":{"enable":["c@mp"]}}}' > "$FR/scripts/lanes/plugin-profiles.json"
jq -n --arg repo "file://$T/pinsrc" --arg commit "$PIN" '{profiles:{auditor:{
    fromProfiles:["auditor"],resolve:"role",skillAllow:["a1"],allowPluginSkills:["c@mp"],sandbox:"read-only",
    pinnedSkills:[{repo:$repo,commit:$commit,path:"skills",include:["gemini-frontend-design"],license:"Apache-2.0"}],
    requireSkills:["gpt-prompting"],localSkills:[{path:"scripts/codex/profile-skills/skills",include:["gpt-prompting"]}],
    mcpServers:{local:{command:"npm",args:["${HIMMEL_REPO}/server"]}}}}}' > "$T/generated.json"
export T3_CP_REGISTRY="$T/generated.json"
FCP="$FR/scripts/codex/codex-profiles.sh"
fresh
expect_ok "generated roles resolve plugins and fetch their own pin" bash "$FCP" --apply
expect_eq "generated skill selection is unchanged" "$(names_in "$H")" "a1 gemini-frontend-design gpt-prompting taste-skill "
expect_ok "pin uses the shared cache" test -d "$HIMMEL_AGY_SKILL_CACHE/pinsrc@$PIN"
expect_ok "generated roles check cleanly" bash "$FCP" --check
expect_ok "the checkout placeholder in MCP arguments expands" grep -qF "$FR/server" <(bash "$FCP" --instance auditor)
jq '.profiles.auditor.requireSkills = ["absent"]' "$T/generated.json" > "$T/require.json"
expect_fail "an unresolved required skill stops apply" env T3_CP_REGISTRY="$T/require.json" bash "$FCP" --apply
out="$(T3_CP_REGISTRY="$T/require.json" bash "$FCP" --check 2>&1)"; rc=$?
expect_eq "6 an installed role with an unresolved requirement exits 2" "$rc" 2
expect_ok "6 installed check names the unresolved requirement" grep -qF "required skill 'absent'" <<<"$out"
jq '.profiles.auditor.expectedSkills = ["a1", "taste-skill"] |
    .profiles.other = {fromProfiles:["auditor"],resolve:"role",skillAllow:["a1"],expectedSkills:["a1"]}' "$T/generated.json" > "$T/expected.json"
export T3_CP_REGISTRY="$T/expected.json"
mv "$T/plug/c" "$T/away"
out="$(bash "$FCP" --check 2>/dev/null)"; rc=$?
expect_eq "a removed plugin leaves only its role unready" "$rc:$out" '1:NOT OK codex_auditor; installed; missing expected skills: taste-skill (install the plugin that supplies them)
OK codex_other'
out="$(bash "$FCP" --apply 2>&1)"; rc=$?
expect_eq "an incomplete role does not prevent installing available skills" "$rc" 0
expect_ok "apply warns which role and skill are missing" grep -qF "profile 'auditor': missing expected skills: taste-skill" <<<"$out"
out="$(bash "$FCP" --check --profile auditor 2>/dev/null)"; rc=$?
expect_eq "the selected incomplete role stays unready after apply" "$rc:$out" '1:NOT OK codex_auditor; installed; missing expected skills: taste-skill (install the plugin that supplies them)'
expect_fail "an incomplete role cannot generate launch arguments" bash "$FCP" --instance auditor
expect_ok "the other role can generate launch arguments" bash "$FCP" --instance other
mv "$T/away" "$T/plug/c"
expect_ok "restoring the plugin restores the missing skill" bash "$FCP" --apply
expect_ok "both roles are ready with the plugin" bash "$FCP" --check
export T3_CP_REGISTRY="$T/generated.json"
cached="$HIMMEL_AGY_SKILL_CACHE"
fresh
export HIMMEL_AGY_SKILL_CACHE="$cached"
out="$(T3_CP_REGISTRY="$T/require.json" bash "$FCP" --check 2>&1)"; rc=$?
expect_eq "6 an uninstalled role with an unresolved requirement exits 1" "$rc" 1
expect_ok "6 uninstalled check names the unresolved requirement" grep -qF "required skill 'absent'" <<<"$out"
expect_ok "6 uninstalled check reports the missing install" grep -qF 'NOT OK codex_auditor; shared skill folder missing' <<<"$out"
jq '.profiles.auditor.sandbox = "danger-full-access"' "$T/generated.json" > "$T/sandbox.json"
expect_fail "a sandbox other than read-only is refused" env T3_CP_REGISTRY="$T/sandbox.json" bash "$FCP" --list
out="$(T3_CP_REGISTRY="$HERE/codex-profiles.json" bash "$CP" --purposes 2>&1)"; rc=$?
expect_eq "14 --purposes exits 0" "$rc" 0
expect_eq "14 --purposes maps every shipped profile to its purpose" "$(jq -cS . <<<"$out")" "$(jq -cS '.profiles | map_values(.purpose)' "$HERE/codex-profiles.json")"
expect_ok "27 the shipped auditor and lane-review are generated and read-only" jq -e '[.profiles.auditor, .profiles["lane-review"]] | all(.[]; .generated == true and .sandbox == "read-only")' "$HERE/codex-profiles.json"

unset T3_CP_REGISTRY T3_CP_AGY_PROFILES
export T3_CP_REGISTRY="$T/codex-reg.json" T3_CP_AGY_PROFILES="$AGY" T3_AP_REGISTRY="$T/agy-registry.json" T3_AP_PLUGIN_PROFILES="$T/plugin-profiles.json"
each_same() {
    local label="$1" p rc
    rm -rf "$T/each"; mkdir "$T/each"
    bash "$CP" --check --each "$T/each" >/dev/null 2>&1; expect_eq "each, $label: exits 0" "$?" 0
    for p in design creative; do
        bash "$CP" --check --profile "$p" >"$T/single.out" 2>"$T/single.err"; rc=$?
        expect_eq "each, $label: $p has the exit code and answer of its own run" "$(cat "$T/each/$p.rc" "$T/each/$p.out" "$T/each/$p.err")" "$(echo "$rc"; cat "$T/single.out" "$T/single.err")"
    done
}
fresh
each_same "nothing installed"
bash "$AGY" --apply >/dev/null 2>&1
bash "$CP" --apply >/dev/null 2>&1; expect_eq "each: apply exits 0" "$?" 0
each_same "installed and current"
expect_eq "each: a current profile answers 0" "$(cat "$T/each/design.rc")" 0
printf 'changed\n' >> "$H/gemini-frontend-design/SKILL.md"
each_same "one skill differs"
expect_eq "each: only the profile with that skill differs" "$(cat "$T/each/design.rc" "$T/each/creative.rc" | tr '\n' ' ')" "0 1 "
mv "$CODEX_HOME/config.toml" "$T/real-config"; ln -s "$T/real-config" "$CODEX_HOME/config.toml"
each_same "a config that cannot be read"
expect_eq "each: every profile says that config.toml cannot be read" "$(grep -c 'config.toml cannot be read' "$T/each/design.out" "$T/each/creative.out" | sed 's/.*://' | tr '\n' ' ')" "1 1 "
bash "$CP" --apply --each "$T/each" >/dev/null 2>&1; expect_eq "each goes with --check only" "$?" 2

echo "pass=$PASS fail=$FAIL"
[ "$FAIL" = 0 ]
