#!/usr/bin/env bash
# Promise: the update clears only retired entries Himmel is responsible for from Claude, Codex and Antigravity settings, keeps every user entry, and a dry run or a second run changes nothing.
set -uo pipefail
unset CLAUDE_CONFIG_DIR CLAUDE_USER_SETTINGS

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
CLEAR="$SCRIPT_DIR/clear-retired-harness-entries.sh"

command -v node >/dev/null 2>&1 || { echo "FAIL: node required" >&2; exit 1; }
command -v git >/dev/null 2>&1 || { echo "FAIL: git required" >&2; exit 1; }

fails=0
pass() { echo "  ok: $1"; }
fail() { echo "  FAIL: $1" >&2; fails=$((fails + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want [$2] got [$3])"; fi; }
assert_has() { if grep -qF -- "$2" <<< "$3"; then pass "$1"; else fail "$1 (missing [$2] in: $3)"; fi; }
assert_lacks() { if grep -qF -- "$2" <<< "$3"; then fail "$1 (found [$2] in: $3)"; else pass "$1"; fi; }

TMP="$(mktemp -d "${TMPDIR:?}/clear-retired.XXXXXX")" ||{ echo "FAIL: mktemp -d" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT

snap() { (cd "$1" && find . \( -type f -o -type l \) | LC_ALL=C sort | while IFS= read -r f; do printf '%s %s\n' "$f" "$(cksum < "$f" 2>/dev/null || echo link)"; done); }

jq_node() { node -e 'const j=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));process.stdout.write(String(eval(process.argv[2])))' "$1" "$2"; }

new_world() {
    W="$TMP/$1"
    H="$W/home"
    CH="$H/.codex"
    T3="$H/.t3"
    CK="$W/checkout"
    rm -rf "$W"
    mkdir -p "$CH/rules" "$T3/userdata/providers/antigravity/p1/config" "$H/.gemini/config" "$CK"
    git -C "$CK" init -q
    git -C "$CK" config user.email t@example.invalid
    git -C "$CK" config user.name t
    mkdir -p "$CK/.agents/skills/keep"
    printf 'tracked\n' > "$CK/.agents/skills/keep/SKILL.md"
    printf 'tracked\n' > "$CK/README.md"
    mkdir -p "$CK/scripts"
    printf 'tracked\n' > "$CK/scripts/himmel-update.sh"
    git -C "$CK" add -A
    git -C "$CK" commit -q -m seed
}

seed_old() {
    cat > "$CH/config.toml" <<'TOML'
model = "gpt-6.2-sol"
approval_policy = "on-request"

[windows]
sandbox = "elevated"

[projects.'C:\work\src\himmel']
trust_level = "trusted"

[projects.'/home/me/work']
trust_level = "trusted"

[hooks.state]

[hooks.state.'C:\work\himmel\.codex\hooks.json:pre_tool_use:0:0']
trusted_hash = "sha256:aa"

[hooks.state.'\\?\C:\work\himmel\.codex\hooks.json:stop:0:0']
trusted_hash = "sha256:ab"

[hooks.state.'/Users/me/himmel/.codex/hooks.json:pre_tool_use:0:0']
trusted_hash = "sha256:bb"

[hooks.state.'/Users/me/.hermes/skills/x/hooks.json:pre_tool_use:0:0']
trusted_hash = "sha256:cc"

[hooks.state."/Users/me/himmel/scripts/hooks/claudex-inbox-hook.sh:session_start:0:0"]
trusted_hash = "sha256:dd"

[hooks.state.'/Users/me/claudex/.codex/hooks.json:stop:0:0']
trusted_hash = "sha256:ee"

[projects.'/Users/me/.hermes/hermes-agent']
trust_level = "trusted"

[mcp_servers.qmd]
url = "http://localhost:8181/mcp"
args = [
  "a",
  ["not", "a", "header"],
]
TOML
    cat >> "$CH/config.toml" <<TOML

[projects.'$CK/scripts/hermes']
trust_level = "trusted"

[hooks.state.'$CK/scripts/hermes/.codex/hooks.json:stop:0:0']
trusted_hash = "sha256:ff"
TOML
    cat > "$CH/rules/default.rules" <<'RULES'
# my own approvals
prefix_rule(pattern=["git", "status"], decision="allow")
prefix_rule(pattern=["powershell", "-NoProfile", "-Command", "Get-Date"], decision="allow")
prefix_rule(pattern=["C:\\work\\tools\\x.exe", "--flag"], decision="allow")
prefix_rule(pattern=["pwsh.exe"], decision="allow")
prefix_rule(pattern=["hermes", "chat"], decision="allow")
prefix_rule(pattern=["bash", "scripts/claude-codex"], decision="allow")
prefix_rule(pattern=["npm", "test"], decision="allow", justification="my own")
RULES
    printf '{"himmel-antigravity-backstop":{"PreToolUse":[{"matcher":"*","hooks":[{"type":"command","command":"exec bash '"'"'C:\\\\work\\\\himmel\\\\scripts\\\\hooks\\\\antigravity-hook-adapter.sh'"'"' --event PreToolUse","timeout":60}]}],"Stop":[{"type":"command","command":"exec bash '"'"'/Users/me/himmel/scripts/hooks/antigravity-hook-adapter.sh'"'"' --event Stop","timeout":15}]},"my-own-hooks":{"Stop":[{"type":"command","command":"echo mine"}]}}\n' \
        > "$T3/userdata/providers/antigravity/p1/config/hooks.json"
    printf '{\n  "himmel-antigravity-backstop": {\n    "Stop": [\n      {\n        "command": "exec bash '"'"'/Users/me/himmel/scripts/hooks/antigravity-hook-adapter.sh'"'"' --event Stop",\n        "timeout": 15,\n        "type": "command"\n      }\n    ]\n  }\n}\n' \
        > "$H/.gemini/config/hooks.json"
    for n in a b c d e; do mkdir -p "$CK/.agents/skills/source-command-$n"; done
    mkdir -p "$CK/.agents/skills/source-command-full"
    printf 'x\n' > "$CK/.agents/skills/source-command-full/SKILL.md"
    mkdir -p "$CK/.codex/agents"
    mkdir -p "$CK/.hermes/skills"
    ln -s ../../.agents/skills/keep "$CK/.hermes/skills/keep"
    printf 'mine\n' > "$CK/.hermes/skills/mine.md"
    mkdir -p "$CK/.gemini"
    printf '{"hooks":{"BeforeTool":[{"hooks":[{"type":"command","command":"C:\\\\work\\\\bin\\\\graphify.exe hook gemini"}]}]}}\n' > "$CK/.gemini/settings.json"
    printf '{}\n' > "$CK/.gemini/settings.json.bak"
}

run_clear() {
    OUT="$(HOME="$H" CODEX_HOME="$CH" T3CODE_HOME="$T3" bash "$CLEAR" --root "$CK" "$@" 2>&1)"
    RC=$?
}

echo "T0 the script exists"
if [ -f "$CLEAR" ]; then pass "clear-retired-harness-entries.sh present"; else fail "clear-retired-harness-entries.sh missing"; echo "FAILED: $fails" >&2; exit 1; fi

echo "T1 dry run is the default: lists every removal, changes nothing"
new_world t1; seed_old
before_h="$(snap "$H")"; before_c="$(snap "$CK")"
run_clear
assert_eq "dry run exits 0" 0 "$RC"
assert_eq "dry run leaves the home byte-identical" "$before_h" "$(snap "$H")"
assert_eq "dry run leaves the checkout byte-identical" "$before_c" "$(snap "$CK")"
assert_has "lists removals as WOULD REMOVE" "WOULD REMOVE" "$OUT"
assert_has "names the windows class" "windows" "$OUT"
assert_has "names the retired label" "[retired]" "$OUT"
assert_lacks "no line names the app as something to remove" "hermes" "$(grep '^WOULD REMOVE' <<< "$OUT")"
assert_has "lists the retired hook record" "hook record of a retired script" "$OUT"
assert_lacks "a Windows hook record is the user's own and is not listed" 'work\himmel\.codex' "$OUT"
assert_lacks "no approval rule is listed for removal" "approval rule" "$(grep '^WOULD REMOVE' <<< "$OUT")"
assert_has "the kept rules are named" "approval rule(s) naming a retired tool" "$OUT"
assert_has "lists the empty source-command folder" "source-command-a" "$OUT"
assert_has "lists the old skill link" "old skill link keep" "$OUT"
assert_has "lists the .gemini settings file" ".gemini/settings.json" "$OUT"
assert_has "says it is a dry run" "dry run" "$OUT"
assert_lacks "a user's rule is not listed" '"git", "status"' "$OUT"
assert_lacks "a user's hook record is not listed" "/Users/me/himmel/.codex/hooks.json:pre_tool_use:0:0" "$OUT"

echo "T2 --apply removes what Himmel wrote and keeps every user entry byte-identical"
cp "$CH/rules/default.rules" "$TMP/want.rules"
run_clear --apply
assert_eq "apply exits 0" 0 "$RC"
expected_config() {
cat <<'TOML'
model = "gpt-6.2-sol"
approval_policy = "on-request"

[windows]
sandbox = "elevated"

[projects.'C:\work\src\himmel']
trust_level = "trusted"

[projects.'/home/me/work']
trust_level = "trusted"

[hooks.state]

[hooks.state.'C:\work\himmel\.codex\hooks.json:pre_tool_use:0:0']
trusted_hash = "sha256:aa"

[hooks.state.'\\?\C:\work\himmel\.codex\hooks.json:stop:0:0']
trusted_hash = "sha256:ab"

[hooks.state.'/Users/me/himmel/.codex/hooks.json:pre_tool_use:0:0']
trusted_hash = "sha256:bb"

[hooks.state.'/Users/me/.hermes/skills/x/hooks.json:pre_tool_use:0:0']
trusted_hash = "sha256:cc"

[hooks.state."/Users/me/himmel/scripts/hooks/claudex-inbox-hook.sh:session_start:0:0"]
trusted_hash = "sha256:dd"

[hooks.state.'/Users/me/claudex/.codex/hooks.json:stop:0:0']
trusted_hash = "sha256:ee"

[projects.'/Users/me/.hermes/hermes-agent']
trust_level = "trusted"

[mcp_servers.qmd]
url = "http://localhost:8181/mcp"
args = [
  "a",
  ["not", "a", "header"],
]

TOML
printf "[projects.'%s/scripts/hermes']\ntrust_level = \"trusted\"\n\n" "$CK"
}
expected_config > "$TMP/want-config.toml"
assert_eq "config.toml keeps exactly the user's tables" "$(cat "$TMP/want-config.toml")" "$(cat "$CH/config.toml")"
assert_eq "default.rules is byte-identical" "$(cksum < "$TMP/want.rules")" "$(cksum < "$CH/rules/default.rules")"
bs="$T3/userdata/providers/antigravity/p1/config/hooks.json"
assert_has "untouched hook keeps the original bytes" '"my-own-hooks":{"Stop":[{"type":"command","command":"echo mine"}]}' "$(cat "$bs")"
assert_has "removed settings have a backup" 'graphify' "$(cat "$CK/.gemini/settings.json.bak1")"
assert_eq "antigravity: the posix backstop hook stays" \
    'exec bash '"'"'/Users/me/himmel/scripts/hooks/antigravity-hook-adapter.sh'"'"' --event Stop' \
    "$(jq_node "$bs" 'j["himmel-antigravity-backstop"].Stop[0].command')"
assert_eq "antigravity: the windows backstop group is gone" "undefined" \
    "$(jq_node "$bs" 'j["himmel-antigravity-backstop"].PreToolUse')"
assert_eq "antigravity: a user's own hook key is untouched" "echo mine" \
    "$(jq_node "$bs" 'j["my-own-hooks"].Stop[0].command')"
assert_eq "the user-scope hooks.json with only current entries is byte-identical" \
    "$(printf '{\n  "himmel-antigravity-backstop": {\n    "Stop": [\n      {\n        "command": "exec bash '"'"'/Users/me/himmel/scripts/hooks/antigravity-hook-adapter.sh'"'"' --event Stop",\n        "timeout": 15,\n        "type": "command"\n      }\n    ]\n  }\n}\n')" \
    "$(cat "$H/.gemini/config/hooks.json")"
for n in a b c d e; do if [ ! -e "$CK/.agents/skills/source-command-$n" ]; then pass "source-command-$n removed"; else fail "source-command-$n still there"; fi; done
if [ -f "$CK/.agents/skills/source-command-full/SKILL.md" ]; then pass "a non-empty source-command folder stays"; else fail "a non-empty source-command folder was removed"; fi
if [ -f "$CK/.agents/skills/keep/SKILL.md" ]; then pass "a tracked skill stays"; else fail "a tracked skill was removed"; fi
if [ ! -e "$CK/.codex/agents" ]; then pass "empty .codex/agents removed"; else fail ".codex/agents still there"; fi
if [ ! -L "$CK/.hermes/skills/keep" ]; then pass "the old skill link is removed"; else fail "the old skill link is still there"; fi
if [ -f "$CK/.hermes/skills/mine.md" ]; then pass "a user's file and its folder stay"; else fail "a user's file was removed"; fi
if [ ! -e "$CK/.gemini/settings.json" ] && [ -f "$CK/.gemini/settings.json.bak" ]; then pass ".gemini settings file removed, the backup beside it stays"; else fail ".gemini holds: $(ls -A "$CK/.gemini" 2>&1)"; fi
assert_has "the kept backup is named" "settings.json.bak" "$OUT"
assert_has "a kept Hermes project trust is named" "kept, may be yours: project trust /Users/me/.hermes/hermes-agent" "$OUT"
assert_has "a user's file in the old skill folder is named" "mine.md" "$OUT"
nbak="$(find "$CH" "$T3" -name '*.bak[0-9]*' 2>/dev/null | wc -l | tr -d ' ')"
assert_eq "both changed files were backed up first (config.toml, one hooks.json)" 2 "$nbak"
bak="$CH/config.toml.bak1"
assert_has "the config.toml backup holds the removed table" 'sha256:ff' "$(cat "$bak")"
assert_has "apply prints what it removed" "REMOVED" "$OUT"

echo "T3 a second real run reports nothing to remove and changes nothing"
after_h="$(snap "$H")"; after_c="$(snap "$CK")"
run_clear --apply
assert_eq "second apply exits 0" 0 "$RC"
assert_has "second apply says nothing to remove" "nothing to remove" "$OUT"
assert_eq "second apply leaves the home identical (no new backup)" "$after_h" "$(snap "$H")"
assert_eq "second apply leaves the checkout identical" "$after_c" "$(snap "$CK")"
run_clear
assert_has "a dry run after apply also says nothing to remove" "nothing to remove" "$OUT"

echo "T4 absent files and directories are safe"
new_world t4
rm -rf "$CH" "$T3" "$H/.gemini"
run_clear --apply
assert_eq "no codex, no antigravity: exits 0" 0 "$RC"
assert_has "no codex, no antigravity: nothing to remove" "nothing to remove" "$OUT"
E="$TMP/empty-home"; mkdir -p "$E"
OUT="$(HOME="$E" CODEX_HOME="$E/.codex" T3CODE_HOME="$E/.t3" bash "$CLEAR" --root "$TMP/not-a-checkout" --apply 2>&1)"; RC=$?
assert_eq "no checkout either: exits 0" 0 "$RC"
assert_has "no checkout either: nothing to remove" "nothing to remove" "$OUT"

echo "T5 negative controls: a clean user configuration is never touched"
new_world t5
cat > "$CH/config.toml" <<'TOML'
model = "gpt-6.2-sol"

[windows]
sandbox = "elevated"
my_own_key = true

[projects.'/home/me/work']
trust_level = "trusted"

[hooks.state.'/Users/me/himmel/.codex/hooks.json:pre_tool_use:0:0']
trusted_hash = "sha256:bb"
TOML
cat > "$CH/rules/default.rules" <<'RULES'
prefix_rule(pattern=["git", "status"], decision="allow")
prefix_rule(pattern=["cmdline-tool", "run"], decision="allow")
prefix_rule(pattern=["hermes-not-this"], decision="allow")
RULES
mkdir -p "$CK/.codex/agents" "$CK/.gemini"
printf 'keep\n' > "$CK/.codex/agents/mine.toml"
printf '{"model":"mine","hooks":{"BeforeTool":[{"hooks":[{"type":"command","command":"C:\\\\bin\\\\graphify.exe hook gemini"}]}]}}\n' > "$CK/.gemini/settings.json"
printf '{}\n' > "$CK/.gemini/settings.json.bak"
mkdir -p "$CK/.hermes/skills" "$W/elsewhere"; printf 'mine\n' > "$CK/.hermes/skills/mine.md"
ln -s "$W/elsewhere" "$CK/.hermes/skills/other"
printf '{ not json\n' > "$T3/userdata/providers/antigravity/p1/config/hooks.json"
before_h="$(snap "$H")"; before_c="$(snap "$CK")"
run_clear --apply
assert_eq "clean config: exits 0" 0 "$RC"
assert_eq "clean config: home byte-identical (a windows table with a user key, malformed JSON)" "$before_h" "$(snap "$H")"
assert_eq "clean config: checkout byte-identical (non-empty dirs, a user settings file, a user's own file and link in the old skill folder)" "$before_c" "$(snap "$CK")"
assert_has "malformed hooks.json is reported and left alone" "malformed" "$OUT"
assert_has "clean config: nothing to remove" "nothing to remove" "$OUT"

echo "T5b a file that only looks retired stays"
new_world t5b
printf '%s\n' 'note = """' 'a sample: \"""' "[projects.'$CK/scripts/hermes']" '"""' > "$CH/config.toml"
mkdir -p "$CK/.gemini"
printf '{"hooks":{"BeforeTool":[{"hooks":[{"type":"command","command":"C:\\\\bin\\\\graphify.exe hook gemini"},{"type":"command","command":"graphify x"}]}]}}\n' > "$CK/.gemini/settings.json"
printf '{"himmel-antigravity-backstop":{"Stop":null}}\n' > "$T3/userdata/providers/antigravity/p1/config/hooks.json"
before_h="$(snap "$H")"; before_c="$(snap "$CK")"
run_clear --apply
assert_eq "look-alikes: exits 0" 0 "$RC"
assert_eq "a header inside a multiline string, a null event: home untouched" "$before_h" "$(snap "$H")"
assert_eq "graphify settings with a POSIX hook stay" "$before_c" "$(snap "$CK")"
mkdir -p "$W/shared"; printf '{"hooks":{"BeforeTool":[{"hooks":[{"type":"command","command":"C:\\\\bin\\\\graphify.exe hook gemini"}]}]}}\n' > "$W/shared/settings.json"
rm -rf "$CK/.gemini"; ln -s "$W/shared" "$CK/.gemini"
run_clear --apply
if [ -f "$W/shared/settings.json" ]; then pass "nothing is removed through a symlinked folder"; else fail "a file outside the checkout was removed"; fi

echo "T5c a hook table with a field of the user's, and a linked provider folder, stay"
new_world t5c
printf '%s\n' "[hooks.state.'$CK/scripts/hermes/.codex/hooks.json:stop:0:0']" 'trusted_hash = "sha256:ff"' 'enabled = false' > "$CH/config.toml"
printf '{"himmel-antigravity-backstop":{"Stop":[{"type":"command","command":"exec bash '"'"'C:\\\\x\\\\scripts\\\\hooks\\\\antigravity-hook-adapter.sh'"'"' --event Stop"}]}}\n' > "$T3/userdata/providers/antigravity/p1/config/hooks.json"
mv "$T3/userdata/providers" "$W/shared-providers"; ln -s "$W/shared-providers" "$T3/userdata/providers"
before_h="$(snap "$H")"; before_p="$(snap "$W/shared-providers")"
run_clear --apply
assert_eq "user field: exits 0" 0 "$RC"
assert_eq "a hook table with another field stays" "$before_h" "$(snap "$H")"
assert_eq "nothing is rewritten through a linked provider folder" "$before_p" "$(snap "$W/shared-providers")"

echo "T6 a tracked leftover path is never removed"
new_world t6
mkdir -p "$CK/.codex/agents"
printf 'x\n' > "$CK/.codex/agents/.gitkeep"
git -C "$CK" add -f .codex/agents/.gitkeep && git -C "$CK" commit -q -m track
rm "$CK/.codex/agents/.gitkeep"
mkdir -p "$CK/.agents/skills/source-command-t"
printf 'y\n' > "$CK/.agents/skills/source-command-t/SKILL.md"
git -C "$CK" add -f .agents/skills/source-command-t/SKILL.md && git -C "$CK" commit -q -m track2
rm "$CK/.agents/skills/source-command-t/SKILL.md"
run_clear --apply
if [ -d "$CK/.codex/agents" ]; then pass "an empty dir that holds a tracked path is kept"; else fail "an empty dir with a tracked path was removed"; fi
if [ -d "$CK/.agents/skills/source-command-t" ]; then pass "an empty source-command dir with a tracked path is kept"; else fail "a tracked source-command dir was removed"; fi

echo "T7 a symlinked hooks.json is refused, like the installer"
new_world t7
printf '{"himmel-antigravity-backstop":{"Stop":[{"type":"command","command":"exec bash '"'"'C:\\\\x\\\\a.sh'"'"' --event Stop"}]}}\n' > "$TMP/real-hooks.json"
before_real="$(cat "$TMP/real-hooks.json")"
ln -s "$TMP/real-hooks.json" "$T3/userdata/providers/antigravity/p1/config/hooks.json"
run_clear --apply
assert_eq "symlink target is unchanged" "$before_real" "$(cat "$TMP/real-hooks.json")"
assert_has "the symlink is reported as refused" "symlink" "$OUT"

echo "T8 the update runs the step: check lists and changes nothing, apply clears"
new_world t8; seed_old
expected_config > "$TMP/want-update.toml"
before_h="$(snap "$H")"; before_c="$(snap "$CK")"
step() {
    (
        set -uo pipefail
        export HOME="$H" CODEX_HOME="$CH" T3CODE_HOME="$T3" HIMMEL_CLEAR_RETIRED_ROOT="$CK"
        # shellcheck disable=SC1090
        HIMMEL_UPDATE_LIB=1 . "$REPO_ROOT/scripts/himmel-update.sh"
        clear_retired_harness_entries "$1"
    ) 2>&1
}
OUT="$(step check)"; RC=$?
assert_eq "update step check: rc 0" 0 "$RC"
assert_has "update step check: lists removals" "WOULD REMOVE" "$OUT"
assert_eq "update step check: home unchanged" "$before_h" "$(snap "$H")"
assert_eq "update step check: checkout unchanged" "$before_c" "$(snap "$CK")"
mkdir -p "$T3/userdata"
printf 'unreadable database' > "$T3/userdata/statev2.sqlite"
printf '{"pid":%s}\n' "$$" > "$T3/userdata/server-runtime.json"
OUT="$(step apply)"
assert_has "an unknown Codex session state defers cleanup" "waiting:" "$OUT"
rm "$T3/userdata/statev2.sqlite" "$T3/userdata/server-runtime.json"
assert_eq "deferred cleanup leaves config untouched" "$before_h" "$(snap "$H")"
OUT="$(step apply)"; RC=$?
assert_eq "update step apply: rc 0" 0 "$RC"
assert_has "update step apply: reports removals" "REMOVED" "$OUT"
assert_eq "update step apply: config.toml cleared" "$(cat "$TMP/want-update.toml")" "$(cat "$CH/config.toml")"
OUT="$(step apply)"
assert_has "update step second apply: nothing to remove" "nothing to remove" "$OUT"
assert_eq "the update applies the step before the codex and antigravity installers" "1" \
    "$(awk '/^ *"hard\|codex\|update_codex apply\|/{c=NR} /^ *"hard\|-\|clear_retired_harness_entries apply\|/{s=NR} END{print (s>0 && c>0 && s<c) ? 1 : 0}' "$REPO_ROOT/scripts/himmel-update.sh")"
assert_eq "the check path runs the step too" "1" \
    "$(awk '/^    step - clear_retired_harness_entries check/{print 1; exit}' "$REPO_ROOT/scripts/himmel-update.sh")"

echo "T9 one link for the whole skill folder goes when it points into the checkout"
new_world t9
mkdir -p "$CK/.hermes"
ln -s ../.agents/skills "$CK/.hermes/skills"
run_clear --apply
assert_has "the single link is reported" "old skill link skills" "$OUT"
if [ ! -e "$CK/.hermes" ] && [ -f "$CK/.agents/skills/keep/SKILL.md" ]; then pass "link and empty parent gone, the target stays"; else fail "single link not handled"; fi

echo "T10 the settings lines of the removed message bus and file inbox go from Claude, Codex and Antigravity"
new_world t10
CS="$H/.claude/settings.json"
mcp="$T3/userdata/providers/antigravity/p1/config/mcp_config.json"
mkdir -p "$H/.claude"
# shellcheck disable=SC2016
node -e '
const fs = require("fs");
const [settings, codexHooks, mcp, claudeJson, repo] = process.argv.slice(1);
const run = (...names) => "node \"$CLAUDE_PROJECT_DIR/scripts/hooks/run-hook-with-bash.js\" " +
    names.map((n) => `"$CLAUDE_PROJECT_DIR/scripts/hooks/${n}.sh"`).join(" ");
const one = (command) => ({ type: "command", command });
const hooks = {
    PostToolUse: [{ matcher: "*", hooks: [one(run("bus-deliver-hook"))] }, { matcher: "Bash", hooks: [one("echo mine")] }],
    SessionStart: [{ hooks: [one(run("bus-deliver-sessionstart")), one(run("check-update-available", "claudex-inbox-sessionstart"))] }],
};
const server = { command: "npm", args: ["--prefix", `${repo}/marketplace/plugins/himmel-bus`, "run", "--silent", "start"] };
const write = (file, value) => fs.writeFileSync(file, JSON.stringify(value, null, 2) + "\n");
write(settings, { enabledPlugins: { "himmel-bus@himmel": false, "handover@himmel": false, "himmel-ops@himmel": true }, hooks });
write(codexHooks, { hooks: { PostToolUse: hooks.PostToolUse } });
write(mcp, { mcpServers: { "himmel-bus": server } });
write(claudeJson, { numStartups: 1, mcpServers: { "himmel-bus": server, mine: { command: "x" } } });
' "$CS" "$CH/hooks.json" "$mcp" "$H/.claude.json" "$CK"
cat > "$CH/config.toml" <<TOML
model = "gpt-6.2-sol"

[mcp_servers.himmel-bus]
command = "npm"
args = ["--prefix", "$CK/marketplace/plugins/himmel-bus", "run", "--silent", "start"]

[plugins."himmel-bus@himmel"]
enabled = true

[mcp_servers.qmd]
command = "qmd"
TOML
run_clear --apply
assert_eq "bus: apply exits 0" 0 "$RC"
assert_eq "claude: only the removed plugin leaves enabledPlugins" "handover@himmel,himmel-ops@himmel" "$(jq_node "$CS" 'Object.keys(j.enabledPlugins)')"
assert_eq "claude: a false value of another plugin stays" "false" "$(jq_node "$CS" 'j.enabledPlugins["handover@himmel"]')"
assert_eq "claude: the delivery group is gone, the user's stays" "echo mine" "$(jq_node "$CS" 'j.hooks.PostToolUse.map((g) => g.hooks[0].command)')"
assert_eq "claude: one SessionStart hook remains" "1" "$(jq_node "$CS" 'j.hooks.SessionStart[0].hooks.length')"
assert_has "claude: the living script of the chain stays" "check-update-available.sh" "$(cat "$CS")"
assert_lacks "claude: no line names a removed script" "bus-deliver" "$(cat "$CS")"
assert_lacks "claude: the inbox argument left the chain" "claudex-inbox" "$(cat "$CS")"
assert_eq "codex hooks.json: the user's hook stays" "echo mine" "$(jq_node "$CH/hooks.json" 'j.hooks.PostToolUse.map((g) => g.hooks[0].command)')"
assert_lacks "codex config.toml: the bus tables are gone" "himmel-bus" "$(cat "$CH/config.toml")"
assert_has "codex config.toml: another server stays" "[mcp_servers.qmd]" "$(cat "$CH/config.toml")"
assert_eq "antigravity: the bus server is gone" "0" "$(jq_node "$mcp" 'Object.keys(j.mcpServers).length')"
assert_eq "claude.json: only the bus server is gone" "mine" "$(jq_node "$H/.claude.json" 'Object.keys(j.mcpServers)')"
run_clear --apply
assert_has "bus: a second run has nothing to remove" "nothing to remove" "$OUT"
printf '{"mcpServers":{"himmel-bus":{"command":"my-own-server"}}}\n' > "$mcp"
run_clear --apply
assert_has "a server of the same name that is the user's stays" "my-own-server" "$(cat "$mcp")"

echo "T11 only a command Himmel wrote itself is changed"
new_world t11
CS="$H/.claude/settings.json"
mkdir -p "$H/.claude"
# shellcheck disable=SC2016
node -e '
const fs = require("fs");
const dir = "$CLAUDE_PROJECT_DIR/scripts/";
const form = (args) => `if [ -f "${dir}lib/run-node.sh" ]; then command -p sh "${dir}lib/run-node.sh" "${dir}hooks/run-hook-with-bash.js"${args}; else node "${dir}hooks/run-hook-with-bash.js"${args}; fi`;
const hook = (n) => ` "${dir}hooks/${n}.sh"`;
const groups = (...commands) => [{ hooks: commands.map((command) => ({ type: "command", command })) }];
const [settings, codexHooks] = process.argv.slice(1);
fs.writeFileSync(settings, JSON.stringify({ hooks: {
    PostToolUse: groups(form(hook("bus-deliver-hook")), "bash scripts/hooks/claudex-inbox-hook.sh", "node /opt/h/scripts/hooks/run-hook-with-bash.js /opt/h/scripts/hooks/bus-deliver-hook.sh"),
    SessionStart: groups(form(" --chain --lifecycle" + hook("check-update-available") + hook("claudex-inbox-sessionstart") + hook("inject-initiative"))),
    Stop: groups("bash /me/scripts/hooks/bus-deliver-hook.sh && ./my-backup", "echo \"/x/scripts/hooks/bus-deliver-hook.sh\"", "my-tool \"a b\" \"/x/scripts/hooks/bus-deliver-hook.sh\" \"/x/scripts/hooks/mine.sh\""),
} }, null, 2) + "\n");
fs.writeFileSync(codexHooks, JSON.stringify({ hooks: { PostToolUse: groups("bash scripts/hooks/bus-deliver-hook.sh") } }));
' "$CS" "$CH/hooks.json"
cat > "$CH/config.toml" <<TOML
[mcp_servers.himmel-bus]
# args = ["--prefix", "/old/marketplace/plugins/himmel-bus"]
command = "my-own-server"
TOML
mine="$(jq_node "$CS" 'JSON.stringify(j.hooks.Stop)')"
run_clear --apply --without-codex
assert_eq "own forms: apply exits 0" 0 "$RC"
assert_eq "the if form, the direct call and the unquoted runner are gone" "undefined" "$(jq_node "$CS" 'typeof j.hooks.PostToolUse')"
chain="$(jq_node "$CS" 'j.hooks.SessionStart[0].hooks[0].command')"
assert_lacks "both halves of the chain lost the removed script" "claudex-inbox" "$chain"
assert_eq "both halves of the chain keep the living scripts" "2" "$(printf '%s' "$chain" | grep -o 'check-update-available.sh" "[$]CLAUDE_PROJECT_DIR/scripts/hooks/inject-initiative.sh"' | wc -l | tr -d ' ')"
assert_eq "the user's own commands stay letter for letter" "$mine" "$(jq_node "$CS" 'JSON.stringify(j.hooks.Stop)')"
assert_has "the user is told about them" "kept, may be yours: a Stop hook" "$OUT"
assert_has "without-codex leaves the Codex hooks alone" "bus-deliver-hook.sh" "$(cat "$CH/hooks.json")"
run_clear --apply
assert_eq "with Codex its hook goes" "undefined" "$(jq_node "$CH/hooks.json" 'typeof j.hooks.PostToolUse')"
assert_has "a comment does not make the user's server Himmel's" "my-own-server" "$(cat "$CH/config.toml")"

echo ""
if [ "$fails" -eq 0 ]; then echo "PASS: all clear-retired-harness-entries tests"; exit 0; fi
echo "FAILED: $fails assertion(s)" >&2
exit 1
