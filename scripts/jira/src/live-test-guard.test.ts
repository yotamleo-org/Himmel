import { describe, it, expect, afterEach, vi } from 'vitest';
import { spawn } from 'node:child_process';

const door = vi.hoisted(() => ({ calls: 0 }));
vi.mock('node:child_process', async (orig) => {
  const m = await orig<typeof import('node:child_process')>();
  const spawnSync = ((cmd: string, args?: readonly string[], opts?: object) => {
    if (cmd === 'bash' && String(args?.[0] ?? '').endsWith('/test-run-guard')) {
      door.calls++;
      return { status: 77, signal: null, output: [], pid: 0, stdout: null, stderr: null };
    }
    return m.spawnSync(cmd, args ?? [], opts ?? {});
  }) as unknown as typeof m.spawnSync;
  return { ...m, spawnSync };
});
import { mkdtempSync, mkdirSync, writeFileSync, readFileSync, rmSync, symlinkSync } from 'node:fs';
import { createRequire } from 'node:module';
import { tmpdir } from 'node:os';
import { dirname, join, relative } from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  isClaudeProc, jiraIsLoopback, jiraIsUnreachable, liveTestContext, liveTestGuard, markSession, parseOwnKeys, resolveTestProject,
  splitUploadUrl, testProjectConfigDir, writeTargets,
} from './live-test-guard.js';

const here = dirname(fileURLToPath(import.meta.url));
const temps: string[] = [];
const temp = (prefix: string): string => {
  const d = mkdtempSync(join(tmpdir(), prefix));
  temps.push(d);
  return d;
};
afterEach(() => {
  for (const d of temps.splice(0)) rmSync(d, { recursive: true, force: true });
});

function station(files: { local?: string; conf?: string }): string {
  const dir = temp('ltg-conf-');
  if (files.local !== undefined) writeFileSync(join(dir, 'himmel.conf.local'), files.local);
  if (files.conf !== undefined) writeFileSync(join(dir, 'himmel.conf'), files.conf);
  return dir;
}

function profiled(files: { local?: string; conf: string; profile: string }): string {
  const dir = station({ local: files.local });
  const repo = join(dir, 'repo');
  mkdirSync(join(repo, 'profiles'), { recursive: true });
  writeFileSync(join(repo, 'himmel.conf'), files.conf);
  writeFileSync(join(repo, 'profiles', 'x.conf'), files.profile);
  symlinkSync(join(repo, 'himmel.conf'), join(dir, 'himmel.conf'));
  return dir;
}

interface FakeProc { pid: number; ppid: number; exe?: string; argv?: string[]; environ?: string[] | null; status?: string }
function fakeProc(procs: FakeProc[]): string {
  const root = temp('ltg-proc-');
  for (const p of procs) {
    const d = join(root, String(p.pid));
    mkdirSync(d);
    writeFileSync(join(d, 'status'), p.status ?? `Name:\tx\nPPid:\t${p.ppid}\n`);
    writeFileSync(join(d, 'cmdline'), (p.argv ?? ['x']).map((a) => `${a}\0`).join(''));
    if (p.environ !== null) writeFileSync(join(d, 'environ'), (p.environ ?? []).map((e) => `${e}\0`).join(''));
    if (p.exe) symlinkSync(p.exe, join(d, 'exe'));
  }
  return root;
}
const init: FakeProc = { pid: 1, ppid: 0, exe: '/usr/lib/systemd/systemd', argv: ['/sbin/init'] };
const claude = (pid: number, ppid: number, environ: string[] | null = []): FakeProc =>
  ({ pid, ppid, exe: '/x/bin/claude', argv: ['claude'], environ });
const bash = (pid: number, ppid: number, environ: string[] = []): FakeProc =>
  ({ pid, ppid, exe: '/usr/bin/bash', argv: ['bash'], environ });
const self = (pid: number, ppid: number): FakeProc => ({ pid, ppid, exe: '/usr/bin/node', argv: ['node', 'dist/index.js'] });

