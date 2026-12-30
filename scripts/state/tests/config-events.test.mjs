// Promise: a wired config write, an outside change and an operator accept each leave exactly the event they should, no value reaches an event, and a missing, disabled, locked or broken state database never stops a write.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { DatabaseSync } from 'node:sqlite';

const REPO = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..', '..', '..');
const CLI = path.join(REPO, 'scripts/state/himmel-state.mjs');
const CA = path.join(REPO, 'scripts/lib/config-audit.sh');
const EVENTS = path.join(REPO, 'scripts/state/config-audit-events.mjs');
const DOCTOR = path.join(REPO, 'scripts/himmel-doctor.sh');
const LUNA = path.join(REPO, 'scripts/himmelctl/lib/luna-config.js');
const CONF = path.join(REPO, 'scripts/himmelctl/lib/behaviour-config.js');

const REAL_HOME = os.userInfo().homedir;
const BASE = path.join(REAL_HOME, 'himmel_tmp');
fs.mkdirSync(BASE, { recursive: true, mode: 0o700 });
const SCRATCH = fs.mkdtempSync(path.join(fs.realpathSync(BASE), 'state-config.'));
fs.chmodSync(SCRATCH, 0o700);
process.on('exit', () => fs.rmSync(SCRATCH, { recursive: true, force: true }));
const has = (tool) => spawnSync('bash', ['-c', `command -v ${tool}`]).status === 0;
const noExport = has('flock') && has('gitleaks') ? false : 'the export needs flock and gitleaks';

let seq = 0;
function station({ enable = true } = {}) {
  const root = path.join(SCRATCH, `s${++seq}`);
  const home = path.join(root, 'home');
  const himmel = path.join(home, '.himmel');
  for (const d of [root, home, himmel, path.join(home, '.claude'), path.join(root, 'clone')]) fs.mkdirSync(d, { mode: 0o700 });
  const alerts = path.join(root, 'alerts');
  const sink = path.join(root, 'alert-cmd');
  fs.writeFileSync(alerts, '');
  fs.writeFileSync(sink, `#!/usr/bin/env bash\n[ ! -e "${root}/sink-down" ] || exit 1\ncase "$1" in *' deleted'*) [ ! -e "${root}/no-loss" ] || exit 1 ;; esac\nprintf '%s\\n' "$1" >> "${alerts}"\n`, { mode: 0o755 });
  const env = {
    PATH: process.env.PATH, TMPDIR: root, HOME: home, HIMMEL_TMP_ROOT: SCRATCH, HIMMEL_STATE_DB_DIR: path.join(home, 'state-db'),
    HIMMEL_CONFIG_DIR: himmel, HIMMEL_CONFIG_AUDIT_ENV_FILE: path.join(root, 'clone', '.env'), HIMMEL_DOCTOR_ENV_FILE: path.join(root, 'clone', '.env'),
    HIMMEL_POLICY_FOLLOWS_HOME: '1', HIMMELCTL_CACHE_DIR: path.join(root, 'no-cache'), HIMMEL_TEST_FIXTURE: '1',
    HIMMEL_CONFIG_AUDIT_REREAD_MS: '0', HIMMEL_CONFIG_ALERT_CMD: sink, CLAUDE_DIR: path.join(home, '.claude'), DOCTOR_OBSERVABILITY_SKIP: '1',
  };
  assert.ok(env.HIMMEL_STATE_DB_DIR.startsWith(`${home}/`) && home.startsWith(`${SCRATCH}/`) && home !== REAL_HOME);
  const sh = (cmd, args, extra = {}) => spawnSync(cmd, args, { env: { ...env, ...extra }, encoding: 'utf8', cwd: root });
  const s = {
    root, home, himmel, env, sh,
    json: path.join(himmel, 'config.json'), conf: path.join(himmel, 'himmel.conf'), envFile: env.HIMMEL_CONFIG_AUDIT_ENV_FILE,
    db: path.join(env.HIMMEL_STATE_DB_DIR, 'himmel-state.db'), audit: path.join(himmel, 'state', 'config-audit'),
    state: (...args) => sh(process.execPath, ['--no-warnings', CLI, ...args]),
    ca: (...args) => sh('bash', [CA, ...args]),
    caWith: (extra, ...args) => sh('bash', [CA, ...args], extra),
    lib: (op, input) => JSON.parse(spawnSync(process.execPath, ['--no-warnings', EVENTS, op], { env, encoding: 'utf8', input: JSON.stringify({ station: himmel, ...input }) }).stdout),
    alerts: () => fs.readFileSync(alerts, 'utf8').split('\n').filter(Boolean),
    doctor: () => sh('bash', [DOCTOR, '--root', REPO, '--no-color', '--only', 'C74']).stdout.split('\n').filter((l) => /C74-/.test(l)),
    luna: (value, before = '') => sh(process.execPath, ['--no-warnings', '-e', `${before}
      require(process.argv[1]).update((d) => { d.reports = { ...d.reports, report_day: process.argv[2] }; }, { file: process.argv[3], reason: 'wired-test' });`,
    LUNA, value, path.join(himmel, 'config.json')]),
    upsert: (key, value) => sh(process.execPath, ['--no-warnings', '-e', 'const b = require(process.argv[1]); b.upsertConfEntries(b.confPath(), [[process.argv[2], process.argv[3]]]);', CONF, key, value]),
    rows: (sql, ...p) => { const db = new DatabaseSync(s.db, { readOnly: true }); try { return db.prepare(sql).all(...p).map((r) => ({ ...r })); } finally { db.close(); } },
    events: (kind) => s.rows('SELECT id, subject, actor_role, body FROM events WHERE kind=? ORDER BY id', kind).map((r) => ({ ...r, body: JSON.parse(r.body) })),
    drifts: () => s.events('config.drift').filter((e) => e.body.reason !== 'first-seen'),
    file: (p) => s.rows('SELECT * FROM config_files WHERE path=?', p)[0],
  };
  if (enable) assert.equal(s.state('enable').status, 0);
  return s;
}
const ok = (r) => { assert.equal(r.status, 0, r.stdout + r.stderr); return r; };
const written = (opts) => {
  const s = station(opts);
  ok(s.luna('utc'));
  return s;
};
const line = (rows, re) => rows.find((l) => re.test(l)) ?? '';

test('CE1 a deleted config.json leaves one unrecorded drift with no sha, and C74 fails until the file is back', () => {
  const s = written();
  ok(s.ca('watch'));
  const kept = fs.readFileSync(s.json);
  fs.rmSync(s.json);
  ok(s.ca('watch'));
  const d = s.drifts();
  assert.equal(d.length, 1);
  assert.equal(d[0].body.reason, 'unrecorded');
  assert.equal(d[0].body.sha, undefined);
  assert.equal(s.rows("SELECT json_extract(body,'$.sha') AS sha FROM events WHERE id=?", d[0].id)[0].sha, null);
  assert.equal(s.file(s.json).sha, null);
  ok(s.ca('watch'));
  assert.equal(s.drifts().length, 1);
  assert.equal(s.alerts().length, 1, 'the loss alert covers the drift');
  assert.match(line(s.doctor(), /C74-config-missing/), /^FAIL .*config\.json/);
  fs.writeFileSync(s.json, kept, { mode: 0o600 });
  assert.match(line(s.doctor(), /C74-config-missing/), /^OK /);
});

