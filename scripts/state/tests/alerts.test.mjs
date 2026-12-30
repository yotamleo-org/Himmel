// Promise: an alert is one row per cause with its real count and times, told once a day at most, closed when the job is good, and never lost where no rows are kept.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import * as D from '../db.mjs';
import { alert, causeOf, findingsOf } from '../alerts.mjs';

const STATE = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const CLI = path.join(STATE, 'himmel-state.mjs'), SINK = path.join(STATE, '..', 'luna', 'cadence-alert.sh');
const BASE = path.join(os.userInfo().homedir, 'himmel_tmp');
fs.mkdirSync(BASE, { recursive: true, mode: 0o700 });
const SCRATCH = fs.mkdtempSync(path.join(BASE, 'state-alerts.'));
process.on('exit', () => fs.rmSync(SCRATCH, { recursive: true, force: true }));
let seq = 0;

/** A home with cadence-alert.sh as the cadences call it; Telegram is a file. */
function sandbox({ enabled = true, inbox = true } = {}) {
  const root = path.join(SCRATCH, `r${++seq}`), home = path.join(root, 'home'), state = path.join(home, '.himmel', 'state');
  fs.mkdirSync(state, { recursive: true, mode: 0o700 });
  const at = (f) => path.join(root, f), read = (f) => (fs.existsSync(f) ? fs.readFileSync(f, 'utf8').split('\n').filter(Boolean) : []);
  fs.writeFileSync(at('telegram.sh'), `#!/usr/bin/env bash\n[ ! -e "${at('down')}" ] || exit 1\nprintf '%s\\n' "$2" >> "${at('telegram')}"\n`, { mode: 0o755 });
  fs.writeFileSync(at('access.json'), '{"allowFrom":["4242"]}');
  if (inbox) {
    fs.writeFileSync(at('inbox.tsv'), '');
    fs.symlinkSync(at('inbox.tsv'), path.join(state, 'chief-inbox.tsv'));
  }
  const env = { PATH: process.env.PATH, HOME: home, HIMMEL_TMP_ROOT: SCRATCH, HIMMEL_STATE_DB_DIR: path.join(root, 'db'), MERGE_BLOCK_ALERT_CMD: at('telegram.sh'), TELEGRAM_ACCESS_PATH: at('access.json') };
  if (enabled) {
    const r = spawnSync(process.execPath, [CLI, 'enable'], { env, encoding: 'utf8' });
    assert.equal(r.status, 0, r.stderr);
  }
  const sink = (...a) => spawnSync('bash', [SINK, ...a], { env, encoding: 'utf8' });
  const rows = () => { const db = D.openReader(path.join(root, 'db', 'himmel-state.db')); try { return D.listRows(db, { type: 'alert' }); } finally { db.close(); } };
  const direct = (time, ...a) => {
    Object.assign(process.env, { HOME: home, HIMMEL_TMP_ROOT: SCRATCH, HIMMEL_STATE_DB_DIR: env.HIMMEL_STATE_DB_DIR });
    const R = D.resolveRoot(), db = D.openWriter(R.dbPath);
    try { return alert(R, db, a, {}, time); } finally { db.close(); }
  };
  return { root, state, env, at, sink, rows, direct, telegram: () => read(at('telegram')), inbox: () => read(at('inbox.tsv')), log: () => read(path.join(state, 'cadence-alerts.log')) };
}

test('AL1 the same fault in another file or with another number is one cause, another exit code is not', () => {
  const stall = (a, b) => causeOf(`unremediable: gitleaks generic-api-key sessions/2026/12/${a}.md:${b}; gitleaks generic-api-key sessions/x/${b}.md:3`);
  assert.equal(stall('2026-12-30-0834-main', 146), stall('2026-12-29-0121-other', 23));
  assert.equal(causeOf('unremediable: gitleaks generic-api-key sessions/a.md:1'), stall('b', 2));
  assert.equal(causeOf('11 new-high-critical-a5a14470d447e053'), causeOf('76 new-high-critical-04c832252e69b493'));
  assert.notEqual(causeOf('rc-1'), causeOf('rc-128'));
  assert.notEqual(causeOf('the lock could not be taken'), causeOf('node is not installed'));
});

