#!/usr/bin/env node
/*
# standalone-cli: chief — crash-safe JSONL ledger archive and compaction runner
*/
import { readFileSync, realpathSync } from 'node:fs';
import { once } from 'node:events';
import { parseArgs } from 'node:util';
import { fileURLToPath } from 'node:url';
import { compactLedger, readLogicalLedger, recoverLedger, registeredLedger, snapshotLedger, downgradeManifest, recoverOrphanLock } from './ledger-archive.mjs';

const defaultFile = fileURLToPath(new URL('./ledgers.json', import.meta.url));

try {
  const { values } = parseArgs({ options: {
    registry: { type: 'string', default: defaultFile },
    id: { type: 'string' }, 'dry-run': { type: 'boolean' }, recover: { type: 'boolean' },
    adopt: { type: 'boolean' }, maintenance: { type: 'boolean' },
    'recover-orphan-lock': { type: 'boolean' }, 'downgrade-manifest': { type: 'boolean' },
    apply: { type: 'boolean' }, read: { type: 'boolean' }, now: { type: 'string' },
  } });
  const modes = ['dry-run', 'recover', 'apply', 'read', 'adopt', 'recover-orphan-lock', 'downgrade-manifest'].filter(m => values[m]);
  if (!values.id || modes.length > 1) throw new Error('specify --id and at most one operation');
  const registryFile = realpathSync(values.registry);
  const alternateRegistry = registryFile !== realpathSync(defaultFile);
  const registry = JSON.parse(readFileSync(alternateRegistry ? registryFile : defaultFile, 'utf8'));
  const row = registry.ledgers?.find(r => r.id === values.id);
  const options = { registry, id: values.id, writer: row?.writer, maintenance: values.maintenance,
    alternateRegistry, maintenanceWrite: ['adopt', 'recover', 'recover-orphan-lock', 'downgrade-manifest'].includes(modes[0]) };
  const { path } = registeredLedger(options);
  if (values['dry-run']) {
    console.log(JSON.stringify({ id: row.id, path, rotation: row.rotation, activated: false }));
  } else if (values.adopt) {
    snapshotLedger(options).close();
  } else if (values['recover-orphan-lock']) {
    recoverOrphanLock(options);
  } else if (values['downgrade-manifest']) {
    downgradeManifest(options);
  } else if (values.recover) {
    recoverLedger(options);
    console.log('Recovery complete: ' + values.id);
  } else if (values.read) {
    for (const entry of readLogicalLedger(options, { pure: true })) {
      const line = entry.raw.at(-1) === 10 ? entry.raw : Buffer.concat([entry.raw, Buffer.from('\n')]);
      if (!process.stdout.write(line)) await once(process.stdout, 'drain');
    }
  } else if (values.apply) {
    const now = values.now ? Date.parse(values.now) : Date.now();
    if (Number.isNaN(now)) throw new Error('invalid --now');
    const manifest = compactLedger({ ...options, now });
    console.log(JSON.stringify({ id: values.id, generation: manifest.generation, hot_rows: manifest.hot.count }));
  } else {
    throw new Error('rotation not activated: reviewed domain retention and writer fence required');
  }
} catch (error) {
  console.error('compact-ledgers: ' + error.message);
  process.exitCode = error.code === 'DEADLINE' ? 75 : 1;
}
