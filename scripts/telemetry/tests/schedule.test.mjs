// Promise: Both disabled schedules dispatch the same ingest tick with an explicit repository.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { once } from 'node:events';
import { mkdirSync, mkdtempSync, readFileSync, realpathSync, renameSync, rmSync, symlinkSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { userInfo } from 'node:os';
import { fileURLToPath } from 'node:url';
import { DatabaseSync } from 'node:sqlite';
import { acquireIngestLock } from '../db.mjs';

const schedule = fileURLToPath(new URL('../install-schedule.sh', import.meta.url));
const repo = realpathSync(fileURLToPath(new URL('../../../', import.meta.url)));
const schema = readFileSync(new URL('./fixtures/t3-schema.sql', import.meta.url), 'utf8');

test('printed Linux and Darwin argv runs from scratch and retries a competing backup lock', async t => {
  const parent = process.env.HIMMEL_TMP_ROOT || join(userInfo().homedir, 'himmel_tmp', 'telemetry-tests');
  mkdirSync(parent, { recursive: true, mode: 0o700 });
  const root = realpathSync(mkdtempSync(join(realpathSync(parent), 'schedule-')));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const env = { PATH: process.env.PATH, HOME: join(root, 'home'), T3CODE_HOME: join(root, 't3'), HIMMEL_TMP_ROOT: root,
    HIMMEL_TELEMETRY_DB_DIR: join(root, 'store'), TMPDIR: join(root, 'tmp'), SQLITE_TMPDIR: join(root, 'tmp'),
    HIMMEL_USAGE_STORE: join(root, 'usage'), HIMMEL_EVAL_RUNS_LEDGER: join(root, 'eval.jsonl'), RUN_HOOK_CHAIN_RUN_LOG: join(root, 'hooks.jsonl') };
  const path = join(env.T3CODE_HOME, 'userdata', 'statev2.sqlite');
  mkdirSync(env.HOME);
  mkdirSync(env.TMPDIR);
  mkdirSync(dirname(path), { recursive: true });
  const fixture = new DatabaseSync(path);
  fixture.exec(schema);
  fixture.exec(`INSERT INTO orchestration_v2_projection_metadata VALUES('thread-projections',2,1,'2026-12-10T12:00:00Z');
    INSERT INTO orchestration_events
    (sequence,event_id,aggregate_kind,stream_id,stream_version,event_type,occurred_at,actor_kind,payload_json,metadata_json,application_event_version)
    VALUES (1,'one','project','project',1,'project.updated','2026-12-10T12:00:00Z','system','{}','{}',2)`);
  fixture.close();

  const node = join(root, 'Homebrew node@26');
  symlinkSync(process.execPath, node);
  const command = platform => {
    const result = spawnSync('bash', [schedule, '--node', node, '--print', '--platform', platform], { env, cwd: root, encoding: 'utf8' });
    assert.equal(result.status, 0, result.stderr);
    assert.doesNotMatch(result.stdout, /WorkingDirectory/);
    assert.match(result.stdout, /backup/);
    if (platform === 'darwin') {
      assert.match(result.stdout, /<key>StartInterval<\/key><integer>900<\/integer>/);
      const arrays = [...result.stdout.matchAll(/<array>(.*?)<\/array>/g)].map(m => m[1]);
      return [...arrays.find(a => a.includes('ingest-all-once')).matchAll(/<string>(.*?)<\/string>/g)].map(m => m[1]);
    }
    assert.match(result.stdout, /OnCalendar=\*:0\/15/);
    const line = result.stdout.split('\n').find(l => l.startsWith('ExecStart=') && l.includes('ingest-all-once'));
    return [...line.slice('ExecStart='.length).matchAll(/"([^"]+)"|([^\s"]+)/g)].map(m => m[1] ?? m[2]);
  };
  const linux = command('linux');
  assert.equal(linux[0], node);
  assert.deepEqual(command('darwin'), linux);
  assert.deepEqual(linux.slice(2), ['ingest-all-once', '--repo', repo]);

  const lock = acquireIngestLock(env);
  const started = Date.now();
  const child = spawn(linux[0], linux.slice(1), { env, cwd: root, timeout: 20_000, stdio: ['ignore', 'pipe', 'pipe'] });
  let stdout = '', stderr = '';
  child.stdout.on('data', data => { stdout += data; });
  let locked = true;
  child.stderr.on('data', data => {
    stderr += data;
    if (locked && stderr.includes('already running; retrying')) {
      lock.release();
      locked = false;
    }
  });
  const [code] = await once(child, 'close');
  if (locked) lock.release();
  assert.equal(code, 0, stderr);
  assert.ok(Date.now() - started >= 10_000, 'the first step retried a busy lock');
  const result = JSON.parse(stdout);
  assert.equal(result.t3.last_sequence, 1);
  assert.deepEqual(result.ledgers, {
    'usage-records': 'skipped:not-adopted', 'eval-runs': 'skipped:not-adopted', 'hook-runs': 'skipped:not-eligible'
  });
  renameSync(path, path + '.unavailable');
  const missingT3 = spawnSync(linux[0], linux.slice(1), { env, cwd: root, encoding: 'utf8' });
  assert.equal(missingT3.status, 1, missingT3.stderr);
  const partial = JSON.parse(missingT3.stdout);
  assert.equal(partial.ok, false);
  assert.match(partial.t3.error, /ENOENT/);
  assert.deepEqual(partial.ledgers, result.ledgers);
});
