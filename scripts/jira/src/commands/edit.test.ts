vi.mock('../backlog.js', async (importOriginal) => ({
  ...await importOriginal<typeof import('../backlog.js')>(),
  placeBacklog: vi.fn(),
}));
import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { Command } from 'commander';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { buildEditFields } from './edit.js';
import { request } from '../client.js';
import { leaveCheck, type Leave } from '../release/leave.js';
import { mechanismOf, requestedSet } from '../release/version-writes.js';
import type { OperatorRow } from '../release/types.js';

vi.mock('../client.js', async (importOriginal) => {
  const actual = await importOriginal<typeof import('../client.js')>();
  return { ...actual, request: vi.fn() };
});


const SNAPSHOT_GET = /fields=description,labels,parent,issuetype/;
const isSnapshot = (c: unknown[]) => c[0] === 'GET' && (SNAPSHOT_GET.test(String(c[1])) || String(c[1]).endsWith('fields=issuetype,priority,labels,status'));
const PLACEMENT_GET = /fields=issuetype,priority,labels,status$/;
const PLACEMENT = { fields: { issuetype: { name: 'Task' }, priority: { name: 'Medium' }, labels: ['standalone'], status: { name: 'To Do' } } };
type Impl = (method: string, path: string, body?: never) => unknown;
const mockImpl = (f: Impl) =>
  (request as unknown as ReturnType<typeof vi.fn>).mockImplementation(async (method: string, path: string, body?: never) => {
    if (method === 'GET' && SNAPSHOT_GET.test(String(path))) {
      return { fields: { issuetype: { name: 'Task' }, labels: ['standalone'], parent: { key: 'ACME-9' }, description: null } };
    }
    if (method === 'GET' && PLACEMENT_GET.test(String(path))) return PLACEMENT;
    return f(method, path, body);
  });
it.each([{ labels: 'backlog' }, { addLabels: 'other,backlog' }])('refuses to write legacy backlog labels with %o', (options) => {
  expect(() => buildEditFields(options)).toThrow(/Backlog is a status.*Backlog --destination/);
});

describe('edit', () => {
  const orig = process.env.JIRA_SEVERITY_FIELD;

  beforeEach(() => {
    vi.restoreAllMocks();
  });

  afterEach(() => {
    if (orig === undefined) delete process.env.JIRA_SEVERITY_FIELD;
    else process.env.JIRA_SEVERITY_FIELD = orig;
  });

  it('builds fields payload for priority only', () => {
    const fields = buildEditFields({ priority: 'High' });
    expect(fields).toEqual({ priority: { name: 'High' } });
  });

  it('builds fields payload for severity only when env var is set', () => {
    process.env.JIRA_SEVERITY_FIELD = 'customfield_10016';
    const fields = buildEditFields({ severity: 'Major' });
    expect(fields).toEqual({ customfield_10016: { value: 'Major' } });
  });

  it('builds combined fields payload', () => {
    process.env.JIRA_SEVERITY_FIELD = 'customfield_10016';
    const fields = buildEditFields({ priority: 'High', severity: 'Major' });
    expect(fields).toEqual({
      priority: { name: 'High' },
      customfield_10016: { value: 'Major' },
    });
  });

  it('throws when --severity is passed but JIRA_SEVERITY_FIELD is unset', () => {
    delete process.env.JIRA_SEVERITY_FIELD;
    expect(() => buildEditFields({ severity: 'Major' })).toThrow(
      /JIRA_SEVERITY_FIELD/,
    );
  });

  it('throws when nothing to edit', () => {
    expect(() => buildEditFields({})).toThrow(/at least one of/i);
  });

  it('builds fields payload for parent only', () => {
    const fields = buildEditFields({ parent: 'ACME-199' });
    expect(fields).toEqual({ parent: { key: 'ACME-199' } });
  });

  it('combines parent with another field', () => {
    const fields = buildEditFields({ parent: 'ACME-199', priority: 'High' });
    expect(fields).toEqual({
      parent: { key: 'ACME-199' },
      priority: { name: 'High' },
    });
  });

  it('maps --title to the summary field (plain string)', () => {
    const fields = buildEditFields({ title: 'New title' });
    expect(fields).toEqual({ summary: 'New title' });
  });

  it('maps --description through markdownToAdf', () => {
    const fields = buildEditFields({ description: 'Plain paragraph.' });
    expect(fields).toEqual({
      description: {
        type: 'doc',
        version: 1,
        content: [
          {
            type: 'paragraph',
            content: [{ type: 'text', text: 'Plain paragraph.' }],
          },
        ],
      },
    });
  });

  it('combines title + description in one payload', () => {
    const fields = buildEditFields({ title: 'T', description: 'D' });
    expect(fields).toHaveProperty('summary', 'T');
    expect(fields).toHaveProperty('description');
    expect((fields.description as { type: string }).type).toBe('doc');
  });

  it('maps --labels to a full-replace labels array', () => {
    const fields = buildEditFields({ labels: 'a, b ,c' });
    expect(fields).toEqual({ labels: ['a', 'b', 'c'] });
  });

  it('combines labels with another field', () => {
    const fields = buildEditFields({ labels: 'ai-tasklist', priority: 'High' });
    expect(fields).toEqual({
      labels: ['ai-tasklist'],
      priority: { name: 'High' },
    });
  });

  it('throws on an empty --labels (would otherwise wipe all labels)', () => {
    expect(() => buildEditFields({ labels: '' })).toThrow(
      /at least one non-empty label/,
    );
  });

  it('throws on a whitespace/commas-only --labels', () => {
    expect(() => buildEditFields({ labels: ' , ' })).toThrow(
      /at least one non-empty label/,
    );
  });

  it('allows empty string description to clear the field', () => {
    const fields = buildEditFields({ description: '' });
    expect(fields).toEqual({
      description: { type: 'doc', version: 1, content: [] },
    });
  });

  it('throws when --labels and --add-labels are both given', () => {
    expect(() =>
      buildEditFields({ labels: 'a', addLabels: 'b' }),
    ).toThrow(/mutually exclusive/);
  });

  it('does not throw "nothing to edit" when only --add-labels is given', () => {
    expect(buildEditFields({ addLabels: 'a,b' })).toEqual({});
  });

  it('throws when --remove-labels is combined with --labels, and accepts it with --add-labels', () => {
    expect(() => buildEditFields({ labels: 'a', removeLabels: 'b' })).toThrow(/mutually exclusive/);
    expect(buildEditFields({ addLabels: 'a', removeLabels: 'b' })).toEqual({});
  });

  it('does not throw "nothing to edit" when only --remove-labels is given', () => {
    expect(buildEditFields({ removeLabels: 'held' })).toEqual({});
  });

  it('maps --fix-version to a full-replace fixVersions array', () => {
    const fields = buildEditFields({ fixVersion: 'v1.0.0' });
    expect(fields).toEqual({ fixVersions: [{ name: 'v1.0.0' }] });
  });

  it('combines fixVersion with another field', () => {
    const fields = buildEditFields({ fixVersion: 'v1.0.0', priority: 'High' });
    expect(fields).toEqual({
      fixVersions: [{ name: 'v1.0.0' }],
      priority: { name: 'High' },
    });
  });

  it('throws when --fix-version and --add-fix-version are both given', () => {
    expect(() =>
      buildEditFields({ fixVersion: 'v1.0.0', addFixVersion: 'v1.0.1' }),
    ).toThrow(/mutually exclusive/);
  });

  it('does not throw "nothing to edit" when only --add-fix-version is given', () => {
    expect(buildEditFields({ addFixVersion: 'v1.0.0' })).toEqual({});
  });
});

