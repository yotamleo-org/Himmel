#!/usr/bin/env bash
# evidence: an update clears only retired entries Himmel is responsible for from a seeded old Codex and Antigravity configuration and keeps the user's own entries, the approval rules byte-identical; the dry run changes no file and a second real run reports nothing to remove.
# verify: feature
# mutate: scripts/machine-setup/clear-retired-harness-entries.mjs::fs.unlinkSync(settings);
set -u
# not-shown: a real Codex (https://github.com/openai/codex) and Antigravity session started after the update (the test VM proof), and the update entry point itself (its own suite covers the call order)
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

step="scripts/machine-setup/clear-retired-harness-entries.sh"
[ -f "$step" ] || fail "$step is absent at this commit"
command -v node >/dev/null 2>&1 || fail "node is missing"
command -v git >/dev/null 2>&1 || fail "git is missing"

w="$(mktemp -d "${TMPDIR:?}/ev-12915.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || fail "no scratch directory"
export HOME="$w/h" CODEX_HOME="$w/h/.codex" T3CODE_HOME="$w/h/.t3"
ck="$w/checkout"
u="$T3CODE_HOME/userdata"
bs="$u/providers/antigravity/p1/config/hooks.json"
mkdir -p "$CODEX_HOME/rules" "$(dirname "$bs")" "$ck/.agents/skills/keep" "$ck/scripts"
printf 'tracked\n' > "$ck/scripts/himmel-update.sh"
git -C "$ck" init -q || fail "git init failed"
printf 'tracked\n' > "$ck/.agents/skills/keep/SKILL.md"
git -C "$ck" add -A
git -C "$ck" -c user.email=fixture -c user.name=fixture commit -q -m seed || fail "seed commit failed"

cat > "$w/want-config.toml" <<'TOML'
model = "gpt-6.2-sol"

[windows]
sandbox = "elevated"

[projects.'/Users/me/.hermes/hermes-agent']
trust_level = "trusted"

[hooks.state.'/Users/me/.hermes/skills/x/hooks.json:pre_tool_use:0:0']
trusted_hash = "sha256:mine1"

[hooks.state.'/Users/me/himmel/.codex/hooks.json:pre_tool_use:0:0']
trusted_hash = "sha256:mine2"

TOML
cp "$w/want-config.toml" "$CODEX_HOME/config.toml"
cat >> "$CODEX_HOME/config.toml" <<TOML
[hooks.state.'$ck/scripts/hermes/.codex/hooks.json:stop:0:0']
trusted_hash = "sha256:old"
TOML
cat > "$CODEX_HOME/rules/default.rules" <<'RULES'
prefix_rule(pattern=["git", "status"], decision="allow")
prefix_rule(pattern=["powershell", "-NoProfile", "-Command", "Get-Date"], decision="allow")
prefix_rule(pattern=["hermes", "chat"], decision="allow")
prefix_rule(pattern=["npm", "test"], decision="allow")
RULES
cp "$CODEX_HOME/rules/default.rules" "$w/want.rules"
printf '{"himmel-antigravity-backstop":{"Stop":[{"type":"command","command":"exec bash '"'"'C:\\\\work\\\\himmel\\\\scripts\\\\hooks\\\\antigravity-hook-adapter.sh'"'"' --event Stop"}]},"my-own-hooks":{"Stop":[{"type":"command","command":"echo mine"}]}}\n' > "$bs"
mkdir -p "$ck/.agents/skills/source-command-a" "$ck/.codex/agents" "$ck/.hermes/skills" "$ck/.gemini"
ln -s ../../.agents/skills/keep "$ck/.hermes/skills/keep"
printf 'mine\n' > "$ck/.hermes/skills/mine.md"
printf '{"hooks":{"BeforeTool":[{"hooks":[{"type":"command","command":"C:\\\\work\\\\bin\\\\graphify.exe hook gemini"}]}]}}\n' > "$ck/.gemini/settings.json"

tree() { (cd "$w" && find h checkout -path checkout/.git -prune -o \( -type f -o -type l -o -type d \) -print | LC_ALL=C sort | while IFS= read -r p; do if [ -f "$p" ]; then printf '%s %s\n' "$p" "$(cksum < "$p")"; else printf '%s\n' "$p"; fi; done); }
run() { bash "$step" --root "$ck" "$@"; }
say() { printf '%s\n' "${1//"$w"/W}"; }

echo "1. the seeded old configuration holds one retired hook record"
echo "   retired hook records in config.toml: $(grep -c 'sha256:old' "$CODEX_HOME/config.toml")"

echo "2. the dry run lists every retired entry and changes nothing"
before="$(tree)"
dry="$(run 2>&1)" || fail "the dry run failed"
say "$dry"
[ "$before" = "$(tree)" ] || fail "the dry run changed a file"
for want in "retired script" "antigravity-hook-adapter" "source-command-a" ".codex/agents" "old skill link keep" ".gemini/settings.json"; do
    grep -qF -- "$want" <<< "$dry" || fail "the dry run does not list $want"
done

would="$(grep '^WOULD REMOVE' <<< "$dry")"
if grep -q 'hermes-agent' <<< "$would"; then fail "the dry run would remove a user's entry"; fi
grep -qF "kept, may be yours: project trust /Users/me/.hermes/hermes-agent" <<< "$dry" || fail "the dry run does not name the kept entry"

echo "3. the real run removes them, backs each file up first, and keeps the user entries"
real="$(run --apply 2>&1)" || fail "the real run failed"
say "$real"
cmp -s "$w/want-config.toml" "$CODEX_HOME/config.toml" || fail "config.toml is not exactly the user's entries"
cmp -s "$w/want.rules" "$CODEX_HOME/rules/default.rules" || fail "default.rules changed"
grep -qF "echo mine" "$bs" || fail "the user's own Antigravity hook was removed"
if grep -qF 'C:\\work' "$bs"; then fail "the Windows backstop hook is still in hooks.json"; fi
[ ! -e "$ck/.agents/skills/source-command-a" ] || fail "the empty source-command folder is still there"
[ ! -e "$ck/.codex/agents" ] || fail "the empty .codex/agents is still there"
[ ! -L "$ck/.hermes/skills/keep" ] || fail "the old skill link is still there"
[ -f "$ck/.hermes/skills/mine.md" ] || fail "the user's file in the old skill folder was removed"
[ ! -e "$ck/.gemini/settings.json" ] || fail "the .gemini settings leftover is still there"
grep -qF 'graphify.exe hook gemini' "$ck/.gemini/settings.json.bak1" || fail "the .gemini settings file was not backed up first"
[ -f "$ck/.agents/skills/keep/SKILL.md" ] || fail "a tracked skill was removed"
nbak="$(find "$CODEX_HOME" "$T3CODE_HOME" -name '*.bak[0-9]*' | wc -l | tr -d ' ')"
echo "   backups written: $nbak"
[ "$nbak" = 2 ] || fail "expected 2 backups, found $nbak"

echo "4. a second real run reports nothing to remove and changes nothing"
after="$(tree)"
again="$(run --apply 2>&1)" || fail "the second run failed"
say "$again"
grep -qF "nothing to remove" <<< "$again" || fail "the second run did not report nothing to remove"
[ "$after" = "$(tree)" ] || fail "the second run changed a file"
echo "EVIDENCE-CLAIM holds"
exit 0
