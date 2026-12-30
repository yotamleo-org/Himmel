#!/usr/bin/env bash
# Promise: install, status, doctor and uninstall never change, start or name the Hermes that a user installed themselves (the update: evidence driver 11934).
# Platform guard: bash 3.2+, git, jq, node.
# selector: names adopt.sh uninstall.sh himmel-doctor.sh bin.js
# shellcheck disable=SC2034,SC2154
set -u
# shellcheck source=tests/testlib-adopt-sequences.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/tests/testlib-adopt-sequences.sh"

X="$TMP/fixture"
mkdir -p "$X" || exit 1
new_fixture "$X" || fail "fixture setup failed"
fixture_env
: > "$X/rows"
STRICT=0 MUST_PASS=0

old="$HOME/.hermes"
unit=.config/systemd/user/hermes-gateway.service
mkdir -p "$old/hermes-agent/.git" "$old/profiles/himmel_agent/agent-hooks" "$old/skills/graphify" "$HOME/.config/systemd/user" || exit 1
printf '[remote "origin"]\n\turl = https://github.com/NousResearch/hermes-agent.git\n' > "$old/hermes-agent/.git/config"
printf 'model: x\n' > "$old/config.yaml"
printf 'hooks:\n  pre_tool_call:\n    - command: python3 agent-hooks/parity_guard.py\n' > "$old/profiles/himmel_agent/config.yaml"
printf 'print("user copy")\n' > "$old/profiles/himmel_agent/agent-hooks/parity_guard.py"
printf '0.0.1\n' > "$old/skills/graphify/.graphify_version"
printf 'old skill\n' > "$old/skills/graphify/SKILL.md"
printf '[Service]\nExecStart=hermes gateway\n' > "$HOME/$unit"

calls="$X/calls.log"
: > "$calls"
mkdir -p "$X/probe-bin"
for d in "$X/bin" "$X/probe-bin"; do
    for c in hermes systemctl; do
        rm -f "$d/$c"
        printf '#!/bin/sh\nprintf "%s %%s\\n" "$*" >> "%s"\nexit 0\n' "$c" "$calls" > "$d/$c"
        chmod 755 "$d/$c"
    done
done

files() {
    (cd "$HOME" && find .hermes "$unit" \( -type d -o -type l \) -print -o -type f -exec sha256sum {} + | sort)
}
snapshot "$X" "$X/snap.pre"
mkdir -p "$X/pre"
cp -p "$HOME/.claude/settings.json" "$X/pre/home-settings.json"
cp -p "$HOME/proj/.claude/settings.json" "$X/pre/proj-settings.json"
before="$(files)"
grep -q "config.yaml" <<< "$before" || fail "the snapshot holds no Hermes file"

step() {
    local label="$1" out="$2" named
    if [ "$(files)" = "$before" ]; then row ok "$label: the user's Hermes files are unchanged"
    else row bad "$label: the user's Hermes files changed"; fi
    if grep -iE '^hermes |^systemctl .*hermes' "$calls"; then row bad "$label: a Hermes command or unit was called"
    else row ok "$label: no Hermes command or unit was called"; fi
    named="$(grep -i hermes "$out" | grep -v 'hermes-artifact-design')"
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

MUST_PASS=1
v_uninstall uninstall --purge-state
step uninstall "$X/un.out"

grep '^bad ' "$X/rows" | sed 's/^bad /FAIL: /'
echo "user-hermes-untouched: $(grep -c '^ok ' "$X/rows") ok, $(grep -c '^bad ' "$X/rows") failed"
! grep -q '^bad ' "$X/rows"
