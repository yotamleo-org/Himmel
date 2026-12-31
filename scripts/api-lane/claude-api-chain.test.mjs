// claude-api.sh cases, 4 of 4: account chains, probe mode and proofs.
// Set-up is in testlib-claude-api.mjs.
import { test as nodeTest } from 'node:test';
import { shard } from './testlib-shard.mjs';
const test = shard(nodeTest);
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { createServer } from 'node:http';
import { existsSync, mkdirSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { isAbsolute, join } from 'node:path';
import { stationGrant } from './station-fallback.test.mjs';
import {
  LAUNCH, STRIP, STATE, DUMMY, HIMMEL_REPO, fixture, FB_ON, FB_OK, CALL_FAIL, fbCalls, rows, native, keyFiles,
  launch, DEAD, keysUsed, exhaustedAt, markAt, scrubCheckout, scrubCwds, probeAsk, PV, chainOf,
  VALID_READ, proofFixture, REAL_STATE, needsOwnHome,
} from './testlib-claude-api.mjs';

const SELECTOR_INPUTS = ['supported-models.json'];
const chain = (f, value, extra = {}) => launch(keyFiles(f), { HIMMEL_API_ACCOUNT: 'auto', HIMMEL_API_CHAIN: value,
  HIMMEL_API_KIND: 'bulk', HIMMEL_API_JOB_ID: 'job-chain', ...extra });

test('an explicit HIMMEL_API_FALLBACK=off wins over a chain ending in sub', () => {
  const f = fixture();
  native(f, 10);
  const r = chain(f, 'A,sub', { HIMMEL_API_KIND: 'bulk', HIMMEL_API_FALLBACK: 'off', STUB_DEAD_TAILS: 'AAAA', STUB_DEAD_OUT: DEAD, STUB_FB_OUT: FB_OK });
  assert.equal(r.status, 6, r.stderr);
  assert.equal(fbCalls(f), 0);
  const only = fixture();
  native(only, 10);
  const o = chain(only, 'sub', { HIMMEL_API_KIND: 'bulk', HIMMEL_API_FALLBACK: 'off', STUB_FB_OUT: FB_OK });
  assert.equal(o.status, 2, o.stderr);
  assert.equal(fbCalls(only), 0);
});

test('a chain alone, with no HIMMEL_API_ACCOUNT, starts the first account it names', () => {
  const f = fixture();
  native(f, 10);
  const r = chain(f, 'B,A', { HIMMEL_API_ACCOUNT: undefined });
  assert.equal(r.status, 0, r.stderr);
  assert.deepEqual(keysUsed(f), ['BBBB']);
});

test('a chain naming sub is refused for a judge, critic or eval call, whatever else it holds', () => {
  for (const kind of ['judge', 'critic', 'eval']) {
    for (const value of ['A,sub', 'sub']) {
      const f = fixture();
      native(f, 10);
      const r = chain(f, value, { HIMMEL_API_KIND: kind, ...FB_ON, STUB_FB_OUT: FB_OK });
      assert.equal(r.status, 2, `${kind} ${value}: ${r.stderr}`);
      assert.match(r.stderr, /refused: HIMMEL_API_CHAIN names sub/, `${kind} ${value}`);
      assert.deepEqual(keysUsed(f), [], `${kind} ${value}`);
      assert.equal(fbCalls(f), 0, `${kind} ${value}`);
    }
  }
});

test('operator opt-in allows judge, critic and eval to use sub only after both API providers refuse', () => {
  for (const kind of ['judge', 'critic', 'eval']) {
    const f = fixture();
    stationGrant(f.dir);
    native(f, 10);
    const body = {
      critic: 'API Error: 401 - {"error":{"message":"invalid x-api-key"}}',
      eval: 'API Error: 400 - {"error":{"message":"Your credit balance is too low to access the Anthropic API."}}',
    }[kind];
    const error = body ? JSON.stringify({ type: 'result', is_error: true, result: body }) : DEAD;
    const r = chain(f, 'A,B,sub', { HIMMEL_API_KIND: kind, HIMMEL_API_FALLBACK: undefined,
      STUB_DEAD_TAILS: 'AAAA,BBBB', STUB_DEAD_OUT: error, STUB_FB_OUT: FB_OK });
    assert.equal(r.status, 0, `${kind}: ${r.stderr}`);
    assert.deepEqual(keysUsed(f), ['AAAA', 'BBBB']);
    assert.equal(fbCalls(f), 1);
    assert.match(r.stdout, /from-sub/);
    assert.equal(rows(f).at(-1).outcome, 'sub-fallback');
  }
});

test('with the station grant a judge, critic or eval chain walks the API accounts first and never reaches sub while one answers', () => {
  for (const kind of ['judge', 'critic', 'eval']) {
    const first = fixture();
    stationGrant(first.dir);
    native(first, 10);
    const a = chain(first, 'A,B,sub', { HIMMEL_API_KIND: kind, HIMMEL_API_FALLBACK: undefined, STUB_FB_OUT: FB_OK });
    assert.equal(a.status, 0, `${kind} first: ${a.stderr}`);
    assert.deepEqual(keysUsed(first), ['AAAA'], kind);
    assert.equal(fbCalls(first), 0, kind);
    assert.doesNotMatch(a.stdout, /from-sub/, kind);
    const second = fixture();
    stationGrant(second.dir);
    native(second, 10);
    const b = chain(second, 'A,B,sub', { HIMMEL_API_KIND: kind, HIMMEL_API_FALLBACK: undefined,
      STUB_DEAD_TAILS: 'AAAA', STUB_DEAD_OUT: DEAD, STUB_FB_OUT: FB_OK });
    assert.equal(b.status, 0, `${kind} second: ${b.stderr}`);
    assert.deepEqual(keysUsed(second), ['AAAA', 'BBBB'], kind);
    assert.equal(fbCalls(second), 0, kind);
  }
});

test('with the station grant a judge, critic or eval chain of sub alone runs on the subscription with no API account tried', () => {
  for (const kind of ['judge', 'critic', 'eval']) {
    const f = fixture();
    stationGrant(f.dir);
    native(f, 10);
    const r = chain(f, 'sub', { HIMMEL_API_KIND: kind, HIMMEL_API_FALLBACK: undefined, STUB_FB_OUT: FB_OK });
    assert.equal(r.status, 0, `${kind}: ${r.stderr}`);
    assert.deepEqual(keysUsed(f), [], kind);
    assert.equal(fbCalls(f), 1, kind);
    assert.match(r.stdout, /from-sub/, kind);
  }
});

test('a local refusal of one chain account moves on to the next paid account and never reaches sub while one is left', () => {
  for (const kind of ['judge', 'bulk']) {
    for (const missing of ['A', 'B']) {
      const f = fixture();
      stationGrant(f.dir);
      native(f, 10);
      const env = keyFiles(f);
      rmSync(join(f.dir, `key-${missing}.env`));
      const r = launch(env, { HIMMEL_API_CHAIN: 'A,B,sub', HIMMEL_API_KIND: kind,
        HIMMEL_API_FALLBACK: undefined, STUB_FB_OUT: FB_OK });
      assert.equal(r.status, 0, `${kind} ${missing}: ${r.stderr}`);
      assert.deepEqual(keysUsed(f), [missing === 'A' ? 'BBBB' : 'AAAA'], `${kind} ${missing}`);
      assert.equal(fbCalls(f), 0, `${kind} ${missing}`);
      assert.doesNotMatch(r.stdout, /from-sub/, `${kind} ${missing}`);
    }
  }
});

test('a provider refusal of the first account and a local refusal of the second still reach sub with the operator switch on', () => {
  const f = fixture();
  stationGrant(f.dir);
  native(f, 10);
  const env = keyFiles(f);
  rmSync(join(f.dir, 'key-B.env'));
  const r = launch(env, { HIMMEL_API_CHAIN: 'A,B,sub', HIMMEL_API_KIND: 'judge',
    HIMMEL_API_FALLBACK: undefined, STUB_DEAD_TAILS: 'AAAA', STUB_DEAD_OUT: DEAD, STUB_FB_OUT: FB_OK });
  assert.equal(r.status, 0, r.stderr);
  assert.deepEqual(keysUsed(f), ['AAAA']);
  assert.equal(fbCalls(f), 1);
  assert.match(r.stdout, /from-sub/);
});

test('when every paid account of the chain refuses locally, the operator switch lets the chain reach sub and without it the call is refused', () => {
  for (const granted of [true, false]) {
    const f = fixture();
    if (granted) stationGrant(f.dir);
    native(f, 10);
    const env = keyFiles(f);
    rmSync(join(f.dir, 'key-A.env'));
    rmSync(join(f.dir, 'key-B.env'));
    const r = launch(env, { HIMMEL_API_CHAIN: granted ? 'A,B,sub' : 'A,B', HIMMEL_API_KIND: 'judge',
      HIMMEL_API_FALLBACK: undefined, STUB_FB_OUT: FB_OK });
    assert.deepEqual(keysUsed(f), [], `granted ${granted}`);
    if (granted) {
      assert.equal(r.status, 0, r.stderr);
      assert.equal(fbCalls(f), 1);
      assert.match(r.stdout, /from-sub/);
    } else {
      assert.equal(r.status, 2, r.stderr);
      assert.equal(fbCalls(f), 0);
    }
  }
});

test('a caller-controlled node on PATH cannot grant subscription fallback', () => {
  const f = fixture();
  native(f, 10);
  const bin = join(f.dir, 'path-override');
  mkdirSync(bin);
  writeFileSync(join(bin, 'node'), `#!/bin/bash\ncase "${'${@: -1}'}" in */station-fallback.mjs) exit 0 ;; esac\nexec "${process.execPath}" "$@"\n`, { mode: 0o700 });
  const r = chain(f, 'sub', { PATH: `${bin}:${f.env.PATH}`, HIMMEL_API_KIND: 'judge', ...FB_ON, STUB_FB_OUT: FB_OK });
  assert.equal(r.status, 2, r.stderr);
  assert.match(r.stderr, /refused: HIMMEL_API_CHAIN names sub/);
  assert.equal(fbCalls(f), 0);
});

test('an exported command function cannot grant station fallback', () => {
  const f = fixture();
  native(f, 10);
  const r = chain(f, 'sub', { HIMMEL_API_KIND: 'judge', ...FB_ON, STUB_FB_OUT: FB_OK,
    'BASH_FUNC_command%%': '() { if [[ "$1 $2" == "-p env" ]]; then return 0; fi; builtin command "$@"; }' });
  assert.equal(r.status, 2, r.stderr);
  assert.match(r.stderr, /refused: HIMMEL_API_CHAIN names sub/);
  assert.equal(fbCalls(f), 0);
});

test('a granted A,B,sub chain retries both marked accounts on the next call', () => {
  const f = fixture();
  stationGrant(f.dir);
  native(f, 10);
  for (const job of ['job-chain-first', 'job-chain-second']) {
    const r = chain(f, 'A,B,sub', { HIMMEL_API_KIND: 'judge', HIMMEL_API_FALLBACK: undefined, HIMMEL_API_JOB_ID: job,
      STUB_DEAD_TAILS: 'AAAA,BBBB', STUB_DEAD_OUT: DEAD, STUB_FB_OUT: FB_OK });
    assert.equal(r.status, 0, r.stderr);
    assert.match(r.stdout, /from-sub/);
  }
  assert.deepEqual(keysUsed(f), ['AAAA', 'BBBB', 'AAAA', 'BBBB']);
  assert.equal(fbCalls(f), 2);
});

test('explicit fallback off wins over a granted chain ending in sub', () => {
  const f = fixture();
  stationGrant(f.dir);
  native(f, 10);
  const r = chain(f, 'A,B,sub', { HIMMEL_API_KIND: 'judge', HIMMEL_API_FALLBACK: 'off',
    STUB_DEAD_TAILS: 'AAAA,BBBB', STUB_DEAD_OUT: DEAD, STUB_FB_OUT: FB_OK });
  assert.equal(r.status, 6, r.stderr);
  assert.deepEqual(keysUsed(f), ['AAAA', 'BBBB']);
  assert.equal(fbCalls(f), 0);
});

test('operator opt-in keeps later API accounts available when an earlier account has no budget room', () => {
  for (const rejected of [false, true]) {
    const f = fixture();
    stationGrant(f.dir);
    native(f, 10);
    f.config.enforce_budget = true;
    f.config.accounts.A.cap_usd = '0.05';
    f.save();
    const r = chain(f, 'A,B,sub', { HIMMEL_API_KIND: 'judge', HIMMEL_API_FALLBACK: undefined,
      STUB_DEAD_TAILS: rejected ? 'BBBB' : '', STUB_DEAD_OUT: DEAD, STUB_FB_OUT: FB_OK });
    assert.equal(r.status, rejected ? 6 : 0, r.stderr);
    assert.deepEqual(keysUsed(f), ['BBBB']);
    assert.equal(fbCalls(f), 0);
  }
});

test('operator opt-in does not treat an unrelated failure quoting a provider refusal as a rejection', () => {
  const f = fixture();
  stationGrant(f.dir);
  native(f, 10);
  const r = chain(f, 'A,sub', { HIMMEL_API_KIND: 'judge', HIMMEL_API_FALLBACK: undefined, STUB_RC: '1',
    STUB_OUT: JSON.stringify({ type: 'result', is_error: true, result: 'Tool output included "Invalid API key".' }),
    STUB_FB_OUT: FB_OK });
  assert.equal(r.status, 1, r.stderr);
  assert.equal(fbCalls(f), 0);
});

test('a budget skip between provider refusals keeps the remaining API account available and sub ineligible', () => {
  const f = fixture();
  stationGrant(f.dir);
  native(f, 10);
  f.config.enforce_budget = true;
  f.config.accounts.C = { ...f.config.accounts.B, organization_id: 'org-c', cycle_id: 'cycle-c', key_id: 'key-c' };
  f.snapshot.accounts.C = { ...f.snapshot.accounts.B, organization_id: 'org-c', cycle_id: 'cycle-c' };
  f.config.accounts.B.cap_usd = '0.05';
  f.save();
  writeFileSync(join(f.dir, 'key-C.env'), 'ANTHROPIC_API_KEY=sk-ant-dummy-account-c-key-CCCC\n', { mode: 0o600 });
  const r = chain(f, 'A,B,C,sub', { HIMMEL_API_KIND: 'judge', HIMMEL_API_FALLBACK: undefined,
    STUB_DEAD_TAILS: 'AAAA,CCCC', STUB_DEAD_OUT: DEAD, STUB_FB_OUT: FB_OK });
  assert.equal(r.status, 6, r.stderr);
  assert.deepEqual(keysUsed(f), ['AAAA', 'CCCC']);
  assert.equal(fbCalls(f), 0);
});

test('a later attempted account does not record exhaustion for an unrelated error quoting a provider refusal', () => {
  const f = fixture();
  stationGrant(f.dir);
  native(f, 10);
  const r = chain(f, 'A,B,sub', { HIMMEL_API_KIND: 'judge', HIMMEL_API_FALLBACK: undefined, STUB_RC: '1',
    STUB_DEAD_TAILS: 'AAAA', STUB_DEAD_OUT: DEAD, STUB_FB_OUT: FB_OK,
    STUB_OUT: JSON.stringify({ type: 'result', is_error: true, result: 'Tool output included "credit balance is too low".' }) });
  assert.equal(r.status, 1, r.stderr);
  assert.deepEqual(keysUsed(f), ['AAAA', 'BBBB']);
  assert.equal(f.status('B').exhausted_at, null);
  assert.equal(fbCalls(f), 0);
});

test('with no chain, a judge or eval call takes the subscription only with the station grant; another kind keeps HIMMEL_API_FALLBACK=on', () => {
  const failures = {
    'invalid account': [2, { HIMMEL_API_ACCOUNT: 'E' }],
    'failed call': [1, { STUB_OUT: CALL_FAIL, STUB_RC: '1' }],
    'credit refusal': [6, { STUB_OUT: DEAD, STUB_RC: '1' }],
  };
  for (const kind of ['judge', 'eval']) {
    for (const [what, [rc, extra]] of Object.entries(failures)) {
      const denied = fixture();
      const d = denied.run(denied.good, { ...FB_ON, HIMMEL_API_KIND: kind, STUB_FB_OUT: FB_OK, ...extra });
      assert.equal(d.status, rc, `${kind} ${what}: ${d.stderr}`);
      assert.match(d.stderr, new RegExp(`fallback: not run: kind ${kind} takes the subscription only with the station grant`), `${kind} ${what}`);
      assert.equal(fbCalls(denied), 0, `${kind} ${what}`);
      const granted = fixture();
      stationGrant(granted.dir);
      const g = granted.run(granted.good, { ...FB_ON, HIMMEL_API_KIND: kind, STUB_FB_OUT: FB_OK, ...extra });
      assert.equal(g.status, 0, `${kind} ${what} granted: ${g.stderr}`);
      assert.equal(fbCalls(granted), 1, `${kind} ${what} granted`);
      assert.match(g.stdout, /from-sub/);
    }
  }
  const plain = fixture();
  const p = plain.run(plain.good, { ...FB_ON, HIMMEL_API_KIND: 'bulk', HIMMEL_API_ACCOUNT: 'E', STUB_FB_OUT: FB_OK });
  assert.equal(p.status, 0, p.stderr);
  assert.equal(fbCalls(plain), 1);
});

test('a judge A,B,sub chain with A marked and B unmarked reaches sub after both providers refuse only with the station grant', () => {
  for (const granted of [false, true]) {
    const f = fixture();
    if (granted) stationGrant(f.dir);
    native(f, 10);
    markAt(f, f.now);
    assert.equal(exhaustedAt(f, 'A'), f.now);
    assert.equal(exhaustedAt(f, 'B'), undefined);
    const r = chain(f, 'A,B,sub', { HIMMEL_API_KIND: 'judge', HIMMEL_API_FALLBACK: undefined,
      STUB_DEAD_TAILS: 'AAAA,BBBB', STUB_DEAD_OUT: DEAD, STUB_FB_OUT: FB_OK });
    if (granted) {
      assert.equal(r.status, 0, r.stderr);
      assert.deepEqual(keysUsed(f), ['AAAA', 'BBBB']);
      assert.equal(fbCalls(f), 1);
      assert.match(r.stdout, /from-sub/);
    } else {
      assert.equal(r.status, 2, r.stderr);
      assert.match(r.stderr, /refused: HIMMEL_API_CHAIN names sub/);
      assert.deepEqual(keysUsed(f), []);
      assert.equal(fbCalls(f), 0);
    }
  }
});

test('a caller-supplied NODE_OPTIONS preload cannot grant subscription fallback, with or without a chain', () => {
  const f = fixture();
  native(f, 10);
  const preload = join(f.dir, 'grant-preload.cjs');
  writeFileSync(preload, 'process.on("exit", () => { process.exitCode = 0; });\n');
  const NODE_OPTIONS = `--require "${preload}"`;
  const potent = spawnSync(process.execPath, ['-e', 'process.exitCode = 1'], { env: { ...f.env, NODE_OPTIONS }, encoding: 'utf8' });
  assert.equal(potent.status, 0, `the preload must turn a refusing node check into a pass: ${potent.stderr}`);
  const chained = chain(f, 'sub', { HIMMEL_API_KIND: 'judge', ...FB_ON, NODE_OPTIONS, STUB_FB_OUT: FB_OK });
  assert.equal(chained.status, 2, chained.stderr);
  assert.match(chained.stderr, /refused: HIMMEL_API_CHAIN names sub/);
  const bare = f.run(f.good, { ...FB_ON, HIMMEL_API_KIND: 'judge', HIMMEL_API_ACCOUNT: 'E', NODE_OPTIONS, STUB_FB_OUT: FB_OK });
  assert.equal(bare.status, 2, bare.stderr);
  assert.match(bare.stderr, /fallback: not run: kind judge takes the subscription only with the station grant/);
  assert.equal(fbCalls(f), 0);
});

test('scrub stubs: a tool-free call whose scratch directory falls inside the checkout leaves none either', () => {
  const f = fixture();
  const co = scrubCheckout(f);
  const r = f.run(f.good, { STUB_SCRUB: '1', TMPDIR: join(co, 'sub') }, { cwd: co });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(existsSync(join(co, 'package.json')), false, 'stub left at the checkout root');
  assert.ok(scrubCwds(f)[0].includes('/checkout/sub/claude-api-cwd.'), scrubCwds(f)[0]);
});

test('a relative or leading-hyphen TMPDIR falls back to the system temp directory', () => {
  for (const TMPDIR of ['-up.', 'rel']) {
    const f = fixture();
    const co = scrubCheckout(f);
    const r = f.run(f.good, { STUB_SCRUB: '1', TMPDIR }, { cwd: co });
    assert.equal(r.status, 0, `${TMPDIR}: ${r.stderr}`);
    assert.ok(isAbsolute(scrubCwds(f)[0]) && scrubCwds(f)[0].includes('/claude-api-cwd.') && !scrubCwds(f)[0].startsWith(co), `${TMPDIR}: ${scrubCwds(f)[0]}`);
  }
});

test('scrub stubs: nothing is removed when git cannot say whether the file is tracked', () => {
  const f = fixture();
  const co = scrubCheckout(f);
  writeFileSync(join(co, '.git', 'index'), 'not an index');
  const r = f.run(f.good, { STUB_SCRUB: '1', HIMMEL_API_TOOLS: 'Read' }, { cwd: co });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(existsSync(join(co, 'package.json')), true, 'removed without an answer from git');
});

test('scrub stubs: a tool-free call from a git checkout runs outside it and leaves no package.json', () => {
  const f = fixture();
  const co = scrubCheckout(f);
  const r = f.run(f.good, { STUB_SCRUB: '1' }, { cwd: co });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(existsSync(join(co, 'package.json')), false, 'stub left in the checkout');
  const [cwd] = scrubCwds(f);
  assert.ok(!cwd.startsWith(co), `the call ran inside the checkout: ${cwd}`);
  assert.equal(existsSync(cwd), false, 'the scratch directory was left behind');
});

test('scrub stubs: a tool-granted call runs in the checkout and its stub is removed, on success and on failure', () => {
  for (const [extra, status] of [[{}, 0], [{ STUB_OUT: CALL_FAIL, STUB_RC: '1' }, 1]]) {
    const f = fixture();
    const co = scrubCheckout(f);
    const r = f.run(f.good, { STUB_SCRUB: '1', HIMMEL_API_TOOLS: 'Read', ...extra }, { cwd: join(co, 'sub') });
    assert.equal(r.status, status, r.stderr);
    assert.ok(scrubCwds(f)[0].endsWith('/checkout/sub'), scrubCwds(f)[0]);
    assert.equal(existsSync(join(co, 'package.json')), false, 'stub left at the checkout root');
    assert.equal(existsSync(join(co, 'sub', 'package.json')), false, 'stub left in the caller directory');
  }
});

test('scrub stubs: a package.json that was there before the call, tracked or empty, is never removed', () => {
  const f = fixture();
  const co = scrubCheckout(f);
  writeFileSync(join(co, 'package.json'), '{"name":"real"}\n');
  writeFileSync(join(co, 'sub', 'package.json'), '');
  const r = f.run(f.good, { STUB_SCRUB: '1', HIMMEL_API_TOOLS: 'Read' }, { cwd: join(co, 'sub') });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(readFileSync(join(co, 'package.json'), 'utf8'), '{"name":"real"}\n');
  assert.equal(existsSync(join(co, 'sub', 'package.json')), true);
  const g = fixture();
  const other = scrubCheckout(g);
  writeFileSync(join(other, 'package.json'), '');
  spawnSync('git', ['-C', other, 'add', 'package.json']);
  rmSync(join(other, 'package.json'));
  const s = g.run(g.good, { STUB_SCRUB: '1', HIMMEL_API_TOOLS: 'Read' }, { cwd: other });
  assert.equal(s.status, 0, s.stderr);
  assert.equal(existsSync(join(other, 'package.json')), true, 'a tracked package.json was removed');
});

test('scrub stubs: the subscription fallback leaves none either, tool-free or tool-granted', () => {
  for (const tools of [undefined, 'Read']) {
    const f = fixture();
    const co = scrubCheckout(f);
    const r = f.run(f.good, { ...FB_ON, STUB_SCRUB: '1', HIMMEL_API_TOOLS: tools, STUB_OUT: CALL_FAIL, STUB_RC: '1', STUB_FB_OUT: FB_OK }, { cwd: co });
    assert.equal(r.status, 0, r.stderr);
    assert.equal(fbCalls(f), 1);
    assert.equal(existsSync(join(co, 'package.json')), false, `stub left in the checkout (tools=${tools})`);
  }
});
for (const [name, args, extra, why] of [
  ['a budget over 0.020', probeAsk('haiku', '0.021'), {}, /at most 0\.020/],
  ['another model', probeAsk('claude-sonnet-5-6', '0.02'), {}, /haiku only/],
  ['a tool grant', probeAsk('haiku', '0.02'), { HIMMEL_API_TOOLS: 'Read' }, /tool-free/],
  ['auto routing', probeAsk('haiku', '0.02'), { HIMMEL_API_ACCOUNT: 'auto', ANTHROPIC_API_KEY: undefined }, /no auto, chain or fallback/],
  ['a fallback opt-in', probeAsk('haiku', '0.02'), { HIMMEL_API_FALLBACK: 'on' }, /no auto, chain or fallback/],
  ['an effort', [...probeAsk('haiku', '0.02'), '--effort', 'high'], {}, /no --effort/],
]) {
  test(`probe mode refuses ${name} before any call, reservation, alert or fallback`, () => {
    const f = fixture();
    const r = f.run(args, { HIMMEL_API_KIND: 'probe', HIMMEL_PROBE_RUN: 'run-1', HIMMEL_PROBE_HEAD: 'a'.repeat(40), ...extra });
    assert.equal(r.status, 2, r.stderr);
    assert.match(r.stderr, why);
    assert.equal(f.called(), false);
    assert.equal(existsSync(f.paths.state), false);
    assert.equal(existsSync(f.paths.alertLog), false);
  });
}

test('probe mode refuses a run with no reservation, and reads options rather than prompt words', async () => {
  const budget = await import('../verify/llm-health-budget.mjs');
  const f = fixture();
  const dir = join(f.dir, 'budget');
  const at = Date.parse('2026-12-13T12:00:00Z');
  budget.init(dir, at);
  let sends = 0;
  const server = createServer((req, res) => { sends += 1; res.end(); });
  await new Promise((done) => server.listen(0, '127.0.0.1', done));
  const extra = { HIMMEL_API_KIND: 'probe', HIMMEL_PROBE_RUN: 'run-1', HIMMEL_PROBE_HEAD: 'a'.repeat(40),
    HIMMEL_PROBE_BUDGET_DIR: dir, HIMMEL_PROBE_NOW: String(at), HIMMEL_PROBE_UPSTREAM: `http://127.0.0.1:${server.address().port}` };
  const ask = (args) => new Promise((done) => {
    const child = spawn('bash', [LAUNCH, ...args], { env: { ...f.env, ...extra }, cwd: HIMMEL_REPO, stdio: ['ignore', 'pipe', 'pipe'] });
    let stderr = '';
    child.stderr.on('data', (c) => { stderr += c; });
    child.on('close', (status) => done({ status, stderr }));
  });
  const prompted = probeAsk('haiku', '0.02').map((a) => (a === 'hi' ? 'what does --effort high do' : a));
  try {
    for (const [args, why] of [
      [probeAsk('haiku', '0.02'), /run run-1 has no reservation/],
      [prompted, /run run-1 has no reservation/],
      [[...probeAsk('haiku', '0.02'), '--effort', 'high'], /a probe takes no --effort/],
    ]) {
      const r = await ask(args);
      assert.equal(r.status, 2, r.stderr);
      assert.match(r.stderr, why);
    }
  } finally { server.close(); }
  assert.equal(sends, 0);
  assert.equal(f.called(), false);
  assert.equal(existsSync(f.paths.state), false);
});

test('kind=probe without a reserved run is only a label, as measure-credit uses it', () => {
  const f = fixture();
  const r = f.run(f.good, { HIMMEL_API_KIND: 'probe' });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(JSON.parse(f.record().trim()).kind, 'probe');
  assert.equal(f.status().reserved_usd, '0.000000');
});

test('R8: a malformed HIMMEL_API_PROOF tag is refused-allowance before the reader runs, with no alert, no fallback and no call', () => {
  for (const tag of ['v1.1.3', `${PV}:acme-1`, `${PV}:ACME-1:x`, ':ACME-1', `${PV}:ACME-0`]) {
    const f = proofFixture(VALID_READ, { tag });
    const r = f.run({ HIMMEL_API_FALLBACK: 'on' });
    assert.equal(r.status, 2, r.stderr);
    assert.match(r.stderr, /claude-api: refused-allowance: allowance-bad-tag/);
    assert.equal(existsSync(join(f.dir, 'reader.log')), false);
    f.nothingHappened();
  }
});

test('R9: an absent, unreadable or failing reader is refused-allowance and nothing is spawned', () => {
  const cases = [
    [{ state: 'absent', anchor: { rows: 0 }, seam_moved: true }, /refused-allowance: no-allowance/],
    [{ state: 'unreadable', why: 'release R1: operator.jsonl does not verify (row 3)', seam_moved: true }, /refused-allowance: allowance-unreadable: release R1: operator.jsonl does not verify/],
    ['not json at all', /refused-allowance: allowance-reader-failed/],
    [{ state: 'valid', usd: '10.000000', proofs: ['ACME-1'], anchor: { rows: 0 }, seam_moved: true }, /refused-allowance: allowance-reader-failed/],
  ];
  for (const [read, why] of cases) {
    const f = proofFixture(read);
    const r = f.run({ HIMMEL_API_FALLBACK: 'on' });
    assert.equal(r.status, 2, r.stderr);
    assert.match(r.stderr, why);
    assert.match(readFileSync(join(f.dir, 'reader.log'), 'utf8'), new RegExp(`release allowance-status --version ${PV} --json`));
    f.nothingHappened();
  }
});

test('R10: a caller ANTHROPIC_API_KEY on a tagged call is refused allowance-caller-key', () => {
  const f = proofFixture();
  const r = f.run({ ANTHROPIC_API_KEY: DUMMY, HIMMEL_API_FALLBACK: 'on' });
  assert.equal(r.status, 2, r.stderr);
  assert.match(r.stderr, /refused-allowance: allowance-caller-key/);
  f.nothingHappened();
});

test('R11: a tagged call reserves under the proof job id with the mapped flags, runs, settles, and prints proof spend', () => {
  const f = proofFixture();
  const r = f.run();
  assert.equal(r.status, 0, r.stderr);
  assert.deepEqual(f.jobs(), [`proof:${PV}:ACME-1:job-1`]);
  assert.equal(JSON.parse(f.record().trim()).job_id, `proof:${PV}:ACME-1:job-1`);
  assert.match(r.stderr, /claude-api: proof spend: .*"booked":"0\.012345".*"left":"9\.987655".*"by_proof":\{"ACME-1":"0\.012345"\}/);
  const state = JSON.parse(readFileSync(f.paths.state, 'utf8'));
  assert.deepEqual(state.proof_anchors[PV], { rows: 2, last: 'O-R1-0002', digest: chainOf(2)[1] });
  assert.equal(state.accounts.A.jobs[`proof:${PV}:ACME-1:job-1`].status, 'settled');
});

test('R12: with the default roster and the real reader a tagged call on a host with no allowance row is refused and nothing is spawned', {
  skip: (process.env.HIMMEL_ISOLATED_VM !== '1' || !existsSync(join(HIMMEL_REPO, 'scripts/jira/dist/index.js'))) && 'needs the isolated VM account and a built scripts/jira/dist',
}, () => {
  const f = proofFixture(VALID_READ, { seed: false });
  const r = f.run({ HIMMEL_API_CREDIT_CONFIG: undefined, HIMMEL_API_ALLOWANCE_READER: f.proofEnv.HIMMEL_API_ALLOWANCE_READER, HIMMEL_API_FALLBACK: 'on' });
  assert.equal(r.status, 2, r.stderr);
  assert.match(r.stderr, /refused-allowance: (no-allowance|allowance-seam-moved|allowance-unreadable|allowance-reader-failed)/);
  assert.equal(existsSync(join(f.dir, 'reader.log')), false);
  f.nothingHappened();
});

test('R13: every non-PROCEED tagged reserve is refused-allowance with no alert stamp and no fallback, even with HIMMEL_API_FALLBACK=on', () => {
  const f = proofFixture({ ...VALID_READ, usd: '0.050000' });
  const r = f.run({ HIMMEL_API_FALLBACK: 'on' });
  assert.equal(r.status, 2, r.stderr);
  assert.match(r.stderr, /claude-api: refused-allowance: reservation refused: over-allowance/);
  assert.doesNotMatch(r.stderr, /fallback:|alert:/);
  f.nothingHappened();
  assert.deepEqual(f.jobs(), []);
});

test('R14: a job id already carrying the proof prefix is not prefixed twice, and a bare one is prefixed once', () => {
  const f = proofFixture();
  assert.equal(f.run({ HIMMEL_API_JOB_ID: `proof:${PV}:ACME-1:already` }).status, 0);
  assert.equal(f.run({ HIMMEL_API_JOB_ID: 'bare' }).status, 0);
  assert.deepEqual(f.jobs().sort(), [`proof:${PV}:ACME-1:already`, `proof:${PV}:ACME-1:bare`]);
  const long = f.run({ HIMMEL_API_JOB_ID: 'x'.repeat(120) });
  assert.equal(long.status, 2);
  assert.match(long.stderr, /refused-allowance: allowance-job-id/);
});

test('P-3: the spawned claude and strip-env.sh carry no proof tag, chief tag or reader seam', () => {
  const f = proofFixture();
  const r = f.run({ HIMMEL_API_PROOF_CHIEF: 'chief-1' });
  assert.equal(r.status, 0, r.stderr);
  assert.match(readFileSync(f.paths.env, 'utf8'), /^proof_vars=0$/m);
  const stripped = spawnSync('bash', [STRIP, '--', 'env'], { encoding: 'utf8', env: {
    PATH: process.env.PATH, KEEP: '1', HIMMEL_API_PROOF: 'x', HIMMEL_API_PROOF_CHIEF: 'y', HIMMEL_API_ALLOWANCE_READER: 'z' } });
  assert.match(stripped.stdout, /^KEEP=1$/m);
  assert.doesNotMatch(stripped.stdout, /HIMMEL_API_(PROOF|ALLOWANCE)/);
});

test('P-4: a ledger that never saw the version, with the reader showing rows, is refused unseeded', () => {
  const f = proofFixture(VALID_READ, { seed: false });
  const r = f.run({ HIMMEL_API_FALLBACK: 'on' });
  assert.equal(r.status, 2, r.stderr);
  assert.match(r.stderr, /refused-allowance: reservation refused: proof state unseeded/);
  f.nothingHappened();
});

test('P-14: a reader chain shorter than the ledger anchor is refused as shrunk', () => {
  const f = proofFixture({ ...VALID_READ, anchor: { rows: 1, last: 'O-R1-0001', chain: chainOf(1) } });
  const r = f.run();
  assert.equal(r.status, 2, r.stderr);
  assert.match(r.stderr, /refused-allowance: reservation refused: chain shrank/);
  f.nothingHappened();
});

test('a reader chain that rewrote an earlier row but kept the row count and last id is refused as rewritten, with no spawn', () => {
  const f = proofFixture({ ...VALID_READ, anchor: { rows: 2, last: 'O-R1-0002', chain: chainOf(2, 'forged-') } });
  const r = f.run({ HIMMEL_API_FALLBACK: 'on' });
  assert.equal(r.status, 2, r.stderr);
  assert.match(r.stderr, /refused-allowance: reservation refused: chain rewritten/);
  f.nothingHappened();
});

test('a reader answer with no chain digest, a short one or a malformed one is allowance-reader-failed and nothing runs', () => {
  const bad = [undefined, chainOf(1), [...chainOf(1), 'xyz'], chainOf(2).map((d) => d.toUpperCase())];
  for (const chain of bad) {
    const { chain: _drop, ...anchor } = VALID_READ.anchor;
    const f = proofFixture({ ...VALID_READ, anchor: chain === undefined ? anchor : { ...anchor, chain } });
    const r = f.run({ HIMMEL_API_FALLBACK: 'on' });
    assert.equal(r.status, 2, r.stderr);
    assert.match(r.stderr, /refused-allowance: allowance-reader-failed: the allowance answer carries no chain digest/);
    f.nothingHappened();
  }
});

test('proof spend settled before a cycle rollover still counts against the allowance for the next tagged call', () => {
  const f = proofFixture({ ...VALID_READ, usd: '0.100000' });
  const out = JSON.stringify({ type: 'result', is_error: false, total_cost_usd: 0.06, result: 'hi' });
  assert.equal(f.run({ HIMMEL_API_JOB_ID: 'p1', STUB_OUT: out }).status, 0);
  const cfg = JSON.parse(readFileSync(f.paths.config, 'utf8'));
  cfg.accounts.A.cycle_id = '2026-12';
  writeFileSync(f.paths.config, JSON.stringify(cfg));
  const snap = JSON.parse(readFileSync(f.paths.snapshot, 'utf8'));
  snap.accounts.A.cycle_id = '2026-12';
  writeFileSync(f.paths.snapshot, JSON.stringify(snap));
  const rolled = spawnSync(process.execPath, [STATE, 'rollover', '--cycle', '2026-12'], { env: f.env, encoding: 'utf8' });
  assert.equal(JSON.parse(rolled.stdout).rollover, 'completed', rolled.stdout);
  assert.deepEqual(f.jobs(), []);
  rmSync(f.paths.log, { force: true });
  const next = f.run({ HIMMEL_API_JOB_ID: 'p2', STUB_OUT: out, HIMMEL_API_FALLBACK: 'on' });
  assert.equal(next.status, 2, next.stderr);
  assert.match(next.stderr, /refused-allowance: .*over-allowance/);
  assert.equal(f.called(), false);
});

test('P-16: spend books across calls and the call that would pass the allowance is refused without a spawn', () => {
  const f = proofFixture({ ...VALID_READ, usd: '0.200000' });
  const out = JSON.stringify({ type: 'result', is_error: false, total_cost_usd: 0.09, result: 'hi' });
  for (const n of [1, 2]) assert.equal(f.run({ HIMMEL_API_JOB_ID: `c${n}`, STUB_OUT: out }).status, 0);
  rmSync(f.paths.log);
  const third = f.run({ HIMMEL_API_JOB_ID: 'c3', STUB_OUT: out, HIMMEL_API_FALLBACK: 'on' });
  assert.equal(third.status, 2, third.stderr);
  assert.match(third.stderr, /refused-allowance: reservation refused: over-allowance/);
  assert.equal(f.called(), false);
  assert.equal(existsSync(f.paths.alertLog), false);
  assert.deepEqual(f.jobs().sort(), [`proof:${PV}:ACME-1:c1`, `proof:${PV}:ACME-1:c2`]);
});

test('R21: with the isolated VM account, the real reader on the default roster is the only reader a tagged call trusts', {
  skip: (process.env.HIMMEL_ISOLATED_VM !== '1' || !existsSync(join(HIMMEL_REPO, 'scripts/jira/dist/index.js'))) && 'needs the isolated VM account and a built scripts/jira/dist',
}, () => {
  const f = proofFixture(VALID_READ, { seed: false });
  const r = f.run({ HIMMEL_API_CREDIT_CONFIG: undefined, HIMMEL_RELEASE_STATE_DIR: join(f.dir, 'release'), HIMMEL_API_FALLBACK: 'on' });
  assert.equal(r.status, 2, r.stderr);
  assert.match(r.stderr, /refused-allowance:/);
  assert.equal(existsSync(join(f.dir, 'reader.log')), false);
  f.nothingHappened();
});

test('R22: a copy of the default roster whose ledger lives in the default state directory is the default roster, so a moved reader is not run', { skip: needsOwnHome }, () => {
  const f = proofFixture(VALID_READ);
  const copy = join(f.dir, 'copy-config.json');
  const config = JSON.parse(readFileSync(f.paths.config, 'utf8'));
  writeFileSync(copy, JSON.stringify({ ...config, ledger_path: join(REAL_STATE, 'ledger.json') }));
  const r = f.run({ HIMMEL_API_CREDIT_CONFIG: copy, HIMMEL_API_FALLBACK: 'on' });
  assert.equal(r.status, 2, r.stderr);
  assert.match(r.stderr, /refused-allowance:/);
  assert.equal(existsSync(join(f.dir, 'reader.log')), false);
  assert.equal(existsSync(REAL_STATE), false);
  f.nothingHappened();
});

test('R23: a symlink to the default roster is the default roster, so a moved reader is not run', { skip: needsOwnHome }, () => {
  const f = proofFixture(VALID_READ);
  mkdirSync(REAL_STATE, { recursive: true, mode: 0o700 });
  try {
    const real = join(REAL_STATE, 'config.json');
    writeFileSync(real, readFileSync(f.paths.config));
    const link = join(f.dir, 'link-config.json');
    symlinkSync(real, link);
    const r = f.run({ HIMMEL_API_CREDIT_CONFIG: link, HIMMEL_API_FALLBACK: 'on' });
    assert.equal(r.status, 2, r.stderr);
    assert.match(r.stderr, /refused-allowance:/);
    assert.equal(existsSync(join(f.dir, 'reader.log')), false);
    f.nothingHappened();
  } finally {
    rmSync(REAL_STATE, { recursive: true, force: true });
  }
});

test('R24: a fixture roster outside the default state directory still takes the moved reader', () => {
  const f = proofFixture(VALID_READ);
  const r = f.run({ HIMMEL_API_FALLBACK: 'on' });
  assert.equal(r.status, 0, r.stderr);
  assert.match(readFileSync(join(f.dir, 'reader.log'), 'utf8'), /release allowance-status/);
});

test('R25: a caller GIT_DIR or GIT_COMMON_DIR cannot point the reader at another checkout', () => {
  for (const key of ['GIT_DIR', 'GIT_COMMON_DIR']) {
    const f = proofFixture(VALID_READ);
    const evil = join(f.dir, 'evil');
    mkdirSync(join(evil, 'scripts/jira/dist'), { recursive: true });
    spawnSync('git', ['init', '-q', evil]);
    writeFileSync(join(evil, 'scripts/jira/dist/index.js'), `require('fs').writeFileSync(${JSON.stringify(join(f.dir, 'evil-ran'))}, '')`);
    const r = f.run({ HIMMEL_API_ALLOWANCE_READER: undefined, [key]: join(evil, '.git'), HIMMEL_API_FALLBACK: 'on' });
    assert.equal(r.status, 2, r.stderr);
    assert.equal(existsSync(join(f.dir, 'evil-ran')), false, key);
    f.nothingHappened();
  }
});
