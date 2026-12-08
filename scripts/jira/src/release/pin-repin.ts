import { existsSync, readdirSync, readFileSync } from 'node:fs';
import { basename, join } from 'node:path';
import { appendOperator, type Ctx, locked, operatorFence } from './engine-core.js';
import { archivePin, cappedDecisionPins, liveOf, pinnedDirFor, shaOf } from './pin-seal.js';
import { decisionsDirFor, normText } from './verbatim.js';
import type { OperatorRow } from './types.js';

export { archivePin, pinnedDirFor, sealPin } from './pin-seal.js';

export const REPIN_CLASSES = ['header', 'framing', 'superseding'] as const;

const DECISION_FILE = /^verbatim-decision-(\d+)-/;
const HEADING = /^Decision \d+\b/;
const RENUMBERED = /\(renumbered from (\d+)\)/;

interface Renumber { from: number; to: number; path: string; file?: string; sha256?: string }

function jsonlRows(path: string): Array<Record<string, unknown>> {
  if (!existsSync(path)) return [];
  const rows: Array<Record<string, unknown>> = [];
  for (const line of readFileSync(path, 'utf8').split('\n')) {
    if (!line.trim()) continue;
    try {
      const r = JSON.parse(line) as unknown;
      if (r && typeof r === 'object') rows.push(r as Record<string, unknown>);
    } catch {
      continue;
    }
  }
  return rows;
}

/** Reads the recorded renumbers (never writes them): renumbered.jsonl and the "(renumbered from N)" lines of rulings-in-force.jsonl. */
function loadRenumbers(ctx: Ctx): { list: Renumber[]; conflicts: Array<{ from: number; line: string }> } {
  const dir = decisionsDirFor(ctx.dir);
  const names = existsSync(dir) ? readdirSync(dir) : [];
  const found = new Map<string, Renumber>();
  const add = (r: Renumber) => {
    const k = `${r.from}|${r.to}|${r.path}`;
    found.set(k, { ...found.get(k), ...r });
  };
  for (const r of jsonlRows(join(dir, 'renumbered.jsonl'))) {
    if (typeof r.from !== 'number' || typeof r.to !== 'number' || typeof r.file !== 'string' || typeof r.sha256 !== 'string') continue;
    const targets = names.filter((n) => n.startsWith(`verbatim-decision-${r.to}-`));
    add({ from: r.from, to: r.to, path: `specs/decisions/${targets.length === 1 ? targets[0] : `verbatim-decision-${r.to}-*`}`, file: r.file, sha256: r.sha256 });
  }
  for (const r of jsonlRows(join(dir, 'rulings-in-force.jsonl'))) {
    const m = typeof r.line === 'string' ? RENUMBERED.exec(r.line) : null;
    if (m && typeof r.id === 'number' && typeof r.path === 'string' && r.path) add({ from: Number(m[1]), to: r.id, path: r.path });
  }
  const all = [...found.values()];
  const wild = (r: Renumber) => r.path.endsWith('-*');
  const list = all.filter((r) => !(wild(r) && all.some((o) => o !== r && o.from === r.from && o.to === r.to && !wild(o))));
  const conflicts = [...new Set(list.map((r) => r.from))]
    .filter((from) => [(r: Renumber) => r.path, (r: Renumber) => String(r.to)].some((key) => new Set(list.filter((r) => r.from === from).map(key)).size > 1))
    .map((from) => ({ from, line: `PIN RENUMBER ${from} conflicting targets: ${[...new Set(list.filter((r) => r.from === from).map((r) => r.path))].join(', ')}` }));
  return { list, conflicts };
}

const renumbersOf = (list: Renumber[], decision: string | null, files: Array<{ file: string; sha: string }>): Renumber[] =>
  list.filter((r) => String(r.from) === decision && (r.file === undefined || files.some((f) => f.file === r.file || f.sha === r.sha256)));

