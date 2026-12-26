// Promise: a ticket change that reached Jira is not reported as failed because the local copy's code cannot be loaded.
import { describe, it, expect, vi, afterEach } from 'vitest';
import { Command } from 'commander';
import { registerComment } from './commands/comment.js';

vi.mock('./commands/mirror.js', () => {
  throw new Error('mirror module broken');
});

afterEach(() => {
  vi.restoreAllMocks();
  vi.unstubAllGlobals();
  vi.unstubAllEnvs();
});

describe('a write with a mirror module that cannot be loaded', () => {
  it('keeps its result and exit code and warns', async () => {
    vi.stubEnv('JIRA_BASE_URL', 'https://127.0.0.1:9');
    vi.stubEnv('JIRA_EMAIL', 'test-user@example.invalid');
    vi.stubEnv('JIRA_API_TOKEN', 'test-token-not-real');
    vi.stubEnv('JIRA_ALLOW_HOST', '127.0.0.1:9');
    vi.stubGlobal('fetch', async () => new Response('{}', { headers: { 'Content-Type': 'application/json' } }));
    vi.spyOn(console, 'log').mockImplementation(() => {});
    const warn = vi.spyOn(process.stderr, 'write').mockImplementation(() => true);
    const program = new Command();
    program.exitOverride();
    registerComment(program);
    await program.parseAsync(['node', 'jira', 'comment', 'ACME-1', 'hello']);
    expect(console.log).toHaveBeenCalledWith('Comment added to ACME-1');
    expect(process.exitCode ?? 0).toBe(0);
    expect(warn.mock.calls.join('')).toContain('ACME-1 not refreshed (');
    expect(warn.mock.calls.join('')).toContain('the write itself succeeded');
  });
});
