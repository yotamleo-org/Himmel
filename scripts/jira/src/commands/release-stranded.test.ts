// Promise: a dependency stranded by a version move is listed by `release state` and `release drift`.
import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest';
import { Command } from 'commander';
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

vi.mock('../client.js', () => ({
  request: vi.fn(), projectKey: vi.fn(() => 'ACME'), baseUrl: vi.fn(() => 'http://127.0.0.1:9'), authHeader: vi.fn(() => 'Basic eA=='),
}));
vi.mock('../breadcrumb.js', () => ({ writeJiraBreadcrumb: vi.fn() }));

import { request } from '../client.js';
import { registerRelease } from './release.js';

let root: string;
let out: string[];

async function run(...args: string[]) {
  out = [];
  const p = new Command();
  p.exitOverride();
  registerRelease(p);
  await p.parseAsync(['node', 'jira', 'release', ...args]);
}

type T = { v?: string; by?: string[]; type?: string; status?: string };
const mirrorDir = () => join(root, '.himmel', 'state', 'jira-mirror', 'ACME');
function mirror(issues: Record<string, T>): void {
  rmSync(mirrorDir(), { recursive: true, force: true });
  mkdirSync(mirrorDir(), { recursive: true });
  writeFileSync(join(mirrorDir(), '.cursor.json'), JSON.stringify({ lastSync: '2026-10-23T00:00:00Z' }));
  for (const [key, t] of Object.entries(issues)) {
    writeFileSync(join(mirrorDir(), `${key}.md`), [
      '---', `key: "${key}"`, `type: "${t.type ?? 'Task'}"`, `status: "${t.status ?? 'To Do'}"`, 'priority: "Medium"',
      `fixVersions: ${JSON.stringify(t.v ? [t.v] : [])}`, 'links:', '  blocks: []', `  blocked_by: ${JSON.stringify(t.by ?? [])}`, '  relates: []', '---', '',
    ].join('\n'));
  }
}

async function stranded(): Promise<unknown> {
  await run('state', 'R1', '--json');
  process.exitCode = undefined;
  return (JSON.parse(out.join('\n')) as { stranded_blockers: unknown }).stranded_blockers;
}

async function text(): Promise<string> {
  await run('state', 'R1');
  process.exitCode = undefined;
  return out.join('\n');
}

beforeEach(async () => {
  root = mkdtempSync(join(tmpdir(), 'release-stranded-'));
  vi.stubEnv('HOME', root);
  vi.stubEnv('JIRA_PROJECT_KEY', 'ACME');
  vi.stubEnv('JIRA_BASE_URL', 'http://127.0.0.1:9');
  vi.stubEnv('JIRA_ALLOW_HOST', '127.0.0.1:9');
  vi.stubEnv('HIMMEL_ADMISSIONS_LEDGER', join(root, 'ledger.jsonl'));
  vi.stubEnv('HIMMEL_RELEASE_STATE_DIR', join(root, 'state'));
  vi.stubEnv('HIMMEL_RELEASE_KEY_DIR', join(root, 'keys'));
  vi.stubEnv('HIMMEL_CONSOLE', '');
  vi.stubEnv('HIMMEL_CONSOLE_LEG', '');
  vi.stubEnv('HIMMEL_RELEASE_MANAGER', '');
  vi.mocked(request).mockReset();
  vi.mocked(request).mockResolvedValue({ fields: {} } as never);
  out = [];
  vi.spyOn(console, 'log').mockImplementation((s: string) => { out.push(s); });
  vi.spyOn(console, 'error').mockImplementation(() => {});
  writeFileSync(join(root, 'verbatim.txt'), 'the operator said so\n');
  await run('operator', 'declare', 'R1', '--versions', 'v1,v2,v3', '--decision', '106', '--verbatim-file', join(root, 'verbatim.txt'));
});

afterEach(() => {
  vi.restoreAllMocks();
  vi.unstubAllEnvs();
  process.exitCode = undefined;
  rmSync(root, { recursive: true, force: true });
});

