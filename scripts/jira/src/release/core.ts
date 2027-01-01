// The one owner of "is this path core?". scripts/ci/core-paths.txt lists the ship-loop
// files; coreMatch reads a change against it and returns one verdict line per key.
// Nothing else reads core-paths.txt.
import { readFileSync } from 'node:fs';
import { posix } from 'node:path';
import type { IssueSnap } from './types.js';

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
  issues?: Map<string, IssueSnap> | null;
}

const SIZES = ['XS', 'S', 'M', 'L', 'XL'];

/** Whether a --size range asks for a thought-through plan first: its top end is M or above. */
export function suggestsSpec(size: string | undefined): boolean {
  if (size === undefined) return false;
  const ends = size.split('..');
  const [lo, hi] = ends.length === 1 ? [ends[0]!, ends[0]!] : ends;
  const a = SIZES.indexOf(lo ?? '');
  const b = SIZES.indexOf(hi ?? '');
  if (ends.length > 2 || a < 0 || b < 0 || a > b) {
    throw new Error(`--size is XS, S, M, L or XL, or a range low..high with low not above high (got "${size}")`);
  }
  return b >= SIZES.indexOf('M');
}

export function coreMatch(paths: string[], keys: string[], o: CoreCtx): string[] {
  const res = o.patterns.map((p) => new RegExp(p));
  const hit = paths.map((p) => posix.normalize(p)).find((p) => !TEST_PATH.test(p) && matchesAny(res, p));
  const byPath = (k: string) => (o.changeClass ? `REVIEW ${k} ${hit} ${o.changeClass}` : `CORE ${k} ${hit}`);
  return keys.map((k) => {
    if (o.issues === undefined) return hit === undefined ? `NOT-CORE ${k}` : byPath(k);
    const snap = o.issues?.get(k);
    if (!snap) return `UNKNOWN ${k}`;
    if (hit !== undefined) return byPath(k);
    return snap.labels?.includes('core') ? `CORE ${k} label core` : `NOT-CORE ${k}`;
  });
}
