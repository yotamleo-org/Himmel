// Promise: the state feed records one version count an hour from the local Jira copy, equal to the Status page's count, an old copy records nothing, the old trend file imports once, and a version's points read back in time order.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { DatabaseSync } from 'node:sqlite';

const STATE = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const CLI = path.join(STATE, 'himmel-state.mjs');
const FEED = path.join(STATE, 'state-feed-cadence.sh');
const BASE = process.env.HIMMEL_TMP_ROOT || path.join(os.userInfo().homedir, 'himmel_tmp');
fs.mkdirSync(BASE, { recursive: true, mode: 0o700 });
const SCRATCH = fs.mkdtempSync(path.join(fs.realpathSync(BASE), 'state-version.'));
process.on('exit', () => fs.rmSync(SCRATCH, { recursive: true, force: true }));
let seq = 0;

const ISSUES = [
  ['PROJ-1', 'Done', 'Done', ['v1.1.3']], ['PROJ-2', 'Done', 'Done', ['v1.1.3']], ['PROJ-3', 'To Do', 'To Do', ['v1.1.3']],
  ['PROJ-4', 'In Progress', 'In Progress', ['v1.1.3']], ['PROJ-5', 'To Do', 'To Do', ['v1.1.3', 'v1.1.4']],
  ['PROJ-6', "Won't Do", 'Done', ['v1.1.3']], ['PROJ-7', 'To Do', 'To Do', ['v1.1.4']], ['PROJ-8', 'To Do', 'To Do', []],
];

function sandbox({ enable = true } = {}) {
  const root = path.join(SCRATCH, `r${++seq}`);
  const home = path.join(root, 'home'), mirror = path.join(root, 'mirror'), stub = path.join(root, 'stub');
  for (const d of [home, mirror, stub]) fs.mkdirSync(d, { recursive: true, mode: 0o700 });
  for (const [key, status, category, fv] of ISSUES) {
    fs.writeFileSync(path.join(mirror, `${key}.md`), `---\nkey: ${key}\nstatus: ${JSON.stringify(status)}\nstatusCategory: ${JSON.stringify(category)}\nfixVersions: ${JSON.stringify(fv)}\nlabels: []\n---\n# ${key}: made-up ticket\n`);
  }
  fs.writeFileSync(`${mirror}.versions.tsv`, 'v1.1.2\ttrue\t2026-11-01\nv1.1.3\tfalse\t\nv1.1.4\tfalse\t\n');
  const sh = (name, body) => { fs.writeFileSync(path.join(stub, name), `#!/usr/bin/env bash\n${body}\n`, { mode: 0o755 }); return path.join(stub, name); };
  const alert = path.join(stub, 'alert.ts');
  fs.writeFileSync(alert, '');
  const importWork = path.join(stub, 'import-work.mjs');
  fs.writeFileSync(importWork, '');
  const env = {
    PATH: process.env.PATH, HOME: home, TMPDIR: root, HIMMEL_TMP_ROOT: SCRATCH, HIMMEL_STATE_DB_DIR: path.join(root, 'state'),
    JIRA_PROJECT_KEY: 'PROJ', HIMMEL_JIRA_MIRROR: mirror,
    STATE_FEED_WORK_DIR: root, STATE_FEED_IMPORT_WORK: importWork, STATE_FEED_LINE_PASS: sh('line-pass', 'exit 0'), STATE_FEED_DIGEST: alert,
    STATE_FEED_GH_READ: sh('gh-read', 'exit 0'), STATE_FEED_OBSERVE: sh('observe', 'cat >/dev/null'), STATE_FEED_HOLD_RELEASE: sh('hold', 'exit 0'), STATE_FEED_RESET_ALERT: alert,
    CADENCE_ALERT_FILE: path.join(root, 'alerts'), CADENCE_ALERT_DEDUPE_DIR: path.join(root, 'sent'), CADENCE_ALERT_SEND_CMD: sh('notify', 'exit 0'),
  };
  const synced = (at, { complete, project = 'PROJ' } = {}) => fs.writeFileSync(path.join(mirror, '.cursor.json'), JSON.stringify({ project, total: ISSUES.length, lastSync: at, complete }));
  const cli = (...args) => spawnSync(process.execPath, [CLI, ...args], { env, encoding: 'utf8' });
  const ok = (...args) => { const r = cli(...args); assert.equal(r.status, 0, r.stderr + r.stdout); return r.stdout; };
  const feed = (at) => {
    const r = spawnSync('bash', [FEED, 'run', '--repo', root], { env: { ...env, HIMMEL_STATE_NOW: at }, encoding: 'utf8' });
    assert.equal(r.status, 0, r.stderr + r.stdout);
    return r.stdout + r.stderr;
  };
  const points = (version = 'v1.1.3') => JSON.parse(ok('version-count', 'list', version)).map((p) => [p.at, p.came_in, p.done, p.open, p.source]);
  if (enable) ok('enable');
  return { root, mirror, env, synced, cli, ok, feed, points, dbFile: path.join(root, 'state', 'himmel-state.db') };
}

