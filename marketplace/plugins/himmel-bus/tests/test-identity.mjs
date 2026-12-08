import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, mkdir, writeFile, symlink, rm, readFile, stat, cp } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { spawn, spawnSync } from 'node:child_process';
import { createRequire } from 'node:module';

const store = await import(new URL('../lib/store.mjs', import.meta.url));
const identity = await import(new URL('../lib/identity.mjs', import.meta.url));
const edges = await import(new URL('../lib/edges.mjs', import.meta.url));
const cli = new URL('../bin/bus', import.meta.url).pathname;

async function fixture(t) {
  const state = await mkdtemp(join(tmpdir(), 'bus-identity-'));
  t.after(() => rm(state, { recursive: true, force: true }));
  const root = await store.busRoot({ stateHome: state });
  return { root, state };
}

async function fakeProc(t, procs) {
  const proc = await mkdtemp(join(tmpdir(), 'bus-proc-'));
  t.after(() => rm(proc, { recursive: true, force: true }));
  for (const p of procs) {
    await mkdir(join(proc, String(p.pid)));
    const rest = Array(17).fill(0).join(' ');
    await writeFile(join(proc, String(p.pid), 'stat'), `${p.pid} (${p.comm}) S ${p.ppid} ${rest} ${p.start} 0 0\n`);
    await symlink(`/usr/bin/${p.comm}`, join(proc, String(p.pid), 'exe'));
  }
  return proc;
}
const P = (pid, ppid, comm, start) => ({ pid, ppid, comm, start });

const chain = [P(1, 0, 'init', 1), P(100, 1, 'claude', 1000), P(101, 100, 'bash', 1001), P(102, 101, 'konsole', 1002),
  P(200, 102, 'claude', 2000), P(300, 200, 'node', 3000)];

async function bound(root, proc) {
  await identity.register(root, 'con', { role: 'chief' });
  await identity.register(root, 'worker', { role: 'worker', chief: 'con' });
  await identity.bind(root, 'con', 100, { proc });
  await identity.bind(root, 'worker', 200, { proc });
}

test('T1.1 nearest claude ancestor stamps the worker, not the console', async t => {
  const { root } = await fixture(t);
  const proc = await fakeProc(t, chain);
  await bound(root, proc);
  assert.deepEqual(await identity.resolveIdentity(root, { proc, pid: 300 }), { name: 'worker' });
  assert.deepEqual(await identity.resolveIdentity(root, { proc, pid: 101 }), { name: 'con' });
});

test('T1.2 nested unbound claude under a bound worker is unbound', async t => {
  const { root } = await fixture(t);
  const proc = await fakeProc(t, [...chain, P(400, 200, 'claude', 4000), P(500, 400, 'node', 5000)]);
  await bound(root, proc);
  assert.deepEqual(await identity.resolveIdentity(root, { proc, pid: 500 }), { error: 'identity unbound' });
});

test('T1.3 second bind and re-register are refused', async t => {
  const { root } = await fixture(t);
  const proc = await fakeProc(t, chain);
  await bound(root, proc);
  await assert.rejects(identity.bind(root, 'worker', 100, { proc }), /already bound/);
  await assert.rejects(identity.register(root, 'worker', { role: 'worker', chief: 'con', proc }), /already registered: worker \(live holder pid 200\) - wait for pid 200 to exit, or launch under a new name/);
  assert.deepEqual(await identity.resolveIdentity(root, { proc, pid: 300 }), { name: 'worker' });
});

test('T1.3b re-arm of a registered-but-unbound name is adopted, a changed or bound one is refused', async t => {
  const { root } = await fixture(t);
  const proc = await fakeProc(t, chain);
  await identity.register(root, 'con', { role: 'chief' });
  const first = await identity.register(root, 'worker', { role: 'worker', chief: 'con' });
  const again = await identity.register(root, 'worker', { role: 'worker', chief: 'con' });
  assert.deepEqual(again, first);
  await assert.rejects(identity.register(root, 'worker', { role: 'worker', chief: 'other' }), /already registered/);
  await assert.rejects(identity.register(root, 'worker', { role: 'judge', chief: 'con' }), /already registered/);
  await identity.bind(root, 'worker', 200, { proc });
  await assert.rejects(identity.register(root, 'worker', { role: 'worker', chief: 'con', proc }), /already registered/);
});

test('re-arm of a bound name whose holder is gone takes it back unbound; a live, changed or chief one is refused', async t => {
  const { root } = await fixture(t);
  const proc = await fakeProc(t, chain);
  await bound(root, proc);
  const after = await fakeProc(t, [P(1, 0, 'init', 1), P(201, 1, 'claude', 2500)]);
  await assert.rejects(identity.register(root, 'worker', { role: 'worker', chief: 'other', proc: after }), /already registered: worker \(held as worker under chief con, dead holder pid 200; this launch asks for worker under chief other, which does not succeed it\) - relaunch from/);
  await assert.rejects(identity.register(root, 'con', { role: 'chief', proc: after }), /already registered: con \(a chief name, dead holder pid 100\) - a chief name is single-use/);
  await assert.rejects(identity.register(root, 'worker', { role: 'judge', chief: 'con', proc: after }), /already registered: worker \(held with role worker, dead holder pid 200; this launch asks for role judge\) - relaunch with the held role, or launch under a new name/);
  await assert.rejects(identity.register(root, 'worker', { role: 'worker', chief: 'con', pair: 'other', proc: after }), /\(held with pair none, dead holder pid 200; this launch asks for pair other\) - relaunch with the held pair/);
  const again = await identity.register(root, 'worker', { role: 'worker', chief: 'con', proc: after });
  assert.equal(again.pid, undefined);
  assert.equal(await identity.status(root, 'worker', { proc: after }), 'unbound');
  await identity.bind(root, 'worker', 201, { proc: after });
  assert.equal(await identity.status(root, 'worker', { proc: after }), 'live');
});

