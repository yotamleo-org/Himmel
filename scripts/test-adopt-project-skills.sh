#!/usr/bin/env bash
# test-adopt-project-skills.sh: a project install brings the skill chief with its role texts.
# Promise: after a project install every agent finds the skill in the project and nowhere in the home folder, the four older skills of ours go, a skill of the user stays, and an uninstall leaves only the user's own.
set -u
# shellcheck source=tests/testlib-adopt-sequences.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/tests/testlib-adopt-sequences.sh"

BAD=0
ok() { echo "PASS $1"; }
bad() { echo "FAIL $1"; BAD=1; }
same() { if cmp -s "$1" "$2"; then ok "$3"; else bad "$3"; fi; }
FILES="chief/SKILL.md chief/roles/builder.md chief/roles/reader.md chief/roles/judge.md chief/roles/helper.md chief/roles/designer.md"
OURS="$R/templates/project-skills"

X="$(mktemp -d "$TMP/skills.XXXXXX")" || exit 1
new_fixture "$X" || fail "fixture setup failed"
P="$X/home/proj"
if ! { git -C "$P" config user.email t@t && git -C "$P" config user.name t; }; then fail "fixture git settings"; fi
mkdir -p "$P/.agents/skills/judge" "$P/.agents/skills/chief/roles" "$P/.claude/skills/lead" "$P/.claude/skills/reader" "$P/.agents/skills/worker" || fail "fixture folders"
cp "$R/.claude/agents/judge.md" "$P/.agents/skills/judge/SKILL.md" || fail "fixture skill"
cp "$R/.claude/agents/judge.md" "$P/.agents/skills/chief/roles/judge.md" || fail "fixture role"
for s in .claude/skills/lead .agents/skills/worker .claude/skills/reader; do echo 'an older skill of ours' > "$P/$s/SKILL.md" || fail "fixture of the older skills"; done
cp "$P/.agents/skills/judge/SKILL.md" "$X/mine"
if ! { git -C "$P" add -A && git -C "$P" commit -q -m fixture; }; then fail "fixture commit"; fi
[ -e "$X/bin/node" ] || ln -s "$REALNODE" "$X/bin/node" || fail "fixture node"
[ -e "$X/bin/npm" ] || { printf '#!/bin/sh\nexit 0\n' > "$X/bin/npm" && chmod 755 "$X/bin/npm"; } || fail "fixture npm"
fixture_env

install_it() {
  ( cd "$P" && bash "$R/scripts/adopt.sh" --profile core --scope project --target "$P" "$@" </dev/null ) > "$X/adopt.out" 2>&1 \
    || fail "install: $(tail -n 4 "$X/adopt.out")"
}

install_it
same "$P/.claude/skills/lead/SKILL.md" "$P/.agents/skills/worker/SKILL.md" "without a record of an install they count as the user's own"
ledger="$(find "$X/home" -name provenance.jsonl)"
sum_of() { ( cd "$P" && bash -c '. "$1/scripts/lib/provenance.sh" && prov_sha_file "$2"' _ "$R" "$1" ); }
older_sum="$(sum_of .claude/skills/lead/SKILL.md)"
if ! { jq -c '., (select((.path // "") | endswith("/.claude/skills/chief/SKILL.md")) | (.path | rtrimstr(".claude/skills/chief/SKILL.md")) as $p
  | (".claude/skills/lead", ".agents/skills/worker", ".claude/skills/reader") as $s | .path = "\($p)\($s)/SKILL.md" | .post.sha = $sum)' --arg sum "$older_sum" "$ledger" > "$X/ledger" \
  && cp "$X/ledger" "$ledger"; }; then fail "fixture record of the older install"; fi
