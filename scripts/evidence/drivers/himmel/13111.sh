#!/usr/bin/env bash
# evidence: lean-skills carries superpowers 7.1.0 with every recorded himmel deviation still in place, and minerva names the two overrides of 7.1.0's new brainstorming shortcuts.
# verify: fix
# mutate: scripts/upstreams.json::"synced_base": "7.1.0",
# not-shown: a live Claude session reading the vendored skills, and the upstream release diff, which needs the network (https://github.com/obra/superpowers/releases/tag/v7.1.0)
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
mp=marketplace/plugins
ho=$mp/himmel-ops
ls=$mp/lean-skills
sk=$ho/skills
m=$sk/minerva/SKILL.md
v=$ls/VENDORED.md
h=$ls/hooks
t=$h/test-note-superpowers-prefix.sh
[ -f "$m" ] && [ -f "$v" ] && [ -f "$t" ] || { echo "setup: $m, $v or $t absent"; exit 2; }

echo "1. the pinned release"
python3 -I -c 'import json,sys; r=[x for x in json.load(open(sys.argv[1]))["entries"] if x["name"]=="superpowers-skills"]; sys.exit(0 if r and r[0].get("synced_base")=="7.1.0" else 1)' scripts/upstreams.json || fail "upstreams.json superpowers-skills row is not at 7.1.0"
at=@; grep -q "^vendored_from=obra/superpowers${at}7.1.0 " "$v" || fail "VENDORED.md does not name 7.1.0"
grep -q 'superpowers-skills   obra/superpowers      synced_base 7.1.0' "$v" || fail "VENDORED.md row not at 7.1.0"
echo "   VENDORED.md and upstreams.json both at 7.1.0"

echo "2. the minerva overrides"
grep -q "Ignore superpowers 7.1.0's brainstorming shortcuts" "$m" || fail "minerva does not ignore the 7.1.0 shortcuts"
grep -q 'a change you showed' "$m" || fail "minerva does not name the shown-whole shortcut"
grep -q "wins over superpowers 7.1.0's \"state your reading of the why\"" "$m" || fail "minerva does not keep round 1 asks why"

echo "3. the deviation checks and the new 7.1.0 file"
sdd=$ls/skills/subagent-driven-development; [ -f "$sdd/references/branch-guard.md" ] || fail "branch-guard.md missing"
out="$(bash "$t" 2>&1)"; rc=$?
printf '%s\n' "$out" | tail -3
[ "$rc" -eq 0 ] || fail "the deviation suite exited $rc"
grep -q 'ALL PASS' <<< "$out" || fail "the deviation suite did not print ALL PASS"

echo 'EVIDENCE-CLAIM holds'