describe('edit --add-labels', () => {
  let mockRequest: ReturnType<typeof vi.fn>;

  beforeEach(async () => {
    vi.clearAllMocks();
    vi.spyOn(console, 'log').mockImplementation(() => {});
    vi.spyOn(console, 'error').mockImplementation(() => {});
    const { request } = await import('../client.js');
    mockRequest = request as unknown as ReturnType<typeof vi.fn>;
    mockImpl(async (method: string) =>
      method === 'GET' ? { fields: { labels: ['a', 'b'] } } : {},
    );
  });

  function freshProgram(register: (p: Command) => void): Command {
    const p = new Command();
    p.exitOverride();
    register(p);
    return p;
  }

  afterEach(() => {
    vi.unstubAllEnvs();
  });

  it.each([['--add-labels', 'a,operator-directed'], ['--labels', 'operator-directed']])('12974: an agent session adding operator-directed with %s is refused and writes nothing', async (flag, value) => {
    vi.stubEnv('CLAUDECODE', '1');
    vi.stubEnv('HIMMEL_BRIDGE_SESSION', '');
    const { registerEdit } = await import('./edit.js');
    const p = freshProgram(registerEdit);
    await expect(p.parseAsync(['node', 'jira', 'edit', 'ACME-1', flag, value])).rejects.toThrow(/operator-directed/);
    expect(mockRequest.mock.calls.some((c) => c[0] === 'PUT')).toBe(false);
  });

  it('12974 control: a human shell may add operator-directed', async () => {
    vi.stubEnv('CLAUDECODE', '');
    vi.stubEnv('HIMMEL_BRIDGE_SESSION', '');
    mockImpl(async (method: string) => (method === 'GET' ? { fields: { labels: ['a', 'operator-directed'] } } : {}));
    const { registerEdit } = await import('./edit.js');
    await freshProgram(registerEdit).parseAsync(['node', 'jira', 'edit', 'ACME-1', '--add-labels', 'operator-directed']);
    expect(mockRequest.mock.calls.some((c) => c[0] === 'PUT')).toBe(true);
  });

  it('sends update.labels add ops and NO fields.labels', async () => {
    const { registerEdit } = await import('./edit.js');
    const p = freshProgram(registerEdit);
    await p.parseAsync(['node', 'jira', 'edit', 'ACME-1', '--add-labels', 'a,b']);
    expect(mockRequest).toHaveBeenCalledTimes(3);
    const [method, path, body] = mockRequest.mock.calls.find((c) => c[0] === 'PUT')!;
    expect(method).toBe('PUT');
    expect(path).toBe('/issue/ACME-1');
    expect(body).toEqual({
      update: { labels: [{ add: 'a' }, { add: 'b' }] },
    });
    expect((body as { fields?: unknown }).fields).toBeUndefined();
  });

  it('rejects --labels together with --add-labels as a usage error', async () => {
    const { registerEdit } = await import('./edit.js');
    const p = freshProgram(registerEdit);
    await expect(
      p.parseAsync(['node', 'jira', 'edit', 'ACME-1', '--labels', 'a', '--add-labels', 'b']),
    ).rejects.toThrow(/mutually exclusive/);
    expect(mockRequest).not.toHaveBeenCalled();
  });

  it('sends update.labels remove ops and NO fields.labels for --remove-labels', async () => {
    mockImpl(async (method: string) =>
      method === 'GET' ? { fields: { labels: ['other'] } } : {},
    );
    const { registerEdit } = await import('./edit.js');
    const p = freshProgram(registerEdit);
    await p.parseAsync(['node', 'jira', 'edit', 'ACME-1', '--remove-labels', 'held']);
    const [, path, body] = mockRequest.mock.calls.find((c) => c[0] === 'PUT')!;
    expect(path).toBe('/issue/ACME-1');
    expect(body).toEqual({ update: { labels: [{ remove: 'held' }] } });
  });

  it('fails loud when --remove-labels reads back with the label still present', async () => {
    mockImpl(async (method: string) =>
      method === 'GET' ? { fields: { labels: ['held'] } } : {},
    );
    const { registerEdit } = await import('./edit.js');
    const p = freshProgram(registerEdit);
    await expect(
      p.parseAsync(['node', 'jira', 'edit', 'ACME-1', '--remove-labels', 'held']),
    ).rejects.toThrow(/remove-labels was not changed/);
  });

  it('fails loud when --remove-labels reads back with no labels field', async () => {
    mockImpl(async (method: string) => (method === 'GET' ? { fields: {} } : {}));
    const { registerEdit } = await import('./edit.js');
    const p = freshProgram(registerEdit);
    await expect(
      p.parseAsync(['node', 'jira', 'edit', 'ACME-1', '--remove-labels', 'held']),
    ).rejects.toThrow(/remove-labels was not changed/);
  });

  it('control: --labels alone still sends a full-replace fields.labels, unchanged', async () => {
    const { registerEdit } = await import('./edit.js');
    const p = freshProgram(registerEdit);
    await p.parseAsync(['node', 'jira', 'edit', 'ACME-1', '--labels', 'a,b']);
    const [, , body] = mockRequest.mock.calls.find((c) => c[0] === 'PUT')!;
    expect(body).toEqual({ fields: { labels: ['a', 'b'] } });
    expect((body as { update?: unknown }).update).toBeUndefined();
  });
});

describe('edit --fix-version / --add-fix-version', () => {
  let mockRequest: ReturnType<typeof vi.fn>;
  const origProject = process.env.JIRA_PROJECT_KEY;

  const KNOWN_VERSIONS = [
    { id: '10001', name: 'v1.0.0' },
    { id: '10002', name: 'v1.0.1' },
  ];

  beforeEach(async () => {
    vi.clearAllMocks();
    vi.spyOn(console, 'log').mockImplementation(() => {});
    vi.spyOn(console, 'error').mockImplementation(() => {});
    process.env.JIRA_PROJECT_KEY = 'ACME';
    const { request } = await import('../client.js');
    mockRequest = request as unknown as ReturnType<typeof vi.fn>;
    mockImpl(async (method: string, path: string) => {
      if (method !== 'GET') return {};
      return path.endsWith('/versions') ? KNOWN_VERSIONS : { fields: { fixVersions: [{ name: 'v1.0.0' }] } };
    });
  });

  afterEach(() => {
    if (origProject === undefined) delete process.env.JIRA_PROJECT_KEY;
    else process.env.JIRA_PROJECT_KEY = origProject;
  });

  function freshProgram(register: (p: Command) => void): Command {
    const p = new Command();
    p.exitOverride();
    register(p);
    return p;
  }

  it('a full replace that drops an open version is refused by the leave check without --by and passes with a covering one', async () => {
    let held = ['v1.0.0'];
    const O1: OperatorRow = { id: 'O-1', kind: 'decision', ts: '2026-11-01T00:00:00Z', decision: '1', keys: ['ACME-1'], op: 'move', from_v: 'v1.0.0', to_v: 'v1.0.1' };
    mockRequest.mockImplementation(async (method: string, path: string, body?: unknown, writer?: string, opts?: { leave?: Leave }) => {
      if (method === 'GET') return path.endsWith('/versions') ? KNOWN_VERSIONS : { fields: { fixVersions: held.map((name) => ({ name })) } };
      const after = requestedSet(held, body);
      const verdict = leaveCheck({ key: 'ACME-1', before: held, after, mechanism: mechanismOf(writer), leave: opts?.leave, ownAdds: new Set(),
        decls: [{ release: 'R', project: 'ACME', current: 'v1.0.0', versions: ['v1.0.0', 'v1.0.1'] }], ops: new Map([['R', new Map([['O-1', O1]])]]), released: new Set() });
      if (!verdict.ok) throw new Error(verdict.reason);
      held = after ?? held;
      return {};
    });
    const { registerEdit } = await import('./edit.js');
    await expect(freshProgram(registerEdit).parseAsync(['node', 'jira', 'edit', 'ACME-1', '--fix-version', 'v1.0.1'])).rejects.toThrow(/open version v1\.0\.0/);
    expect(held).toEqual(['v1.0.0']);
    await freshProgram(registerEdit).parseAsync(['node', 'jira', 'edit', 'ACME-1', '--fix-version', 'v1.0.1', '--by', 'O-1']);
    expect(held).toEqual(['v1.0.1']);
  });

  it('validates against the project versions then sends a full-replace fields.fixVersions', async () => {
    const { registerEdit } = await import('./edit.js');
    const p = freshProgram(registerEdit);
    await p.parseAsync(['node', 'jira', 'edit', 'ACME-1', '--fix-version', 'v1.0.0']);
    const putCall = mockRequest.mock.calls.find((c) => c[0] === 'PUT');
    expect(putCall?.[2]).toEqual({ fields: { fixVersions: [{ name: 'v1.0.0' }] } });
  });

  it('sends update.fixVersions add op and NO fields.fixVersions for --add-fix-version', async () => {
    mockImpl(async (method: string, path: string) => {
      if (method !== 'GET') return {};
      return path.endsWith('/versions') ? KNOWN_VERSIONS : { fields: { fixVersions: [{ name: 'v1.0.1' }] } };
    });
    const { registerEdit } = await import('./edit.js');
    const p = freshProgram(registerEdit);
    await p.parseAsync(['node', 'jira', 'edit', 'ACME-1', '--add-fix-version', 'v1.0.1']);
    const putCall = mockRequest.mock.calls.find((c) => c[0] === 'PUT');
    expect(putCall?.[2]).toEqual({ update: { fixVersions: [{ add: { name: 'v1.0.1' } }] } });
    expect((putCall?.[2] as { fields?: unknown }).fields).toBeUndefined();
  });

  it('validates against the ISSUE KEY\'s own project, not the configured default', async () => {
    const { registerEdit } = await import('./edit.js');
    const p = freshProgram(registerEdit);
    await p.parseAsync(['node', 'jira', 'edit', 'OTHER-1', '--fix-version', 'v1.0.0']);
    const getCall = mockRequest.mock.calls.find((c) => c[0] === 'GET');
    expect(getCall?.[1]).toBe('/project/OTHER/versions');
  });

  it('rejects an unknown --fix-version naming the ISSUE KEY\'s project on a cross-project issue', async () => {
    const { registerEdit } = await import('./edit.js');
    const p = freshProgram(registerEdit);
    await expect(
      p.parseAsync(['node', 'jira', 'edit', 'OTHER-1', '--fix-version', 'v9.9.9']),
    ).rejects.toThrow(/no version named "v9\.9\.9" in project OTHER/);
    expect(mockRequest.mock.calls.some((c) => c[0] === 'PUT')).toBe(false);
  });

  it('rejects an unknown --fix-version naming the project, without ever PUTting', async () => {
    const { registerEdit } = await import('./edit.js');
    const p = freshProgram(registerEdit);
    await expect(
      p.parseAsync(['node', 'jira', 'edit', 'ACME-1', '--fix-version', 'v9.9.9']),
    ).rejects.toThrow(/no version named "v9\.9\.9" in project ACME/);
    expect(mockRequest.mock.calls.some((c) => c[0] === 'PUT')).toBe(false);
  });

  it('rejects --fix-version together with --add-fix-version as a usage error, without a network call', async () => {
    const { registerEdit } = await import('./edit.js');
    const p = freshProgram(registerEdit);
    await expect(
      p.parseAsync([
        'node',
        'jira',
        'edit',
        'ACME-1',
        '--fix-version',
        'a',
        '--add-fix-version',
        'b',
      ]),
    ).rejects.toThrow(/mutually exclusive/);
    expect(mockRequest).not.toHaveBeenCalled();
  });
});