echo 'a line of the user' >> "$P/.claude/skills/reader/SKILL.md"
cp "$P/.claude/skills/reader/SKILL.md" "$X/old-edited"
install_it --dry-run
if [ -e "$P/.claude/skills/lead/SKILL.md" ] && grep -q 'would take out .claude/skills/lead/SKILL.md' "$X/adopt.out" && ! grep -q '  took out' "$X/adopt.out"; then ok "a dry run only says what would go"; else bad "a dry run says that an older skill is gone, or takes it out"; fi
install_it --commit-install
if [ ! -e "$P/.claude/skills/lead" ] && [ ! -e "$P/.agents/skills/worker" ]; then ok "the older skills of ours are gone"; else bad "an older skill of ours is still there"; fi
if grep -q 'took out .claude/skills/lead/SKILL.md' "$X/adopt.out"; then ok "the install says what it took out"; else bad "the install is silent about the older skill"; fi
same "$X/old-edited" "$P/.claude/skills/reader/SKILL.md" "an older skill of ours that the user changed stays"
if grep -q 'kept .claude/skills/reader/SKILL.md: you changed it' "$X/adopt.out"; then ok "the install says that Himmel no longer uses it"; else bad "the install is silent about the changed older skill"; fi
for s in $FILES; do
  same "$OURS/$s" "$P/.claude/skills/$s" "$s is where Claude Code and Grok Build look"
  [ "$s" = chief/roles/judge.md ] || same "$OURS/$s" "$P/.agents/skills/$s" "$s is where Codex and Antigravity look"
done
same "$X/mine" "$P/.agents/skills/chief/roles/judge.md" "the user's own file of the same name stays"
same "$X/mine" "$P/.agents/skills/judge/SKILL.md" "the user's own skill with the name of an older one of ours stays"
for place in .claude .agents; do
  chief="$P/$place/skills/chief/SKILL.md"
  if [[ "$(grep '^description:' "$chief")" == *"while I am away"* ]] && grep -q '^## While the user is away$' "$chief" && grep -q 'himmelctl ticket list' "$chief"; then ok "$place: the chief covers the time the user is away"; else bad "$place: the chief does not cover the time the user is away"; fi
done
if grep -q 'kept .agents/skills/chief/roles/judge.md: it is your own' "$X/adopt.out"; then ok "the install says that it kept it"; else bad "the install does not say that it kept the user's file"; fi
found="$(cd "$X/home" && find . -path ./proj -prune -o -path '*/skills/*' -name '*.md' -print | grep -E '/(chief|lead|worker|reader|judge)/')"
if [ -z "$found" ]; then ok "nothing is placed in the home folder"; else bad "in the home folder: $found"; fi
open="$(git -C "$P" status --porcelain -- .claude/skills .agents/skills)"
if [ "$open" = " M .claude/skills/reader/SKILL.md" ]; then ok "the install commit holds the new skill, and that the older ones are gone, and leaves the one the user changed to the user"; else bad "not committed: $open"; fi

printf 'an older text\n<!-- placed by the Himmel install; a new install replaces this file -->\n' > "$P/.claude/skills/chief/SKILL.md"
older_sum="$(sum_of .claude/skills/chief/SKILL.md)"
if ! { jq -c --arg s "$older_sum" 'if ((.path // "") | endswith("/.claude/skills/chief/SKILL.md")) then .post.sha = $s else . end' "$ledger" > "$X/ledger" && cp "$X/ledger" "$ledger"; }; then fail "fixture ledger"; fi
echo 'a line of the user' >> "$P/.agents/skills/chief/roles/builder.md"
cp "$P/.agents/skills/chief/roles/builder.md" "$X/edited"
install_it
same "$OURS/chief/SKILL.md" "$P/.claude/skills/chief/SKILL.md" "a new install replaces an older skill of ours"
same "$X/edited" "$P/.agents/skills/chief/roles/builder.md" "a skill of ours that the user changed stays"
if grep -q 'kept .agents/skills/chief/roles/builder.md: it is your own or you changed it' "$X/adopt.out"; then ok "the install says so"; else bad "the install does not say that it kept the changed skill"; fi

( cd "$P" && env HOME="$X/home" HIMMEL_UNINSTALL_REAL_HOME=1 bash "$R/scripts/uninstall.sh" --yes --skip-tasks </dev/null ) > "$X/un.out" 2>&1 || bad "uninstall: $(tail -n 4 "$X/un.out")"
left="$(cd "$P" && find .claude/skills .agents/skills -type f | sort | tr '\n' ' ')"
if [ "$left" = ".agents/skills/chief/roles/builder.md .agents/skills/chief/roles/judge.md .agents/skills/judge/SKILL.md .claude/skills/reader/SKILL.md " ]; then ok "the uninstall leaves only the user's own files and the ones the user changed"; else bad "left after the uninstall: $left"; fi
same "$X/edited" "$P/.agents/skills/chief/roles/builder.md" "the changed file is unchanged after the uninstall"
same "$X/mine" "$P/.agents/skills/judge/SKILL.md" "the user's own skill is unchanged after the uninstall"