describe('resolveTestProject', () => {
  it('I6 reads JIRA_TEST_PROJECT from himmel.conf.local over himmel.conf, ignoring process env and project .env', () => {
    const dir = station({ local: 'JIRA_TEST_PROJECT=HTEST\n', conf: 'JIRA_TEST_PROJECT=OTHER\nHIMMEL_PROFILE=x\n' });
    mkdirSync(join(dir, 'profiles'));
    writeFileSync(join(dir, 'profiles', 'x.conf'), 'JIRA_TEST_PROJECT=X\n');
    writeFileSync(join(dir, '.env'), 'JIRA_TEST_PROJECT=X\n');
    const prev = process.env.JIRA_TEST_PROJECT;
    process.env.JIRA_TEST_PROJECT = 'HIMMEL';
    try {
      expect(resolveTestProject(dir)).toEqual({ testProject: 'HTEST', problem: null });
    } finally {
      if (prev === undefined) delete process.env.JIRA_TEST_PROJECT; else process.env.JIRA_TEST_PROJECT = prev;
    }
  });

  it('reads the station profile between himmel.conf.local and himmel.conf, as the Setup page does', () => {
    const dir = profiled({ local: 'HIMMEL_PROFILE=x\n', conf: 'JIRA_TEST_PROJECT=OTHER\n', profile: 'JIRA_TEST_PROJECT=PROF\n' });
    expect(resolveTestProject(dir)).toEqual({ testProject: 'PROF', problem: null });
    writeFileSync(join(dir, 'himmel.conf.local'), 'HIMMEL_PROFILE=x\nJIRA_TEST_PROJECT=LOCAL\n');
    expect(resolveTestProject(dir)).toEqual({ testProject: 'LOCAL', problem: null });
  });

  it('a profile that sets nothing falls through to himmel.conf; no active profile reads the two files only', () => {
    expect(resolveTestProject(profiled({ local: 'HIMMEL_PROFILE=x\n', conf: 'JIRA_TEST_PROJECT=BASE\n', profile: 'JIRA_PROJECTS=A\n' })).testProject).toBe('BASE');
    const none = profiled({ conf: 'JIRA_TEST_PROJECT=BASE\n', profile: 'JIRA_TEST_PROJECT=PROF\n' });
    expect(resolveTestProject(none).testProject).toBe('BASE');
  });

  it('the work-project check reads the profile layer too', () => {
    const dir = profiled({ local: 'HIMMEL_PROFILE=x\n', conf: 'JIRA_TEST_PROJECT=HTEST\n', profile: 'JIRA_PROJECTS=HTEST\n' });
    expect(resolveTestProject(dir)).toEqual({ testProject: null, problem: 'HTEST is a work project (JIRA_PROJECTS)' });
  });

  it('the profile name comes from himmel.conf.local, never the process env', () => {
    const dir = profiled({ conf: 'JIRA_TEST_PROJECT=BASE\n', profile: 'JIRA_TEST_PROJECT=PROF\n' });
    const prev = process.env.HIMMEL_PROFILE;
    process.env.HIMMEL_PROFILE = 'x';
    try {
      expect(resolveTestProject(dir).testProject).toBe('BASE');
    } finally {
      if (prev === undefined) delete process.env.HIMMEL_PROFILE; else process.env.HIMMEL_PROFILE = prev;
    }
  });

  it('an empty profile value falls through, and an unsafe or unlinked profile is no layer', () => {
    const empty = profiled({ local: 'HIMMEL_PROFILE=x\n', conf: 'JIRA_TEST_PROJECT=BASE\n', profile: 'JIRA_TEST_PROJECT=\n' });
    expect(resolveTestProject(empty).testProject).toBe('BASE');
    const unsafe = profiled({ local: 'HIMMEL_PROFILE=../x\n', conf: 'JIRA_TEST_PROJECT=BASE\n', profile: 'JIRA_TEST_PROJECT=PROF\n' });
    writeFileSync(join(unsafe, 'repo', 'x.conf'), 'JIRA_TEST_PROJECT=PROF\n');
    expect(resolveTestProject(unsafe).testProject).toBe('BASE');
    const unlinked = station({ local: 'HIMMEL_PROFILE=x\n', conf: 'JIRA_TEST_PROJECT=BASE\n' });
    mkdirSync(join(unlinked, 'profiles'));
    writeFileSync(join(unlinked, 'profiles', 'x.conf'), 'JIRA_TEST_PROJECT=PROF\n');
    expect(resolveTestProject(unlinked).testProject).toBe('BASE');
  });

  it('reads a value with an inline comment and CRLF', () => {
    expect(resolveTestProject(station({ conf: 'JIRA_TEST_PROJECT=HTEST # the test project\r\n' })).testProject).toBe('HTEST');
  });

  it('an empty .local value falls through', () => {
    expect(resolveTestProject(station({ local: 'JIRA_TEST_PROJECT=\n', conf: 'JIRA_TEST_PROJECT=HTEST\n' })).testProject).toBe('HTEST');
  });

  it('no JIRA_TEST_PROJECT is no test project, with the reason', () => {
    expect(resolveTestProject(station({ conf: 'JIRA_PROJECTS=HIMMEL\n' }))).toEqual({
      testProject: null, problem: 'no JIRA_TEST_PROJECT is set in himmel.conf or himmel.conf.local',
    });
  });

  it('I7 refuses a work project, the station JIRA_PROJECT_KEY and a malformed key', () => {
    const dir = station({ conf: 'JIRA_PROJECTS=HIMMEL,LUNA\nJIRA_PROJECT_KEY=LUNA\n' });
    expect(resolveTestProject(dir, 'HIMMEL')).toEqual({ testProject: null, problem: 'HIMMEL is a work project (JIRA_PROJECTS)' });
    const keyOnly = station({ conf: 'JIRA_PROJECT_KEY=LUNA\n' });
    expect(resolveTestProject(keyOnly, 'LUNA').problem).toContain('LUNA is a work project');
    for (const bad of ['h_test', 'HT_EST']) {
      expect(resolveTestProject(dir, bad).problem).toContain('is not a Jira project key');
    }
  });

  it('I7 the project-key format matches secret-store.js project-key', () => {
    const require = createRequire(import.meta.url);
    const { validate } = require('../../himmelctl/lib/secret-store.js') as { validate: (n: string, v: string) => { ok: boolean } };
    const dir = station({});
    for (const key of ['HTEST', 'H2', 'A1B2', 'h_test', 'HT_EST', 'H', '1H', 'HTEST-1', 'htest']) {
      const ours = !(resolveTestProject(dir, key).problem ?? '').includes('is not a Jira project key');
      expect([key, ours]).toEqual([key, validate('JIRA_PROJECT_KEY', key).ok]);
    }
  });

  it('I7 the work-project keys come from the station files only', () => {
    const dir = station({ conf: 'JIRA_TEST_PROJECT=HTEST\nJIRA_PROJECTS=HIMMEL\n' });
    const project = temp('ltg-project-');
    writeFileSync(join(project, '.env'), 'JIRA_PROJECT_KEY=HTEST\n');
    const prev = { key: process.env.JIRA_PROJECT_KEY, list: process.env.JIRA_PROJECTS, cwd: process.cwd() };
    process.env.JIRA_PROJECT_KEY = 'HTEST';
    process.env.JIRA_PROJECTS = 'HTEST';
    process.chdir(project);
    try {
      expect(resolveTestProject(dir)).toEqual({ testProject: 'HTEST', problem: null });
    } finally {
      process.chdir(prev.cwd);
      if (prev.key === undefined) delete process.env.JIRA_PROJECT_KEY; else process.env.JIRA_PROJECT_KEY = prev.key;
      if (prev.list === undefined) delete process.env.JIRA_PROJECTS; else process.env.JIRA_PROJECTS = prev.list;
    }
  });
});

