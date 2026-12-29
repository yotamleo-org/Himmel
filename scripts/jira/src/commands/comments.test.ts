import { describe, it, expect, vi, beforeEach } from 'vitest';
import { Command } from 'commander';

vi.mock('../client.js', () => ({ request: vi.fn() }));

import { request } from '../client.js';
import { registerComments, formatComments, selectComments } from './comments.js';
import type { JiraCommentEntry } from './comments.js';

const mockRequest = request as unknown as ReturnType<typeof vi.fn>;

function freshProgram(): Command {
  const p = new Command();
  p.exitOverride();
  registerComments(p);
  return p;
}

function comment(id: string, created: string, text = 'x'): JiraCommentEntry {
  return {
    id,
    created,
    author: { displayName: `author-${id}` },
    body: { type: 'doc', version: 1, content: [{ type: 'paragraph', content: [{ type: 'text', text }] }] },
  };
}

beforeEach(() => {
  vi.clearAllMocks();
  mockRequest.mockReset();
  vi.spyOn(console, 'log').mockImplementation(() => {});
});

describe('selectComments', () => {
  it('sorts oldest first regardless of API-returned order', () => {
    const out = selectComments([
      comment('2', '2026-01-02T00:00:00.000Z'),
      comment('1', '2026-01-01T00:00:00.000Z'),
    ]);
    expect(out.map((c) => c.id)).toEqual(['1', '2']);
  });

  it('--last N keeps the N most recent, still oldest-first among those', () => {
    const out = selectComments(
      [comment('1', '2026-01-01'), comment('2', '2026-01-02'), comment('3', '2026-01-03')],
      '2',
    );
    expect(out.map((c) => c.id)).toEqual(['2', '3']);
  });

  it('a non-numeric or non-positive --last falls back to no limit', () => {
    const all = [comment('1', '2026-01-01'), comment('2', '2026-01-02')];
    expect(selectComments(all, 'nope').map((c) => c.id)).toEqual(['1', '2']);
    expect(selectComments(all, '0').map((c) => c.id)).toEqual(['1', '2']);
  });
});

describe('formatComments', () => {
  it('renders author, created time, and the ADF body as plain text', () => {
    const out = formatComments([comment('1', '2026-01-01T00:00:00.000Z', 'hello world')]);
    expect(out).toContain('author-1');
    expect(out).toContain('2026-01-01T00:00:00.000Z');
    expect(out).toContain('hello world');
  });

  it('reports no comments when the issue has none', () => {
    expect(formatComments([])).toBe('No comments on this issue.');
  });
});

function pageOf(n: number, from: number): JiraCommentEntry[] {
  return Array.from({ length: n }, (_, i) => {
    const seq = from + i;
    return comment(String(seq), `2026-01-${String(seq).padStart(2, '0')}T00:00:00.000Z`, `body-${seq}`);
  });
}

function serveComments(comments: JiraCommentEntry[], pageSize: number) {
  mockRequest.mockImplementation(async (_method: string, path: string) => {
    const startAt = Number(new URL(path, 'https://example.invalid').searchParams.get('startAt'));
    return { comments: comments.slice(startAt, startAt + pageSize), startAt, maxResults: pageSize, total: comments.length };
  });
}

