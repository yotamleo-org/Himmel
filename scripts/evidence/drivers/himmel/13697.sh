#!/usr/bin/env bash
# evidence: of two release records written in one second the later one counts as later, whether or not its time carries milliseconds, both ways round (https://github.com/yotamleo-org/Himmel).
# verify: fix
# tools: bun
# mutate: scripts/jira/src/release/signer.ts::const stationAt = (at: string, s: SignerState)
# not-shown: the allowance, the order of the signer records and the declared version (https://github.com/yotamleo-org/Himmel/tree/main/scripts/jira/src/release), each with a row in its own test file, and the built copy of the tool.
set -u

cd "${EVIDENCE_REPO:-.}" || exit 2
# shellcheck disable=SC2016  # the ${} are the script's own
bun -e '
const second = "2026-11-02T00:00:05";
const ask = (mod, written, at) => {
  const row = { id: "ST", kind: "spec-signer", ts: written, decision: "1100", signer: "operator" };
  return mod.effectiveSigner("K-1", at, { records: [row], unreadable: null, issues: null }).signer;
};
let wrong = "";
try {
  const mod = await import(process.cwd() + "/scripts/jira/src/release/signer.ts");
  for (const [written, at, want] of [
    [`${second}Z`, `${second}.500Z`, "operator"],
    [`${second}.500Z`, `${second}Z`, "chief"],
    [`${second}.300Z`, `${second}.500Z`, "operator"],
    [`${second}.500Z`, `${second}.300Z`, "chief"],
  ]) {
    const got = ask(mod, written, at);
    console.log(`record of ${written}, asked for ${at}: ${got}`);
    if (got !== want) wrong ||= `a record of ${written} is put on the wrong side of ${at}`;
  }
} catch (e) {
  wrong = `no answer: ${e.message}`;
}
console.log(wrong ? `EVIDENCE-CLAIM fails: ${wrong}` : "EVIDENCE-CLAIM holds");
process.exit(wrong ? 1 : 0);
'
