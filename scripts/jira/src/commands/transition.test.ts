import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest';
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { Command } from 'commander';

vi.mock('../client.js', async () => {
  const actual = await vi.importActual<typeof import('../client.js')>('../client.js');
  return { request: vi.fn(), projectKey: () => 'ACME', baseUrl: actual.baseUrl };
});
vi.mock('../breadcrumb.js', () => ({ writeJiraBreadcrumb: vi.fn() }));
const ghPrs: Array<{ number: number; url: string; title: string }> = [];
const ghViews = vi.hoisted(() => new Map<string, { state: string; baseRefName: string; url: string }>());
const onMain = vi.hoisted(() => new Set<string>());
vi.mock('node:child_process', async (orig) => {
  const actual = await orig<typeof import('node:child_process')>();
  const execFileSync = ((cmd: string, args: readonly string[] = [], opts?: object) => {
    if (cmd === 'gh' && args[1] === 'view') {
      const view = ghViews.get(String(args[2]));
      if (!view) throw new Error('no such pull request');
      return JSON.stringify(view);
    }
    if (cmd === 'gh') return JSON.stringify(ghPrs);
    if (cmd === 'git' && (args.includes('merge-base') || args.includes('cat-file'))) {
      const hit = args.map((a) => a.replace('origin/main:', '')).find((a) => onMain.has(a));
      if (!hit) throw new Error('not on main');
      return args.includes('-t') ? (hit.includes('.') ? 'blob\n' : 'tree\n') : '';
    }
    return actual.execFileSync(cmd, args, opts ?? {});
  }) as typeof actual.execFileSync;
  return { ...actual, execFileSync };
});

const paths = vi.hoisted(() => ({ throwRoot: false }));
vi.mock('../release/paths.js', async (orig) => {
  const actual = await orig<typeof import('../release/paths.js')>();
  return {
    ...actual,
    releaseRoot: (...args: Parameters<typeof actual.releaseRoot>) => {
      if (paths.throwRoot) throw new Error('release: set USER_SLUG');
      return actual.releaseRoot(...args);
    },
  };
});

import { findTransition, registerTransition, transitionIssue } from './transition.js';
import { request } from '../client.js';
import type { JiraTransition } from '../types.js';
import { declsFor, leaveGate, type Leave } from '../release/leave.js';
import { mechanismOf, requestedSet } from '../release/version-writes.js';
import { appendChain, mintKey } from '../release/ledger.js';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

let emptyLedgerRoot: string;
beforeEach(() => {
  emptyLedgerRoot = mkdtempSync(join(tmpdir(), 'transition-isolation-'));
  vi.stubEnv('HIMMEL_RELEASE_STATE_DIR', join(emptyLedgerRoot, 'release'));
  vi.stubEnv('HIMMEL_RELEASE_KEY_DIR', join(emptyLedgerRoot, 'keys'));
  vi.stubEnv('TICK_TRACKER_MIRROR_DIR', join(emptyLedgerRoot, 'mirror'));
});
afterEach(() => {
  vi.unstubAllEnvs();
  rmSync(emptyLedgerRoot, { recursive: true, force: true });
});

const transitions: JiraTransition[] = [
  { id: '11', name: 'To Do' },
  { id: '21', name: 'In Progress' },
  { id: '31', name: 'Done' },
];

describe('findTransition', () => {
  it('finds by exact name', () => {
    expect(findTransition(transitions, 'In Progress')).toEqual({
      id: '21',
      name: 'In Progress',
    });
  });

  it('finds case-insensitively', () => {
    expect(findTransition(transitions, 'in progress')).toEqual({
      id: '21',
      name: 'In Progress',
    });
  });

  it('returns undefined when not found', () => {
    expect(findTransition(transitions, 'Nonexistent')).toBeUndefined();
  });
});

const LIVE: JiraTransition[] = [
  { id: '11', name: 'To Do' },
  { id: '4', name: 'Backlog' },
  { id: '21', name: 'In Progress' },
  { id: '2', name: 'In Review' },
  { id: '3', name: 'IN CI' },
  { id: '31', name: 'Done' },
  { id: '5', name: 'Closed' },
  { id: '6', name: 'In Public' },
  { id: '7', name: 'wont do' },
  { id: '8', name: 'wont fix' },
];
const FINISH = { id: '31', name: 'Finish', to: { name: 'Done' } };
const VERSIONS = [
  { id: '1', name: 'v1.1.2', released: true, releaseDate: '2026-10-11' },
  { id: '2', name: 'v1.1.3', released: false },
];

const mockRequest = request as unknown as ReturnType<typeof vi.fn>;

function wire(fixVersions: Array<{ name: string }>, versions: unknown[] = VERSIONS) {
  let current = fixVersions;
  let status = 'To Do';
  mockRequest.mockImplementation(async (method: string, path: string, body?: unknown) => {
    if (method === 'PUT') {
      const ops = (body as { update: { fixVersions: Array<{ add?: { name: string } }> } }).update.fixVersions;
      current = ops.flatMap((o) => (o.add ? [o.add] : []));
    }
    if (method === 'POST' && path.endsWith('/transitions')) {
      status = LIVE.find((t) => t.id === (body as { transition: { id: string } }).transition.id)!.name;
    }
    if (method === 'GET' && path.endsWith('/transitions')) return { transitions: LIVE };
    if (method === 'GET' && path.endsWith('/versions')) return versions;
    if (method === 'GET' && path.includes('/issue/')) return { fields: { fixVersions: current, status: { name: status } } };
    return {};
  });
}

async function run(...args: string[]) {
  const p = new Command();
  p.exitOverride();
  registerTransition(p);
  await p.parseAsync(['node', 'jira', 'transition', ...args]);
}

const puts = () => mockRequest.mock.calls.filter((c) => c[0] === 'PUT');

describe('Done evidence for a ticket that runs', () => {
  const doc = (text: string) => ({ type: 'doc', version: 1, content: [{ type: 'paragraph', content: [{ type: 'text', text }] }] });
  it('refuses before writing, then posts once when a comment supplies the real run', async () => {
    let evidence = false;
    const writes: string[] = [];
    const req = vi.fn(async (method: string, path: string) => {
      if (method !== 'GET') writes.push(method);
      if (path.endsWith('/transitions')) return { transitions: [FINISH] };
      if (path.endsWith('fields=description')) return { fields: { description: doc('Runs: audit') } };
      if (path.includes('/comment')) return { comments: [{ body: doc('Called by: cron') }, ...(evidence ? [{ body: doc('Real run: 3 rows') }] : [])] };
      return { fields: { status: { name: 'Done', statusCategory: { key: 'done' } }, labels: [] } };
    }) as typeof request;
    const close = () => transitionIssue('ACME-1', 'Done', { version: false }, req);
    await expect(close()).rejects.toThrow('"Real run:"');
    expect(writes).toEqual([]);
    evidence = true;
    await expect(close()).resolves.toMatchObject({ name: 'Finish' });
    expect(writes).toEqual(['POST']);
  });
});

describe('confirmed Done recovery', () => {
  it('reads Done after a lost POST response, then retries without another mutation', async () => {
    let done = false;
    let posts = 0;
    const req = vi.fn(async (method: string, path: string) => {
      if (path.endsWith('/transitions') && method === 'GET') return { transitions: LIVE };
      if (method === 'POST') { done = true; posts++; throw new Error('fetch failed'); }
      return { fields: { status: { name: done ? 'Done' : 'To Do', statusCategory: { key: done ? 'done' : 'new' } }, labels: [] } };
    }) as typeof request;
    expect((await transitionIssue('ACME-1', 'Done', { version: false, recover: true }, req)).name).toBe('Done');
    expect((await transitionIssue('ACME-1', 'Done', { version: false, recover: true }, req)).name).toBe('Done');
    expect(posts).toBe(1);
  });

  const failing = (error: string, status = 'To Do') => vi.fn(async (method: string, path: string) => {
    if (path.endsWith('/transitions') && method === 'GET') return { transitions: LIVE };
    if (method === 'POST') throw new Error(error);
    return { fields: { status: { name: status }, labels: [] } };
  }) as typeof request;

  it('recovery: a transport failure that changed nothing keeps the original error in the diagnostic', async () => {
    await expect(transitionIssue('ACME-1', 'Done', { version: false, recover: true }, failing('Jira request timed out after 30000 ms: POST /issue/ACME-1/transitions')))
      .rejects.toThrow(/not changed.*timed out after 30000 ms/s);
  });

  it('a definite server answer is the original error, with or without recovery, and nothing is read after it', async () => {
    for (const recover of [true, false]) {
      const original = new Error('HTTP 400: validator says no');
      const calls: string[] = [];
      const req = vi.fn(async (method: string, path: string) => {
        calls.push(`${method} ${path}`);
        if (path.endsWith('/transitions') && method === 'GET') return { transitions: LIVE };
        if (method === 'POST') throw original;
        return { fields: { status: { name: 'To Do' }, labels: [] } };
      }) as typeof request;
      await expect(transitionIssue('ACME-1', 'Done', { version: false, recover }, req)).rejects.toBe(original);
      expect(calls.slice(calls.findIndex((c) => c.startsWith('POST')) + 1)).toEqual([]);
    }
  });

  it('an ordinary caller gets the transport error and no recovery', async () => {
    await expect(transitionIssue('ACME-1', 'Done', { version: false }, failing('fetch failed', 'Done'))).rejects.toThrow('fetch failed');
  });

  it('an ordinary already-Done ticket is still TransitionNotFound; only recovery treats it as met', async () => {
    const req = vi.fn(async (method: string, path: string) => {
      if (path.endsWith('/transitions') && method === 'GET') return { transitions: [] };
      return { fields: { status: { name: 'Done', statusCategory: { key: 'done' } }, labels: [] } };
    }) as typeof request;
    await expect(transitionIssue('ACME-1', 'Done', { version: false }, req)).rejects.toThrow(/not found/);
    expect((await transitionIssue('ACME-1', 'Done', { version: false, recover: true }, req)).name).toBe('Done');
  });

  it('recovery with the ticket already at the requested status writes nothing (KEEP on To Do)', async () => {
    const calls: string[] = [];
    const req = vi.fn(async (method: string, path: string) => {
      calls.push(`${method} ${path}`);
      if (path.endsWith('/transitions') && method === 'GET') return { transitions: LIVE };
      return { fields: { status: { name: 'To Do', statusCategory: { key: 'new' } }, labels: [] } };
    }) as typeof request;
    expect((await transitionIssue('ACME-1', 'To Do', { version: false, recover: true }, req)).name).toBe('To Do');
    expect(calls.some((c) => c.startsWith('POST'))).toBe(false);
  });
});

