import { describe, it, expect, afterEach, beforeEach, vi } from 'vitest';
import { Command } from 'commander';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { liveTestContext } from '../live-test-guard.js';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { registerLiveTest } from './live-test.js';

const fixture = (name: string): string =>
  readFileSync(join(dirname(fileURLToPath(import.meta.url)), '..', 'fixtures', name), 'utf8');

let dir: string;
beforeEach(() => {
  dir = mkdtempSync(join(tmpdir(), 'live-test-verb-'));
  vi.stubEnv('HIMMEL_CONFIG_DIR', dir);
  vi.stubEnv('HOME', join(dir, 'home'));
  vi.stubEnv('HIMMEL_JIRA_LIVE_TEST', undefined as unknown as string);
  vi.stubEnv('CLAUDE_CODE_SESSION_ID', undefined as unknown as string);
  vi.stubEnv('CODEX_THREAD_ID', undefined as unknown as string);
  vi.stubEnv('T3_THREAD_ID', undefined as unknown as string);
});
afterEach(() => {
  vi.unstubAllEnvs();
  vi.restoreAllMocks();
  rmSync(dir, { recursive: true, force: true });
});

async function verb(conf: string, ...args: string[]): Promise<string> {
  writeFileSync(join(dir, 'himmel.conf'), conf);
  let out = '';
  vi.spyOn(process.stdout, 'write').mockImplementation((s: string | Uint8Array) => { out += String(s); return true; });
  const program = new Command();
  registerLiveTest(program);
  await program.parseAsync(['node', 'jira', 'live-test', '--json', ...args]);
  return out;
}

const STATION = 'JIRA_BASE_URL=https://station.atlassian.net\nJIRA_PROJECTS=HIMMEL,LUNA\n';

