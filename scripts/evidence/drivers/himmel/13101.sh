#!/usr/bin/env bash
# evidence: After enable, proof set and list work without an ingest lease on the current schema, default to sandbox and distinguish container proofs that need a live model; the Jira CLI refuses a bad --needs-model-call or --proof-target, writes both as description lines (proof_target defaulting to sandbox, an edit replacing a line in place), and jira get reads them back in --json and text; the Status page reads the lines from the local Jira copy and words them for the ticket page.
# verify: feature
# tools: bun
# mutate: scripts/config-ui/status-jira.ts::return target || model ? { target: target ?? "sandbox", model: model ? model === "yes" : null } : undefined;
# not-shown: dispatcher integration, the ticket page drawn in a browser, a live Jira write or read (the CLI is fed a stand-in request layer for https://developer.atlassian.com/cloud/jira/platform/), the commander flag wiring of create and edit, and actual model and VM execution (https://nodejs.org/api/sqlite.html)
# billed-exempt: hermetic Check 25 driver; runs the state CLI and the real proof-meta.ts and get.ts under node's type stripping, no model call and no network
set -uo pipefail

cd "${EVIDENCE_REPO:-.}" || exit 2
root="$(pwd -P)"
echo "1. the state proof CLI on the current schema"
node --input-type=module <<'JS' || exit 1
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import * as D from './scripts/state/db.mjs';
const root = fs.mkdtempSync(path.join(os.tmpdir(), 'proof-'));
const state = path.join(root, 'state');
const env = { HOME: path.join(root, 'home'), HIMMEL_TMP_ROOT: root, HIMMEL_STATE_DB_DIR: state, HIMMEL_STATE_NOW: '2026-12-01T10:00:00.000Z' };
fs.mkdirSync(env.HOME, { mode: 0o700 });
function cli(...args) {
  const r = spawnSync(process.execPath, ['scripts/state/himmel-state.mjs', ...args], { env, encoding: 'utf8' });
  if (r.error) throw r.error;
  assert.equal(r.status, 0, r.stderr);
  console.log(args.join(' '), r.stdout.trim());
  return r.stdout;
}
try {
  cli('enable');
  cli('proof', 'set', 'T-1', 'false');
  cli('proof', 'set', 'T-2', 'true', 'container');
  const rows = JSON.parse(cli('proof', 'list'));
  assert.deepEqual(rows.map(r => [r.ticket, r.needs_model_call, r.proof_target]), [['T-1', 0, 'sandbox'], ['T-2', 1, 'container']]);
  const db = D.openReader(path.join(state, 'himmel-state.db'));
  assert.equal(db.prepare("SELECT value FROM meta WHERE key='schema_version'").get().value, '4');
  assert.deepEqual(D.ticketProofMeta(db, { needs_model_call: true, proof_target: 'container' }).map(r => r.ticket), ['T-2']);
  db.close();
} catch (e) {
  console.log(e.message);
  console.log('EVIDENCE-CLAIM fails: the proof CLI or its recorded requirements did not match');
  process.exitCode = 1;
} finally {
  fs.rmSync(root, { recursive: true, force: true });
}
JS

base="$(mktemp -d "$HOME/ev13101.XXXXXX")" || { echo "fixture setup failed: tmpdir" >&2; exit 2; } # prim-ok: the sandbox provides a private disk-backed HOME
trap 'rm -rf -- "$base"' EXIT

cat > "$base/client-stub.mjs" <<'EOF'
export async function request(method, path) { return globalThis.__serve(method, path); }
export function baseUrl() { throw new Error('no site url'); }
EOF

cat > "$base/commander-stub.mjs" <<'EOF'
export class InvalidArgumentError extends Error {}
EOF

