import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { Command } from 'commander';
import { readVersionWrites } from '../release/version-writes.js';
import { declare, operatorDecision, type Ctx, type JiraPort } from '../release/engine.js';

vi.mock('node:child_process', async (orig) => {
  const m = await orig<typeof import('node:child_process')>();
  const spawnSync = ((cmd: string, args?: readonly string[], opts?: object) =>
    cmd === 'bash' && String(args?.[0] ?? '').endsWith('/test-run-guard')
      ? { status: 0, signal: null, output: [], pid: 0, stdout: null, stderr: null }
      : m.spawnSync(cmd, args ?? [], opts ?? {})) as unknown as typeof m.spawnSync;
  return { ...m, spawnSync };
});

import {
  buildVersionCreateBody,
  buildFixVersionBody,
  listVersions,
  createVersion,
  releaseVersion,
  archiveVersion,
  editVersion,
  moveVersion,
  setFixVersion,
  assertVersionExists,
  earliestUnreleased,
  registerVersions,
} from './versions.js';

interface Call {
  method: string;
  url: string;
  body: unknown;
}

function stubJira(routes: Record<string, unknown>): Call[] {
  const calls: Call[] = [];
  vi.stubGlobal(
    'fetch',
    vi.fn(async (url: string, init: { method: string; body?: string }) => {
      const path = url.replace('https://x.atlassian.net/rest/api/3', '');
      calls.push({
        method: init.method,
        url: path,
        body: init.body ? JSON.parse(init.body) : undefined,
      });
      const hit = routes[`${init.method} ${path}`];
      if (hit === undefined) {
        return { ok: false, status: 404, text: async () => `no route ${init.method} ${path}` };
      }
      return {
        ok: true,
        status: 200,
        text: async () => (hit === '' ? '' : JSON.stringify(hit)),
      };
    }),
  );
  return calls;
}

const VERSIONS = [
  { id: '10001', name: 'v0.2.0', released: true, releaseDate: '2026-09-10' },
  { id: '10002', name: 'v1.0.0', released: false },
];

beforeEach(() => {
  process.env.JIRA_BASE_URL = 'https://x.atlassian.net';
  process.env.JIRA_PROJECT_KEY = 'ACME';
});
afterEach(() => vi.unstubAllGlobals());

describe('buildVersionCreateBody', () => {
  it('carries only name + project when no options are given', () => {
    expect(buildVersionCreateBody('ACME', 'v1.0.0', {})).toEqual({
      name: 'v1.0.0',
      project: 'ACME',
    });
  });

  it('maps description, release date and released', () => {
    expect(
      buildVersionCreateBody('ACME', 'v0.2.0', {
        description: 'stable',
        releaseDate: '2026-09-10',
        released: true,
      }),
    ).toEqual({
      name: 'v0.2.0',
      project: 'ACME',
      description: 'stable',
      releaseDate: '2026-09-10',
      released: true,
    });
  });

  it('rejects a release date that is not YYYY-MM-DD', () => {
    expect(() =>
      buildVersionCreateBody('ACME', 'v1.0.0', { releaseDate: '09/10/2026' }),
    ).toThrow(/YYYY-MM-DD/);
  });

  it('rejects a well-shaped date that is not a calendar day', () => {
    expect(() =>
      buildVersionCreateBody('ACME', 'v1.0.0', { startDate: '2026-02-30' }),
    ).toThrow(/YYYY-MM-DD/);
  });

  it('rejects a blank version name', () => {
    expect(() => buildVersionCreateBody('ACME', '  ', {})).toThrow(/name/);
  });
});

describe('buildFixVersionBody', () => {
  it('builds an add update by version name', () => {
    expect(buildFixVersionBody('add', 'v1.0.0')).toEqual({
      update: { fixVersions: [{ add: { name: 'v1.0.0' } }] },
    });
  });

  it('builds a remove update by version name', () => {
    expect(buildFixVersionBody('remove', 'v1.0.0')).toEqual({
      update: { fixVersions: [{ remove: { name: 'v1.0.0' } }] },
    });
  });
});

