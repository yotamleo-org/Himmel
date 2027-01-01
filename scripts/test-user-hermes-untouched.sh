#!/usr/bin/env bash
# Promise: install, status and doctor leave a user's Hermes and Obsidian as they are and do not name them; uninstall removes only the guard, hook entries and agent text an older himmel put into Hermes (the update: evidence driver 11934).
# Platform guard: bash 3.2+, git, jq, node.
# selector: names adopt.sh uninstall.sh himmel-doctor.sh bin.js unwire-hermes-guard.sh
# shellcheck disable=SC2034,SC2154
set -u
MACHINE_PATH="$PATH"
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
    command: bash $old/agent-hooks/mine.sh
  -
    matcher: lone dash
    command: bash $old/agent-hooks/mine.sh"
ours="  - matcher: .*
    command: '\"$old/hermes-agent/venv/bin/python\" \"$old/agent-hooks/parity_guard.py\"'
    timeout: 10
    fail_closed: true"
folded="  - command: '\"$old/hermes-agent/venv/bin/python\"
      \"$old/agent-hooks/parity_guard.py\"'
    fail_closed: true
    matcher: .*
    timeout: 10"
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
    printf '#!/bin/sh\nexit "%s{HERMES_RUNS:-1}"\n' '$' > "$d/pgrep"
    chmod 755 "$d/pgrep"
done

files() {
    (cd "$HOME" && find .hermes "$unit" .config/obsidian vault \( -type d -o -type l \) -print -o -type f -exec sha256sum {} + | sort
        sha256sum "$X/bin/hermes" "$X/bin/obsidian" "$X/probe-bin/hermes" "$X/probe-bin/obsidian")
}
snapshot "$X" "$X/snap.pre"
mkdir -p "$X/pre"
cp -p "$HOME/.claude/settings.json" "$X/pre/home-settings.json"
cp -p "$HOME/proj/.claude/settings.json" "$X/pre/proj-settings.json"
without_ours="$(files)"
configs ours
cp "$R/scripts/testdata/fixtures/hermes-parity-guard.py.txt" "$old/agent-hooks/parity_guard.py"
cp "$R/scripts/testdata/fixtures/himmel-agent.SOUL.md" "$old/profiles/himmel_agent/SOUL.md"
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
unwire() { env PATH="$X/bin:$PATH" bash "$R/scripts/lib/unwire-hermes-guard.sh" "$@"; }
if [ -z "$(unwire "$old" 2>&1)" ] && [ "$(files)" = "$without_ours" ]; then row ok "a Hermes without our parts: nothing said, nothing changed"
else row bad "a Hermes without our parts is touched or named"; fi
keeps() {
    local label="$1" text="$2" change="${3:-}" why="${4:-}" h="$X/case" g
    rm -rf -- "$h"; mkdir -p "$h/agent-hooks" "$h/profiles" "$X/elsewhere"
    g="$h/agent-hooks/parity_guard.py"
    cp "$R/scripts/testdata/fixtures/hermes-parity-guard.py.txt" "$g"
    printf '%s\n' "${text//@G@/$g}" > "$h/config.yaml"
    cp "$h/config.yaml" "$X/case.was"
    [ -z "$change" ] || "$change" "$h"
    cp "$g" "$X/case.guard"
    unwire "$h" > "$X/case.out" 2>&1
    if ! cmp -s "$g" "$X/case.guard"; then row bad "$label: the guard went"
    elif [ -z "$change" ] && ! cmp -s "$h/config.yaml" "$X/case.was"; then row bad "$label: the user's config changed"
    elif [ -n "$why" ] && ! grep -q "$why" "$X/case.out"; then row bad "$label: the output does not say why: $(tr '\n' ';' < "$X/case.out")"
    else row ok "$label: kept"; fi
}
our_block="hooks:
  pre_tool_call:
  - matcher: .*
    command: '\"/usr/bin/python3\" \"@G@\"'
    timeout: 10
    fail_closed: true"
edit_guard() { printf '# mine\n' >> "$1/agent-hooks/parity_guard.py"; }
link_guard() { mv "$1/agent-hooks/parity_guard.py" "$X/elsewhere/guard.py"; ln -s "$X/elsewhere/guard.py" "$1/agent-hooks/parity_guard.py"; }
link_folder() { rm -rf -- "$X/elsewhere/hooks"; mv "$1/agent-hooks" "$X/elsewhere/hooks"; ln -s "$X/elsewhere/hooks" "$1/agent-hooks"; }
link_profile() { cp "$1/config.yaml" "$X/elsewhere/config.yaml"; ln -s "$X/elsewhere" "$1/profiles/linked"; }
named='still names it'
keeps "a config in another layout" 'hooks: {pre_tool_call: [{command: "python3 @G@"}]}' "" "$named"
keeps "a user's hook that only copies the guard" "hooks:
  pre_tool_call:
  - command: cp @G@ /backup" "" "$named"
keeps "a hook that runs another copy" "hooks:
  pre_tool_call:
  - command: '\"/py\" \"/other/agent-hooks/parity_guard.py\"'" "" "$named"
for own in edit_guard link_guard link_folder; do
    keeps "a guard after $own of the user" "$our_block" "$own"
    if cmp -s "$X/case/config.yaml" "$X/case.was"; then row ok "the entry that runs a guard after $own: kept"
    else row bad "the entry that runs a guard after $own went"; fi
