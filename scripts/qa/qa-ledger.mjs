#!/usr/bin/env node
/*
# standalone-cli: chief — record blackbox check runs, rulings and outside costs in one append-only ledger
usage: qa-ledger.mjs run [--ledger <f>] --bundle <bundle.json> --by <checker> | ruling [--ledger <f>] --root <id> --disposition confirmed|false|duplicate|wontfix --by <chief> [--of <root>] [--caught-by none|tests|review|judge|unknown] --note <text> | cost [--ledger <f>] --label <id> --source <text> [--usd <n>] [--tokens <n>] [--vm-hours <n>] [--root <id>...]; the ledger is --ledger, else $HIMMEL_QA_LEDGER, else .himmel/qa-ledger.jsonl in the home folder; exit 0 written, 2 refused */
import { closeSync, constants, existsSync, fstatSync, ftruncateSync, mkdirSync, openSync, readFileSync, unlinkSync, writeSync } from 'node:fs';
import { homedir, hostname } from 'node:os';
import { dirname, join } from 'node:path';
import { cli, fail, isObject, parseFlags, readJson } from './qa-lib.mjs';
import { scanTexts, stationIdentity } from './qa-leak-scan.mjs';
import { validateBundle } from './qa-verdict.mjs';

const ID = /^[a-z0-9][a-z0-9._-]{0,127}$/;
export const DISPOSITIONS = ['confirmed', 'false', 'duplicate', 'wontfix'];
export const CAUGHT_BY = ['none', 'tests', 'review', 'judge', 'unknown'];

export const ledgerPath = (flag, env = process.env) => flag || env.HIMMEL_QA_LEDGER || join(env.HOME || homedir(), '.himmel', 'qa-ledger.jsonl');

export function readLedger(path) {
  if (!existsSync(path)) return [];
  const text = readFileSync(path, 'utf8');
  if (text !== '' && !text.endsWith('\n')) fail('the last ledger line is cut short: finish or remove it');
  return text.split('\n').filter(Boolean).map((line, i) => {
    let row;
    try { row = JSON.parse(line); } catch { return fail(`ledger line ${i + 1} is not JSON`); }
    if (!isObject(row) || row.v !== 1 || !['qa-run', 'qa-ruling', 'qa-cost'].includes(row.kind)) fail(`ledger line ${i + 1} is not a v1 row`);
    return row;
  });
}

export function followDuplicates(last, root) {
  const seen = new Set();
  let at = root;
  while (last.get(at)?.disposition === 'duplicate' && !seen.has(at)) { seen.add(at); at = last.get(at).of; }
  return at;
}

export function locked(path, fn, waitMs = 10_000) {
  const lock = `${path}.lock`;
  const until = Date.now() + waitMs;
  const later = () => {};
  const signals = ['SIGINT', 'SIGTERM', 'SIGHUP'];
  let fd = null;
  while (fd === null) {
    for (const s of signals) process.on(s, later);
    try { fd = openSync(lock, 'wx', 0o600); } catch (e) {
      for (const s of signals) process.off(s, later);
      if (e.code !== 'EEXIST') fail(`cannot lock ${path} (${e.code})`);
      if (Date.now() >= until) fail(`another writer holds ${lock}; delete it if none is running`);
      Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 50);
    }
  }
  try { return fn(); } finally {
    closeSync(fd);
    unlinkSync(lock);
    for (const s of signals) process.off(s, later);
  }
}

export function append(path, row, { now = new Date(), identity = stationIdentity(), write = writeSync } = {}) {
  const found = scanTexts([{ file: 'row', text: JSON.stringify(row) }], identity);
  if (found.length > 0) fail(`the row carries private text (${[...new Set(found.map((f) => f.class))].join(', ')}); nothing was written`);
  if (!existsSync(dirname(path))) fail(`${dirname(path)} does not exist`);
  const line = `${JSON.stringify({ v: 1, ts: now.toISOString(), host: hostname(), source: 'qa-ledger', ...row })}\n`;
  const fd = openSync(path, constants.O_WRONLY | constants.O_CREAT | constants.O_APPEND | constants.O_NOFOLLOW, 0o600);
  try {
    const before = fstatSync(fd);
    if (!before.isFile()) fail('the ledger is not a regular file');
    let wrote = 0;
    let why = 'short write';
    try { wrote = write(fd, line); } catch (e) { why = e.code; }
    if (wrote !== Buffer.byteLength(line)) {
      ftruncateSync(fd, before.size);
      fail(`the ledger row was not written (${why})`);
    }
  } finally { closeSync(fd); }
}

