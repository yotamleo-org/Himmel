import { readFile, readdir, readlink, link, rename, unlink } from 'node:fs/promises';
import { constants } from 'node:fs';
import { basename, join } from 'node:path';
import { randomBytes } from 'node:crypto';
import { openChainFile, withChainLock } from '../../../../scripts/telegram/bus.ts';
import * as store from './store.mjs';
import { canonRole } from './edges.mjs';

const NAME = store.SESSION_NAME;
const ROLES = ['worker', 'chief', 'judge', 'consult'];

function roleOf(value) {
  const role = canonRole(value);
  if (!ROLES.includes(role)) throw new Error(`invalid role: ${value} (one of ${ROLES.join('|')})`);
  return role;
}
const stored = role => (role === 'chief' ? 'console' : role);
const UNBOUND = { error: 'identity unbound' };

function checkName(name) {
  if (!NAME.test(name)) throw new Error(`invalid session name: ${name}`);
}

export async function procStat(proc, pid) {
  let text;
  try { text = await readFile(join(proc, String(pid), 'stat'), 'utf8'); }
  catch (error) { if (error.code === 'ENOENT' || error.code === 'ESRCH') return null; throw error; }
  const open = text.indexOf('('), close = text.lastIndexOf(')');
  if (open < 0 || close < open) return null;
  const rest = text.slice(close + 2).split(' ');
  return { comm: text.slice(open + 1, close), ppid: Number(rest[1]), start: rest[19] };
}

const AGY_CHIEF_HOME = '1a5045050284d6c5bb3f3e1d80827a0b8b7183357b6a28544549bb59804fdbae';
const MAX_PROCS = 64;

