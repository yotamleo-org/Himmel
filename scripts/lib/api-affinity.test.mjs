// the account pin store. No provider calls or credentials.
// Promise: a pin that outlives its hold, a pin write that damages credit state, a read
// that blocks on a FIFO, and a waiting write that trusts a check made before the lock.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import {
  existsSync, linkSync, lstatSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, readlinkSync, realpathSync,
  renameSync, rmdirSync, rmSync, statSync, symlinkSync, utimesSync, writeFileSync,
} from 'node:fs';
import { tmpdir } from 'node:os';
import { basename, dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const SUT = join(HERE, 'api-affinity.mjs');
const ROOT = realpathSync(mkdtempSync(join(tmpdir(), 'api-affinity-')));
process.on('exit', () => rmSync(ROOT, { recursive: true, force: true }));

const T = 1797990000;
const KIND = 'judge';
const MODEL = 'claude-opus-5-6';
const KEY = `${KIND}|${MODEL}`;

const roster = (ledger) => ({ version: 1, enforce_budget: true, ledger_path: ledger,
  accounts: { A: { organization_id: 'org-a', cycle_id: 'cycle-a', cap_usd: '1.00' } } });
const ledgerDoc = () => ({ version: 1, accounts: {} });
const snapshotDoc = () => ({ version: 1, accounts: {} });
const rolesDoc = () => ({ version: 1, roles: { judge: ['A'] } });
const pinDoc = (over = {}) => ({ version: 1, pins: { [KEY]: { account: 'A', since: T, until: T + 300, ...over } } });
const json = (path, doc) => { mkdirSync(dirname(path), { recursive: true }); writeFileSync(path, JSON.stringify(doc)); };

function fixture({ config, ledger, snapshot } = {}) {
  const dir = mkdtempSync(join(ROOT, 'case-'));
  const paths = {
    dir, store: join(dir, 'affinity.json'), lock: join(dir, 'affinity.json.lock'),
    config: config ? config(dir) : join(dir, 'config.json'),
    ledger: ledger ? ledger(dir) : join(dir, 'ledger.json'),
    snapshot: snapshot ? snapshot(dir) : join(dir, 'snapshot.json'),
    roles: join(dir, 'roles.json'),
  };
  json(paths.config, roster(paths.ledger));
  const env = { PATH: process.env.PATH, HOME: dir, TMPDIR: dir,
    HIMMEL_API_CREDIT_CONFIG: paths.config, HIMMEL_API_CREDIT_SNAPSHOT: paths.snapshot };
  return { ...paths, env };
}

const getArgs = (kind = KIND, model = MODEL) => ['get', '--kind', kind, '--model', model];
const setArgs = ({ kind = KIND, model = MODEL, account = 'A', ttl = '300', kept = false } = {}) =>
  ['set', '--kind', kind, '--model', model, '--account', account, '--ttl', ttl, ...(kept ? ['--kept'] : [])];
const run = (f, args, now = T) => spawnSync(process.execPath, [SUT, ...args],
  { env: { ...f.env, HIMMEL_API_AFFINITY_NOW: String(now) }, encoding: 'utf8', timeout: 5000 });
const set = (f, o, now) => {
  const r = run(f, setArgs(o), now);
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.stderr, '');
  assert.equal(r.stdout, '');
};
const get = (f, now, kind) => {
  const r = run(f, getArgs(kind), now);
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.stderr, '');
  return r.stdout.trim();
};
const pins = (f) => JSON.parse(readFileSync(f.store, 'utf8')).pins;
const store = (f, o) => json(f.store, pinDoc(o));