test('a successor chief re-arming a dead worker its predecessor registered takes the name back; an unrelated chief or a live holder is refused', async t => {
  const { root } = await fixture(t);
  const proc = await fakeProc(t, chain);
  await bound(root, proc);
  await identity.register(root, 'con2', { role: 'chief', predecessor: 'con' });
  await identity.register(root, 'con3', { role: 'chief', predecessor: 'con2' });
  await identity.register(root, 'stray', { role: 'chief' });
  await assert.rejects(identity.register(root, 'worker', { role: 'worker', chief: 'con2', proc }), /live holder pid 200/);
  const after = await fakeProc(t, [P(1, 0, 'init', 1), P(201, 1, 'claude', 2500)]);
  await assert.rejects(identity.register(root, 'worker', { role: 'worker', chief: 'stray', proc: after }), /which does not succeed it/);
  const again = await identity.register(root, 'worker', { role: 'worker', chief: 'con3', proc: after });
  assert.equal(again.console, 'con3');
  assert.equal(await identity.status(root, 'worker', { proc: after }), 'unbound');
  await identity.bind(root, 'worker', 201, { proc: after });
  assert.equal(await identity.status(root, 'worker', { proc: after }), 'live');
});

test('T1.4 pid reuse (same pid, different start time) is unbound', async t => {
  const { root } = await fixture(t);
  const proc = await fakeProc(t, chain);
  await bound(root, proc);
  const reused = await fakeProc(t, chain.map(p => p.pid === 200 ? { ...p, start: 9999 } : p));
  assert.deepEqual(await identity.resolveIdentity(root, { proc: reused, pid: 300 }), { error: 'identity unbound' });
  assert.equal(await identity.status(root, 'worker', { proc: reused }), 'gone');
  assert.equal(await identity.status(root, 'worker', { proc }), 'live');
});

test('T5.2 refused send lists only the caller own edges, never another console', async t => {
  const { root } = await fixture(t);
  await identity.register(root, 'conA', { role: 'chief' });
  await identity.register(root, 'conB', { role: 'chief' });
  await identity.register(root, 'legA', { role: 'worker', chief: 'conA' });
  await identity.register(root, 'judgeA', { role: 'judge', chief: 'conA', pair: 'legA' });
  await identity.register(root, 'legB', { role: 'worker', chief: 'conB' });
  const peers = await identity.loadPeers(root);
  assert.deepEqual(edges.edgeList(peers, 'legA'), ['conA', 'judgeA']);
  const refusal = edges.check(peers, 'legA', 'nobody');
  assert.equal(refusal.ok, false);
  assert.match(refusal.error, /^no edge to nobody/);
  assert.doesNotMatch(refusal.error, /conB|legB/);
  assert.match(refusal.error, /conA/);
});

test('edges: worker to sibling refused, worker to console allowed, console to other console worker refused', async t => {
  const { root } = await fixture(t);
  await identity.register(root, 'conA', { role: 'chief' });
  await identity.register(root, 'conB', { role: 'chief' });
  await identity.register(root, 'leg1', { role: 'worker', chief: 'conA' });
  await identity.register(root, 'leg2', { role: 'worker', chief: 'conA' });
  await identity.register(root, 'legB', { role: 'worker', chief: 'conB' });
  const peers = await identity.loadPeers(root);
  assert.equal(edges.check(peers, 'leg1', 'leg2').ok, false);
  assert.equal(edges.check(peers, 'leg1', 'conA').ok, true);
  assert.equal(edges.check(peers, 'conA', 'leg1').ok, true);
  assert.equal(edges.check(peers, 'conA', 'legB').ok, false);
  assert.equal(edges.check(peers, 'conA', 'conB').ok, false);
  assert.equal(edges.check(peers, 'leg1', 'leg1').ok, false);
  assert.equal(edges.check(peers, 'ghost', 'conA').ok, false);
});

test('edges: predecessor link creates console to console edge both ways', async t => {
  const { root } = await fixture(t);
  await identity.register(root, 'old', { role: 'chief' });
  await identity.register(root, 'next', { role: 'chief', predecessor: 'old' });
  const peers = await identity.loadPeers(root);
  assert.equal(edges.check(peers, 'old', 'next').ok, true);
  assert.equal(edges.check(peers, 'next', 'old').ok, true);
});

test('edges: a declaration only counts when both endpoints hold the required role', async t => {
  const { root } = await fixture(t);
  await identity.register(root, 'con', { role: 'chief' });
  await identity.register(root, 'a', { role: 'worker', chief: 'con' });
  await identity.register(root, 'b', { role: 'worker', chief: 'a' });
  await identity.register(root, 'c', { role: 'worker', chief: 'con', predecessor: 'a' });
  await identity.register(root, 'j', { role: 'judge', chief: 'con', pair: 'con' });
  const peers = await identity.loadPeers(root);
  assert.equal(edges.check(peers, 'b', 'a').ok, false);
  assert.equal(edges.check(peers, 'a', 'b').ok, false);
  assert.equal(edges.check(peers, 'c', 'a').ok, false);
  assert.equal(edges.check(peers, 'j', 'a').ok, false);
  assert.equal(edges.check(peers, 'c', 'con').ok, true);
});

