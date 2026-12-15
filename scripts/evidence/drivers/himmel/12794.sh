#!/usr/bin/env bash
# evidence: The Gemini launcher accepts a $125 cap but rejects zero and disabled enforcement.
# verify: fix
# mutate: scripts/api-lane/gemini-api.mjs:614
# not-shown: Live requests to https://ai.google.dev/, billing and ledger settlement.
set -uo pipefail

node --input-type=module <<'JS'
import { mkdtempSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { launchContext, Refusal } from './scripts/api-lane/gemini-api.mjs';

const dir = mkdtempSync(join(tmpdir(), 'roster-'));
const config = join(dir, 'config.json');
writeFileSync(join(dir, 'key-A.env'), 'GEMINI_API_KEY=AIzaSyDUMMYDUMMYDUMMYDUMMYDUMMY0000000\n', { mode: 0o600 });
const env = { HIMMEL_API_LANE: 'on', HIMMEL_GEMINI_ACCOUNT: 'A', HIMMEL_GEMINI_CREDIT_CONFIG: config };
for (const [cap_usd, enforce_budget, expected] of [['125.000000', true, true], ['0', true, false], ['125.000000', false, false]]) {
  writeFileSync(config, JSON.stringify({ version: 1, ledger_path: join(dir, 'ledger.json'), enforce_budget,
    accounts: { A: { organization_id: 'org-test', cycle_id: 'c1', cap_usd } } }));
  let accepted = true;
  try {
    launchContext(env, 'gemini-3.1-flash-lite').load();
  } catch (error) {
    if (!(error instanceof Refusal)) throw error;
    console.log(error.message);
    accepted = false;
  }
  console.log({ cap_usd, enforce_budget, accepted });
  if (accepted !== expected) {
    console.log('EVIDENCE-CLAIM fails: unexpected roster decision');
    process.exit(1);
  }
}
console.log('EVIDENCE-CLAIM holds');
JS