describe('listVersions', () => {
  it('GETs the project versions and prints name, released, releaseDate, archived', async () => {
    const calls = stubJira({ 'GET /project/ACME/versions': VERSIONS });
    const rows = await listVersions('ACME');
    expect(calls).toHaveLength(1);
    expect(rows).toEqual([
      'v0.2.0\ttrue\t2026-09-10\tfalse',
      'v1.0.0\tfalse\t\tfalse',
    ]);
  });
});

describe('createVersion', () => {
  it('POSTs /version with the built body', async () => {
    const calls = stubJira({ 'POST /version': { id: '10003', name: 'v1.0.0' } });
    const out = await createVersion('ACME', 'v1.0.0', { description: 'GA' });
    expect(calls[0]).toEqual({
      method: 'POST',
      url: '/version',
      body: { name: 'v1.0.0', project: 'ACME', description: 'GA' },
    });
    expect(out).toBe('Created version v1.0.0 (id 10003)');
  });
});

describe('releaseVersion', () => {
  it('resolves the id by name then PUTs released:true (+ date)', async () => {
    const calls = stubJira({
      'GET /project/ACME/versions': VERSIONS,
      'PUT /version/10002': {},
    });
    const out = await releaseVersion('ACME', 'v1.0.0', '2026-09-22');
    expect(calls[1]).toEqual({
      method: 'PUT',
      url: '/version/10002',
      body: { released: true, releaseDate: '2026-09-22' },
    });
    expect(out).toBe('Released version v1.0.0');
  });

  it('omits releaseDate when --date is not given', async () => {
    const calls = stubJira({
      'GET /project/ACME/versions': VERSIONS,
      'PUT /version/10002': {},
    });
    await releaseVersion('ACME', 'v1.0.0');
    expect(calls[1].body).toEqual({ released: true });
  });

  it('throws when the version name does not exist', async () => {
    stubJira({ 'GET /project/ACME/versions': VERSIONS });
    await expect(releaseVersion('ACME', 'v9.9.9')).rejects.toThrow(/no version named "v9.9.9"/);
  });
});

describe('setFixVersion', () => {
  it('PUTs the add update on the issue', async () => {
    const calls = stubJira({
      'PUT /issue/ACME-374': '',
      'GET /issue/ACME-374?fields=fixVersions': { fields: { fixVersions: [{ name: 'v1.0.0' }] } },
    });
    const out = await setFixVersion('ACME-374', 'add', 'v1.0.0');
    expect(calls).toEqual([
      {
        method: 'PUT',
        url: '/issue/ACME-374',
        body: { update: { fixVersions: [{ add: { name: 'v1.0.0' } }] } },
      },
      { method: 'GET', url: '/issue/ACME-374?fields=fixVersions', body: undefined },
    ]);
    expect(out).toBe('ACME-374 fixVersion +v1.0.0');
  });

  it('PUTs the remove update on the issue', async () => {
    const calls = stubJira({
      'PUT /issue/ACME-374': '',
      'GET /issue/ACME-374?fields=fixVersions': { fields: { fixVersions: [] } },
    });
    const out = await setFixVersion('ACME-374', 'remove', 'v1.0.0');
    expect(calls[0].body).toEqual({ update: { fixVersions: [{ remove: { name: 'v1.0.0' } }] } });
    expect(out).toBe('ACME-374 fixVersion -v1.0.0');
  });

  it('fails when the read-back carries no fixVersions list', async () => {
    stubJira({
      'PUT /issue/ACME-374': '',
      'GET /issue/ACME-374?fields=fixVersions': { fields: {} },
    });
    await expect(setFixVersion('ACME-374', 'remove', 'v1.0.0')).rejects.toThrow(/was not changed/);
  });
});