describe('edit read-back of every field it sends', () => {
  let mockRequest: ReturnType<typeof vi.fn>;
  const origProject = process.env.JIRA_PROJECT_KEY;
  const origSeverity = process.env.JIRA_SEVERITY_FIELD;

  beforeEach(async () => {
    vi.clearAllMocks();
    vi.spyOn(console, 'log').mockImplementation(() => {});
    process.env.JIRA_PROJECT_KEY = 'ACME';
    process.env.JIRA_SEVERITY_FIELD = 'customfield_10016';
    const { request } = await import('../client.js');
    mockRequest = request as unknown as ReturnType<typeof vi.fn>;
  });

  afterEach(() => {
    if (origProject === undefined) delete process.env.JIRA_PROJECT_KEY;
    else process.env.JIRA_PROJECT_KEY = origProject;
    if (origSeverity === undefined) delete process.env.JIRA_SEVERITY_FIELD;
    else process.env.JIRA_SEVERITY_FIELD = origSeverity;
  });

  function readBack(fields: Record<string, unknown>): void {
    mockImpl(async (method: string, path: string) => {
      if (method !== 'GET') return {};
      if (path.endsWith('/versions')) return [{ id: '1', name: 'v1.0.0' }, { id: '2', name: 'v1.0.1' }];
      return { fields };
    });
  }

  async function runEdit(args: string[]): Promise<void> {
    const { registerEdit } = await import('./edit.js');
    const p = new Command();
    p.exitOverride();
    registerEdit(p);
    await p.parseAsync(['node', 'jira', 'edit', 'ACME-1', ...args]);
  }

  function issueGetPath(): string | undefined {
    return mockRequest.mock.calls.find((c) => c[0] === 'GET' && String(c[1]).startsWith('/issue/') && !isSnapshot(c))?.[1];
  }

  const cases: Array<{
    name: string;
    args: string[];
    field: string;
    pass: Record<string, unknown>;
    fail: Record<string, unknown>;
    message: RegExp;
  }> = [
    {
      name: 'severity',
      args: ['--severity', 'Major'],
      field: 'customfield_10016',
      pass: { customfield_10016: { value: 'Major' } },
      fail: { customfield_10016: { value: 'Minor' } },
      message: /severity was not changed.*Major.*Minor/s,
    },
    {
      name: 'title',
      args: ['--title', 'New title'],
      field: 'summary',
      pass: { summary: 'New title' },
      fail: { summary: 'Old title' },
      message: /title was not changed.*New title.*Old title/s,
    },
    {
      name: 'description',
      args: ['--desc', 'Some **bold** text.'],
      field: 'description',
      pass: {
        description: {
          type: 'doc',
          version: 1,
          content: [
            {
              type: 'paragraph',
              content: [
                { type: 'text', text: 'Some ' },
                { type: 'text', text: 'bold', marks: [{ type: 'strong' }] },
                { type: 'text', text: ' text.' },
              ],
            },
          ],
        },
      },
      fail: {
        description: {
          type: 'doc',
          version: 1,
          content: [{ type: 'paragraph', content: [{ type: 'text', text: 'Old body.' }] }],
        },
      },
      message: /description was not changed.*Some bold text\..*Old body\./s,
    },
    {
      name: 'parent',
      args: ['--parent', 'ACME-199'],
      field: 'parent',
      pass: { parent: { key: 'ACME-199' } },
      fail: { parent: { key: 'ACME-7' } },
      message: /parent was not changed.*ACME-199.*ACME-7/s,
    },
    {
      name: 'labels',
      args: ['--labels', 'a,b'],
      field: 'labels',
      pass: { labels: ['b', 'a'] },
      fail: { labels: ['a', 'old'] },
      message: /labels was not changed.*a, b.*a, old/s,
    },
    {
      name: 'labels with a duplicate value (Jira stores it once)',
      args: ['--labels', 'a,a'],
      field: 'labels',
      pass: { labels: ['a'] },
      fail: { labels: ['old'] },
      message: /labels was not changed/s,
    },
    {
      name: 'add-labels',
      args: ['--add-labels', 'a,b'],
      field: 'labels',
      pass: { labels: ['existing', 'a', 'b'] },
      fail: { labels: ['existing', 'a'] },
      message: /add-labels was not changed.*a, b.*existing, a/s,
    },
    {
      name: 'fix-version',
      args: ['--fix-version', 'v1.0.0'],
      field: 'fixVersions',
      pass: { fixVersions: [{ name: 'v1.0.0' }] },
      fail: { fixVersions: [{ name: 'v1.0.1' }] },
      message: /fix-version was not changed.*v1\.0\.0.*v1\.0\.1/s,
    },
    {
      name: 'add-fix-version',
      args: ['--add-fix-version', 'v1.0.1'],
      field: 'fixVersions',
      pass: { fixVersions: [{ name: 'v1.0.0' }, { name: 'v1.0.1' }] },
      fail: { fixVersions: [{ name: 'v1.0.0' }] },
      message: /add-fix-version was not changed.*v1\.0\.1.*v1\.0\.0/s,
    },
  ];

  it('prints a browse: line with the site URL after the edit', async () => {
    vi.stubEnv('JIRA_BASE_URL', 'https://station.atlassian.net');
    readBack({ priority: { name: 'High' } });
    await runEdit(['--priority', 'High']);
    expect(console.log).toHaveBeenCalledWith('ACME-1 edited');
    expect(console.log).toHaveBeenCalledWith('browse: https://station.atlassian.net/browse/ACME-1');
    vi.unstubAllEnvs();
  });

  for (const c of cases) {
    it(`${c.name}: reads ${c.field} back after the PUT and succeeds when it matches`, async () => {
      readBack(c.pass);
      await runEdit(c.args);
      expect(issueGetPath()).toBe(`/issue/ACME-1?fields=${c.field}`);
      const putIdx = mockRequest.mock.calls.findIndex((x) => x[0] === 'PUT');
      const getIdx = mockRequest.mock.calls.findIndex((x) => x[1] === issueGetPath());
      expect(getIdx).toBeGreaterThan(putIdx);
      expect(console.log).toHaveBeenCalledWith('ACME-1 edited');
    });

    it(`${c.name}: fails naming the field when the read-back does not match`, async () => {
      readBack(c.fail);
      await expect(runEdit(c.args)).rejects.toThrow(c.message);
      expect(console.log).not.toHaveBeenCalledWith('ACME-1 edited');
    });
  }

  it('reads every sent field back in ONE GET and reports every mismatch', async () => {
    readBack({ priority: { name: 'Low' }, summary: 'Old', labels: ['x'] });
    await expect(
      runEdit(['--priority', 'High', '--title', 'New', '--labels', 'x']),
    ).rejects.toThrow(/priority was not changed[\s\S]*title was not changed/);
    const gets = mockRequest.mock.calls.filter((c) => c[0] === 'GET' && !isSnapshot(c));
    expect(gets).toHaveLength(1);
    expect(gets[0][1]).toBe('/issue/ACME-1?fields=priority,summary,labels');
  });

  it('treats a missing field in the read-back as a mismatch', async () => {
    readBack({});
    await expect(runEdit(['--parent', 'ACME-199'])).rejects.toThrow(
      /parent was not changed.*ACME-199.*none/s,
    );
  });

  it('accepts an emptied description when --desc is empty', async () => {
    readBack({ description: null });
    await runEdit(['--desc', '']);
    expect(console.log).toHaveBeenCalledWith('ACME-1 edited');
  });
});