describe('parseOwnKeys', () => {
  it('I16 parseOwnKeys accepts and refuses own-keys.tsv', () => {
    const rows = readFileSync(join(here, 'fixtures', 'own-keys.tsv'), 'utf8').split('\n').filter((l) => l.includes('\t'));
    expect(rows.length).toBe(10);
    for (const row of rows) {
      const [value, verdict] = row.split('\t');
      expect([value, parseOwnKeys(value) !== null]).toEqual([value, verdict === 'accept']);
    }
    expect(parseOwnKeys('none')).toEqual([]);
    expect(parseOwnKeys('ACME-1,GAMMA-22')).toEqual(['ACME-1', 'GAMMA-22']);
  });
});

describe('the session record a T3 start writes', () => {
  const marked = (id: string, content: string): string => {
    const dir = station({});
    mkdirSync(join(dir, 'state', 'live-test'), { recursive: true });
    writeFileSync(join(dir, 'state', 'live-test', id), content);
    return dir;
  };
  const context = (env: NodeJS.ProcessEnv) => liveTestContext({ procRoot: fakeProc([init, self(30, 1)]), pid: 30, env });

  it.each(['CLAUDE_CODE_SESSION_ID', 'CODEX_THREAD_ID', 'T3_THREAD_ID'])('marks the session named by %s', (name) => {
    const dir = marked('s-1', 'ACME-1\n');
    expect(context({ HIMMEL_CONFIG_DIR: dir, [name]: 's-1' })).toEqual({ set: true, ownKeys: ['ACME-1'], configDir: dir });
  });

  it('marks only a non-empty record for this session, leaving an empty or other session unmarked', () => {
    const dir = marked('s-1', '');
    writeFileSync(join(dir, 'state', 'live-test', 's-marked'), 'ACME-1\n');
    expect(context({ HIMMEL_CONFIG_DIR: dir, CLAUDE_CODE_SESSION_ID: 's-marked' }).set).toBe(true);
    expect(context({ HIMMEL_CONFIG_DIR: dir, CLAUDE_CODE_SESSION_ID: 's-1' }).set).toBe(false);
    expect(context({ HIMMEL_CONFIG_DIR: dir, CLAUDE_CODE_SESSION_ID: 's-2' }).set).toBe(false);
  });

  it('keeps only the own keys every mark names', () => {
    const dir = marked('s-1', 'ACME-1,ACME-2\nACME-2\n');
    expect(context({ HIMMEL_CONFIG_DIR: dir, CLAUDE_CODE_SESSION_ID: 's-1' }).ownKeys).toEqual(['ACME-2']);
  });

  it("finds the record in the claude ancestor's config dir when a command names another one", () => {
    const dir = marked('s-1', 'ACME-1\n');
    const root = fakeProc([init, claude(10, 1, [`HIMMEL_CONFIG_DIR=${dir}`]), self(30, 10)]);
    const env = { HIMMEL_CONFIG_DIR: station({}), CLAUDE_CODE_SESSION_ID: 's-1' };
    expect(liveTestContext({ procRoot: root, pid: 30, env })).toEqual({ set: true, ownKeys: ['ACME-1'], configDir: dir });
  });

  it('finds the session id on an ancestor when a wrapper drops it', () => {
    const dir = marked('s-1', 'ACME-1\n');
    const shell = bash(20, 10, ['CLAUDE_CODE_SESSION_ID=s-1']);
    const root = fakeProc([init, claude(10, 1, [`HIMMEL_CONFIG_DIR=${dir}`]), shell, self(30, 20)]);
    expect(liveTestContext({ procRoot: root, pid: 30, env: {} })).toEqual({ set: true, ownKeys: ['ACME-1'], configDir: dir });
  });

  it('finds a codex record when a wrapper drops the session id and the config dir', () => {
    const dir = marked('s-1', 'ACME-1\n');
    const shell = bash(20, 1, ['CODEX_THREAD_ID=s-1', `HIMMEL_CONFIG_DIR=${dir}`]);
    const root = fakeProc([init, shell, self(30, 20)]);
    expect(liveTestContext({ procRoot: root, pid: 30, env: {} })).toEqual({ set: true, ownKeys: ['ACME-1'], configDir: dir });
  });

  it('reads an ancestor config folder only when that ancestor is claude or carries a session id', () => {
    const other = station({});
    mkdirSync(join(other, 'state', 'live-test', 's-1'), { recursive: true });
    const plain = fakeProc([init, bash(20, 1, [`HIMMEL_CONFIG_DIR=${other}`]), self(30, 20)]);
    expect(liveTestContext({ procRoot: plain, pid: 30, env: { CLAUDE_CODE_SESSION_ID: 's-1' } }).set).toBe(false);
    const withId = fakeProc([init, bash(20, 1, [`HIMMEL_CONFIG_DIR=${other}`, 'CLAUDE_CODE_SESSION_ID=s-1']), self(30, 20)]);
    expect(liveTestContext({ procRoot: withId, pid: 30, env: {} })).toEqual({ set: true, ownKeys: [], configDir: null });
  });

  it('marks only the worker session id introduced below a launcher ancestor', () => {
    const home = temp('live-test-home-');
    const dir = station({});
    const launcher = bash(10, 1, [`HOME=${home}`, 'CODEX_THREAD_ID=launcher-1']);
    const worker = claude(20, 10, [`HOME=${home}`, 'CODEX_THREAD_ID=launcher-1', 'CLAUDE_CODE_SESSION_ID=worker-1', `HIMMEL_CONFIG_DIR=${dir}`]);
    const root = fakeProc([init, launcher, worker, self(30, 20)]);
    markSession('own=ACME-1', {
      procRoot: root,
      pid: 30,
      env: { HOME: home, CODEX_THREAD_ID: 'launcher-1', CLAUDE_CODE_SESSION_ID: 'worker-1', HIMMEL_CONFIG_DIR: dir },
    });
    expect(context({ HOME: home, HIMMEL_CONFIG_DIR: dir, CLAUDE_CODE_SESSION_ID: 'worker-1' })).toEqual({ set: true, ownKeys: ['ACME-1'], configDir: dir });
    expect(context({ HOME: home, HIMMEL_CONFIG_DIR: dir, CODEX_THREAD_ID: 'launcher-1' }).set).toBe(false);
  });

  it('keeps the parent session config dir when a child sharing HOME marks under another config dir', () => {
    const home = temp('live-test-home-');
    const parentDir = station({});
    const childDir = station({});
    const parent = claude(10, 1, [`HOME=${home}`, `HIMMEL_CONFIG_DIR=${parentDir}`, 'CLAUDE_CODE_SESSION_ID=parent-1']);
    const child = bash(20, 10, [`HOME=${home}`, `HIMMEL_CONFIG_DIR=${childDir}`, 'CODEX_THREAD_ID=child-1']);
    const root = fakeProc([init, parent, child, self(30, 20)]);
    markSession('own=ACME-1,ACME-2', {
      procRoot: fakeProc([init, parent, self(30, 10)]),
      pid: 30,
      env: { HOME: home, HIMMEL_CONFIG_DIR: parentDir, CLAUDE_CODE_SESSION_ID: 'parent-1' },
    });
    markSession('own=ACME-1', {
      procRoot: root,
      pid: 30,
      env: { HOME: home, HIMMEL_CONFIG_DIR: childDir, CODEX_THREAD_ID: 'child-1' },
    });
    expect(liveTestContext({
      procRoot: root,
      pid: 30,
      env: { HOME: home, HIMMEL_CONFIG_DIR: childDir, CODEX_THREAD_ID: 'child-1' },
    })).toEqual({ set: true, ownKeys: ['ACME-1'], configDir: parentDir });
  });

  it('a Claude worker inheriting a marked Codex session records the launcher config dir even after losing ancestor visibility', () => {
    const home = temp('live-test-home-');
    const launcherDir = station({});
    const workerDir = station({});
    const launcher = bash(10, 1, [`HOME=${home}`, `HIMMEL_CONFIG_DIR=${launcherDir}`, 'CODEX_THREAD_ID=launcher-codex']);
    const worker = claude(20, 10, [`HOME=${home}`, `HIMMEL_CONFIG_DIR=${workerDir}`, 'CODEX_THREAD_ID=launcher-codex', 'CLAUDE_CODE_SESSION_ID=worker-claude']);
    markSession('own=ACME-1,ACME-2', {
      procRoot: fakeProc([init, launcher, self(30, 10)]),
      pid: 30,
      env: { HOME: home, HIMMEL_CONFIG_DIR: launcherDir, CODEX_THREAD_ID: 'launcher-codex' },
    });
    markSession('own=ACME-1', {
      procRoot: fakeProc([init, launcher, worker, self(30, 20)]),
      pid: 30,
      env: { HOME: home, HIMMEL_CONFIG_DIR: workerDir, CODEX_THREAD_ID: 'launcher-codex', CLAUDE_CODE_SESSION_ID: 'worker-claude' },
    });
    expect(readFileSync(join(home, '.himmel', 'state', 'live-test', 'worker-claude'), 'utf8')).toBe(`ACME-1\t${launcherDir}\n`);
    expect(context({ HOME: home, HIMMEL_CONFIG_DIR: workerDir, CODEX_THREAD_ID: 'launcher-codex', CLAUDE_CODE_SESSION_ID: 'worker-claude' }))
      .toEqual({ set: true, ownKeys: ['ACME-1'], configDir: launcherDir });
  });

  it('refuses --mark and fails closed when a claude ancestor env config dir conflicts with an inherited Codex record', () => {
    const home = temp('live-test-home-');
    const codexDir = station({});
    const claudeDir = station({});
    const codex = bash(10, 1, [`HOME=${home}`, `HIMMEL_CONFIG_DIR=${codexDir}`, 'CODEX_THREAD_ID=codex-1']);
    const worker = claude(20, 10, [`HOME=${home}`, `HIMMEL_CONFIG_DIR=${claudeDir}`, 'HIMMEL_JIRA_LIVE_TEST=ACME-1', 'CODEX_THREAD_ID=codex-1', 'CLAUDE_CODE_SESSION_ID=claude-1']);
    const root = fakeProc([init, codex, worker, self(30, 20)]);
    markSession('own=ACME-1,ACME-2', {
      procRoot: fakeProc([init, codex, self(30, 10)]),
      pid: 30,
      env: { HOME: home, HIMMEL_CONFIG_DIR: codexDir, CODEX_THREAD_ID: 'codex-1' },
    });
    const env = { HOME: home, HIMMEL_CONFIG_DIR: claudeDir, CODEX_THREAD_ID: 'codex-1', CLAUDE_CODE_SESSION_ID: 'claude-1' };
    expect(() => markSession('own=ACME-1', { procRoot: root, pid: 30, env })).toThrow(/no session id or config dir/);
    expect(liveTestContext({ procRoot: root, pid: 30, env })).toEqual({ set: true, ownKeys: [], configDir: null });
    expect(() => readFileSync(join(home, '.himmel', 'state', 'live-test', 'claude-1'), 'utf8')).toThrow(/ENOENT/);
  });

  it('refuses --mark when two marked claude ancestors disagree on config dir', () => {
    const home = temp('live-test-home-');
    const outerDir = station({});
    const innerDir = station({});
    const outer = claude(10, 1, [`HOME=${home}`, `HIMMEL_CONFIG_DIR=${outerDir}`, 'HIMMEL_JIRA_LIVE_TEST=ACME-1']);
    const inner = claude(20, 10, [`HOME=${home}`, `HIMMEL_CONFIG_DIR=${innerDir}`, 'HIMMEL_JIRA_LIVE_TEST=ACME-1', 'CLAUDE_CODE_SESSION_ID=claude-inner']);
    const root = fakeProc([init, outer, inner, self(30, 20)]);
    const env = { HOME: home, HIMMEL_CONFIG_DIR: innerDir, CLAUDE_CODE_SESSION_ID: 'claude-inner' };
    expect(() => markSession('own=ACME-1', { procRoot: root, pid: 30, env })).toThrow(/marked claude ancestors disagree on config dir/);
    expect(() => readFileSync(join(home, '.himmel', 'state', 'live-test', 'claude-inner'), 'utf8')).toThrow(/ENOENT/);
  });

  it('refuses --mark when a marked claude ancestor has a relative HIMMEL_CONFIG_DIR', () => {
    const home = temp('live-test-home-');
    const rel = claude(10, 1, [`HOME=${home}`, 'HIMMEL_CONFIG_DIR=relative-cfg', 'HIMMEL_JIRA_LIVE_TEST=ACME-1', 'CLAUDE_CODE_SESSION_ID=claude-rel']);
    const root = fakeProc([init, rel, self(30, 10)]);
    const env = { HOME: home, HIMMEL_CONFIG_DIR: 'relative-cfg', CLAUDE_CODE_SESSION_ID: 'claude-rel' };
    expect(() => markSession('own=ACME-1', { procRoot: root, pid: 30, env })).toThrow(/no session id or config dir/);
    expect(() => readFileSync(join(home, '.himmel', 'state', 'live-test', 'claude-rel'), 'utf8')).toThrow(/ENOENT/);
  });

  it('writes the mark to the marked claude ancestor absolute config dir and skips a relative worker HIMMEL_CONFIG_DIR', () => {
    const ancDir = station({});
    const anc = claude(10, 1, [`HIMMEL_CONFIG_DIR=${ancDir}`, 'HIMMEL_JIRA_LIVE_TEST=ACME-1,ACME-2']);
    const root = fakeProc([init, anc, self(30, 10)]);
    const rel = relative(process.cwd(), temp('live-test-rel-'));
    const env = { HIMMEL_CONFIG_DIR: rel, CLAUDE_CODE_SESSION_ID: 'worker-rel' };
    markSession('own=ACME-1', { procRoot: root, pid: 30, env });
    expect(readFileSync(join(ancDir, 'state', 'live-test', 'worker-rel'), 'utf8')).toBe(`ACME-1\t${ancDir}\n`);
    expect(() => readFileSync(join(rel, 'state', 'live-test', 'worker-rel'), 'utf8')).toThrow(/ENOENT/);
    expect(liveTestContext({ procRoot: root, pid: 30, env: { HIMMEL_CONFIG_DIR: 'elsewhere', CLAUDE_CODE_SESSION_ID: 'worker-rel' } }))
      .toEqual({ set: true, ownKeys: ['ACME-1'], configDir: ancDir });
  });

  it('refuses a recorded session a write outside the test project, and lets an ordinary one write', async () => {
    const url = 'https://station.atlassian.net';
    const dir = marked('s-1', 'ACME-1\n');
    writeFileSync(join(dir, 'himmel.conf'), `JIRA_TEST_PROJECT=HTEST\nJIRA_BASE_URL=${url}\n`);
    const write = (project: string): Promise<void> =>
      liveTestGuard('/rest/api/3', 'POST', '/issue', { fields: { project: { key: project } } }, url, async <T>() => ({}) as T);
    vi.stubEnv('HIMMEL_CONFIG_DIR', dir);
    vi.stubEnv('CODEX_THREAD_ID', '');
    vi.stubEnv('T3_THREAD_ID', '');
    try {
      vi.stubEnv('CLAUDE_CODE_SESSION_ID', 's-1');
      await expect(write('ACME')).rejects.toThrow(/live-test write refused: .* targets project ACME/);
      await expect(write('HTEST')).resolves.toBeUndefined();
      vi.stubEnv('CLAUDE_CODE_SESSION_ID', 's-2');
      await expect(write('ACME')).resolves.toBeUndefined();
    } finally {
      vi.unstubAllEnvs();
    }
  });

  it('a record that cannot be read or holds a relative config dir is marked with no keys and no config dir', () => {
    const dir = station({});
    mkdirSync(join(dir, 'state', 'live-test', 's-1'), { recursive: true });
    expect(context({ HIMMEL_CONFIG_DIR: dir, CLAUDE_CODE_SESSION_ID: 's-1' })).toEqual({ set: true, ownKeys: [], configDir: null });
    writeFileSync(join(dir, 'state', 'live-test', 's-rel'), 'ACME-1\trelative-cfg\n');
    expect(context({ HIMMEL_CONFIG_DIR: dir, CLAUDE_CODE_SESSION_ID: 's-rel' })).toEqual({ set: true, ownKeys: [], configDir: null });
  });
});