export function runRow(bundle, dir, by) {
  const errors = validateBundle(bundle, dir);
  if (errors.length > 0) fail(`the bundle is refused: ${errors.join('; ')}`);
  if (!ID.test(by ?? '')) fail('--by names the checker');
  const b = bundle;
  return { kind: 'qa-run', run_id: b.run_id, by, phase: b.phase, pr: b.pr, case_id: b.case_id ?? null, base: b.base, head: b.head, level: b.level, trigger: b.trigger?.rule ?? null,
    class: b.class ?? null, root: b.root ?? null, verdict: b.verdict, infra: b.infra ?? null, repro: b.repro?.cmd ?? b.repro?.schedule ?? null, artifacts: (b.artifacts ?? []).map((a) => a.sha256),
    started: b.timing.started, wall_s: b.timing.wall_s, cost: b.cost, leak: b.leak === true, isolation_breach: b.isolation_breach === true };
}

export function rulingRow(o, rows) {
  if (!ID.test(o.root ?? '')) fail('--root names the root cause');
  if (!DISPOSITIONS.includes(o.disposition)) fail(`--disposition is one of ${DISPOSITIONS.join(', ')}`);
  if (!ID.test(o.by ?? '')) fail('--by names the ruling chief');
  const caught = o['caught-by'] ?? 'unknown';
  if (!CAUGHT_BY.includes(caught)) fail(`--caught-by is one of ${CAUGHT_BY.join(', ')}`);
  if ((o.note ?? '').trim().length < 10) fail('--note says why, in 10 characters or more');
  const runs = rows.filter((r) => r.kind === 'qa-run' && r.root === o.root);
  if (runs.length === 0) fail(`no recorded run names root ${o.root}`);
  if (runs.some((r) => r.by === o.by)) fail('a checker cannot rule on its own finding');
  if (o.disposition === 'confirmed' && !runs.some((r) => r.verdict === 'CONFIRMED')) fail('only a CONFIRMED run can be ruled confirmed');
  if ((o.disposition === 'duplicate') !== (o.of !== undefined)) fail('--of goes with --disposition duplicate');
  if (o.of !== undefined && (o.of === o.root || !rows.some((r) => r.kind === 'qa-run' && r.root === o.of))) fail('--of names another recorded root');
  const last = new Map(rows.filter((r) => r.kind === 'qa-ruling' && r.root !== o.root).map((r) => [r.root, r]));
  if (o.of !== undefined && followDuplicates(last, o.of) === o.root) fail(`${o.of} is already a duplicate of ${o.root}`);
  return { kind: 'qa-ruling', root: o.root, disposition: o.disposition, of: o.of ?? null, by: o.by, caught_by: caught, note: o.note.trim() };
}

const amount = (v, flag) => { if (v === undefined) return null; const n = Number(v); if (v.trim() === '' || !Number.isFinite(n) || n < 0) fail(`${flag} is a number, 0 or more`); return n; };

export function costRow(o) {
  if (!ID.test(o.label ?? '')) fail('--label names the wave or audit');
  if (!(o.source ?? '').trim()) fail('--source says where the numbers come from');
  const cost = { usd: amount(o.usd, '--usd'), tokens: amount(o.tokens, '--tokens'), vm_hours: amount(o['vm-hours'], '--vm-hours') };
  if (Object.values(cost).every((v) => v === null)) fail('give at least one of --usd, --tokens and --vm-hours');
  for (const r of o.root ?? []) if (!ID.test(r)) fail(`${r} is not a root id`);
  return { kind: 'qa-cost', label: o.label, cost, roots: [...new Set(o.root ?? [])], note: o.source.trim() };
}

await cli(import.meta, ([verb, ...rest]) => {
  const flags = {
    run: { value: ['ledger', 'bundle', 'by'] },
    ruling: { value: ['ledger', 'root', 'disposition', 'of', 'by', 'caught-by', 'note'] },
    cost: { value: ['ledger', 'label', 'source', 'usd', 'tokens', 'vm-hours'], list: ['root'] },
  }[verb] ?? fail('the first word is run, ruling or cost');
  const o = parseFlags(rest, flags);
  const ledger = ledgerPath(o.ledger);
  if (!o.ledger) mkdirSync(dirname(ledger), { recursive: true, mode: 0o700 });
  const row = locked(ledger, () => {
    const rows = readLedger(ledger);
    let next;
    if (verb === 'run') {
      next = runRow(readJson(o.bundle ?? ''), dirname(o.bundle ?? '.'), o.by);
      if (rows.some((r) => r.kind === 'qa-run' && r.run_id === next.run_id)) fail(`run ${next.run_id} is already recorded`);
    } else if (verb === 'ruling') next = rulingRow(o, rows);
    else {
      next = costRow(o);
      if (rows.some((r) => r.kind === 'qa-cost' && r.label === next.label)) fail(`cost ${next.label} is already recorded`);
    }
    append(ledger, next);
    return next;
  });
  process.stdout.write(`recorded ${row.kind} ${row.run_id ?? row.root ?? row.label}\n`);
  return 0;
});
