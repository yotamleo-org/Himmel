#!/usr/bin/env bash
# Promise: install, status and doctor leave a user's Hermes and Obsidian as they are and do not name them; uninstall removes only the guard, hook entries and agent text an older himmel put into Hermes (the update: evidence driver 11934).
# Platform guard: bash 3.2+, git, jq, node.
# selector: names adopt.sh uninstall.sh himmel-doctor.sh bin.js unwire-hermes-guard.sh
# shellcheck disable=SC2034,SC2154
set -u
# shellcheck source=tests/testlib-adopt-sequences.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/tests/testlib-adopt-sequences.sh"

X="$TMP/fixture"
mkdir -p "$X" || exit 1
new_fixture "$X" || fail "fixture setup failed"
fixture_env
: > "$X/rows"
STRICT=0 MUST_PASS=0 INJECTED=0

old="$HOME/.hermes"
unit=.config/systemd/user/hermes-gateway.service
mkdir -p "$old/hermes-agent/.git" "$old/profiles/himmel_agent/agent-hooks" "$old/skills/graphify" "$HOME/.config/systemd/user" || exit 1
printf '[remote "origin"]\n\turl = https://github.com/NousResearch/hermes-agent.git\n' > "$old/hermes-agent/.git/config"
mkdir -p "$old/agent-hooks" "$old/profiles/research" "$HOME/.config/obsidian" "$HOME/vault/.obsidian/plugins/dataview" || exit 1
printf '{"vaults":{}}\n' > "$HOME/.config/obsidian/obsidian.json"
printf '["dataview"]\n' > "$HOME/vault/.obsidian/community-plugins.json"
printf 'module.exports = 1\n' > "$HOME/vault/.obsidian/plugins/dataview/main.js"
printf 'secret chat\n' > "$old/profiles/himmel_agent/state.db"
printf 'echo mine\n' > "$old/agent-hooks/mine.sh"
printf 'print("user copy")\n' > "$old/profiles/himmel_agent/agent-hooks/parity_guard.py"
mine="  - matcher: terminal
    command: bash $old/agent-hooks/mine.sh"
ours="  - matcher: .*
    command: '\"$old/hermes-agent/venv/bin/python\" \"$old/agent-hooks/parity_guard.py\"'
    timeout: 10
    fail_closed: true"
folded="  - command: '\"$old/hermes-agent/venv/bin/python\"
      \"$old/agent-hooks/parity_guard.py\"'
    fail_closed: true
    matcher: .*"
ending="  on_session_finalize:
  - command: '\"/usr/bin/node\" \"/x/himmel/scripts/hooks/run-hook-with-bash.js\" --chain --lifecycle \"/x/himmel/scripts/hooks/refresh-where-are-we-on-end.sh\" \"/x/himmel/scripts/hooks/telegram-session-end.sh\"'
    timeout: 20"
configs() {
    printf 'model: x\nhooks:\n  # my own\n  pre_tool_call:\n%s%s\ntoolsets:\n- web\n' "${1:+$ours
}" "$mine" > "$old/config.yaml"
    printf 'model: y\n%s' "${1:+hooks:
  pre_tool_call:
$ours
$ending
}" > "$old/profiles/himmel_agent/config.yaml"
    printf 'hooks:\n  post_tool_call:\n%s\n%smodel: z\n' "$mine" "${1:+  pre_tool_call:
$folded
}" > "$old/profiles/research/config.yaml"
}
configs
printf '0.0.1\n' > "$old/skills/graphify/.graphify_version"
printf 'old skill\n' > "$old/skills/graphify/SKILL.md"
printf '[Service]\nExecStart=hermes gateway\n' > "$HOME/$unit"

calls="$X/calls.log"
: > "$calls"
mkdir -p "$X/probe-bin"
for d in "$X/bin" "$X/probe-bin"; do
    for c in hermes systemctl obsidian; do
        rm -f "$d/$c"
        printf '#!/bin/sh\nprintf "%s %%s\\n" "$*" >> "%s"\nexit 0\n' "$c" "$calls" > "$d/$c"
        chmod 755 "$d/$c"
    done
done

