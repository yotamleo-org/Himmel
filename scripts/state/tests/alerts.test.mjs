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
  for (const w of yours) s.sink('fail', w, 'it failed', '/x.log', 'the reason');
  assert.deepEqual(s.telegram().map((l) => l.split(':')[0]), yours);
  assert.deepEqual(s.inbox(), []);
  s.sink('fail', 'vault-stall', 'something else', '/x.log');
  assert.deepEqual([s.telegram().length, s.inbox().length], [yours.length, 1], 'without a cause it is the chief\'s');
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
  for (let i = 0; i < 2; i++) s.sink('fail', 'state-feed', 'the feed failed', '/x.log', 'old data');
  assert.deepEqual([s.telegram().length, s.inbox().length], [1, 0]);
  const t = sandbox();
  spawnSync('bash', [SINK, 'fail', 'state-feed', 'the feed failed', '/x.log', 'old data'], { env: { ...t.env, CADENCE_ALERT_FILE: t.at('own.log') } });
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
test('AL7 every check of the doctor is its own row: a FAIL is told, a WARN stands on the page only, a gone one is over', () => {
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
  s.sink('fail', 'old-job', 'rc-1', '/x/a.log');
  assert.equal(s.inbox().length, 2, 'the log does not say that it was told');
});

test('AL9 a text that looks like it holds a secret is kept and told without the text', () => {
  const s = sandbox(), secret = `ghp_${crypto.randomBytes(30).toString('hex').slice(0, 36)}`;
  s.sink('fail', 'state-feed', `the call with ${secret} failed`, '/x.log', `it said ${secret}`);
  const [r] = s.rows();
  assert.match(r.body.text, /left out/);
  assert.ok(!JSON.stringify([s.rows(), s.inbox(), s.telegram()]).includes(secret));
  assert.equal(s.inbox().length, 1);
});

test('AL19 a secret in the path of the log does not get out either', () => {
  const s = sandbox(), secret = `ghp_${crypto.randomBytes(30).toString('hex').slice(0, 36)}`;
  s.sink('fail', 'state-feed', 'the call failed', `/x/${secret}/a.log`, 'old data');
  assert.equal(s.rows().length, 1);
  assert.ok(!JSON.stringify([s.rows(), s.inbox(), s.telegram()]).includes(secret));
  assert.deepEqual([s.inbox().length, s.telegram().length], [1, 0]);
});

test('AL20 a job that got good while no rows could be written is over at the next good run', () => {
  const s = sandbox(), cli = (op) => assert.equal(spawnSync(process.execPath, [CLI, op], { env: s.env }).status, 0);
  s.sink('fail', 'state-feed', 'the feed failed', '/x.log', 'old data');
  cli('disable');
  s.sink('clear', 'state-feed');
  cli('enable');
  assert.equal(s.rows()[0].state, 'open');
  s.sink('clear', 'state-feed');
  assert.equal(s.rows()[0].state, 'done');
});

test('AL21 without an inbox the kind the caller names decides the group', () => {
  const s = sandbox({ inbox: false });
  fs.writeFileSync(s.at('own.sh'), `#!/usr/bin/env bash\nprintf '%s\\n' "$HIMMEL_ALERT_KIND" >> "${s.at('kinds')}"\n`, { mode: 0o755 });
  const run = (more, w) => spawnSync('bash', [SINK, 'fail', w, 'it broke', '/x.log', 'old data'], { env: { ...s.env, CADENCE_ALERT_SEND_CMD: s.at('own.sh'), ...more } });
  run({ CADENCE_ALERT_KIND: 'cadence:state-chores' }, 'state-chores-pile');
  run({}, 'other-job');
  assert.deepEqual(fs.readFileSync(s.at('kinds'), 'utf8').trim().split('\n'), ['cadence:state-chores', 'cadence:for-you']);
});

test('AL22 a list that comes once a day is one line for the chief every day, and one row', () => {
  const s = sandbox(), day = (d) => spawnSync('bash', [SINK, 'fail', 'ticket_drift', `ticket states to correct: 3 on ${d}`, '/x.log', 'A-1 A-2 A-3', 'act on the list'], { env: { ...s.env, CADENCE_ALERT_EACH: '1' } });
  for (const d of ['2026-01-01', '2026-01-01', '2026-01-02']) day(d);
  assert.deepEqual([s.inbox().length, s.telegram().length, s.rows().map((r) => r.body.count)], [2, 0, [3]]);
});