const TREND = 'at_utc\tcame_in\tdone\topen\n2026-11-21T11:00:00Z\t600\t40\t560\n2026-11-21T10:30:00Z\t598\t39\t559\n2026-11-29T09:00:00Z\t640\t72\t568\n';
const trendFile = (s, text = TREND) => { const f = path.join(s.root, 'trend.tsv'); fs.writeFileSync(f, text); return f; };

test('VC1 a feed run records the running version with the Status page numbers', () => {
  const s = sandbox();
  s.synced('2026-12-01T09:30:00.000Z');
  s.feed('2026-12-01T10:05:00.000Z');
  assert.deepEqual(s.points(), [['2026-12-01T10:05:00.000Z', 5, 2, 3, 'jira-mirror']]);
});

test('VC2 two feed runs in one hour give one point and the next hour gives a second', () => {
  const s = sandbox();
  s.synced('2026-12-01T09:30:00.000Z');
  s.feed('2026-12-01T10:05:00.000Z');
  s.feed('2026-12-01T10:10:00.000Z');
  assert.equal(s.points().length, 1);
  s.feed('2026-12-01T11:00:00.000Z');
  assert.deepEqual(s.points().map((p) => p[0]), ['2026-12-01T10:05:00.000Z', '2026-12-01T11:00:00.000Z']);
});

test('VC3 control: a copy three hours old gives no point and the log says why', () => {
  const s = sandbox();
  s.synced('2026-12-01T07:05:00.000Z');
  const log = s.feed('2026-12-01T10:05:00.000Z');
  assert.match(log, /no version count: the Jira copy is older than two hours/);
  assert.deepEqual(s.points(), []);
  assert.doesNotMatch(s.feed('2026-12-01T10:07:00.000Z'), /no version count/);
  fs.rmSync(path.join(s.mirror, '.cursor.json'));
  assert.match(s.feed('2026-12-01T10:10:00.000Z'), /no version count: the Jira copy has no sync time/);
  assert.deepEqual(s.points(), []);
  const invalid = sandbox();
  invalid.synced('not a time');
  assert.match(invalid.feed('2026-12-01T10:15:00.000Z'), /no version count: the Jira copy has no sync time/);
  assert.deepEqual(invalid.points(), []);
});

test('VC3b an incomplete sync leaves the hour free for a complete copy', () => {
  const s = sandbox();
  s.synced('2026-12-01T09:30:00.000Z', { complete: false });
  const log = s.feed('2026-12-01T10:05:00.000Z');
  assert.deepEqual(s.points(), []);
  assert.match(log, /no version count: the Jira copy is incomplete/);
  s.synced('2026-12-01T10:08:00.000Z');
  s.feed('2026-12-01T10:10:00.000Z');
  assert.deepEqual(s.points(), [['2026-12-01T10:10:00.000Z', 5, 2, 3, 'jira-mirror']]);
});

test('VC3c one unreadable issue leaves the hour free for a repaired copy', () => {
  const s = sandbox();
  s.synced('2026-12-01T09:30:00.000Z');
  const file = path.join(s.mirror, 'PROJ-1.md');
  const original = fs.readFileSync(file);
  fs.writeFileSync(file, 'missing front matter');
  const log = s.feed('2026-12-01T10:05:00.000Z');
  assert.deepEqual(s.points(), []);
  assert.match(log, /no version count: the Jira copy has 1 unreadable issue/);
  fs.writeFileSync(file, original);
  s.feed('2026-12-01T10:10:00.000Z');
  assert.deepEqual(s.points(), [['2026-12-01T10:10:00.000Z', 5, 2, 3, 'jira-mirror']]);
});