test('one process identity cannot be bound to two names', async t => {
  const { root } = await fixture(t);
  const proc = await fakeProc(t, chain);
  await bound(root, proc);
  await identity.register(root, 'twin', { role: 'worker', chief: 'con' });
  await assert.rejects(identity.bind(root, 'twin', 200, { proc }), /already bound to worker/);
  assert.deepEqual(await identity.resolveIdentity(root, { proc, pid: 300 }), { name: 'worker' });
});

test('rebind only when the bound pid is gone', async t => {
  const { root } = await fixture(t);
  const proc = await fakeProc(t, chain);
  await bound(root, proc);
  await assert.rejects(identity.rebind(root, 'worker', 300, { proc }), /still live/);
  const after = await fakeProc(t, [P(1, 0, 'init', 1), P(201, 1, 'claude', 2500)]);
  await identity.rebind(root, 'worker', 201, { proc: after });
  assert.deepEqual(await identity.resolveIdentity(root, { proc: after, pid: 201 }), { name: 'worker' });
});

test('adopt needs the old console gone or a relay record from it naming the new one', async t => {
  const { root } = await fixture(t);
  const live = await fakeProc(t, chain);
  await bound(root, live);
  await identity.register(root, 'new', { role: 'chief', predecessor: 'con' });
  await assert.rejects(identity.adopt(root, 'worker', 'new', { proc: live }), /not gone/);
  await store.append(root, 'worker', { i: 'x', t: 1, f: 'con', r: 'worker', c: 1, b: 'handing over to new' });
  await identity.adopt(root, 'worker', 'new', { proc: live });
  assert.equal((await identity.loadPeers(root)).worker.console, 'new');
});

test('adopt succeeds when the old console is gone', async t => {
  const { root } = await fixture(t);
  const live = await fakeProc(t, chain);
  await bound(root, live);
  await identity.register(root, 'new', { role: 'chief', predecessor: 'con' });
  const gone = await fakeProc(t, [P(1, 0, 'init', 1), P(200, 1, 'claude', 2000)]);
  await identity.adopt(root, 'worker', 'new', { proc: gone });
  assert.equal((await identity.loadPeers(root)).worker.console, 'new');
});

test('adopt refuses a record from someone else naming the new console', async t => {
  const { root } = await fixture(t);
  const live = await fakeProc(t, chain);
  await bound(root, live);
  await identity.register(root, 'new', { role: 'chief', predecessor: 'con' });
  await store.append(root, 'worker', { i: 'x', t: 1, f: 'rogue', r: 'worker', c: 1, b: 'adopt new' });
  await assert.rejects(identity.adopt(root, 'worker', 'new', { proc: live }), /not gone/);
});

test('adopt: a relay must name the new console as a whole word', async t => {
  const { root } = await fixture(t);
  const live = await fakeProc(t, chain);
  await bound(root, live);
  await identity.register(root, 'new', { role: 'chief', predecessor: 'con' });
  await store.append(root, 'worker', { i: 'x', t: 1, f: 'con', r: 'worker', c: 1, b: 'a newer console is coming' });
  await assert.rejects(identity.adopt(root, 'worker', 'new', { proc: live }), /not gone/);
});

test('adopt finds a relay the hook already delivered and committed', async t => {
  const { root } = await fixture(t);
  const live = await fakeProc(t, chain);
  await bound(root, live);
  await identity.register(root, 'new', { role: 'chief', predecessor: 'con' });
  await store.append(root, 'worker', { i: 'x', t: 1, f: 'con', r: 'worker', c: 1, b: 'handing over to new' });
  const delivered = await store.read(root, 'worker');
  assert.equal(delivered.records.length, 1);
  await store.commit(root, 'worker', delivered.next);
  await identity.adopt(root, 'worker', 'new', { proc: live });
  assert.equal((await identity.loadPeers(root)).worker.console, 'new');
});

test('adopt refuses a console that does not succeed the old one', async t => {
  const { root } = await fixture(t);
  const live = await fakeProc(t, chain);
  await bound(root, live);
  await identity.register(root, 'other', { role: 'chief' });
  const gone = await fakeProc(t, [P(1, 0, 'init', 1), P(200, 1, 'claude', 2000)]);
  await assert.rejects(identity.adopt(root, 'worker', 'other', { proc: gone }), /does not succeed con/);
  assert.equal((await identity.loadPeers(root)).worker.console, 'con');
});

const stamped = links => ({ w: { role: 'worker', console: 'A' }, ...Object.fromEntries(
  Object.entries(links).map(([name, next]) => [name, next ? { role: 'chief', successor: next } : { role: 'chief' }])) });

test('deliveryTarget: a two-chief stamp cycle returns the addressed chief, bounded', async t => {
  const { root } = await fixture(t);
  for (const name of ['A', 'B']) await identity.register(root, name, { role: 'chief' });
  const proc = await fakeProc(t, [P(1, 0, 'init', 1)]);
  let timer;
  const hung = new Promise((_, reject) => { timer = setTimeout(() => reject(new Error('stamp walk did not end')), 3000); });
  try {
    assert.equal(await Promise.race([identity.deliveryTarget(root, stamped({ A: 'B', B: 'A' }), 'w', 'A', { proc }), hung]), 'A');
  } finally { clearTimeout(timer); }
});

