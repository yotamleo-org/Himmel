#!/usr/bin/env bash
# evidence: the OpenAI API account has a 100 USD month that refuses spend past 100 and renews on the 27th, its egress denies salus and gmail while allowing himmel-code inference, the balance listing shows its reset date and never its key, and its readiness check accepts a key named OPEN_AI_API_ACCOUNT_A with no key file.
# not-shown: the live few-cent OpenAI API call and the real key store; the key is a dummy value read from a scratch dotenv file, and the clock is stubbed
# mutate: scripts/lib/llm-backend.sh::const { namedKey } = await import(pathToFileURL(lib).href);
# billed-exempt: sources llm-backend.sh only to run the offline readiness check against a scratch dotenv; it makes no model call
set -uo pipefail

node --input-type=module <<'JS'
import { mkdtempSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { spawnSync } from 'node:child_process';

const fail = (m) => { console.log(`EVIDENCE-CLAIM fails: ${m}`); process.exit(1); };
const lib = await import(pathToFileURL(resolve('scripts/lib/api-credit-state.mjs')));
const egress = await import(pathToFileURL(resolve('scripts/guardrails/egress-matrix-eval.mjs')));

const dir = mkdtempSync(join(tmpdir(), 'ev-11496-'));
const KEY = ['sk', 'ev11496', 'dummykey0000000000'].join('-');
const paths = { config: join(dir, 'config.json'), ledger: join(dir, 'ledger.json'), dotenv: join(dir, 'named.env') };
writeFileSync(paths.dotenv, `OPEN_AI_API_ACCOUNT_A=${KEY}\n`);
writeFileSync(paths.config, JSON.stringify({ version: 1, enforce_budget: true, ledger_path: paths.ledger,
  accounts: { A: { organization_id: 'org-ev', cycle_id: 'ev', cap_usd: '100.000000', reset_day: 27 } } }));
const env = { PATH: process.env.PATH, HOME: dir, HIMMEL_API_CREDIT_CONFIG: paths.config,
  HIMMEL_API_CREDIT_STATE: paths.ledger, HIMMEL_API_CREDIT_SNAPSHOT: join(dir, 'none.json'),
  HIMMEL_API_SNAPSHOT_OPTIONAL: '1', HIMMEL_API_ACCOUNT: 'A', HIMMEL_DOTENV_FILE: paths.dotenv };
const at = (iso) => Math.floor(Date.parse(iso) / 1000);
let clock = at('2026-12-10T12:00:00Z');
Date.now = () => clock * 1000;
const run = (command, options) => lib.creditState(command, options, env);

if (run('status').available_est_usd !== '100.000000') fail('a fresh month is not 100 USD');
for (const [id, usd] of [['one', '60.000000'], ['two', '40.000000']]) {
  run('reserve', { id, usd });
  run('settle', { id, usd, completion: 'verified' });
}
if (run('status').available_est_usd !== '0.000000') fail('100 USD spent leaves room');
if (run('reserve', { id: 'three', usd: '0.01' }).over_estimate !== true) fail('spend past 100 USD is not refused');
run('settle', { id: 'three', usd: '0', completion: 'verified' });
clock = at('2026-12-26T23:59:59Z');
if (run('status').available_est_usd !== '0.000000') fail('the month renewed before the 27th');
clock = at('2026-12-27T00:00:00Z');
const renewed = run('status');
if (renewed.available_est_usd !== '100.000000') fail('the month did not renew on the 27th');
if (renewed.expires_at !== at('2027-01-27T00:00:00Z')) fail('the next reset is not the following 27th');

const rows = lib.accountTags(env);
const a = Array.isArray(rows) ? rows.find((r) => r.account === 'A') : null;
if (!a || a.cap_usd !== '100.000000' || a.resets_at !== '2027-01-27T00:00:00Z') fail('the balance listing lacks the cap or the reset date');
for (const text of [JSON.stringify(rows), JSON.stringify(renewed), JSON.stringify(run('status'))]) {
  if (text.includes(KEY)) fail('the key value appears in the output');
}

const m = egress.loadMatrix();
const verdict = (c, u) => egress.evaluate(m, c, 'openai-api', u).verdict;
if (verdict('himmel-code', 'inference') !== 'allow') fail('himmel-code inference is not allowed to openai-api');
for (const c of ['salus', 'gmail']) {
  if (verdict(c, 'inference') !== 'deny') fail(`${c} is not denied to openai-api`);
}
const ready = spawnSync('bash', ['-c', 'source scripts/lib/llm-backend.sh; llm_backend_provider_ready openai'], { env: Object.assign({}, env, {
  HIMMEL_API_LANE: 'on', HIMMEL_OPENAI_ACCOUNT: 'A', HIMMEL_OPENAI_CREDIT_CONFIG: paths.config }), encoding: 'utf8' });
if (ready.status !== 0) fail('the openai readiness check refuses an account whose key is named in the dotenv');
if ((ready.stdout + ready.stderr).includes(KEY)) fail('the readiness check shows the key');
console.log('EVIDENCE-CLAIM holds');
JS