done
keeps "a linked profile that names the guard" "$our_block" link_profile "$named"
if cmp -s "$X/elsewhere/config.yaml" "$X/case.was"; then row ok "a config behind a linked folder is unchanged"
else row bad "a config behind a linked folder changed"; fi
keeps "an entry whose matcher the user anchored" "${our_block/matcher: /matcher: &shared }" "" "$named"
keeps "an entry with another timeout" "${our_block/timeout: 10/timeout: 60}" "" "$named"
keeps "an entry with another program" "${our_block/python3/my-wrapper}" "" "$named"
keeps "an entry under another event" "${our_block/pre_tool_call/post_tool_call}" "" "$named"

ends() {
    local label="$1" profile="$2" first="$3" second="$4" h="$X/case" cfg
    rm -rf -- "$h"; mkdir -p "$h/profiles/$profile"
    cfg="$h/profiles/$profile/config.yaml"
    printf 'hooks:\n  on_session_finalize:\n  - command: '"'"'"/node" "/a/scripts/hooks/run-hook-with-bash.js" --chain --lifecycle %s%s'"'"'\n    timeout: 20\n' "$first" "$second" > "$cfg"
    cp "$cfg" "$X/case.was"
    unwire "$h" > /dev/null 2>&1
    if cmp -s "$cfg" "$X/case.was"; then row ok "$label: kept"; else row bad "$label: the user's entry went"; fi
}
refresh='"/a/scripts/hooks/refresh-where-are-we-on-end.sh"' telegram=' "/a/scripts/hooks/telegram-session-end.sh"' elsewhere=' "/b/scripts/hooks/telegram-session-end.sh"'
ends "an end hook with one of the scripts" himmel_agent "$refresh" ""
ends "an end hook with scripts of two checkouts" himmel_agent "$refresh" "$elsewhere"
ends "both end hooks in a profile of the user" research "$refresh" "$telegram"

rm -rf -- "$X/case" "$X/real"
mkdir -p "$X/real/agent-hooks"
cp "$R/scripts/testdata/fixtures/hermes-parity-guard.py.txt" "$X/real/agent-hooks/parity_guard.py"
printf '%s\n' "${our_block//@G@/$X/case/agent-hooks/parity_guard.py}" > "$X/real/config.yaml"
cp "$X/real/config.yaml" "$X/case.was"
ln -s "$X/real" "$X/case"
unwire "$X/case" > "$X/case.out" 2>&1
if cmp -s "$X/real/config.yaml" "$X/case.was" && [ -f "$X/real/agent-hooks/parity_guard.py" ] && grep -q 'is a link' "$X/case.out"; then row ok "a Hermes folder that is a link: unchanged, and said so"
else row bad "a Hermes folder that is a link was changed"; fi
rm -f -- "$X/case"

HERMES_RUNS=0 keeps "a guard while Hermes runs" "$our_block" true 'Restart Hermes'
HERMES_RUNS=3 keeps "a guard when the search for Hermes fails" "$our_block" true 'Restart Hermes'
h="$X/noeol"
mkdir -p "$h"
printf 'hooks:\n  pre_tool_call:\n  - command: cp parity_guard.py /backup' > "$h/config.yaml"
cp "$h/config.yaml" "$X/case.was"
if [ -z "$(unwire "$h" 2>&1)" ] && cmp -s "$h/config.yaml" "$X/case.was"; then row ok "a config without a last line end and without our entry: nothing said, nothing changed"
else row bad "a config without a last line end was rewritten or named"; fi
printf 'hooks:\n  pre_tool_call:\n%s\nnote: |+\n  mine' "$(sed -n '3,$p' <<< "${our_block//@G@/$h/agent-hooks/parity_guard.py}")" > "$h/config.yaml"
printf 'note: |+\n  mine' > "$X/case.was"
unwire "$h" > /dev/null 2>&1
if cmp -s "$h/config.yaml" "$X/case.was"; then row ok "the user's last line without a line end stays so when our entry goes"
else row bad "the user's last line got a line end when our entry went"; fi
PATH="$MACHINE_PATH"
unwire() { bash "$R/scripts/lib/unwire-hermes-guard.sh" "$@"; }
if command -v pgrep >/dev/null 2>&1; then
    bash -c 'exec -a /x/hermes-agent/venv/bin/python bash -c "sleep 20; :"' >/dev/null 2>&1 &
    sleep 1
    kill -0 "$!" 2>/dev/null || row bad "the process that stands in for Hermes did not start"
    keeps "a guard while a real process of Hermes is there" "$our_block" true 'Restart Hermes'
    kill "$!"; wait "$!" 2>/dev/null
    if ! pgrep -u "$(id -u)" -f 'hermes_cli|/hermes-agent/' >/dev/null; then
        mkdir -p "$X/hermes/agent-hooks"
        cp "$R/scripts/testdata/fixtures/hermes-parity-guard.py.txt" "$X/hermes/agent-hooks/parity_guard.py"
        unwire "$X/hermes/" > /dev/null 2>&1
        if [ -f "$X/hermes/agent-hooks/parity_guard.py" ]; then row bad "a stopped Hermes in a folder named hermes counts as running"
        else row ok "a stopped Hermes in a folder named hermes does not count as running"; fi
    fi
fi

grep '^bad ' "$X/rows" | sed 's/^bad /FAIL: /'
echo "user-hermes-untouched: $(grep -c '^ok ' "$X/rows") ok, $(grep -c '^bad ' "$X/rows") failed"
! grep -q '^bad ' "$X/rows"
