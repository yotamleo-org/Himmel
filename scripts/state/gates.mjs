#!/usr/bin/env node
// gates.mjs <branch> <head> <origin address> <gate>:<yes|no|none>:<seconds>[:<cause>]...: one closed row of type 'gate' for each answer that a quality gate gave.
// Without a state database that holds rows it writes nothing and exits 0.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import * as D from './db.mjs';
import * as L from './ledger.mjs';

const ANSWER = /^(small|proof):(yes|no|none):(\d{1,6})(?::(text|lint|secret))?$/;
const usage = () => new D.StateDbError('usage', 'gates.mjs <branch> <head> <origin address> <small|proof>:<yes|no|none>:<seconds>[:<text|lint|secret>]...');

export function gateEvents({ gate, said, ...data }, next) {
  const id = `g-${next}`, who = { actor: 'gates', actor_role: 'worker', trust: 'claim', source: 'row', subject: id };
  const end = { id, prev: next, state: said };
  return [
    { ...who, kind: 'row.open', body: { id, type: 'gate', data: { gate, ...data } }, source_key: D.rowKey({ id, prev: 0, state: 'open' }) },
    { ...who, kind: 'row.close', body: end, source_key: D.rowKey(end) },
  ];
}

export function addAnswers([branch, head, address, ...answers], scan = L.leakCheck) {
  const read = answers.map((a) => a.match(ANSWER));
  if (!branch || !/^[0-9a-f]{40}$/.test(head ?? '') || !read.length || read.includes(null)) throw usage();
  const repo = address.match(/[:/]([^/:]+\/[^/]+?)(?:\.git)?\/?$/)?.[1] ?? '';
  const R = D.resolveRoot();
  if (!fs.existsSync(R.dbPath)) return 0;
  const db = D.openWriter(R.dbPath);
  try {
    if (!db.prepare("SELECT 1 FROM sqlite_master WHERE type='table' AND name='meta'").get()) return 0;
    const meta = Object.fromEntries(db.prepare('SELECT key, value FROM meta').all().map((m) => [m.key, m.value]));
    if (meta.enabled !== '1' || Number(meta.schema_version) < 2) return 0;
    const rows = read.map(([, gate, said, seconds, cause]) => ({ gate, said, seconds: Number(seconds), ...(cause ? { cause } : {}), repo, branch, head }));
    D.transact(db, (tx) => L.appendScannedRows(R, tx, rows, gateEvents, scan), { rows: true });
    return rows.length;
  } finally { db.close(); }
}

if (process.argv[1] && fileURLToPath(import.meta.url) === path.resolve(process.argv[1])) {
  try { addAnswers(process.argv.slice(2)); } catch (e) {
    process.stderr.write(`gates: ${e.message}\n`);
    process.exitCode = e.code === 'usage' ? 2 : 1;
  }
}
