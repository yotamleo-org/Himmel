// scripts/lanes/git-clean.mjs — shared env-scrub helper for trust-path git
// calls from JS.
import { execFileSync } from 'node:child_process';

const SCRUB_KEYS = [
  'GIT_DIR', 'GIT_WORK_TREE', 'GIT_COMMON_DIR', 'GIT_INDEX_FILE',
  'GIT_OBJECT_DIRECTORY', 'GIT_ALTERNATE_OBJECT_DIRECTORIES', 'GIT_PREFIX',
  'GIT_IMPLICIT_WORK_TREE', 'GIT_GRAFT_FILE',
  'GIT_REPLACE_REF_BASE', 'GIT_SHALLOW_FILE', 'GIT_CONFIG',
  'GIT_CONFIG_PARAMETERS', 'GIT_CONFIG_COUNT',
];

export function gitCleanEnv(env = process.env) {
  const out = { ...env };
  for (const k of SCRUB_KEYS) delete out[k];
  return out;
}

export function gitClean(args, options = {}) {
  return execFileSync('git', args, { ...options, env: gitCleanEnv(options.env) }); // git-env-ok: env built by gitCleanEnv() above
}
