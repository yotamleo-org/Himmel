// The model of the API credit ledger, and how its paths are driven on the real api-credit-state.mjs: several real runs, each held by stop.mjs before it writes.
// bash scripts/qa/path-check.sh scripts/lib/api-credit-model/check.mjs
import fs from 'node:fs';
import path from 'node:path';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { setTimeout as sleep } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';
import { TMP, pathCheck } from '../../qa/path-check.mjs';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const PROGRAM = 'lib/api-credit-state.mjs';
const STOPPED = { Read: ['ledger-locked-or-unwritable', 'insufficient-headroom'], Settle: ['already-settled'] };

const MODELS = {
  SpendLedger: { constant: 'Fault', good: 'none', file: PROGRAM, drive, faults: {
    nolock: ['BooksMatchJobs', ['    takeLock(lock, env); held = true;\n    if (ledgerPathOf', '    lock += `.${process.pid}`; mkdirSync(lock); held = true;\n    if (ledgerPathOf', 1]],
    cap: ['NeverOverCap', ['if (enforce && overEstimate) return', 'if (false) return', 1]],
    twice: ['BooksMatchJobs', ["if (job.status === 'settled' && !reprice) refuse('already-settled');", '', 1]],
  } },
};

await pathCheck({ here: HERE, code: path.resolve(HERE, '../..'), copied: [PROGRAM, 'lib/dir-lock.mjs'], models: MODELS });

async function drive(code, steps) {
  const root = fs.realpathSync(fs.mkdtempSync(path.join(TMP, 'ledger.')));
  const ledger = path.join(root, 'ledger.json');
  const account = (name) => ({ organization_id: `org-${name}`, cycle_id: `cycle-${name}`, cap_usd: '3' });
  fs.writeFileSync(path.join(root, 'config.json'), JSON.stringify({ version: 1, enforce_budget: true, ledger_path: ledger, accounts: { A: account('a'), B: account('b') } }));
  fs.writeFileSync(ledger, '{"version":1,"accounts":{}}\n');
  const booked = () => {
    const sum = { A: 0, B: 0 };
    for (const [name, a] of Object.entries(JSON.parse(fs.readFileSync(ledger, 'utf8')).accounts)) {
      for (const job of Object.values(a.jobs)) sum[name] += Number(job.status === 'settled' ? job.actual_usd : job.maximum_usd);
    }
    return sum;
  };
  const started = [];
  const start = (name, on, ...args) => {
    const dir = fs.mkdtempSync(path.join(root, `${name}.`));
    const env = { PATH: process.env.PATH, HOME: root, HIMMEL_API_ACCOUNT: on, HIMMEL_API_CREDIT_CONFIG: path.join(root, 'config.json'), HIMMEL_API_CREDIT_SNAPSHOT: path.join(root, 'none.json'), HIMMEL_API_SNAPSHOT_OPTIONAL: '1', HIMMEL_API_LOCK_WAIT_MS: '0', STOP_DIR: dir, STOP_BEFORE: ledger };
    const p = spawn(process.execPath, ['--import', path.join(HERE, 'stop.mjs'), path.join(code, PROGRAM), ...args], { env, stdio: ['ignore', 'pipe', 'inherit'] });
    let out = '';
    p.stdout.on('data', (d) => { out += d; });
    const end = new Promise((done) => { p.on('close', () => done(JSON.parse(out))); });
    const stop = (async () => { while (!fs.existsSync(path.join(dir, 'at')) && p.exitCode === null) await sleep(20); return p.exitCode === null ? 'stop' : end; })();
    const run = { stop, go() { fs.writeFileSync(path.join(dir, 'go'), ''); return end; } };
    started.push(run);
    return run;
  };

  const runs = {};
  try {
    for (let i = 1; i < steps.length; i++) {
      const { action, vars } = steps[i];
      const before = steps[i - 1].vars;
      const p = Object.keys(vars.pc).find((k) => vars.pc[k] !== before.pc[k] || vars.status[k] !== before.status[k]);
      let said;
      if (action === 'Read') {
        runs[p] = start(p, vars.want[p], 'reserve', '--id', `job-${p}`, '--usd', '2');
        said = await runs[p].stop;
      } else if (action === 'Admit') {
        said = await runs[p].go();
        assert.equal(said.verdict, 'PROCEED', JSON.stringify(said));
      } else if (action === 'Settle') {
        const run = start(p, vars.account[p], 'settle', '--id', `job-${p}`, '--usd', vars.status[p] === 'settled' ? '1' : '0', '--completion', 'verified');
        said = await run.stop;
        if (said === 'stop') said = await run.go();
      }
      if (said && said !== 'stop' && said.verdict !== 'PROCEED') {
        console.log(`step ${i} (${action} ${p}): ${JSON.stringify(said)}`);
        assert.ok(STOPPED[action]?.includes(said.reason), `the program stopped for another reason: ${said.reason}`);
        return true;
      }
      assert.deepEqual(booked(), vars.booked, `step ${i} (${action} ${p}): the ledger is not what the model shows`);
    }
    return false;
  } finally {
    for (const run of started) await run.go();
  }
}