test('CE2 a hand edit of .policy leaves one unrecorded drift, one alert, and a C74 warning until accept', () => {
  const s = written();
  ok(s.ca('watch'));
  const doc = JSON.parse(fs.readFileSync(s.json, 'utf8'));
  doc.policy = { HIMMEL_FLEET_CAP: '12' };
  fs.writeFileSync(s.json, JSON.stringify(doc));
  for (let i = 0; i < 3; i++) ok(s.ca('watch'));
  const d = s.drifts();
  assert.equal(d.length, 1);
  assert.equal(d[0].body.reason, 'unrecorded');
  assert.equal(d[0].body.added, 'policy.HIMMEL_FLEET_CAP');
  assert.equal(s.alerts().length, 1);
  assert.match(s.alerts()[0], /config\.json.*\/config restore <id> <code>/);
  assert.match(line(s.doctor(), /C74-config-drift/), new RegExp(`^WARN .*config\\.json.*event ${d[0].id}\\b`));
  assert.match(ok(s.ca('accept')).stdout, /result=accepted/);
  const ack = s.events('config.ack').filter((e) => e.body.path === s.json);
  assert.equal(ack.length, 1);
  assert.equal(ack[0].body.drift, d[0].id);
  assert.equal(ack[0].actor_role, 'operator');
  assert.equal(s.file(s.json).acked_event, d[0].id);
  assert.match(line(s.doctor(), /C74-config-drift/), /^OK /);
  ok(s.ca('watch'));
  assert.equal(s.drifts().length, 1);
});

test('CE3 a wired write leaves one config.write event and no drift', () => {
  const s = station();
  ok(s.luna('utc'));
  ok(s.ca('watch'));
  const w = s.events('config.write');
  assert.equal(w.length, 1);
  assert.equal(w[0].body.path, s.json);
  assert.ok(w[0].body.added.split(' ').includes('reports.report_day'));
  assert.equal(w[0].body.sha_before, undefined);
  assert.equal(w[0].body.sha_after, s.file(s.json).sha);
  assert.ok(fs.existsSync(path.join(w[0].body.backup, 'manifest.json')));
  ok(s.upsert('HANDOVER_DIR', '/planted'));
  ok(s.upsert('HANDOVER_DIR', '/planted-2'));
  ok(s.ca('watch'));
  assert.equal(s.events('config.write').length, 3);
  assert.equal(s.events('config.write')[2].body.changed, 'HANDOVER_DIR');
  const id = ok(s.ca('list')).stdout.split('\n').find((l) => /behaviour-config/.test(l)).split(' ')[0];
  ok(s.ca('restore', id, '--file', 'himmel.conf'));
  ok(s.ca('watch'));
  assert.deepEqual(s.events('config.write').map((e) => e.body.action), ['create', 'write', 'write', 'restore']);
  assert.equal(s.events('config.drift').length, 0);
  assert.equal(s.alerts().length, 0);
  assert.deepEqual(s.doctor().filter((l) => /C74-config-(missing|drift|watch)/.test(l)).map((l) => l.slice(0, 5)), ['OK   ', 'OK   ', 'OK   ']);
});

test('CE3 a writer that only calls post still leaves one event, and repeating post adds none', () => {
  const s = written();
  const id = ok(s.ca('pre', s.json, '--script', 'old-writer')).stdout.trim();
  fs.writeFileSync(s.json, '{"version":1,"reports":{"report_day":"local"}}\n');
  ok(s.ca('post', id, s.json, 'write', '--script', 'old-writer'));
  ok(s.ca('post', id, s.json, 'write', '--script', 'old-writer'));
  ok(s.ca('watch'));
  assert.deepEqual(s.events('config.write').map((e) => e.body.script), ['wired-test', 'old-writer']);
  assert.equal(s.events('config.drift').length, 0);
});

test('CE4 a write that dies between its event and its rename is write-not-applied; a write undone by hand is unrecorded', () => {
  const s = written();
  ok(s.ca('watch'));
  const before = fs.readFileSync(s.json, 'utf8');
  const r = s.luna('local', "require('fs').renameSync = () => process.kill(process.pid, 'SIGKILL');");
  assert.equal(r.signal, 'SIGKILL');
  assert.equal(fs.readFileSync(s.json, 'utf8'), before);
  assert.equal(s.events('config.write').length, 2);
  ok(s.ca('watch'));
  ok(s.ca('watch'));
  assert.deepEqual(s.drifts().map((e) => e.body.reason), ['write-not-applied']);
  assert.match(line(s.doctor(), /C74-config-drift/), /^WARN .*a himmel write of config\.json was recorded and never arrived/);
  const u = written();
  ok(u.ca('watch'));
  const first = fs.readFileSync(u.json);
  ok(u.luna('local'));
  fs.writeFileSync(u.json, first);
  ok(u.ca('watch'));
  assert.deepEqual(u.drifts().map((e) => e.body.reason), ['unrecorded']);
});

test('CE5 C74 warns when the last pass of the watcher is over five minutes old, or when it never ran', () => {
  const s = written();
  assert.match(line(s.doctor(), /C74-config-watch/), /^WARN .*never/);
  ok(s.ca('watch'));
  assert.match(line(s.doctor(), /C74-config-watch/), /^OK /);
  fs.writeFileSync(path.join(s.audit, 'last-pass'), `${new Date(Date.now() - 7 * 60000).toISOString()}\n`);
  assert.match(line(s.doctor(), /C74-config-watch/), /^WARN .*watcher.*7 minutes/);
});

