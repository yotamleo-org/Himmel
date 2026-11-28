import { execFileSync } from 'node:child_process';

export function status(repoRoot, fullEnv) {
  return execFileSync('git', ['-C', repoRoot, 'status'], {
    encoding: 'utf8',
    env: (() => {
      const { GIT_DIR, GIT_WORK_TREE, GIT_COMMON_DIR, GIT_INDEX_FILE, ...rest } = fullEnv;
      return rest;
    })(),
  });
}