test('deliveryTarget: A then gone B then live C lands at C', async t => {
  const { root } = await fixture(t);
  for (const name of ['A', 'B', 'C']) await identity.register(root, name, { role: 'chief' });
  const both = await fakeProc(t, [P(1, 0, 'init', 1), P(150, 1, 'claude', 1500), P(160, 1, 'claude', 1600)]);
  await identity.bind(root, 'B', 150, { proc: both });
  await identity.bind(root, 'C', 160, { proc: both });
  const bGone = await fakeProc(t, [P(1, 0, 'init', 1), P(160, 1, 'claude', 1600)]);
  assert.equal(await identity.deliveryTarget(root, stamped({ A: 'B', B: 'C', C: null }), 'w', 'A', { proc: bGone }), 'C');
});

test('deliveryTarget: A then live B then unbound C lands at B', async t => {
  const { root } = await fixture(t);
  for (const name of ['A', 'B', 'C']) await identity.register(root, name, { role: 'chief' });
  const proc = await fakeProc(t, [P(1, 0, 'init', 1), P(150, 1, 'claude', 1500)]);
  await identity.bind(root, 'B', 150, { proc });
  assert.equal(await identity.deliveryTarget(root, stamped({ A: 'B', B: 'C', C: null }), 'w', 'A', { proc }), 'B');
});

async function chained(t, root) {
  const all = await fakeProc(t, [...chain, P(150, 1, 'claude', 1500), P(160, 1, 'claude', 1600)]);
  await bound(root, all);
  await identity.register(root, 'mid', { role: 'chief', predecessor: 'con' });
  await identity.register(root, 'new', { role: 'chief', predecessor: 'mid' });
  await identity.bind(root, 'new', 160, { proc: all });
}

test('adopt walks the predecessor chain when every console but the target is gone', async t => {
  const { root } = await fixture(t);
  await chained(t, root);
  const all = await fakeProc(t, [P(1, 0, 'init', 1), P(150, 1, 'claude', 1500), P(160, 1, 'claude', 1600)]);
  await identity.bind(root, 'mid', 150, { proc: all });
  const after = await fakeProc(t, [P(1, 0, 'init', 1), P(200, 1, 'claude', 2000), P(160, 1, 'claude', 1600)]);
  await identity.adopt(root, 'worker', 'new', { proc: after });
  assert.equal((await identity.loadPeers(root)).worker.console, 'new');
});

test('adopt refuses a chain with an unproven hop', async t => {
  const { root } = await fixture(t);
  await chained(t, root);
  const after = await fakeProc(t, [P(1, 0, 'init', 1), P(200, 1, 'claude', 2000), P(160, 1, 'claude', 1600)]);
  await assert.rejects(identity.adopt(root, 'worker', 'new', { proc: after }), /chief mid is not gone and sent no relay naming new/);
  await store.append(root, 'worker', { i: 'x', t: 1, f: 'mid', r: 'worker', c: 1, b: 'your console is now new' });
  await identity.adopt(root, 'worker', 'new', { proc: after });
  assert.equal((await identity.loadPeers(root)).worker.console, 'new');
});

test('adopt refuses a chain whose intermediate console is still live, relay or not', async t => {
  const { root } = await fixture(t);
  await chained(t, root);
  const all = await fakeProc(t, [P(1, 0, 'init', 1), P(150, 1, 'claude', 1500), P(160, 1, 'claude', 1600)]);
  await identity.bind(root, 'mid', 150, { proc: all });
  await store.append(root, 'worker', { i: 'x', t: 1, f: 'con', r: 'worker', c: 1, b: 'your console is now mid' });
  await store.append(root, 'worker', { i: 'y', t: 2, f: 'mid', r: 'worker', c: 1, b: 'your console is now new' });
  const midLive = await fakeProc(t, [P(1, 0, 'init', 1), P(200, 1, 'claude', 2000), P(150, 1, 'claude', 1500), P(160, 1, 'claude', 1600)]);
  await assert.rejects(identity.adopt(root, 'worker', 'new', { proc: midLive }), /chief mid on the chain to new is still live/);
  assert.equal((await identity.loadPeers(root)).worker.console, 'con');
});

async function allLive(t, root) {
  await chained(t, root);
  const all = await fakeProc(t, [P(1, 0, 'init', 1), P(150, 1, 'claude', 1500), P(160, 1, 'claude', 1600)]);
  await identity.bind(root, 'mid', 150, { proc: all });
  return fakeProc(t, [P(1, 0, 'init', 1), P(100, 1, 'claude', 1000), P(200, 1, 'claude', 2000), P(150, 1, 'claude', 1500), P(160, 1, 'claude', 1600)]);
}

test('adopt passes a chain of live consoles that each stamped their successor', async t => {
  const { root } = await fixture(t);
  const live = await allLive(t, root);
  await identity.succeed(root, 'con', 'mid');
  await identity.succeed(root, 'mid', 'new');
  await identity.adopt(root, 'worker', 'new', { proc: live });
  assert.equal((await identity.loadPeers(root)).worker.console, 'new');
});

test('adopt still refuses a live intermediate console that never stamped', async t => {
  const { root } = await fixture(t);
  const live = await allLive(t, root);
  await identity.succeed(root, 'con', 'mid');
  await assert.rejects(identity.adopt(root, 'worker', 'new', { proc: live }), /chief mid on the chain to new is still live/);
  assert.equal((await identity.loadPeers(root)).worker.console, 'con');
});