describe('setFixVersion names its writer', () => {
  let dir: string;
  let journal: string;

  function wire(): void {
    let put = false;
    vi.stubGlobal('fetch', vi.fn(async (url: string, init: { method?: string } = {}) => {
      const path = url.replace('https://x.atlassian.net/rest/api/3', '');
      const reply = (body: unknown) => ({ ok: true, status: 200, text: async () => JSON.stringify(body) });
      if ((init.method ?? 'GET') === 'PUT') { put = true; return { ok: true, status: 204, text: async () => '' }; }
      if (path.startsWith('/issue/ACME-374/changelog')) {
        return reply({ total: put ? 1 : 0, maxResults: 100, values: put ? [{ id: '500', created: 't', items: [{ field: 'Fix Version', fromString: null, toString: 'v1.0.0' }] }] : [] });
      }
      return reply({ fields: { fixVersions: put ? [{ name: 'v1.0.0' }] : [] } });
    }));
  }

  beforeEach(() => {
    dir = mkdtempSync(join(tmpdir(), 'versions-writer-'));
    journal = join(dir, 'version-writes.jsonl');
    vi.stubEnv('JIRA_EMAIL', 'u@example.com');
    vi.stubEnv('JIRA_API_TOKEN', 'not-a-real-token');
    vi.stubEnv('HIMMEL_VERSION_WRITES', journal);
    vi.stubEnv('HIMMEL_VERSION_WRITER', '');
  });
  afterEach(() => {
    vi.unstubAllEnvs();
    rmSync(dir, { recursive: true, force: true });
  });

  it('a named writer reaches the journal row', async () => {
    wire();
    await setFixVersion('ACME-374', 'add', 'v1.0.0', 'transition-stamp');
    expect(readVersionWrites(journal).map((r) => r.mechanism)).toEqual(['transition-stamp']);
  });

  it('a caller that names none stays hand', async () => {
    wire();
    await setFixVersion('ACME-374', 'add', 'v1.0.0');
    expect(readVersionWrites(journal).map((r) => r.mechanism)).toEqual(['hand']);
  });
});

describe('fix-version --remove and the leave check', () => {
  let dir: string;
  const releaseCtx = (): Ctx => ({ release: 'R1', dir: join(dir, 'release', 'R1'), keyPath: join(dir, 'keys', 'R1.key'), env: {},
    now: () => new Date('2026-11-23T10:00:00.000Z'), jira: {} as JiraPort, mirrorRoot: null });

  beforeEach(() => {
    dir = mkdtempSync(join(tmpdir(), 'versions-leave-'));
    vi.stubEnv('HIMMEL_RELEASE_STATE_DIR', join(dir, 'release'));
    vi.stubEnv('HIMMEL_RELEASE_KEY_DIR', join(dir, 'keys'));
    vi.stubEnv('HIMMEL_VERSION_WRITES', '');
    vi.stubEnv('HIMMEL_VERSION_WRITER', '');
    vi.stubEnv('HOME', join(dir, 'home'));
    mkdirSync(join(dir, 'home', '.himmel', 'state', 'jira-mirror'), { recursive: true });
    writeFileSync(join(dir, 'home', '.himmel', 'state', 'jira-mirror', 'ACME.versions.tsv'), 'v1.0.0\tfalse\t\tfalse\nv1.0.1\tfalse\t\tfalse\n');
    declare(releaseCtx(), { project: 'ACME', versions: ['v1.0.0', 'v1.0.1'], decision: '1', verbatim: 'R1 = v1.0.0 + v1.0.1', mode: 'observe' });
  });
  afterEach(() => {
    vi.unstubAllEnvs();
    rmSync(dir, { recursive: true, force: true });
  });

  function wire(start: string[]): { held: () => string[]; puts: () => number } {
    let held = [...start];
    let puts = 0;
    vi.stubGlobal('fetch', vi.fn(async (_url: string, init: { method?: string; body?: string } = {}) => {
      if ((init.method ?? 'GET') === 'PUT') {
        puts++;
        for (const op of (JSON.parse(String(init.body)) as { update: { fixVersions: Array<{ remove?: { name: string } }> } }).update.fixVersions) {
          held = held.filter((v) => v !== op.remove?.name);
        }
        return { ok: true, status: 204, text: async () => '' };
      }
      return { ok: true, status: 200, text: async () => JSON.stringify({ fields: { fixVersions: held.map((name) => ({ name })) } }) };
    }));
    return { held: () => held, puts: () => puts };
  }

  async function cli(...args: string[]): Promise<void> {
    const p = new Command();
    p.exitOverride();
    registerVersions(p);
    await p.parseAsync(['node', 'jira', ...args]);
  }

  it('is refused without --by, before any PUT', async () => {
    const t = wire(['v1.0.0']);
    await expect(cli('fix-version', 'ACME-374', '--remove', 'v1.0.0')).rejects.toThrow(/open version v1\.0\.0 with no operator record/);
    expect(t.puts()).toBe(0);
    expect(t.held()).toEqual(['v1.0.0']);
  });

  it('passes with --by naming the covering operator record', async () => {
    const t = wire(['v1.0.0']);
    const o = operatorDecision(releaseCtx(), { decision: '2', keys: ['ACME-374'], op: 'remove', from_v: 'v1.0.0', to_v: null, verbatim: 'x' });
    vi.spyOn(console, 'log').mockImplementation(() => {});
    await cli('fix-version', 'ACME-374', '--remove', 'v1.0.0', '--by', o.id);
    expect(t.puts()).toBe(1);
    expect(t.held()).toEqual([]);
  });
});

