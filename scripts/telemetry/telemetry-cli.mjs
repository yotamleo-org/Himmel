#!/usr/bin/env node
/* # standalone-cli: chief — telemetry backup, maintenance restore, and single-pass ingest CLI */
import { parseArgs } from 'node:util';
import { assertNoPendingRestore, recoverTelemetryRestore, restoreTelemetryBackup, runDailyTelemetryBackup } from './backup.mjs';
import { ingestT3 } from './ingest-t3.mjs';

function main([command, ...args]) {
  const options = {
    backup: { now: { type: 'string' } },
    restore: { from: { type: 'string' }, maintenance: { type: 'boolean' } },
    'recover-restore': { maintenance: { type: 'boolean' } },
    'ingest-once': {}
  };
  if (!Object.hasOwn(options, command)) throw new Error('expected backup, restore, recover-restore or ingest-once');
  const { values } = parseArgs({ args, options: options[command] });
  switch (command) {
    case 'backup': return runDailyTelemetryBackup(process.env, { now: values.now });
    case 'restore': return restoreTelemetryBackup(process.env, { backupPath: values.from, maintenance: values.maintenance });
    case 'recover-restore': return recoverTelemetryRestore(process.env, values);
    case 'ingest-once':
      assertNoPendingRestore();
      return ingestT3();
  }
}
try { console.log(JSON.stringify({ ok: true, ...main(process.argv.slice(2)) })); }
catch (error) {
  console.error(JSON.stringify({ ok: false, error: error.message }));
  process.exitCode = 1;
}