test('AL2 the chief gets one line for a cause, however often it comes, and the row counts and closes by itself', () => {
  const s = sandbox();
  for (let i = 0; i < 3; i++) assert.equal(s.sink('fail', 'state-feed', 'the feed failed', '/x/feed.log', 'old data', 'read the log').status, 0);
  assert.deepEqual([s.telegram().length, s.inbox().length, s.log().length], [0, 1, 3]);
  const [r] = s.rows();
  assert.equal(s.inbox()[0], `state-feed: the feed failed. Cause: old data. Do: read the log. Log: /x/feed.log\t-\t-\tCHIEF: alert ${r.id}`);
  assert.deepEqual([r.state, r.body.count, r.body.who, r.body.worker], ['open', 3, 'chief', 'state-feed']);
  s.sink('fail', 'state-feed', 'the disk is gone', '/x/feed.log');
  assert.equal(s.inbox().length, 2);
  s.sink('clear', 'other-job');
  assert.deepEqual(s.rows().map((x) => x.state), ['open', 'open']);
  s.sink('clear', 'state-feed');
  assert.deepEqual(s.rows().map((x) => [x.state, !!x.body.over]), [['done', true], ['done', true]]);
  s.sink('fail', 'state-feed', 'the feed failed', '/x/feed.log');
  assert.deepEqual([s.rows().length, s.inbox().length], [2, 2]);
  const again = s.rows().find((x) => x.id === r.id);
  assert.deepEqual([again.state, again.body.count, again.body.over], ['open', 4, '']);
});

test('AL3 what needs the operator or can lose data goes to Telegram and not to the inbox', () => {
  const s = sandbox(), yours = ['vault-stall', 'security-audit', 'snyk-scan', 'vm-maintain-login-box-codex', 'disk-full', 'memory-full', 'backup-failed', 'state-ledger'];
  for (const w of yours) s.sink('fail', w, 'it failed', '/x.log');
  assert.deepEqual(s.telegram().map((l) => l.split(':')[0]), yours);
  assert.deepEqual(s.inbox(), []);
});

test('AL4 a message that reached nobody is due again, without the inbox Telegram gets it, and a sender of its own gets all', () => {
  const s = sandbox({ inbox: false });
  fs.writeFileSync(s.at('down'), '');
  const strict = () => spawnSync('bash', [SINK, 'fail', 'state-feed', 'the feed failed', '/x.log'], { env: { ...s.env, CADENCE_ALERT_EXIT_ON_SEND_FAIL: '1' } }).status;
  assert.equal(strict(), 1);
  assert.equal(s.rows()[0].body.told, '');
  fs.rmSync(s.at('down'));
  assert.equal(strict(), 0);
  assert.equal(strict(), 0);
  assert.equal(s.telegram().length, 1);
  const own = sandbox();
  spawnSync('bash', [SINK, 'fail', 'audit-x', '3 findings', '/x.log'], { env: { ...own.env, CADENCE_ALERT_SEND_CMD: own.at('own.sh') } });
  assert.deepEqual([own.inbox(), own.rows()[0].body.told], [[], '']);
});

test('AL5 without a database, or with a log of its own, a caller tells as before and keeps no row', () => {
  const s = sandbox({ enabled: false });
  for (let i = 0; i < 2; i++) s.sink('fail', 'state-feed', 'the feed failed', '/x.log');
  assert.deepEqual([s.telegram().length, s.inbox().length], [1, 0]);
  const t = sandbox();
  spawnSync('bash', [SINK, 'fail', 'state-feed', 'the feed failed', '/x.log'], { env: { ...t.env, CADENCE_ALERT_FILE: t.at('own.log') } });
  assert.deepEqual([t.rows().length, t.telegram().length], [0, 1]);
});