describe('edit into a frozen version', () => {
  let mockRequest: ReturnType<typeof vi.fn>;
  let dir: string;
  const ENV = ['JIRA_PROJECT_KEY', 'HANDOVER_DIR', 'HIMMEL_ADMISSIONS_LEDGER', 'HIMMEL_CONSOLE', 'HIMMEL_CONSOLE_NAME'];
  const saved: Record<string, string | undefined> = {};
  const VERSIONS = [
    { id: '1', name: 'v1.1.3', description: 'frozen: 2026-10-20' },
    { id: '2', name: 'v1.1.4' },
  ];

  const ledger = (): Array<Record<string, unknown>> => {
    try {
      return readFileSync(join(dir, 'admissions-ledger.jsonl'), 'utf8').trim().split('\n').map((l) => JSON.parse(l));
    } catch {
      return [];
    }
  };
  const puts = () => mockRequest.mock.calls.filter((c) => c[0] === 'PUT');
  const edit = async (...args: string[]) => {
    const { registerEdit } = await import('./edit.js');
    const p = new Command();
    p.exitOverride();
    registerEdit(p);
    await p.parseAsync(['node', 'jira', 'edit', 'ACME-1', ...args]);
  };

  beforeEach(async () => {
    vi.clearAllMocks();
    vi.spyOn(console, 'log').mockImplementation(() => {});
    vi.spyOn(console, 'error').mockImplementation(() => {});
    for (const k of ENV) saved[k] = process.env[k];
    for (const k of ENV) delete process.env[k];
    process.env.JIRA_PROJECT_KEY = 'ACME';
    dir = mkdtempSync(join(tmpdir(), 'edit-admissions-'));
    process.env.HANDOVER_DIR = dir;
    const { request } = await import('../client.js');
    mockRequest = request as unknown as ReturnType<typeof vi.fn>;
    let landed = 'v1.1.3';
    mockImpl(async (method: string, path: string, body?: unknown) => {
      if (method === 'PUT') {
        const b = body as {
          fields?: { fixVersions?: Array<{ name: string }> };
          update?: { fixVersions?: Array<{ add: { name: string } }> };
        };
        landed = b.fields?.fixVersions?.[0]?.name ?? b.update?.fixVersions?.[0]?.add.name ?? landed;
        return {};
      }
      if (path.endsWith('/versions')) return VERSIONS;
      return { fields: { fixVersions: [{ name: landed }], priority: { name: 'High' } } };
    });
  });

  afterEach(() => {
    for (const k of ENV) {
      if (saved[k] === undefined) delete process.env[k];
      else process.env[k] = saved[k];
    }
    rmSync(dir, { recursive: true, force: true });
  });

  it('refuses --fix-version into a frozen version without --gate, before any PUT', async () => {
    await expect(edit('--fix-version', 'v1.1.3')).rejects.toThrow(/v1\.1\.3 is frozen.*--gate/);
    expect(puts()).toHaveLength(0);
    expect(ledger()).toEqual([]);
  });

  it('refuses --add-fix-version into a frozen version without --gate, before any PUT', async () => {
    await expect(edit('--add-fix-version', 'v1.1.3')).rejects.toThrow(/v1\.1\.3 is frozen.*--gate/);
    expect(puts()).toHaveLength(0);
  });

  it('admits with --gate and appends the gate row after the edit', async () => {
    await edit('--fix-version', 'v1.1.3', '--gate', 'critical');
    expect(puts()).toHaveLength(1);
    expect(ledger()).toMatchObject([{ key: 'ACME-1', version: 'v1.1.3', gate: 'critical' }]);
  });

  it('records the admission even when another field fails its read-back', async () => {
    await expect(edit('--add-fix-version', 'v1.1.3', '--gate', 'critical', '--priority', 'Highest')).rejects.toThrow();
    expect(puts()).toHaveLength(1);
    expect(ledger()).toMatchObject([{ key: 'ACME-1', version: 'v1.1.3', gate: 'critical' }]);
  });

  it('writes no admission row when Jira drops the fixVersions field', async () => {
    mockImpl(async (method: string, path: string) => {
      if (method === 'PUT') return {};
      if (path.endsWith('/versions')) return VERSIONS;
      return { fields: { fixVersions: [{ name: 'v1.1.4' }] } };
    });
    await expect(edit('--add-fix-version', 'v1.1.3', '--gate', 'critical')).rejects.toThrow(/add-fix-version was not changed/);
    expect(puts()).toHaveLength(1);
    expect(ledger()).toEqual([]);
  });

  it('refuses an unknown --gate, before any PUT', async () => {
    await expect(edit('--fix-version', 'v1.1.3', '--gate', 'urgent')).rejects.toThrow(/--gate/);
    expect(puts()).toHaveLength(0);
  });

  it('refuses a --gate when the ledger cannot take an append, before any PUT', async () => {
    delete process.env.HANDOVER_DIR;
    process.env.HIMMEL_ADMISSIONS_LEDGER = join(dir, 'blocked', 'x.jsonl');
    writeFileSync(join(dir, 'blocked'), 'a file where the ledger directory should be');
    await expect(edit('--add-fix-version', 'v1.1.3', '--gate', 'critical')).rejects.toThrow();
    expect(puts()).toHaveLength(0);
  });

  it('lets the console override with a reason, and records an override row', async () => {
    process.env.HIMMEL_CONSOLE = '1';
    await edit('--add-fix-version', 'v1.1.3', '--chief-override', 'fixes the broken console flow');
    expect(puts()).toHaveLength(1);
    expect(ledger()).toMatchObject([
      { key: 'ACME-1', version: 'v1.1.3', kind: 'override', reason: 'fixes the broken console flow' },
    ]);
  });

  it('refuses --chief-override without HIMMEL_CONSOLE=1, a reason, or a fix-version flag', async () => {
    await expect(edit('--fix-version', 'v1.1.3', '--chief-override', 'why')).rejects.toThrow(/HIMMEL_CONSOLE=1/);
    process.env.HIMMEL_CONSOLE = '1';
    await expect(edit('--fix-version', 'v1.1.3', '--chief-override', ' ')).rejects.toThrow(/needs a reason/);
    await expect(edit('--priority', 'High', '--chief-override', 'why')).rejects.toThrow(/--fix-version/);
    expect(puts()).toHaveLength(0);
  });

  it('leaves an unfrozen version and a non-version edit ungated, writing no row', async () => {
    await edit('--fix-version', 'v1.1.4');
    await edit('--priority', 'High');
    expect(puts()).toHaveLength(2);
    expect(ledger()).toEqual([]);
  });
});