test('VC3d a cursor of another Jira project gives no point', () => {
  const s = sandbox();
  s.synced('2026-12-01T09:30:00.000Z', { project: 'OTHER' });
  const log = s.feed('2026-12-01T10:05:00.000Z');
  assert.deepEqual(s.points(), []);
  assert.match(log, /no version count: the Jira copy was last synced for another project \(OTHER\)/);
  s.synced('2026-12-01T10:08:00.000Z');
  s.feed('2026-12-01T10:10:00.000Z');
  assert.deepEqual(s.points(), [['2026-12-01T10:10:00.000Z', 5, 2, 3, 'jira-mirror']]);
});

test('VC3e a sync that ends while a pipe holds the issue read does not vouch for what was read', { skip: process.platform === 'win32' }, () => {
  const s = sandbox();
  s.synced('2026-12-01T09:30:00.000Z');
  const cursor = path.join(s.mirror, '.cursor.json'), fresh = path.join(s.root, 'fresh.json');
  fs.renameSync(cursor, fresh);
  s.synced('2026-12-01T09:00:00.000Z');
  const r = spawnSync('bash', ['-c', 'mkfifo "$2/PROJ-9.md" || exit 9\nbun "$1" "$2" PROJ & pid=$!\nexec 3>"$2/PROJ-9.md"\ncp "$3" "$2/.cursor.json"\nprintf \'%s\\n\' --- "key: PROJ-9" \'status: "To Do"\' \'statusCategory: "To Do"\' \'fixVersions: ["v1.1.3"]\' \'labels: []\' --- "# PROJ-9: made-up ticket" >&3\nexec 3>&-\nwait "$pid"',
    'vc3e', path.join(STATE, 'version-count.ts'), s.mirror, fresh], { env: { ...s.env, HIMMEL_STATE_NOW: '2026-12-01T10:05:00.000Z' }, encoding: 'utf8', timeout: 60_000 });
  assert.equal(r.status, 0, r.stderr + r.stdout);
  assert.equal(r.stdout, '');
  assert.match(r.stderr, /no version count: the Jira copy was synced while it was read/);
});

test('VC3f a copy path with a trailing slash still reads the versions file beside it', () => {
  const s = sandbox();
  s.synced('2026-12-01T09:30:00.000Z');
  fs.writeFileSync(`${s.mirror}.versions.tsv`, 'v1.1.2\ttrue\t2026-11-01\nv1.1.3\ttrue\t2026-11-30\nv1.1.4\tfalse\t\n');
  s.env.STATE_FEED_MIRROR_DIR = `${s.mirror}/`;
  s.feed('2026-12-01T10:05:00.000Z');
  assert.deepEqual(s.points('v1.1.3'), []);
  assert.equal(s.points('v1.1.4').length, 1);
});

test('VC3g a copy without its versions file gives no point', () => {
  const s = sandbox();
  s.synced('2026-12-01T09:30:00.000Z');
  fs.rmSync(`${s.mirror}.versions.tsv`);
  assert.match(s.feed('2026-12-01T10:05:00.000Z'), /no version count: the Jira copy has no versions list/);
  assert.deepEqual(s.points(), []);
});

test('VC3h a versions list with no version in it gives no point', () => {
  for (const text of ['', 'not a versions list\n', 'v1.0.0\ttrue\t\n', 'v2.0.0\tfalse\t\n']) {
    const s = sandbox();
    s.synced('2026-12-01T09:30:00.000Z');
    fs.writeFileSync(`${s.mirror}.versions.tsv`, text);
    assert.match(s.feed('2026-12-01T10:05:00.000Z'), /no version count: the Jira copy has no versions list/);
    assert.deepEqual(s.points(), []);
  }
});

