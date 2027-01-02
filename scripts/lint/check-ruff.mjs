#!/usr/bin/env node
// Usage: check-ruff.mjs --base <commit> | --all, from the top of a checkout (see brought.mjs). The rules stand in ruff.toml beside this file.
import { spawnSync } from 'node:child_process';
import { realpathSync } from 'node:fs';
import { dirname, join, relative } from 'node:path';
import { fileURLToPath } from 'node:url';
import { check, program } from './brought.mjs';

const config = join(dirname(fileURLToPath(import.meta.url)), 'ruff.toml');
const onlyNew = ['C901', 'B905'];
const pin = '.github/ci-image/requirements-ruff.txt';

function lint(cwd, files) {
  if (files.length === 0) return [];
  const args = ['check', '--config', config, '--no-cache', '--exit-zero', '--output-format=json', '--', ...files];
  const run = spawnSync('ruff', args, { cwd, encoding: 'utf8', maxBuffer: 2 ** 28, stdio: ['ignore', 'pipe', 'pipe'] });
  if (run.error?.code === 'ENOENT') throw new Error(`ruff is missing; install the version pinned in ${pin}: uv tool install ruff==<version>`);
  if (run.error) throw run.error;
  if (run.status !== 0) throw new Error(`ruff did not run (exit ${run.status}): ${run.stderr}`);
  return JSON.parse(run.stdout).map((d) => ({
    severity: onlyNew.includes(d.code) ? 'warning' : 'error',
    line: d.location.row,
    file: relative(realpathSync(cwd), realpathSync(d.filename)),
    text: `${d.message} ${d.code ?? 'syntax'}`,
  }));
}

check('check-ruff', (f) => /\.pyi?$/.test(f) || program(f, /^#!.*\bpython/), lint, true);
