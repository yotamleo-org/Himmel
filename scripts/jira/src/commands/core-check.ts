import { execFileSync } from 'node:child_process';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { coreMatch, expandPaths, loadCorePatterns, sizeGuard, type ChangeClass } from '../release/core.js';
import { readMirrorFilesUnverified } from '../release/engine.js';
import type { IssueSnap } from '../release/types.js';
import { defaultRoot } from './mirror.js';
import { list } from './release.js';

const repoRoot = join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..', '..');

export interface CoreInputOpts { corePaths?: string; widenReason?: string; mirror?: string }

export interface CoreInputs {
  patterns: string[];
  tracked: string[];
  guardLine: string | null;
  issues: Map<string, IssueSnap> | null;
}

export function loadCoreInputs(o: CoreInputOpts): CoreInputs {
  const patterns = loadCorePatterns(o.corePaths ?? join(repoRoot, 'scripts', 'ci', 'core-paths.txt'));
  const tracked = execFileSync('git', ['ls-files'], { cwd: repoRoot, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 })
    .split('\n').filter(Boolean);
  const guard = sizeGuard(patterns, tracked, o.widenReason);
  const mirror = o.mirror ?? (process.env.JIRA_PROJECT_KEY ? defaultRoot(process.env.JIRA_PROJECT_KEY) : null);
  return { patterns, tracked, guardLine: guard.line, issues: mirror ? readMirrorFilesUnverified(mirror).issues : null };
}

export function coreGroupLines(inputs: CoreInputs, paths: string, keys: string[], changeClass?: ChangeClass): string[] {
  const { patterns, tracked, issues } = inputs;
  return coreMatch(expandPaths(list(paths), tracked), keys, { patterns, changeClass, issues });
}