describe('edit: a remainder and a residual never share a ticket', () => {
  let state: Record<string, string[]>;
  const mockRequest = request as unknown as ReturnType<typeof vi.fn>;

  beforeEach(() => {
    vi.clearAllMocks();
    vi.spyOn(console, 'log').mockImplementation(() => {});
    vi.spyOn(console, 'error').mockImplementation(() => {});
    state = {};
    mockRequest.mockImplementation(async (method: string, path: string, body?: { fields?: { labels?: string[] }; update?: { labels?: Array<{ add?: string; remove?: string }> } }) => {
      if (path.startsWith('/project/')) return [{ name: 'v1.1.3', released: false, archived: false }];
      const key = /^\/issue\/([A-Z]+-\d+)/.exec(path)?.[1];
      if (key === undefined) return {};
      if (method === 'GET') {
        return { fields: { issuetype: { name: 'Task' }, labels: state[key] ?? [], parent: { key: 'ACME-9' }, description: null, fixVersions: [], versions: [{ name: 'v1.1.3' }] } };
      }
      if (method === 'PUT') {
        let labels = body?.fields?.labels ?? state[key] ?? [];
        for (const op of body?.update?.labels ?? []) {
          if (op.remove !== undefined) labels = labels.filter((l) => l !== op.remove);
          if (op.add !== undefined) labels = [...labels, op.add];
        }
        state[key] = labels;
      }
      return {};
    });
  });

  async function run(...args: string[]): Promise<void> {
    const { registerEdit } = await import('./edit.js');
    const p = new Command();
    p.exitOverride();
    registerEdit(p);
    await p.parseAsync(['node', 'jira', 'edit', ...args]);
  }
  const puts = () => mockRequest.mock.calls.filter((c) => c[0] === 'PUT');

  it('--remove-labels residual --add-labels remainder is one PUT of both operations, with no fields.labels', async () => {
    state['ACME-901'] = ['residual', 'standalone', 'concurrent'];
    await run('ACME-901', '--remove-labels', 'residual', '--add-labels', 'remainder');
    expect(puts()).toHaveLength(1);
    expect(puts()[0]![2]).toEqual({ update: { labels: [{ remove: 'residual' }, { add: 'remainder' }] } });
    expect(state['ACME-901']).toEqual(['standalone', 'concurrent', 'remainder']);
  });

  it.each([
    ['remainder on a residual ticket', ['residual', 'standalone'], 'remainder'],
    ['residual on a remainder ticket', ['remainder', 'standalone'], 'residual'],
    ['phase:build on a phase:design ticket', ['phase:design', 'standalone'], 'phase:build'],
  ] as const)('a label named in both --remove-labels and --add-labels (%s) is refused before any request', async (_n, labels, both) => {
    state['ACME-901'] = [...labels];
    await expect(run('ACME-901', '--remove-labels', both, '--add-labels', both)).rejects.toThrow(/names .* in both --remove-labels and --add-labels/);
    expect(mockRequest).not.toHaveBeenCalled();
    expect(state['ACME-901']).toEqual(labels);
  });

  it('--add-labels remainder on a residual ticket is refused with no PUT', async () => {
    state['ACME-901'] = ['residual', 'standalone'];
    await expect(run('ACME-901', '--add-labels', 'remainder')).rejects.toThrow(/ACME-901: the labels would hold remainder and a review residual label, which never share a ticket; nothing changed/);
    expect(puts()).toHaveLength(0);
  });

  it('--labels remainder,residual is refused with no PUT', async () => {
    state['ACME-901'] = ['standalone'];
    await expect(run('ACME-901', '--labels', 'remainder,residual,standalone')).rejects.toThrow(/the labels would hold remainder and a review residual label/);
    expect(puts()).toHaveLength(0);
  });

  it('--residual-of on a remainder ticket is refused, nothing written', async () => {
    state['ACME-900'] = [];
    state['ACME-901'] = ['remainder', 'standalone'];
    await expect(run('ACME-901', '--residual-of', 'ACME-900')).rejects.toThrow(/ACME-901 is a remainder of its parent, not a review residual; nothing changed/);
    expect(puts()).toHaveLength(0);
  });

  it('--residual-of on a residual ticket adds residual-depth-1, as before', async () => {
    state['ACME-900'] = [];
    state['ACME-901'] = ['residual', 'standalone'];
    await run('ACME-901', '--residual-of', 'ACME-900');
    expect(puts()).toHaveLength(1);
    expect((puts()[0]![2] as { update: unknown }).update).toMatchObject({ labels: [{ add: 'residual-depth-1' }] });
  });
});

describe('edit --residual-of', () => {
  let mockRequest: ReturnType<typeof vi.fn>;
  type Issue = { labels?: string[]; fixVersions?: Array<{ name: string }> };
  let issues: Record<string, Issue>;
  let dropFixVersions: boolean;
  let omitFixVersionsReadBack: boolean;

  beforeEach(async () => {
    vi.clearAllMocks();
    vi.spyOn(console, 'log').mockImplementation(() => {});
    vi.spyOn(console, 'error').mockImplementation(() => {});
    const { request } = await import('../client.js');
    mockRequest = request as unknown as ReturnType<typeof vi.fn>;
    issues = {};
    dropFixVersions = true;
    omitFixVersionsReadBack = false;
    mockImpl(async (method: string, path: string, body?: { update?: Record<string, unknown> }) => {
      if (path.startsWith('/project/')) return [{ name: 'v1.1.3', released: false, archived: false }];
      const m = /^\/issue\/([A-Z]+-\d+)/.exec(path);
      const issue = m ? issues[m[1]] : undefined;
      if (method === 'GET' && issue) {
        return { fields: { labels: issue.labels, fixVersions: issue.fixVersions, versions: [{ name: 'v1.1.3' }] } };
      }
      if (method === 'PUT' && issue && body?.update?.['fixVersions'] && dropFixVersions) {
        issue.fixVersions = omitFixVersionsReadBack ? undefined : [];
      }
      return {};
    });
  });

  async function run(...args: string[]): Promise<void> {
    const { registerEdit } = await import('./edit.js');
    const p = new Command();
    p.exitOverride();
    registerEdit(p);
    await p.parseAsync(['node', 'jira', 'edit', ...args]);
  }

  const puts = (): Array<{ path: string; body: { fields?: Record<string, unknown>; update?: Record<string, unknown> } }> =>
    mockRequest.mock.calls.filter((c) => c[0] === 'PUT').map((c) => ({ path: c[1], body: c[2] }));

  it('a parent with no depth label stamps residual-depth-1 and affects-version, keeping fixVersions', async () => {
    issues['ACME-900'] = { labels: ['operator-directed'], fixVersions: [] };
    issues['ACME-901'] = { labels: ['residual-depth-1'], fixVersions: [{ name: 'v1.1.3' }] };
    await run('ACME-901', '--residual-of', 'ACME-900');
    const [put] = puts();
    expect(put.path).toBe('/issue/ACME-901');
    expect(put.body.update?.['labels']).toEqual([{ add: 'residual-depth-1' }]);
    expect(put.body.fields?.['versions']).toEqual([{ name: 'v1.1.3' }]);
    expect(put.body.update?.['fixVersions']).toBeUndefined();
  });

  it.each([true, false])('queues residual INTAKE even on refusal (refused=%s)', async (refused) => {
    const root = mkdtempSync(join(tmpdir(), 'edit-intake-'));
    vi.stubEnv('HIMMEL_RELEASE_STATE_DIR', join(root, 'state'));
    vi.stubEnv('HIMMEL_RELEASE_KEY_DIR', join(root, 'keys'));
    vi.stubEnv('HIMMEL_RELEASE_MANAGER', '');
    vi.stubEnv('HIMMEL_CONSOLE_LEG', '');
    vi.stubEnv('JIRA_PROJECT_KEY', 'ACME');
    const errs: string[] = [];
    vi.spyOn(console, 'error').mockImplementation((s: unknown) => { errs.push(String(s)); });
    try {
      writeFileSync(join(root, 'verbatim.txt'), 'R1 = v1.1.3\n');
      const { registerRelease } = await import('./release.js');
      const rp = new Command();
      rp.exitOverride();
      registerRelease(rp);
      await rp.parseAsync(['node', 'jira', 'release', 'operator', 'declare', 'R1', '--versions', 'v1.1.3', '--decision', '214', '--verbatim-file', join(root, 'verbatim.txt')]);
      issues['ACME-900'] = { labels: ['residual-depth-1'], fixVersions: [] };
      issues['ACME-901'] = { labels: ['residual-depth-2'], fixVersions: [{ name: 'v1.1.3' }] };
      if (refused) {
        const { placeBacklog } = await import('../backlog.js');
        vi.mocked(placeBacklog).mockRejectedValueOnce(new Error('refused'));
        await expect(run('ACME-901', '--residual-of', 'ACME-900')).rejects.toThrow('refused');
      } else await run('ACME-901', '--residual-of', 'ACME-900');
      expect(errs.some((e) => /REQ Q-R1-0001/.test(e))).toBe(true);
    } finally {
      vi.unstubAllEnvs();
      rmSync(root, { recursive: true, force: true });
    }
  });

  it('a depth-1 parent stamps residual-depth-2 and removes the fixVersions', async () => {
    issues['ACME-900'] = { labels: ['residual-depth-1'], fixVersions: [] };
    issues['ACME-901'] = { labels: ['residual-depth-2'], fixVersions: [{ name: 'v1.1.3' }] };
    await run('ACME-901', '--residual-of', 'ACME-900');
    const [put] = puts();
    expect(put.body.update?.['labels']).toEqual([{ add: 'residual-depth-2' }]);
    expect(put.body.update?.['fixVersions']).toEqual([{ remove: { name: 'v1.1.3' } }]);
  });

  it('at depth 2 the drop of an open declared version meets the leave check: refused, and the ticket keeps its version', async () => {
    issues['ACME-900'] = { labels: ['residual-depth-1'], fixVersions: [] };
    issues['ACME-901'] = { labels: ['residual-depth-2'], fixVersions: [{ name: 'v1.1.3' }] };
    const base = mockRequest.getMockImplementation()!;
    mockRequest.mockImplementation(async (method: string, path: string, body?: unknown, writer?: string, opts?: { leave?: Leave }) => {
      if (method === 'PUT' && path === '/issue/ACME-901') {
        const before = (issues['ACME-901'].fixVersions ?? []).map((v) => v.name);
        const verdict = leaveCheck({ key: 'ACME-901', before, after: requestedSet(before, body), mechanism: mechanismOf(writer), leave: opts?.leave, ownAdds: new Set(),
          decls: [{ release: 'R', project: 'ACME', current: 'v1.1.3', versions: ['v1.1.3', 'v1.1.4'] }], ops: new Map(), released: new Set() });
        if (!verdict.ok) throw new Error(verdict.reason);
      }
      return base(method, path, body as never);
    });
    await expect(run('ACME-901', '--residual-of', 'ACME-900')).rejects.toThrow(/open version v1\.1\.3/);
    expect(issues['ACME-901'].fixVersions).toEqual([{ name: 'v1.1.3' }]);
  });

  it('a depth-2 parent stamps residual-depth-3 and removes the fixVersions', async () => {
    issues['ACME-900'] = { labels: ['residual-depth-2'], fixVersions: [] };
    issues['ACME-901'] = { labels: ['residual-depth-3'], fixVersions: [{ name: 'v1.1.3' }] };
    await run('ACME-901', '--residual-of', 'ACME-900');
    const [put] = puts();
    expect(put.body.update?.['labels']).toEqual([{ add: 'residual-depth-3' }]);
    expect(put.body.update?.['fixVersions']).toEqual([{ remove: { name: 'v1.1.3' } }]);
  });

  it('a leading-zero parent label is read as decimal', async () => {
    issues['ACME-900'] = { labels: ['residual-depth-08'], fixVersions: [] };
    issues['ACME-901'] = { labels: ['residual-depth-9'], fixVersions: [] };
    await run('ACME-901', '--residual-of', 'ACME-900');
    expect(puts()[0].body.update?.['labels']).toEqual([{ add: 'residual-depth-9' }]);
  });

  it('refuses a --residual-of that is not a ticket key, before any request', async () => {
    await expect(run('ACME-901', '--residual-of', 'bogus')).rejects.toThrow(/ticket key/);
    expect(mockRequest).not.toHaveBeenCalled();
  });

  it('refuses a ticket as its own residual parent, before any request', async () => {
    await expect(run('ACME-901', '--residual-of', 'ACME-901')).rejects.toThrow(/cannot be its own residual parent/);
    expect(mockRequest).not.toHaveBeenCalled();
  });

  it.each([
    ['--labels', 'a'],
    ['--add-labels', 'a'],
    ['--remove-labels', 'a'],
    ['--fix-version', 'v1.1.3'],
    ['--add-fix-version', 'v1.1.3'],
    ['--affects-version', 'v1.1.3'],
  ])('refuses --residual-of combined with %s', async (flag, value) => {
    await expect(run('ACME-901', '--residual-of', 'ACME-900', flag, value)).rejects.toThrow(/cannot be combined/);
    expect(mockRequest).not.toHaveBeenCalled();
  });

  it('fails loud when a depth >= 2 residual still reads back with its fixVersion', async () => {
    dropFixVersions = false;
    issues['ACME-900'] = { labels: ['residual-depth-1'], fixVersions: [] };
    issues['ACME-901'] = { labels: ['residual-depth-2'], fixVersions: [{ name: 'v1.1.3' }] };
    await expect(run('ACME-901', '--residual-of', 'ACME-900')).rejects.toThrow(/fix-version was not changed/);
  });

  it('refuses to guess the depth when the parent read carries no labels list', async () => {
    issues['ACME-900'] = {};
    issues['ACME-901'] = { labels: [], fixVersions: [{ name: 'v1.1.3' }] };
    await expect(run('ACME-901', '--residual-of', 'ACME-900')).rejects.toThrow(/read of ACME-900 carried no labels list/);
    expect(puts()).toHaveLength(0);
  });

  it('refuses to skip the fixVersion drop when the own read carries no fixVersions list', async () => {
    issues['ACME-900'] = { labels: ['residual-depth-1'] };
    issues['ACME-901'] = { labels: [] };
    await expect(run('ACME-901', '--residual-of', 'ACME-900')).rejects.toThrow(/read of ACME-901 carried no fixVersions list/);
    expect(puts()).toHaveLength(0);
  });

  it('fails loud when the read-back carries no fixVersions list at all', async () => {
    omitFixVersionsReadBack = true;
    issues['ACME-900'] = { labels: ['residual-depth-1'], fixVersions: [] };
    issues['ACME-901'] = { labels: ['residual-depth-2'], fixVersions: [{ name: 'v1.1.3' }] };
    await expect(run('ACME-901', '--residual-of', 'ACME-900')).rejects.toThrow(/fix-version was not changed.*no fixVersions list/s);
  });
});