files() {
    (cd "$HOME" && find .hermes "$unit" .config/obsidian vault \( -type d -o -type l \) -print -o -type f -exec sha256sum {} + | sort)
}
snapshot "$X" "$X/snap.pre"
mkdir -p "$X/pre"
cp -p "$HOME/.claude/settings.json" "$X/pre/home-settings.json"
cp -p "$HOME/proj/.claude/settings.json" "$X/pre/proj-settings.json"
without_ours="$(files)"
configs ours
printf '#!/usr/bin/env python3\n\"\"\"parity_guard.py — Hermes pre_tool_call guard (main-tier / Claude-parity).\n\"\"\"\n' > "$old/agent-hooks/parity_guard.py"
cp "$R/scripts/testdata/himmel-agent.SOUL.md" "$old/profiles/himmel_agent/SOUL.md"
before="$(files)"
[ "$before" != "$without_ours" ] || fail "the fixture holds no part of an older himmel"
grep -q "config.yaml" <<< "$before" || fail "the snapshot holds no Hermes file"

step() {
    local label="$1" out="$2" named
    if [ "$(files)" = "$before" ]; then row ok "$label: the user's Hermes and Obsidian files are unchanged"
    else row bad "$label: the user's Hermes or Obsidian files changed: $(diff <(printf '%s\n' "$before") <(files) | head -5 | tr '\n' ';')"; fi
    if grep -iE '^(hermes|obsidian) |^systemctl .*hermes' "$calls"; then row bad "$label: a Hermes or Obsidian command or unit was called"
    else row ok "$label: no Hermes or Obsidian command or unit was called"; fi
    named="$(grep -i hermes "$out" | grep -vE "hermes-artifact-design${ALLOWED:+|$ALLOWED}")"
    if [ ! -s "$out" ]; then row bad "$label: no output was captured"
    elif [ -n "$named" ]; then row bad "$label: the output names Hermes: $(printf '%s' "$named" | head -3 | cut -c1-200 | tr '\n' ';')"
    else row ok "$label: the output does not name Hermes"; fi
}

v_adopt user install
step install "$X/adopt.out"
step status "$X/status.out"

(cd "$R" && env PATH="$X/probe-bin:$X/bin" HIMMELCTL_REPO_ROOT="$R" HIMMELCTL_CACHE_DIR="$HOME/.claude/himmel" \
    bash "$R/scripts/himmel-doctor.sh" --no-color </dev/null) > "$X/doctor-full.out" 2>&1
if grep -qE 'Summary: [0-9]+ FAIL' "$X/doctor-full.out"; then row ok "doctor: the full run reached its summary"
else row bad "doctor: the full run did not finish: $(tail -2 "$X/doctor-full.out" | tr '\n' ';')"; fi
step doctor "$X/doctor-full.out"

(cd "$HOME/proj" && env HIMMEL_UNINSTALL_REAL_HOME=1 bash "$R/scripts/uninstall.sh" --dry-run </dev/null) > "$X/dry.out" 2>&1
if [ "$(files)" = "$before" ] && [ "$(grep -c '^DRY: would remove .*\.hermes' "$X/dry.out")" = 5 ]; then row ok "uninstall --dry-run: names our five parts and changes nothing"
else row bad "uninstall --dry-run: $(grep -i hermes "$X/dry.out" | cut -c1-160 | tr '\n' ';')"; fi

MUST_PASS=1
v_uninstall uninstall --purge-state
before="$without_ours"
ALLOWED="himmel's hook entries from|removed .*/agent-hooks/parity_guard[.]py|removed .*/profiles/himmel_agent/SOUL[.]md|Hermes itself is kept|the guard an older himmel copied"
step uninstall "$X/un.out"
if [ -z "$(bash "$R/scripts/lib/unwire-hermes-guard.sh" "$old" 2>&1)" ] && [ "$(files)" = "$without_ours" ]; then row ok "a Hermes without our parts: nothing said, nothing changed"
else row bad "a Hermes without our parts is touched or named"; fi
printf 'hooks: {pre_tool_call: [{command: "python3 %s/agent-hooks/parity_guard.py"}]}\n' "$old" > "$old/config.yaml"
printf '# parity_guard.py — Hermes pre_tool_call guard\n' > "$old/agent-hooks/parity_guard.py"
bash "$R/scripts/lib/unwire-hermes-guard.sh" "$old" > "$X/kept.out" 2>&1
if [ -f "$old/agent-hooks/parity_guard.py" ] && grep -q 'still runs it' "$X/kept.out"; then row ok "a config we cannot read: the guard it runs is kept"
else row bad "the guard went although a config still runs it"; fi

grep '^bad ' "$X/rows" | sed 's/^bad /FAIL: /'
echo "user-hermes-untouched: $(grep -c '^ok ' "$X/rows") ok, $(grep -c '^bad ' "$X/rows") failed"
! grep -q '^bad ' "$X/rows"
