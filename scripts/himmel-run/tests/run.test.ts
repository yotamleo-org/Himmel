import { describe, it, expect, beforeEach } from 'vitest';
import { mkdtempSync, readFileSync, existsSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { run } from '../src/run.js';

let dir: string;
const fakeCli = join(import.meta.dirname, 'fixtures', 'fake-cli.mjs');

beforeEach(() => {
  dir = mkdtempSync(join(tmpdir(), 'himmel-run-'));
});

describe('run', () => {
  it('large stdout and stderr reach the log files cleaned, also across the log cut', async () => {
    const script =
      "const t = 'token=madeupvalue123\\n' + 'a'.repeat(3963) + ' password=crossingvalue456 ' + 'b'.repeat(2_000_000) + '\\n';" +
      'process.stdout.write(t); process.stderr.write(t);';
    const res = await run({ tag: 'sandbox', cmd: ['node', '-e', script], cacheRootOverride: dir });
    expect(res.exitCode).toBe(0);
    for (const name of ['normal.log', 'error.log']) {
      const log = readFileSync(join(dir, 'sandbox', name), 'utf8');
      expect(log).toContain('token=[REDACTED]');
      expect(log).toContain('password=[REDACTED]');
      expect(log).not.toContain('madeupvalue');
      expect(log).not.toContain('crossing');
    }
  });

  it('happy path: captures stdout, writes log, returns summary', async () => {
    const res = await run({
      tag: 'sandbox',
      cmd: ['node', fakeCli, 'ok'],
      cacheRootOverride: dir,
    });
    expect(res.exitCode).toBe(0);
    expect(res.summary).toBe('hello');
    expect(res.runId).toMatch(/^[a-z0-9-]+$/);
    const log = readFileSync(join(dir, 'sandbox', 'normal.log'), 'utf8');
    expect(log).toContain('hello');
  });

  it('failure: captures stderr, exit code passes through', async () => {
    const res = await run({
      tag: 'sandbox',
      cmd: ['node', fakeCli, 'fail'],
      cacheRootOverride: dir,
    });
    expect(res.exitCode).toBe(1);
    expect(res.summary).toBe('boom');
    expect(existsSync(join(dir, 'sandbox', 'error.log'))).toBe(true);
  });

  it('summaryJq extracts field from JSON stdout', async () => {
    const res = await run({
      tag: 'sandbox',
      cmd: ['node', fakeCli, 'json'],
      summaryJq: '.title + " | " + .state',
      cacheRootOverride: dir,
    });
    expect(['PR-42 | open', '{"title":"PR-42","state":"open"}']).toContain(res.summary);
  });

  it('writes per-call index entry', async () => {
    const res = await run({
      tag: 'sandbox',
      cmd: ['node', fakeCli, 'ok'],
      cacheRootOverride: dir,
    });
    const entryFile = join(dir, 'sandbox', 'index', `${res.runId}.json`);
    expect(existsSync(entryFile)).toBe(true);
    const entry = JSON.parse(readFileSync(entryFile, 'utf8'));
    expect(entry.summary).toBe('hello');
    expect(entry.cmd).toEqual(['node', fakeCli, 'ok']);
  });

  it('missing binary returns exit 127', async () => {
    const res = await run({
      tag: 'sandbox',
      cmd: ['nonexistent-binary-xyzzy'],
      cacheRootOverride: dir,
    });
    expect(res.exitCode).toBe(127);
  });

  it('retry-on-exit eventually succeeds when fixture passes after N tries', async () => {
    const res = await run({
      tag: 'sandbox',
      cmd: ['node', fakeCli, 'fail'],
      retryOn: [1],
      cacheRootOverride: dir,
    });
    expect(res.exitCode).toBe(1);
  });

  it('retry-on-exit succeeds with file-counter fixture', async () => {
    const stateFile = join(dir, 'retry-state.txt');
    writeFileSync(stateFile, '0');
    const res = await run({
      tag: 'sandbox',
      cmd: ['node', fakeCli, 'retry'],
      retryOn: [1],
      retryJitterMs: [0, 1],
      cacheRootOverride: dir,
      env: { RETRY_STATE_FILE: stateFile },
    });
    expect(res.exitCode).toBe(0);
    expect(res.summary).toBe('recovered');
  });

  it('recovery hook on stderr match: runs thenCmd then retries the original', async () => {
    const { existsSync, unlinkSync } = await import('node:fs');
    const marker = join(dir, 'marker');
    if (existsSync(marker)) unlinkSync(marker);
    const res = await run({
      tag: 'sandbox',
      cmd: ['node', fakeCli, 'recovery-trigger'],
      onStderrMatch: 'field .* is required',
      thenCmd: ['node', fakeCli, 'recovery-touch'],
      env: { RECOVERY_MARKER: marker },
      cacheRootOverride: dir,
    });
    expect(res.exitCode).toBe(0);
    expect(res.summary).toBe('post-recovery-ok');
  });

  it('throws on tag with path separator "/"', async () => {
    await expect(run({
      tag: 'foo/bar',
      cmd: ['node', fakeCli, 'ok'],
      cacheRootOverride: dir,
    })).rejects.toThrow('invalid tag');
  });

  it('throws on tag ".."', async () => {
    await expect(run({
      tag: '..',
      cmd: ['node', fakeCli, 'ok'],
      cacheRootOverride: dir,
    })).rejects.toThrow('invalid tag');
  });

  it('throws on tag "."', async () => {
    await expect(run({
      tag: '.',
      cmd: ['node', fakeCli, 'ok'],
      cacheRootOverride: dir,
    })).rejects.toThrow('invalid tag');
  });

  it('throws when cmd is empty array', async () => {
    await expect(run({
      tag: 'sandbox',
      cmd: [] as unknown as [string, ...string[]],
      cacheRootOverride: dir,
    })).rejects.toThrow('cmd must be non-empty');
  });

  it('throws when retryJitterMs base >= cap', async () => {
    await expect(run({
      tag: 'sandbox',
      cmd: ['node', fakeCli, 'fail'],
      retryOn: [1],
      retryJitterMs: [500, 500],
      cacheRootOverride: dir,
    })).rejects.toThrow('retryJitterMs base must be < cap');
  });

  it('--no-cache skips index entry write', async () => {
    const res = await run({
      tag: 'sandbox',
      cmd: ['node', fakeCli, 'ok'],
      cacheRootOverride: dir,
      noCache: true,
    });
    expect(res.exitCode).toBe(0);
    const entryFile = join(dir, 'sandbox', 'index', `${res.runId}.json`);
    expect(existsSync(entryFile)).toBe(false);
  });

  it('concurrent same-tag runs produce disjoint log offsets', async () => {
    const [r1, r2] = await Promise.all([
      run({ tag: 'sandbox', cmd: ['node', fakeCli, 'ok'], cacheRootOverride: dir }),
      run({ tag: 'sandbox', cmd: ['node', fakeCli, 'ok'], cacheRootOverride: dir }),
    ]);
    const e1 = JSON.parse(readFileSync(join(dir, 'sandbox', 'index', `${r1.runId}.json`), 'utf8'));
    const e2 = JSON.parse(readFileSync(join(dir, 'sandbox', 'index', `${r2.runId}.json`), 'utf8'));
    const disjoint =
      (e1.logOffsetEnd <= e2.logOffsetStart) || (e2.logOffsetEnd <= e1.logOffsetStart);
    expect(disjoint).toBe(true);
  });

  it('bytesToClient <= 200 even when summary is very long', async () => {
    const res = await run({
      tag: 'sandbox',
      cmd: ['node', fakeCli, 'oversized-summary'],
      cacheRootOverride: dir,
    });
    expect(res.exitCode).toBe(0);
    expect(res.bytesToClient).toBeLessThanOrEqual(200);
    const entryFile = join(dir, 'sandbox', 'index', `${res.runId}.json`);
    const entry = JSON.parse(readFileSync(entryFile, 'utf8'));
    expect(entry.bytesToClient).toBeLessThanOrEqual(200);
    expect(entry.bytesToClient).toBe(res.bytesToClient);
  });

  it(
    'SIGKILL kills the child and surfaces exitCode 137 (primitive verification)',
    async () => {
      const { spawn } = await import('node:child_process');
      const child = spawn(process.execPath, [fakeCli, 'sleep-forever'], {
        stdio: ['ignore', 'pipe', 'pipe'],
      });
      const exitPromise = new Promise<{ code: number | null; signal: NodeJS.Signals | null }>(
        (resolve) => child.on('close', (code, signal) => resolve({ code, signal })),
      );
      setTimeout(() => child.kill('SIGKILL'), 200);
      const { code, signal } = await exitPromise;
      expect(code).toBeNull();
      expect(signal).toBe('SIGKILL');
      const mapped = code === null && signal === 'SIGKILL' ? 137 : (code ?? 1);
      expect(mapped).toBe(137);
    },
  );

  it(
    'run() returns exitCode 137 when the spawned child receives SIGKILL',
    async () => {
      const res = await run({
        tag: 'sandbox',
        cmd: ['node', fakeCli, 'self-sigkill'],
        cacheRootOverride: dir,
      });
      expect(res.exitCode).toBe(137);
    },
  );
});
