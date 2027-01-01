// Promise: hook-runs rotation cuts by unique rename without losing open-fd or concurrent writes, packs into 64 MB gzip parts after 8 days, drops after 90 days, keeps readers consistent across races with missing on live files only, and rotates listed projects from update modes.
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { once } from 'node:events';
import {
  appendFileSync, chmodSync, closeSync, copyFileSync, existsSync, mkdirSync,
  openSync, readdirSync, readFileSync, symlinkSync, unlinkSync, writeFileSync, writeSync,
} from 'node:fs';
import { dirname, join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { gunzipSync, gzipSync } from 'node:zlib';
import { makeTmpDir } from '../lib/test-tmpdir.mjs';
import {
  createChainReader, eachRunLogLineSync, readChainDenyRows, readChainLogs,
  readDenyRows, rollupChain,
} from '../eval/worker-digest/chain-incidents.mjs';
import { compactLedger, ledgerLock, registeredLedger } from './ledger-archive.mjs';
import {
  isEntryInvocation, listWindowPieces, parseHookLogPiece, rotateAllHookLogs, rotateHookLog,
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
    ts: `${day}T12:${min}:${sec}.000Z`,
    v: 1,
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

test('writer holding open fd across rename and concurrent writers lose and double nothing', async () => {
  const dir = makeTmpDir('hlog-openfd-');
  const live = join(dir, 'hook-runs.jsonl');
  const rowA = makeRunRow('2026-12-30', 1);
  const rowB = makeRunRow('2026-12-31', 2);
  const rowC = makeRunRow('2026-12-31', 3);

  const fd = openSync(live, 'a');
  try {
    writeSync(fd, toJsonl([rowA]));
    const cut = await rotateHookLog(live, { now: '2026-12-31T00:05:00Z' });
    assert.equal(cut.cut.length, 1);
    assert.equal(existsSync(live), false);
    writeSync(fd, toJsonl([rowB]));
  } finally {
    closeSync(fd);
  }
  appendFileSync(live, toJsonl([rowC]));

  const ids = [];
  eachRunLogLineSync([live], { firstDay: '2026-12-30', lastDay: '2026-12-31' }, (line) => {
    if (line.trim()) ids.push(JSON.parse(line).callId);
  });
  assert.deepEqual(ids.sort(), [rowA.callId, rowB.callId, rowC.callId].sort());

  const concDir = makeTmpDir('hlog-concurrent-');
  const concLive = join(concDir, 'hook-runs.jsonl');
  const initial = Array.from({ length: 30 }, (_, i) => makeRunRow('2026-12-30', i));
  writeFileSync(concLive, toJsonl(initial));
  const writerCode = `
    const { appendFileSync } = require('node:fs');
    const [file, workerId] = process.argv.slice(1);
    let i = 0, stopping = false;
    const writeOne = () => {
      const row = {
        v: 1, ts: '2026-12-31T01:00:00.000Z', origin: 'production', event: 'PreToolUse',
        session: 'w-' + workerId, callId: 'call_' + workerId + '_' + i, tool: 'Bash',
        invocation: (Number(workerId) * 1000000 + i).toString(16).padStart(12, '0'), exit: 0, elapsed: 3,
        members: [{ member: 'block-git-stash.sh', occurrence: 0, outcome: 'allow', reason: 'RULE', elapsed: 1, budget: 5000 }],
      };
      appendFileSync(file, JSON.stringify(row) + '\\n');
      i++;
    };
    const pump = () => {
      writeOne();
      if (stopping) { process.stdout.write('done ' + i + '\\n'); return; }
      setImmediate(pump);
    };
    process.stdin.once('end', () => { stopping = true; });
    process.stdin.resume();
    writeOne();
    process.stdout.write('ready\\n');
    setImmediate(pump);
  `;
  const children = Array.from({ length: 3 }, (_, w) =>
    spawn(process.execPath, ['-e', writerCode, concLive, String(w + 1)], { stdio: ['pipe', 'pipe', 'ignore'] }));
  const exits = children.map((c) => once(c, 'exit').then(([code]) => code));
  const outputs = children.map(() => '');
  const ready = children.map((c, idx) => new Promise((resolve, reject) => {
    let signaled = false;
    c.stdout.setEncoding('utf8');
    c.stdout.on('data', (chunk) => {
      outputs[idx] += chunk;
      if (!signaled && outputs[idx].includes('ready\n')) {
        signaled = true;
        resolve();
      }
    });
    c.stdout.once('end', () => {
      if (!signaled) reject(new Error('writer closed stdout before signaling ready'));
    });
  }));
  const ended = children.map((c) => once(c.stdout, 'end'));
  let r1, r2;
  try {
    await Promise.all(ready);
    [r1, r2] = await Promise.all([
      rotateHookLog(concLive, { now: '2026-12-31T01:05:00Z' }),
      rotateHookLog(concLive, { now: '2026-12-31T01:05:00Z' }),
    ]);
  } finally {
    for (const c of children) c.stdin.end();
  }
  const [codes] = await Promise.all([Promise.all(exits), Promise.all(ended)]);
  assert.deepEqual(codes, [0, 0, 0]);
  assert.equal(r1.cut.length + r2.cut.length, 1);
  assert.equal(existsSync(concLive), true);

  const counts = outputs.map((out) => {
    const m = out.match(/done (\d+)\n/);
    assert.ok(m, `missing done count in ${JSON.stringify(out)}`);
    const n = Number(m[1]);
    assert.ok(n >= 2, `expected writes before and after rotation, got ${n}`);
    return n;
  });
  const got = [];
  eachRunLogLineSync([concLive], {}, (line) => { if (line.trim()) got.push(JSON.parse(line).callId); });
  const expected = new Set(initial.map((r) => r.callId));
  for (let w = 0; w < 3; w++) for (let i = 0; i < counts[w]; i++) expected.add(`call_${w + 1}_${i}`);
  assert.equal(got.length, expected.size);
  assert.deepEqual(new Set(got), expected);
});

test('two overlapping runs pack multi-part pieces cleanly and split on line boundaries under maxPartBytes', async () => {
  const dir = makeTmpDir('hlog-multipart-');
  const live = join(dir, 'hook-runs.jsonl');
  const oldDay = '2026-12-10';
  const rows = Array.from({ length: 80 }, (_, i) => makeRunRow(oldDay, i));
  const original = toJsonl(rows);
  const plainName = `hook-runs.${oldDay}_${oldDay}.u1-1-1.jsonl`;
  writeFileSync(join(dir, plainName), original);
  writeFileSync(live, toJsonl([makeRunRow('2026-12-30', 999)]));

  const [a, b] = await Promise.all([
    rotateHookLog(live, { now: '2026-12-31T10:00:00Z', maxPartBytes: 4096 }),
    rotateHookLog(live, { now: '2026-12-31T10:00:00Z', maxPartBytes: 4096 }),
  ]);
  assert.equal(a.cut.length + b.cut.length, 1);
  assert.equal(existsSync(join(dir, plainName)), false);

  const entries = readdirSync(dir);
  assert.equal(entries.some((n) => n.includes('.tmp.')), false);
  const parts = entries.filter((n) => n.startsWith(`hook-runs.${oldDay}_${oldDay}.u1-1-1.p`) && n.endsWith('.jsonl.gz')).sort();
  assert.ok(parts.length >= 4, `expected multiple parts, got ${parts.length}`);

  const unpacked = [];
  for (const name of parts) {
    const plain = gunzipSync(readFileSync(join(dir, name)));
    assert.ok(plain.length <= 4096, `${name} exceeded 4096 bytes: ${plain.length}`);
    assert.equal(plain.at(-1), 10, `${name} did not end on newline`);
    unpacked.push(plain);
  }
  assert.equal(sha256(Buffer.concat(unpacked)), sha256(Buffer.from(original)));

  const got = [];
  eachRunLogLineSync([live], { firstDay: oldDay, lastDay: oldDay }, (line) => {
    if (line.trim()) got.push(JSON.parse(line).callId);
  });
  assert.deepEqual(got, rows.map((r) => r.callId));
});

test('10 and 100 days keep 8 plain, pack 9..90 into parts, drop >90, and preserve foreign files', async () => {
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
      writeFileSync(join(dir, `hook-runs.${d}_${d}.u${age}-1-1.jsonl`), body);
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
      const plain = join(dir, `hook-runs.${d}_${d}.u${age}-1-1.jsonl`);
      const part1 = join(dir, `hook-runs.${d}_${d}.u${age}-1-1.p0001.jsonl.gz`);
      if (age <= 8) {
        assert.equal(existsSync(plain), true, `age ${age} plain`);
        assert.equal(existsSync(part1), false, `age ${age} not gz`);
      } else if (age <= 90) {
        assert.equal(existsSync(plain), false, `age ${age} plain removed`);
        assert.equal(existsSync(part1), true, `age ${age} packed`);
        assert.equal(sha256(gunzipSync(readFileSync(part1))), sha256(originals.get(d)));
      } else {
        assert.equal(existsSync(plain), false, `age ${age} plain gone`);
        assert.equal(existsSync(part1), false, `age ${age} gz gone`);
      }
    }
  }
  assert.equal(parseHookLogPiece('hook-runs.2026-12-10-archive.jsonl.zst'), null);
  assert.equal(parseHookLogPiece('hook-runs.2026-01-01_2026-01-02.backup.jsonl'), null);
  assert.equal(parseHookLogPiece('hook-runs.2026-01-01_2026-01-02.a-1-1.p1.jsonl.gz'), null);
  assert.equal(parseHookLogPiece('hook-runs.2026-01-01_2026-01-02.jsonl'), null);
});

