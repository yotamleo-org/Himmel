import { execFileSync } from 'node:child_process';
import { appendFileSync, mkdirSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';

export function sanitizeBreadcrumbToken(s: string): string {
  return s.replace(/[^A-Za-z0-9._-]/g, '-');
}

export function deriveRepoKey(remoteUrl: string): string {
  const last = remoteUrl.replace(/\/+$/, '').split('/').pop() ?? '';
  return last.replace(/\.git$/, '');
}

export function breadcrumbDir(home: string = homedir()): string {
  return join(home, '.claude', 'jira-breadcrumbs');
}

export function breadcrumbFileName(repoKey: string, branch: string): string {
  return `${sanitizeBreadcrumbToken(repoKey)}__${sanitizeBreadcrumbToken(branch)}.log`;
}

function gitOut(args: string[]): string {
  try {
    return execFileSync('git', args, { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).trim();
  } catch {
    return '';
  }
}

export function writeJiraBreadcrumb(ticket: string): void {
  try {
    if (!ticket) return;
    const remote = gitOut(['remote', 'get-url', 'origin']);
    let repoKey: string;
    if (remote) {
      repoKey = deriveRepoKey(remote);
    } else {
      const top = gitOut(['rev-parse', '--show-toplevel']);
      repoKey = top.split('/').pop() || 'unknown-repo';
    }
    const branch = gitOut(['branch', '--show-current']) || 'detached';
    const dir = breadcrumbDir();
    mkdirSync(dir, { recursive: true });
    const file = join(dir, breadcrumbFileName(repoKey, branch));
    const epoch = Math.floor(Date.now() / 1000);
    appendFileSync(file, `${epoch}\t${ticket}\n`);
  } catch {
  }
}