test('CE6 no value from .env, himmel.conf or config.json is in an event, an alert or the doctor output', () => {
  const planted = ['planted', 'Zk93', 'value'].join('');
  const s = station();
  fs.writeFileSync(s.envFile, `JIRA_API_TOKEN=${planted}\nPRIVATE_BLOCK="-----BEGIN KEY-----\n${planted}==\nQQ${planted.toUpperCase()}=\n-----END KEY-----"\n${planted}X=\n`);
  fs.writeFileSync(s.conf, `HANDOVER_DIR=/${planted}\n`);
  ok(s.ca('watch'));
  ok(s.luna('utc'));
  ok(s.upsert('JIRA_EMAIL', planted));
  fs.appendFileSync(s.envFile, `BITBUCKET_API_TOKEN=${planted}\n${planted}Y=\n`);
  fs.writeFileSync(s.json, JSON.stringify({ policy: { HIMMEL_FLEET_CAP: planted } }));
  ok(s.ca('watch'));
  const doctor = s.doctor().filter((l) => /C74-config-(missing|drift|watch)/.test(l)).join('\n');
  ok(s.ca('accept'));
  fs.rmSync(s.envFile);
  ok(s.ca('watch'));
  const bodies = s.rows("SELECT subject || ' ' || body AS b FROM events").map((r) => r.b).join('\n');
  assert.match(bodies, /BITBUCKET_API_TOKEN/);
  assert.match(bodies, /JIRA_EMAIL/);
  assert.match(bodies, /policy\.HIMMEL_FLEET_CAP/);
  for (const text of [bodies, doctor]) assert.equal(text.toLowerCase().includes(planted.toLowerCase()), false);
  assert.equal(s.alerts().filter((l) => /no himmel write/.test(l)).join('\n').toLowerCase().includes(planted.toLowerCase()), false);
});

const STATES = {
  absent: (s) => { fs.rmSync(path.dirname(s.db), { recursive: true, force: true }); },
  disabled: (s) => { const db = new DatabaseSync(s.db); db.exec("UPDATE meta SET value='0' WHERE key='enabled'"); db.close(); },
  locked: (s) => { const db = new DatabaseSync(s.db); db.exec('BEGIN IMMEDIATE'); return () => db.close(); },
  broken: (s) => { for (const x of ['', '-wal', '-shm']) fs.rmSync(s.db + x, { force: true }); fs.writeFileSync(s.db, 'not a database '.repeat(400), { mode: 0o600 }); },
};
for (const [state, set] of Object.entries(STATES)) {
  test(`CE7 a settings write goes on with one stderr line while the state database is ${state}`, () => {
    const s = written();
    const undo = set(s);
    const said = (r) => ok(r).stderr.split('\n').filter((l) => l.startsWith('config-audit: '));
    const want = new RegExp(`^config-audit: the state database is ${state}.*no event`);
    let lines = said(s.luna('local'));
    assert.equal(lines.length, 1, lines.join('\n'));
    assert.match(lines[0], want);
    assert.equal(JSON.parse(fs.readFileSync(s.json, 'utf8')).reports.report_day, 'local');
    lines = said(s.upsert('JIRA_EMAIL', 'x@example.invalid'));
    assert.equal(lines.length, 1, lines.join('\n'));
    assert.match(lines[0], want);
    assert.match(fs.readFileSync(s.conf, 'utf8'), /JIRA_EMAIL=x@/);
    const id = ok(s.ca('list')).stdout.split('\n').find((l) => /wired-test/.test(l)).split(' ')[0];
    lines = said(s.ca('restore', id, '--file', 'config.json'));
    assert.equal(lines.length, 1, lines.join('\n'));
    assert.equal(fs.readFileSync(path.join(s.audit, 'audit.jsonl'), 'utf8').split('\n').filter(Boolean).length, 4);
    ok(s.ca('watch'));
    const taken = s.ca('accept');
    const reachable = ['absent', 'disabled'].includes(state);
    assert.equal(taken.status, reachable ? 0 : 1);
    assert.match(taken.stdout, reachable ? /^result=accepted$/m : /^result=incomplete: /m);
    undo?.();
  });
}

test('CE7 a database that answers again gets the event from the second try, with no drift', () => {
  const s = written();
  const id = ok(s.ca('pre', s.json, '--script', 't')).stdout.trim();
  fs.writeFileSync(`${s.json}.next`, '{"version":1,"reports":{"report_day":"local"}}\n');
  const db = new DatabaseSync(s.db);
  db.exec('BEGIN IMMEDIATE');
  const first = ok(s.ca('staged', id, s.json, `${s.json}.next`, 'write', '--script', 't'));
  const staged = first.stdout.trim();
  db.close();
  assert.equal(staged, 'tried');
  assert.doesNotMatch(first.stderr, /no event was recorded/);
  fs.renameSync(`${s.json}.next`, s.json);
  ok(s.ca('post', id, s.json, 'write', '--script', 't', '--staged', staged));
  ok(s.ca('watch'));
  assert.equal(s.events('config.write').length, 2);
  assert.equal(s.events('config.drift').length, 0);
});

test('CE31 a station that never enabled the database reads absent on a node without node:sqlite, and accept succeeds', () => {
  const s = written({ enable: false });
  const old = { NODE_OPTIONS: '--no-experimental-sqlite' };
  const watched = ok(s.caWith(old, 'watch'));
  assert.doesNotMatch(watched.stdout + watched.stderr, /state database/);
  assert.match(ok(s.caWith(old, 'accept')).stdout, /^result=accepted$/m);
});

test('CE29 a write, a drift record and an accept leave the lease of a running ingest alone', () => {
  const s = written();
  const held = '{"run":"running-ingest"}';
  const db = new DatabaseSync(s.db);
  db.prepare("INSERT OR REPLACE INTO cache_meta(key,value) VALUES ('lease',?)").run(held);
  db.close();
  const lease = () => s.rows("SELECT value FROM cache_meta WHERE key='lease'")[0]?.value;
  ok(s.luna('local'));
  assert.equal(lease(), held, 'after a write');
  fs.writeFileSync(s.json, '{"version":1,"reports":{"report_day":"by-hand"}}\n');
  ok(s.ca('watch'));
  assert.equal(s.drifts().length, 1);
  assert.equal(lease(), held, 'after a drift record');
  ok(s.ca('accept'));
  assert.equal(s.events('config.ack').filter((e) => e.body.path === s.json).length, 1);
  assert.equal(lease(), held, 'after an accept');
});

test('CE30 a key loss that was already told does not silence a later hand edit of the same file', () => {
  const s = written();
  fs.writeFileSync(s.conf, 'HANDOVER_DIR=/x\nJIRA_EMAIL=a\n');
  ok(s.ca('watch'));
  fs.writeFileSync(s.conf, 'JIRA_EMAIL=a\n');
  ok(s.ca('watch'));
  ok(s.ca('watch'));
  assert.equal(s.alerts().length, 1);
  fs.writeFileSync(s.conf, 'JIRA_EMAIL=b\n');
  ok(s.ca('watch'));
  ok(s.ca('watch'));
  assert.equal(s.alerts().length, 2);
  assert.match(s.alerts()[1], /himmel\.conf changed, and no himmel write/);
});

test('CE7 a sandbox home without its own database directory never reaches another database', () => {
  const s = station({ enable: false });
  const r = ok(s.sh(process.execPath, ['--no-warnings', '-e', 'require(process.argv[1]).update((d) => { d.version = 1; }, { file: process.argv[2], reason: "t" });', LUNA, s.json], { HIMMEL_STATE_DB_DIR: '' }));
  assert.match(r.stderr, /the state database is absent/);
});

