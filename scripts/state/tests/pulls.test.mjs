import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import * as D from '../db.mjs';

const STATE = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const BASE = path.join(os.userInfo().homedir, 'himmel_tmp');
fs.mkdirSync(BASE, { recursive: true, mode: 0o700 });

const H1 = '1'.repeat(40);
const H2 = '2'.repeat(40);
const H3 = '3'.repeat(40);
const H4 = '4'.repeat(40);
const H5 = '5'.repeat(40);
const H6 = '6'.repeat(40);
const H7 = '7'.repeat(40);
const H8 = '8'.repeat(40);
const H9 = '9'.repeat(40);
const H10 = 'a'.repeat(40);
const T0 = '2026-12-30T12:00:00.000Z';
const T1 = '2026-12-30T12:05:00.000Z';
const T2 = '2026-12-30T12:10:00.000Z';

function openPr(number, title, head, extra = {}) {
  const {
    isDraft = false,
    mergeable = 'MERGEABLE',
    contexts = [{ __typename: 'CheckRun', name: 'unit', status: 'COMPLETED', conclusion: 'SUCCESS', startedAt: '2026-12-30T11:50:00Z' }],
    commitOid = head,
    contextsHasNext = false,
  } = extra;
  return {
    number,
    title,
    isDraft,
    headRefOid: head,
    mergeable,
    commits: {
      nodes: [
        {
          commit: {
            oid: commitOid,
            statusCheckRollup: contexts === null ? null : {
              contexts: { pageInfo: { hasNextPage: contextsHasNext }, nodes: contexts },
            },
          },
        },
      ],
    },
  };
}

function mergedPr(number, title, head, mergedAt) {
  return { number, title, headRefOid: head, mergedAt };
}

function answerBody(open, merged = [], extra = {}) {
  return {
    data: {
      repository: {
        open: { pageInfo: { hasNextPage: extra.openHasNext ?? false }, nodes: open },
      },
      merged: { pageInfo: { hasNextPage: extra.mergedHasNext ?? false }, nodes: merged },
    },
    ...(extra.errors ? { errors: extra.errors } : {}),
  };
}

function fixture(t) {
  const scratch = fs.mkdtempSync(path.join(BASE, 'state-pulls.'));
  t.after(() => fs.rmSync(scratch, { recursive: true, force: true }));
  const root = path.join(scratch, 'db');
  const home = path.join(scratch, 'home');
  const repoDir = path.join(scratch, 'repo');
  const queueDir = path.join(scratch, 'queue');
  fs.mkdirSync(home, { mode: 0o700 });
  fs.mkdirSync(root, { mode: 0o700 });
  fs.mkdirSync(repoDir, { mode: 0o700 });
  fs.mkdirSync(queueDir, { mode: 0o700 });
  const calls = path.join(scratch, 'calls');
  const bodyFile = path.join(scratch, 'answer.json');
  const rcFile = path.join(scratch, 'rc');
  const gh = path.join(scratch, 'gh');
  fs.writeFileSync(gh, `#!/usr/bin/env bash\necho "$*" >>'${calls}'\ncat '${bodyFile}'\nexit "$(cat '${rcFile}')"\n`, { mode: 0o755 });
  const env = {
    PATH: process.env.PATH,
    HOME: home,
    HIMMEL_TMP_ROOT: scratch,
    HIMMEL_STATE_DB_DIR: root,
    TICKET_STATUS_STATE_DIR: home,
    GH_REPO: 'Acme/Primary',
    STATE_FEED_GH_READ: gh,
    HIMMEL_STATE_NOW: T0,
  };
  const cli = (...args) => spawnSync(process.execPath, [path.join(STATE, 'himmel-state.mjs'), ...args], { env, encoding: 'utf8' });
  const ok = (...args) => {
    const r = cli(...args);
    assert.equal(r.status, 0, r.stderr + r.stdout);
    return r.stdout;
  };
  ok('enable');
  const dbPath = path.join(root, 'himmel-state.db');
  const q = (sql, ...p) => {
    const db = D.openReader(dbPath);
    try { return db.prepare(sql).all(...p).map((r) => ({ ...r })); } finally { db.close(); }
  };
  const pullRows = () => q("SELECT id, state, body, event_id FROM rows WHERE type='pull' ORDER BY json_extract(body,'$.number'), event_id")
    .map((r) => ({ ...r, body: JSON.parse(r.body) }));
  const eventsCount = () => q('SELECT count(*) n FROM events')[0].n;
  const answer = (payload, code = 0) => {
    fs.writeFileSync(bodyFile, typeof payload === 'string' ? payload : JSON.stringify(payload));
    fs.writeFileSync(rcFile, String(code));
  };
  const sync = () => cli('import', 'github-pulls', repoDir);
  const asked = () => (fs.existsSync(calls) ? fs.readFileSync(calls, 'utf8').trim().split('\n').filter(Boolean) : []);
  const seedEvents = (list) => {
    const db = D.openWriter(dbPath);
    try {
      D.acquireLease(db, 'seed-run');
      D.transact(db, (tx) => {
        for (const e of list) tx.append(e);
      }, { fence: { generation: 1, run: 'seed-run' } });
      D.releaseLease(db, 'seed-run');
    } finally { db.close(); }
  };
  const replay = () => {
    const dir = path.join(scratch, 'ledger');
    ok('export', dir);
    assert.match(ok('rebuild', dir), /zero differences/);
  };
  return { env, cli, ok, q, pullRows, eventsCount, answer, sync, asked, seedEvents, replay, queueDir, repoDir, dbPath };
}