/** The live path a pinned row is checked against: its own file when present, else the one a recorded renumber moved it to. */
function resolveLive(ctx: Ctx, list: Renumber[], row: Pick<OperatorRow, 'decision' | 'decision_file' | 'decision_sha256'>): { rel: string; abs: string } | null {
  const own = liveOf(ctx, row.decision_file as string);
  if (existsSync(own)) return { rel: row.decision_file as string, abs: own };
  const hit = renumbersOf(list, row.decision, [{ file: basename(row.decision_file as string), sha: row.decision_sha256 as string }])
    .find((r) => existsSync(liveOf(ctx, r.path)));
  return hit ? { rel: hit.path, abs: liveOf(ctx, hit.path) } : null;
}

const linesOf = (s: string): string[] => s.split('\n').map((l) => l.replace(/\r$/, ''));

function checkPinnedLines(prior: string, live: string, verbatim: string | undefined, cls: string): void {
  const have = new Set(linesOf(live));
  const lost = linesOf(prior).find((l, i) => l.trim() && !(i === 0 && cls === 'header' && HEADING.test(l)) && !have.has(l));
  if (lost !== undefined) {
    throw new Error(`release operator repin: --class ${cls} keeps every signed line whole, but "${lost.slice(0, 60)}" is no longer a whole line of the live file; use --class superseding`);
  }
  if (verbatim && !live.includes(verbatim) && !normText(live).includes(normText(verbatim))) {
    throw new Error(`release operator repin: the row's verbatim words are not in the live file; use --class superseding`);
  }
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
    if (shaOf(prior) !== row.decision_sha256) {
      throw new Error(`release operator repin: --prior-bytes hash to ${shaOf(prior)}, not the pin ${row.decision_sha256}`);
    }
    const renumbers = loadRenumbers(ctx);
    const clash = renumbers.conflicts.find((c) => String(c.from) === row.decision)?.line;
    if (clash) throw new Error(`release operator repin: ${clash}`);
    const live = resolveLive(ctx, renumbers.list, row);
    if (!live) throw new Error(`release operator repin: live file ${row.decision_file} is missing`);
    const liveBytes = readFileSync(live.abs);
    if (o.cls !== 'superseding') checkPinnedLines(prior.toString('utf8'), liveBytes.toString('utf8'), row.verbatim, o.cls);
    archivePin(pinnedDirFor(ctx), prior);
    return appendOperator(ctx, l.k, {
      kind: 'repin', decision: row.decision, repins: row.id, decision_file: live.rel,
      old_sha256: row.decision_sha256, live_sha256: shaOf(liveBytes), repin_class: o.cls, reason: o.reason,
      ...(o.cls === 'superseding' ? { review: 'chief' as const } : {}),
    });
  });
}

/** The chief's ack of a `superseding` repin; until it is appended, `pin-check` fails closed on PIN REVIEW. */
export function repinReview(ctx: Ctx, o: { row: string; note: string }): OperatorRow {
  if (!o.note.trim()) throw new Error('release operator repin-review: --note records what the chief reviewed');
  operatorFence(ctx);
  return locked(ctx, (l) => {
    const target = l.operator.verified.find((x) => x.id === o.row && x.kind === 'repin' && x.review === 'chief');
    if (!target) throw new Error(`release operator repin-review: ${o.row} is not a verified superseding repin row awaiting chief review`);
    if (l.operator.verified.some((x) => x.kind === 'repin-review' && x.reviews === o.row)) {
      throw new Error(`release operator repin-review: ${o.row} is already reviewed`);
    }
    return appendOperator(ctx, l.k, { kind: 'repin-review', decision: target.decision, reviews: o.row, reviewed_by: 'chief', note: o.note });
  });
}

export interface PinReport { lines: string[]; ok: boolean }

interface PinSite { id: string; decision: string | null; sha: string; file: string; abs: string; row: OperatorRow | null }

