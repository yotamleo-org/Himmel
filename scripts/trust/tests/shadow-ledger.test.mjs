// the suite is the spec for the R0 shadow ledger. The properties that matter, in order:
// (1) it NEVER emits a permission decision (above all never `ask`); (2) the blind verdict is on disk BEFORE the process exits; (3) every malformed input still exits 0.

import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { after, before, describe, test } from 'node:test';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { makeTmpDir } from '../../lib/test-tmpdir.mjs';

import {
  append, canonical, chainHash, classify, collectionHealth, healthPath, genesisFor, lockFor,
  isApprovalInterrupt, lastRecord, readAll, readDrops, readLedger, refFor,
  requesterLane, shadowVerdict, summarize, wiredVerbs,
  EXPECTED_HOOKS, EXPECTED_VERBS, RECORDED_TOOLS,
  DEFAULT_LIMITS, createTally, dayOf, listSources, overLimit, printReport, prune, scanFile, sessionFile,
} from '../shadow-ledger.mjs';

const SANDBOX_HOME = makeTmpDir('shadow-ledger-home-');
Object.assign(process.env, { HOME: SANDBOX_HOME, XDG_CONFIG_HOME: path.join(SANDBOX_HOME, '.config'), HIMMEL_CONFIG_DIR: path.join(SANDBOX_HOME, '.himmel'), CLAUDE_CONFIG_DIR: path.join(SANDBOX_HOME, '.claude'), CLAUDE_USER_SETTINGS: path.join(SANDBOX_HOME, '.claude', 'settings.json'), GIT_CONFIG_GLOBAL: path.join(SANDBOX_HOME, '.gitconfig') });

const HERE = path.dirname(fileURLToPath(import.meta.url));
const SCRIPT = path.join(HERE, '..', 'shadow-ledger.mjs');

let TMP;
const CASE_DIRS = [];
before(() => {
  TMP = makeTmpDir('shadow-ledger-');
  process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
});
after(() => {
  for (const d of [...CASE_DIRS, TMP]) {
    try { fs.rmSync(d, { recursive: true, force: true }); } catch { }
  }
});

function freshDir() {
  const d = makeTmpDir('shadow-ledger-case-');
  CASE_DIRS.push(d);
  return d;
}

function rowFilesIn(dir) {
  const out = [];
  const days = path.join(dir, 'days');
  if (!fs.existsSync(days)) return out;
  for (const day of fs.readdirSync(days).sort()) {
    for (const n of fs.readdirSync(path.join(days, day)).sort()) {
      if (/^s-.*\.jsonl$/.test(n)) out.push(path.join(days, day, n));
    }
  }
  return out;
}

function onlyFile(dir) {
  const files = rowFilesIn(dir);
  assert.equal(files.length, 1, `expected one session file, got ${files.join(', ')}`);
  return files[0];
}

function rowsIn(dir) {
  return rowFilesIn(dir).flatMap((f) => readAll(f));
}

function runHook(args, stdin, dir) {
  return spawnSync(process.execPath, [SCRIPT, ...args], {
    input: stdin,
    encoding: 'utf8',
    env: { ...process.env, HIMMEL_TRUST_LEDGER_DIR: dir },
  });
}

const PRE_BASH = JSON.stringify({
  session_id: 's1',
  tool_name: 'Bash',
  tool_input: { command: 'git push --force origin main' },
  permission_mode: 'auto',
});

const beat = (ts) => ({
  ts, kind: 'heartbeat', session_id: 's-fixture', source: 'startup',
  hook_inventory: [...EXPECTED_VERBS],
});

const DAY_MS = 86400000;
const agoIso = (days) => new Date(Date.now() - days * DAY_MS).toISOString();

test('an effort level in the environment does not name a lane', () => {
  const keys = ['HIMMEL_LANE', 'CLAUDE_CODE_EFFORT_LEVEL', 'ANTHROPIC_BASE_URL'];
  const saved = keys.map((k) => [k, process.env[k]]);
  try {
    for (const k of keys) delete process.env[k];
    process.env.CLAUDE_CODE_EFFORT_LEVEL = 'high';
    assert.equal(requesterLane(), 'primary');
  } finally {
    for (const [k, v] of saved) if (v === undefined) delete process.env[k]; else process.env[k] = v;
  }
});

