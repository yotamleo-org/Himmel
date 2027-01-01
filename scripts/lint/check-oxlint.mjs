#!/usr/bin/env node
// Usage: check-oxlint.mjs --base <commit> | --all, from the top of a checkout (see brought.mjs). The rules stand in oxlintrc.json beside this file.
import { spawnSync } from 'node:child_process';
import { lstatSync, readFileSync } from 'node:fs';
import { dirname, extname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { check, put, scratch } from './brought.mjs';

const here = dirname(fileURLToPath(import.meta.url));
const tool = `oxlint@${JSON.parse(readFileSync(join(here, 'landmines/package.json'), 'utf8')).dependencies.oxlint}`;

const program = (f) => extname(f) === '' && lstatSync(f).isFile() && /^#!.*\b(node|bun)\b/.test(readFileSync(f, 'utf8'));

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

check('check-oxlint', (f) => /\.[cm]?[jt]sx?$/.test(f) || program(f), lint);