describe('transition to Done stamps the current fixVersion', () => {
  beforeEach(() => {
    vi.clearAllMocks();
    vi.spyOn(console, 'log').mockImplementation(() => {});
    vi.spyOn(console, 'error').mockImplementation(() => {});
  });

  it('sets the earliest unreleased version on a versionless ticket', async () => {
    wire([]);
    await run('ACME-1', 'Done');
    expect(puts()).toHaveLength(1);
    expect(puts()[0][1]).toBe('/issue/ACME-1');
    expect(JSON.stringify(puts()[0][2])).toContain('v1.1.3');
  });

  it('prints a browse: line with the site URL after the status line', async () => {
    vi.stubEnv('JIRA_BASE_URL', 'https://station.atlassian.net');
    wire([{ name: 'v1.1.2' }]);
    await run('ACME-1', 'Done');
    expect(console.log).toHaveBeenCalledWith('browse: https://station.atlassian.net/browse/ACME-1');
    vi.unstubAllEnvs();
  });

  it('stamps the current version when Finish leads to Done', async () => {
    wire([]);
    mockRequest.mockResolvedValueOnce({ transitions: [FINISH] });
    await run('ACME-1', 'Done');
    expect(puts()).toHaveLength(1);
    expect(puts()[0][3]).toBe('transition-stamp');
    expect(puts()[0][2]).toEqual({ update: { fixVersions: [{ add: { name: 'v1.1.3' } }] } });
  });

  it('stamp names transition-stamp', async () => {
    wire([]);
    await run('ACME-1', 'Done');
    expect(puts()).toHaveLength(1);
    expect(puts()[0][3]).toBe('transition-stamp');
  });

  it('--no-version leaves it empty', async () => {
    wire([]);
    await run('ACME-1', 'Done', '--no-version');
    expect(puts()).toHaveLength(0);
  });

  it('keeps a version the ticket already has', async () => {
    wire([{ name: 'v1.1.2' }]);
    await run('ACME-1', 'Done');
    expect(puts()).toHaveLength(0);
  });

  it('does not stamp a Closed or wont-do close', async () => {
    wire([]);
    await run('ACME-1', 'Closed');
    await run('ACME-1', 'wont do');
    expect(puts()).toHaveLength(0);
  });

  it('stamps before transitioning, so a failed stamp leaves the issue open', async () => {
    wire([]);
    const base = mockRequest.getMockImplementation()!;
    mockRequest.mockImplementation(async (method: string, path: string, body?: unknown) => {
      if (method === 'PUT') throw new Error('edit rejected');
      return base(method, path, body);
    });
    await expect(run('ACME-1', 'Done')).rejects.toThrow('edit rejected');
    expect(mockRequest.mock.calls.some((c) => c[0] === 'POST')).toBe(false);
  });

  it('does not stamp a non-Done transition', async () => {
    wire([]);
    await run('ACME-1', 'In Progress');
    expect(puts()).toHaveLength(0);
  });

  it('a transition with no to status is still read back, and one that did not move fails', async () => {
    wire([]);
    const base = mockRequest.getMockImplementation()!;
    mockRequest.mockImplementation(async (method: string, path: string, body?: unknown) =>
      method === 'POST' && path.endsWith('/transitions') ? {} : base(method, path, body));
    await expect(run('ACME-1', 'In Progress')).rejects.toThrow(/status was not changed.*'In Progress'.*'To Do'/s);
  });
});

describe('transition to Done respects the intake gate of a frozen version', () => {
  const FROZEN = [
    { id: '1', name: 'v1.1.2', released: true },
    { id: '2', name: 'v1.1.3', released: false, description: 'frozen: 2026-10-20\nfrozen-keys: ACME-2, ACME-3' },
  ];
  let dir: string;
  const saved = process.env['HIMMEL_ADMISSIONS_LEDGER'];

  beforeEach(() => {
    vi.clearAllMocks();
    vi.spyOn(console, 'log').mockImplementation(() => {});
    vi.spyOn(console, 'error').mockImplementation(() => {});
    dir = mkdtempSync(join(tmpdir(), 'transition-gate-'));
    process.env['HIMMEL_ADMISSIONS_LEDGER'] = join(dir, 'admissions-ledger.jsonl');
  });

  afterEach(() => {
    process.exitCode = undefined;
    if (saved === undefined) delete process.env['HIMMEL_ADMISSIONS_LEDGER'];
    else process.env['HIMMEL_ADMISSIONS_LEDGER'] = saved;
    rmSync(dir, { recursive: true, force: true });
  });

  const ledger = (...rows: object[]) =>
    writeFileSync(process.env['HIMMEL_ADMISSIONS_LEDGER']!, rows.map((r) => JSON.stringify(r) + '\n').join(''));

  it('a ticket with no ledger row and no merged PR is no longer stamped into the frozen version', async () => {
    wire([], FROZEN);
    await run('ACME-1', 'Done');
    expect(puts()).toHaveLength(0);
    expect(process.exitCode).toBe(3);
  });

  it('a deferred ticket closes unstamped, fails loudly on stderr and exits 3', async () => {
    const key = 'ACME-1';
    ledger({ ts: 't', version: 'v1.1.3', key, kind: 'deferral', actor: 'a' });
    wire([], FROZEN);
    await run(key, 'Done');
    expect(puts()).toHaveLength(0);
    expect(mockRequest.mock.calls.some((c) => c[0] === 'POST')).toBe(true);
    expect(vi.mocked(console.error).mock.calls.flat().join('\n')).toMatch(new RegExp(`^FAIL ${key} closed with no fixVersion: .*deferral`, 'm'));
    expect(process.exitCode).toBe(3);
  });

  it('stamps a frozen version on a ticket with an admission row', async () => {
    ledger({ ts: 't', version: 'v1.1.3', key: 'ACME-1', kind: 'rm-admit', actor: 'a' });
    wire([], FROZEN);
    await run('ACME-1', 'Done');
    expect(puts()).toHaveLength(1);
  });

  it('stamps a frozen version on a ticket in its frozen set', async () => {
    wire([], FROZEN);
    await run('ACME-2', 'Done');
    expect(puts()).toHaveLength(1);
  });

  it('a removal row after an admission withdraws the ruling, and a later admission restores it', async () => {
    ledger(
      { ts: 't1', version: 'v1.1.3', key: 'ACME-1', kind: 'rm-admit', actor: 'a' },
      { ts: 't2', version: 'v1.1.3', key: 'ACME-1', kind: 'rm-remove', actor: 'a' },
    );
    wire([], FROZEN);
    await run('ACME-1', 'Done');
    expect(puts()).toHaveLength(0);
    ledger(
      { ts: 't1', version: 'v1.1.3', key: 'ACME-1', kind: 'rm-admit', actor: 'a' },
      { ts: 't2', version: 'v1.1.3', key: 'ACME-1', kind: 'rm-remove', actor: 'a' },
      { ts: 't3', version: 'v1.1.3', key: 'ACME-1', kind: 'rm-admit', actor: 'a' },
    );
    wire([], FROZEN);
    await run('ACME-1', 'Done');
    expect(puts()).toHaveLength(1);
  });

  it('a deferral row after an admission withdraws the ruling', async () => {
    ledger(
      { ts: 't1', version: 'v1.1.3', key: 'ACME-1', kind: 'rm-admit', actor: 'a' },
      { ts: 't2', version: 'v1.1.3', key: 'ACME-1', kind: 'deferral', actor: 'a' },
    );
    wire([], FROZEN);
    await run('ACME-1', 'Done');
    expect(puts()).toHaveLength(0);
  });

  it('a deferral row is not a ruling in', async () => {
    ledger({ ts: 't', version: 'v1.1.3', key: 'ACME-1', kind: 'deferral', actor: 'a' });
    wire([], FROZEN);
    await run('ACME-1', 'Done');
    expect(puts()).toHaveLength(0);
  });
});

describe('a versionless Done close into a frozen release goes through the release manager', () => {
  const FROZEN = [
    { id: '1', name: 'v1.1.2', released: true },
    { id: '2', name: 'v1.1.3', released: false, description: 'frozen: 2026-10-20\nfrozen-keys: ACME-2' },
  ];
  let dir: string;
  let errs: string[];
  beforeEach(async () => {
    vi.clearAllMocks();
    errs = [];
    vi.spyOn(console, 'log').mockImplementation(() => {});
    vi.spyOn(console, 'error').mockImplementation((s: unknown) => { errs.push(String(s)); });
    dir = mkdtempSync(join(tmpdir(), 'transition-frozen-'));
    vi.stubEnv('HIMMEL_ADMISSIONS_LEDGER', join(dir, 'admissions-ledger.jsonl'));
    vi.stubEnv('HIMMEL_RELEASE_STATE_DIR', join(dir, 'state'));
    vi.stubEnv('HIMMEL_RELEASE_KEY_DIR', join(dir, 'keys'));
    vi.stubEnv('HIMMEL_RELEASE_MANAGER', '');
    vi.stubEnv('HIMMEL_CONSOLE_LEG', '');
    writeFileSync(join(dir, 'verbatim.txt'), 'R1 = v1.1.3\n');
    const { registerRelease } = await import('./release.js');
    const p = new Command();
    p.exitOverride();
    registerRelease(p);
    await p.parseAsync(['node', 'jira', 'release', 'operator', 'declare', 'R1', '--versions', 'v1.1.3', '--decision', '214', '--verbatim-file', join(dir, 'verbatim.txt')]);
    ghPrs.length = 0;
  });
  afterEach(() => {
    vi.unstubAllEnvs();
    process.exitCode = undefined;
    rmSync(dir, { recursive: true, force: true });
  });
  const intakeRows = () => {
    const found: string[] = [];
    const walk = (d: string) => {
      for (const e of readdirSync(d, { withFileTypes: true })) {
        if (e.isDirectory()) walk(join(d, e.name));
        else found.push(...readFileSync(join(d, e.name), 'utf8').split('\n').filter((l) => l.includes('"INTAKE"') && l.includes('"ACME-1"')));
      }
    };
    walk(join(dir, 'state'));
    return found;
  };

  it('RED: with a merged PR it stamps the version, files the INTAKE with the PR as evidence and prints the request id', async () => {
    ghPrs.push({ number: 4242, url: 'https://github.com/o/r/pull/4242', title: 'fix(jira): [ACME-1] the close' });
    wire([], FROZEN);
    await run('ACME-1', 'Done');
    expect(puts()).toHaveLength(1);
    expect(intakeRows()).toHaveLength(1);
    expect(intakeRows()[0]).toContain('pull/4242');
    expect(errs.join('\n')).toMatch(/INTAKE queued for ACME-1 as REQ Q-R1-\d+/);
  });

  it('RED: a merged PR whose title only shares the key\'s words is not the key\'s PR', async () => {
    ghPrs.push({ number: 77, url: 'https://github.com/o/r/pull/77', title: 'fix: [ACME-12] retry 1 time' });
    ghPrs.push({ number: 78, url: 'https://github.com/o/r/pull/78', title: 'fix: [ACME-10] other' });
    wire([], FROZEN);
    await run('ACME-1', 'Done');
    expect(puts()).toHaveLength(0);
    expect(intakeRows()).toHaveLength(0);
    expect(process.exitCode).toBe(3);
  });

  it('RED: an INTAKE that cannot be filed closes unstamped with the request line and exits 3', async () => {
    ghPrs.push({ number: 4242, url: 'https://github.com/o/r/pull/4242', title: 'fix(jira): [ACME-1] the close' });
    vi.stubEnv('HIMMEL_RELEASE_MANAGER', '1');
    wire([], FROZEN);
    await run('ACME-1', 'Done');
    expect(puts()).toHaveLength(0);
    expect(intakeRows()).toHaveLength(0);
    expect(mockRequest.mock.calls.some((c) => c[0] === 'POST' && String(c[1]).endsWith('/transitions'))).toBe(true);
    expect(errs.join('\n')).toMatch(/could not be filed .*jira release request R1 --verb INTAKE --key ACME-1 --to v1\.1\.3/);
    expect(process.exitCode).toBe(3);
  });

  it('RED: a reopened ticket the mirror still holds as Done outside the release files its INTAKE with its merged PR', async () => {
    const mirror = join(dir, 'home', '.himmel', 'state', 'jira-mirror', 'ACME');
    mkdirSync(mirror, { recursive: true });
    writeFileSync(join(mirror, '.cursor.json'), JSON.stringify({ lastSync: '2026-10-23T00:00:00Z' }));
    writeFileSync(join(mirror, 'ACME-1.md'), '---\nkey: "ACME-1"\nstatus: "Done"\nresolution: "Done"\ntype: "Task"\npriority: "Medium"\nfixVersions: ["v1.1.2"]\n---\n');
    vi.stubEnv('HOME', join(dir, 'home'));
    vi.stubEnv('JIRA_PROJECT_KEY', 'ACME');
    ghPrs.push({ number: 4242, url: 'https://github.com/o/r/pull/4242', title: 'fix(jira): [ACME-1] the close' });
    wire([], FROZEN);
    await run('ACME-1', 'Done');
    expect(intakeRows()).toHaveLength(1);
    expect(puts()).toHaveLength(1);
  });

  it('RED: with no merged PR it writes no version, closes, and prints the release request line', async () => {
    wire([], FROZEN);
    await run('ACME-1', 'Done');
    expect(puts()).toHaveLength(0);
    expect(intakeRows()).toHaveLength(0);
    expect(errs.join('\n')).toMatch(/jira release request R1 --verb INTAKE --key ACME-1 --to v1\.1\.3 --why/);
    expect(process.exitCode).toBe(3);
  });

  it('control: a key in the frozen set is stamped with no request', async () => {
    wire([], FROZEN);
    await run('ACME-2', 'Done');
    expect(puts()).toHaveLength(1);
    expect(intakeRows()).toHaveLength(0);
  });

  it('control: --no-version writes nothing and asks nothing', async () => {
    wire([], FROZEN);
    await run('ACME-1', 'Done', '--no-version');
    expect(puts()).toHaveLength(0);
    expect(intakeRows()).toHaveLength(0);
  });

  it('12509: the transition stamp files no placement request (a delivered key arrives by fold)', async () => {
    wire([], FROZEN);
    await run('ACME-2', 'Done');
    expect(puts()).toHaveLength(1);
    expect(readdirSync(join(dir, 'state', 'R1')).includes('requests.jsonl')).toBe(false);
    expect(errs.join('\n')).not.toMatch(/ARRIVAL-/);
  });
});

