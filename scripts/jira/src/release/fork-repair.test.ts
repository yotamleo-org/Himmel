// Promise: unfork takes out only a last row that two runs wrote from one state, and keeps a full copy
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { appendFileSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import type { Ctx } from './engine-core.js';
import { repairFork } from './fork-repair.js';
import { appendChain, chainLine, loadKey, mintKey, readChain, sha256 } from './ledger.js';

let root: string;
const ctx = (env: Record<string, string> = {}): Ctx => ({
  release: 'R1', dir: join(root, 'R1'), keyPath: join(root, 'keys', 'R1.key'), env, now: () => new Date('2026-12-25T22:00:00.000Z'), jira: {} as Ctx['jira'], mirrorRoot: null,
});
const log = () => join(ctx().dir, 'requests.jsonl');
const text = () => readFileSync(log(), 'utf8');
const key = () => loadKey(ctx().keyPath);
const put = (n: number) => appendChain(log(), key(), { req: `Q-R1-000${n}` });
const forkFrom = (prev: string) => appendFileSync(log(), `${chainLine(prev, key(), { req: 'Q-R1-0009' })}\n`);
const lines = () => text().trim().split('\n');
const run = (apply = true, env = {}) => repairFork(ctx(env), { log: 'requests', apply });

beforeEach(() => {
  root = mkdtempSync(join(tmpdir(), 'release-fork-'));
  mkdirSync(ctx().dir, { recursive: true });
  mintKey(ctx().keyPath);
  for (const n of [1, 2, 3]) put(n);
});
afterEach(() => rmSync(root, { recursive: true, force: true }));

describe('release unfork', () => {
  it('takes out the forked last row, keeps a full copy, records it, and the log takes rows again', () => {
    const good = text();
    forkFrom(sha256(lines()[1]));
    const forked = text();
    expect(() => put(4)).toThrow(/does not verify/);

    const shown = run(false);
    expect(shown.removed).toMatchObject({ req: 'Q-R1-0009' });
    expect(text()).toBe(forked);
    expect(readdirSync(ctx().dir)).toEqual(['requests.jsonl']);

    const done = run();
    expect(text()).toBe(good);
    expect(readFileSync(join(ctx().dir, done.copy), 'utf8')).toBe(forked);
    const record = readChain(join(ctx().dir, 'fork-repairs.jsonl'), key());
    expect(record.bad).toEqual([]);
    expect(record.verified).toMatchObject([{ log: 'requests', removed: { req: 'Q-R1-0009' }, file_before_sha256: sha256(forked), copy: done.copy }]);
    put(4);
    expect(readChain(log(), key())).toMatchObject({ bad: [], verified: { length: 4 } });
  });

  const refused = (why: RegExp) => {
    const before = text();
    expect(() => run()).toThrow(why);
    expect(text()).toBe(before);
    expect(readdirSync(ctx().dir)).toEqual(['requests.jsonl']);
  };

  it('refuses a log that verifies', () => refused(/no fork; nothing was changed/));

  it('refuses a changed row in the middle, also with a fork behind it', () => {
    const [a, b, c] = lines();
    writeFileSync(log(), `${[a, b.replace('0002', '0007'), c].join('\n')}\n`);
    refused(/a fault before its last row/);
    forkFrom(sha256(b));
    refused(/a fault before its last row/);
  });

  it('refuses a changed last row, one that links further back, and one that cannot be read', () => {
    const [a, b, c] = lines();
    writeFileSync(log(), `${[a, b, c.replace('0003', '0007')].join('\n')}\n`);
    refused(/signature is wrong/);
    writeFileSync(log(), `${[a, b, c].join('\n')}\n`);
    forkFrom(sha256(a));
    refused(/does not share its predecessor/);
    writeFileSync(log(), `${[a, b, c, '{"req":'].join('\n')}\n`);
    refused(/cannot be read/);
  });

  it('is a chief act', () => {
    forkFrom(sha256(lines()[1]));
    expect(() => run(true, { HIMMEL_CONSOLE_LEG: '1' })).toThrow(/chief-spawned worker/);
  });
});
