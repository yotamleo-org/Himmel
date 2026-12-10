#!/usr/bin/env node
/*
# standalone-cli: chief — crash-safe JSONL ledger archive and compaction runner
*/
import { readFileSync } from 'node:fs';
import { parseArgs } from 'node:util';
import { fileURLToPath } from 'node:url';
import { recoverLedger, registeredLedger } from './ledger-archive.mjs';

try {
  const { values } = parseArgs({ options: {
    registry: { type: 'string', default: fileURLToPath(new URL('./ledgers.json', import.meta.url)) },
    id: { type: 'string' }, 'dry-run': { type: 'boolean' }, recover: { type: 'boolean' },
  } });
  if (!values.id || (values['dry-run'] && values.recover)) throw new Error('specify --id and at most one of --dry-run or --recover');
  const registry = JSON.parse(readFileSync(values.registry, 'utf8'));
  const row = registry.ledgers?.find(r => r.id === values.id);
  const options = { registry, id: values.id, writer: row?.writer };
  const { path } = registeredLedger(options);
  if (values['dry-run']) {
    console.log(JSON.stringify({ id: row.id, path, rotation: row.rotation, activated: false }));
  } else if (values.recover) {
    recoverLedger(options);
    console.log('Recovery complete: ' + values.id);
  } else {
    throw new Error('rotation not activated: reviewed domain retention and writer fence required');
  }
} catch (error) {
  console.error('compact-ledgers: ' + error.message);
  process.exitCode = 1;
}
