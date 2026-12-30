// Promise: two release writes at once never break the log's chain, and a lock ends only with the process that holds it
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { spawn } from 'node:child_process';
import * as fs from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { latestRequests } from './engine-core.js';
import { appendChain, loadKey, mintKey, parseChain, readChain, withLock, writeSigned } from './ledger.js';
import { hasEnded, markOf } from './process-mark.js';
import type { RequestRow } from './types.js';

vi.mock('node:fs', async (orig) => {
  const m = await orig<typeof import('node:fs')>();
  return { ...m, readFileSync: vi.fn(m.readFileSync) };
});

const writer = join(dirname(fileURLToPath(import.meta.url)), 'fixtures', 'lock-writer.ts');
let dir: string;
let keyPath: string;
const log = () => join(dir, 'requests.jsonl');
const lock = () => join(dir, '.lock');
const key = () => loadKey(keyPath);

beforeEach(() => {
  dir = fs.mkdtempSync(join(tmpdir(), 'release-ledger-'));
  keyPath = join(dir, 'k.key');
  mintKey(keyPath);
});
afterEach(() => fs.rmSync(dir, { recursive: true, force: true }));

const child = (name: string, holdMs: string, staleMs = 100) => new Promise<{ code: number | null; err: string }>((resolve, reject) => {
  const p = spawn('bun', [writer, dir, keyPath, name, holdMs, String(staleMs)], { stdio: ['ignore', 'ignore', 'pipe'] });
  let err = '';
  p.stderr.on('data', (d) => { err += String(d); });
  p.on('error', reject);
  p.on('close', (code) => resolve({ code, err }));
});
const inside = (name: string) => vi.waitFor(() => { if (!fs.existsSync(join(dir, `${name}.in`))) throw new Error(`${name} never got the lock`); }, 4_000);

describe('the lock of a release log', () => {
  it('a second writer waits for a slow one: both rows stand, with different numbers, and the chain verifies', async () => {
    const slow = child('slow', '800');
    await inside('slow');
    expect(await child('second', '0')).toEqual({ code: 0, err: '' });
    expect(await slow).toEqual({ code: 0, err: '' });
    const chain = readChain<{ req: string; from: string }>(log(), key());
    expect(chain.bad).toEqual([]);
    expect(chain.verified.map((r) => [r.req, r.from])).toEqual([['Q-1', 'slow'], ['Q-2', 'second']]);
  });

  it('the lock of a process that died is taken over', async () => {
    expect((await child('dead', 'die', 60_000)).code).not.toBe(0);
    expect(fs.existsSync(lock())).toBe(true);
    expect(await child('next', '0', 60_000)).toEqual({ code: 0, err: '' });
    expect(readChain<{ from: string }>(log(), key()).verified.map((r) => r.from)).toEqual(['next']);
  });

  it('a lock whose number now belongs to a later process is taken over, one from another place is not', () => {
    const mine = markOf(process.pid);
    expect(hasEnded(mine)).toBe(false);
    expect(hasEnded({ ...mine, start: 'another start' })).toBe(true);
    expect(hasEnded({ ...mine, start: null })).toBe(false);
    expect(hasEnded({ ...mine, start: 'another start', place: 'elsewhere' })).toBe(false);
    fs.writeFileSync(lock(), JSON.stringify({ ...mine, place: 'elsewhere' }));
    const old = new Date(Date.now() - 120_000);
    fs.utimesSync(lock(), old, old);
    expect(() => withLock(dir, () => 1, 100, 1)).toThrow(/is held; retry \(process \d+ on elsewhere holds it\)/);
  });

  it('a run that lost its lock writes nothing and says so', () => {
    appendChain(log(), key(), { req: 'Q-1' });
    const before = fs.readFileSync(log(), 'utf8');
    const lose = (write: () => unknown) => withLock(dir, () => {
      fs.unlinkSync(lock());
      fs.writeFileSync(lock(), 'another run');
      try {
        write();
      } finally {
        fs.unlinkSync(lock());
      }
    });
    expect(() => lose(() => appendChain(log(), key(), { req: 'Q-2' }))).toThrow(/no longer holds .*nothing was written/);
    expect(() => lose(() => writeSigned(join(dir, 'lease.json'), key(), { a: 1 }))).toThrow(/no longer holds .*nothing was written/);
    expect(fs.readFileSync(log(), 'utf8')).toBe(before);
    expect(fs.existsSync(join(dir, 'lease.json'))).toBe(false);
  });
});

describe('reading a log under the lock', () => {
  const reads = () => vi.mocked(fs.readFileSync).mock.calls.filter(([p]) => p === log()).length;

  it('73 rows read the log once, and the file reads back as it was kept', () => {
    appendChain(log(), key(), { n: -1 });
    vi.mocked(fs.readFileSync).mockClear();
    const k = key();
    const kept = withLock(dir, () => {
      for (let n = 0; n < 73; n++) {
        const seen = readChain<{ n: number }>(log(), k);
        expect(seen.verified).toHaveLength(n + 1);
        appendChain(log(), k, { n });
        expect(seen.verified).toHaveLength(n + 1);
      }
      return readChain(log(), k);
    });
    expect(reads()).toBe(1);
    expect(kept).toEqual(parseChain(fs.readFileSync(log(), 'utf8'), k));
    expect(kept.bad).toEqual([]);
  });

  it('a row that another program wrote meanwhile is read', () => {
    const k = key();
    appendChain(log(), k, { n: 0 });
    withLock(dir, () => {
      const first = readChain(log(), k);
      const text = fs.readFileSync(log(), 'utf8');
      fs.writeFileSync(join(dir, 'other.jsonl'), text);
      appendChain(join(dir, 'other.jsonl'), k, { n: 1 });
      fs.copyFileSync(join(dir, 'other.jsonl'), log());
      expect(first.verified).toHaveLength(1);
      expect(readChain(log(), k).verified).toHaveLength(2);
    });
  });
});

describe('two asks under one number', () => {
  const ask = (req: string, k: string, state = 'open'): Omit<RequestRow, 'prev' | 'mac'> => ({
    req, ts: '2026-12-01T00:00:00.000Z', from: 'console', verb: 'INTAKE', key: k, from_v: null, to_v: 'v1', why: 'w', evidence: {}, state,
  });
  const put = (r: object) => appendChain(log(), key(), r);
  const latest = () => [...latestRequests(readChain<RequestRow>(log(), key()))].map(([n, r]) => [n, r.req, r.key, r.state]);

  it('the later ask never hides the older one, and each keeps its own state', () => {
    put(ask('Q-R1-0001', 'K-1'));
    put(ask('Q-R1-0001', 'K-2'));
    expect(latest()).toEqual([['Q-R1-0001', 'Q-R1-0001', 'K-1', 'open'], ['Q-R1-0001-2', 'Q-R1-0001-2', 'K-2', 'open']]);
    put(ask('Q-R1-0001-2', 'K-2', 'refused:1'));
    put(ask('Q-R1-0001', 'K-1', 'claimed:2'));
    expect(latest()).toEqual([['Q-R1-0001', 'Q-R1-0001', 'K-1', 'claimed:2'], ['Q-R1-0001-2', 'Q-R1-0001-2', 'K-2', 'refused:1']]);
  });
});
