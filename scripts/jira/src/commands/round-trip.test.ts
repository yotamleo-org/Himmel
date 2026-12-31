import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { Command } from 'commander';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

vi.mock('../client.js', async (importOriginal) => ({
  ...(await importOriginal<typeof import('../client.js')>()),
  request: vi.fn(),
}));
vi.mock('../breadcrumb.js', () => ({ writeJiraBreadcrumb: vi.fn() }));

import { request } from '../client.js';
import { registerEdit } from './edit.js';
import { registerGet } from './get.js';

const BODY = {
  type: 'doc',
  version: 1,
  content: [
    { type: 'heading', attrs: { level: 2 }, content: [{ type: 'text', text: 'What' }] },
    {
      type: 'paragraph',
      content: [
        { type: 'text', text: 'The function chain_merge_plan and the name _private_ stay. Run ' },
        { type: 'text', text: 'chain_merge_plan --dry_run', marks: [{ type: 'code' }] },
        { type: 'text', text: ' first.' },
      ],
    },
    { type: 'codeBlock', attrs: { language: 'sh' }, content: [{ type: 'text', text: 'chain_merge_plan *.md\n\n# done' }] },
    { type: 'paragraph', content: [{ type: 'text', text: 'Last line.' }] },
  ],
};
const JIRA_ONLY = {
  type: 'panel',
  attrs: { panelType: 'info', localId: 'p-1' },
  content: [{ type: 'paragraph', attrs: { localId: 'p-2' }, content: [{ type: 'mention', attrs: { id: 'u-1', text: '@someone' } }] }],
};

describe('a description that goes through get and edit', () => {
  let dir: string;
  let stored: unknown;
  let printed: string[];
  let puts: number;

  const run = async (register: (p: Command) => void, ...args: string[]): Promise<void> => {
    const p = new Command();
    p.exitOverride();
    register(p);
    await p.parseAsync(['node', 'jira', ...args]);
  };
  const file = (body: string): string => {
    const path = join(dir, 'body.md');
    writeFileSync(path, body);
    return path;
  };

  beforeEach(() => {
    dir = mkdtempSync(join(tmpdir(), 'round-trip-'));
    stored = structuredClone(BODY);
    printed = [];
    puts = 0;
    vi.spyOn(console, 'log').mockImplementation((s: unknown) => { printed.push(String(s)); });
    vi.spyOn(console, 'error').mockImplementation(() => {});
    vi.mocked(request).mockImplementation((async (method: string, _path: string, body?: { fields: { description: unknown } }) => {
      if (method === 'PUT') {
        puts += 1;
        stored = structuredClone(body!.fields.description);
        return {};
      }
      return {
        key: 'ACME-1',
        fields: { summary: 'S', status: { name: 'To Do' }, issuetype: { name: 'Task' }, labels: ['standalone'], ...(stored === undefined ? {} : { description: stored }) },
      };
    }) as never);
  });
  afterEach(() => {
    vi.restoreAllMocks();
    rmSync(dir, { recursive: true, force: true });
  });

  it('keeps identifiers, inline code and a fenced block when get output is saved with --desc-file', async () => {
    await run(registerGet, 'get', 'ACME-1');
    const body = printed[0]!.slice(printed[0]!.indexOf('\n\n') + 2);
    await run(registerEdit, 'edit', 'ACME-1', '--desc-file', file(body));
    expect(puts).toBe(1);
    expect(stored).toEqual(BODY);
  });

  it('--append-section adds a section and leaves every earlier node byte-identical', async () => {
    const before = { ...BODY, content: [...BODY.content, JIRA_ONLY] };
    stored = structuredClone(before);
    await run(registerEdit, 'edit', 'ACME-1', '--append-section', file('## Update\n\nUses `x_y`.\n'));
    const after = stored as typeof BODY;
    expect(JSON.stringify(after.content.slice(0, before.content.length))).toBe(JSON.stringify(before.content));
    expect(after.content.slice(before.content.length)).toEqual([
      { type: 'heading', attrs: { level: 2 }, content: [{ type: 'text', text: 'Update' }] },
      { type: 'paragraph', content: [{ type: 'text', text: 'Uses ' }, { type: 'text', text: 'x_y', marks: [{ type: 'code' }] }, { type: 'text', text: '.' }] },
    ]);
  });

  it('--append-section fills an empty description', async () => {
    stored = null;
    await run(registerEdit, 'edit', 'ACME-1', '--append-section', file('First.'));
    expect(stored).toEqual({ type: 'doc', version: 1, content: [{ type: 'paragraph', content: [{ type: 'text', text: 'First.' }] }] });
  });

  it('--append-section writes nothing when somebody changed the description in between', async () => {
    const answer = vi.mocked(request).getMockImplementation()!;
    vi.mocked(request).mockImplementation((async (...args: [string, string]) => {
      const got = await answer(...args);
      stored = { ...BODY, content: [...BODY.content, JIRA_ONLY] };
      return got;
    }) as never);
    await expect(run(registerEdit, 'edit', 'ACME-1', '--append-section', file('More.'))).rejects.toThrow(/changed while this edit ran/);
    expect(puts).toBe(0);
  });

  it('--append-section fails when Jira did not keep the section', async () => {
    const answer = vi.mocked(request).getMockImplementation()!;
    vi.mocked(request).mockImplementation((async (method: string, ...rest: [string]) => (method === 'PUT' ? {} : answer(method, ...rest))) as never);
    await expect(run(registerEdit, 'edit', 'ACME-1', '--append-section', file('More.'))).rejects.toThrow(/description was not changed/);
  });

  it.each([
    ['an empty file', ' \n', [], /file is empty/],
    ['a second body flag', 'More.', ['--desc', 'x'], /mutually exclusive/],
  ])('--append-section refuses %s and writes nothing', async (_name, body, extra, why) => {
    await expect(run(registerEdit, 'edit', 'ACME-1', '--append-section', file(body), ...extra)).rejects.toThrow(why);
    expect(puts).toBe(0);
  });

  it('--append-section refuses a ticket whose description could not be read', async () => {
    stored = undefined;
    await expect(run(registerEdit, 'edit', 'ACME-1', '--append-section', file('More.'))).rejects.toThrow(/no description field/);
    expect(puts).toBe(0);
  });
});