export function pinCheck(ctx: Ctx): PinReport {
  return locked(ctx, (l) => {
    const decisions = decisionsDirFor(ctx.dir);
    const dir = pinnedDirFor(ctx);
    const lines: string[] = [];
    const renumbers = loadRenumbers(ctx);
    let ok = true;
    const latestRepin = new Map<string, OperatorRow>();
    for (const r of l.operator.verified) if (r.kind === 'repin' && r.repins) latestRepin.set(r.repins, r);
    const sites: PinSite[] = [];
    for (const r of l.operator.verified) {
      if (r.kind !== 'repin' && r.decision_sha256 && r.decision_file) {
        sites.push({ id: r.id, decision: r.decision, sha: r.decision_sha256, file: basename(r.decision_file), abs: liveOf(ctx, r.decision_file), row: r });
      }
      for (const p of cappedDecisionPins(r)) {
        const file = basename(p.path);
        sites.push({ id: `${r.id}#${file}`, decision: DECISION_FILE.exec(file)?.[1] ?? null, sha: p.sha256, file, abs: p.path, row: null });
      }
    }
    const pinnedFiles = new Map<string, Array<{ file: string; sha: string }>>();
    const pinnedNumbers = new Set(sites.map((s) => s.decision));
    for (const c of renumbers.conflicts.filter((x) => pinnedNumbers.has(String(x.from)))) {
      ok = false;
      lines.push(c.line);
    }
    for (const s of sites) {
      if (s.decision) pinnedFiles.set(s.decision, [...(pinnedFiles.get(s.decision) ?? []), { file: s.file, sha: s.sha }]);
      const arch = join(dir, `${s.sha}.txt`);
      const archived = existsSync(arch);
      if (archived && shaOf(readFileSync(arch)) !== s.sha) {
        ok = false;
        lines.push(`PIN ${s.id} TAMPERED archive ${arch} no longer hashes to its name`);
        continue;
      }
      const live = s.row ? resolveLive(ctx, renumbers.list, s.row) : existsSync(s.abs) ? { rel: s.abs, abs: s.abs } : null;
      const liveSha = live ? shaOf(readFileSync(live.abs)) : null;
      const where = archived ? 'archive+live' : 'live (not archived)';
      if (liveSha === s.sha) {
        lines.push(`PIN ${s.id} ok ${where}`);
        continue;
      }
      const rp = latestRepin.get(s.id);
      if (archived && live && rp && rp.live_sha256 === liveSha && rp.decision_file === live.rel) {
        lines.push(`PIN ${s.id} ok archive+live repinned=${rp.repin_class ?? '?'}`);
        continue;
      }
      ok = false;
      const state = live ? `DRIFT live file was rewritten${rp ? ' after its repin' : ''}` : 'MISSING file was removed';
      lines.push(`PIN ${s.id} ${state}; ${archived ? `archive of ${s.sha} intact` : `no archive of ${s.sha}`}`);
    }
    const reviewed = new Set(l.operator.verified.filter((x) => x.kind === 'repin-review' && x.reviews).map((x) => x.reviews));
    for (const r of l.operator.verified) {
      if (r.kind === 'repin' && r.review === 'chief' && !reviewed.has(r.id)) {
        ok = false;
        lines.push(`PIN REVIEW ${r.id} pending chief review`);
      }
    }
    const names = existsSync(decisions) ? readdirSync(decisions) : [];
    for (const [n, pins] of [...pinnedFiles].sort((a, b) => Number(a[0]) - Number(b[0]))) {
      const pinned = new Set(pins.map((p) => p.file));
      const hits = renumbersOf(renumbers.list, n, pins);
      const files = names.filter((x) => x.startsWith(`verbatim-decision-${n}-`));
      if (new Set(hits.map((r) => r.path)).size === 1) {
        const target = basename(hits[0].path);
        const holders = names.filter((x) => x.startsWith(`verbatim-decision-${hits[0].to}-`));
        if (holders.length === 1 && holders[0] === target) {
          lines.push(`PIN NUMBER ${n} resolves=${target} (renumbered from ${n})`);
        } else {
          ok = false;
          lines.push(`PIN NUMBER ${n} resolves=none (renumbered to ${target}, which is missing or shares number ${hits[0].to} with ${holders.filter((x) => x !== target).join(', ') || 'no other file'})`);
        }
      } else if (files.length === 1 && pinned.has(files[0])) {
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
        lines.push(`PIN NUMBER ${n} resolves=${files.length} files (pinned: ${[...pinned].join(', ')}; newcomers: ${newcomers.join(', ') || 'none'}): unrecorded collision — record the renumber via rulings-in-force.sh renumber in specs/decisions/renumbered.jsonl (do not rename decision files)`);
      }
    }
    return { lines, ok };
  });
}
