import { describe, it, expect } from 'vitest';
import { rankIssue, rankOrder, parseOrderFile } from './rank.js';

interface Call { method: string; path: string; body?: unknown }

function stub(answer: unknown = '') {
  const calls: Call[] = [];
  const req = (async (method: string, path: string, body?: unknown) => {
    calls.push({ method, path, body });
    return answer;
  }) as never;
  return { req, calls };
}

describe('rankIssue', () => {
  it('ranks one issue before another', async () => {
    const { req, calls } = stub();
    expect(await rankIssue('ACME-2', { before: 'ACME-1' }, req)).toBe('ACME-2 ranked before ACME-1');
    expect(calls).toEqual([{ method: 'PUT', path: '/issue/rank', body: { issues: ['ACME-2'], rankBeforeIssue: 'ACME-1' } }]);
  });

  it('ranks one issue after another', async () => {
    const { req, calls } = stub();
    await rankIssue('ACME-2', { after: 'ACME-1' }, req);
    expect(calls[0].body).toEqual({ issues: ['ACME-2'], rankAfterIssue: 'ACME-1' });
  });

  it('needs exactly one of before/after', async () => {
    const { req } = stub();
    await expect(rankIssue('ACME-2', {}, req)).rejects.toThrow(/exactly one/);
    await expect(rankIssue('ACME-2', { before: 'A-1', after: 'A-2' }, req)).rejects.toThrow(/exactly one/);
  });

  it('fails loud on a partial 207 answer', async () => {
    const { req } = stub({ entries: [{ issueKey: 'ACME-2', status: 400, errors: ['nope'] }] });
    await expect(rankIssue('ACME-2', { after: 'ACME-1' }, req)).rejects.toThrow(/ACME-2.*nope/);
  });
});

describe('rankOrder', () => {
  it('ranks a list top-down in chunks of 50, each after the previous chunk tail', async () => {
    const keys = Array.from({ length: 102 }, (_, i) => `ACME-${i + 1}`);
    const { req, calls } = stub();
    expect(await rankOrder(keys, req)).toBe('ranked 101 issues after ACME-1');
    expect(calls.map((c) => [(c.body as { issues: string[] }).issues.length, (c.body as { rankAfterIssue: string }).rankAfterIssue])).toEqual([
      [50, 'ACME-1'],
      [50, 'ACME-51'],
      [1, 'ACME-101'],
    ]);
  });

  it('needs at least two keys', async () => {
    const { req } = stub();
    await expect(rankOrder(['ACME-1'], req)).rejects.toThrow(/at least two/);
  });
});

describe('parseOrderFile', () => {
  it('reads one key per line, skipping blanks and # comments', () => {
    expect(parseOrderFile('ACME-1\n\n# top\n ACME-2 \n')).toEqual(['ACME-1', 'ACME-2']);
  });

  it('rejects a non-key line and a duplicate', () => {
    expect(() => parseOrderFile('ACME-1\nfoo\n')).toThrow(/foo/);
    expect(() => parseOrderFile('ACME-1\nACME-1\n')).toThrow(/duplicate/);
  });
});