test('AL6 within a day a cause that comes back stays quiet, after a day it is told again', () => {
  const s = sandbox(), fail = (time) => s.direct(time, 'fail', 'job', 'it broke', '/x.log', '', '').length;
  const [line] = s.direct('2026-01-01T10:00:00.000Z', 'fail', 'job', 'it broke', '/x.log', '', '');
  s.direct('2026-01-01T10:00:01.000Z', 'told', line.split('\t')[1]);
  assert.equal(fail('2026-01-01T11:00:00.000Z'), 0);
  assert.equal(fail('2026-01-05T11:00:00.000Z'), 0, 'still the same spell');
  s.direct('2026-01-05T12:00:00.000Z', 'clear', 'job');
  assert.equal(fail('2026-01-05T13:00:00.000Z'), 1, 'a new spell, last told four days ago');
  s.direct('2026-01-05T13:00:01.000Z', 'told', line.split('\t')[1]);
  s.direct('2026-01-05T14:00:00.000Z', 'clear', 'job');
  assert.equal(fail('2026-01-05T15:00:00.000Z'), 0, 'back within a day');
  assert.equal(fail('2026-01-06T14:00:00.000Z'), 1, 'and still broken a day later');
  const [r] = s.rows();
  assert.deepEqual([r.body.count, r.body.first, r.body.since], [6, '2026-01-01T10:00:00.000Z', '2026-01-05T15:00:00.000Z']);
});

const DOCTOR = (...lines) => ['himmel-doctor', '', ...lines, '', 'Summary: x'].join('\n');
test('AL7 every finding of the doctor is its own row: a FAIL is told, a WARN stands on the page only, a gone one is over', () => {
  const s = sandbox(), out = s.at('doctor.log');
  fs.writeFileSync(out, DOCTOR('FAIL C1-hooks: no hook', '  → bash fix.sh  # why', 'WARN C2-size: 3 big', 'FAIL C131-state-backup: 2 days old'));
  assert.deepEqual(findingsOf(fs.readFileSync(out, 'utf8')).map((f) => [f.cause, f.level, f.todo]), [['C1-hooks', 'FAIL', 'bash fix.sh'], ['C2-size', 'WARN', ''], ['C131-state-backup', 'FAIL', '']]);
  assert.equal(s.sink('findings', 'himmel-doctor', out).status, 0);
  assert.equal(s.inbox().length, 1);
  assert.match(s.inbox()[0], /^himmel-doctor: C1-hooks: no hook\. Do: bash fix\.sh\./);
  assert.match(s.telegram()[0], /^himmel-doctor: C131-state-backup: 2 days old\./);
  fs.writeFileSync(out, DOCTOR('WARN C2-size: 4 big'));
  s.sink('findings', 'himmel-doctor', out);
  assert.deepEqual(s.rows().map((r) => [r.body.cause, r.state, r.body.count]).sort(), [['C1-hooks', 'done', 1], ['C131-state-backup', 'done', 1], ['C2-size', 'open', 2]]);
  assert.deepEqual([s.inbox().length, s.telegram().length], [1, 1]);
  assert.equal(sandbox({ enabled: false }).sink('findings', 'himmel-doctor', out).status, 3);
});

