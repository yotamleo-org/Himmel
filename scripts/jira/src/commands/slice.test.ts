// Promise: a regression where slice create files anything but a labelled child of the project's own sub-task type (Sub-task or Subtask) under its parent with the parent's fix version, writes when that type cannot be read, accepts a repeated slice id, or where slice list stops reading the child Sub-tasks.
import { describe, it, expect, vi, afterEach } from 'vitest';
import { Command } from 'commander';
import {
  childSubtasks,
  createSlice,
  formatSliceRow,
  listSlices,
  parseSliceId,
  registerSlice,
  sliceIdOf,
  sliceLabel,
} from './slice.js';
import { resetSectorCache } from './sector.js';

type Call = { method: string; path: string; body?: unknown };

/** A mocked Jira: scripted answers by method + path prefix; no network is touched. */
function mockJira(answers: Array<[string, string, unknown]>) {
  const calls: Call[] = [];
  const req = vi.fn(async (method: string, path: string, body?: unknown) => {
    calls.push({ method, path, body });
    const hit = answers.find(([m, p]) => m === method && path.startsWith(p));
    if (!hit) throw new Error(`unmocked ${method} ${path}`);
    return hit[2];
  });
  return { req: req as never, calls };
}

const parentIssue = (extra: Record<string, unknown> = {}) => ({
  fields: { project: { key: 'HIMMEL' }, issuetype: { name: 'Task', subtask: false }, fixVersions: [{ name: 'v1.1.3' }], ...extra },
});
const project = (...subtaskNames: string[]) => ({
  issueTypes: [{ name: 'Task', subtask: false }, ...subtaskNames.map((name) => ({ name, subtask: true })), { name: 'Epic', subtask: false }],
});
const child = (key: string, slice: string | null, status = 'To Do', summary = 'x') => ({
  key,
  fields: { summary, status: { name: status }, labels: slice ? [sliceLabel(slice)] : [] },
});

afterEach(() => {
  delete process.env.JIRA_SECTOR_FIELD;
  resetSectorCache();
  vi.restoreAllMocks();
});

describe('slice ids', () => {
  it('accepts T1, S2, R6a and trims', () => {
    expect(parseSliceId(' T1 ')).toBe('T1');
    expect(parseSliceId('S12')).toBe('S12');
    expect(parseSliceId('R6a')).toBe('R6a');
  });
  it.each(['', 'T', '1', 'T1 T2', 'T1:x', 'slice1', 'T1A', 'T-1'])('rejects %j', (bad) => {
    expect(() => parseSliceId(bad)).toThrow(/not a slice id/);
  });
  it('round-trips through the label', () => {
    expect(sliceLabel('S1')).toBe('slice:S1');
    expect(sliceIdOf(['core', 'slice:S1'])).toBe('S1');
    expect(sliceIdOf(['core'])).toBeUndefined();
    expect(sliceIdOf(undefined)).toBeUndefined();
  });
});

describe('listSlices', () => {
  it('lists key, slice id, status and summary; a Sub-task without a label has a null slice', async () => {
    const { req, calls } = mockJira([['GET', '/search/jql', { issues: [child('H-2', 'S1', 'Done', 'one'), child('H-3', null, 'To Do', 'two')] }]]);
    expect(await listSlices('H-1', req)).toEqual([
      { key: 'H-2', slice: 'S1', status: 'Done', summary: 'one' },
      { key: 'H-3', slice: null, status: 'To Do', summary: 'two' },
    ]);
    expect(decodeURIComponent(calls[0].path)).toContain('parent = H-1 AND issuetype in subTaskIssueTypes()');
  });
  it('is empty for a ticket with no Sub-tasks', async () => {
    const { req } = mockJira([['GET', '/search/jql', { issues: [] }]]);
    expect(await listSlices('H-1', req)).toEqual([]);
  });
  it('follows nextPageToken across pages', async () => {
    const pages = [
      { issues: [child('H-2', 'S1')], nextPageToken: 'a' },
      { issues: [child('H-3', 'S2')] },
    ];
    const req = vi.fn(async () => pages.shift()) as never;
    expect((await childSubtasks('H-1', req)).map((c) => c.key)).toEqual(['H-2', 'H-3']);
  });
  it('stops on a repeated page token instead of looping', async () => {
    const req = vi.fn(async () => ({ issues: [child('H-2', 'S1')], nextPageToken: 'same' })) as never;
    await expect(childSubtasks('H-1', req)).rejects.toThrow(/pagination loop/);
  });
  it('formats a row as tab-separated columns', () => {
    expect(formatSliceRow({ key: 'H-2', slice: 'S1', status: 'Done', summary: 'one' })).toBe('H-2\tS1\tDone\tone');
    expect(formatSliceRow({ key: 'H-3', slice: null, status: 'To Do', summary: 't' })).toBe('H-3\t-\tTo Do\tt');
  });
});

