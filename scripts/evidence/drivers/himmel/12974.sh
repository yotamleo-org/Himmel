#!/usr/bin/env bash
# evidence: A frozen-version proposal stays a proposal that queues an INTAKE, and an agent session cannot add the operator-directed label without the operator's verified words (https://github.com/yotamleo-org/Himmel).
# verify: guard
# mutate: scripts/jira/src/release/filing-rules.ts::return `the operator-directed label
# tools: bun
# not-shown: https://github.com/yotamleo-org/Himmel
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/jira/src/release/filing-rules.ts ] || fail "no filing rules at this ref"

echo "1. the rule that places a --proposed-version for a frozen current, and the label guard"
out="$(bun -e '
import * as m from "./scripts/jira/src/release/filing-rules.ts";
const rel = { current: "v1.1.3", versions: ["v1.1.3", "v1.1.4"], frozen: true };
const t = m.ticketFromCreate({ priority: "", labels: [], type: "Task", proposedVersion: "v1.1.3" });
const p = m.placeByRules(t, rel);
console.log("frozen proposal rule=" + p?.rule + " propose=" + p?.propose + " target=" + p?.target);
const g = m.operatorDirectedRefusal;
const agent = m.agentSession({ CLAUDECODE: "1" }, () => null);
const cleared = m.agentSession({}, () => "1");
const human = m.agentSession({}, () => null);
console.log("agent self-tag refused=" + (typeof g === "function" && g("x,operator-directed", false, "create", agent) !== undefined));
console.log("agent with CLAUDECODE cleared refused=" + (typeof g === "function" && g("operator-directed", false, "create", cleared) !== undefined));
console.log("agent verified path refused=" + (typeof g === "function" && g("operator-directed", true, "create", agent) !== undefined));
console.log("human shell refused=" + (typeof g === "function" && g("operator-directed", false, "create", human) !== undefined));
console.log("agent plain label refused=" + (typeof g === "function" && g("a,b", false, "create", agent) !== undefined));
' 2>&1)"
probe_rc=$?
printf '%s\n' "$out"
[ "$probe_rc" -eq 0 ] || fail "the bun probe exited $probe_rc"

grep -qx 'frozen proposal rule=V propose=v1.1.3 target=null' <<< "$out" || fail "a frozen-version proposal is not kept as a proposal"
grep -qx 'agent self-tag refused=true' <<< "$out" || fail "an agent session can self-tag operator-directed"
grep -qx 'agent with CLAUDECODE cleared refused=true' <<< "$out" || fail "an agent session clears CLAUDECODE to self-tag operator-directed"
grep -qx 'agent verified path refused=false' <<< "$out" || fail "the verified operator path is refused"
grep -qx 'human shell refused=false' <<< "$out" || fail "a human shell is refused"
grep -qx 'agent plain label refused=false' <<< "$out" || fail "an ordinary label is refused"
echo "EVIDENCE-CLAIM holds"
exit 0
