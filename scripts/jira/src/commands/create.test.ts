vi.mock('../backlog.js', () => ({ placeBacklog: vi.fn() }));
import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest';
import { Command } from 'commander';
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const proj = vi.hoisted(() => ({ key: 'ACME' }));
const mockUpload = vi.hoisted(() => vi.fn(async () => ({})));
const notArrival = (r: object): boolean => (r as { from?: string }).from !== 'arrive';
vi.mock('../client.js', () => ({
  request: vi.fn(async () => ({ key: 'ACME-1' })),
  uploadAttachment: mockUpload,
  projectKey: () => proj.key,
}));
vi.mock('../breadcrumb.js', () => ({ writeJiraBreadcrumb: vi.fn() }));
const ancestry = vi.hoisted(() => ({ procRoot: undefined as string | undefined }));
vi.mock('../release/fence-ancestry.js', async (orig) => {
  const m = await orig<typeof import('../release/fence-ancestry.js')>();
  const procRoot = mkdtempSync(join(tmpdir(), 'jira-test-proc-'));
  const uid = process.getuid?.() ?? 0;
  for (const [pid, ppid, u] of [[300, 200, uid], [200, 1, uid], [1, 0, 0]] as const) {
    mkdirSync(join(procRoot, String(pid), 'ns'), { recursive: true });
    writeFileSync(join(procRoot, String(pid), 'status'), `Name:\tx\nPPid:\t${ppid}\nUid:\t${u}\t${u}\t${u}\t${u}\nNSpid:\t${pid}\n`);
    if (pid !== 1) writeFileSync(join(procRoot, String(pid), 'environ'), 'PATH=/usr/bin\0');
  }
  writeFileSync(join(procRoot, '300', 'cmdline'), 'node\0vitest\0');
  symlinkSync('pid:[4026531836]', join(procRoot, '300', 'ns', 'pid'));
  symlinkSync('user:[4026531837]', join(procRoot, '300', 'ns', 'user'));
  symlinkSync('300', join(procRoot, 'self'));
  const hostNsPath = join(procRoot, 'host-ns');
  writeFileSync(hostNsPath, 'pid:[4026531836] user:[4026531837]\n');
  const walk: typeof m.walk = (o = {}) => {
    const base: typeof o = o.procRoot === undefined && o.hostNsPath === undefined ? { ...o, procRoot, hostNsPath, platform: 'linux' } : o;
    return m.walk({ ...base, execArgv: base.execArgv ?? [], env: base.env ?? {} });
  };
  return { ...m, walk, ancestorValue: (name: string) => (ancestry.procRoot === undefined ? null : m.ancestorValue(name, { procRoot: ancestry.procRoot })) };
});

import { resolveTitle, registerCreate, agentDetailOf, agentDetailOfAdf, pathsIn, bridgePointer, topicTerms, topicOverlap } from './create.js';
import { ctxFor, registerRelease } from './release.js';
import { declare } from '../release/engine.js';
import { request } from '../client.js';
import { PLAIN_BLOCK_TEMPLATE } from '../plain-block.js';
import { SECTORS, resetSectorCache } from './sector.js';

const PLAIN = PLAIN_BLOCK_TEMPLATE.replace(/<[^>\n]*>/g, 'filled')
  .replace('## Proof\nfilled', '## Proof\nfilled\nRepro: reproduced — a.sh exits 1');

const mockRequest = request as unknown as ReturnType<typeof vi.fn>;

let baseRoot: string;
beforeEach(async () => {
  proj.key = 'ACME';
  baseRoot = mkdtempSync(join(tmpdir(), 'create-base-'));
  vi.stubEnv('HIMMEL_RELEASE_STATE_DIR', join(baseRoot, 'state'));
  vi.stubEnv('HIMMEL_RELEASE_KEY_DIR', join(baseRoot, 'keys'));
  vi.stubEnv('HIMMEL_RELEASE_MANAGER', '');
  vi.stubEnv('CLAUDECODE', '');
  vi.stubEnv('HIMMEL_CONSOLE_LEG', '');
  vi.stubEnv('HIMMEL_ADMISSIONS_LEDGER', join(baseRoot, 'adm.jsonl'));
  vi.stubEnv('HIMMEL_TOPIC_LEDGER', join(baseRoot, 'topic-check.jsonl'));
  vi.stubEnv('JIRA_BASE_URL', 'http://127.0.0.1:9');
  vi.stubEnv('JIRA_ALLOW_HOST', '127.0.0.1:9');
  writeFileSync(join(baseRoot, 'verbatim.txt'), 'R1 = v1.1.3\n');
  const p = new Command();
  p.exitOverride();
  registerRelease(p);
  await p.parseAsync(['node', 'jira', 'release', 'operator', 'declare', 'R1', '--versions', 'v1.1.3', '--decision', '214', '--verbatim-file', join(baseRoot, 'verbatim.txt')]);
});
afterEach(() => {
  rmSync(baseRoot, { recursive: true, force: true });
});

const HOME = ['--sector', 'Ship loop', '--parent', 'ACME-9'];

const freezeBase = async (): Promise<void> => {
  const p = new Command();
  p.exitOverride();
  registerRelease(p);
  await p.parseAsync(['node', 'jira', 'release', 'operator', 'freeze', 'R1', '--version', 'v1.1.3', '--keys', 'ACME-1', '--decision', '104', '--verbatim-file', join(baseRoot, 'verbatim.txt')]);
};

describe('create — resolveTitle', () => {
  it('accepts --title', () => {
    expect(resolveTitle({ title: 'From title' })).toBe('From title');
  });

  it('accepts --summary as an alias for --title', () => {
    expect(resolveTitle({ summary: 'From summary' })).toBe('From summary');
  });

  it('prefers --title when both --title and --summary are given', () => {
    expect(resolveTitle({ title: 'Title wins', summary: 'Summary loses' })).toBe(
      'Title wins',
    );
  });

  it('throws when neither --title nor --summary is given', () => {
    expect(() => resolveTitle({})).toThrow(/--title.*--summary/);
  });
});

describe('create — command wiring (--summary → POST /issue payload)', () => {
  beforeEach(() => {
    vi.clearAllMocks();
    vi.spyOn(console, 'log').mockImplementation(() => {});
    vi.spyOn(console, 'error').mockImplementation(() => {});
    mockRequest.mockResolvedValue({ key: 'ACME-1' });
  });

  it('parses --summary and wires it into the POST /issue summary field', async () => {
    const p = new Command();
    p.exitOverride();
    registerCreate(p);
    await p.parseAsync([
      'node',
      'jira',
      'create',
      '--desc',
      PLAIN,
      '--type',
      'Task',
      '--backlog', '--proposed-version', 'backlog', '--why', 'filed by the test',
      '--summary',
      'From CLI summary',
      ...HOME,
    ]);
    expect(mockRequest).toHaveBeenCalledTimes(1);
    const [method, path, body] = mockRequest.mock.calls[0] as [
      string,
      string,
      { fields: { summary: string; issuetype: { name: string } } },
    ];
    expect(method).toBe('POST');
    expect(path).toBe('/issue');
    expect(body.fields.summary).toBe('From CLI summary');
    expect(body.fields.issuetype.name).toBe('Task');
  });

  it('lets --title win over --summary through the parsed command', async () => {
    const p = new Command();
    p.exitOverride();
    registerCreate(p);
    await p.parseAsync([
      'node',
      'jira',
      'create',
      '--desc',
      PLAIN,
      '--type',
      'Task',
      '--backlog', '--proposed-version', 'backlog', '--why', 'filed by the test',
      '--summary',
      'summary loses',
      '--title',
      'title wins',
      ...HOME,
    ]);
    expect(mockRequest).toHaveBeenCalledTimes(1);
    const [, , body] = mockRequest.mock.calls.find((c) => c[0] === 'POST') as [
      string,
      string,
      { fields: { summary: string } },
    ];
    expect(body.fields.summary).toBe('title wins');
  });
});

describe('create — Bug default fixVersion wiring', () => {
  beforeEach(() => {
    vi.clearAllMocks();
    vi.spyOn(console, 'log').mockImplementation(() => {});
    vi.spyOn(console, 'error').mockImplementation(() => {});
    mockRequest.mockResolvedValue({ key: 'ACME-1', issues: [] });
  });

  async function createFields(args: string[]) {
    const p = new Command();
    p.exitOverride();
    registerCreate(p);
    await p.parseAsync(['node', 'jira', 'create', '--title', 'the console loses a worker', '--desc', PLAIN, ...HOME, ...args]);
    const [, , body] = mockRequest.mock.calls.find((c) => c[0] === 'POST') as [
      string,
      string,
      { fields: { fixVersions?: { name: string }[] } },
    ];
    return body.fields;
  }

  const VERSIONS = [
    { id: '1', name: 'v1.0.0', released: true },
    { id: '2', name: 'v1.0.1', released: true },
    { id: '3', name: 'v1.0.2', released: false },
  ];
  const withVersions = (versions: unknown) =>
    mockRequest.mockImplementation(async (method: string, path: string) =>
      method === 'GET' && !path.startsWith('/search/jql') ? versions : { key: 'ACME-1', issues: [] },
    );
  const postedFields = () => {
    const call = mockRequest.mock.calls.find((c) => c[0] === 'POST');
    return (call?.[2] as { fields: { fixVersions?: { name: string }[] } }).fields;
  };

  it('defaults a Bug filed with --gate receipt to the earliest unreleased version and says so', async () => {
    withVersions(VERSIONS);
    await createFields(['--type', 'Bug', '--gate', 'receipt']);
    expect(postedFields().fixVersions).toEqual([{ name: 'v1.0.2' }]);
    expect(console.error).toHaveBeenCalledWith(expect.stringMatching(/defaults to fixVersion v1\.0\.2/));
  });

  const postWriter = () => mockRequest.mock.calls.find((c) => c[0] === 'POST' && c[1] === '/issue')?.[3];

  it('bug default names create-bug-default', async () => {
    withVersions(VERSIONS);
    await createFields(['--type', 'Bug', '--gate', 'receipt']);
    expect(postWriter()).toBe('create-bug-default');
  });

  it('explicit --fix-version is hand', async () => {
    withVersions(VERSIONS);
    await createFields(['--type', 'Bug', '--fix-version', 'v1.0.0']);
    expect(postWriter()).toBeUndefined();
  });

  it('lets an explicit --fix-version win over the default', async () => {
    withVersions(VERSIONS);
    await createFields(['--type', 'Bug', '--fix-version', 'v1.0.0']);
    expect(postedFields().fixVersions).toEqual([{ name: 'v1.0.0' }]);
  });

  it('files with no fixVersion and a warning when no unreleased version can be found', async () => {
    withVersions([{ id: '1', name: 'v1.0.0', released: true }]);
    await createFields(['--type', 'Bug', '--gate', 'receipt']);
    expect(postedFields().fixVersions).toBeUndefined();
    expect(console.error).toHaveBeenCalledWith(expect.stringMatching(/no unreleased version.*no fixVersion/));
  });

  it('files with no fixVersion and a warning when the project version list is empty', async () => {
    withVersions([]);
    await createFields(['--type', 'Bug', '--gate', 'receipt']);
    expect(postedFields().fixVersions).toBeUndefined();
    expect(console.error).toHaveBeenCalledWith(expect.stringMatching(/no unreleased version.*no fixVersion/));
  });

  it.each([
    ['HTTP 503', new Error('HTTP 503: Service Unavailable private-proxy-body'), /could not read versions.*HTTP 503/],
    ['connection failure', new Error('cannot reach example.atlassian.net: connection refused'), /could not read versions.*connection refused/],
  ])('refuses to create when the versions read fails with %s and sends no POST', async (_label, err, causePattern) => {
    mockRequest.mockImplementation(async (method: string, path: string) => {
      if (method === 'GET' && path.endsWith('/versions')) throw err;
      return { key: 'ACME-1', issues: [] };
    });
    const p = new Command();
    p.exitOverride();
    registerCreate(p);
    let caught = '';
    try {
      await p.parseAsync(['node', 'jira', 'create', '--title', 'the console loses a worker', '--desc', PLAIN, ...HOME, '--type', 'Bug', '--gate', 'receipt']);
    } catch (e) {
      caught = (e as Error).message;
    }
    expect(caught).toMatch(causePattern);
    expect(caught).not.toContain('private-proxy-body');
    expect(mockRequest.mock.calls.some((c) => c[0] === 'POST')).toBe(false);
    expect(console.error).not.toHaveBeenCalledWith(expect.stringMatching(/no unreleased version.*no fixVersion/));
  });

  it('sets no fixVersion on a Task', async () => {
    withVersions(VERSIONS);
    const fields = await createFields(['--type', 'Task', '--backlog', '--proposed-version', 'backlog', '--why', 'filed by the test']);
    expect(fields.fixVersions).toBeUndefined();
  });
});

describe('create --fix-version', () => {
  beforeEach(() => {
    vi.clearAllMocks();
    vi.spyOn(console, 'log').mockImplementation(() => {});
    vi.spyOn(console, 'error').mockImplementation(() => {});
  });
  afterEach(() => {
    vi.useRealTimers();
  });

  it('validates against the project versions then sets fixVersions', async () => {
    vi.useFakeTimers({ toFake: ['Date'] });
    vi.setSystemTime(new Date('2026-09-20T12:00:00'));
    mockRequest.mockImplementation(async (method: string) =>
      method === 'GET' ? [{ id: '1', name: 'v1.0.0' }] : { key: 'ACME-1' },
    );
    const p = new Command();
    p.exitOverride();
    registerCreate(p);
    await p.parseAsync([
      'node',
      'jira',
      'create',
      '--desc',
      PLAIN,
      '--type',
      'Task',
      '--title',
      't',
      '--fix-version',
      'v1.0.0',
      ...HOME,
    ]);
    const postCall = mockRequest.mock.calls.find((c) => c[0] === 'POST');
    expect((postCall?.[2] as { fields: { fixVersions?: unknown } }).fields.fixVersions).toEqual([
      { name: 'v1.0.0' },
    ]);
  });

  it('rejects an unknown --fix-version naming the project, without ever POSTing', async () => {
    vi.useFakeTimers({ toFake: ['Date'] });
    vi.setSystemTime(new Date('2026-09-20T12:00:00'));
    mockRequest.mockImplementation(async (method: string) =>
      method === 'GET' ? [{ id: '1', name: 'v1.0.0' }] : { key: 'ACME-1' },
    );
    const p = new Command();
    p.exitOverride();
    registerCreate(p);
    await expect(
      p.parseAsync([
        'node',
        'jira',
        'create',
        '--desc',
        PLAIN,
        '--type',
        'Task',
        '--title',
        't',
        '--fix-version',
        'v9.9.9',
        ...HOME,
      ]),
    ).rejects.toThrow(/no version named "v9\.9\.9" in project ACME/);
    expect(mockRequest.mock.calls.some((c) => c[0] === 'POST')).toBe(false);
  });
});

