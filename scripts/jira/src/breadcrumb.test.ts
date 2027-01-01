import { describe, it, expect, afterEach } from 'vitest';
import { execFileSync, spawnSync } from 'node:child_process';
import { mkdtempSync, readFileSync, realpathSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { basename, dirname, join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import {
  sanitizeBreadcrumbToken,
  deriveRepoKey,
  breadcrumbDir,
  breadcrumbFileName,
  writeJiraBreadcrumb,
} from './breadcrumb.js';

describe('sanitizeBreadcrumbToken', () => {
  it('keeps safe filename chars', () => {
    expect(sanitizeBreadcrumbToken('himmel_1.0')).toBe('himmel_1.0'); // leak-allow: hostname test fixture repo-key string exercising the sanitizer
  });
  it('replaces slashes (branch names) with dashes', () => {
    expect(sanitizeBreadcrumbToken('feat/jira-nudge')).toBe('feat-jira-nudge');
  });
  it('replaces other unsafe chars', () => {
    expect(sanitizeBreadcrumbToken('a b@c:d')).toBe('a-b-c-d');
  });
});

describe('deriveRepoKey', () => {
  it('handles https remotes', () => {
    expect(deriveRepoKey('https://github.com/yotamleo/himmel.git')).toBe('himmel'); // leak-allow: hostname test fixture https remote for repo-key derivation
  });
  it('handles ssh remotes', () => {
    expect(deriveRepoKey('git@github.com:yotamleo/himmel.git')).toBe('himmel'); // leak-allow: hostname test fixture ssh remote for repo-key derivation
  });
  it('handles a remote with no .git suffix', () => {
    expect(deriveRepoKey('https://github.com/yotamleo/himmel')).toBe('himmel'); // leak-allow: hostname test fixture remote URL without a .git suffix
  });
});

describe('breadcrumbFileName', () => {
  it('joins sanitized repo key and branch', () => {
    expect(breadcrumbFileName('himmel', 'feat/x')).toBe('himmel__feat-x.log'); // leak-allow: hostname test fixture verifying the breadcrumb filename join format
  });
});

describe('writeJiraBreadcrumb (integration)', () => {
  const tmps: string[] = [];
  const origCwd = process.cwd();
  const origHome = process.env.HOME;
  const origUserprofile = process.env.USERPROFILE;

  afterEach(() => {
    process.chdir(origCwd);
    if (origHome === undefined) delete process.env.HOME;
    else process.env.HOME = origHome;
    if (origUserprofile === undefined) delete process.env.USERPROFILE;
    else process.env.USERPROFILE = origUserprofile;
    for (const d of tmps.splice(0)) rmSync(d, { recursive: true, force: true });
  });

  it('appends an <epoch>\\t<ticket> line at the repo+branch path', () => {
    const home = mkdtempSync(join(tmpdir(), 'bc-home-'));
    const repo = mkdtempSync(join(tmpdir(), 'bc-repo-'));
    tmps.push(home, repo);
    process.env.HOME = home;
    process.env.USERPROFILE = home;

    const git = (...args: string[]) =>
      execFileSync('git', args, { cwd: repo, stdio: 'pipe' });
    git('init', '-q');
    git('remote', 'add', 'origin', 'https://github.com/acme/demo-repo.git');
    git('checkout', '-q', '-b', 'feat/thing');
    process.chdir(repo);

    writeJiraBreadcrumb('ACME-618');

    const file = join(breadcrumbDir(home), 'demo-repo__feat-thing.log');
    const content = readFileSync(file, 'utf8');
    expect(content).toMatch(/^\d+\tACME-618\n$/);
  });

  it('is a no-op for an empty ticket', () => {
    const home = mkdtempSync(join(tmpdir(), 'bc-home-'));
    tmps.push(home);
    process.env.HOME = home;
    process.env.USERPROFILE = home;
    expect(() => writeJiraBreadcrumb('')).not.toThrow();
  });

  function runBreadcrumbChild(cwd: string, home: string, ticket: string) {
    const jiraDir = join(dirname(fileURLToPath(import.meta.url)), '..');
    const mod = process.versions.bun
      ? join(jiraDir, 'src', 'breadcrumb.ts')
      : join(jiraDir, 'dist', 'breadcrumb.js');
    const env: NodeJS.ProcessEnv = {
      ...process.env,
      HOME: home,
      USERPROFILE: home,
      BC_MOD: pathToFileURL(mod).href,
      BC_TICKET: ticket,
    };
    delete env.GIT_DIR;
    delete env.GIT_WORK_TREE;
    delete env.GIT_COMMON_DIR;
    delete env.GIT_INDEX_FILE;
    if (process.platform !== 'win32') env.GIT_CEILING_DIRECTORIES = realpathSync(dirname(cwd));
    return spawnSync(
      process.execPath,
      ['-e', 'import(process.env.BC_MOD).then((m) => m.writeJiraBreadcrumb(process.env.BC_TICKET)).catch((e) => { console.error(e); process.exit(1); })'],
      { cwd, env, encoding: 'utf8', timeout: 30000 },
    );
  }

  it('prints nothing to stderr when run outside a git repository', () => {
    const home = mkdtempSync(join(tmpdir(), 'bc-home-'));
    const nonGit = mkdtempSync(join(tmpdir(), 'bc-nongit-'));
    tmps.push(home, nonGit);

    const run = runBreadcrumbChild(nonGit, home, 'ACME-9594');
    expect(run.error).toBeUndefined();
    expect(run.status).toBe(0);
    expect(run.stderr).toBe('');

    const file = join(breadcrumbDir(home), 'unknown-repo__detached.log');
    expect(readFileSync(file, 'utf8')).toMatch(/^\d+\tACME-9594\n$/);
  });

  it('prints nothing to stderr in a git repository with no origin remote', () => {
    const home = mkdtempSync(join(tmpdir(), 'bc-home-'));
    const repo = mkdtempSync(join(tmpdir(), 'bc-noorigin-'));
    tmps.push(home, repo);

    const git = (...args: string[]) =>
      execFileSync('git', args, { cwd: repo, stdio: 'pipe' });
    git('init', '-q');
    git('checkout', '-q', '-b', 'feat/no-origin');

    const run = runBreadcrumbChild(repo, home, 'ACME-9595');
    expect(run.error).toBeUndefined();
    expect(run.status).toBe(0);
    expect(run.stderr).toBe('');

    const file = join(breadcrumbDir(home), breadcrumbFileName(basename(repo), 'feat/no-origin'));
    expect(readFileSync(file, 'utf8')).toMatch(/^\d+\tACME-9595\n$/);
  });
});
