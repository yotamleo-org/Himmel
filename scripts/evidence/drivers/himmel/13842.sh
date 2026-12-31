#!/usr/bin/env bash
# verify: feature
# evidence: a ticket whose text has a "Runs:" line is refused at Done until its text or a comment has a "Called by:" and a "Real run:" line, a ticket without that line closes as before, and a ticket whose description cannot be read is not refused; run by Bun (https://bun.com/docs/runtime) over the check that the transition command calls
# tools: bun
# mutate: scripts/jira/src/commands/runs-gate.ts::const missing =
# not-shown: a live Jira (https://developer.atlassian.com/cloud/jira/platform/rest/v3/), a stand-in answers the reads; and the transition command itself, whose call of the check is read in its source here
set -u
export HIMMEL_SECRETS_KEYRING=off

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

command -v bun >/dev/null 2>&1 || { echo "setup: no bun"; exit 2; }
[ -f scripts/jira/src/commands/runs-gate.ts ] || fail "nothing checks a ticket that says it runs"
grep -q 'await runsCheck(key, isDone(match), already || Boolean(options.guarded), req);' scripts/jira/src/commands/transition.ts || fail "the transition does not call the check"

js="$(cat <<'JS'
const { runsCheck } = await import(`${process.cwd()}/scripts/jira/src/commands/runs-gate.ts`);
const doc = (text) => ({ type: "doc", version: 1, content: text.split("\n").map((t) => ({ type: "paragraph", content: t ? [{ type: "text", text: t }] : [] })) });
async function close(text, comments = [], broken = false) {
  const req = async (_m, path) => {
    if (broken) throw new Error("no answer");
    if (path.includes("/comment")) return { comments: comments.map((c, i) => ({ id: String(i), body: doc(c) })), total: comments.length, startAt: 0, maxResults: 100 };
    return { fields: { description: doc(text) } };
  };
  try { await runsCheck("ACME-1", true, false, req); return "closes"; } catch (e) { return e.message.includes("stays open") ? "refused" : `error ${e.message}`; }
}
console.log([await close("Runs: the audit"), await close("Runs: the audit", ["Called by: crontab\nReal run: 3 rows"]), await close("Change a page."), await close("Runs: the audit", [], true)].join(" "));
JS
)"
got="$(bun -e "$js")" || fail "the check could not be run"
echo "$got"
[ "$got" = "refused closes closes closes" ] || fail "the check does not refuse exactly the ticket that has not run"
echo "EVIDENCE-CLAIM holds"
