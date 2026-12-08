// forge/bitbucket-cli.mjs — resolve the himmel `bitbucket` CLI argv prefix,
// the JS parallel of _bb_cmd / BITBUCKET_CMD in scripts/lib/forge-bitbucket.sh.
// env.BITBUCKET_CLI overrides the default (the test seam): a JSON array is an exact argv with no splitting, any other string is space-split.

import { spawnSync } from 'node:child_process';
import { dirname, join, resolve } from 'node:path';

export function bitbucketCli(env = process.env, cwd = process.cwd()) {
  if (env.BITBUCKET_CLI && env.BITBUCKET_CLI.trim()) {
    const raw = env.BITBUCKET_CLI.trim();
    if (raw.startsWith('[')) {
      try {
        const argv = JSON.parse(raw);
        if (Array.isArray(argv) && argv.length && argv.every((a) => typeof a === 'string')) {
          return argv;
        }
      } catch {
      }
    }
    return raw.split(/\s+/);
  }
  let root = '';
  try {
    const r = spawnSync('git', ['rev-parse', '--git-common-dir'], {
      cwd,
      encoding: 'utf8',
    });
    if (r.status === 0 && typeof r.stdout === 'string' && r.stdout.trim()) {
      root = dirname(resolve(cwd, r.stdout.trim()));
    }
  } catch {
    root = '';
  }
  if (!root) return ['bitbucket'];
  return ['node', join(root, 'scripts', 'bitbucket', 'dist', 'index.js')];
}

import { spawn } from 'node:child_process';
import { buildErrorStderr } from '../init-flow.mjs';

export function spawnForge(argv, args, opts = {}) {
  const [cmd, ...prefix] = argv;
  return new Promise((resolve) => {
    let stdout = '';
    let stderr = '';
    const proc = spawn(cmd, [...prefix, ...args], {
      stdio: ['ignore', 'pipe', 'pipe'],
      ...opts,
    });
    proc.stdout.on('data', (d) => (stdout += d.toString()));
    proc.stderr.on('data', (d) => (stderr += d.toString()));
    proc.on('error', (err) => {
      const code = err.code === 'ENOENT' ? 127 : 1;
      resolve({ stdout, stderr: buildErrorStderr(stderr, err), exitCode: code });
    });
    proc.on('close', (code, signal) =>
      resolve({
        stdout,
        stderr: signal ? `${stderr}${cmd} killed by signal ${signal}\n` : stderr,
        exitCode: code ?? (signal ? 129 : 1),
      }),
    );
  });
}
