// Promise: the scheduled ingest command, on the default registry, ingests every eligible ledger and keeps advancing.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { once } from 'node:events';
import { appendFileSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { userInfo } from 'node:os';
import { fileURLToPath } from 'node:url';
import { DatabaseSync } from 'node:sqlite';
import { acquireIngestLock } from '../../telemetry/db.mjs';

const script = rel => fileURLToPath(new URL(rel, import.meta.url));
const schedule = script('../../telemetry/install-schedule.sh');
const compact = script('../compact-ledgers.mjs');
const schema = readFileSync(script('../../telemetry/tests/fixtures/t3-schema.sql'), 'utf8');

test('scheduled ingest on the default registry', async t => {
  const parent = process.env.HIMMEL_TMP_ROOT || join(userInfo().homedir, 'himmel_tmp', 'telemetry-tests');
  mkdirSync(parent, { recursive: true, mode: 0o700 });
  const root = realpathSync(mkdtempSync(join(realpathSync(parent), 'registry-ingest-')));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const env = { PATH: process.env.PATH, HOME: join(root, 'home'), T3CODE_HOME: join(root, 't3'), HIMMEL_TMP_ROOT: root,
    HIMMEL_TELEMETRY_DB_DIR: join(root, 'store'), TMPDIR: join(root, 'tmp'), SQLITE_TMPDIR: join(root, 'tmp'),
    HIMMEL_USAGE_STORE: join(root, 'usage'), HIMMEL_EVAL_RUNS_LEDGER: join(root, 'eval-runs.jsonl'),
    RUN_HOOK_CHAIN_RUN_LOG: join(root, 'hook-runs.jsonl') };
  const source = join(env.T3CODE_HOME, 'userdata', 'statev2.sqlite');
  for (const dir of [env.HOME, env.TMPDIR, env.HIMMEL_USAGE_STORE, dirname(source)]) mkdirSync(dir, { recursive: true, mode: 0o700 });
  const fixture = new DatabaseSync(source);
  fixture.exec(schema);
  fixture.exec(`INSERT INTO orchestration_v2_projection_metadata VALUES('thread-projections',2,1,'2026-12-10T12:00:00Z');
    INSERT INTO orchestration_events
    (sequence,event_id,aggregate_kind,stream_id,stream_version,event_type,occurred_at,actor_kind,payload_json,metadata_json,application_event_version)
    VALUES (1,'one','project','project',1,'project.updated','2026-12-10T12:00:00Z','system','{}','{}',2)`);
  fixture.close();

  const ledgers = {
    'usage-records': [join(env.HIMMEL_USAGE_STORE, 'records.jsonl'),
      n => ({ v: 1, ticket: `DEMO-${n}`, day: '2026-12-10', totals: {} })],
    'eval-runs': [env.HIMMEL_EVAL_RUNS_LEDGER,
      n => ({ eval: 'qmd-quality', run_id: `demo-${n}`, status: 'ok', ts: '2026-12-10T12:00:00Z', config: {} })],
  };
  writeFileSync(env.RUN_HOOK_CHAIN_RUN_LOG, JSON.stringify({ ts: '2026-12-10T12:00:00Z', event: 'PreToolUse', exit: 0, elapsed: 1, members: [] }) + '\n', { mode: 0o600 });
  const rows = n => Object.values(ledgers).map(([path, make]) => [path, JSON.stringify(make(n)) + '\n']);
  for (const [path, line] of rows(1)) writeFileSync(path, line, { mode: 0o600 });

  const argv = platform => {
    const result = spawnSync('bash', [schedule, '--node', process.execPath, '--print', '--platform', platform], { env, cwd: root, encoding: 'utf8' });
    assert.equal(result.status, 0, result.stderr);
    if (platform === 'darwin') {
      const array = [...result.stdout.matchAll(/<array>(.*?)<\/array>/g)].map(m => m[1]).find(a => a.includes('ingest-all-once'));
      return [...array.matchAll(/<string>(.*?)<\/string>/g)].map(m => m[1]);
    }
    const line = result.stdout.split('\n').find(l => l.startsWith('ExecStart=') && l.includes('ingest-all-once'));
    return [...line.slice('ExecStart='.length).matchAll(/"([^"]+)"|([^\s"]+)/g)].map(m => m[1] ?? m[2]);
  };
  const command = argv('linux');
  assert.equal(command[0], process.execPath);
  assert.deepEqual(argv('darwin'), command);

  const refusedHookRuns = spawnSync(process.execPath, [compact, '--id', 'hook-runs', '--adopt'], { env, cwd: root, encoding: 'utf8' });
  assert.notEqual(refusedHookRuns.status, 0);
  const adopted = Object.keys(ledgers).map(id =>
    [id, spawnSync(process.execPath, [compact, '--id', id, '--adopt'], { env, cwd: root, encoding: 'utf8' })]);
  const cursors = () => {
    const db = new DatabaseSync(join(env.HIMMEL_TELEMETRY_DB_DIR, 'himmel-telemetry.db'), { readOnly: true });
    try {
      return Object.fromEntries(db.prepare('SELECT ledger_id, byte_offset, ingested_at FROM jsonl_ingest_cursors').all()
        .map(c => [c.ledger_id, c]));
    } finally { db.close(); }
  };
  const tick = () => {
    const result = spawnSync(command[0], command.slice(1), { env, cwd: root, encoding: 'utf8', timeout: 60_000 });
    assert.equal(result.status, 0, result.stderr);
    return JSON.parse(result.stdout);
  };
  const assertAdvanced = (result, before) => {
    for (const id of Object.keys(ledgers)) assert.equal(result.ledgers[id].added, 1, `${id}: ${JSON.stringify(result.ledgers)}`);
    assert.equal(result.ledgers['hook-runs'], 'skipped:not-eligible');
    const now = cursors();
    for (const [id, [path]] of Object.entries(ledgers)) {
      assert.equal(now[id].byte_offset, statSync(path).size, id);
      if (before) {
        assert.ok(now[id].byte_offset > before[id].byte_offset, `${id} offset`);
        assert.ok(now[id].ingested_at > before[id].ingested_at, `${id} ingested_at`);
      }
    }
    return now;
  };

  const first = assertAdvanced(tick());
  for (const [id, result] of adopted) assert.equal(result.status, 0, `${id}: ${result.stderr}`);

  for (const [path, line] of rows(2)) appendFileSync(path, line);
  const second = assertAdvanced(tick(), first);

  for (const [path, line] of rows(3)) appendFileSync(path, line);
  const lock = acquireIngestLock(env);
  let locked = true;
  t.after(() => { if (locked) lock.release(); });
  const child = spawn(command[0], command.slice(1), { env, cwd: root, timeout: 60_000, stdio: ['ignore', 'pipe', 'pipe'] });
  let stdout = '', stderr = '';
  child.stdout.on('data', data => { stdout += data; });
  child.stderr.on('data', data => {
    stderr += data;
    if (locked && stderr.includes('already running; retrying')) {
      locked = false;
      lock.release();
    }
  });
  const [code] = await once(child, 'close');
  assert.equal(code, 0, stderr);
  assert.match(stderr, /already running; retrying/);
  assertAdvanced(JSON.parse(stdout), second);
});
