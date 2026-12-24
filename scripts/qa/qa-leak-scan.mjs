import { spawnSync } from 'node:child_process';
import { lstatSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { homedir, hostname, tmpdir, userInfo } from 'node:os';
import { basename, join, relative } from 'node:path';
import { openReader } from '../state/db.mjs';
import { REPO, cleanEnv, fail } from './qa-lib.mjs';

const RULES = [
  ['home-path', /(?:^|[^A-Za-z0-9])\/(?:home|Users)\/[A-Za-z0-9._-]+/],
  ['home-path', /(?:^|[^A-Za-z0-9])\/root\//],
  ['home-path', /[A-Za-z]:\\{1,2}Users\\{1,2}[^\\\s"]+/i],
];
const EMAIL = /[A-Za-z0-9._%+\u0080-\u{10ffff}-]+@[A-Za-z0-9.\u0080-\u{10ffff}-]+[.\u3002\uff0e\uff61][A-Za-z\u0080-\u{10ffff}]{2,}/u;

const NAMES_NO_PERSON = new Set(['admin', 'agent', 'default', 'dev', 'docker', 'guest', 'himmel', 'home', 'host', 'localhost', 'node', 'operator', 'owner', 'root', 'runner', 'sandbox', 'system', 'tmp', 'ubuntu', 'user', 'users', 'vscode', 'worker']);

export function stationIdentity(extraFile = null) {
  const terms = [userInfo().username, basename(homedir()), hostname(), hostname().split('.')[0]];
  for (const key of ['user.name', 'user.email']) {
    const r = spawnSync('git', ['config', '--get', key], { encoding: 'utf8' });
    if (r.error) fail(`the leak scan cannot read git ${key} (${r.error.code})`);
    if (r.status > 1 || r.status === null) fail(`the leak scan cannot read git ${key} (exit ${r.status})`);
    if (r.status === 0) terms.push(r.stdout.trim());
  }
  let given = [];
  if (extraFile !== null) {
    try { given = readFileSync(extraFile, 'utf8').split(/\r?\n/); } catch (e) { fail(`cannot read the identity file (${e.code})`); }
  }
  const clean = (list) => list.map((t) => t.normalize('NFC').trim()).filter((t) => t.length >= 3);
  return [...new Set([...clean(terms).filter((t) => !NAMES_NO_PERSON.has(t.toLowerCase())), ...clean(given)])];
}

const escape = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');

function filesUnder(dir) {
  const out = [];
  for (const e of readdirSync(dir, { withFileTypes: true })) {
    const path = join(dir, e.name);
    if (e.isDirectory()) { out.push({ path, dir: true }, ...filesUnder(path)); continue; }
    if (!lstatSync(path).isFile()) fail(`the leak scan refuses ${e.name}: not a regular file`);
    out.push({ path, dir: false });
  }
  return out;
}

function secretScan(lines, where) {
  const work = mkdtempSync(join(tmpdir(), 'qa-leak-'));
  try {
    const dump = join(work, 'dump');
    writeFileSync(dump, lines.join('\n|\n'), { mode: 0o600 });
    const r = spawnSync(process.execPath, [join(REPO, 'scripts/evidence/secret-scan.mjs'), '--no-entropy', dump], { env: cleanEnv(), encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 });
    if (r.error || ![0, 1].includes(r.status)) fail(`the secret scan did not finish (${r.error?.code ?? `exit ${r.status}`})`);
    return r.stdout.split('\n').filter(Boolean).map((row) => ({ class: row.split(' ')[0], ...where[(Number(row.slice(row.lastIndexOf(':') + 1)) - 1) >> 1] }));
  } finally { rmSync(work, { recursive: true, force: true }); }
}

function cellsOf(path) {
  const db = openReader(path);
  try {
    const quote = (n) => `"${n.replaceAll('"', '""')}"`;
    const tables = db.prepare("SELECT name FROM sqlite_master WHERE type='table' ORDER BY name").all().map((t) => t.name);
    return ['sqlite_master', ...tables].flatMap((t) => db.prepare(`SELECT * FROM ${quote(t)}`).all())
      .flatMap((row) => Object.values(row).filter((v) => v !== null).map((v) => (v instanceof Uint8Array ? Buffer.from(v).toString('utf8') : String(v)))).join('\n');
  } finally { db.close(); }
}

export function scanTexts(texts, identity) {
  const forms = (s) => [...new Set([s.normalize('NFC'), s.toLowerCase().normalize('NFC')])];
  const named = [...new Set(identity.flatMap(forms))].map((t) => new RegExp(`(?<![\\p{L}\\p{N}])${escape(t)}(?![\\p{L}\\p{N}])`, 'iu'));
  const found = [];
  const lines = [];
  const where = [];
  for (const { file, text, raw: binary } of texts) {
    text.split(/\r\n|[\r\n\0]/).forEach((raw, i) => {
      const line = raw.replace(/[^\x20-\x7e]/g, ' ');
      const at = { file, line: i + 1 };
      const spelled = /[^\x20-\x7e]/.test(raw) ? forms(raw) : [raw];
      if (named.some((re) => spelled.some((s) => re.test(s)))) found.push({ class: 'identity', ...at });
      if (raw.trim() === '') return;
      for (const [cls, re] of RULES) if (re.test(line)) found.push({ class: cls, ...at });
      if (binary) return;
      if (EMAIL.test(raw)) found.push({ class: 'email', ...at });
      lines.push(line);
      where.push(at);
    });
  }
  return lines.length === 0 ? found : [...found, ...secretScan(lines, where)];
}

export function scanTree(dir, identity) {
  const files = filesUnder(dir);
  const texts = files.filter((f) => !f.dir).flatMap((f) => {
    const file = relative(dir, f.path);
    const text = readFileSync(f.path, 'utf8');
    if (!text.startsWith('SQLite format 3\0')) return [{ file, text }];
    return [{ file, text, raw: true }, { file, text: cellsOf(f.path) }];
  });
  texts.push({ file: '(names)', text: files.map((f) => relative(dir, f.path)).join('\n') });
  return scanTexts(texts, identity);
}
