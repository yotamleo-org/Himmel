import { join } from 'node:path';
import { HERE, SHA40, fail, isObject, readJson } from './qa-lib.mjs';
import { CLASSES, LEVELS } from './qa-verdict.mjs';

export const MANIFEST = join(HERE, 'benchmark-manifest.json');
const STATUS = ['verified', 'recorded', 'quarantined'];
const SEEN = ['caught', 'missed', 'unknown'];
const text = (v) => typeof v === 'string' && v.trim() !== '';
const point = (p) => isObject(p) && SHA40.test(p.commit ?? '') && (p.pr === null || Number.isSafeInteger(p.pr));

export function loadBenchmark(path = MANIFEST) {
  const m = readJson(path);
  if (!isObject(m) || m.v !== 1 || !Array.isArray(m.cases) || !Array.isArray(m.external_costs)) fail(`${path}: not a v1 benchmark manifest`);
  const byId = new Map();
  for (const c of m.cases) {
    const bad = (why) => fail(`${path}: case ${c?.id ?? '?'}: ${why}`);
    if (!/^[a-z0-9][a-z0-9-]*$/.test(c?.id ?? '')) bad('bad id');
    if (byId.has(c.id)) bad('duplicate id');
    byId.set(c.id, c);
    if (!LEVELS.includes(c.level) || !STATUS.includes(c.status) || !text(c.family)) bad('level, status or family is wrong');
    if (!Array.isArray(c.surface) || c.surface.length === 0) bad('no surface path');
    if (c.kind === 'clean') {
      if (!SHA40.test(c.head ?? '') || !text(c.basis) || !text(c.matched_to)) bad('a clean case needs head, basis and matched_to');
    } else if (c.kind === 'bug') {
      if (!point(c.defect) || (c.fix !== null && !point(c.fix))) bad('defect and fix name full commits');
      if (!CLASSES.includes(c.class) || !text(c.root)) bad('class or root is wrong');
      if (!['cmd', 'expected', 'actual', 'control'].every((k) => text(c.repro?.[k]))) bad('repro needs cmd, expected, actual and control');
      if (typeof c.in_sample !== 'boolean' || !['hit', 'miss'].includes(c.selector)) bad('in_sample or selector is wrong');
      if (!['tests', 'review', 'judge'].every((k) => SEEN.includes(c.incumbent?.[k]))) bad('incumbent needs tests, review and judge');
    } else bad('kind is bug or clean');
  }
  for (const c of m.cases) if (c.kind === 'clean' && byId.get(c.matched_to)?.kind !== 'bug') fail(`${path}: case ${c.id}: matched_to names no bug`);
  return m;
}

export function incumbentOf(c) {
  const seen = Object.values(c.incumbent);
  if (seen.includes('caught')) return 'caught';
  return seen.includes('unknown') ? 'unknown' : 'missed';
}
