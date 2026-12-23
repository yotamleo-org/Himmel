#!/usr/bin/env node
/* # standalone-cli: chief — telemetry backup, maintenance restore, and single-pass ingest CLI */
import { existsSync, readFileSync, realpathSync, statSync } from 'node:fs';
import { isAbsolute } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { parseArgs } from 'node:util';
import { downgradeTelemetry, recoverTelemetryRestore, restoreTelemetryBackup, runDailyTelemetryBackup } from './backup.mjs';
import { ingestT3 } from './ingest-t3.mjs';
import { ingestJsonl, LEDGER_IDS } from './ingest-jsonl.mjs';
import { registryPath } from '../observability/ledger-archive.mjs';

const busy = error => error.message === 'telemetry ingester already running';
async function retry(step) {
  for (let attempt = 1; ; attempt++) {
    try { return step(); }
    catch (error) {
      if (!busy(error) || attempt === 6) throw error;
      console.error("telemetry ingester already running; retrying in 10 seconds");
      await delay(10_000);
    }
  }
}

async function ingestAll(repo) {
  if (!repo || !isAbsolute(repo) || realpathSync(repo) !== repo || !statSync(repo).isDirectory()) {
    throw new Error('--repo must name a canonical absolute repo root');
  }
  const registry = JSON.parse(readFileSync(new URL('../observability/ledgers.json', import.meta.url), 'utf8'));
  let t3;
  try { t3 = await retry(() => ingestT3()); }
  catch (error) {
    if (busy(error)) throw error;
    t3 = { error: error.message };
  }
  const ledgers = {};
  for (const id of LEDGER_IDS) {
    try {
      const result = await retry(() => ingestJsonl(process.env, { registry, cwd: repo, ledgers: [id] }));
      ledgers[id] = result.ledgers[id];
    } catch (error) {
      if (error.message === 'rotation is none, descriptive, or unknown') ledgers[id] = 'skipped:not-eligible';
      else if (error.code === 'ENOENT' && !existsSync(registryPath(registry.ledgers.find(row => row.id === id), process.env, repo))) {
        ledgers[id] = 'skipped:not-adopted';
      }
      else throw error;
    }
  }
  return { t3, ledgers, ...(t3.error ? { ok: false } : {}) };
}

function main([command, ...args]) {
  const options = {
    backup: { now: { type: 'string' } },
    restore: { from: { type: 'string' }, maintenance: { type: 'boolean' } },
    'recover-restore': { maintenance: { type: 'boolean' } },
    downgrade: { to: { type: 'string' }, maintenance: { type: 'boolean' } },
    'ingest-all-once': { repo: { type: 'string' } },
    'ingest-once': {},
    'ingest-jsonl-once': { ledgers: { type: 'string' } }
  };
  if (!Object.hasOwn(options, command)) throw new Error(`expected ${Object.keys(options).join(', ')}`);
  const { values } = parseArgs({ args, options: options[command] });
  switch (command) {
    case 'backup': return retry(() => runDailyTelemetryBackup(process.env, { now: values.now }));
    case 'downgrade': return downgradeTelemetry(process.env, { to: Number(values.to), maintenance: values.maintenance });
    case 'ingest-all-once': return ingestAll(values.repo);
    case 'restore': return restoreTelemetryBackup(process.env, { backupPath: values.from, maintenance: values.maintenance });
    case 'recover-restore': return recoverTelemetryRestore(process.env, values);
    case 'ingest-once': return ingestT3();
    case 'ingest-jsonl-once': return ingestJsonl(process.env, { ledgers: values.ledgers?.split(',') });
  }
}
try {
  const result = await main(process.argv.slice(2));
  if (result.ok === false) process.exitCode = 1;
  console.log(JSON.stringify({ ok: true, ...result }));
}
catch (error) {
  console.error(JSON.stringify({ ok: false, error: error.message }));
  process.exitCode = busy(error) ? 75 : 1;
}
