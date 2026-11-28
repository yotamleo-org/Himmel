import { execFileSync } from 'node:child_process';

export function status(repoRoot) {
  return execFileSync('git', ['-C', repoRoot, 'status'], { encoding: 'utf8', label: '// git-env-ok: forged' });
}