test('CE8 export and rebuild reproduce config_files with no difference, also on a database from before these events', { skip: noExport }, () => {
  for (const legacy of [false, true]) {
    const s = station();
    if (legacy) {
      const db = new DatabaseSync(s.db);
      assert.equal(db.prepare("SELECT count(*) n FROM event_kinds WHERE kind LIKE 'config.%'").get().n, 0);
      db.close();
      const old = path.join(s.root, 'ledger-old');
      ok(s.state('export', old));
      assert.match(ok(s.state('rebuild', old)).stdout, /zero differences/);
    }
    ok(s.luna('utc'));
    fs.writeFileSync(s.envFile, 'JIRA_API_TOKEN=a1\nBITBUCKET_API_TOKEN=b2\nTELEGRAM_BOT_TOKEN=c3\nHANDOVER_DIR=/x\nOPENAI_API_KEY=d4\n');
    ok(s.ca('watch'));
    fs.writeFileSync(s.envFile, 'JIRA_API_TOKEN=a2\nBITBUCKET_API_TOKEN=b3\nTELEGRAM_BOT_TOKEN=c4\nHANDOVER_DIR_LONG_NAME_7=/x\nOPENAI_API_KEY=d5\n');
    ok(s.ca('watch'));
    fs.rmSync(s.json);
    ok(s.ca('watch'));
    ok(s.ca('accept'));
    const ledger = path.join(s.root, 'ledger');
    ok(s.state('export', ledger));
    const out = ok(s.state('rebuild', ledger)).stdout;
    assert.match(out, /^config_files: 2 rows, 0 differences/m);
    assert.match(out, /zero differences/);
    assert.equal(ok(s.state('verify')).stdout.trim(), 'chain ok');
  }
});

test('CE9 a drift alert that reaches no sink is retried until it does, then never sent again', () => {
  const s = written();
  ok(s.ca('watch'));
  fs.writeFileSync(path.join(s.root, 'sink-down'), '');
  fs.writeFileSync(s.json, '{"version":1,"reports":{"report_day":"by-hand"}}\n');
  ok(s.ca('watch'));
  assert.equal(s.alerts().length, 0);
  fs.rmSync(path.join(s.root, 'sink-down'));
  ok(s.ca('watch'));
  ok(s.ca('watch'));
  assert.equal(s.alerts().length, 1);
  assert.equal(s.drifts().length, 1);
});

test('CE10 the first pass takes files it has never seen as known, without an alert or a warning', () => {
  const s = station();
  fs.writeFileSync(s.conf, 'HANDOVER_DIR=/x\n');
  ok(s.ca('watch'));
  ok(s.ca('watch'));
  assert.deepEqual(s.events('config.drift').map((e) => [e.body.path, e.body.reason]), [[s.conf, 'first-seen']]);
  assert.equal(s.alerts().length, 0);
  assert.match(line(s.doctor(), /C74-config-drift/), /^OK /);
  fs.writeFileSync(s.conf, 'HANDOVER_DIR=/y\n');
  ok(s.ca('watch'));
  assert.equal(s.drifts().length, 1);
});

test('CE11 an event body takes listed fields only: names and checksums', async () => {
  const { validateBody } = await import('../reducers.mjs');
  const sha = 'a'.repeat(64);
  const write = { path: '/x', file: 'config.json', action: 'write', sha_after: sha };
  assert.deepEqual(validateBody('config.write', write), write);
  for (const [kind, body] of [
    ['config.write', { ...write, value: 'v' }], ['config.write', { ...write, sha_after: 'v' }], ['config.write', { ...write, added: ['A'] }],
    ['config.drift', { path: '/x', file: 'config.json', reason: 'other' }], ['config.ack', { path: '/x' }],
  ]) assert.throws(() => validateBody(kind, body), { code: 'bad-body' }, JSON.stringify(body));
});

test('CE12 a piece of a many-line value that looks like a key is never named, whatever its quotes are', () => {
  const piece = ['ZQ93', 'PIECE'].join('');
  const s = station();
  const shapes = (n) => [
    `A_TOKEN="first\\"\n${piece}${n}A=x\n"`, `B_TOKEN='first\\'\n${piece}${n}B=x\n'`, `C_TOKEN="open\n${piece}${n}C=x`,
    `D_TOKEN=first\\\n${piece}${n}D=x`, `-----BEGIN KEY-----\n${piece}${n}E=\n`, `JIRA_API_TOKEN=${n}`,
  ].join('\n');
  fs.writeFileSync(s.envFile, shapes(1));
  fs.writeFileSync(s.conf, shapes(1));
  ok(s.ca('watch'));
  fs.writeFileSync(s.envFile, `${shapes(1)}\n${shapes(2)}\n`);
  ok(s.upsert('JIRA_EMAIL', 'x'));
  fs.appendFileSync(s.conf, `${shapes(3)}\n`);
  ok(s.ca('watch'));
  const said = [...s.rows('SELECT body FROM events').map((r) => r.body), ...s.alerts()].join('\n');
  assert.match(said, /JIRA_API_TOKEN/);
  assert.match(said, /JIRA_EMAIL/);
  assert.match(said, /no himmel write/);
  assert.equal(said.includes(piece), false);
});

test('CE13 a writer that puts the old content back over a hand edit leaves its own event', () => {
  const s = written();
  ok(s.ca('watch'));
  const first = fs.readFileSync(s.json);
  fs.writeFileSync(s.json, '{"version":1,"reports":{"report_day":"by-hand"}}\n');
  const id = ok(s.ca('pre', s.json, '--script', 'old-writer')).stdout.trim();
  fs.writeFileSync(s.json, first);
  ok(s.ca('post', id, s.json, 'write', '--script', 'old-writer'));
  const w = s.events('config.write');
  assert.equal(w.length, 2);
  assert.notEqual(w[1].body.sha_before, w[1].body.sha_after);
  assert.equal(path.basename(w[1].body.backup), id);
  ok(s.ca('watch'));
  assert.equal(s.events('config.drift').length, 0);
});

test('CE14 a write recorded while the watcher looks is not judged by what the watcher read before it', () => {
  const s = written();
  fs.writeFileSync(s.json, '{"version":1,"reports":{"report_day":"by-hand"}}\n');
  const seen = { path: s.json, file: 'config.json', sha: 'b'.repeat(64) };
  const c = s.lib('compare', { files: [seen] });
  assert.equal(c.differ.length, 1);
  ok(s.luna('local'));
  const now = s.file(s.json);
  assert.equal(s.lib('drift', { files: [{ ...seen, event: c.differ[0].event }] }).status, 'ok');
  assert.deepEqual(s.file(s.json), now);
  assert.equal(s.drifts().length, 0);
  const again = s.lib('compare', { files: [seen] }).differ[0];
  assert.equal(s.lib('drift', { files: [{ ...seen, event: again.event }] }).open.length, 1);
});

