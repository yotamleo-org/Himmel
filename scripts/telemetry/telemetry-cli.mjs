#!/usr/bin/env node
/* # standalone-cli: chief — telemetry backup, maintenance restore, and single-pass ingest CLI */
import { parseArgs } from 'node:util';
import { recoverTelemetryRestore, restoreTelemetryBackup, runDailyTelemetryBackup } from './backup.mjs';
import { ingestT3 } from './ingest-t3.mjs';
import { ingestJsonl } from './ingest-jsonl.mjs';

function main([command, ...args]) {
  const options = {
    backup: { now: { type: 'string' } },
    restore: { from: { type: 'string' }, maintenance: { type: 'boolean' } },
    'recover-restore': { maintenance: { type: 'boolean' } },
    'ingest-once': {},
    'ingest-jsonl-once': { ledgers: { type: 'string' } }
  };
  if (!Object.hasOwn(options, command)) throw new Error('expected backup, restore, recover-restore, ingest-once or ingest-jsonl-once');
  const { values } = parseArgs({ args, options: options[command] });
  switch (command) {
    case 'backup': return runDailyTelemetryBackup(process.env, { now: values.now });
    case 'restore': return restoreTelemetryBackup(process.env, { backupPath: values.from, maintenance: values.maintenance });
    case 'recover-restore': return recoverTelemetryRestore(process.env, values);
    case 'ingest-once': return ingestT3();
    case 'ingest-jsonl-once': return ingestJsonl(process.env, { ledgers: values.ledgers?.split(',') });
  }
}
try { console.log(JSON.stringify({ ok: true, ...main(process.argv.slice(2)) })); }
catch (error) {
  console.error(JSON.stringify({ ok: false, error: error.message }));
  process.exitCode = 1;
}