test('AL25 what is told every time is told without a secret too, and is due again when it reached nobody', () => {
  const secret = `ghp_${crypto.randomBytes(30).toString('hex').slice(0, 36)}`;
  const day = (s, d, log = '/x.log') => spawnSync('bash', [SINK, 'fail', 'ticket_drift', `3 to correct on ${d}`, log, 'A-1 A-2', 'act'], { env: { ...s.env, CADENCE_ALERT_EACH: '1', CADENCE_ALERT_EXIT_ON_SEND_FAIL: '1' } }).status;
  for (const inbox of [true, false]) {
    const s = sandbox({ inbox });
    day(s, '2026-01-01', `/x/${secret}/a.log`);
    day(s, '2026-01-02', `/x/${secret}/a.log`);
    assert.ok(!JSON.stringify([s.rows(), s.inbox(), s.telegram()]).includes(secret));
    assert.equal(s.inbox().length + s.telegram().length, 2);
  }
  const s = sandbox({ inbox: false });
  fs.writeFileSync(s.at('down'), '');
  assert.equal(day(s, '2026-01-01'), 1);
  fs.rmSync(s.at('down'));
  assert.deepEqual([day(s, '2026-01-01'), day(s, '2026-01-01'), s.telegram().length], [0, 0, 1]);
});

test('AL26 a call hears its own words, also when another call changes the row right after it', () => {
  const s = sandbox(), at = '2026-01-01T10:00:00.000Z', audit = (n) => ['fail', 'security-audit', `${n} new-high-critical-a5a14470d447e053`, '/x.md', 'new findings', 'review', 'each'];
  let other;
  s.direct(at, 'clear', 'nothing');
  const R = D.resolveRoot(), db = D.openWriter(R.dbPath), exec = db.exec.bind(db);
  let writes = 0;
  db.exec = (sql) => { if (sql.startsWith('BEGIN') && ++writes === 2) other = s.direct(at, ...audit(2)); return exec(sql); };
  try {
    const [mine] = alert(R, db, audit(1), {}, at);
    assert.match(mine, /: 1 new-high/);
    assert.match(other[0], /: 2 new-high/);
  } finally { db.close(); }
  assert.deepEqual(s.rows().map((r) => r.body.count), [2]);
});

test('AL23 a private repository in a folder with another name gives its words to nobody', () => {
  const s = sandbox(), git = (...a) => assert.equal(spawnSync('git', a, { env: { ...s.env, GIT_AUTHOR_NAME: 'a', GIT_AUTHOR_EMAIL: 'a@example.invalid', GIT_COMMITTER_NAME: 'a', GIT_COMMITTER_EMAIL: 'a@example.invalid' } }).status, 0);
  const main = s.at('my-salus'), tree = s.at('wt-1');
  git('init', '-q', main);
  git('-C', main, 'commit', '-q', '--allow-empty', '-m', 'x');
  git('-C', main, 'worktree', 'add', '-q', tree);
  const run = (cwd, more = {}) => spawnSync('bash', ['-c', '. "$1"; critic_loud_alert critics-unavailable critic-no-review "a private word"', '_', path.join(STATE, '..', 'cr', 'critic-alert.sh')], { cwd, env: { ...s.env, CR_TARGET_BRANCH: 'fix/1', ...more } });
  run(tree);
  run(s.root, { REVIEW_ROOT: tree });
  assert.deepEqual(s.rows().map((r) => r.body.count), [2]);
  assert.doesNotMatch(JSON.stringify([s.rows(), s.inbox(), s.telegram()]), /private word/);
});