for (const [when, by, want] of [['before', 'writer', []], ['after', 'writer', []], ['before', 'hand', ['unrecorded']], ['after', 'hand', ['unrecorded']]]) {
  test(`CE15 a restore that is refused because of a ${by} just ${when} its event leaves the record of that change alone`, () => {
    const s = written();
    ok(s.luna('local'));
    ok(s.ca('watch'));
    const id = ok(s.ca('list')).stdout.split('\n').find((l) => /wired-test/.test(l)).split(' ')[0];
    const hook = path.join(s.root, 'between.cjs');
    fs.writeFileSync(hook, `
      const cp = require('child_process'), fs = require('fs'), run = cp.spawnSync;
      let done = process.argv[1] !== 'restore';
      const other = () => {
        done = true;
        if (${JSON.stringify(by)} === 'hand') return fs.writeFileSync(${JSON.stringify(s.json)}, '{"version":1,"reports":{"report_day":"by-hand"}}');
        const r = run(process.execPath, ['--no-warnings', '-e', 'require(process.argv[1]).update((d) => { d.reports = { report_day: "utc", report_hour: 7 }; }, { file: process.argv[2], reason: "other" });',
          ${JSON.stringify(LUNA)}, ${JSON.stringify(s.json)}], { env: { ...process.env, NODE_OPTIONS: '' }, encoding: 'utf8' });
        if (r.status !== 0) throw new Error(r.stderr);
      };
      cp.spawnSync = (...a) => {
        const mine = !done && a[1] && a[1].includes('write');
        if (mine && ${JSON.stringify(when)} === 'before') other();
        const r = run(...a);
        if (mine && ${JSON.stringify(when)} === 'after') other();
        return r;
      };`);
    const r = s.caWith({ NODE_OPTIONS: `--require=${hook}` }, 'restore', id, '--file', 'config.json', '--yes');
    assert.equal(r.status, 1);
    assert.match(r.stdout, /result=live-changed/);
    ok(s.ca('watch'));
    assert.deepEqual(s.drifts().map((e) => e.body.reason), want);
  });
}

test('CE16 accept takes this set only; a changed .env of another checkout stays open until it is named or that checkout is gone', () => {
  const s = written();
  fs.writeFileSync(s.envFile, 'JIRA_API_TOKEN=0\n');
  ok(s.ca('watch'));
  const other = path.join(s.root, 'clone2', '.env');
  fs.mkdirSync(path.dirname(other));
  const there = { HIMMEL_CONFIG_AUDIT_ENV_FILE: other };
  const change = (n) => { fs.writeFileSync(other, `JIRA_API_TOKEN=${n}\n`); ok(s.caWith(there, 'watch')); };
  change(1);
  change(2);
  fs.writeFileSync(s.json, '{"version":1,"reports":{"report_day":"by-hand"}}\n');
  ok(s.ca('watch'));
  assert.deepEqual(s.drifts().map((e) => e.body.path), [other, s.json]);
  const said = ok(s.ca('accept')).stdout;
  assert.match(said, /^result=accepted$/m);
  assert.ok(said.includes(`still open: ${other}`));
  assert.match(line(s.doctor(), /C74-config-drift/), /^WARN .*\.env/);
  assert.equal(s.ca('accept', '--file', s.json).status, 1);
  assert.match(ok(s.ca('accept', '--file', other)).stdout, /^result=accepted$/m);
  assert.match(line(s.doctor(), /C74-config-drift/), /^OK /);
  change(3);
  assert.match(line(s.doctor(), /C74-config-drift/), /^WARN /);
  fs.rmSync(path.dirname(other), { recursive: true });
  fs.symlinkSync(path.dirname(other), path.dirname(other));
  assert.ok(ok(s.ca('accept')).stdout.includes(`still open: ${other}`));
  fs.unlinkSync(path.dirname(other));
  assert.doesNotMatch(ok(s.ca('accept')).stdout, /still open/);
  assert.match(line(s.doctor(), /C74-config-drift/), /^OK /);
});

test('CE17 a pass that could not record a change is not a pass, and accept says when it could not record', () => {
  const s = written();
  ok(s.ca('watch'));
  const old = `${new Date(Date.now() - 7 * 60000).toISOString()}\n`;
  fs.writeFileSync(path.join(s.audit, 'last-pass'), old);
  fs.writeFileSync(s.json, '{"version":1,"reports":{"report_day":"by-hand"}}\n');
  const db = new DatabaseSync(s.db);
  db.exec('BEGIN IMMEDIATE');
  assert.match(ok(s.ca('watch')).stderr, /the state database is locked/);
  assert.equal(fs.readFileSync(path.join(s.audit, 'last-pass'), 'utf8'), old);
  assert.match(line(s.doctor(), /C74-config-watch/), /^WARN /);
  db.close();
  ok(s.ca('watch'));
  assert.notEqual(fs.readFileSync(path.join(s.audit, 'last-pass'), 'utf8'), old);
  assert.equal(s.drifts().length, 1);
  db.open();
  db.exec('BEGIN IMMEDIATE');
  const r = s.ca('accept');
  assert.equal(r.status, 1);
  assert.match(r.stdout, /^result=incomplete: .*run accept again/m);
  db.close();
  assert.match(line(s.doctor(), /C74-config-drift/), /^WARN /);
  assert.match(ok(s.ca('accept')).stdout, /^result=accepted$/m);
  assert.match(line(s.doctor(), /C74-config-drift/), /^OK /);
});

test('CE18 a deleted file whose alert reached no sink is still reported after the file is back', () => {
  const s = written();
  ok(s.ca('watch'));
  const kept = fs.readFileSync(s.json);
  const down = path.join(s.root, 'sink-down');
  fs.writeFileSync(down, '');
  fs.rmSync(s.json);
  ok(s.ca('watch'));
  assert.equal(s.drifts().length, 1);
  fs.writeFileSync(s.json, kept);
  fs.rmSync(down);
  ok(s.ca('watch'));
  ok(s.ca('watch'));
  assert.equal(s.alerts().length, 1);
  assert.match(s.alerts()[0], /config\.json was removed, and no himmel write/);
});

test('CE19 two watches at the same time send one alert', () => {
  const s = written();
  ok(s.ca('watch'));
  const sink = path.join(s.root, 'alert-cmd');
  fs.writeFileSync(sink, fs.readFileSync(sink, 'utf8').replace('\n', '\nsleep 1\n'));
  fs.writeFileSync(s.json, '{"version":1,"reports":{"report_day":"by-hand"}}\n');
  ok(s.sh('bash', ['-c', 'bash "$1" watch & a=$!; bash "$1" watch & b=$!; wait "$a" && wait "$b"', 'two', CA]));
  assert.equal(s.alerts().length, 1);
  assert.equal(s.drifts().length, 1);
});

