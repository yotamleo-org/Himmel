#!/usr/bin/env bash
# evidence: The ticket check refuses a Proof line that asks for a Claude sign-in on a test machine, and accepts the same draft when the line says there is none.
# verify: feature
# mutate: marketplace/plugins/himmel-ops/scripts/ticket-policy.mjs::  return lines.some((l) => l.split
# not-shown: the real Jira create, where the same body rules run before the issue is filed (https://developer.atlassian.com/cloud/jira/platform/rest/v3/intro/)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f marketplace/plugins/himmel-ops/scripts/ticket-policy.mjs ] || fail "no checkout"

out="$(node --input-type=module - <<'EOS'
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
const { validateTicketBody } = await import(pathToFileURL(resolve('marketplace/plugins/himmel-ops/scripts/ticket-policy.mjs')).href);
const draft = (proof) => ['## Impact', 'Anyone filing a ticket sees what is missing.', '## What', 'Check a draft.', '## Why', 'Late failures.',
  '## Plan', '1. Write it.', '## DoD', '- A draft is checked.', '## Proof', proof, '## Agent detail', 'One script.'].join('\n');
for (const [name, proof] of [['asks', 'Run claude auth login on the test VM, then the suite.'], ['says-none', 'One session on the test VM with no Claude sign-in.']]) {
  const r = validateTicketBody({ format: 'markdown', body: draft(proof) }, { issueType: 'Task', labels: ['standalone'] });
  console.log(`${name}: ${r.valid ? 'accepted' : 'refused'} ${r.diagnostics.map((d) => d.rule).join(',')}`.trim());
}
EOS
)" || fail "the check did not run"
printf '%s\n' "$out"

case "$out" in *"says-none: accepted"*) ;; *) fail "control: the draft with no sign-in was not accepted" ;; esac
case "$out" in *"asks: refused machine.signin"*) ;; *) fail "the draft that asks for a sign-in was not refused" ;; esac
echo "EVIDENCE-CLAIM holds"
