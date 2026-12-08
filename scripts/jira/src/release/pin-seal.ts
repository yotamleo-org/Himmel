import { createHash } from 'node:crypto';
import { chmodSync, existsSync, mkdirSync, readFileSync, statSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import type { Ctx } from './engine-core.js';
import { decisionsDirFor } from './verbatim.js';
import type { OperatorRow } from './types.js';

export const shaOf = (b: Buffer | string): string => createHash('sha256').update(b).digest('hex');

export const pinnedDirFor = (ctx: Ctx): string => join(decisionsDirFor(ctx.dir), 'pinned');

export const liveOf = (ctx: Ctx, rel: string): string => join(decisionsDirFor(ctx.dir), rel.replace(/^specs\/decisions\//, ''));

/** Writes `<sha256>.txt` at 0444 when absent; an existing archive is never rewritten, only tightened to 0444. */
export function archivePin(pinnedDir: string, bytes: Buffer): string {
  const path = join(pinnedDir, `${shaOf(bytes)}.txt`);
  if (!existsSync(path)) {
    mkdirSync(pinnedDir, { recursive: true });
    writeFileSync(path, bytes, { mode: 0o444 });
    chmodSync(path, 0o444);
  } else if ((statSync(path).mode & 0o777) !== 0o444) {
    chmodSync(path, 0o444);
  }
  return path;
}

export function sealPin(ctx: Ctx, livePath: string, expectSha: string): void {
  const bytes = readFileSync(livePath);
  if (shaOf(bytes) !== expectSha) throw new Error(`release: ${livePath} changed while it was being pinned; re-run`);
  archivePin(pinnedDirFor(ctx), bytes);
  chmodSync(livePath, 0o444);
}

export interface CappedDecisionPin { path: string; sha256: string }

/** The `role: decision` file pins a capped-carry proof holds (the engine writes them beside the words pin). */
export function cappedDecisionPins(row: Pick<OperatorRow, 'capped_carry'>): CappedDecisionPin[] {
  const pins = (row.capped_carry as { pins?: unknown } | undefined)?.pins;
  if (!Array.isArray(pins)) return [];
  return pins.filter((p): p is CappedDecisionPin => !!p && typeof p === 'object' && (p as { role?: unknown }).role === 'decision'
    && typeof (p as { path?: unknown }).path === 'string' && typeof (p as { sha256?: unknown }).sha256 === 'string');
}

/** Seals every decision file a row about to be appended pins; called only at ledger-append time. */
export function sealRowPins(ctx: Ctx, row: Pick<OperatorRow, 'decision_file' | 'decision_sha256' | 'capped_carry'>): void {
  if (row.decision_file && row.decision_sha256) sealPin(ctx, liveOf(ctx, row.decision_file), row.decision_sha256);
  for (const p of cappedDecisionPins(row)) sealPin(ctx, p.path, p.sha256);
}