test('row older than first row is still found via 1-day window slack, and older windows skip by name', async () => {
  const dir = makeTmpDir('hlog-slack-');
  const logs = join(dir, '.claude', 'logs');
  mkdirSync(logs, { recursive: true });
  const live = join(logs, 'hook-runs.jsonl');
  const env = { HOME: dir };

  const first = makeRunRow('2026-12-10', 1, { ts: '2026-12-10T00:01:00.000Z' });
  const earlier = makeRunRow('2026-12-09', 2, { ts: '2026-12-09T23:55:00.000Z' });
  writeFileSync(live, toJsonl([first, earlier]));
  await rotateHookLog(live, { now: '2026-12-11T00:05:00Z' });

  const winDec9 = { firstDay: '2026-12-03', lastDay: '2026-12-09' };
  const syncRes = rollupChain(readChainLogs(env, dir, winDec9), winDec9);
  const asyncRes = rollupChain(await createChainReader().read(env, dir, winDec9), winDec9);
  assert.equal(syncRes.invocations, 1);
  assert.equal(asyncRes.invocations, 1);
  assert.equal(listWindowPieces(live, { firstDay: '2026-12-01', lastDay: '2026-12-08' }).length, 0);
});

test('readers handle cut and packing races between listing and opening with zero loss and zero duplicates', async () => {
  const syncCutDir = makeTmpDir('hlog-race-sync-cut-');
  const syncCutLive = join(syncCutDir, 'hook-runs.jsonl');
  const preRows = [makeRunRow('2026-12-30', 1), makeRunRow('2026-12-30', 2)];
  writeFileSync(syncCutLive, toJsonl(preRows));
  const cutIds = [];
  eachRunLogLineSync([syncCutLive], { firstDay: '2026-12-25', lastDay: '2026-12-31' }, (line) => {
    if (line.trim()) cutIds.push(JSON.parse(line).callId);
  }, {
    onPhase(phase) {
      if (phase !== 'after-open-live') return;
      const renamed = join(syncCutDir, 'hook-runs.2026-12-30_2026-12-31.cut1-1-1.jsonl');
      spawnSync(process.execPath, ['-e', 'require("node:fs").renameSync(process.argv[1], process.argv[2])', syncCutLive, renamed]);
      writeFileSync(syncCutLive, toJsonl([makeRunRow('2026-12-31', 3)]));
    },
  });
  assert.deepEqual(cutIds, preRows.map((r) => r.callId));

  const syncPackDir = makeTmpDir('hlog-race-sync-pack-');
  const syncPackLive = join(syncPackDir, 'hook-runs.jsonl');
  const oldRows = [makeRunRow('2026-12-10', 10), makeRunRow('2026-12-10', 11)];
  const oldPlain = join(syncPackDir, 'hook-runs.2026-12-10_2026-12-10.pk1-1-1.jsonl');
  const oldPart = join(syncPackDir, 'hook-runs.2026-12-10_2026-12-10.pk1-1-1.p0001.jsonl.gz');
  writeFileSync(oldPlain, toJsonl(oldRows));
  const packIds = [];
  let packedDuringRead = false;
  eachRunLogLineSync([syncPackLive], { firstDay: '2026-12-05', lastDay: '2026-12-31' }, (line) => {
    if (line.trim()) packIds.push(JSON.parse(line).callId);
  }, {
    onPhase(phase, _live, attempt) {
      if (phase !== 'after-list' || attempt !== 0 || packedDuringRead) return;
      packedDuringRead = true;
      writeFileSync(oldPart, gzipSync(Buffer.from(toJsonl(oldRows))));
      unlinkSync(oldPlain);
    },
  });
  assert.deepEqual(packIds, oldRows.map((r) => r.callId));

  const asyncCutRepo = makeTmpDir('hlog-race-async-cut-');
  const asyncCutLogs = join(asyncCutRepo, '.claude', 'logs');
  mkdirSync(asyncCutLogs, { recursive: true });
  const asyncCutLive = join(asyncCutLogs, 'hook-runs.jsonl');
  const rowOld = makeRunRow('2026-12-30', 21);
  const rowNew = makeRunRow('2026-12-31', 22);
  writeFileSync(asyncCutLive, toJsonl([rowOld]));
  let didAsyncCut = false;
  const cutReader = createChainReader({
    async onPhase(phase, attempt) {
      if (phase !== 'after-list' || attempt !== 0 || didAsyncCut) return;
      didAsyncCut = true;
      await rotateHookLog(asyncCutLive, { now: '2026-12-31T02:00:00Z' });
      writeFileSync(asyncCutLive, toJsonl([rowNew]));
    },
  });
  const win = { firstDay: '2026-12-25', lastDay: '2026-12-31' };
  const asyncCutRes = rollupChain(await cutReader.read({ HOME: asyncCutRepo }, asyncCutRepo, win), win);
  assert.equal(asyncCutRes.invocations, 2);
  assert.equal(asyncCutRes.audit.duplicates, 0);
  assert.equal(asyncCutRes.sources.run.missing ?? 0, 0);

  const asyncPackRepo = makeTmpDir('hlog-race-async-pack-');
  const asyncPackLogs = join(asyncPackRepo, '.claude', 'logs');
  mkdirSync(asyncPackLogs, { recursive: true });
  const asyncPackLive = join(asyncPackLogs, 'hook-runs.jsonl');
  const pRow = makeRunRow('2026-12-10', 31);
  writeFileSync(join(asyncPackLogs, 'hook-runs.2026-12-10_2026-12-10.ap1-1-1.jsonl'), toJsonl([pRow]));
  let didAsyncPack = false;
  const packReader = createChainReader({
    async onPhase(phase, attempt) {
      if (phase !== 'after-list' || attempt !== 0 || didAsyncPack) return;
      didAsyncPack = true;
      await rotateHookLog(asyncPackLive, { now: '2026-12-31T02:00:00Z' });
    },
  });
  const win30 = { firstDay: '2026-12-02', lastDay: '2026-12-31' };
  const asyncPackRes = rollupChain(await packReader.read({ HOME: asyncPackRepo }, asyncPackRepo, win30), win30);
  assert.equal(asyncPackRes.invocations, 1);
  assert.equal(asyncPackRes.audit.duplicates, 0);
  assert.equal(asyncPackRes.sources.run.missing ?? 0, 0);

  const goneRepo = makeTmpDir('hlog-race-async-gone-');
  const goneLogs = join(goneRepo, '.claude', 'logs');
  mkdirSync(goneLogs, { recursive: true });
  const gonePlain = join(goneLogs, 'hook-runs.2026-12-10_2026-12-10.gn1-1-1.jsonl');
  symlinkSync(join(goneLogs, 'no-such-file'), gonePlain);
  const goneReader = createChainReader({
    onPhase(phase, attempt) {
      if (phase !== 'after-list' || attempt !== 0) return;
      unlinkSync(gonePlain);
      writeFileSync(gonePlain.replace(/jsonl$/, 'p0001.jsonl.gz'), gzipSync(Buffer.from(toJsonl([pRow]))));
    },
  });
  const goneRes = rollupChain(await goneReader.read({ HOME: goneRepo }, goneRepo, win30), win30);
  assert.equal(goneRes.invocations, 1);
  assert.equal(goneRes.sources.run.missing ?? 0, 0);
});

