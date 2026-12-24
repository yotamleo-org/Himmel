import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { Command } from 'commander';
import { request } from './client.js';
import { registerComment } from './commands/comment.js';
import { registerLink } from './commands/link.js';

const root = join(homedir(), '.himmel', 'state', 'jira-mirror', 'ACME');
const cursorText = '{"lastSync":"2026-12-01T00:00:00.000Z","total":2,"project":"ACME"}\n';
const file = (key: string): string => readFileSync(join(root, `${key}.md`), 'utf8');

let calls: string[];
let refresh: 'ok' | 'fail' | 'hang';

const answer = (value: unknown, status = 200): Response =>
  new Response(JSON.stringify(value), { status, headers: { 'Content-Type': 'application/json' } });

const fakeJira = async (input: RequestInfo | URL, init?: RequestInit): Promise<Response> => {
  const url = new URL(String(input));
  const method = init?.method ?? 'GET';
  const path = url.pathname.replace('/rest/api/3', '');
  calls.push(`${method} ${path}`);
  if (path === '/myself') return answer({ accountId: 'me' });
  const got = /^\/issue\/(ACME-\d+)$/.exec(path)?.[1];
  if (method === 'GET' && got) {
    if (url.searchParams.get('fields') === 'issuelinks') {
      return answer({ fields: { issuelinks: [{ id: '7', type: { name: 'Blocks', inward: 'is blocked by', outward: 'blocks' }, outwardIssue: { key: 'ACME-2' } }] } });
    }
    if (url.searchParams.get('fields')?.startsWith('summary,')) {
      if (refresh === 'fail') return answer({}, 500);
      if (refresh === 'hang') {
        return new Promise((_, reject) => init?.signal?.addEventListener('abort', () => reject(new Error('aborted'))));
      }
      return answer({ key: got, fields: { summary: `fresh ${got}`, comment: { comments: [], total: 0 } } });
    }
    return answer({ key: got, fields: { fixVersions: [], labels: [] } });
  }
  if (method === 'POST' && path === '/issue') return answer({ key: 'ACME-9' });
  return answer({});
};

const run = (register: (p: Command) => void, args: string[]): Promise<Command> => {
  const p = new Command();
  p.exitOverride();
  register(p);
  return p.parseAsync(['node', 'jira', ...args]);
};

beforeEach(() => {
  calls = [];
  refresh = 'ok';
  mkdirSync(root, { recursive: true });
  writeFileSync(join(root, '.cursor.json'), cursorText);
  writeFileSync(join(root, 'ACME-1.md'), 'stale\n');
  writeFileSync(join(root, 'ACME-2.md'), 'stale\n');
  vi.stubEnv('JIRA_BASE_URL', 'https://127.0.0.1:9');
  vi.stubEnv('JIRA_ALLOW_HOST', '127.0.0.1:9');
  vi.stubGlobal('fetch', fakeJira);
  vi.spyOn(console, 'log').mockImplementation(() => {});
});

afterEach(() => {
  vi.restoreAllMocks();
  vi.unstubAllGlobals();
  vi.unstubAllEnvs();
  rmSync(root, { recursive: true, force: true });
});

const link = { type: { name: 'Blocks' }, inwardIssue: { key: 'ACME-1' }, outwardIssue: { key: 'ACME-2' } };

describe('a write refreshes the mirror file', () => {
  it.each([
    ['create', 'POST', '/issue', { fields: {} }, ['ACME-9']],
    ['edit', 'PUT', '/issue/ACME-1', { fields: { summary: 'x' } }, ['ACME-1']],
    ['fix version', 'PUT', '/issue/ACME-1', { update: { fixVersions: [{ add: { name: 'v1' } }] } }, ['ACME-1']],
    ['transition', 'POST', '/issue/ACME-1/transitions', { transition: { id: '1' } }, ['ACME-1']],
    ['comment', 'POST', '/issue/ACME-1/comment', { body: {} }, ['ACME-1']],
    ['comment edit', 'PUT', '/issue/ACME-1/comment/5', { body: {} }, ['ACME-1']],
    ['assign', 'PUT', '/issue/ACME-1/assignee', { accountId: 'a' }, ['ACME-1']],
    ['link', 'POST', '/issueLink', link, ['ACME-1', 'ACME-2']],
  ])('%s', async (_name, method, path, body, keys) => {
    await request(method, path, body);
    for (const key of keys) expect(file(key)).toContain(`# ${key}: fresh ${key}`);
    expect(readFileSync(join(root, '.cursor.json'), 'utf8')).toBe(cursorText);
  });

  it('unlink rewrites both tickets', async () => {
    await run(registerLink, ['unlink', 'ACME-1', 'ACME-2']);
    expect(file('ACME-1')).toContain('fresh ACME-1');
    expect(file('ACME-2')).toContain('fresh ACME-2');
    expect(readFileSync(join(root, '.cursor.json'), 'utf8')).toBe(cursorText);
  });

  it('a failed refresh warns and leaves the write result alone', async () => {
    refresh = 'fail';
    const warn = vi.spyOn(process.stderr, 'write').mockImplementation(() => true);
    await run(registerComment, ['comment', 'ACME-1', 'hello']);
    expect(console.log).toHaveBeenCalledWith('Comment added to ACME-1');
    expect(process.exitCode ?? 0).toBe(0);
    expect(warn.mock.calls.join('')).toContain('ACME-1 not refreshed (HTTP 500');
    expect(file('ACME-1')).toBe('stale\n');
  });

  it('a refresh that hangs is cut off after its own 10 s deadline', async () => {
    refresh = 'hang';
    const warn = vi.spyOn(process.stderr, 'write').mockImplementation(() => true);
    const real = AbortSignal.timeout.bind(AbortSignal);
    const deadline = vi.spyOn(AbortSignal, 'timeout').mockImplementation((ms) => real(ms === 10_000 ? 20 : ms));
    await expect(request('PUT', '/issue/ACME-1', { fields: {} })).resolves.toEqual({});
    expect(deadline).toHaveBeenCalledWith(10_000);
    expect(warn.mock.calls.join('')).toContain('ACME-1 not refreshed');
  });

  it('without a mirror nothing extra is read and nothing is created', async () => {
    rmSync(root, { recursive: true, force: true });
    await request('POST', '/issue/ACME-1/comment', { body: {} });
    expect(calls).toEqual(['POST /issue/ACME-1/comment']);
    expect(existsSync(root)).toBe(false);
  });
});