test('adopt refuses a stamp that names a different successor', async t => {
  const { root } = await fixture(t);
  const live = await allLive(t, root);
  await identity.register(root, 'other', { role: 'chief', predecessor: 'mid' });
  await identity.succeed(root, 'con', 'mid');
  await identity.succeed(root, 'mid', 'other');
  await assert.rejects(identity.adopt(root, 'worker', 'new', { proc: live }), /chief mid on the chain to new is still live/);
  assert.equal((await identity.loadPeers(root)).worker.console, 'con');
});

test('adopt passes a single live-old-console hop on its stamp alone', async t => {
  const { root } = await fixture(t);
  const live = await fakeProc(t, chain);
  await bound(root, live);
  await identity.register(root, 'new', { role: 'chief', predecessor: 'con' });
  await assert.rejects(identity.adopt(root, 'worker', 'new', { proc: live }), /not gone/);
  await identity.succeed(root, 'con', 'new');
  await identity.adopt(root, 'worker', 'new', { proc: live });
  assert.equal((await identity.loadPeers(root)).worker.console, 'new');
});

test('succeed: only a console naming its own registered successor, once', async t => {
  const { root } = await fixture(t);
  const live = await fakeProc(t, chain);
  await bound(root, live);
  await identity.register(root, 'new', { role: 'chief', predecessor: 'con' });
  await identity.register(root, 'stranger', { role: 'chief' });
  await identity.register(root, 'rival', { role: 'chief', predecessor: 'con' });
  await assert.rejects(identity.succeed(root, 'worker', 'new'), /not a chief/);
  await assert.rejects(identity.succeed(root, 'con', 'stranger'), /does not succeed con/);
  await assert.rejects(identity.succeed(root, 'con', 'ghost'), /unknown session: ghost/);
  await assert.rejects(identity.succeed(root, 'con', 'worker'), /not a chief/);
  await identity.succeed(root, 'con', 'new');
  await identity.succeed(root, 'con', 'new');
  await assert.rejects(identity.succeed(root, 'con', 'rival'), /already stamped new/);
  assert.equal((await identity.loadPeers(root)).con.successor, 'new');
});

test('adopt onto the console already held is a no-op', async t => {
  const { root } = await fixture(t);
  const live = await fakeProc(t, chain);
  await bound(root, live);
  await identity.register(root, 'new', { role: 'chief', predecessor: 'con' });
  const gone = await fakeProc(t, [P(1, 0, 'init', 1), P(200, 1, 'claude', 2000)]);
  await identity.adopt(root, 'worker', 'new', { proc: gone });
  await identity.adopt(root, 'worker', 'new', { proc: gone });
  assert.equal((await identity.loadPeers(root)).worker.console, 'new');
});

test('rebind refuses a console name', async t => {
  const { root } = await fixture(t);
  const live = await fakeProc(t, chain);
  await bound(root, live);
  const after = await fakeProc(t, [P(1, 0, 'init', 1), P(201, 1, 'claude', 2500)]);
  await assert.rejects(identity.rebind(root, 'con', 201, { proc: after }), /a chief name cannot be rebound/);
});

test('adopt refuses a destination that is not a console', async t => {
  const { root } = await fixture(t);
  const live = await fakeProc(t, chain);
  await bound(root, live);
  await identity.register(root, 'other', { role: 'worker', chief: 'con' });
  const gone = await fakeProc(t, [P(1, 0, 'init', 1), P(200, 1, 'claude', 2000)]);
  await assert.rejects(identity.adopt(root, 'worker', 'other', { proc: gone }), /not a chief/);
  assert.equal((await identity.loadPeers(root)).worker.console, 'con');
});

test('CLI: register, bind, status, peers, rebind against real processes', async t => {
  const state = await mkdtemp(join(tmpdir(), 'bus-cli-'));
  t.after(() => rm(state, { recursive: true, force: true }));
  const env = { ...process.env, XDG_STATE_HOME: state };
  const run = (...args) => spawnSync(process.execPath, [cli, ...args], { env, encoding: 'utf8' });
  assert.equal(run('register', 'con', '--role', 'chief').status, 0);
  assert.equal(run('register', 'worker', '--role', 'worker', '--chief', 'con').status, 0);
  assert.equal(run('register', 'worker', '--role', 'worker', '--chief', 'con').status, 0);
  assert.notEqual(run('register', 'worker', '--role', 'worker', '--chief', 'other').status, 0);
  assert.notEqual(run('register', 'bad', '--role', 'wizard').status, 0);
  const child = spawn('sleep', ['30']);
  t.after(() => child.kill());
  assert.equal(run('bind', 'worker', String(child.pid)).status, 0);
  assert.notEqual(run('register', 'worker', '--role', 'worker', '--chief', 'con').status, 0);
  assert.notEqual(run('bind', 'worker', String(child.pid)).status, 0);
  assert.equal(run('status', 'worker').stdout.trim(), 'live');
  assert.notEqual(run('rebind', 'worker', String(process.pid)).status, 0);
  child.kill('SIGKILL');
  await new Promise(r => child.once('exit', r));
  assert.equal(run('status', 'worker').stdout.trim(), 'gone');
  const second = spawn('sleep', ['30']);
  t.after(() => second.kill());
  assert.equal(run('rebind', 'worker', String(second.pid)).status, 0);
  assert.equal(run('status', 'worker').stdout.trim(), 'live');
  const peers = run('peers');
  assert.notEqual(peers.status, 0);
  assert.match(peers.stderr, /identity unbound/);
  assert.equal((await stat(join(state, 'himmel/bus/peers/worker.json'))).mode & 0o777, 0o600);
});

