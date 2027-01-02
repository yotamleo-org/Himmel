// What check-oxlint.mjs and check-ruff.mjs share: which files are ours, what a change brought, and the two modes on the command line.
// --base <commit> shows what the change since <commit> brought into the files it touches (a folder whose VENDORED.md <commit> already has is not ours, and is read only where the check asks for it), also an old function that grew over the limit; --all shows the findings of severity "error" in every file.
// Exit: 0 clean, 1 findings, 2 the check could not run.
import { execFileSync } from 'node:child_process';
import { lstatSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, extname, join } from 'node:path';

const git = (...args) => execFileSync('git', args, { maxBuffer: 2 ** 28 });
const names = (...args) => git(...args).toString().split('\0').slice(0, -1);

export const program = (f, language) => extname(f) === '' && lstatSync(f).isFile() && language.test(readFileSync(f, 'utf8').split('\n', 1)[0]);

export function scratch(work) {
  const dir = mkdtempSync(join(tmpdir(), 'check-lint-'));
  try {
    return work(dir);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

export function put(dir, file, content) {
  mkdirSync(join(dir, dirname(file)), { recursive: true });
  writeFileSync(join(dir, file), content);
}

function changed(base, ours) {
  const fields = names('diff', '--name-status', '-z', '-M', '--diff-filter=d', base, 'HEAD');
  const files = [];
  while (fields.length > 0) {
    const status = fields.shift();
    const was = fields.shift();
    const now = /^[RC]/.test(status) ? fields.shift() : was;
    if (ours(now)) files.push({ now, was: status === 'A' ? null : was });
  }
  return files;
}

const COMPLEXITY = /(?<=complexity of |too complex \()\d+/;
const identity = (f) => `${f.file}\0${f.text.replace(COMPLEXITY, '')}`;
const size = (f) => Number(f.text.match(COMPLEXITY)?.[0] ?? 0);

function brought(base, ours, lint) {
  const files = changed(base, ours);
  const old = files.filter((f) => f.was);
  return scratch((dir) => {
    for (const { now, was } of old) put(dir, now, git('show', `${base}:${was}`));
    const before = lint(dir, old.map((f) => f.now)).sort((a, b) => size(a) - size(b));
    return lint('.', files.map((f) => f.now)).filter((f) => {
      const at = before.findIndex((b) => identity(b) === identity(f) && size(b) >= size(f));
      if (at >= 0) before.splice(at, 1);
      return at < 0;
    });
  });
}

export function check(tool, written, lint, readsVendored = false) {
  const [mode, base] = process.argv.slice(2);
  if (!(mode === '--all' && !base) && !(mode === '--base' && base)) {
    console.error(`usage: ${tool}.mjs --base <commit> | --all`);
    process.exitCode = 2;
    return;
  }
  try {
    const vendored = names('ls-tree', '-rz', '--name-only', base ?? 'HEAD').filter((f) => /(^|\/)VENDORED\.md$/.test(f)).map((f) => `${dirname(f)}/`);
    const ours = (f) => written(f) && !vendored.some((dir) => f.startsWith(dir));
    const found = mode === '--all' ? lint('.', names('ls-files', '-z').filter(ours)).filter((f) => f.severity === 'error') : brought(base, readsVendored ? written : ours, lint);
    for (const f of found) console.log(`${f.file}:${f.line}: ${f.text}`);
    process.exitCode = found.length > 0 ? 1 : 0;
  } catch (error) {
    console.error(`${tool}: ${error.message}`);
    process.exitCode = 2;
  }
}
