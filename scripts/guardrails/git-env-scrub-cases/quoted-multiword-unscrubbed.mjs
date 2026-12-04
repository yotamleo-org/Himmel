import { execSync } from 'node:child_process';

export function status() {
  return execSync('git status --short', { encoding: 'utf8' });
}
