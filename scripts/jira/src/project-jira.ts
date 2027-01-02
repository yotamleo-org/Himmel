import { execFileSync } from 'node:child_process';
import { existsSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { readEnvFile } from './env-file.js';

const KEYS: ReadonlySet<string> = new Set(['JIRA_BASE_URL', 'JIRA_EMAIL', 'JIRA_PROJECT_KEY']);

export interface ProjectJira {
  /** The folder the command runs in, as git names it: a worktree or the main checkout. */
  top: string;
  /** Where .himmel/project.conf and project.conf.local stand: the main checkout. */
  root: string;
  url: string;
  email: string;
  key: string;
}

/** Without the environment's GIT_DIR and the like: the folder decides whose settings and key count. */
const git = (args: string[], cwd: string): string =>
  execFileSync('git', args, { encoding: 'utf8', cwd, env: { PATH: process.env.PATH, HOME: process.env.HOME }, stdio: ['ignore', 'pipe', 'ignore'] });

function gitShares(root: string): boolean {
  try {
    return /^\.himmel(\/project\.conf\.local)?$/im.test(git(['ls-files', '--', ':(icase).himmel'], root));
  } catch {
    return true;
  }
}

/** What the settings of the project at `cwd` say about its Jira, its person's own file first; null outside a checkout. */
export function projectJira(cwd = process.cwd()): ProjectJira | null {
  let top: string;
  let common: string;
  try {
    [top, common] = git(['rev-parse', '--path-format=absolute', '--show-toplevel', '--git-common-dir'], cwd).trim().split('\n');
  } catch {
    return null;
  }
  if (!top || !common) return null;
  const root = dirname(common);
  const shared = join(root, '.himmel', 'project.conf');
  const own = `${shared}.local`;
  const said: NodeJS.ProcessEnv = {};
  if (existsSync(own) && !gitShares(root)) readEnvFile(own, KEYS, said);
  readEnvFile(shared, KEYS, said);
  return { top, root, url: said.JIRA_BASE_URL ?? '', email: said.JIRA_EMAIL ?? '', key: said.JIRA_PROJECT_KEY ?? '' };
}

/** The host a key is saved for, `''` when the address is none. */
export function siteOf(url: string): string {
  try {
    return new URL(url).host;
  } catch {
    return '';
  }
}

/** A project's key stands in the keyring as `<host> <key>`, one entry, so that the two never come from different saves. */
export function keptKey(entry = ''): { site: string; key: string } {
  const at = entry.indexOf(' ');
  return { site: entry.slice(0, Math.max(at, 0)), key: entry.slice(at + 1) };
}