describe('createSlice', () => {
  it('files a Subtask under the parent with the slice label and the parent fixVersion', async () => {
    const { req, calls } = mockJira([
      ['GET', '/issue/H-1', parentIssue()],
      ['GET', '/search/jql', { issues: [child('H-2', 'S1')] }],
      ['GET', '/project/HIMMEL', project('Sub-task')],
      ['POST', '/issue', { key: 'H-9', id: '9' }],
    ]);
    const key = await createSlice({ parent: 'H-1', slice: 'S2', title: ' second slice ' }, req);
    expect(key).toBe('H-9');
    const post = calls.find((c) => c.method === 'POST')!;
    expect(post.body).toEqual({
      fields: {
        project: { key: 'HIMMEL' },
        parent: { key: 'H-1' },
        issuetype: { name: 'Sub-task' },
        summary: 'second slice',
        labels: ['slice:S2'],
        fixVersions: [{ name: 'v1.1.3' }],
      },
    });
  });
  it('inherits the Sector when the field is configured and the parent has one', async () => {
    process.env.JIRA_SECTOR_FIELD = 'customfield_10500';
    resetSectorCache();
    const { req, calls } = mockJira([
      ['GET', '/issue/H-1', parentIssue({ customfield_10500: { value: 'Planning & tracking' } })],
      ['GET', '/search/jql', { issues: [] }],
      ['GET', '/project/HIMMEL', project('Sub-task')],
      ['POST', '/issue', { key: 'H-9', id: '9' }],
    ]);
    await createSlice({ parent: 'H-1', slice: 'T1', title: 't' }, req);
    expect(calls[0].path).toContain('customfield_10500');
    const fields = (calls.find((c) => c.method === 'POST')!.body as { fields: Record<string, unknown> }).fields;
    expect(fields['customfield_10500']).toEqual({ value: 'Planning & tracking' });
  });
  it('leaves out fixVersions and Sector when the parent has none', async () => {
    const { req, calls } = mockJira([
      ['GET', '/issue/H-1', { fields: { project: { key: 'HIMMEL' }, issuetype: { name: 'Task' } } }],
      ['GET', '/search/jql', { issues: [] }],
      ['GET', '/project/HIMMEL', project('Sub-task')],
      ['POST', '/issue', { key: 'H-9', id: '9' }],
    ]);
    await createSlice({ parent: 'H-1', slice: 'T1', title: 't' }, req);
    const fields = (calls.find((c) => c.method === 'POST')!.body as { fields: Record<string, unknown> }).fields;
    expect(fields).not.toHaveProperty('fixVersions');
    expect(Object.keys(fields).sort()).toEqual(['issuetype', 'labels', 'parent', 'project', 'summary']);
  });
  it('sends the description as ADF', async () => {
    const { req, calls } = mockJira([
      ['GET', '/issue/H-1', parentIssue()],
      ['GET', '/search/jql', { issues: [] }],
      ['GET', '/project/HIMMEL', project('Sub-task')],
      ['POST', '/issue', { key: 'H-9', id: '9' }],
    ]);
    await createSlice({ parent: 'H-1', slice: 'T1', title: 't', body: 'hello' }, req);
    const fields = (calls.find((c) => c.method === 'POST')!.body as { fields: { description: { type: string } } }).fields;
    expect(fields.description.type).toBe('doc');
  });
  it('refuses a slice id the parent already has, case-insensitively, and writes nothing', async () => {
    const { req, calls } = mockJira([
      ['GET', '/issue/H-1', parentIssue()],
      ['GET', '/search/jql', { issues: [child('H-2', 'S1')] }],
    ]);
    await expect(createSlice({ parent: 'H-1', slice: 's1', title: 't' }, req)).rejects.toThrow(/already has slice s1 \(H-2\)/);
    expect(calls.some((c) => c.method === 'POST')).toBe(false);
  });
  it('refuses a parent that is itself a Sub-task', async () => {
    const { req, calls } = mockJira([['GET', '/issue/H-2', { fields: { project: { key: 'HIMMEL' }, issuetype: { name: 'Sub-task', subtask: true } } }]]);
    await expect(createSlice({ parent: 'H-2', slice: 'S1', title: 't' }, req)).rejects.toThrow(/itself a Sub-task/);
    expect(calls.some((c) => c.method === 'POST')).toBe(false);
  });
  it('refuses a bad slice id and an empty title before any request', async () => {
    const { req, calls } = mockJira([]);
    await expect(createSlice({ parent: 'H-1', slice: 'nope', title: 't' }, req)).rejects.toThrow(/not a slice id/);
    await expect(createSlice({ parent: 'H-1', slice: 'S1', title: '  ' }, req)).rejects.toThrow(/title/);
    expect(calls).toEqual([]);
  });
});

