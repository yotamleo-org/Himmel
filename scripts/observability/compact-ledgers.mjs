#!/usr/bin/env node
/*
# standalone-cli: chief — crash-safe JSONL ledger archive and compaction runner
*/
import { readFileSync } from 'node:fs';
import { once } from 'node:events';
import { parseArgs } from 'node:util';
import { fileURLToPath } from 'node:url';
import { compactLedger, readLogicalLedger, recoverLedger, registeredLedger } from './ledger-archive.mjs';

const DAY_MS = 86400000;
const stamp = value => (typeof value === 'string' ? Date.parse(value) : NaN);
const keepLatest = (rows, keep, keyOf, filter) => {
  const latest = new Map();
  rows.forEach((record, i) => { if (filter(record)) latest.set(keyOf(record), i); });
  latest.forEach(i => keep.add(i));
};

function usageKeepers(rows, now) {
  const cutoff = now - 30 * DAY_MS, cutoffDay = new Date(cutoff).toISOString().slice(0, 10);
  const keep = new Set();
  const recent = r => (typeof r.day === 'string' && r.day >= cutoffDay) || stamp(r.ts) >= cutoff;
  const undated = r => typeof r.day !== 'string' && Number.isNaN(stamp(r.ts));
  keepLatest(rows, keep, r => r.ticket, r => typeof r.ticket === 'string');
  keepLatest(rows, keep, r => JSON.stringify([r.day, r.session, r.phase, r.account ?? 'unknown']),
    r => r.kind === 'phase-cost' && typeof r.day === 'string');
  keepLatest(rows, keep, r => JSON.stringify([r.session, r.tool_use_id]), r => r.kind === 'route-call');
  rows.forEach((r, i) => { if (recent(r) || undated(r)) keep.add(i); });
  return keep;
}

function evalKeepers(rows, now) {
  const cutoff = now - 90 * DAY_MS, keep = new Set(), groups = new Map();
  rows.forEach((r, i) => {
    if (!(stamp(r.ts) < cutoff) || r.meta?.baseline === true || r.eval === 'retrieval-eval' || r.eval === 'answer-ab') keep.add(i);
    if (r.status === 'ok') {
      const key = JSON.stringify([r.eval, r.confighash]);
      if (!groups.has(key)) groups.set(key, []);
      groups.get(key).push(i);
    }
  });
  groups.forEach(list => list.slice(-10).forEach(i => keep.add(i)));
  return keep;
}

const POLICIES = {
  'usage-records': { rotation: 'key-latest-plus-window-zst', keepers: usageKeepers },
  'eval-runs': { rotation: 'baseline-preserving-zst', keepers: evalKeepers },
};

/** keep(record) runs once per hot line in file order under the writer fence; the first call snapshots the then-stable hot file. */
function retention(policy, hotPath, now) {
  let keep, i = 0;
  return () => {
    if (!keep) {
      const text = readFileSync(hotPath, 'utf8');
      keep = policy.keepers(text.split('\n').filter(Boolean).map(line => JSON.parse(line)), now);
    }
    return keep.has(i++);
  };
}

try {
  const { values } = parseArgs({ options: {
    registry: { type: 'string', default: fileURLToPath(new URL('./ledgers.json', import.meta.url)) },
    id: { type: 'string' }, 'dry-run': { type: 'boolean' }, recover: { type: 'boolean' },
    apply: { type: 'boolean' }, read: { type: 'boolean' }, now: { type: 'string' },
  } });
  const modes = ['dry-run', 'recover', 'apply', 'read'].filter(m => values[m]);
  if (!values.id || modes.length > 1) throw new Error('specify --id and at most one of --dry-run, --recover, --apply or --read');
  const registry = JSON.parse(readFileSync(values.registry, 'utf8'));
  const row = registry.ledgers?.find(r => r.id === values.id);
  const options = { registry, id: values.id, writer: row?.writer };
  const { path } = registeredLedger(options);
  if (values['dry-run']) {
    console.log(JSON.stringify({ id: row.id, path, rotation: row.rotation, activated: false }));
  } else if (values.recover) {
    recoverLedger(options);
    console.log('Recovery complete: ' + values.id);
  } else if (values.read) {
    for (const entry of readLogicalLedger(options)) {
      const line = entry.raw.at(-1) === 10 ? entry.raw : Buffer.concat([entry.raw, Buffer.from('\n')]);
      if (!process.stdout.write(line)) await once(process.stdout, 'drain');
    }
  } else if (values.apply) {
    const policy = POLICIES[values.id];
    if (!policy || row.rotation !== policy.rotation) throw new Error('no domain retention for ' + values.id + ' under rotation ' + row?.rotation);
    const now = values.now ? Date.parse(values.now) : Date.now();
    if (Number.isNaN(now)) throw new Error('invalid --now');
    const manifest = compactLedger({ ...options, keep: retention(policy, path, now) });
    console.log(JSON.stringify({ id: values.id, generation: manifest.generation, hot_rows: manifest.hot.mapping.length }));
  } else {
    throw new Error('rotation not activated: reviewed domain retention and writer fence required');
  }
} catch (error) {
  console.error('compact-ledgers: ' + error.message);
  process.exitCode = 1;
}