test('two pieces packed one after the other during one read are both found', async () => {
  const window = { firstDay: '2026-12-05', lastDay: '2026-12-31' };
  const rows = [makeRunRow('2026-12-10', 1), makeRunRow('2026-12-11', 2)];
  const setup = () => {
    const repo = makeTmpDir('hlog-race-two-');
    const logs = join(repo, '.claude', 'logs');
    mkdirSync(logs, { recursive: true });
    const plain = rows.map((r, i) => {
      const day = r.ts.slice(0, 10);
      const file = join(logs, `hook-runs.${day}_${day}.two${i}-1-1.jsonl`);
      writeFileSync(file, toJsonl([r]));
      return file;
    });
    const pack = (i) => {
      if (!plain[i] || !existsSync(plain[i])) return;
      writeFileSync(plain[i].replace(/jsonl$/, 'p0001.jsonl.gz'), gzipSync(readFileSync(plain[i])));
      unlinkSync(plain[i]);
    };
    return { repo, live: join(logs, 'hook-runs.jsonl'), pack };
  };

  const a = setup(), got = [];
  eachRunLogLineSync([a.live], window, (line) => { if (line.trim()) got.push(JSON.parse(line).callId); }, {
    onPhase(phase, _live, retries) { if (phase === 'after-list') a.pack(retries); },
  });
  assert.deepEqual(got, rows.map((r) => r.callId));

  const b = setup();
  const reader = createChainReader({ onPhase(phase, retries) { if (phase === 'after-list') b.pack(retries); } });
  const res = rollupChain(await reader.read({ HOME: b.repo }, b.repo, window), window);
  assert.equal(res.invocations, 2);
  assert.equal(res.audit.duplicates, 0);
});

