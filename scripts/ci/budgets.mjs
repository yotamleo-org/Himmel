// Usage: node scripts/ci/budgets.mjs check | measure [--json]
//        | nightly --series-in F --series-out F --date YYYY-MM-DD --sha SHA [--gh BIN]
//        | issue --findings F [--run-url URL] [--gh BIN]
// Exit: 0 ok · 1 over budget or refused loosening · 2 cannot measure or malformed (2 wins).
// nightly and issue exit 0 with findings; 2 only when they cannot run.
import { spawnSync } from 'node:child_process';
import { existsSync, lstatSync, mkdirSync, readFileSync, realpathSync, writeFileSync } from 'node:fs';
import { basename, dirname, join, resolve, sep } from 'node:path';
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

const LABEL = 'budget-watch';
const KEEP_DAYS = 60;
const WEEK_AGO = [7, 9];
const DAY_MS = 86400000;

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

const DATE = /^\d{4}-\d{2}-\d{2}$/;
const dayOf = (date) => Date.parse(`${date}T00:00:00Z`) / DAY_MS;

function parseFlags(args, allowed) {
  const flags = {};
  for (let i = 0; i < args.length; i += 2) {
    if (!allowed.includes(args[i]) || i + 1 >= args.length) return null;
    flags[args[i].slice(2)] = args[i + 1];
  }
  return flags;
}

function parseSeries(text) {
  const samples = [];
  let anchor = null;
  for (const line of text.split('\n')) {
    const marked = /^# anchor ([0-9a-f]{40})$/.exec(line);
    if (marked) {
      anchor = marked[1];
      continue;
    }
    const [date, sha, id, value, limit] = line.split('\t');
    if (limit !== undefined && DATE.test(date) && /^\d+$/.test(value)) samples.push({ date, sha, id, value: Number(value), limit });
  }
  return { anchor, samples };
}

const isLink = (path) => {
  try {
    return lstatSync(path).isSymbolicLink();
  } catch {
    return false;
  }
};

function insideTree(path) {
  const target = resolve(path);
  if (isLink(target)) return true;
  const parent = dirname(target);
  let real = target;
  if (existsSync(target)) real = realpathSync(target);
  else {
    let up = parent;
    const tail = [basename(target)];
    while (!existsSync(up) && dirname(up) !== up) {
      tail.unshift(basename(up));
      up = dirname(up);
    }
    real = join(realpathSync(up), ...tail);
  }
  const root = realpathSync(ROOT);
  return [target, real].some((candidate) => candidate === root || candidate.startsWith(root + sep));
}

function nightly(args) {
  const flags = parseFlags(args, ['--series-in', '--series-out', '--date', '--sha', '--gh']);
  if (!flags || !flags['series-in'] || !flags['series-out'] || !DATE.test(flags.date ?? '') || !/^[0-9a-f]{40}$/.test(flags.sha ?? '')) {
    return report([], ['usage: budgets.mjs nightly --series-in F --series-out F --date YYYY-MM-DD --sha <40 hex> [--gh BIN]']);
  }
  const { 'series-in': seriesIn, 'series-out': seriesOut, date, sha } = flags;
  if (insideTree(seriesOut)) return report([], [`budget: --series-out ${seriesOut} is inside the work tree or is a symlink; the series is kept as an artifact, never in the repo`]);
  const soft = readSoft();
  if (soft.errors.length > 0) return report([], soft.errors);
  const prior = existsSync(seriesIn) ? parseSeries(readFileSync(seriesIn, 'utf8')) : { anchor: null, samples: [] };
  const live = [...soft.rows.values()].filter((row) => row.limit !== null);
  const measured = measureRows(new Map(live.map((row) => [row.id, row])));
  const unmeasured = live.filter((row) => !measured.values.has(row.id));
  if (measured.problems.length > 0 || unmeasured.length > 0) {
    return report([], measured.problems.length > 0 ? measured.problems : unmeasured.map((row) => `budget: ${row.id} could not be measured`));
  }
  const today = dayOf(date);
  const findings = [];
  const notes = [];
  for (const row of live) {
    const value = measured.values.get(row.id);
    if (value > row.limit) {
      findings.push({ kind: 'over', id: row.id, value, limit: row.limit, unit: row.unit, text: `${row.id} is ${value} ${row.unit}, over its limit ${row.limit} (+${value - row.limit})` });
    }
    const weekOld = prior.samples
      .filter((sample) => sample.id === row.id && today - dayOf(sample.date) >= WEEK_AGO[0] && today - dayOf(sample.date) <= WEEK_AGO[1])
      .sort((a, b) => dayOf(b.date) - dayOf(a.date))[0];
    if (!weekOld) notes.push(`no week-old sample for ${row.id}`);
    else if (weekOld.value > 0 && value * 100 >= weekOld.value * 110) {
      findings.push({ kind: 'growth', id: row.id, value, previous: weekOld.value, previousDate: weekOld.date, unit: row.unit, text: `${row.id} is ${value} ${row.unit}, up from ${weekOld.value} on ${weekOld.date} (10% or more in a week)` });
    }
  }
  let nextAnchor = soft.missing ? null : sha;
  if (!prior.anchor) notes.push('no anchor');
  else {
    const read = run(flags.gh ?? 'gh', ['api', `repos/{owner}/{repo}/contents/${SOFT}?ref=${prior.anchor}`, '-H', 'Accept: application/vnd.github.raw']);
    if (read.status !== 0) return report([], [`budget: cannot read ${SOFT} at anchor ${prior.anchor}: ${(read.stderr + read.stdout).trim()}`]);
    const base = parseSoft(read.stdout);
    if (base.errors.length > 0) return report([], base.errors);
    const loosened = compareRows(base.rows, soft.rows);
    for (const finding of loosened) findings.push({ kind: 'loosened', id: finding.id, what: finding.what ?? 'removed', text: finding.text });
    nextAnchor = loosened.length > 0 ? prior.anchor : sha;
  }
  const kept = prior.samples.filter((sample) => sample.date !== date && today - dayOf(sample.date) <= KEEP_DAYS);
  const added = live.map((row) => ({ date, sha, id: row.id, value: measured.values.get(row.id), limit: row.limit }));
  const lines = [...(nextAnchor ? [`# anchor ${nextAnchor}`] : []), ...[...kept, ...added].map((s) => [s.date, s.sha, s.id, s.value, s.limit].join('\t'))];
  mkdirSync(dirname(resolve(seriesOut)), { recursive: true });
  writeFileSync(seriesOut, `${lines.join('\n')}\n`);
  process.stdout.write(`${JSON.stringify({ date, sha, findings, notes }, null, 2)}\n`);
  return 0;
}