async function kindOf(proc, pid, comm) {
  let exe = null;
  try { exe = (await readlink(join(proc, String(pid), 'exe'))).replace(/ \(deleted\)$/, ''); } catch { }
  const base = exe === null ? '' : basename(exe);
  if (base === 'agy') return 'agy';
  if (base === 'claude' || (exe !== null && /\/claude\/versions\//.test(exe))) return 'claude';
  if (base === '' && comm === 'agy') return 'agy';
  if (comm === 'claude') return 'claude';
  return (base || comm) === 't3code' ? 't3code' : 'other';
}

async function zeroSplit(proc, pid, file) {
  try { return (await readFile(join(proc, String(pid), file), 'latin1')).split('\0'); } catch { return null; }
}

export async function nearestAgent(proc, pid) {
  const hops = [];
  let exhausted = false;
  for (let at = pid; ; ) {
    const st = await procStat(proc, at);
    if (!st) return null;
    hops.push({ pid: at, start: st.start, kind: await kindOf(proc, at, st.comm) });
    if (at === 1 || st.ppid === 0) break;
    if (hops.length >= MAX_PROCS) { exhausted = true; break; }
    at = st.ppid;
  }
  const claude = hops.find(h => h.kind === 'claude');
  const o = hops.findLastIndex(h => h.kind === 'agy');
  if (o < 0) return claude ? { pid: claude.pid, start: claude.start } : null;
  if (exhausted || hops[o + 1]?.kind !== 't3code') return null;
  if (hops.slice(o + 1).some(h => h.kind === 'agy' || h.kind === 'claude')) return null;
  const argv = await zeroSplit(proc, hops[o].pid, 'cmdline');
  if (!argv || !argv.some((tok, i) => argv[i - 1] === '--gemini-dir' && basename(tok) === AGY_CHIEF_HOME)) return null;
  const agents = [];
  for (const h of hops.slice(0, o + 1)) {
    if (h.kind !== 'agy' && h.kind !== 'claude') continue;
    const env = await zeroSplit(proc, h.pid, 'environ');
    if (!env) return null;
    agents.push({ ...h, marker: env.includes('HIMMEL_CONSOLE=1'), leg: env.some(kv => /^HIMMEL_CONSOLE_LEG=./.test(kv)) });
  }
  const outer = agents[agents.length - 1];
  if (!outer.marker || outer.leg) return null;
  const below = agents.slice(0, -1);
  const legClaude = below.find(h => h.kind === 'claude' && h.leg);
  if (legClaude) return { pid: legClaude.pid, start: legClaude.start };
  if (below.some(h => h.leg)) return null;
  return { pid: outer.pid, start: outer.start, harness: 'agy' };
}

async function refuseAgy(proc, pid, caller) {
  const st = await procStat(proc, pid);
  if (!st || await kindOf(proc, pid, st.comm) !== 'agy') return;
  const found = caller === undefined ? null : await nearestAgent(proc, caller);
  if (found?.harness === 'agy' && found.pid === pid) return;
  throw new Error(`process ${pid} is an agy: it binds only from inside its own chief thread`);
}

const peersDir = root => join(root, 'peers');
const peerFile = (root, name) => join(peersDir(root), name + '.json');
const registryLock = root => join(root, 'lock', '.peers');

async function readPeer(root, name) {
  checkName(name);
  let handle;
  try { handle = await openChainFile(peerFile(root, name), constants.O_RDONLY); }
  catch (error) { if (error.code === 'ENOENT') return null; throw error; }
  try {
    const peer = JSON.parse(await handle.readFile('utf8'));
    return peer.role === undefined ? peer : { ...peer, role: roleOf(peer.role) };
  } finally { await handle.close(); }
}

async function temp(root, name, data) {
  const path = join(peersDir(root), `.${name}.${randomBytes(6).toString('hex')}.tmp`);
  const handle = await openChainFile(path, constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL);
  try { await handle.writeFile(JSON.stringify(data) + '\n'); } finally { await handle.close(); }
  return path;
}

async function replace(root, name, next) {
  const path = await temp(root, name, { ...next, role: stored(next.role) });
  try { await rename(path, peerFile(root, name)); } catch (error) { await unlink(path).catch(() => {}); throw error; }
}

async function update(root, name, change) {
  return withChainLock(registryLock(root), async () => {
    const peer = await readPeer(root, name);
    if (!peer) throw new Error(`unknown session: ${name}`);
    const next = await change(peer);
    await replace(root, name, next);
    return next;
  });
}

export async function loadPeers(root) {
  const peers = {};
  for (const file of await readdir(peersDir(root))) {
    const stem = file.endsWith('.json') ? file.slice(0, -'.json'.length) : '';
    if (!NAME.test(stem)) continue;
    try { const peer = await readPeer(root, stem); if (peer) peers[stem] = peer; } catch { }
  }
  return peers;
}

export async function register(root, name, { role: given, chief, console: old, pair, predecessor, proc = '/proc' } = {}) {
  checkName(name);
  if (old !== undefined) throw new Error('--console was renamed to --chief');
  const owner = chief;
  const role = roleOf(given);
  if (role !== 'chief' && !owner) throw new Error(`role ${role} needs --chief`);
  for (const other of [owner, pair, predecessor]) if (other !== undefined) checkName(other);
  const peer = { n: name, role, launched: new Date().toISOString() };
  if (owner) peer.console = owner;
  if (pair) peer.pair = pair;
  if (predecessor) peer.predecessor = predecessor;
  const path = await temp(root, name, { ...peer, role: stored(peer.role) });
  try { await link(path, peerFile(root, name)); }
  catch (error) {
    if (error.code !== 'EEXIST') throw error;
    const held = await readPeer(root, name);
    const kept = held && ['role', 'pair', 'predecessor'].every(key => held[key] === peer[key]);
    const sameChief = held?.console === peer.console;
    if (kept && sameChief && held.pid === undefined) return held;
    if (kept && role !== 'chief' && (sameChief || await succeeds(root, peer.console, held.console))) {
      return reclaim(root, name, peer, proc);
    }
    throw new Error(await refusal(root, name, held, peer, proc));
  }
  finally { await unlink(path).catch(() => {}); }
  return peer;
}

async function reclaim(root, name, peer, proc) {
  return update(root, name, async held => {
    if (held.pid !== undefined && await status(root, name, { proc }) === 'live') {
      throw new Error(await refusal(root, name, held, peer, proc));
    }
    return peer;
  });
}

async function succeeds(root, next, old) {
  if (!next || !old) return false;
  try { await chainTo(root, next, old); return true; } catch { return false; }
}

async function refusal(root, name, held, peer, proc) {
  const head = `name already registered: ${name}`;
  if (!held) return head;
  if (held.pid !== undefined && await status(root, name, { proc }).catch(() => 'gone') === 'live') {
    return `${head} (live holder pid ${held.pid}) - wait for pid ${held.pid} to exit, or launch under a new name`;
  }
  const dead = held.pid === undefined ? '' : `, dead holder pid ${held.pid}`;
  const differs = ['role', 'pair', 'predecessor'].filter(key => held[key] !== peer[key]);
  if (differs.length) {
    const show = p => differs.map(key => `${key} ${p[key] ?? 'none'}`).join(', ');
    return `${head} (held with ${show(held)}${dead}; this launch asks for ${show(peer)}) `
      + `- relaunch with the held ${differs.join(' and ')}, or launch under a new name`;
  }
  if (peer.role === 'chief') {
    return `${head} (a chief name${dead}) - a chief name is single-use: launch the chief under a new name`;
  }
  const as = p => `${p.role}${p.console ? ` under chief ${p.console}` : ''}`;
  return `${head} (held as ${as(held)}${dead}; this launch asks for ${as(peer)}, which does not succeed it) `
    + '- relaunch from the holding chief or a chief that succeeds it, or launch under a new name';
}

async function start(proc, pid) {
  const st = Number.isSafeInteger(pid) && pid > 1 ? await procStat(proc, pid) : null;
  if (!st) throw new Error(`no such process: ${pid}`);
  return st.start;
}

async function unclaimed(root, name, pid, begun) {
  for (const [other, p] of Object.entries(await loadPeers(root))) {
    if (other !== name && p.pid === pid && p.start === begun) throw new Error(`process ${pid} is already bound to ${other}`);
  }
}

export async function status(root, name, { proc = '/proc' } = {}) {
  const peer = await readPeer(root, name);
  if (!peer) throw new Error(`unknown session: ${name}`);
  if (peer.pid === undefined) return 'unbound';
  const st = await procStat(proc, peer.pid);
  return st && st.start === peer.start ? 'live' : 'gone';
}

export async function bind(root, name, pid, { proc = '/proc', caller } = {}) {
  const begun = await start(proc, pid);
  await refuseAgy(proc, pid, caller);
  return update(root, name, async peer => {
    if (peer.pid !== undefined) throw new Error(`already bound: ${name}`);
    await unclaimed(root, name, pid, begun);
    return { ...peer, pid, start: begun };
  });
}

export async function rebind(root, name, pid, { proc = '/proc', caller } = {}) {
  const begun = await start(proc, pid);
  await refuseAgy(proc, pid, caller);
  return update(root, name, async peer => {
    if (peer.role === 'chief') throw new Error(`a chief name cannot be rebound: ${name}`);
    if (peer.pid === undefined) throw new Error(`not bound yet (use bind): ${name}`);
    if (await status(root, name, { proc }) === 'live') throw new Error(`bound pid is still live: ${name}`);
    await unclaimed(root, name, pid, begun);
    return { ...peer, pid, start: begun };
  });
}

const MAX_HOPS = 64;

async function chainTo(root, next, old) {
  const target = await readPeer(root, next);
  if (!target) throw new Error(`unknown session: ${next}`);
  if (target.role !== 'chief') throw new Error(`${next} is not a chief`);
  const hops = [];
  for (let to = next, at = target; ; ) {
    const from = at.predecessor;
    if (!from || from === next || hops.length >= MAX_HOPS) throw new Error(`${next} does not succeed ${old}`);
    hops.unshift({ from, to });
    if (from === old) return hops;
    at = await readPeer(root, from);
    if (at?.role !== 'chief') throw new Error(`${next} does not succeed ${old}`);
    to = from;
  }
}

export async function succeed(root, name, next) {
  checkName(next);
  const target = await readPeer(root, next);
  if (!target) throw new Error(`unknown session: ${next}`);
  if (target.role !== 'chief') throw new Error(`${next} is not a chief`);
  return update(root, name, peer => {
    if (peer.role !== 'chief') throw new Error(`${name} is not a chief`);
    if (target.predecessor !== name) throw new Error(`${next} does not succeed ${name}`);
    if (peer.successor === next) return peer;
    if (peer.successor) throw new Error(`${name} already stamped ${peer.successor}`);
    return { ...peer, successor: next };
  });
}

export async function registerAgyChief(root, name, { predecessor, proc = '/proc', pid = process.pid } = {}) {
  checkName(name);
  if (/register|bind/i.test(name)) throw new Error(`a chief name cannot hold register or bind: ${name}`);
  const found = await nearestAgent(proc, pid);
  if (found?.harness !== 'agy') throw new Error('agy-chief runs only from inside the Antigravity chief thread');
  const peer = { n: name, role: 'chief', harness: 'agy', launched: new Date().toISOString(), pid: found.pid, start: found.start };
  if (predecessor !== undefined) peer.predecessor = predecessor;
  await withChainLock(registryLock(root), async () => {
    await unclaimed(root, name, found.pid, found.start);
    let old;
    if (predecessor !== undefined) {
      checkName(predecessor);
      old = await readPeer(root, predecessor);
      if (!old) throw new Error(`unknown session: ${predecessor}`);
      if (old.role !== 'chief') throw new Error(`${predecessor} is not a chief`);
      if (old.harness !== 'agy') throw new Error(`${predecessor} was not registered by agy-chief`);
      if (old.successor) throw new Error(`${predecessor} already stamped ${old.successor}`);
      if (await status(root, predecessor, { proc }) === 'live') throw new Error(`${predecessor} is still live`);
    }
    if (await readPeer(root, name)) throw new Error(`name already registered: ${name}`);
    const path = await temp(root, name, { ...peer, role: stored(peer.role) });
    try { await link(path, peerFile(root, name)); }
    catch (error) { throw error.code === 'EEXIST' ? new Error(`name already registered: ${name}`) : error; }
    finally { await unlink(path).catch(() => {}); }
    if (old) {
      try { await replace(root, predecessor, { ...old, successor: name }); }
      catch (error) { await unlink(peerFile(root, name)).catch(() => {}); throw error; }
    }
  });
  return peer;
}

export async function deliveryTarget(root, peers, from, to, { proc = '/proc' } = {}) {
  if (canonRole(peers[from]?.role) === 'chief' || canonRole(peers[to]?.role) !== 'chief') return to;
  let target = to;
  const seen = new Set([to]);
  for (let at = peers[to].successor; at && !seen.has(at) && seen.size <= MAX_HOPS; at = peers[at]?.successor) {
    seen.add(at);
    if (canonRole(peers[at]?.role) !== 'chief') break;
    if (await status(root, at, { proc }) === 'live') target = at;
  }
  return target;
}

export async function adopt(root, name, next, { proc = '/proc' } = {}) {
  checkName(next);
  return update(root, name, async peer => {
    const old = peer.console;
    if (!old) throw new Error(`${name} has no console to replace`);
    if (old === next) return peer;
    const hops = await chainTo(root, next, old);
    const records = await store.scan(root, name);
    const relayed = (from, to) => {
      const names = new RegExp(`(^|[^A-Za-z0-9._-])${to.replace(/[.]/g, '\\.')}($|[^A-Za-z0-9._-])`);
      return records.some(r => r.f === from && typeof r.b === 'string' && names.test(r.b));
    };
    for (const { from, to } of hops) {
      if ((await readPeer(root, from))?.successor === to) continue;
      const state = await status(root, from, { proc });
      if (hops.length > 1 && state === 'live') throw new Error(`chief ${from} on the chain to ${next} is still live`);
      if (state !== 'gone' && !relayed(from, to)) throw new Error(`${from === old ? 'old ' : ''}chief ${from} is not gone and sent no relay naming ${to}`);
    }
    return { ...peer, console: next };
  });
}

export async function resolveIdentity(root, { proc = '/proc', pid = process.pid } = {}) {
  const found = await nearestAgent(proc, pid);
  if (!found) return UNBOUND;
  const matches = Object.entries(await loadPeers(root)).filter(([, p]) => p.pid === found.pid && p.start === found.start);
  return matches.length === 1 ? { name: matches[0][0] } : UNBOUND;
}
