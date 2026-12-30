#!/usr/bin/env bash
# evidence: under always-operator the signer-check answer for an unmarked key is the operator, policy:always-operator
# tools: bun
# mutate: scripts/jira/src/release/signer.ts::if (e.signer === 'chief' && p.value === 'always-operator') return { signer: 'operator', governing: 'policy:always-operator' };
set -u
# not-shown: the config.json read and the CLI wiring, proven by https://github.com/yotamleo-org/Himmel/blob/main/scripts/lib/test-policy.sh and scripts/jira/src/commands/release.test.ts

# shellcheck disable=SC2016  # the ${} are the script's own
bun -e '
const mod = await import(process.cwd() + "/scripts/jira/src/release/signer.ts");
const state = { records: [], unreadable: null, issues: null };
const e = mod.effectiveSigner("K-1", "2026-12-17T00:00:00.000Z", state);
const a = mod.policySigner ? mod.policySigner(e, { value: "always-operator", layer: "evidence" }) : e;
const line = `SIGNER K-1 ${a.signer} ${typeof a.governing === "string" ? a.governing : a.governing.id}`;
console.log(line);
const ok = line === "SIGNER K-1 operator policy:always-operator";
console.log(ok ? "EVIDENCE-CLAIM holds" : "EVIDENCE-CLAIM fails: an unmarked key still signs as the chief");
process.exit(ok ? 0 : 1);
'
