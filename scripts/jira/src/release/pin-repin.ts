import { createHash } from 'node:crypto';
import { chmodSync, existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { appendOperator, type Ctx, locked, operatorFence } from './engine-core.js';
import { decisionsDirFor } from './verbatim.js';
import type { OperatorRow } from './types.js';

export const REPIN_CLASSES = ['header', 'framing', 'superseding'] as const;

const shaOf = (b: Buffer | string): string => createHash('sha256').update(b).digest('hex');

export const pinnedDirFor = (ctx: Ctx): string => join(decisionsDirFor(ctx.dir), 'pinned');

const liveOf = (ctx: Ctx, rel: string): string => join(decisionsDirFor(ctx.dir), rel.replace(/^specs\/decisions\//, ''));

/** Archive the exact bytes a row pins, read-only, under their own sha256; never replaces an existing file. */
export function archivePin(pinnedDir: string, bytes: Buffer): string {
  const path = join(pinnedDir, `${shaOf(bytes)}.txt`);
  if (!existsSync(path)) {
    mkdirSync(pinnedDir, { recursive: true });
    writeFileSync(path, bytes, { mode: 0o444 });
    chmodSync(path, 0o444);
  }
  return path;
}

/** At pin time: archive the pinned bytes and make the live decision file read-only. */
export function sealPin(ctx: Ctx, livePath: string, expectSha: string): void {
  const bytes = readFileSync(livePath);
  if (shaOf(bytes) !== expectSha) throw new Error(`release: ${livePath} changed while it was being pinned; re-run`);
  archivePin(pinnedDirFor(ctx), bytes);
  chmodSync(livePath, 0o444);
}

export function repin(ctx: Ctx, o: { row: string; cls: string; reason: string; priorBytes?: string }): OperatorRow {
  if (!o.priorBytes) throw new Error('release operator repin: --prior-bytes is mandatory (the bytes the row was signed on)');
  if (!(REPIN_CLASSES as readonly string[]).includes(o.cls)) {
    throw new Error(`release operator repin: --class ${o.cls} is not allowed (${REPIN_CLASSES.join(' | ')})`);
  }
  if (!o.reason.trim()) throw new Error('release operator repin: --reason names why the file drifted');
  operatorFence(ctx);
  return locked(ctx, (l) => {
    const row = l.operator.verified.find((x) => x.id === o.row);
    if (!row?.decision_sha256 || !row.decision_file) throw new Error(`release operator repin: ${o.row} is not a verified row that pins a decision file`);
    const prior = readFileSync(o.priorBytes as string);
    const dir = pinnedDirFor(ctx);
    const archPath = join(dir, `${row.decision_sha256}.txt`);
    const archived = existsSync(archPath) && shaOf(readFileSync(archPath)) === row.decision_sha256;
    if (shaOf(prior) !== row.decision_sha256 && !archived) {
      throw new Error(`release operator repin: --prior-bytes hash to ${shaOf(prior)}, not the pin ${row.decision_sha256}, and that pin is not archived`);
    }
    if (shaOf(prior) === row.decision_sha256) archivePin(dir, prior);
    const live = liveOf(ctx, row.decision_file);
    if (!existsSync(live)) throw new Error(`release operator repin: live file ${row.decision_file} is missing`);
    return appendOperator(ctx, l.k, {
      kind: 'repin', decision: row.decision, repins: row.id, decision_file: row.decision_file,
      old_sha256: row.decision_sha256, live_sha256: shaOf(readFileSync(live)), repin_class: o.cls, reason: o.reason,
      ...(o.cls === 'superseding' ? { review: 'chief' as const } : {}),
    });
  });
}

export interface PinReport { lines: string[]; ok: boolean }

/** Each row's effective pin is pinned/<sha256>.txt, else the live file while it still hashes to the pin. */
export function pinCheck(ctx: Ctx): PinReport {
  return locked(ctx, (l) => {
    const decisions = decisionsDirFor(ctx.dir);
    const dir = pinnedDirFor(ctx);
    const lines: string[] = [];
    let ok = true;
    const repinned = new Map<string, string>();
    for (const r of l.operator.verified) if (r.kind === 'repin' && r.repins) repinned.set(r.repins, r.repin_class ?? '?');
    const pinnedFiles = new Map<string, Set<string>>();
    for (const r of l.operator.verified) {
      if (!r.decision_sha256 || !r.decision_file || r.kind === 'repin') continue;
      const arch = join(dir, `${r.decision_sha256}.txt`);
      const live = liveOf(ctx, r.decision_file);
      if (r.decision) pinnedFiles.set(r.decision, (pinnedFiles.get(r.decision) ?? new Set<string>()).add(r.decision_file.split('/').pop() as string));
      const tag = repinned.has(r.id) ? ` repinned=${repinned.get(r.id)}` : '';
      if (existsSync(arch)) {
        if (shaOf(readFileSync(arch)) === r.decision_sha256) {
          lines.push(`PIN ${r.id} ok archive${tag}`);
        } else {
          ok = false;
          lines.push(`PIN ${r.id} TAMPERED archive ${arch} no longer hashes to its name`);
        }
      } else if (existsSync(live) && shaOf(readFileSync(live)) === r.decision_sha256) {
        lines.push(`PIN ${r.id} ok live (not archived)${tag}`);
      } else {
        ok = false;
        lines.push(`PIN ${r.id} ${existsSync(live) ? 'DRIFT live file was rewritten' : 'MISSING file was removed'}; no archive of ${r.decision_sha256}${tag}`);
      }
    }
    const names = existsSync(decisions) ? readdirSync(decisions) : [];
    for (const [n, pinned] of [...pinnedFiles].sort((a, b) => Number(a[0]) - Number(b[0]))) {
      const files = names.filter((x) => x.startsWith(`verbatim-decision-${n}-`));
      if (files.length === 1 && pinned.has(files[0])) {
        lines.push(`PIN NUMBER ${n} resolves=${files[0]}`);
      } else if (files.length === 1) {
        ok = false;
        lines.push(`PIN NUMBER ${n} resolves=${files[0]} but the pinned file was ${[...pinned].join(', ')}: the number was reassigned`);
      } else if (!files.length) {
        ok = false;
        lines.push(`PIN NUMBER ${n} resolves=none`);
      } else {
        ok = false;
        const newcomers = files.filter((x) => !pinned.has(x));
        lines.push(`PIN NUMBER ${n} resolves=${files.length} files (pinned keeps the number: ${[...pinned].join(', ')}; newcomer takes rulings-in-force.sh next-id: ${newcomers.join(', ') || 'none'})`);
      }
    }
    return { lines, ok };
  });
}