describe('a Done close folds a ticket held in a later unreleased version into the current one', () => {
  const OPEN = [
    { id: '1', name: 'v1.1.2', released: true, releaseDate: '2026-10-11' },
    { id: '2', name: 'v1.0.0', released: false, archived: true },
    { id: '3', name: 'v1.1.4', released: false, releaseDate: '2026-12-01' },
    { id: '4', name: 'v1.1.3', released: false, releaseDate: '2026-11-20' },
  ];
  const FROZEN = OPEN.map((v) => (v.name === 'v1.1.3' ? { ...v, description: 'frozen: 2026-11-01\nfrozen-keys: ACME-2' } : v));
  let dir: string;
  let held: string[];
  let out: string[];
  let errs: string[];

  beforeEach(async () => {
    vi.clearAllMocks();
    out = [];
    errs = [];
    vi.spyOn(console, 'log').mockImplementation((s: unknown) => { out.push(String(s)); });
    vi.spyOn(console, 'error').mockImplementation((s: unknown) => { errs.push(String(s)); });
    dir = mkdtempSync(join(tmpdir(), 'transition-fold-'));
    vi.stubEnv('HIMMEL_ADMISSIONS_LEDGER', join(dir, 'admissions-ledger.jsonl'));
    vi.stubEnv('HIMMEL_RELEASE_STATE_DIR', join(dir, 'state'));
    vi.stubEnv('HIMMEL_RELEASE_KEY_DIR', join(dir, 'keys'));
    vi.stubEnv('HIMMEL_RELEASE_MANAGER', '');
    vi.stubEnv('HIMMEL_CONSOLE_LEG', '');
    writeFileSync(join(dir, 'verbatim.txt'), 'R1 = v1.1.3\n');
    const { registerRelease } = await import('./release.js');
    const p = new Command();
    p.exitOverride();
    registerRelease(p);
    await p.parseAsync(['node', 'jira', 'release', 'operator', 'declare', 'R1', '--versions', 'v1.1.3', '--decision', '214', '--verbatim-file', join(dir, 'verbatim.txt')]);
    ghPrs.length = 0;
  });
  afterEach(() => {
    vi.unstubAllEnvs();
    process.exitCode = undefined;
    rmSync(dir, { recursive: true, force: true });
  });

  function wireFold(start: string[], versions: unknown[] = OPEN) {
    held = start;
    let status = 'To Do';
    mockRequest.mockImplementation(async (method: string, path: string, body?: unknown) => {
      if (method === 'PUT') {
        for (const o of (body as { update: { fixVersions: Array<{ add?: { name: string }; remove?: { name: string } }> } }).update.fixVersions) {
          if (o.add && !held.includes(o.add.name)) held = [...held, o.add.name];
          if (o.remove) held = held.filter((n) => n !== o.remove!.name);
        }
      }
      if (method === 'POST' && path.endsWith('/transitions')) {
        status = LIVE.find((t) => t.id === (body as { transition: { id: string } }).transition.id)!.name;
      }
      if (method === 'GET' && path.endsWith('/transitions')) return { transitions: LIVE };
      if (method === 'GET' && path.endsWith('/versions')) return versions;
      if (method === 'GET' && path.includes('/issue/')) return { fields: { fixVersions: held.map((name) => ({ name })), status: { name: status } } };
      return {};
    });
  }
  const ledger = (...rows: object[]) =>
    writeFileSync(process.env['HIMMEL_ADMISSIONS_LEDGER']!, rows.map((r) => JSON.stringify(r) + '\n').join(''));
  const intakeRows = () => {
    const found: string[] = [];
    const walk = (d: string) => {
      for (const e of readdirSync(d, { withFileTypes: true })) {
        if (e.isDirectory()) walk(join(d, e.name));
        else found.push(...readFileSync(join(d, e.name), 'utf8').split('\n').filter((l) => l.includes('"INTAKE"') && l.includes('"ACME-1"')));
      }
    };
    if (existsSync(join(dir, 'state'))) walk(join(dir, 'state'));
    return found;
  };

  it('RED: a ticket held in a later unreleased version ends holding the current version only, and says so on one line', async () => {
    wireFold(['v1.1.4'], OPEN);
    await run('ACME-1', 'Done');
    expect(held).toEqual(['v1.1.3']);
    expect(puts().map((c) => c[3])).toEqual(['transition-stamp', 'transition-stamp']);
    expect(out.filter((l) => /^ACME-1 fixVersion \+v1\.1\.3 -v1\.1\.4 /.test(l))).toHaveLength(1);
    expect(process.exitCode ?? 0).toBe(0);
  });

  it('RED: the current version is the earliest unreleased by release date, not by list order', async () => {
    wireFold(['v1.1.4'], OPEN);
    await run('ACME-1', 'Done');
    expect(held).not.toContain('v1.1.4');
    expect(held).toContain('v1.1.3');
  });

  it('RED: a held released version and a held archived version are kept', async () => {
    wireFold(['v1.1.2', 'v1.0.0', 'v1.1.4'], OPEN);
    await run('ACME-1', 'Done');
    expect([...held].sort()).toEqual(['v1.0.0', 'v1.1.2', 'v1.1.3']);
  });

  it('control: a ticket already holding the current version is not touched', async () => {
    wireFold(['v1.1.3'], OPEN);
    await run('ACME-1', 'Done');
    expect(puts()).toHaveLength(0);
  });

  it('control: a ticket holding only released or archived versions is not touched', async () => {
    wireFold(['v1.1.2', 'v1.0.0'], OPEN);
    await run('ACME-1', 'Done');
    expect(puts()).toHaveLength(0);
  });

  it('RED: a ticket holding both the current and a later version drops the later one', async () => {
    wireFold(['v1.1.3', 'v1.1.4'], OPEN);
    await run('ACME-1', 'Done');
    expect(held).toEqual(['v1.1.3']);
  });

  it('control: --no-version folds nothing', async () => {
    wireFold(['v1.1.4'], OPEN);
    await run('ACME-1', 'Done', '--no-version');
    expect(puts()).toHaveLength(0);
    expect(held).toEqual(['v1.1.4']);
  });

  it('control: a non-Done close folds nothing', async () => {
    wireFold(['v1.1.4'], OPEN);
    await run('ACME-1', 'In Progress');
    await run('ACME-1', 'Closed');
    await run('ACME-1', 'wont do');
    expect(puts()).toHaveLength(0);
  });

  it('RED: a frozen current version the ticket is deferred out of is not written, and the skip is one printed line', async () => {
    ledger({ ts: 't', version: 'v1.1.3', key: 'ACME-1', kind: 'deferral', actor: 'a' });
    wireFold(['v1.1.4'], FROZEN);
    await run('ACME-1', 'Done');
    expect(puts()).toHaveLength(0);
    expect(held).toEqual(['v1.1.4']);
    expect(mockRequest.mock.calls.some((c) => c[0] === 'POST' && String(c[1]).endsWith('/transitions'))).toBe(true);
    expect(out.filter((l) => /^ACME-1 keeps v1\.1\.4: .*deferral/.test(l))).toHaveLength(1);
    expect(process.exitCode ?? 0).toBe(0);
  });

  it('RED: a rm-remove row is skipped the same way', async () => {
    ledger({ ts: 't', version: 'v1.1.3', key: 'ACME-1', kind: 'rm-remove', actor: 'a' });
    wireFold(['v1.1.4'], FROZEN);
    await run('ACME-1', 'Done');
    expect(puts()).toHaveLength(0);
    expect(out.filter((l) => /^ACME-1 keeps v1\.1\.4: .*rm-remove/.test(l))).toHaveLength(1);
  });

  it('RED: a frozen current version the ticket is not admitted to files the INTAKE with the merged PR, then folds', async () => {
    ghPrs.push({ number: 4242, url: 'https://github.com/o/r/pull/4242', title: 'fix(jira): [ACME-1] the close' });
    wireFold(['v1.1.4'], FROZEN);
    await run('ACME-1', 'Done');
    expect(intakeRows()).toHaveLength(1);
    expect(intakeRows()[0]).toContain('pull/4242');
    expect(held).toEqual(['v1.1.3']);
  });

  it('RED: a frozen current version with no merged PR to file the INTAKE leaves the held version and prints the request line', async () => {
    wireFold(['v1.1.4'], FROZEN);
    await run('ACME-1', 'Done');
    expect(puts()).toHaveLength(0);
    expect(intakeRows()).toHaveLength(0);
    expect(out.filter((l) => /^ACME-1 keeps v1\.1\.4: .*jira release request R1 --verb INTAKE --key ACME-1 --to v1\.1\.3/.test(l))).toHaveLength(1);
  });

  it('control: a key in the frozen set folds with no request', async () => {
    wireFold(['v1.1.4'], FROZEN);
    await run('ACME-2', 'Done');
    expect(held).toEqual(['v1.1.3']);
    expect(intakeRows()).toHaveLength(0);
  });

  it('control: a frozen current version with an admission row folds', async () => {
    ledger({ ts: 't', version: 'v1.1.3', key: 'ACME-1', kind: 'rm-admit', actor: 'a' });
    wireFold(['v1.1.4'], FROZEN);
    await run('ACME-1', 'Done');
    expect(held).toEqual(['v1.1.3']);
  });

  it('an unreadable version list does not stop the close of an already-versioned ticket', async () => {
    wireFold(['v1.1.4'], OPEN);
    const base = mockRequest.getMockImplementation()!;
    mockRequest.mockImplementation(async (method: string, path: string, body?: unknown) => {
      if (method === 'GET' && path.endsWith('/versions')) throw new Error('HTTP 503');
      return base(method, path, body);
    });
    await run('ACME-1', 'Done');
    expect(puts()).toHaveLength(0);
    expect(mockRequest.mock.calls.some((c) => c[0] === 'POST' && String(c[1]).endsWith('/transitions'))).toBe(true);
    expect(errs.join('\n')).toMatch(/^WARN ACME-1 keeps v1\.1\.4: the version list could not be read \(HTTP 503\)/m);
  });

  it('a failed add leaves the later version in place and the close still lands', async () => {
    wireFold(['v1.1.4'], OPEN);
    const base = mockRequest.getMockImplementation()!;
    mockRequest.mockImplementation(async (method: string, path: string, body?: unknown) => {
      if (method === 'PUT') throw new Error('edit rejected');
      return base(method, path, body);
    });
    await run('ACME-1', 'Done');
    expect(held).toEqual(['v1.1.4']);
    expect(mockRequest.mock.calls.some((c) => c[0] === 'POST' && String(c[1]).endsWith('/transitions'))).toBe(true);
    expect(errs.join('\n')).toMatch(/^WARN ACME-1 .*v1\.1\.4.*edit rejected/m);
  });

  describe('with the leave check on a release declaring v1.1.3 and v1.1.4', () => {
    const own = new Set<string>();
    beforeEach(async () => {
      own.clear();
      vi.stubEnv('HOME', join(dir, 'home'));
      mkdirSync(join(dir, 'home', '.himmel', 'state', 'jira-mirror'), { recursive: true });
      writeFileSync(join(dir, 'home', '.himmel', 'state', 'jira-mirror', 'ACME.versions.tsv'), 'v1.1.2\ttrue\t\tfalse\nv1.1.3\tfalse\t\tfalse\nv1.1.4\tfalse\t\tfalse\nv1.1.5\tfalse\t\tfalse\n');
      const { registerRelease } = await import('./release.js');
      const p = new Command();
      p.exitOverride();
      registerRelease(p);
      await p.parseAsync(['node', 'jira', 'release', 'operator', 'declare', 'R2', '--versions', 'v1.1.3,v1.1.4', '--decision', '215', '--verbatim-file', join(dir, 'verbatim.txt')]);
    });

    function checked(start: string[], versions: unknown[]) {
      wireFold(start, versions);
      const base = mockRequest.getMockImplementation()!;
      mockRequest.mockImplementation(async (method: string, path: string, body?: unknown, writer?: string, opts?: { leave?: Leave }) => {
        if (method === 'PUT') {
          const after = requestedSet(held, body);
          const verdict = leaveGate({ key: 'ACME-1', before: held, after, mechanism: mechanismOf(writer), leave: opts?.leave, ownAdds: own }, declsFor('ACME-1'));
          if (!verdict.ok) throw new Error(verdict.reason);
          for (const v of after ?? []) if (!held.includes(v)) own.add(v);
        }
        return base(method, path, body);
      });
    }

    it('the Done-close fold v1.1.4 to v1.1.3 passes the check under rule (1)', async () => {
      checked(['v1.1.4'], OPEN);
      await run('ACME-1', 'Done');
      expect(held).toEqual(['v1.1.3']);
      expect(process.exitCode ?? 0).toBe(0);
    });

    it('with a Jira current that is not the declared current, the close prints the refusal, keeps v1.1.4, closes and exits 0', async () => {
      const disagreeing = [...OPEN, { id: '5', name: 'v1.1.5', released: false, releaseDate: '2026-11-10' }];
      checked(['v1.1.4'], disagreeing);
      await run('ACME-1', 'Done');
      expect(held).toContain('v1.1.4');
      expect(errs.join('\n')).toMatch(/^WARN ACME-1 fold from v1\.1\.4 to v1\.1\.5 did not finish \(ACME-1: the Fix Version write is refused/m);
      expect(mockRequest.mock.calls.some((c) => c[0] === 'POST' && String(c[1]).endsWith('/transitions'))).toBe(true);
      expect(process.exitCode ?? 0).toBe(0);
    });
  });
});

describe('a Done-category close removes the phase label', () => {
  const CATEGORY: Record<string, string> = { 'To Do': 'new', 'In Progress': 'indeterminate', Done: 'done', Closed: 'done', 'wont do': 'done' };
  let labels: string[];
  let status: string;
  let failRemoval: string | undefined;
  let errs: string[];
  let dir: string;
  const labelPuts = () => mockRequest.mock.calls.filter((c) => c[0] === 'PUT' && (c[2] as { update?: { labels?: unknown } })?.update?.labels);

  beforeEach(() => {
    vi.clearAllMocks();
    errs = [];
    vi.spyOn(console, 'log').mockImplementation(() => {});
    vi.spyOn(console, 'error').mockImplementation((s: unknown) => { errs.push(String(s)); });
    dir = mkdtempSync(join(tmpdir(), 'transition-phase-'));
    vi.stubEnv('HIMMEL_ADMISSIONS_LEDGER', join(dir, 'admissions-ledger.jsonl'));
    labels = ['standalone', 'phase:sliced'];
    status = 'In Progress';
    failRemoval = undefined;
    mockRequest.mockImplementation(async (method: string, path: string, body?: { update?: { labels?: Array<{ remove?: string }> } }) => {
      if (method === 'GET' && path.endsWith('/transitions')) return { transitions: LIVE };
      if (method === 'GET' && path.endsWith('/versions')) return VERSIONS;
      if (method === 'POST' && path.endsWith('/transitions')) {
        status = LIVE.find((t) => t.id === (body as unknown as { transition: { id: string } }).transition.id)!.name;
        return {};
      }
      if (method === 'PUT' && body?.update?.labels) {
        if (failRemoval && body.update.labels.some(op => op.remove === failRemoval)) throw new Error('HTTP 400 labels');
        for (const op of body.update.labels) labels = labels.filter((l) => l !== op.remove);
        return {};
      }
      if (method === 'GET' && path.includes('/issue/')) {
        return { fields: { fixVersions: [{ name: 'v1.1.3' }], labels: [...labels], status: { name: status, statusCategory: { key: CATEGORY[status] } } } };
      }
      return {};
    });
  });
  afterEach(() => {
    vi.unstubAllEnvs();
    process.exitCode = undefined;
    rmSync(dir, { recursive: true, force: true });
  });

  it('a close to Done of a phase:sliced ticket sends the swap to none after the status read-back and exits 0', async () => {
    await run('ACME-1', 'Done');
    expect(labelPuts()).toHaveLength(1);
    expect(labelPuts()[0][2]).toEqual({ update: { labels: [{ remove: 'phase:sliced' }] } });
    const post = mockRequest.mock.calls.findIndex((c) => c[0] === 'POST');
    const put = mockRequest.mock.calls.findIndex((c) => c[0] === 'PUT');
    expect(put).toBeGreaterThan(post);
    expect(labels).toEqual(['standalone']);
    expect(process.exitCode ?? 0).toBe(0);
  });

  it('a close to Closed (statusCategory done) clears the label too', async () => {
    await run('ACME-1', 'Closed');
    expect(labelPuts()).toHaveLength(1);
    expect(labels).toEqual(['standalone']);
  });

  it('a move to In Progress (statusCategory indeterminate) sends no label update', async () => {
    status = 'To Do';
    await run('ACME-1', 'In Progress');
    expect(labelPuts()).toHaveLength(0);
  });

  it('warns and still clears the phase when backlog removal fails after Done', async () => {
    labels.push('backlog');
    failRemoval = 'backlog';
    await run('ACME-1', 'Done');
    expect(status).toBe('Done');
    expect(errs.join('\n')).toMatch(/^WARN ACME-1 .*backlog.*HTTP 400 labels/m);
    expect(labels).toEqual(['standalone', 'backlog']);
    expect(process.exitCode ?? 0).toBe(0);
  });

  it('a failing label PUT keeps exit 0 and prints the WARN', async () => {
    failRemoval = 'phase:sliced';
    await run('ACME-1', 'Done');
    expect(process.exitCode ?? 0).toBe(0);
    expect(errs.join('\n')).toMatch(/^WARN ACME-1 closed with phase:sliced still on it \(/m);
  });

  it('an unstamped close with a failing clear still exits 3 and prints both the FAIL and the WARN line', async () => {
    writeFileSync(join(dir, 'admissions-ledger.jsonl'), JSON.stringify({ ts: 't', version: 'v1.1.3', key: 'ACME-1', kind: 'deferral', actor: 'a' }) + '\n');
    const frozen = [
      { id: '1', name: 'v1.1.2', released: true },
      { id: '2', name: 'v1.1.3', released: false, description: 'frozen: 2026-10-20\nfrozen-keys: ACME-2' },
    ];
    const base = mockRequest.getMockImplementation()!;
    mockRequest.mockImplementation(async (method: string, path: string, body?: unknown) => {
      if (method === 'GET' && path.endsWith('/versions')) return frozen;
      if (method === 'GET' && path.includes('fields=fixVersions')) return { fields: { fixVersions: [] } };
      return base(method, path, body);
    });
    failRemoval = 'phase:sliced';
    await run('ACME-1', 'Done');
    expect(process.exitCode).toBe(3);
    expect(errs.join('\n')).toMatch(/^FAIL \S+ closed with no fixVersion/m);
    expect(errs.join('\n')).toMatch(/^WARN ACME-1 closed with phase:sliced still on it/m);
  });

  it('jira move closes its source through transitionIssue, which prints the same WARN', async () => {
    const { transitionIssue } = await import('./transition.js');
    failRemoval = 'phase:sliced';
    const r = await transitionIssue('ACME-1', 'Done', { version: false });
    expect(r.phaseLeft).toBe('phase:sliced');
    expect(errs.join('\n')).toMatch(/^WARN ACME-1 closed with phase:sliced still on it/m);
  });
});

describe('keep record gate', () => {
  const RULINGS = fileURLToPath(new URL('../../../handover/chief-kit/rulings-in-force.sh', import.meta.url));
  const WONTDO = 'ACME-1-2026-11-29-wontdo';
  const REFS = [WONTDO, `${WONTDO}-2`, 'ACME-1-2026-11-01-wontdo', 'ACME-1-2026-11-29-keep', 'ACME-11-2026-11-29-wontdo', 'ACME-2-2026-11-29-wontdo'];
  const CATEGORY: Record<string, string> = { 'To Do': 'new', Backlog: 'new', 'In Progress': 'indeterminate' };
  const CITES = 'Authority: operator O-v1.1.3-0156. Audit copy; the release ledger is the record.';
  type Listed = JiraTransition & { to?: { name: string } };
  type Note = { created: string; text: string };
  const note = (text: string, created = '2026-11-15T10:00:00.000+0100'): Note => ({ created, text });
  const roots: string[] = [];
  let errs: string[];
  let out: string[];

  beforeEach(() => {
    vi.clearAllMocks();
    process.exitCode = undefined;
    paths.throwRoot = false;
    out = [];
    errs = [];
    vi.spyOn(console, 'log').mockImplementation((s: unknown) => { out.push(String(s)); });
    vi.spyOn(console, 'error').mockImplementation((s: unknown) => { errs.push(String(s)); });
  });
  afterEach(() => {
    for (const root of roots.splice(0)) rmSync(root, { recursive: true, force: true });
    vi.unstubAllEnvs();
    vi.restoreAllMocks();
    process.exitCode = undefined;
    paths.throwRoot = false;
  });

  function keepFixture() {
    const root = mkdtempSync(join(tmpdir(), 'keep-gate-'));
    roots.push(root);
    const state = join(root, 'release');
    const keys = join(root, 'keys');
    const decisions = join(root, 'specs', 'decisions');
    vi.stubEnv('HIMMEL_RELEASE_STATE_DIR', state);
    vi.stubEnv('HIMMEL_RELEASE_KEY_DIR', keys);
    mkdirSync(join(state, 'v1.1.3'), { recursive: true });
    mkdirSync(decisions, { recursive: true });
    const releaseJson = join(state, 'v1.1.3', 'release.json');
    const operator = join(state, 'v1.1.3', 'operator.jsonl');
    const keyFile = join(keys, 'v1.1.3.key');
    writeFileSync(releaseJson, '{}\n');
    writeFileSync(operator, '');
    const key = mintKey(keyFile);
    writeFileSync(join(decisions, 'rulings-in-force.jsonl'), JSON.stringify({ id: 1, date: '2026-11-01', line: 'fixture rule', status: 'in-force', path: 'specs/decisions/verbatim-decision-1-operator-11-01-AA.txt' }) + '\n');
    let seq = 0;
    const appendOp = (row: { kind: string; keys?: string[]; op?: string; from_v?: string | null; to_v?: string | null; ts?: string }) => {
      const id = `O-v1.1.3-${String(++seq).padStart(4, '0')}`;
      appendChain(operator, key, { id, decision: '435', ts: '2026-11-29T20:00:00.000Z', ...row });
      return id;
    };
    const dispositions = (refs: string[]) => {
      writeFileSync(join(decisions, 'dispositions.jsonl'), refs.map((ref) => JSON.stringify({ ref, line: 'dropped by the operator', path: `specs/decisions/verbatim-disposition-${ref}.txt` }) + '\n').join(''));
      for (const ref of refs) {
        const [, ticket, date] = /^(.+?-\d+)-(\d{4}-\d{2}-\d{2})-/.exec(ref)!;
        writeFileSync(join(decisions, `verbatim-disposition-${ref}.txt`), `Disposition ${ref}: operator, ${date}, on ${ticket}.\n\nVerbatim:\ndrop\n`);
      }
    };
    dispositions(REFS);
    const closedKeys = (closed: string[]) => writeFileSync(join(decisions, 'closed-keys.txt'), closed.map((k) => `${k}\n`).join(''));
    return { root, state, keys, decisions, releaseJson, operator, keyFile, appendOp, dispositions, closedKeys };
  }

  function wireKeep(o: { comments?: Note[]; transitions?: Listed[]; status?: string; commentThrows?: boolean; created?: Record<string, string> } = {}) {
    const list: Listed[] = o.transitions ?? LIVE;
    let status = o.status ?? 'To Do';
    mockRequest.mockImplementation(async (method: string, path: string, body?: unknown) => {
      if (method === 'POST' && path.endsWith('/transitions')) {
        const t = list.find((x) => x.id === (body as { transition: { id: string } }).transition.id)!;
        status = t.to?.name ?? t.name;
        return {};
      }
      if (method === 'GET' && path.endsWith('/transitions')) return { transitions: list };
      if (method === 'GET' && path.includes('/comment?')) {
        if (o.commentThrows) throw new Error('HTTP 503 comments');
        const comments = (o.comments ?? []).map((c, i) => ({ id: String(i + 1), created: c.created, body: { type: 'doc', version: 1, content: [{ type: 'paragraph', content: [{ type: 'text', text: c.text }] }] } }));
        return { comments, total: comments.length };
      }
      if (method === 'GET' && path.endsWith('/versions')) return VERSIONS;
      if (method === 'GET' && path.endsWith('?fields=created')) {
        const created = o.created?.[path.split('/')[2]!.split('?')[0]!];
        if (!created) throw new Error('HTTP 404');
        return { fields: { created } };
      }
      if (method === 'GET' && path.includes('/issue/')) {
        return { fields: { fixVersions: [{ name: 'v1.1.3' }], labels: [], status: { name: status, statusCategory: { key: CATEGORY[status] ?? 'done' } } } };
      }
      return {};
    });
  }

  const moves = () => mockRequest.mock.calls.filter((c) => c[0] === 'POST' && String(c[1]).endsWith('/transitions'));

  it('K0: the real find lists the fixture disposition bound to the ticket', () => {
    const { root } = keepFixture();
    const found = spawnSync('bash', [RULINGS, 'find', '--bucket', root, '--ticket', 'ACME-1'], { encoding: 'utf8' });
    expect(found.status).toBe(0);
    expect(found.stdout.split('\n').some((l) => l.startsWith(`${WONTDO} 2026-11-29 in-force `))).toBe(true);
  });

  it('K1: a wont do close of a ticket whose comment cites an operator keep is refused and not sent', async () => {
    keepFixture();
    wireKeep({ comments: [note(CITES)] });
    await run('ACME-1', 'wont do');
    expect(moves()).toHaveLength(0);
    expect(process.exitCode).toBe(4);
    expect(errs.join('\n')).toBe([
      'REFUSED ACME-1 → wont do: an operator record names this ticket.',
      '  keep record: comment 2026-11-15T10:00:00.000+0100 cites O-v1.1.3-0156',
      "Dropping operator scope is the operator's call. Record the operator's words for this ticket:",
      '  rulings-in-force.sh dispose new --bucket <bucket> --key ACME-1 --label wontdo --words-file <file>',
      '  rulings-in-force.sh dispose --bucket <bucket> --ref <ref> --line "<one line>"',
      'then pass --ruling <ref>. The transition was not sent.',
    ].join('\n'));
  });

  async function close(wired: Parameters<typeof wireKeep>[0], ...args: string[]) {
    mockRequest.mockClear();
    errs.length = 0;
    out.length = 0;
    process.exitCode = undefined;
    wireKeep(wired);
    await run('ACME-1', ...args);
    return { code: process.exitCode ?? 0, err: errs.join('\n'), out: [...out], posts: moves().length };
  }
  const kept = { comments: [note(CITES)] };
  const free = {};

  it('K2: a ruling that resolves lets the kept ticket close, and says what cleared it', async () => {
    keepFixture();
    const r = await close(kept, 'wont do', '--ruling', WONTDO);
    expect(r).toMatchObject({ code: 0, posts: 1 });
    expect(r.out).toContain(`ACME-1: keep record O-v1.1.3-0156 cleared by operator disposition ${WONTDO} (2026-11-29): dropped by the operator`);
    expect(r.out).toContain('ACME-1 → wont do');
    const none = await close(free, 'wont do', '--ruling', WONTDO);
    expect(none).toMatchObject({ code: 0, posts: 1 });
    expect(none.out).toContain(`ACME-1: no keep record; disposition ${WONTDO} (2026-11-29) resolves`);
  });

  it('K3: a ticket with no keep record closes as before', async () => {
    keepFixture();
    const r = await close(free, 'wont do');
    expect(r).toMatchObject({ code: 0, posts: 1, err: '' });
    expect(r.out).toContain('ACME-1 → wont do');
  });

  it.each([
    ['ACME-1-2026-11-29-keep', 2, '--ruling takes a one-ticket disposition ref ACME-1-<YYYY-MM-DD>-<label>[-<k>] labelled wontdo, wontfix or closed; got ACME-1-2026-11-29-keep'],
    ['ACME-11-2026-11-29-wontdo', 2, 'got ACME-11-2026-11-29-wontdo'],
    ['ACME-1-2026-11-01-wontdo', 4, '--ruling ACME-1-2026-11-01-wontdo does not clear it: ACME-1-2026-11-01-wontdo (2026-11-01) is older than keep record comment 2026-11-15T10:00:00.000+0100 (2026-11-15). The transition was not sent.'],
    [`${WONTDO}-3`, 4, `--ruling ${WONTDO}-3 does not clear it: no in-force disposition ${WONTDO}-3 binds ACME-1. The transition was not sent.`],
  ])('K4: --ruling %s does not clear the keep (exit %i)', async (ref, code, reason) => {
    keepFixture();
    const r = await close(kept, 'wont do', '--ruling', ref);
    expect(r).toMatchObject({ code, posts: 0 });
    expect(r.err).toContain(reason);
  });

  it('K4: a ref the record reads as done does not clear it, and a bad ref refuses a ticket with no keep', async () => {
    const { root, closedKeys } = keepFixture();
    const bad = await close(free, 'wont do', '--ruling', `${WONTDO}-3`);
    expect(bad).toMatchObject({ code: 4, posts: 0 });
    expect(bad.err).toBe(`REFUSED ACME-1 → wont do: --ruling ${WONTDO}-3 does not resolve: no in-force disposition ${WONTDO}-3 binds ACME-1. The transition was not sent.`);
    closedKeys(['ACME-1']);
    const done = await close(kept, 'wont do', '--ruling', WONTDO);
    expect(done).toMatchObject({ code: 4, posts: 0 });
    expect(done.err).toContain(`--ruling ${WONTDO} does not clear it: ${WONTDO} is done: closed-keys.txt lists ACME-1, so the record reads it as closed; run jira mirror, then rulings-in-force.sh closed-keys --bucket ${root} --mirror <mirror dir>, then retry the same ref. The transition was not sent.`);
  });

  it('K5: the ref must be the first field exactly, never a prefix or an extension of a recorded one', async () => {
    const { dispositions } = keepFixture();
    const longer = await close(kept, 'wont do', '--ruling', `${WONTDO}-22`);
    expect(longer).toMatchObject({ code: 4, posts: 0 });
    expect(longer.err).toContain(`no in-force disposition ${WONTDO}-22 binds ACME-1`);
    expect(await close(kept, 'wont do', '--ruling', `${WONTDO}-2`)).toMatchObject({ code: 0, posts: 1 });
    dispositions([`${WONTDO}-2`]);
    const shorter = await close(kept, 'wont do', '--ruling', WONTDO);
    expect(shorter).toMatchObject({ code: 4, posts: 0 });
    expect(shorter.err).toContain(`no in-force disposition ${WONTDO} binds ACME-1`);
  });

  const placed = { kind: 'decision', op: 'keep', keys: ['ACME-1'], from_v: 'v1.1.4', to_v: 'v1.1.4' };

  it.each([
    ['decision keep', placed],
    ['decision add', { ...placed, op: 'add', from_v: null }],
    ['decision move', { ...placed, op: 'move', to_v: 'v1.1.5' }],
    ['decision remove', { ...placed, op: 'remove', to_v: null }],
    ['decision none', { ...placed, op: 'none' }],
    ['out-of-version', { kind: 'out-of-version', keys: ['ACME-1'] }],
  ])('K6: a verified %s ledger row refuses the close', async (_name, row) => {
    const { appendOp } = keepFixture();
    appendOp(row);
    const r = await close(free, 'wont do');
    expect(r).toMatchObject({ code: 4, posts: 0 });
    expect(r.err).toContain('  keep record: O-v1.1.3-0001 (v1.1.3, ');
  });

  it.each([
    ['acme-1', undefined],
    ['OLD-7', 'ACME-1'],
  ])('K6: a ticket typed as %s is gated under the key Jira resolves it to', async (typed, resolved) => {
    const { appendOp } = keepFixture();
    const id = appendOp(placed);
    mockRequest.mockClear();
    wireKeep({ comments: [note(`see ${id}`)] });
    const base = mockRequest.getMockImplementation()!;
    mockRequest.mockImplementation(async (method: string, path: string, body?: unknown) => {
      const answer = await base(method, path, body);
      return resolved && path.endsWith('?fields=status') ? { key: resolved, ...(answer as object) } : answer;
    });
    await run(typed, 'wont do');
    expect(moves()).toHaveLength(0);
    expect(process.exitCode).toBe(4);
    expect(errs.join('\n')).toContain(`  keep record: ${id} (v1.1.3, `);
    expect(errs.join('\n')).toContain(`cites ${id}`);
  });

  it('K6: a row naming only another ticket does not refuse', async () => {
    const { appendOp } = keepFixture();
    appendOp({ ...placed, keys: ['ACME-9'] });
    expect(await close(free, 'wont do')).toMatchObject({ code: 0, posts: 1 });
  });

  it('K6: a ruling is dated against the ledger row', async () => {
    const same = keepFixture();
    same.appendOp(placed);
    expect(await close(free, 'wont do', '--ruling', WONTDO)).toMatchObject({ code: 0, posts: 1 });
    const later = keepFixture();
    later.appendOp({ ...placed, ts: '2026-11-30T20:00:00.000Z' });
    const r = await close(free, 'wont do', '--ruling', WONTDO);
    expect(r).toMatchObject({ code: 4, posts: 0 });
    expect(r.err).toContain(`${WONTDO} (2026-11-29) is older than keep record O-v1.1.3-0001 (2026-11-30)`);
  });

  it.each([
    ['Reject', 'wontdo'],
    ['wont fix', 'wontfix'],
    ['Closed', 'closed'],
  ])('K6: the %s transition is gated too, and the refusal names the %s label', async (status, label) => {
    const { appendOp } = keepFixture();
    appendOp(placed);
    const r = await close({ transitions: [...LIVE, { id: '9', name: 'Reject', to: { name: "Won't Do" } }] }, status);
    expect(r).toMatchObject({ code: 4, posts: 0 });
    expect(r.err).toContain(`--label ${label} --words-file`);
  });

  it('K6: a comment citing a ledger id that is no keep row for the ticket is not counted', async () => {
    const { appendOp } = keepFixture();
    const spec = appendOp({ kind: 'spec' });
    expect(await close({ comments: [note(`signed under ${spec}`)] }, 'wont do')).toMatchObject({ code: 0, posts: 1 });
  });

  it('K6: a later comment citing a known keep id is dated by the ledger row', async () => {
    const { appendOp } = keepFixture();
    const id = appendOp(placed);
    const r = await close({ comments: [note(`see ${id}`, '2026-12-05T10:00:00.000+0100')] }, 'wont do', '--ruling', WONTDO);
    expect(r).toMatchObject({ code: 0, posts: 1 });
  });

  it('K6: the comment a disposition posts is never a newer keep; a plain comment with the same id is', async () => {
    keepFixture();
    const created = '2026-12-05T10:00:00.000+0100';
    const posted = `Operator disposition 2026-11-29 wontdo: drops O-v1.1.3-0999\nVerbatim: specs/decisions/verbatim-disposition-${WONTDO}.txt`;
    expect(await close({ comments: [note(posted, created)] }, 'wont do', '--ruling', WONTDO)).toMatchObject({ code: 0, posts: 1 });
    const plain = await close({ comments: [note('drops O-v1.1.3-0999', created)] }, 'wont do', '--ruling', WONTDO);
    expect(plain).toMatchObject({ code: 4, posts: 0 });
    expect(plain.err).toContain(`is older than keep record comment ${created} (2026-12-05)`);
  });

  type Fixture = ReturnType<typeof keepFixture>;
  const UNREADABLE: Array<[string, (f: Fixture) => void, boolean?]> = [
    ['a row whose mac does not verify', (f) => {
      f.appendOp({ kind: 'decision', op: 'keep', keys: ['ACME-1'] });
      writeFileSync(f.operator, readFileSync(f.operator, 'utf8').replace(/"mac":"(.)/, (_m, c: string) => `"mac":"${c === '0' ? '1' : '0'}`));
    }],
    ['a key file of mode 644', (f) => chmodSync(f.keyFile, 0o644)],
    ['a key whose release directory is gone', (f) => rmSync(join(f.state, 'v1.1.3'), { recursive: true })],
    ['a key whose release.json is gone', (f) => rmSync(f.releaseJson)],
    ['a key whose operator.jsonl is gone', (f) => rmSync(f.operator)],
    ['a state root that cannot be resolved while a key exists', () => { paths.throwRoot = true; }],
    ['a key directory that cannot be listed', (f) => chmodSync(f.keys, 0o000)],
    ['a comment read that fails', () => {}, true],
  ];

  it.each(UNREADABLE)('K7: %s refuses, with or without a ruling', async (_name, breakIt, commentThrows) => {
    const fixture = keepFixture();
    breakIt(fixture);
    try {
      for (const extra of [[], ['--ruling', WONTDO]]) {
        const r = await close({ commentThrows }, 'wont do', ...extra);
        expect(r).toMatchObject({ code: 4, posts: 0 });
        expect(r.err).toContain('  keep record: unknown — ');
        expect(r.err).toContain('A record could not be read, so the close cannot be checked. The transition was not sent.');
      }
    } finally {
      chmodSync(fixture.root, 0o700);
      if (existsSync(fixture.keys)) chmodSync(fixture.keys, 0o700);
    }
  });

  it('K7: a rulings record that cannot be read does not resolve a ruling', async () => {
    const { decisions } = keepFixture();
    writeFileSync(join(decisions, 'rulings-in-force.jsonl'), 'not json\n');
    const r = await close(kept, 'wont do', '--ruling', WONTDO);
    expect(r).toMatchObject({ code: 4, posts: 0 });
    expect(r.err).toContain('the rulings record could not be read: ');
  });

  it('K7: a station that holds no key reads the ledger as none', async () => {
    const { keyFile, keys } = keepFixture();
    rmSync(keyFile);
    expect(await close(free, 'wont do')).toMatchObject({ code: 0, posts: 1 });
    rmSync(keys, { recursive: true });
    expect(await close(free, 'wont do')).toMatchObject({ code: 0, posts: 1 });
  });

  it('K8: --dry-run runs the checks and sends nothing', async () => {
    keepFixture();
    const refused = await close(kept, 'wont do', '--dry-run');
    expect(refused.code).toBe(4);
    expect(refused.err).toContain('O-v1.1.3-0156');
    expect(mockRequest.mock.calls.filter((c) => c[0] !== 'GET')).toEqual([]);
    const clean = await close(free, 'wont do', '--dry-run');
    expect(clean).toMatchObject({ code: 0, err: '', out: ['DRY-RUN ACME-1 → wont do: would transition'] });
    expect(mockRequest.mock.calls.filter((c) => c[0] !== 'GET')).toEqual([]);
  });

  const commentReads = () => mockRequest.mock.calls.filter((c) => String(c[1]).includes('/comment'));

  it.each([
    ['To Do', 'In Progress'],
    ['Done', 'Closed'],
    ['Done', 'wont do'],
  ])('K10: a kept ticket at %s moving to %s is not gated', async (from, to) => {
    const { appendOp } = keepFixture();
    appendOp(placed);
    expect(await close({ status: from }, to)).toMatchObject({ code: 0, posts: 1, err: '' });
    expect(commentReads()).toHaveLength(0);
  });

  it.each([
    ['To Do', ['wont do', '--ruling', '1500'], 'got 1500'],
    ['To Do', ['Done', '--ruling', WONTDO], '--ruling and --dry-run apply only to a wont do, wont fix or Closed close'],
    ['To Do', ['Done', '--dry-run'], '--ruling and --dry-run apply only to a wont do, wont fix or Closed close'],
    ['Done', ['wont do', '--ruling', WONTDO], '--ruling applies only to an open ticket; ACME-1 is Done'],
  ])('K11: at %s, %j is a usage error and writes nothing', async (from, args, message) => {
    keepFixture();
    const r = await close({ status: from }, ...(args as string[]));
    expect(r.code).toBe(2);
    expect(r.err).toContain(message);
    expect(mockRequest.mock.calls.filter((c) => c[0] !== 'GET')).toEqual([]);
  });

  it('K12: a station with no state root and no key refuses from the comments, and resolves no ruling', async () => {
    const { keyFile } = keepFixture();
    rmSync(keyFile);
    paths.throwRoot = true;
    const bare = await close(kept, 'wont do');
    expect(bare).toMatchObject({ code: 4, posts: 0 });
    expect(bare.err).not.toContain('keep record: unknown');
    const ruled = await close(kept, 'wont do', '--ruling', WONTDO);
    expect(ruled).toMatchObject({ code: 4, posts: 0 });
    expect(ruled.err).toContain('no disposition record on this station (release: set USER_SLUG)');
  });

  it('K13: the producers still write the two literals the gate reads', () => {
    const script = readFileSync(RULINGS, 'utf8');
    expect(script).toContain('Operator disposition ');
    expect(script).toContain('verbatim-disposition-');
    expect(readFileSync(fileURLToPath(new URL('../release/engine-core.ts', import.meta.url)), 'utf8')).toContain('seq(`O-${ctx.release}`');
  });

  describe('a kept ticket closes as Done only with a proof', () => {
    const PR_URL = 'https://github.com/o/r/pull/12';
    const dated = {
      created: {
        'ACME-1': '2026-10-01T00:00:00.000+0100',
        'ACME-2': '2026-09-01T00:00:00.000+0100',
        'ACME-9': '2026-11-01T00:00:00.000+0100',
      },
    };
    const comments = () => mockRequest.mock.calls.filter((c) => c[0] === 'POST' && String(c[1]).endsWith('/comment')).map((c) => JSON.stringify(c[2]));
    beforeEach(() => {
      ghPrs.length = 0;
      ghViews.clear();
      onMain.clear();
      ghViews.set('12', { state: 'MERGED', baseRefName: 'main', url: PR_URL });
      ghViews.set('13', { state: 'OPEN', baseRefName: 'main', url: PR_URL });
      ghViews.set('14', { state: 'MERGED', baseRefName: 'side', url: PR_URL });
      onMain.add('abc1234');
      onMain.add('docs/done.md');
      onMain.add('docs');
    });
    const keptTicket = () => {
      const fixture = keepFixture();
      fixture.appendOp(placed);
      return fixture;
    };

    it('P1: with no proof and no merged PR the close is refused and names the option', async () => {
      keptTicket();
      const r = await close(free, 'Done');
      expect(r).toMatchObject({ code: 4, posts: 0 });
      expect(r.err).toContain('REFUSED ACME-1 → Done');
      expect(r.err).toContain('  keep record: O-v1.1.3-0001 (v1.1.3, ');
      expect(r.err).toContain('--done-by');
    });

    it('P2: a merged PR that names the ticket in its title closes it as before', async () => {
      keptTicket();
      ghPrs.push({ number: 5, url: PR_URL, title: 'fix: [ACME-1] done' });
      expect(await close(free, 'Done')).toMatchObject({ code: 0, posts: 1 });
      expect(comments()).toHaveLength(0);
    });

    it.each(['add', 'move', 'remove', 'none'])('P3: a ticket whose only record is a %s decision closes unchanged', async (op) => {
      const { appendOp } = keepFixture();
      const id = appendOp({ ...placed, op });
      expect(await close({ comments: [note(`see ${id}`)] }, 'Done')).toMatchObject({ code: 0, posts: 1 });
    });

    it('P3: an ordinary ticket closes unchanged', async () => {
      keepFixture();
      expect(await close(free, 'Done')).toMatchObject({ code: 0, posts: 1 });
      expect(comments()).toHaveLength(0);
    });

    it.each([
      ['a merged pull request', '#12', PR_URL],
      ['a commit on main', 'abc1234', 'abc1234'],
      ['a file on main', 'docs/done.md', 'docs/done.md'],
      ['a newer ticket', 'ACME-9', 'ACME-9'],
    ])('P4: %s lets the close through and is written on the ticket', async (_what, ref, written) => {
      keptTicket();
      expect(await close(dated, 'Done', '--done-by', ref)).toMatchObject({ code: 0, posts: 1 });
      expect(comments()).toHaveLength(1);
      expect(comments()[0]).toContain(written);
      expect(comments()[0]).toContain('Proof for a Done close: ');
    });

    it('P4: a file in the state repo is a proof', async () => {
      const { root } = keptTicket();
      mkdirSync(join(root, 'specs', 'audits'), { recursive: true });
      writeFileSync(join(root, 'specs', 'audits', 'ACME-1.md'), 'audit\n');
      expect(await close(free, 'Done', '--done-by', 'specs/audits/ACME-1.md')).toMatchObject({ code: 0, posts: 1 });
    });

    it('P5: a link in the state repo is no proof', async () => {
      const { root } = keptTicket();
      mkdirSync(join(root, 'specs', 'audits'), { recursive: true });
      writeFileSync(join(root, 'audit.md'), 'audit\n');
      symlinkSync(join(root, 'audit.md'), join(root, 'specs', 'audits', 'ACME-1.md'));
      expect(await close(free, 'Done', '--done-by', 'specs/audits/ACME-1.md')).toMatchObject({ code: 4, posts: 0 });
    });

    it.each([
      ['an open pull request', '13'],
      ['a pull request merged elsewhere than main', '14'],
      ['a pull request that does not exist', '#15'],
      ['a commit that is not on main', 'def5678'],
      ['a file that does not exist', 'docs/none.md'],
      ['a folder on main', 'docs'],
      ['a path out of the tree', '../release/v1.1.3/release.json'],
      ['an older ticket', 'ACME-2'],
      ['a ticket that does not exist', 'ACME-77'],
      ['the ticket itself', 'ACME-1'],
    ])('P5: %s is no proof', async (_what, ref) => {
      keptTicket();
      const r = await close(dated, 'Done', '--done-by', ref);
      expect(r).toMatchObject({ code: 4, posts: 0 });
      expect(r.err).toContain(`--done-by ${ref}`);
      expect(r.err).toContain('git fetch origin');
      expect(comments()).toHaveLength(0);
    });

    it('P6: --done-by is a usage error on a wont do, and the keep still refuses it without a ruling', async () => {
      keptTicket();
      expect(await close(free, 'wont do', '--done-by', '#12')).toMatchObject({ code: 2, posts: 0 });
      expect(await close(free, 'wont do')).toMatchObject({ code: 4, posts: 0 });
    });

    it('P7: a comment citing a keep the ledger does not hold refuses Done', async () => {
      keepFixture();
      expect(await close(kept, 'Done')).toMatchObject({ code: 4, posts: 0 });
    });

    it('P8: unreadable comments refuse Done, and a proof still closes it', async () => {
      keptTicket();
      const r = await close({ commentThrows: true }, 'Done');
      expect(r).toMatchObject({ code: 4, posts: 0 });
      expect(r.err).toContain('keep record: unknown');
      expect(await close({ commentThrows: true }, 'Done', '--done-by', '#12')).toMatchObject({ code: 0, posts: 1 });
    });

    it('P9: the source close of a move is not asked for a proof', async () => {
      keptTicket();
      wireKeep(free);
      await transitionIssue('ACME-1', 'Done', { version: false, guarded: true });
      expect(moves()).toHaveLength(1);
    });

    it('P10: a proof comment that cannot be posted leaves the ticket open', async () => {
      keptTicket();
      wireKeep(free);
      const base = mockRequest.getMockImplementation()!;
      mockRequest.mockImplementation(async (method: string, path: string, body?: unknown) => {
        if (method === 'POST' && path.endsWith('/comment')) throw new Error('HTTP 503 comment');
        return base(method, path, body);
      });
      await expect(transitionIssue('ACME-1', 'Done', { version: false, doneBy: '#12' })).rejects.toThrow('HTTP 503 comment');
      expect(moves()).toHaveLength(0);
    });
  });
});

describe('a Done close refuses while an open proof row is owed on the ticket', () => {
  const OWE = fileURLToPath(new URL('../../../handover/chief-kit/owe.sh', import.meta.url));
  let bucket: string;
  let errs: string[];
  const owe = (kind: string, key: string, text: string) => {
    const r = spawnSync('bash', [OWE, 'add', '--bucket', bucket, '--chief', 'neon', '--kind', kind, '--text', text, '--key', key, ...(kind === 'proof' ? ['--metadata', '{"due":"2099-01-01"}'] : [])], { encoding: 'utf8' });
    expect(r.status).toBe(0);
    return r.stdout.trim();
  };
  const posts = () => mockRequest.mock.calls.filter((c) => c[0] === 'POST');

  beforeEach(() => {
    vi.clearAllMocks();
    process.exitCode = undefined;
    bucket = emptyLedgerRoot;
    errs = [];
    vi.spyOn(console, 'log').mockImplementation(() => {});
    vi.spyOn(console, 'error').mockImplementation((s: unknown) => { errs.push(String(s)); });
    wire([{ name: 'v1.1.3' }]);
  });
  afterEach(() => {
    process.exitCode = undefined;
    vi.restoreAllMocks();
  });

  it('refuses Done, names the open proof row and posts nothing', async () => {
    const id = owe('proof', 'ACME-1', 'run the live proof');
    await run('ACME-1', 'Done');
    expect(process.exitCode).toBe(4);
    expect(errs.join('\n')).toContain(id);
    expect(errs.join('\n')).toContain('run the live proof');
    expect(posts()).toHaveLength(0);
  });

  it.each([
    { match: FINISH, args: [] },
    { match: FINISH, args: ['--destination'] },
    { match: { id: '31', name: 'Done', to: { name: 'Resolved' } }, args: [] },
  ])('refuses $match.name to $match.to.name with an open proof and flags $args', async ({ match, args }) => {
    const id = owe('proof', 'ACME-1', 'run the live proof');
    mockRequest.mockResolvedValueOnce({ transitions: [match] });
    await run('ACME-1', 'Done', ...args);
    expect(process.exitCode).toBe(4);
    expect(errs.join('\n')).toContain(`open proof owed: ${id}`);
    expect(posts()).toHaveLength(0);
  });

  it('names every open proof row of the ticket', async () => {
    const a = owe('proof', 'ACME-1', 'first proof');
    const b = owe('proof', 'ACME-1', 'second proof');
    await run('ACME-1', 'Done');
    expect(process.exitCode).toBe(4);
    expect(errs.join('\n')).toContain(a);
    expect(errs.join('\n')).toContain(b);
  });

  it('allows Done when the only proof row is closed', async () => {
    const id = owe('proof', 'ACME-1', 'old proof');
    writeFileSync(join(bucket, 'owed.jsonl'), readFileSync(join(bucket, 'owed.jsonl'), 'utf8') + JSON.stringify({ op: 'close', ref: id, ts: 't', epoch: 1, chief: 'neon', key: 'ACME-1' }) + '\n');
    await run('ACME-1', 'Done');
    expect(process.exitCode).toBeUndefined();
    expect(posts()).toHaveLength(1);
  });

  it('allows Done when the open rows are not proof rows or belong to another ticket', async () => {
    owe('step', 'ACME-1', 'a step');
    owe('ruling', 'ACME-1', 'a ruling');
    owe('proof', 'ACME-2', 'proof on another ticket');
    await run('ACME-1', 'Done');
    expect(process.exitCode).toBeUndefined();
    expect(posts()).toHaveLength(1);
  });

  it('allows Done when there is no owed ledger', async () => {
    await run('ACME-1', 'Done');
    expect(process.exitCode).toBeUndefined();
    expect(posts()).toHaveLength(1);
  });

  it('allows Done when no bucket can be placed (a project outside the harness)', async () => {
    paths.throwRoot = true;
    try {
      await run('ACME-1', 'Done');
    } finally {
      paths.throwRoot = false;
    }
    expect(process.exitCode).toBeUndefined();
    expect(posts()).toHaveLength(1);
  });

  it('refuses Done when the ledger exists but cannot be read', async () => {
    writeFileSync(join(bucket, 'owed.jsonl'), 'not json\n');
    await run('ACME-1', 'Done');
    expect(process.exitCode).toBe(4);
    expect(errs.join('\n')).toContain('unreadable');
    expect(posts()).toHaveLength(0);
  });

  it('lets a non-Done transition through while a proof row is open', async () => {
    owe('proof', 'ACME-1', 'run the live proof');
    await run('ACME-1', 'In Progress');
    expect(process.exitCode).toBeUndefined();
    expect(posts()).toHaveLength(1);
  });

  it('transitionIssue with proofBound set does not run the open-proof check', async () => {
    owe('proof', 'ACME-1', 'run the live proof');
    const req = vi.fn(async (method: string, path: string) => {
      if (path.endsWith('/transitions') && method === 'GET') return { transitions: LIVE };
      return { fields: { status: { name: method === 'GET' ? 'Done' : 'To Do', statusCategory: { key: 'done' } }, labels: [] } };
    }) as typeof request;
    expect((await transitionIssue('ACME-1', 'Done', { version: false, proofBound: true }, req)).name).toBe('Done');
  });

  it('transitionIssue throws without the override', async () => {
    owe('proof', 'ACME-1', 'run the live proof');
    const req = vi.fn(async (method: string, path: string) => {
      if (path.endsWith('/transitions') && method === 'GET') return { transitions: LIVE };
      return {};
    }) as typeof request;
    await expect(transitionIssue('ACME-1', 'Done', { version: false }, req)).rejects.toThrow(/open proof/);
  });
});

describe('I15: an unfulfilled close refuses while a deferral or proof still points at the ticket', () => {
  const OWE = fileURLToPath(new URL('../../../handover/chief-kit/owe.sh', import.meta.url));
  const CATEGORY: Record<string, string> = { 'To Do': 'new', 'In Progress': 'indeterminate' };
  let errs: string[];
  let out: string[];
  let status: string;

  const mirrorTicket = (key: string, st: string, comment: string) => {
    const dir = join(emptyLedgerRoot, 'mirror');
    mkdirSync(dir, { recursive: true });
    writeFileSync(join(dir, `${key}.md`), `---\nkey: "${key}"\nstatus: "${st}"\n---\n\n## Comments\n${comment}\n`);
  };
  const deferredTo = (key: string) => mirrorTicket('ACME-51', 'In Progress', `PR #9 merged, partial. deferred -> ${key}`);
  const posts = () => mockRequest.mock.calls.filter((c) => c[0] === 'POST');
  const nonReads = () => mockRequest.mock.calls.filter((c) => c[0] !== 'GET');

  async function close(...args: string[]) {
    mockRequest.mockClear();
    errs.length = 0;
    out.length = 0;
    process.exitCode = undefined;
    status = 'To Do';
    await run('ACME-1', ...args);
    return { code: process.exitCode ?? 0, err: errs.join('\n'), out: [...out], posts: posts().length };
  }

  beforeEach(() => {
    vi.clearAllMocks();
    process.exitCode = undefined;
    out = [];
    errs = [];
    status = 'To Do';
    vi.spyOn(console, 'log').mockImplementation((s: unknown) => { out.push(String(s)); });
    vi.spyOn(console, 'error').mockImplementation((s: unknown) => { errs.push(String(s)); });
    mockRequest.mockImplementation(async (method: string, path: string, body?: unknown) => {
      if (method === 'POST' && path.endsWith('/transitions')) {
        status = LIVE.find((t) => t.id === (body as { transition: { id: string } }).transition.id)!.name;
        return {};
      }
      if (method === 'GET' && path.endsWith('/transitions')) return { transitions: LIVE };
      if (method === 'GET' && path.includes('/comment?')) return { comments: [], total: 0 };
      if (method === 'GET' && path.endsWith('/versions')) return VERSIONS;
      if (method === 'GET' && path.includes('/issue/')) return { fields: { fixVersions: [{ name: 'v1.1.3' }], labels: [], status: { name: status, statusCategory: { key: CATEGORY[status] ?? 'done' } } } };
      return {};
    });
  });
  afterEach(() => {
    process.exitCode = undefined;
    vi.restoreAllMocks();
  });

  it('G1: a wont do close is refused and not sent when a ticket is deferred to it', async () => {
    deferredTo('ACME-1');
    const r = await close('wont do');
    expect(r.code).toBe(4);
    expect(r.posts).toBe(0);
    expect(r.err).toContain('LOST-DEFERRAL ACME-51 -> ACME-1 (wont do)');
    expect(r.err).toContain('REFUSED ACME-1 → wont do');
  });

  it('G2: a wont fix and a Closed close are refused too', async () => {
    deferredTo('ACME-1');
    for (const name of ['wont fix', 'Closed']) {
      const r = await close(name);
      expect(r.code).toBe(4);
      expect(r.posts).toBe(0);
    }
  });

  it('G3: an open proof row owed on the ticket refuses the close', async () => {
    const add = spawnSync('bash', [OWE, 'add', '--bucket', emptyLedgerRoot, '--chief', 'neon', '--kind', 'proof', '--text', 'live proof', '--key', 'ACME-1', '--metadata', '{"due":"2099-01-01"}'], { encoding: 'utf8' });
    expect(add.status).toBe(0);
    const r = await close('wont do');
    expect(r.code).toBe(4);
    expect(r.posts).toBe(0);
    expect(r.err).toContain('LOST-DEFERRAL');
  });

  it('G4: --rehome-to lets the close through and names where the deferral went', async () => {
    deferredTo('ACME-1');
    const r = await close('wont do', '--rehome-to', 'ACME-70');
    expect(r).toMatchObject({ code: 0, posts: 1 });
    expect(r.out).toContain('LOST-DEFERRAL ACME-51 -> ACME-1 (wont do) rehomed to ACME-70');
  });

  it('G5: --operator-waive lets the close through and records the reason', async () => {
    deferredTo('ACME-1');
    const r = await close('wont do', '--operator-waive', 'scope dropped; "quoted" $(not run)');
    expect(r).toMatchObject({ code: 0, posts: 1 });
    expect(r.out).toContain('LOST-DEFERRAL ACME-51 -> ACME-1 (wont do) waived: scope dropped; "quoted" $(not run)');
  });

  it('G6: a close with nothing pointing at the ticket is not guarded', async () => {
    mirrorTicket('ACME-51', 'In Progress', 'deferred -> ACME-99');
    expect(await close('wont do')).toMatchObject({ code: 0, posts: 1, err: '' });
  });

  it('G7: a Done close is never guarded', async () => {
    deferredTo('ACME-1');
    const r = await close('Done', '--no-version');
    expect(r).toMatchObject({ code: 0, posts: 1 });
    expect(r.out.join('\n')).not.toContain('LOST-DEFERRAL');
  });

  it('G8: --dry-run shows the refusal and sends nothing', async () => {
    deferredTo('ACME-1');
    const refused = await close('wont do', '--dry-run');
    expect(refused.code).toBe(4);
    expect(refused.err).toContain('LOST-DEFERRAL ACME-51 -> ACME-1 (wont do)');
    expect(nonReads()).toEqual([]);
    const rehomed = await close('wont do', '--dry-run', '--rehome-to', 'ACME-70');
    expect(rehomed.code).toBe(0);
    expect(rehomed.out).toContain('DRY-RUN ACME-1 → wont do: would transition');
    expect(nonReads()).toEqual([]);
  });

  it.each([
    ['--rehome-to', 'ACME-1'],
    ['--rehome-to', 'not a key'],
    ['--operator-waive', ''],
  ])('G9: bad %s %j is a usage error (exit 2) and nothing is sent', async (flag, value) => {
    deferredTo('ACME-1');
    const r = await close('wont do', flag, value);
    expect(r.code).toBe(2);
    expect(r.posts).toBe(0);
  });

  it('G11: a transition named Cancel that lands in Cancelled is guarded by its target status', async () => {
    deferredTo('ACME-1');
    const base = mockRequest.getMockImplementation()!;
    mockRequest.mockImplementation(async (method: string, path: string, body?: unknown) => {
      if (method === 'GET' && path.endsWith('/transitions')) return { transitions: [{ id: '9', name: 'Cancel', to: { name: 'Cancelled' } }] };
      return base(method, path, body);
    });
    await run('ACME-1', 'Cancel');
    expect(process.exitCode).toBe(4);
    expect(errs.join('\n')).toContain('LOST-DEFERRAL ACME-51 -> ACME-1 (Cancelled)');
    expect(posts()).toHaveLength(0);
  });

  it('G12: a transition named Closed that lands in a custom status is still guarded', async () => {
    deferredTo('ACME-1');
    const base = mockRequest.getMockImplementation()!;
    mockRequest.mockImplementation(async (method: string, path: string, body?: unknown) => {
      if (method === 'GET' && path.endsWith('/transitions')) return { transitions: [{ id: '9', name: 'Closed', to: { name: 'Abandoned' } }] };
      return base(method, path, body);
    });
    await run('ACME-1', 'Closed');
    expect(process.exitCode).toBe(4);
    expect(errs.join('\n')).toContain('LOST-DEFERRAL ACME-51 -> ACME-1 (Closed)');
    expect(posts()).toHaveLength(0);
  });

  it('G13: an empty TICK_TRACKER_MIRROR_DIR reads the default mirror, not nothing', async () => {
    vi.stubEnv('TICK_TRACKER_MIRROR_DIR', '');
    vi.stubEnv('HOME', join(emptyLedgerRoot, 'home'));
    const dir = join(emptyLedgerRoot, 'home', '.himmel', 'state', 'jira-mirror', 'ACME');
    mkdirSync(dir, { recursive: true });
    writeFileSync(join(dir, 'ACME-51.md'), '---\nkey: "ACME-51"\nstatus: "In Progress"\n---\n\n## Comments\ndeferred -> ACME-1\n');
    const r = await close('wont do');
    expect(r.code).toBe(4);
    expect(r.posts).toBe(0);
    expect(r.err).toContain('LOST-DEFERRAL ACME-51 -> ACME-1 (wont do)');
  });

  it('G10: --rehome-to on a close that is not unfulfilled is a usage error', async () => {
    const r = await close('Done', '--rehome-to', 'ACME-70');
    expect(r.code).toBe(2);
    expect(r.posts).toBe(0);
  });
});
