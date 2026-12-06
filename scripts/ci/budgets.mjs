// scripts/ci/budgets.mjs
// Session-start budgets: read limits/soft.tsv, ask each measuring owner for the
// value, and compare. It measures nothing itself and runs only git, bash and node.
//
//   node scripts/ci/budgets.mjs check            pre-commit gate: refuses a commit that touches an
//                                                over-budget row's files, or loosens or deletes a row
//                                                of limits/soft.tsv without a new reason
//   node scripts/ci/budgets.mjs measure [--json] print each row's value, limit and unit
//
// Owners: scripts/ci/check-claude-md-budget.sh --count (claude-md rows),
// scripts/ci/check-doc-byte-budgets.sh --values (doc rows),
// scripts/lanes/skill-cost.mjs scanRepoListing (listing rows).
// Exit: 0 within budget or not applicable · 1 over budget or a refused loosening ·
// 2 cannot measure or the soft file is malformed (2 wins over 1).
import { spawnSync } from 'node:child_process';
import { existsSync, readFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { scanRepoListing } from '../lanes/skill-cost.mjs';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..', '..');
const SOFT = 'limits/soft.tsv';
const CLAUDE_MD_COUNTER = join(ROOT, 'scripts', 'ci', 'check-claude-md-budget.sh');
const DOC_VALUES = join(ROOT, 'scripts', 'ci', 'check-doc-byte-budgets.sh');

const MEASURED_FILES = {
  'claude-md:himmel': ['CLAUDE.md'],
  'listing:project': ['.claude/commands/', '.claude/skills/'],
  'listing:plugins': ['marketplace/plugins/', '.claude/settings.json', 'marketplace/.claude-plugin/marketplace.json'],
};

const run = (command, args) => spawnSync(command, args, { cwd: ROOT, encoding: 'utf8', maxBuffer: 1 << 26 });
const git = (...args) => run('git', args);
const collapse = (text) => text.replace(/\s+/g, ' ').trim();
const show = (limit) => (limit === null ? '-' : String(limit));

function measureKey(key) {
  if (key === 'claude-md:himmel' || key === 'listing:project' || key === 'listing:plugins') return true;
  return /^doc:\S+$/.test(key);
}

export function parseSoft(text) {
  const rows = new Map();
  const errors = [];
  for (const line of text.split('\n')) {
    if (line.trim() === '' || line.startsWith('#')) continue;
    const cols = line.split('\t');
    const id = cols[0];
    if (cols.length !== 5) {
      errors.push(`budget: row ${id}: expected 5 tab-separated columns, found ${cols.length}`);
      continue;
    }
    const [, limit, unit, measure, reason] = cols;
    if (rows.has(id)) errors.push(`budget: row ${id}: the id appears twice`);
    else if (limit !== '-' && !/^[1-9][0-9]*$/.test(limit)) errors.push(`budget: row ${id}: the limit must be a positive integer or -, found '${limit}'`);
    else if (unit.trim() === '') errors.push(`budget: row ${id}: the unit is empty`);
    else if (!measureKey(measure)) errors.push(`budget: row ${id}: unknown measure key '${measure}'`);
    else if (reason.trim() === '') errors.push(`budget: row ${id}: the reason is empty`);
    else rows.set(id, { id, limit: limit === '-' ? null : Number(limit), unit, measure, reason });
  }
  return { rows, errors };
}

const isHigher = (current, base) => {
  if (base === null) return false;
  return current === null || current > base;
};

export function compareRows(base, current) {
  const findings = [];
  for (const [id, was] of base) {
    const now = current.get(id);
    if (!now) {
      findings.push({ id, kind: 'removed', text: `budget: row ${id} was removed. To retire it, keep the row, set its limit to - and write why in its reason column.` });
      continue;
    }
    const what = [];
    if (isHigher(now.limit, was.limit)) what.push(`limit ${show(was.limit)} -> ${show(now.limit)}`);
    if (now.measure !== was.measure) what.push(`measure ${was.measure} -> ${now.measure}`);
    if (now.unit !== was.unit) what.push(`unit ${was.unit} -> ${now.unit}`);
    if (what.length > 0 && collapse(now.reason) === collapse(was.reason)) {
      findings.push({ id, kind: 'loosened', what: what.join(', '), text: `budget: row ${id} was loosened (${what.join(', ')}) with the old reason. Write why in the reason column of row ${id}.` });
    }
  }
  return findings;
}

function measureRows(rows) {
  const live = [...rows.values()].filter((row) => row.limit !== null);
  const values = new Map();
  const problems = [];
  const unmeasured = [];
  const wants = (prefix) => live.some((row) => row.measure.startsWith(prefix));
  let claudeMd;
  const docs = new Map();
  let listing;
  if (wants('claude-md:')) {
    const result = run('bash', [CLAUDE_MD_COUNTER, '--count', join(ROOT, 'CLAUDE.md')]);
    if (result.status === 0 && /^\d+$/.test(result.stdout.trim())) claudeMd = Number(result.stdout.trim());
    else problems.push(`budget: cannot count CLAUDE.md: ${(result.stdout + result.stderr).trim()}`);
  }
  if (wants('doc:')) {
    const result = run('bash', [DOC_VALUES, '--values']);
    for (const line of result.stdout.split('\n')) {
      const [path, bytes] = line.split('\t');
      if (path && /^\d+$/.test(bytes ?? '')) docs.set(path, Number(bytes));
    }
    if (result.status !== 0) problems.push(`budget: cannot measure the doc pages: ${(result.stdout + result.stderr).trim()}`);
  }
  if (wants('listing:')) {
    try {
      listing = scanRepoListing(ROOT);
      unmeasured.push(...listing.unmeasured);
    } catch (error) {
      problems.push(`budget: cannot measure the listing: ${error.message}`);
    }
  }
  for (const row of live) {
    let value;
    if (row.measure === 'claude-md:himmel') value = claudeMd;
    else if (row.measure === 'listing:project') value = listing?.project.chars;
    else if (row.measure === 'listing:plugins') value = listing?.plugins.chars;
    else value = docs.get(row.measure.slice(4));
    if (value !== undefined) values.set(row.id, value);
  }
  return { values, problems, unmeasured };
}

function readSoft() {
  const path = join(ROOT, SOFT);
  if (!existsSync(path)) return { missing: true, rows: new Map(), errors: [] };
  const parsed = parseSoft(readFileSync(path, 'utf8'));
  return { missing: false, ...parsed };
}

function isAdopter() {
  const result = run('bash', ['-c', '. scripts/guardrails/lib.sh; is_himmel_dev_repo']);
  return result.status === 1;
}

function headSoftRows() {
  if (git('rev-parse', '--verify', '-q', 'HEAD').status !== 0) return null;
  const listed = git('ls-tree', '-r', '--name-only', 'HEAD', '--', SOFT);
  if (listed.status !== 0 || listed.stdout.trim() !== SOFT) return null;
  const shown = git('show', `HEAD:${SOFT}`);
  return shown.status === 0 ? parseSoft(shown.stdout).rows : null;
}

function report(refusals, problems) {
  for (const line of [...problems, ...refusals]) process.stderr.write(`${line}\n`);
  return problems.length > 0 ? 2 : refusals.length > 0 ? 1 : 0;
}

function check() {
  if (isAdopter()) return 0;
  const names = git('diff', '--cached', '--no-renames', '--name-only', '-z');
  if (names.status !== 0) return report([], ['budget: cannot read the staged paths']);
  const staged = names.stdout.split('\0').filter(Boolean);
  const softStaged = staged.includes(SOFT);
  const soft = readSoft();
  if (soft.missing && !softStaged) return report([], [`budget: ${SOFT} is missing`]);
  if (soft.errors.length > 0) return report([], soft.errors);
  const touches = (row) => (MEASURED_FILES[row.measure] ?? [row.measure.slice(4)])
    .some((file) => staged.some((path) => (file.endsWith('/') ? path.startsWith(file) : path === file)));
  const selected = new Map([...soft.rows].filter(([, row]) => row.limit !== null && (softStaged || touches(row))));
  const refusals = [];
  let problems = [];
  if (softStaged) {
    const base = headSoftRows();
    if (base) refusals.push(...compareRows(base, soft.rows).map((finding) => finding.text));
  }
  if (selected.size > 0) {
    const measured = measureRows(selected);
    problems = measured.problems;
    for (const [id, row] of selected) {
      const value = measured.values.get(id);
      if (value === undefined) {
        if (problems.length === 0) problems.push(`budget: ${id} could not be measured`);
        continue;
      }
      if (value > row.limit) {
        refusals.push(`budget: ${id} is ${value} ${row.unit}, over its limit ${row.limit} (+${value - row.limit}). To raise it: in ${SOFT} set a new limit on row ${id} and write why in its reason column.`);
      }
    }
  }
  return report(refusals, problems);
}

function measure(json) {
  const soft = readSoft();
  if (soft.missing) return report([], [`budget: ${SOFT} is missing`]);
  if (soft.errors.length > 0) return report([], soft.errors);
  const measured = measureRows(soft.rows);
  const missing = [...soft.rows.values()].filter((row) => row.limit !== null && !measured.values.has(row.id));
  if (measured.problems.length > 0 || missing.length > 0) {
    return report([], measured.problems.length > 0 ? measured.problems : missing.map((row) => `budget: ${row.id} could not be measured`));
  }
  const rows = [...soft.rows.values()].map((row) => ({
    id: row.id,
    measure: row.measure,
    value: row.limit === null ? null : measured.values.get(row.id),
    limit: row.limit,
    unit: row.unit,
  }));
  if (json) {
    process.stdout.write(`${JSON.stringify({ rows, unmeasured: measured.unmeasured }, null, 2)}\n`);
    return 0;
  }
  for (const row of rows) process.stdout.write(row.limit === null ? `${row.id} retired\n` : `${row.id} ${row.value} ${row.limit} ${row.unit}\n`);
  for (const line of measured.unmeasured) process.stdout.write(`${line}\n`);
  return 0;
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const [command, ...rest] = process.argv.slice(2);
  if (command === 'check' && rest.length === 0) process.exitCode = check();
  else if (command === 'measure' && (rest.length === 0 || (rest.length === 1 && rest[0] === '--json'))) process.exitCode = measure(rest.length === 1);
  else {
    process.stderr.write('usage: budgets.mjs check | measure [--json]\n');
    process.exitCode = 2;
  }
}