describe('12509-V1: fix-version --add files its arrival request', () => {
  let dir: string;
  const releaseCtx = (): Ctx => ({ release: 'R1', dir: join(dir, 'release', 'R1'), keyPath: join(dir, 'keys', 'R1.key'), env: {},
    now: () => new Date('2026-11-23T10:00:00.000Z'), jira: {} as JiraPort, mirrorRoot: null });
  const requests = () => {
    try {
      return readFileSync(join(dir, 'release', 'R1', 'requests.jsonl'), 'utf8').split('\n').filter(Boolean).map((l) => JSON.parse(l) as Record<string, unknown>);
    } catch (e) {
      if ((e as NodeJS.ErrnoException).code === 'ENOENT') return [];
      throw e;
    }
  };
  let errs: string[];

  beforeEach(() => {
    dir = mkdtempSync(join(tmpdir(), 'versions-arrive-'));
    errs = [];
    vi.stubEnv('HIMMEL_RELEASE_STATE_DIR', join(dir, 'release'));
    vi.stubEnv('HIMMEL_RELEASE_KEY_DIR', join(dir, 'keys'));
    vi.stubEnv('HIMMEL_VERSION_WRITES', '');
    vi.stubEnv('HIMMEL_VERSION_WRITER', '');
    vi.stubEnv('HIMMEL_RELEASE_MANAGER', '');
    vi.stubEnv('HIMMEL_ADMISSIONS_LEDGER', join(dir, 'adm.jsonl'));
    vi.stubEnv('HOME', join(dir, 'home'));
    mkdirSync(join(dir, 'home', '.himmel', 'state', 'jira-mirror'), { recursive: true });
    writeFileSync(join(dir, 'home', '.himmel', 'state', 'jira-mirror', 'ACME.versions.tsv'), 'v1.0.0\tfalse\t\tfalse\nv1.0.1\tfalse\t\tfalse\n');
    declare(releaseCtx(), { project: 'ACME', versions: ['v1.0.0', 'v1.0.1'], decision: '1', verbatim: 'R1 = v1.0.0 + v1.0.1', mode: 'observe' });
    vi.spyOn(console, 'log').mockImplementation(() => {});
    vi.spyOn(console, 'error').mockImplementation((s: unknown) => { errs.push(String(s)); });
    vi.spyOn(process, 'exit').mockImplementation(((c?: number) => { throw new Error(`exit ${c}`); }) as never);
  });
  afterEach(() => {
    vi.unstubAllEnvs();
    rmSync(dir, { recursive: true, force: true });
  });

  function wire(start: string[]): { held: () => string[] } {
    let held = [...start];
    vi.stubGlobal('fetch', vi.fn(async (url: string, init: { method?: string; body?: string } = {}) => {
      if ((init.method ?? 'GET') === 'PUT') {
        for (const op of (JSON.parse(String(init.body)) as { update: { fixVersions: Array<{ add?: { name: string } }> } }).update.fixVersions) {
          if (op.add) held = [...new Set([...held, op.add.name])];
        }
        return { ok: true, status: 204, text: async () => '' };
      }
      if (url.includes('/versions')) return { ok: true, status: 200, text: async () => JSON.stringify([{ id: '1', name: 'v1.0.0', released: false }, { id: '2', name: 'v1.0.1', released: false }]) };
      return { ok: true, status: 200, text: async () => JSON.stringify({ fields: { status: { name: 'To Do' }, labels: [], fixVersions: held.map((name) => ({ name })) } }) };
    }));
    return { held: () => held };
  }

  async function cli(...args: string[]): Promise<void> {
    const p = new Command();
    p.exitOverride();
    registerVersions(p);
    await p.parseAsync(['node', 'jira', ...args]);
  }

  it('fix-version ACME-1 --add v1.0.0 files one open INTAKE from arrive and prints ARRIVAL-QUEUED', async () => {
    wire([]);
    await cli('fix-version', 'ACME-1', '--add', 'v1.0.0');
    expect(requests()).toEqual([expect.objectContaining({
      verb: 'INTAKE', key: 'ACME-1', from_v: null, to_v: 'v1.0.0', from: 'arrive', state: 'open',
      evidence: expect.objectContaining({ rule: 'placement', mechanism: 'hand' }),
    })]);
    expect(errs.join('\n')).toMatch(/ARRIVAL-QUEUED ACME-1 v1\.0\.0 Q-R1-/);
  });

  it('the same command on a key whose read-back already held the version files too: the re-run the ARRIVAL-UNFILED line prints', async () => {
    wire(['v1.0.0']);
    await cli('fix-version', 'ACME-1', '--add', 'v1.0.0');
    expect(requests()).toEqual([expect.objectContaining({ key: 'ACME-1', to_v: 'v1.0.0', from: 'arrive', state: 'open' })]);
  });

  it('a machine writer names its mechanism', async () => {
    vi.stubEnv('HIMMEL_VERSION_WRITER', 'sync-versions');
    wire([]);
    await cli('fix-version', 'ACME-1', '--add', 'v1.0.0');
    expect(requests()[0]).toMatchObject({ evidence: expect.objectContaining({ mechanism: 'sync-versions' }) });
  });

  it('with filing made to throw it prints ARRIVAL-UNFILED on stderr, names the re-run, and exits 0', async () => {
    const t = wire([]);
    vi.stubEnv('HIMMEL_RELEASE_MANAGER', '1');
    await cli('fix-version', 'ACME-1', '--add', 'v1.0.0');
    expect(t.held()).toEqual(['v1.0.0']);
    expect(errs.join('\n')).toMatch(/ARRIVAL-UNFILED ACME-1 v1\.0\.0: .*re-run: jira fix-version ACME-1 --add v1\.0\.0/);
    expect(vi.mocked(process.exit)).not.toHaveBeenCalled();
    expect(requests()).toEqual([]);
  });

  it('--remove files nothing', async () => {
    wire(['v1.0.0']);
    vi.stubEnv('HIMMEL_RELEASE_MANAGER', '');
    const o = operatorDecision(releaseCtx(), { decision: '2', keys: ['ACME-1'], op: 'remove', from_v: 'v1.0.0', to_v: null, verbatim: 'x' });
    vi.stubGlobal('fetch', vi.fn(async (_u: string, init: { method?: string } = {}) => ({ ok: true, status: (init.method ?? 'GET') === 'PUT' ? 204 : 200, text: async () => (init.method === 'PUT' ? '' : JSON.stringify({ fields: { fixVersions: [] } })) })));
    await cli('fix-version', 'ACME-1', '--remove', 'v1.0.0', '--by', o.id);
    expect(requests()).toEqual([]);
  });
});