async function oldRecord(root, name, extra = {}) {
  await writeFile(join(root, 'peers', `${name}.json`),
    JSON.stringify({ n: name, role: 'leg', launched: '2026-10-19T00:00:00.000Z', console: 'con', ...extra }) + '\n', { mode: 0o600 });
}

test('M2: role worker registers and is stored as worker', async t => {
  const { root } = await fixture(t);
  await identity.register(root, 'con', { role: 'chief' });
  const peer = await identity.register(root, 'w1', { role: 'worker', chief: 'con' });
  assert.equal(peer.role, 'worker');
  assert.equal(JSON.parse(await readFile(join(root, 'peers/w1.json'), 'utf8')).role, 'worker');
});

test('M2: edges.check gives a raw role leg peer no edge', async () => {
  const peers = {
    con: { n: 'con', role: 'chief' },
    a: { n: 'a', role: 'leg', console: 'con' },
    j: { n: 'j', role: 'judge', console: 'con', pair: 'a' },
    w: { n: 'w', role: 'worker', console: 'con', pair: 'a' },
  };
  assert.equal(edges.check(peers, 'j', 'a').ok, false);
  assert.equal(edges.check(peers, 'w', 'a').ok, false);
  assert.equal(edges.check(peers, 'a', 'w').ok, false);
  assert.equal(edges.check(peers, 'a', 'con').ok, false);
  assert.equal(edges.check(peers, 'con', 'a').ok, false);
  assert.equal(edges.check(peers, 'w', 'con').ok, true);
});

test('M2: a console that names a pair draws no pair edge (only worker, judge and consult pair)', async () => {
  const peers = {
    con: { n: 'con', role: 'chief', pair: 'w2' },
    con2: { n: 'con2', role: 'chief' },
    w2: { n: 'w2', role: 'worker', console: 'con2' },
  };
  assert.equal(edges.check(peers, 'con', 'w2').ok, false);
  assert.equal(edges.check(peers, 'w2', 'con').ok, false);
});

test('M2: --role leg is refused and a stored leg record is not read', async t => {
  const { root } = await fixture(t);
  await identity.register(root, 'con', { role: 'chief' });
  await identity.register(root, 'ok', { role: 'worker', chief: 'con' });
  await oldRecord(root, 'old3');
  await assert.rejects(identity.register(root, 'w3', { role: 'leg', chief: 'con' }), /invalid role: leg/);
  await assert.rejects(identity.status(root, 'old3'), /invalid role: leg/);
  const peers = await identity.loadPeers(root);
  assert.equal(peers.old3, undefined);
  assert.equal(peers.ok.role, 'worker');
});

test('M2: CLI refuses --role leg', async t => {
  const state = await mkdtemp(join(tmpdir(), 'bus-cli-'));
  t.after(() => rm(state, { recursive: true, force: true }));
  const run = (...args) => spawnSync(process.execPath, [cli, ...args],
    { env: { ...process.env, XDG_STATE_HOME: state }, encoding: 'utf8' });
  assert.equal(run('register', 'con', '--role', 'chief').status, 0);
  const old = run('register', 'w2', '--role', 'leg', '--chief', 'con');
  assert.notEqual(old.status, 0);
  assert.match(old.stderr, /invalid role: leg/);
  assert.equal(run('register', 'w3', '--role', 'worker', '--chief', 'con').status, 0);
});

async function cliState(t) {
  const state = await mkdtemp(join(tmpdir(), 'bus-cli-'));
  t.after(() => rm(state, { recursive: true, force: true }));
  const run = (...args) => spawnSync(process.execPath, [cli, ...args],
    { env: { ...process.env, XDG_STATE_HOME: state }, encoding: 'utf8' });
  const raw = async name => JSON.parse(await readFile(join(state, 'himmel/bus/peers', `${name}.json`), 'utf8'));
  return { state, run, raw };
}

test('M3: CLI registers role chief, --chief and --pair <worker>, the documented command', async t => {
  const { state, run, raw } = await cliState(t);
  assert.equal(run('register', 'con', '--role', 'chief').status, 0);
  assert.equal(run('register', 'w1', '--role', 'worker', '--chief', 'con').status, 0);
  const judge = run('register', 'j1', '--role', 'judge', '--chief', 'con', '--pair', 'w1');
  assert.equal(judge.status, 0, judge.stderr);
  assert.equal(run('register', 'con2', '--role', 'chief', '--predecessor', 'con').status, 0);
  assert.equal((await raw('con')).role, 'console');
  const root = await store.busRoot({ stateHome: state });
  const peers = await identity.loadPeers(root);
  assert.equal(peers.con.role, 'chief');
  assert.equal(edges.check(peers, 'w1', 'con').ok, true);
  assert.equal(edges.check(peers, 'j1', 'w1').ok, true);
  assert.equal(edges.check(peers, 'con2', 'con').ok, true);
  const missing = run('register', 'w2', '--role', 'worker');
  assert.notEqual(missing.status, 0);
  assert.match(missing.stderr, /needs --chief/);
});

test('M3: a stored role console record reads back as chief', async t => {
  const { root } = await fixture(t);
  await writeFile(join(root, 'peers', 'oldcon.json'),
    JSON.stringify({ n: 'oldcon', role: 'console', launched: '2026-10-19T00:00:00.000Z' }) + '\n', { mode: 0o600 });
  await oldRecord(root, 'oldw', { role: 'worker', console: 'oldcon' });
  const peers = await identity.loadPeers(root);
  assert.equal(peers.oldcon.role, 'chief');
  assert.equal(edges.check(peers, 'oldw', 'oldcon').ok, true);
  assert.equal(await identity.status(root, 'oldcon'), 'unbound');
  assert.equal(edges.check({ c: { n: 'c', role: 'console' }, w: { n: 'w', role: 'worker', console: 'c' } }, 'w', 'c').ok, true);
  await identity.register(root, 'succ', { role: 'chief', predecessor: 'oldcon' });
  assert.equal((await identity.succeed(root, 'oldcon', 'succ')).successor, 'succ');
});