test('rows in pieces before the window still give the start of the log and keep it present, test rows do not', async () => {
  const window = { firstDay: '2026-12-25', lastDay: '2026-12-31' };
  const oldRow = makeRunRow('2026-12-01', 1), newRow = makeRunRow('2026-12-31', 2);
  const outOfOrder = [makeRunRow('2026-12-02', 3), oldRow];
  const refused = new Map([['block-git-stash.sh', [
    { session: 'sess-other', ids: ['call_other'], count: 1, last: Date.parse('2026-12-28T10:00:00Z') },
  ]]]);
  const repo = makeTmpDir('hlog-start-');
  const logs = join(repo, '.claude', 'logs');
  mkdirSync(logs, { recursive: true });
  const live = join(logs, 'hook-runs.jsonl');
  const read = async () => {
    const chains = [readChainLogs({ HOME: repo }, repo, window), await createChainReader().read({ HOME: repo }, repo, window)];
    return chains.map((chain) => {
      const gap = rollupChain(chain, { ...window, refused }).gaps['block-git-stash.sh'];
      return [gap.before_reasons_logged, gap.not_established, gap.run_log_start];
    });
  };
  const twice = (row) => [row, row];
  const oldPiece = join(logs, 'hook-runs.2026-12-02_2026-12-03.st-1-1.jsonl');

  writeFileSync(live, toJsonl([...outOfOrder, newRow]));
  const before = await read();
  assert.deepEqual(before, twice([0, 1, oldRow.ts]));

  writeFileSync(oldPiece, toJsonl(outOfOrder));
  writeFileSync(live, toJsonl([newRow]));
  assert.deepEqual(await read(), before);

  unlinkSync(live);
  assert.deepEqual(await read(), before);
  assert.equal(readChainDenyRows({ HOME: repo }, repo, window).readable, 1);

  unlinkSync(oldPiece);
  const parts = outOfOrder.map((row, i) => {
    const part = oldPiece.replace(/jsonl$/, `p000${i + 1}.jsonl.gz`);
    writeFileSync(part, gzipSync(Buffer.from(toJsonl([row]))));
    return part;
  });
  assert.deepEqual(await read(), before);

  for (const part of parts) unlinkSync(part);
  const overMidnight = [
    [oldPiece, [makeRunRow('2026-12-02', 3)]],
    [join(logs, 'hook-runs.2026-12-03_2026-12-04.nx-1-1.jsonl'),
      [makeRunRow('2026-12-03', 4), makeRunRow('2026-12-02', 5, { ts: '2026-12-02T10:00:00.000Z' })]],
  ];
  for (const [file, rows] of overMidnight) writeFileSync(file, toJsonl(rows));
  assert.deepEqual(await read(), twice([0, 1, '2026-12-02T10:00:00.000Z']));

  for (const [file] of overMidnight) unlinkSync(file);
  writeFileSync(join(logs, 'hook-runs.2026-12-01_2026-12-02.te-1-1.jsonl'), toJsonl([{ ...oldRow, origin: 'test' }]));
  writeFileSync(live, toJsonl([newRow]));
  assert.deepEqual(await read(), twice([1, 0, newRow.ts]));
});