describe('earliestUnreleased', () => {
  const v = (name: string, extra: { released?: boolean; archived?: boolean } = {}) => ({ name, ...extra });

  it('skips released versions and returns the first unreleased one', () => {
    expect(earliestUnreleased([v('v1.0.0', { released: true }), v('v1.0.1', { released: true }), v('v1.0.2'), v('v1.0.3')])).toBe('v1.0.2');
  });

  it('skips archived versions', () => {
    expect(earliestUnreleased([v('v1.0.1', { archived: true }), v('v1.0.2')])).toBe('v1.0.2');
  });

  it('returns undefined when every version is released or archived, or there are none', () => {
    expect(earliestUnreleased([v('v1.0.0', { released: true }), v('v1.0.1', { archived: true })])).toBeUndefined();
    expect(earliestUnreleased([])).toBeUndefined();
  });
});

describe('assertVersionExists', () => {
  it('resolves silently when the version exists', async () => {
    stubJira({ 'GET /project/ACME/versions': VERSIONS });
    await expect(assertVersionExists('ACME', 'v1.0.0')).resolves.toBeUndefined();
  });

  it('throws naming the project when the version does not exist', async () => {
    stubJira({ 'GET /project/ACME/versions': VERSIONS });
    await expect(assertVersionExists('ACME', 'v9.9.9')).rejects.toThrow(
      /no version named "v9\.9\.9" in project ACME/,
    );
  });
});

