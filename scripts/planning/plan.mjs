// plan.mjs: the part of plan.sh that reads arguments, judges the plan page and keeps the record.
import { appendFileSync, mkdirSync, readFileSync, renameSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { diffFiles, planningLevel } from './level.mjs';

const PARTS = ['What and where', 'Who else writes or reads it', 'What is already there, and a stop half way', 'What we accept as not solved', 'How it is shown'];
const TRIED = 'What the try showed';
const NEEDS_PLAN = 3;

const [verb, dir, ticket, out, ...args] = process.argv.slice(2);
const file = join(dir, `${encodeURIComponent(ticket)}.json`);

class Wrong extends Error {}

function readRecord() {
  try {
    return JSON.parse(readFileSync(file, 'utf8'));
  } catch (e) {
    if (e.code === 'ENOENT') return null;
    throw e;
  }
}

function save(record) {
  writeFileSync(`${file}.${process.pid}`, `${JSON.stringify(record, null, 1)}\n`);
  renameSync(`${file}.${process.pid}`, file);
  appendFileSync(join(dir, 'log.jsonl'), `${JSON.stringify({ at: new Date().toISOString(), verb, ticket, level: record.level, why: record.why, reader: record.reader ?? null })}\n`);
}

function options(names) {
  const o = { files: [] };
  for (let i = 0; i < args.length; i++) {
    if (!args[i].startsWith('--')) o.files.push(args[i]);
    else if (names.includes(args[i].slice(2)) && i + 1 < args.length) o[args[i].slice(2)] = args[++i];
    else throw new Wrong(`unknown or empty option ${args[i]}`);
  }
  return o;
}

function yesNo(o, name) {
  if (o[name] !== 'yes' && o[name] !== 'no') throw new Wrong(`--${name} needs yes or no`);
  return o[name] === 'yes';
}

function part(page, title) {
  const lines = page.split('\n');
  const at = lines.findIndex((l) => /^#{1,6} /.test(l) && l.replace(/^#+ /, '').trim().toLowerCase() === title.toLowerCase());
  if (at < 0) return '';
  const end = lines.findIndex((l, i) => i > at && /^#{1,6} /.test(l));
  return lines.slice(at + 1, end < 0 ? undefined : end).join('\n').trim();
}

function chiefsWord(o, found) {
  if (!o.level) return { ...found, programSaid: found.level };
  const level = Number(o.level);
  if (![1, 2, 3].includes(level)) throw new Wrong('--level needs 1, 2 or 3');
  if (level < found.level && !o.because?.trim()) throw new Wrong(`the program says level ${found.level}; to go lower, say why with --because`);
  return { ...found, level, programSaid: found.level, why: `${found.why}; set to ${level} by hand${o.because ? `: ${o.because.trim()}` : ''}` };
}

function missingOf(o, level, isNew) {
  if (level === 1) return { missing: [], page: '', reading: '' };
  const page = o.page ? readFileSync(o.page, 'utf8') : '';
  const reading = o.reading ? readFileSync(o.reading, 'utf8').trim() : '';
  const missing = [...(isNew ? [TRIED] : []), ...PARTS].filter((t) => !part(page, t)).map((t) => `the part "${t}" of the plan`);
  if (!reading || !o.reader) missing.push('the answer of another model that read the plan once (--reading <file> --reader <model>)');
  return { missing, page, reading };
}

function start() {
  const o = options(['lines', 'two-writers', 'loss', 'new', 'level', 'because', 'page', 'reading', 'reader']);
  if (!o.files.length) throw new Wrong('name the files you will change');
  if (!/^\d+$/.test(o.lines ?? '')) throw new Wrong('--lines needs a rough number of new lines');
  const twoWriters = yesNo(o, 'two-writers');
  const loss = yesNo(o, 'loss');
  const isNew = yesNo(o, 'new');
  const found = chiefsWord(o, planningLevel({ files: o.files.map((f) => [f, 0]), lines: Number(o.lines), twoWriters, loss }));
  const { missing, page, reading } = missingOf(o, found.level, isNew);
  console.log(`Level ${found.level}: ${found.why}.`);
  if (missing.length) {
    console.error(`Do not build yet. Missing:\n${missing.map((m) => `- ${m}`).join('\n')}\nWrite the plan as a file with these headings, at most a page, and run this again with --page.`);
    return NEEDS_PLAN;
  }
  mkdirSync(dir, { recursive: true });
  if (found.level > 1 || o.level) writeFileSync(out, `Planning level ${found.level}: ${found.why}.\n${page ? `\n${page.trim()}\n\n## Read once by ${o.reader}\n\n${reading}\n` : ''}`);
  save({ ticket, level: found.level, programSaid: found.programSaid, why: found.why, lines: Number(o.lines), twoWriters, loss, isNew, reader: o.reader });
  console.log('Go on and build.');
  return 0;
}

function check() {
  const o = options(['base']);
  const record = readRecord();
  let files;
  try {
    files = diffFiles(o.base ?? 'origin/HEAD');
  } catch {
    throw new Wrong(`git does not know ${o.base ?? 'origin/HEAD'} here; name the main branch with --base`);
  }
  const real = planningLevel({ files, twoWriters: record?.twoWriters, loss: record?.loss });
  console.log(`The change is level ${real.level}: ${real.why}.`);
  if (record && real.level <= Math.max(record.level, record.programSaid)) return 0;
  if (!record && real.level === 1) return 0;
  console.error(`${record ? `It was planned as level ${record.level}` : 'No plan is on record'}. Write the plan now with "himmelctl plan start" and give it to the reviewers with the change.`);
  return NEEDS_PLAN;
}

function started() {
  if (readRecord()) return 0;
  console.error(`${ticket} has no planning level yet. Before the first line of code: himmelctl plan start ${ticket} ... (himmelctl plan alone explains it).`);
  return NEEDS_PLAN;
}

function show() {
  console.log(JSON.stringify(readRecord()));
  return 0;
}

try {
  process.exitCode = { start, check, started, show }[verb]();
} catch (e) {
  console.error(`plan: ${e.message}`);
  process.exitCode = e instanceof Wrong ? 2 : 1;
}