function issue(args) {
  const flags = parseFlags(args, ['--findings', '--run-url', '--gh']);
  if (!flags?.findings) return report([], ['usage: budgets.mjs issue --findings F [--run-url URL] [--gh BIN]']);
  let findings;
  let sha;
  try {
    ({ findings, sha } = JSON.parse(readFileSync(flags.findings, 'utf8')));
    if (!Array.isArray(findings)) throw new Error('no findings array');
  } catch (error) {
    return report([], [`budget: cannot read the findings file ${flags.findings}: ${error.message}`]);
  }
  const call = (...ghArgs) => {
    const result = run(flags.gh ?? 'gh', ghArgs);
    if (result.status !== 0) throw new Error(`gh ${ghArgs.slice(0, 2).join(' ')} failed: ${(result.stderr + result.stdout).trim()}`);
    return result.stdout;
  };
  try {
    const numbers = JSON.parse(call('issue', 'list', '--label', LABEL, '--state', 'open', '--json', 'number', '--limit', '100')).map((entry) => entry.number).sort((a, b) => a - b);
    const [lowest, ...extras] = numbers;
    if (findings.length === 0 && lowest === undefined) return 0;
    if (findings.length > 0) {
      const title = `Budget watch: ${findings.length} finding(s) on main`;
      const body = [...findings.map((finding) => `- ${finding.kind}: ${finding.text}`), ...(flags['run-url'] ? ['', `Run: ${flags['run-url']}`] : [])].join('\n');
      if (lowest === undefined) {
        call('label', 'create', LABEL, '--color', 'FBCA04', '--description', 'Session-start budget findings on main', '--force');
        call('issue', 'create', '--title', title, '--label', LABEL, '--body', body);
      } else call('issue', 'edit', String(lowest), '--title', title, '--body', body);
    } else {
      call('issue', 'comment', String(lowest), '--body', `No over-limit, week-growth or loosening finding at ${sha}.`);
      call('issue', 'close', String(lowest));
    }
    for (const number of extras) {
      call('issue', 'comment', String(number), '--body', `Duplicate of #${lowest}.`);
      call('issue', 'close', String(number));
    }
  } catch (error) {
    return report([], [`budget: ${error.message}`]);
  }
  return 0;
}

function failClosed(run_) {
  try {
    return run_();
  } catch (error) {
    return report([], [`budget: ${error.message}`]);
  }
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const [command, ...rest] = process.argv.slice(2);
  if (command === 'check' && rest.length === 0) process.exitCode = check();
  else if (command === 'measure' && (rest.length === 0 || (rest.length === 1 && rest[0] === '--json'))) process.exitCode = measure(rest.length === 1);
  else if (command === 'nightly') process.exitCode = failClosed(() => nightly(rest));
  else if (command === 'issue') process.exitCode = failClosed(() => issue(rest));
  else {
    process.stderr.write('usage: budgets.mjs check | measure [--json] | nightly ... | issue ...\n');
    process.exitCode = 2;
  }
}