test('AL24 when neither a row nor Telegram works, the line for the chief still names the change', () => {
  const s = sandbox({ enabled: false }), notes = path.join(s.root, 'bridge', 'consoles', 'one.md');
  fs.mkdirSync(path.dirname(notes), { recursive: true });
  fs.writeFileSync(notes, '');
  fs.writeFileSync(s.at('down'), '');
  spawnSync('bash', ['-c', '. "$1"; critic_loud_alert critics-unavailable critic-no-review "no critic answered"', '_', path.join(STATE, '..', 'cr', 'critic-alert.sh')], { env: { ...s.env, CR_TARGET_BRANCH: 'fix/1', BRIDGE_ROOT: path.join(s.root, 'bridge'), HIMMEL_CONSOLE_NAME: 'one' } });
  assert.match(fs.readFileSync(notes, 'utf8'), /a change got no review \(critics-unavailable\): critic-review\/[\w-]+-fix_1-\d+/);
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
  const run = (s, call, n = 1) => spawnSync('bash', ['-c', `. "$1"; ${call}`, '_', path.join(STATE, '..', 'cr', 'critic-alert.sh')], { env: { ...s.env, CR_TARGET_BRANCH: `fix/${n}` }, encoding: 'utf8' });
  const missed = (n) => `critic_loud_alert critics-unavailable critic-no-review "PR ${n} got no review"`;
  const s = sandbox();
  for (const n of [1, 1, 2]) run(s, missed(n), n);
  for (const n of ['1-backup-rows', '1-login-page']) run(s, missed(n), n);
  assert.deepEqual([s.telegram(), s.inbox().length], [[], 1]);
  assert.match(s.inbox()[0], /^critic-review\/[\w-]+-fix_1-\d+: a change got no review \(critics-unavailable\)\. Cause: PR 1 got no review\./);
  assert.deepEqual(s.rows().map((r) => [r.state, r.body.count, r.body.why]), [['open', 2, 'PR 1 got no review'], ['open', 1, 'PR 2 got no review'], ['open', 1, 'PR 1-backup-rows got no review'], ['open', 1, 'PR 1-login-page got no review']]);
  assert.deepEqual([...new Set(s.rows().map((r) => r.body.who))], ['chief']);
  run(s, 'critic_alert_over', 2);
  assert.deepEqual(s.rows().filter((r) => r.state === 'done').map((r) => r.body.why), ['PR 2 got no review']);
  const none = sandbox({ inbox: false });
  run(none, missed(1));
  run(none, missed(2));
  assert.equal(none.telegram().length, 2);
  assert.deepEqual(none.rows().map((r) => [r.state, r.body.count]), [['open', 2]]);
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

test('AL13 a job of the notes search is no failure while that is switched off: nobody is told and the row says since when', () => {
  const s = sandbox(), off = path.join(s.state, 'qmd-daemon.off');
  s.sink('fail', 'qmd-reindex', 'rc-4', '/x.log');
  assert.equal(s.inbox().length, 1);
  fs.writeFileSync(off, '');
  for (let i = 0; i < 2; i++) s.sink('fail', 'qmd-reindex', 'rc-10', '/x.log');
  assert.deepEqual([s.inbox().length, s.telegram().length], [1, 0]);
  const open = s.rows().filter((r) => r.state === 'open');
  assert.deepEqual(open.map((r) => r.body.count), [2]);
  assert.match(open[0].body.text, /^the notes search is switched off on purpose since \d{4}-\d\d-\d\d \d\d:\d\d$/);
  s.sink('fail', 'state-feed', 'the feed failed', '/x.log');
  assert.equal(s.inbox().length, 2, 'another job is still a failure');
  s.sink('fail', 'post-merge-keyword', 'repeated failures', '/x.log');
  assert.equal(s.inbox().length, 2);
  fs.rmSync(off);
  s.sink('fail', 'qmd-reindex', 'rc-4', '/x.log');
  assert.deepEqual(s.rows().filter((r) => r.state === 'open' && r.body.worker === 'qmd-reindex').map((r) => r.body.text), ['it ended with code 4'], 'on again and failed: only the failure is open');
  const plain = sandbox({ enabled: false });
  fs.writeFileSync(path.join(plain.state, 'qmd-daemon.off'), '');
  plain.sink('fail', 'qmd-reindex', 'rc-10', '/x.log');
  assert.deepEqual([plain.inbox(), plain.telegram()], [[], []]);
  plain.sink('fail', 'state-feed', 'broke with a private word', '/x.log');
  assert.deepEqual([plain.inbox().length, plain.telegram()], [1, []]);
  assert.doesNotMatch(plain.inbox()[0], /private word/);
});

test('AL14 of two calls at once only one tells; a failed telling is due at once, a lost one after ten minutes', () => {
  const s = sandbox(), fail = (time) => s.direct(`2026-01-01T${time}.000Z`, 'fail', 'job', 'it broke', '/x.log', '', '');
  const [line] = fail('10:00:00');
  assert.equal(fail('10:00:00').length, 0, 'the same millisecond');
  assert.equal(fail('10:00:01').length, 0);
  s.direct('2026-01-01T10:00:02.000Z', 'untold', line.split('\t')[1]);
  assert.equal(fail('10:00:03').length, 1);
  assert.equal(fail('10:05:00').length, 0);
  assert.equal(fail('10:10:04').length, 1);
});

test('AL15 a sender that tells every report gets each one, and the row counts them', () => {
  const s = sandbox(), env = { ...s.env, CADENCE_ALERT_EACH: '1', CADENCE_ALERT_SEND_CMD: s.at('own.sh') };
  fs.writeFileSync(s.at('own.sh'), `#!/usr/bin/env bash\nprintf '%s\\n' "$1" >> "${s.at('own')}"\n`, { mode: 0o755 });
  for (const day of ['2026-01-01', '2026-01-01', '2026-01-02']) spawnSync('bash', [SINK, 'fail', 'audit-x', `3 findings on ${day}`, '/x.log'], { env });
  assert.equal(fs.readFileSync(s.at('own'), 'utf8').trim().split('\n').length, 2);
  assert.deepEqual(s.rows().map((r) => r.body.count), [3]);
});

test('AL18 the security audit tells every new set of findings, also while an older one is open', () => {
  const s = sandbox(), audit = (fp) => s.sink('fail', 'security-audit', `1 new-high-critical-${fp}`, '/x.md', 'new or escalated security findings', 'review the dated report');
  for (const fp of ['a5a14470d447e053', 'a5a14470d447e053', '04c832252e69b493']) audit(fp);
  assert.deepEqual([s.telegram().length, s.inbox().length, s.rows().map((r) => r.body.count)], [2, 0, [3]]);
});

test('AL16 two findings of one check are one row, and a caller that asks hears that a telling failed', () => {
  const s = sandbox(), out = s.at('doctor.log');
  fs.writeFileSync(out, DOCTOR('FAIL C74-config-missing: /1/.env is missing', 'FAIL C74-config-missing: /2/.env is missing', 'FAIL C118-sudo-chat: 3 members'));
  fs.writeFileSync(s.at('down'), '');
  const strict = () => spawnSync('bash', [SINK, 'findings', 'himmel-doctor', out], { env: { ...s.env, CADENCE_ALERT_EXIT_ON_SEND_FAIL: '1' } }).status;
  assert.equal(strict(), 1);
  assert.deepEqual([s.rows().length, s.inbox().length], [2, 1]);
  fs.rmSync(s.at('down'));
  assert.equal(strict(), 0);
  assert.deepEqual([s.telegram().length, s.inbox().length], [1, 1]);
});

test('AL17 every failed backup job is told, and the one that is good again is over', () => {
  const s = sandbox(), out = s.at('failed');
  fs.writeFileSync(out, 'FAIL one: the backup job one failed\nFAIL two: the backup job two failed\n');
  s.sink('findings', 'backup-failed', out);
  assert.equal(s.telegram().length, 2);
  fs.writeFileSync(out, 'FAIL two: the backup job two failed\n');
  s.sink('findings', 'backup-failed', out);
  assert.deepEqual([s.telegram().length, ...s.rows().sort((x, y) => x.body.cause.localeCompare(y.body.cause)).map((r) => r.state)], [2, 'done', 'open']);
});

test('AL27 many findings of one check are one row with their number and the first three, and rows per finding from before are over', () => {
  const s = sandbox(), out = s.at('doctor.log'), shipped = (n) => Array.from({ length: n }, (_, i) => `WARN C7-shipped: worktree /w/t${i} (branch fix/${i}) maps to a MERGED PR`);
  const text = 'C7-shipped: worktree /w/t0 (branch fix/0) maps to a MERGED PR', db = D.openWriter(path.join(s.root, 'db', 'himmel-state.db'));
  try {
    D.writeRow(db, 'open', { actor: 'cadence-alert', role: 'cron', type: 'alert', data: { worker: 'himmel-doctor', cause: text, text, count: 1, first: 'x', since: 'x', last: 'x', told: '', over: '', quiet: true, off: false, who: 'chief', why: '', todo: '', log: '' } }, { check: () => {} });
  } finally { db.close(); }
  assert.equal(s.rows().filter((r) => r.state === 'open').length, 1, 'a row as it was written before');
  fs.writeFileSync(out, DOCTOR(...shipped(420), 'WARN C2-size: 3 big'));
  s.sink('findings', 'himmel-doctor', out);
  const open = () => s.rows().filter((r) => r.state === 'open').map((r) => [r.body.cause, r.body.text, r.body.count]);
  const [a, b, c] = [0, 1, 2].map((i) => `worktree /w/t${i} (branch fix/${i}) maps to a MERGED PR`);
  assert.deepEqual(open(), [['C7-shipped', `C7-shipped: 420 findings: ${a}; ${b}; ${c}; and 417 more`, 1], ['C2-size', 'C2-size: 3 big', 1]]);
  fs.writeFileSync(out, DOCTOR(...shipped(1)));
  s.sink('findings', 'himmel-doctor', out);
  assert.deepEqual(open(), [['C7-shipped', `C7-shipped: ${a}`, 2]]);
  fs.writeFileSync(out, DOCTOR());
  s.sink('findings', 'himmel-doctor', out);
  assert.deepEqual(open(), []);
});

test('AL28 a new failure in a check that is open already is told, the one from before is not told again', () => {
  const s = sandbox(), out = s.at('doctor.log'), run = (...lines) => { fs.writeFileSync(out, DOCTOR(...lines)); s.sink('findings', 'himmel-doctor', out); return s.inbox().length; };
  const warn = 'WARN C74-config: /0/a is old', one = 'FAIL C74-config: /1/a is missing for 2 days', two = 'FAIL C74-config: /2/a is missing';
  assert.equal(run(warn), 0);
  assert.equal(run(warn, one), 1);
  assert.match(s.inbox()[0], /^himmel-doctor: C74-config: 2 findings: \/1\/a is missing for 2 days; \/0\/a is old\./);
  assert.equal(run(warn, one.replace('2 days', '3 days')), 1);
  assert.equal(run(one, two), 2);
  assert.match(s.inbox()[1], /^himmel-doctor: C74-config: 2 findings: \/2\/a is missing; /, 'the new one comes first');
  assert.equal(run(two), 2);
  const many = [3, 4, 5].map((n) => `FAIL C74-config: /${n}/a is missing`);
  assert.equal(run(two, ...many), 3);
  assert.equal(run(two, ...many, 'FAIL C74-config: /6/a is missing'), 4);
  assert.match(s.inbox()[3], /^himmel-doctor: C74-config: 5 findings: \/6\/a is missing; /, 'also when it is the fifth');
  assert.equal(s.rows().length, 1);
});

test('AL29 a key in one finding stays out, also where the finding is cut, and its check keeps its own row', () => {
  const s = sandbox(), out = s.at('doctor.log'), secret = `ghp_${crypto.randomBytes(30).toString('hex').slice(0, 36)}`;
  const run = (...lines) => { fs.writeFileSync(out, DOCTOR(...lines)); s.sink('findings', 'himmel-doctor', out); return JSON.stringify([s.rows(), s.inbox(), s.telegram()]); };
  const at = (n) => `FAIL C1-hooks: ${'x'.repeat(n - 1)} ${secret} failed`;
  const longOne = () => { const o = sandbox(), f = o.at('doctor.log'); fs.writeFileSync(f, DOCTOR(at(570))); o.sink('findings', 'himmel-doctor', f); return JSON.stringify([o.rows(), o.inbox()]); };
  assert.ok(!run(at(140), 'FAIL C1-hooks: another').includes(secret.slice(0, 12)), 'cut in the middle of the key');
  assert.ok(!run(at(20), 'FAIL C1-hooks: another').includes(secret.slice(0, 12)), 'the whole key');
  assert.match(s.rows()[0].body.text, /^C1-hooks: the text is left out/);
  assert.ok(!longOne().includes(secret.slice(0, 12)), 'one long finding, cut in the key');
  assert.equal(s.inbox().length, 2);
  run(at(20), 'FAIL C1-hooks: another', 'FAIL C1-hooks: a third');
  assert.deepEqual([s.rows().length, s.inbox().length], [1, 3], 'a new failure beside it is still told');
});

test('AL30 a failure that is away for less than a day is not told again, after more than a day it is', () => {
  const warn = 'WARN C74-config: /0/a is old', fail = 'FAIL C74-config: /1/a is missing';
  for (const rest of [[warn], []]) {
    const s = sandbox(), out = s.at('doctor.log'), d = (day, time) => `2026-01-0${day}T${time}:00.000Z`;
    const run = (time, ...lines) => {
      fs.writeFileSync(out, DOCTOR(...lines));
      const told = s.direct(time, 'findings', 'himmel-doctor', out);
      for (const line of told) s.direct(time, 'told', line.split('\t')[1]);
      return told.length;
    };
    assert.equal(run(d(1, '05:00'), ...rest, fail), 1);
    assert.equal(run(d(2, '04:58'), ...rest, fail), 0);
    assert.equal(run(d(3, '05:02'), ...rest, fail), 0, 'the next day, a little later');
    assert.equal(run(d(4, '05:04'), ...rest), 0);
    assert.equal(run(d(4, '06:00'), ...rest, fail), 0, 'missing in one run, an hour ago');
    assert.equal(run(d(5, '05:00'), ...rest), 0);
    assert.equal(run(d(5, '20:00'), ...rest), 0);
    assert.equal(run(d(6, '04:00'), ...rest, fail), 0, 'missing for 23 hours');
    assert.equal(run(d(7, '05:00'), ...rest), 0);
    assert.equal(run(d(8, '04:00'), ...rest), 0);
    assert.equal(run(d(8, '06:00'), ...rest, fail), 1, 'missing for 25 hours');
  }
});

test('AL32 the absence of a failure counts from the run that ended the alert, also when the check is back with something else', () => {
  const warn = 'WARN C74-config: /0/a is old', a = 'FAIL C74-config: /1/a is missing', b = 'FAIL C74-config: the file is not readable';
  const sandboxed = () => {
    const s = sandbox(), out = s.at('doctor.log');
    return { s, run: (day, time, ...lines) => {
      const at = `2026-01-0${day}T${time}:00.000Z`;
      fs.writeFileSync(out, DOCTOR(...lines));
      const told = s.direct(at, 'findings', 'himmel-doctor', out);
      for (const line of told) s.direct(at, 'told', line.split('\t')[1]);
      return told.length;
    } };
  };
  const one = sandboxed();
  assert.equal(one.run(1, '05:00', a), 1);
  assert.equal(one.run(2, '05:00'), 0);
  assert.equal(one.run(2, '20:00', warn), 0);
  assert.equal(one.run(3, '06:00', warn, a), 1, 'missing for 25 hours, with a warning in between');
  const two = sandboxed();
  assert.equal(two.run(1, '05:00', a), 1);
  assert.equal(two.run(2, '05:00'), 0);
  assert.equal(two.run(3, '06:00', b), 1);
  assert.equal(two.run(3, '07:00', a, b), 1, 'missing for 26 hours, with another failure in between');
  const three = sandboxed();
  assert.equal(three.run(1, '05:00', a), 1);
  assert.equal(three.run(2, '05:00'), 0);
  assert.equal(three.run(2, '20:00', a), 0, 'missing for 15 hours');
  assert.equal(three.s.rows()[0].body.since, '2026-01-02T20:00:00.000Z', 'the alert is open since it came back');
});

test('AL31 a new failure whose message reached nobody still comes first in the next one, with its own step', () => {
  const s = sandbox({ inbox: false }), out = s.at('doctor.log');
  const run = (...ns) => {
    fs.writeFileSync(out, DOCTOR(...ns.flatMap((n) => [`FAIL C74-config: /${n}/a is missing`, `  → bash fix-${n}.sh`])));
    s.sink('findings', 'himmel-doctor', out);
    return s.telegram();
  };
  assert.match(run(1, 2, 3)[0], /: 3 findings: \/1\/a is missing; .*Do: bash fix-1\.sh\./);
  fs.writeFileSync(s.at('down'), '');
  assert.equal(run(1, 2, 3, 4).length, 1);
  fs.rmSync(s.at('down'));
  const told = run(1, 2, 3, 4);
  assert.equal(told.length, 2);
  assert.match(told[1], /: 4 findings: \/4\/a is missing; .*Do: bash fix-4\.sh\./);
  assert.equal(run(1, 2, 3, 4).length, 2);
});
