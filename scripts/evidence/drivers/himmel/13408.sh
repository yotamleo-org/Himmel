#!/usr/bin/env bash
# evidence: The VM scripts know himmel-or-1 on ssh port 2239 and leave an unregistered name unknown; the ticket check warns on a Proof line that asks for a Claude sign-in on a test machine, quotes it and still accepts the draft, and says nothing about a sign-in on no test machine.
# verify: feature
# mutate: marketplace/plugins/himmel-ops/scripts/ticket-policy.mjs::  return lines.flatMap((l) => l.split
# not-shown: the VM itself (https://www.virtualbox.org/manual/ch08.html#vboxmanage-clonevm), an ssh connection or a model start on it, and the real Jira create, where the same body rules run before the issue is filed (https://developer.atlassian.com/cloud/jira/platform/rest/v3/intro/)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
lease=scripts/vm/vm-lease.sh
[ -f "$lease" ] || fail "no checkout"
[ -f marketplace/plugins/himmel-ops/scripts/ticket-policy.mjs ] || fail "no checkout"

got="$(bash "$lease" scope ubuntu_new) $(bash "$lease" port ubuntu_new)"
echo "ubuntu_new: $got"
[ "$got" = "save 2222" ] || fail "control: ubuntu_new reads [$got], want [save 2222]"

got="$(bash "$lease" scope himmel-or-9) $(bash "$lease" port himmel-or-9)"
echo "himmel-or-9: $got"
[ "$got" = "show " ] || fail "control: the unregistered himmel-or-9 reads [$got], want [show ]"

got="$(bash "$lease" scope himmel-or-1) $(bash "$lease" port himmel-or-1)"
echo "himmel-or-1: $got"
[ "$got" = "save 2239" ] || fail "himmel-or-1 reads [$got], want [save 2239]"

out="$(node --input-type=module - <<'EOS'
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
const { validateTicketBody } = await import(pathToFileURL(resolve('marketplace/plugins/himmel-ops/scripts/ticket-policy.mjs')).href);
const draft = (proof) => ['## Impact', 'Anyone filing a ticket sees what is missing.', '## What', 'Check a draft.', '## Why', 'Late failures.',
  '## Plan', '1. Write it.', '## DoD', '- A draft is checked.', '## Proof', proof, '## Agent detail', 'One script.'].join('\n');
for (const [name, proof] of [['asks', 'Run claude auth login on the test VM, then the suite.'], ['elsewhere', 'Run claude auth login on your laptop, then the suite.']]) {
  const r = validateTicketBody({ format: 'markdown', body: draft(proof) }, { issueType: 'Task', labels: ['standalone'] });
  console.log(`${name}: ${r.valid ? 'accepted' : 'refused'} ${r.diagnostics.map((d) => `${d.rule}=${d.message}`).join(',')}`.trim());
}
EOS
)" || fail "the check did not run"
printf '%s\n' "$out"

grep -qx 'elsewhere: accepted' <<<"$out" || fail "control: the sign-in on no test machine was not accepted without a word"
case "$out" in *'asks: accepted machine.signin='*'"Run claude auth login on the test VM, then the suite."'*) ;; *) fail "the draft that asks for a sign-in was not warned with its sentence" ;; esac
echo "EVIDENCE-CLAIM holds"