describe('registerComments (comments <key>)', () => {
  it('GETs /issue/<key>/comment starting at offset 0', async () => {
    mockRequest.mockResolvedValue({ comments: [], startAt: 0, maxResults: 50, total: 0 });
    const p = freshProgram();
    await p.parseAsync(['node', 'jira', 'comments', 'ACME-1']);
    expect(mockRequest).toHaveBeenCalledTimes(1);
    const [method, path] = mockRequest.mock.calls[0];
    expect(method).toBe('GET');
    expect(path).toContain('/issue/ACME-1/comment?');
    expect(path).toContain('startAt=0');
  });

  it('pages through the endpoint: all 52 comments across two pages are printed', async () => {
    serveComments(pageOf(52, 1), 50);
    const p = freshProgram();
    const logSpy = vi.spyOn(console, 'log');
    await p.parseAsync(['node', 'jira', 'comments', 'ACME-1']);
    const out = logSpy.mock.calls.map((c) => c[0]).join('\n');
    expect(out.match(/^author-\d+\t/gm)).toHaveLength(52);
    expect(out).toContain('body-52');
    expect(mockRequest.mock.calls.map(([, path]) => /startAt=(\d+)/.exec(path)?.[1])).toEqual(['0', '50', '0', '50']);
  });

  it('refuses a deletion and addition between pages even when the total stays the same', async () => {
    const comments = pageOf(150, 1);
    serveComments(comments, 100);
    mockRequest.mockImplementationOnce(async () => {
      const first = comments.slice(0, 100);
      comments.shift();
      comments.push(comment('151', '2026-02-01'));
      return { comments: first, total: 150 };
    });
    await expect(freshProgram().parseAsync(['node', 'jira', 'comments', 'ACME-1'])).rejects.toThrow(/comments changed/i);
    expect(console.log).not.toHaveBeenCalled();
  });

  it('refuses a deletion between pages that leaves the second page empty', async () => {
    const comments = pageOf(101, 1);
    serveComments(comments, 100);
    mockRequest.mockImplementationOnce(async () => {
      const first = comments.slice(0, 100);
      comments.shift();
      return { comments: first, total: 101 };
    });
    await expect(freshProgram().parseAsync(['node', 'jira', 'comments', 'ACME-1'])).rejects.toThrow(/comments changed/i);
    expect(console.log).not.toHaveBeenCalled();
  });

  it('--last 2 yields the two newest comments (from page 2), not the tail of page 1', async () => {
    serveComments(pageOf(52, 1), 50);
    const p = freshProgram();
    const logSpy = vi.spyOn(console, 'log');
    await p.parseAsync(['node', 'jira', 'comments', 'ACME-1', '--last', '2']);
    const out = logSpy.mock.calls.map((c) => c[0]).join('\n');
    expect(out.match(/^author-\d+\t/gm)).toEqual(['author-51\t', 'author-52\t']);
    expect(out).not.toContain('body-50');
  });

  it('stops on an empty page even when total lies (no infinite loop)', async () => {
    mockRequest
      .mockResolvedValueOnce({ comments: pageOf(3, 1), startAt: 0, maxResults: 50, total: 999 })
      .mockResolvedValue({ comments: [], startAt: 3, maxResults: 50, total: 999 });
    const p = freshProgram();
    const logSpy = vi.spyOn(console, 'log');
    await p.parseAsync(['node', 'jira', 'comments', 'ACME-1']);
    const out = logSpy.mock.calls.map((c) => c[0]).join('\n');
    expect(out.match(/^author-\d+\t/gm)).toHaveLength(3);
    expect(mockRequest).toHaveBeenCalledTimes(2);
  });

  it('a single page that already covers total makes exactly one request', async () => {
    mockRequest.mockResolvedValue({ comments: pageOf(3, 1), startAt: 0, maxResults: 50, total: 3 });
    const p = freshProgram();
    await p.parseAsync(['node', 'jira', 'comments', 'ACME-1']);
    expect(mockRequest).toHaveBeenCalledTimes(1);
  });

  it('prints oldest-first, honoring --last', async () => {
    mockRequest.mockResolvedValue({
      comments: [comment('2', '2026-01-02T00:00:00.000Z', 'second'), comment('1', '2026-01-01T00:00:00.000Z', 'first')],
    });
    const p = freshProgram();
    const logSpy = vi.spyOn(console, 'log');
    await p.parseAsync(['node', 'jira', 'comments', 'ACME-1', '--last', '1']);
    const out = logSpy.mock.calls.map((c) => c[0]).join('\n');
    expect(out).toContain('second');
    expect(out).not.toContain('first');
  });

  it('--json prints one array of id, created, author and body text, oldest first', async () => {
    mockRequest.mockResolvedValue({
      comments: [comment('20', '2026-01-02T00:00:00.000Z', 'second'), comment('10', '2026-01-01T00:00:00.000Z', 'first')],
    });
    const p = freshProgram();
    const logSpy = vi.spyOn(console, 'log');
    await p.parseAsync(['node', 'jira', 'comments', 'ACME-1', '--json']);
    expect(logSpy).toHaveBeenCalledTimes(1);
    expect(JSON.parse(String(logSpy.mock.calls[0]![0]))).toEqual([
      { id: '10', created: '2026-01-01T00:00:00.000Z', author: 'author-10', body: 'first' },
      { id: '20', created: '2026-01-02T00:00:00.000Z', author: 'author-20', body: 'second' },
    ]);
  });

  it('--json on a ticket with no comments prints an empty array', async () => {
    mockRequest.mockResolvedValue({ comments: [], total: 0 });
    const p = freshProgram();
    const logSpy = vi.spyOn(console, 'log');
    await p.parseAsync(['node', 'jira', 'comments', 'ACME-1', '--json']);
    expect(JSON.parse(String(logSpy.mock.calls[0]![0]))).toEqual([]);
  });

  it('without --json the output is still the author and time lines, with no id', async () => {
    mockRequest.mockResolvedValue({ comments: [comment('10', '2026-01-01T00:00:00.000Z', 'first')] });
    const p = freshProgram();
    const logSpy = vi.spyOn(console, 'log');
    await p.parseAsync(['node', 'jira', 'comments', 'ACME-1']);
    expect(logSpy.mock.calls.map((c) => c[0])).toEqual(['author-10\t2026-01-01T00:00:00.000Z\nfirst']);
  });
});