describe('create — plain block rule', () => {
  beforeEach(() => {
    vi.clearAllMocks();
    vi.spyOn(console, 'log').mockImplementation(() => {});
    vi.spyOn(console, 'error').mockImplementation(() => {});
    vi.spyOn(process, 'exit').mockImplementation(((c?: number) => {
      throw new Error(`exit ${c}`);
    }) as never);
    mockRequest.mockResolvedValue({ key: 'ACME-1', issues: [] });
  });

  async function run(args: string[]) {
    const p = new Command();
    p.exitOverride();
    registerCreate(p);
    await p.parseAsync(['node', 'jira', 'create', '--title', 't', ...args]);
  }
  const posted = () => mockRequest.mock.calls.some((c) => c[0] === 'POST');

  it('refuses a Task whose body has no plain block, names what is missing and prints the template', async () => {
    await expect(run(['--type', 'Task', '--desc', 'just agent notes'])).rejects.toThrow(/exit 1/);
    expect(posted()).toBe(false);
    const msg = (console.error as unknown as ReturnType<typeof vi.fn>).mock.calls.flat().join('\n');
    expect(msg).toMatch(/missing "## Impact"/);
    expect(msg).toContain('## Agent detail');
  });

  it('refuses a Task with every section but no DoD, naming DoD', async () => {
    const noDod = PLAIN.replace(/## DoD\n[^\n]*\n\n/, '');
    await expect(run(['--type', 'Task', '--desc', noDod])).rejects.toThrow(/exit 1/);
    expect(posted()).toBe(false);
    const msg = (console.error as unknown as ReturnType<typeof vi.fn>).mock.calls.flat().join('\n');
    expect(msg).toMatch(/missing "## DoD"/);
  });

  it('refuses a Task whose sections are only the skeleton placeholders', async () => {
    await expect(run(['--type', 'Task', '--desc', PLAIN_BLOCK_TEMPLATE])).rejects.toThrow(/exit 1/);
    expect(posted()).toBe(false);
    const msg = (console.error as unknown as ReturnType<typeof vi.fn>).mock.calls.flat().join('\n');
    expect(msg).toMatch(/"## Plan" holds only a placeholder.*"## DoD" holds only a placeholder.*"## Proof" holds only a placeholder/s);
  });

  it('warns, and still files, a Task whose title breaks the template', async () => {
    await run(['--type', 'Task', '--backlog', '--proposed-version', 'backlog', '--why', 'filed by the test', '--title', 'feat(jira): add a thing', '--desc', PLAIN, ...HOME]);
    expect(posted()).toBe(true);
    expect(console.error).toHaveBeenCalledWith(expect.stringMatching(/warning: title.*commit prefix/s));
  });

  it('does not warn about the title of a fitting Task', async () => {
    await run(['--type', 'Task', '--backlog', '--proposed-version', 'backlog', '--why', 'filed by the test', '--title', 'Ship loop: merge waits for the signed GO', '--desc', PLAIN, ...HOME]);
    expect(posted()).toBe(true);
    expect(console.error).not.toHaveBeenCalledWith(expect.stringMatching(/warning: title/));
  });

  it('refuses a body-less Task', async () => {
    await expect(run(['--type', 'Task'])).rejects.toThrow(/exit 1/);
    expect(posted()).toBe(false);
  });

  it('refuses a block with an empty Impact section', async () => {
    const empty = PLAIN.replace(/## Impact\n[^\n]*\n/, '## Impact\n');
    await expect(run(['--type', 'Story', '--desc', empty])).rejects.toThrow(/exit 1/);
    expect(posted()).toBe(false);
  });

  it('accepts a body that carries the full block', async () => {
    await run(['--type', 'Task', '--backlog', '--proposed-version', 'backlog', '--why', 'filed by the test', '--desc', PLAIN, ...HOME]);
    expect(posted()).toBe(true);
  });

  it('--skeleton prints the six-heading body to fill and creates nothing', async () => {
    const p = new Command();
    p.exitOverride();
    registerCreate(p);
    await p.parseAsync(['node', 'jira', 'create', '--type', 'Task', '--skeleton']);
    expect(console.log).toHaveBeenCalledWith(PLAIN_BLOCK_TEMPLATE);
    expect(mockRequest).not.toHaveBeenCalled();
  });

  it('only warns for an Epic with no body, and still files it', async () => {
    await run(['--type', 'Epic']);
    expect(posted()).toBe(true);
    expect(console.error).toHaveBeenCalledWith(expect.stringMatching(/warning.*Impact.*Epic is exempt/s));
  });

  it('only warns for an Epic that lacks Plan and DoD', async () => {
    const noPlanDod = PLAIN.replace(/## Plan\n[^\n]*\n\n## DoD\n[^\n]*\n\n/, '');
    await run(['--type', 'Epic', '--desc', noPlanDod]);
    expect(posted()).toBe(true);
    expect(console.error).toHaveBeenCalledWith(expect.stringMatching(/warning.*Plan.*DoD.*Epic is exempt/s));
  });

  it('refuses a pre-built --adf-file with no plain block', async () => {
    const { writeFileSync, mkdtempSync } = await import('node:fs');
    const { join } = await import('node:path');
    const { tmpdir } = await import('node:os');
    const f = join(mkdtempSync(join(tmpdir(), 'adf-')), 'b.json');
    writeFileSync(
      f,
      JSON.stringify({ type: 'doc', version: 1, content: [{ type: 'paragraph', content: [{ type: 'text', text: 'x' }] }] }),
    );
    await expect(run(['--type', 'Task', '--adf-file', f])).rejects.toThrow(/exit 1/);
    expect(posted()).toBe(false);
  });
});

describe('create — Sector and home rule', () => {
  beforeEach(() => {
    vi.clearAllMocks();
    resetSectorCache();
    process.env.JIRA_SECTOR_FIELD = 'customfield_10212';
    vi.spyOn(console, 'log').mockImplementation(() => {});
    vi.spyOn(console, 'error').mockImplementation(() => {});
    vi.spyOn(process, 'exit').mockImplementation(((c?: number) => {
      throw new Error(`exit ${c}`);
    }) as never);
    mockRequest.mockImplementation(async (_m: string, path: string) => {
      if (path.split('?')[0].endsWith('/context')) return { values: [{ id: '1' }] };
      if (path.includes('/option')) return { values: SECTORS.map((value) => ({ value })) };
      return { key: 'ACME-1' };
    });
  });
  afterEach(() => {
    delete process.env.JIRA_SECTOR_FIELD;
  });

  async function run(args: string[]) {
    const p = new Command();
    p.exitOverride();
    registerCreate(p);
    await p.parseAsync(['node', 'jira', 'create', '--title', 't', '--desc', PLAIN, ...args]);
  }
  const posted = () => mockRequest.mock.calls.find((c) => c[0] === 'POST');
  const errText = () => (console.error as unknown as ReturnType<typeof vi.fn>).mock.calls.flat().join('\n');

  it('refuses a Task with no Sector, naming the field, the valid options and the opt-out', async () => {
    await expect(run(['--type', 'Task', '--backlog', '--proposed-version', 'backlog', '--why', 'filed by the test', '--parent', 'ACME-9'])).rejects.toThrow(/exit 1/);
    expect(posted()).toBeUndefined();
    expect(errText()).toMatch(/no Sector.*--sector.*Ship loop.*sector setup --opt-out/s);
  });

  const FILE = ['--type', 'Task', '--backlog', '--proposed-version', 'backlog', '--why', 'filed by the test', '--parent', 'ACME-9'];

  it('files a Task titled "Visibility: x" with no --sector under the Sector Visibility', async () => {
    const p = new Command();
    p.exitOverride();
    registerCreate(p);
    await p.parseAsync(['node', 'jira', 'create', '--title', 'Visibility: x', '--desc', PLAIN, ...FILE]);
    const body = posted()![2] as { fields: Record<string, unknown> };
    expect(body.fields['customfield_10212']).toEqual({ value: 'Visibility' });
  });

  it('refuses a Task whose title prefix names no live Sector, listing the options', async () => {
    const p = new Command();
    p.exitOverride();
    registerCreate(p);
    await expect(
      p.parseAsync(['node', 'jira', 'create', '--title', 'Billing: x', '--desc', PLAIN, ...FILE]),
    ).rejects.toThrow(/exit 1/);
    expect(posted()).toBeUndefined();
    expect(errText()).toMatch(/refused.*"Billing:".*not a Sector.*Ship loop/s);
  });

  it('with JIRA_SECTOR_FIELD unset, files a Task without --sector and sends no Sector field', async () => {
    delete process.env.JIRA_SECTOR_FIELD;
    await run(['--type', 'Task', '--backlog', '--proposed-version', 'backlog', '--why', 'filed by the test', '--parent', 'ACME-9']);
    const body = posted()![2] as { fields: Record<string, unknown> };
    expect(Object.keys(body.fields).filter((k) => k.startsWith('customfield_'))).toEqual([]);
    expect(mockRequest.mock.calls.some((c) => String(c[1]).startsWith('/field/'))).toBe(false);
  });

  it('with JIRA_SECTOR_FIELD=none, behaves as unset; an explicit --sector is ignored with a warning', async () => {
    process.env.JIRA_SECTOR_FIELD = 'none';
    await run(['--type', 'Task', '--backlog', '--proposed-version', 'backlog', '--why', 'filed by the test', '--sector', 'Ship loop', '--parent', 'ACME-9']);
    const body = posted()![2] as { fields: Record<string, unknown> };
    expect(body.fields['customfield_10212']).toBeUndefined();
    expect(errText()).toMatch(/--sector ignored.*sector setup/);
  });

  it('with the field unset, still refuses a Task with neither --parent nor the standalone label', async () => {
    delete process.env.JIRA_SECTOR_FIELD;
    await expect(run(['--type', 'Task', '--backlog', '--proposed-version', 'backlog', '--why', 'filed by the test'])).rejects.toThrow(/exit 1/);
    expect(posted()).toBeUndefined();
    expect(errText()).toMatch(/--parent.*--labels standalone/s);
  });

  it('accepts an option that exists only in the live list, not in the default set', async () => {
    mockRequest.mockImplementation(async (_m: string, path: string) => {
      if (path.split('?')[0].endsWith('/context')) return { values: [{ id: '1' }] };
      if (path.includes('/option')) return { values: [{ value: 'Billing' }] };
      return { key: 'ACME-1' };
    });
    await run(['--type', 'Task', '--backlog', '--proposed-version', 'backlog', '--why', 'filed by the test', '--sector', 'billing', '--parent', 'ACME-9']);
    const body = posted()![2] as { fields: Record<string, unknown> };
    expect(body.fields['customfield_10212']).toEqual({ value: 'Billing' });
  });

  it('refuses a Task with a Sector but neither --parent nor the standalone label', async () => {
    await expect(run(['--type', 'Task', '--backlog', '--proposed-version', 'backlog', '--why', 'filed by the test', '--sector', 'Ship loop'])).rejects.toThrow(/exit 1/);
    expect(posted()).toBeUndefined();
    expect(errText()).toMatch(/--parent.*--labels standalone/s);
  });

  it('creates with a Sector and --parent, writing the Sector field', async () => {
    await run(['--type', 'Task', '--backlog', '--proposed-version', 'backlog', '--why', 'filed by the test', '--sector', 'ship loop', '--parent', 'ACME-9']);
    const body = posted()![2] as { fields: Record<string, unknown> };
    expect(body.fields['customfield_10212']).toEqual({ value: 'Ship loop' });
    expect(body.fields['parent']).toEqual({ key: 'ACME-9' });
  });

  it('creates with a Sector and the standalone label', async () => {
    await run(['--type', 'Task', '--backlog', '--proposed-version', 'backlog', '--why', 'filed by the test', '--sector', 'Ship loop', '--labels', 'standalone']);
    expect(posted()).toBeDefined();
  });

  it('only warns for an Epic with neither, and still files it', async () => {
    await run(['--type', 'Epic']);
    expect(posted()).toBeDefined();
    expect(errText()).toMatch(/warning.*Sector.*Epic is exempt/s);
  });

  it('refuses an unknown --sector before posting', async () => {
    await expect(run(['--type', 'Task', '--sector', 'Bogus', '--parent', 'ACME-9'])).rejects.toThrow(
      /Unknown sector 'Bogus'/,
    );
    expect(posted()).toBeUndefined();
  });
});

describe('create --residual-of', () => {
  type Opts = { parentLabels?: string[]; open?: number; budgetDesc?: string; dup?: string; noVersion?: boolean; parentVersion?: string };
  let searches: string[];
  const play = (o: Opts = {}) => {
    searches = [];
    mockRequest.mockImplementation(async (method: string, path: string) => {
      if (method === 'GET' && path.startsWith('/issue/ACME-50')) {
        return { fields: { labels: o.parentLabels ?? [], fixVersions: o.parentVersion ? [{ name: o.parentVersion }] : [] } };
      }
      if (method === 'GET' && path.endsWith('/versions')) {
        return o.noVersion
          ? []
          : [{ name: 'v1.1.3', released: false, description: o.budgetDesc }, { name: 'v1.1.4', released: false }];
      }
      if (method === 'GET' && /linkedIssues|summary ~|text ~/.test(decodeURIComponent(path))) return { issues: [] };
      if (method === 'GET' && path.startsWith('/search/jql')) {
        const jql = decodeURIComponent(path);
        searches.push(jql);
        if (jql.includes('area-')) return { issues: o.dup ? [{ key: o.dup }] : [] };
        return { issues: Array.from({ length: o.open ?? 0 }, (_, i) => ({ key: `ACME-${900 + i}`,
          fields: { labels: ['residual', 'fu-hardening'], status: { name: 'In Progress', statusCategory: { key: 'indeterminate' } } } })) };
      }
      return { key: 'ACME-77' };
    });
  };
  const file = async (...args: string[]) => {
    const p = new Command();
    p.exitOverride();
    registerCreate(p);
    await p.parseAsync(['node', 'jira', 'create', '--type', 'Task', '--title', 'a residual with a real title', '--desc', PLAIN, ...HOME, ...args]);
  };
  const created = () => {
    const c = mockRequest.mock.calls.find((x) => x[0] === 'POST' && x[1] === '/issue');
    return c ? (c[2] as { fields: Record<string, unknown> }).fields : undefined;
  };
  const RES = ['--residual-of', 'ACME-50', '--class', 'shell-quoting'];

  beforeEach(() => {
    proj.key = 'BETA';
    vi.clearAllMocks();
    vi.spyOn(console, 'log').mockImplementation(() => {});
    vi.spyOn(console, 'error').mockImplementation(() => {});
  });

  const linked = () => mockRequest.mock.calls.some((c) => c[0] === 'POST' && c[1] === '/issueLink'
    && JSON.stringify(c[2]).includes('ACME-50') && JSON.stringify(c[2]).includes('ACME-77'));

  it('DoD b: a polish residual files with its parent link, no override and no refusal', async () => {
    play();
    await file(...RES, '--fu-class', 'polish');
    const f = created()!;
    expect(f['labels']).toEqual(expect.arrayContaining(['residual', 'fu-polish']));
    expect(f['labels']).not.toContain('fu-override');
    expect(linked()).toBe(true);
  });

  it('I4: --fu-class without --residual-of is refused before any request', async () => {
    play();
    const cases: Array<[string[], string]> = [
      [['--fu-class', 'polish'], '--fu-class'],
      [['--fu-why', 'no-check'], '--fu-why'],
      [['--fu-override', 'decision-762'], '--fu-override'],
      [['--follow-up-of', 'ACME-50', '--fu-class', 'polish'], '--fu-class'],
    ];
    for (const [args, flag] of cases) {
      await expect(file(...args)).rejects.toThrow(`--fu-class/--fu-why/--fu-override apply only with --residual-of (got ${flag})`);
    }
    expect(mockRequest).not.toHaveBeenCalled();
  });

  it('DoD b: a polish residual files with a gate and with an area too', async () => {
    play();
    await file(...RES, '--fu-class', 'polish', '--gate', 'receipt');
    expect(created()).toBeDefined();
    vi.clearAllMocks();
    play();
    await file(...RES, '--fu-class', 'polish', '--area', 'cr scripts');
    expect(created()).toBeDefined();
  });

  it('DoD b: a hardening residual with no override files with its parent link and no override label', async () => {
    play();
    await file(...RES, '--fu-class', 'hardening', '--fu-why', 'no-check');
    const f = created()!;
    expect(f['labels']).toEqual(expect.arrayContaining(['residual', 'fu-hardening', 'fu-why-no-check']));
    expect(f['labels']).not.toContain('fu-override');
    expect(JSON.stringify(f['description'])).not.toContain('fu-override');
    expect(linked()).toBe(true);
  });

  it('DoD 2: a hardening residual with an unnamed override is refused too', async () => {
    play();
    for (const bad of ['', 'x', 'decision 762', 'because', 'because-i-said-so', 'decision-abc', 'decision-762x', 'judge-1', 'DU-j3603', 'du-j3603-4']) {
      await expect(file(...RES, '--fu-class', 'hardening', '--fu-why', 'no-check', '--fu-override', bad)).rejects.toThrow(/--fu-override/);
    }
    expect(created()).toBeUndefined();
  });

  it.each(['decision-762', 'DU-j3603-4'])('DoD 2: a hardening residual with override %s files and prints the override into the ticket', async (id) => {
    play();
    await file(...RES, '--fu-class', 'hardening', '--fu-why', 'no-check', '--fu-override', id);
    const f = created()!;
    expect(f['labels']).toEqual(expect.arrayContaining(['residual', 'fu-hardening', 'fu-why-no-check', 'fu-override']));
    expect(JSON.stringify(f['description'])).toContain(`fu-override: ${id}`);
  });

  it('DoD 3: an escape residual files as before, and --fu-override does not apply to it', async () => {
    play();
    await file(...RES, '--fu-class', 'escape');
    const f = created()!;
    expect(f['labels']).toEqual(expect.arrayContaining(['residual', 'fu-escape']));
    expect(f['labels']).not.toContain('fu-override');
    expect(JSON.stringify(f['description'])).not.toContain('fu-override');
    vi.clearAllMocks();
    play();
    await expect(file(...RES, '--fu-class', 'escape', '--fu-override', 'decision-762')).rejects.toThrow(/--fu-override applies only to --fu-class hardening/);
    expect(created()).toBeUndefined();
  });

  it.each([14, 15, 40])('RED b: an escape stays in the current version when it already holds %i open residuals, and stamps affectsVersion', async (open) => {
    play({ open });
    await file(...RES, '--fu-class', 'escape');
    const f = created()!;
    expect(f['fixVersions']).toEqual([{ name: 'v1.1.3' }]);
    expect(f['versions']).toEqual([{ name: 'v1.1.3' }]);
    expect(f['labels']).not.toContain('residual-displaced');
    expect(searches.some((q) => q.includes('labels = residual AND statusCategory'))).toBe(false);
  });

  const HARD = ['--fu-class', 'hardening', '--fu-why', 'no-check', '--fu-override', 'decision-762'];

  it.each([14, 15, 16])('RED b: hardening placed in next stays there with %i open residuals', async (open) => {
    play({ open });
    await file(...RES, ...HARD, '--priority', 'High');
    expect(created()!['fixVersions']).toEqual([{ name: 'v1.1.4' }]);
    expect(created()!['labels']).not.toContain('residual-displaced');
  });

  it('RED b: a residual-budget:N line in the version description no longer moves a residual out of its version', async () => {
    play({ open: 3, budgetDesc: 'sprint goal\nresidual-budget:3', parentVersion: 'v1.1.3' });
    await file(...RES, ...HARD);
    expect(created()!['fixVersions']).toEqual([{ name: 'v1.1.3' }]);
    expect(created()!['labels']).not.toContain('residual-displaced');
  });

  it('depth 2 or more goes to the backlog even for an escape', async () => {
    play({ parentLabels: ['residual-depth-1'] });
    await file(...RES, '--fu-class', 'escape');
    const f = created()!;
    expect(f['labels']).toContain('residual-depth-2');
    expect(f['fixVersions']).toBeUndefined();
  });

  it('an open residual with the same class and area gets a comment and a link, not a ticket', async () => {
    play({ dup: 'ACME-31' });
    await file(...RES, ...HARD, '--area', 'cr scripts');
    expect(created()).toBeUndefined();
    const posts = mockRequest.mock.calls.filter((x) => x[0] === 'POST').map((x) => x[1]);
    expect(posts).toEqual(['/issue/ACME-31/comment', '/issueLink']);
    const comment = mockRequest.mock.calls.find((x) => x[1] === '/issue/ACME-31/comment');
    expect(JSON.stringify(comment![2])).toContain('filled');
    expect(searches.join('\n')).toMatch(/class-shell-quoting.*area-cr-scripts/s);
  });

  it('a new residual is linked to its parent', async () => {
    play();
    await file(...RES, '--fu-class', 'escape');
    const link = mockRequest.mock.calls.find((x) => x[0] === 'POST' && x[1] === '/issueLink');
    expect(JSON.stringify(link![2])).toMatch(/ACME-77.*ACME-50|ACME-50.*ACME-77/s);
  });

  it('a failed parent link still names the created key and exits non-zero', async () => {
    play();
    const base = mockRequest.getMockImplementation()!;
    mockRequest.mockImplementation(async (m: string, path: string, b?: unknown) => {
      if (path === '/issueLink') throw new Error('link boom');
      return base(m, path, b);
    });
    const exit = vi.spyOn(process, 'exit').mockImplementation((() => {
      throw new Error('exit');
    }) as never);
    await expect(file(...RES, '--fu-class', 'escape')).rejects.toThrow('exit');
    expect(exit).toHaveBeenCalledWith(1);
    const err = (console.error as unknown as ReturnType<typeof vi.fn>).mock.calls.map((c) => String(c[0])).join('\n');
    expect(err).toMatch(/ACME-77 but linking to ACME-50 failed: link boom/);
    exit.mockRestore();
  });

  it('the duplicate search leaves out the parent itself', async () => {
    play();
    await file(...RES, ...HARD, '--area', 'cr scripts');
    expect(searches.find((j) => j.includes('area-'))).toMatch(/key != "?ACME-50"?/);
  });

  it.each([0, 1, 2])('files a classless residual at parent depth %i without class labels or class-area deduplication', async (depth) => {
    play({ parentLabels: depth ? [`residual-depth-${depth}`] : [], dup: 'ACME-31' });
    await file('--residual-of', 'ACME-50', '--fu-class', 'escape', '--area', 'cr scripts',
      '--desc', `${PLAIN}\nclass: unclassified`);
    const f = created()!;
    expect(f['labels']).toEqual(['residual', 'fu-escape', 'area-cr-scripts', `residual-depth-${depth + 1}`]);
    expect(f['versions']).toEqual([{ name: 'v1.1.3' }]);
    expect(f['fixVersions']).toEqual(depth === 0 ? [{ name: 'v1.1.3' }] : undefined);
    expect(JSON.stringify(f['description'])).toContain('class: unclassified');
    expect(searches.some((q) => q.includes('area-'))).toBe(false);
  });

  it('refuses a missing --fu-class, an empty --class, an unknown fu-class, and an explicit --fix-version', async () => {
    play();
    await expect(file('--residual-of', 'ACME-50', '--class', 'x')).rejects.toThrow(/--fu-class/);
    await expect(file('--residual-of', 'ACME-50', '--fu-class', 'polish', '--class', '')).rejects.toThrow(/--class/);
    await expect(file(...RES, '--fu-class', 'nit')).rejects.toThrow(/polish, escape, hardening/);
    await expect(file(...RES, '--fu-class', 'escape', '--fix-version', 'v1.1.3')).rejects.toThrow(/--fix-version/);
    expect(created()).toBeUndefined();
  });
});

describe('create --residual-of placement', () => {
  type Ticket = { done?: boolean; version?: string };
  type Opts = { frozen?: boolean; nextFrozen?: boolean; noNext?: boolean; parentLabels?: string[]; parent?: Ticket; target?: Ticket; open?: number };
  let dir: string;
  const saved: Record<string, string | undefined> = {};
  const ENV = ['HANDOVER_DIR', 'HIMMEL_ADMISSIONS_LEDGER', 'HIMMEL_CONSOLE', 'HIMMEL_CONSOLE_NAME'];
  const issue = (t: Ticket = {}, labels: string[] = []) => ({
    fields: {
      labels,
      project: { key: 'ACME' },
      status: { statusCategory: { key: t.done ? 'done' : 'indeterminate' } },
      fixVersions: t.version ? [{ name: t.version }] : [],
    },
  });
  const play = (o: Opts = {}) =>
    mockRequest.mockImplementation(async (method: string, path: string) => {
      if (method === 'GET' && path.endsWith('/versions')) {
        return [
          { name: 'v1.1.3', released: false, description: o.frozen ? 'frozen: 2026-10-20' : '' },
          ...(o.noNext ? [] : [{ name: 'v1.1.4', released: false, description: o.nextFrozen ? 'frozen: 2026-10-21' : '' }]),
        ];
      }
      if (method === 'GET' && /linkedIssues|summary ~|text ~/.test(decodeURIComponent(path))) return { issues: [] };
      if (method === 'GET' && path.startsWith('/search/jql')) {
        return { issues: Array.from({ length: o.open ?? 0 }, (_, i) => ({ key: `ACME-${900 + i}`,
          fields: { labels: ['residual', 'fu-hardening'], status: { name: 'In Progress', statusCategory: { key: 'indeterminate' } } } })) };
      }
      if (method === 'GET' && path.startsWith('/issue/ACME-50')) return issue(o.parent, o.parentLabels);
      if (method === 'GET' && path.startsWith('/issue/ACME-60')) return issue(o.target);
      return { key: 'ACME-77' };
    });
  const file = async (...args: string[]) => {
    const p = new Command();
    p.exitOverride();
    registerCreate(p);
    await p.parseAsync(['node', 'jira', 'create', '--type', 'Task', '--title', 'a residual with a real title', '--desc', PLAIN, ...HOME,
      '--residual-of', 'ACME-50', '--class', 'c', ...args]);
  };
  const created = () => {
    const c = mockRequest.mock.calls.find((x) => x[0] === 'POST' && x[1] === '/issue');
    return c ? (c[2] as { fields: Record<string, unknown> }).fields : undefined;
  };
  const lands = () => (created()!['fixVersions'] as { name: string }[] | undefined)?.map((v) => v.name);
  const WHY = ['--fu-why', 'no-check', '--fu-override', 'decision-762'];
  const HARD = ['--fu-class', 'hardening', ...WHY];

  beforeEach(() => {
    proj.key = 'BETA';
    vi.clearAllMocks();
    vi.spyOn(console, 'log').mockImplementation(() => {});
    vi.spyOn(console, 'error').mockImplementation(() => {});
    for (const k of ENV) saved[k] = process.env[k];
    for (const k of ENV) delete process.env[k];
    dir = mkdtempSync(join(tmpdir(), 'placement-'));
    process.env['HANDOVER_DIR'] = dir;
  });
  afterEach(() => {
    for (const k of ENV) {
      if (saved[k] === undefined) delete process.env[k];
      else process.env[k] = saved[k];
    }
    rmSync(dir, { recursive: true, force: true });
  });

  it('row a: depth 2 goes to the backlog even with a gate', async () => {
    play({ parentLabels: ['residual-depth-1'] });
    await file('--fu-class', 'escape', '--gate', 'receipt');
    expect(lands()).toBeUndefined();
  });

  it('row b: polish files with a gate and a frozen current, with no override', async () => {
    play({ frozen: true });
    await file('--fu-class', 'polish', '--gate', 'receipt');
    expect(created()!['labels']).toEqual(expect.arrayContaining(['residual', 'fu-polish']));
  });

  it('row c: --gate receipt files into the frozen current and records the admission', async () => {
    play({ frozen: true });
    await file(...HARD, '--gate', 'receipt');
    expect(lands()).toEqual(['v1.1.3']);
    expect(readFileSync(join(dir, 'admissions-ledger.jsonl'), 'utf8')).toContain('"gate":"receipt"');
  });

  it('row c: --gate regression on a residual is only a proposal, which a project no release names refuses', async () => {
    play({ frozen: true });
    const exit = vi.spyOn(process, 'exit').mockImplementation((() => {
      throw new Error('exit');
    }) as never);
    await expect(file(...HARD, '--gate', 'regression')).rejects.toThrow('exit');
    expect(created()).toBeUndefined();
    expect((console.error as unknown as ReturnType<typeof vi.fn>).mock.calls.map((c) => String(c[0])).join('\n')).toMatch(/--gate must:<ref>/);
    exit.mockRestore();
  });

  it('RED 8729: a residual refused for no declared release names declaring a release and not --fix-version', async () => {
    play({ frozen: true });
    const exit = vi.spyOn(process, 'exit').mockImplementation((() => {
      throw new Error('exit');
    }) as never);
    await expect(file(...HARD, '--gate', 'regression')).rejects.toThrow('exit');
    expect(created()).toBeUndefined();
    const msg = (console.error as unknown as ReturnType<typeof vi.fn>).mock.calls.map((c) => String(c[0])).join('\n');
    expect(msg).toMatch(/jira release operator declare/);
    expect(msg).not.toMatch(/--fix-version/);
    exit.mockRestore();
  });

  it('row d: an escape files into the unfrozen current', async () => {
    play();
    await file('--fu-class', 'escape');
    expect(lands()).toEqual(['v1.1.3']);
  });

  it('row d: an escape against the frozen current goes to next and does not throw', async () => {
    play({ frozen: true });
    await file('--fu-class', 'escape');
    expect(lands()).toEqual(['v1.1.4']);
    expect(created()!['versions']).toEqual([{ name: 'v1.1.3' }]);
  });

  it('row d: an escape goes to the backlog when next is frozen or missing', async () => {
    play({ frozen: true, nextFrozen: true });
    await file('--fu-class', 'escape');
    expect(lands()).toBeUndefined();
    vi.clearAllMocks();
    play({ frozen: true, noNext: true });
    await file('--fu-class', 'escape');
    expect(lands()).toBeUndefined();
  });

  it('row e: hardening whose open parent is in the unfrozen current files there', async () => {
    play({ parent: { version: 'v1.1.3' } });
    await file(...HARD);
    expect(lands()).toEqual(['v1.1.3']);
  });

  it('row e: hardening whose open parent is in the frozen current goes to next', async () => {
    play({ frozen: true, parent: { version: 'v1.1.3' } });
    await file(...HARD);
    expect(lands()).toEqual(['v1.1.4']);
  });

  it('row e: hardening that blocks an open ticket in an unfrozen version files into that version', async () => {
    play({ target: { version: 'v1.1.4' } });
    await file(...HARD, '--blocks', 'ACME-60');
    expect(lands()).toEqual(['v1.1.4']);
  });

  it('row e: hardening that blocks an open ticket in the frozen current goes to next and does not throw', async () => {
    play({ frozen: true, target: { version: 'v1.1.3' } });
    await file(...HARD, '--blocks', 'ACME-60');
    expect(lands()).toEqual(['v1.1.4']);
  });

  it('10.5 (2): a Done parent is no chain: hardening at Medium goes to the backlog, at High to next', async () => {
    play({ parent: { version: 'v1.1.3', done: true } });
    await file(...HARD);
    expect(lands()).toBeUndefined();
    vi.clearAllMocks();
    play({ parent: { version: 'v1.1.3', done: true } });
    await file(...HARD, '--priority', 'High');
    expect(lands()).toEqual(['v1.1.4']);
  });

  it.each(['High', 'Highest'])('row f: unchained hardening at %s goes to next', async (priority) => {
    play({ frozen: true });
    await file(...HARD, '--priority', priority);
    expect(lands()).toEqual(['v1.1.4']);
  });

  it('row g: unchained hardening at Medium goes to the backlog', async () => {
    play();
    await file(...HARD, '--priority', 'Medium');
    expect(lands()).toBeUndefined();
  });

  it('stamps fu-<class> on every residual and fu-why-<code> on hardening only', async () => {
    play();
    await file('--fu-class', 'escape');
    expect(created()!['labels']).toContain('fu-escape');
    expect(created()!['labels']).not.toEqual(expect.arrayContaining([expect.stringMatching(/^fu-why-/)]));
    vi.clearAllMocks();
    play();
    await file('--fu-class', 'hardening', '--fu-why', 'silent-rot', '--fu-override', 'decision-762');
    expect(created()!['labels']).toEqual(expect.arrayContaining(['fu-hardening', 'fu-why-silent-rot']));
  });

  it('refuses hardening without --fu-why, an unknown code, and --fu-why on another class, filing nothing', async () => {
    play();
    await expect(file('--fu-class', 'hardening')).rejects.toThrow(/--fu-why/);
    await expect(file('--fu-class', 'hardening', '--fu-why', 'nit')).rejects.toThrow(/unseen-failure/);
    await expect(file('--fu-class', 'escape', '--fu-why', 'no-check')).rejects.toThrow(/--fu-why/);
    expect(created()).toBeUndefined();
  });
});

describe('create --residual-of in a version holding many open residuals', () => {
  const residual = (key: string, labels = ['residual', 'fu-hardening'], status = 'To Do', priority = 'Medium') => ({
    key,
    fields: { labels, status: { name: status, statusCategory: { key: status === 'To Do' ? 'new' : status === 'Done' ? 'done' : 'indeterminate' } },
      project: { key: 'ACME' }, priority: { name: priority }, created: '2026-10-01T00:00:00.000Z', fixVersions: [{ name: 'v1.1.3' }],
      issuelinks: [] as { type: { name: string }; outwardIssue?: { key: string }; inwardIssue?: { key: string } }[] },
  });
  let residents: ReturnType<typeof residual>[];
  let parent: ReturnType<typeof residual>;
  let dir: string;
  const saved: Record<string, string | undefined> = {};
  const env = ['HANDOVER_DIR', 'HIMMEL_ADMISSIONS_LEDGER'];
  const created = () => mockRequest.mock.calls.find((c) => c[0] === 'POST' && c[1] === '/issue')?.[2].fields;
  const writes = () => mockRequest.mock.calls.filter((c) => c[0] !== 'GET').map((c) => c[0] + ' ' + c[1]);
  const file = async (...args: string[]) => {
    const p = new Command();
    p.exitOverride();
    registerCreate(p);
    await p.parseAsync(['node', 'jira', 'create', '--type', 'Task', '--title', 'a newcomer residual', '--desc', PLAIN,
      ...HOME, '--residual-of', 'ACME-50', ...args]);
  };
  beforeEach(() => {
    proj.key = 'BETA';
    vi.clearAllMocks();
    vi.spyOn(console, 'log').mockImplementation(() => {});
    vi.spyOn(console, 'error').mockImplementation(() => {});
    for (const k of env) { saved[k] = process.env[k]; delete process.env[k]; }
    dir = mkdtempSync(join(tmpdir(), 'many-residents-'));
    process.env.HANDOVER_DIR = dir;
    writeFileSync(join(dir, 'admissions-ledger.jsonl'), '');
    parent = residual('ACME-50', [], 'In Progress');
    residents = Array.from({ length: 40 }, (_, i) => residual('ACME-' + (900 + i)));
    mockRequest.mockImplementation(async (method: string, path: string) => {
      if (method !== 'GET') return { key: 'ACME-77' };
      if (path.endsWith('/versions')) return [{ name: 'v1.1.3', released: false }, { name: 'v1.1.4', released: false }];
      if (path.startsWith('/issue/ACME-50')) return parent;
      const found = residents.find((i) => path.startsWith('/issue/' + i.key + '?'));
      if (found) return found;
      if (/linkedIssues|summary ~|text ~/.test(decodeURIComponent(path))) return { issues: [] };
      if (path.startsWith('/search/jql')) return { issues: residents };
      throw new Error('unexpected read ' + path);
    });
  });
  afterEach(() => {
    for (const k of env) {
      if (saved[k] === undefined) delete process.env[k];
      else process.env[k] = saved[k];
    }
    rmSync(dir, { recursive: true, force: true });
  });

  const writerOf = (method: string, path: string) => mockRequest.mock.calls.find((c) => c[0] === method && c[1] === path)?.[3];

  it('a residual filed into a version with no residents names create-residual', async () => {
    residents = [];
    await file('--fu-class', 'escape');
    expect(created().fixVersions).toEqual([{ name: 'v1.1.3' }]);
    expect(writerOf('POST', '/issue')).toBe('create-residual');
  });

  it('12509-C4: a residual filed into v1.1.3 files one create-residual arrival request in the same command', async () => {
    residents = [];
    const state = join(dir, 'state');
    vi.stubEnv('HIMMEL_RELEASE_STATE_DIR', state);
    vi.stubEnv('HIMMEL_RELEASE_KEY_DIR', join(dir, 'keys'));
    try {
      declare(ctxFor('R1'), { project: 'ACME', versions: ['v1.1.3', 'v1.1.4'], decision: '214', verbatim: 'R1 = v1.1.3', mode: 'observe' });
      await file('--fu-class', 'escape');
      expect(created().fixVersions).toEqual([{ name: 'v1.1.3' }]);
      const rows = readFileSync(join(state, 'R1', 'requests.jsonl'), 'utf8').split('\n').filter(Boolean).map((l) => JSON.parse(l) as Record<string, unknown>);
      expect(rows).toEqual([expect.objectContaining({
        verb: 'INTAKE', key: 'ACME-77', to_v: 'v1.1.3', from: 'arrive', state: 'open',
        evidence: expect.objectContaining({ rule: 'placement', mechanism: 'create-residual' }),
      })]);
    } finally {
      vi.stubEnv('HIMMEL_RELEASE_STATE_DIR', join(baseRoot, 'state'));
      vi.stubEnv('HIMMEL_RELEASE_KEY_DIR', join(baseRoot, 'keys'));
    }
  });

  it.each(['--blocks', '--split-from'])('refuses, writing nothing, when %s names a target in another version than the blocker', async (relation) => {
    const other = residual('OTHER-1');
    other.fields.project.key = 'OTHER';
    other.fields.fixVersions = [{ name: 'v2.0.0' }];
    const play = mockRequest.getMockImplementation()!;
    mockRequest.mockImplementation(async (method: string, path: string) => {
      if (method === 'GET' && path.startsWith('/issue/OTHER-1?')) return other;
      if (method === 'GET' && path === '/project/OTHER/versions') return [{ name: 'v2.0.0', released: false }];
      return play(method, path);
    });
    await expect(file('--fu-class', 'escape', '--blocks', 'ACME-50', relation, 'OTHER-1'))
      .rejects.toThrow(/blocker must carry fixVersion v2\.0\.0/);
    expect(created()).toBeUndefined();
    expect(writes()).toEqual([]);
  });

  it.each([15, 16, 40])('RED a: a higher-ranked escape stays in v1.1.3 beside %i To Do residents and displaces none', async (n) => {
    residents = residents.slice(0, n);
    await file('--fu-class', 'escape', '--priority', 'Highest');
    expect(created().fixVersions).toEqual([{ name: 'v1.1.3' }]);
    expect(created().labels).not.toContain('residual-displaced');
    expect(writes()).toEqual(['POST /issue', 'POST /issueLink']);
  });

  it('RED a: a lower-ranked escape stays in v1.1.3 too, never stepped down to v1.1.4', async () => {
    residents = residents.map((r) => residual(r.key, ['residual', 'fu-escape'], 'To Do', 'Highest'));
    await file('--fu-class', 'escape', '--priority', 'Lowest');
    expect(created().fixVersions).toEqual([{ name: 'v1.1.3' }]);
    expect(created().labels).not.toContain('residual-displaced');
  });

  it('RED a: a gated residual stays in v1.1.3 beside gated and started residents', async () => {
    residents = residents.map((r, i) => residual(r.key, ['residual', 'fu-escape', 'gate-receipt'], i % 2 ? 'In Progress' : 'To Do'));
    await file('--fu-class', 'escape', '--gate', 'must:decision-137');
    expect(created().fixVersions).toEqual([{ name: 'v1.1.3' }]);
    expect(writes().filter((w) => w.startsWith('PUT'))).toEqual([]);
  });

  it.each(['--blocks', '--split-from'])('RED a: %s inheritance puts the residual in the full version it was inheriting', async (relation) => {
    residents = residents.map((r) => residual(r.key, ['residual', 'fu-escape']));
    await file('--fu-class', 'hardening', '--fu-why', 'no-check', '--fu-override', 'decision-762', relation, 'ACME-50');
    expect(created().fixVersions).toEqual([{ name: 'v1.1.3' }]);
    expect(created().labels).not.toContain('residual-displaced');
  });

  it('a residual still goes to next when current is frozen, whatever the count', async () => {
    const base = mockRequest.getMockImplementation()!;
    mockRequest.mockImplementation(async (m: string, path: string) =>
      m === 'GET' && path.endsWith('/versions')
        ? [{ name: 'v1.1.3', released: false, description: 'frozen: 2026-10-20' }, { name: 'v1.1.4', released: false }]
        : base(m, path));
    await file('--fu-class', 'escape');
    expect(created().fixVersions).toEqual([{ name: 'v1.1.4' }]);
  });
});

describe('create — unplaced follow-up', () => {
  let root: string;
  let errs: string[];
  const posted = () => mockRequest.mock.calls.some((x) => x[0] === 'POST' && x[1] === '/issue');
  const file = async (...args: string[]) => {
    const p = new Command();
    p.exitOverride();
    registerCreate(p);
    await p.parseAsync(['node', 'jira', 'create', '--type', 'Task', '--title', 'a follow-up with no version', '--desc', PLAIN, ...HOME, ...args]);
  };
  beforeEach(() => {
    vi.clearAllMocks();
    vi.spyOn(console, 'log').mockImplementation(() => {});
    errs = [];
    vi.spyOn(console, 'error').mockImplementation((s: unknown) => { errs.push(String(s)); });
    root = mkdtempSync(join(tmpdir(), 'create-unplaced-'));
    vi.spyOn(process, 'exit').mockImplementation(((c?: number) => { throw new Error(`exit ${c}`); }) as never);
    mockRequest.mockImplementation(async (method: string, path: string) => {
      if (method === 'GET' && path.endsWith('/versions')) return [{ name: 'v1.1.3', released: false }];
      if (method === 'GET' && path.startsWith('/search/jql')) return { issues: [] };
      if (method === 'GET' && path.startsWith('/issue/ACME-5?')) {
        return { fields: { project: { key: 'ACME' }, status: { name: 'In Progress', statusCategory: { key: 'indeterminate' } }, fixVersions: [{ name: 'v1.1.3' }] } };
      }
      return { key: 'ACME-77' };
    });
  });
  afterEach(() => {
    process.exitCode = undefined;
    rmSync(root, { recursive: true, force: true });
  });

  it('RED 8723 i: with no release declared, a follow-up the rules only propose is refused before it is filed', async () => {
    vi.stubEnv('HIMMEL_RELEASE_STATE_DIR', join(root, 'none'));
    await expect(file('--follow-up-of', 'ACME-5')).rejects.toThrow(/exit 1/);
    expect(errs.join('\n')).toMatch(/no release names ACME to take an INTAKE.*--gate must:<ref>/s);
    expect(posted()).toBe(false);
  });

  it('RED 8729: preflightIntake for a residual with no release declared names declaring a release and not --fix-version; a plain Task keeps --fix-version', async () => {
    vi.stubEnv('HIMMEL_RELEASE_STATE_DIR', join(root, 'none'));
    const { preflightIntake } = await import('./create.js');
    expect(() => preflightIntake({ type: 'Task', proposal: true, residualOf: 'ACME-5' }, {}, 'a residual')).toThrow(/jira release operator declare/);
    expect(() => preflightIntake({ type: 'Task', proposal: true, residualOf: 'ACME-5' }, {}, 'a residual')).not.toThrow(/--fix-version/);
    expect(() => preflightIntake({ type: 'Task', proposal: true }, {}, 'a plain task')).toThrow(/or file with --fix-version/);
  });

  it('8723 i: with a release declared, a follow-up with no version queues its INTAKE and exits clean', async () => {
    await file('--follow-up-of', 'ACME-5');
    expect(posted()).toBe(true);
    expect(errs.some((e) => /INTAKE queued for ACME-77 as REQ/.test(e))).toBe(true);
    expect(process.exitCode).toBeUndefined();
  });

  it('RED 8723 i: the lenient queue reports, rather than skips, when no release is declared', async () => {
    vi.stubEnv('HIMMEL_RELEASE_STATE_DIR', join(root, 'none'));
    const { queueBacklogIntake } = await import('./create.js');
    queueBacklogIntake('ACME-77', 'dropped to the backlog');
    expect(errs.some((e) => /INTAKE not queued for ACME-77.*no release is declared/.test(e))).toBe(true);
  });

  it('8723 iii: an ordinary create with a version files into it and queues nothing', async () => {
    await file('--fix-version', 'v1.1.3');
    const call = mockRequest.mock.calls.find((x) => x[0] === 'POST' && x[1] === '/issue');
    expect((call![2] as { fields: Record<string, unknown> }).fields['fixVersions']).toEqual([{ name: 'v1.1.3' }]);
    expect(errs.some((e) => /INTAKE/.test(e))).toBe(false);
  });

  it('8723 iii: an ordinary create with a version needs no declared release', async () => {
    vi.stubEnv('HIMMEL_RELEASE_STATE_DIR', join(root, 'none'));
    await file('--follow-up-of', 'ACME-5', '--fix-version', 'v1.1.3');
    expect(posted()).toBe(true);
  });

  describe('the parent\'s version and status', () => {
    type Req = { to_v: string | null; why: string; evidence: Record<string, unknown> };
    const queued = (): Req[] => {
      try {
        return readFileSync(join(baseRoot, 'state', 'R1', 'requests.jsonl'), 'utf8').split('\n').filter(Boolean).map((l) => JSON.parse(l) as Req);
      } catch (e) {
        if ((e as NodeJS.ErrnoException).code === 'ENOENT') return [];
        throw e;
      }
    };
    type Parent = { versions?: string[]; status?: string; done?: boolean; fail?: Error; frozen?: boolean; next?: 'open' | 'frozen' | 'none'; priority?: string };
    const parentIs = (p: Parent) => {
      const base = mockRequest.getMockImplementation()!;
      mockRequest.mockImplementation(async (method: string, path: string) => {
        if (method === 'GET' && (path === '/issue/ACME-5?fields=project,status,fixVersions' || path === '/issue/ACME-5?fields=project,status,fixVersions,priority')) {
          if (p.fail) throw p.fail;
          return {
            fields: {
              project: { key: 'ACME' },
              ...(p.priority ? { priority: { name: p.priority } } : {}),
              status: { name: p.status ?? 'In Progress', statusCategory: { key: p.done ? 'done' : 'indeterminate' } },
              fixVersions: (p.versions ?? ['v1.1.3']).map((name) => ({ name })),
            },
          };
        }
        if (method === 'GET' && path.endsWith('/versions')) {
          return [
            { name: 'v1.1.3', released: false, description: p.frozen ? 'frozen: 2026-10-20' : '' },
            ...(p.next === 'none' ? [] : [{ name: 'v1.1.4', released: false, description: p.next === 'frozen' ? 'frozen: 2026-10-27' : '' }]),
          ];
        }
        if (method === 'GET' && path === '/issue/ACME-6?fields=project,fixVersions') {
          return { fields: { project: { key: 'ACME' }, fixVersions: [{ name: 'v1.1.3' }] } };
        }
        return base(method, path);
      });
    };
    const parentRead = () => mockRequest.mock.calls.some((x) => x[0] === 'GET' && String(x[1]).startsWith('/issue/ACME-5?fields=project,status'));
    const issueBody = () => mockRequest.mock.calls.find((x) => x[0] === 'POST' && x[1] === '/issue')![2] as { fields: Record<string, unknown> };

    it('RED 9002 i: an open parent on the current version: INTAKE asks for it and states only facts, no remainder claim', async () => {
      parentIs({});
      await file('--follow-up-of', 'ACME-5');
      expect(queued()).toHaveLength(1);
      expect(queued()[0]!.to_v).toBe('v1.1.3');
      expect(queued()[0]!.why).toBe('follow-up of ACME-5 (In Progress), which is in v1.1.3');
      expect(queued()[0]!.why).not.toMatch(/remainder|cannot close/);
      expect(queued()[0]!.evidence).toEqual({ follow_up_of: 'ACME-5', parent_status: 'In Progress', parent_version: 'v1.1.3', rule: 'rules:follow-up-of:ACME-5' });
      expect(issueBody().fields['fixVersions']).toBeUndefined();
    });

    it('9002 remainder: a remainder of a parent in the current version is placed there by rule S, with no INTAKE', async () => {
      parentIs({});
      await file('--follow-up-of', 'ACME-5', '--remainder');
      expect(issueBody().fields['fixVersions']).toEqual([{ name: 'v1.1.3' }]);
      expect(queued().filter(notArrival)).toEqual([]);
    });

    it('--follow-up-of --remainder stamps remainder, not residual', async () => {
      parentIs({});
      await file('--follow-up-of', 'ACME-5', '--remainder');
      expect(issueBody().fields['labels']).toContain('remainder');
      expect(issueBody().fields['labels']).not.toContain('residual');
    });

    it.each([
      ['--labels remainder without --remainder', ['--labels', 'remainder']],
      ['--remainder with --labels residual-depth-1', ['--remainder', '--labels', 'residual-depth-1']],
    ] as const)('%s holds both kinds and is refused before any Jira call', async (_n, extra) => {
      await expect(file('--follow-up-of', 'ACME-5', ...extra)).rejects.toThrow(/exit 1/);
      expect(errs.join('\n')).toMatch(/a remainder and a review residual never share a ticket/);
      expect(mockRequest).not.toHaveBeenCalled();
    });

    it.each([
      ['no --why', []],
      ['--why', ['--why', 'the rest of the parent']],
    ] as const)('R3-F12: a remainder of a parent in no declared version that only proposes (a regression label, frozen current) with %s records follow_up_of and remainder in the INTAKE evidence', async (_n, extra) => {
      await freezeBase();
      parentIs({ versions: ['v1.1.2'], frozen: true });
      await file('--follow-up-of', 'ACME-5', '--remainder', '--labels', 'regression', ...extra);
      expect(queued()).toHaveLength(1);
      expect(queued()[0]!.evidence).toMatchObject({ follow_up_of: 'ACME-5', remainder: true });
    });

    it('RED 9005: a follow-up of a closed parent whose fixVersion is not the current unreleased version keeps parent_version in INTAKE evidence', async () => {
      await freezeBase();
      parentIs({ status: 'Done', done: true, versions: ['v1.1.2'], frozen: true });
      await file('--follow-up-of', 'ACME-5', '--labels', 'regression');
      expect(queued()).toHaveLength(1);
      expect(queued()[0]!.evidence).toMatchObject({ follow_up_of: 'ACME-5', parent_status: 'Done', parent_version: 'v1.1.2' });
    });

    it('9005 control: a closed parent with no fixVersion records parent_version as null', async () => {
      await freezeBase();
      parentIs({ status: 'Done', done: true, versions: [], frozen: true });
      await file('--follow-up-of', 'ACME-5', '--labels', 'regression');
      expect(queued()).toHaveLength(1);
      expect(queued()[0]!.evidence).toMatchObject({ follow_up_of: 'ACME-5', parent_status: 'Done', parent_version: null });
    });

    it('C3: a High Bug filed with --backlog and no words is still refused', async () => {
      await expect(file('--type', 'Bug', '--priority', 'High', '--follow-up-of', 'ACME-5', '--remainder', '--backlog', '--proposed-version', 'backlog', '--why', 'waits')).rejects.toThrow(/operator decision/);
      expect(posted()).toBe(false);
    });

    it('9002 remainder: --remainder without --follow-up-of is refused before anything is filed', async () => {
      await expect(file('--remainder')).rejects.toThrow(/--remainder needs --follow-up-of/);
      expect(posted()).toBe(false);
    });

    it('RED 10588: a follow-up of a closed parent in the current version lands in that version at the parent\'s priority, linked to it', async () => {
      parentIs({ status: 'Done', done: true, priority: 'High' });
      await file('--follow-up-of', 'ACME-5', '--remainder');
      expect(issueBody().fields['fixVersions']).toEqual([{ name: 'v1.1.3' }]);
      expect(issueBody().fields['priority']).toEqual({ name: 'High' });
      expect(queued().filter(notArrival)).toEqual([]);
      expect(mockRequest.mock.calls.find((x) => x[0] === 'POST' && x[1] === '/issue')![3]).toBe('create-followup');
      expect(mockRequest.mock.calls.some((x) => x[0] === 'POST' && String(x[1]).includes('issueLink'))).toBe(true);
    });

    it('10588 control: an Epic follow-up of a closed parent keeps the old behaviour', async () => {
      parentIs({ status: 'Done', done: true, priority: 'High' });
      await file('--follow-up-of', 'ACME-5', '--type', 'Epic');
      expect(issueBody().fields['fixVersions']).toBeUndefined();
      expect(issueBody().fields['priority']).toBeUndefined();
    });

    it('10588 control: the caller\'s own priority is kept on a closed parent\'s follow-up', async () => {
      parentIs({ status: 'Done', done: true, priority: 'High' });
      await file('--follow-up-of', 'ACME-5', '--priority', 'Low');
      expect(issueBody().fields['fixVersions']).toEqual([{ name: 'v1.1.3' }]);
      expect(issueBody().fields['priority']).toEqual({ name: 'Low' });
    });

    it('10588 control: a closed parent with no current version leaves the follow-up to the backlog, with no request', async () => {
      parentIs({ status: 'Done', done: true, priority: 'High', versions: ['v1.0.0'] });
      await file('--follow-up-of', 'ACME-5');
      expect(issueBody().fields['fixVersions']).toBeUndefined();
      expect(issueBody().fields['labels'] ?? []).not.toContain('backlog');
      expect(queued()).toEqual([]);
    });

    it('10588 control: a caller\'s own version is unchanged and the parent is not read', async () => {
      parentIs({ status: 'Done', done: true, priority: 'High' });
      await file('--follow-up-of', 'ACME-5', '--fix-version', 'v1.1.4');
      expect(issueBody().fields['fixVersions']).toEqual([{ name: 'v1.1.4' }]);
      expect(issueBody().fields['priority']).toBeUndefined();
      expect(parentRead()).toBe(false);
    });

    it('10588 control: an explicit backlog choice is unchanged', async () => {
      parentIs({ status: 'Done', done: true, priority: 'High' });
      await file('--follow-up-of', 'ACME-5', '--backlog', '--proposed-version', 'backlog', '--why', 'waits in the backlog');
      expect(issueBody().fields['fixVersions']).toBeUndefined();
      expect(issueBody().fields['priority']).toBeUndefined();
      expect(issueBody().fields['labels'] ?? []).not.toContain('backlog');
      expect(queued()).toEqual([]);
    });

    it('RED C2: a follow-up of a parent in a frozen current version asks for that version, and the why says it is frozen', async () => {
      await freezeBase();
      parentIs({ frozen: true });
      await file('--follow-up-of', 'ACME-5');
      expect(queued()[0]!.to_v).toBe('v1.1.3');
      expect(queued()[0]!.why).toBe('follow-up of ACME-5 (In Progress), which is in v1.1.3 (frozen)');
    });

    it.each<[string, Parent]>([['the next version is frozen too', { frozen: true, next: 'frozen' }], ['there is no next version', { frozen: true, next: 'none' }]])(
      'C2: still asks for the parent\'s frozen version when %s',
      async (_name, p) => {
        await freezeBase();
        parentIs(p);
        await file('--follow-up-of', 'ACME-5');
        expect(queued()[0]!.to_v).toBe('v1.1.3');
      },
    );

    it('9002 i control: an explicit backlog proposal with a why stays backlog, and the parent is not read', async () => {
      parentIs({});
      await file('--follow-up-of', 'ACME-5', '--remainder', '--backlog', '--proposed-version', 'backlog', '--why', 'low importance remainder, waits in the backlog');
      expect(queued()).toEqual([]);
      expect(issueBody().fields['labels'] ?? []).not.toContain('backlog');
      expect(parentRead()).toBe(false);
    });

    it('9002 d: a caller-written --why keeps its meaning in the proposal INTAKE', async () => {
      parentIs({});
      await file('--follow-up-of', 'ACME-5', '--why', 'a caller-written reason');
      expect(queued().map((r) => [r.to_v, r.why])).toEqual([['v1.1.3', 'a caller-written reason']]);
    });

    it('9002 d: --proposed-version on a non-ask places nothing, so the follow-up is still a proposal of the parent\'s version', async () => {
      parentIs({});
      await file('--follow-up-of', 'ACME-5', '--proposed-version', 'v1.1.4');
      expect(queued().map((r) => r.to_v)).toEqual(['v1.1.3']);
      expect(errs.join('\n')).toMatch(/--proposed-version v1\.1\.4 places nothing/);
    });

    it.each(['--blocks', '--split-from'])('9002 d: %s places the ticket in its own version, so no request is queued and the parent is not read', async (relation) => {
      parentIs({});
      await file('--follow-up-of', 'ACME-5', '--remainder', relation, 'ACME-6');
      expect(issueBody().fields['fixVersions']).toEqual([{ name: 'v1.1.3' }]);
      expect(queued().filter(notArrival)).toEqual([]);
      expect(parentRead()).toBe(false);
    });

    it('9002 ii: an open parent with no declared version is not a proposal: the follow-up goes to the backlog with no request', async () => {
      parentIs({ versions: ['v1.1.2'] });
      await file('--follow-up-of', 'ACME-5');
      expect(issueBody().fields['labels'] ?? []).not.toContain('backlog');
      expect(queued()).toEqual([]);
    });

    it.each([[false], [true]])('9002 iii: a parent that cannot be read refuses the filing before the POST (remainder %s)', async (remainder) => {
      parentIs({ fail: new Error('boom') });
      await expect(file('--follow-up-of', 'ACME-5', ...(remainder ? ['--remainder'] : []))).rejects.toThrow(/exit 1/);
      expect(errs.join('\n')).toMatch(/ACME-5 cannot be read.*boom/s);
      expect(posted()).toBe(false);
      expect(queued()).toEqual([]);
    });

    it('12974 i: a --proposed-version for the frozen current keeps the proposal and queues an INTAKE, not the mild backlog', async () => {
      await freezeBase();
      parentIs({ frozen: true });
      await file('--proposed-version', 'v1.1.3');
      expect(issueBody().fields['labels']).toEqual(expect.arrayContaining([expect.stringMatching(/^proposed-/)]));
      expect(issueBody().fields['labels']).not.toContain('backlog');
      expect(issueBody().fields['fixVersions']).toBeUndefined();
      expect(queued()).toHaveLength(1);
      expect(queued()[0]!.to_v).toBe('v1.1.3');
      expect(queued()[0]!.evidence).toMatchObject({ rule: 'rules:proposed:v1.1.3' });
    });

    it.each([
      ['a follow-up of a frozen-version parent', ['--follow-up-of', 'ACME-5']],
      ['a proposal for the frozen current version', ['--proposed-version', 'v1.1.3']],
    ] as const)('13091: %s stays in To Do with its proposal, never moved to Backlog', async (_n, extra) => {
      const { placeBacklog } = await import('../backlog.js');
      vi.mocked(placeBacklog).mockClear();
      await freezeBase();
      parentIs({ frozen: true });
      await file(...extra);
      expect(issueBody().fields['labels']).toEqual(expect.arrayContaining([expect.stringMatching(/^proposed-/)]));
      expect(queued()).toHaveLength(1);
      expect(placeBacklog).not.toHaveBeenCalled();
    });

    it('12974 ii: a frozen proposal no release can queue is refused naming --chief-override and --gate must:<ref>', async () => {
      vi.stubEnv('HIMMEL_RELEASE_STATE_DIR', join(root, 'none'));
      parentIs({ frozen: true });
      await expect(file('--proposed-version', 'v1.1.3')).rejects.toThrow(/exit 1/);
      expect(errs.join('\n')).toMatch(/--chief-override.*--gate must:<ref>/s);
      expect(posted()).toBe(false);
    });

    it('12974 iii: an agent session adding operator-directed with no verified path is refused with nothing written', async () => {
      vi.stubEnv('CLAUDECODE', '1');
      parentIs({});
      await expect(file('--follow-up-of', 'ACME-5', '--labels', 'x,operator-directed')).rejects.toThrow(/exit 1/);
      expect(errs.join('\n')).toMatch(/operator-directed.*--decision.*--words/s);
      expect(posted()).toBe(false);
      expect(queued()).toEqual([]);
    });

    it('12974 iii control: an agent session with a verified --decision and --words still files operator-directed', async () => {
      vi.stubEnv('CLAUDECODE', '1');
      parentIs({});
      mkdirSync(join(baseRoot, 'specs', 'decisions'), { recursive: true });
      writeFileSync(join(baseRoot, 'specs', 'decisions', 'verbatim-decision-9-op.txt'), 'Operator:\n\n"Approved one more round"\n');
      await file('--follow-up-of', 'ACME-5', '--labels', 'operator-directed', '--decision', '9', '--words', 'Approved one more round');
      expect(issueBody().fields['labels']).toContain('operator-directed');
      expect(issueBody().fields['fixVersions']).toEqual([{ name: 'v1.1.3' }]);
    });

    it('an operator-directed --follow-up-of create is filed into current with no request, and its words are recorded', async () => {
      parentIs({});
      await file('--follow-up-of', 'ACME-5', '--labels', 'operator-directed');
      expect(issueBody().fields['fixVersions']).toEqual([{ name: 'v1.1.3' }]);
      expect(queued().filter(notArrival)).toEqual([]);
      mkdirSync(join(baseRoot, 'specs', 'decisions'), { recursive: true });
      writeFileSync(join(baseRoot, 'specs', 'decisions', 'verbatim-decision-9-op.txt'), 'Operator:\n\n"Approved one more round"\n');
      await file('--follow-up-of', 'ACME-5', '--labels', 'operator-directed', '--decision', '9', '--words', 'Approved one more round');
      const operator = readFileSync(join(baseRoot, 'state', 'R1', 'operator.jsonl'), 'utf8').split('\n').filter(Boolean).map((l) => JSON.parse(l) as { kind: string; id: string; op?: string; to_v?: string });
      expect(operator.filter((o) => o.kind === 'decision')).toEqual([expect.objectContaining({ op: 'add', to_v: 'v1.1.3', id: expect.stringMatching(/^O-R1-\d{4}$/) })]);
    });
  });
});

describe('create — no count gate', () => {
  type Opts = { open?: number; budgetDesc?: string; noNext?: boolean; searchFails?: boolean };
  let searches: string[];
  const play = (o: Opts = {}) => {
    searches = [];
    mockRequest.mockImplementation(async (method: string, path: string) => {
      if (method === 'GET' && path.endsWith('/versions')) {
        return [
          { name: 'v1.1.2', released: true },
          { name: 'v1.1.3', released: false, description: o.budgetDesc },
          ...(o.noNext ? [] : [{ name: 'v1.1.4', released: false }]),
        ];
      }
      if (method === 'GET' && /linkedIssues|summary ~|text ~/.test(decodeURIComponent(path))) return { issues: [] };
      if (method === 'GET' && path.startsWith('/search/jql')) {
        if (o.searchFails) throw new Error('search boom');
        searches.push(decodeURIComponent(path));
        return { issues: Array.from({ length: o.open ?? 0 }, (_, i) => ({ key: `ACME-${900 + i}`,
          fields: { labels: ['residual', 'fu-hardening'], status: { name: 'In Progress', statusCategory: { key: 'indeterminate' } } } })) };
      }
      if (method === 'GET' && path.startsWith('/issue/ACME-50?')) {
        return { fields: { project: { key: 'ACME' }, status: { name: 'In Progress', statusCategory: { key: 'indeterminate' } }, fixVersions: [{ name: 'v1.1.3' }] } };
      }
      return { key: 'ACME-77' };
    });
  };
  const file = async (...args: string[]) => {
    const p = new Command();
    p.exitOverride();
    registerCreate(p);
    await p.parseAsync(['node', 'jira', 'create', '--type', 'Task', '--title', 'the console loses a worker', '--desc', PLAIN, ...HOME, ...args]);
  };
  const created = () => {
    const c = mockRequest.mock.calls.find((x) => x[0] === 'POST' && x[1] === '/issue');
    return c ? (c[2] as { fields: Record<string, unknown> }).fields : undefined;
  };
  const exitSpy = () =>
    vi.spyOn(process, 'exit').mockImplementation((() => {
      throw new Error('exit');
    }) as never);
  const stderr = () => (console.error as unknown as ReturnType<typeof vi.fn>).mock.calls.map((c) => String(c[0])).join('\n');

  beforeEach(() => {
    vi.clearAllMocks();
    vi.spyOn(console, 'log').mockImplementation(() => {});
    vi.spyOn(console, 'error').mockImplementation(() => {});
  });

  it.each([14, 15, 16, 40])('RED c: a raw Task filed into v1.1.3 with %i open residuals files as is: no label, warning or comment', async (open) => {
    play({ open });
    await file('--fix-version', 'v1.1.3');
    expect(created()!['fixVersions']).toEqual([{ name: 'v1.1.3' }]);
    expect(created()!['labels']).toBeUndefined();
    expect(stderr()).not.toMatch(/over-cap|residual cap/);
    expect(mockRequest.mock.calls.some((x) => x[0] === 'POST' && x[1] === '/issue/ACME-77/comment')).toBe(false);
  });

  it('the size of a version is never read: no search runs for a filing', async () => {
    play({ open: 3 });
    await file('--fix-version', 'v1.1.3');
    expect(searches).toEqual([]);
  });

  it('a residual-budget line in the version description changes nothing', async () => {
    play({ open: 3, budgetDesc: 'residual-budget:3' });
    await file('--fix-version', 'v1.1.3');
    expect(created()!['labels']).toBeUndefined();
    expect(stderr()).not.toMatch(/over-cap|residual cap|budget/);
  });

  it('--over-cap is no longer an option: there is no cap to override', async () => {
    play({ open: 15 });
    vi.spyOn(process.stderr, 'write').mockImplementation(() => true);
    await expect(file('--fix-version', 'v1.1.3', '--over-cap', 'blocks the v1 gate')).rejects.toThrow(/unknown option '--over-cap'/);
    expect(created()).toBeUndefined();
  });

  it('a filing into a later version is not read against any count', async () => {
    play({ open: 15 });
    await file('--fix-version', 'v1.1.4');
    expect(created()!['fixVersions']).toEqual([{ name: 'v1.1.4' }]);
    expect(searches).toEqual([]);
  });

  it.each([15, 16, 40])('RED c: a versionless Highest Bug goes to the current version with %i open residuals, never redirected out', async (open) => {
    play({ open });
    await file('--type', 'Bug', '--priority', 'Highest');
    expect(created()!['fixVersions']).toEqual([{ name: 'v1.1.3' }]);
    expect(created()!['labels']).toBeUndefined();
    expect(stderr()).toMatch(/placed ACME-77 in v1\.1\.3 by rules:serious:Highest/);
    expect(stderr()).not.toMatch(/over its cap|over-cap/);
  });

  it('a versionless Highest Bug with 40 open residuals and no next version still goes to the current version', async () => {
    play({ open: 40, noNext: true });
    await file('--type', 'Bug', '--priority', 'Highest');
    expect(created()!['fixVersions']).toEqual([{ name: 'v1.1.3' }]);
  });

  it('a versionless Bug under any count defaults to the current version', async () => {
    play({ open: 2 });
    await file('--type', 'Bug', '--priority', 'Highest');
    expect(created()!['fixVersions']).toEqual([{ name: 'v1.1.3' }]);
  });

  it('--follow-up-of stamps the residual label and links the parent', async () => {
    play({ open: 0 });
    await file('--follow-up-of', 'ACME-50', '--labels', 'standalone');
    expect(created()!['labels']).toEqual(expect.arrayContaining(['residual', 'standalone']));
    const link = mockRequest.mock.calls.find((x) => x[0] === 'POST' && x[1] === '/issueLink');
    expect(JSON.stringify(link![2])).toMatch(/ACME-77.*ACME-50/s);
  });

  it('RED c: --follow-up-of into the current version holding 15 open residuals stays there, labelled residual only', async () => {
    play({ open: 15 });
    await file('--follow-up-of', 'ACME-50', '--fix-version', 'v1.1.3');
    expect(created()!['fixVersions']).toEqual([{ name: 'v1.1.3' }]);
    expect(created()!['labels']).toEqual(['residual']);
    expect(stderr()).not.toMatch(/over-cap|residual cap/);
  });

  it('--follow-up-of cannot be combined with --residual-of', async () => {
    play();
    await expect(file('--follow-up-of', 'ACME-50', '--residual-of', 'ACME-50')).rejects.toThrow(/--residual-of/);
  });
});

describe('create — Bug placement', () => {
  let dir: string;
  const saved: Record<string, string | undefined> = {};
  const ENV = ['HANDOVER_DIR', 'HIMMEL_ADMISSIONS_LEDGER', 'HIMMEL_CONSOLE', 'HIMMEL_CONSOLE_NAME'];

  const play = () =>
    mockRequest.mockImplementation(async (method: string, path: string) => {
      if (method === 'GET' && path.endsWith('/versions')) {
        return [
          { name: 'v1.1.2', released: true },
          { name: 'v1.1.3', released: false },
        ];
      }
      if (method === 'GET' && path.startsWith('/search/jql')) return { issues: [] };
      if (method === 'GET' && path.startsWith('/issue/ACME-5?')) {
        return { fields: { project: { key: 'ACME' }, status: { name: 'In Progress', statusCategory: { key: 'indeterminate' } }, fixVersions: [{ name: 'v1.1.3' }] } };
      }
      return { key: 'ACME-77' };
    });
  const file = async (...args: string[]) => {
    const p = new Command();
    p.exitOverride();
    registerCreate(p);
    await p.parseAsync(['node', 'jira', 'create', '--type', 'Bug', '--title', 'b', '--desc', PLAIN, ...HOME, '--not-chief-miss', ...args]);
  };
  const created = () => {
    const c = mockRequest.mock.calls.find((x) => x[0] === 'POST' && x[1] === '/issue');
    return c ? (c[2] as { fields: Record<string, unknown> }).fields : undefined;
  };
  const ledger = () => {
    try {
      return readFileSync(join(dir, 'admissions-ledger.jsonl'), 'utf8').trim().split('\n').map((l) => JSON.parse(l));
    } catch {
      return [];
    }
  };

  beforeEach(() => {
    vi.clearAllMocks();
    vi.spyOn(console, 'log').mockImplementation(() => {});
    vi.spyOn(console, 'error').mockImplementation(() => {});
    for (const k of ENV) saved[k] = process.env[k];
    for (const k of ENV) delete process.env[k];
    dir = mkdtempSync(join(tmpdir(), 'admissions-'));
    process.env['HANDOVER_DIR'] = dir;
    play();
  });
  afterEach(() => {
    for (const k of ENV) {
      if (saved[k] === undefined) delete process.env[k];
      else process.env[k] = saved[k];
    }
    rmSync(dir, { recursive: true, force: true });
  });

  it('labels an unverified Bug needs-repro', async () => {
    await file('--desc', PLAIN.replace('Repro: reproduced — a.sh exits 1', 'Repro: unverified — no rig'));
    expect(created()!['labels']).toContain('needs-repro');
  });

  it('labels nothing on a reproduced Bug', async () => {
    await file();
    expect(created()!['labels'] ?? []).not.toContain('needs-repro');
  });

  it('refuses a Bug with no Repro line before any write', async () => {
    vi.spyOn(process, 'exit').mockImplementation((() => { throw new Error('exit'); }) as never);
    await expect(file('--desc', PLAIN.replace('Repro: reproduced — a.sh exits 1', 'it looks broken'))).rejects.toThrow('exit');
    expect(mockRequest.mock.calls.filter((c) => c[0] !== 'GET')).toEqual([]);
    expect(console.error).toHaveBeenCalledWith(expect.stringMatching(/Repro: reproduced — .*Repro: unverified — /s));
  });

  it('--skeleton --type Bug shows the Repro line', async () => {
    const p = new Command();
    p.exitOverride();
    registerCreate(p);
    await p.parseAsync(['node', 'jira', 'create', '--type', 'Bug', '--skeleton']);
    expect(console.log).toHaveBeenCalledWith(expect.stringContaining('Repro: reproduced — '));
  });

  it('files a Bug with no placement flag into the backlog by rule M: status Backlog, no version', async () => {
    await file();
    expect(created()!['fixVersions']).toBeUndefined();
    expect(created()!['labels'] ?? []).not.toContain('backlog');
  });

  it('files a --backlog Bug with status Backlog and no fixVersion', async () => {
    await file('--backlog', '--proposed-version', 'backlog', '--why', 'filed by the test');
    expect(created()!['fixVersions']).toBeUndefined();
    expect(created()!['labels'] ?? []).not.toContain('backlog');
  });

  it('puts a Highest Bug in the earliest unreleased version', async () => {
    await file('--priority', 'Highest');
    expect(created()!['fixVersions']).toEqual([{ name: 'v1.1.3' }]);
    expect(created()!['priority']).toEqual({ name: 'Highest' });
    expect(created()!['labels'] ?? []).not.toContain('backlog');
  });

  it.each(['critical', 'regression'])('puts a --gate %s Bug in the earliest unreleased version', async (gate) => {
    await file('--gate', gate);
    expect(created()!['fixVersions']).toEqual([{ name: 'v1.1.3' }]);
  });

  it('refuses an unknown --gate', async () => {
    await expect(file('--gate', 'urgent')).rejects.toThrow(/--gate/);
    expect(created()).toBeUndefined();
  });

  it('refuses --backlog together with a gate or a --fix-version', async () => {
    await expect(file('--backlog', '--proposed-version', 'backlog', '--why', 'filed by the test', '--gate', 'critical')).rejects.toThrow(/--backlog/);
    await expect(file('--backlog', '--proposed-version', 'backlog', '--why', 'filed by the test', '--fix-version', 'v1.1.3')).rejects.toThrow(/--backlog/);
    expect(created()).toBeUndefined();
  });

  it('still files a Medium Bug with an explicit --fix-version', async () => {
    await file('--priority', 'Medium', '--fix-version', 'v1.1.3');
    expect(created()!['fixVersions']).toEqual([{ name: 'v1.1.3' }]);
    expect(ledger()).toEqual([]);
  });

  it('does not put a follow-up Task into a version: a follow-up of a current parent only proposes it', async () => {
    const p = new Command();
    p.exitOverride();
    registerCreate(p);
    await p.parseAsync(['node', 'jira', 'create', '--type', 'Task', '--title', 'a follow-up with a real title', '--desc', PLAIN, '--follow-up-of', 'ACME-5', ...HOME]);
    expect(created()!['fixVersions']).toBeUndefined();
  });

  it('lets the console put a Medium Bug into a version, and records the reason in the ledger', async () => {
    process.env['HIMMEL_CONSOLE'] = '1';
    await file('--priority', 'Medium', '--fix-version', 'v1.1.3', '--chief-override', 'blocks the v1 gate');
    expect(created()!['fixVersions']).toEqual([{ name: 'v1.1.3' }]);
    const [row] = ledger();
    expect(row).toMatchObject({ key: 'ACME-77', version: 'v1.1.3', kind: 'override', reason: 'blocks the v1 gate' });
    expect(row.ts).toMatch(/^\d{4}-\d{2}-\d{2}T/);
    expect(typeof row.actor).toBe('string');
  });

  it('refuses the override without a reason', async () => {
    process.env['HIMMEL_CONSOLE'] = '1';
    await expect(file('--fix-version', 'v1.1.3', '--chief-override', '  ')).rejects.toThrow(/reason/);
    expect(created()).toBeUndefined();
  });

  it('refuses the override without the console marker', async () => {
    await expect(file('--fix-version', 'v1.1.3', '--chief-override', 'because')).rejects.toThrow(/chief/);
    expect(created()).toBeUndefined();
    expect(ledger()).toEqual([]);
  });

  it('refuses the override when there is no ledger location, rather than writing elsewhere', async () => {
    process.env['HIMMEL_CONSOLE'] = '1';
    process.env['HANDOVER_DIR'] = join(dir, 'missing');
    await expect(file('--fix-version', 'v1.1.3', '--chief-override', 'because')).rejects.toThrow(/HANDOVER_DIR/);
    expect(created()).toBeUndefined();
  });

  it('refuses the override without a --fix-version to admit into', async () => {
    process.env['HIMMEL_CONSOLE'] = '1';
    await expect(file('--chief-override', 'because')).rejects.toThrow(/--fix-version/);
    expect(created()).toBeUndefined();
  });

  it('refuses the override when the ledger is readable but not writable, before any ticket is created', async () => {
    process.env['HIMMEL_CONSOLE'] = '1';
    const path = join(dir, 'admissions-ledger.jsonl');
    writeFileSync(path, '');
    chmodSync(path, 0o444);
    try {
      if (process.getuid?.() === 0) return;
      await expect(file('--fix-version', 'v1.1.3', '--chief-override', 'because')).rejects.toThrow();
      expect(created()).toBeUndefined();
    } finally {
      chmodSync(path, 0o644);
    }
  });

  it('refuses the override when the ledger location cannot be opened for append, before any ticket is created', async () => {
    process.env['HIMMEL_CONSOLE'] = '1';
    process.env['HIMMEL_ADMISSIONS_LEDGER'] = dir;
    await expect(file('--fix-version', 'v1.1.3', '--chief-override', 'because')).rejects.toThrow();
    expect(created()).toBeUndefined();
  });
});

describe('create — intake gate for a frozen version', () => {
  let dir: string;
  const saved: Record<string, string | undefined> = {};
  const ENV = ['HANDOVER_DIR', 'HIMMEL_ADMISSIONS_LEDGER', 'HIMMEL_CONSOLE', 'HIMMEL_CONSOLE_NAME'];

  const play = (description?: string) =>
    mockRequest.mockImplementation(async (method: string, path: string) => {
      if (method === 'GET' && path.endsWith('/versions')) {
        return [
          { name: 'v1.1.2', released: true },
          { name: 'v1.1.3', released: false, description },
        ];
      }
      if (method === 'GET' && path.startsWith('/search/jql')) return { issues: [] };
      if (method === 'GET' && path.startsWith('/issue/')) return { fields: { labels: [] } };
      return { key: 'ACME-77' };
    });
  const file = async (type: string, ...args: string[]) => {
    const p = new Command();
    p.exitOverride();
    registerCreate(p);
    await p.parseAsync(['node', 'jira', 'create', '--type', type, '--title', 'a ticket with a real title', '--desc', PLAIN, ...HOME, ...args]);
  };
  const created = () => {
    const c = mockRequest.mock.calls.find((x) => x[0] === 'POST' && x[1] === '/issue');
    return c ? (c[2] as { fields: Record<string, unknown> }).fields : undefined;
  };
  const ledger = () => {
    try {
      return readFileSync(join(dir, 'admissions-ledger.jsonl'), 'utf8').trim().split('\n').map((l) => JSON.parse(l));
    } catch {
      return [];
    }
  };

  beforeEach(() => {
    vi.clearAllMocks();
    vi.spyOn(console, 'log').mockImplementation(() => {});
    vi.spyOn(console, 'error').mockImplementation(() => {});
    for (const k of ENV) saved[k] = process.env[k];
    for (const k of ENV) delete process.env[k];
    dir = mkdtempSync(join(tmpdir(), 'admissions-'));
    process.env['HANDOVER_DIR'] = dir;
    play('Release train.\nfrozen: 2026-10-20');
  });
  afterEach(() => {
    for (const k of ENV) {
      if (saved[k] === undefined) delete process.env[k];
      else process.env[k] = saved[k];
    }
    rmSync(dir, { recursive: true, force: true });
  });

  it('refuses a Task into a frozen version with no gate, sending the filer to the door, without POSTing', async () => {
    await expect(file('Task', '--fix-version', 'v1.1.3')).rejects.toThrow(
      /v1\.1\.3 is frozen \(2026-10-20\): file with --proposed-version <v>, the version the operator named, or v1\.1\.3 when the operator named none; the door places it \(--gate critical\|regression\|must:/);
    expect(created()).toBeUndefined();
    expect(ledger()).toEqual([]);
  });

  it('a Task filed with --gate receipt and no --fix-version takes the earliest unreleased version', async () => {
    await file('Task', '--gate', 'receipt');
    expect(created()!['fixVersions']).toEqual([{ name: 'v1.1.3' }]);
    expect(ledger()).toMatchObject([{ key: 'ACME-77', version: 'v1.1.3', gate: 'receipt' }]);
  });

  it('admits a Task with --gate must:98 and writes a ledger row', async () => {
    await file('Task', '--fix-version', 'v1.1.3', '--gate', 'must:98');
    expect(created()!['fixVersions']).toEqual([{ name: 'v1.1.3' }]);
    const [row] = ledger();
    expect(row).toMatchObject({ key: 'ACME-77', version: 'v1.1.3', gate: 'must:98' });
    expect(row.kind).toBeUndefined();
    expect(row.ts).toMatch(/^\d{4}-\d{2}-\d{2}T/);
  });

  it.each(['critical', 'regression', 'receipt'])('admits a Task with --gate %s', async (gate) => {
    await file('Task', '--fix-version', 'v1.1.3', '--gate', gate);
    expect(ledger()).toMatchObject([{ key: 'ACME-77', version: 'v1.1.3', gate }]);
  });

  it.each(['must:', 'must:  ', 'urgent'])('refuses the malformed gate "%s"', async (gate) => {
    await expect(file('Task', '--fix-version', 'v1.1.3', '--gate', gate)).rejects.toThrow(/--gate/);
    expect(created()).toBeUndefined();
  });

  it('files a --backlog Bug on a frozen version with no gate and no row', async () => {
    await file('Bug', '--backlog', '--proposed-version', 'backlog', '--why', 'filed by the test');
    expect(created()!['fixVersions']).toBeUndefined();
    expect(created()!['labels'] ?? []).not.toContain('backlog');
    expect(ledger()).toEqual([]);
  });

  it('places a Highest Bug in the frozen current by rule H with a filed row, once the ledger freezes it too', async () => {
    await freezeBase();
    await file('Bug', '--priority', 'Highest');
    expect(created()!['fixVersions']).toEqual([{ name: 'v1.1.3' }]);
    expect(ledger()).toMatchObject([{ version: 'v1.1.3', kind: 'filed', ground: 'rules:serious:Highest' }]);
  });

  it('refuses a rules placement when Jira freezes a version the ledger does not, before the POST', async () => {
    const exit = vi.spyOn(process, 'exit').mockImplementation((() => {
      throw new Error('exit');
    }) as never);
    await expect(file('Bug', '--priority', 'Highest')).rejects.toThrow('exit');
    expect((console.error as unknown as ReturnType<typeof vi.fn>).mock.calls.map((c) => String(c[0])).join('\n')).toMatch(/ledger says v1\.1\.3 is not frozen/);
    expect(created()).toBeUndefined();
    exit.mockRestore();
  });

  it('sends an ungated escape residual to the backlog, and admits it into the frozen version only with a gate', async () => {
    await freezeBase();
    const residual = ['--residual-of', 'ACME-1', '--fu-class', 'escape', '--class', 'c'];
    await file('Task', ...residual);
    expect(created()!['fixVersions']).toBeUndefined();
    expect(created()!['labels'] ?? []).not.toContain('backlog');
    expect(ledger()).toEqual([]);
    vi.clearAllMocks();
    play('Release train.\nfrozen: 2026-10-20');
    await file('Task', ...residual, '--gate', 'receipt');
    expect(created()!['fixVersions']).toEqual([{ name: 'v1.1.3' }]);
    expect(ledger()).toMatchObject([{ version: 'v1.1.3', gate: 'receipt' }]);
  });

  it('lets the console past the gate with a reason, and writes an override row carrying it', async () => {
    process.env['HIMMEL_CONSOLE'] = '1';
    await file('Bug', '--fix-version', 'v1.1.3', '--chief-override', 'blocks the v1 gate', '--not-chief-miss');
    expect(created()!['fixVersions']).toEqual([{ name: 'v1.1.3' }]);
    expect(ledger()).toMatchObject([{ key: 'ACME-77', version: 'v1.1.3', kind: 'override', reason: 'blocks the v1 gate' }]);
  });

  it('refuses the override on a frozen version without a reason or without the console marker', async () => {
    await expect(file('Task', '--fix-version', 'v1.1.3', '--chief-override', 'because')).rejects.toThrow(/chief/);
    process.env['HIMMEL_CONSOLE'] = '1';
    await expect(file('Task', '--fix-version', 'v1.1.3', '--chief-override', ' ')).rejects.toThrow(/reason/);
    expect(created()).toBeUndefined();
    expect(ledger()).toEqual([]);
  });

  it('refuses a gated filing when the ledger cannot take the row, before any ticket is created', async () => {
    process.env['HIMMEL_ADMISSIONS_LEDGER'] = dir;
    await expect(file('Task', '--fix-version', 'v1.1.3', '--gate', 'must:98')).rejects.toThrow();
    expect(created()).toBeUndefined();
  });

  it('behaves as before on a version without a frozen: line', async () => {
    play('Release train.');
    await file('Task', '--fix-version', 'v1.1.3');
    expect(created()!['fixVersions']).toEqual([{ name: 'v1.1.3' }]);
    await file('Task', '--fix-version', 'v1.1.3', '--gate', 'must:98');
    expect(ledger()).toEqual([]);
  });

  it('ignores a frozen: line that is not on a line of its own', async () => {
    play('not yet frozen: 2026-10-20');
    await file('Task', '--fix-version', 'v1.1.3');
    expect(created()!['fixVersions']).toEqual([{ name: 'v1.1.3' }]);
  });

  it('reads a frozen: line from a CRLF description', async () => {
    play('Release train.\r\nfrozen: 2026-10-20\r\n');
    await expect(file('Task', '--fix-version', 'v1.1.3')).rejects.toThrow(/frozen \(2026-10-20\)/);
  });

  it('ignores a frozen: marker whose date is on the next line', async () => {
    play('Release train.\nfrozen:\nnotes');
    await file('Task', '--fix-version', 'v1.1.3');
    expect(created()!['fixVersions']).toEqual([{ name: 'v1.1.3' }]);
  });
});

describe('create — blocker version placement', () => {
  let frozen: boolean;
  let full: boolean;
  let targetVersions: { name: string }[];

  beforeEach(() => {
    vi.clearAllMocks();
    vi.spyOn(console, 'log').mockImplementation(() => {});
    vi.spyOn(console, 'error').mockImplementation(() => {});
    vi.spyOn(process, 'exit').mockImplementation(((code: number) => { throw new Error(`exit ${code}`); }) as never);
    frozen = false;
    full = false;
    targetVersions = [{ name: 'v1.1.3' }];
    mockRequest.mockImplementation(async (method: string, path: string) => {
      if (method === 'GET' && path.startsWith('/project/')) return [
        { id: '113', name: 'v1.1.3', released: false, description: frozen ? 'frozen: 2026-10-20' : '' },
        { id: '114', name: 'v1.1.4', released: false },
      ];
      if (method === 'GET' && path.startsWith('/issue/')) return { fields: {
        project: { key: 'ACME' }, fixVersions: targetVersions, status: { statusCategory: { key: 'new' } },
      } };
      if (method === 'GET' && path.startsWith('/search/')) return { issues: full ? Array(15).fill({ key: 'ACME-10' }) : [] };
      if (method === 'POST' && path === '/issue') return { key: 'ACME-6559' };
      return {};
    });
  });

  afterEach(() => vi.restoreAllMocks());

  const file = (...args: string[]) => {
    const p = new Command().exitOverride();
    registerCreate(p);
    return p.parseAsync(['node', 'jira', 'create', '--type', 'Task', '--title', 'Blocker', '--desc', PLAIN, '--labels', 'standalone', ...args]);
  };
  const created = () => (mockRequest.mock.calls.find(([m, p]) => m === 'POST' && p === '/issue')?.[2] as { fields: Record<string, unknown> } | undefined)?.fields;
  const writes = () => mockRequest.mock.calls.filter(([m]) => m !== 'GET');

  it.each(['ACME-6575', 'ACME-6582', 'ACME-1620'])('inherits the version when creating a blocker of %s', async (target) => {
    await file('--blocks', target);
    expect(created()?.fixVersions).toEqual([{ name: 'v1.1.3' }]);
    expect(mockRequest).toHaveBeenCalledWith('POST', '/issueLink', {
      type: { name: 'Blocks' }, inwardIssue: { key: 'ACME-6559' }, outwardIssue: { key: target },
    });
  });

  const postWriter = () => mockRequest.mock.calls.find(([m, p]) => m === 'POST' && p === '/issue')?.[3];

  it('blocker inherit names create-blocker-inherit', async () => {
    await file('--blocks', 'ACME-6575');
    expect(created()?.fixVersions).toEqual([{ name: 'v1.1.3' }]);
    expect(postWriter()).toBe('create-blocker-inherit');
  });

  it('follow-up names create-followup', async () => {
    await file('--follow-up-of', 'ACME-1620', '--blocks', 'ACME-6575');
    expect(created()?.fixVersions).toEqual([{ name: 'v1.1.3' }]);
    expect(postWriter()).toBe('create-followup');
  });

  it('an explicit --fix-version on a blocker is a hand write: no writer named', async () => {
    await file('--blocks', 'ACME-6575', '--fix-version', 'v1.1.3');
    expect(created()?.fixVersions).toEqual([{ name: 'v1.1.3' }]);
    expect(postWriter()).toBeUndefined();
  });

  it('a residual that inherits its blocker version names create-residual', async () => {
    await file('--residual-of', 'ACME-1620', '--fu-class', 'escape', '--blocks', 'ACME-6575');
    expect(created()?.fixVersions).toEqual([{ name: 'v1.1.3' }]);
    expect(postWriter()).toBe('create-residual');
  });

  it('handles both 6559 dependents in one filing', async () => {
    await file('--blocks', 'ACME-6575', '--blocks', 'ACME-6582');
    expect(created()?.fixVersions).toEqual([{ name: 'v1.1.3' }]);
    expect(writes().filter(([, path]) => path === '/issueLink')).toHaveLength(2);
  });

  it('inherits on --split-from and records the source with a Relates link', async () => {
    await file('--split-from', 'ACME-1620');
    expect(created()?.fixVersions).toEqual([{ name: 'v1.1.3' }]);
    expect(mockRequest).toHaveBeenCalledWith('POST', '/issueLink', {
      type: { name: 'Relates' }, inwardIssue: { key: 'ACME-6559' }, outwardIssue: { key: 'ACME-1620' },
    });
  });

  it('allows --backlog explicitly, placing the Task without stamping a version', async () => {
    await file('--blocks', 'ACME-1620', '--backlog', '--proposed-version', 'backlog', '--why', 'filed by the test');
    expect(created()?.fixVersions).toBeUndefined();
    expect(created()?.labels ?? []).not.toContain('backlog');
  });

  it('refuses an explicit version that omits the current dependent version', async () => {
    await expect(file('--blocks', 'ACME-1620', '--fix-version', 'v1.1.4')).rejects.toThrow(/v1\.1\.3/);
    expect(writes()).toEqual([]);
  });

  it('does not bypass frozen-version admission through inheritance', async () => {
    frozen = true;
    await expect(file('--blocks', 'ACME-1620')).rejects.toThrow(/frozen/);
    expect(writes()).toEqual([]);
  });

  it('inherits a frozen version only with --gate must:<ruling>, recording the admission', async () => {
    frozen = true;
    const dir = mkdtempSync(join(tmpdir(), 'inherit-gate-'));
    const prior = process.env['HIMMEL_ADMISSIONS_LEDGER'];
    process.env['HIMMEL_ADMISSIONS_LEDGER'] = join(dir, 'admissions-ledger.jsonl');
    try {
      await file('--blocks', 'ACME-1620', '--gate', 'must:RULING-1');
      expect(created()?.fixVersions).toEqual([{ name: 'v1.1.3' }]);
      expect(readFileSync(join(dir, 'admissions-ledger.jsonl'), 'utf8')).toContain('"gate":"must:RULING-1"');
    } finally {
      if (prior === undefined) delete process.env['HIMMEL_ADMISSIONS_LEDGER'];
      else process.env['HIMMEL_ADMISSIONS_LEDGER'] = prior;
      rmSync(dir, { recursive: true, force: true });
    }
  });

  it('files a blocker of a frozen-version ticket with --backlog and no gate', async () => {
    frozen = true;
    await file('--blocks', 'ACME-1620', '--backlog', '--proposed-version', 'backlog', '--why', 'filed by the test');
    expect(created()?.fixVersions).toBeUndefined();
    expect(created()?.labels ?? []).not.toContain('backlog');
  });

  it('RED c: an inherited placement into a version holding 15 open residuals files as is, with no label, warning or comment', async () => {
    full = true;
    await file('--blocks', 'ACME-1620');
    expect(created()?.fixVersions).toEqual([{ name: 'v1.1.3' }]);
    expect(created()?.labels).not.toContain('over-cap');
    expect(console.error).not.toHaveBeenCalledWith(expect.stringMatching(/over-cap|residual cap/));
    expect(writes().some(([, path]) => path === '/issue/ACME-6559/comment')).toBe(false);
  });

  it('does not copy a future version from a non-current target', async () => {
    targetVersions = [{ name: 'v1.1.4' }];
    await file('--blocks', 'ACME-1620', '--backlog', '--proposed-version', 'backlog', '--why', 'filed by the test');
    expect(created()?.fixVersions).toBeUndefined();
  });

  it('create --blocked-by records the existing blocker as inward, not the new issue', async () => {
    await file('--blocked-by', 'ACME-1158', '--fix-version', 'v1.1.3');
    expect(mockRequest).toHaveBeenCalledWith('POST', '/issueLink', {
      type: { name: 'Blocks' }, inwardIssue: { key: 'ACME-1158' }, outwardIssue: { key: 'ACME-6559' },
    });
  });

  it('create --blocked-by refuses a versionless existing blocker before creating its dependent', async () => {
    targetVersions = [];
    await expect(file('--blocked-by', 'ACME-1158', '--fix-version', 'v1.1.3')).rejects.toThrow(/v1\.1\.3.*--backlog/);
    expect(writes()).toEqual([]);
  });

  it('create --blocked-by does not inherit from the blocker in the opposite direction', async () => {
    await file('--blocked-by', 'ACME-1158', '--backlog', '--proposed-version', 'backlog', '--why', 'filed by the test');
    expect(created()?.fixVersions).toBeUndefined();
  });

  it('refuses a versionless split when its source cannot be read', async () => {
    mockRequest.mockImplementation(async () => { throw new Error('Jira unavailable'); });
    await expect(file('--split-from', 'ACME-1620')).rejects.toThrow(/Jira unavailable/);
    expect(writes()).toEqual([]);
  });

  it.each(['--blocks', '--split-from'])('reports the inherited residual destination for %s', async (relation) => {
    await file('--residual-of', 'ACME-3', '--fu-class', 'escape', '--class', 'routing', relation, 'ACME-1620');
    expect(created()?.fixVersions).toEqual([{ name: 'v1.1.3' }]);
    expect(console.error).toHaveBeenCalledWith('jira: residual routed to v1.1.3');
    expect(mockRequest).toHaveBeenCalledWith('POST', '/issueLink', {
      type: { name: relation === '--blocks' ? 'Blocks' : 'Relates' },
      inwardIssue: { key: 'ACME-6559' }, outwardIssue: { key: 'ACME-1620' },
    });
  });
});

describe('create — Task/Story placement and backlog INTAKE', () => {
  let root: string;
  let errs: string[];

  const play = () =>
    mockRequest.mockImplementation(async (method: string, path: string) => {
      if (method === 'GET' && path.endsWith('/versions')) {
        return [
          { name: 'v1.1.2', released: true },
          { name: 'v1.1.3', released: false },
        ];
      }
      if (method === 'GET' && path.startsWith('/search/jql')) return { issues: [] };
      if (method === 'GET' && path.startsWith('/issue/ACME-5?')) {
        return { fields: { project: { key: 'ACME' }, status: { name: 'In Progress', statusCategory: { key: 'indeterminate' } }, fixVersions: [{ name: 'v1.1.3' }] } };
      }
      if (method === 'GET' && path.includes('/issue/')) return { fields: { labels: [], status: { name: 'To Do' }, fixVersions: [] } };
      return { key: 'ACME-77' };
    });
  const file = async (type: string, ...args: string[]) => {
    const p = new Command();
    p.exitOverride();
    registerCreate(p);
    await p.parseAsync(['node', 'jira', 'create', '--type', type, '--title', 'the console loses a worker', '--desc', PLAIN, ...HOME, ...args]);
  };
  const posted = () => mockRequest.mock.calls.some((x) => x[0] === 'POST' && x[1] === '/issue');
  const declare = async () => {
    writeFileSync(join(root, 'verbatim.txt'), 'R1 = v1.1.3\n');
    const p = new Command();
    p.exitOverride();
    registerRelease(p);
    await p.parseAsync(['node', 'jira', 'release', 'operator', 'declare', 'R1', '--versions', 'v1.1.3', '--decision', '214', '--verbatim-file', join(root, 'verbatim.txt')]);
  };

  beforeEach(() => {
    vi.clearAllMocks();
    vi.spyOn(console, 'log').mockImplementation(() => {});
    errs = [];
    vi.spyOn(console, 'error').mockImplementation((s: unknown) => { errs.push(String(s)); });
    root = mkdtempSync(join(tmpdir(), 'create-intake-'));
    vi.stubEnv('HIMMEL_RELEASE_STATE_DIR', join(root, 'state'));
    vi.stubEnv('HIMMEL_RELEASE_KEY_DIR', join(root, 'keys'));
    vi.stubEnv('HIMMEL_ADMISSIONS_LEDGER', join(root, 'adm.jsonl'));
    vi.stubEnv('HIMMEL_RELEASE_MANAGER', '');
    vi.stubEnv('HIMMEL_CONSOLE_LEG', '');
    play();
  });
  afterEach(() => {
    vi.unstubAllEnvs();
    process.exitCode = undefined;
    rmSync(root, { recursive: true, force: true });
  });

  it.each(['Task', 'Story'])('files a %s with no placement flag into the backlog by rule M: status Backlog only, with no release declared', async (type) => {
    await file(type);
    expect(posted()).toBe(true);
    expect(labelsPosted() ?? []).not.toContain('backlog');
  });

  it.each([
    ['--backlog', '--proposed-version', 'backlog', '--why', 'filed by the test'],
    ['--fix-version', 'v1.1.3'],
    ['--gate', 'critical'],
    ['--follow-up-of', 'ACME-5'],
  ])('files a Task placed by %s', async (...args) => {
    await declare();
    await file('Task', ...args);
    expect(posted()).toBe(true);
  });

  const labelsPosted = () => {
    const call = mockRequest.mock.calls.find((x) => x[0] === 'POST' && x[1] === '/issue');
    return (call?.[2] as { fields: { labels?: string[] } } | undefined)?.fields.labels ?? [];
  };

  it('refuses a bare --backlog and names --proposed-version backlog and --why, without POSTing', async () => {
    await expect(file('Task', '--backlog')).rejects.toThrow(/--proposed-version backlog.*--why/s);
    expect(posted()).toBe(false);
  });

  it('refuses --backlog --proposed-version backlog with no --why', async () => {
    await expect(file('Task', '--backlog', '--proposed-version', 'backlog')).rejects.toThrow(/--why/);
    expect(posted()).toBe(false);
  });

  it('refuses --proposed-version backlog without --backlog, with or without --why', async () => {
    await expect(file('Task', '--proposed-version', 'backlog')).rejects.toThrow(/--backlog/);
    await expect(file('Task', '--proposed-version', 'backlog', '--why', 'waits for the next planning pass')).rejects.toThrow(/--backlog/);
    expect(posted()).toBe(false);
  });

  it('files --backlog --proposed-version backlog --why with status Backlog only', async () => {
    await declare();
    await file('Task', '--backlog', '--proposed-version', 'backlog', '--why', 'waits for the next planning pass');
    expect(labelsPosted() ?? []).not.toContain('backlog');
  });

  it('--proposed-version on a ticket that is not an operator ask places nothing: status Backlog, no version, and a line saying so', async () => {
    await declare();
    await file('Task', '--proposed-version', 'v1.1.3');
    expect(labelsPosted() ?? []).not.toContain('backlog');
    const call = mockRequest.mock.calls.find((x) => x[0] === 'POST' && x[1] === '/issue');
    expect((call?.[2] as { fields: Record<string, unknown> }).fields['fixVersions']).toBeUndefined();
    expect(errs.join('\n')).toMatch(/--proposed-version v1\.1\.3 places nothing/);
  });

  it('queues the INTAKE toward the parent\'s version when the rules only propose it', async () => {
    await declare();
    await file('Task', '--follow-up-of', 'ACME-5');
    expect(labelsPosted()).toContain('proposed-v1.1.3');
    expect(errs.some((e) => /REQ Q-R1-0001/.test(e))).toBe(true);
  });

  it('refuses a proposed version the project does not have, and --proposed-version with --fix-version', async () => {
    await expect(file('Task', '--proposed-version', 'v9.9.9')).rejects.toThrow(/v9\.9\.9/);
    await expect(file('Task', '--proposed-version', 'v1.1.3', '--fix-version', 'v1.1.3')).rejects.toThrow(/--proposed-version/);
    expect(posted()).toBe(false);
  });

  it('a --backlog filing queues no INTAKE, so it needs no release and prints no REQ id', async () => {
    await file('Task', '--backlog', '--proposed-version', 'backlog', '--why', 'filed by the test');
    expect(posted()).toBe(true);
    expect(errs.some((e) => /REQ /.test(e))).toBe(false);
  });

  it('refuses a proposal whose why is a placeholder before POSTing, since no INTAKE could be queued', async () => {
    await declare();
    await expect(file('Task', '--follow-up-of', 'ACME-5', '--why', 'x')).rejects.toThrow(/placeholder/);
    expect(posted()).toBe(false);
  });

  it('refuses a rules placement before POSTing when two releases name the project', async () => {
    await declare();
    const p = new Command();
    p.exitOverride();
    registerRelease(p);
    await p.parseAsync(['node', 'jira', 'release', 'operator', 'declare', 'R2', '--versions', 'v1.1.3', '--decision', '214', '--verbatim-file', join(root, 'verbatim.txt')]);
    vi.spyOn(process, 'exit').mockImplementation(((c?: number) => { throw new Error(`exit ${c}`); }) as never);
    await expect(file('Task')).rejects.toThrow(/exit 1/);
    expect(errs.join('\n')).toMatch(/2 releases name ACME/);
    expect(posted()).toBe(false);
  });

  it('queues nothing for a ticket placed in a version', async () => {
    await declare();
    await file('Task', '--fix-version', 'v1.1.3');
    expect(errs.some((e) => /REQ /.test(e))).toBe(false);
  });

  it('refuses before the POST when the release cannot be loaded (a missing signing key)', async () => {
    await declare();
    vi.stubEnv('HIMMEL_RELEASE_KEY_DIR', join(root, 'no-keys'));
    vi.spyOn(process, 'exit').mockImplementation(((c?: number) => { throw new Error(`exit ${c}`); }) as never);
    await expect(file('Task')).rejects.toThrow(/exit 1/);
    expect(errs.join('\n')).toMatch(/cannot be read, so the rules cannot place this ticket/);
    expect(posted()).toBe(false);
  });

  it('refuses before POSTing when the release state cannot be read', async () => {
    writeFileSync(join(root, 'not-a-dir'), 'x');
    vi.stubEnv('HIMMEL_RELEASE_STATE_DIR', join(root, 'not-a-dir'));
    await expect(file('Task')).rejects.toThrow();
    expect(posted()).toBe(false);
  });

  const storedToV = () =>
    readFileSync(join(root, 'state', 'R1', 'requests.jsonl'), 'utf8')
      .split('\n').filter(Boolean).map((l) => JSON.parse(l) as { to_v: string | null });

  it('stores the parent\'s version as the proposal\'s INTAKE to_v', async () => {
    await declare();
    await file('Task', '--follow-up-of', 'ACME-5');
    expect(storedToV().map((r) => r.to_v)).toEqual(['v1.1.3']);
  });

  it.each(['--blocks', '--split-from'])('refuses --proposed-version with %s when the target carries the current version, instead of dropping the proposal', async (relation) => {
    const base = mockRequest.getMockImplementation()!;
    mockRequest.mockImplementation(async (method: string, path: string) =>
      method === 'GET' && path === '/issue/ACME-5?fields=project,fixVersions'
        ? { fields: { project: { key: 'ACME' }, fixVersions: [{ name: 'v1.1.3' }] } }
        : base(method, path));
    await expect(file('Task', '--proposed-version', 'v1.1.3', relation, 'ACME-5')).rejects.toThrow(/--proposed-version.*v1\.1\.3/);
    expect(posted()).toBe(false);
  });

  it('refuses a released proposed version without POSTing', async () => {
    await declare();
    await expect(file('Task', '--proposed-version', 'v1.1.2')).rejects.toThrow(/released/);
    expect(posted()).toBe(false);
  });

  it.each(['Epic', 'Sub-task'])('refuses --proposed-version on a %s instead of ignoring it', async (type) => {
    await declare();
    await expect(file(type, '--proposed-version', 'v1.1.3')).rejects.toThrow(/Bug, Task or Story/);
    expect(posted()).toBe(false);
  });

  it('refuses before POSTing when no release state root can be resolved', async () => {
    vi.stubEnv('HIMMEL_RELEASE_STATE_DIR', '');
    vi.stubEnv('USER_SLUG', '');
    vi.stubEnv('HOME', join(root, 'home'));
    execFileSync('git', ['init', '-q', join(root, 'repo')]);
    vi.stubEnv('GIT_DIR', join(root, 'repo', '.git'));
    vi.spyOn(process, 'exit').mockImplementation(((c?: number) => { throw new Error(`exit ${c}`); }) as never);
    await expect(file('Task')).rejects.toThrow(/exit 1/);
    expect(errs.join('\n')).toMatch(/release declaration for ACME cannot be read/);
    expect(posted()).toBe(false);
  });

  describe('a create for operator work carries the operator\'s words', () => {
    const WORDS = 'Approved one more round';
    const decisions = () => join(root, 'specs', 'decisions');
    const decisionFile = (name: string) => {
      mkdirSync(decisions(), { recursive: true });
      writeFileSync(join(decisions(), name), 'Operator, verbatim:\n\n"Approved one more round"\n\nAnswering the ask on ACME-1: stop and park.\n');
    };
    const operatorDecisions = () => readFileSync(join(root, 'state', 'R1', 'operator.jsonl'), 'utf8').trim().split('\n')
      .map((l) => JSON.parse(l) as Record<string, unknown>).filter((o) => o.kind === 'decision');
    const filedRows = () => readFileSync(join(root, 'adm.jsonl'), 'utf8').trim().split('\n').map((l) => JSON.parse(l) as Record<string, unknown>).filter((r) => r['kind'] === 'filed');
    const gated = ['--labels', 'operator-directed', '--proposed-version', 'v1.1.3'];

    it('an operator-directed or High create with no --decision is filed into current and records no operator decision', async () => {
      await declare();
      await file('Task', ...gated);
      expect(posted()).toBe(true);
      expect(filedRows()).toEqual([expect.objectContaining({ key: 'ACME-77', version: 'v1.1.3', ground: 'rules:operator-ask:label' })]);
      await file('Task', '--priority', 'High');
      expect(filedRows()).toHaveLength(2);
      expect(operatorDecisions()).toEqual([]);
    });

    it('bad words are refused before the POST', async () => {
      await declare();
      decisionFile('verbatim-decision-9-op.txt');
      await expect(file('Task', ...gated, '--decision', '9', '--words', 'stop and park')).rejects.toThrow(/not the operator's/);
      await expect(file('Task', ...gated, '--decision', '8', '--words', WORDS)).rejects.toThrow(/no verbatim file/);
      decisionFile('verbatim-decision-7-a.txt');
      decisionFile('verbatim-decision-7-b.txt');
      await expect(file('Task', ...gated, '--decision', '7', '--words', WORDS)).rejects.toThrow(/2 files/);
      await expect(file('Task', ...gated, '--decision', '9')).rejects.toThrow(/--decision needs --words/);
      expect(posted()).toBe(false);
    });

    it('with --decision and --words the create writes one O- row and the filed row cites it', async () => {
      await declare();
      decisionFile('verbatim-decision-9-op.txt');
      await file('Task', ...gated, '--decision', '9', '--words', WORDS);
      expect(posted()).toBe(true);
      const rows = operatorDecisions();
      expect(rows).toEqual([expect.objectContaining({ keys: ['ACME-77'], op: 'add', to_v: 'v1.1.3', verbatim: WORDS, words: 1 })]);
      expect(filedRows()).toEqual([expect.objectContaining({ key: 'ACME-77', version: 'v1.1.3', ruling: rows[0]!.id })]);
    });

    it('an operator ask filed to the backlog needs the operator\'s words, and with them records one operator record of op none (P4)', async () => {
      await declare();
      decisionFile('verbatim-decision-9-op.txt');
      const backlog = ['Task', '--labels', 'operator-directed', '--backlog', '--proposed-version', 'backlog', '--why', 'waits for the next planning pass'];
      await expect(file(...backlog)).rejects.toThrow(/--decision.*--words/s);
      expect(posted()).toBe(false);
      await file(...backlog, '--decision', '9', '--words', WORDS);
      expect(posted()).toBe(true);
      expect(operatorDecisions()).toEqual([expect.objectContaining({ keys: ['ACME-77'], op: 'none', verbatim: WORDS })]);
    });

    it('the post-create call never reads the mirror', async () => {
      await declare();
      const mirror = join(root, 'home', '.himmel', 'state', 'jira-mirror', 'ACME');
      mkdirSync(mirror, { recursive: true });
      writeFileSync(join(mirror, '.cursor.json'), JSON.stringify({ lastSync: '2026-11-10T00:00:00Z' }));
      writeFileSync(join(mirror, 'ACME-77.md'), '---\nkey: "ACME-77"\nstatus: "To Do"\ntype: "Task"\npriority: "High"\nlabels: ["operator-directed"]\nfixVersions: []\n---\n');
      vi.stubEnv('HOME', join(root, 'home'));
      vi.stubEnv('JIRA_PROJECT_KEY', 'ACME');
      await file('Task', '--follow-up-of', 'ACME-5');
      expect(mockRequest.mock.calls.some((x) => String(x[1]).includes('fields=labels,priority,status'))).toBe(false);
      expect(storedToV()).toEqual([expect.objectContaining({ to_v: 'v1.1.3' })]);
    });
  });
});

describe('create — core label from the Agent detail', () => {
  let out: string[];
  const body = (detail: string) => PLAIN.replace(/## Agent detail\n[^\n]*$/, `## Agent detail\n${detail}`);

  beforeEach(() => {
    vi.clearAllMocks();
    out = [];
    vi.spyOn(console, 'log').mockImplementation((s: unknown) => { out.push(String(s)); });
    vi.spyOn(console, 'error').mockImplementation((s: unknown) => { out.push(String(s)); });
    mockRequest.mockImplementation(async (method: string, path: string) => {
      if (method === 'GET' && path.endsWith('/versions')) return [{ name: 'v1.1.3', released: false }];
      if (method === 'GET' && path.startsWith('/search/jql')) return { issues: [] };
      if (method === 'GET' && path.includes('/issue/')) return { fields: { labels: [], status: { name: 'To Do' }, fixVersions: [] } };
      return { key: 'ACME-77' };
    });
  });
  afterEach(() => {
    process.exitCode = undefined;
  });

  const file = async (detail: string, ...args: string[]) => {
    const p = new Command();
    p.exitOverride();
    registerCreate(p);
    await p.parseAsync(['node', 'jira', 'create', '--type', 'Task', '--title', 'the console loses a worker', '--desc', body(detail), ...HOME, '--fix-version', 'v1.1.3', ...args]);
  };
  const labels = () => {
    const call = mockRequest.mock.calls.find((x) => x[0] === 'POST' && x[1] === '/issue');
    return (call?.[2] as { fields: { labels?: string[] } }).fields.labels ?? [];
  };

  it('an Agent detail naming scripts/jira/src/release/engine.ts adds the core label', async () => {
    await file('Edits `scripts/jira/src/release/engine.ts` and its suite.');
    expect(labels()).toContain('core');
    expect(out).toContain('core: scripts/jira/src/release/engine.ts');
  });

  it('a rename touching a core path adds no label and prints core-review for the chief', async () => {
    await file('Moves scripts/jira/src/release/engine.ts.', '--change-class', 'rename');
    expect(labels()).not.toContain('core');
    expect(out).toContain('core-review: scripts/jira/src/release/engine.ts');
  });

  it('--size M..L adds spec-required', async () => {
    await file('Edits docs/a.md.', '--size', 'M..L');
    expect(labels()).toContain('spec-required');
    expect(out).toContain('spec-required: --size M..L');
    expect(out.some((l) => l.includes('MINERVA-SUGGEST'))).toBe(false);
  });

  it('--size S..M prints MINERVA-SUGGEST and adds no label', async () => {
    const logs: string[] = [];
    vi.spyOn(console, 'log').mockImplementation((s: unknown) => { logs.push(String(s)); });
    await file('Edits docs/a.md.', '--size', 'S..M');
    expect(labels()).not.toContain('spec-required');
    const at = logs.findIndex((l) => l.startsWith('Created '));
    expect(logs[at + 1]).toMatch(/^MINERVA-SUGGEST /);
  });

  it('--size XS..S and no --size change nothing', async () => {
    await file('Edits docs/a.md.', '--size', 'XS..S');
    expect(labels()).not.toContain('spec-required');
    mockRequest.mockClear();
    await file('Edits docs/a.md.');
    expect(labels()).not.toContain('spec-required');
    expect(out.some((l) => l.includes('MINERVA-SUGGEST') || l.startsWith('spec-required'))).toBe(false);
  });

  it('--size L..M and --size XXL are refused', async () => {
    const exit = vi.spyOn(process, 'exit').mockImplementation((() => { throw new Error('exit'); }) as never);
    for (const bad of ['L..M', 'XXL']) {
      mockRequest.mockClear();
      out.length = 0;
      await expect(file('Edits docs/a.md.', '--size', bad)).rejects.toThrow();
      expect(out.some((l) => l.includes('nothing was filed: --size is XS, S, M, L or XL'))).toBe(true);
      expect(mockRequest.mock.calls.some((x) => x[0] === 'POST' && x[1] === '/issue')).toBe(false);
    }
    exit.mockRestore();
  });

  it('reads an Agent detail past a fenced heading, and prints the verdict on stderr', async () => {
    const detail = '```\n## Example\n```\nEdits scripts/jira/src/release/engine.ts.';
    expect(pathsIn(agentDetailOf(body(detail)))).toEqual(['scripts/jira/src/release/engine.ts']);
    await file(detail);
    expect(out).toContain('core: scripts/jira/src/release/engine.ts');
  });

  it('keeps the paths of adjacent ADF list items apart', () => {
    const item = (t: string) => ({ type: 'listItem', content: [{ type: 'paragraph', content: [{ type: 'text', text: t }] }] });
    const doc = { content: [
      { type: 'heading', content: [{ type: 'text', text: 'Agent detail' }] },
      { type: 'bulletList', content: [item('docs/a.md'), item('scripts/jira/src/release/engine.ts')] },
    ] };
    expect(pathsIn(agentDetailOfAdf(doc))).toEqual(['docs/a.md', 'scripts/jira/src/release/engine.ts']);
  });

  it('an Agent detail with no core path adds no label and prints nothing', async () => {
    await file('Edits docs/internals/enforcement.md only.');
    expect(labels()).not.toContain('core');
    expect(out.filter((l) => l.startsWith('core'))).toEqual([]);
  });
});

describe.skipIf(process.platform !== 'linux')('create — post door (a test on the station)', () => {
  const failure = async (): Promise<string> => {
    const p = new Command();
    p.exitOverride();
    registerCreate(p);
    try {
      await p.parseAsync([
        'node', 'jira', 'create', '--desc', PLAIN, '--type', 'Task', '--title', 't',
        '--backlog', '--proposed-version', 'backlog', '--why', 'filed by the test', ...HOME,
      ]);
      return '';
    } catch (e) {
      return (e as Error).message;
    }
  };

  beforeEach(() => {
    vi.clearAllMocks();
    vi.spyOn(console, 'log').mockImplementation(() => {});
    vi.spyOn(console, 'error').mockImplementation(() => {});
    mockRequest.mockResolvedValue({ key: 'ACME-1' });
    vi.stubEnv('HIMMEL_REAL_STATE_ASSUME_STATION', '1');
  });

  it('refuses against a real Jira host and sends nothing', async () => {
    vi.stubEnv('JIRA_BASE_URL', 'https://jira.invalid');
    vi.stubEnv('JIRA_ALLOW_HOST', 'jira.invalid');
    expect(await failure()).toMatch(/create: refused, nothing was posted/);
    expect(mockRequest).not.toHaveBeenCalled();
  });

  it('files against a loopback Jira', async () => {
    vi.stubEnv('JIRA_BASE_URL', 'http://127.0.0.1:9');
    vi.stubEnv('JIRA_ALLOW_HOST', '127.0.0.1:9');
    expect(await failure()).not.toMatch(/nothing was posted/);
    expect(mockRequest).toHaveBeenCalled();
  });
});

describe('create — a test project is not work (I13)', () => {
  let root: string;
  let errs: string[];
  let ledger: string;

  const play = () =>
    mockRequest.mockImplementation(async (method: string, path: string) => {
      if (method === 'GET' && path.endsWith('/versions')) return [{ name: 'v1.1.3', released: false }];
      if (method === 'GET' && path.startsWith('/search/jql')) return { issues: [] };
      if (method === 'GET' && path.includes('/issue/')) return { fields: { labels: [], status: { name: 'To Do' }, fixVersions: [] } };
      return { key: 'HTEST-1' };
    });
  const file = async (project: string, ...args: string[]) => {
    const p = new Command();
    p.exitOverride();
    registerCreate(p);
    await p.parseAsync(['node', 'jira', 'create', '--project', project, '--type', 'Task', '--title', 'the console loses a worker', ...args]);
  };
  const posts =() => mockRequest.mock.calls.filter((x) => x[0] === 'POST' && x[1] === '/issue');
  const ledgerText = () => {
    try {
      return readFileSync(ledger, 'utf8');
    } catch {
      return '';
    }
  };

  beforeEach(() => {
    vi.clearAllMocks();
    vi.spyOn(console, 'log').mockImplementation(() => {});
    errs = [];
    vi.spyOn(console, 'error').mockImplementation((s: unknown) => { errs.push(String(s)); });
    root = mkdtempSync(join(tmpdir(), 'create-testproject-'));
    mkdirSync(join(root, 'conf'));
    writeFileSync(join(root, 'conf', 'himmel.conf'), 'JIRA_PROJECTS=ACME,GAMMA\nJIRA_TEST_PROJECT=HTEST\n');
    ledger = join(root, 'admissions-ledger.jsonl');
    vi.stubEnv('HIMMEL_CONFIG_DIR', join(root, 'conf'));
    vi.stubEnv('HIMMEL_JIRA_LIVE_TEST', '');
    vi.stubEnv('HIMMEL_ADMISSIONS_LEDGER', ledger);
    play();
  });
  afterEach(() => {
    vi.unstubAllEnvs();
    process.exitCode = undefined;
    rmSync(root, { recursive: true, force: true });
  });

  it('a Task created in the test project with only a valid body passes placement, home and sector checks', async () => {
    await file('HTEST', '--desc', PLAIN);
    expect(posts().length).toBe(1);
  });

  it('queues no INTAKE and appends no admissions row', async () => {
    await file('HTEST', '--desc', PLAIN);
    expect(errs.some((e) => /INTAKE/.test(e))).toBe(false);
    expect(readdirSync(join(baseRoot, 'state', 'R1')).includes('requests.jsonl')).toBe(false);
    expect(ledgerText()).toBe('');
  });

  it('the exactly-one-release preflight does not refuse a test-project create', async () => {
    vi.stubEnv('HIMMEL_RELEASE_STATE_DIR', join(root, 'no-release-state'));
    await file('HTEST', '--desc', PLAIN);
    expect(posts().length).toBe(1);
  });

  it('a test-project create does not read the Sector options or send a Sector', async () => {
    vi.stubEnv('JIRA_SECTOR_FIELD', 'customfield_10212');
    await file('HTEST', '--desc', PLAIN);
    expect(posts().length).toBe(1);
    expect((posts()[0]![2] as { fields: Record<string, unknown> }).fields['customfield_10212']).toBeUndefined();
  });

  const postedLabels = () => (posts()[0]![2] as { fields: { labels?: string[] } }).fields.labels;

  it('control: the same Task in ACME is placed by the rules (status Backlog), where the test project gets none', async () => {
    const { placeBacklog } = await import('../backlog.js');
    vi.mocked(placeBacklog).mockClear();
    await file('HTEST', '--desc', PLAIN);
    expect(placeBacklog).not.toHaveBeenCalled();
    expect(postedLabels()).toBeUndefined();
    mockRequest.mockClear();
    await file('ACME', '--desc', PLAIN, ...HOME);
    expect(placeBacklog).toHaveBeenCalledWith(expect.any(String), 'filing');
    expect(postedLabels() ?? []).not.toContain('backlog');
  });

  it('fail-closed: with no JIRA_TEST_PROJECT an HTEST Task is a work ticket the rules place', async () => {
    writeFileSync(join(root, 'conf', 'himmel.conf'), 'JIRA_PROJECTS=ACME,GAMMA\n');
    await file('HTEST', '--desc', PLAIN, ...HOME);
    expect(postedLabels() ?? []).not.toContain('backlog');
  });

  it('fail-closed: a work project named as JIRA_TEST_PROJECT does not exempt a ACME Task from the rules', async () => {
    writeFileSync(join(root, 'conf', 'himmel.conf'), 'JIRA_PROJECTS=ACME,GAMMA\nJIRA_TEST_PROJECT=ACME\n');
    await file('ACME', '--desc', PLAIN, ...HOME);
    expect(postedLabels() ?? []).not.toContain('backlog');
  });

  it('control: a test-project create with no body is still refused for the body shape', async () => {
    await expect(file('HTEST')).rejects.toThrow();
    expect(posts().length).toBe(0);
  });

  it('control: a ACME Task naming a version without being an operator ask places nothing, so it queues no INTAKE', async () => {
    await file('ACME', '--desc', PLAIN, '--proposed-version', 'v1.1.3', ...HOME);
    expect(errs.some((e) => /INTAKE queued/.test(e))).toBe(false);
    expect(errs.some((e) => /--proposed-version v1\.1\.3 places nothing/.test(e))).toBe(true);
  });
});

describe('create --operator-update: the bridge names the operator\'s update (T4, T5)', () => {
  let procRoot: string;
  let errs: string[];
  const UPDATE = '900000001';
  const BRIDGE = { HIMMEL_BRIDGE_SESSION: '1' };

  const tree = (farthest: Record<string, string>, nearer: Record<string, string>) => {
    procRoot = mkdtempSync(join(tmpdir(), 'create-pointer-proc-'));
    const procs: [number, number, number, Record<string, string> | null][] = [
      [300, 200, 1000, { PATH: '/usr/bin', ...BRIDGE }],
      [200, 100, 1000, { PATH: '/usr/bin', ...nearer }],
      [100, 1, 1000, { PATH: '/usr/bin', ...farthest }],
      [1, 0, 0, null],
    ];
    for (const [pid, ppid, uid, env] of procs) {
      mkdirSync(join(procRoot, String(pid)));
      writeFileSync(join(procRoot, String(pid), 'status'), `Name:\tp\nPid:\t${pid}\nPPid:\t${ppid}\nUid:\t${uid}\t${uid}\t${uid}\t${uid}\nNSpid:\t${pid}\n`);
      if (env) writeFileSync(join(procRoot, String(pid), 'environ'), Object.entries(env).map(([k, v]) => `${k}=${v}\0`).join(''));
    }
    symlinkSync('300', join(procRoot, 'self'));
    ancestry.procRoot = procRoot;
  };
  const file = async (...args: string[]) => {
    const p = new Command();
    p.exitOverride();
    registerCreate(p);
    await p.parseAsync(['node', 'jira', 'create', '--title', 'the console loses a worker', '--desc', PLAIN, ...HOME, '--operator-update', UPDATE, ...args]);
  };
  const requests = () => {
    const f = join(baseRoot, 'state', 'R1', 'requests.jsonl');
    return existsSync(f) ? readFileSync(f, 'utf8').split('\n').filter(Boolean).map((l) => JSON.parse(l) as Record<string, unknown>) : [];
  };

  beforeEach(() => {
    vi.clearAllMocks();
    vi.spyOn(console, 'log').mockImplementation(() => {});
    errs = [];
    vi.spyOn(console, 'error').mockImplementation((s: unknown) => { errs.push(String(s)); });
    vi.spyOn(process, 'exit').mockImplementation(((c?: number) => {
      throw new Error(`exit ${c}`);
    }) as never);
    vi.stubEnv('HIMMEL_BRIDGE_SESSION', '1');
    mockRequest.mockImplementation(async (method: string, path: string) => {
      if (method === 'GET' && path.endsWith('/versions')) return [{ name: 'v1.1.3', released: false }];
      if (method === 'GET' && path.startsWith('/search/jql')) return { issues: [] };
      if (method === 'GET' && path.includes('/issue/')) return { fields: { labels: [], status: { name: 'To Do' }, fixVersions: [] } };
      return { key: 'ACME-77' };
    });
  });
  afterEach(() => {
    vi.unstubAllEnvs();
    ancestry.procRoot = undefined;
    rmSync(procRoot, { recursive: true, force: true });
  });

  it('T4/R17: under the bridge marker with the poller stamp 111 on the farthest marked ancestor, a pointer with no version files into current, and the filed row carries it', async () => {
    tree({ ...BRIDGE, HIMMEL_BRIDGE_CHAT: '111' }, { ...BRIDGE, HIMMEL_BRIDGE_CHAT: '222' });
    await file('--type', 'Task');
    const rows = readFileSync(join(baseRoot, 'adm.jsonl'), 'utf8').trim().split('\n').map((l) => JSON.parse(l) as Record<string, unknown>);
    expect(rows).toEqual([expect.objectContaining({
      kind: 'filed', key: 'ACME-77', version: 'v1.1.3', ground: 'rules:operator-ask:pointer',
      evidence: { operator_update: 900000001, filed_by: 'bridge', bridge_chat: 111 },
    })]);
    expect(requests().filter(notArrival)).toEqual([]);
  });

  it('R17: a pointer on a hand placement (--gate receipt) is refused before the POST, since no filed row would carry it', async () => {
    tree({ ...BRIDGE, HIMMEL_BRIDGE_CHAT: '111' }, {});
    await expect(file('--type', 'Task', '--gate', 'receipt')).rejects.toThrow(/exit 1/);
    expect(errs.join('\n')).toMatch(/pointer rides on a rules placement.*placed by hand/s);
    expect(mockRequest.mock.calls.filter((c) => c[0] === 'POST')).toEqual([]);
  });

  it('refuses an update_id that is not digits only, at option parse', async () => {
    tree({ ...BRIDGE, HIMMEL_BRIDGE_CHAT: '111' }, {});
    await expect(file('--type', 'Task', '--proposed-version', 'v1.1.3', '--operator-update', '9e8')).rejects.toThrow(/digits only/);
    expect(mockRequest).not.toHaveBeenCalled();
  });

  type Setup = { env?: Record<string, string>; farthest?: Record<string, string>; nearer?: Record<string, string>; opts?: { type?: string; fixVersion?: string; backlog?: boolean; proposedVersion?: string } };
  type Row = [string, RegExp, string[], Setup, Setup];
  const STAMP = { ...BRIDGE, HIMMEL_BRIDGE_CHAT: '111' };
  const FORGED = { ...BRIDGE, HIMMEL_BRIDGE_CHAT: '111' };
  const TASK = ['--type', 'Task', '--proposed-version', 'v1.1.3'];
  const rows: Row[] = [
    ['no bridge marker', /HIMMEL_BRIDGE_SESSION=1/, TASK, { env: { HIMMEL_BRIDGE_SESSION: '' } }, { env: { HIMMEL_BRIDGE_SESSION: '1' } }],
    ['the marker plus HIMMEL_CONSOLE_LEG=1', /chief-spawned worker or the release manager/, TASK, { env: { HIMMEL_CONSOLE_LEG: '1' } }, { env: { HIMMEL_CONSOLE_LEG: '' } }],
    ['the marker plus HIMMEL_RELEASE_MANAGER=1', /chief-spawned worker or the release manager/, TASK, { env: { HIMMEL_RELEASE_MANAGER: '1' } }, { env: { HIMMEL_RELEASE_MANAGER: '' } }],
    ['--fix-version', /rides on a rules placement; drop --fix-version/, ['--type', 'Task', '--fix-version', 'v1.1.3', '--proposed-version', 'v1.1.3'], {}, { opts: { fixVersion: undefined } }],
    ['--type Epic', /rides on a rules placement/, ['--type', 'Epic', '--proposed-version', 'v1.1.3'], {}, { opts: { type: 'Task' } }],
    ['--backlog', /drop --backlog/, ['--type', 'Task', '--backlog', '--proposed-version', 'backlog', '--why', 'waits'], {}, { opts: { backlog: false } }],
    ['no chat stamp in the ancestry', /chat stamp .* is missing/, TASK, { farthest: BRIDGE }, { farthest: STAMP }],
    ['a negative (group) stamp under a nearer forged 111', /chat stamp .* is -100500/, TASK, { farthest: { ...BRIDGE, HIMMEL_BRIDGE_CHAT: '-100500' }, nearer: FORGED }, { farthest: STAMP, nearer: FORGED }],
    ['a stamp only in the command\'s own env (a prefix, absent from the farthest marked ancestor)', /chat stamp .* is missing/, TASK, { farthest: BRIDGE, nearer: FORGED }, { farthest: STAMP, nearer: FORGED }],
    ['a farthest marked ancestor that is a chief-spawned worker, not the bridge', /chat stamp .* is missing/, TASK, { farthest: { HIMMEL_CONSOLE_LEG: '1', HIMMEL_BRIDGE_CHAT: '111' }, nearer: FORGED }, { farthest: STAMP, nearer: FORGED }],
  ];

  it.each(rows)('T5: refuses %s before any Jira call and files nothing; with only that condition fixed it passes', async (_name, why, args, bad, fix) => {
    tree(bad.farthest ?? STAMP, bad.nearer ?? {});
    for (const [k, v] of Object.entries(bad.env ?? {})) vi.stubEnv(k, v);
    await expect(file(...args)).rejects.toThrow(/exit 1/);
    expect(errs.join('\n')).toMatch(why);
    expect(mockRequest).not.toHaveBeenCalled();
    expect(requests()).toEqual([]);

    const flag = (n: string) => (args.includes(n) ? args[args.indexOf(n) + 1] : undefined);
    const opts = { operatorUpdate: Number(UPDATE), type: flag('--type')!, fixVersion: flag('--fix-version'), backlog: args.includes('--backlog'), proposedVersion: flag('--proposed-version') };
    expect(() => bridgePointer(opts)).toThrow(why);
    rmSync(procRoot, { recursive: true, force: true });
    tree(fix.farthest ?? bad.farthest ?? STAMP, fix.nearer ?? bad.nearer ?? {});
    for (const [k, v] of Object.entries(fix.env ?? {})) vi.stubEnv(k, v);
    expect(bridgePointer({ ...opts, ...fix.opts })).toEqual({ operator_update: 900000001, filed_by: 'bridge', bridge_chat: 111 });
  });
});

describe('create — backlog needs --decision for a High or security Bug', () => {
  const BACKLOG = { backlog: true, proposedVersion: 'backlog', why: 'waits' };
  const rule = /High or security.*--decision/s;

  it.each(['High', 'Highest'])('refuses a %s Bug filed to the backlog with no --decision', async (priority) => {
    const { checkPlacementFlags } = await import('./create.js');
    expect(() => checkPlacementFlags({ type: 'Bug', priority, ...BACKLOG })).toThrow(rule);
  });

  it('refuses a Bug or Task carrying a security label filed to the backlog with no --decision', async () => {
    const { checkPlacementFlags } = await import('./create.js');
    expect(() => checkPlacementFlags({ type: 'Bug', priority: 'Medium', labels: 'security', ...BACKLOG })).toThrow(rule);
    expect(() => checkPlacementFlags({ type: 'Task', labels: 'standalone,Security', ...BACKLOG })).toThrow(rule);
  });

  it('control: a Medium Bug, a High Bug with --decision, and a High Task with no security label still file', async () => {
    const { checkPlacementFlags } = await import('./create.js');
    expect(() => checkPlacementFlags({ type: 'Bug', priority: 'Medium', ...BACKLOG })).not.toThrow();
    expect(() => checkPlacementFlags({ type: 'Bug', priority: 'High', decision: '454', ...BACKLOG })).not.toThrow();
    expect(() => checkPlacementFlags({ type: 'Task', priority: 'High', ...BACKLOG })).not.toThrow();
  });
});

describe('create --residual-of is placed by the door', () => {
  type Req = { key: string; to_v: string | null; evidence: Record<string, unknown> };
  let errs: string[];
  const play = () =>
    mockRequest.mockImplementation(async (method: string, path: string) => {
      if (method === 'GET' && path.startsWith('/issue/ACME-50')) return { fields: { labels: [], fixVersions: [{ name: 'v1.1.3' }], status: { statusCategory: { key: 'indeterminate' } } } };
      if (method === 'GET' && path.startsWith('/issue/ACME-51')) return { fields: { labels: [], fixVersions: [], status: { statusCategory: { key: 'indeterminate' } } } };
      if (method === 'GET' && path.startsWith('/issue/BETA-50')) return { fields: { labels: [], fixVersions: [{ name: 's1' }], status: { statusCategory: { key: 'indeterminate' } } } };
      if (method === 'GET' && path.endsWith('/versions')) {
        return path.includes('BETA') ? [{ name: 's1', released: false }, { name: 's2', released: false }] : [{ name: 'v1.1.3', released: false }, { name: 'v1.1.4', released: false }];
      }
      if (method === 'GET' && path.startsWith('/search/jql')) return { issues: [] };
      return { key: proj.key + '-77' };
    });
  const file = async (parent: string, ...args: string[]) => {
    const p = new Command();
    p.exitOverride();
    registerCreate(p);
    await p.parseAsync(['node', 'jira', 'create', '--type', 'Task', '--title', 'a residual with a real title', '--desc', PLAIN, ...HOME,
      '--residual-of', parent, '--fu-class', 'escape', ...args]);
  };
  const created = () => {
    const c = mockRequest.mock.calls.find((x) => x[0] === 'POST' && x[1] === '/issue');
    return c ? (c[2] as { fields: Record<string, unknown> }).fields : undefined;
  };
  const lands = () => (created()!['fixVersions'] as { name: string }[] | undefined)?.map((v) => v.name);
  const queued = (): Req[] => {
    try {
      return readFileSync(join(baseRoot, 'state', 'R1', 'requests.jsonl'), 'utf8').split('\n').filter(Boolean).map((l) => JSON.parse(l) as Req);
    } catch (e) {
      if ((e as NodeJS.ErrnoException).code === 'ENOENT') return [];
      throw e;
    }
  };

  beforeEach(() => {
    vi.clearAllMocks();
    vi.spyOn(console, 'log').mockImplementation(() => {});
    errs = [];
    vi.spyOn(console, 'error').mockImplementation((s: unknown) => { errs.push(String(s)); });
    play();
  });

  it('a Medium residual of a parent in v1.1.3 goes to the backlog by rule M, with no INTAKE', async () => {
    await file('ACME-50');
    expect(lands()).toBeUndefined();
    expect(created()!['labels'] ?? []).not.toContain('backlog');
    expect(queued()).toEqual([]);
  });

  it('a High residual of a parent in v1.1.3 is filed into current by rule H, with a filed row and no INTAKE', async () => {
    await file('ACME-50', '--priority', 'High');
    expect(lands()).toEqual(['v1.1.3']);
    expect(queued().filter(notArrival)).toEqual([]);
    expect(readFileSync(join(baseRoot, 'adm.jsonl'), 'utf8')).toMatch(/"kind":"filed".*"ground":"rules:serious:High"/);
  });

  it('--gate critical on a residual is only a proposal: no version, and one INTAKE naming the parent and the rule', async () => {
    await file('ACME-50', '--gate', 'critical');
    expect(lands()).toBeUndefined();
    expect(queued()).toEqual([expect.objectContaining({ key: 'ACME-77', to_v: 'v1.1.3', evidence: { residual_of: 'ACME-50', rule: 'rules:residual-label:gate-critical' } })]);
  });

  it('a BETA residual of a BETA parent keeps its class routing and queues nothing', async () => {
    proj.key = 'BETA';
    await file('BETA-50');
    expect(lands()).toEqual(['s1']);
    expect(queued()).toEqual([]);
  });

  it('with no resolvable release root the residual keeps its class routing, says so once on stderr and files', async () => {
    vi.stubEnv('HIMMEL_RELEASE_STATE_DIR', '');
    vi.stubEnv('USER_SLUG', '');
    await file('ACME-50');
    expect(lands()).toEqual(['v1.1.3']);
    expect(errs.filter((e) => /cannot be read/.test(e))).toHaveLength(1);
  });

  it('with an unparsed declaration the residual keeps its class routing, says so once on stderr and files', async () => {
    writeFileSync(join(baseRoot, 'state', 'R1', 'release.json'), '{not json');
    await file('ACME-50');
    expect(lands()).toEqual(['v1.1.3']);
    expect(errs.filter((e) => /cannot be read/.test(e))).toHaveLength(1);
  });

  it('with no resolvable release root a residual the class route leaves with no version is refused before the POST', async () => {
    vi.stubEnv('HIMMEL_RELEASE_STATE_DIR', '');
    vi.stubEnv('USER_SLUG', '');
    await expect(file('ACME-51', '--fu-class', 'hardening', '--fu-why', 'no-check', '--fu-override', 'decision-762')).rejects.toThrow();
    expect(created()).toBeUndefined();
  });

  it('a corrupt release.json with a residual left with no version is refused before the POST', async () => {
    writeFileSync(join(baseRoot, 'state', 'R1', 'release.json'), '{not json');
    await expect(file('ACME-51', '--fu-class', 'hardening', '--fu-why', 'no-check', '--fu-override', 'decision-762')).rejects.toThrow();
    expect(created()).toBeUndefined();
  });

  it('U5: with two declared releases a residual the rules would place fails with the exactly-one refusal', async () => {
    const p = new Command();
    p.exitOverride();
    registerRelease(p);
    await p.parseAsync(['node', 'jira', 'release', 'operator', 'declare', 'R2', '--versions', 'v1.1.3', '--decision', '214', '--verbatim-file', join(baseRoot, 'verbatim.txt')]);
    vi.spyOn(process, 'exit').mockImplementation(((c?: number) => { throw new Error(`exit ${c}`); }) as never);
    await expect(file('ACME-50')).rejects.toThrow(/exit 1/);
    expect(errs.join('\n')).toMatch(/2 releases name ACME/);
    expect(created()).toBeUndefined();
  });
});

describe('create — duplicate gate', () => {
  type Open = { key: string; summary: string };
  type Opts = { siblings?: Open[]; titleHits?: Open[]; searchFails?: { only: string; message: string } };
  const TITLE = 'Ship loop: refuse a duplicate ticket at filing';
  const NEAR = 'Ship loop: refuse a duplicate ticket when filing';
  let searches: string[];
  let errs: string[];
  const play = (o: Opts = {}) => {
    searches = [];
    mockRequest.mockImplementation(async (method: string, path: string) => {
      if (method === 'GET' && path.endsWith('/versions')) return [{ name: 'v1.1.3', released: false }];
      if (method === 'GET' && path.startsWith('/issue/ACME-50')) {
        return { fields: { labels: [], fixVersions: [], project: { key: 'ACME' }, status: { name: 'In Progress', statusCategory: { key: 'indeterminate' } } } };
      }
      if (method === 'GET' && path.startsWith('/search/jql')) {
        const jql = decodeURIComponent(path);
        searches.push(jql);
        if (o.searchFails && jql.includes(o.searchFails.only)) throw new Error(o.searchFails.message);
        const rows = jql.includes('linkedIssues') ? o.siblings : jql.includes('summary ~') ? o.titleHits : undefined;
        return { issues: (rows ?? []).map((r) => ({ key: r.key, fields: { summary: r.summary } })) };
      }
      return { key: 'ACME-77' };
    });
  };
  const file = async (...args: string[]) => {
    const p = new Command();
    p.exitOverride();
    registerCreate(p);
    await p.parseAsync(['node', 'jira', 'create', '--type', 'Task', '--title', TITLE, '--desc', PLAIN, ...HOME, ...args]);
  };
  const created = () => mockRequest.mock.calls.some((x) => x[0] === 'POST' && x[1] === '/issue');
  const stderr = () => errs.join('\n');
  const FU = ['--follow-up-of', 'ACME-50'];
  const BACKLOG = ['--labels', 'standalone', '--backlog', '--proposed-version', 'backlog', '--why', 'waits for the next release to take it'];
  const SIBLING: Open = { key: 'ACME-60', summary: 'Something else that a worker filed earlier' };

  beforeEach(() => {
    vi.clearAllMocks();
    vi.spyOn(console, 'log').mockImplementation(() => {});
    errs = [];
    vi.spyOn(console, 'error').mockImplementation((...a: unknown[]) => { errs.push(a.map(String).join(' ')); });
    vi.spyOn(process, 'exit').mockImplementation((() => { throw new Error('exit'); }) as never);
  });

  it('a follow-up of a parent that already has an open follow-up is refused, naming the open one and the way out', async () => {
    play({ siblings: [SIBLING] });
    await expect(file(...FU)).rejects.toThrow('exit');
    expect(stderr()).toMatch(/ACME-60.*extend ACME-60 with jira comment, or pass --new-reason <why>/s);
    expect(created()).toBe(false);
    expect(searches.some((j) => /linkedIssues\("?ACME-50"?\)/.test(j) && /statusCategory != Done/.test(j))).toBe(true);
  });

  it('control: a follow-up of a parent with no open follow-up files', async () => {
    play();
    await file(...FU);
    expect(created()).toBe(true);
  });

  it('the open follow-up search counts a remainder sibling as well as a residual one, and neither label is a topic term', async () => {
    play();
    await file(...FU);
    expect(searches.some((j) => /linkedIssues/.test(j) && /labels in \("residual", "remainder"\)/.test(j))).toBe(true);
    expect([...topicTerms('a title', '', ['remainder', 'residual']).keys()].filter((k) => k.startsWith('label:'))).toEqual([]);
  });

  it('the open follow-up search quotes every label in its list, remainder being a reserved JQL word Jira answers 400 to bare', async () => {
    play();
    await file(...FU);
    const sibling = searches.find((j) => j.includes('linkedIssues'))!;
    const list = /labels in \(([^)]*)\)/.exec(sibling)![1]!;
    expect(list.split(',').map((s) => s.trim()).every((s) => /^"[^"]+"$/.test(s))).toBe(true);
    expect(list).toContain('"remainder"');
  });

  it('control: the quoted parent key in the same search is unchanged by the label quoting', async () => {
    play();
    await file(...FU);
    expect(searches.some((j) => /issue in linkedIssues\("[A-Z]+-\d+"\)/.test(j))).toBe(true);
  });

  it('--new-reason files it past the open follow-up and says so on stderr', async () => {
    play({ siblings: [SIBLING] });
    await file(...FU, '--new-reason', 'a different defect in the same area');
    expect(created()).toBe(true);
    expect(stderr()).toMatch(/--new-reason: a different defect in the same area/);
  });

  it('an empty --new-reason is refused before any request', async () => {
    play({ siblings: [SIBLING] });
    await expect(file(...FU, '--new-reason', '  ')).rejects.toThrow(/--new-reason needs the reason/);
    expect(mockRequest.mock.calls).toEqual([]);
  });

  it('a linked ticket older than the parent is its ancestor, not a sibling: it does not refuse', async () => {
    play({ siblings: [{ key: 'ACME-40', summary: 'The ancestor' }] });
    await file(...FU);
    expect(created()).toBe(true);
  });

  it('a residual with a class but no area falls back to the parent-keyed match', async () => {
    play({ siblings: [SIBLING] });
    await expect(file('--residual-of', 'ACME-50', '--fu-class', 'escape', '--class', 'shell-quoting')).rejects.toThrow('exit');
    expect(stderr()).toMatch(/extend ACME-60 with jira comment/);
    expect(created()).toBe(false);
  });

  it('control: a residual with a class and an area keeps its own class-area match and is not read against the parent', async () => {
    play({ siblings: [SIBLING] });
    await file('--residual-of', 'ACME-50', '--fu-class', 'escape', '--class', 'shell-quoting', '--area', 'cr scripts');
    expect(created()).toBe(true);
    expect(searches.some((j) => j.includes('linkedIssues'))).toBe(false);
  });

  it('a close open title is refused, with no parent named', async () => {
    play({ titleHits: [{ key: 'ACME-61', summary: NEAR }] });
    await expect(file(...BACKLOG)).rejects.toThrow('exit');
    expect(stderr()).toMatch(/ACME-61.*extend ACME-61 with jira comment, or pass --new-reason <why>/s);
    expect(created()).toBe(false);
  });

  it('control: an unrelated open title files', async () => {
    play({ titleHits: [{ key: 'ACME-61', summary: 'Doctor: the ssh probe times out on a cold start' }] });
    await file(...BACKLOG);
    expect(created()).toBe(true);
  });

  it('an open follow-up on the second page of the search is found', async () => {
    play();
    const base = mockRequest.getMockImplementation()!;
    mockRequest.mockImplementation(async (method: string, path: string, body?: unknown) => {
      const jql = decodeURIComponent(path);
      if (method === 'GET' && path.startsWith('/search/jql') && jql.includes('linkedIssues')) {
        const second = path.includes('nextPageToken=');
        return second
          ? { issues: [{ key: 'ACME-60', fields: { summary: SIBLING.summary } }] }
          : { issues: [{ key: 'ACME-30', fields: { summary: 'The ancestor' } }], nextPageToken: 'page-2' };
      }
      return base(method, path, body);
    });
    await expect(file(...FU)).rejects.toThrow('exit');
    expect(stderr()).toMatch(/extend ACME-60 with jira comment/);
  });

  it.each([
    ['open follow-up', 'linkedIssues', 'HTTP 400: bad JQL'],
    ['open follow-up', 'linkedIssues', 'HTTP 500: server error'],
    ['open follow-up', 'linkedIssues', 'fetch failed'],
    ['close title', 'summary ~', 'HTTP 400: bad JQL'],
    ['close title', 'summary ~', 'HTTP 500: server error'],
    ['close title', 'summary ~', 'fetch failed'],
  ])('a failed %s search (on %s: %s) refuses the create', async (_name, only, message) => {
    play({ searchFails: { only, message } });
    await expect(file(...FU)).rejects.toThrow('exit');
    expect(stderr()).toContain(`jira create refused, nothing was filed: the duplicate search failed (${message})`);
    expect(created()).toBe(false);
  });

  it('every duplicate search quotes the project key', async () => {
    play();
    await file(...FU);
    expect(searches.length).toBeGreaterThanOrEqual(2);
    expect(searches.every((j) => j.includes('project = "ACME"'))).toBe(true);
  });
});

describe('create — a Bug filed from a chief session carries chief-miss or says it is not one', () => {
  let errs: string[];
  let saved: string | undefined;
  const file = async (type: string, ...args: string[]) => {
    const p = new Command();
    p.exitOverride();
    registerCreate(p);
    await p.parseAsync(['node', 'jira', 'create', '--type', type, '--title', 'Ship loop: a bug filed by a test', '--desc', PLAIN, ...HOME, '--backlog', '--proposed-version', 'backlog', '--why', 'waits for the next release', ...args]);
  };
  const posted = () => mockRequest.mock.calls.find((x) => x[0] === 'POST' && x[1] === '/issue');

  beforeEach(() => {
    vi.clearAllMocks();
    saved = process.env['HIMMEL_CONSOLE'];
    errs = [];
    vi.spyOn(console, 'log').mockImplementation(() => {});
    vi.spyOn(console, 'error').mockImplementation((...a: unknown[]) => { errs.push(a.map(String).join(' ')); });
    vi.spyOn(process, 'exit').mockImplementation((() => { throw new Error('exit'); }) as never);
    mockRequest.mockImplementation(async (method: string, path: string) => {
      if (method === 'GET' && path.endsWith('/versions')) return [{ name: 'v1.1.3', released: false }];
      if (method === 'GET' && path.startsWith('/search/jql')) return { issues: [] };
      return { key: 'ACME-77' };
    });
  });
  afterEach(() => {
    if (saved === undefined) delete process.env['HIMMEL_CONSOLE'];
    else process.env['HIMMEL_CONSOLE'] = saved;
  });

  it('a Bug from a chief session with neither the label nor the flag is refused, naming both', async () => {
    process.env['HIMMEL_CONSOLE'] = '1';
    await expect(file('Bug', '--labels', 'standalone')).rejects.toThrow('exit');
    expect(errs.join('\n')).toMatch(/chief-miss/);
    expect(errs.join('\n')).toMatch(/--not-chief-miss/);
    expect(posted()).toBeUndefined();
  });

  it('a Bug from a chief session carrying chief-miss files', async () => {
    process.env['HIMMEL_CONSOLE'] = '1';
    await file('Bug', '--labels', 'standalone,chief-miss');
    expect(posted()).toBeDefined();
  });

  it('a Bug from a chief session with --not-chief-miss files and carries no chief-miss label', async () => {
    process.env['HIMMEL_CONSOLE'] = '1';
    await file('Bug', '--labels', 'standalone', '--not-chief-miss');
    const body = posted()![2] as { fields: { labels: string[] } };
    expect(body.fields.labels).not.toContain('chief-miss');
  });

  it('control: a Bug outside a chief session files with neither', async () => {
    delete process.env['HIMMEL_CONSOLE'];
    await file('Bug', '--labels', 'standalone');
    expect(posted()).toBeDefined();
  });

  it('control: a Task from a chief session is not asked', async () => {
    process.env['HIMMEL_CONSOLE'] = '1';
    await file('Task', '--labels', 'standalone');
    expect(posted()).toBeDefined();
  });
});

describe('create — topic search over open tickets', () => {
  type Held = { key: string; summary: string; what: string; status?: string; labels?: string[] };
  const NEW_TITLE = 'Planning & tracking: chief helpers and the release manager place work by four rules';
  const NEW_WHAT =
    'The chief helpers (chief-kit scripts and chief-sections docs) and the release-manager skill place work by the four simple placement rules only: operator ask or emergency goes to the current version; High and Highest go to the current version; below High goes to the backlog. No helper waits on, queues or requires a release-manager row.';
  const HELD_11001: Held = {
    key: 'ACME-11001',
    summary: 'Planning & tracking: filing places a ticket by the four rules, no release-manager round trip',
    what: 'Filing places a ticket by the four placement rules directly (operator ask or emergency: current version; High and Highest: current; below High: backlog), writing fixVersion at create time; no INTAKE request, no release-manager run, and the launch lint accepts the result. The release-manager internals left behind are retired.',
    status: 'To Do',
    labels: ['core', 'operator-directed', 'standalone'],
  };
  const UNRELATED: Held = {
    key: 'ACME-9000',
    summary: 'Doctor: the ssh probe times out on a cold start',
    what: 'The doctor C53 check runs ssh -G against every host and times out when the connection cache is cold, so the report shows a false failure.',
    status: 'In Progress',
  };
  let held: Held[];
  let searches: string[];
  let errs: string[];
  const adf = (what: string) => ({
    type: 'doc',
    version: 1,
    content: [
      { type: 'heading', attrs: { level: 2 }, content: [{ type: 'text', text: 'What' }] },
      { type: 'paragraph', content: [{ type: 'text', text: what }] },
      { type: 'heading', attrs: { level: 2 }, content: [{ type: 'text', text: 'Why' }] },
      { type: 'paragraph', content: [{ type: 'text', text: 'because' }] },
    ],
  });
  const play = () => {
    searches = [];
    mockRequest.mockImplementation(async (method: string, path: string) => {
      if (method === 'GET' && path.endsWith('/versions')) return [{ name: 'v1.1.3', released: false }];
      if (method === 'GET' && path.startsWith('/search/jql')) {
        const jql = decodeURIComponent(path);
        searches.push(jql);
        const rows = jql.includes('text ~') ? held : [];
        return {
          issues: rows.map((r) => ({
            key: r.key,
            fields: { summary: r.summary, status: { name: r.status ?? 'To Do' }, labels: r.labels ?? [], description: adf(r.what) },
          })),
        };
      }
      return { key: 'ACME-77' };
    });
  };
  const fileTopic = async (title: string, what: string, ...args: string[]) => {
    const p = new Command();
    p.exitOverride();
    registerCreate(p);
    const desc = PLAIN.replace('## What\nfilled', `## What\n${what}`);
    await p.parseAsync(['node', 'jira', 'create', '--type', 'Task', '--title', title, '--desc', desc, ...HOME, '--labels', 'standalone', '--backlog', '--proposed-version', 'backlog', '--why', 'waits for the next release to take it', ...args]);
  };
  const created = () => mockRequest.mock.calls.some((x) => x[0] === 'POST' && x[1] === '/issue');
  const stderr = () => errs.join('\n');

  beforeEach(() => {
    vi.clearAllMocks();
    held = [];
    vi.spyOn(console, 'log').mockImplementation(() => {});
    errs = [];
    vi.spyOn(console, 'error').mockImplementation((...a: unknown[]) => { errs.push(a.map(String).join(' ')); });
    vi.spyOn(process, 'exit').mockImplementation((() => { throw new Error('exit'); }) as never);
  });

  it('a ticket on the topic of an open one with different wording is refused and names it (the 11190 / 11001 pair)', async () => {
    held = [UNRELATED, HELD_11001];
    play();
    await expect(fileTopic(NEW_TITLE, NEW_WHAT)).rejects.toThrow('exit');
    expect(stderr()).toMatch(/ACME-11001.*To Do.*extend ACME-11001 with jira comment, or pass --new-reason <why>/s);
    expect(stderr()).not.toMatch(/ACME-9000/);
    expect(created()).toBe(false);
    expect(searches.some((j) => /text ~/.test(j) && /statusCategory != Done/.test(j) && /project = "ACME"/.test(j))).toBe(true);
  });

  it('the closest candidates are printed best first, with key, title and status', async () => {
    const SECOND: Held = { ...HELD_11001, key: 'ACME-11002', summary: 'Planning & tracking: the release-manager skill documents its placement rules', what: 'The release-manager skill documents the placement rules in one section, with an example for the current version and one for the backlog, and a link to the chief docs.', status: 'In Progress' };
    held = [SECOND, HELD_11001];
    play();
    await expect(fileTopic(NEW_TITLE, NEW_WHAT)).rejects.toThrow('exit');
    const out = stderr();
    expect(out).toMatch(/ACME-11001 \("Planning & tracking: filing places[^)]*", To Do\)/);
    expect(out).toMatch(/ACME-11002 \("Planning & tracking: the release-manager skill[^)]*", In Progress\)/);
    expect(out.indexOf('ACME-11001')).toBeLessThan(out.indexOf('ACME-11002'));
  });

  it('a matching ticket on the second page of the search is found', async () => {
    held = [HELD_11001];
    play();
    const base = mockRequest.getMockImplementation()!;
    mockRequest.mockImplementation(async (method: string, path: string, body?: unknown) => {
      if (method === 'GET' && path.startsWith('/search/jql') && decodeURIComponent(path).includes('text ~')) {
        const first = await base(method, path.replace(/&nextPageToken=.*/, ''), body) as { issues: unknown[] };
        return path.includes('nextPageToken=') ? first : { issues: [{ key: 'ACME-9001', fields: { summary: UNRELATED.summary, status: { name: 'To Do' }, labels: [] } }], nextPageToken: 'page-2' };
      }
      return base(method, path, body);
    });
    await expect(fileTopic(NEW_TITLE, NEW_WHAT)).rejects.toThrow('exit');
    expect(stderr()).toMatch(/ACME-11001/);
    expect(created()).toBe(false);
  });

  it('a short title with a What section that holds the topic is still checked', async () => {
    held = [HELD_11001];
    play();
    await expect(fileTopic('Placement rules', NEW_WHAT)).rejects.toThrow('exit');
    expect(stderr()).toMatch(/ACME-11001/);
    expect(created()).toBe(false);
  });

  it('control: an open ticket on another topic does not refuse', async () => {
    held = [UNRELATED];
    play();
    await fileTopic(NEW_TITLE, NEW_WHAT);
    expect(created()).toBe(true);
  });

  it('chief-miss is a generic label: it adds no topic term, so two tickets sharing only it do not match', () => {
    expect(topicTerms('t', 'w', ['chief-miss']).has('label:chief-miss')).toBe(false);
  });

  it('control: a non-generic label still adds a topic term', () => {
    expect(topicTerms('t', 'w', ['fl-suite-x']).has('label:fl-suite-x')).toBe(true);
  });

  it('--new-reason files it past the topic match, records the reason, and runs no search', async () => {
    held = [HELD_11001];
    play();
    await fileTopic(NEW_TITLE, NEW_WHAT, '--new-reason', 'it retires the helper scripts, 11001 only files');
    expect(created()).toBe(true);
    expect(stderr()).toMatch(/--new-reason: it retires the helper scripts, 11001 only files/);
    expect(searches).toEqual([]);
  });

  it.each(['HTTP 400: bad JQL', 'HTTP 500: server error', 'fetch failed'])('a topic search that fails (%s) refuses the create', async (message) => {
    play();
    const base = mockRequest.getMockImplementation()!;
    mockRequest.mockImplementation(async (method: string, path: string, body?: unknown) => {
      if (method === 'GET' && path.startsWith('/search/jql') && decodeURIComponent(path).includes('text ~')) throw new Error(message);
      return base(method, path, body);
    });
    await expect(fileTopic(NEW_TITLE, NEW_WHAT)).rejects.toThrow('exit');
    expect(stderr()).toContain(`jira create refused, nothing was filed: the duplicate search failed (${message})`);
    expect(created()).toBe(false);
  });

  const CASE_1_TITLE = 'Safety & enforcement: the live-settings guard refuses a read-only command that names no settings file';
  const CASE_1_WHAT = 'block-edit-live-settings stops refusing a Bash command that names no path under .claude/ and no settings file.';
  const CASE_1_HELD: Held[] = [
    {
      key: 'ACME-11802',
      summary: 'impacted-suites.sh --runner has no mapping for scripts/api-lane/*.test.mjs although pr-check step 3.6 lists node --test for them',
      what: 'impacted-suites.sh --runner refuses claude-api.test.mjs with exit 2 ("no CI-runner mapping ... refusing to guess"), while the --plan output lists that suite as LOCAL ("CI has no runner for it") and pr-check step 3.6\'s local-only table names node --test <path> for the api-lane suites. The two disagree. Make --runner print the table\'s command for that suite family, or make the plan and the table stop naming it.',
      labels: ['backlog', 'residual', 'standalone'],
    },
    {
      key: 'ACME-11803',
      summary: 'Safety & enforcement: a shell command cannot write a memory note around the memory guard',
      what: 'guard-memory-capture.sh is wired on Edit/Write only. A Bash redirect, sed -i, cp, mv or a python3 script that writes into the auto-memory dir reaches the file unseen (the SessionStart state check says so itself). Add the Bash-side twin: refuse a write-shaped command whose target resolves into the memory dir, the way block-write-into-main-checkout.sh does for the primary checkout. Allow the snapshot tool (memory-snapshot.sh) by literal path.',
      labels: ['core'],
    },
    {
      key: 'ACME-11594',
      summary: 'Safety & enforcement: each shell guard runs only for the commands it is about',
      what: 'One structural round, then stop: (1) give each guard its own hook entry with an "if" filter, so most guards never start for most commands and the rest run side by side; (2) move the fences that are really about files (live settings, main checkout, secrets, config) to permission deny rules and the sandbox, which judge the file touched, not the command text; (3) one shared corpus of commands that must pass, run against every guard in CI, seeded with the refusals from this audit; (4) set fail-closed-on-timeout only on the true security fences.',
      labels: ['core', 'operator-directed', 'phase:design', 'standalone'],
    },
  ];
  const CASE_2_TITLE = 'Fleet orchestration: dependency chains order the work, files never hold it';
  const CASE_2_WHAT = 'One design, then its build: the dispatcher lists a ticket whose file scope is unknown; every dependency lives in a dependency chain that is checked again before a merge and measured; a merge conflict is solved as a step (mechanical conflicts by code, an ownerless conflicted PR by a resume worker). The file-hold barrier\'s removal stays with its own spec.';
  const CASE_2_HELD: Held[] = [
    {
      key: 'ACME-10690',
      summary: 'Fleet orchestration: a scoped worker\'s Ticket and Owns keys stay out of the dispatch list',
      what: 'Make the listing hold the ticket keys a scoped worker declares in its > **Ticket:** and > **Owns:** lines, the same as it does for a worker with no write scope.',
      labels: ['residual', 'standalone'],
    },
    {
      key: 'ACME-10689',
      summary: 'Fleet orchestration: a worker in another chain\'s manifest keeps its family out of the list',
      what: 'Decide whether the next-dispatchable listing should read manifests of other chains in the same folder, and if so make it hold those workers\' family tickets.',
      labels: ['residual', 'standalone'],
    },
  ];

  it('case 1 (11804): open tickets that share only a few generic words do not refuse the filing', async () => {
    held = CASE_1_HELD;
    play();
    await fileTopic(CASE_1_TITLE, CASE_1_WHAT);
    expect(created()).toBe(true);
    expect(stderr()).not.toMatch(/already hold this topic/);
  });

  it('case 2 (11805): open tickets in the same sector with a few shared words do not refuse the filing', async () => {
    held = CASE_2_HELD;
    play();
    await fileTopic(CASE_2_TITLE, CASE_2_WHAT);
    expect(created()).toBe(true);
    expect(stderr()).not.toMatch(/already hold this topic/);
  });

  it('a shared Sector is no evidence of the same subject: it counts as no shared term', () => {
    const a = topicTerms('the guard refuses commands', 'the guard refuses commands naming nothing', [], 'Safety');
    const b = topicTerms('the guard refuses commands', 'the guard refuses commands naming nothing', [], 'Safety');
    const plainA = topicTerms('the guard refuses commands', 'the guard refuses commands naming nothing');
    expect(topicOverlap(a, b).shared).toBe(topicOverlap(plainA, plainA).shared);
  });

  it('the refusal names the words the new ticket and the open one share', async () => {
    held = [HELD_11001];
    play();
    await expect(fileTopic(NEW_TITLE, NEW_WHAT)).rejects.toThrow('exit');
    expect(stderr()).toMatch(/ACME-11001 \("[^"]*", To Do\) on the words [^;\n]*\bplacement\b[^;\n]*\boperator\b/);
  });

  describe('the counted ledger', () => {
    let ledger: string;
    const rows = () => (existsSync(ledger) ? readFileSync(ledger, 'utf8').trim().split('\n').filter(Boolean).map((l) => JSON.parse(l) as Record<string, unknown>) : []);
    beforeEach(() => {
      ledger = join(baseRoot, 'topic-check.jsonl');
      vi.stubEnv('HIMMEL_TOPIC_LEDGER', ledger);
    });

    it('a refusal appends one row: the title, the matched keys and no override', async () => {
      held = [HELD_11001];
      play();
      await expect(fileTopic(NEW_TITLE, NEW_WHAT)).rejects.toThrow('exit');
      const all = rows();
      expect(all).toHaveLength(1);
      expect(all[0]).toMatchObject({ kind: 'refused', title: NEW_TITLE, keys: ['ACME-11001'], override: false });
    });

    it('an override appends one row for the same title with override set', async () => {
      held = [HELD_11001];
      play();
      await fileTopic(NEW_TITLE, NEW_WHAT, '--new-reason', 'it retires the helper scripts, 11001 only files');
      const all = rows();
      expect(all).toHaveLength(1);
      expect(all[0]).toMatchObject({ kind: 'override', title: NEW_TITLE, override: true });
    });

    it('a filing the check lets through appends no row', async () => {
      held = [UNRELATED];
      play();
      await fileTopic(NEW_TITLE, NEW_WHAT);
      expect(created()).toBe(true);
      expect(rows()).toEqual([]);
    });

    it('a ledger that cannot be written does not stop the filing', async () => {
      writeFileSync(join(baseRoot, 'a-file'), '');
      vi.stubEnv('HIMMEL_TOPIC_LEDGER', join(baseRoot, 'a-file', 'x.jsonl'));
      held = [UNRELATED];
      play();
      await fileTopic(NEW_TITLE, NEW_WHAT, '--new-reason', 'a reason');
      expect(created()).toBe(true);
      expect(stderr()).toMatch(/topic ledger.*not written/);
    });
  });
});

describe('create — placed by the four rules (S2)', () => {
  let root: string;
  let errs: string[];
  type Setup = { ledgerFrozen?: boolean; jiraFrozen?: boolean; declared?: boolean; jiraCurrent?: string; extraVersion?: string };
  type Parent = { versions?: string[]; done?: boolean; fail?: boolean };
  let parent: Parent = {};
  let parentLabels: string[] = [];
  const WORDS = 'Approved one more round';

  const release = async (...args: string[]) => {
    const p = new Command();
    p.exitOverride();
    registerRelease(p);
    await p.parseAsync(['node', 'jira', 'release', ...args]);
  };
  const setup = async (o: Setup = {}) => {
    const vf = join(root, 'verbatim.txt');
    writeFileSync(vf, 'R1 = v1.1.3\n');
    if (o.declared !== false) {
      await release('operator', 'declare', 'R1', '--versions', 'v1.1.3,v1.1.4', '--decision', '214', '--verbatim-file', vf);
      if (o.ledgerFrozen !== false) await release('operator', 'freeze', 'R1', '--version', 'v1.1.3', '--keys', 'ACME-1', '--decision', '104', '--verbatim-file', vf);
    }
    const jiraFrozen = o.jiraFrozen ?? true;
    const current = o.jiraCurrent ?? 'v1.1.3';
    mockRequest.mockImplementation(async (method: string, path: string) => {
      if (method === 'GET' && path.endsWith('/versions')) {
        return [
          ...(current === 'v1.1.4' ? [{ name: 'v1.1.3', released: true }] : [{ name: 'v1.1.3', released: false, description: jiraFrozen ? 'frozen: 2026-10-20' : '' }]),
          { name: 'v1.1.4', released: false },
          ...(o.extraVersion ? [{ name: o.extraVersion, released: false }] : []),
        ];
      }
      if (method === 'GET' && path.startsWith('/search/jql')) return { issues: [] };
      if (method === 'GET' && path.startsWith('/issue/ACME-5?')) {
        if (parent.fail) throw new Error('Jira unavailable');
        return {
          fields: {
            project: { key: 'ACME' }, priority: { name: 'Medium' },
            status: { name: parent.done ? 'Done' : 'In Progress', statusCategory: { key: parent.done ? 'done' : 'indeterminate' } },
            fixVersions: (parent.versions ?? ['v1.1.3']).map((name) => ({ name })),
          },
        };
      }
      if (method === 'GET' && path.startsWith('/issue/ACME-3?')) return { fields: { labels: parentLabels, status: { statusCategory: { key: 'indeterminate' } }, fixVersions: [] } };
      if (method === 'GET' && path.includes('/issue/')) return { fields: { labels: [], status: { name: 'To Do' }, fixVersions: [] } };
      return { key: 'ACME-77' };
    });
  };
  const file = async (type: string, ...args: string[]) => {
    const p = new Command();
    p.exitOverride();
    registerCreate(p);
    await p.parseAsync(['node', 'jira', 'create', '--type', type, '--title', 'the console loses a worker', '--desc', PLAIN, ...HOME, ...args]);
  };
  const posts = () => mockRequest.mock.calls.filter((x) => x[0] === 'POST' && x[1] === '/issue');
  const refuses = async (run: Promise<unknown>, re: RegExp) => {
    const e = await run.then(() => null, (x: Error) => x);
    expect(e).not.toBeNull();
    expect(`${e!.message}\n${errs.join('\n')}`).toMatch(re);
  };
  const issue = () => (posts()[0]![2] as { fields: { fixVersions?: { name: string }[]; labels?: string[]; priority?: unknown } }).fields;
  const jsonl = (...path: string[]) => {
    try {
      return readFileSync(join(root, ...path), 'utf8').split('\n').filter(Boolean).map((l) => JSON.parse(l) as Record<string, unknown>);
    } catch (e) {
      if ((e as NodeJS.ErrnoException).code === 'ENOENT') return [];
      throw e;
    }
  };
  const ledger = () => jsonl('adm.jsonl');
  const filed = () => ledger().filter((r) => r['kind'] === 'filed');
  const requests = () => jsonl('state', 'R1', 'requests.jsonl');
  const operatorRows = () => jsonl('state', 'R1', 'operator.jsonl').filter((o) => o['kind'] === 'decision');
  const decisionFile = () => {
    mkdirSync(join(root, 'specs', 'decisions'), { recursive: true });
    writeFileSync(join(root, 'specs', 'decisions', 'verbatim-decision-9-op.txt'), 'Operator, verbatim:\n\n"Approved one more round"\n\nAnswering the ask on ACME-1: stop and park.\n');
  };

  beforeEach(() => {
    vi.clearAllMocks();
    vi.spyOn(console, 'log').mockImplementation(() => {});
    errs = [];
    vi.spyOn(console, 'error').mockImplementation((s: unknown) => { errs.push(String(s)); });
    vi.spyOn(process, 'exit').mockImplementation(((c?: number) => { throw new Error(`exit ${c}`); }) as never);
    parent = {};
    parentLabels = [];
    root = mkdtempSync(join(tmpdir(), 'create-rules-'));
    vi.stubEnv('HIMMEL_RELEASE_STATE_DIR', join(root, 'state'));
    vi.stubEnv('HIMMEL_RELEASE_KEY_DIR', join(root, 'keys'));
    vi.stubEnv('HIMMEL_ADMISSIONS_LEDGER', join(root, 'adm.jsonl'));
    vi.stubEnv('HIMMEL_RELEASE_MANAGER', '');
    vi.stubEnv('HIMMEL_CONSOLE_LEG', '');
  });
  afterEach(() => {
    vi.unstubAllEnvs();
    process.exitCode = undefined;
    rmSync(root, { recursive: true, force: true });
  });

  it('R1: an operator-directed Medium Task with no flag is filed into current, with one filed row and no request', async () => {
    await setup();
    await file('Task', '--labels', 'operator-directed');
    expect(issue().fixVersions).toEqual([{ name: 'v1.1.3' }]);
    expect(issue().labels).not.toContain('proposed-v1.1.3');
    expect(filed()).toEqual([expect.objectContaining({ version: 'v1.1.3', key: 'ACME-77', ground: 'rules:operator-ask:label' })]);
    expect(requests().filter(notArrival)).toEqual([]);
    expect(errs.join('\n')).toMatch(/jira: placed ACME-77 in v1\.1\.3 by rules:operator-ask:label/);
  });

  it('R2: a Highest Task with no flag is filed into current by rules:serious:Highest, with no INTAKE', async () => {
    await setup();
    await file('Task', '--priority', 'Highest');
    expect(issue().fixVersions).toEqual([{ name: 'v1.1.3' }]);
    expect(filed()).toEqual([expect.objectContaining({ version: 'v1.1.3', ground: 'rules:serious:Highest' })]);
    expect(requests().filter(notArrival)).toEqual([]);
  });

  it('R3: a Medium Task with no flag goes to the backlog: status Backlog only, no version, no INTAKE', async () => {
    await setup();
    await file('Task');
    expect(issue().fixVersions).toBeUndefined();
    expect(issue().labels ?? []).not.toContain('backlog');
    expect(requests()).toEqual([]);
    expect(filed()).toEqual([]);
  });

  it('R4: an operator ask naming v1.1.4 is filed into v1.1.4 with a filed row for it', async () => {
    await setup();
    await file('Task', '--labels', 'operator-directed', '--proposed-version', 'v1.1.4');
    expect(issue().fixVersions).toEqual([{ name: 'v1.1.4' }]);
    expect(filed()).toEqual([expect.objectContaining({ version: 'v1.1.4', ground: 'rules:operator-named:v1.1.4' })]);
    expect(requests().filter(notArrival)).toEqual([]);
  });

  it.each([
    ['regression'],
    ['update-item'],
  ])('R5: a Low Task labelled %s in frozen current is only proposed: no version, proposed-v1.1.3, an INTAKE, no filed row', async (label) => {
    await setup();
    await file('Task', '--priority', 'Low', '--labels', label);
    expect(issue().fixVersions).toBeUndefined();
    expect(issue().labels).toContain('proposed-v1.1.3');
    expect(requests()).toEqual([expect.objectContaining({ verb: 'INTAKE', key: 'ACME-77', to_v: 'v1.1.3' })]);
    expect(filed()).toEqual([]);
  });

  it('R5: a Low Task filed with --gate critical in frozen current is only proposed, with the gate in the INTAKE evidence', async () => {
    await setup();
    await file('Task', '--priority', 'Low', '--gate', 'critical');
    expect(issue().fixVersions).toBeUndefined();
    expect(issue().labels).toContain('proposed-v1.1.3');
    expect(requests()).toEqual([expect.objectContaining({ to_v: 'v1.1.3', evidence: expect.objectContaining({ rule: 'rules:label:gate-critical' }) })]);
    expect(filed()).toEqual([]);
  });

  it.each([
    [['--labels', 'regression'], 'rules:label:regression'],
    [['--labels', 'update-item'], 'rules:label:update-item'],
    [['--gate', 'critical'], 'rules:label:gate-critical'],
  ])('R6: the same Low Task (%j) with current unfrozen is filed into v1.1.3 with a filed row', async (args, ground) => {
    await setup({ ledgerFrozen: false, jiraFrozen: false });
    await file('Task', '--priority', 'Low', ...args);
    expect(issue().fixVersions).toEqual([{ name: 'v1.1.3' }]);
    expect(filed()).toEqual([expect.objectContaining({ version: 'v1.1.3', ground })]);
    expect(requests().filter(notArrival)).toEqual([]);
  });

  it('R7: a Medium Bug labelled user-facing is filed into current when it is unfrozen', async () => {
    await setup({ ledgerFrozen: false, jiraFrozen: false });
    await file('Bug', '--labels', 'user-facing');
    expect(issue().fixVersions).toEqual([{ name: 'v1.1.3' }]);
    expect(filed()).toEqual([expect.objectContaining({ ground: 'rules:label:user-facing' })]);
  });

  it('R7: the same Bug in frozen current is proposed', async () => {
    await setup();
    await file('Bug', '--labels', 'user-facing');
    expect(issue().fixVersions).toBeUndefined();
    expect(issue().labels).toContain('proposed-v1.1.3');
    expect(requests()).toHaveLength(1);
  });

  it.each([
    ['a Done parent', { done: true }],
    ['an open parent', {}],
  ] as Array<[string, Parent]>)('R8/R9: a follow-up (no --remainder) of %s in frozen v1.1.3 is a proposal, with rules:follow-up-of in the evidence', async (_n, p) => {
    await setup();
    parent = p;
    await file('Task', '--follow-up-of', 'ACME-5');
    expect(issue().fixVersions).toBeUndefined();
    expect(issue().labels).toContain('proposed-v1.1.3');
    expect(requests()).toEqual([expect.objectContaining({ to_v: 'v1.1.3', evidence: expect.objectContaining({ follow_up_of: 'ACME-5', rule: 'rules:follow-up-of:ACME-5' }) })]);
    expect(filed()).toEqual([]);
  });

  it('R10: a follow-up whose parent cannot be read is refused before the POST', async () => {
    await setup();
    parent = { fail: true };
    await refuses(file('Task', '--follow-up-of', 'ACME-5'), /ACME-5 cannot be read.*--fix-version/s);
    expect(posts()).toEqual([]);
  });

  it('R11 (guard): bad words on --backlog for an operator ask are refused before the POST with the words message', async () => {
    await setup();
    await refuses(file('Task', '--labels', 'operator-directed', '--backlog', '--proposed-version', 'backlog', '--why', 'waits for the next planning pass', '--decision', '999', '--words', 'not the words'), /no verbatim file/);
    expect(posts()).toEqual([]);
  });

  it('R25 (guard): bad words with an operator ask on a version path are refused before the POST with the words message', async () => {
    await setup();
    await refuses(file('Task', '--labels', 'operator-directed', '--proposed-version', 'v1.1.3', '--decision', '999', '--words', 'not the words'), /no verbatim file/);
    expect(posts()).toEqual([]);
  });

  it('R12: valid words are refused by the fence in a chief-spawned worker, and otherwise recorded before the filed row, which cites the record', async () => {
    await setup();
    decisionFile();
    vi.stubEnv('HIMMEL_CONSOLE_LEG', '1');
    await refuses(file('Task', '--decision', '9', '--words', WORDS), /chief-spawned worker/);
    expect(posts()).toEqual([]);
    vi.stubEnv('HIMMEL_CONSOLE_LEG', '');
    await file('Task', '--decision', '9', '--words', WORDS);
    const rows = operatorRows();
    expect(rows).toEqual([expect.objectContaining({ keys: ['ACME-77'], op: 'add', to_v: 'v1.1.3', verbatim: WORDS, words: 1 })]);
    expect(filed()).toEqual([expect.objectContaining({ version: 'v1.1.3', ground: 'rules:operator-ask:words', ruling: rows[0]!['id'] })]);
    expect(requests().filter(notArrival)).toEqual([]);
  });

  it('R13 (guard): --gate must:<ref> keeps today\'s path: current, and an admissions row with no kind', async () => {
    await setup();
    await file('Task', '--gate', 'must:D1');
    expect(issue().fixVersions).toEqual([{ name: 'v1.1.3' }]);
    expect(ledger()).toEqual([expect.objectContaining({ version: 'v1.1.3', gate: 'must:D1', key: 'ACME-77' })]);
    expect(ledger()[0]!['kind']).toBeUndefined();
    expect(filed()).toEqual([]);
  });

  it('R18: ledger frozen but no frozen: line in Jira is refused before the POST, naming both sources', async () => {
    await setup({ jiraFrozen: false });
    await refuses(file('Task', '--labels', 'operator-directed', '--proposed-version', 'v1.1.3'), /ledger.*Jira|Jira.*ledger/s);
    expect(posts()).toEqual([]);
  });

  it('R27: an unreadable declaration is refused before the POST and names --fix-version', async () => {
    await setup();
    vi.stubEnv('HIMMEL_RELEASE_KEY_DIR', join(root, 'no-keys'));
    await refuses(file('Task', '--labels', 'operator-directed', '--proposed-version', 'v1.1.3'), /the rules cannot place this ticket; pass --fix-version/);
    expect(posts()).toEqual([]);
  });

  it('R28: a declared current that differs from Jira\'s earliest unreleased version is refused, naming both', async () => {
    await setup({ jiraCurrent: 'v1.1.4' });
    await refuses(file('Task', '--labels', 'operator-directed'), /v1\.1\.3.*v1\.1\.4/s);
    expect(posts()).toEqual([]);
  });

  it('R29: an unwritable admissions ledger refuses a version target before the POST', async () => {
    await setup();
    writeFileSync(join(root, 'blocked'), 'x');
    vi.stubEnv('HIMMEL_ADMISSIONS_LEDGER', join(root, 'blocked', 'adm.jsonl'));
    await refuses(file('Task', '--labels', 'operator-directed', '--proposed-version', 'v1.1.3'), /./);
    expect(posts()).toEqual([]);
  });

  it('R30: an operator ask naming a version Jira has open but the declaration does not is refused as not declared', async () => {
    await setup({ extraVersion: 'v9.9.9' });
    await refuses(file('Task', '--labels', 'operator-directed', '--proposed-version', 'v9.9.9'), /not declared/);
    expect(posts()).toEqual([]);
  });

  it('R23: a --remainder follow-up of a parent in frozen v1.1.3 is filed into v1.1.3 by rules:remainder-of', async () => {
    await setup();
    await file('Task', '--follow-up-of', 'ACME-5', '--remainder');
    expect(issue().fixVersions).toEqual([{ name: 'v1.1.3' }]);
    expect(filed()).toEqual([expect.objectContaining({ version: 'v1.1.3', ground: 'rules:remainder-of:ACME-5' })]);
    expect(requests().filter(notArrival)).toEqual([]);
  });

  it('R24: valid words with --backlog on an operator ask file status Backlog, no version, and an operator record with op none', async () => {
    await setup();
    decisionFile();
    await file('Task', '--labels', 'operator-directed', '--backlog', '--proposed-version', 'backlog', '--why', 'waits for the next planning pass', '--decision', '9', '--words', WORDS);
    expect(issue().fixVersions).toBeUndefined();
    expect(issue().labels ?? []).not.toContain('backlog');
    expect(operatorRows()).toEqual([expect.objectContaining({ keys: ['ACME-77'], op: 'none', to_v: null, verbatim: WORDS })]);
    expect(requests()).toEqual([]);
  });

  it('8420 A7 control: the create and move INTAKE for an unversioned key carries operator and no operator_record', async () => {
    await setup();
    decisionFile();
    const { queueBacklogIntake } = await import('./create.js');
    queueBacklogIntake('ACME-77', 'one more round', 'v1.1.3', true, {}, { decision: '9', words: WORDS });
    const [row] = operatorRows();
    expect(requests()).toEqual([expect.objectContaining({ verb: 'INTAKE', key: 'ACME-77', to_v: 'v1.1.3', evidence: expect.objectContaining({ operator: row['id'] }) })]);
    expect(requests()[0]['evidence']).not.toHaveProperty('operator_record');
  });

  it('R26: a Medium --residual-of is filed to the backlog: status Backlog, no version, no filed row', async () => {
    await setup();
    await file('Task', '--residual-of', 'ACME-3', '--fu-class', 'escape', '--class', 'routing');
    expect(issue().fixVersions).toBeUndefined();
    expect(issue().labels ?? []).not.toContain('backlog');
    expect(filed()).toEqual([]);
    expect(requests()).toEqual([]);
  });

  it.each([[true], [false]])('R31: a depth-1 --residual-of with --gate critical only proposes (frozen %s): no version, proposed-v1.1.3, an INTAKE, no filed row', async (frozen) => {
    await setup({ ledgerFrozen: frozen, jiraFrozen: frozen });
    await file('Task', '--residual-of', 'ACME-3', '--fu-class', 'escape', '--class', 'routing', '--gate', 'critical');
    expect(issue().fixVersions).toBeUndefined();
    expect(issue().labels).toContain('proposed-v1.1.3');
    expect(requests()).toEqual([expect.objectContaining({ to_v: 'v1.1.3', evidence: expect.objectContaining({ rule: 'rules:residual-label:gate-critical' }) })]);
    expect(filed()).toEqual([]);
  });

  it('R33a: a depth-2 --residual-of with --gate critical in unfrozen current is proposed, never filed', async () => {
    await setup({ ledgerFrozen: false, jiraFrozen: false });
    parentLabels = ['residual-depth-1'];
    await file('Task', '--residual-of', 'ACME-3', '--fu-class', 'escape', '--class', 'routing', '--gate', 'critical');
    expect(issue().fixVersions).toBeUndefined();
    expect(issue().labels).toEqual(expect.arrayContaining(['proposed-v1.1.3', 'residual-depth-2']));
    expect(filed()).toEqual([]);
  });

  it('R34: a gated follow-up of an open parent in unfrozen current is filed into current by rules:label:gate-critical', async () => {
    await setup({ ledgerFrozen: false, jiraFrozen: false });
    await file('Task', '--follow-up-of', 'ACME-5', '--gate', 'critical');
    expect(issue().fixVersions).toEqual([{ name: 'v1.1.3' }]);
    expect(filed()).toEqual([expect.objectContaining({ ground: 'rules:label:gate-critical' })]);
  });

  it('R32: when the operator record write fails after the POST, PARTIAL names the record and the filed row, and no filed row is written', async () => {
    await setup();
    decisionFile();
    const base = mockRequest.getMockImplementation()!;
    mockRequest.mockImplementation(async (method: string, path: string, ...rest: unknown[]) => {
      if (method === 'POST' && path === '/issue') chmodSync(join(root, 'state', 'R1'), 0o500);
      return base(method, path, ...rest);
    });
    try {
      await refuses(file('Task', '--decision', '9', '--words', WORDS), /PARTIAL.*operator record.*filed row/s);
    } finally {
      chmodSync(join(root, 'state', 'R1'), 0o700);
    }
    expect(filed()).toEqual([]);
  });

  it('R35: an operator ask filed to the backlog with no --decision is refused before the POST, naming --decision and --words', async () => {
    await setup();
    await refuses(file('Task', '--labels', 'operator-directed', '--backlog', '--proposed-version', 'backlog', '--why', 'waits for the next planning pass'), /--decision.*--words/s);
    expect(posts()).toEqual([]);
  });

  it('R38: a Medium Task filed with --backlog gets status Backlog, no proposed-backlog label, and no request', async () => {
    await setup();
    await file('Task', '--backlog', '--proposed-version', 'backlog', '--why', 'waits for the next planning pass');
    expect(issue().labels ?? []).not.toContain('backlog');
    expect(requests()).toEqual([]);
  });

  describe('R37: a project no declaration names (the adopter path)', () => {
    it('places a Highest Task in Jira\'s earliest unreleased version and writes no filed row; a Medium Task goes to the backlog', async () => {
      await setup({ declared: false, jiraFrozen: false });
      await file('Task', '--priority', 'Highest');
      expect(issue().fixVersions).toEqual([{ name: 'v1.1.3' }]);
      expect(filed()).toEqual([]);
      mockRequest.mockClear();
      await file('Task');
      expect(issue().labels ?? []).not.toContain('backlog');
    });

    it('refuses a proposal naming --fix-version --chief-override and --gate must:<ref>, and refuses words', async () => {
      await setup({ declared: false });
      await refuses(file('Task', '--priority', 'Low', '--labels', 'regression'), /--fix-version --chief-override.*--gate must:/s);
      await refuses(file('Task', '--decision', '1', '--words', 'x'), /--decision|--words/);
      expect(posts()).toEqual([]);
    });

    it('refuses a Highest Task when Jira has no unreleased version', async () => {
      await setup({ declared: false });
      mockRequest.mockImplementation(async (method: string, path: string) => (method === 'GET' && path.endsWith('/versions') ? [{ name: 'v1.1.2', released: true }] : method === 'GET' ? { issues: [] } : { key: 'ACME-77' }));
      await refuses(file('Task', '--priority', 'Highest'), /no unreleased version/);
      expect(posts()).toEqual([]);
    });
  });

  describe('12509: every placement files its arrival request in the same command', () => {
    const arrivals = () => requests().filter((r) => r['from'] === 'arrive');
    const expectArrival = (mechanism: string, version = 'v1.1.3') => {
      expect(arrivals()).toEqual([expect.objectContaining({
        verb: 'INTAKE', key: 'ACME-77', from_v: null, to_v: version, state: 'open',
        evidence: expect.objectContaining({ rule: 'placement', mechanism }),
      })]);
      expect(errs.join('\n')).toMatch(new RegExp(`ARRIVAL-QUEUED ACME-77 ${version.replace(/\./g, '\\.')} Q-R1-`));
    };

    it('12509-C1: a Highest Bug placed by rule H files a create-rules arrival', async () => {
      await setup({ ledgerFrozen: false, jiraFrozen: false });
      await file('Bug', '--priority', 'Highest');
      expect(issue().fixVersions).toEqual([{ name: 'v1.1.3' }]);
      expectArrival('create-rules');
    });

    it('12509-C2: --fix-version v1.1.3 files a hand arrival', async () => {
      await setup({ ledgerFrozen: false, jiraFrozen: false });
      await file('Task', '--fix-version', 'v1.1.3');
      expectArrival('hand');
    });

    it('12509-C3: a Bug with no version, placed by the Bug default, files a create-bug-default arrival', async () => {
      await setup();
      await file('Bug', '--gate', 'receipt');
      expect(issue().fixVersions).toEqual([{ name: 'v1.1.3' }]);
      expectArrival('create-bug-default');
    });

    it('12509-C5: with filing made to throw, the Blocks link and the attachment still land, ARRIVAL-UNFILED is on stderr, and create exits 0', async () => {
      await setup({ ledgerFrozen: false, jiraFrozen: false });
      vi.stubEnv('HIMMEL_RELEASE_MANAGER', '1');
      const attach = join(root, 'a.txt');
      writeFileSync(attach, 'x');
      await file('Task', '--fix-version', 'v1.1.3', '--blocks', 'ACME-2', '--attach', attach);
      expect(mockRequest.mock.calls.some((c) => c[0] === 'POST' && c[1] === '/issueLink' && JSON.stringify(c[2]).includes('Blocks'))).toBe(true);
      expect(mockUpload).toHaveBeenCalledTimes(1);
      expect(errs.join('\n')).toMatch(/ARRIVAL-UNFILED ACME-77 v1\.1\.3: .*re-run: jira fix-version ACME-77 --add v1\.1\.3/);
      expect(errs.join('\n')).not.toMatch(/PARTIAL/);
      expect(process.exitCode).toBeUndefined();
      expect(arrivals()).toEqual([]);
    });
  });
});

describe('create — commander takes no abbreviated long option (the subagent fence pair 2 relies on it)', () => {
  it.each([
    ['--decis with --wor', ['--decis', '1', '--wor', 'y']],
    ['--decis beside the full --words', ['--decis', '1', '--words', 'y']],
    ['--wor beside the full --decision', ['--decision', '1', '--wor', 'y']],
  ])('rejects %s, and never reaches the action', async (_label, opts) => {
    const p = new Command();
    p.exitOverride();
    p.configureOutput({ writeErr: () => {}, writeOut: () => {} });
    registerCreate(p);
    const stub = vi.fn();
    const create = p.commands.find((c) => c.name() === 'create');
    expect(create).toBeDefined();
    create!.exitOverride();
    create!.configureOutput({ writeErr: () => {}, writeOut: () => {} });
    create!.action(stub);
    await expect(p.parseAsync(['node', 'jira', 'create', '--title', 't', '--type', 'Task', ...opts])).rejects.toThrow(/unknown option/);
    expect(stub).not.toHaveBeenCalled();
  });
});

describe('create --check', () => {
  beforeEach(() => {
    vi.clearAllMocks();
    vi.spyOn(console, 'log').mockImplementation(() => {});
    vi.spyOn(console, 'error').mockImplementation(() => {});
    vi.spyOn(process, 'exit').mockImplementation(((c?: number) => {
      throw new Error(`exit ${c}`);
    }) as never);
    mockRequest.mockResolvedValue({ key: 'ACME-1' });
  });

  async function run(args: string[], check = true) {
    const p = new Command();
    p.exitOverride();
    registerCreate(p);
    await p.parseAsync(['node', 'jira', 'create', ...(check ? ['--check'] : []), '--title', 'a check-only title', ...args]);
  }
  const writes = () => mockRequest.mock.calls.filter((c) => c[0] !== 'GET');
  const ledger = () => join(baseRoot, 'topic-check.jsonl');
  const valid = ['--type', 'Task', '--desc', PLAIN, '--backlog', '--proposed-version', 'backlog', '--why', 'filed by the test', ...HOME];

  it('exits non-zero on a body create would refuse, and sends no request at all', async () => {
    await expect(run(['--type', 'Task', '--desc', 'just agent notes'])).rejects.toThrow(/exit 1/);
    expect(mockRequest).toHaveBeenCalledTimes(0);
    expect((console.error as unknown as ReturnType<typeof vi.fn>).mock.calls.flat().join('\n')).toMatch(/missing "## Impact"/);
  });

  it('exits non-zero on a flag combination create would refuse, with no request', async () => {
    await expect(run(['--type', 'Task', '--desc', PLAIN, '--backlog', '--fix-version', 'v1.1.3'])).rejects.toThrow(/exit 1/);
    expect(mockRequest).toHaveBeenCalledTimes(0);
  });

  it('exits 0 on a valid body and sends no write request', async () => {
    await run(valid);
    expect(writes()).toEqual([]);
    expect(console.log).toHaveBeenCalledWith(expect.stringMatching(/would file/));
  });

  it('control: the same valid body without --check files', async () => {
    await run(valid, false);
    expect(writes().map((c) => c[0])).toEqual(['POST']);
  });

  it('writes no topic-ledger row for a --new-reason override', async () => {
    await run([...valid, '--new-reason', 'a different subject']);
    expect(existsSync(ledger())).toBe(false);
  });

  it('control: the same override without --check writes its ledger row', async () => {
    await run([...valid, '--new-reason', 'a different subject'], false);
    expect(existsSync(ledger())).toBe(true);
  });
});
