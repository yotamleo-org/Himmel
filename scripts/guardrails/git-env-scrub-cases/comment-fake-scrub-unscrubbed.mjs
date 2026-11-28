import { execFileSync } from 'node:child_process';

export function status(repoRoot) {
  return execFileSync('git', ['-C', repoRoot, 'status'], { encoding: 'utf8' });
  // GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE are NOT actually scrubbed
}
