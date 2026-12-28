#!/usr/bin/env bash
# evidence: a Codex profile skill that holds only the empty .in_use dir Claude Code adds is not drift: --check prints OK and --apply leaves it UNCHANGED, while a real file difference beside it still fails the check.
# not-shown: the live shared Codex skill folders on the station and the Mac mini (the fixture is one profile built the same way)
# mutate: scripts/codex/codex-profiles.sh::SKILL_DIFF_SKIP=(-x .in_use)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
cp_sh="$PWD/scripts/codex/codex-profiles.sh"
[ -f "$cp_sh" ] || fail "no codex-profiles.sh"
w="$(mktemp -d "${TMPDIR:?}/ev-12983.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || fail "cannot resolve the scratch directory"

export HOME="$w/u" CODEX_HOME="$w/u/.codex"
pl="$HOME/.claude/plugins"
mkdir -p "$pl" "$CODEX_HOME/skills" "$w/plug/a/skills/a1"
printf -- '---\nname: a1\ndescription: x\n---\n# skill\n' > "$w/plug/a/skills/a1/SKILL.md"
printf '{}\n' > "$pl/known_marketplaces.json"
jq -n --arg p "$w/plug/a" '{version:2,plugins:{"a@mp":[{scope:"user",installPath:$p,version:"1"}]}}' > "$pl/installed_plugins.json"
printf '{"profiles":{"design":{"enable":["a@mp"]}}}\n' > "$w/plugin-profiles.json"
printf '{"profiles":{"design":{"fromProfiles":["design"],"resolve":"addon"}}}\n' > "$w/agy.json"
printf '{"profiles":{"design":{"fromAgy":"design","localSkills":[]}}}\n' > "$w/codex.json"
export T3_CP_REGISTRY="$w/codex.json" T3_AP_REGISTRY="$w/agy.json" T3_AP_PLUGIN_PROFILES="$w/plugin-profiles.json"
export HIMMEL_CODEX_PROFILE_ROOT="$w/profiles" T3CODE_HOME="$w/t3" HIMMEL_AGY_SKILL_CACHE="$w/cache"
shared="$CODEX_HOME/skills/himmel-roles"
skill="$shared/a1"

bash "$cp_sh" --apply --profile design >/dev/null 2>&1 || fail "setup: apply did not succeed"
[ -f "$skill/SKILL.md" ] || fail "setup: apply did not write the skill"

mkdir "$skill/.in_use"
out="$(bash "$cp_sh" --check --profile design 2>&1)"; rc=$?
echo "1. check with an empty .in_use dir in the skill -> rc $rc: $out"
[ "$rc:$out" = "0:OK codex_design" ] || fail "the .in_use dir was reported as drift"

out="$(bash "$cp_sh" --apply --profile design 2>&1)"
echo "2. apply with the .in_use dir -> $(grep -F "$shared" <<<"$out" | sed "s|$w/||")"
grep -qxF "UNCHANGED $shared" <<<"$out" || fail "apply rewrote a skill that only gained an .in_use dir"

printf 'edited\n' >> "$skill/SKILL.md"
out="$(bash "$cp_sh" --check --profile design 2>&1)"; rc=$?
echo "3. control: a real edit beside the .in_use dir -> rc $rc: $out"
[ "$rc" = 1 ] || fail "a real file difference was not reported as drift"

echo "EVIDENCE-CLAIM holds"