test('CE20 the mark of the last alert counts for the database it came from only', () => {
  const s = written();
  for (const day of ['local', 'utc', 'local', 'utc']) ok(s.luna(day));
  ok(s.ca('watch'));
  const edit = (day) => { fs.writeFileSync(s.json, `{"version":1,"reports":{"report_day":"${day}"}}\n`); ok(s.ca('watch')); };
  edit('by-hand');
  assert.equal(s.alerts().length, 1);
  const told = s.drifts()[0].id;
  fs.rmSync(path.dirname(s.db), { recursive: true });
  assert.equal(s.state('enable').status, 0);
  ok(s.luna('utc'));
  const down = path.join(s.root, 'sink-down');
  fs.writeFileSync(down, '');
  edit('by-hand-again');
  assert.ok(s.drifts()[0].id < told);
  for (let n = 0; s.rows('SELECT max(id) m FROM events')[0].m < told; n++) ok(s.luna(n % 2 ? 'utc' : 'local'));
  fs.rmSync(down);
  ok(s.ca('watch'));
  ok(s.ca('watch'));
  assert.equal(s.alerts().length, 2);
});

test('CE21 accept does not take back a write that was recorded while it looked', () => {
  const s = written();
  const old = s.file(s.json);
  const { head } = s.lib('view', { absent: [] });
  ok(s.luna('local'));
  const now = s.file(s.json);
  const files = [{ path: s.json, file: 'config.json', sha: old.sha }];
  assert.equal(s.lib('accept', { files, head }).missed, true);
  assert.deepEqual(s.file(s.json), now);
  assert.equal(s.lib('accept', { files: [{ ...files[0], sha: now.sha }], head: s.lib('view', { absent: [] }).head }).missed, false);
  assert.equal(s.events('config.ack').length, 1);
});

test('CE22 a watch that cannot make its lock sends nothing and is not a pass', () => {
  const s = written();
  ok(s.ca('watch'));
  const old = `${new Date(Date.now() - 7 * 60000).toISOString()}\n`;
  fs.writeFileSync(path.join(s.audit, 'last-pass'), old);
  fs.writeFileSync(s.json, '{"version":1,"reports":{"report_day":"by-hand"}}\n');
  const locks = path.join(s.audit, 'locks');
  fs.rmSync(locks, { recursive: true, force: true });
  fs.writeFileSync(locks, '');
  const r = s.ca('watch');
  assert.equal(r.status, 1);
  assert.match(r.stderr, /this pass is skipped, because its lock/);
  assert.equal(s.alerts().length, 0);
  assert.equal(fs.readFileSync(path.join(s.audit, 'last-pass'), 'utf8'), old);
  fs.rmSync(locks);
  ok(s.ca('watch'));
  assert.equal(s.alerts().length, 1);
});

test('CE32 a watch whose locks folder refuses a new lock says so and is not a pass', () => {
  const s = written();
  ok(s.ca('watch'));
  const locks = path.join(s.audit, 'locks');
  fs.chmodSync(locks, 0o500);
  const r = s.ca('watch');
  fs.chmodSync(locks, 0o700);
  assert.equal(r.status, 1, r.stderr);
  assert.match(r.stderr, /this pass is skipped, because its lock/);
  assert.doesNotMatch(r.stderr, /another watch is still running/);
});

test('CE23 a loss alert that the sink refuses hides no other change', () => {
  const s = written();
  fs.writeFileSync(s.conf, 'JIRA_EMAIL=a\n');
  ok(s.ca('watch'));
  fs.writeFileSync(path.join(s.root, 'no-loss'), '');
  fs.rmSync(s.json);
  fs.writeFileSync(s.conf, 'JIRA_EMAIL=b\n');
  ok(s.ca('watch'));
  assert.equal(s.alerts().length, 1);
  assert.match(s.alerts()[0], /himmel\.conf changed/);
  assert.match(s.alerts()[0], /config\.json was removed/);
  fs.rmSync(path.join(s.root, 'no-loss'));
  ok(s.ca('watch'));
  assert.equal(s.alerts().length, 1);
});

test('CE24 accept does not take the old content while a recorded write is on its way', () => {
  const s = written();
  ok(s.ca('watch'));
  const old = s.file(s.json).sha;
  fs.writeFileSync(s.json, '{"version":1,"reports":{"report_day":"by-hand"}}\n');
  ok(s.ca('watch'));
  const hand = s.file(s.json).sha;
  const next = path.join(s.root, 'next.json');
  fs.writeFileSync(next, '{"version":1,"reports":{"report_day":"utc"}}\n');
  ok(s.ca('staged', '', s.json, next, 'write', '--script', 'slow-writer'));
  const now = s.file(s.json);
  assert.notEqual(now.sha, old);
  const one = s.ca('accept', '--file', s.json);
  assert.equal(one.status, 1);
  assert.match(one.stdout, /^result=refused: a himmel write of .* is under way/m);
  const all = s.ca('accept');
  assert.equal(all.status, 1);
  assert.match(all.stdout, /^result=incomplete: .*a himmel write came in between/m);
  assert.deepEqual(s.file(s.json), now);
  fs.renameSync(next, s.json);
  ok(s.ca('watch'));
  assert.deepEqual(s.drifts().map((e) => e.body.sha), [hand]);
  assert.match(ok(s.ca('accept')).stdout, /^result=accepted$/m);
});

test('CE25 accept refuses a file it cannot read, and a first look at the database that failed', () => {
  const s = written();
  ok(s.ca('watch'));
  const kept = fs.readFileSync(s.json);
  fs.rmSync(s.json);
  fs.mkdirSync(s.json);
  ok(s.ca('watch'));
  const before = s.file(s.json);
  const one = s.ca('accept', '--file', s.json);
  assert.equal(one.status, 1);
  assert.match(one.stdout, /^result=refused: .*config\.json cannot be read$/m);
  const all = s.ca('accept');
  assert.equal(all.status, 1);
  assert.match(all.stdout, /^result=incomplete: .*config\.json cannot be read/m);
  assert.deepEqual(s.file(s.json), before);
  fs.rmdirSync(s.json);
  fs.writeFileSync(s.json, kept);
  assert.equal(s.lib('accept', { files: [{ path: s.json, file: 'config.json', sha: before.sha }] }).missed, true);
  assert.match(ok(s.ca('accept')).stdout, /^result=accepted$/m);
});

