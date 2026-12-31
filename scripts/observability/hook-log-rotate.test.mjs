// Promise: hook-runs rotation cuts by rename without losing concurrent writes, packs after 8 days, drops after 90 days, keeps readers identical with missing at 0, and runs from update modes only.
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { once } from 'node:events';
import {
  chmodSync, copyFileSync, existsSync, mkdirSync, readdirSync, readFileSync,
  writeFileSync,
} from 'node:fs';
import { dirname, join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { gunzipSync, gzipSync } from 'node:zlib';
import { makeTmpDir } from '../lib/test-tmpdir.mjs';
import {
  chainLogPaths, createChainReader, eachLineOfFileSync, readChainLogs,
  readDenyRows, rollupChain,
} from '../eval/worker-digest/chain-incidents.mjs';
import { compactLedger, ledgerLock, registeredLedger } from './ledger-archive.mjs';
import {
  expandHookLogFiles, formatHookLogPiece, parseHookLogPiece,
  rotateAllHookLogs, rotateHookLog,
} from './hook-log-rotate.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const REPO = join(HERE, '..', '..');
const DAY_MS = 86400000;

function dayShift(baseDay, deltaDays) {
  return new Date(Date.parse(`${baseDay}T00:00:00Z`) + deltaDays * DAY_MS).toISOString().slice(0, 10);
}

function makeRunRow(day, seq, extra) {
  const sec = String(seq % 60).padStart(2, '0');
  const min = String(Math.floor(seq / 60) % 60).padStart(2, '0');
  const outcome = seq % 3 === 0 ? 'deny' : 'allow';
  const hex = seq.toString(16).padStart(12, '0');
  return {
    v: 1,
    ts: `${day}T12:${min}:${sec}.000Z`,
    host: 'test-host',
    origin: 'production',
    event: 'PreToolUse',
    session: `sess-${day}`,
    callId: `call_${day}_${seq}`,
    tool: 'Bash',
    invocation: hex,
    exit: outcome === 'deny' ? 2 : 0,
    elapsed: 10 + (seq % 50),
    fast: false,
    members: [{
      member: 'block-git-stash.sh',
      occurrence: 0,
      outcome,
      reason: 'RULE',
      elapsed: 5,
      budget: 5000,
      ...(outcome === 'deny' ? { denyLine: `refused ${seq}` } : {}),
    }],
    ...(extra ?? {}),
  };
}

const toJsonl = (rows) => rows.map((r) => `${JSON.stringify(r)}\n`).join('');
const sha256 = (buf) => createHash('sha256').update(buf).digest('hex');

test('concurrent writers append during cut with zero lost or duplicated lines', async () => {
  const dir = makeTmpDir('hlog-concurrent-');
  const live = join(dir, 'hook-runs.jsonl');
  const initial = Array.from({ length: 40 }, (_, i) => JSON.stringify(makeRunRow('2026-12-30', i)));
  writeFileSync(live, `${initial.join('\n')}\n`);

  const writerCode = `
    const { appendFileSync } = require('node:fs');
    const [file, workerId, count] = process.argv.slice(1);
    for (let i = 0; i < Number(count); i++) {
      const row = {
        v: 1,
        ts: '2026-12-31T01:00:00.000Z',
        origin: 'production',
        event: 'PreToolUse',
        session: 'w-' + workerId,
        callId: 'call_' + workerId + '_' + i,
        tool: 'Bash',
        invocation: (Number(workerId) * 10000 + i).toString(16).padStart(12, '0'),
        exit: 0,
        elapsed: 3,
        members: [{ member: 'block-git-stash.sh', occurrence: 0, outcome: 'allow', reason: 'RULE', elapsed: 1, budget: 5000 }],
      };
      appendFileSync(file, JSON.stringify(row) + '\\n');
    }
  `;
  const perWorker = 200;
  const workerCount = 3;
  const children = Array.from({ length: workerCount }, (_, w) =>
    spawn(process.execPath, ['-e', writerCode, live, String(w + 1), String(perWorker)], { stdio: 'ignore' }));

  await new Promise((r) => setTimeout(r, 5));
  const [rotA, rotB] = await Promise.all([
    rotateHookLog(live, { now: '2026-12-31T01:05:00Z' }),
    rotateHookLog(live, { now: '2026-12-31T01:05:00Z' }),
  ]);
  const codes = await Promise.all(children.map((c) => once(c, 'exit').then(([code]) => code)));
  assert.deepEqual(codes, [0, 0, 0]);
  assert.equal(rotA.cut.length + rotB.cut.length, 1);

  const files = expandHookLogFiles(live, null);
  const ids = [];
  for (const file of files) {
    if (!existsSync(file)) continue;
    eachLineOfFileSync(file, (line) => {
      if (!line.trim()) return;
      ids.push(JSON.parse(line).callId);
    });
  }
  const expected = new Set(initial.map((l) => JSON.parse(l).callId));
  for (let w = 1; w <= workerCount; w++) {
    for (let i = 0; i < perWorker; i++) expected.add(`call_${w}_${i}`);
  }
  assert.equal(ids.length, expected.size);
  assert.deepEqual(new Set(ids), expected);
});

test('10 and 100 days of pieces keep 8 plain, pack 9..90, drop >90, and preserve foreign files', async () => {
  const today = '2026-12-31';

  for (const span of [10, 100]) {
    const dir = makeTmpDir(`hlog-span-${span}-`);
    const live = join(dir, 'hook-runs.jsonl');
    const foreignZst = join(dir, 'hook-runs.2026-12-10-archive.jsonl.zst');
    const foreignTxt = join(dir, 'unrelated.txt');
    writeFileSync(foreignZst, Buffer.from('foreign-zst-bytes'));
    writeFileSync(foreignTxt, 'keep me\n');

    const originals = new Map();
    for (let age = 1; age <= span; age++) {
      const d = dayShift(today, -age);
      const body = toJsonl([makeRunRow(d, age), makeRunRow(d, age + 1000)]);
      const name = formatHookLogPiece('hook-runs', d, d, null, false);
      writeFileSync(join(dir, name), body);
      originals.set(d, Buffer.from(body));
    }
    const todayBody = toJsonl([makeRunRow(today, 9999)]);
    writeFileSync(live, todayBody);

    await rotateHookLog(live, { now: `${today}T10:00:00Z` });

    assert.equal(readFileSync(live, 'utf8'), todayBody);
    assert.deepEqual(readFileSync(foreignZst), Buffer.from('foreign-zst-bytes'));
    assert.equal(readFileSync(foreignTxt, 'utf8'), 'keep me\n');

    for (let age = 1; age <= span; age++) {
      const d = dayShift(today, -age);
      const plain = join(dir, formatHookLogPiece('hook-runs', d, d, null, false));
      const gz = join(dir, formatHookLogPiece('hook-runs', d, d, null, true));
      if (age <= 8) {
        assert.equal(existsSync(plain), true, `age ${age} plain`);
        assert.equal(existsSync(gz), false, `age ${age} not gz`);
      } else if (age <= 90) {
        assert.equal(existsSync(plain), false, `age ${age} plain removed`);
        assert.equal(existsSync(gz), true, `age ${age} packed`);
        assert.equal(sha256(gunzipSync(readFileSync(gz))), sha256(originals.get(d)));
      } else {
        assert.equal(existsSync(plain), false, `age ${age} plain gone`);
        assert.equal(existsSync(gz), false, `age ${age} gz gone`);
      }
    }
  }

  const colDir = makeTmpDir('hlog-collision-');
  const colLive = join(colDir, 'hook-runs.jsonl');
  const existing = join(colDir, 'hook-runs.2026-12-30_2026-12-30.jsonl');
  writeFileSync(existing, toJsonl([makeRunRow('2026-12-30', 1)]));
  writeFileSync(colLive, toJsonl([makeRunRow('2026-12-30', 2)]));
  const res = await rotateHookLog(colLive, { now: '2026-12-31T00:10:00Z' });
  assert.deepEqual(res.cut, ['hook-runs.2026-12-30_2026-12-30.2.jsonl']);
  assert.equal(existsSync(existing), true);
  assert.equal(parseHookLogPiece('hook-runs.2026-12-10-archive.jsonl.zst'), null);
});

test('stop between pack and remove, and broken gz files, lose nothing and double-count nothing', async () => {
  const dir = makeTmpDir('hlog-recover-');
  const logs = join(dir, '.claude', 'logs');
  mkdirSync(logs, { recursive: true });
  const live = join(logs, 'hook-runs.jsonl');
  const oldDay = '2026-12-15';
  const today = '2026-12-31';
  const window = { firstDay: '2026-12-02', lastDay: today };
  const env = { HOME: dir };

  const pieceRows = [makeRunRow(oldDay, 3), makeRunRow(oldDay, 4), makeRunRow(oldDay, 6)];
  const pieceText = toJsonl(pieceRows);
  const plainPath = join(logs, formatHookLogPiece('hook-runs', oldDay, oldDay, null, false));
  const gzPath = join(logs, formatHookLogPiece('hook-runs', oldDay, oldDay, null, true));
  const liveRows = [makeRunRow(today, 9)];
  writeFileSync(plainPath, pieceText);
  writeFileSync(gzPath, gzipSync(Buffer.from(pieceText)));
  writeFileSync(live, toJsonl(liveRows));

  const reader = createChainReader();
  const duringStopSync = rollupChain(readChainLogs(env, dir, window), window);
  const duringStopAsync = rollupChain(await reader.read(env, dir, window), window);
  const duringStopDenies = readDenyRows(chainLogPaths(env, dir, window).run, window);
  assert.equal(duringStopSync.invocations, 4);
  assert.equal(duringStopSync.audit.duplicates, 0);
  assert.equal(duringStopAsync.invocations, 4);
  assert.equal(duringStopAsync.audit.duplicates, 0);
  assert.equal(duringStopDenies.rows.length, 3);

  await rotateHookLog(live, { now: `${today}T12:00:00Z` });
  assert.equal(existsSync(plainPath), false);
  assert.equal(existsSync(gzPath), true);

  const afterStopSync = rollupChain(readChainLogs(env, dir, window), window);
  const afterStopAsync = rollupChain(await reader.read(env, dir, window), window);
  assert.equal(afterStopSync.invocations, 4);
  assert.equal(afterStopAsync.invocations, 4);
  assert.equal(afterStopAsync.sources.run.missing ?? 0, 0);

  writeFileSync(plainPath, pieceText);
  writeFileSync(gzPath, Buffer.from('corrupt-gzip-payload'));
  const duringCorrupt = rollupChain(readChainLogs(env, dir, window), window);
  assert.equal(duringCorrupt.invocations, 4);
  assert.equal(duringCorrupt.audit.duplicates, 0);

  await rotateHookLog(live, { now: `${today}T12:05:00Z` });
  assert.equal(existsSync(plainPath), false);
  assert.equal(gunzipSync(readFileSync(gzPath)).toString('utf8'), pieceText);
  const afterRepair = rollupChain(await reader.read(env, dir, window), window);
  assert.equal(afterRepair.invocations, 4);
  assert.equal(afterRepair.sources.run.missing ?? 0, 0);

  writeFileSync(gzPath, Buffer.from('broken-orphan-gz'));
  const orphanSync = rollupChain(readChainLogs(env, dir, window), window);
  const orphanAsync = rollupChain(await createChainReader().read(env, dir, window), window);
  assert.equal(orphanSync.sources.run.state, 'error');
  assert.equal(orphanAsync.sources.run.state, 'error');
  assert.equal(orphanSync.invocations, null);
  assert.equal(orphanSync.audit.accepted, 1);
  assert.equal(orphanAsync.audit.accepted, 1);
});

test('both readers match for 7 and 30 days before and after cut/pack/age-out, missing stays 0, override works, and ledger-archive refuses hook-runs', async () => {
  const dir = makeTmpDir('hlog-readers-');
  const logs = join(dir, '.claude', 'logs');
  mkdirSync(logs, { recursive: true });
  const live = join(logs, 'hook-runs.jsonl');
  const today = '2026-12-31';
  const win7 = { firstDay: dayShift(today, -6), lastDay: today };
  const win30 = { firstDay: dayShift(today, -29), lastDay: today };
  const env = { HOME: dir };

  const allRows = [];
  for (let age = 35; age >= 1; age--) {
    const d = dayShift(today, -age);
    allRows.push(makeRunRow(d, age * 10), makeRunRow(d, age * 10 + 1));
  }
  const agedOutDay = dayShift(today, -95);
  writeFileSync(join(logs, formatHookLogPiece('hook-runs', agedOutDay, agedOutDay, null, true)),
    gzipSync(Buffer.from(toJsonl([makeRunRow(agedOutDay, 1)]))));

  for (let age = 35; age >= 2; age--) {
    const d = dayShift(today, -age);
    const pieceRows = allRows.filter((r) => r.ts.startsWith(d));
    writeFileSync(join(logs, formatHookLogPiece('hook-runs', d, d, null, false)), toJsonl(pieceRows));
  }
  const yesterday = dayShift(today, -1);
  writeFileSync(live, toJsonl(allRows.filter((r) => r.ts.startsWith(yesterday))));

  const project = (r) => ({
    state: r.state,
    invocations: r.invocations,
    denials: r.denials,
    events_total: r.events_total,
    by_reason: r.by_reason,
    by_action: r.by_action,
    missing: r.sources.run.missing ?? 0,
    events: r.events.map((e) => [e.ts, e.call_id, e.outcome, e.member]),
  });

  const reader = createChainReader();
  const before7Sync = project(rollupChain(readChainLogs(env, dir, win7), win7));
  const before7Async = project(rollupChain(await reader.read(env, dir, win7), win7));
  const before30Sync = project(rollupChain(readChainLogs(env, dir, win30), win30));
  const before30Async = project(rollupChain(await reader.read(env, dir, win30), win30));
  const beforeDenies30 = readDenyRows(chainLogPaths(env, dir, win30).run, win30).rows.length;
  assert.deepEqual(before7Sync, before7Async);
  assert.deepEqual(before30Sync, before30Async);
  assert.equal(before7Sync.invocations, 12);
  assert.equal(before30Sync.invocations, 58);

  await rotateAllHookLogs(env, dir, { now: `${today}T08:00:00Z` });

  assert.equal(existsSync(live), false);
  assert.equal(existsSync(join(logs, formatHookLogPiece('hook-runs', agedOutDay, agedOutDay, null, true))), false);
  const paths7 = chainLogPaths(env, dir, win7).run;
  const day20 = dayShift(today, -20);
  assert.equal(paths7.some((p) => p.includes(day20)), false);

  const after7Sync = project(rollupChain(readChainLogs(env, dir, win7), win7));
  const after7Async = project(rollupChain(await reader.read(env, dir, win7), win7));
  const after30Sync = project(rollupChain(readChainLogs(env, dir, win30), win30));
  const after30Async = project(rollupChain(await reader.read(env, dir, win30), win30));
  const afterDenies30 = readDenyRows(chainLogPaths(env, dir, win30).run, win30).rows.length;
  assert.deepEqual(after7Sync, before7Sync);
  assert.deepEqual(after7Async, before7Async);
  assert.deepEqual(after30Sync, before30Sync);
  assert.deepEqual(after30Async, before30Async);
  assert.equal(afterDenies30, beforeDenies30);
  assert.equal(after7Async.missing, 0);
  assert.equal(after30Async.missing, 0);

  const ovrDir = makeTmpDir('hlog-override-');
  const ovrFile = join(ovrDir, 'hook-runs.jsonl');
  writeFileSync(ovrFile, toJsonl([makeRunRow(yesterday, 500)]));
  const ovrEnv = { HOME: ovrDir, RUN_HOOK_CHAIN_RUN_LOG: ovrFile };
  await rotateAllHookLogs(ovrEnv, null, { now: `${today}T08:00:00Z` });
  const ovrRolled = rollupChain(readChainLogs(ovrEnv, null, win7), win7);
  assert.equal(ovrRolled.invocations, 1);

  const shipped = JSON.parse(readFileSync(join(HERE, 'ledgers.json'), 'utf8'));
  const archDir = makeTmpDir('hlog-refuse-');
  const archFile = join(archDir, 'hook-runs.jsonl');
  writeFileSync(archFile, toJsonl([makeRunRow(today, 1)]));
  const archOpts = {
    registry: shipped,
    id: 'hook-runs',
    writer: 'scripts/hooks/run-hook-with-bash.js',
    env: { ...process.env, RUN_HOOK_CHAIN_RUN_LOG: archFile },
    cwd: REPO,
  };
  assert.throws(() => registeredLedger(archOpts), /rotation is none, descriptive, or unknown/);
  assert.throws(() => compactLedger(archOpts), /rotation is none, descriptive, or unknown/);
  assert.throws(() => ledgerLock(archFile), /daily-rename-gz|refuses/);
});

test('himmel-update.sh --rebuild-stale rotates hook-runs (git and non-git) while --check and --dry-run do not', () => {
  const buildFixture = (withGit) => {
    const base = makeTmpDir('hlog-upd-');
    const checkout = join(base, 'checkout');
    const home = join(base, 'home');
    mkdirSync(join(checkout, 'scripts', 'guardrails'), { recursive: true });
    mkdirSync(join(checkout, 'scripts', 'lib'), { recursive: true });
    mkdirSync(join(checkout, 'scripts', 'observability'), { recursive: true });
    mkdirSync(join(checkout, 'scripts', 'eval', 'worker-digest'), { recursive: true });
    mkdirSync(join(checkout, '.claude', 'logs'), { recursive: true });
    mkdirSync(home, { recursive: true });

    copyFileSync(join(REPO, 'scripts', 'himmel-update.sh'), join(checkout, 'scripts', 'himmel-update.sh'));
    copyFileSync(join(REPO, 'scripts', 'guardrails', 'lib.sh'), join(checkout, 'scripts', 'guardrails', 'lib.sh'));
    for (const lib of [
      'cadence-format', 'resolve-hermes-py', 'load-dotenv', 'resolve-bun',
      'claude-version', 'update-channel', 'plugin-cache-drift', 'release-check',
    ]) {
      copyFileSync(join(REPO, 'scripts', 'lib', `${lib}.sh`), join(checkout, 'scripts', 'lib', `${lib}.sh`));
    }
    copyFileSync(join(HERE, 'hook-log-rotate.mjs'), join(checkout, 'scripts', 'observability', 'hook-log-rotate.mjs'));
    copyFileSync(join(REPO, 'scripts', 'eval', 'worker-digest', 'chain-incidents.mjs'),
      join(checkout, 'scripts', 'eval', 'worker-digest', 'chain-incidents.mjs'));

    if (withGit) {
      spawnSync('git', ['init', '-q', checkout], { stdio: 'ignore' });
      spawnSync('git', ['-C', checkout, 'config', 'user.email', 'test@example.invalid'], { stdio: 'ignore' });
      spawnSync('git', ['-C', checkout, 'config', 'user.name', 'Test'], { stdio: 'ignore' });
      writeFileSync(join(checkout, 'README.md'), 'fixture\n');
      spawnSync('git', ['-C', checkout, 'add', 'README.md'], { stdio: 'ignore' });
      spawnSync('git', ['-C', checkout, 'commit', '-q', '-m', 'init'], { stdio: 'ignore' });
    } else {
      writeFileSync(join(checkout, 'VERSION'), '0.1.0\n');
    }

    const yesterday = dayShift(new Date().toISOString().slice(0, 10), -1);
    const oldLog = join(checkout, '.claude', 'logs', 'hook-runs.jsonl');
    writeFileSync(oldLog, toJsonl([makeRunRow(yesterday, 1), makeRunRow(yesterday, 2)]));
    return { base, checkout, home, oldLog, expectedPiece: formatHookLogPiece('hook-runs', yesterday, yesterday, null, false) };
  };

  const fx = buildFixture(true);
  const env = {
    PATH: process.env.PATH,
    HOME: fx.home,
    HIMMEL_UPDATE_LOGGING: '1',
  };

  for (const flag of ['--check', '--dry-run']) {
    spawnSync('bash', [join(fx.checkout, 'scripts', 'himmel-update.sh'), flag, '--no-color'], {
      cwd: fx.checkout, env, encoding: 'utf8',
    });
    assert.equal(existsSync(fx.oldLog), true, `${flag} leaves hook-runs.jsonl untouched`);
    assert.deepEqual(readdirSync(dirname(fx.oldLog)), ['hook-runs.jsonl'], `${flag} creates no pieces`);
  }

  const rs = spawnSync('bash', [join(fx.checkout, 'scripts', 'himmel-update.sh'), '--rebuild-stale', '--no-color'], {
    cwd: fx.checkout, env, encoding: 'utf8',
  });
  assert.equal(rs.status, 0, rs.stderr || rs.stdout);
  assert.equal(existsSync(fx.oldLog), false);
  assert.deepEqual(readdirSync(dirname(fx.oldLog)), [fx.expectedPiece]);

  const nonGit = buildFixture(false);
  const ngRes = spawnSync('bash', [join(nonGit.checkout, 'scripts', 'himmel-update.sh'), '--rebuild-stale', '--no-color'], {
    cwd: nonGit.checkout, env: { PATH: process.env.PATH, HOME: nonGit.home, HIMMEL_UPDATE_LOGGING: '1' }, encoding: 'utf8',
  });
  assert.equal(ngRes.status, 0, ngRes.stderr || ngRes.stdout);
  assert.equal(existsSync(nonGit.oldLog), false);
  assert.deepEqual(readdirSync(dirname(nonGit.oldLog)), [nonGit.expectedPiece]);

  if (process.getuid?.() !== 0) {
    const errFx = buildFixture(false);
    chmodSync(errFx.oldLog, 0o000);
    try {
      const warnRes = spawnSync('bash', [join(errFx.checkout, 'scripts', 'himmel-update.sh'), '--rebuild-stale', '--no-color'], {
        cwd: errFx.checkout, env: { PATH: process.env.PATH, HOME: errFx.home, HIMMEL_UPDATE_LOGGING: '1' }, encoding: 'utf8',
      });
      assert.equal(warnRes.status, 0);
      assert.match(warnRes.stderr, /warn: hook log rotation failed \(non-fatal\)/);
    } finally {
      chmodSync(errFx.oldLog, 0o644);
    }
  }
});