test('a log folder that cannot be listed is an error for both readers and for the rotation, not an empty folder', async (t) => {
  if (process.getuid?.() === 0) return t.skip('root reads every folder');
  const window = { firstDay: '2026-12-25', lastDay: '2026-12-31' };
  const repo = makeTmpDir('hlog-unlistable-');
  const logs = join(repo, '.claude', 'logs');
  mkdirSync(logs, { recursive: true });
  const live = join(logs, 'hook-runs.jsonl');
  writeFileSync(join(logs, 'hook-runs.2026-12-29_2026-12-30.un-1-1.jsonl'), toJsonl([makeRunRow('2026-12-29', 1)]));
  writeFileSync(live, toJsonl([makeRunRow('2026-12-31', 2)]));
  chmodSync(logs, 0o300);
  try {
    assert.equal(rollupChain(readChainLogs({ HOME: repo }, repo, window), window).sources.run.state, 'error');
    assert.equal(rollupChain(await createChainReader().read({ HOME: repo }, repo, window), window).sources.run.state, 'error');
    assert.throws(() => eachRunLogLineSync([live], window, () => {}, { strict: true }), /EACCES/);
    const { errors } = await rotateAllHookLogs({ HOME: repo }, repo, { now: '2026-12-31T10:00:00Z' });
    assert.deepEqual(errors.map((e) => e.path), [live]);
  } finally {
    chmodSync(logs, 0o700);
  }
});

test('stop between pack and remove, and broken packed parts, lose nothing and double-count nothing', async () => {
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
  const plainPath = join(logs, `hook-runs.${oldDay}_${oldDay}.r1-1-1.jsonl`);
  const partPath = join(logs, `hook-runs.${oldDay}_${oldDay}.r1-1-1.p0001.jsonl.gz`);
  writeFileSync(plainPath, pieceText);
  writeFileSync(partPath, gzipSync(Buffer.from(pieceText)));
  writeFileSync(live, toJsonl([makeRunRow(today, 9)]));

  const reader = createChainReader();
  const duringStopSync = rollupChain(readChainLogs(env, dir, window), window);
  const duringStopAsync = rollupChain(await reader.read(env, dir, window), window);
  assert.equal(duringStopSync.invocations, 4);
  assert.equal(duringStopSync.audit.duplicates, 0);
  assert.equal(duringStopAsync.invocations, 4);
  assert.equal(duringStopAsync.audit.duplicates, 0);

  writeFileSync(partPath, Buffer.from('corrupt-gzip-payload'));
  assert.equal(rollupChain(readChainLogs(env, dir, window), window).invocations, 4);

  await rotateHookLog(live, { now: `${today}T12:00:00Z` });
  assert.equal(existsSync(plainPath), false);
  assert.equal(gunzipSync(readFileSync(partPath)).toString('utf8'), pieceText);
  const afterRepair = rollupChain(await reader.read(env, dir, window), window);
  assert.equal(afterRepair.invocations, 4);
  assert.equal(afterRepair.sources.run.missing ?? 0, 0);

  writeFileSync(partPath, Buffer.from('broken-orphan-gz'));
  const orphanSync = rollupChain(readChainLogs(env, dir, window), window);
  const orphanAsync = rollupChain(await createChainReader().read(env, dir, window), window);
  assert.equal(orphanSync.sources.run.state, 'error');
  assert.equal(orphanAsync.sources.run.state, 'error');
  assert.equal(orphanSync.audit.accepted, 1);
  assert.equal(orphanAsync.audit.accepted, 1);
});