describe('edit keeps the ticket standard', () => {
  it('newViolations names only the (rule, field) errors the edit adds', async () => {
    const { newViolations } = await import('./edit.js');
    const d = (rule: string, field: string, severity: 'error' | 'warning' = 'error') => ({ rule, field, severity, message: `${rule} ${field}` });
    expect(newViolations([d('body.section.missing', 'body.Proof')], [d('body.section.missing', 'body.Proof'), d('body.placeholder', 'body.Plan')]))
      .toEqual([d('body.placeholder', 'body.Plan')]);
    expect(newViolations([], [d('metric.required', 'body.Metric', 'warning')])).toEqual([]);
  });

  it.each([
    ['lacks the Repro line', 'it looks broken'],
    ['drops its Repro line', 'Repro: reproduced — a.sh exits 1'],
  ])('an existing Bug that %s stays editable', async (_name, proof) => {
    const body = (p: string) => `## Impact\na\n\n## What\nb\n\n## Why\nc\n\n## Plan\n1. d\n\n## DoD\n- e\n\n## Proof\n${p}\n\n## Agent detail\nf`;
    const { markdownToAdf } = await import('../adf.js');
    let sent: unknown;
    (request as unknown as ReturnType<typeof vi.fn>).mockImplementation(async (method: string, path: string, b?: { fields?: { description?: unknown } }) => {
      if (method === 'PUT') { sent = b?.fields?.description; return {}; }
      if (String(path).includes('fields=description,labels,parent,issuetype')) {
        return { fields: { issuetype: { name: 'Bug' }, labels: ['standalone'], parent: { key: 'ACME-9' }, description: markdownToAdf(body(proof)) } };
      }
      return { fields: { description: sent } };
    });
    vi.spyOn(console, 'log').mockImplementation(() => {});
    const errors = vi.spyOn(console, 'error').mockImplementation(() => {});
    const { registerEdit } = await import('./edit.js');
    const p = new Command();
    p.exitOverride();
    registerEdit(p);
    await p.parseAsync(['node', 'jira', 'edit', 'ACME-1', '--desc', body('still broken')]);
    expect(sent).toBeDefined();
    expect(errors.mock.calls.join(' ')).not.toMatch(/Repro/);
  });

  it('a read-back that fails after the PUT is reported as unconfirmed, not as a refusal', async () => {
    (request as unknown as ReturnType<typeof vi.fn>).mockImplementation(async (method: string, path: string) => {
      if (method === 'GET' && String(path).includes('fields=description,labels,parent,issuetype')) {
        return { fields: { issuetype: { name: 'Task' }, labels: ['standalone'], parent: { key: 'ACME-9' }, description: null } };
      }
      if (method === 'GET' && PLACEMENT_GET.test(String(path))) return PLACEMENT;
      if (method === 'GET') throw new Error('HTTP 503');
      return {};
    });
    const { registerEdit } = await import('./edit.js');
    const p = new Command();
    p.exitOverride();
    registerEdit(p);
    await expect(p.parseAsync(['node', 'jira', 'edit', 'ACME-1', '--priority', 'High'])).rejects.toThrow(/PUT was sent but the read-back failed.*unconfirmed/);
  });

  it('a ticket whose current state cannot be read is refused before the PUT', async () => {
    (request as unknown as ReturnType<typeof vi.fn>).mockImplementation(async (method: string, path: string) => {
      if (method === 'GET' && String(path).includes('fields=description,labels,parent,issuetype')) throw new Error('HTTP 503');
      return {};
    });
    const { registerEdit } = await import('./edit.js');
    const p = new Command();
    p.exitOverride();
    registerEdit(p);
    await expect(p.parseAsync(['node', 'jira', 'edit', 'ACME-1', '--desc', 'x'])).rejects.toThrow(/could not be read.*refusing to edit it blind/);
    expect((request as unknown as ReturnType<typeof vi.fn>).mock.calls.some((c) => c[0] === 'PUT')).toBe(false);
  });
});