test('writes all nine step values in one GitHub call and keeps holds, queue, ticket and replay exact', (t) => {
  const f = fixture(t);
  f.env.HIMMEL_MERGE_QUEUE_DIR = f.queueDir;
  fs.writeFileSync(path.join(f.queueDir, '6'), `${H6}\n`);
  fs.writeFileSync(path.join(f.queueDir, '5'), `${H1}\n`);
  f.seedEvents([
    {
      kind: 'ticket.held', subject: 'ACME-7', actor: 'chief', actor_role: 'ingest', trust: 'claim', source: 'status-log',
      body: { ticket: 'ACME-7', kind: 'gate', reason: 'wait for schema', owner: 'chief', set_at: T0, review_by: '2027-01-05T00:00:00Z', review_synthetic: 0 },
    },
    {
      kind: 'ticket.held', subject: 'ACME-8', actor: 'operator', actor_role: 'ingest', trust: 'claim', source: 'status-log',
      body: { ticket: 'ACME-8', kind: 'operator', reason: 'needs your decision', owner: 'operator', set_at: T0, review_by: '2027-01-05T00:00:00Z', review_synthetic: 0 },
    },
    {
      kind: 'queue.doc', subject: 'queue:wave.md', actor: 'himmel-state', actor_role: 'ingest', trust: 'exec', source: 'tick',
      body: { doc: 'wave.md', repo: 'acme/primary', state: 'active' },
    },
    {
      kind: 'queue.held', subject: 'queue:wave.md', actor: 'himmel-state', actor_role: 'ingest', trust: 'exec', source: 'tick',
      body: { doc: 'wave.md', name: '10' },
    },
  ]);

  f.answer(answerBody(
    [
      openPr(1, 'feat(state): [ACME-1] draft pr', H1, { isDraft: true, contexts: [] }),
      openPr(2, 'fix(state): [ACME-2] running checks', H2, {
        contexts: [
          { __typename: 'CheckRun', name: 'unit', status: 'COMPLETED', conclusion: 'FAILURE', startedAt: '2026-12-30T11:00:00Z' },
          { __typename: 'CheckRun', name: 'unit', status: 'IN_PROGRESS', conclusion: null, startedAt: '2026-12-30T11:55:00Z' },
        ],
      }),
      openPr(3, 'fix(state): [ACME-3] failed check', H3, {
        contexts: [{ __typename: 'CheckRun', name: 'lint', status: 'COMPLETED', conclusion: 'FAILURE', startedAt: '2026-12-30T11:55:00Z' }],
      }),
      openPr(4, 'fix(state): [ACME-4] clashes with main', H4, { mergeable: 'CONFLICTING' }),
      openPr(5, 'feat(state): [ACME-5] green checks', H5),
      openPr(6, 'feat(state): [ACME-6] queued to merge', H6),
      openPr(7, 'feat(state): [ACME-7] chief hold', H7),
      openPr(8, 'feat(state): [ACME-8] operator hold', H8),
      openPr(10, 'chore: no ticket queue hold', H10, { contexts: null }),
    ],
    [
      mergedPr(9, 'feat(state): [ACME-9] merged today', H9, '2026-12-30T10:00:00Z'),
      mergedPr(99, 'feat(state): [ACME-99] merged two days ago', H9, '2026-12-28T10:00:00Z'),
    ],
  ));

  const r = f.sync();
  assert.equal(r.status, 0, r.stderr + r.stdout);
  assert.equal(f.asked().length, 1);

  const byNum = new Map(f.pullRows().map((row) => [row.body.number, row]));
  assert.deepEqual([...byNum.keys()].sort((a, b) => a - b), [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]);

  assert.deepEqual(byNum.get(1).body, {
    repo: 'acme/primary', number: 1, ticket: 'ACME-1', head: H1, step: 'Draft', since: T0,
    waits_for: 'agent', hold_reason: '', checks: 'none', conflict: 'no', queued: 'no', merged_at: '',
  });
  assert.deepEqual(byNum.get(2).body, {
    repo: 'acme/primary', number: 2, ticket: 'ACME-2', head: H2, step: 'Checks running', since: T0,
    waits_for: 'agent', hold_reason: '', checks: 'running', conflict: 'no', queued: 'no', merged_at: '',
  });
  assert.deepEqual(byNum.get(3).body, {
    repo: 'acme/primary', number: 3, ticket: 'ACME-3', head: H3, step: 'A check failed', since: T0,
    waits_for: 'agent', hold_reason: '', checks: 'failed', conflict: 'no', queued: 'no', merged_at: '',
  });
  assert.deepEqual(byNum.get(4).body, {
    repo: 'acme/primary', number: 4, ticket: 'ACME-4', head: H4, step: 'Clashes with main', since: T0,
    waits_for: 'agent', hold_reason: '', checks: 'passed', conflict: 'yes', queued: 'no', merged_at: '',
  });
  assert.deepEqual(byNum.get(5).body, {
    repo: 'acme/primary', number: 5, ticket: 'ACME-5', head: H5, step: 'Checks passed', since: T0,
    waits_for: 'chief', hold_reason: '', checks: 'passed', conflict: 'no', queued: 'no', merged_at: '',
  });
  assert.deepEqual(byNum.get(6).body, {
    repo: 'acme/primary', number: 6, ticket: 'ACME-6', head: H6, step: 'Queued to merge', since: T0,
    waits_for: 'merge program', hold_reason: '', checks: 'passed', conflict: 'no', queued: 'yes', merged_at: '',
  });
  assert.deepEqual(byNum.get(7).body, {
    repo: 'acme/primary', number: 7, ticket: 'ACME-7', head: H7, step: 'On hold', since: T0,
    waits_for: 'chief', hold_reason: 'wait for schema', checks: 'passed', conflict: 'no', queued: 'no', merged_at: '',
  });
  assert.deepEqual(byNum.get(8).body, {
    repo: 'acme/primary', number: 8, ticket: 'ACME-8', head: H8, step: 'Waiting for you', since: T0,
    waits_for: 'you', hold_reason: 'needs your decision', checks: 'passed', conflict: 'no', queued: 'no', merged_at: '',
  });
  assert.equal(byNum.get(9).state, 'merged');
  assert.deepEqual(byNum.get(9).body, {
    repo: 'acme/primary', number: 9, ticket: 'ACME-9', head: H9, step: 'Merged', since: '2026-12-30T10:00:00Z',
    waits_for: '', hold_reason: '', checks: 'none', conflict: 'no', queued: 'no', merged_at: '2026-12-30T10:00:00Z',
  });
  assert.deepEqual(byNum.get(10).body, {
    repo: 'acme/primary', number: 10, ticket: '', head: H10, step: 'On hold', since: T0,
    waits_for: 'chief', hold_reason: '', checks: 'none', conflict: 'no', queued: 'no', merged_at: '',
  });

  f.replay();
});

