#!/usr/bin/env node
// Usage: check-oxlint.mjs --base <commit> | --all, from the top of a checkout. The rules stand in oxlintrc.json beside this file.
// --base shows what the change since <commit> brought into the files it touches (a folder whose VENDORED.md <commit> already has is not ours), also an old function that grew over the limit; --all shows the rules of severity "error" in every file.
// Exit: 0 clean, 1 findings, 2 the check could not run.
import { execFileSync, spawnSync } from 'node:child_process';
import { lstatSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, extname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const tool = `oxlint@${JSON.parse(readFileSync(join(here, 'landmines/package.json'), 'utf8')).dependencies.oxlint}`;

const git = (...args) => execFileSync('git', args, { maxBuffer: 2 ** 28 });
const names = (...args) => git(...args).toString().split('\0').slice(0, -1);

const [mode, base] = process.argv.slice(2);
let vendored = [];
const program = (f) => extname(f) === '' && lstatSync(f).isFile() && /^#!.*\b(node|bun)\b/.test(readFileSync(f, 'utf8'));
const ours = (f) => (/\.[cm]?[jt]sx?$/.test(f) || program(f)) && !/(^|\/)(dist|node_modules|fixtures|__fixtures__)\/|\.min\.js$/.test(f)
  && !vendored.some((dir) => f.startsWith(dir));

function scratch(work) {
  const dir = mkdtempSync(join(tmpdir(), 'check-oxlint-'));
  try {
    return work(dir);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

function put(dir, file, content) {
  mkdirSync(join(dir, dirname(file)), { recursive: true });
  writeFileSync(join(dir, file), content);
}

function lint(cwd, files) {
  const named = files.filter((f) => extname(f) !== '');
  const bare = files.filter((f) => extname(f) === '');
  return [...ask(cwd, named), ...scratch((dir) => {
    for (const f of bare) put(dir, `${f}.js`, readFileSync(join(cwd, f)));
    return ask(dir, bare.map((f) => `${f}.js`)).map((d) => ({ ...d, file: d.file.slice(0, -3) }));
  })];
}

function ask(cwd, files) {
  if (files.length === 0) return [];
  const args = ['x', tool, '-c', join(here, 'oxlintrc.json'), '--disable-nested-config', '--format', 'json', ...files];
  const run = spawnSync('bun', args, { cwd, encoding: 'utf8', maxBuffer: 2 ** 28, stdio: ['ignore', 'pipe', 'pipe'] });
  if (run.error) throw run.error;
  let said;
  try {
    said = JSON.parse(run.stdout);
  } catch {
    throw new Error(`${tool} gave no answer (exit ${run.status}): ${run.stderr}${run.stdout}`);
  }
  if (said.number_of_files !== files.length) throw new Error(`${tool} read ${said.number_of_files} of ${files.length} files`);
  const expected = said.diagnostics.some((d) => d.severity === 'error') ? 1 : 0;
  if (run.status !== expected) throw new Error(`${tool} ended with ${run.status}, its answer means ${expected}: ${run.stderr}`);
  return said.diagnostics.map((d) => ({
    severity: d.severity,
    line: d.labels[0]?.span.line ?? 1,
    file: d.filename,
    text: `${d.message} ${d.code ?? ''}`,
  }));
}

function changed(base) {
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

const COMPLEXITY = /(?<=complexity of )\d+/;
const identity = (f) => `${f.file}\0${f.text.replace(COMPLEXITY, '')}`;
const size = (f) => Number(f.text.match(COMPLEXITY)?.[0] ?? 0);

function brought(base) {
  const files = changed(base);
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

if (!(mode === '--all' && !base) && !(mode === '--base' && base)) {
  console.error('usage: check-oxlint.mjs --base <commit> | --all');
  process.exit(2);
}
try {
  const tree = names('ls-tree', '-rz', '--name-only', base ?? 'HEAD');
  vendored = tree.filter((f) => /(^|\/)VENDORED\.md$/.test(f)).map((f) => `${dirname(f)}/`);
  const found = mode === '--all' ? lint('.', names('ls-files', '-z').filter(ours)).filter((f) => f.severity === 'error') : brought(base);
  for (const f of found) console.log(`${f.file}:${f.line}: ${f.text}`);
  process.exitCode = found.length > 0 ? 1 : 0;
} catch (error) {
  console.error(`check-oxlint: ${error.message}`);
  process.exitCode = 2;
}
