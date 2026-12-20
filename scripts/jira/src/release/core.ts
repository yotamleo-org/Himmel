// The one owner of "is this path core?". scripts/ci/core-paths.txt lists the ship-loop
// files; coreMatch reads a change against it and returns one verdict line per key.
// Nothing else reads core-paths.txt.
import { readFileSync } from 'node:fs';
import { posix } from 'node:path';
import type { IssueSnap, OperatorRow } from './types.js';
import { effectiveSigner, type SignerState } from './signer.js';

export type ChangeClass = 'rename' | 'bulk';

export const MAX_CORE_SHARE = 0.02;

export function parseCorePatterns(text: string): string[] {
  return text.split('\n').map((l) => l.trim()).filter((l) => l !== '' && !l.startsWith('#'));
}

export function loadCorePatterns(file: string): string[] {
  const patterns = parseCorePatterns(readFileSync(file, 'utf8'));
  if (!patterns.length) throw new Error(`core-paths list ${file} has no patterns; an empty list would read every path as NOT-CORE`);
  return patterns;
}

export function alternativesOf(line: string): string[] {
  const opens: number[] = [];
  const closes: number[] = [];
  for (let i = 0; i < line.length; i++) {
    const c = line[i];
    if (c === '\\') { i++; continue; }
    if (c === '(') opens.push(i);
    else if (c === ')') closes.push(i);
  }
  if (opens.length === 0 && closes.length === 0) return [line];
  if (opens.length !== 1 || closes.length !== 1 || closes[0] < opens[0]) {
    throw new Error(`core-paths line is not the prefix(a|b)suffix shape: ${line}`);
  }
  const inner = line.slice(opens[0] + 1, closes[0]);
  if (/[()]/.test(inner.replace(/\\./g, ''))) throw new Error(`core-paths line is not the prefix(a|b)suffix shape: ${line}`);
  return inner.split('|').map((a) => line.slice(0, opens[0]) + a + line.slice(closes[0] + 1));
}

const TEST_PATH = /(^|\/)(test-[^/]*|[^/]*\.(test|spec)\.[a-z]+|tests?\/.*|fixtures?\/.*)$/;

const matchesAny =(res: RegExp[], p: string): boolean => res.some((re) => re.test(p));

export function deadAlternatives(patterns: string[], tracked: string[]): string[] {
  const live = tracked.filter((f) => !TEST_PATH.test(f));
  return patterns.flatMap((line) => alternativesOf(line)
    .filter((alt) => !live.some((f) => new RegExp(alt).test(f)))
    .map((alt) => `${line} :: ${alt}`));
}

export function expandPaths(paths: string[], tracked: string[]): string[] {
  return paths.flatMap((raw) => {
    if (posix.isAbsolute(raw)) throw new Error(`release core-check: --paths takes repository-relative paths; ${raw} is absolute`);
    if (/[*?[\]{}]/.test(raw)) throw new Error(`release core-check: --paths takes file or directory paths; ${raw} is a glob`);
    const p = posix.normalize(raw);
    if (p === '..' || p.startsWith('../')) throw new Error(`release core-check: ${raw} is outside the repository`);
    const dir = p.replace(/\/+$/, '');
    const under = dir === '.' ? tracked : tracked.filter((f) => f.startsWith(`${dir}/`));
    return under.length ? under : [p];
  });
}

export function sizeGuard(
  patterns: string[], tracked: string[], reason?: string,
): { matched: number; total: number; line: string | null } {
  const res = patterns.map((p) => new RegExp(p));
  const matched = tracked.filter((f) => !TEST_PATH.test(f) && matchesAny(res, f)).length;
  const total = tracked.length;
  if (matched <= total * MAX_CORE_SHARE) return { matched, total, line: null };
  if (!reason) {
    throw new Error(
      `CORE-PATHS-TOO-WIDE ${matched}/${total}: core-paths.txt matches more than ${MAX_CORE_SHARE * 100} % of tracked files; `
      + 'pass --widen-reason <why> if core really has to grow',
    );
  }
  return { matched, total, line: `CORE-PATHS-WIDE ${matched}/${total} reason: ${reason}` };
}

export interface CoreCtx {
  patterns: string[];
  changeClass?: ChangeClass;
  docsOnly?: boolean;
  issues?: Map<string, IssueSnap> | null;
  records?: OperatorRow[];
  signer?: SignerState;
  specFor?: (k: string) => { ok: true } | { missing: string };
}

/** Labels that put a ticket under the spec gate: core by path or design, spec-required by size. */
export const SPEC_LABELS = ['core', 'spec-required'];

const SIZES = ['XS', 'S', 'M', 'L', 'XL'];

