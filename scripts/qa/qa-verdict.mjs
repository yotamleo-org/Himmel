#!/usr/bin/env node
/*
# standalone-cli: chief — accept or refuse one blackbox check bundle
usage: qa-verdict.mjs <bundle.json> [--json]; artifact paths are read beside the bundle; exit 0 valid, 1 refused, 2 unreadable */
import { lstatSync, readFileSync, realpathSync } from 'node:fs';
import { dirname, join, sep } from 'node:path';
import { SHA256, SHA40, cli, isObject, parseFlags, readJson, sha256 } from './qa-lib.mjs';

export const VERDICTS = ['CONFIRMED', 'PREEXISTING', 'CLEAR-BOUNDED', 'MODEL-ONLY', 'INCONCLUSIVE', 'OUT', 'NOT-REPRODUCED'];
export const LEVELS = ['Q0', 'Q1', 'Q2', 'Q3'];
export const CLASSES = ['live-truth', 'no-caller', 'seam', 'environment', 'ordering'];
export const INFRA = ['java-absent', 'jar-absent', 'jar-mismatch', 'model-absent', 'model-mismatch', 'tlc-error', 'tlc-timeout', 'tlc-incomplete', 'replay-error', 'replay-timeout', 'capacity', 'blocked'];
const KEYS = ['v', 'kind', 'run_id', 'ts', 'phase', 'pr', 'ticket', 'case_id', 'base', 'head', 'level', 'trigger', 'class', 'root', 'verdict', 'reason', 'infra',
  'repro', 'control', 'base_run', 'oracle', 'model', 'bounds', 'artifacts', 'timing', 'cost', 'leak', 'isolation_breach'];
const PHASES = ['live', 'shadow', 'benchmark'];
const ID = /^[a-z0-9][a-z0-9._-]{0,127}$/;

export const productCredit = (verdict) => (verdict === 'CONFIRMED' ? 1 : 0);
const text = (v) => typeof v === 'string' && v.trim() !== '';
const time = (v) => typeof v === 'string' && /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?Z$/.test(v) && Number.isFinite(Date.parse(v));
const amount = (v) => v === null || (Number.isFinite(v) && v >= 0);
const command = (v) => text(v?.cmd);

function envelope(b, no) {
  for (const k of Object.keys(b)) if (!KEYS.includes(k)) no(`unknown field ${k}`);
  if (b.v !== 1 || b.kind !== 'qa-verdict') no('v must be 1 and kind qa-verdict');
  if (!ID.test(b.run_id ?? '')) no('run_id is missing or malformed');
  if (!time(b.ts)) no('ts is not a UTC time');
  if (!PHASES.includes(b.phase)) no(`phase is one of ${PHASES.join(', ')}`);
  if (!LEVELS.includes(b.level)) no(`level is one of ${LEVELS.join(', ')}`);
  if (!VERDICTS.includes(b.verdict)) no(`verdict is one of ${VERDICTS.join(', ')}`);
  if (!SHA40.test(b.head ?? '')) no('head is not a full commit sha');
  if (b.base !== null && !SHA40.test(b.base ?? '')) no('base is not a full commit sha or null');
  if (b.pr !== null && !(Number.isSafeInteger(b.pr) && b.pr > 0)) no('pr is a positive integer or null');
  if (!text(b.reason)) no('reason is missing');
  if (b.phase === 'benchmark' && !ID.test(b.case_id ?? '')) no('a benchmark run names its case_id');
  if (b.infra !== undefined && !INFRA.includes(b.infra)) no(`infra is one of ${INFRA.join(', ')}`);
  if (!time(b.timing?.started) || !time(b.timing?.ended) || !amount(b.timing?.wall_s) || b.timing?.wall_s === null) no('timing needs started, ended and wall_s');
  if (!isObject(b.cost) || !['usd', 'tokens', 'vm_hours'].every((k) => amount(b.cost[k]))) no('cost needs usd, tokens and vm_hours, each a number or null');
}

function artifacts(b, dir, no) {
  if (!Array.isArray(b.artifacts) || b.artifacts.length === 0) { no('no artifact: prose is not evidence'); return; }
  for (const a of b.artifacts) {
    const name = a?.path;
    if (!text(name) || name.startsWith('/') || name.split('/').some((s) => s === '' || s === '.' || s === '..')) { no('an artifact path must stay beside the bundle'); continue; }
    if (!SHA256.test(a.sha256 ?? '')) { no(`artifact ${name} has no sha256`); continue; }
    if (dir === null) continue;
    try {
      const path = join(dir, name);
      if (!lstatSync(path).isFile() || !realpathSync(path).startsWith(realpathSync(dir) + sep)) no(`artifact ${name} is not a regular file beside the bundle`);
      else if (sha256(readFileSync(path)) !== a.sha256) no(`artifact ${name} does not match its sha256`);
    } catch (e) { no(`artifact ${name} cannot be read (${e.code})`); }
  }
}