test('CE26 the command that accept prints for another checkout runs as printed', () => {
  const s = written();
  fs.writeFileSync(s.envFile, 'JIRA_API_TOKEN=0\n');
  ok(s.ca('watch'));
  const other = path.join(s.root, "it's a clone", '.env');
  fs.mkdirSync(path.dirname(other));
  for (const n of [1, 2]) { fs.writeFileSync(other, `JIRA_API_TOKEN=${n}\n`); ok(s.caWith({ HIMMEL_CONFIG_AUDIT_ENV_FILE: other }, 'watch')); }
  ok(s.ca('watch'));
  const args = /accept --file (.*)$/m.exec(ok(s.ca('accept')).stdout)[1];
  assert.equal(s.sh('bash', ['-c', `printf %s ${args}`]).stdout, other);
  assert.match(ok(s.ca('accept', '--file', other)).stdout, /^result=accepted$/m);
});

test('CE27 a post-only write reversed before the first watch is a hand change', () => {
  const s = written();
  const before = fs.readFileSync(s.json);
  const id = ok(s.ca('pre', s.json, '--script', 'old-writer')).stdout.trim();
  fs.writeFileSync(s.json, '{"version":1}');
  ok(s.ca('post', id, s.json, 'write', '--script', 'old-writer'));
  fs.writeFileSync(s.json, before);
  ok(s.ca('watch'));
  assert.deepEqual(s.drifts().map((d) => d.body.reason), ['unrecorded']);
});

test('CE28 a watch without an enabled database cannot refresh its last completed check', () => {
  const s = written();
  ok(s.ca('watch'));
  const old = new Date(Date.now() - 7 * 60000).toISOString();
  fs.writeFileSync(path.join(s.audit, 'last-pass'), old);
  ok(s.state('disable'));
  fs.writeFileSync(s.json, '{"version":1}');
  ok(s.ca('watch'));
  assert.equal(line(s.doctor(), /C74-config-watch/), '');
  ok(s.state('enable'));
  assert.match(line(s.doctor(), /C74-config-watch/), /^WARN /);
});

test('CE29 doctor reports an open deletion in a second checkout only until restored', () => {
  const s = written();
  const other = path.join(s.root, 'clone2', '.env');
  fs.mkdirSync(path.dirname(other));
  const there = { HIMMEL_CONFIG_AUDIT_ENV_FILE: other };
  fs.writeFileSync(other, 'JIRA_EMAIL=a\n');
  ok(s.caWith(there, 'watch'));
  fs.rmSync(other);
  ok(s.caWith(there, 'watch'));
  assert.match(line(s.doctor(), /C74-config-missing/), /^FAIL .*clone2/);
  fs.writeFileSync(other, 'JIRA_EMAIL=a\n');
  assert.match(line(s.doctor(), /C74-config-missing/), /^OK /);
});

const RETIRED = /^TELEGRAM_OLD_KEYS="([^"]+)"$/m.exec(fs.readFileSync(DOCTOR, 'utf8'))[1].split(' ');
const confOf = (keys) => keys.map((k) => `${k}=x\n`).join('');

for (const [label, gone, want] of [['only retired keys', RETIRED, []], ['another key too', [...RETIRED, 'HANDOVER_DIR'], ['unrecorded']]]) {
  test(`CE33 a first sight with ${label} gone since the last snapshot reads ${want[0] ?? 'as known'}`, () => {
    const s = station({ enable: false });
    const all = [...RETIRED, 'HANDOVER_DIR', 'JIRA_EMAIL'];
    fs.writeFileSync(s.conf, confOf(all));
    ok(s.ca('watch'));
    fs.writeFileSync(s.conf, confOf(all.filter((k) => !gone.includes(k))));
    assert.equal(s.state('enable').status, 0);
    ok(s.ca('watch'));
    assert.deepEqual(s.drifts().map((e) => e.body.reason), want);
    assert.equal(s.alerts().length, 1);
    assert.match(line(s.doctor(), /C74-config-drift/), want.length ? /^WARN / : /^OK /);
  });
}

test('CE34 a retired key removed by hand from a recorded file is still a change, told once', () => {
  const s = station();
  fs.writeFileSync(s.conf, confOf([...RETIRED, 'JIRA_EMAIL']));
  ok(s.ca('watch'));
  fs.writeFileSync(s.conf, confOf(['JIRA_EMAIL']));
  ok(s.ca('watch'));
  assert.deepEqual(s.drifts().map((e) => e.body.reason), ['unrecorded']);
  assert.equal(s.alerts().length, 1);
});

test('CE35 beside a key that stays lost, each later change is told once and by its own name', () => {
  const s = written();
  fs.writeFileSync(s.conf, 'JIRA_EMAIL=a\nHANDOVER_DIR=/x\n');
  ok(s.ca('watch'));
  assert.match(ok(s.ca('accept')).stdout, /result=accepted/);
  fs.writeFileSync(s.conf, 'JIRA_EMAIL=a\n');
  ok(s.ca('watch'));
  const told = () => s.alerts().length, policy = (key) => {
    const doc = JSON.parse(fs.readFileSync(s.json, 'utf8'));
    doc.policy = { ...doc.policy, [key]: '1' };
    fs.writeFileSync(s.json, JSON.stringify(doc));
    for (let i = 0; i < 2; i++) ok(s.ca('watch'));
    return s.alerts().at(-1);
  };
  const before = told();
  assert.match(policy('HIMMEL_FLEET_CAP'), /added: policy\.HIMMEL_FLEET_CAP\)/);
  const next = policy('ARMAUTOMERGE');
  assert.match(next, /added: policy\.ARMAUTOMERGE\)/);
  assert.doesNotMatch(next, /HIMMEL_FLEET_CAP/);
  fs.appendFileSync(s.conf, 'USER_SLUG=me\n');
  for (let i = 0; i < 2; i++) ok(s.ca('watch'));
  assert.match(s.alerts().at(-1), /himmel\.conf changed.*\(added: USER_SLUG\)/);
  assert.doesNotMatch(s.alerts().at(-1), /HANDOVER_DIR/);
  assert.equal(told(), before + 3);
  assert.match(s.ca('check').stdout, /^LOSS\thimmel\.conf\tlost keys\tHANDOVER_DIR\t/m);
});

test('CE36 a key lost and another one changed in the same save are both told, in one alert', () => {
  const s = written();
  fs.writeFileSync(s.conf, 'JIRA_EMAIL=a\nHANDOVER_DIR=/x\n');
  ok(s.ca('watch'));
  assert.match(ok(s.ca('accept')).stdout, /result=accepted/);
  const before = s.alerts().length;
  fs.writeFileSync(s.conf, 'JIRA_EMAIL=b\n');
  for (let i = 0; i < 3; i++) ok(s.ca('watch'));
  const told = s.alerts().slice(before).join('\n');
  assert.match(told, /lost keys: HANDOVER_DIR \(changed: JIRA_EMAIL\)/);
  assert.equal(s.alerts().length, before + 1);
});