describe('start date + version-edit', () => {
  it('carries startDate on create and validates it', () => {
    expect(buildVersionCreateBody('ACME', 'v1.0.1', { startDate: '2026-10-05', releaseDate: '2026-10-08' })).toEqual({
      name: 'v1.0.1',
      project: 'ACME',
      startDate: '2026-10-05',
      releaseDate: '2026-10-08',
    });
    expect(() => buildVersionCreateBody('ACME', 'v1.0.0', { startDate: '5 Oct' })).toThrow(/--start-date/);
  });

  it('PUTs only the given fields on the named version', async () => {
    const calls = stubJira({ 'GET /project/ACME/versions': VERSIONS, 'PUT /version/10002': {} });
    const out = await editVersion('ACME', 'v1.0.0', { startDate: '2026-10-01', releaseDate: '2026-10-04' });
    expect(calls[1]).toEqual({
      method: 'PUT',
      url: '/version/10002',
      body: { startDate: '2026-10-01', releaseDate: '2026-10-04' },
    });
    expect(out).toBe('Edited version v1.0.0');
  });

  it('refuses an empty edit and an unknown version', async () => {
    stubJira({ 'GET /project/ACME/versions': VERSIONS });
    await expect(editVersion('ACME', 'v1.0.0', {})).rejects.toThrow(/nothing to edit/);
    await expect(editVersion('ACME', 'v9', { description: 'x' })).rejects.toThrow(/no version named "v9"/);
  });
});