H="$X/old-himmel"
mkdir -p "$H/templates/project-skills/lead" "$X/mate/.claude/skills/lead" || fail "fixture of the older Himmel"
for text in 'the first text' 'the text of today'; do
  echo "$text" > "$H/templates/project-skills/lead/SKILL.md"
  [ -d "$H/.git" ] || git -C "$H" init -q -b main || fail "fixture of the older Himmel"
  if ! { git -C "$H" add -A && git -C "$H" -c user.email=t@t -c user.name=t commit -q -m "$text"; }; then fail "fixture of the older Himmel"; fi
done
{
  printf 'recorded_sha() { return 1; }\n'
  sed -n '/^project_skill_path() /p; /^project_skill_source() /p; /^himmel_had_skill_text() {/,/^}/p; /^skill_as_himmel_wrote_it() {/,/^}/p' "$R/scripts/adopt.sh"
  printf 'skill_as_himmel_wrote_it .claude/skills/lead/SKILL.md\n'
} > "$X/known.sh"
known() { TARGET="$X/mate" HIMMEL_ROOT="$H" bash "$X/known.sh"; }
echo 'the first text' > "$X/mate/.claude/skills/lead/SKILL.md"
if known; then ok "an older skill of ours is known on a computer without a record of the install"; else bad "an older skill of ours counts as the user's own on a computer without a record"; fi
echo 'a text of the user' > "$X/mate/.claude/skills/lead/SKILL.md"
if known; then bad "a text that Himmel never had counts as ours"; else ok "a text that Himmel never had is the user's own"; fi

P="$X/home/ignores"
if ! { mkdir "$P" && git -C "$P" init -q -b main && git -C "$P" config user.email t@t && git -C "$P" config user.name t && echo '.agents/skills/' > "$P/.gitignore" \
  && git -C "$P" add -A && git -C "$P" commit -q -m fixture; }; then fail "fixture of the project that ignores .agents"; fi
install_it --commit-install
if git -C "$P" cat-file -e HEAD:.claude/skills/chief/SKILL.md 2>/dev/null && ! git -C "$P" cat-file -e HEAD:.agents/skills/chief/SKILL.md 2>/dev/null; then ok "a folder that Git ignores does not stop the install commit"
else bad "the install commit of a project that ignores .agents/skills: $(tail -n 5 "$X/adopt.out")"; fi
if grep -q 'Git ignores these skills in this project' "$X/adopt.out"; then ok "the install names the skills that stay out of it"; else bad "the install is silent about the ignored skills"; fi

linked() {
  P="$X/home/$1"
  if ! { mkdir -p "$P/.claude/skills" "$P/.agents" "$X/shared" && git -C "$P" init -q -b main && git -C "$P" config user.email t@t && git -C "$P" config user.name t \
    && ln -s "$2" "$P/.agents/skills" && git -C "$P" add -A && git -C "$P" commit -q -m fixture; }; then fail "fixture of the project $1"; fi
  install_it --commit-install
  if git -C "$P" cat-file -e HEAD:.claude/skills/chief/SKILL.md 2>/dev/null && [ -L "$P/.agents/skills" ]; then ok "$1: the install is committed and the link stays"
  else bad "$1: $(tail -n 5 "$X/adopt.out")"; fi
  if grep -q "$3" "$X/adopt.out"; then ok "$1: the install says what it did"; else bad "$1: the install is silent about the link"; fi
}
linked one-folder ../.claude/skills "If it leads to .claude/skills, the agents find them there"
linked shared-folder "$X/shared" "no skills placed through the link .agents/skills"
if [ -z "$(ls -A "$X/shared")" ]; then ok "nothing is written into a folder outside the project"; else bad "written outside the project"; fi
exit "$BAD"
