import { execFileSync } from 'node:child_process';

const GIT = 'git';

export function status(repoRoot) {
  return execFileSync(GIT, ['-C', repoRoot, 'status'], { encoding: 'utf8' });
}