/** What a --size range asks of the spec gate: its top end L or above needs a spec, M suggests one. */
export function specGateForSize(size: string | undefined): { kind: 'spec-required' | 'suggest' | 'none' } {
  if (size === undefined) return { kind: 'none' };
  const ends = size.split('..');
  const [lo, hi] = ends.length === 1 ? [ends[0]!, ends[0]!] : ends;
  const a = SIZES.indexOf(lo ?? '');
  const b = SIZES.indexOf(hi ?? '');
  if (ends.length > 2 || a < 0 || b < 0 || a > b) {
    throw new Error(`--size is XS, S, M, L or XL, or a range low..high with low not above high (got "${size}")`);
  }
  if (b >= SIZES.indexOf('L')) return { kind: 'spec-required' };
  return { kind: b === SIZES.indexOf('M') ? 'suggest' : 'none' };
}

export const SPEC_GATED_KINDS = ['operator', 'bug', 'grandfathered'];

const EMERGENCY_LABELS = ['red-main', 'regression'];

const isDocsPath = (p: string) => p.startsWith('docs/') || p.endsWith('.md');

function emergencyOf(snap: IssueSnap): string | null {
  if (snap.type === 'Bug' && (snap.priority === 'Highest' || snap.priority === 'Blocker')) return `emergency Bug at ${snap.priority}`;
  const label = EMERGENCY_LABELS.find((l) => snap.labels?.includes(l));
  return label ? `emergency label ${label}` : null;
}

function emergencyOrBug(snap: IssueSnap): string | null {
  return emergencyOf(snap) ?? (snap.type === 'Bug' ? 'bug issue type Bug' : null);
}

export function pathIndependentBypass(key: string, snap: IssueSnap, records: OperatorRow[]): string | null {
  const answer = emergencyOrBug(snap);
  if (answer) return answer;
  const snapshot = records.filter((r) => r.kind === 'core-snapshot' && r.keys?.includes(key)).at(-1);
  return snapshot ? `grandfathered ${snapshot.id} core-snapshot` : null;
}

function bypassOf(k: string, snap: IssueSnap, labelOnly: boolean, docsPaths: boolean, o: CoreCtx): string | null {
  if (labelOnly && o.docsOnly && docsPaths) return 'design core by label only, docs-only leg';
  const records = o.records ?? [];
  const signer = o.signer;
  const voided = (r: OperatorRow) => {
    if (!signer) return false;
    const e = effectiveSigner(k, r.ts, signer);
    return 'unreadable' in e || e.signer === 'operator';
  };
  const op = records.filter((r) => r.kind === 'core-bypass' && r.keys?.includes(k) && !voided(r)).at(-1);
  if (op && !emergencyOf(snap) && (snap.type !== 'Bug' || op.waiveSpec === true)) return `${op.waiveSpec === true ? 'operator-waive-spec' : 'operator'} ${op.id} decision ${op.decision}`;
  return pathIndependentBypass(k, snap, records);
}

function bypassLine(k: string, bypass: string, o: CoreCtx): string {
  const kind = bypass.split(' ', 1)[0];
  if (!SPEC_GATED_KINDS.includes(kind)) return `BYPASS ${k} ${bypass}`;
  const answer = o.specFor ? o.specFor(k) : { missing: 'no spec reader' };
  if ('ok' in answer && answer.ok === true) return `BYPASS ${k} ${bypass}`;
  const missing = 'missing' in answer ? answer.missing.replace(/\s+/g, ' ').trim() : '';
  return `BYPASS-NEEDS-SPEC ${k} ${kind} ${missing || 'no reviewed spec'} (bypass: ${bypass.slice(kind.length + 1)})`;
}

export function coreMatch(paths: string[], keys: string[], o: CoreCtx): string[] {
  if (o.records && !o.signer) throw new Error('core-check: the operator records came without the signer state, so the core gate cannot run');
  const res = o.patterns.map((p) => new RegExp(p));
  const norm = paths.map((p) => posix.normalize(p));
  const hit = norm.find((p) => !TEST_PATH.test(p) && matchesAny(res, p));
  const docsPaths = norm.length > 0 && norm.every(isDocsPath);
  const byPath = (k: string) => (o.changeClass ? `REVIEW ${k} ${hit} ${o.changeClass}` : `CORE ${k} ${hit}`);
  return keys.map((k) => {
    if (o.issues === undefined) return hit === undefined ? `NOT-CORE ${k}` : byPath(k);
    const snap = o.issues?.get(k);
    if (!snap) return `UNKNOWN ${k}`;
    const specLabel = SPEC_LABELS.find((l) => snap.labels?.includes(l));
    if (hit === undefined && specLabel === undefined) return `NOT-CORE ${k}`;
    const bypass = bypassOf(k, snap, hit === undefined, docsPaths, o);
    if (bypass) return bypassLine(k, bypass, o);
    return hit === undefined ? `CORE ${k} label ${specLabel}` : byPath(k);
  });
}
