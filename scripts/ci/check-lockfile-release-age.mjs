#!/usr/bin/env node
// scripts/ci/check-lockfile-release-age.mjs — fail on a lockfile entry whose
// release is younger than N days, unless it is allowlisted as a security fix.
// A hijacked release is usually pulled within hours; an entry that
// has been public for 3 days has survived that window.
//
// The npm registry is the only source of publish times, so this needs the network:
// the per-PR gate .github/workflows/lockfile-release-age.yml runs it with --base, and
// fails closed when a publish time cannot be read. `--times` swaps the registry for a
// file, which is how the test runs offline.
//
// Usage:
//   check-lockfile-release-age.mjs [--days N] [--now ISO] [--times FILE]
//                                  [--allow FILE] [--root DIR] [--base SHA] [lockfile ...]
//   default lockfiles: every tracked package-lock.json / bun.lock under --root
//   (default: the checkout this lives in), except the benchmark fixtures.
//   --times FILE   JSON {"name@version": "<ISO publish time>"}; no network
//   --allow FILE   default scripts/ci/release-age-allow.txt: `name@version  reason`
//   --base SHA     check only entries a lockfile gained since commit SHA (the PR gate);
//                  an entry already on the base is not this change's to answer for
//
// Exit codes:
//   0 — every entry is old enough (or allowlisted)
//   1 — a young entry (`YOUNG: ...`), or one from another address (`ADDRESS: ...`)
//   2 — neither of these found, but a publish time could not be read (`UNKNOWN: ...`),
//       or the run itself failed (bad arguments, an unreadable or malformed lockfile)
import { execFileSync } from 'node:child_process';
import { readFileSync, existsSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const opts = { days: 3, now: null, times: null, base: null, allow: join(here, 'release-age-allow.txt'), root: resolve(here, '../..') };
const files = [];
const argv = process.argv.slice(2);
for (let i = 0; i < argv.length; i++) {
  const a = argv[i];
  if (a === '--days') opts.days = Number(argv[++i]);
  else if (a === '--now') opts.now = argv[++i];
  else if (a === '--times') opts.times = argv[++i];
  else if (a === '--allow') opts.allow = argv[++i];
  else if (a === '--root') opts.root = resolve(argv[++i]);
  else if (a === '--base') opts.base = argv[++i];
  else files.push(a);
}
if (!Number.isFinite(opts.days) || opts.days <= 0) { console.error('ERROR: --days must be a positive number'); process.exit(2); }
const now = opts.now ? Date.parse(opts.now) : Date.now();
if (Number.isNaN(now)) { console.error('ERROR: --now is not a date'); process.exit(2); }

const REGISTRY = 'https://registry.npmjs.org/';
const EXEMPT = ['scripts/lanes/bench/fixtures/'];

function trackedLockfiles(root) {
  const out = execFileSync('git', ['-C', root, 'ls-files'], { encoding: 'utf8' });
  return out.split('\n')
    .filter((p) => /(^|\/)(package-lock\.json|bun\.lock)$/.test(p) && !EXEMPT.some((e) => p.startsWith(e)))
    .map((p) => join(root, p));
}

function ownAddress(id) {
  const at = id.lastIndexOf('@');
  const name = id.slice(0, at);
  return `${REGISTRY}${name}/-/${name.slice(name.lastIndexOf('/') + 1)}-${id.slice(at + 1)}.tgz`;
}

function shippedInside(packages, key) {
  for (let at = key.lastIndexOf('/node_modules/'); at > 0; at = key.lastIndexOf('/node_modules/', at - 1)) {
    const owner = key.slice(0, at);
    if (owner.includes('node_modules/') && packages[owner] && !packages[owner].inBundle) return true;
  }
  return false;
}

function parse(file, text) {
  const found = [];
  if (file.endsWith('package-lock.json')) {
    const lock = JSON.parse(text);
    if (!lock.packages) throw new Error(`lockfileVersion ${lock.lockfileVersion} has no "packages" map`);
    for (const [key, v] of Object.entries(lock.packages)) {
      const at = key.lastIndexOf('node_modules/');
      if (v.link) continue;
      const id = `${v.name ?? (at < 0 ? key : key.slice(at + 'node_modules/'.length))}@${v.version}`;
      if (v.resolved && v.resolved !== ownAddress(id)) found.push({ id, from: v.resolved });
      else if (at >= 0 && (v.resolved || (v.version && !(v.inBundle && shippedInside(lock.packages, key))))) found.push({ id });
    }
  } else {
    const lock = JSON.parse(text.replace(/,(\s*[}\]])/g, '$1'));
    if (!lock.packages) throw new Error('bun.lock has no "packages" map');
    for (const [key, v] of Object.entries(lock.packages)) {
      const id = Array.isArray(v) ? v[0] : key;
      const source = id.slice(id.indexOf('@', 1) + 1);
      if (/^\d+\.\d+\.\d+/.test(source)) found.push(v[1] && v[1] !== ownAddress(id) ? { id, from: v[1] } : { id });
      else if (!/^(workspace|root|file):/.test(source) || /\.(tgz|tar\.gz)$/.test(source)) found.push({ id: key, from: source });
    }
  }
  return found;
}

