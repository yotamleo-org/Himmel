import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { mkdtempSync, readdirSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { Command } from 'commander';
import { pickPageAttachments, registerAttachments } from './attachments.js';

const list = [
  { id: 'att1', title: 'a.png', downloadLink: '/download/att/1' },
  { id: 'att2', title: 'b.pdf', downloadLink: '/download/att/2' },
];

describe('confluence attachment selection', () => {
  it('selects one by id', () => {
    expect(pickPageAttachments(list, 'att2', false)).toEqual([list[1]]);
  });
  it('selects all with --all', () => {
    expect(pickPageAttachments(list, undefined, true)).toHaveLength(2);
  });
  it('throws on a missing id', () => {
    expect(() => pickPageAttachments(list, 'nope', false)).toThrow(/no attachment/i);
  });
  it('throws on duplicate titles in --all', () => {
    const dup = [{ id: '1', title: 'x', downloadLink: '/a' }, { id: '2', title: 'x', downloadLink: '/b' }];
    expect(() => pickPageAttachments(dup, undefined, true)).toThrow(/duplicate filename/i);
  });
});

describe('confluence attachments on a page with more than one page of results', () => {
  const origin = 'https://jira.example.invalid';
  let out = '';

  beforeEach(() => { out = mkdtempSync(join(tmpdir(), 'attachments-')); });

  afterEach(() => {
    vi.unstubAllGlobals();
    vi.unstubAllEnvs();
    vi.restoreAllMocks();
    rmSync(out, { recursive: true, force: true });
  });

  async function run(argv: string[], nextFor?: (at: number) => string | undefined) {
    const total = 60, size = 25;
    const requested: string[] = [];
    const lines: string[] = [];
    vi.stubEnv('JIRA_BASE_URL', origin);
    vi.stubEnv('JIRA_ALLOW_HOST', 'jira.example.invalid');
    vi.spyOn(console, 'log').mockImplementation((line: string) => { lines.push(line); });
    vi.stubGlobal('fetch', async (input: string) => {
      requested.push(String(input));
      if (requested.length > 100) throw new Error('the stand-in stops a command that never ends');
      const url = new URL(String(input));
      if (url.pathname !== '/wiki/api/v2/pages/1/attachments') return new Response('made-up');
      const at = Number(url.searchParams.get('cursor') ?? 0);
      const results = Array.from({ length: Math.max(0, Math.min(size, total - at)) }, (_, i) => (
        { id: `a${at + i + 1}`, title: `file-${at + i + 1}.txt`, downloadLink: `/wiki/dl/${at + i + 1}` }));
      const next = nextFor ? nextFor(at)
        : at + size < total ? `/wiki/api/v2/pages/1/attachments?cursor=${at + size}` : undefined;
      return new Response(JSON.stringify({ results, _links: next ? { next } : {} }));
    });
    const program = new Command().exitOverride();
    registerAttachments(program);
    await program.parseAsync(argv, { from: 'user' });
    return { requested, lines };
  }

  it('lists every file', async () => {
    const { lines } = await run(['attachments', '1']);
    expect(lines).toHaveLength(60);
    expect(lines[59]).toBe('a60\tfile-60.txt');
  });

  it('downloads every file with --all', async () => {
    await run(['download', '1', '--all', '--out', out]);
    expect(readdirSync(out)).toHaveLength(60);
  });

  it('downloads by id without asking for pages after the one that holds it', async () => {
    const { requested } = await run(['download', '1', 'a3', '--out', out], () => 'https://other.example.invalid/wiki/api/v2/pages/1/attachments?cursor=25');
    expect(readdirSync(out)).toEqual(['file-3.txt']);
    expect(requested).toHaveLength(2);
  });

  it('stops with an error when a next-page link repeats', async () => {
    await expect(run(['attachments', '1'], () => '/wiki/api/v2/pages/1/attachments?cursor=25'))
      .rejects.toThrow(/pagination loop/);
  });

  it('does not follow a next-page link to another host', async () => {
    const elsewhere = 'https://other.example.invalid/wiki/api/v2/pages/1/attachments?cursor=25';
    await expect(run(['attachments', '1'], () => elsewhere)).rejects.toThrow(/another host/);
  });
});