describe('version-move', () => {
  const MOVABLE = [
    { id: '10001', name: 'v1.0.1', self: 'https://x.atlassian.net/rest/api/3/version/10001' },
    { id: '10002', name: 'v1.0.1b', self: 'https://x.atlassian.net/rest/api/3/version/10002' },
  ];

  it('POSTs the other version self URL as `after` on the resolved id', async () => {
    const calls = stubJira({ 'GET /project/ACME/versions': MOVABLE, 'POST /version/10002/move': {} });
    const anchor = 'v1.0.1';
    const out = await moveVersion('ACME', 'v1.0.1b', { after: anchor });
    expect(calls[1]).toEqual({
      method: 'POST',
      url: '/version/10002/move',
      body: { after: 'https://x.atlassian.net/rest/api/3/version/10001' },
    });
    expect(out).toBe(`Moved version v1.0.1b after ${anchor}`);
  });

  it('POSTs `position` for --position First|Last', async () => {
    const calls = stubJira({ 'GET /project/ACME/versions': MOVABLE, 'POST /version/10002/move': {} });
    const out = await moveVersion('ACME', 'v1.0.1b', { position: 'First' });
    expect(calls[1]).toEqual({ method: 'POST', url: '/version/10002/move', body: { position: 'First' } });
    expect(out).toBe('Moved version v1.0.1b to First');
  });

  it('refuses unknown names, a bad position, and zero or two targets', async () => {
    const calls = stubJira({ 'GET /project/ACME/versions': MOVABLE });
    await expect(moveVersion('ACME', 'v9', { after: 'v1.0.1' })).rejects.toThrow(/no version named "v9"/);
    await expect(moveVersion('ACME', 'v1.0.1b', { after: 'v9' })).rejects.toThrow(/no version named "v9"/);
    await expect(moveVersion('ACME', 'v1.0.1b', { position: 'Middle' })).rejects.toThrow(/--position/);
    await expect(moveVersion('ACME', 'v1.0.1b', {})).rejects.toThrow(/exactly one/);
    await expect(moveVersion('ACME', 'v1.0.1b', { after: 'v1.0.1', position: 'Last' })).rejects.toThrow(/exactly one/);
    expect(calls.every((c) => c.method === 'GET')).toBe(true);
  });
});

describe('version-archive', () => {
  it('archives an empty version: counts, then PUT archived:true', async () => {
    const calls = stubJira({
      'GET /project/ACME/versions': VERSIONS,
      'GET /version/10002/relatedIssueCounts': { issuesFixedCount: 0, issuesAffectedCount: 0 },
      'PUT /version/10002': {},
    });
    const out = await archiveVersion('ACME', 'v1.0.0', {});
    expect(calls[2]).toEqual({ method: 'PUT', url: '/version/10002', body: { archived: true } });
    expect(out).toBe('Archived version v1.0.0');
  });

  it('refuses a version that still has issues and names the count', async () => {
    const calls = stubJira({
      'GET /project/ACME/versions': VERSIONS,
      'GET /version/10002/relatedIssueCounts': { issuesFixedCount: 3, issuesAffectedCount: 0 },
      'PUT /version/10002': {},
    });
    await expect(archiveVersion('ACME', 'v1.0.0', {})).rejects.toThrow(/3 fix-version.*--force/);
    expect(calls.some((c) => c.method === 'PUT')).toBe(false);
  });

  it('also refuses when only affects-version issues remain', async () => {
    const calls = stubJira({
      'GET /project/ACME/versions': VERSIONS,
      'GET /version/10002/relatedIssueCounts': { issuesFixedCount: 0, issuesAffectedCount: 2 },
      'PUT /version/10002': {},
    });
    await expect(archiveVersion('ACME', 'v1.0.0', {})).rejects.toThrow(/2 affects-version.*--force/);
    expect(calls.some((c) => c.method === 'PUT')).toBe(false);
  });

  it('--force archives despite issues and skips the count lookup', async () => {
    const calls = stubJira({
      'GET /project/ACME/versions': VERSIONS,
      'PUT /version/10002': {},
    });
    await archiveVersion('ACME', 'v1.0.0', { force: true });
    expect(calls.map((c) => `${c.method} ${c.url}`)).toEqual([
      'GET /project/ACME/versions',
      'PUT /version/10002',
    ]);
  });

  it('--unarchive PUTs archived:false with no issue check', async () => {
    const calls = stubJira({
      'GET /project/ACME/versions': VERSIONS,
      'PUT /version/10001': {},
    });
    const out = await archiveVersion('ACME', 'v0.2.0', { unarchive: true });
    expect(calls[1]).toEqual({ method: 'PUT', url: '/version/10001', body: { archived: false } });
    expect(out).toBe('Unarchived version v0.2.0');
  });

  it('throws when the version name does not exist', async () => {
    stubJira({ 'GET /project/ACME/versions': VERSIONS });
    await expect(archiveVersion('ACME', 'v9.9.9', {})).rejects.toThrow(/no version named "v9.9.9"/);
  });
});