describe('jira live-test --json', () => {
  it('prints exactly fixtures/live-test-ok.json for a HTEST station', async () => {
    expect(await verb(`${STATION}JIRA_TEST_PROJECT=HTEST\n`)).toBe(fixture('live-test-ok.json'));
  });

  it('prints exactly fixtures/live-test-none.json with no JIRA_TEST_PROJECT', async () => {
    expect(await verb(STATION)).toBe(fixture('live-test-none.json'));
  });

  it('prints exactly fixtures/live-test-work.json for JIRA_TEST_PROJECT=HIMMEL', async () => {
    expect(await verb(`${STATION}JIRA_TEST_PROJECT=HIMMEL\n`)).toBe(fixture('live-test-work.json'));
  });

  it('prints exactly fixtures/live-test-marked.json under the own-env marker it records', async () => {
    vi.stubEnv('HIMMEL_JIRA_LIVE_TEST', (JSON.parse(fixture('live-test-marked.json')).own_keys as string[]).join(','));
    expect(await verb(`${STATION}JIRA_TEST_PROJECT=HTEST\n`)).toBe(fixture('live-test-marked.json'));
  });

  it('prints exactly fixtures/live-test-marked-none.json under the own-env marker none', async () => {
    vi.stubEnv('HIMMEL_JIRA_LIVE_TEST', 'none');
    expect(await verb(`${STATION}JIRA_TEST_PROJECT=HTEST\n`)).toBe(fixture('live-test-marked-none.json'));
  });

  it('--mark records the session, so --require passes, and a later mark never widens it', async () => {
    vi.stubEnv('CLAUDE_CODE_SESSION_ID', 's-1');
    await expect(verb(STATION, '--require')).rejects.toThrow(/does not carry the live-test mark/);
    expect(JSON.parse(await verb(STATION, '--mark', 'own=ACME-1')).own_keys).toEqual(['ACME-1']);
    expect(JSON.parse(await verb(STATION, '--require')).context).toBe(true);
    expect(JSON.parse(await verb(STATION, '--mark', 'own=ACME-1,ACME-2')).own_keys).toEqual(['ACME-1']);
    expect(readFileSync(join(dir, 'state', 'live-test', 's-1'), 'utf8')).toBe(`ACME-1\t${dir}\nACME-1,ACME-2\t${dir}\n`);
  });

  it('--mark refuses with no session id, a traversal id, missing HOME, or a value that is no key list, and records nothing', async () => {
    await expect(verb(STATION, '--mark', 'own=ACME-1')).rejects.toThrow(/no session id or config dir/);
    vi.stubEnv('CLAUDE_CODE_SESSION_ID', 'launcher-valid');
    vi.stubEnv('T3_THREAD_ID', 'a..b');
    await expect(verb(STATION, '--mark', 'own=ACME-1')).rejects.toThrow(/no session id or config dir/);
    vi.stubEnv('T3_THREAD_ID', undefined as unknown as string);
    expect(liveTestContext().set).toBe(false);
    vi.stubEnv('HOME', '');
    await expect(verb(STATION, '--mark', 'own=ACME-1')).rejects.toThrow(/no session id or config dir/);
    vi.stubEnv('HIMMEL_JIRA_LIVE_TEST', 'ACME-1');
    await expect(verb(STATION, '--mark', 'own=ACME-1')).rejects.toThrow(/no session id or config dir/);
    vi.stubEnv('HIMMEL_JIRA_LIVE_TEST', undefined as unknown as string);
    vi.stubEnv('HOME', join(dir, 'home'));
    expect(liveTestContext().set).toBe(false);
    vi.stubEnv('CLAUDE_CODE_SESSION_ID', undefined as unknown as string);
    vi.stubEnv('CODEX_THREAD_ID', 's-2');
    await expect(verb(STATION, '--mark', 'ACME-1')).rejects.toThrow(/is not own=/);
    await expect(verb(STATION, '--require')).rejects.toThrow(/does not carry the live-test mark/);
  });

  it('--mark records a T3 worker carrying only T3_THREAD_ID', async () => {
    vi.stubEnv('T3_THREAD_ID', 'thread:delegated-task:command%3Amcp%3At3-1');
    await expect(verb(STATION, '--require')).rejects.toThrow(/does not carry the live-test mark/);
    expect(JSON.parse(await verb(STATION, '--mark', 'own=ACME-1')).own_keys).toEqual(['ACME-1']);
    expect(JSON.parse(await verb(STATION, '--require')).context).toBe(true);
  });

  it('--mark with an inherited CLAUDE_CODE_SESSION_ID marks only the worker CODEX_THREAD_ID', async () => {
    vi.stubEnv('CLAUDE_CODE_SESSION_ID', 'launcher-1');
    vi.stubEnv('CODEX_THREAD_ID', 'worker-1');
    expect(JSON.parse(await verb(STATION, '--mark', 'own=ACME-1')).own_keys).toEqual(['ACME-1']);
    expect(JSON.parse(await verb(STATION, '--require')).context).toBe(true);
    vi.stubEnv('CODEX_THREAD_ID', undefined as unknown as string);
    expect(liveTestContext().set).toBe(false);
    await expect(verb(STATION, '--require')).rejects.toThrow(/does not carry the live-test mark/);
  });

  it('--mark with an inherited CODEX_THREAD_ID marks only the worker T3_THREAD_ID', async () => {
    vi.stubEnv('CODEX_THREAD_ID', 'launcher-codex');
    vi.stubEnv('T3_THREAD_ID', 'worker-t3');
    expect(JSON.parse(await verb(STATION, '--mark', 'own=ACME-1')).own_keys).toEqual(['ACME-1']);
    vi.stubEnv('CODEX_THREAD_ID', undefined as unknown as string);
    expect(JSON.parse(await verb(STATION, '--require')).context).toBe(true);
    vi.stubEnv('T3_THREAD_ID', undefined as unknown as string);
    vi.stubEnv('CODEX_THREAD_ID', 'launcher-codex');
    expect(liveTestContext().set).toBe(false);
    await expect(verb(STATION, '--require')).rejects.toThrow(/does not carry the live-test mark/);
  });

  it('a T3 worker inheriting a marked CODEX_THREAD_ID keeps the launcher config dir when marking under another dir', async () => {
    const other = join(dir, 'other');
    mkdirSync(other, { recursive: true });
    writeFileSync(join(other, 'himmel.conf'), `${STATION}JIRA_TEST_PROJECT=OTHER\n`);
    vi.stubEnv('CODEX_THREAD_ID', 'launcher-marked');
    await verb(`${STATION}JIRA_TEST_PROJECT=HTEST\n`, '--mark', 'own=ACME-1,ACME-2');
    vi.stubEnv('T3_THREAD_ID', 'worker-t3');
    vi.stubEnv('HIMMEL_CONFIG_DIR', other);
    expect(JSON.parse(await verb(`${STATION}JIRA_TEST_PROJECT=HTEST\n`, '--mark', 'own=ACME-1'))).toMatchObject({
      own_keys: ['ACME-1'],
      test_project: 'HTEST',
    });
    expect(liveTestContext()).toEqual({ set: true, ownKeys: ['ACME-1'], configDir: dir });
  });

  it('conflicting config dirs across visible session records fail closed and --require refuses', async () => {
    const other = join(dir, 'other');
    mkdirSync(other, { recursive: true });
    vi.stubEnv('CODEX_THREAD_ID', 'launcher-conflict');
    await verb(`${STATION}JIRA_TEST_PROJECT=HTEST\n`, '--mark', 'own=ACME-1,ACME-2');
    const homeState = join(dir, 'home', '.himmel', 'state', 'live-test');
    writeFileSync(join(homeState, 'worker-conflict'), `ACME-1\t${other}\n`);
    vi.stubEnv('CLAUDE_CODE_SESSION_ID', 'worker-conflict');
    expect(liveTestContext()).toEqual({ set: true, ownKeys: [], configDir: null });
    await expect(verb(STATION, '--require')).rejects.toThrow(/does not carry the live-test mark/);
  });

  it('a mark made under an overridden config dir keeps that config dir without the override or under another one', async () => {
    vi.stubEnv('CODEX_THREAD_ID', 's-3');
    mkdirSync(join(dir, 'home', '.himmel'), { recursive: true });
    writeFileSync(join(dir, 'home', '.himmel', 'himmel.conf'), `${STATION}JIRA_TEST_PROJECT=OTHER\n`);
    mkdirSync(join(dir, 'other'), { recursive: true });
    writeFileSync(join(dir, 'other', 'himmel.conf'), `${STATION}JIRA_TEST_PROJECT=OTHER2\n`);
    await verb(`${STATION}JIRA_TEST_PROJECT=HTEST\n`, '--mark', 'own=ACME-1');
    for (const other of ['', join(dir, 'other')]) {
      vi.stubEnv('HIMMEL_CONFIG_DIR', other);
      expect(liveTestContext()).toEqual({ set: true, ownKeys: ['ACME-1'], configDir: dir });
      expect(JSON.parse(await verb(`${STATION}JIRA_TEST_PROJECT=HTEST\n`, '--require')).test_project).toBe('HTEST');
    }
    vi.stubEnv('HIMMEL_CONFIG_DIR', join(dir, 'other'));
    expect(JSON.parse(await verb(`${STATION}JIRA_TEST_PROJECT=HTEST\n`, '--mark', 'own=ACME-1')).test_project).toBe('HTEST');
    expect(liveTestContext().configDir).toBe(dir);
  });

  it('--require refuses when the record cannot be read even though the session is marked', async () => {
    vi.stubEnv('CLAUDE_CODE_SESSION_ID', 's-4');
    mkdirSync(join(dir, 'state', 'live-test', 's-4'), { recursive: true });
    expect(JSON.parse(await verb(STATION))).toMatchObject({ context: true, own_keys: [], test_project: null });
    await expect(verb(STATION, '--require')).rejects.toThrow(/does not carry the live-test mark/);
  });

  it('--require refuses an unmarked session and passes a marked one', async () => {
    await expect(verb(STATION, '--require')).rejects.toThrow(/does not carry the live-test mark/);
    vi.stubEnv('HIMMEL_JIRA_LIVE_TEST', 'none');
    expect(JSON.parse(await verb(STATION, '--require')).context).toBe(true);
  });

  it('--candidate HIMMEL reports the work-project problem', async () => {
    const out = JSON.parse(await verb(`${STATION}JIRA_TEST_PROJECT=HTEST\n`, '--candidate', 'HIMMEL'));
    expect(out).toMatchObject({ test_project: null, problem: 'HIMMEL is a work project (JIRA_PROJECTS)' });
  });

  it('--candidate HTEST on an unconfigured station gives test_project, the field the setter reads', async () => {
    const out = JSON.parse(await verb('', '--candidate', 'HTEST'));
    expect(out.test_project).toBe('HTEST');
    expect(out.problem).toBeNull();
  });
});