cat > "$base/hooks.mjs" <<'EOF'
import { existsSync } from 'node:fs';
import { fileURLToPath, pathToFileURL } from 'node:url';
const stub = process.env.EV_REQ_LAYER;
export async function resolve(specifier, context, next) {
  if (/(^|\/)client\.js$/.test(specifier)) return { url: pathToFileURL(stub).href, shortCircuit: true };
  if (specifier === 'commander') return { url: pathToFileURL(process.env.EV_COMMANDER).href, shortCircuit: true };
  if (specifier.startsWith('.') && specifier.endsWith('.js') && context.parentURL) {
    const js = new URL(specifier, context.parentURL);
    if (!existsSync(fileURLToPath(js))) return next(specifier.replace(/\.js$/, '.ts'), context);
  }
  return next(specifier, context);
}
EOF

cat > "$base/register.mjs" <<'EOF'
import { register } from 'node:module';
import { pathToFileURL } from 'node:url';
register(pathToFileURL(process.env.EV_HOOKS).href);
EOF

cat > "$base/run.mjs" <<'EOF'
import assert from 'node:assert/strict';
const P = await import(`${process.env.EV_SRC}/proof-meta.ts`);
const { registerGet } = await import(`${process.env.EV_SRC}/commands/get.ts`);

const refused = (fn, v) => { try { fn(v); return false; } catch { return true; } };
console.log(`parse needs_model_call yes=${P.parseNeedsModelCall('yes')} no=${P.parseNeedsModelCall('no')}`);
assert.equal(P.parseNeedsModelCall('yes'), true, '--needs-model-call yes is not read as yes');
assert.equal(P.parseNeedsModelCall('no'), false, '--needs-model-call no is not read as no');
for (const v of ['maybe', 'true', 'YES']) assert.ok(refused(P.parseNeedsModelCall, v), `--needs-model-call ${v} is accepted`);
for (const v of ['sandbox', 'container', 'microvm', 'full_vm']) assert.equal(P.parseProofTarget(v), v, `--proof-target ${v} is refused`);
for (const v of ['vm', 'full-vm', 'host']) assert.ok(refused(P.parseProofTarget, v), `--proof-target ${v} is accepted`);
console.log('parse bad values refused: maybe true YES vm full-vm host');

const A = await import(`${process.env.EV_SRC}/commands/proof-meta-args.ts`);
const { InvalidArgumentError } = await import('commander');
const argRefused = (fn, v) => { try { fn(v); return false; } catch (e) { return e instanceof InvalidArgumentError; } };
assert.equal(A.needsModelCallArg('yes'), true, 'the --needs-model-call argument parser does not read yes');
assert.equal(A.proofTargetArg('microvm'), 'microvm', 'the --proof-target argument parser does not read microvm');
assert.ok(argRefused(A.needsModelCallArg, 'maybe') && argRefused(A.proofTargetArg, 'vm'), 'the argument parsers do not refuse a bad value as an invalid argument');
console.log('flag parsers: --needs-model-call yes and --proof-target microvm read; maybe and vm refused as invalid arguments');

const para = (t) => ({ type: 'paragraph', content: [{ type: 'text', text: t }] });
const texts = (d) => d.content.map((n) => n.content.map((c) => c.text).join(''));
const created = P.applyCreateProofMeta({ type: 'doc', version: 1, content: [para('Body')] }, { needsModelCall: true });
console.log(`create body=${JSON.stringify(texts(created))}`);
assert.deepEqual(texts(created), ['Body', 'needs_model_call: yes', 'proof_target: sandbox'], 'create does not write both lines with the sandbox default');
const edited = P.upsertProofMeta(created, { proofTarget: 'microvm' });
console.log(`edit body=${JSON.stringify(texts(edited))}`);
assert.deepEqual(texts(edited), ['Body', 'needs_model_call: yes', 'proof_target: microvm'], 'edit does not replace the proof_target line in place');