describe('never decides', () => {
  test('pre/post/notify all exit 0 with EMPTY stdout — no decision emitted', () => {
    const dir = freshDir();
    for (const [cmd, payload] of [
      ['pre', PRE_BASH],
      ['post', PRE_BASH],
      ['notify', JSON.stringify({ session_id: 's1', notification_type: 'permission' })],
    ]) {
      const r = runHook([cmd], payload, dir);
      assert.equal(r.status, 0, `${cmd} must exit 0`);
      assert.equal(r.stdout, '', `${cmd} must emit nothing on stdout`);
    }
  });

  test('source contains no permissionDecision of any kind', () => {
    const src = fs.readFileSync(SCRIPT, 'utf8');
    const code = src.split('\n').filter((l) => !l.trim().startsWith('//')).join('\n');
    assert.ok(!/permissionDecision/.test(code), 'must never emit permissionDecision');
    assert.ok(!/["']ask["']/.test(code), 'must never emit an `ask` decision');
    assert.ok(!/hookSpecificOutput/.test(code), 'must not shape a hook decision payload');
  });
});

describe('blind ordering', () => {
  test('the shadow verdict is durably on disk when the process exits', () => {
    const dir = freshDir();
    const r = runHook(['pre'], PRE_BASH, dir);
    assert.equal(r.status, 0);
    const rows = rowsIn(dir);
    assert.equal(rows.length, 1);
    assert.equal(rows[0].kind, 'request');
    assert.equal(rows[0].shadow_verdict, 'deny');
    assert.equal(rows[0].actual_verdict, null, 'actual is unknown at request time');
  });

  test('the request row carries the full record shape', () => {
    const dir = freshDir();
    runHook(['pre'], PRE_BASH, dir);
    const [row] = rowsIn(dir);
    for (const k of ['ts', 'class', 'requester_lane', 'lane_config_hash', 'target',
      'shadow_verdict', 'actual_verdict', 'prev_hash', 'hash']) {
      assert.ok(k in row, `missing field ${k}`);
    }
  });

  test('no transcript, no raw command, is stored', () => {
    const dir = freshDir();
    runHook(['pre'], PRE_BASH, dir);
    const text = fs.readFileSync(onlyFile(dir), 'utf8');
    assert.ok(!text.includes('--force'), 'raw command text must not reach the ledger');
    assert.ok(text.includes('git push'), 'the coarse class handle should survive');
  });
});

describe('fail-open', () => {
  for (const [name, stdin] of [
    ['empty stdin', ''],
    ['not json', 'this is not json'],
    ['json but not an object', '"hello"'],
    ['object with no tool', '{}'],
    ['null tool_input', '{"tool_name":"Bash","tool_input":null}'],
  ]) {
    test(`${name} → exit 0, silent`, () => {
      const r = runHook(['pre'], stdin, freshDir());
      assert.equal(r.status, 0);
      assert.equal(r.stdout, '');
    });
  }

  test('an unwritable ledger dir still exits 0', () => {
    const r = runHook(['pre'], PRE_BASH, path.join(os.devNull, 'nope', 'nested'));
    assert.equal(r.status, 0);
    assert.equal(r.stdout, '');
  });

  test('unknown subcommand exits 0', () => {
    const r = runHook(['wat'], PRE_BASH, freshDir());
    assert.equal(r.status, 0);
  });
});

describe('hash chain', () => {
  test('genesis, linkage, and order-independent canonicalisation', () => {
    const dir = freshDir();
    process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
    fs.mkdirSync(dir, { recursive: true });
    const a = append({ ts: '2026-08-04T00:00:00.000Z', kind: 'request', n: 1 });
    const b = append({ ts: '2026-08-04T00:00:01.000Z', kind: 'request', n: 2 });
    assert.equal(a.prev_hash, genesisFor(onlyFile(dir)), 'first record chains to the file genesis');
    assert.equal(b.prev_hash, a.hash, 'second record chains to the first');
    assert.equal(lastRecord(onlyFile(dir)).hash, b.hash);
    assert.equal(
      canonical({ b: 2, a: 1, hash: 'x' }),
      canonical({ a: 1, b: 2, hash: 'y' }),
    );
    process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
  });

  test('tampering with a record breaks its hash', () => {
    const rec = { ts: 'x', kind: 'request', class: 'bash:ls' };
    const h = chainHash('0'.repeat(64), rec);
    assert.notEqual(h, chainHash('0'.repeat(64), { ...rec, class: 'bash:rm' }));
    assert.notEqual(h, chainHash('f'.repeat(64), rec), 'prev_hash is bound in');
  });

  test('a stale lock left by a killed writer is reclaimed, not fatal', () => {
    const dir = freshDir();
    process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
    fs.mkdirSync(dir, { recursive: true });
    const lock = lockFor(path.join(dir, 'days', '2026-08-04', 's-none.jsonl'));
    fs.mkdirSync(path.dirname(lock), { recursive: true });
    fs.writeFileSync(lock, '');
    const old = Date.now() - 60_000;
    fs.utimesSync(lock, old / 1000, old / 1000);

    const rec = append({ ts: '2026-08-04T00:00:00.000Z', kind: 'request' });
    assert.ok(rec, 'append must succeed after reclaiming the stale lock');
    assert.equal(fs.existsSync(lock), false, 'the lock is released again');
    process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
  });

  test('a FRESH lock is respected — reclamation is not a free-for-all', () => {
    const dir = freshDir();
    process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
    fs.mkdirSync(dir, { recursive: true });
    const lock = lockFor(path.join(dir, 'days', '2026-08-04', 's-none.jsonl'));
    fs.mkdirSync(path.dirname(lock), { recursive: true });
    fs.writeFileSync(lock, '');
    const rec = append({ ts: '2026-08-04T00:00:00.000Z', kind: 'request' });
    assert.ok(rec, 'a busy lock writes to an overflow file instead of losing the row');
    assert.ok(fs.existsSync(lock), 'the lock file is untouched');
    assert.equal(rowFilesIn(dir).length, 1);
    assert.match(path.basename(rowFilesIn(dir)[0]), /^s-none\.\d+-[0-9a-f]{8}\.jsonl$/);
    process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
  });

  test('an OLD lock owned by a LIVE pid is not broken', () => {
    const dir = freshDir();
    process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
    fs.mkdirSync(dir, { recursive: true });
    const lock = lockFor(path.join(dir, 'days', '2026-08-04', 's-none.jsonl'));
    fs.mkdirSync(path.dirname(lock), { recursive: true });
    fs.writeFileSync(lock, `${process.pid} ${Date.now() - 600_000}`);
    assert.ok(append({ ts: '2026-08-04T00:00:00.000Z', kind: 'request' }), 'a live owner keeps the lock; the row goes to an overflow file');
    assert.ok(fs.existsSync(lock), 'the lock survives');
    assert.match(path.basename(rowFilesIn(dir)[0]), /^s-none\.\d+-[0-9a-f]{8}\.jsonl$/);
    process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
  });

  test('an OLD lock owned by a DEAD pid is reclaimed', () => {
    const dir = freshDir();
    process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
    fs.mkdirSync(dir, { recursive: true });
    const lock = lockFor(path.join(dir, 'days', '2026-08-04', 's-none.jsonl'));
    fs.mkdirSync(path.dirname(lock), { recursive: true });
    fs.writeFileSync(lock, `4194304 ${Date.now() - 600_000}`);
    assert.ok(append({ ts: '2026-08-04T00:00:00.000Z', kind: 'request' }), 'a dead owner releases the lock');
    assert.equal(path.basename(onlyFile(dir)), 's-none.jsonl', 'the row is in the main file, not an overflow file');
    process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
  });

  test('the lock records its owner so death can be proven, not inferred', () => {
    const dir = freshDir();
    process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
    fs.mkdirSync(dir, { recursive: true });
    let seen = '';
    const lock = lockFor(path.join(dir, 'days', '2026-08-04', 's-none.jsonl'));
    const orig = fs.appendFileSync;
    fs.appendFileSync = (...a) => { seen = fs.readFileSync(lock, 'utf8'); return orig(...a); };
    try {
      append({ ts: '2026-08-04T00:00:00.000Z', kind: 'request' });
    } finally {
      fs.appendFileSync = orig;
    }
    assert.match(seen, new RegExp(`^${process.pid} \\d+$`), 'pid + timestamp are stamped');
    process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
  });

  test('a record larger than the tail window does not fork the chain', () => {
    const dir = freshDir();
    process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
    fs.mkdirSync(dir, { recursive: true });
    append({ ts: 'a', kind: 'request' });
    const big = append({ ts: 'b', kind: 'request', target: 'x'.repeat(40_000) });
    const next = append({ ts: 'c', kind: 'request' });
    assert.equal(next.prev_hash, big.hash, 'chains to the oversized record, not past it');
    process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
  });

  test('release does not delete a lock this writer no longer owns', () => {
    const dir = freshDir();
    process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
    fs.mkdirSync(dir, { recursive: true });
    const lock = lockFor(path.join(dir, 'days', '2026-08-04', 's-none.jsonl'));
    const orig = fs.appendFileSync;
    fs.appendFileSync = (...a) => { fs.writeFileSync(lock, 'other-owner 1'); return orig(...a); };
    try {
      append({ ts: '2026-08-04T00:00:00.000Z', kind: 'request' });
    } finally {
      fs.appendFileSync = orig;
    }
    assert.equal(fs.readFileSync(lock, 'utf8'), 'other-owner 1', "the other writer's lock survives");
    fs.unlinkSync(lock);
    process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
  });

  describe('a damaged ledger cannot publish a rate', () => {
    test('an interior torn row is counted as malformed', () => {
      const dir = freshDir();
      process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
      fs.mkdirSync(dir, { recursive: true });
            append({ ts: 'a', kind: 'request' });
      fs.appendFileSync(onlyFile(dir), '{"torn":\n');
      append({ ts: 'b', kind: 'request' });
      const led = readLedger(onlyFile(dir));
      assert.equal(led.malformed, 1);
      assert.equal(led.intact, false);
      process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
    });

    test('a live writer does NOT make a torn tail intact — it only buys a wait', () => {
      const dir = freshDir();
      process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
      fs.mkdirSync(dir, { recursive: true });
            append({ ts: 'a', kind: 'request' });
      fs.appendFileSync(onlyFile(dir), '{"never-completed":');
      fs.writeFileSync(lockFor(onlyFile(dir)), `${process.pid} ${Date.now()}`);
      const led = readLedger(onlyFile(dir));
      assert.equal(led.torn, 1, 'the wait expired and the fragment still does not parse');
      assert.equal(led.intact, false);
      process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
    });

    test('a fragment healed into an interior line is still counted', () => {
      const dir = freshDir();
      process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
      fs.mkdirSync(dir, { recursive: true });
            append({ ts: 'a', kind: 'request' });
      fs.appendFileSync(onlyFile(dir), '{"torn":');
      append({ ts: 'b', kind: 'request' });
      const led = readLedger(onlyFile(dir));
      assert.equal(led.torn, 0);
      assert.equal(led.malformed, 1, 'healing is not recovery — the event stays lost and counted');
      assert.equal(led.intact, false);
      process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
    });

    test('an ABANDONED torn FINAL row is damage and suppresses the rate', () => {
      const dir = freshDir();
      process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
      fs.mkdirSync(dir, { recursive: true });
            append({ ts: '2026-07-28T00:00:00.000Z', kind: 'notification', notification_type: 'permission_prompt' });
      fs.appendFileSync(onlyFile(dir), '{"abandoned":');
      const led = readLedger(onlyFile(dir));
      assert.equal(led.torn, 1, 'nothing will ever heal this fragment');
      assert.equal(led.intact, false);
      const s = summarize(led.records, null, '2026-08-04T00:00:00.000Z', led);
      assert.equal(s.interrupts, 1, 'the raw count is still shown');
      assert.equal(s.interrupts_per_week, null, 'but a ledger missing an event publishes no rate');
      process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
    });

    test('a torn FINAL row under a STALE lock is still damage', () => {
      const dir = freshDir();
      process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
      fs.mkdirSync(dir, { recursive: true });
            append({ ts: 'a', kind: 'request' });
      fs.appendFileSync(onlyFile(dir), '{"abandoned":');
      fs.writeFileSync(lockFor(onlyFile(dir)), `${process.pid} ${Date.now() - 600000}`);
      const led = readLedger(onlyFile(dir));
      assert.equal(led.torn, 1, 'a stale stamp means the holder is long gone');
      assert.equal(led.intact, false);
      process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
    });

    test('a tampered row breaks the chain and suppresses the rate', () => {
      const rows = [
        { ts: '2026-07-28T00:00:00.000Z', kind: 'notification', notification_type: 'permission_prompt' },
      ];
      const damaged = { intact: false, malformed: 2, brokenLinks: 1 };
      const s = summarize(rows, null, '2026-08-04T00:00:00.000Z', damaged);
      assert.equal(s.interrupts, 1, 'the raw count is still shown');
      assert.equal(s.interrupts_per_week, null, 'but no rate is published');
      assert.equal(s.integrity.intact, false);
    });

    test('the report says the ledger is damaged rather than implying a floor is a measurement', () => {
      const dir = freshDir();
      fs.mkdirSync(dir, { recursive: true });
            process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
      append({ ts: 'a', kind: 'request' });
      fs.appendFileSync(onlyFile(dir), '{"torn":\n');
      append({ ts: 'b', kind: 'request' });
      process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
      const r = runHook(['report'], '', dir);
      assert.equal(r.status, 0);
      assert.match(r.stdout, /LEDGER DAMAGED/);
      assert.match(r.stdout, /INTEGRITY/);
    });
  });

  test('an append after a torn final line does not glue onto it', () => {
    const dir = freshDir();
    process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
    fs.mkdirSync(dir, { recursive: true });
        const a = append({ ts: 'a', kind: 'request' });
    fs.appendFileSync(onlyFile(dir), '{"in-flight":');
    const b = append({ ts: 'b', kind: 'request' });
    const led = readLedger(onlyFile(dir));
    assert.equal(led.records.length, 2, 'both real records survive');
    assert.equal(led.records[1].hash, b.hash);
    assert.equal(b.prev_hash, a.hash);
    assert.equal(led.malformed, 1, 'the torn line is now interior damage and is COUNTED');
    process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
  });

  test('a torn trailing line does not break the next append', () => {
    const dir = freshDir();
    process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
    fs.mkdirSync(dir, { recursive: true });
    const a = append({ ts: 't', kind: 'request' });
    fs.appendFileSync(onlyFile(dir), '{"partial":\n');
    const b = append({ ts: 'u', kind: 'request' });
    assert.equal(b.prev_hash, a.hash, 'chains to the last PARSEABLE record');
    process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
  });
});

describe('classification', () => {
  test('bash class is verb x subverb, not the whole command', () => {
    const c = classify('Bash', { command: 'git push --force origin main' });
    assert.equal(c.class, 'bash:git push');
    assert.equal(c.target, 'git push');
  });

  test('identical commands share a target_hash, different ones do not', () => {
    const a = classify('Bash', { command: 'ls -la' });
    const b = classify('Bash', { command: 'ls -la' });
    const c = classify('Bash', { command: 'ls -l' });
    assert.equal(a.target_hash, b.target_hash);
    assert.notEqual(a.target_hash, c.target_hash);
  });

  test('a secret-bearing argument never reaches the target field', () => {
    const c = classify('Bash', { command: 'curl https://api.example.com/v1?token=SECRET123' });
    assert.equal(c.class, 'bash:curl');
    assert.equal(c.target, 'curl');
    assert.ok(!JSON.stringify(c).includes('SECRET123'));
  });

  test('known command families still keep their subcommand', () => {
    assert.equal(classify('Bash', { command: 'git push origin x' }).class, 'bash:git push');
    assert.equal(classify('Bash', { command: 'npm run build' }).class, 'bash:npm run');
  });

  test('runner commands never record their second token', () => {
    for (const [cmd, secret] of [
      ['npx https://alice:TOKEN123@github.com/acme/private-tool', 'TOKEN123'],
      ['node /home/alice/clients/acme/deploy.mjs', 'acme'], // leak-allow: home-path test fixture
      ['bun /srv/secret-client/run.ts', 'secret-client'],
      ['dotnet /opt/AcmeCorp/Private.dll', 'AcmeCorp'],
    ]) {
      const c = classify('Bash', { command: cmd });
      assert.ok(!JSON.stringify(c).includes(secret), `${cmd} leaked into the ledger`);
    }
    assert.equal(classify('Bash', { command: 'npx some-pkg' }).class, 'bash:npx');
  });

  test('a quoted assignment value never becomes the verb', () => {
    for (const cmd of [
      "TOKEN='x SECRET123' git status",
      'TOKEN="x SECRET123" git status',
      "AWS_SECRET='a b' npm run build",
    ]) {
      const c = classify('Bash', { command: cmd });
      assert.equal(c.class, 'bash:unknown', `${cmd} classified as ${c.class}`);
      assert.ok(!JSON.stringify(c).includes('SECRET123'), `${cmd} leaked into the ledger`);
      assert.ok(!JSON.stringify(c).includes('a b'), `${cmd} leaked into the ledger`);
    }
    assert.equal(classify('Bash', { command: 'LANG=C git log' }).class, 'bash:git log');
  });

  test('an unknown subcommand of a known family is dropped', () => {
    const c = classify('Bash', { command: 'git https://user:PASS@host/repo.git' });
    assert.equal(c.class, 'bash:git');
    assert.ok(!JSON.stringify(c).includes('PASS'));
  });

  test('leading assignments and absolute paths normalise to the binary', () => {
    assert.equal(classify('Bash', { command: 'TOKEN=abc123 git status' }).class, 'bash:git status');
    assert.equal(classify('Bash', { command: '/usr/local/bin/git status' }).class, 'bash:git status');
    assert.ok(!JSON.stringify(classify('Bash', { command: 'TOKEN=abc123 git status' })).includes('abc123'));
  });

  test('file tools classify by extension, not by full path', () => {
    const c = classify('Write', { file_path: '/repo/scripts/hooks/thing.sh' });
    assert.equal(c.class, 'write:.sh');
    assert.equal(c.target, '.sh');
  });

  test('a file target never names the parent directory', () => {
    const c = classify('Edit', { file_path: '/work/clients/AcmeCorp/deploy.ts' });
    assert.ok(!JSON.stringify(c).includes('AcmeCorp'));
    assert.ok(!JSON.stringify(c).includes('clients'));
  });

  test('read-shaped tools are not recorded at all', () => {
    assert.ok(!RECORDED_TOOLS.includes('Read'));
    assert.ok(!RECORDED_TOOLS.includes('Grep'));
    const dir = freshDir();
    runHook(['pre'], JSON.stringify({
      session_id: 's', tool_name: 'Read', tool_input: { file_path: '/x.txt' },
    }), dir);
    assert.equal(rowsIn(dir).length, 0);
  });
});

describe('shadow verdict', () => {
  const bash = (command) => shadowVerdict('Bash', { command });

  test('provably read-only pipelines → allow', () => {
    assert.equal(bash('ls -la'), 'allow');
    assert.equal(bash('git status'), 'allow');
    assert.equal(bash('cat a.txt | grep foo | wc -l'), 'allow');
    assert.equal(bash('LANG=C git log --oneline -5'), 'allow');
  });

  test('hard-blocked shapes → deny', () => {
    assert.equal(bash('git push --force origin main'), 'deny');
    assert.equal(bash('git commit --amend -m x'), 'deny');
    assert.equal(shadowVerdict('Write', { file_path: '/repo/.git/config' }), 'deny');
  });

  test('force-with-lease is NOT the denied shape', () => {
    assert.notEqual(bash('git push --force-with-lease origin feat/x'), 'deny');
  });

  test('--force-with-lease alongside a bare --force is still a force push', () => {
    assert.equal(bash('git push --force-with-lease --force origin main'), 'deny');
    assert.equal(bash('git push --force --force-with-lease origin main'), 'deny');
  });

  test('a global flag with its own argument does not hide the subcommand', () => {
    assert.equal(bash('git -C repo push --force origin main'), 'deny');
    assert.equal(bash('git --git-dir /r/.git push --force origin main'), 'deny');
    assert.equal(bash('git -C repo status'), 'allow');
  });

  test('contested shapes → abstain, never a guess', () => {
    assert.equal(bash('node build.mjs'), 'abstain');
    assert.equal(bash('echo hi > out.txt'), 'abstain');
    assert.equal(bash('cat $(which node)'), 'abstain');
    assert.equal(bash('git commit -m wip'), 'abstain');
    assert.equal(shadowVerdict('Edit', { file_path: '/repo/src/a.ts' }), 'abstain');
    assert.equal(bash(''), 'abstain');
  });

  test('a safe head with an unsafe tail is contested', () => {
    assert.equal(bash('ls && rm -rf /tmp/x'), 'abstain');
  });

  test('a bare & separator is not swallowed into the preceding segment', () => {
    assert.equal(bash('ls & rm file'), 'abstain');
    assert.equal(bash('cat a & node b.js'), 'abstain');
  });

  test('an & that belongs to a redirect stays attached', () => {
    assert.equal(bash('grep x f 2>&1'), 'allow');
    assert.equal(bash('ls >/dev/null 2>&1'), 'allow');
  });

  test('the /dev/null exclusion is the whole target, spaced or not', () => {
    assert.equal(bash('ls > /dev/null'), 'allow');
    assert.equal(bash('ls >/dev/null'), 'allow');
    assert.equal(bash('ls >/dev/null.bak'), 'abstain');
    assert.equal(bash('ls > /dev/nullish'), 'abstain');
    assert.equal(bash('ls >/dev/null; pwd'), 'allow');
    assert.equal(bash('ls >/dev/null | cat'), 'allow');
  });

  test('the .git worktree pointer file is a denial, not an abstain', () => {
    assert.equal(shadowVerdict('Edit', { file_path: '/repo/.git' }), 'deny');
    assert.equal(shadowVerdict('Write', { file_path: 'C:\\repo\\.git' }), 'deny');
    assert.equal(shadowVerdict('Edit', { file_path: '/repo/.gitignore' }), 'abstain');
  });

  test('a quoted redirect is literal text, not a redirect', () => {
    assert.notEqual(bash('echo "> .git/config"'), 'deny');
    assert.notEqual(bash("grep -r '> .git/hooks' docs"), 'deny');
    assert.equal(bash('echo x > .git/config'), 'deny');
  });

  test('quoted text that merely MENTIONS a denied command is not a denial', () => {
    assert.notEqual(bash('echo "git push --force"'), 'deny');
    assert.notEqual(bash('grep -r "git commit --amend" docs'), 'deny');
  });

  test('a control operator inside quotes does not split the command', () => {
    assert.notEqual(bash('echo "x && git push --force origin main"'), 'deny');
    assert.notEqual(bash('grep -r "a | git push --force b" docs'), 'deny');
    assert.equal(bash("echo 'x; git commit --amend'"), 'allow');
    assert.equal(bash('echo x && git push --force origin main'), 'deny');
  });

  test('an escaped quote cannot hide a redirect', () => {
    assert.equal(bash("echo \\'> out"), 'abstain');
    assert.equal(bash('echo \\"> out'), 'abstain');
    assert.equal(bash("echo 'a\\' > /dev/null"), 'allow');
    assert.notEqual(bash('echo "a\\"b > f"'), 'abstain');
  });

  test('a redirect into git metadata denies wherever the file lives', () => {
    assert.equal(bash('echo x > /repo/.git/config'), 'deny');
    assert.equal(bash('echo x > ../.git/config'), 'deny');
    assert.equal(bash('echo x > .git/config'), 'deny');
    assert.equal(bash('echo x > /repo/.git'), 'deny');
    assert.equal(bash('echo x > /repo/.gitignore'), 'abstain');
  });

  test('the deny still fires on the real thing in any segment', () => {
    assert.equal(bash('git push --force origin main'), 'deny');
    assert.equal(bash('cd /repo && git push --force origin main'), 'deny');
    assert.equal(bash('/usr/bin/git push --force origin main'), 'deny');
  });

  test('a + refspec is a force push even with no --force flag', () => {
    assert.equal(bash('git push origin +main'), 'deny');
    assert.equal(bash('git push origin +refs/heads/main'), 'deny');
    assert.notEqual(bash('git push origin main'), 'deny');
  });

  describe('allow does not drift from auto-approve-safe-bash', () => {
    test('an execution-hijacking env assignment is never allowed', () => {
      assert.equal(bash('LD_PRELOAD=/tmp/evil.so ls'), 'abstain');
      assert.equal(bash('GIT_EXTERNAL_DIFF=/tmp/evil git diff'), 'abstain');
      assert.equal(bash('BASH_ENV=/tmp/evil grep x f'), 'abstain');
      assert.equal(bash('NODE_OPTIONS=--require=/tmp/e git status'), 'abstain');
    });

    test('locale and timezone assignments stay allowed', () => {
      assert.equal(bash('LANG=C git log'), 'allow');
      assert.equal(bash('LC_ALL=C sort f'), 'allow');
      assert.equal(bash('TZ=UTC date'), 'allow');
    });

    test('a write-capable flag on a read-only binary is not a read', () => {
      assert.equal(bash('sort input.txt -o output.txt'), 'abstain');
      assert.equal(bash('find . -name x -delete'), 'abstain');
      assert.equal(bash('find . -exec rm {} ;'), 'abstain');
      assert.equal(bash('xxd -r dump.hex out.bin'), 'abstain');
      assert.equal(bash('file -C -m custom.mgc'), 'abstain');
      assert.equal(bash('sort input.txt'), 'allow');
      assert.equal(bash('find . -name x'), 'allow');
    });
  });
});

describe('outcome + report', () => {
  test('pre and post agree on a ref so they can be joined', () => {
    const payload = { session_id: 's1', tool_name: 'Bash', tool_input: { command: 'ls' } };
    const cls = classify('Bash', payload.tool_input);
    assert.equal(refFor(payload, cls), refFor(payload, cls));
    const dir = freshDir();
    runHook(['pre'], JSON.stringify(payload), dir);
    runHook(['post'], JSON.stringify(payload), dir);
    const rows = rowsIn(dir);
    assert.equal(rows.length, 2);
    assert.equal(rows[0].ref, rows[1].ref);
    assert.equal(rows[1].actual_verdict, 'executed');
    assert.equal(rows[1].prev_hash, rows[0].hash, 'the outcome extends the chain');
  });

  test('tool_use_id keeps repeated identical calls distinct', () => {
    const base = { session_id: 's1', tool_name: 'Bash', tool_input: { command: 'ls' } };
    const cls = classify('Bash', base.tool_input);
    const a = refFor({ ...base, tool_use_id: 'toolu_a' }, cls);
    const b = refFor({ ...base, tool_use_id: 'toolu_b' }, cls);
    assert.notEqual(a, b, 'distinct calls must not share a ref');
    assert.equal(a, 'toolu_a');
  });

  test('the derived fallback is marked so the ambiguity stays visible', () => {
    const base = { session_id: 's1', tool_name: 'Bash', tool_input: { command: 'ls' } };
    const r = refFor(base, classify('Bash', base.tool_input));
    assert.match(r, /^d:/, 'a derived ref is distinguishable from a real tool_use_id');
  });

  test('one outcome cannot mark TWO same-ref requests executed', () => {
    const rows = [
      { ts: '2026-07-28T00:00:00.000Z', kind: 'request', ref: 'd:same', class: 'bash:ls', shadow_verdict: 'allow' },
      { ts: '2026-07-28T00:00:01.000Z', kind: 'request', ref: 'd:same', class: 'bash:ls', shadow_verdict: 'allow' },
      { ts: '2026-07-28T00:00:02.000Z', kind: 'outcome', ref: 'd:same', actual_verdict: 'executed' },
    ];
    const s = summarize(rows, null, '2026-08-04T00:00:00.000Z');
    assert.equal(s.requests, 2);
    assert.equal(s.executed, 1, 'one outcome means one executed');
    assert.equal(s.unresolved, 1, 'the other stays visible');
  });

  test('two outcomes for two same-ref requests resolve both', () => {
    const rows = [
      { ts: '2026-07-28T00:00:00.000Z', kind: 'request', ref: 'd:same', class: 'bash:ls', shadow_verdict: 'allow' },
      { ts: '2026-07-28T00:00:01.000Z', kind: 'request', ref: 'd:same', class: 'bash:ls', shadow_verdict: 'allow' },
      { ts: '2026-07-28T00:00:02.000Z', kind: 'outcome', ref: 'd:same', actual_verdict: 'executed' },
      { ts: '2026-07-28T00:00:03.000Z', kind: 'outcome', ref: 'd:same', actual_verdict: 'executed' },
    ];
    const s = summarize(rows, null, '2026-08-04T00:00:00.000Z');
    assert.equal(s.executed, 2);
    assert.equal(s.unresolved, 0);
  });

  test('one outcome does NOT mark a second identical request executed', () => {
    const dir = freshDir();
    const mk = (id) => JSON.stringify({
      session_id: 's1', tool_use_id: id, tool_name: 'Bash', tool_input: { command: 'ls' },
    });
    runHook(['pre'], mk('toolu_1'), dir);
    runHook(['pre'], mk('toolu_2'), dir);
    runHook(['post'], mk('toolu_1'), dir);
    const s = summarize(rowsIn(dir));
    assert.equal(s.requests, 2);
    assert.equal(s.executed, 1);
    assert.equal(s.unresolved, 1, 'the un-executed twin must remain visible');
  });

  const WEEK_ROWS = [
    { ts: '2026-07-28T00:00:00.000Z', kind: 'request', ref: 'a', class: 'bash:ls', shadow_verdict: 'allow' },
    { ts: '2026-07-28T00:00:01.000Z', kind: 'outcome', ref: 'a', actual_verdict: 'executed' },
    { ts: '2026-07-29T00:00:00.000Z', kind: 'request', ref: 'b', class: 'bash:node x', shadow_verdict: 'abstain' },
    { ts: '2026-07-29T00:00:02.000Z', kind: 'notification', notification_type: 'permission_prompt' },
    { ts: '2026-08-04T00:00:00.000Z', kind: 'request', ref: 'c', class: 'bash:ls', shadow_verdict: 'allow' },
    beat('2026-07-29T00:00:00.000Z'),
    beat('2026-07-31T00:00:00.000Z'),
    beat('2026-08-02T00:00:00.000Z'),
  ];

  test('the report counts interrupts per week and refuses to guess the rest', () => {
    const s = summarize(WEEK_ROWS, null, '2026-08-04T00:00:00.000Z');
    assert.equal(s.requests, 3);
    assert.equal(s.interrupts, 1);
    assert.equal(s.executed, 1);
    assert.equal(s.unresolved, 2);
    assert.equal(s.span_days, 7);
    assert.equal(s.interrupts_per_week, 1);
    assert.deepEqual(s.shadow_verdicts, { allow: 2, deny: 0, abstain: 1 });
    assert.deepEqual(s.top_classes[0], ['bash:ls', 2]);
  });

  test('a sub-day window reports the raw count but REFUSES a weekly rate', () => {
    const s = summarize([
      { ts: '2026-08-04T08:00:00.000Z', kind: 'request', ref: 'a', class: 'bash:ls', shadow_verdict: 'allow' },
      { ts: '2026-08-04T08:20:00.000Z', kind: 'notification', notification_type: 'permission_prompt' },
    ], null, '2026-08-04T08:20:00.000Z');
    assert.equal(s.interrupts, 1);
    assert.equal(s.interrupts_per_week, null);
  });

  test('the window runs to NOW, not to the last event', () => {
    const s = summarize(WEEK_ROWS, null, '2026-08-07T00:00:00.000Z');
    assert.equal(s.span_days, 10);
    assert.equal(s.interrupts_per_week, 0.7);
  });

  test('a quiet window with clustered events does not report an inflated rate', () => {
    const s = summarize([
      { ts: '2026-07-28T00:00:00.000Z', kind: 'notification', notification_type: 'permission_prompt' },
      { ts: '2026-07-28T00:01:00.000Z', kind: 'notification', notification_type: 'permission_prompt' },
      beat('2026-07-31T00:00:00.000Z'),
      beat('2026-08-02T00:00:00.000Z'),
    ], null, '2026-08-04T00:00:00.000Z');
    assert.equal(s.span_days, 7);
    assert.equal(s.interrupts_per_week, 2);
  });

  test('--days N cannot claim more observation than the ledger holds', () => {
    const s = summarize(
      [{ ts: '2026-08-02T00:00:00.000Z', kind: 'notification', notification_type: 'permission_prompt' }],
      '2026-07-28T00:00:00.000Z',
      '2026-08-04T00:00:00.000Z',
    );
    assert.equal(s.span_days, 2);
  });

  describe('only permission notifications count as interrupts', () => {
    test('classification', () => {
      assert.ok(isApprovalInterrupt('permission_prompt'));
      assert.ok(isApprovalInterrupt('tool_permission'));
      assert.ok(!isApprovalInterrupt('idle_prompt'));
      assert.ok(!isApprovalInterrupt('auth_success'));
      assert.ok(!isApprovalInterrupt('elicitation'));
      assert.ok(!isApprovalInterrupt(null));
    });

    test('the gate number counts only the permission ones', () => {
      const s = summarize([
        { ts: '2026-07-28T00:00:00.000Z', kind: 'notification', notification_type: 'permission_prompt' },
        { ts: '2026-07-30T00:00:00.000Z', kind: 'notification', notification_type: 'idle_prompt' },
        { ts: '2026-08-01T00:00:00.000Z', kind: 'notification', notification_type: 'auth_success' },
        beat('2026-07-29T00:00:00.000Z'),
        beat('2026-07-31T00:00:00.000Z'),
        beat('2026-08-02T00:00:00.000Z'),
      ], null, '2026-08-04T00:00:00.000Z');
      assert.equal(s.notifications, 3);
      assert.equal(s.interrupts, 1, 'idle + auth are not approval pressure');
      assert.equal(s.interrupts_per_week, 1);
    });

    test('uncounted types are reported by name, never silently dropped', () => {
      const s = summarize([
        { ts: '2026-07-28T00:00:00.000Z', kind: 'notification', notification_type: 'some_new_type' },
        { ts: '2026-07-29T00:00:00.000Z', kind: 'notification', notification_type: 'some_new_type' },
        { ts: '2026-07-30T00:00:00.000Z', kind: 'notification', notification_type: null },
      ], null, '2026-08-04T00:00:00.000Z');
      assert.equal(s.interrupts, 0);
      assert.deepEqual(s.uncounted_notification_types, { some_new_type: 2, '(none)': 1 });
    });

    test('the notify hook records every type, filtering happens at report time', () => {
      const dir = freshDir();
      runHook(['notify'], JSON.stringify({ session_id: 's', notification_type: 'idle_prompt' }), dir);
      const [row] = rowsIn(dir);
      assert.equal(row.kind, 'notification');
      assert.equal(row.notification_type, 'idle_prompt', 'recorded, so it can be reclassified later');
    });
  });

  test('report runs on an empty ledger without throwing', () => {
    const r = runHook(['report'], '', freshDir());
    assert.equal(r.status, 0);
    assert.match(r.stdout, /APPROVAL INTERRUPTS 0/);
    assert.match(r.stdout, /no weekly rate yet/);
  });

  test('report --json is machine-readable', () => {
    const dir = freshDir();
    runHook(['pre'], PRE_BASH, dir);
    const r = runHook(['report', '--json'], '', dir);
    assert.equal(r.status, 0);
    assert.equal(JSON.parse(r.stdout).requests, 1);
  });
});

describe('dropped writes are visible, not silent', () => {
  test('a busy lock never loses the event: it lands in an overflow file and there is no drop', () => {
    const dir = freshDir();
    process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
    fs.mkdirSync(dir, { recursive: true });
    const day = new Date().toISOString().slice(0, 10);
    const lock = lockFor(path.join(dir, 'days', day, 's-none.jsonl'));
    fs.mkdirSync(path.dirname(lock), { recursive: true });
    fs.writeFileSync(lock, `${process.pid} ${Date.now()}`);

    const result = append({ ts: 'a', kind: 'request' });
    assert.ok(result, 'the row is written, not given up');
    assert.equal(fs.existsSync(path.join(dir, 'days', day, 'drops.jsonl')), false, 'and nothing is dropped');
    assert.deepEqual(readDrops(path.join(dir, 'drops.jsonl')), []);
    process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
  });

  test('a failed append records a drop rather than being swallowed by fail-open', () => {
    const dir = freshDir();
    process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
    fs.mkdirSync(dir, { recursive: true });
    const day = new Date().toISOString().slice(0, 10);
    fs.mkdirSync(path.join(dir, 'days', day, 's-none.jsonl'), { recursive: true });

    const result = append({ ts: 'a', kind: 'request' });
    assert.equal(result, null);

    const drops = readDrops(path.join(dir, 'days', day, 'drops.jsonl'));
    assert.equal(drops.length, 1);
    assert.equal(drops[0].reason, 'append_failed');
    process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
  });

  test('a window with dropped writes publishes NO rate', () => {
    const rows = [
      { ts: '2026-07-28T00:00:00.000Z', kind: 'notification', notification_type: 'permission_prompt' },
      beat('2026-07-30T00:00:00.000Z'),
      beat('2026-08-02T00:00:00.000Z'),
    ];
    const intact = { intact: true, malformed: 0, torn: 0, brokenLinks: 0 };
    const clean = summarize(rows, null, '2026-08-04T00:00:00.000Z', intact, []);
    assert.equal(clean.interrupts_per_week, 1, 'a clean window still reports a rate');

    const dropped = summarize(rows, null, '2026-08-04T00:00:00.000Z', intact, [
      { ts: '2026-07-30T00:00:00.000Z', reason: 'lock_exhausted' },
    ]);
    assert.equal(dropped.interrupts, 1, 'the raw count is still shown');
    assert.equal(dropped.dropped_writes, 1);
    assert.equal(
      dropped.interrupts_per_week, null,
      'the chain validates the rows that LANDED; it cannot attest the ones that never did',
    );
  });

  test('an unparseable drop row still counts as a drop', () => {
    const dir = freshDir();
    fs.mkdirSync(dir, { recursive: true });
    const f = path.join(dir, 'drops.jsonl');
    fs.writeFileSync(f, '{"ts":"2026-08-01T00:00:00.000Z","reason":"lock_exhausted"}\n{"tor\n');
    const drops = readDrops(f);
    assert.equal(drops.length, 2, 'discarding it would restore the exact blindness this removes');
    assert.equal(drops[1].ts, null);
    const s = summarize([], '2026-08-04T00:00:00.000Z', '2026-08-05T00:00:00.000Z', null, drops);
    assert.equal(s.dropped_writes, 2, 'a recorded loss counts regardless of what its ts claims');
  });

  test('a malformed drop timestamp cannot restore a suppressed rate', () => {
    const rows = [
      { ts: '2026-07-28T00:00:00.000Z', kind: 'notification', notification_type: 'permission_prompt' },
    ];
    const intact = { intact: true, malformed: 0, torn: 0, brokenLinks: 0 };
    for (const badTs of [123, null, undefined, {}, 'not-a-date', '']) {
      const s = summarize(rows, '2026-07-01T00:00:00.000Z', '2026-08-04T00:00:00.000Z', intact,
        [{ ts: badTs, reason: 'append_failed' }]);
      assert.equal(s.dropped_writes, 1, `ts=${JSON.stringify(badTs)} must still count`);
      assert.equal(s.interrupts_per_week, null, `ts=${JSON.stringify(badTs)} must suppress the rate`);
    }
  });

  test('a valid-JSON non-object row is damage, not a crash', () => {
    const dir = freshDir();
    fs.mkdirSync(dir, { recursive: true });
    const f = path.join(dir, 'ledger.jsonl');
    fs.writeFileSync(f, 'null\n42\n"x"\n[1,2]\n');
    const led = readLedger(f);
    assert.equal(led.records.length, 0);
    assert.equal(led.malformed, 4, 'each unusable shape is counted');
    assert.equal(led.intact, false);
  });

  test('report still produces output over a corrupted ledger', () => {
    const dir = freshDir();
    fs.mkdirSync(dir, { recursive: true });
    fs.writeFileSync(path.join(dir, 'ledger.jsonl'), 'null\n');
    const r = runHook(['report'], '', dir);
    assert.equal(r.status, 0);
    assert.match(r.stdout, /shadow ledger/, 'corruption must not yield silent empty output');
    assert.match(r.stdout, /INTEGRITY/);
  });

  test('a LARGE report survives the pipe intact', () => {
    const dir = freshDir();
    fs.mkdirSync(dir, { recursive: true });
    for (let i = 0; i < 400; i++) {
      runHook(['pre'], JSON.stringify({
        session_id: 's1', tool_use_id: `t${i}`, tool_name: 'Bash',
        tool_input: { command: `echo case-${i}` },
      }), dir);
    }
    const r = runHook(['report'], '', dir);
    assert.equal(r.status, 0);
    assert.match(r.stdout, /shadow ledger/, 'the head is present');
    assert.match(r.stdout, /gate number is APPROVAL INTERRUPTS per week/, 'the tail survived');
    assert.match(r.stdout, /requests recorded 400/);
  });

  test('report FAILS LOUDLY rather than exiting 0 with nothing', () => {
    const dir = freshDir();
    fs.mkdirSync(dir, { recursive: true });
    fs.mkdirSync(path.join(dir, 'ledger.jsonl'), { recursive: true });
    const r = runHook(['report'], '', dir);
    assert.equal(r.status, 0);
    assert.notEqual(r.stdout.trim(), '', 'silence is the one answer this file must not give');
  });

  test('a drop does not expire on wall-clock, however old it looks', () => {
    const rows = [
      { ts: '2026-08-02T00:00:00.000Z', kind: 'notification', notification_type: 'permission_prompt' },
    ];
    const intact = { intact: true, malformed: 0, torn: 0, brokenLinks: 0 };
    const s = summarize(rows, '2026-08-01T00:00:00.000Z', '2026-08-04T00:00:00.000Z', intact,
      [{ ts: '2026-07-01T00:00:00.000Z', reason: 'append_failed' }]);
    assert.equal(s.dropped_writes, 1);
    assert.equal(s.interrupts_per_week, null, 'a clock cannot be trusted to expire a known loss');
  });

  test('the report does not offer a recovery that launders the loss', () => {
    const dir = freshDir();
    fs.mkdirSync(dir, { recursive: true });
    fs.writeFileSync(path.join(dir, 'drops.jsonl'),
      '{"ts":"2026-08-01T00:00:00.000Z","reason":"append_failed"}\n');
    const r = runHook(['report'], '', dir);
    assert.match(r.stdout, /on 2026-08-01/, 'it names the day');
    assert.match(r.stdout, /complete with --days \d+/, 'it names the clean window');
    assert.doesNotMatch(r.stdout, /delet|rotating|rm /i, 'it never suggests removing a file');
  });

  test('report names the drop channel instead of implying a floor is a measurement', () => {
    const dir = freshDir();
    fs.mkdirSync(dir, { recursive: true });
    fs.writeFileSync(
      path.join(dir, 'drops.jsonl'),
      '{"ts":"2026-08-01T00:00:00.000Z","reason":"append_failed"}\n',
    );
    const r = runHook(['report'], '', dir);
    assert.equal(r.status, 0);
    assert.match(r.stdout, /DROPPED WRITES/);
    assert.match(r.stdout, /no rate published/);
  });

  test('an UNREADABLE health channel counts as a drop, never as clean', () => {
    const dir = freshDir();
    fs.mkdirSync(dir, { recursive: true });
    fs.mkdirSync(path.join(dir, 'drops.jsonl'), { recursive: true });
    const drops = readDrops(path.join(dir, 'drops.jsonl'));
    assert.equal(drops.length, 1);
    assert.equal(drops[0].reason, 'health_channel_unreadable');

    const rows = [
      { ts: '2026-07-28T00:00:00.000Z', kind: 'notification', notification_type: 'permission_prompt' },
    ];
    const intact = { intact: true, malformed: 0, torn: 0, brokenLinks: 0 };
    const s = summarize(rows, null, '2026-08-04T00:00:00.000Z', intact, drops);
    assert.equal(s.interrupts_per_week, null, 'unknown must not present as clean');
    assert.equal(s.health_channel_unreadable, true);
  });

  test('a MISSING health channel is the ordinary healthy case', () => {
    const dir = freshDir();
    fs.mkdirSync(dir, { recursive: true });
    assert.deepEqual(readDrops(path.join(dir, 'drops.jsonl')), []);
  });

  test('an unreadable LEDGER does not read as an empty intact one', () => {
    const dir = freshDir();
    fs.mkdirSync(dir, { recursive: true });
    fs.mkdirSync(path.join(dir, 'ledger.jsonl'), { recursive: true });
    const led = readLedger(path.join(dir, 'ledger.jsonl'));
    assert.equal(led.intact, false, 'cannot-read is unknown, not clean');
    assert.equal(led.unreadable, true);
    assert.equal(led.malformed, 0, 'there are no rows to be malformed');
  });

  test('the report distinguishes an unreadable FILE from unparseable ROWS', () => {
    const dir = freshDir();
    fs.mkdirSync(dir, { recursive: true });
    fs.mkdirSync(path.join(dir, 'ledger.jsonl'), { recursive: true });
    const r = runHook(['report'], '', dir);
    assert.equal(r.status, 0);
    assert.match(r.stdout, /could not be read/);
    assert.doesNotMatch(r.stdout, /unparseable row/);
  });

  test('a ledger that does not exist yet IS intact', () => {
    const dir = freshDir();
    fs.mkdirSync(dir, { recursive: true });
    const led = readLedger(path.join(dir, 'ledger.jsonl'));
    assert.equal(led.intact, true);
    assert.deepEqual(led.records, []);
  });

  test('healthPath is a different file from the ledger', () => {
    const dir = freshDir();
    process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
    assert.notEqual(healthPath(), path.join(dir, 'ledger.jsonl'));
    process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
  });
});

describe('failed and denied calls get a terminal outcome', () => {
  const CALL = JSON.stringify({
    session_id: 's1',
    tool_use_id: 'toolu_x',
    tool_name: 'Bash',
    tool_input: { command: 'ls' },
  });

  test('PostToolUseFailure records executed_failed, not a silent unresolved', () => {
    const dir = freshDir();
    runHook(['pre'], CALL, dir);
    runHook(['postfail'], CALL, dir);
    const rows = rowsIn(dir);
    assert.equal(rows.length, 2);
    assert.equal(rows[1].actual_verdict, 'executed_failed');
    assert.equal(rows[1].prev_hash, rows[0].hash, 'the outcome extends the chain');

    const s = summarize(rows);
    assert.equal(s.executed_failed, 1);
    assert.equal(s.unresolved, 0, 'a call that ran and failed is RESOLVED');
    assert.equal(s.executed, 0, 'and it is not counted as a success');
  });

  test('PermissionDenied records an AUTO-CLASSIFIER-scoped denial', () => {
    const dir = freshDir();
    runHook(['pre'], CALL, dir);
    runHook(['denied'], CALL, dir);
    const rows = rowsIn(dir);
    assert.equal(rows[1].actual_verdict, 'denied_auto_classifier');
    const s = summarize(rows);
    assert.equal(s.denied_auto_classifier, 1);
    assert.equal(s.unresolved, 0);
  });

  test('the report does not claim denial coverage it does not have', () => {
    const dir = freshDir();
    runHook(['pre'], CALL, dir);
    runHook(['denied'], CALL, dir);
    const r = runHook(['report'], '', dir);
    assert.match(r.stdout, /AUTO-MODE CLASSIFIER denials ONLY/);
    assert.match(r.stdout, /manual denials, deny rules and PreToolUse blocks do NOT appear here/);
  });

  test('failures and denials no longer collapse into one bucket', () => {
    const rows = [
      { ts: '2026-07-28T00:00:00.000Z', kind: 'request', ref: 'a', class: 'bash:ls', shadow_verdict: 'allow' },
      { ts: '2026-07-28T00:00:01.000Z', kind: 'request', ref: 'b', class: 'bash:ls', shadow_verdict: 'allow' },
      { ts: '2026-07-28T00:00:02.000Z', kind: 'request', ref: 'c', class: 'bash:ls', shadow_verdict: 'allow' },
      { ts: '2026-07-28T00:00:03.000Z', kind: 'outcome', ref: 'a', actual_verdict: 'executed' },
      { ts: '2026-07-28T00:00:04.000Z', kind: 'outcome', ref: 'b', actual_verdict: 'executed_failed' },
      { ts: '2026-07-28T00:00:05.000Z', kind: 'outcome', ref: 'c', actual_verdict: 'denied_auto_classifier' },
    ];
    const s = summarize(rows, null, '2026-08-04T00:00:00.000Z');
    assert.deepEqual(
      { e: s.executed, f: s.executed_failed, d: s.denied_auto_classifier, u: s.unresolved },
      { e: 1, f: 1, d: 1, u: 0 },
    );
  });

  test('an UNRECOGNISED verdict surfaces as other, never as executed', () => {
    const rows = [
      { ts: '2026-07-28T00:00:00.000Z', kind: 'request', ref: 'a', class: 'bash:ls', shadow_verdict: 'allow' },
      { ts: '2026-07-28T00:00:01.000Z', kind: 'outcome', ref: 'a', actual_verdict: 'teleported' },
    ];
    const s = summarize(rows, null, '2026-08-04T00:00:00.000Z');
    assert.equal(s.executed, 0);
    assert.equal(s.outcome_other, 1);
    assert.equal(s.unresolved, 0, 'it IS resolved — just not by a verdict we know');
  });

  test('the outcome verdict is consumed per request, not shared across a ref', () => {
    const rows = [
      { ts: '2026-07-28T00:00:00.000Z', kind: 'request', ref: 'd:same', class: 'bash:ls', shadow_verdict: 'allow' },
      { ts: '2026-07-28T00:00:01.000Z', kind: 'request', ref: 'd:same', class: 'bash:ls', shadow_verdict: 'allow' },
      { ts: '2026-07-28T00:00:02.000Z', kind: 'outcome', ref: 'd:same', actual_verdict: 'denied_auto_classifier' },
    ];
    const s = summarize(rows, null, '2026-08-04T00:00:00.000Z');
    assert.equal(s.denied_auto_classifier, 1);
    assert.equal(s.unresolved, 1);
  });

  test('an orphan outcome cannot resolve a LATER request', () => {
    const rows = [
      { ts: '2026-07-30T00:00:00.000Z', kind: 'outcome', ref: 'd:same', actual_verdict: 'executed' },
      { ts: '2026-07-31T00:00:00.000Z', kind: 'request', ref: 'd:same', class: 'bash:ls', shadow_verdict: 'allow' },
    ];
    const s = summarize(rows, '2026-07-29T00:00:00.000Z', '2026-08-05T00:00:00.000Z');
    assert.equal(s.requests, 1);
    assert.equal(s.executed, 0, 'an outcome that PRECEDES a request is not its outcome');
    assert.equal(s.unresolved, 1, 'the un-executed request must stay visible');
  });

  test('an EQUAL timestamp does not let an orphan outcome be consumed', () => {
    const rows = [
      { ts: '2026-07-31T00:00:00.000Z', kind: 'outcome', ref: 'd:same', actual_verdict: 'executed' },
      { ts: '2026-07-31T00:00:00.000Z', kind: 'request', ref: 'd:same', class: 'bash:ls', shadow_verdict: 'allow' },
    ];
    const s = summarize(rows, null, '2026-08-05T00:00:00.000Z');
    assert.equal(s.executed, 0, 'the outcome sits EARLIER in the ledger; it cannot be this request\'s');
    assert.equal(s.unresolved, 1);
  });

  test('a BACKWARD clock adjustment does not lose a real outcome', () => {
    const rows = [
      { ts: '2026-07-31T00:00:00.002Z', kind: 'request', ref: 'd:same', class: 'bash:ls', shadow_verdict: 'allow' },
      { ts: '2026-07-31T00:00:00.001Z', kind: 'outcome', ref: 'd:same', actual_verdict: 'executed' },
    ];
    const s = summarize(rows, null, '2026-08-05T00:00:00.000Z');
    assert.equal(s.executed, 1, 'row position says it followed, and row position is the truth');
    assert.equal(s.unresolved, 0);
  });

  test('an outcome belonging to a PRE-CUTOFF request cannot be stolen', () => {
    const rows = [
      { ts: '2026-07-20T00:00:00.000Z', kind: 'request', ref: 'd:same', class: 'bash:ls', shadow_verdict: 'allow' },
      { ts: '2026-08-01T00:00:00.000Z', kind: 'request', ref: 'd:same', class: 'bash:ls', shadow_verdict: 'allow' },
      { ts: '2026-08-02T00:00:00.000Z', kind: 'outcome', ref: 'd:same', actual_verdict: 'executed' },
    ];
    const s = summarize(rows, '2026-07-30T00:00:00.000Z', '2026-08-05T00:00:00.000Z');
    assert.equal(s.requests, 1, 'only the post-cutoff request is counted');
    assert.equal(s.executed, 0, 'its predecessor claimed that outcome');
    assert.equal(s.unresolved, 1);
  });

  test('an outcome outside the window still resolves an in-window request', () => {
    const rows = [
      { ts: '2026-07-31T00:00:00.000Z', kind: 'request', ref: 'r1', class: 'bash:ls', shadow_verdict: 'allow' },
      { ts: '2026-08-01T00:00:00.000Z', kind: 'outcome', ref: 'r1', actual_verdict: 'executed' },
    ];
    const s = summarize(rows, '2026-07-30T00:00:00.000Z', '2026-08-05T00:00:00.000Z');
    assert.equal(s.executed, 1);
    assert.equal(s.unresolved, 0);
  });

  test('an outcome that follows its request still resolves it', () => {
    const rows = [
      { ts: '2026-07-31T00:00:00.000Z', kind: 'request', ref: 'd:same', class: 'bash:ls', shadow_verdict: 'allow' },
      { ts: '2026-07-31T00:00:01.000Z', kind: 'outcome', ref: 'd:same', actual_verdict: 'executed' },
      { ts: '2026-07-31T00:00:02.000Z', kind: 'request', ref: 'd:same', class: 'bash:ls', shadow_verdict: 'allow' },
      { ts: '2026-07-31T00:00:03.000Z', kind: 'outcome', ref: 'd:same', actual_verdict: 'denied_auto_classifier' },
    ];
    const s = summarize(rows, null, '2026-08-05T00:00:00.000Z');
    assert.equal(s.executed, 1);
    assert.equal(s.denied_auto_classifier, 1);
    assert.equal(s.unresolved, 0);
  });

  test('the failure and denial hooks still never emit a permission decision', () => {
    const dir = freshDir();
    for (const verb of ['postfail', 'denied', 'permreq']) {
      const r = runHook([verb], CALL, dir);
      assert.equal(r.status, 0, `${verb} exits 0`);
      assert.equal(r.stdout.trim(), '', `${verb} writes nothing to stdout`);
    }
  });
});

describe('PermissionRequest is an EVENT count, not an interrupt count', () => {
  test('it is recorded and counted separately from the Notification proxy', () => {
    const dir = freshDir();
    runHook(['permreq'], JSON.stringify({ session_id: 's1', tool_name: 'Bash' }), dir);
    runHook(['notify'], JSON.stringify({ session_id: 's1', notification_type: 'permission_prompt' }), dir);
    const s = summarize(rowsIn(dir));
    assert.equal(s.permission_request_events, 1, 'the event count');
    assert.equal(s.interrupts, 1, 'the Notification-derived count, kept independent');
  });

  test('the report does not claim these are human interruptions', () => {
    const dir = freshDir();
    runHook(['permreq'], JSON.stringify({ session_id: 's1', tool_name: 'Bash' }), dir);
    const r = runHook(['report'], '', dir);
    assert.match(r.stdout, /permission-request events/);
    assert.match(r.stdout, /NOT proof anyone was interrupted/);
  });

  test('permission_mode is persisted but not interpreted', () => {
    const dir = freshDir();
    runHook(['permreq'], JSON.stringify({
      session_id: 's1', tool_name: 'Bash', permission_mode: 'auto',
    }), dir);
    const rows = rowsIn(dir);
    assert.equal(rows[0].permission_mode, 'auto');
  });

  test('it does NOT silently become the gate number', () => {
    const rows = [
      { ts: '2026-07-28T00:00:00.000Z', kind: 'permission_request', tool: 'Bash' },
      { ts: '2026-07-29T00:00:00.000Z', kind: 'permission_request', tool: 'Bash' },
      beat('2026-07-30T00:00:00.000Z'),
      beat('2026-08-02T00:00:00.000Z'),
    ];
    const s = summarize(rows, null, '2026-08-04T00:00:00.000Z');
    assert.equal(s.permission_request_events, 2);
    assert.equal(s.interrupts, 0, 'interrupts still counts Notification rows only');
    assert.equal(s.interrupts_per_week, 0);
  });

  test('an interrupt on a non-recorded tool is still an interrupt', () => {
    const dir = freshDir();
    runHook(['permreq'], JSON.stringify({ session_id: 's1', tool_name: 'WebFetch' }), dir);
    const rows = rowsIn(dir);
    assert.equal(rows.length, 1);
    assert.equal(rows[0].kind, 'permission_request');
    assert.equal(rows[0].tool, 'WebFetch');
  });
});

describe('collector liveness and inventory gate the rate', () => {
  test('one heartbeat at the end of the window does not certify the week before it', () => {
    const rows = [
      { ts: '2026-07-28T00:00:00.000Z', kind: 'notification', notification_type: 'permission_prompt' },
      beat('2026-08-03T23:59:00.000Z'),
    ];
    const intact = { intact: true, malformed: 0, torn: 0, brokenLinks: 0 };
    const s = summarize(rows, null, '2026-08-04T00:00:00.000Z', intact, []);
    assert.equal(s.span_days, 7);
    assert.equal(s.collection.heartbeats, 1, 'the collector DID beat once — that is exactly what makes this dangerous');
    assert.equal(s.collection.proven, false, 'a heartbeat at the very end cannot vouch for the week behind it');
    assert.equal(s.interrupts_per_week, null, 'the raw interrupt row is real, but no rate is published over it');
  });

  test('zero heartbeats in a long, otherwise-clean window is the headline defect: no rate, UNPROVEN', () => {
    const rows = [
      { ts: '2026-07-28T00:00:00.000Z', kind: 'notification', notification_type: 'permission_prompt' },
    ];
    const intact = { intact: true, malformed: 0, torn: 0, brokenLinks: 0 };
    const s = summarize(rows, null, '2026-08-04T00:00:00.000Z', intact, []);
    assert.equal(s.interrupts, 1, 'the raw count is still shown');
    assert.equal(s.interrupts_per_week, null, 'but no rate is published without a proven collector');
    assert.equal(s.collection.proven, false);
    assert.equal(s.collection.heartbeats, 0);
  });

  test('heartbeats present and dense, everything else clean — the rate IS published', () => {
    const rows = [
      beat('2026-07-28T00:00:00.000Z'),
      { ts: '2026-07-30T00:00:00.000Z', kind: 'notification', notification_type: 'permission_prompt' },
      beat('2026-07-30T12:00:00.000Z'),
      beat('2026-08-01T00:00:00.000Z'),
    ];
    const intact = { intact: true, malformed: 0, torn: 0, brokenLinks: 0 };
    const s = summarize(rows, null, '2026-08-04T00:00:00.000Z', intact, []);
    assert.equal(s.collection.proven, true);
    assert.equal(s.interrupts_per_week, 1);
  });

  test('a heartbeat missing `notify` refuses the rate — interrupts read 0 BY CONSTRUCTION, not by observation', () => {
    const incomplete = EXPECTED_VERBS.filter((v) => v !== 'notify');
    const rows = [
      { ts: '2026-07-28T00:00:00.000Z', kind: 'heartbeat', session_id: 's', source: 'startup', hook_inventory: incomplete },
      { ts: '2026-08-01T00:00:00.000Z', kind: 'heartbeat', session_id: 's', source: 'startup', hook_inventory: incomplete },
    ];
    const intact = { intact: true, malformed: 0, torn: 0, brokenLinks: 0 };
    const s = summarize(rows, null, '2026-08-04T00:00:00.000Z', intact, []);
    assert.equal(s.interrupts, 0, 'zero because notify was never wired — NOT because the week was quiet');
    assert.equal(s.interrupts_per_week, null);
    assert.deepEqual(s.collection.missing_verbs, ['notify']);
  });

  test('hook_inventory: null is treated as missing every verb, not as a complete one', () => {
    const h = collectionHealth(
      [{ ts: '2026-07-28T00:00:00.000Z', kind: 'heartbeat', hook_inventory: null }],
      null, '2026-08-01T00:00:00.000Z',
    );
    assert.equal(h.proven, false);
    assert.deepEqual(h.missing_verbs, [...EXPECTED_VERBS].sort());
  });

  test('hook_inventory: undefined (field simply absent) is also treated as missing every verb', () => {
    const h = collectionHealth(
      [{ ts: '2026-07-28T00:00:00.000Z', kind: 'heartbeat' }],
      null, '2026-08-01T00:00:00.000Z',
    );
    assert.equal(h.proven, false);
    assert.deepEqual(h.missing_verbs, [...EXPECTED_VERBS].sort());
  });

  test('a hole in the MIDDLE of the window refuses the rate even though the last heartbeat is fresh', () => {
    const s = collectionHealth(
      [beat('2026-07-20T00:00:00.000Z'), beat('2026-08-03T23:00:00.000Z')],
      '2026-07-20T00:00:00.000Z', '2026-08-04T00:00:00.000Z',
    );
    assert.equal(s.proven, false, 'a fresh last heartbeat cannot vouch for a stale stretch behind it');
    assert.ok(s.max_gap_days > 7, `expected a gap over 7 days, got ${s.max_gap_days}`);
  });

  describe('the allowance is bounded RELATIVE to the window, not just absolutely', () => {
    test('two heartbeats bracketing a 7-day window still refuse — the gap equals the whole window', () => {
      const b1 = '2026-07-28T00:00:00.000Z';
      const b2 = '2026-08-04T00:00:00.000Z';
      const s = collectionHealth([beat(b1), beat(b2)], b1, b2);
      assert.equal(s.max_gap_days, 7);
      assert.equal(s.allowed_gap_days, 3.5, 'half of a 7-day window, not the flat 7-day cap');
      assert.equal(s.proven, false, 'one heartbeat at each edge does not prove the week between them');
    });

    test('heartbeats roughly every 3 days across the SAME window are proven, and the rate publishes', () => {
      const since = '2026-07-28T00:00:00.000Z';
      const now = '2026-08-04T00:00:00.000Z';
      const rows = [
        beat(since),
        beat('2026-07-31T00:00:00.000Z'),
        beat('2026-08-03T00:00:00.000Z'),
        { ts: '2026-07-29T00:00:00.000Z', kind: 'notification', notification_type: 'permission_prompt' },
      ];
      const s = summarize(rows, since, now);
      assert.equal(s.span_days, 7);
      assert.equal(s.collection.proven, true);
      assert.equal(s.interrupts_per_week, 1);
    });

    test('a hair over the relative allowance refuses — the boundary pinned both directions', () => {
      const b1 = '2026-07-28T00:00:00.000Z';
      const mid = '2026-07-31T12:00:00.000Z';
      const now = '2026-08-04T00:00:00.000Z';
      const atBoundary = collectionHealth([beat(b1), beat(mid), beat(now)], b1, now);
      assert.equal(atBoundary.max_gap_days, 3.5);
      assert.equal(atBoundary.proven, true, 'exactly at the allowance must be ALLOWED, not refused');

      const midLate = '2026-07-31T12:15:00.000Z';
      const overBoundary = collectionHealth([beat(b1), beat(midLate), beat(now)], b1, now);
      assert.ok(overBoundary.max_gap_days > 3.5, `expected > 3.5, got ${overBoundary.max_gap_days}`);
      assert.equal(overBoundary.proven, false, 'a hair over the allowance must be REFUSED');
    });

    test('a 30-day window with heartbeats every ~6 days is proven by the ABSOLUTE cap, not the looser fraction', () => {
      const since = '2026-07-05T00:00:00.000Z';
      const now = '2026-08-04T00:00:00.000Z';
      const rows = [
        beat('2026-07-05T00:00:00.000Z'),
        beat('2026-07-11T00:00:00.000Z'),
        beat('2026-07-17T00:00:00.000Z'),
        beat('2026-07-23T00:00:00.000Z'),
        beat('2026-07-29T00:00:00.000Z'),
        { ts: '2026-07-10T00:00:00.000Z', kind: 'notification', notification_type: 'permission_prompt' },
      ];
      const s = summarize(rows, since, now);
      assert.equal(s.span_days, 30);
      assert.equal(
        s.collection.allowed_gap_days, 7,
        'the fraction would allow 15d here (half of 30); the 7-day absolute cap is what actually binds',
      );
      assert.equal(s.collection.proven, true);
      assert.equal(s.interrupts_per_week, 0.2);
    });
  });

  test('span_days is UNCHANGED by the presence, absence, or staleness of heartbeats', () => {
    const since = '2026-07-28T00:00:00.000Z';
    const now = '2026-08-07T00:00:00.000Z';
    const anchor = { ts: since, kind: 'notification', notification_type: 'idle_prompt' };
    const noHeartbeats = summarize([anchor], since, now);
    const staleHeartbeat = summarize([anchor, beat('2026-07-28T00:00:00.000Z')], since, now);
    const freshHeartbeat = summarize([anchor, beat('2026-08-06T23:00:00.000Z')], since, now);
    assert.equal(noHeartbeats.span_days, 10);
    assert.equal(staleHeartbeat.span_days, 10);
    assert.equal(freshHeartbeat.span_days, 10);
    assert.equal(staleHeartbeat.collection.proven, false);
    assert.equal(freshHeartbeat.collection.proven, false);
  });

  test('heartbeats OUTSIDE the --days window do not prove collection inside it', () => {
    const rows = [beat('2026-06-01T00:00:00.000Z')];
    const s = collectionHealth(rows, '2026-07-28T00:00:00.000Z', '2026-08-04T00:00:00.000Z');
    assert.equal(s.heartbeats, 0, 'an out-of-window heartbeat is not in-window evidence');
    assert.equal(s.proven, false);
  });

  describe('wiredVerbs — reads the settings files named, never the real ones on this machine', () => {
    const writeSettings = (dir, obj) => {
      const f = path.join(dir, 'settings.json');
      fs.writeFileSync(f, JSON.stringify(obj), 'utf8');
      return f;
    };
    const PRE_MATCHER = EXPECTED_HOOKS.find((h) => h.verb === 'pre').matcher;

    test('parses the wired verb off a canonical hook entry', () => {
      const f = writeSettings(freshDir(), {
        hooks: {
          PreToolUse: [{
            matcher: PRE_MATCHER,
            hooks: [{ type: 'command', command: 'node "$CLAUDE_PROJECT_DIR/scripts/trust/shadow-ledger.mjs" pre' }],
          }],
        },
      });
      assert.deepEqual(wiredVerbs([f]), ['pre']);
    });

    test('unions verbs across multiple candidate files', () => {
      const dir = freshDir();
      const a = writeSettings(dir, {
        hooks: {
          PreToolUse: [{
            matcher: PRE_MATCHER,
            hooks: [{ type: 'command', command: 'node x/scripts/trust/shadow-ledger.mjs pre' }],
          }],
        },
      });
      const b = path.join(dir, 'user-settings.json');
      fs.writeFileSync(b, JSON.stringify({
        hooks: { Notification: [{ hooks: [{ type: 'command', command: 'node x/scripts/trust/shadow-ledger.mjs notify' }] }] },
      }), 'utf8');
      assert.deepEqual(wiredVerbs([a, b]), ['notify', 'pre']);
    });

    test('a hook command unrelated to the ledger is ignored', () => {
      const f = writeSettings(freshDir(), {
        hooks: { PreToolUse: [{ hooks: [{ command: 'bash some-other-hook.sh pre' }] }] },
      });
      assert.deepEqual(wiredVerbs([f]), []);
    });

    test('a ledger command with EXTRA trailing arguments is not counted — only an exact known verb counts', () => {
      const f = writeSettings(freshDir(), {
        hooks: {
          PreToolUse: [{
            matcher: PRE_MATCHER,
            hooks: [{ type: 'command', command: 'node x/scripts/trust/shadow-ledger.mjs pre --extra' }],
          }],
        },
      });
      assert.deepEqual(wiredVerbs([f]), [], 'the trailing token is "--extra", not a recognised verb');
    });

    test('returns null — NOT an empty array — when no candidate file could be read at all', () => {
      const dir = freshDir();
      assert.equal(
        wiredVerbs([path.join(dir, 'nope.json'), path.join(dir, 'also-nope.json')]),
        null,
        '"could not read" and "read fine, wires nothing" must stay distinguishable',
      );
    });

    test('a settings ROOT that is an array does not throw — it just proves nothing', () => {
      const f = writeSettings(freshDir(), []);
      assert.deepEqual(wiredVerbs([f]), []);
    });

    test('a `hooks` value that is an array does not throw — it just proves nothing', () => {
      const f = writeSettings(freshDir(), { hooks: [] });
      assert.deepEqual(wiredVerbs([f]), []);
    });

    describe('a verb counts only under its OWN canonical event', () => {
      const allSevenUnderSessionStart = () => ({
        hooks: {
          SessionStart: EXPECTED_HOOKS.map((spec) => {
            const entry = {};
            if (spec.matcher !== null) entry.matcher = spec.matcher;
            entry.hooks = [{
              type: 'command',
              command: `node "$CLAUDE_PROJECT_DIR/scripts/trust/shadow-ledger.mjs" ${spec.verb}`,
            }];
            return entry;
          }),
        },
      });

      test('all seven canonical-looking commands parked under SessionStart wire only heartbeat', () => {
        const f = writeSettings(freshDir(), allSevenUnderSessionStart());
        assert.deepEqual(
          wiredVerbs([f]), ['heartbeat'],
          'six of these commands are recognisably ours but sit under the wrong event — none of them count',
        );
      });

      test('the consequence: a heartbeat carrying that inventory still refuses the rate — notify is missing', () => {
        const rows = [
          { ts: '2026-07-28T00:00:00.000Z', kind: 'heartbeat', session_id: 's', source: 'startup', hook_inventory: ['heartbeat'] },
          { ts: '2026-08-01T00:00:00.000Z', kind: 'heartbeat', session_id: 's', source: 'startup', hook_inventory: ['heartbeat'] },
          { ts: '2026-07-29T00:00:00.000Z', kind: 'notification', notification_type: 'permission_prompt' },
        ];
        const s = summarize(rows, null, '2026-08-04T00:00:00.000Z');
        assert.equal(s.interrupts, 1, 'the approval interrupt genuinely happened');
        assert.ok(s.collection.missing_verbs.includes('notify'), 'notify never actually ran under Notification');
        assert.equal(s.interrupts_per_week, null, 'a notify-blind collector must not publish a rate, even though it fired once');
      });
    });

    test('a canonical command under the WRONG event does not count', () => {
      const f = writeSettings(freshDir(), {
        hooks: {
          SessionStart: [{ hooks: [{ type: 'command', command: 'node x/scripts/trust/shadow-ledger.mjs pre' }] }],
        },
      });
      assert.deepEqual(wiredVerbs([f]), [], '`pre` only counts under PreToolUse, not wherever it happens to be parked');
    });

    test('a WRONG matcher does not count, even under the right event', () => {
      const f = writeSettings(freshDir(), {
        hooks: {
          PreToolUse: [{ matcher: 'Bash', hooks: [{ type: 'command', command: 'node x/scripts/trust/shadow-ledger.mjs pre' }] }],
        },
      });
      assert.deepEqual(wiredVerbs([f]), [], 'a narrowed matcher silently narrows what is observed');
    });

    test('a MISSING matcher does not count when the canonical entry requires one', () => {
      const f = writeSettings(freshDir(), {
        hooks: { PreToolUse: [{ hooks: [{ type: 'command', command: 'node x/scripts/trust/shadow-ledger.mjs pre' }] }] },
      });
      assert.deepEqual(wiredVerbs([f]), []);
    });

    test('a matcher present where the canonical entry has NONE does not count', () => {
      const f = writeSettings(freshDir(), {
        hooks: {
          Notification: [{ matcher: 'Bash', hooks: [{ type: 'command', command: 'node x/scripts/trust/shadow-ledger.mjs notify' }] }],
        },
      });
      assert.deepEqual(wiredVerbs([f]), [], 'PermissionRequest/Notification/SessionStart deliberately carry no matcher');
    });

    test('a WRONG type does not count', () => {
      const f = writeSettings(freshDir(), {
        hooks: { Notification: [{ hooks: [{ type: 'script', command: 'node x/scripts/trust/shadow-ledger.mjs notify' }] }] },
      });
      assert.deepEqual(wiredVerbs([f]), []);
    });

    test('a lookalike entry sharing its hook array with a foreign hook does not count', () => {
      const f = writeSettings(freshDir(), {
        hooks: {
          Notification: [{
            hooks: [
              { type: 'command', command: 'node x/scripts/trust/shadow-ledger.mjs notify' },
              { type: 'command', command: 'bash something-else.sh' },
            ],
          }],
        },
      });
      assert.deepEqual(wiredVerbs([f]), []);
    });
  });

  describe('the heartbeat verb, end to end', () => {
    test('a SessionStart-shaped payload on stdin lands a chain-valid heartbeat row on disk', () => {
      const dir = freshDir();
      const r = runHook(['heartbeat'], JSON.stringify({ session_id: 's1', source: 'startup' }), dir);
      assert.equal(r.status, 0);
      assert.equal(r.stdout, '');
      const led = readLedger(onlyFile(dir));
      assert.equal(led.intact, true, 'the chain the heartbeat wrote must validate');
      assert.equal(led.records.length, 1);
      assert.equal(led.records[0].kind, 'heartbeat');
      assert.equal(led.records[0].session_id, 's1');
      assert.equal(led.records[0].source, 'startup');
      assert.ok('hook_inventory' in led.records[0]);
    });

    test('garbage stdin still exits 0, silently', () => {
      const r = runHook(['heartbeat'], 'this is not json', freshDir());
      assert.equal(r.status, 0);
      assert.equal(r.stdout, '');
    });

    test('an unwritable ledger dir still exits 0, silently', () => {
      const r = runHook(
        ['heartbeat'],
        JSON.stringify({ session_id: 's1', source: 'startup' }),
        path.join(os.devNull, 'nope', 'nested'),
      );
      assert.equal(r.status, 0);
      assert.equal(r.stdout, '');
    });
  });

  describe('the report names each ⚠ COLLECTION branch, and lists every withheld reason together', () => {
    test('branch 1 — NO collector heartbeat in this window', () => {
      const dir = freshDir();
      fs.mkdirSync(dir, { recursive: true });
      process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
      append({ ts: agoIso(8), kind: 'notification', notification_type: 'permission_prompt' });
      process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
      const r = runHook(['report'], '', dir);
      assert.equal(r.status, 0);
      assert.match(r.stdout, /NO collector heartbeat in this window/);
      assert.match(r.stdout, /COLLECTION UNPROVEN/);
    });

    test('branch 2 — hook(s) NOT wired at heartbeat time (a missing verb)', () => {
      const dir = freshDir();
      fs.mkdirSync(dir, { recursive: true });
      process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
      const incomplete = EXPECTED_VERBS.filter((v) => v !== 'notify');
      append({ ts: agoIso(8), kind: 'heartbeat', session_id: 's', source: 'startup', hook_inventory: incomplete });
      append({ ts: agoIso(1), kind: 'heartbeat', session_id: 's', source: 'startup', hook_inventory: incomplete });
      process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
      const r = runHook(['report'], '', dir);
      assert.equal(r.status, 0);
      assert.match(r.stdout, /hook\(s\) NOT wired at heartbeat time: notify/);
    });

    test('branch 3 — a gap in the middle with no heartbeat behind it, allowance stated', () => {
      const dir = freshDir();
      fs.mkdirSync(dir, { recursive: true });
      process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
      append(beat(agoIso(20)));
      append(beat(agoIso(1)));
      process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
      const r = runHook(['report'], '', dir);
      assert.equal(r.status, 0);
      assert.match(r.stdout, /of this window has no heartbeat behind it/);
    });

    test('the multi-reason line lists MORE THAN ONE withheld reason when more than one applies', () => {
      const dir = freshDir();
      fs.mkdirSync(dir, { recursive: true });
      process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
      append({ ts: new Date(Date.now() - 20 * 60000).toISOString(), kind: 'notification', notification_type: 'permission_prompt' });
      process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
      const r = runHook(['report'], '', dir);
      assert.equal(r.status, 0);
      assert.match(r.stdout, /no rate published: COLLECTION UNPROVEN; window under a day/);
    });
  });
});


const dayStr = (daysAgo) => new Date(Date.now() - daysAgo * DAY_MS).toISOString().slice(0, 10);
const tsAt = (daysAgo, hhmm) => {
  const ts = `${dayStr(daysAgo)}T${hhmm}:00.000Z`;
  const now = new Date().toISOString();
  if (ts > now) return now;
  return ts;
};

function writeChain(file, partials, { index = false } = {}) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  let prev = genesisFor(file);
  let text = '';
  for (const p of partials) {
    const r = { ...p, prev_hash: prev };
    r.hash = chainHash(prev, r);
    prev = r.hash;
    text += `${JSON.stringify(r)}\n`;
  }
  fs.appendFileSync(file, text);
  if (index) fs.appendFileSync(path.join(path.dirname(file), 'index.jsonl'), `${JSON.stringify({ file: path.basename(file) })}\n`);
}

const dayFile = (dir, day, name = 's-w.jsonl') => path.join(dir, 'days', day, name);

function dayRows(daysAgo, session = 'w') {
  const rows = [];
  for (const hh of ['00', '06', '12', '18']) {
    const ts = tsAt(daysAgo, `${hh}:10`);
    rows.push({ ...beat(ts), session_id: session });
    if (hh === '00') {
      const ref = `r-${session}-${daysAgo}`;
      rows.push({ ts: tsAt(daysAgo, '00:11'), kind: 'request', ref, session_id: session, tool: 'Bash', class: 'bash:ls', target: 'ls', target_hash: 'h', permission_mode: 'auto', shadow_verdict: 'allow', actual_verdict: null });
      rows.push({ ts: tsAt(daysAgo, '00:12'), kind: 'outcome', ref, session_id: session, actual_verdict: 'executed' });
      rows.push({ ts: tsAt(daysAgo, '00:13'), kind: 'notification', session_id: session, notification_type: 'permission_prompt' });
    }
  }
  const now = new Date().toISOString();
  assert.ok(rows.every(({ ts }) => ts <= now), 'the session has no future rows');
  return rows;
}

function world(dir, back = 6, session = 'w') {
  for (let i = back; i >= 0; i--) writeChain(dayFile(dir, dayStr(i), `s-${session}.jsonl`), dayRows(i, session), { index: true });
  return dir;
}

function report(dir, ...args) {
  const r = runHook(['report', '--json', ...args], '', dir);
  assert.equal(r.status, 0, r.stderr);
  return JSON.parse(r.stdout);
}

function reportText(dir, ...args) {
  const r = runHook(['report', ...args], '', dir);
  assert.equal(r.status, 0, r.stderr);
  return r.stdout;
}

function holdLocks(locks) {
  const code = `const fs=require('fs');for(const l of process.argv.slice(1)){fs.mkdirSync(require('path').dirname(l),{recursive:true});fs.writeFileSync(l,process.pid+' '+Date.now());}console.log('ready');process.stdin.resume();process.stdin.on('end',()=>{for(const l of process.argv.slice(1)){try{fs.unlinkSync(l)}catch{}}process.exit(0)});`;
  const child = spawn(process.execPath, ['-e', code, ...locks], { stdio: ['pipe', 'pipe', 'inherit'] });
  const ready = new Promise((resolve) => child.stdout.once('data', resolve));
  const done = new Promise((resolve) => child.on('exit', resolve));
  return { ready, release: async () => { child.stdin.end(); await done; } };
}

describe('trust recorder: streaming reader', () => {
  test('scanFile reads a file in pieces', () => {
    const dir = freshDir();
    const file = path.join(dir, 'ledger.jsonl');
    const build = (n) => {
      const first = { ts: tsAt(1, '00:01'), kind: 'request', ref: 'a', pad: `${'a'.repeat(n)}€€€` };
      const r = { ...first, prev_hash: '0'.repeat(64) };
      r.hash = chainHash(r.prev_hash, r);
      return r;
    };
    let n = 1_048_000;
    let r = build(n);
    n += 1_048_574 - Buffer.from(JSON.stringify(r)).indexOf('€');
    r = build(n);
    const border = Buffer.from(JSON.stringify(r)).indexOf('€');
    assert.equal(border, 1_048_574, 'the euro sign straddles the 1 MB border');
    const rest = [];
    let prev = r.hash;
    for (let i = 0; i < 30; i++) {
      const x = { ts: tsAt(1, '00:02'), kind: 'notification', n: i, text: 'é🙂', prev_hash: prev };
      x.hash = chainHash(prev, x);
      prev = x.hash;
      rest.push(x);
    }
    const text = [r, ...rest].map((x) => JSON.stringify(x)).join('\n');
    fs.writeFileSync(file, text);
    const seen = [];
    const res = scanFile(file, (x) => seen.push(x));
    assert.deepEqual(seen, [r, ...rest], 'same rows as parsing the whole text, last line without a newline included');
    assert.deepEqual({ m: res.malformed, t: res.torn, b: res.brokenLinks, e: res.error }, { m: 0, t: 0, b: 0, e: null });
  });

  for (const kind of ['ledger.jsonl', 'session file']) {
    test(`a last line finished during the wait reads clean (${kind})`, async () => {
      const dir = freshDir();
      const file = kind === 'ledger.jsonl' ? path.join(dir, 'ledger.jsonl') : dayFile(dir, dayStr(1), 's-slow.jsonl');
      writeChain(file, [{ ts: tsAt(1, '00:01'), kind: 'notification' }]);
      const prev = readAll(file)[0];
      const second = { ts: tsAt(1, '00:02'), kind: 'notification', prev_hash: prev.hash };
      second.hash = chainHash(prev.hash, second);
      const line = `${JSON.stringify(second)}\n`;
      const lock = lockFor(file);
      const code = `const fs=require('fs');const [f,l,a,b]=process.argv.slice(1);fs.writeFileSync(l,process.pid+' '+Date.now());fs.appendFileSync(f,a);console.log('half');Atomics.wait(new Int32Array(new SharedArrayBuffer(4)),0,0,80);fs.appendFileSync(f,b);fs.unlinkSync(l);`;
      const child = spawn(process.execPath, ['-e', code, file, lock, line.slice(0, 40), line.slice(40)], { stdio: ['ignore', 'pipe', 'inherit'] });
      const exited = new Promise((resolve) => child.on('exit', resolve));
      await new Promise((resolve) => child.stdout.once('data', resolve));
      const seen = [];
      const res = scanFile(file, (x) => seen.push(x));
      await exited;
      assert.equal(seen.length, 2);
      assert.deepEqual({ m: res.malformed, t: res.torn, b: res.brokenLinks }, { m: 0, t: 0, b: 0 });
    });
  }

  test('outcomes match across files', () => {
    const req = (ref) => ({ ts: tsAt(1, '00:01'), kind: 'request', ref, class: 'bash:ls', shadow_verdict: 'allow' });
    const out = (ref) => ({ ts: tsAt(1, '00:02'), kind: 'outcome', ref, actual_verdict: 'executed' });
    for (const order of ['request first', 'outcome first']) {
      const t = createTally({ since: null, now: tsAt(0, '12:00') });
      if (order === 'request first') { t.add(req('toolu_1'), 1); t.add(out('toolu_1'), 2); }
      else { t.add(out('toolu_1'), 2); t.add(req('toolu_1'), 1); }
      const s = t.finish();
      assert.equal(s.executed, 1, order);
      assert.equal(s.unresolved, 0, order);
    }
    const t = createTally({ since: null, now: tsAt(0, '12:00') });
    t.add(req('d:abc'), 1);
    t.add(out('d:abc'), 2);
    const s = t.finish();
    assert.equal(s.executed, 0, 'derived refs match only inside one file');
    assert.equal(s.unresolved, 1);
  });

  test('damage names the days around it', () => {
    const dir = freshDir();
    const file = path.join(dir, 'ledger.jsonl');
    const mk = (days, hh, prev) => {
      const r = { ts: tsAt(days, hh), kind: 'notification', prev_hash: prev };
      r.hash = chainHash(prev, r);
      return r;
    };
    const a = mk(5, '10:00', '0'.repeat(64));
    const b = mk(3, '10:00', a.hash);
    fs.writeFileSync(file, `${JSON.stringify(a)}\nnot json\n${JSON.stringify(b)}\n`);
    assert.deepEqual(scanFile(file, () => {}).damage, [{ from: dayStr(5), to: dayStr(3) }], 'between two days');
    fs.writeFileSync(file, `not json\n${JSON.stringify(a)}\n${JSON.stringify(b)}\n`);
    assert.deepEqual(scanFile(file, () => {}).damage, [{ from: null, to: dayStr(5) }], 'at the start: an open start');
    fs.writeFileSync(file, `${JSON.stringify(a)}\n${JSON.stringify(b)}\nnot json\n`);
    assert.deepEqual(scanFile(file, () => {}).damage, [{ from: dayStr(3), to: new Date().toISOString().slice(0, 10) }], 'at the end: the day the file last changed');
  });

  test('a quiet start is a gap, not a shorter window (I10)', () => {
    const now = '2026-08-11T00:00:00.000Z';
    const since = '2026-08-04T00:00:00.000Z';
    const rows = ['2026-08-07T00:00:00.000Z', '2026-08-09T00:00:00.000Z'].map((ts) => beat(ts));
    const older = createTally({ since, now, olderData: true });
    rows.forEach((r) => older.add(r, 0));
    const s = older.finish();
    assert.equal(s.span_days, 7);
    assert.equal(s.collection.max_gap_days, 3);
    const plain = createTally({ since, now });
    rows.forEach((r) => plain.add(r, 0));
    assert.equal(plain.finish().span_days, 4, 'without older data the window starts at the first row, as before');
  });
});

describe('trust recorder: the new writer', () => {
  const NOW_DAY = () => new Date().toISOString().slice(0, 10);
  const reqPayload = (sid) => JSON.stringify({ session_id: sid, tool_use_id: `t-${sid}`, tool_name: 'Bash', tool_input: { command: 'ls' } });

  test('sessions do not share a lock', async () => {
    const dir = freshDir();
    process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
    const day = NOW_DAY();
    const held = holdLocks([lockFor(dayFile(dir, day, 's-A.jsonl')), path.join(dir, '.ledger.lock')]);
    await held.ready;
    try {
      const rec = append({ ts: new Date().toISOString(), kind: 'request', session_id: 'B' });
      assert.ok(rec);
      assert.deepEqual(rowFilesIn(dir).map((f) => path.basename(f)), ['s-B.jsonl']);
    } finally {
      process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
      await held.release();
    }
  });

  test('a busy lock writes to an overflow file (I3)', async () => {
    const dir = freshDir();
    process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
    const day = NOW_DAY();
    const held = holdLocks([lockFor(dayFile(dir, day, 's-A.jsonl'))]);
    await held.ready;
    try {
      const rec = append({ ts: new Date().toISOString(), kind: 'request', session_id: 'A' });
      assert.ok(rec, 'the event is a row, not a drop');
      const [file] = rowFilesIn(dir);
      assert.match(path.basename(file), /^s-A\.\d+-[0-9a-f]{8}\.jsonl$/);
      assert.equal(readLedger(file).intact, true, 'a valid chain from its own genesis');
      assert.equal(readLedger(file).records.length, 1);
      const index = fs.readFileSync(path.join(dir, 'days', day, 'index.jsonl'), 'utf8');
      assert.ok(index.includes(JSON.stringify({ file: path.basename(file) })), 'index.jsonl names it');
      assert.equal(fs.existsSync(path.join(dir, 'days', day, 'drops.jsonl')), false, 'and there is no drop');
    } finally {
      process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
      await held.release();
    }
  });

  test('the index line comes first', async () => {
    for (const overflow of [false, true]) {
      const dir = freshDir();
      process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
      const held = overflow ? holdLocks([lockFor(dayFile(dir, NOW_DAY(), 's-A.jsonl'))]) : null;
      if (held) await held.ready;
      const calls = [];
      const { appendFileSync, openSync } = fs;
      fs.appendFileSync = (f, ...a) => { calls.push(`append ${path.basename(String(f))}`); return appendFileSync(f, ...a); };
      fs.openSync = (f, flag, ...a) => { calls.push(`open ${path.basename(String(f))} ${flag}`); return openSync(f, flag, ...a); };
      try {
        append({ ts: new Date().toISOString(), kind: 'request', session_id: 'A' });
      } finally {
        fs.appendFileSync = appendFileSync;
        fs.openSync = openSync;
        process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
        if (held) await held.release();
      }
      const iIndex = calls.indexOf('append index.jsonl');
      const iCreate = calls.findIndex((c) => (overflow ? /^open s-A\.\d+-[0-9a-f]{8}\.jsonl wx$/ : /^append s-A\.jsonl$/).test(c));
      assert.ok(iIndex >= 0 && iCreate > iIndex, `${overflow ? 'overflow' : 'main'} file: ${calls.join(' | ')}`);
    }
  });

  test('a failed write is a drop for its own day (I3)', () => {
    const dir = freshDir();
    process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
    const ts = '2026-07-01T10:00:00.000Z';
    fs.mkdirSync(path.join(dir, 'days', '2026-07-01', 's-w.jsonl'), { recursive: true });
    assert.equal(append({ ts, kind: 'request', session_id: 'w' }), null);
    process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
    const drops = readDrops(path.join(dir, 'days', '2026-07-01', 'drops.jsonl'));
    assert.equal(drops.length, 1);
    assert.deepEqual({ ts: drops[0].ts, reason: drops[0].reason, sid: drops[0].session_id }, { ts, reason: 'append_failed', sid: 'w' });
    assert.equal(fs.existsSync(path.join(dir, 'days', NOW_DAY(), 'drops.jsonl')), false, 'not in today\'s folder');
  });

  test('a row keeps its fields (I2)', () => {
    const dir = freshDir();
    const send = (verb, payload) => assert.equal(runHook([verb], JSON.stringify(payload), dir).status, 0);
    const call = { session_id: 'k', tool_use_id: 'toolu_k', tool_name: 'Bash', tool_input: { command: 'ls' }, permission_mode: 'auto' };
    send('pre', call);
    send('post', call);
    send('permreq', call);
    send('notify', { session_id: 'k', notification_type: 'permission_prompt' });
    send('heartbeat', { session_id: 'k', source: 'startup' });
    const rows = rowsIn(dir);
    const keys = (kind) => Object.keys(rows.find((r) => r.kind === kind)).sort();
    const body = ['hash', 'kind', 'prev_hash', 'session_id', 'ts'];
    assert.deepEqual(keys('request'), [...body, 'actual_verdict', 'class', 'lane_config_hash', 'permission_mode', 'ref', 'requester_lane', 'shadow_verdict', 'target', 'target_hash', 'tool'].sort());
    assert.deepEqual(keys('outcome'), [...body, 'actual_verdict', 'ref'].sort());
    assert.deepEqual(keys('permission_request'), [...body, 'permission_mode', 'tool'].sort());
    assert.deepEqual(keys('notification'), [...body, 'notification_type'].sort());
    assert.deepEqual(keys('heartbeat'), [...body, 'hook_inventory', 'source'].sort());
    for (const f of rowFilesIn(dir)) {
      for (const line of fs.readFileSync(f, 'utf8').split('\n').filter(Boolean)) assert.ok(line.startsWith('{"ts":"'), line.slice(0, 20));
    }
  });

  test('an unsafe session id cannot leave the folder', () => {
    const dir = freshDir();
    process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
    for (const id of ['../x', '', 'a'.repeat(200), null]) {
      assert.match(sessionFile(id), /^s-(x[0-9a-f]{16}|none)\.jsonl$/, JSON.stringify(id));
      assert.ok(append({ ts: new Date().toISOString(), kind: 'notification', session_id: id }), JSON.stringify(id));
    }
    process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
    assert.equal(rowFilesIn(dir).length, 4);
    assert.deepEqual(fs.readdirSync(dir), ['days'], 'nothing was written beside the days folder');
    assert.equal(fs.existsSync(path.join(dir, 'x')), false);
  });

  test('a hook call never fails when days cannot be written (I1)', () => {
    const dir = freshDir();
    fs.mkdirSync(dir, { recursive: true });
    fs.writeFileSync(path.join(dir, 'days'), 'in the way');
    const r = runHook(['pre'], reqPayload('s1'), dir);
    assert.equal(r.status, 0);
    assert.equal(r.stdout, '');
    const drops = readDrops(path.join(dir, 'drops.jsonl'));
    assert.equal(drops.length, 1, 'a root drop');
    assert.equal(drops[0].session_id, 's1');
  });
});

describe('trust recorder: the report over all files', () => {
  const D = () => dayStr(3);
  const rate = (j) => j.interrupts_per_week;

  const CASES = {
    'a drop': (dir) => fs.appendFileSync(path.join(dir, 'days', D(), 'drops.jsonl'), `${JSON.stringify({ ts: `${D()}T05:00:00.000Z`, reason: 'append_failed', session_id: 'w' })}\n`),
    'a damaged row': (dir) => fs.appendFileSync(dayFile(dir, D()), 'this is not a row\n'),
    'a missing file': (dir) => fs.appendFileSync(path.join(dir, 'days', D(), 'index.jsonl'), `${JSON.stringify({ file: 's-gone.jsonl' })}\n`),
    'an unreadable file': (dir) => { fs.rmSync(dayFile(dir, D())); fs.mkdirSync(dayFile(dir, D())); },
    'an unreadable drops.jsonl': (dir) => fs.mkdirSync(path.join(dir, 'days', D(), 'drops.jsonl')),
    'a deleted index': (dir) => fs.rmSync(path.join(dir, 'days', D(), 'index.jsonl')),
    'a damaged index line': (dir) => fs.appendFileSync(path.join(dir, 'days', D(), 'index.jsonl'), 'garbage\n'),
    'a file named twice': (dir) => {
      process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
      try {
        fs.rmSync(dayFile(dir, D()));
        append({ ts: `${D()}T07:00:00.000Z`, kind: 'notification', session_id: 'w' });
      } finally {
        process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
      }
    },
  };
  for (const [name, damage] of Object.entries(CASES)) {
    test(`a drop marks only its own day (I4): ${name}`, () => {
      const dir = world(freshDir());
      assert.notEqual(rate(report(dir, '--days', '5')), null, 'the undamaged world publishes a rate');
      damage(dir);
      const over = report(dir, '--days', '5');
      assert.equal(rate(over), null, 'a window over that day shows no rate');
      assert.equal(over.complete_with_days, 2, 'and names the largest clean window');
      assert.notEqual(rate(report(dir, '--days', '2')), null, 'a window after it does');
    });
  }

  test('old damage stays in its days (I4)', () => {
    const dir = freshDir();
    fs.mkdirSync(dir, { recursive: true });
    const rows = [];
    for (let i = 6; i >= 0; i--) rows.push(...dayRows(i).filter((r) => i !== 3 || r.ts.slice(11, 16) !== '00:10'));
    const file = path.join(dir, 'ledger.jsonl');
    const lines = [];
    let prev = '0'.repeat(64);
    for (const p of rows) {
      const r = { ...p, prev_hash: prev };
      r.hash = chainHash(prev, r);
      prev = r.hash;
      lines.push(JSON.stringify(r));
      if (p.ts === tsAt(4, '18:10')) lines.push('garbage between day 4 and day 3');
    }
    fs.writeFileSync(file, `${lines.join('\n')}\n`);
    assert.notEqual(rate(report(path.dirname(file), '--days', '2')), null, 'a later window is clean');
    const over = report(dir, '--days', '5');
    assert.equal(rate(over), null);
    assert.equal(over.integrity.intact, false);
  });

  test('a file created during the report is not damage', () => {
    const dir = world(freshDir(), 1);
    process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
    const today = dayStr(0);
    const real = fs.readdirSync;
    let injected = false;
    fs.readdirSync = (p, ...a) => {
      const out = real(p, ...a);
      if (!injected && String(p).endsWith(path.join('days', today))) {
        injected = true;
        writeChain(dayFile(dir, today, 's-late.jsonl'), [{ ts: tsAt(0, '00:20'), kind: 'notification', session_id: 'late' }], { index: true });
        fs.appendFileSync(path.join(dir, 'days', today, 'index.jsonl'), JSON.stringify({ file: 's-halfway.jsonl' }));
      }
      return out;
    };
    let src;
    try {
      src = listSources({ since: tsAt(1, '00:00') });
    } finally {
      fs.readdirSync = real;
      process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
    }
    const d = src.days.find((x) => x.day === today);
    assert.deepEqual(d.missing, [], 'a file that was created after the listing is looked up, not missing');
    assert.ok(d.files.includes('s-late.jsonl'));
    assert.deepEqual(d.unnamed, []);
    assert.equal(d.indexDamaged, false, 'an index line without its newline is still being written');
  });

  test('root drops count for their day', () => {
    const rootDrop = (dir, lines) => fs.writeFileSync(path.join(dir, 'drops.jsonl'), lines.map((l) => (typeof l === 'string' ? l : JSON.stringify(l))).join('\n') + '\n');
    const dated = (n) => ({ ts: `${dayStr(n)}T05:00:00.000Z`, reason: 'append_failed' });
    let dir = world(freshDir());
    rootDrop(dir, [dated(3)]);
    assert.equal(rate(report(dir, '--days', '5')), null);
    assert.notEqual(rate(report(dir, '--days', '2')), null);

    dir = world(freshDir());
    rootDrop(dir, [dated(5), 'unreadable row', dated(2)]);
    assert.equal(rate(report(dir, '--days', '4')), null, 'an unreadable row blocks the days between its dated neighbours');
    assert.notEqual(rate(report(dir, '--days', '1')), null, 'and no later window');

    dir = world(freshDir());
    rootDrop(dir, ['unreadable row at the start', dated(5)]);
    assert.equal(rate(report(dir, '--days', '5.5')), null, 'a start with no dated row before it reaches back without limit');
    assert.notEqual(rate(report(dir, '--days', '3')), null);

    dir = world(freshDir());
    rootDrop(dir, [dated(5), 'unreadable row at the end']);
    const end = fs.statSync(path.join(dir, 'drops.jsonl')).mtime.toISOString().slice(0, 10);
    assert.equal(end, dayStr(0));
    assert.equal(rate(report(dir, '--days', '1')), null, 'with none after it, it ends on the day the file changed');

    dir = world(freshDir());
    rootDrop(dir, [{ ts: `${dayStr(40)}T05:00:00.000Z`, reason: 'append_failed' }]);
    assert.notEqual(rate(report(dir)), null, 'drops older than the oldest kept row are left out');

    dir = freshDir();
    fs.mkdirSync(dir, { recursive: true });
    rootDrop(dir, [{ ts: `${dayStr(40)}T05:00:00.000Z`, reason: 'append_failed' }]);
    assert.equal(report(dir).dropped_writes, 1, 'with no kept rows at all, every drop counts');

    dir = world(freshDir());
    fs.mkdirSync(path.join(dir, 'drops.jsonl'));
    const ten = (Date.now() - 10 * DAY_MS) / 1000;
    fs.utimesSync(path.join(dir, 'drops.jsonl'), ten, ten);
    const j = report(dir, '--days', '3');
    assert.equal(rate(j), null, 'while the drops file cannot be read, every window is incomplete');
    assert.equal(j.health_channel_unreadable, true);
  });

  test('a quiet start is a gap, not a shorter window (I10), through report', () => {
    const dir = freshDir();
    writeChain(dayFile(dir, dayStr(6)), [{ ...beat(tsAt(6, '00:10')), session_id: 'w' }], { index: true });
    for (let i = 2; i >= 0; i--) writeChain(dayFile(dir, dayStr(i)), dayRows(i), { index: true });
    const j = report(dir, '--days', '6');
    assert.ok(j.span_days > 5.9, `the window keeps its length: ${j.span_days}`);
    assert.ok(j.collection.max_gap_days >= 3, `the silent stretch is a gap: ${j.collection.max_gap_days}`);
    assert.equal(rate(j), null);
    assert.equal(j.data_starts, null);
  });

  test('a trimmed window says so (I10)', () => {
    const dir = world(freshDir());
    fs.writeFileSync(path.join(dir, 'trimmed.json'), JSON.stringify({ through: dayStr(4), cause: 'size' }));
    const inside = report(dir, '--days', '5');
    assert.equal(rate(inside), null);
    assert.deepEqual({ through: inside.trimmed.through, cause: inside.trimmed.cause }, { through: dayStr(4), cause: 'size' });
    assert.match(reportText(dir, '--days', '5'), /TRIMMED/);
    assert.notEqual(rate(report(dir, '--days', '2')), null, 'a later window keeps its rate');
    const plain = report(dir);
    assert.notEqual(rate(plain), null, 'without --days the rate stays');
    assert.match(reportText(dir), /TRIMMED/, 'and the line is printed');

    const rows = (sid) => runHook(['rows', '--session', sid], '', dir);
    const cases = {
      early: world(freshDir(), 6, 'early'),
    };
    void cases;
    for (const [sid, firstAgo, code] of [['t1', 5, 1], ['t2', 4, 1], ['t3', 3, 1], ['t4', 2, 0]]) {
      for (let i = firstAgo; i >= 0; i--) writeChain(dayFile(dir, dayStr(i), `s-${sid}.jsonl`), dayRows(i, sid).slice(0, 2), { index: true });
      const r = rows(sid);
      assert.equal(r.status, code, `${sid}: ${r.stderr}`);
      if (code === 1) assert.match(r.stderr, /TRIMMED/);
      else assert.equal(r.stderr, '', 'nothing extra for a later first row');
      assert.ok(r.stdout.trim().split('\n').length >= 1, 'it still prints its rows');
    }
    const none = rows('nobody');
    assert.equal(none.status, 1);
    assert.match(none.stderr, /TRIMMED/);

    const bare = world(freshDir(), 3);
    assert.match(reportText(bare, '--days', '7'), new RegExp(`data starts +${dayStr(3)}`));
    assert.equal(report(bare, '--days', '7').data_starts, dayStr(3));
    assert.equal(runHook(['rows', '--session', 'nobody'], '', bare).status, 1, 'no rows, no trimmed.json: still 1');
  });

  test('over the limit is reported', () => {
    const limits = { days: 14, maxBytes: 1000, targetBytes: 800 };
    assert.equal(overLimit(1500, limits), 500);
    assert.equal(overLimit(1000, limits), null);
    const text = printReport({ ...summarize([], null), over_limit_bytes: 500 });
    assert.match(text, /OVER LIMIT/);
    assert.doesNotMatch(printReport(summarize([], null)), /OVER LIMIT/);
  });

  test('an unreadable file is never zero (I5)', () => {
    const dir = freshDir();
    const today = dayStr(0);
    for (const s of ['a', 'b']) {
      writeChain(dayFile(dir, today, `s-${s}.jsonl`), [{ ts: tsAt(0, '00:11'), kind: 'request', ref: s, class: 'bash:ls', shadow_verdict: 'allow', session_id: s }], { index: true });
    }
    assert.equal(report(dir, '--days', '1').requests, 2);
    const a = dayFile(dir, today, 's-a.jsonl');
    fs.rmSync(a);
    fs.mkdirSync(a);
    const one = report(dir, '--days', '1');
    assert.equal(one.requests, 1);
    assert.equal(one.counts_are_floor, true);
    assert.deepEqual(one.unreadable_files.map((u) => [u.file, u.code]), [[a, 'EISDIR']]);
    const text = reportText(dir, '--days', '1');
    assert.match(text, /requests recorded at least 1/);
    assert.ok(text.includes(a) && text.includes('EISDIR'), 'it prints the path and the code');
    const b = dayFile(dir, today, 's-b.jsonl');
    fs.rmSync(b);
    fs.mkdirSync(b);
    const all = report(dir, '--days', '1');
    assert.equal(all.requests, null);
    assert.equal(all.interrupts, null);
    assert.equal(all.executed, null);
    const allText = reportText(dir, '--days', '1');
    assert.match(allText, /requests recorded unknown/);
    assert.ok(allText.includes(b) && allText.includes('EISDIR'));
  });

  test('an edited row is damage, and a renamed file is damage', () => {
    const dir = world(freshDir(), 1);
    const file = dayFile(dir, dayStr(0));
    const copy = dayFile(dir, dayStr(0), 's-v.jsonl');
    fs.copyFileSync(file, copy);
    assert.equal(scanFile(copy, () => {}).brokenLinks, 1, 'a copy under another session name fails its first link');
    const other = dayFile(dir, dayStr(1), 's-w.jsonl');
    fs.copyFileSync(file, other.replace('s-w', 's-moved'));
    assert.ok(scanFile(other.replace('s-w', 's-moved'), () => {}).brokenLinks >= 1, 'and so does one moved to another day');
    fs.writeFileSync(file, fs.readFileSync(file, 'utf8').replace('permission_prompt', 'idle_prompt'));
    assert.ok(scanFile(file, () => {}).brokenLinks >= 1, 'an edited row breaks its chain');
    assert.equal(report(dir, '--days', '1').integrity.intact, false);
  });

  test('old and new files are read together', () => {
    const dir = freshDir();
    const old = (file, partials) => {
      let prev = '0'.repeat(64);
      const text = partials.map((p) => {
        const r = { ...p, prev_hash: prev };
        r.hash = chainHash(prev, r);
        prev = r.hash;
        return JSON.stringify(r);
      }).join('\n');
      fs.mkdirSync(path.dirname(file), { recursive: true });
      fs.writeFileSync(file, `${text}\n`);
    };
    const req = (ref, ts, sid = 'one') => ({ ts, kind: 'request', ref, session_id: sid, class: 'bash:ls', shadow_verdict: 'allow', permission_mode: 'auto' });
    old(path.join(dir, 'legacy', `${dayStr(1)}.jsonl`), [req('toolu_split', tsAt(2, '10:00')), req('toolu_a', tsAt(2, '10:01'))]);
    old(path.join(dir, 'ledger.jsonl'), [req('toolu_b', tsAt(1, '10:00'), 'two'), { ts: tsAt(1, '10:01'), kind: 'outcome', ref: 'toolu_b', session_id: 'two', actual_verdict: 'executed' }]);
    writeChain(dayFile(dir, dayStr(0), 's-one.jsonl'), [
      { ts: tsAt(0, '00:05'), kind: 'outcome', ref: 'toolu_split', session_id: 'one', actual_verdict: 'executed' },
      { ts: tsAt(0, '00:06'), kind: 'outcome', ref: 'toolu_a', session_id: 'one', actual_verdict: 'denied_auto_classifier' },
    ], { index: true });
    const j = report(dir, '--days', '3');
    assert.equal(j.requests, 3);
    assert.equal(j.executed, 2, 'a request in legacy/ and its outcome in days/ match');
    assert.equal(j.denied_auto_classifier, 1);
    assert.equal(j.unresolved, 0);
  });

  test('rows returns one session from every source', () => {
    const dir = freshDir();
    const mk = (sid, ts, extra = {}) => ({ ts, kind: 'notification', session_id: sid, notification_type: 'idle_prompt', ...extra });
    const writeOld = (file, partials) => {
      fs.mkdirSync(path.dirname(file), { recursive: true });
      let prev = '0'.repeat(64);
      fs.writeFileSync(file, partials.map((p) => {
        const r = { ...p, prev_hash: prev };
        r.hash = chainHash(prev, r);
        prev = r.hash;
        return `${JSON.stringify(r)}\n`;
      }).join(''));
    };
    writeOld(path.join(dir, 'legacy', `${dayStr(2)}.jsonl`), [mk('S', tsAt(3, '10:00'), { n: 1 }), mk('T', tsAt(3, '10:01'), { n: 2 })]);
    writeOld(path.join(dir, 'ledger.jsonl'), [mk('S', tsAt(2, '10:00'), { n: 3 })]);
    writeChain(dayFile(dir, dayStr(1), 's-S.jsonl'), [mk('S', tsAt(1, '10:00'), { n: 4 })], { index: true });
    writeChain(dayFile(dir, dayStr(1), 's-S.123-abcdef01.jsonl'), [mk('S', tsAt(1, '10:01'), { n: 5 })], { index: true });
    writeChain(dayFile(dir, dayStr(1), 's-T.jsonl'), [mk('T', tsAt(1, '10:02'), { n: 6 })], { index: true });
    const r = runHook(['rows', '--session', 'S'], '', dir);
    assert.equal(r.status, 0, r.stderr);
    const got = r.stdout.trim().split('\n').map((l) => JSON.parse(l));
    assert.deepEqual(got.map((x) => [x.session_id, x.n]), [['S', 1], ['S', 3], ['S', 4], ['S', 5]]);
    assert.equal(r.stdout.trim().split('\n')[0], JSON.stringify(got[0]), 'the lines are the stored rows');
  });

  test('rows exits 1 when it cannot vouch for the session', () => {
    const base = () => world(freshDir(), 4, 'S');
    const run = (dir, sid = 'S') => runHook(['rows', '--session', sid], '', dir);
    const expectFail = (dir, why) => {
      const r = run(dir);
      assert.equal(r.status, 1, `${why}: ${r.stderr}`);
      assert.ok(r.stdout.trim().length > 0, `${why}: it still prints the rows it has`);
      return r;
    };
    assert.equal(run(base()).status, 0, 'a clean session is vouched for');
    let dir = base();
    fs.appendFileSync(dayFile(dir, dayStr(2), 's-S.jsonl'), 'junk\n');
    expectFail(dir, 'damage in its own file');
    dir = base();
    fs.rmSync(dayFile(dir, dayStr(2), 's-S.jsonl'));
    expectFail(dir, 'its file missing');
    dir = base();
    fs.rmSync(dayFile(dir, dayStr(2), 's-S.jsonl'));
    fs.mkdirSync(dayFile(dir, dayStr(2), 's-S.jsonl'));
    expectFail(dir, 'its file unreadable');
    dir = base();
    fs.appendFileSync(path.join(dir, 'days', dayStr(2), 'drops.jsonl'), `${JSON.stringify({ ts: tsAt(2, '05:00'), reason: 'append_failed', session_id: 'S' })}\n`);
    expectFail(dir, 'a drop with its id');
    dir = base();
    const none = run(dir, 'nobody');
    assert.equal(none.status, 1);
    assert.match(none.stderr, /no rows/);
    dir = base();
    fs.appendFileSync(path.join(dir, 'days', dayStr(2), 'index.jsonl'), 'garbage\n');
    expectFail(dir, 'index.jsonl damaged on a covered day');
    dir = world(freshDir(), 4, 'S');
    fs.rmSync(path.join(dir, 'days', dayStr(0), 'index.jsonl'));
    assert.equal(run(dir).status, 1, 'a deleted index on a covered day');
    dir = base();
    writeChain(dayFile(dir, dayStr(9), 's-Z.jsonl'), [{ ...beat(tsAt(9, '00:10')), session_id: 'Z' }], { index: true });
    fs.appendFileSync(path.join(dir, 'days', dayStr(9), 'index.jsonl'), 'garbage\n');
    assert.equal(run(dir).status, 0, 'damage on a day outside its first to last row');
    dir = base();
    fs.appendFileSync(path.join(dir, 'days', dayStr(2), 'drops.jsonl'), `${JSON.stringify({ ts: tsAt(2, '05:00'), reason: 'append_failed', session_id: 'other' })}\n`);
    assert.equal(run(dir).status, 0, 'another session\'s drop');

    dir = base();
    fs.writeFileSync(path.join(dir, 'drops.jsonl'), `${JSON.stringify({ ts: tsAt(2, '05:00'), reason: 'append_failed' })}\n`);
    assert.equal(run(dir).status, 0, 'a root drop without an id, for a session with no rows in an old file');
    const withOld = world(freshDir(), 0, 'S');
    const oldRow = { ts: tsAt(2, '09:00'), kind: 'notification', session_id: 'S', notification_type: 'idle_prompt' };
    fs.writeFileSync(path.join(withOld, 'ledger.jsonl'), `${JSON.stringify({ ...oldRow, prev_hash: '0'.repeat(64), hash: chainHash('0'.repeat(64), { ...oldRow, prev_hash: '0'.repeat(64) }) })}\n`);
    fs.writeFileSync(path.join(withOld, 'drops.jsonl'), `${JSON.stringify({ ts: tsAt(1, '05:00'), reason: 'append_failed' })}\n`);
    expectFail(withOld, 'a root drop without an id on a covered day, for a session with old rows');
    fs.writeFileSync(path.join(withOld, 'drops.jsonl'), `${JSON.stringify({ ts: tsAt(9, '05:00'), reason: 'append_failed' })}\n`);
    assert.equal(run(withOld).status, 0, 'that drop on a day outside the session\'s first to last row');
    const rep = (d) => report(d, '--days', '5', '--session', 'S');
    assert.equal(rep(withOld).dropped_writes, 0);
    fs.writeFileSync(path.join(withOld, 'drops.jsonl'), `${JSON.stringify({ ts: tsAt(1, '05:00'), reason: 'append_failed' })}\n`);
    assert.equal(rep(withOld).dropped_writes, 1, 'report --session counts the same drops');
  });

  test('rows exits 1 when it throws', () => {
    const dir = freshDir();
    fs.mkdirSync(dir, { recursive: true });
    fs.writeFileSync(path.join(dir, 'legacy'), 'a plain file where a folder belongs');
    const r = runHook(['rows', '--session', 'S'], '', dir);
    assert.equal(r.status, 1);
    assert.ok(r.stderr.includes(path.join(dir, 'legacy')) && /ENOTDIR/.test(r.stderr), r.stderr);
    const rep = runHook(['report'], '', dir);
    assert.equal(rep.status, 1, 'report exits 1 too');
  });

  test('--session counts only the named sessions', () => {
    const dir = freshDir();
    world(dir, 3, 'A');
    world(dir, 1, 'B');
    const both = report(dir, '--days', '5');
    const a = report(dir, '--days', '5', '--session', 'A');
    const b = report(dir, '--days', '5', '--session', 'B');
    assert.equal(a.requests + b.requests, both.requests);
    assert.equal(a.requests, 4);
    assert.equal(b.requests, 2);
    assert.deepEqual(Object.keys(a.by_mode), ['auto']);
    assert.equal(a.by_mode.auto.requests, 4);
    assert.equal(a.interrupts_per_week, null, 'no weekly rate for a session');
  });

  test('a set-aside file is counted once', () => {
    const dir = freshDir();
    fs.mkdirSync(path.join(dir, 'legacy'), { recursive: true });
    const row = { ts: tsAt(0, '00:11'), kind: 'request', ref: 'r', class: 'bash:ls', shadow_verdict: 'allow', session_id: 'o', prev_hash: '0'.repeat(64) };
    row.hash = chainHash(row.prev_hash, row);
    const main = path.join(dir, 'ledger.jsonl');
    fs.writeFileSync(main, `${JSON.stringify(row)}\n`);
    fs.linkSync(main, path.join(dir, 'legacy', `${dayStr(0)}.jsonl`));
    assert.equal(report(dir, '--days', '1').requests, 1, 'a hard link beside ledger.jsonl');
    fs.linkSync(main, path.join(dir, 'legacy', `${dayStr(1)}.jsonl`));
    fs.rmSync(main);
    assert.equal(report(dir, '--days', '2').requests, 1, 'two legacy names for one file');

    process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
    const real = fs.readdirSync;
    try {
      fs.writeFileSync(main, `${JSON.stringify(row)}\n`);
      let moved = false;
      fs.readdirSync = (p, ...a) => {
        if (!moved && String(p).endsWith('legacy')) {
          moved = true;
          fs.rmSync(path.join(dir, 'legacy'), { recursive: true });
          fs.mkdirSync(path.join(dir, 'legacy'));
          fs.linkSync(main, path.join(dir, 'legacy', `${dayStr(0)}.jsonl`));
          fs.unlinkSync(main);
        }
        return real(p, ...a);
      };
      const src = listSources({ since: tsAt(1, '00:00') });
      fs.readdirSync = real;
      assert.equal(src.old.length, 1, 'moved between opening ledger.jsonl and listing legacy/: one name only');
      const seen = [];
      for (const o of src.old) { scanFile(o.file, (r) => seen.push(r), o.fd); if (o.fd !== undefined) fs.closeSync(o.fd); }
      assert.equal(seen.length, 1);
    } finally {
      fs.readdirSync = real;
      process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
    }
    const dir2 = freshDir();
    process.env.HIMMEL_TRUST_LEDGER_DIR = dir2;
    try {
      fs.mkdirSync(dir2, { recursive: true });
      fs.writeFileSync(path.join(dir2, 'ledger.jsonl'), `${JSON.stringify(row)}\n`);
      const src = listSources({ since: tsAt(1, '00:00') });
      fs.mkdirSync(path.join(dir2, 'legacy'), { recursive: true });
      fs.renameSync(path.join(dir2, 'ledger.jsonl'), path.join(dir2, 'legacy', `${dayStr(0)}.jsonl`));
      const seen = [];
      for (const o of src.old) { scanFile(o.file, (r) => seen.push(r), o.fd); if (o.fd !== undefined) fs.closeSync(o.fd); }
      assert.equal(seen.length, 1, 'moved between listSources and scanFile: still read once, through the open handle');
    } finally {
      process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
    }
  });

  test('report --file reads one old-format file only', () => {
    const dir = world(freshDir(), 2);
    const arch = path.join(freshDir(), 'archive-file.jsonl');
    fs.mkdirSync(path.dirname(arch), { recursive: true });
    const row = { ts: tsAt(50, '00:11'), kind: 'request', ref: 'r', class: 'bash:ls', shadow_verdict: 'allow', prev_hash: '0'.repeat(64) };
    row.hash = chainHash(row.prev_hash, row);
    fs.writeFileSync(arch, `${JSON.stringify(row)}\n`);
    const j = report(dir, '--file', arch);
    assert.equal(j.requests, 1, 'only the named file, none of the folder');
    assert.equal(j.integrity.intact, true);
    assert.equal(report(dir, '--file', path.join(dir, 'nope.jsonl')).requests, null);
  });

  test('by_mode adds up', () => {
    const dir = freshDir();
    const rows = [];
    const modes = ['auto', 'default', null, 'auto'];
    modes.forEach((m, i) => {
      rows.push({ ts: tsAt(0, `00:${10 + i}`), kind: 'request', ref: `r${i}`, session_id: 'm', class: i % 2 ? 'bash:git push' : 'bash:ls', permission_mode: m, shadow_verdict: 'allow' });
    });
    rows.push({ ts: tsAt(0, '00:20'), kind: 'outcome', ref: 'r0', session_id: 'm', actual_verdict: 'executed' });
    rows.push({ ts: tsAt(0, '00:21'), kind: 'outcome', ref: 'r1', session_id: 'm', actual_verdict: 'denied_auto_classifier' });
    rows.push({ ts: tsAt(0, '00:22'), kind: 'outcome', ref: 'r2', session_id: 'm', actual_verdict: 'executed_failed' });
    writeChain(dayFile(dir, dayStr(0), 's-m.jsonl'), rows, { index: true });
    const j = report(dir, '--days', '1');
    const sum = (f) => Object.values(j.by_mode).reduce((n, m) => n + m[f], 0);
    for (const [field, total] of [['requests', j.requests], ['executed', j.executed], ['executed_failed', j.executed_failed], ['denied_auto_classifier', j.denied_auto_classifier], ['unresolved', j.unresolved]]) {
      assert.equal(sum(field), total, field);
      for (const m of Object.values(j.by_mode)) assert.equal(Object.values(m.by_class).reduce((n, c) => n + c[field], 0), m[field], `${field} by class`);
    }
    assert.deepEqual(Object.keys(j.by_mode).sort(), ['(none)', 'auto', 'default']);
    const lines = printReport(j).split('\n').filter((l) => /^ {4}\S.* requests \d+ {2}executed/.test(l));
    assert.equal(lines.length, 3, 'one line per permission mode');
  });

  test('report memory does not grow with file size (I9)', () => {
    const dir = freshDir();
    fs.mkdirSync(dir, { recursive: true });
    const r = spawnSync(process.execPath, [path.join(HERE, 'large-report-check.mjs'), '--recorder', SCRIPT, '--dir', dir, '--rows', '11500', '--max-mb', '160'], { encoding: 'utf8', timeout: 120000 });
    assert.equal(r.status, 0, r.stdout + r.stderr);
  });
});

describe('trust recorder: limits and the old file', () => {
  const NOW = '2026-12-22T10:00:00.000Z';
  const day = (back) => new Date(Date.parse(NOW) - back * DAY_MS).toISOString().slice(0, 10);
  const hash = (f) => createHash('sha256').update(fs.readFileSync(f)).digest('hex');
  const hoursLater = (h) => new Date(Date.parse(NOW) + h * 3600000).toISOString();
  const withDir = (dir, fn) => {
    process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
    try {
      return fn();
    } finally {
      process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
    }
  };
  const fillDay = (dir, d, bytes) => {
    fs.mkdirSync(path.join(dir, 'days', d), { recursive: true });
    fs.writeFileSync(path.join(dir, 'days', d, 's-x.jsonl'), 'a'.repeat(bytes));
  };
  const fillLegacy = (dir, d, bytes) => {
    fs.mkdirSync(path.join(dir, 'legacy'), { recursive: true });
    fs.writeFileSync(path.join(dir, 'legacy', `${d}.jsonl`), 'a'.repeat(bytes));
  };
  const oldRows = (file, n) => {
    let prev = '0'.repeat(64);
    let text = '';
    for (let i = 0; i < n; i++) {
      const r = { ts: `${day(0)}T0${i % 10}:00:00.000Z`, kind: 'notification', n: i, prev_hash: prev };
      r.hash = chainHash(prev, r);
      prev = r.hash;
      text += `${JSON.stringify(r)}\n`;
    }
    fs.writeFileSync(file, text);
  };
  const treeSize = (dir) => {
    let total = 0;
    const walk = (p) => {
      for (const n of fs.readdirSync(p)) {
        const q = path.join(p, n);
        const st = fs.lstatSync(q);
        if (st.isDirectory()) walk(q);
        else total += st.size;
      }
    };
    for (const sub of ['days', 'legacy']) if (fs.existsSync(path.join(dir, sub))) walk(path.join(dir, sub));
    if (fs.existsSync(path.join(dir, 'ledger.jsonl'))) total += fs.statSync(path.join(dir, 'ledger.jsonl')).size;
    return total;
  };
  const names = (dir, sub) => (fs.existsSync(path.join(dir, sub)) ? fs.readdirSync(path.join(dir, sub)).sort() : []);
  const LIMITS = { days: 14, maxBytes: 100_000, targetBytes: 80_000 };

  test('limits hold after a clean-up (I7)', () => {
    const byAge = freshDir();
    for (const back of [20, 18, 15, 14, 3, 0]) fillDay(byAge, day(back), 1000);
    fillLegacy(byAge, day(16), 1000);
    fillLegacy(byAge, day(2), 1000);
    oldRows(path.join(byAge, 'ledger.jsonl'), 5);
    withDir(byAge, () => prune(NOW, LIMITS));
    assert.deepEqual(names(byAge, 'days'), [day(14), day(3), day(0)], 'days dated more than 14 days back are gone');
    assert.ok(!names(byAge, 'legacy').includes(`${day(16)}.jsonl`));
    assert.equal(fs.existsSync(path.join(byAge, 'trimmed.json')), false, 'removal by age is not noted');

    const bySize = freshDir();
    for (let back = 12; back >= 0; back--) fillDay(bySize, day(back), 12_000);
    fillLegacy(bySize, day(13), 9_000);
    fillLegacy(bySize, day(1), 9_000);
    oldRows(path.join(bySize, 'ledger.jsonl'), 5);
    assert.ok(treeSize(bySize) > LIMITS.maxBytes);
    withDir(bySize, () => prune(NOW, LIMITS));
    assert.ok(treeSize(bySize) <= LIMITS.targetBytes, `${treeSize(bySize)} bytes left`);
    assert.ok(names(bySize, 'days').includes(day(0)), 'today\'s folder stays');
    assert.ok(names(bySize, 'days').includes(day(1)), 'only the oldest went');
  });

  test('today is never deleted', () => {
    const dir = freshDir();
    fillDay(dir, day(0), 50_000);
    fillDay(dir, day(1), 50_000);
    withDir(dir, () => prune(NOW, { days: 14, maxBytes: 1000, targetBytes: 500 }));
    assert.deepEqual(names(dir, 'days'), [day(0)]);
  });

  test('removal by size is noted', () => {
    const dir = freshDir();
    for (let back = 6; back >= 0; back--) fillDay(dir, day(back), 30_000);
    withDir(dir, () => prune(NOW, LIMITS));
    const left = names(dir, 'days');
    const gone = [6, 5, 4, 3, 2, 1, 0].map(day).filter((d) => !left.includes(d)).sort();
    assert.ok(gone.length > 0);
    assert.deepEqual(JSON.parse(fs.readFileSync(path.join(dir, 'trimmed.json'), 'utf8')), { through: gone[gone.length - 1], cause: 'size' });

    const newer = freshDir();
    fs.writeFileSync(path.join(newer, 'trimmed.json'), JSON.stringify({ through: day(1), cause: 'size' }));
    for (let back = 6; back >= 0; back--) fillDay(newer, day(back), 30_000);
    withDir(newer, () => prune(NOW, LIMITS));
    assert.deepEqual(JSON.parse(fs.readFileSync(path.join(newer, 'trimmed.json'), 'utf8')), { through: day(1), cause: 'size' }, 'an older date never replaces a newer one');
  });

  test('clean-up touches only dated names (I6)', () => {
    const dir = freshDir();
    const outside = freshDir();
    fs.mkdirSync(outside, { recursive: true });
    fs.writeFileSync(path.join(outside, 'keep.txt'), 'outside');
    fs.mkdirSync(path.join(dir, 'archive'), { recursive: true });
    fs.writeFileSync(path.join(dir, 'archive', 'ledger-2025-01-01.jsonl'), 'archived');
    fs.mkdirSync(path.join(dir, 'days', 'notes'), { recursive: true });
    fs.writeFileSync(path.join(dir, 'days', 'notes', 'n.txt'), 'notes');
    fs.symlinkSync(outside, path.join(dir, 'days', day(30)));
    fs.writeFileSync(path.join(dir, 'days', 'stray.txt'), 'stray');
    fs.writeFileSync(path.join(dir, 'legacy.keep'), 'x');
    fillLegacy(dir, day(0), 10);
    fs.writeFileSync(path.join(dir, 'legacy', 'readme.txt'), 'readme');
    const files = ['archive/ledger-2025-01-01.jsonl', 'days/notes/n.txt', 'days/stray.txt', 'legacy.keep', 'legacy/readme.txt'].map((f) => path.join(dir, f));
    const before = [...files.map(hash), hash(path.join(outside, 'keep.txt'))];
    withDir(dir, () => prune(NOW, { days: 14, maxBytes: 1, targetBytes: 1 }));
    assert.deepEqual([...files.map(hash), hash(path.join(outside, 'keep.txt'))], before);
    assert.ok(fs.lstatSync(path.join(dir, 'days', day(30))).isSymbolicLink(), 'a dated symlink is left alone');
  });

  test('the old file is set aside once a day', () => {
    const dir = freshDir();
    oldRows(path.join(dir, 'ledger.jsonl'), 4);
    const original = hash(path.join(dir, 'ledger.jsonl'));
    withDir(dir, () => prune(NOW, DEFAULT_LIMITS));
    const legacy = path.join(dir, 'legacy', `${day(0)}.jsonl`);
    assert.equal(fs.existsSync(path.join(dir, 'ledger.jsonl')), false);
    assert.equal(hash(legacy), original);
    oldRows(path.join(dir, 'ledger.jsonl'), 2);
    const second = hash(path.join(dir, 'ledger.jsonl'));
    withDir(dir, () => prune(hoursLater(1), DEFAULT_LIMITS));
    assert.equal(hash(legacy), original, 'an existing legacy name is not replaced');
    assert.equal(hash(path.join(dir, 'ledger.jsonl')), second, 'and the new old-style file stays until tomorrow');

    const held = freshDir();
    oldRows(path.join(held, 'ledger.jsonl'), 2);
    fs.writeFileSync(path.join(held, '.ledger.lock'), `${process.pid} ${Date.now()}`);
    withDir(held, () => prune(NOW, DEFAULT_LIMITS));
    assert.equal(fs.existsSync(path.join(held, 'ledger.jsonl')), true, 'a held .ledger.lock postpones it');
    assert.equal(fs.existsSync(path.join(held, 'legacy')), false);
    fs.rmSync(path.join(held, '.ledger.lock'));
    withDir(held, () => prune(hoursLater(1), DEFAULT_LIMITS));
    assert.equal(fs.existsSync(path.join(held, 'legacy', `${day(0)}.jsonl`)), true, 'an hour later it moves');
  });

  test('setting aside loses no old row', async () => {
    const dir = freshDir();
    fs.mkdirSync(dir, { recursive: true });
    const code = `
      const fs = require('fs'); const path = require('path');
      import(process.argv[1]).then(({ chainHash }) => {
        const dir = process.argv[2]; const lock = path.join(dir, '.ledger.lock'); const file = path.join(dir, 'ledger.jsonl');
        const nap = (ms) => Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);
        for (let i = 0; i < 300; i++) {
          let fd;
          for (;;) { try { fd = fs.openSync(lock, 'wx'); break; } catch { nap(1); } }
          const token = process.pid + ' ' + Date.now(); fs.writeSync(fd, token);
          let prev = '0'.repeat(64);
          try { const lines = fs.readFileSync(file, 'utf8').split('\\n').filter(Boolean); prev = JSON.parse(lines[lines.length - 1]).hash; } catch {}
          const r = { ts: new Date().toISOString(), kind: 'notification', n: i, prev_hash: prev }; r.hash = chainHash(prev, r);
          fs.appendFileSync(file, JSON.stringify(r) + '\\n');
          fs.closeSync(fd); fs.unlinkSync(lock);
          if (i === 20) console.log('started');
          nap(4);
        }
      });`;
    const child = spawn(process.execPath, ['-e', code, pathToFileURL(SCRIPT).href, dir], { stdio: ['ignore', 'pipe', 'inherit'] });
    const exited = new Promise((resolve) => child.on('exit', resolve));
    await new Promise((resolve) => child.stdout.once('data', resolve));
    withDir(dir, () => prune(new Date().toISOString(), DEFAULT_LIMITS));
    await exited;
    const legacy = path.join(dir, 'legacy', `${new Date().toISOString().slice(0, 10)}.jsonl`);
    const moved = readLedger(legacy);
    const live = readLedger(path.join(dir, 'ledger.jsonl'));
    assert.ok(moved.records.length > 0 && live.records.length > 0, `both hold rows: ${moved.records.length} and ${live.records.length}`);
    assert.equal(moved.intact && live.intact, true, 'both chains are valid');
    const all = [...moved.records, ...live.records].map((r) => r.n).sort((a, b) => a - b);
    assert.deepEqual(all, Array.from({ length: 300 }, (_, i) => i), 'every row once');
  });

  test('a large old file is never deleted (I6)', async () => {
    const small = { days: 14, maxBytes: 10_000, targetBytes: 6_000 };
    const build = () => {
      const dir = freshDir();
      for (let back = 3; back >= 0; back--) fillDay(dir, day(back), 2_000);
      oldRows(path.join(dir, 'ledger.jsonl'), 40);
      assert.ok(fs.statSync(path.join(dir, 'ledger.jsonl')).size > small.targetBytes);
      return dir;
    };
    const direct = build();
    const original = hash(path.join(direct, 'ledger.jsonl'));
    withDir(direct, () => prune(NOW, small));
    const slot = path.join(direct, 'archive', `ledger-${day(0)}.jsonl`);
    assert.equal(hash(slot), original, 'moved whole to archive/');
    assert.equal(fs.existsSync(path.join(direct, 'ledger.jsonl')), false);
    assert.deepEqual(JSON.parse(fs.readFileSync(path.join(direct, 'trimmed.json'), 'utf8')), { through: day(0), cause: 'archive' });
    assert.equal(names(direct, 'days').length, 4, 'no day folder is gone');
    fs.mkdirSync(path.join(direct, 'archive'), { recursive: true });

    const taken = build();
    fs.mkdirSync(path.join(taken, 'archive'), { recursive: true });
    fs.writeFileSync(path.join(taken, 'archive', `ledger-${day(0)}.jsonl`), 'someone else');
    withDir(taken, () => prune(NOW, small));
    assert.equal(fs.readFileSync(path.join(taken, 'archive', `ledger-${day(0)}.jsonl`), 'utf8'), 'someone else', 'a free name is chosen');
    assert.equal(names(taken, 'archive').length, 2);

    const waited = build();
    const held = holdLocks([path.join(waited, '.ledger.lock')]);
    await held.ready;
    withDir(waited, () => prune(NOW, small));
    assert.equal(names(waited, 'days').length, 4, 'no day folder is gone after the first run');
    assert.equal(fs.existsSync(path.join(waited, 'ledger.jsonl')), true, 'the file waits');
    await held.release();
    withDir(waited, () => prune(hoursLater(1), small));
    assert.equal(hash(path.join(waited, 'archive', `ledger-${day(0)}.jsonl`)), original);
    assert.equal(names(waited, 'days').length, 4, 'no day folder is gone after the second run');
    assert.equal(fs.readFileSync(path.join(waited, 'trimmed.json'), 'utf8'), fs.readFileSync(path.join(direct, 'trimmed.json'), 'utf8'), 'the same result, byte for byte');
  });

  test('clean-up runs at most hourly', () => {
    const dir = freshDir();
    fillDay(dir, day(0), 10);
    withDir(dir, () => prune(NOW, LIMITS));
    fillDay(dir, day(30), 10);
    withDir(dir, () => prune(hoursLater(0.5), LIMITS));
    assert.ok(names(dir, 'days').includes(day(30)), 'not again within the hour');
    withDir(dir, () => prune(hoursLater(1.1), LIMITS));
    assert.ok(!names(dir, 'days').includes(day(30)), 'an hour later it runs');
  });

  test('a failing clean-up still exits 0 with no output (I1)', () => {
    const payload = JSON.stringify({ session_id: 's1', source: 'startup' });
    const stamp = freshDir();
    fs.mkdirSync(path.join(stamp, 'prune.stamp'), { recursive: true });
    let r = runHook(['heartbeat'], payload, stamp);
    assert.deepEqual([r.status, r.stdout, r.stderr], [0, '', '']);
    assert.equal(rowsIn(stamp).length, 1, 'the row itself is still written');
    const bad = freshDir();
    fs.mkdirSync(bad, { recursive: true });
    fs.writeFileSync(path.join(bad, 'legacy'), 'in the way');
    oldRows(path.join(bad, 'ledger.jsonl'), 3);
    fs.mkdirSync(path.join(bad, 'archive'), { recursive: true });
    r = runHook(['heartbeat'], payload, bad);
    assert.deepEqual([r.status, r.stdout, r.stderr], [0, '', '']);
  });

  test('the report sees what the clean-up removed (I10)', () => {
    const bySize = world(freshDir(), 6);
    const realNow = new Date().toISOString();
    withDir(bySize, () => prune(realNow, { days: 14, maxBytes: 3000, targetBytes: 1500 }));
    const trimmed = JSON.parse(fs.readFileSync(path.join(bySize, 'trimmed.json'), 'utf8'));
    assert.equal(trimmed.cause, 'size');
    const j = report(bySize, '--days', '5');
    assert.deepEqual({ through: j.trimmed.through, cause: j.trimmed.cause }, trimmed);
    assert.equal(j.interrupts_per_week, null);

    const archived = world(freshDir(), 2);
    oldRows(path.join(archived, 'ledger.jsonl'), 60);
    withDir(archived, () => prune(realNow, { days: 14, maxBytes: 100_000, targetBytes: 2_000 }));
    assert.equal(fs.existsSync(path.join(archived, 'archive', `ledger-${dayStr(0)}.jsonl`)), true);
    const k = report(archived, '--days', '2');
    assert.deepEqual({ through: k.trimmed.through, cause: k.trimmed.cause }, { through: dayStr(0), cause: 'archive' });
    assert.equal(k.interrupts_per_week, null);
  });
});

describe('trust recorder: review findings', () => {
  const withDir = (dir, fn) => {
    process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
    try {
      return fn();
    } finally {
      process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
    }
  };
  const fill = (dir, d, bytes) => {
    fs.mkdirSync(path.join(dir, 'days', d), { recursive: true });
    fs.writeFileSync(path.join(dir, 'days', d, 's-x.jsonl'), 'a'.repeat(bytes));
  };

  test('the default report does not count a day the age limit already removed', () => {
    const dir = freshDir();
    fs.mkdirSync(path.join(dir, 'legacy'), { recursive: true });
    const floor = dayStr(14);
    let prev = '0'.repeat(64);
    const lines = [dayStr(15), floor].map((d, i) => {
      const r = { ts: `${d}T10:00:00.000Z`, kind: 'request', ref: `r${i}`, class: 'bash:ls', shadow_verdict: 'allow', prev_hash: prev };
      r.hash = chainHash(prev, r);
      prev = r.hash;
      return JSON.stringify(r);
    });
    fs.writeFileSync(path.join(dir, 'legacy', `${floor}.jsonl`), `${lines.join('\n')}\n`);
    for (const args of [[], ['--days', '30']]) {
      const j = report(dir, ...args);
      assert.equal(j.requests, 1, `only the day inside the limit counts ${args.join(' ')}`);
      assert.ok(j.span_days < 15, `the window starts no earlier than 00:00 UTC 14 days back: ${j.span_days}`);
    }
  });

  test('trimmed.json is written before anything is removed, and nothing goes if that fails', () => {
    const limits = { days: 14, maxBytes: 5000, targetBytes: 2000 };
    const order = freshDir();
    for (let back = 4; back >= 0; back--) fill(order, dayStr(back), 3000);
    const calls = [];
    const { rmSync, writeFileSync } = fs;
    fs.rmSync = (p, ...a) => { calls.push(`rm ${path.basename(String(p))}`); return rmSync(p, ...a); };
    fs.writeFileSync = (p, ...a) => { calls.push(`write ${path.basename(String(p))}`); return writeFileSync(p, ...a); };
    try {
      withDir(order, () => prune(new Date().toISOString(), limits));
    } finally {
      fs.rmSync = rmSync;
      fs.writeFileSync = writeFileSync;
    }
    const note = calls.findIndex((c) => c.startsWith('write trimmed.json'));
    assert.ok(note >= 0 && note < calls.findIndex((c) => c.startsWith('rm ')), calls.join(' | '));

    const blocked = freshDir();
    for (let back = 4; back >= 0; back--) fill(blocked, dayStr(back), 3000);
    fs.mkdirSync(path.join(blocked, 'trimmed.json'));
    withDir(blocked, () => prune(new Date().toISOString(), limits));
    assert.equal(fs.readdirSync(path.join(blocked, 'days')).length, 5, 'nothing is removed when the note cannot be written');

    const big = freshDir();
    fs.mkdirSync(path.join(big, 'trimmed.json'));
    let prev = '0'.repeat(64);
    const text = Array.from({ length: 80 }, (_, i) => {
      const r = { ts: tsAt(0, '00:01'), kind: 'notification', n: i, prev_hash: prev };
      r.hash = chainHash(prev, r);
      prev = r.hash;
      return JSON.stringify(r);
    }).join('\n');
    fs.writeFileSync(path.join(big, 'ledger.jsonl'), `${text}\n`);
    withDir(big, () => prune(new Date().toISOString(), { days: 14, maxBytes: 5000, targetBytes: 2000 }));
    assert.equal(fs.existsSync(path.join(big, 'ledger.jsonl')), true, 'the archive move waits for the note too');
    assert.equal(fs.existsSync(path.join(big, 'archive')), false);
  });

  test('a failed note write keeps the earlier trimmed.json', () => {
    const dir = freshDir();
    for (let back = 4; back >= 0; back--) fill(dir, dayStr(back), 3000);
    const keep = JSON.stringify({ through: '2000-01-01', cause: 'size' });
    fs.writeFileSync(path.join(dir, 'trimmed.json'), keep);
    const { writeFileSync } = fs;
    fs.writeFileSync = (p, ...a) => {
      if (String(p).includes('trimmed.json')) throw new Error('disk full');
      return writeFileSync(p, ...a);
    };
    try {
      withDir(dir, () => prune(new Date().toISOString(), { days: 14, maxBytes: 5000, targetBytes: 2000 }));
    } finally {
      fs.writeFileSync = writeFileSync;
    }
    assert.equal(fs.readFileSync(path.join(dir, 'trimmed.json'), 'utf8'), keep);
  });

  test('a days folder that is a symlink is never pruned through', () => {
    const dir = freshDir();
    const elsewhere = freshDir();
    fs.mkdirSync(path.join(elsewhere, dayStr(30)), { recursive: true });
    fs.symlinkSync(elsewhere, path.join(dir, 'days'));
    withDir(dir, () => prune(new Date().toISOString(), DEFAULT_LIMITS));
    assert.equal(fs.existsSync(path.join(elsewhere, dayStr(30))), true);
  });

  test('report --file with --session is refused', () => {
    const dir = freshDir();
    const file = path.join(dir, 'one.jsonl');
    fs.writeFileSync(file, '');
    const r = spawnSync(process.execPath, [SCRIPT, 'report', '--file', file, '--session', 'a'], {
      env: { ...process.env, HIMMEL_TRUST_LEDGER_DIR: dir }, encoding: 'utf8',
    });
    assert.equal(r.status, 1);
    const empty = spawnSync(process.execPath, [SCRIPT, 'report', '--file', file, '--session', ''], {
      env: { ...process.env, HIMMEL_TRUST_LEDGER_DIR: dir }, encoding: 'utf8',
    });
    assert.equal(empty.status, 1, 'an empty session id is still a session filter');
  });
});