test('unchanged pull request writes no event, new head resets since, and closed unmerged PR is closed', (t) => {
  const f = fixture(t);
  f.answer(answerBody([
    openPr(11, 'feat: [ACME-11] stays same', H1),
    openPr(12, 'feat: [ACME-12] gets new head', H2),
    openPr(13, 'feat: [ACME-13] will close', H3),
  ]));
  assert.equal(f.sync().status, 0);
  const countAfterFirst = f.eventsCount();

  f.env.HIMMEL_STATE_NOW = T1;
  assert.equal(f.sync().status, 0);
  assert.equal(f.eventsCount(), countAfterFirst);

  f.env.HIMMEL_STATE_NOW = T2;
  f.answer(answerBody([
    openPr(11, 'feat: [ACME-11] stays same', H1),
    openPr(12, 'feat: [ACME-12] gets new head', H4),
  ]));
  assert.equal(f.sync().status, 0);
  const rows = new Map(f.pullRows().map((r) => [r.body.number, r]));
  assert.equal(rows.get(11).body.since, T0);
  assert.equal(rows.get(12).body.head, H4);
  assert.equal(rows.get(12).body.since, T2);
  assert.equal(rows.get(13).state, 'closed');
  f.replay();
});

test('unset HIMMEL_MERGE_QUEUE_DIR always sets queued to no', (t) => {
  const f = fixture(t);
  delete f.env.HIMMEL_MERGE_QUEUE_DIR;
  fs.writeFileSync(path.join(f.queueDir, '20'), H1);
  f.answer(answerBody([openPr(20, 'feat: [ACME-20] green', H1)]));
  assert.equal(f.sync().status, 0);
  const [row] = f.pullRows();
  assert.equal(row.body.queued, 'no');
  assert.equal(row.body.step, 'Checks passed');
});

