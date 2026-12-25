// Promise: the command tells the chief's shell when a filing was refused.
import { afterEach, expect, it, vi } from 'vitest';
import { Command } from 'commander';

const seen = vi.hoisted(() => ({ out: null as { lines: string[]; refused: number } | null, opts: null as unknown }));
vi.mock('../release/bridge-words.js', async (orig) => ({
  ...await orig<typeof import('../release/bridge-words.js')>(),
  bridgeWords: async (_ctx: unknown, o: unknown) => {
    seen.opts = o;
    if (!seen.out) throw new Error('no live proof');
    return seen.out;
  },
}));

import { registerRelease } from './release.js';

const run = async (...args: string[]): Promise<number> => {
  process.exitCode = undefined;
  const p = new Command();
  registerRelease(p);
  await p.parseAsync(['node', 'jira', 'release', 'operator', 'bridge-words', 'v1', ...args]);
  const code = Number(process.exitCode ?? 0);
  process.exitCode = undefined;
  return code;
};

afterEach(() => { process.exitCode = undefined; vi.restoreAllMocks(); });

it('exits 0 on success and 3 on a refused filing, a refused run or a bad --max', async () => {
  const said = vi.spyOn(console, 'log').mockImplementation(() => undefined);
  vi.spyOn(console, 'error').mockImplementation(() => undefined);
  seen.out = { lines: ['one'], refused: 0 };
  expect(await run('--max', '2', '--dry-run')).toBe(0);
  expect(said).toHaveBeenCalledWith('one');
  expect(seen.opts).toEqual({ max: 2, dryRun: true });
  seen.out = { lines: ['two'], refused: 1 };
  expect(await run()).toBe(3);
  expect(await run('--max', '0')).toBe(3);
  seen.out = null;
  expect(await run()).toBe(3);
});