function breach(b, no) {
  const r = b.repro;
  if (!command(r) && !text(r?.schedule)) no(`${b.verdict} needs a reproducible command or schedule`);
  if (!text(r?.expected) || !text(r?.actual)) no(`${b.verdict} needs the expected and the actual observable`);
  else if (r.expected.trim() === r.actual.trim()) no('expected and actual are the same');
  const runs = Array.isArray(r?.runs) ? r.runs : [];
  if (runs.length < 2 || !runs.every((x) => x?.outcome === 'breach')) no(`${b.verdict} needs the breach twice from a clean state`);
  if (!text(b.oracle)) no(`${b.verdict} names the oracle the expected value came from`);
  if (!CLASSES.includes(b.class)) no(`class is one of ${CLASSES.join(', ')}`);
  if (!ID.test(b.root ?? '')) no(`${b.verdict} names its root cause`);
}

function control(b, no) {
  const c = b.control;
  if (!command(c) || !text(c.observed)) no(`${b.verdict} needs a control command and what it showed`);
  if (c?.passed !== true) no(`${b.verdict} needs a passing control`);
  if (command(c) && c.cmd === b.repro?.cmd && c?.side !== 'base') no('the control repeats the repro on the same side');
}

const RULES = {
  CONFIRMED(b, no) {
    breach(b, no);
    control(b, no);
    if (b.base_run !== 'pass' && b.base_run !== 'new-contract') no('CONFIRMED needs base_run pass or new-contract; a breach on both sides is PREEXISTING');
    if (b.base_run === 'pass' && b.base === null) no('base_run pass needs a base commit');
  },
  PREEXISTING(b, no) {
    breach(b, no);
    if (b.base_run !== 'breach' || b.base === null) no('PREEXISTING needs the same breach on a named base');
  },
  'CLEAR-BOUNDED'(b, no) {
    control(b, no);
    if (!command(b.repro) || !text(b.bounds)) no('CLEAR-BOUNDED needs the command that ran and its bounds');
  },
  'MODEL-ONLY'(b, no) {
    if (!text(b.model?.id) || !text(b.model?.witness)) no('MODEL-ONLY needs the model and its witness');
    if (!['refuted', 'not-replayed'].includes(b.model?.replay)) no('MODEL-ONLY needs model.replay refuted or not-replayed');
  },
  INCONCLUSIVE() {},
  'NOT-REPRODUCED'(b, no) {
    const r = b.repro;
    if (!command(r) || !text(r?.expected) || !text(r?.symptom)) no('NOT-REPRODUCED needs the command, the expected behaviour and the symptom it looked for');
    const runs = Array.isArray(r?.runs) ? r.runs : [];
    const logs = new Set(Array.isArray(b.artifacts) ? b.artifacts.map((a) => a?.path) : []);
    const finished = (x) => x?.outcome === 'absent' && x.clean === true && Number.isInteger(x.exit) && x.exit >= 0 && x.exit <= 128 && x.exit !== 126 && x.exit !== 127 && logs.has(x.log);
    if (runs.length < 2 || !runs.every(finished) || new Set(runs.map((x) => x?.log)).size !== runs.length) no('NOT-REPRODUCED needs two finished runs from a clean state without the symptom, each with its own hashed log');
    if ((b.root ?? null) !== null || (b.class ?? null) !== null) no('NOT-REPRODUCED names no root cause');
    if (b.base_run !== undefined) no('NOT-REPRODUCED compares no base, so it has no base_run');
  },
  OUT(b, no) { if (b.repro || b.root) no('OUT ran nothing, so it reports nothing'); },
};

export function validateBundle(b, dir = null) {
  if (!isObject(b)) return ['the bundle is not an object'];
  const errors = [];
  const no = (why) => errors.push(why);
  envelope(b, no);
  if (b.infra !== undefined && !['INCONCLUSIVE', 'MODEL-ONLY'].includes(b.verdict)) no(`an infrastructure fault (${b.infra}) is INCONCLUSIVE, never ${b.verdict}`);
  if (b.infra !== undefined && b.verdict === 'MODEL-ONLY' && b.model?.replay !== 'not-replayed') no('a replay that hit an infrastructure fault is not-replayed');
  if (!['OUT', 'INCONCLUSIVE'].includes(b.verdict)) artifacts(b, dir, no);
  if (Object.hasOwn(RULES, b.verdict ?? '')) RULES[b.verdict](b, no);
  return errors;
}

await cli(import.meta, (argv) => {
  const [path, ...rest] = argv;
  const o = parseFlags(rest, { bool: ['json'] });
  const bundle = readJson(path ?? '');
  const errors = validateBundle(bundle, dirname(path));
  const credit = errors.length === 0 ? productCredit(bundle.verdict) : 0;
  if (o.json) process.stdout.write(`${JSON.stringify({ valid: errors.length === 0, verdict: bundle.verdict ?? null, product_credit: credit, errors })}\n`);
  else process.stdout.write(errors.length === 0 ? `valid ${bundle.verdict} product_credit=${credit}\n` : `refused\n${errors.map((e) => `  ${e}\n`).join('')}`);
  return errors.length === 0 ? 0 : 1;
});
