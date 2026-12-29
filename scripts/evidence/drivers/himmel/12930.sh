#!/usr/bin/env bash
# evidence: a generated Codex auditor role is listed, names no Antigravity twin, has no Codex home of its own, turns its skill on by path in the shared home and launches read-only
# verify: feature
# mutate: scripts/codex/codex-profiles.sh::'{launchArgs:$a}'
# not-shown: the live T3 launch on the VM, still owed (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

repo="$(cd "${EVIDENCE_REPO:-.}" && pwd)" || fail "no checkout"
w="$(mktemp -d "${TMPDIR:?}/ev-12930.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || fail "cannot resolve the scratch directory"
t="$w/tree"
mkdir -p "$t/scripts/codex" "$t/scripts/t3/lib" "$t/scripts/lib" "$t/scripts/lanes" "$w/home" || fail "no scratch tree"
copy() { cp "$repo/$1" "$t/$1" || fail "cannot copy $1"; }
for f in scripts/chokepoints.json scripts/codex/codex-profiles.sh scripts/codex/codex-profiles.json scripts/t3/antigravity-profiles.json scripts/lanes/plugin-profiles.json; do
    copy "$f"
done
cp -R "$repo/scripts/lib/." "$t/scripts/lib" || fail "cannot copy scripts/lib"
[ ! -f "$repo/scripts/t3/lib/profile-skills.sh" ] || copy scripts/t3/lib/profile-skills.sh
[ ! -f "$repo/scripts/codex/profile-config.py" ] || copy scripts/codex/profile-config.py
cp -R "$repo/scripts/codex/profile-skills" "$t/scripts/codex" || fail "cannot copy the local skills"
export HOME="$w/home" CODEX_HOME="$w/codex" T3CODE_HOME="$w/t3"
cd "$t" || fail "no scratch tree"
step() { "$@" >"$w/out" 2>"$w/err" || { sed "s|$w|scratch|g" "$w/err"; echo "(end of stderr)"; fail "$2 exited non-zero"; }; }

echo "1. codex-profiles.sh --list"
step bash scripts/codex/codex-profiles.sh --list
while read -r name; do echo "  profile: $name;"; done <"$w/out"
grep -qx auditor "$w/out" || fail "no generated Codex auditor profile"

echo "2. the auditor entry names no Antigravity profile"
jq -e '.profiles.auditor | .generated == true and (has("fromAgy") | not)' scripts/codex/codex-profiles.json >/dev/null || fail "the auditor entry is not a generated entry without fromAgy"
echo "  generated, no fromAgy;"

echo "3. codex-profiles.sh --instance auditor"
step bash scripts/codex/codex-profiles.sh --instance auditor
args="$(jq -er 'select(keys == ["launchArgs"]) | .launchArgs' "$w/out")" || fail "expected launchArgs alone"
shared="$CODEX_HOME/skills/himmel-roles" skill=gpt-prompting
case "$args" in *"{path=\"$shared/$skill/SKILL.md\",enabled=true}"*) ;; *) fail "launch arguments do not enable the auditor skill by path" ;; esac
echo "  launch arguments enable $skill under the shared Codex home;"
case "$args" in *'sandbox_mode="read-only"'*) ;; *) fail "the auditor instance is not read-only" ;; esac
echo "  launch arguments set the read-only sandbox;"

echo "EVIDENCE-CLAIM holds"
