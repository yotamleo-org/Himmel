#!/usr/bin/env bash
# evidence: A user can create and remove sector areas: the recommended list is only a start, so a user adds a custom area and removes a recommended one and every reader then sees the edited list, while a duplicate add, a blank name, a missing area and removing the last area are each refused and leave the stored list unchanged.
# not-shown: the live Jira Sector field options that setup creates from this list, which need a Jira site (https://support.atlassian.com/jira-cloud-administration/docs/edit-a-custom-fields-options/)
# mutate: scripts/jira/src/commands/sector-areas.ts::if (areas.some((a) => same(a, name))) throw new Error
# tools: bun
set -uo pipefail

# shellcheck source=../../../lib/prim.sh
. scripts/lib/prim.sh || exit 2
w="$(tmpdir)" || exit 2
trap 'rm -rf "$w"' EXIT

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

[ -f scripts/jira/src/commands/sector-areas.ts ] || fail "no sector areas module at this ref"

export HOME="$w/home"
mkdir -p "$HOME"
repo="$PWD"

echo "1. add a custom area, remove a recommended one, then read the list back"
out="$(REPO="$repo" bun -e '
const m = await import(process.env.REPO + "/scripts/jira/src/commands/sector-areas.ts");
const before = m.effectiveAreas();
m.addArea("  Billing ");
m.removeArea("visibility");
const after = m.effectiveAreas();
console.log("before " + before.length + " after " + after.length);
console.log("has Billing=" + after.includes("Billing") + " has Visibility=" + after.includes("Visibility"));
const refuse = (label, f) => { try { f(); console.log(label + " accepted"); } catch (e) { console.log(label + " refused"); } };
refuse("duplicate", () => m.addArea("billing"));
refuse("blank", () => m.addArea("   "));
refuse("missing", () => m.removeArea("Nope"));
for (const a of m.effectiveAreas().slice(1)) m.removeArea(a);
refuse("last", () => m.removeArea(m.effectiveAreas()[0]));
console.log("left " + m.effectiveAreas().length);
' 2>&1)"
printf '%s\n' "$out"

grep -qx 'before 9 after 9' <<< "$out" || fail "the list did not start as the nine recommended areas and end one added, one removed"
grep -qx 'has Billing=true has Visibility=false' <<< "$out" || fail "the edit is not visible to a reader"
grep -qx 'duplicate refused' <<< "$out" || fail "a duplicate area was accepted"
grep -qx 'blank refused' <<< "$out" || fail "a blank area name was accepted"
grep -qx 'missing refused' <<< "$out" || fail "removing a missing area was accepted"
grep -qx 'last refused' <<< "$out" || fail "the last area could be removed"
grep -qx 'left 1' <<< "$out" || fail "a refused edit changed the stored list"
echo "EVIDENCE-CLAIM holds"