describe('sub-task issue type lookup', () => {
  const answers = (meta: unknown, key = 'HIMMEL'): Array<[string, string, unknown]> => [
    ['GET', '/issue/H-1', parentIssue({ project: { key } })],
    ['GET', '/search/jql', { issues: [] }],
    ['GET', `/project/${key}`, meta],
    ['POST', '/issue', { key: 'H-9', id: '9' }],
  ];
  const create = (req: never) => createSlice({ parent: 'H-1', slice: 'S1', title: 't' }, req);
  const postedType = (calls: Call[]) =>
    (calls.find((c) => c.method === 'POST')!.body as { fields: { issuetype: unknown } }).fields.issuetype;

  it.each(['Sub-task', 'Subtask'])("files the slice as %s when that is the project's sub-task type", async (name) => {
    const { req, calls } = mockJira(answers(project(name)));
    expect(await create(req)).toBe('H-9');
    expect(postedType(calls)).toEqual({ name });
  });
  it("reads the metadata of the parent's own project", async () => {
    const { req, calls } = mockJira(answers(project('Subtask'), 'ACME'));
    await create(req);
    expect(calls.map((c) => c.path).filter((p) => p.startsWith('/project/'))).toEqual(['/project/ACME']);
  });
  it('picks the standard type when the project has other sub-task types too', async () => {
    const { req, calls } = mockJira(answers(project('Technical task', 'Subtask')));
    await create(req);
    expect(postedType(calls)).toEqual({ name: 'Subtask' });
  });
  it.each<[string, unknown, RegExp]>([
    ['no sub-task type at all', project(), /HIMMEL has no Sub-task or Subtask issue type \(its sub-task types: none\).*add one/],
    ['only other sub-task types', project('Technical task'), /\(its sub-task types: Technical task\)/],
    ['a Subtask that is not a sub-task type', { issueTypes: [{ name: 'Subtask', subtask: false }] }, /\(its sub-task types: none\)/],
    ['metadata without issueTypes', {}, /cannot read the issue types of project HIMMEL: .*no issueTypes/],
    ['an empty answer', undefined, /cannot read the issue types of project HIMMEL: .*no issueTypes/],
  ])('refuses and writes nothing on %s', async (_name, meta, message) => {
    const { req, calls } = mockJira(answers(meta));
    await expect(create(req)).rejects.toThrow(message);
    expect(calls.some((c) => c.method === 'POST')).toBe(false);
  });
  it('names the project, the cause and the permission when the metadata read fails, and writes nothing', async () => {
    const { req, calls } = mockJira(answers(null).filter(([, p]) => !p.startsWith('/project/')));
    await expect(create(req)).rejects.toThrow(
      /cannot read the issue types of project HIMMEL: unmocked GET \/project\/HIMMEL.*Browse projects/,
    );
    expect(calls.some((c) => c.method === 'POST')).toBe(false);
  });
});

describe('slice CLI', () => {
  it('registers create and list under slice', () => {
    const program = new Command();
    registerSlice(program);
    const slice = program.commands.find((c) => c.name() === 'slice')!;
    expect(slice.commands.map((c) => c.name()).sort()).toEqual(['create', 'list']);
  });
});
