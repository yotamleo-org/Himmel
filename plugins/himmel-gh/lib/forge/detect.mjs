// forge/detect.mjs — the plugin's forge answer, delegated to
// scripts/lib/project-mode.mjs (env.FORGE > git config himmel.forge > origin host); bitbucket → 'bitbucket', everything else, undetermined included, → 'github'.

import { projectModeForge } from '../../../../scripts/lib/project-mode.mjs';

export function detectForge(cwd = process.cwd(), env = process.env) {
  const o = { cwd, env: { ...process.env, FORGE: env.FORGE || '' } };
  let f;
  try {
    f = projectModeForge({ ...o, quiet: true });
  } catch {
    f = projectModeForge({ ...o, forGuard: true });
  }
  return f === 'bitbucket' ? 'bitbucket' : 'github';
}