test('AL8 the first row brings the old log along with its real numbers; what was never cleared is open and not told again', () => {
  const s = sandbox(), sent = path.join(s.state, 'cadence-alert-sent'), ts = (h) => `${new Date(Date.now() - h * 3_600_000).toISOString().slice(0, 19)}Z`;
  const first = ts(50), reason = '2 new findings: FAIL C1-hooks: no hook; WARN C2-size: 3 big';
  fs.writeFileSync(path.join(s.state, 'cadence-alerts.log'), [`${first} old-job rc-1 /x/a.log`, `${ts(49)} old-job rc-1 /x/b.log`, `${ts(48)} old-job skipped:BANK /x/b.log`,
    `${ts(30)} open-job the feed failed (see the log) /x/c.log`, `${ts(20)} himmel-doctor ${reason} /x/d.log`, ''].join('\n'));
  fs.mkdirSync(sent);
  const hash = crypto.createHash('sha256').update('the feed failed (see the log)').digest('hex').slice(0, 16);
  fs.writeFileSync(path.join(sent, `open-job.${hash}`), '');
  s.sink('fail', 'new-job', 'it broke', '/x/n.log');
  const by = Object.fromEntries(s.rows().map((r) => [`${r.body.worker} ${r.body.cause}`, r]));
  assert.deepEqual(Object.keys(by).sort(), ['himmel-doctor C1-hooks', 'himmel-doctor C2-size', 'new-job it broke', 'old-job rc-1', 'open-job the feed failed (see the log)']);
  assert.deepEqual([by['old-job rc-1'].state, by['old-job rc-1'].body.count, by['old-job rc-1'].body.first, by['old-job rc-1'].body.text], ['done', 2, first, 'it ended with code 1']);
  assert.equal(by['open-job the feed failed (see the log)'].state, 'open');
  assert.equal(s.inbox().length, 1);
  s.sink('fail', 'open-job', 'the feed failed (see the log)', '/x/c.log');
  assert.equal(s.inbox().length, 1);
  s.sink('clear', 'open-job');
  const open = s.rows().find((r) => r.body.worker === 'open-job');
  assert.deepEqual([open.state, open.body.count], ['done', 2]);
});

test('AL9 a text that looks like it holds a secret is kept and told without the text', () => {
  const s = sandbox(), secret = `ghp_${crypto.randomBytes(30).toString('hex').slice(0, 36)}`;
  s.sink('fail', 'state-feed', `the call with ${secret} failed`, '/x.log', `it said ${secret}`);
  const [r] = s.rows();
  assert.match(r.body.text, /left out/);
  assert.ok(!JSON.stringify([s.rows(), s.inbox(), s.telegram()]).includes(secret));
  assert.equal(s.inbox().length, 1);
});

test('AL10 an alert its caller has told itself is a row that nobody is told about again', () => {
  const s = sandbox();
  for (let i = 0; i < 2; i++) assert.equal(s.sink('noted', 'config-audit', 'config.json changed (added: policy.A)', '/x.log').status, 0);
  const [r] = s.rows();
  assert.deepEqual([r.body.count, r.body.who, !!r.body.told, s.telegram().length, s.inbox().length], [2, 'you', true, 0, 0]);
  s.sink('clear', 'config-audit');
  assert.equal(s.rows()[0].state, 'done');
});

test('AL12 a change that got no review is a line for the chief, once per cause, and over when a critic answers', () => {
  const run = (s, call) => spawnSync('bash', ['-c', `. "$1"; ${call}`, '_', path.join(STATE, '..', 'cr', 'critic-alert.sh')], { env: s.env, encoding: 'utf8' });
  const missed = (n) => `critic_loud_alert critics-unavailable critic-no-review "PR ${n} got no review"`;
  const s = sandbox();
  run(s, missed(1));
  run(s, missed(2));
  assert.deepEqual([s.telegram(), s.inbox().length], [[], 1]);
  assert.match(s.inbox()[0], /^critic-review: a change got no review \(critics-unavailable\)\. Cause: PR 1 got no review\./);
  assert.deepEqual(s.rows().map((r) => [r.state, r.body.count, r.body.why]), [['open', 2, 'PR 2 got no review']]);
  run(s, 'critic_alert_over');
  assert.equal(s.rows()[0].state, 'done');
  const none = sandbox({ inbox: false });
  run(none, missed(1));
  run(none, missed(2));
  assert.equal(none.telegram().length, 2);
});

test('AL11 the chief closes the row of a job that is gone, with a reason', () => {
  const s = sandbox();
  s.sink('fail', 'gone-job', 'it broke', '/x.log');
  const { id } = s.rows()[0], cli = (...a) => spawnSync(process.execPath, [CLI, 'alert', ...a], { env: s.env, encoding: 'utf8' }).status;
  assert.equal(cli('close', id, 'the job was removed'), 0);
  assert.deepEqual([s.rows()[0].state, s.rows()[0].body.ended], ['done', 'the job was removed']);
  assert.notEqual(cli('close', 'a-999999', 'x'), 0);
  assert.equal(cli('nothing'), 2);
});
