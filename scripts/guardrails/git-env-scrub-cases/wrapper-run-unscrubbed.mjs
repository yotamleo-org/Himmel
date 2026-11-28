import { spawnSync } from 'node:child_process';

function run(cmd, args) {
  return spawnSync(cmd, args, { encoding: 'utf8' });
}

export function status(repoRoot) {
  return run('git', ['-C', repoRoot, 'status']);
}