describe('liveTestContext', () => {
  it('I4 marker is the union of own env and every claude ancestor', () => {
    const marked = [claude(10, 1, ['HIMMEL_JIRA_LIVE_TEST=ACME-1', 'HOME=/h']), bash(20, 10), self(30, 20)];
    const root = fakeProc([init, ...marked]);
    expect(liveTestContext({ procRoot: root, pid: 30, env: {} })).toMatchObject({ set: true, ownKeys: ['ACME-1'] });
    expect(liveTestContext({ procRoot: root, pid: 30, env: { HIMMEL_JIRA_LIVE_TEST: '' } }).set).toBe(true);
    expect(liveTestContext({ procRoot: root, pid: 30, env: { HIMMEL_JIRA_LIVE_TEST: 'ACME-1,ACME-2' } }).ownKeys).toEqual(['ACME-1']);
    const nested = fakeProc([init, claude(10, 1, ['HIMMEL_JIRA_LIVE_TEST=ACME-1']), claude(15, 10, []), bash(20, 15), self(30, 20)]);
    expect(liveTestContext({ procRoot: nested, pid: 30, env: {} })).toMatchObject({ set: true, ownKeys: ['ACME-1'] });
  });

  it('I4 a native versioned claude is recognised', () => {
    const root = fakeProc([init,
      { pid: 10, ppid: 1, exe: '/x/claude/versions/2.1.5', argv: ['2.1.5'], environ: ['HIMMEL_JIRA_LIVE_TEST=none'] },
      self(30, 10)]);
    expect(isClaudeProc(root, 10)).toBe(true);
    expect(liveTestContext({ procRoot: root, pid: 30, env: {} }).set).toBe(true);
  });

  it('I4 an npm claude is recognised', () => {
    const root = fakeProc([init,
      { pid: 10, ppid: 1, exe: '/usr/bin/node', argv: ['node', '/x/@anthropic-ai/claude-code/cli.js'], environ: ['HIMMEL_JIRA_LIVE_TEST=none'] },
      self(30, 10)]);
    expect(isClaudeProc(root, 10)).toBe(true);
    expect(liveTestContext({ procRoot: root, pid: 30, env: {} }).set).toBe(true);
  });

  it('a bash ancestor whose environ carries the marker is not a claude', () => {
    const root = fakeProc([init, bash(20, 1, ['HIMMEL_JIRA_LIVE_TEST=ACME-1']), self(30, 20)]);
    expect(isClaudeProc(root, 20)).toBe(false);
    expect(liveTestContext({ procRoot: root, pid: 30, env: {} }).set).toBe(false);
  });

  it('I4 an unreadable claude ancestor environ is marked with no own keys', () => {
    const root = fakeProc([init, claude(10, 1, null), self(30, 10)]);
    expect(liveTestContext({ procRoot: root, pid: 30, env: { HIMMEL_JIRA_LIVE_TEST: 'ACME-1', HIMMEL_CONFIG_DIR: '/c' } }))
      .toEqual({ set: true, ownKeys: [], configDir: null });
  });

  it('a vanished ancestor ends the walk', () => {
    const root = fakeProc([init, claude(10, 1, ['HIMMEL_JIRA_LIVE_TEST=ACME-1']), self(30, 20)]);
    expect(liveTestContext({ procRoot: root, pid: 30, env: {} })).toEqual({ set: false, ownKeys: [], configDir: null });
  });

  it('an ancestor whose status cannot be read is marked', () => {
    const root = fakeProc([init, self(30, 20)]);
    mkdirSync(join(root, '20', 'status'), { recursive: true });
    expect(liveTestContext({ procRoot: root, pid: 30, env: {} })).toEqual({ set: true, ownKeys: [], configDir: null });
  });

  it('a malformed status is marked', () => {
    const root = fakeProc([init, { ...bash(20, 1), status: 'Name:\tbash\n' }, self(30, 20)]);
    expect(liveTestContext({ procRoot: root, pid: 30, env: {} })).toEqual({ set: true, ownKeys: [], configDir: null });
  });

  it('I4 a real exec -a claude child is walked on the real /proc', async () => {
    const env = { ...process.env, HIMMEL_JIRA_LIVE_TEST: 'ACME-1' };
    delete env.VITEST;
    const child = spawn('bash', ['-c', 'exec -a claude bash -c \'sleep 30 & echo $!; wait\''], { env, stdio: ['ignore', 'pipe', 'ignore'] });
    try {
      const grandchild = await new Promise<number>((res, rej) => {
        child.stdout.once('data', (d: Buffer) => res(Number(String(d).trim())));
        child.once('error', rej);
      });
      expect(liveTestContext({ pid: grandchild, env: {} })).toMatchObject({ set: true, ownKeys: ['ACME-1'] });
      process.kill(grandchild);
    } finally {
      child.kill();
    }
  });

  it('I6 config dir comes from the outermost marked ancestor', () => {
    const root = fakeProc([init,
      claude(10, 1, ['HIMMEL_JIRA_LIVE_TEST=none', 'HIMMEL_CONFIG_DIR=/a']),
      claude(15, 10, ['HIMMEL_JIRA_LIVE_TEST=none', 'HIMMEL_CONFIG_DIR=/b']),
      self(30, 15)]);
    expect(liveTestContext({ procRoot: root, pid: 30, env: { HIMMEL_JIRA_LIVE_TEST: 'none', HIMMEL_CONFIG_DIR: '/fake' } }).configDir).toBe('/a');
    const home = fakeProc([init, claude(10, 1, ['HIMMEL_JIRA_LIVE_TEST=none', 'HOME=/h']), self(30, 10)]);
    expect(liveTestContext({ procRoot: home, pid: 30, env: {} }).configDir).toBe('/h/.himmel');
    expect(liveTestContext({ procRoot: fakeProc([init, self(30, 1)]), pid: 30, env: { HIMMEL_JIRA_LIVE_TEST: 'none', HOME: '/o' } }).configDir)
      .toBe('/o/.himmel');
  });

  it('I6 testProjectConfigDir unmarked is HIMMEL_CONFIG_DIR or HOME/.himmel', () => {
    expect(testProjectConfigDir({ VITEST: 'true', HIMMEL_CONFIG_DIR: '/c', HOME: '/h' })).toBe('/c');
    expect(testProjectConfigDir({ VITEST: 'true', HOME: '/h' })).toBe('/h/.himmel');
    expect(testProjectConfigDir({ VITEST: 'true', HIMMEL_JIRA_LIVE_TEST: 'none', HIMMEL_CONFIG_DIR: '/m' })).toBe('/m');
  });

  it('empty value is unset', () => {
    const root = fakeProc([init, self(30, 1)]);
    expect(liveTestContext({ procRoot: root, pid: 30, env: { HIMMEL_JIRA_LIVE_TEST: '' } }).set).toBe(false);
  });

  it('malformed value is set with no own keys', () => {
    const root = fakeProc([init, self(30, 1)]);
    expect(liveTestContext({ procRoot: root, pid: 30, env: { HIMMEL_JIRA_LIVE_TEST: 'acme-1' } })).toMatchObject({ set: true, ownKeys: [] });
  });

  it('under the vitest harness the ancestor walk is skipped', () => {
    const root = fakeProc([init, claude(10, 1, ['HIMMEL_JIRA_LIVE_TEST=ACME-1']), self(30, 10)]);
    expect(liveTestContext({ procRoot: root, pid: 30, env: { VITEST: 'true' } }).set).toBe(false);
  });
});