function tree(dir, out = {}, prefix = '') {
  for (const name of readdirSync(dir).sort()) {
    const path = join(dir, name);
    const s = lstatSync(path);
    const rel = `${prefix}${name}`;
    if (s.isSymbolicLink()) out[rel] = `link ${s.ino} ${readlinkSync(path)}`;
    else if (s.isDirectory()) { out[rel] = `dir ${s.ino}`; tree(path, out, `${rel}/`); }
    else if (s.isFile()) out[rel] = `file ${s.ino} ${readFileSync(path, 'utf8')}`;
    else out[rel] = `other ${s.ino}`;
  }
  return out;
}
function oneNote(r, want = /./) {
  assert.equal(r.status, 0, `${r.signal} ${r.stderr}`);
  const lines = r.stderr.split('\n').filter(Boolean);
  assert.equal(lines.length, 1, r.stderr);
  assert.match(lines[0], /^api-affinity: /);
  assert.match(lines[0], want);
  assert.doesNotMatch(lines[0], /\b(delete|remove|rm)\b/i);
}
function refused(f, args, want, now = T) {
  const before = tree(f.dir);
  const r = run(f, args, now);
  oneNote(r, want);
  assert.equal(r.stdout, '');
  assert.deepEqual(tree(f.dir), before);
}
const lit = (text) => new RegExp(text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'));

test('S1 a pin is read until its end and dropped from then on', () => {
  const f = fixture();
  set(f, { account: 'B' }, T);
  assert.equal(statSync(f.store).mode & 0o777, 0o600);
  assert.deepEqual(pins(f)[KEY], { account: 'B', since: T, until: T + 300 });
  assert.equal(get(f, T + 299), 'B');
  assert.equal(get(f, T + 300), '');
  assert.equal(get(f, T + 301), '');
  assert.equal(get(f, T, 'critic'), '');
  set(f, { kind: 'critic' }, T + 299);
  assert.ok(pins(f)[KEY]);
  for (const late of [300, 301]) {
    store(f);
    set(f, { kind: 'critic' }, T + late);
    assert.deepEqual(Object.keys(pins(f)), [`critic|${MODEL}`]);
  }
});

test('S1 an out-of-range clock cannot expire other pins or write an invalid date', () => {
  const f = fixture();
  set(f, {}, T);
  for (const now of [Number.MAX_SAFE_INTEGER, '9'.repeat(400)]) {
    refused(f, setArgs({ kind: 'critic' }), /clock/, now);
  }
});

test('S1 the one-hour hold ends a kept pin', () => {
  const f = fixture();
  set(f, { ttl: '3600' }, T);
  set(f, { ttl: '3600', kept: true }, T + 3500);
  assert.deepEqual(pins(f)[KEY], { account: 'A', since: T, until: T + 7100 });
  assert.equal(get(f, T + 3600), 'A');
  assert.equal(get(f, T + 3601), '');
  refused(f, setArgs({ ttl: '3600', kept: true }), /past its one-hour hold/, T + 3601);
  set(f, { ttl: '3600', kept: true }, T + 3600);
  assert.deepEqual(pins(f)[KEY], { account: 'A', since: T, until: T + 7200 });
});

test('S1 --kept keeps since for the same account only', () => {
  const f = fixture();
  set(f, {}, T);
  set(f, { kept: true }, T + 100);
  assert.deepEqual(pins(f)[KEY], { account: 'A', since: T, until: T + 400 });
  set(f, { account: 'B', kept: true }, T + 200);
  assert.deepEqual(pins(f)[KEY], { account: 'B', since: T + 200, until: T + 500 });
  set(f, { account: 'B' }, T + 300);
  assert.deepEqual(pins(f)[KEY], { account: 'B', since: T + 300, until: T + 600 });
});

test('S1 a kept refresh never restarts a hold', () => {
  const gone = fixture();
  set(gone, { ttl: '3600' }, T);
  set(gone, { kind: 'critic' }, T + 3650);
  refused(gone, setArgs({ ttl: '3600', kept: true }), lit(`the kept pin for ${KEY} is gone`), T + 3700);

  const old = fixture();
  set(old, { ttl: '3600' }, T);
  refused(old, setArgs({ ttl: '3600', kept: true }), lit(`the kept pin for ${KEY} is past its one-hour hold`), T + 3700);
  set(old, { ttl: '3600', kept: true }, T + 3500);
  assert.deepEqual(pins(old)[KEY], { account: 'A', since: T, until: T + 7100 });

  const expired = fixture();
  set(expired, {}, T);
  set(expired, { kept: true }, T + 400);
  assert.deepEqual(pins(expired)[KEY], { account: 'A', since: T, until: T + 700 });
});

test('S1 a bad argument exits 2 and writes nothing', () => {
  const f = fixture();
  const bad = [[], ['put'], ['get'], ['get', '--kind', KIND], ['get', '--model', MODEL],
    [...getArgs(), '--kind', 'critic'], [...getArgs(), '--bogus', 'x'], [...getArgs(), '--kept'], getArgs('a|b'), getArgs(''),
    setArgs({ account: 'E' }), setArgs({ account: 'a' }), setArgs({ ttl: '600' }), [...setArgs({ kept: true }), '--kept'],
    setArgs().slice(0, -2), [...setArgs(), '--ttl']];
  const before = tree(f.dir);
  for (const args of bad) {
    const r = run(f, args);
    assert.equal(r.status, 2, `${args.join(' ')}: ${r.stderr}`);
    assert.equal(r.stdout, '');
    assert.match(r.stderr, /^api-affinity: /);
  }
  assert.deepEqual(tree(f.dir), before);
});

test('S1 a model that is not a current full ID gets no pin', () => {
  const f = fixture();
  store(f);
  for (const model of ['opus', 'claude-nothing-1', 'claude-sonnet-5-5']) {
    refused(f, getArgs(KIND, model), /not a current model/);
    refused(f, setArgs({ model }), /not a current model/);
  }
});

test('S1 the read rule: a store that is not one regular file reads as no pin', () => {
  const fifo = fixture();
  assert.equal(spawnSync('mkfifo', [fifo.store]).status, 0);
  refused(fifo, getArgs(), lit(fifo.store));

  const toFifo = fixture();
  assert.equal(spawnSync('mkfifo', [join(toFifo.dir, 'fifo')]).status, 0);
  symlinkSync(join(toFifo.dir, 'fifo'), toFifo.store);
  refused(toFifo, getArgs(), lit(toFifo.store));

  const toStore = fixture();
  json(join(toStore.dir, 'elsewhere.json'), pinDoc());
  symlinkSync(join(toStore.dir, 'elsewhere.json'), toStore.store);
  refused(toStore, getArgs(), lit(toStore.store));

  const twice = fixture();
  store(twice);
  linkSync(twice.store, join(twice.dir, 'second-name'));
  refused(twice, getArgs(), lit(twice.store));

  const folder = fixture();
  mkdirSync(folder.store);
  refused(folder, getArgs(), lit(folder.store));
});

test('S1 the read rule: a broken or bad store reads as no pin, a missing one silently', () => {
  assert.equal(get(fixture(), T), '');
  for (const text of ['', 'not json', '[]', '{"version":2,"pins":{}}', '{"version":1}', '{"version":1,"pins":[]}',
    '{"version":1,"pins":{},"extra":1}', JSON.stringify(pinDoc({ account: 'E' })), JSON.stringify(pinDoc({ since: String(T) })),
    JSON.stringify(pinDoc({ until: 1.5 })), JSON.stringify({ version: 1, pins: { [KEY]: null } })]) {
    const f = fixture();
    writeFileSync(f.store, text);
    refused(f, getArgs(), lit(f.store));
  }
});

test('S1 write: the first set needs no store and no lock', () => {
  const f = fixture();
  assert.equal(existsSync(f.store), false);
  assert.equal(existsSync(f.lock), false);
  set(f, {}, T);
  assert.equal(get(f, T), 'A');
  assert.equal(existsSync(f.lock), false);
});

test('S1 write: a recognized store is replaced, a bad entry dropped', () => {
  const f = fixture();
  json(f.store, { version: 1, pins: { 'critic|x': { account: 'E', since: T, until: T + 300 } } });
  set(f, {}, T);
  assert.deepEqual(Object.keys(pins(f)), [KEY]);
});

test('S1 write: a file at the store path that is not a pin store stays', () => {
  for (const text of [JSON.stringify(ledgerDoc()), JSON.stringify(roster('/nowhere/l.json')), JSON.stringify(snapshotDoc()),
    JSON.stringify(rolesDoc()), 'not json', '', '{"version":2,"pins":{}}', '{"version":1,"pins":{},"extra":1}']) {
    const f = fixture();
    writeFileSync(f.store, text);
    refused(f, setArgs(), lit(f.store));
  }
});

test('S1 write: a link, a second name, a folder or a FIFO at the store path stays', () => {
  const linked = fixture();
  json(join(linked.dir, 'elsewhere.json'), pinDoc());
  symlinkSync(join(linked.dir, 'elsewhere.json'), linked.store);
  const twice = fixture();
  store(twice);
  linkSync(twice.store, join(twice.dir, 'second-name'));
  const folder = fixture();
  mkdirSync(folder.store);
  const fifo = fixture();
  assert.equal(spawnSync('mkfifo', [fifo.store]).status, 0);
  for (const f of [linked, twice, folder, fifo]) refused(f, setArgs(), lit(f.store));
});

test('S1 write: the store path as a ledger that does not exist yet, through two links', () => {
  const dir = mkdtempSync(join(ROOT, 'two-links-'));
  mkdirSync(join(dir, 'real'));
  symlinkSync(join(dir, 'real'), join(dir, 'one'));
  symlinkSync(join(dir, 'real'), join(dir, 'two'));
  const f = fixture({ config: () => join(dir, 'one', 'config.json'), ledger: () => join(dir, 'two', 'affinity.json') });
  refused(f, setArgs(), /is the configured ledger/);
  assert.equal(existsSync(join(dir, 'real', 'affinity.json')), false);
});

test('S1 write: the store path as the effective snapshot, present and absent', () => {
  for (const present of [true, false]) {
    const f = fixture({ snapshot: (d) => join(d, 'affinity.json') });
    if (present) json(f.snapshot, snapshotDoc());
    refused(f, setArgs(), lit(`${f.store} is the configured credit snapshot`));
    assert.equal(existsSync(f.store), present);
  }
});

test('S1 write: a link at the snapshot or the role map stops the write, wherever it points', () => {
  for (const [name, doc, what] of [['current.json', snapshotDoc(), 'credit snapshot'], ['roles.json', rolesDoc(), 'role map']]) {
    for (const target of ['store', 'absent', 'valid']) {
      const f = fixture({ snapshot: (d) => join(d, 'current.json') });
      const to = target === 'store' ? f.store : join(f.dir, `${target}-target.json`);
      if (target === 'valid') json(to, doc);
      const link = join(f.dir, name);
      symlinkSync(to, link);
      refused(f, setArgs(), new RegExp(`${lit(link).source}.*${what}`));
      assert.equal(existsSync(f.store), false);
    }
  }
});

test('S1 write: a link at the roster or the ledger stops the write', () => {
  const linkedRoster = fixture();
  const real = join(linkedRoster.dir, 'real-config.json');
  writeFileSync(real, readFileSync(linkedRoster.config));
  rmSync(linkedRoster.config);
  symlinkSync(real, linkedRoster.config);
  refused(linkedRoster, setArgs(), new RegExp(`${lit(linkedRoster.config).source}.*roster`));

  const linkedLedger = fixture();
  json(join(linkedLedger.dir, 'real-ledger.json'), ledgerDoc());
  symlinkSync(join(linkedLedger.dir, 'real-ledger.json'), linkedLedger.ledger);
  refused(linkedLedger, setArgs(), new RegExp(`${lit(linkedLedger.ledger).source}.*ledger`));
});

test('S1 write: an unreadable roster or a missing parent of a protected path stops the write', () => {
  const broken = fixture();
  writeFileSync(broken.config, '{');
  refused(broken, setArgs(), lit(broken.config));
  const noParent = fixture({ snapshot: (d) => join(d, 'no-such-folder', 'snapshot.json') });
  refused(noParent, setArgs(), lit('no-such-folder'));
});

const VARIANTS = ['Affinity.json', 'AFFINITY.JSON', 'affinity.jſon', 'Affinity.json.lock', 'AFFINITY.JSON.LOCK', 'affinity.json.lock'];

test('S1 write: a case variant of the store or lock name counts as the same place', () => {
  for (const name of VARIANTS) {
    for (const [role, word, doc] of [['config', 'roster', null], ['ledger', 'ledger', ledgerDoc()], ['snapshot', 'credit snapshot', snapshotDoc()]]) {
      for (const present of role === 'config' ? [true] : [true, false]) {
        const f = fixture({ [role]: (d) => join(d, name) });
        if (present && doc) json(f[role], doc);
        refused(f, setArgs(), new RegExp(`${lit(f[role]).source}.*${word}`));
      }
    }
  }
});

test('S1 write: the temp path is compared from the store folder', async () => {
  const { samePlace } = await import(SUT);
  const f = fixture();
  assert.equal(samePlace(join(f.lock, 'PIN.JSON'), join(f.lock, 'pin.json')), true);
  assert.equal(samePlace(join(f.lock, 'other.json'), join(f.lock, 'pin.json')), false);
  assert.equal(samePlace(join(f.dir, 'affinity.json'), join(ROOT, 'affinity.json')), false);
});

test('S1 write: a snapshot of the same name in another folder lets set write', () => {
  const f = fixture({ snapshot: (d) => join(d, 'other', 'Affinity.json') });
  mkdirSync(join(f.dir, 'other'));
  set(f, {}, T);
  assert.equal(get(f, T), 'A');
});

test('S1 write: the pid file of a ledger lock is no part of the store', () => {
  for (const role of ['ledger', 'config']) {
    const direct = fixture({ [role]: (d) => join(d, 'affinity.json.lock.pid') });
    if (role === 'ledger') json(direct.ledger, ledgerDoc());
    const linked = fixture();
    if (role === 'ledger') json(linked.ledger, ledgerDoc());
    symlinkSync(linked[role], join(linked.dir, 'affinity.json.lock.pid'));
    for (const f of [direct, linked]) {
      const before = tree(f.dir);
      set(f, {}, T);
      const after = tree(f.dir);
      assert.ok(after['affinity.json']);
      delete after['affinity.json'];
      assert.deepEqual(after, before);
    }
  }
});

test('S1 write: a lock path that is taken is waited for and left as it was', () => {
  const folder = fixture();
  mkdirSync(folder.lock);
  utimesSync(folder.lock, new Date(0), new Date(0));
  const file = fixture();
  writeFileSync(file.lock, 'x');
  const link = fixture();
  symlinkSync(join(link.dir, 'nowhere'), link.lock);
  for (const f of [folder, file, link]) refused(f, setArgs(), lit(f.lock));
});

async function whileLocked(f, change, want) {
  const out = mkdtempSync(join(ROOT, 'signal-'));
  const signal = join(out, 'met');
  const preload = join(out, 'preload.mjs');
  writeFileSync(preload, `import fs from 'node:fs'; import { syncBuiltinESMExports } from 'node:module';
const real = fs.mkdirSync;
fs.mkdirSync = (path, options) => { try { return real(path, options); } catch (e) {
  if (e.code === 'EEXIST' && path === ${JSON.stringify(f.lock)}) fs.writeFileSync(${JSON.stringify(signal)}, '1');
  throw e; } };
syncBuiltinESMExports();\n`);
  mkdirSync(f.lock);
  const child = spawn(process.execPath, ['--import', preload, SUT, ...setArgs()],
    { env: { ...f.env, HIMMEL_API_AFFINITY_NOW: String(T) }, stdio: ['ignore', 'pipe', 'pipe'] });
  let stderr = '';
  child.stderr.on('data', (c) => { stderr += c; });
  const done = new Promise((resolve) => child.on('close', resolve));
  const deadline = Date.now() + 1000;
  while (!existsSync(signal)) {
    if (Date.now() > deadline) { child.kill(); assert.fail(`set never met the lock: ${stderr}`); }
    await new Promise((resolve) => setTimeout(resolve, 10));
  }
  change();
  const expected = tree(f.dir);
  delete expected[basename(f.lock)];
  rmdirSync(f.lock);
  oneNote({ status: await done, stderr }, want);
  assert.deepEqual(tree(f.dir), expected);
}

for (const [name, what] of [['current.json', 'credit snapshot'], ['roles.json', 'role map']]) {
  test(`S1 write: a link at the ${what} made while set waits for the lock is seen inside it`, async () => {
    const f = fixture({ snapshot: (d) => join(d, 'current.json') });
    const link = join(f.dir, name);
    await whileLocked(f, () => symlinkSync(f.store, link), new RegExp(`${lit(link).source}.*${what}`));
    assert.equal(existsSync(f.store), false);
  });
}

test('S1 write: a ledger put at the store path while set waits stays', async () => {
  const f = fixture();
  await whileLocked(f, () => json(f.store, ledgerDoc()), new RegExp(`${lit(f.store).source}.*not a pin store`));
});

test('S1 write: a config folder moved to another target while set waits stops the write', async () => {
  const one = fixture();
  const two = fixture();
  const link = join(mkdtempSync(join(ROOT, 'moved-')), 'state');
  symlinkSync(one.dir, link);
  one.env.HIMMEL_API_CREDIT_CONFIG = join(link, 'config.json');
  const before = tree(two.dir);
  await whileLocked(one, () => { rmSync(link); symlinkSync(two.dir, link); }, /moved while/);
  assert.equal(existsSync(one.store), false);
  assert.deepEqual(tree(two.dir), before);
});

test('S1 write: a snapshot published at the store path after the first read stays', () => {
  const f = fixture();
  const preload = join(mkdtempSync(join(ROOT, 'publish-')), 'preload.mjs');
  const published = JSON.stringify(snapshotDoc());
  writeFileSync(preload, `import fs from 'node:fs'; import { syncBuiltinESMExports } from 'node:module';
const real = fs.openSync;
fs.openSync = (path, ...rest) => {
  if (path === ${JSON.stringify(join(f.lock, 'pin.json'))} ||
      (typeof path === 'string' && path.startsWith(${JSON.stringify(join(f.lock, 'pin-'))}) && path.endsWith('.tmp'))) {
    fs.writeFileSync(${JSON.stringify(f.store)}, ${JSON.stringify(published)});
  }
  return real(path, ...rest); };
syncBuiltinESMExports();\n`);
  const r = spawnSync(process.execPath, ['--import', preload, SUT, ...setArgs()],
    { env: { ...f.env, HIMMEL_API_AFFINITY_NOW: String(T) }, encoding: 'utf8', timeout: 5000 });
  oneNote(r, /not a pin store/);
  assert.equal(readFileSync(f.store, 'utf8'), published);
  assert.equal(existsSync(f.lock), false);
});

function actor(f, args, env, hold) {
  const dir = mkdtempSync(join(ROOT, 'actor-'));
  const at = (name) => join(dir, name);
  writeFileSync(at('preload.mjs'), `import fs from 'node:fs'; import { syncBuiltinESMExports } from 'node:module';
const real = { ...fs };
const where = ${JSON.stringify(hold)};
const now = Date.now;
let beforeMkdir = where === 'before';
if (beforeMkdir) Date.now = () => now() - (beforeMkdir ? 1500 : 0);
const wait = () => {
  real.writeFileSync(${JSON.stringify(at('reached'))}, '1');
  const sleeper = new Int32Array(new SharedArrayBuffer(4));
  const end = Date.now() + 8000;
  while (!real.existsSync(${JSON.stringify(at('go'))})) {
    if (Date.now() > end) { real.writeFileSync(${JSON.stringify(at('expired'))}, '1'); break; }
    Atomics.wait(sleeper, 0, 0, 10);
  }
};
fs.renameSync = (from, to) => {
  if (to === ${JSON.stringify(f.store)}) {
    real.writeFileSync(${JSON.stringify(at('published'))}, real.readFileSync(from));
    if (where === true) wait();
  }
  return real.renameSync(from, to); };
fs.mkdirSync = (path, options) => {
  if (path === ${JSON.stringify(f.lock)}) beforeMkdir = false;
  let made;
  try { made = real.mkdirSync(path, options); } catch (e) {
    if (e.code === 'EEXIST' && path === ${JSON.stringify(f.lock)}) real.writeFileSync(${JSON.stringify(at('blocked'))}, '1');
    throw e;
  }
  if (where === 'made' && path === ${JSON.stringify(f.lock)}) wait();
  return made;
};
fs.openSync = (path, ...args) => {
  if (where === 'create' && (path === ${JSON.stringify(join(f.lock, 'pin.json'))} ||
      (typeof path === 'string' && path.startsWith(${JSON.stringify(join(f.lock, 'pin-'))}) && path.endsWith('.tmp')))) wait();
  return real.openSync(path, ...args);
};
fs.fsyncSync = (fd) => { real.fsyncSync(fd); if (where === 'sync') wait(); };
syncBuiltinESMExports();\n`);
  const child = spawn(process.execPath, ['--import', at('preload.mjs'), ...args], { env, timeout: 15000 });
  let stdout = '';
  let stderr = '';
  let code;
  child.stdout.on('data', (c) => { stdout += c; });
  child.stderr.on('data', (c) => { stderr += c; });
  const done = new Promise((resolve) => child.on('close', (c) => { code = c; resolve(); }));
  const until = async (...markers) => {
    const end = Date.now() + 5000;
    while (code === undefined && !markers.some((m) => existsSync(at(m)))) {
      if (Date.now() > end) { child.kill(); assert.fail(`no ${markers.join(' or ')}: ${stderr}`); }
      await new Promise((resolve) => setTimeout(resolve, 10));
    }
    assert.ok(markers.some((m) => existsSync(at(m))), `ended without ${markers.join(' or ')}: ${stderr}`);
  };
  return {
    until,
    go: () => writeFileSync(at('go'), '1'),
    published: () => readFileSync(at('published'), 'utf8'),
    end: async () => {
      await done;
      assert.equal(code, 0, stderr);
      assert.equal(existsSync(at('expired')), false, 'a held process ran out of time');
      return { stdout, stderr };
    },
  };
}
const writer = (f, hold = false, account = 'A', kind = KIND) =>
  actor(f, [SUT, ...setArgs({ account, kind })], { ...f.env, HIMMEL_API_AFFINITY_NOW: String(T) }, hold);
function refresher(f, hold = false) {
  const script = join(mkdtempSync(join(ROOT, 'refresh-')), 'refresh.mjs');
  writeFileSync(script, `import { refreshSnapshot } from ${JSON.stringify(join(HERE, 'api-credit-state.mjs'))};
console.log(JSON.stringify(refreshSnapshot(process.env, 'A',
  { remaining: '1.00', grant: '1.00', starts: '2026-01-01', expires: '2030-01-01', readAt: new Date().toISOString().replace(/\\.\\d+/, '') })));\n`);
  return actor(f, [script], { ...f.env, HIMMEL_API_CREDIT_SNAPSHOT: f.store, HIMMEL_API_LOCK_WAIT_MS: '10000' }, hold);
}
async function snapshotStays(f, refresh, verdict, ...writers) {
  const answer = JSON.parse((await refresh.end()).stdout);
  const notes = [];
  for (const w of writers) notes.push((await w.end()).stderr);
  assert.equal(answer.verdict, verdict, JSON.stringify(answer));
  if (verdict === 'PROCEED') assert.equal(readFileSync(f.store, 'utf8'), refresh.published());
  nothingLeft(f);
  return { answer, notes };
}
function nothingLeft(f) {
  assert.equal(existsSync(f.lock), false);
  assert.equal(existsSync(`${f.ledger}.lock`), false);
  assert.deepEqual(readdirSync(f.dir).filter((name) => name.endsWith('.tmp') || name === 'pin.json'), []);
}

test('S1 lock A: a refresh that starts after the last check of set refuses the pin store and leaves it', async () => {
  const f = fixture();
  const pin = writer(f, true);
  await pin.until('reached');
  const refresh = refresher(f);
  await refresh.until('blocked');
  pin.go();
  const { answer } = await snapshotStays(f, refresh, 'BANK-UNKNOWN', pin);
  assert.equal(answer.reason, 'invalid-snapshot');
  assert.ok(pins(f)[KEY]);
});

test('S1 lock B: a set inside a refresh that read the absent path does not lose the snapshot', async () => {
  const f = fixture();
  const refresh = refresher(f, true);
  await refresh.until('reached');
  const pin = writer(f);
  await pin.until('blocked');
  refresh.go();
  const { notes } = await snapshotStays(f, refresh, 'PROCEED', pin);
  for (const stderr of notes) oneNote({ status: 0, stderr });
});

test('S1 lock C: a second set over a store made inside a refresh keeps the snapshot', async () => {
  const f = fixture();
  const refresh = refresher(f, true);
  await refresh.until('reached');
  const first = writer(f);
  await first.until('blocked');
  const second = writer(f, true, 'B');
  await second.until('reached', 'blocked');
  refresh.go();
  await refresh.end();
  second.go();
  const { notes } = await snapshotStays(f, refresh, 'PROCEED', first, second);
  for (const stderr of notes) oneNote({ status: 0, stderr });
});

test('S1 lock D: two sets for two keys keep both pins', async () => {
  const f = fixture();
  json(f.store, { version: 1, pins: { 'bulk|x': { account: 'A', since: T, until: T + 300 } } });
  const first = writer(f, true);
  await first.until('reached');
  const second = writer(f, false, 'B', 'critic');
  await second.until('blocked');
  first.go();
  await first.end();
  await second.end();
  assert.deepEqual(Object.keys(pins(f)).sort(), ['bulk|x', `critic|${MODEL}`, KEY]);
  nothingLeft(f);
});

const LOST_LOCK = /the lock .* this write took is gone or is now another folder/;

test('S1 a slow mkdir can publish and remove its own lock', async () => {
  const f = fixture();
  const { stderr } = await writer(f, 'before').end();
  assert.equal(stderr, '');
  assert.ok(pins(f)[KEY]);
  nothingLeft(f);
});

test('S1 a paused pin leaves a snapshot published by a refresh that has released the lock', async () => {
  const f = fixture();
  const pin = writer(f, 'made');
  await pin.until('reached');
  utimesSync(f.lock, new Date(0), new Date(0));
  const refresh = refresher(f);
  const { stdout } = await refresh.end();
  assert.equal(JSON.parse(stdout).verdict, 'PROCEED');
  assert.equal(existsSync(f.lock), false);
  pin.go();
  const { stderr } = await pin.end();
  oneNote({ status: 0, stderr }, LOST_LOCK);
  assert.equal(readFileSync(f.store, 'utf8'), refresh.published());
  nothingLeft(f);
});

for (const stage of ['made', 'create']) {
  test(`S1 paused pin leaves a refresh's replacement lock alone at ${stage}`, async () => {
    const f = fixture();
    const pin = writer(f, stage);
    await pin.until('reached');
    utimesSync(f.lock, new Date(0), new Date(0));
    const refresh = refresher(f, true);
    await refresh.until('reached');
    const later = Date.now() / 1000 + 70;
    utimesSync(f.lock, later, later);
    const replacement = statSync(f.lock).ino;
    pin.go();
    const { stderr } = await pin.end();
    const directory = lstatSync(f.lock, { throwIfNoEntry: false });
    const files = directory ? readdirSync(f.lock) : null;
    const presentBeforeRefresh = existsSync(f.store);
    refresh.go();
    const { stdout } = await refresh.end();
    assert.equal(directory?.ino, replacement, 'the refresh lost its lock');
    assert.deepEqual(files, []);
    assert.equal(presentBeforeRefresh, false);
    oneNote({ status: 0, stderr }, LOST_LOCK);
    assert.equal(JSON.parse(stdout).verdict, 'PROCEED');
    assert.equal(readFileSync(f.store, 'utf8'), refresh.published());
    nothingLeft(f);
  });
}

test('S1 paused pin leaves the store and a replacement temporary file intact', async () => {
  const f = fixture();
  store(f);
  const before = readFileSync(f.store, 'utf8');
  const pin = writer(f, 'sync', 'B');
  await pin.until('reached');
  renameSync(f.lock, `${f.lock}.aside`);
  mkdirSync(f.lock);
  const next = join(f.lock, 'pin.json');
  writeFileSync(next, JSON.stringify(pinDoc({ account: 'C' })));
  const replacement = tree(f.lock);
  pin.go();
  const { stderr } = await pin.end();
  assert.equal(readFileSync(f.store, 'utf8'), before);
  assert.deepEqual(tree(f.lock), replacement);
  oneNote({ status: 0, stderr }, LOST_LOCK);
});

test('S1 paused pin cannot publish a replacement temporary file at rename', async () => {
  const f = fixture();
  store(f);
  const before = readFileSync(f.store, 'utf8');
  const pin = writer(f, true, 'B');
  await pin.until('reached');
  renameSync(f.lock, `${f.lock}.aside`);
  mkdirSync(f.lock);
  writeFileSync(join(f.lock, 'pin.json'), JSON.stringify(pinDoc({ account: 'C' })));
  const replacement = tree(f.lock);
  pin.go();
  const { stderr } = await pin.end();
  assert.equal(readFileSync(f.store, 'utf8'), before);
  assert.deepEqual(tree(f.lock), replacement);
  oneNote({ status: 0, stderr }, LOST_LOCK);
});

test('S1 paused pin preserves a store that became a protected path during sync', async () => {
  const f = fixture();
  store(f);
  const before = readFileSync(f.store, 'utf8');
  const pin = writer(f, 'sync', 'B');
  await pin.until('reached');
  symlinkSync(f.store, f.roles);
  pin.go();
  const { stderr } = await pin.end();
  oneNote({ status: 0, stderr }, /is the configured role map/);
  assert.equal(readFileSync(f.store, 'utf8'), before);
  assert.equal(readlinkSync(f.roles), f.store);
  nothingLeft(f);
});

test('S1 write: the store folder reached through a case variant of its name', (t) => {
  writeFileSync(join(ROOT, 'case-probe'), '');
  const ignores = existsSync(join(ROOT, 'CASE-PROBE'));
  console.log(`volume ignores case: ${ignores ? 'yes' : 'no'}`);
  if (!ignores) { t.diagnostic('the folder-name case variant needs a volume that ignores case'); return; }
  const f = fixture({ ledger: (d) => join(dirname(d), basename(d).toUpperCase(), 'affinity.json') });
  refused(f, setArgs(), /is the configured ledger/);
});

test('S1 two sets at once leave one valid store', async () => {
  const f = fixture();
  const one = (account) => new Promise((resolve) => {
    spawn(process.execPath, [SUT, ...setArgs({ account })], { env: { ...f.env, HIMMEL_API_AFFINITY_NOW: String(T) }, stdio: 'ignore' })
      .on('close', resolve);
  });
  assert.deepEqual(await Promise.all([one('A'), one('B')]), [0, 0]);
  assert.match(get(f, T), /^[AB]$/);
  assert.equal(existsSync(f.lock), false);
});