test('CE41 a change told beside a lost key is not named again when the next change comes before the next pass', () => {
  const s = written();
  fs.writeFileSync(s.conf, 'JIRA_EMAIL=a\nHANDOVER_DIR=/x\nUSER_SLUG=me\n');
  ok(s.ca('watch'));
  assert.match(ok(s.ca('accept')).stdout, /result=accepted/);
  const next = (body) => {
    const before = s.alerts().length;
    fs.writeFileSync(s.conf, body);
    ok(s.ca('watch'));
    return s.alerts().slice(before).join('\n');
  };
  assert.match(next('JIRA_EMAIL=b\nUSER_SLUG=me\n'), /lost keys: HANDOVER_DIR \(changed: JIRA_EMAIL\)/);
  const edit = next('JIRA_EMAIL=b\nUSER_SLUG=you\n');
  assert.match(edit, /changed: USER_SLUG/);
  assert.doesNotMatch(edit, /JIRA_EMAIL/);
  const loss = next('JIRA_EMAIL=b\n');
  assert.match(loss, /lost keys: .*USER_SLUG/);
  assert.doesNotMatch(loss, /JIRA_EMAIL/);
});

test('CE42 a key lost beside a renamed one with the same value is one alert, and later changes do not name either again', () => {
  const s = written();
  fs.writeFileSync(s.conf, 'HANDOVER_DIR=1\nLUNA_VAULT_PATH=1\nJIRA_EMAIL=a\n');
  ok(s.ca('watch'));
  assert.match(ok(s.ca('accept')).stdout, /result=accepted/);
  const next = (body) => {
    const before = s.alerts().length;
    fs.writeFileSync(s.conf, body);
    for (let i = 0; i < 4; i++) ok(s.ca('watch'));
    return s.alerts().slice(before);
  };
  const loss = next('CR_PROFILE=1\nJIRA_EMAIL=a\n');
  assert.equal(loss.length, 1, loss.join('\n'));
  assert.match(loss[0], /lost keys: LUNA_VAULT_PATH \(renamed: HANDOVER_DIR to CR_PROFILE\)/);
  const later = next('CR_PROFILE=1\nHIMMEL_AFK=2\nJIRA_EMAIL=a\n');
  assert.equal(later.length, 1, later.join('\n'));
  assert.match(later[0], /added: HIMMEL_AFK/);
  assert.doesNotMatch(later[0], /HANDOVER_DIR|LUNA_VAULT_PATH|CR_PROFILE/);
});

test('CE37 without a database a rename beside a lost key is said once, and the key stays lost', () => {
  const s = station({ enable: false });
  fs.writeFileSync(s.conf, 'JIRA_EMAIL=a\nHANDOVER_DIR=/x\nUSER_SLUG=me\n');
  ok(s.ca('watch'));
  fs.writeFileSync(s.conf, 'JIRA_EMAIL=a\nUSER_SLUG=me\n');
  ok(s.ca('watch'));
  fs.writeFileSync(s.json, '{"policy":{"ONE":"1"}}\n');
  ok(s.ca('watch'));
  fs.writeFileSync(s.json, '{"policy":{"TWO":"1"}}\n');
  assert.match(ok(s.ca('watch')).stderr, /config\.json renamed: policy\.ONE to policy\.TWO/);
  assert.doesNotMatch(ok(s.ca('watch')).stderr, /renamed/);
  assert.match(s.ca('check').stdout, /^LOSS\thimmel\.conf\tlost keys\tHANDOVER_DIR\t/m);
  assert.equal(s.alerts().length, 1);
});

test('CE38 a change whose record moved on in the meantime is not written, and the answer says so', () => {
  const s = written();
  const f = { path: s.json, file: 'config.json', sha: 'f'.repeat(64), seen: null, event: -1 };
  assert.equal(s.lib('drift', { files: [f] }).passed, 1);
  assert.equal(s.drifts().length, 0);
});

test('CE40 a change nobody was told about is still told when the same file then loses a key', () => {
  const s = written(), down = path.join(s.root, 'sink-down');
  fs.writeFileSync(s.conf, 'JIRA_EMAIL=a\nHANDOVER_DIR=/x\n');
  ok(s.ca('watch'));
  assert.match(ok(s.ca('accept')).stdout, /result=accepted/);
  const before = s.alerts().length;
  fs.writeFileSync(down, '');
  fs.writeFileSync(s.conf, 'JIRA_EMAIL=b\nHANDOVER_DIR=/x\n');
  s.ca('watch');
  fs.rmSync(down);
  fs.writeFileSync(s.conf, 'JIRA_EMAIL=b\n');
  for (let i = 0; i < 3; i++) ok(s.ca('watch'));
  const told = s.alerts().slice(before);
  assert.equal(told.filter((l) => /lost keys: HANDOVER_DIR/.test(l)).length, 1);
  assert.equal(told.filter((l) => /changed: JIRA_EMAIL/.test(l)).length, 1);
});

test('CE30 a save after a key loss reread is checked against a fresh snapshot', () => {
  const s = written();
  fs.writeFileSync(s.conf, 'JIRA_EMAIL=a\n');
  ok(s.ca('watch'));
  fs.rmSync(s.conf);
  const hook = path.join(s.root, 'before-compare.cjs');
  fs.writeFileSync(hook, `
    const cp = require('child_process'), run = cp.spawnSync;
    cp.spawnSync = (...a) => {
      if (a[1]?.includes('compare')) {
        const r = run(process.execPath, ['-e', 'require(process.argv[1]).update(d => { d.reports.report_day = "local"; }, {file: process.argv[2], reason: "next"});',
          ${JSON.stringify(LUNA)}, ${JSON.stringify(s.json)}], { env: { ...process.env, NODE_OPTIONS: '' }, encoding: 'utf8' });
        if (r.status !== 0) throw new Error(r.stderr);
      }
      return run(...a);
    };`);
  ok(s.caWith({ NODE_OPTIONS: '--require=' + hook }, 'watch'));
  assert.equal(s.events('config.write').length, 2);
  ok(s.ca('watch'));
  assert.deepEqual(s.drifts().map((d) => d.body.path), [s.conf]);
});

test('CE39 the alert row of a changed file stays open until the change is accepted', () => {
  const s = written(), bridge = path.join(s.root, 'bridge'), env = { HIMMEL_CONFIG_ALERT_CMD: '', BRIDGE_ROOT: bridge };
  ok(s.caWith(env, 'watch'));
  fs.mkdirSync(path.join(bridge, 'consoles'), { recursive: true });
  fs.writeFileSync(path.join(bridge, 'consoles', 'chief.md'), '');
  fs.writeFileSync(s.json, '{"policy":{"ONE":"1"}}\n');
  const states = () => s.rows("SELECT state FROM rows WHERE type='alert'").map((r) => r.state);
  for (let i = 0; i < 3; i++) s.caWith(env, 'watch');
  assert.deepEqual(states(), ['open']);
  assert.match(ok(s.ca('accept')).stdout, /result=accepted/);
  ok(s.caWith(env, 'watch'));
  assert.deepEqual(states(), ['done']);
});