test('failed or partial GitHub answers write nothing and keep existing rows intact', (t) => {
  const f = fixture(t);
  f.answer(answerBody([openPr(30, 'feat: [ACME-30] open', H1)]));
  assert.equal(f.sync().status, 0);
  const beforeCount = f.eventsCount();
  const beforeRows = f.pullRows();

  const badAnswers = [
    ['non-zero exit', answerBody([]), 1],
    ['invalid json', '{not-json', 0],
    ['graphql errors', answerBody([], [], { errors: [{ message: 'rate limited' }] }), 0],
    ['truncated open page', answerBody([], [], { openHasNext: true }), 0],
    ['truncated merged page', answerBody([], [], { mergedHasNext: true }), 0],
    ['truncated checks', answerBody([openPr(30, 'feat: [ACME-30] open', H1, { contextsHasNext: true })]), 0],
    ['mismatched commit oid', answerBody([openPr(30, 'feat: [ACME-30] open', H1, { commitOid: H2 })]), 0],
    ['missing repository', { data: { merged: { pageInfo: { hasNextPage: false }, nodes: [] } } }, 0],
  ];

  for (const [label, payload, code] of badAnswers) {
    f.answer(payload, code);
    const r = f.sync();
    assert.notEqual(r.status, 0, label);
    assert.equal(f.eventsCount(), beforeCount, label);
    assert.deepEqual(f.pullRows(), beforeRows, label);
  }
});

test('general row commands cannot open or modify pull rows', (t) => {
  const f = fixture(t);
  f.answer(answerBody([openPr(40, 'feat: [ACME-40] open', H1)]));
  assert.equal(f.sync().status, 0);
  const [row] = f.pullRows();
  const beforeCount = f.eventsCount();

  const openRes = f.cli('row', 'open', JSON.stringify({ type: 'pull', actor: 'agent-1', role: 'worker', data: { text: 'fake' } }));
  assert.notEqual(openRes.status, 0);
  const claimRes = f.cli('row', 'claim', JSON.stringify({ id: row.id, actor: 'agent-1', role: 'worker' }));
  assert.notEqual(claimRes.status, 0);
  const answerRes = f.cli('row', 'answer', JSON.stringify({ id: row.id, actor: 'chief-1', role: 'chief', data: { answer: 'no' } }));
  assert.notEqual(answerRes.status, 0);
  assert.equal(f.eventsCount(), beforeCount);
});

