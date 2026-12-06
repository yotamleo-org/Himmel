import { execFileSync } from 'node:child_process';

export function status(repoRoot: string): string {
  return execFileSync('git', ['-C', repoRoot, 'status'], { encoding: 'utf8' });
}