describe('edit --phase swaps the one phase label', () => {
  let labels: string[];
  let applyRemove: boolean;
  const mockRequest = () => request as unknown as ReturnType<typeof vi.fn>;
  const puts = () => mockRequest().mock.calls.filter((c) => c[0] === 'PUT');

  beforeEach(() => {
    vi.clearAllMocks();
    vi.spyOn(console, 'log').mockImplementation(() => {});
    vi.spyOn(console, 'error').mockImplementation(() => {});
    vi.spyOn(process, 'exit').mockImplementation(((c?: number) => { throw new Error(`__exit ${c ?? 0}`); }) as never);
    labels = ['standalone', 'phase:design'];
    applyRemove = true;
    mockRequest().mockImplementation(async (method: string, path: string, body?: { update?: { labels?: Array<{ add?: string; remove?: string }> } }) => {
      if (method === 'GET' && SNAPSHOT_GET.test(String(path))) {
        return { fields: { issuetype: { name: 'Task' }, labels: [...labels], parent: { key: 'ACME-9' }, description: null } };
      }
      if (method === 'GET') return { fields: { labels: [...labels] } };
      if (method === 'PUT') {
        for (const op of body?.update?.labels ?? []) {
          if (op.add && !labels.includes(op.add)) labels.push(op.add);
          if (op.remove && applyRemove) labels = labels.filter((l) => l !== op.remove);
        }
      }
      return {};
    });
  });

  async function edit(...args: string[]) {
    const { registerEdit } = await import('./edit.js');
    const p = new Command();
    p.exitOverride();
    registerEdit(p);
    await p.parseAsync(['node', 'jira', 'edit', 'ACME-1', ...args]);
  }

  it('--phase sliced on a phase:design ticket sends the swap in one PUT and reads the labels back', async () => {
    await edit('--phase', 'sliced');
    expect(puts()).toHaveLength(1);
    expect(puts()[0][2]).toEqual({ update: { labels: [{ remove: 'phase:design' }, { add: 'phase:sliced' }] } });
    const after = mockRequest().mock.calls.findIndex((c) => c[0] === 'PUT');
    expect(mockRequest().mock.calls.slice(after + 1).some((c) => c[0] === 'GET' && /fields=.*labels/.test(String(c[1])))).toBe(true);
    expect(labels).toEqual(['standalone', 'phase:sliced']);
  });

  it('a read-back holding two phase labels exits non-zero', async () => {
    applyRemove = false;
    await expect(edit('--phase', 'sliced')).rejects.toThrow(/phase/);
  });

  it('--phase build on a ticket with no phase label adds it', async () => {
    labels = ['standalone'];
    await edit('--phase', 'build');
    expect(puts()[0][2]).toEqual({ update: { labels: [{ add: 'phase:build' }] } });
  });

  it('--phase none removes the one there', async () => {
    await edit('--phase', 'none');
    expect(puts()[0][2]).toEqual({ update: { labels: [{ remove: 'phase:design' }] } });
    expect(labels).toEqual(['standalone']);
  });

  it('--phase waiting exits 2 naming the five and that waiting is retired, before any request', async () => {
    await expect(edit('--phase', 'waiting')).rejects.toThrow('__exit 2');
    const err = vi.mocked(console.error).mock.calls.flat().join('\n');
    expect(err).toMatch(/retired: a wait is a ticket-hold\.sh hold/);
    expect(err).toMatch(/design, ready, build, sliced, last-step/);
    expect(mockRequest()).not.toHaveBeenCalled();
  });

  it('--phase bogus exits 2 naming the five, before any request', async () => {
    await expect(edit('--phase', 'bogus')).rejects.toThrow('__exit 2');
    expect(vi.mocked(console.error).mock.calls.flat().join('\n')).toMatch(/design, ready, build, sliced, last-step/);
    expect(mockRequest()).not.toHaveBeenCalled();
  });

  it.each([
    [['--labels', 'a']],
    [['--remove-labels', 'held']],
    [['--add-labels', 'phase:x']],
  ])('--phase with %j exits 2 before any request', async (extra) => {
    await expect(edit('--phase', 'sliced', ...extra)).rejects.toThrow('__exit 2');
    expect(mockRequest()).not.toHaveBeenCalled();
  });

  it('--phase with --add-labels of a non-phase label is allowed, in the same PUT', async () => {
    await edit('--phase', 'sliced', '--add-labels', 'other');
    expect(puts()).toHaveLength(1);
    expect(puts()[0][2]).toEqual({ update: { labels: [{ add: 'other' }, { remove: 'phase:design' }, { add: 'phase:sliced' }] } });
  });
});

describe('12509: edit files its arrival request once the read-back shows the target landed', () => {
  let root: string;
  let errs: string[];
  let held: string[];
  const KNOWN = [{ id: '1', name: 'v1.0.0' }, { id: '2', name: 'v1.0.1' }];
  const requests = () => {
    try {
      return readFileSync(join(root, 'state', 'R1', 'requests.jsonl'), 'utf8').split('\n').filter(Boolean).map((l) => JSON.parse(l) as Record<string, unknown>);
    } catch (e) {
      if ((e as NodeJS.ErrnoException).code === 'ENOENT') return [];
      throw e;
    }
  };
  const edit = async (...args: string[]) => {
    const { registerEdit } = await import('./edit.js');
    const p = new Command();
    p.exitOverride();
    registerEdit(p);
    await p.parseAsync(['node', 'jira', 'edit', 'ACME-1', ...args]);
  };

  beforeEach(async () => {
    vi.restoreAllMocks();
    root = mkdtempSync(join(tmpdir(), 'edit-arrive-'));
    errs = [];
    held = [];
    vi.stubEnv('HIMMEL_RELEASE_STATE_DIR', join(root, 'state'));
    vi.stubEnv('HIMMEL_RELEASE_KEY_DIR', join(root, 'keys'));
    vi.stubEnv('HIMMEL_ADMISSIONS_LEDGER', join(root, 'adm.jsonl'));
    vi.stubEnv('HIMMEL_RELEASE_MANAGER', '');
    vi.stubEnv('HIMMEL_CONSOLE_LEG', '');
    vi.stubEnv('HIMMEL_VERSION_WRITER', '');
    vi.stubEnv('JIRA_PROJECT_KEY', 'ACME');
    vi.spyOn(console, 'log').mockImplementation(() => {});
    vi.spyOn(console, 'error').mockImplementation((s: unknown) => { errs.push(String(s)); });
    writeFileSync(join(root, 'verbatim.txt'), 'R1 = v1.0.0\n');
    const { registerRelease } = await import('./release.js');
    const rp = new Command();
    rp.exitOverride();
    registerRelease(rp);
    await rp.parseAsync(['node', 'jira', 'release', 'operator', 'declare', 'R1', '--versions', 'v1.0.0,v1.0.1', '--decision', '214', '--verbatim-file', join(root, 'verbatim.txt')]);
    mockImpl(async (method: string, path: string, body?: never) => {
      if (method === 'PUT') {
        const b = body as { fields?: { fixVersions?: Array<{ name: string }> }; update?: { fixVersions?: Array<{ add?: { name: string } }> } };
        if (b.fields?.fixVersions) held = b.fields.fixVersions.map((v) => v.name);
        for (const op of b.update?.fixVersions ?? []) if (op.add) held = [...new Set([...held, op.add.name])];
        return {};
      }
      return path.endsWith('/versions') ? KNOWN : { fields: { fixVersions: held.map((name) => ({ name })) } };
    });
  });
  afterEach(() => {
    vi.unstubAllEnvs();
    rmSync(root, { recursive: true, force: true });
  });

  it('12509-E1: edit --fix-version and --add-fix-version each file one arrival request', async () => {
    await edit('--fix-version', 'v1.0.0');
    expect(requests()).toEqual([expect.objectContaining({ verb: 'INTAKE', key: 'ACME-1', to_v: 'v1.0.0', from: 'arrive', state: 'open', evidence: expect.objectContaining({ rule: 'placement', mechanism: 'hand' }) })]);
    expect(errs.join('\n')).toMatch(/ARRIVAL-QUEUED ACME-1 v1\.0\.0 Q-R1-/);
    await edit('--add-fix-version', 'v1.0.1');
    expect(requests().map((r) => r['to_v'])).toContain('v1.0.1');
  });

  it('12509-E1: a PUT whose read-back lacks the target files nothing', async () => {
    mockImpl(async (method: string, path: string) => (method === 'PUT' ? {} : path.endsWith('/versions') ? KNOWN : { fields: { fixVersions: [] } }));
    await expect(edit('--fix-version', 'v1.0.0')).rejects.toThrow(/was not changed/);
    expect(requests()).toEqual([]);
  });

  it('12509-E2: a merge-stamp edit with filing made to throw prints ARRIVAL-UNFILED and still exits 0', async () => {
    vi.stubEnv('HIMMEL_VERSION_WRITER', 'merge-stamp');
    vi.stubEnv('HIMMEL_RELEASE_MANAGER', '1');
    const exit = vi.spyOn(process, 'exit').mockImplementation(((c?: number) => { throw new Error(`exit ${c}`); }) as never);
    await edit('--fix-version', 'v1.0.0');
    expect(held).toEqual(['v1.0.0']);
    expect(errs.join('\n')).toMatch(/ARRIVAL-UNFILED ACME-1 v1\.0\.0: .*re-run: jira fix-version ACME-1 --add v1\.0\.0/);
    expect(exit).not.toHaveBeenCalled();
    expect(requests()).toEqual([]);
  });

  it('the arrival request names a machine writer as its mechanism', async () => {
    vi.stubEnv('HIMMEL_VERSION_WRITER', 'merge-stamp');
    await edit('--fix-version', 'v1.0.0');
    expect(requests()[0]).toMatchObject({ evidence: expect.objectContaining({ mechanism: 'merge-stamp' }) });
  });
});

