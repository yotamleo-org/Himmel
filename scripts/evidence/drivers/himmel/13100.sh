#!/usr/bin/env bash
# evidence: A user can create and remove sector areas: the recommended list is only a start, so a user adds a custom area and removes a recommended one and every reader then sees the edited list, while a duplicate add, a blank name, a missing area and removing the last area are each refused and leave the stored list unchanged; an edit by an agent is refused too, names the command for the user and writes nothing.
# verify: feature
# not-shown: the live Jira Sector field options that setup creates from this list, which need a Jira site (https://support.atlassian.com/jira-cloud-administration/docs/edit-a-custom-fields-options/)
# mutate: scripts/jira/src/commands/sector-areas.ts::if (areas.some((a) => same(a, name))) throw new Error
# tools: bun
set -uo pipefail
export HIMMEL_SECRETS_KEYRING=off

# shellcheck source=../../../lib/prim.sh
. scripts/lib/prim.sh || exit 2
w="$(tmpdir)" || exit 2
trap 'rm -rf "$w"' EXIT

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

[ -f scripts/jira/src/commands/sector-areas.ts ] || fail "no sector areas module at this ref"

export HOME="$w/home"
mkdir -p "$HOME"
repo="$PWD"
person="$repo/scripts/himmelctl/test/fixtures/operator-proc-clean"
agent="$w/agent-proc"
cp -R "$person" "$agent" || exit 2
printf '{"CLAUDECODE":"1"}\n' > "$agent/environ.json" || exit 2
export HIMMELCTL_OPERATOR_PROC="$person" HIMMEL_PROVENANCE_DIR="$w/provenance" HIMMEL_CONFIG_AUDIT_ENV_FILE="$w/no.env" HIMMEL_POLICY_FOLLOWS_HOME=1

echo "1. add a custom area, remove a recommended one, then read the list back"
out="$(REPO="$repo" bun -e '
const m = await import(process.env.REPO + "/scripts/jira/src/commands/sector-areas.ts");
const { load } = await import(process.env.REPO + "/scripts/himmelctl/lib/luna-config.js");
const before = m.effectiveAreas();
m.addArea("  Billing ");
m.removeArea("visibility");
const after = m.effectiveAreas();
console.log("before " + before.length + " after " + after.length);
console.log("has Billing=" + after.includes("Billing") + " has Visibility=" + after.includes("Visibility"));
const stored = () => JSON.stringify(load().jira?.sectorAreas);
console.log("stored Billing=" + stored().includes("Billing"));
const refuse = (label, why, f) => {
  const kept = stored();
  try { f(); console.log(label + " accepted"); } catch (e) { console.log(label + (why.test(e.message) ? " refused" : " failed: " + e.message)); }
  console.log(label + (stored() === kept ? " unchanged" : " changed"));
};
refuse("duplicate", /already exists/, () => m.addArea("billing"));
refuse("blank", /blank/, () => m.addArea("   "));
refuse("missing", /no area/, () => m.removeArea("Nope"));
for (const a of m.effectiveAreas().slice(1)) m.removeArea(a);
refuse("last", /last area/, () => m.removeArea(m.effectiveAreas()[0]));
console.log("left " + m.effectiveAreas().length);
console.log("kept " + m.effectiveAreas().join(","));
' 2>&1)" || { printf '%s\n' "$out"; fail "the edit run ended with an error"; }
printf '%s\n' "$out"

echo "2. an agent tries to add an area"
by_agent="$(HIMMELCTL_OPERATOR_PROC="$agent" REPO="$repo" bun -e '
const m = await import(process.env.REPO + "/scripts/jira/src/commands/sector-areas.ts");
const { load } = await import(process.env.REPO + "/scripts/himmelctl/lib/luna-config.js");
const stored = () => JSON.stringify(load().jira?.sectorAreas);
const kept = stored();
try { m.addArea("Agents"); console.log("agent accepted"); } catch (e) { console.log(e.message.includes("jira sector areas add Agents") ? "agent refused" : "agent failed: " + e.message); }
console.log(stored() === kept ? "agent unchanged" : "agent changed");
' 2>&1)" || { printf '%s\n' "$by_agent"; fail "the agent run ended with an error"; }
printf '%s\n' "$by_agent"

echo "3. a second process reads the stored list"
later="$(REPO="$repo" bun -e '
const m = await import(process.env.REPO + "/scripts/jira/src/commands/sector-areas.ts");
console.log("later " + m.effectiveAreas().join(","));
' 2>&1)" || { printf '%s\n' "$later"; fail "the second process could not read the list"; }
printf '%s (read back)\n' "$later"

grep -qx 'before 9 after 9' <<< "$out" || fail "the list did not start as the nine recommended areas and end one added, one removed"
grep -qx 'has Billing=true has Visibility=false' <<< "$out" || fail "the edit is not visible to a reader"
grep -qx 'stored Billing=true' <<< "$out" || fail "the stored list does not hold the new area"
grep -qx 'duplicate refused' <<< "$out" || fail "a duplicate area was accepted"
grep -qx 'blank refused' <<< "$out" || fail "a blank area name was accepted"
grep -qx 'missing refused' <<< "$out" || fail "removing a missing area was accepted"
grep -qx 'last refused' <<< "$out" || fail "the last area could be removed"
for label in duplicate blank missing last; do
  grep -qx "$label unchanged" <<< "$out" || fail "the refused $label edit changed the stored list"
done
grep -qx 'agent refused' <<< "$by_agent" || fail "an agent's edit was not refused with the command to run"
grep -qx 'agent unchanged' <<< "$by_agent" || fail "an agent's edit changed the stored list"
grep -qx 'left 1' <<< "$out" || fail "the list did not end at one area"
kept="$(sed -n 's/^kept //p' <<< "$out")"
grep -qx "later $kept" <<< "$later" || fail "a second process does not see the stored list"
echo "EVIDENCE-CLAIM holds"
