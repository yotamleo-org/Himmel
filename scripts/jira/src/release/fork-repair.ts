import { constants, copyFileSync, readFileSync, renameSync, writeFileSync } from 'node:fs';
import { type Ctx, f, operatorFence, ts } from './engine-core.js';
import { appendChain, checkStillHeld, loadKey, parseChain, sha256, verify, withLock } from './ledger.js';

export const FORK_LOGS = ['requests', 'rulings', 'operator', 'events'] as const;
export type ForkLog = (typeof FORK_LOGS)[number];

export interface ForkRepair {
  ts: string;
  log: ForkLog;
  removed: Record<string, unknown>;
  removed_sha256: string;
  file_before_sha256: string;
  copy: string;
}

function forkedRow(log: ForkLog, text: string, key: Buffer): { kept: string; line: string; row: Record<string, unknown> } {
  const refuse = (why: string): never => { throw new Error(`release unfork: ${log}.jsonl ${why}; nothing was changed`); };
  if (!parseChain(text, key).bad.length) refuse('verifies to its end, so there is no fork');
  const end = text.trimEnd();
  const cut = end.lastIndexOf('\n') + 1;
  const kept = text.slice(0, cut);
  const line = end.slice(cut);
  const before = parseChain<Record<string, unknown>>(kept, key);
  if (before.bad.length) refuse(`has a fault before its last row (${before.bad[0]})`);
  let row: Record<string, unknown> = {};
  try {
    row = JSON.parse(line) as Record<string, unknown>;
  } catch {
    refuse('ends in a row that cannot be read');
  }
  if (!verify(key, row)) refuse('ends in a row whose signature is wrong');
  if (!before.rows.length || row.prev !== before.rows.at(-1)?.prev) refuse('ends in a row that does not share its predecessor with the row before it');
  return { kept, line, row };
}

export function repairFork(ctx: Ctx, o: { log: ForkLog; apply: boolean }): ForkRepair {
  operatorFence(ctx);
  return withLock(ctx.dir, () => {
    const key = loadKey(ctx.keyPath);
    const path = f(ctx, `${o.log}.jsonl`);
    const text = readFileSync(path, 'utf8');
    const { kept, line, row } = forkedRow(o.log, text, key);
    const now = ts(ctx);
    const done: ForkRepair = {
      ts: now, log: o.log, removed: row, removed_sha256: sha256(line), file_before_sha256: sha256(text), copy: `${o.log}.jsonl.fork-${now.replace(/[:.]/g, '-')}`,
    };
    if (!o.apply) return done;
    copyFileSync(path, f(ctx, done.copy), constants.COPYFILE_EXCL);
    const tmp = `${path}.${process.pid}.tmp`;
    writeFileSync(tmp, kept);
    checkStillHeld(path);
    renameSync(tmp, path);
    appendChain(f(ctx, 'fork-repairs.jsonl'), key, done);
    return done;
  });
}
