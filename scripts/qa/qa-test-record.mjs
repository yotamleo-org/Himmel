#!/usr/bin/env node
import { execFileSync } from 'node:child_process';
import { existsSync, mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, posix } from 'node:path';
import { fileURLToPath } from 'node:url';

const TEST = /(^|\/)test[-_][^/]*\.(sh|py|mjs|cjs|js|ts)$|\.(test|spec|e2e)\.(ts|tsx|mjs|cjs|js)$|_test\.(go|py)$|[-_]test\.(mjs|cjs|js)$|(^|\/)test\.(mjs|cjs|js)$/;
const FOLDERS = /(^|\/)(fixtures?|testdata|__fixtures__|node_modules|dist|vendor|archive|graphify-out)\/|\.d\.ts$/;
export const PROOF = /^scripts\/evidence\/drivers\/[a-z][a-z0-9]*\/[0-9]+[.]sh$/;
const MARKER = /^[ \t]*(?:#|\/\/|\*|--)[ \t]*feature:[ \t]*([^ \t\r]*)[ \t\r]*$/;
const HEADER_LINES = 30;

export const FILES = {
  features: 'scripts/qa/features.txt',
  map: 'scripts/qa/feature-map.tsv',
  legacy: 'scripts/qa/feature-legacy.tsv',
  helpers: 'scripts/ci/non-test-files.txt',
};
const TIERS = 'scripts/ci/suite-tiers.tsv';
const DURATIONS = 'scripts/ci/suite-durations.tsv';
const DRIVERS = 'scripts/evidence/drivers';
const TRUST = 'scripts/ci/ci-trust-paths.txt';
const HERE = dirname(fileURLToPath(import.meta.url));

class InputError extends Error {}

function git(root, args) {
  return execFileSync('git', ['-C', root, ...args], { encoding: 'utf8', maxBuffer: 256 * 1024 * 1024, stdio: ['ignore', 'pipe', 'pipe'] });
}

export function kindOf(path) {
  if (PROOF.test(path)) return 'proof';
  if (path.endsWith('.sh')) return 'shell';
  if (path.endsWith('.go')) return 'go';
  if (path.endsWith('.py')) return 'python';
  if (path.includes('.e2e.')) return 'browser';
  return 'js';
}

export function candidates(paths, helpers) {
  return paths.filter(p => PROOF.test(p) || (TEST.test(p) && !FOLDERS.test(p) && !helpers.has(p))).sort();
}

const rowsOf = text => text.split('\n').map(l => l.replace(/\r$/, '')).filter(l => l !== '' && !l.startsWith('#'));

function parse(texts, paths) {
  const faults = [];
  const stale = [];
  const tracked = new Set(paths);
  const fault = (name, rule, row) => faults.push({ file: FILES[name], rule, row });
  const read = (name, sorted, take) => {
    const seen = new Set();
    let last = '';
    for (const row of rowsOf(texts[name] ?? '')) {
      const cols = row.split('\t');
      const key = cols[0];
      if (sorted && key < last) fault(name, 'order', row);
      last = key;
      if (name === 'helpers' && cols.length < 2) { fault(name, 'no-reason', row); continue; }
      if (cols.length !== 2 || key === '') { fault(name, 'malformed', row); continue; }
      if (cols[1].trim() === '') { fault(name, name === 'helpers' ? 'no-reason' : 'malformed', row); continue; }
      if (seen.has(key)) { fault(name, 'duplicate', row); continue; }
      seen.add(key);
      take(key, cols[1], row);
    }
  };

  const slugs = new Set();
  read('features', false, slug => slugs.add(slug));

  const map = new Map();
  read('map', true, (folder, slug, row) => {
    if (['scripts/', 'scripts', '/', './', '.'].includes(folder)) return fault('map', 'catch-all', row);
    if (!folder.endsWith('/')) return fault('map', 'not-a-folder', row);
    if (!slugs.has(slug)) return fault('map', 'unknown-slug', row);
    if (!paths.some(p => p.startsWith(folder))) stale.push({ file: FILES.map, row });
    map.set(folder, slug);
  });

  const legacy = new Map();
  read('legacy', true, (path, slug, row) => {
    if (!slugs.has(slug)) return fault('legacy', 'unknown-slug', row);
    if (!tracked.has(path)) stale.push({ file: FILES.legacy, row });
    legacy.set(path, slug);
  });

  const helpers = new Map();
  read('helpers', true, (path, reason, row) => {
    if (!tracked.has(path)) stale.push({ file: FILES.helpers, row });
    helpers.set(path, reason);
  });

  return { slugs, map, legacy, helpers, faults, stale };
}

function folderSlug(path, map) {
  for (let dir = posix.dirname(path); dir !== '.'; dir = posix.dirname(dir)) {
    const slug = map.get(`${dir}/`);
    if (slug) return slug;
  }
  return null;
}

function targetOf(value) {
  const path = (value ?? '').split(':')[0].trim();
  if (!/^[A-Za-z0-9_./-]+$/.test(path) || path.startsWith('/') || path.split('/').includes('..')) return null;
  return posix.normalize(path);
}

export function featureOf(path, data) {
  const own = data.markers.get(path);
  if (own) return own.length === 1 && data.slugs.has(own[0]) ? own[0] : null;
  const from = PROOF.test(path) ? data.targets.get(path) : path;
  return (from ? folderSlug(from, data.map) : null) ?? data.legacy.get(path) ?? null;
}

function markersIn(out, prefix) {
  const markers = new Map();
  const parts = out.split('\0');
  let name = parts.shift();
  while (parts.length >= 2) {
    const line = Number(parts.shift());
    const rest = parts.shift();
    const cut = rest.indexOf('\n');
    const match = MARKER.exec(cut < 0 ? rest : rest.slice(0, cut));
    if (match && line <= HEADER_LINES) {
      const path = name.slice(prefix.length);
      if (!markers.has(path)) markers.set(path, []);
      markers.get(path).push(match[1]);
    }
    name = cut < 0 ? '' : rest.slice(cut + 1);
  }
  return markers;
}

function markersOf(root, commit) {
  const args = ['grep', '--no-color', '-I', '-z', '-n', '--no-column', '-E', '^[[:space:]]*(#|//|\\*|--)[[:space:]]*feature:'];
  if (commit) args.push(commit);
  try {
    return markersIn(git(root, args), commit ? `${commit}:` : '');
  } catch (e) {
    if (e.status === 1) return new Map();
    throw e;
  }
}

function driverTargets(root, trust) {
  const out = execFileSync('python3', [join(HERE, '..', 'evidence', 'driver-class.py'), root, trust], { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 });
  return new Map(out.split('\n').filter(Boolean).map(l => {
    const [, driver, value] = l.split('\t');
    return [driver, targetOf(value)];
  }));
}

function targetsAt(root, commit, paths) {
  if (!paths.some(p => PROOF.test(p))) return new Map();
  const dir = mkdtempSync(join(tmpdir(), 'test-record-'));
  try {
    const env = { ...process.env, GIT_INDEX_FILE: join(dir, 'index') };
    const run = (args, input) => execFileSync('git', ['-C', root, ...args], { env, input, maxBuffer: 256 * 1024 * 1024 });
    run(['read-tree', commit]);
    const wanted = run(['ls-files', '-z', '--', DRIVERS, ...(paths.includes(TRUST) ? [TRUST] : [])]);
    const tree = join(dir, 'tree');
    run(['checkout-index', '-z', '--stdin', `--prefix=${tree}/`], wanted);
    const trust = existsSync(join(tree, TRUST)) ? join(tree, TRUST) : join(HERE, '..', 'ci', 'ci-trust-paths.txt');
    return driverTargets(tree, trust);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

const listed = out => out.split('\0').filter(Boolean);

function dataAt(root, commit) {
  const paths = listed(git(root, ['ls-tree', '-r', '-z', '--name-only', commit]));
  const tracked = new Set(paths);
  const texts = {};
  for (const [name, file] of Object.entries(FILES)) if (tracked.has(file)) texts[name] = git(root, ['show', `${commit}:${file}`]);
  return { paths, texts, ...parse(texts, paths), markers: markersOf(root, commit), targets: targetsAt(root, commit, paths) };
}

function workingData(root) {
  const paths = listed(git(root, ['ls-files', '-z']));
  const texts = {};
  for (const [name, file] of Object.entries(FILES)) {
    try {
      texts[name] = readFileSync(join(root, file), 'utf8');
    } catch (e) {
      throw new InputError(`${file}: cannot be read (${e.code ?? e.message})`);
    }
    if (texts[name].includes('\0')) throw new InputError(`${file}: is no text`);
  }
  const targets = paths.some(p => PROOF.test(p)) ? driverTargets(root, join(root, TRUST)) : new Map();
  return { paths, texts, ...parse(texts, paths), markers: markersOf(root, null), targets };
}

export function pairsAt(commit, root = process.cwd()) {
  const data = dataAt(root, commit);
  const missing = candidates(data.paths, data.helpers).filter(p => !featureOf(p, data));
  return { data, missing: new Set(missing), faults: data.faults };
}

const faultKey = f => `${f.file}\0${f.rule}\0${f.row}`;

export function newPairs(a, b, renames = new Map()) {
  const missing = [...b.missing].filter(p => !a.missing.has(renames.get(p) ?? p));
  const counts = new Map();
  for (const f of a.faults) counts.set(faultKey(f), (counts.get(faultKey(f)) ?? 0) + 1);
  const faults = b.faults.filter(f => {
    const left = counts.get(faultKey(f)) ?? 0;
    counts.set(faultKey(f), left - 1);
    return left <= 0;
  });
  for (const [name, file] of Object.entries(FILES)) {
    if (a.data.texts[name] !== undefined && b.data.texts[name] === undefined) faults.push({ file, rule: 'missing', row: 'the file was removed' });
  }
  const before = a.data.texts.legacy === undefined ? null : new Set(rowsOf(a.data.texts.legacy));
  const old = new Set(a.data.paths);
  for (const row of rowsOf(b.data.texts.legacy ?? '')) {
    if (before ? !before.has(row) : !old.has(row.split('\t')[0])) faults.push({ file: FILES.legacy, rule: 'row-added', row });
  }
  return { missing, faults };
}

function refusal(path, data) {
  const slugs = `(slugs: ${FILES.features})`;
  const proof = PROOF.test(path);
  const from = proof ? data.targets.get(path) : path;
  const folder = from ? posix.dirname(from) : '.';
  const row = folder === '.' || folder === 'scripts' ? null : `or the row "${folder}/<TAB><slug>" to ${FILES.map}`;
  if (proof) return `TEST-RECORD ${path}: no feature: add the line "# feature: <slug>" to the script${row ? `, ${row}` : ''} ${slugs}`;
  const leader = ['shell', 'python'].includes(kindOf(path)) ? '#' : '//';
  return `TEST-RECORD ${path}: no feature: add the line "${leader} feature: <slug>" to the file${row ? `, ${row} if the whole folder is one feature` : ''} ${slugs}`;
}

const faultLine = f => `TEST-RECORD ${f.file}: ${f.rule}: ${f.row}`;

function renamesBetween(root, a, b) {
  const out = listed(git(root, ['diff', '-M', '--name-status', '-z', a, b]));
  const renames = new Map();
  for (let i = 0; i < out.length;) {
    const status = out[i++];
    if (/^[RC]/.test(status)) {
      const [from, to] = [out[i++], out[i++]];
      if (status.startsWith('R')) renames.set(to, from);
    } else i += 1;
  }
  return renames;
}

const commitOf = (root, ref) => git(root, ['rev-parse', '--verify', `${ref}^{commit}`]).trim();

function refExists(root, ref) {
  try {
    git(root, ['rev-parse', '-q', '--verify', ref]);
    return true;
  } catch (e) {
    if (e.status === 1) return false;
    throw e;
  }
}

function mergeBase(root, main, tip) {
  try {
    return git(root, ['merge-base', main, tip]).trim();
  } catch (e) {
    if (e.status === 1) return undefined;
    throw e;
  }
}

function check(root, args) {
  let a;
  let b;
  if (args.length === 2 && args[0] === '--diff' && /^[^.]+(\.[^.]+)*\.\.[^.]+(\.[^.]+)*$/.test(args[1])) {
    [a, b] = args[1].split('..');
  } else if (args[0] === '--branch' && (args.length === 1 || (args.length === 3 && args[1] === '--main'))) {
    b = process.env.PRE_COMMIT_TO_REF || 'HEAD';
    const main = args[2] ?? 'refs/remotes/origin/main';
    if (args.length === 3 || refExists(root, main)) a = mergeBase(root, main, b);
  } else return usage();
  const to = commitOf(root, b);
  const after = pairsAt(to, root);
  let before = { data: { paths: after.data.paths, texts: {} }, missing: new Set(), faults: [] };
  let renames = new Map();
  if (a) {
    const from = commitOf(root, a);
    before = pairsAt(from, root);
    renames = renamesBetween(root, from, to);
  }
  const found = newPairs(before, after, renames);
  const lines = [...found.missing.map(p => refusal(p, after.data)), ...found.faults.map(faultLine)];
  for (const line of lines) console.log(line);
  if (lines.length === 0) console.log('TEST-RECORD OK');
  return lines.length ? 1 : 0;
}

function column(root, file) {
  const rows = new Map();
  if (existsSync(join(root, file))) {
    for (const row of rowsOf(readFileSync(join(root, file), 'utf8'))) {
      const [path, value] = row.split('\t');
      if (value !== undefined) rows.set(path, value);
    }
  }
  return rows;
}

function lint(data) {
  for (const f of data.faults) console.log(faultLine(f));
  for (const s of data.stale) console.log(`STALE ${s.file}: ${s.row}`);
  return data.faults.length ? 1 : 0;
}

function build(root, data) {
  const tiers = column(root, TIERS);
  const seconds = column(root, DURATIONS);
  const out = ['path\tkind\tfeature\ttier\tseconds'];
  for (const p of candidates(data.paths, data.helpers)) {
    out.push([p, kindOf(p), featureOf(p, data) ?? '-', tiers.get(p) ?? '-', seconds.get(p) ?? '-'].join('\t'));
  }
  process.stdout.write(`${out.join('\n')}\n`);
  return 0;
}

function report(data) {
  const counts = new Map();
  const none = [];
  for (const p of candidates(data.paths, data.helpers)) {
    const feature = featureOf(p, data);
    if (!feature) { none.push(p); continue; }
    const key = `${feature}\t${kindOf(p)}`;
    counts.set(key, (counts.get(key) ?? 0) + 1);
  }
  for (const [key, n] of [...counts].sort()) console.log(`COUNT\t${key}\t${n}`);
  for (const p of none) console.log(`NOFEATURE\t${p}`);
  for (const [p, reason] of data.helpers) console.log(`HELPER\t${p}\t${reason}`);
  for (const s of data.stale) console.log(`STALE ${s.file}: ${s.row}`);
  return 0;
}

function usage() {
  console.error('usage: qa-test-record.mjs lint | build | report | check --diff <A>..<B> | check --branch [--main <ref>]');
  return 2;
}

function main(argv) {
  const [verb, ...args] = argv;
  if (verb !== 'check' && (args.length || !['lint', 'build', 'report'].includes(verb))) return usage();
  try {
    const root = git(process.cwd(), ['rev-parse', '--show-toplevel']).trim();
    if (verb === 'check') return check(root, args);
    const data = workingData(root);
    if (verb === 'lint') return lint(data);
    return verb === 'build' ? build(root, data) : report(data);
  } catch (e) {
    console.error(`qa-test-record: ${e instanceof InputError ? e.message : e.stderr?.toString().trim() || e.message}`);
    return 2;
  }
}

if (process.argv[1] === fileURLToPath(import.meta.url)) process.exitCode = main(process.argv.slice(2));