const flags = [];
const chain = {
  command() { return chain; }, description() { return chain; }, argument() { return chain; },
  option(flag) { flags.push(flag.split(' ')[0]); return chain; },
  action(fn) { chain.fn = fn; return chain; },
};
registerGet(chain);
const issue = (description) => ({ key: 'ACME-1', fields: { summary: 'S', status: { name: 'To Do' }, issuetype: { name: 'Task' }, description, labels: [], comment: { total: 0, comments: [] } } });
async function get(description, json) {
  globalThis.__serve = async () => issue(description);
  const lines = [];
  const log = console.log;
  console.log = (...a) => lines.push(a.join(' '));
  try { await chain.fn(['ACME-1'], { comments: false, json: json || undefined }); } finally { console.log = log; }
  return lines.join('\n');
}
const named = JSON.parse(await get(edited, true)).proof_meta;
console.log(`get --json proof_meta=${JSON.stringify(named)}`);
assert.deepEqual(named, { needs_model_call: true, proof_target: 'microvm', invalid: [] }, 'get --json does not read the lines back');
const bare = JSON.parse(await get({ type: 'doc', version: 1, content: [para('Body')] }, true)).proof_meta;
console.log(`get --json (no lines) proof_meta=${JSON.stringify(bare)}`);
assert.deepEqual(bare, { needs_model_call: null, proof_target: 'sandbox', invalid: [] }, 'get --json does not default proof_target to sandbox');
const text = await get(edited, false);
const shown = text.split('\n').filter((l) => /^(Needs model call|Proof target):/.test(l));
console.log(`get text lines=${JSON.stringify(shown)}`);
assert.deepEqual(shown, ['Needs model call: yes', 'Proof target: microvm'], 'get text output does not print both fields');
EOF

echo "2. the real proof-meta.ts and get.ts, fed a stand-in request layer"
out="$(cd "$base" && EV_HOOKS="$base/hooks.mjs" EV_REQ_LAYER="$base/client-stub.mjs" EV_COMMANDER="$base/commander-stub.mjs" EV_SRC="$root/scripts/jira/src" \
    node --import "$base/register.mjs" "$base/run.mjs" 2>&1)"
rc=$?
printf '%s\n' "${out//"$base"/<scratch>}" | cut -c1-240
[ "$rc" -eq 0 ] || { echo "EVIDENCE-CLAIM fails: the Jira CLI proof metadata did not parse, write or read back as claimed"; exit 1; }

echo "3. the Status page's mirror reader and ticket line"
cat > "$base/status.ts" <<'EOF'
import { mkdirSync, writeFileSync } from 'node:fs';
const { createMirror } = await import(`${process.env.EV_UI}/status-jira.ts`);
const { proofLine } = await import(`${process.env.EV_UI}/public/status-ticket.js`);
const dir = `${process.env.EV_DIR}/mirror`;
mkdirSync(dir);
writeFileSync(`${dir}/PROJ-1.md`, ['---', 'key: "PROJ-1"', 'status: "To Do"', 'statusCategory: "To Do"', 'labels: []', '---', '', '# PROJ-1: a title', '',
  '## Description', '', 'needs_model_call: yes', '', 'proof_target: microvm', '', '## Comments', ''].join('\n'));
const { issues } = await createMirror(dir, 'PROJ').read();
const line = proofLine(issues.get('PROJ-1'));
console.log(line);
if (line !== 'Proof runs in: microvm · needs a model call') process.exit(1);
EOF
out="$(EV_UI="$root/scripts/config-ui" EV_DIR="$base" bun "$base/status.ts" 2>&1)"
rc=$?
out="${out//"$base"/<scratch>}"
printf '%s\n' "${out//"$root"/<repo>}" | grep -E '^(Proof |[A-Za-z]*Error:|error:)' | cut -c1-240
[ "$rc" -eq 0 ] || { echo "EVIDENCE-CLAIM fails: the Status page did not read or word the proof lines"; exit 1; }

echo "EVIDENCE-CLAIM holds"