describe('edit and the operator decision on a backlog Bug', () => {
  let root: string;
  type Ticket = { type: string; priority: string; labels: string[]; status: string; fixVersions: Array<{ name: string }> };
  type Put = { fields?: { priority?: { name: string }; labels?: string[] }; update?: { labels?: Array<{ add?: string }>; fixVersions?: Array<{ add?: { name: string } }> } };
  let ticket: Ticket;
  const mockRequest = vi.mocked(request);
  const cli = async (register: (p: Command) => void, argv: string[]) => {
    const p = new Command();
    p.exitOverride();
    register(p);
    await p.parseAsync(['node', 'jira', ...argv]);
  };
  const edit = async (...a: string[]) => cli((await import('./edit.js')).registerEdit, ['edit', 'ACME-1', ...a]);
  const puts = () => mockRequest.mock.calls.filter((c) => c[0] === 'PUT');
  const REFUSED = /High or security Bug enters the backlog only by an operator decision: pass --decision/;

  beforeEach(async () => {
    root = mkdtempSync(join(tmpdir(), 'edit-backlog-'));
    ticket = { type: 'Bug', priority: 'Medium', labels: ['standalone'], status: 'Backlog', fixVersions: [] };
    vi.stubEnv('JIRA_PROJECT_KEY', 'ACME');
    vi.stubEnv('HOME', join(root, 'home'));
    vi.stubEnv('HIMMEL_RELEASE_STATE_DIR', join(root, 'release'));
    vi.stubEnv('HIMMEL_RELEASE_KEY_DIR', join(root, 'keys'));
    vi.stubEnv('HIMMEL_RELEASE_MANAGER', '');
    vi.stubEnv('CLAUDECODE', '');
    vi.stubEnv('HIMMEL_CONSOLE_LEG', '');
    vi.spyOn(console, 'log').mockImplementation(() => {});
    vi.spyOn(console, 'error').mockImplementation(() => {});
    writeFileSync(join(root, 'verbatim.txt'), 'R1 = v1.1.3\n');
    await cli((await import('./release.js')).registerRelease, ['release', 'operator', 'declare', 'R1', '--versions', 'v1.1.3', '--decision', '214', '--verbatim-file', join(root, 'verbatim.txt')]);
    mkdirSync(join(root, 'specs', 'decisions'), { recursive: true });
    writeFileSync(join(root, 'specs', 'decisions', 'verbatim-decision-9-op.txt'), 'Operator:\n\n"leave it for later"\n');
    mockRequest.mockReset();
    mockRequest.mockImplementation((async (method: string, path: string, body?: Put) => {
      if (path.startsWith('/project/')) return [{ name: 'v1.1.3', released: false, archived: false }];
      if (path === '/issue/ACME-900?fields=labels') return { fields: { labels: ['residual-depth-1'] } };
      if (path === '/issue/ACME-1/transitions') {
        if (method === 'POST') ticket.status = 'To Do';
        return { transitions: [{ id: '11', name: 'To Do', to: { name: 'To Do' } }] };
      }
      if (method === 'PUT') {
        if (body?.fields?.priority) ticket.priority = body.fields.priority.name;
        const removed = (body?.update?.labels ?? []).map((o) => (o as { remove?: string }).remove);
        ticket.labels = [...(body?.fields?.labels ?? ticket.labels), ...(body?.update?.labels ?? []).flatMap((o) => (o.add ? [o.add] : []))]
          .filter((l) => !removed.includes(l));
        if (body?.update?.fixVersions) ticket.fixVersions = body.update.fixVersions.flatMap((op) => op.add ? [op.add] : []);
        return {};
      }
      return { fields: {
        issuetype: { name: ticket.type }, priority: { name: ticket.priority }, labels: ticket.labels,
        status: { name: ticket.status }, fixVersions: ticket.fixVersions, versions: [{ name: 'v1.1.3' }],
        summary: 'new title', description: null,
      } };
    }) as never);
  });
  afterEach(() => {
    vi.restoreAllMocks();
    vi.unstubAllEnvs();
    rmSync(root, { recursive: true, force: true });
  });

  it.each([
    ['raising a Medium Bug to High', {}, ['--priority', 'High']],
    ['raising a High Bug to Highest', { priority: 'High' }, ['--priority', 'Highest']],
    ['adding the security label', {}, ['--add-labels', 'security']],
    ['replacing the labels with security among them', {}, ['--labels', 'standalone,security']],
    ['raising a Bug still parked by the legacy label', { status: 'To Do', labels: ['standalone', 'backlog'] }, ['--priority', 'High']],
  ])('refuses %s, before the PUT', async (_name, over, argv) => {
    Object.assign(ticket, over);
    await expect(edit(...argv)).rejects.toThrow(REFUSED);
    expect(puts()).toEqual([]);
  });

  it.each(['To Do', 'Backlog'])('refuses dropping the last version of a High Bug in %s, before the PUT', async (status) => {
    Object.assign(ticket, { priority: 'High', status, fixVersions: [{ name: 'v1.1.3' }] });
    await expect(edit('--residual-of', 'ACME-900')).rejects.toThrow(REFUSED);
    expect(puts()).toEqual([]);
  });

  it('refuses a decision with no words', async () => {
    await expect(edit('--priority', 'High', '--decision', '9')).rejects.toThrow(/--decision needs --words/);
    await expect(edit('--title', 'new title', '--decision', '9')).rejects.toThrow(/--decision needs --words/);
    expect(puts()).toEqual([]);
  });

  it('refuses words the decision file does not hold', async () => {
    await expect(edit('--priority', 'High', '--decision', '9', '--words', 'ship it now')).rejects.toThrow(/--words for decision 9/);
    expect(puts()).toEqual([]);
  });

  it('moves a Bug out of Backlog when the priority raise also adds a version', async () => {
    const { placeBacklog } = await import('../backlog.js');
    const actual = await vi.importActual<typeof import('../backlog.js')>('../backlog.js');
    await vi.mocked(placeBacklog).withImplementation(actual.placeBacklog, () => edit('--priority', 'High', '--add-fix-version', 'v1.1.3'));
    expect(ticket).toMatchObject({ priority: 'High', status: 'To Do', fixVersions: [{ name: 'v1.1.3' }] });
  });

  it('verifies the words against this project\'s release while another project has one too', async () => {
    vi.stubEnv('JIRA_PROJECT_KEY', 'OTHER');
    await cli((await import('./release.js')).registerRelease, ['release', 'operator', 'declare', 'R2', '--versions', 'v9.0.0', '--decision', '214', '--verbatim-file', join(root, 'verbatim.txt')]);
    vi.stubEnv('JIRA_PROJECT_KEY', 'ACME');
    await edit('--priority', 'High', '--decision', '9', '--words', 'leave it for later');
    expect(puts()).toHaveLength(1);
  });

  it.each([
    ['raising priority with --decision and --words', {}, ['--priority', 'High', '--decision', '9', '--words', 'leave it for later']],
    ['a Medium Bug', {}, ['--priority', 'Low']],
    ['raising a Bug while taking off the legacy label', { status: 'To Do', labels: ['standalone', 'backlog'] }, ['--priority', 'High', '--remove-labels', 'backlog']],
    ['another label on a Medium Bug', {}, ['--add-labels', 'console']],
    ['the title of a High Bug already in the backlog', { priority: 'High' }, ['--title', 'new title']],
    ['another label on a High Bug already in the backlog', { priority: 'High' }, ['--add-labels', 'console']],
    ['raising a Bug that is not in the backlog', { status: 'To Do' }, ['--priority', 'High']],
    ['raising a Task in the backlog', { type: 'Task' }, ['--priority', 'High']],
    ['dropping the version of a High Bug in progress', { priority: 'High', status: 'In Progress', fixVersions: [{ name: 'v1.1.3' }] }, ['--residual-of', 'ACME-900']],
    ['dropping the version of a Medium Bug', { status: 'To Do', fixVersions: [{ name: 'v1.1.3' }] }, ['--residual-of', 'ACME-900']],
  ])('still allows %s', async (_name, over, argv) => {
    Object.assign(ticket, over);
    await edit(...argv);
    expect(puts()).toHaveLength(1);
  });
});