test('both readers match for 7 and 30 days across cut/pack/age-out, missing tracks live files only, --log reads one file, and ledger-archive refuses hook-runs', async () => {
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
  const day90 = dayShift(today, -90);
  const agingPiece = join(logs, `hook-runs.${day90}_${day90}.a90-1-1.p0001.jsonl.gz`);
  writeFileSync(agingPiece, gzipSync(Buffer.from(toJsonl([makeRunRow(day90, 1)]))));

  for (let age = 35; age >= 2; age--) {
    const d = dayShift(today, -age);
    writeFileSync(join(logs, `hook-runs.${d}_${d}.u${age}-1-1.jsonl`), toJsonl(allRows.filter((r) => r.ts.startsWith(d))));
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
  const winAll = { firstDay: day90, lastDay: today };
  assert.equal(rollupChain(await reader.read(env, dir, winAll), winAll).sources.run.missing ?? 0, 0);

  const before7Sync = project(rollupChain(readChainLogs(env, dir, win7), win7));
  const before7Async = project(rollupChain(await reader.read(env, dir, win7), win7));
  const before30Sync = project(rollupChain(readChainLogs(env, dir, win30), win30));
  const before30Async = project(rollupChain(await reader.read(env, dir, win30), win30));
  const beforeDenies30 = readChainDenyRows(env, dir, win30).rows.length;
  assert.deepEqual(before7Sync, before7Async);
  assert.deepEqual(before30Sync, before30Async);

  await rotateAllHookLogs(env, dir, { now: `${dayShift(today, 2)}T08:00:00Z` });
  assert.equal(existsSync(live), false);
  assert.equal(existsSync(agingPiece), false);
  assert.equal(listWindowPieces(live, win7).some((p) => p.path.includes(dayShift(today, -20))), false);

  const after7Sync = project(rollupChain(readChainLogs(env, dir, win7), win7));
  const after7Async = project(rollupChain(await reader.read(env, dir, win7), win7));
  const after30Sync = project(rollupChain(readChainLogs(env, dir, win30), win30));
  const after30Async = project(rollupChain(await reader.read(env, dir, win30), win30));
  const afterAllAsync = rollupChain(await reader.read(env, dir, winAll), winAll);
  const afterDenies30 = readChainDenyRows(env, dir, win30).rows.length;
  assert.deepEqual(after7Sync, before7Sync);
  assert.deepEqual(after7Async, before7Async);
  assert.deepEqual(after30Sync, before30Sync);
  assert.deepEqual(after30Async, before30Async);
  assert.equal(afterAllAsync.sources.run.missing ?? 0, 0);
  assert.equal(afterDenies30, beforeDenies30);

  const delRepo = makeTmpDir('hlog-missing-live-');
  const delLogs = join(delRepo, '.claude', 'logs');
  mkdirSync(delLogs, { recursive: true });
  const delLive = join(delLogs, 'hook-runs.jsonl');
  writeFileSync(delLive, toJsonl([makeRunRow(today, 1)]));
  const delReader = createChainReader();
  await delReader.read({ HOME: delRepo }, delRepo, win7);
  unlinkSync(delLive);
  assert.equal(rollupChain(await delReader.read({ HOME: delRepo }, delRepo, win7), win7).sources.run.missing, 1);

  const singleDir = makeTmpDir('hlog-single-log-');
  const singleLogs = join(singleDir, '.claude', 'logs');
  mkdirSync(singleLogs, { recursive: true });
  const singleLive = join(singleLogs, 'hook-runs.jsonl');
  writeFileSync(singleLive, toJsonl([makeRunRow(today, 3)]));
  writeFileSync(join(singleLogs, `hook-runs.${yesterday}_${today}.s1-1-1.jsonl`), toJsonl([makeRunRow(yesterday, 6)]));
  assert.equal(readDenyRows([singleLive], win7).rows.length, 1);
  assert.equal(readChainDenyRows({ HOME: singleDir }, singleDir, win7).rows.length, 2);
  const fpOut = spawnSync(process.execPath, [
    join(REPO, 'scripts', 'eval', 'guard-fp-eval.mjs'),
    '--dry-run', '--now', `${today}T20:00:00Z`, '--claude-dir', join(singleDir, 'claude'), '--log', singleLive,
  ], { env: { PATH: process.env.PATH, HOME: singleDir }, encoding: 'utf8' });
  assert.equal(fpOut.status, 0, fpOut.stderr);
  assert.match(fpOut.stdout, /^1 refusals,/m);
  const grOut = spawnSync(process.execPath, [
    join(REPO, 'scripts', 'eval', 'guard-replay.mjs'),
    'weekly', '--repo', REPO, '--now', `${today}T20:00:00Z`, '--log', singleLive,
  ], { env: { PATH: process.env.PATH, HOME: singleDir }, encoding: 'utf8' });
  assert.equal(grOut.status, 0, grOut.stderr);
  assert.match(grOut.stdout, /^block-git-stash\.sh\t1\t1\t/m);

  const ovrDir = makeTmpDir('hlog-override-');
  const ovrFile = join(ovrDir, 'hook-runs.jsonl');
  writeFileSync(ovrFile, toJsonl([makeRunRow(yesterday, 500)]));
  const ovrEnv = { HOME: ovrDir, RUN_HOOK_CHAIN_RUN_LOG: ovrFile };
  await rotateAllHookLogs(ovrEnv, null, { now: `${today}T08:00:00Z` });
  assert.equal(rollupChain(readChainLogs(ovrEnv, null, win7), win7).invocations, 1);

  const shipped = JSON.parse(readFileSync(join(HERE, 'ledgers.json'), 'utf8'));
  const archDir = makeTmpDir('hlog-refuse-');
  const archFile = join(archDir, 'hook-runs.jsonl');
  writeFileSync(archFile, toJsonl([makeRunRow(today, 1)]));
  const archOpts = {
    registry: shipped, id: 'hook-runs', writer: 'scripts/hooks/run-hook-with-bash.js',
    env: { ...process.env, RUN_HOOK_CHAIN_RUN_LOG: archFile }, cwd: REPO,
  };
  assert.throws(() => registeredLedger(archOpts), /rotation is none, descriptive, or unknown/);
  assert.throws(() => compactLedger(archOpts), /rotation is none, descriptive, or unknown/);
  assert.throws(() => ledgerLock(archFile), /daily-rename-gz|refuses/);
});

test('himmel-update.sh --rebuild-stale rotates checkout and listed projects (git and non-git) while --check and --dry-run do not', () => {
  const buildFixture = (withGit) => {
    const base = makeTmpDir('hlog-upd-');
    const checkout = join(base, 'checkout');
    const project = join(base, 'other-project');
    const home = join(base, 'home');
    const cache = join(home, '.cache', 'himmel');
    for (const d of [
      join(checkout, 'scripts', 'guardrails'),
      join(checkout, 'scripts', 'lib'),
      join(checkout, 'scripts', 'observability'),
      join(checkout, 'scripts', 'eval', 'worker-digest'),
      join(checkout, 'scripts', 'himmelctl', 'lib'),
      join(checkout, '.claude', 'logs'),
      join(project, '.claude', 'logs'),
      cache,
    ]) mkdirSync(d, { recursive: true });

    copyFileSync(join(REPO, 'scripts', 'himmel-update.sh'), join(checkout, 'scripts', 'himmel-update.sh'));
    copyFileSync(join(REPO, 'scripts', 'guardrails', 'lib.sh'), join(checkout, 'scripts', 'guardrails', 'lib.sh'));
    for (const lib of [
      'cadence-format', 'resolve-hermes-py', 'load-dotenv', 'resolve-bun',
      'claude-version', 'update-channel', 'plugin-cache-drift', 'release-check',
    ]) {
      copyFileSync(join(REPO, 'scripts', 'lib', `${lib}.sh`), join(checkout, 'scripts', 'lib', `${lib}.sh`));
    }
    copyFileSync(join(REPO, 'scripts', 'himmelctl', 'lib', 'state.js'), join(checkout, 'scripts', 'himmelctl', 'lib', 'state.js'));
    copyFileSync(join(REPO, 'scripts', 'himmelctl', 'lib', 'helpers.js'), join(checkout, 'scripts', 'himmelctl', 'lib', 'helpers.js'));
    copyFileSync(join(HERE, 'hook-log-rotate.mjs'), join(checkout, 'scripts', 'observability', 'hook-log-rotate.mjs'));
    copyFileSync(join(REPO, 'scripts', 'eval', 'worker-digest', 'chain-incidents.mjs'),
      join(checkout, 'scripts', 'eval', 'worker-digest', 'chain-incidents.mjs'));

    writeFileSync(join(cache, 'state.json'), JSON.stringify({
      schemaVersion: 1, harness: 'claude', targets: {}, given: { [project]: { items: [] } },
    }));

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
    const projLog = join(project, '.claude', 'logs', 'hook-runs.jsonl');
    writeFileSync(oldLog, toJsonl([makeRunRow(yesterday, 1), makeRunRow(yesterday, 2)]));
    writeFileSync(projLog, toJsonl([makeRunRow(yesterday, 3)]));
    return { base, checkout, project, home, cache, oldLog, projLog, yesterday };
  };

  const fx = buildFixture(true);
  const env = { PATH: process.env.PATH, HOME: fx.home, HIMMELCTL_CACHE_DIR: fx.cache, HIMMEL_UPDATE_LOGGING: '1' };

  for (const flag of ['--check', '--dry-run']) {
    spawnSync('bash', [join(fx.checkout, 'scripts', 'himmel-update.sh'), flag, '--no-color'], {
      cwd: fx.checkout, env, encoding: 'utf8',
    });
    assert.equal(existsSync(fx.oldLog), true, `${flag} leaves checkout log untouched`);
    assert.equal(existsSync(fx.projLog), true, `${flag} leaves listed project log untouched`);
  }

  const rs = spawnSync('bash', [join(fx.checkout, 'scripts', 'himmel-update.sh'), '--rebuild-stale', '--no-color'], {
    cwd: fx.checkout, env, encoding: 'utf8',
  });
  assert.equal(rs.status, 0, rs.stderr || rs.stdout);
  assert.equal(existsSync(fx.oldLog), false);
  assert.equal(readdirSync(dirname(fx.oldLog)).some((n) => parseHookLogPiece(n)?.firstDay === fx.yesterday), true);
  assert.equal(existsSync(fx.projLog), false);
  assert.equal(readdirSync(dirname(fx.projLog)).some((n) => parseHookLogPiece(n)?.firstDay === fx.yesterday), true);

  const nonGit = buildFixture(false);
  const ngEnv = { PATH: process.env.PATH, HOME: nonGit.home, HIMMELCTL_CACHE_DIR: nonGit.cache, HIMMEL_UPDATE_LOGGING: '1' };
  const ngRes = spawnSync('bash', [join(nonGit.checkout, 'scripts', 'himmel-update.sh'), '--rebuild-stale', '--no-color'], {
    cwd: nonGit.checkout, env: ngEnv, encoding: 'utf8',
  });
  assert.equal(ngRes.status, 0, ngRes.stderr || ngRes.stdout);
  assert.equal(existsSync(nonGit.oldLog), false);
  assert.equal(existsSync(nonGit.projLog), false);

  if (process.getuid?.() !== 0) {
    const errFx = buildFixture(false);
    const errEnv = { PATH: process.env.PATH, HOME: errFx.home, HIMMELCTL_CACHE_DIR: errFx.cache, HIMMEL_UPDATE_LOGGING: '1' };
    chmodSync(errFx.oldLog, 0o000);
    try {
      const warnRes = spawnSync('bash', [join(errFx.checkout, 'scripts', 'himmel-update.sh'), '--rebuild-stale', '--no-color'], {
        cwd: errFx.checkout, env: errEnv, encoding: 'utf8',
      });
      assert.equal(warnRes.status, 0);
      assert.match(warnRes.stderr, /warn: hook log rotation failed \(non-fatal\)/);
    } finally {
      chmodSync(errFx.oldLog, 0o644);
    }
  }
});

test('importing hook-log-rotate.mjs under node -e with non-path or self-path argv[1] does not throw or run main', () => {
  const dir = makeTmpDir('hlog-import-');
  const logsDir = join(dir, '.claude', 'logs');
  mkdirSync(logsDir, { recursive: true });
  const live = join(logsDir, 'hook-runs.jsonl');
  const yesterday = dayShift(new Date().toISOString().slice(0, 10), -1);
  writeFileSync(live, toJsonl([makeRunRow(yesterday, 1)]));
  const env = { PATH: process.env.PATH, HOME: dir, HIMMEL_REPO: dir, RUN_HOOK_CHAIN_RUN_LOG: live };
  const modPath = join(HERE, 'hook-log-rotate.mjs');
  const modUrl = pathToFileURL(modPath).href;
  const code = `import { parseHookLogPiece } from ${JSON.stringify(modUrl)}; process.stdout.write(String(typeof parseHookLogPiece));`;
  for (const argv1 of ['not-a-path-argument', JSON.stringify({ payload: 'x'.repeat(5000) }), modPath]) {
    const res = spawnSync(process.execPath, ['--input-type=module', '-e', code, argv1], { encoding: 'utf8', env });
    assert.equal(res.status, 0, res.stderr || res.stdout);
    assert.equal(res.stdout, 'function');
    assert.equal(existsSync(live), true);
    assert.deepEqual(readdirSync(logsDir), ['hook-runs.jsonl']);
  }
  const direct = spawnSync(process.execPath, [modPath, dir], { encoding: 'utf8', env });
  assert.equal(direct.status, 0, direct.stderr || direct.stdout);
  assert.equal(existsSync(live), false);
  assert.equal(readdirSync(logsDir).some((n) => parseHookLogPiece(n)?.firstDay === yesterday), true);

  assert.equal(isEntryInvocation({ metaMain: true, argv1: 'not-a-path', execArgv: ['-e', '1'], moduleUrl: modUrl }), true);
  assert.equal(isEntryInvocation({ metaMain: false, argv1: modPath, execArgv: [], moduleUrl: modUrl }), false);
  assert.equal(isEntryInvocation({ metaMain: undefined, argv1: modPath, execArgv: [], moduleUrl: modUrl }), true);
  assert.equal(isEntryInvocation({ metaMain: undefined, argv1: 'not-a-path-argument', execArgv: [], moduleUrl: modUrl }), false);
  for (const execArgv of [['-e', '1'], ['-e=1'], ['--eval', '1'], ['--eval=1'], ['-p', '1'], ['-p=1'], ['--print', '1'], ['--print=1']]) {
    assert.equal(isEntryInvocation({ metaMain: undefined, argv1: modPath, execArgv, moduleUrl: modUrl }), false);
  }
});