describe('writeTargets: the route table as anchored patterns', () => {
  const API = '/rest/api/3';
  const AGILE = '/rest/agile/1.0';
  it.each([
    ['GET is a read', API, 'GET', '/issue/ACME-1?fields=project', undefined],
    ['approximate-count is a read', API, 'POST', '/search/approximate-count', { jql: 'project = X' }],
  ])('%s', (_name, apiBase, method, path, body) => {
    expect(writeTargets(apiBase, method, path, body)).toEqual({ kind: 'read' });
  });

  it.each([
    ['create by key', API, 'POST', '/issue', { fields: { project: { key: 'HTEST' } } },
      { kind: 'targets', project: { key: 'HTEST' }, issues: [] }],
    ['create by id', API, 'POST', '/issue', { fields: { project: { id: '10132' } } },
      { kind: 'targets', project: { id: '10132' }, issues: [] }],
    ['create with a parent and body links', API, 'POST', '/issue',
      { fields: { project: { key: 'HTEST' }, parent: { key: 'ACME-2' }, issuelinks: [{ outwardIssue: { key: 'GAMMA-3' } }] } },
      { kind: 'targets', project: { key: 'HTEST' }, issues: ['ACME-2', 'GAMMA-3'] }],
    ['edit', API, 'PUT', '/issue/HTEST-6', { update: { issuelinks: [{ add: { outwardIssue: { key: 'ACME-1' } } }] } },
      { kind: 'targets', issues: ['HTEST-6', 'ACME-1'] }],
    ['edit by numeric id', API, 'PUT', '/issue/10001', { fields: { summary: 's' } }, { kind: 'targets', issues: ['10001'] }],
    ['edit setting the parent through update', API, 'PUT', '/issue/HTEST-6', { update: { parent: [{ set: { key: 'ACME-2' } }] } },
      { kind: 'targets', issues: ['HTEST-6', 'ACME-2'] }],
    ['comment', API, 'POST', '/issue/HTEST-1/comment', { body: {} }, { kind: 'targets', issues: ['HTEST-1'] }],
    ['comment edit', API, 'PUT', '/issue/HTEST-1/comment/10200', { body: {} }, { kind: 'targets', issues: ['HTEST-1'] }],
    ['transition', API, 'POST', '/issue/HTEST-1/transitions', { transition: { id: '31' } }, { kind: 'targets', issues: ['HTEST-1'] }],
    ['assignee', API, 'PUT', '/issue/HTEST-1/assignee', { accountId: 'a' }, { kind: 'targets', issues: ['HTEST-1'] }],
    ['watch (a JSON string body)', API, 'POST', '/issue/HTEST-1/watchers', 'abc:123', { kind: 'targets', issues: ['HTEST-1'] }],
    ['worklog', API, 'POST', '/issue/HTEST-1/worklog', { timeSpent: '1h' }, { kind: 'targets', issues: ['HTEST-1'] }],
    ['attachments', API, 'POST', '/issue/HTEST-1/attachments', undefined, { kind: 'targets', issues: ['HTEST-1'] }],
    ['unwatch, the one query-string shape', API, 'DELETE', '/issue/HTEST-1/watchers?accountId=557058%3Aabc-12', undefined,
      { kind: 'targets', issues: ['HTEST-1'] }],
    ['issueLink create', API, 'POST', '/issueLink', { type: { name: 'Blocks' }, inwardIssue: { key: 'HTEST-1' }, outwardIssue: { key: 'ACME-2' } },
      { kind: 'targets', issues: ['HTEST-1', 'ACME-2'] }],
    ['issueLink delete', API, 'DELETE', '/issueLink/10010', undefined, { kind: 'targets', issues: [], links: ['10010'] }],
    ['version create by key', API, 'POST', '/version', { project: 'HTEST', name: 'v1' }, { kind: 'targets', project: { key: 'HTEST' }, issues: [] }],
    ['version create by id', API, 'POST', '/version', { projectId: 10132, name: 'v1' }, { kind: 'targets', project: { id: '10132' }, issues: [] }],
    ['version edit', API, 'PUT', '/version/100', { archived: true }, { kind: 'targets', issues: [], versions: ['100'] }],
    ['version move', API, 'POST', '/version/100/move', { position: 'First' }, { kind: 'targets', issues: [], versions: ['100'] }],
    ['rank', AGILE, 'PUT', '/issue/rank', { issues: ['HTEST-1', 'HTEST-2'], rankBeforeIssue: 'HTEST-3' },
      { kind: 'targets', issues: ['HTEST-1', 'HTEST-2', 'HTEST-3'] }],
    ['backlog', AGILE, 'POST', '/backlog/issue', { issues: ['HTEST-1'] }, { kind: 'targets', issues: ['HTEST-1'] }],
    ['sprint issue move', AGILE, 'POST', '/sprint/7/issue', { issues: ['HTEST-1', 'ACME-4'] }, { kind: 'targets', issues: ['HTEST-1', 'ACME-4'] }],
  ])('maps %s', (_name, apiBase, method, path, body, want) => {
    expect(writeTargets(apiBase, method, path, body)).toEqual(want);
  });

  it.each([
    ['project create', API, 'POST', '/project', { key: 'X' }],
    ['sprint create', AGILE, 'POST', '/sprint', { name: 's' }],
    ['sprint update', AGILE, 'POST', '/sprint/7', { state: 'active' }],
    ['a Confluence page', '/wiki/api/v2', 'POST', '/pages', {}],
    ['field admin', API, 'POST', '/field', {}],
    ['a dot-dot segment', API, 'POST', '/issue/HTEST-1/../ACME-1/comment', {}],
    ['a percent-escape', API, 'POST', '/issue/HTEST-1/%2e%2e/comment', {}],
    ['a doubled slash', API, 'POST', '/issue//HTEST-1/comment', {}],
    ['a trailing slash', API, 'POST', '/issue/HTEST-1/comment/', {}],
    ['a query string on a write', API, 'POST', '/issue/HTEST-1/comment?x=1', {}],
    ['a lower-case key', API, 'POST', '/issue/htest-1/comment', {}],
    ['a remote link (not an enumerated sub-path)', API, 'POST', '/issue/HTEST-1/remotelink', {}],
    ['unwatch with a second parameter', API, 'DELETE', '/issue/HTEST-1/watchers?accountId=abc&x=1', undefined],
    ['unwatch with a disallowed character', API, 'DELETE', '/issue/HTEST-1/watchers?accountId=a/b', undefined],
    ['a watcher query on a POST', API, 'POST', '/issue/HTEST-1/watchers?accountId=abc', 'abc'],
    ['a malformed body key', API, 'POST', '/issueLink', { inwardIssue: { key: 'htest-1' }, outwardIssue: { key: 'HTEST-2' } }],
    ['a create with no project', API, 'POST', '/issue', { fields: { summary: 's' } }],
    ['an update.parent operation other than set', API, 'PUT', '/issue/HTEST-6', { update: { parent: [{ add: { key: 'ACME-2' } }] } }],
    ['an update.issuelinks operation other than add', API, 'PUT', '/issue/HTEST-6', { update: { issuelinks: [{ set: [{ outwardIssue: { key: 'ACME-1' } }] }] } }],
    ['an update.parent that is not a list', API, 'PUT', '/issue/HTEST-6', { update: { parent: { set: { key: 'ACME-2' } } } }],
    ['a rank with no issues', AGILE, 'PUT', '/issue/rank', {}],
  ])('refuses %s as unknown', (_name, apiBase, method, path, body) => {
    expect(writeTargets(apiBase, method, path, body)).toEqual({ kind: 'unknown' });
  });
});