function readAllow(file) {
  if (!existsSync(file)) return new Set();
  const entries = [];
  for (const raw of readFileSync(file, 'utf8').split('\n')) {
    const fields = raw.replace(/#.*$/, '').trim().split(/\s+/).filter(Boolean);
    if (fields.length === 0) continue;
    const until = fields[1]?.startsWith('until=') ? fields[1].slice('until='.length) : null;
    if (fields.length < (until === null ? 2 : 3)) {
      console.error(`ERROR: ${file}: allowlist entry needs a reason: ${fields[0]}`);
      process.exit(2);
    }
    if (until !== null) {
      const at = /^\d{4}-\d{2}-\d{2}$/.test(until) ? Date.parse(`${until}T00:00:00Z`) : NaN;
      if (Number.isNaN(at) || new Date(at).toISOString().slice(0, 10) !== until) {
        console.error(`ERROR: ${file}: malformed until= (want YYYY-MM-DD) on ${fields[0]}: ${until}`);
        process.exit(2);
      }
      if (at > now + opts.days * 86400000) {
        console.error(`ERROR: ${file}: until= is more than ${opts.days} days ahead on ${fields[0]}: ${until}`);
        process.exit(2);
      }
      if (now >= at) {
        console.log(`WARN: expired allowlist entry ${fields[0]} (until ${until})`);
        continue;
      }
    }
    entries.push(fields[0]);
  }
  return new Set(entries);
}

async function registryTimes(names) {
  const times = new Map();
  const queue = [...names];
  const worker = async () => {
    for (let name = queue.pop(); name; name = queue.pop()) {
      for (let attempt = 1; attempt <= 3; attempt++) {
        try {
          const r = await fetch(`${REGISTRY}${name.replace('/', '%2F')}`, { signal: AbortSignal.timeout(30000) });
          if (r.ok) {
            for (const [ver, t] of Object.entries((await r.json()).time ?? {})) times.set(`${name}@${ver}`, t);
            break;
          }
        } catch {}
        await new Promise((done) => setTimeout(done, attempt * 2000));
      }
    }
  };
  await Promise.all(Array.from({ length: 8 }, worker));
  return times;
}

const lockfiles = files.length ? files.map((f) => resolve(f)) : trackedLockfiles(opts.root);
const keyOf = (e) => JSON.stringify([e.id, e.from]);
const rel = (f) => (f.startsWith(`${opts.root}/`) ? f.slice(opts.root.length + 1) : f);

function baseIds(file) {
  try {
    const text = execFileSync('git', ['-C', opts.root, 'show', `${opts.base}:${rel(file)}`],
      { encoding: 'utf8', maxBuffer: 1 << 28, stdio: ['ignore', 'pipe', 'ignore'] });
    return new Set(parse(file, text).map(keyOf));
  } catch { return new Set(); }
}

const perFile = lockfiles.map((f) => {
  let entries;
  try { entries = parse(f, readFileSync(f, 'utf8')); } catch (e) { console.error(`ERROR: ${rel(f)}: ${e.message}`); process.exit(2); }
  if (opts.base) {
    const before = baseIds(f);
    entries = entries.filter((e) => !before.has(keyOf(e)));
  }
  return { file: f, ids: entries.filter((e) => !e.from).map((e) => e.id), elsewhere: entries.filter((e) => e.from) };
});
const allIds = new Set(perFile.flatMap((p) => p.ids));
const times = opts.times
  ? new Map(Object.entries(JSON.parse(readFileSync(opts.times, 'utf8'))))
  : await registryTimes(new Set([...allIds].map((id) => id.slice(0, id.lastIndexOf('@')))));
const allow = readAllow(opts.allow);

let young = 0;
let unknown = 0;
let allowed = 0;
let elsewhere = 0;
for (const { file, ids, elsewhere: others } of perFile) {
  for (const { id, from } of others) {
    console.log(`ADDRESS: ${rel(file)}: ${id} is taken from ${JSON.stringify(from)}, not from its own address on ${REGISTRY}`);
    elsewhere++;
  }
  for (const id of ids) {
    const t = times.get(id);
    if (!t) { console.log(`UNKNOWN: ${rel(file)}: ${id} has no publish time`); unknown++; continue; }
    const age = (now - Date.parse(t)) / 86400000;
    if (age >= opts.days) continue;
    if (allow.has(id)) { allowed++; continue; }
    console.log(`YOUNG: ${rel(file)}: ${id} published ${t} (${age.toFixed(1)} days old, below ${opts.days})`);
    young++;
  }
}
console.log(`release-age: ${allIds.size} unique entr${allIds.size === 1 ? 'y' : 'ies'} in ${lockfiles.length} lockfile(s), ${young} young, ${allowed} allowlisted, ${unknown} unknown, ${elsewhere} from another address`);
process.exit(young || elsewhere ? 1 : unknown ? 2 : 0);
