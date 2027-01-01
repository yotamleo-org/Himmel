#!/usr/bin/env bash
# test-adopt-project-skills.sh: a project install brings the skills lead, worker, reader and judge.
# Promise: after a project install every agent finds the four skills in the project and nowhere in the home folder, a skill of the user stays, and an uninstall leaves only the user's own.
set -u
# shellcheck source=tests/testlib-adopt-sequences.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/tests/testlib-adopt-sequences.sh"

BAD=0
ok() { echo "PASS $1"; }
bad() { echo "FAIL $1"; BAD=1; }
same() { if cmp -s "$1" "$2"; then ok "$3"; else bad "$3"; fi; }
SKILLS="lead worker reader judge"
OURS="$R/templates/project-skills"

X="$(mktemp -d "$TMP/skills.XXXXXX")" || exit 1
new_fixture "$X" || fail "fixture setup failed"
P="$X/home/proj"
if ! { git -C "$P" config user.email t@t && git -C "$P" config user.name t; }; then fail "fixture git settings"; fi
mkdir -p "$P/.agents/skills/judge"
printf -- '---\nname: judge\ndescription: mine\n---\nmy own judge\n' > "$P/.agents/skills/judge/SKILL.md"
cp "$P/.agents/skills/judge/SKILL.md" "$X/mine"
if ! { git -C "$P" add -A && git -C "$P" commit -q -m fixture; }; then fail "fixture commit"; fi
[ -e "$X/bin/node" ] || ln -s "$REALNODE" "$X/bin/node" || fail "fixture node"
[ -e "$X/bin/npm" ] || { printf '#!/bin/sh\nexit 0\n' > "$X/bin/npm" && chmod 755 "$X/bin/npm"; } || fail "fixture npm"
fixture_env

install_it() {
  ( cd "$P" && bash "$R/scripts/adopt.sh" --profile core --scope project --target "$P" "$@" </dev/null ) > "$X/adopt.out" 2>&1 \
    || fail "install: $(tail -n 4 "$X/adopt.out")"
}

install_it --commit-install
for s in $SKILLS; do
  same "$OURS/$s/SKILL.md" "$P/.claude/skills/$s/SKILL.md" "$s is where Claude Code and Grok Build look"
  [ "$s" = judge ] || same "$OURS/$s/SKILL.md" "$P/.agents/skills/$s/SKILL.md" "$s is where Codex and Antigravity look"
done
same "$X/mine" "$P/.agents/skills/judge/SKILL.md" "the user's own skill of the same name stays"
if grep -q 'kept .agents/skills/judge/SKILL.md: it is your own' "$X/adopt.out"; then ok "the install says that it kept it"; else bad "the install does not say that it kept the user's skill"; fi
found="$(cd "$X/home" && find . -path ./proj -prune -o -name SKILL.md -print | sed -n '/\/\(lead\|worker\|reader\|judge\)\//p')"
if [ -z "$found" ]; then ok "nothing is placed in the home folder"; else bad "in the home folder: $found"; fi
open="$(git -C "$P" status --porcelain -- .claude/skills .agents/skills)"
if [ -z "$open" ]; then ok "the install commit holds the skills"; else bad "not committed: $open"; fi

printf 'an older text\n<!-- placed by the Himmel install; a new install replaces this file -->\n' > "$P/.claude/skills/lead/SKILL.md"
cp "$P/.claude/skills/lead/SKILL.md" "$X/older"
install_it
same "$OURS/lead/SKILL.md" "$P/.claude/skills/lead/SKILL.md" "a new install replaces a changed skill of ours"

( cd "$P" && env HOME="$X/home" HIMMEL_UNINSTALL_REAL_HOME=1 bash "$R/scripts/uninstall.sh" --yes --skip-tasks </dev/null ) > "$X/un.out" 2>&1 || bad "uninstall: $(tail -n 4 "$X/un.out")"
left="$(cd "$P" && find . -path ./.git -prune -o -name SKILL.md -print | sort | tr '\n' ' ')"
if [ "$left" = "./.agents/skills/judge/SKILL.md ./.claude/skills/lead/SKILL.md " ]; then ok "the uninstall leaves only the user's own skill and the text somebody else had written"; else bad "left after the uninstall: $left"; fi
same "$X/older" "$P/.claude/skills/lead/SKILL.md" "the uninstall gives back the text that the install had replaced"
same "$X/mine" "$P/.agents/skills/judge/SKILL.md" "the user's own skill is unchanged after the uninstall"
exit "$BAD"