test('open PR merges, ages out past a day, released holds clear, and StatusContext checks work', (t) => {
  const f = fixture(t);
  f.seedEvents([
    {
      kind: 'ticket.held', subject: 'ACME-50', actor: 'operator', actor_role: 'ingest', trust: 'claim', source: 'status-log',
      body: { ticket: 'ACME-50', kind: 'operator', reason: 'check this', owner: 'operator', set_at: T0, review_by: '2027-01-05T00:00:00Z', review_synthetic: 0 },
    },
    {
      kind: 'queue.doc', subject: 'queue:old.md', actor: 'himmel-state', actor_role: 'ingest', trust: 'exec', source: 'tick',
      body: { doc: 'old.md', repo: 'acme/primary', state: 'active' },
    },
    {
      kind: 'queue.held', subject: 'queue:old.md', actor: 'himmel-state', actor_role: 'ingest', trust: 'exec', source: 'tick',
      body: { doc: 'old.md', name: '51' },
    },
    {
      kind: 'queue.doc', subject: 'queue:old.md', actor: 'himmel-state', actor_role: 'ingest', trust: 'exec', source: 'tick',
      body: { doc: 'old.md', repo: 'acme/primary', state: 'retired' },
    },
  ]);

  f.answer(answerBody([
    openPr(50, 'feat: [ACME-50] held then released', H1, {
      contexts: [{ __typename: 'StatusContext', context: 'ci/build', state: 'SUCCESS', createdAt: '2026-12-30T11:50:00Z' }],
    }),
    openPr(51, 'feat: [ACME-51] retired queue doc ignored', H2, {
      contexts: [{ __typename: 'StatusContext', context: 'ci/build', state: 'PENDING', createdAt: '2026-12-30T11:50:00Z' }],
    }),
  ]));
  assert.equal(f.sync().status, 0);
  let rows = new Map(f.pullRows().map((r) => [r.body.number, r]));
  assert.equal(rows.get(50).body.step, 'Waiting for you');
  assert.equal(rows.get(51).body.step, 'Checks running');
  assert.equal(rows.get(51).body.checks, 'running');

  f.seedEvents([
    {
      kind: 'ticket.hold-released', subject: 'ACME-50', actor: 'operator', actor_role: 'ingest', trust: 'claim', source: 'status-log',
      body: { ticket: 'ACME-50', reason: 'done' },
    },
  ]);
  f.env.HIMMEL_STATE_NOW = T1;
  assert.equal(f.sync().status, 0);
  rows = new Map(f.pullRows().map((r) => [r.body.number, r]));
  assert.equal(rows.get(50).body.step, 'Checks passed');
  assert.equal(rows.get(50).body.hold_reason, '');
  assert.equal(rows.get(50).body.since, T1);

  f.env.HIMMEL_STATE_NOW = T2;
  f.answer(answerBody([], [mergedPr(50, 'feat: [ACME-50] held then released', H1, T2)]));
  assert.equal(f.sync().status, 0);
  rows = new Map(f.pullRows().map((r) => [r.body.number, r]));
  assert.equal(rows.get(50).state, 'merged');
  assert.equal(rows.get(50).body.step, 'Merged');
  assert.equal(rows.get(50).body.merged_at, T2);
  assert.equal(rows.get(51).state, 'closed');

  f.env.HIMMEL_STATE_NOW = '2027-01-01T12:10:00.000Z';
  f.answer(answerBody([], []));
  assert.equal(f.sync().status, 0);
  rows = new Map(f.pullRows().map((r) => [r.body.number, r]));
  assert.equal(rows.get(50).state, 'gone');
  f.replay();
});