test('M3: a reader that predates the chief role still reads every record this code writes', async t => {
  const OLD_ROLES = ['worker', 'console', 'judge', 'consult'];
  const oldReader = text => { const role = JSON.parse(text).role; if (!OLD_ROLES.includes(role)) throw new Error(`invalid role: ${role}`); return role; };
  const { root } = await fixture(t);
  const live = await fakeProc(t, chain);
  await bound(root, live);
  await identity.register(root, 'new', { role: 'chief', predecessor: 'con' });
  await identity.register(root, 'j', { role: 'judge', chief: 'con', pair: 'worker' });
  await identity.register(root, 'c', { role: 'consult', chief: 'con' });
  await identity.succeed(root, 'con', 'new');
  const names = ['con', 'worker', 'new', 'j', 'c'];
  const seen = {};
  for (const name of names) seen[name] = oldReader(await readFile(join(root, 'peers', `${name}.json`), 'utf8'));
  assert.deepEqual(seen, { con: 'console', worker: 'worker', new: 'console', j: 'judge', c: 'consult' });
  assert.equal(JSON.parse(await readFile(join(root, 'peers', 'con.json'), 'utf8')).successor, 'new');
});

test('M3: register refuses the console option', async t => {
  const { root } = await fixture(t);
  await identity.register(root, 'con', { role: 'chief' });
  await assert.rejects(identity.register(root, 'w2', { role: 'worker', console: 'con' }), /--console was renamed to --chief/);
});

test('M3: CLI accepts --role console and refuses --console', async t => {
  const { run, raw } = await cliState(t);
  assert.equal(run('register', 'con', '--role', 'console').status, 0);
  assert.equal((await raw('con')).role, 'console');
  const old = run('register', 'w3', '--role', 'worker', '--console', 'con');
  assert.notEqual(old.status, 0);
  assert.match(old.stderr, /--console was renamed to --chief/);
});

test('a 100-character session name registers, loads, formats and shows in the fleet view; 129 is refused', async t => {
  const { root } = await fixture(t);
  const long = 'w'.repeat(100);
  await identity.register(root, 'con', { role: 'chief' });
  await identity.register(root, long, { role: 'worker', chief: 'con' });
  assert.equal((await identity.loadPeers(root))[long].n, long);
  await identity.register(root, 'w'.repeat(128), { role: 'worker', chief: 'con' });
  await assert.rejects(identity.register(root, 'w'.repeat(129), { role: 'worker', chief: 'con' }), /invalid session name/);
  const deliver = await import(new URL('../lib/deliver.mjs', import.meta.url));
  const head = deliver.formatRecord({ n: 1, f: long, r: 'con', c: 1, b: 'hi' }, {});
  assert.ok(head.includes(`from ${long}:`), head);
  await store.append(root, long, { i: 'ID1', t: 1000, f: 'con', r: long, b: 'hello' });
  const agui = await import(new URL('../lib/agui.mjs', import.meta.url));
  const events = [];
  for await (const e of agui.busEvents(root)) events.push(e);
  assert.ok(events.some(e => e.delta[0].path === '/bus/msgs/ID1'));
});

const agyFix = await mkdtemp(join(tmpdir(), 'agy-lane-'));
process.on('exit', () => spawnSync('rm', ['-rf', agyFix]));
const resolvedBash = createRequire(import.meta.url)('../../../../scripts/hooks/run-hook-with-bash.js').resolveBash();
assert.equal(spawnSync(resolvedBash, [new URL('../../../../scripts/lib/fixtures/agy-lane/gen.sh', import.meta.url).pathname, agyFix]).status, 0);
const agyCases = (await readFile(join(agyFix, 'cases.tsv'), 'utf8')).trim().split('\n').slice(1).map(l => l.split('\t'));
const kindOf = found => (found === null ? 'null' : found.harness === 'agy' ? 'agy' : 'claude');

test('AGY1 nearestAgent equals the nearest column on every agy-lane fixture case', async () => {
  assert.ok(agyCases.length >= 29);
  for (const [name, start, , nearest] of agyCases) {
    assert.equal(kindOf(await identity.nearestAgent(join(agyFix, name), Number(start))), nearest, name);
  }
});

test('AGY2 the claude of a chief-spawned worker under the chief agy keeps its own identity (LEG claude)', async () => {
  const found = await identity.nearestAgent(join(agyFix, 'claude-leg-under-agy-chief'), 100);
  assert.equal(found.pid, 101);
  assert.notEqual(found.harness, 'agy');
  const plain = await identity.nearestAgent(join(agyFix, 'claude-under-agy-chief'), 100);
  assert.equal(plain.harness, 'agy');
  assert.equal(plain.pid, 102);
});

test('AGY3 bind of the chief agy pid from inside the chief tree succeeds', async t => {
  const { root } = await fixture(t);
  await identity.register(root, 'neon', { role: 'chief' });
  const proc = join(agyFix, 'agy-chief');
  await identity.bind(root, 'neon', 101, { proc, caller: 100 });
  assert.equal((await identity.loadPeers(root)).neon.pid, 101);
});

