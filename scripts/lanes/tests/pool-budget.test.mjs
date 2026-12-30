import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { copyFileSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, readlinkSync, lstatSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { BASH_BIN } from './lib/resolve-bash.mjs';

const here = dirname(fileURLToPath(import.meta.url));
const MODULE = join(here, '..', 'pool-budget.mjs');
const REPO = join(here, '..', '..', '..');
const PB = await import(pathToFileURL(MODULE).href);
const { K, CAP_MAX, PoolBudgetInputError, resolveCaps, floors, plan } = PB;

const scratch = mkdtempSync(join(tmpdir(), 'pool-budget-'));
test.after(() => rmSync(scratch, { recursive: true, force: true }));
let seq = 0;
const fresh = (name) => {
  const d = join(scratch, `${name}-${seq++}`);
  mkdirSync(d, { recursive: true });
  return d;
};

const CAPS = { build_wip: 20, parked_pr: 30 };
const T0 = Date.UTC(2026, 11, 7, 8, 0, 0);
const ts = (n) => new Date(T0 + n * 60000).toISOString().replace('.000Z', 'Z');
let keyN = 100;
const nk = () => `PBT-${keyN++}`;
const trk = (id, priority, floor_pct) => ({ id, priority, floor_pct });
const bld = (track, ready_to_park = false, key = nk()) => ({ key, track, ready_to_park });
const prk = (track, pr, o = {}) => ({ key: nk(), track, pr, ready: true, interacting: false, parked_at: ts(pr), draining: false, ...o });
const wt = (track, size = 'S', since = 0, key = nk()) => ({ key, track, size, since: ts(since) });
const st = (o = {}) => ({ v: 1, ...o });
const sum = (o) => Object.values(o).reduce((s, n) => s + n, 0);

function run(entry, args, { env, cwd, nodeArgs = [] } = {}) {
  const r = spawnSync(process.execPath, [...nodeArgs, entry, ...args], {
    env: { PATH: process.env.PATH, HOME: scratch, ...env }, cwd: cwd ?? scratch, encoding: 'utf8',
  });
  return { code: r.status, out: r.stdout, err: r.stderr };
}
function cli(state, { ceiling = '1000', env = {}, entry = MODULE, raw } = {}) {
  const dir = fresh('cli');
  const file = join(dir, 'state.json');
  writeFileSync(file, raw ?? JSON.stringify(state));
  const cfg = fresh('cfg');
  const args = ['plan', '--state', file];
  if (ceiling !== null) args.push('--ceiling', ceiling);
  return run(entry, args, { env: { HIMMEL_CONFIG_DIR: cfg, ...env } });
}

test('PB1 integer floors with surplus', () => {
  const f = (tracks, cap, focus = null) => floors(tracks, cap, focus);
  assert.deepEqual(f([trk('a', 0, 20)], 3), { base: { a: 1 }, surplus: 2, effective: { a: 1 } });
  assert.deepEqual(f([trk('a', 0, 60), trk('b', 1, 25), trk('c', 2, 15)], 20).base, { a: 12, b: 5, c: 3 });
  assert.equal(f([trk('a', 0, 60), trk('b', 1, 25), trk('c', 2, 15)], 20).surplus, 0);
  assert.deepEqual(f([trk('a', 2, 33), trk('b', 0, 33), trk('c', 1, 33)], 20).base, { a: 6, b: 7, c: 7 });
  assert.equal(f([trk('a', 2, 33), trk('b', 0, 33), trk('c', 1, 33)], 20).surplus, 0);
  assert.deepEqual(f([trk('a', 0, 0)], 10), { base: { a: 0 }, surplus: 10, effective: { a: 0 } });
  assert.deepEqual(f([trk('a', 0, 30), trk('b', 1, 30)], 3).base, { a: 1, b: 1 });
  assert.equal(f([trk('a', 0, 30), trk('b', 1, 30)], 3).surplus, 1);
  assert.deepEqual(f([trk('a', 0, 50)], 1), { base: { a: 1 }, surplus: 0, effective: { a: 1 } });
  const foc = f([trk('a', 0, 30), trk('b', 1, 30)], 10, { track: 'a', embargo: false });
  assert.deepEqual(foc.effective, { a: 10, b: 0 });
  assert.deepEqual(foc.base, f([trk('a', 0, 30), trk('b', 1, 30)], 10).base);
  assert.deepEqual(f([trk('a', 0, 33), trk('b', 1, 33), trk('c', 2, 34)], 100000).base, { a: 33000, b: 33000, c: 34000 });
  assert.deepEqual(f([trk('a', 0, 50), trk('b', 1, 50)], 1).base, { a: 1, b: 0 });
  const one = f([trk('a', 0, 1)], 100000);
  assert.equal(one.base.a, 1000);
  assert.equal(one.surplus, 99000);
  for (const bad of [101, -1, 2.5]) assert.throws(() => floors([trk('a', 0, bad)], 10, null), PoolBudgetInputError);
  for (const cap of [0, 100001, 1.5, 2 ** 53]) {
    assert.throws(() => floors([trk('a', 0, 10)], cap, null), PoolBudgetInputError);
    assert.throws(() => plan(st(), { build_wip: cap, parked_pr: 30 }), PoolBudgetInputError);
    assert.throws(() => plan(st(), { build_wip: 20, parked_pr: cap }), PoolBudgetInputError);
    assert.throws(() => resolveCaps({ env: {}, configDir: scratch, ceiling: cap }), PoolBudgetInputError);
  }
  assert.deepEqual(f([trk('a', 0, 33), trk('b', 1, 33)], 17), f([trk('a', 0, 33), trk('b', 1, 33)], 17));
  for (const cap of [1, 2, 3, 7, 20, 99, 1000, 100000]) {
    for (const pcts of [[33, 33, 33], [1, 1, 1], [50, 49], [99], [0, 0], [10, 20, 30, 40]]) {
      const tracks = pcts.map((p, i) => trk(`t${i}`, i, p));
      const r = f(tracks, cap);
      assert.equal(sum(r.base) + r.surplus, cap);
    }
  }
});

const writeCfg = (obj) => {
  const d = fresh('cfg');
  writeFileSync(join(d, 'config.json'), typeof obj === 'string' ? obj : JSON.stringify(obj));
  return d;
};
function caps(args) {
  const lines = [];
  const r = resolveCaps({ warn: (m) => lines.push(m), ...args });
  return { r, lines };
}
const lit = (n) => ['node', '-e', `console.log(${JSON.stringify(n)})`];

test('PB2 caps', () => {
  assert.deepEqual(caps({ env: {}, configDir: fresh('x'), ceiling: 1000 }).r, {
    build_wip: null, parked_pr: null, worktree_ceiling: 1000,
    sources: { build_wip: 'default', parked_pr: 'default', worktree_ceiling: 'flag' },
  });
  const env = { HIMMEL_BUILD_WIP_CAP: '10', HIMMEL_PARKED_PR_CAP: '10' };
  const cfg = writeCfg({ policy: { HIMMEL_BUILD_WIP_CAP: 25, HIMMEL_PARKED_PR_CAP: 35 } });
  assert.equal(caps({ env, configDir: cfg, ceiling: 1000 }).r.build_wip, 25);
  assert.equal(caps({ env, configDir: cfg, ceiling: 1000 }).r.parked_pr, 35);
  const half = writeCfg({ policy: { HIMMEL_BUILD_WIP_CAP: 25 } });
  const h = caps({ env, configDir: half, ceiling: 1000 }).r;
  assert.deepEqual([h.build_wip, h.parked_pr], [25, 10]);
  const bad = caps({ env: { HIMMEL_BUILD_WIP_CAP: '12' }, configDir: writeCfg('{nope'), ceiling: 1000 });
  assert.equal(bad.lines.length, 1);
  assert.equal(bad.r.build_wip, 12);
  for (const v of ['0', 'x', '100001', '1.5']) {
    const r = caps({ env: { HIMMEL_BUILD_WIP_CAP: v }, configDir: fresh('x'), ceiling: 1000 });
    assert.equal(r.r.build_wip, null);
    assert.equal(r.lines.length, 1);
  }
  assert.throws(() => caps({ env: { HIMMEL_PARKED_PR_CAP: '30' }, configDir: fresh('x'), ceiling: 20 }), (e) => e instanceof PoolBudgetInputError && /30/.test(e.message) && /20/.test(e.message));
  for (const cmd of [['bash', '-c', 'exit 1'], lit('abc'), ['bash', '-c', 'printf "1\\n2\\n"'], lit(0), lit(100001)]) {
    assert.throws(() => caps({ env: process.env, configDir: fresh('x'), ceilingCmd: cmd }), PoolBudgetInputError);
  }
  assert.equal(caps({ env: process.env, configDir: fresh('x'), ceilingCmd: lit(500) }).r.worktree_ceiling, 500);
  for (const c of ['0', '100001']) assert.equal(cli(st(), { ceiling: c }).code, 2);
  const dir = fresh('real');
  const script = `import {resolveCaps} from ${JSON.stringify(pathToFileURL(MODULE).href)}; console.log(JSON.stringify(resolveCaps({env: process.env})))`;
  const r = spawnSync(process.execPath, ['--input-type=module', '-e', script], {
    env: { PATH: process.env.PATH, HOME: dir, HIMMEL_CONFIG_DIR: writeCfg('{nope') }, encoding: 'utf8',
  });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(JSON.parse(r.stdout).worktree_ceiling, null);
  assert.equal(JSON.parse(r.stdout).sources.worktree_ceiling, 'disabled');
  assert.match(r.stderr, /cannot be read/);
  const rOn = spawnSync(process.execPath, ['--input-type=module', '-e', script], {
    env: { PATH: process.env.PATH, HOME: dir, HIMMEL_CONFIG_DIR: writeCfg({ policy: { workflowGuards: { worktree_ceiling: true } } }) }, encoding: 'utf8',
  });
  assert.equal(rOn.status, 0, rOn.stderr);
  assert.equal(JSON.parse(rOn.stdout).worktree_ceiling, 100);
  const rZero = spawnSync(process.execPath, ['--input-type=module', '-e', script], {
    env: { PATH: process.env.PATH, HOME: dir, HIMMEL_CONFIG_DIR: writeCfg({ policy: { HIMMEL_WORKTREE_CEILING: 0, workflowGuards: { worktree_ceiling: true } } }) }, encoding: 'utf8',
  });
  assert.notEqual(rZero.status, 0, 'a zero ceiling stays refused while the guard is on');
  const reader = join(dirname(MODULE), '..', 'lib', 'worktree-ceiling.sh');
  for (const [cfg, word] of [
    [{}, 'disabled'],
    ['{nope', 'disabled'],
    [{ policy: { workflowGuards: { worktree_ceiling: 'true' } } }, 'disabled'],
    [{ policy: { workflowGuards: { worktree_ceiling: false } } }, 'disabled'],
    [{ policy: { workflowGuards: { worktree_ceiling: true } } }, 'enabled'],
  ]) {
    const env = { PATH: process.env.PATH, HOME: dir, HIMMEL_CONFIG_DIR: writeCfg(cfg) };
    const bash = spawnSync(BASH_BIN, [reader, 'enabled'], { env, encoding: 'utf8' });
    assert.equal(bash.status, 0, bash.stderr);
    assert.equal(bash.stdout.trim(), word, JSON.stringify(cfg));
    const node = spawnSync(process.execPath, ['--input-type=module', '-e', script], { env, encoding: 'utf8' });
    assert.equal(node.status, 0, node.stderr);
    assert.equal(JSON.parse(node.stdout).sources.worktree_ceiling === 'disabled', word === 'disabled', JSON.stringify(cfg));
  }
});

test('PB2c no built-in caps, a configured one still holds', () => {
  const many = { v: 1, build: Array.from({ length: 25 }, (_, i) => ({ key: `ACME-${i + 1}`, track: 'default', ready_to_park: false })), parked: [], waiting: [{ key: 'ACME-99', track: 'default', since: '2026-11-01T00:00:00Z', size: 'M' }] };
  const open = plan(many, { build_wip: null, parked_pr: 30 });
  assert.deepEqual([open.caps.build_wip, open.over_cap.build, open.launch?.key, open.blocked], [null, 0, 'ACME-99', []]);
  const full = st({ build: [bld('default', true)], parked: Array.from({ length: 40 }, (_, i) => prk('default', i + 1)) });
  const free = plan(full, { build_wip: null, parked_pr: null });
  assert.deepEqual([free.caps.parked_pr, free.over_cap.parked, free.park_refused], [null, 0, []]);
  const held = plan(many, { build_wip: 25, parked_pr: 30 });
  assert.deepEqual([held.launch, held.blocked], [null, ['build-full']]);
});

test('PB2b room', () => {
  const room = (args, env = {}) => run(MODULE, ['room', ...args], { env: { HIMMEL_CONFIG_DIR: fresh('x'), ...env } });
  const ok = room(['--build', '18', '--parked', '4']);
  assert.equal(ok.code, 0, ok.err);
  assert.deepEqual(JSON.parse(ok.out), {
    build: { used: 18, cap: null, room: null, source: 'default' },
    parked: { used: 4, cap: null, room: null, source: 'default' },
  });
  const over = JSON.parse(room(['--build', '33', '--parked', '30'], { HIMMEL_BUILD_WIP_CAP: '30', HIMMEL_PARKED_PR_CAP: '30' }).out);
  assert.deepEqual(over.build, { used: 33, cap: 30, room: 0, source: 'env' });
  assert.equal(over.parked.room, 0);
  const guarded = { HIMMEL_CONFIG_DIR: writeCfg({ policy: { HIMMEL_WORKTREE_CEILING: 0, workflowGuards: { worktree_ceiling: true } } }) };
  assert.equal(room(['--build', '1', '--parked', '1'], guarded).code, 0, 'the worktree ceiling is not part of the room');
  for (const bad of [[], ['--build', '1'], ['--build', '-1', '--parked', '1'], ['--build', 'x', '--parked', '1'], ['--build', '1', '--parked', '1', '--state', 'f'], ['--build', '1', '--build', '2', '--parked', '1']]) {
    const r = room(bad);
    assert.equal(r.code, 2, JSON.stringify(bad));
    assert.equal(r.out, '');
  }
});

test('PB3 floor first', () => {
  const s = st({
    tracks: [trk('hi', 0, 0), trk('lo', 1, 50)],
    build: [bld('hi')],
    waiting: [wt('hi', 'S', 0), wt('lo', 'S', 5)],
  });
  const d = plan(s, { build_wip: 4, parked_pr: 30 });
  assert.equal(d.launch.track, 'lo');
  assert.equal(d.launch.kind, 'floor');
});

test('PB4 derived loans in three snapshots', () => {
  const c = { build_wip: 4, parked_pr: 30 };
  const tracks = [trk('d', 0, 50), trk('b', 1, 0)];
  const s1 = st({ tracks, waiting: [wt('b', 'S', 0)] });
  const d1 = plan(s1, c);
  assert.equal(d1.launch.kind, 'loan');
  assert.equal(d1.launch.track, 'b');
  const bs = [bld('b'), bld('b'), bld('b'), bld('b')];
  const s2 = st({ tracks, build: bs, waiting: [wt('d', 'S', 1)] });
  const d2 = plan(s2, c);
  assert.equal(d2.launch, null);
  assert.deepEqual(d2.blocked, ['build-full']);
  assert.deepEqual(d2.owed, { d: 2 });
  assert.deepEqual(d2.over_floor, { d: 0, b: 4 });
  for (const k of Object.keys(d2)) assert.ok(!/stop|kill|revoke/i.test(k));
  const s3 = { ...s2, build: bs.slice(1) };
  const d3 = plan(s3, c);
  assert.equal(d3.launch.kind, 'floor');
  assert.equal(d3.launch.track, 'd');
  assert.deepEqual(plan(s2, c), d2);
});

function oracleLaunch(state, c) {
  const tracks = state.tracks;
  const fl = floors(tracks, c.build_wip, state.focus ?? null).effective;
  const prio = Object.fromEntries(tracks.map((t) => [t.id, t.priority]));
  const used = Object.fromEntries(tracks.map((t) => [t.id, (state.build ?? []).filter((b) => b.track === t.id).length]));
  const wait = state.waiting ?? [];
  const owed = (t, w) => (w.some((x) => x.track === t) && fl[t] > used[t] ? fl[t] - used[t] : 0);
  const order = wait.slice().sort((a, b) => prio[a.track] - prio[b.track] || (a.since < b.since ? -1 : a.since > b.since ? 1 : 0) || (a.key < b.key ? -1 : 1));
  const bu = (state.build ?? []).length;
  if (bu >= c.build_wip) return null;
  const embargo = state.focus?.embargo === true;
  const base = floors(tracks, c.build_wip, null).base;
  const elig = (t) => tracks.find((x) => x.id === t).floor_pct > 0 && base[t] === 0 && used[t] === 0;
  const cont = wait.filter((w) => ['XS', 'S'].includes(w.size) && elig(w.track)).sort((a, b) => (a.since < b.since ? -1 : a.since > b.since ? 1 : a.key < b.key ? -1 : 1))[0];
  const f = state.fairness;
  const streak = cont && f?.contender?.key === cont.key && f.contender.since === cont.since ? f.streak : 0;
  if (!embargo && cont && streak >= K - 1) return { key: cont.key, kind: 'fairness' };
  const fp = order.find((w) => used[w.track] < fl[w.track]);
  if (fp) return { key: fp.key, kind: 'floor' };
  const lp = order.find((w) => c.build_wip - bu - tracks.filter((t) => t.id !== w.track).reduce((s, t) => s + owed(t.id, wait), 0) > 0);
  return lp ? { key: lp.key, kind: 'loan' } : null;
}

test('PB5 floor protection, exhaustive', () => {
  const c = { build_wip: 3, parked_pr: 30 };
  const tracks = [trk('h', 0, 50), trk('l', 1, 45), trk('z', 2, 5)];
  const ids = ['h', 'l', 'z'];
  const kinds = new Set();
  let cases = 0;
  const foci = [null, { track: 'h', embargo: false }, { track: 'h', embargo: true }];
  const fl0 = floors(tracks, 3, null).base;
  assert.deepEqual(fl0, { h: 2, l: 1, z: 0 });
  for (let h = 0; h <= 3; h++) for (let l = 0; l + h <= 3; l++) for (let z = 0; z + l + h <= 3; z++) {
    const build = [...Array(h).fill('h'), ...Array(l).fill('l'), ...Array(z).fill('z')].map((t, i) => bld(t, false, `PBT-${10 + i}`));
    for (let mask = 0; mask < 64; mask++) {
      const waiting = [];
      ids.forEach((t, ti) => ['S', 'M'].forEach((sz, si) => {
        const bit = ti * 2 + si;
        if (mask & (1 << bit)) waiting.push({ key: `PBT-${50 + bit}`, track: t, size: sz, since: ts(bit) });
      }));
      for (const focus of foci) for (let streak = 0; streak < K; streak++) {
        const base = st({ tracks, focus, build, waiting });
        const seed = plan({ ...base, fairness: null }, c).fairness_reset.contender;
        const s = { ...base, fairness: { contender: seed, streak: seed ? streak : 0 } };
        const d = plan(s, c);
        cases++;
        const o = oracleLaunch(s, c);
        assert.equal(d.launch?.key ?? null, o?.key ?? null, JSON.stringify(s));
        assert.equal(d.launch?.kind ?? null, o?.kind ?? null);
        if (!d.launch) continue;
        kinds.add(d.launch.kind);
        assert.ok(['loan', 'floor', 'fairness'].includes(d.launch.kind));
        const used = d.used;
        const applied = { ...s, build: [...build, bld(d.launch.track, false, 'PBT-999')], waiting: waiting.filter((w) => w.key !== d.launch.key) };
        const after = plan(applied, c);
        if (d.launch.kind === 'loan') {
          const free = c.build_wip - build.length - 1;
          const owedOthers = Object.entries(d.owed).filter(([t]) => t !== d.launch.track).reduce((a, [, n]) => a + n, 0);
          assert.ok(free >= owedOthers, 'loan keeps owed seats free');
        } else if (d.launch.kind === 'floor') {
          const first = waiting.slice().sort((a, b) => tracks.find((t) => t.id === a.track).priority - tracks.find((t) => t.id === b.track).priority || (a.since < b.since ? -1 : 1))
            .find((w) => used[w.track] < d.floors[w.track]);
          assert.equal(first.key, d.launch.key);
          const stillWaiting = waiting.some((w) => w.track === d.launch.track && w.key !== d.launch.key);
          const expect = stillWaiting ? d.floors[d.launch.track] - used[d.launch.track] - 1 : 0;
          assert.equal(after.owed[d.launch.track] ?? 0, expect);
          const before = sum(d.owed) - (c.build_wip - build.length);
          const post = sum(after.owed) - (c.build_wip - build.length - 1);
          assert.ok(post <= before, 'a floor grant never widens a shortfall');
        } else {
          assert.ok(!d.fairness_reset.contender || d.launch.key === d.fairness_reset.contender.key);
          assert.ok(['XS', 'S'].includes(waiting.find((w) => w.key === d.launch.key).size));
          assert.ok(d.fairness_reset.streak >= K - 1);
          assert.ok(!focus?.embargo);
        }
      }
    }
  }
  assert.deepEqual([...kinds].sort(), ['fairness', 'floor', 'loan']);
  const full = plan(st({ tracks, build: [bld('h'), bld('h'), bld('l')], waiting: [wt('z', 'M', 0)] }), c);
  assert.equal(full.launch, null);
  assert.deepEqual(full.blocked, ['build-full']);
  const control = (prios, picked, owedAfter, shortBefore, shortAfter) => {
    const ts3 = [trk('h', prios[0], 50), trk('l', prios[1], 45), trk('z', prios[2], 5)];
    const s = st({ tracks: ts3, build: [bld('z'), bld('z')], waiting: [wt('h', 'S', 0), wt('l', 'S', 1)] });
    const d = plan(s, c);
    assert.equal(d.launch.kind, 'floor');
    assert.equal(d.launch.track, picked);
    assert.equal(sum(d.owed) - (3 - 2), shortBefore);
    const after = plan({ ...s, build: [...s.build, bld(picked, false, 'PBT-900')], waiting: s.waiting.filter((w) => w.key !== d.launch.key) }, c);
    assert.deepEqual(after.owed, owedAfter);
    assert.equal(sum(after.owed) - 0, shortAfter);
  };
  control([0, 1, 2], 'h', { l: 1 }, 2, 1);
  control([1, 0, 2], 'l', { h: 2 }, 2, 2);
});

test('PB6 fairness persistence and suspension', () => {
  const c = { build_wip: 3, parked_pr: 30 };
  const tracks = [trk('h', 0, 50), trk('l', 1, 45), trk('z', 2, 5)];
  const Z = wt('z', 'S', 0, 'PBT-700');
  let fairness = null;
  let launches = 0;
  let zAt = null;
  let build = [bld('h', false, 'PBT-1'), bld('h', false, 'PBT-2'), bld('l', false, 'PBT-3')];
  let hl = 10;
  for (let call = 1; call <= 12 && zAt === null; call++) {
    build = build.slice(1);
    const s = st({ tracks, build, waiting: [Z, wt(call % 2 ? 'h' : 'l', 'S', call + 1, `PBT-${hl++}`)], fairness });
    const d = plan(s, c);
    if (d.launch.key === Z.key) { zAt = call; assert.equal(d.launch.kind, 'fairness'); break; }
    fairness = d.fairness_on_commit;
    launches++;
    build = [...build, bld(d.launch.track, false, d.launch.key)];
    assert.ok(fairness.streak <= K - 1);
  }
  assert.equal(zAt, K, 'Z launches on the 5th counted bypass');
  const s1 = st({ tracks, build: [bld('h'), bld('h'), bld('l')].slice(1), waiting: [Z, wt('h', 'S', 3)], fairness: { contender: { key: Z.key, since: Z.since }, streak: 2 } });
  const d1 = plan(s1, c);
  assert.equal(d1.fairness_reset.streak, 2);
  assert.equal(d1.fairness_on_commit.streak, 3);
  const s2 = st({ tracks, build: [], waiting: [Z, wt('z', 'M', 1)], fairness: { contender: { key: Z.key, since: Z.since }, streak: 3 } });
  const d2 = plan(s2, c);
  assert.deepEqual(d2.fairness_on_commit, { contender: null, streak: 0 });
  const sE = st({
    tracks, focus: { track: 'h', embargo: true }, build: [bld('l'), bld('l')], waiting: [Z, wt('h', 'S', 1)],
    fairness: { contender: { key: Z.key, since: Z.since }, streak: 3 },
  });
  const dE = plan(sE, c);
  assert.equal(dE.launch.kind, 'floor');
  assert.deepEqual(dE.fairness_reset, { contender: null, streak: 0 });
  assert.deepEqual(dE.fairness_on_commit, { contender: null, streak: 0 });
  const noLaunch = { tracks, build: [bld('h'), bld('h'), bld('l')], waiting: [Z] };
  const e1 = plan(st({ ...noLaunch, focus: { track: 'h', embargo: true }, fairness: { contender: { key: Z.key, since: Z.since }, streak: 3 } }), c);
  assert.deepEqual(e1.fairness_reset, { contender: null, streak: 0 });
  const e2 = plan(st({ ...noLaunch, fairness: e1.fairness_reset }), c);
  assert.deepEqual(e2.fairness_reset, { contender: { key: Z.key, since: Z.since }, streak: 0 });
  const occ = plan(st({ tracks, build: [bld('z')], waiting: [Z], fairness: { contender: { key: Z.key, since: Z.since }, streak: 3 } }), c);
  assert.deepEqual(occ.fairness_reset, { contender: null, streak: 0 });
  assert.deepEqual(plan(st({ tracks, waiting: [Z], fairness: occ.fairness_reset }), c).fairness_reset.streak, 0);
  const gone = plan(st({ tracks, fairness: { contender: { key: Z.key, since: Z.since }, streak: 3 } }), c);
  assert.deepEqual(gone.fairness_reset, { contender: null, streak: 0 });
  const Z2 = { ...Z, since: ts(9) };
  const back = plan(st({ tracks, waiting: [Z2], fairness: gone.fairness_reset }), c);
  assert.deepEqual(back.fairness_reset, { contender: { key: Z2.key, since: Z2.since }, streak: 0 });
  assert.deepEqual(plan(st({ tracks, waiting: [wt('z', 'M', 0)] }), c).fairness_reset, { contender: null, streak: 0 });
  const t2 = [trk('h', 0, 50), trk('l', 1, 40), trk('z1', 2, 5), trk('z2', 3, 5)];
  const w1 = wt('z1', 'S', 0, 'PBT-801');
  const w2 = wt('z2', 'S', 1, 'PBT-802');
  const c2 = { build_wip: 6, parked_pr: 30 };
  let fair = null;
  const served = new Set();
  let n = 0;
  let b2 = [];
  for (let i = 0; i < 4 * K && served.size < 2; i++) {
    const hb = bld('h', false, `PBT-${2000 + i}`);
    const s = st({ tracks: t2, build: b2, waiting: [...[w1, w2].filter((w) => !served.has(w.key)), wt(i % 2 ? 'l' : 'h', 'S', 10 + i, `PBT-${3000 + i}`)], fairness: fair });
    const d = plan(s, c2);
    void hb;
    if (d.launch.kind === 'fairness') served.add(d.launch.key);
    fair = d.fairness_on_commit;
    n++;
    b2 = [...b2, bld(d.launch.track, false, d.launch.key)].slice(-4);
    if (b2.length > 4) b2.shift();
  }
  assert.equal(served.size, 2);
  assert.ok(n <= 2 * K + 2, `served in ${n} calls`);
  assert.deepEqual(plan(s1, c), plan(s1, c));
});

const EXAMPLE_STATE = {
  v: 1,
  tracks: [{ id: 'a', priority: 0, floor_pct: 50 }, { id: 'b', priority: 1, floor_pct: 50 }],
  focus: { track: 'a', embargo: true },
  fairness: null,
  build: [
    { key: 'PBT-11', track: 'b', ready_to_park: true }, { key: 'PBT-12', track: 'b', ready_to_park: false },
    { key: 'PBT-13', track: 'b', ready_to_park: false }, { key: 'PBT-14', track: 'b', ready_to_park: false },
  ],
  parked: [
    { key: 'PBT-21', track: 'b', pr: 101, ready: true, interacting: false, parked_at: '2026-12-07T08:00:00Z', draining: false },
    { key: 'PBT-22', track: 'b', pr: 102, ready: true, interacting: false, parked_at: '2026-12-07T08:05:00Z', draining: false },
    { key: 'PBT-23', track: 'b', pr: 103, ready: true, interacting: false, parked_at: '2026-12-07T08:10:00Z', draining: false },
  ],
  waiting: [{ key: 'PBT-31', track: 'a', size: 'S', since: '2026-12-07T08:20:00Z' }],
};
const EXAMPLE_OUT = {
  caps: { build_wip: 4, parked_pr: 3, worktree_ceiling: 1000 },
  base_floors: { a: 2, b: 2 }, surplus: 0, floors: { a: 4, b: 0 },
  used: { a: 0, b: 4 }, over_floor: { a: 0, b: 4 }, owed: { a: 4 }, over_cap: { build: 0, parked: 0 },
  park: [], park_refused: [{ key: 'PBT-11', reason: 'parked-full' }],
  drain: { pr: 101, key: 'PBT-21', reason: 'embargo-parked-full' },
  launch: null, blocked: ['build-full'],
  fairness_reset: { contender: null, streak: 0 }, fairness_on_commit: { contender: null, streak: 0 },
};

test('PB7 caps, parking and the spec example', () => {
  const full = st({ build: Array.from({ length: 20 }, () => bld('default')), waiting: [wt('default')] });
  const d = plan(full, CAPS);
  assert.equal(d.launch, null);
  assert.ok(d.blocked.includes('build-full'));
  const tracks = [trk('a', 0, 0), trk('b', 1, 0)];
  const pk = st({
    tracks, build: [bld('b', true, 'PBT-5'), bld('a', true, 'PBT-9'), bld('a', true, 'PBT-3')],
    parked: Array.from({ length: 28 }, (_, i) => prk('a', i + 1, { ready: false })),
  });
  const dp = plan(pk, CAPS);
  assert.deepEqual(dp.park, ['PBT-3', 'PBT-9']);
  assert.deepEqual(dp.park_refused, [{ key: 'PBT-5', reason: 'parked-full' }]);
  const over = plan(st({ build: [bld('default', true)], parked: Array.from({ length: 30 }, (_, i) => prk('default', i + 1)) }), { build_wip: 20, parked_pr: 29 });
  assert.deepEqual(over.park, []);
  assert.equal(over.over_cap.parked, 1);
  const ob = plan(st({ build: Array.from({ length: 20 }, () => bld('default')), waiting: [wt('default')] }), { build_wip: 19, parked_pr: 30 });
  assert.ok(ob.blocked.includes('build-over-cap'));
  assert.equal(ob.launch, null);
  const both = plan(st({ build: [...Array.from({ length: 19 }, () => bld('default')), bld('default', true)], waiting: [wt('default')] }), CAPS);
  assert.deepEqual(both.park.length, 1);
  assert.equal(both.launch, null);
  const cfg = writeCfg({ policy: { HIMMEL_BUILD_WIP_CAP: 4, HIMMEL_PARKED_PR_CAP: 3 } });
  const r = cli(EXAMPLE_STATE, { env: { HIMMEL_CONFIG_DIR: cfg } });
  assert.equal(r.code, 0, r.err);
  assert.deepEqual(JSON.parse(r.out), EXAMPLE_OUT);
  assert.throws(() => plan(st({ tracks: [{ id: 'a', floor_pct: 0 }] }), CAPS), PoolBudgetInputError);
  assert.deepEqual(plan(st({ build: [bld('default')] }), CAPS).used, { default: 1 });
});

const drainState = (mod = {}) => {
  const s = {
    tracks: [trk('f', 0, 50), trk('o', 1, 50)],
    focus: { track: 'f', embargo: true },
    build: [bld('o', true)],
    parked: [
      prk('o', 7, { parked_at: ts(5) }), prk('o', 3, { parked_at: ts(5) }), prk('o', 1, { parked_at: ts(9) }),
    ],
    waiting: [wt('f')],
  };
  return st({ ...s, ...mod });
};
test('PB8 drain guards', () => {
  const c3 = { build_wip: 20, parked_pr: 3 };
  const d = plan(drainState(), c3).drain;
  assert.equal(d.pr, 3);  const base = drainState();
  const falsy = [
    { focus: { track: 'f', embargo: false } },
    { parked: base.parked.slice(1) },
    { build: [bld('o', false)] },
    { parked: [prk('f', 20), ...base.parked] },
    { parked: [prk('o', 30, { draining: true }), ...base.parked.slice(1)] },
  ];
  for (const m of falsy) assert.equal(plan(drainState(m), c3).drain, null, JSON.stringify(m));
  assert.equal(plan(drainState({ parked: [...base.parked, prk('o', 99)] }), { build_wip: 20, parked_pr: 3 }).drain.pr, 3);
  assert.ok(plan(drainState({ parked: Array.from({ length: 31 }, (_, i) => prk('o', i + 1)) }), { build_wip: 20, parked_pr: 30 }).drain);
  const inflight = plan(drainState({ parked: [prk('o', 30, { draining: true }), prk('o', 31), prk('o', 32)] }), c3);
  assert.ok(inflight.blocked.includes('drain-in-flight:30'));
  assert.equal(inflight.drain, null);
  const nodrain = plan(drainState({ parked: [prk('o', 1, { interacting: true }), prk('o', 2, { ready: false }), prk('o', 3, { ready: false })] }), c3);
  assert.ok(nodrain.blocked.includes('no-ready-drainable'));
  const nopark = plan(drainState({ build: [bld('o', false)] }), c3);
  assert.ok(nopark.blocked.includes('no-ready-parker'));
});

function apply(state, d, { drains = true } = {}) {
  let { build, parked, waiting } = state;
  const retired = [];
  if (drains && d.drain) {
    retired.push(parked.find((p) => p.pr === d.drain.pr));
    parked = parked.filter((p) => p.pr !== d.drain.pr);
  }
  let pr = 5000 + (parked.length * 7 + build.length);
  for (const k of d.park) {
    const b = build.find((x) => x.key === k);
    build = build.filter((x) => x.key !== k);
    parked = [...parked, { key: b.key, track: b.track, pr: pr++, ready: false, interacting: false, parked_at: ts(500), draining: false }];
  }
  if (d.launch) {
    const w = waiting.find((x) => x.key === d.launch.key);
    waiting = waiting.filter((x) => x.key !== w.key);
    build = [...build, { key: w.key, track: w.track, ready_to_park: false }];
  }
  return { state: { ...state, build, parked, waiting, fairness: d.fairness_on_commit }, retired };
}

test('PB9 FocusDrain trace', () => {
  const c = { build_wip: 20, parked_pr: 30 };
  const tracks = [trk('a', 0, 50), trk('l', 1, 50)];
  const mk = () => st({
    tracks, focus: { track: 'a', embargo: true },
    build: [...Array.from({ length: 19 }, (_, i) => bld('l', false, `PBT-${100 + i}`)), bld('l', true, 'PBT-200')],
    parked: Array.from({ length: 30 }, (_, i) => prk('l', i + 1, { key: `PBT-${300 + i}` })),
    waiting: [wt('a', 'S', 0, 'PBT-400')],
  });
  let s = mk();
  const d1 = plan(s, c);
  assert.equal(d1.drain.pr, 1);
  assert.deepEqual(d1.park, []);
  assert.equal(d1.launch, null);
  s = apply(s, d1).state;
  const d2 = plan(s, c);
  assert.deepEqual(d2.park, ['PBT-200']);
  assert.equal(d2.launch, null);
  s = apply(s, d2).state;
  const d3 = plan(s, c);
  assert.equal(d3.launch.key, 'PBT-400');
  assert.equal(d3.launch.kind, 'floor');
  let r = mk();
  let first = null;
  for (let i = 0; i < 10; i++) {
    const d = plan(r, c);
    first ??= d.blocked;
    assert.deepEqual(d.park, []);
    assert.equal(d.launch, null);
    assert.deepEqual(d.blocked, first);
    r = apply(r, d, { drains: false }).state;
  }
});

test('PB10 bounded exploration', () => {
  const c = { build_wip: 2, parked_pr: 3, worktree_ceiling: 10 };
  const tracks = [trk('h', 0, 50), trk('l', 1, 50)];
  const TR = ['h', 'l'];
  const types = [];
  for (const t of TR) for (const r of [false, true]) types.push({ kind: 'b', t, r });
  for (const t of TR) {
    for (const i of [false, true]) types.push({ kind: 'p', t, ready: false, i, d: false });
    for (const i of [false, true]) for (const d of [false, true]) types.push({ kind: 'p', t, ready: true, i, d });
  }
  for (const t of TR) types.push({ kind: 'w', t });
  assert.equal(types.length, 18);
  const others = types.filter((_, i) => !(types[i].kind === 'w' && types[i].t === 'h'));
  assert.equal(others.length, 17);
  const foci = [null, { track: 'h', embargo: false }, { track: 'h', embargo: true }];

  const oracle = (state) => {
    const L = oracleLaunch({ ...state, fairness: state.fairness }, c);
    return L;
  };
  const build = (combo, focus) => {
    const s = { v: 1, tracks, focus, build: [], parked: [], waiting: [{ key: 'PBT-1', track: 'h', size: 'S', since: ts(0) }], fairness: null };
    combo.forEach((ti, n) => {
      const ty = others[ti];
      const key = `PBT-${10 + n}`;
      if (ty.kind === 'b') s.build.push({ key, track: ty.t, ready_to_park: ty.r });
      else if (ty.kind === 'p') s.parked.push({ key, track: ty.t, pr: 100 + n, ready: ty.ready, interacting: ty.i, parked_at: ts(n + 1), draining: ty.d });
      else s.waiting.push({ key, track: ty.t, size: 'S', since: ts(n + 1) });
    });
    return s;
  };
  let states = 0;
  let stuck = 0;
  let sat = 0;
  const bounded = (s0, limit) => {
    let s = s0;
    let hid = null;
    for (let i = 1; i <= limit; i++) {
      const d = plan(s, c);
      if (d.launch && d.launch.key === 'PBT-1') return i;
      const a = apply(s, d);
      s = a.state;
      if (!d.drain) {
        const m = s.parked.find((p) => p.track === s.focus?.track && p.ready && !p.interacting);
        if (m) s = { ...s, parked: s.parked.filter((p) => p !== m) };
      }
      hid = d;
    }
    void hid;
    return null;
  };
  const rec = (start, left, combo, focus) => {
    const s = build(combo, focus);
    states++;
    const d = plan(s, c);
    const live = s.build.length + s.parked.length + s.waiting.length;
    const o = oracle(s);
    assert.equal(d.launch?.key ?? null, o?.key ?? null, JSON.stringify(s));
    const emb = focus?.embargo === true;
    const cands = emb && s.parked.length >= c.parked_pr && s.build.some((b) => b.ready_to_park)
      && !s.parked.some((p) => p.draining) && !s.parked.some((p) => p.track === focus.track && p.ready && !p.interacting)
      ? s.parked.filter((p) => p.ready && !p.interacting && p.track !== focus.track).sort((x, y) => (x.parked_at < y.parked_at ? -1 : x.parked_at > y.parked_at ? 1 : x.pr - y.pr))
      : [];
    assert.equal(d.drain?.pr ?? null, cands[0]?.pr ?? null);
    const free = c.parked_pr - s.parked.length;
    assert.equal(d.park.length, Math.max(0, Math.min(free, s.build.filter((b) => b.ready_to_park).length)));
    const a = apply(s, d);
    if (s.build.length <= c.build_wip) assert.ok(a.state.build.length <= c.build_wip);
    else assert.equal(d.launch, null);
    if (s.parked.length <= c.parked_pr) assert.ok(a.state.parked.length <= c.parked_pr);
    else assert.deepEqual(d.park, []);
    assert.equal(a.state.build.length + a.state.parked.length + a.state.waiting.length + a.retired.length, live);
    const normalMerge = s.parked.some((p) => p.ready && !p.interacting && (emb ? p.track === focus.track : true));
    if (!d.launch && d.park.length === 0 && !d.drain && !normalMerge) {
      stuck++;
      assert.ok(d.blocked.length > 0, JSON.stringify(s));
    }
    if (emb && s.build.length === 2 && s.build.every((b) => b.track !== 'h') && s.build.some((b) => b.ready_to_park)
      && !s.parked.some((p) => p.draining)) {
      const o2 = s.parked.length - c.parked_pr;
      const drainable = s.parked.filter((p) => p.ready && !p.interacting && p.track !== 'h').length;
      const fm = s.parked.some((p) => p.track === 'h' && p.ready && !p.interacting);
      if (o2 >= 0 && ((o2 === 0 && fm) || drainable >= o2 + 1)) {
        sat++;
        const n = bounded(s, 3 + o2);
        assert.ok(n !== null && n <= 3 + o2, `no H launch within ${3 + o2}: ${JSON.stringify(s)}`);
      }
    }
    if (left === 0) return;
    for (let i = start; i < others.length; i++) rec(i, left - 1, [...combo, i], focus);
  };
  for (const f of foci) rec(0, 6, [], f);
  assert.ok(states > 100000, `${states} states`);
  assert.ok(stuck > 0 && sat > 0);
  const pc = st({ tracks, build: [bld('h')], waiting: [wt('h', 'S', 0), wt('l', 'S', 1)] });
  const dpc = plan(pc, c);
  assert.deepEqual([dpc.launch.track, dpc.launch.kind], ['l', 'floor']);
  const wit = st({
    tracks, focus: { track: 'h', embargo: true },
    build: [bld('l', true, 'PBT-10'), bld('l', false, 'PBT-11')],
    parked: [prk('l', 1), prk('l', 2), prk('l', 3)],
    waiting: [wt('h', 'S', 0, 'PBT-1')],
  });
  assert.equal(bounded(wit, 3), 3);
  let s = wit;
  const trace = [];
  for (let i = 0; i < 10; i++) {
    const d = plan(s, c);
    assert.notEqual(d.launch?.key, 'PBT-1');
    trace.push(d.blocked.join(','));
    s = apply(s, { ...d, drain: null }).state;
  }
  assert.ok(new Set(trace).size === 1, trace.join(' | '));
});

const treeManifest = (root) => {
  const out = [];
  const walk = (dir, rel) => {
    for (const name of readdirSync(dir).sort()) {
      const p = join(dir, name);
      const r = rel ? `${rel}/${name}` : name;
      const sta = lstatSync(p);
      if (sta.isDirectory()) { out.push(`${r}/ d`); walk(p, r); }
      else if (sta.isSymbolicLink()) out.push(`${r} l ${readlinkSync(p)}`);
      else out.push(`${r} f ${createHash('sha256').update(readFileSync(p)).digest('hex')}`);
    }
  };
  walk(root, '');
  return out;
};

const ENTRY = `
import fs from 'node:fs';
import fsp from 'node:fs/promises';
import cp from 'node:child_process';
import mod from 'node:module';
const writeSync = fs.writeSync;
const modulePath = process.argv[2];
const input = JSON.parse(process.argv[3]);
const m = await import(modulePath);
const calls = [];
const wrapAll = (ns, label) => {
  for (const k of Object.keys(ns)) {
    if (typeof ns[k] !== 'function' || k === 'writeSync' && label === 'fs') continue;
    const orig = ns[k];
    try { ns[k] = function (...args) { calls.push({ api: label + '.' + k, args: args.map(String).slice(0, 2) }); return orig.apply(this, args); }; } catch {}
  }
};
wrapAll(fs, 'fs'); wrapAll(fs.promises, 'fs.promises'); wrapAll(fsp, 'fsp'); wrapAll(cp, 'cp');
mod.syncBuiltinESMExports();
const out = {};
const tryit = (name, f) => { try { out[name] = f(); } catch (e) { out[name] = { error: e.name }; } };
tryit('floors', () => m.floors(input.tracks, 10, null));
tryit('plan', () => m.plan(input.state, input.caps));
tryit('reject', () => m.plan({ v: 2 }, input.caps));
tryit('capRefused', () => m.plan(input.state, { build_wip: 0, parked_pr: 30 }));
await new Promise((r) => setImmediate(r));
writeSync(1, JSON.stringify({ out, calls }));
`;

const PURE_INPUT = {
  tracks: [trk('a', 0, 50), trk('b', 1, 50)],
  state: st({ tracks: [trk('a', 0, 50), trk('b', 1, 50)], waiting: [{ key: 'PBT-1', track: 'a', size: 'S', since: ts(0) }] }),
  caps: { build_wip: 4, parked_pr: 3 },
};

function pureRun(dir, modPath, entryPath) {
  const r = spawnSync(process.execPath, ['--permission', `--allow-fs-read=${entryPath}`, `--allow-fs-read=${modPath}`, entryPath, pathToFileURL(modPath).href, JSON.stringify(PURE_INPUT)], {
    env: { PATH: process.env.PATH }, cwd: dir, encoding: 'utf8',
  });
  assert.equal(r.status, 0, r.stderr);
  return JSON.parse(r.stdout);
}

test('PB11 IO and process boundary', () => {
  const dir = fresh('pure');
  const entry = join(dir, 'entry.mjs');
  writeFileSync(entry, ENTRY);
  const real = join(dir, 'real.mjs');
  copyFileSync(MODULE, real);
  const res = pureRun(dir, real, entry);
  assert.deepEqual(res.calls, []);
  assert.deepEqual(res.out.floors.base, { a: 5, b: 5 });
  assert.equal(res.out.plan.launch.kind, 'floor');
  assert.equal(res.out.reject.error, 'PoolBudgetInputError');
  assert.equal(res.out.capRefused.error, 'PoolBudgetInputError');

  const src = readFileSync(MODULE, 'utf8');
  const mutate = (name, from, to) => {
    assert.ok(src.includes(from), `mutation anchor for ${name}`);
    const file = join(dir, `${name}.mjs`);
    writeFileSync(file, `import * as FSALL from 'node:fs';\n${src.replace(from, to)}`);
    return file;
  };
  const mutants = {
    planReadSwallowed: mutate('m1', 'const embargo = focus !== null && focus.embargo;', 'try { readFileSync(import.meta.filename); } catch {}\n  const embargo = focus !== null && focus.embargo;'),
    floorsPromise: mutate('m2', 'const ts = validateTracks(tracks);\n  const foc', 'FSALL.promises.readFile(import.meta.filename);\n  const ts = validateTracks(tracks);\n  const foc'),
    planCallback: mutate('m3', 'const embargo = focus !== null && focus.embargo;', 'FSALL.readFile(import.meta.filename, () => {});\n  const embargo = focus !== null && focus.embargo;'),
  };
  for (const [name, file] of Object.entries(mutants)) {
    const r = pureRun(dir, file, entry);
    assert.ok(r.calls.length > 0, `mutant ${name} must be observed`);
  }

  const base = fresh('cli');
  const stateFile = join(base, 'state.json');
  writeFileSync(stateFile, JSON.stringify(EXAMPLE_STATE));
  const cfg = fresh('cfg');
  writeFileSync(join(cfg, 'config.json'), JSON.stringify({ policy: { HIMMEL_BUILD_WIP_CAP: 4, HIMMEL_PARKED_PR_CAP: 3, workflowGuards: { worktree_ceiling: true } } }));
  const home = fresh('home');
  const perm = spawnSync(process.execPath, ['--permission', '--allow-fs-read=*', MODULE, 'plan', '--state', stateFile, '--ceiling', '1000'], {
    env: { PATH: process.env.PATH, HOME: home, HIMMEL_CONFIG_DIR: cfg }, cwd: base, encoding: 'utf8',
  });
  assert.equal(perm.status, 0, perm.stderr);
  assert.deepEqual(JSON.parse(perm.stdout), EXAMPLE_OUT);

  const logFile = join(fresh('log'), 'calls.jsonl');
  const preload = join(dir, 'recorder.mjs');
  writeFileSync(preload, `
import fs from 'node:fs';
import cp from 'node:child_process';
import mod from 'node:module';
const fd = fs.openSync(process.env.RECORD_LOG, 'a');
const rawWrite = fs.writeSync;
let busy = false;
const append = (_p, text) => { busy = true; try { rawWrite(fd, text); } finally { busy = false; } };
const log = null;
const WRITE = /^(write|append|rename|unlink|mkdir|open|copyFile|rm|rmdir|symlink|link|truncate|ftruncate|chmod|writev|createWriteStream)/;
const wrap = (ns, label, test) => {
  for (const k of Object.keys(ns)) {
    if (typeof ns[k] !== 'function' || !test(k)) continue;
    const orig = ns[k];
    try { ns[k] = function (...a) { if (busy || (k.startsWith('open') && (a[1] === undefined || a[1] === 'r' || a[1] === 0))) return orig.apply(this, a); append(log, JSON.stringify({ api: label + '.' + k, args: a.map((x) => (Array.isArray(x) ? x : typeof x === 'string' ? x : null)) }) + '\\n'); return orig.apply(this, a); }; } catch {}
  }
};
wrap(cp, 'cp', () => true);
wrap(fs, 'fs', (k) => WRITE.test(k));
mod.syncBuiltinESMExports();
`);
  const runDefault = (file) => {
    writeFileSync(logFile, '');
    const before = [home, cfg, base].map(treeManifest);
    const r = spawnSync(process.execPath, ['--import', pathToFileURL(preload).href, file, 'plan', '--state', stateFile], {
      env: { PATH: process.env.PATH, HOME: home, HIMMEL_CONFIG_DIR: cfg, RECORD_LOG: logFile }, cwd: base, encoding: 'utf8',
    });
    const calls = readFileSync(logFile, 'utf8').split('\n').filter(Boolean).map((l) => JSON.parse(l));
    assert.deepEqual([home, cfg, base].map(treeManifest), before, 'trees unchanged');
    return { r, calls };
  };
  const ok = runDefault(MODULE);
  assert.equal(ok.r.status, 0, ok.r.stderr);
  const spawns = ok.calls.filter((c) => c.api.startsWith('cp.'));
  assert.equal(spawns.length, 1);
  assert.equal(spawns[0].api, 'cp.spawnSync');
  assert.equal(spawns[0].args[0], 'bash');
  assert.deepEqual(spawns[0].args[1], [join(REPO, 'scripts', 'lib', 'worktree-ceiling.sh'), 'ceiling']);
  assert.deepEqual(ok.calls.filter((c) => c.api.startsWith('fs.')), []);
  const dbl = join(dir, 'double.mjs');
  const doubled = src
    .replace("const READER = join(dirname(fileURLToPath(import.meta.url)), '..', 'lib', 'worktree-ceiling.sh');",
      `const READER = ${JSON.stringify(join(REPO, 'scripts', 'lib', 'worktree-ceiling.sh'))};`)
    .replace("const r = spawnSync(cmd, args,", "spawnSync(cmd, args, { env, encoding: 'utf8' });\n    const r = spawnSync(cmd, args,");
  writeFileSync(dbl, doubled);
  const two = runDefault(dbl);
  assert.equal(two.calls.filter((c) => c.api.startsWith('cp.')).length, 2);
});

test('PB12 strict validation through the CLI', () => {
  const T = [trk('a', 0, 50), trk('b', 1, 50)];
  const good = () => ({
    v: 1, tracks: T, focus: { track: 'a', embargo: false }, fairness: { contender: null, streak: 0 },
    build: [{ key: 'PBT-1', track: 'a', ready_to_park: false }],
    parked: [{ key: 'PBT-2', track: 'b', pr: 5, ready: true, interacting: false, parked_at: '2026-12-07T08:00:00Z', draining: false }],
    waiting: [{ key: 'PBT-3', track: 'a', size: 'S', since: '2026-12-07T08:00:00Z' }],
  });
  assert.equal(cli(good()).code, 0);
  const mut = (f) => { const s = good(); f(s); return s; };
  const cases = {
    top: mut((s) => { s.extra = 1; }),
    trackKey: mut((s) => { s.tracks[0].extra = 1; }),
    buildKey: mut((s) => { s.build[0].extra = 1; }),
    parkedKey: mut((s) => { s.parked[0].extra = 1; }),
    waitingKey: mut((s) => { s.waiting[0].extra = 1; }),
    focusKey: mut((s) => { s.focus.extra = 1; }),
    fairnessKey: mut((s) => { s.fairness.extra = 1; }),
    dupTrack: mut((s) => { s.tracks[1].id = 'a'; }),
    badTrackId: mut((s) => { s.tracks[1].id = 'A b'; }),
    pct101: mut((s) => { s.tracks[0].floor_pct = 51; s.tracks[1].floor_pct = 50; }),
    dupKey: mut((s) => { s.waiting[0].key = 'PBT-1'; }),
    dupPr: mut((s) => { s.parked.push({ ...s.parked[0], key: 'PBT-9' }); }),
    pr0: mut((s) => { s.parked[0].pr = 0; }),
    prNeg: mut((s) => { s.parked[0].pr = -1; }),
    prBig: mut((s) => { s.parked[0].pr = 2 ** 31 + 1; }),
    unknownTrack: mut((s) => { s.build[0].track = 'zz'; }),
    unknownFocus: mut((s) => { s.focus.track = 'zz'; }),
    readyString: mut((s) => { s.parked[0].ready = 'true'; }),
    parkedAtMonth: mut((s) => { s.parked[0].parked_at = '2026-13-01T00:00:00Z'; }),
    parkedAtFormat: mut((s) => { s.parked[0].parked_at = '2026-12-07 08:00'; }),
    sinceFeb30: mut((s) => { s.waiting[0].since = '2026-02-30T00:00:00Z'; }),
    prioNeg: mut((s) => { s.tracks[0].priority = -1; }),
    prioUnsafe: mut((s) => { s.tracks[0].priority = 2 ** 53; }),
    streak5: mut((s) => { s.fairness.streak = 5; }),
    sizeXXL: mut((s) => { s.waiting[0].size = 'XXL'; }),
    v2: mut((s) => { s.v = 2; }),
  };
  for (const [name, s] of Object.entries(cases)) {
    const r = cli(s);
    assert.equal(r.code, 2, `${name}: ${r.err}`);
    assert.equal(r.out, '', name);
    assert.equal(r.err.trim().split('\n').length, 1, `${name}: ${r.err}`);
  }
  const bad = cli(null, { raw: '{nope' });
  assert.equal(bad.code, 2);
  assert.equal(bad.out, '');
  assert.equal(bad.err.trim().split('\n').length, 1);
});