test('VC4 the old trend file imports every line, a second import adds none, and the points read in time order beside the feed', () => {
  const s = sandbox();
  s.synced('2026-12-01T09:30:00.000Z');
  s.feed('2026-12-01T10:05:00.000Z');
  const file = trendFile(s);
  assert.deepEqual(JSON.parse(s.ok('version-count', 'import', 'v1.1.3', file)), { lines: 3, added: 3 });
  const want = [
    ['2026-11-21T10:30:00.000Z', 598, 39, 559, 'trend-file'], ['2026-11-21T11:00:00.000Z', 600, 40, 560, 'trend-file'],
    ['2026-11-29T09:00:00.000Z', 640, 72, 568, 'trend-file'], ['2026-12-01T10:05:00.000Z', 5, 2, 3, 'jira-mirror'],
  ];
  assert.deepEqual(s.points(), want);
  assert.deepEqual(JSON.parse(s.ok('version-count', 'import', 'v1.1.3', file)), { lines: 3, added: 0 });
  assert.deepEqual(s.points(), want);
  assert.deepEqual(s.points('v1.1.4'), []);
  const twice = trendFile(s, `${TREND}2026-11-29T09:00:00Z\t640\t72\t568\n`);
  assert.deepEqual(JSON.parse(s.ok('version-count', 'import', 'v1.1.3', twice)), { lines: 4, added: 1 });
  assert.deepEqual(JSON.parse(s.ok('version-count', 'import', 'v1.1.3', twice)), { lines: 4, added: 0 });
});

test('VC5 a trend file with one bad line is refused by its line number and nothing is written', () => {
  const s = sandbox();
  for (const bad of ['2026-11-21T12:00:00Z\t1\t2', '2026-11-21T12:00:00Z\t1\t2\t-3', '2026-13-21T12:00:00Z\t1\t2\t3', '2026-11-31T12:00:00Z\t1\t2\t3', 'yesterday\t1\t2\t3']) {
    const r = s.cli('version-count', 'import', 'v1.1.3', trendFile(s, `${TREND}${bad}\n`));
    assert.equal(r.status, 1, bad);
    assert.match(r.stderr, /line 5/);
  }
  assert.deepEqual(s.points(), []);
});

test('VC6 the first point needs no migration and replays from a verified backup taken before it', () => {
  const s = sandbox();
  const db = new DatabaseSync(s.dbFile);
  assert.equal(db.prepare("SELECT 1 FROM event_kinds WHERE kind='version.count'").get(), undefined);
  const ledger = path.join(s.root, 'ledger');
  s.ok('export', ledger);
  assert.match(s.ok('rebuild', ledger), /zero differences/);
  const before = JSON.parse(s.ok('backup', 'verified', ledger));
  s.synced('2026-12-01T09:30:00.000Z');
  s.feed('2026-12-01T10:05:00.000Z');
  assert.equal(s.points().length, 1);
  s.ok('verify');
  s.ok('export', ledger);
  assert.match(s.ok('rebuild', ledger), /zero differences/);
  const after = JSON.parse(s.ok('backup', 'verified', ledger));
  db.close();
  fs.renameSync(s.dbFile, s.dbFile + '.saved');
  s.ok('restore', before.file, ledger, after.hash);
  assert.deepEqual(s.points(), [['2026-12-01T10:05:00.000Z', 5, 2, 3, 'jira-mirror']]);
});

test('VC8 a count that fails leaves the feed well, is logged once, and a bad count argument is refused', () => {
  const s = sandbox();
  s.synced('2026-12-01T09:30:00.000Z');
  s.env.STATE_FEED_MIRROR_DIR = trendFile(s);
  assert.match(s.feed('2026-12-01T10:05:00.000Z'), /the version count was not recorded/);
  assert.doesNotMatch(s.feed('2026-12-01T10:10:00.000Z'), /the version count was not recorded/);
  assert.deepEqual(s.points(), []);
  for (const bad of [['record', 'v1.1.3', '1', '-1', '0'], ['record', 'v1.1.3', '1', '1'], ['list'], ['due', 'x']]) {
    assert.notEqual(s.cli('version-count', ...bad).status, 0, bad.join(' '));
  }
  assert.deepEqual(s.points(), []);
});

test('VC7 a switched-off or missing state database takes no point and the feed still ends well', () => {
  const off = sandbox();
  off.synced('2026-12-01T09:30:00.000Z');
  off.ok('disable');
  off.feed('2026-12-01T10:05:00.000Z');
  assert.deepEqual(off.points(), []);
  assert.equal(off.cli('version-count', 'import', 'v1.1.3', trendFile(off)).status, 1);
  const none = sandbox({ enable: false });
  none.synced('2026-12-01T09:30:00.000Z');
  none.feed('2026-12-01T10:05:00.000Z');
  assert.equal(fs.existsSync(none.dbFile), false);
  assert.equal(none.cli('version-count', 'import', 'v1.1.3', trendFile(none)).status, 1);
  assert.equal(none.cli('version-count', 'record', 'v1.1.3', '1', '0', '1').status, 1);
});