test('AGY4 bind of an agy pid from a worker tree is refused, and a claude pid still binds', async t => {
  const { root } = await fixture(t);
  await identity.register(root, 'neon', { role: 'chief' });
  await identity.register(root, 'cl', { role: 'chief' });
  const proc = join(agyFix, 'claude-under-agy-worker');
  await assert.rejects(identity.bind(root, 'neon', 102, { proc, caller: 100 }), /agy/);
  assert.equal((await identity.loadPeers(root)).neon.pid, undefined);
  await identity.bind(root, 'cl', 101, { proc, caller: 100 });
  assert.equal((await identity.loadPeers(root)).cl.pid, 101);
});

test('AGY5 rebind of a chief name is refused after an agy bind', async t => {
  const { root } = await fixture(t);
  await identity.register(root, 'neon', { role: 'chief' });
  const proc = join(agyFix, 'agy-chief');
  await identity.bind(root, 'neon', 101, { proc, caller: 100 });
  await assert.rejects(identity.rebind(root, 'neon', 101, { proc, caller: 100 }), /cannot be rebound/);
});

test('AGY5b two agy-chief registrations of different names from one agy pid race: exactly one is published', async t => {
  const { root } = await fixture(t);
  const proc = join(agyFix, 'agy-chief');
  const runs = await Promise.allSettled(['neon-a', 'neon-b'].map(n => identity.registerAgyChief(root, n, { proc, pid: 100 })));
  assert.equal(runs.filter(r => r.status === 'fulfilled').length, 1);
  const bound = Object.values(await identity.loadPeers(root)).filter(p => p.pid === 101);
  assert.equal(bound.length, 1);
});

async function agyTree(t, start) {
  const proc = await mkdtemp(join(tmpdir(), 'agy-tree-'));
  t.after(() => rm(proc, { recursive: true, force: true }));
  await cp(join(agyFix, 'agy-chief'), proc, { recursive: true });
  const stat101 = join(proc, '101', 'stat');
  await writeFile(stat101, (await readFile(stat101, 'utf8')).replace(' 1101 ', ` ${start} `));
  return proc;
}

test('AGY5c two agy-chief candidates of different names racing to succeed one dead predecessor never publish the loser', async t => {
  for (let round = 0; round < 10; round++) {
    const { root } = await fixture(t);
    await identity.registerAgyChief(root, 'neon-old', { proc: await agyTree(t, 1500), pid: 100 });
    const lanes = [['neon-a', await agyTree(t, 1600)], ['neon-b', await agyTree(t, 1700)]];
    const seen = new Set();
    let racing = true;
    const watch = (async () => {
      while (racing) {
        for (const name of Object.keys(await identity.loadPeers(root))) seen.add(name);
        await new Promise(resolve => setImmediate(resolve));
      }
    })();
    const runs = await Promise.allSettled(lanes.map(([n, proc]) => identity.registerAgyChief(root, n, { proc, pid: 100, predecessor: 'neon-old' })));
    racing = false;
    await watch;
    assert.equal(runs.filter(r => r.status === 'fulfilled').length, 1, `round ${round}`);
    const peers = await identity.loadPeers(root);
    const winner = peers['neon-old'].successor;
    const loser = lanes.map(([n]) => n).find(n => n !== winner);
    assert.ok(winner && peers[winner], `round ${round}`);
    assert.ok(!seen.has(loser), `round ${round}: the losing candidate ${loser} was visible to a reader`);
    assert.equal(peers[loser], undefined);
  }
});

test('AGY5d a candidate whose name is already taken never stamps the dead predecessor, even for a reader', async t => {
  for (let round = 0; round < 20; round++) {
    const { root } = await fixture(t);
    await identity.registerAgyChief(root, 'neon-old', { proc: await agyTree(t, 1500), pid: 100 });
    await identity.registerAgyChief(root, 'neon-a', { proc: await agyTree(t, 1600), pid: 100 });
    const proc = await agyTree(t, 1700);
    let stamped = false;
    let racing = true;
    const watch = (async () => {
      while (racing) {
        if ((await identity.loadPeers(root))['neon-old'].successor !== undefined) stamped = true;
        await new Promise(resolve => setImmediate(resolve));
      }
    })();
    const run = await Promise.allSettled([identity.registerAgyChief(root, 'neon-a', { proc, pid: 100, predecessor: 'neon-old' })]);
    racing = false;
    await watch;
    assert.equal(run[0].status, 'rejected', `round ${round}`);
    assert.match(run[0].reason.message, /name already registered: neon-a/, `round ${round}`);
    assert.ok(!stamped, `round ${round}: a reader saw the dead predecessor stamped by a candidate that never published`);
    assert.equal((await identity.loadPeers(root))['neon-old'].successor, undefined, `round ${round}`);
  }
});

test('AGY6 mutation control: the cap is 64 processes, so a claude at the 64th is found and one at the 65th is not', async t => {
  const chainTo = n => [P(1, 0, 'init', 1), ...Array.from({ length: n }, (_, i) => P(1000 + i, i === n - 1 ? 1 : 1001 + i, i === n - 1 ? 'claude' : 'bash', 5000 + i))];
  const at64 = await fakeProc(t, chainTo(64));
  const at65 = await fakeProc(t, chainTo(65));
  assert.equal(kindOf(await identity.nearestAgent(at64, 1000)), 'claude');
  assert.equal(kindOf(await identity.nearestAgent(at65, 1000)), 'null');
});