describe('release state and drift list stranded dependencies', () => {
  it('lists each stranded edge with its chunk and the ways to close it', async () => {
    mirror({ 'K-1': { v: 'v2' }, 'K-2': { v: 'v1', by: ['K-1'] }, 'K-3': { v: 'v1', by: ['K-4'] }, 'K-4': {}, 'K-5': { v: 'v1', by: ['K-2'] }, 'K-6': { v: 'v2', by: ['K-2'] } });
    expect(await stranded()).toEqual([
      { blocked: 'K-2', blocker: 'K-1', blocked_at: 'v1', blocker_at: 'v2', chunk: ['K-1', 'K-2'] },
      { blocked: 'K-3', blocker: 'K-4', blocked_at: 'v1', blocker_at: null, chunk: ['K-3', 'K-4'] },
    ]);
    const said = await text();
    expect(said).toContain('stranded: K-2 (v1) waits on K-1 (v2); chunk K-1, K-2; move K-1 to v1 or K-2 to v2, or end the dependency');
    expect(said).toContain('stranded: K-3 (v1) waits on K-4 (no version); chunk K-3, K-4; move K-4 to v1 or K-3 out of v1, or end the dependency');
  });

  it('joins connected edges into one chunk', async () => {
    mirror({ 'K-1': { v: 'v3' }, 'K-2': { v: 'v2', by: ['K-1'] }, 'K-3': { v: 'v1', by: ['K-2'] } });
    expect(await stranded()).toMatchObject([{ chunk: ['K-1', 'K-2', 'K-3'] }, { chunk: ['K-1', 'K-2', 'K-3'] }]);
  });

  it('counts a recorded remainder: the parent waits on its child', async () => {
    mirror({ 'K-1': { v: 'v1' }, 'K-2': { v: 'v1' } });
    await run('request', 'R1', '--verb', 'INTAKE', '--key', 'K-2', '--to', 'v1', '--why', 'the parent cannot close without it', '--required-by', 'K-1');
    mirror({ 'K-1': { v: 'v1' }, 'K-2': { v: 'v2' } });
    expect(await stranded()).toMatchObject([{ blocked: 'K-1', blocker: 'K-2', blocker_at: 'v2' }]);
  });

  it('lists nothing for an earlier blocker, a finished ticket, an Epic or a Sub-task', async () => {
    mirror({
      'K-1': { v: 'v1' }, 'K-2': { v: 'v2', by: ['K-1'] },
      'K-3': { v: 'v2', status: 'Done' }, 'K-4': { v: 'v1', by: ['K-3'] },
      'K-5': { v: 'v2', type: 'Epic' }, 'K-6': { v: 'v1', by: ['K-5'] },
      'K-7': { v: 'v2' }, 'K-8': { v: 'v1', by: ['K-7'], type: 'Sub-task' },
    });
    expect(await stranded()).toEqual([]);
    expect(await text()).not.toContain('stranded:');
  });

  it('says it did not check when the mirror cannot be read, never an empty list', async () => {
    mirror({ 'K-1': { v: 'v2' }, 'K-2': { v: 'v1', by: ['K-1'] } });
    rmSync(join(mirrorDir(), '.cursor.json'));
    expect(await stranded()).toBeNull();
    expect(await text()).toContain('stranded: not checked');
  });

  it('drift prints its own lines, honours --version and keeps its exit code', async () => {
    mirror({ 'K-1': {}, 'K-2': { v: 'v1', by: ['K-1'] } });
    await run('drift', 'R1');
    expect(out).toEqual(['STRANDED K-2 v1 blocked-by K-1 none chunk K-1,K-2', 'DRIFT R1: 0 rows']);
    expect(process.exitCode).toBeUndefined();
    await run('drift', 'R1', '--version', 'v2');
    expect(out).toEqual(['DRIFT R1 v2: 0 rows']);
  });
});
