#!/usr/bin/env node
//   node repo-facts.js defaultBranchRef <dir>  -> origin/<default branch>, after a fetch of it
//   node repo-facts.js worktrees <dir>         -> one worktree path per line
'use strict';
const path = require('path');
const { execFileSync } = require('child_process');
const { resolveBash } = require('./helpers');

const GUARDRAILS_LIB = path.join(__dirname, '..', '..', 'guardrails', 'lib.sh');
const QUIET = { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] };

function defaultBranchRef(dir) {
  const name = execFileSync(resolveBash(), ['-c', '. "$1" && default_branch "$2"', '_', GUARDRAILS_LIB, dir], QUIET).trim();
  try {
    execFileSync('git', ['-C', dir, 'fetch', '--quiet', 'origin', name], {
      ...QUIET, timeout: 120000, env: { ...process.env, GIT_TERMINAL_PROMPT: '0' },
    });
  } catch (_e) {
    throw new Error(`cannot read origin/${name} for ${dir}: fetch and re-run`);
  }
  return `origin/${name}`;
}

function localDefaultBranchRef(dir) {
  const name = execFileSync(resolveBash(), ['-c', '. "$1" && default_branch "$2"', '_', GUARDRAILS_LIB, dir], QUIET).trim();
  try {
    execFileSync('git', ['-C', dir, 'rev-parse', '--verify', '--quiet', `refs/remotes/origin/${name}`], QUIET);
  } catch (_e) {
    throw new Error(`no local origin/${name} ref for ${dir}; the default branch was not read`);
  }
  return `origin/${name}`;
}

function worktrees(dir) {
  return execFileSync('git', ['-C', dir, 'worktree', 'list', '--porcelain', '-z'], QUIET)
    .split('\0')
    .filter((line) => line.startsWith('worktree '))
    .map((line) => line.slice('worktree '.length));
}

module.exports = { defaultBranchRef, localDefaultBranchRef, worktrees };

if (require.main === module) {
  const [verb, dir] = process.argv.slice(2);
  if (!['defaultBranchRef', 'worktrees'].includes(verb) || !dir) {
    console.error('usage: repo-facts.js defaultBranchRef <dir> | worktrees <dir>');
    process.exit(2);
  }
  try {
    console.log(verb === 'worktrees' ? worktrees(dir).join('\n') : defaultBranchRef(dir));
  } catch (e) {
    console.error(verb === 'worktrees' ? `cannot list the worktrees of ${dir}` : e.message);
    process.exit(1);
  }
}
