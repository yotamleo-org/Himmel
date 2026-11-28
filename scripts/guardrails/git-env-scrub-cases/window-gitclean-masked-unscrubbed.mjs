import { execFileSync } from 'node:child_process';
import { gitClean } from '../../lanes/git-clean.mjs';

export function both(repoRoot) {
  const a = execFileSync('git', ['-C', repoRoot, 'status'], { encoding: 'utf8' });
  const b = gitClean(['-C', repoRoot, 'status'], { encoding: 'utf8' });
  return a + b;
}