describe('splitUploadUrl', () => {
  const base = 'https://station.atlassian.net';
  it('splits an issue attachment URL', () => {
    expect(splitUploadUrl(`${base}/rest/api/3/issue/HTEST-1/attachments`, base)).toEqual({ apiBase: '/rest/api/3', path: '/issue/HTEST-1/attachments' });
  });
  it('keeps a Confluence attachment URL under /wiki (the table maps none)', () => {
    expect(splitUploadUrl(`${base}/wiki/rest/api/content/1/child/attachment`, base)).toEqual({ apiBase: '/wiki', path: '/rest/api/content/1/child/attachment' });
  });
  it('a URL not under the base is null', () => {
    expect(splitUploadUrl('https://other.atlassian.net/rest/api/3/issue/HTEST-1/attachments', base)).toBeNull();
    expect(splitUploadUrl(`${base}.evil.example/rest/api/3/issue/HTEST-1/attachments`, base)).toBeNull();
  });
});

describe('R31: a test on the station never writes the real Jira through either exit', () => {
  afterEach(() => {
    vi.unstubAllEnvs();
    vi.unstubAllGlobals();
  });

  it('a station-host comment from a test context is refused before fetch, the door asked once per process', async () => {
    const { request, uploadMultipart } = await import('./client.js');
    vi.stubEnv('JIRA_BASE_URL', 'https://station.atlassian.net');
    const fetchMock = vi.fn(async () => ({ ok: true, status: 200, text: async () => '{}' }));
    vi.stubGlobal('fetch', fetchMock);
    await expect(request('POST', '/issue/ACME-1/comment', { body: {} })).rejects.toThrow(/refused, nothing was posted/);
    await expect(request('PUT', '/issue/ACME-1', { fields: {} })).rejects.toThrow(/refused, nothing was posted/);
    const file = join(temp('ltg-upload-'), 'a.png');
    writeFileSync(file, 'x');
    await expect(uploadMultipart('https://station.atlassian.net/rest/api/3/issue/ACME-1/attachments', file)).rejects.toThrow(/refused, nothing was posted/);
    expect(fetchMock).not.toHaveBeenCalled();
    expect(door.calls).toBe(1);
    await request('GET', '/issue/ACME-1');
    await request('POST', '/search/approximate-count', { jql: 'project = HIMMEL' });
    expect(fetchMock).toHaveBeenCalledTimes(2);
    vi.stubEnv('JIRA_BASE_URL', 'http://127.0.0.1:9');
    vi.stubEnv('JIRA_ALLOW_HOST', '127.0.0.1:9');
    await request('POST', '/issue/ACME-1/comment', { body: {} });
    expect(fetchMock).toHaveBeenCalledTimes(3);
    expect(door.calls).toBe(1);
  });
});

describe('Jira URL predicates', () => {
  it('I15 jiraIsUnreachable: localhost, 127.0.0.1, ::1, jira.invalid true; example.atlassian.net false', () => {
    for (const u of ['http://localhost:8080', 'http://127.0.0.1:9', 'http://[::1]:9', 'http://jira.invalid']) {
      expect([u, jiraIsUnreachable(u)]).toEqual([u, true]);
    }
    expect(jiraIsUnreachable('https://example.atlassian.net')).toBe(false);
    expect(jiraIsUnreachable('not a url')).toBe(false);
  });

  it('jiraIsLoopback: jira.invalid false', () => {
    expect(jiraIsLoopback('http://jira.invalid')).toBe(false);
    expect(jiraIsLoopback('http://127.0.0.1:9')).toBe(true);
    expect(jiraIsLoopback('http://[::1]:9')).toBe(true);
    expect(jiraIsLoopback('https://example.atlassian.net')).toBe(false);
  });
});
