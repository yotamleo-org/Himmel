// the suite is the spec for the R0 shadow ledger. The properties that matter, in order:
// (1) it NEVER emits a permission decision (above all never `ask`); (2) the blind verdict is on disk BEFORE the process exits; (3) every malformed input still exits 0.

import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { after, before, describe, test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { makeTmpDir } from '../../lib/test-tmpdir.mjs';

import {
  append, canonical, chainHash, classify, collectionHealth, healthPath,
  isApprovalInterrupt, lastRecord, readAll, readDrops, readLedger, refFor,
  requesterLane, shadowVerdict, summarize, wiredVerbs,
  EXPECTED_HOOKS, EXPECTED_VERBS, RECORDED_TOOLS,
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
    const rows = readAll(path.join(dir, 'ledger.jsonl'));
    assert.equal(rows.length, 1);
    assert.equal(rows[0].kind, 'request');
    assert.equal(rows[0].shadow_verdict, 'deny');
    assert.equal(rows[0].actual_verdict, null, 'actual is unknown at request time');
  });

  test('the request row carries the full record shape', () => {
    const dir = freshDir();
    runHook(['pre'], PRE_BASH, dir);
    const [row] = readAll(path.join(dir, 'ledger.jsonl'));
    for (const k of ['ts', 'class', 'requester_lane', 'lane_config_hash', 'target',
      'shadow_verdict', 'actual_verdict', 'prev_hash', 'hash']) {
      assert.ok(k in row, `missing field ${k}`);
    }
  });

  test('no transcript, no raw command, is stored', () => {
    const dir = freshDir();
    runHook(['pre'], PRE_BASH, dir);
    const text = fs.readFileSync(path.join(dir, 'ledger.jsonl'), 'utf8');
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
    assert.equal(a.prev_hash, '0'.repeat(64), 'first record chains to genesis');
    assert.equal(b.prev_hash, a.hash, 'second record chains to the first');
    assert.equal(lastRecord().hash, b.hash);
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
    const lock = path.join(dir, '.ledger.lock');
    fs.writeFileSync(lock, '');
    const old = Date.now() - 60_000;
    fs.utimesSync(lock, old / 1000, old / 1000);

    const rec = append({ ts: 'x', kind: 'request' });
    assert.ok(rec, 'append must succeed after reclaiming the stale lock');
    assert.equal(fs.existsSync(lock), false, 'the lock is released again');
    process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
  });

  test('a FRESH lock is respected — reclamation is not a free-for-all', () => {
    const dir = freshDir();
    process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
    fs.mkdirSync(dir, { recursive: true });
    fs.writeFileSync(path.join(dir, '.ledger.lock'), '');
    assert.equal(append({ ts: 'x', kind: 'request' }), null, 'must not steal a live lock');
    process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
  });

  test('an OLD lock owned by a LIVE pid is not broken', () => {
    const dir = freshDir();
    process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
    fs.mkdirSync(dir, { recursive: true });
    const lock = path.join(dir, '.ledger.lock');
    fs.writeFileSync(lock, `${process.pid} ${Date.now() - 600_000}`);
    assert.equal(append({ ts: 'x', kind: 'request' }), null, 'a live owner keeps the lock');
    assert.ok(fs.existsSync(lock), 'the lock survives');
    process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
  });

  test('an OLD lock owned by a DEAD pid is reclaimed', () => {
    const dir = freshDir();
    process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
    fs.mkdirSync(dir, { recursive: true });
    const lock = path.join(dir, '.ledger.lock');
    fs.writeFileSync(lock, `4194304 ${Date.now() - 600_000}`);
    assert.ok(append({ ts: 'x', kind: 'request' }), 'a dead owner releases the lock');
    process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
  });

  test('the lock records its owner so death can be proven, not inferred', () => {
    const dir = freshDir();
    process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
    fs.mkdirSync(dir, { recursive: true });
    let seen = '';
    const lock = path.join(dir, '.ledger.lock');
    const orig = fs.appendFileSync;
    fs.appendFileSync = (...a) => { seen = fs.readFileSync(lock, 'utf8'); return orig(...a); };
    try {
      append({ ts: 'x', kind: 'request' });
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
    const lock = path.join(dir, '.ledger.lock');
    const orig = fs.appendFileSync;
    fs.appendFileSync = (...a) => { fs.writeFileSync(lock, 'other-owner 1'); return orig(...a); };
    try {
      append({ ts: 'x', kind: 'request' });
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
      const f = path.join(dir, 'ledger.jsonl');
      append({ ts: 'a', kind: 'request' });
      fs.appendFileSync(f, '{"torn":\n');
      append({ ts: 'b', kind: 'request' });
      const led = readLedger(f);
      assert.equal(led.malformed, 1);
      assert.equal(led.intact, false);
      process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
    });

    test('a live writer does NOT make a torn tail intact — it only buys a wait', () => {
      const dir = freshDir();
      process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
      fs.mkdirSync(dir, { recursive: true });
      const f = path.join(dir, 'ledger.jsonl');
      append({ ts: 'a', kind: 'request' });
      fs.appendFileSync(f, '{"never-completed":');
      fs.writeFileSync(path.join(dir, '.ledger.lock'), `${process.pid} ${Date.now()}`);
      const led = readLedger(f);
      assert.equal(led.torn, 1, 'the wait expired and the fragment still does not parse');
      assert.equal(led.intact, false);
      process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
    });

    test('a fragment healed into an interior line is still counted', () => {
      const dir = freshDir();
      process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
      fs.mkdirSync(dir, { recursive: true });
      const f = path.join(dir, 'ledger.jsonl');
      append({ ts: 'a', kind: 'request' });
      fs.appendFileSync(f, '{"torn":');
      append({ ts: 'b', kind: 'request' });
      const led = readLedger(f);
      assert.equal(led.torn, 0);
      assert.equal(led.malformed, 1, 'healing is not recovery — the event stays lost and counted');
      assert.equal(led.intact, false);
      process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
    });

    test('an ABANDONED torn FINAL row is damage and suppresses the rate', () => {
      const dir = freshDir();
      process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
      fs.mkdirSync(dir, { recursive: true });
      const f = path.join(dir, 'ledger.jsonl');
      append({ ts: '2026-07-28T00:00:00.000Z', kind: 'notification', notification_type: 'permission_prompt' });
      fs.appendFileSync(f, '{"abandoned":');
      const led = readLedger(f);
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
      const f = path.join(dir, 'ledger.jsonl');
      append({ ts: 'a', kind: 'request' });
      fs.appendFileSync(f, '{"abandoned":');
      fs.writeFileSync(path.join(dir, '.ledger.lock'), `${process.pid} ${Date.now() - 600000}`);
      const led = readLedger(f);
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
      const f = path.join(dir, 'ledger.jsonl');
      process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
      append({ ts: 'a', kind: 'request' });
      fs.appendFileSync(f, '{"torn":\n');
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
    const f = path.join(dir, 'ledger.jsonl');
    const a = append({ ts: 'a', kind: 'request' });
    fs.appendFileSync(f, '{"in-flight":');
    const b = append({ ts: 'b', kind: 'request' });
    const led = readLedger(f);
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
    fs.appendFileSync(path.join(dir, 'ledger.jsonl'), '{"partial":\n');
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
    assert.equal(readAll(path.join(dir, 'ledger.jsonl')).length, 0);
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
    const rows = readAll(path.join(dir, 'ledger.jsonl'));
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
    const s = summarize(readAll(path.join(dir, 'ledger.jsonl')));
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
      const [row] = readAll(path.join(dir, 'ledger.jsonl'));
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
  test('lock exhaustion records a drop instead of losing the event silently', () => {
    const dir = freshDir();
    process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
    fs.mkdirSync(dir, { recursive: true });
    fs.writeFileSync(path.join(dir, '.ledger.lock'), `${process.pid} ${Date.now()}`);

    const result = append({ ts: 'a', kind: 'request' });
    assert.equal(result, null, 'the append is given up — fail-open, never block');

    const drops = readDrops(path.join(dir, 'drops.jsonl'));
    assert.equal(drops.length, 1, 'and the loss is RECORDED');
    assert.equal(drops[0].reason, 'lock_exhausted');
    process.env.HIMMEL_TRUST_LEDGER_DIR = TMP;
  });

  test('a failed append records a drop rather than being swallowed by fail-open', () => {
    const dir = freshDir();
    process.env.HIMMEL_TRUST_LEDGER_DIR = dir;
    fs.mkdirSync(dir, { recursive: true });
    fs.mkdirSync(path.join(dir, 'ledger.jsonl'), { recursive: true });

    const result = append({ ts: 'a', kind: 'request' });
    assert.equal(result, null);

    const drops = readDrops(path.join(dir, 'drops.jsonl'));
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
    assert.match(r.stdout, /Drops do NOT/);
    assert.match(r.stdout, /needs the recorder checkpoint/);
    assert.doesNotMatch(r.stdout, /acknowledge them by rotating/);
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
    const rows = readAll(path.join(dir, 'ledger.jsonl'));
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
    const rows = readAll(path.join(dir, 'ledger.jsonl'));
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
    const s = summarize(readAll(path.join(dir, 'ledger.jsonl')));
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
    const rows = readAll(path.join(dir, 'ledger.jsonl'));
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
    const rows = readAll(path.join(dir, 'ledger.jsonl'));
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
      const led = readLedger(path.join(dir, 'ledger.jsonl'));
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
