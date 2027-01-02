// minerva.mjs: the part of minerva.sh that reads arguments, judges the plan page and keeps the record.
import { execFileSync } from 'node:child_process';
import { appendFileSync, mkdirSync, readFileSync, renameSync, writeFileSync } from 'node:fs';
import { join, posix } from 'node:path';
import { clearance } from './clearance.mjs';
import { newPartIn, newPartNamed } from './fits.mjs';
import { diffFiles, workLevel } from './level.mjs';
import { limitsOf, questionsOf } from './questions.mjs';

const STOPS = 'What could stop it later';
const PARTS = ['What and where', 'Who else writes or reads it', 'What is already there, and a stop half way', 'What we accept as not solved', 'The chart', STOPS];
const RESTS = 'What this rests on';
const GROUND = /^(seen|read)(\s*[:,]|\s)\s*.*[\p{L}\p{N}]/isu;
const GUESS = /^(assum|guess)/i;
const TRIED = 'What the try showed';
const MODEL = 'The model of the two that meet';
const NEEDS_PLAN = 3;

const [verb, dir, ticket, out, ...args] = process.argv.slice(2);
const { questions, onlyWhen, wrong: wrongQuestions } = questionsOf(process.env.HIMMEL_MINERVA_QUESTIONS);
const { limits, wrong: wrongLines } = limitsOf(process.env.HIMMEL_MINERVA_LINES);
const file = join(dir ?? '', `${encodeURIComponent(ticket)}.json`);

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
  appendFileSync(join(dir, 'log.jsonl'), `${JSON.stringify({ at: new Date().toISOString(), verb, ticket, level: record.level, why: record.why, answers: record.answers, missing: record.missing?.length ?? 0, reader: record.reader ?? null })}\n`);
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

function answerTo(q, o) {
  const given = o[q.name]?.trim() ?? '';
  const word = /^[a-z]+/i.exec(given)?.[0].toLowerCase();
  if (!q.answers.includes(word)) throw new Wrong(`--${q.name} needs ${q.answers.join(' or ')}: ${q.words}`);
  const ground = q.answers.includes('assumed') ? given : given.slice(word.length).replace(/^[\s,;:.-]+/, '');
  if (!GROUND.test(ground) && !GUESS.test(ground)) throw new Wrong(`--${q.name}: say in the same field what "${word}" rests on, with the place, like "${q.answers.includes('assumed') ? '' : `${word}, `}read: src/save.js:12" or "${q.answers.includes('assumed') ? '' : `${word}, `}seen: npm test, 2 red"`);
  return { word, ground };
}

function said(o, name, what) {
  if (!o[name]?.trim()) throw new Wrong(`--${name} needs ${what}`);
  return o[name].trim();
}

const read = (program, ...a) => execFileSync(program, a, { encoding: 'utf8', timeout: 30000, maxBuffer: 1 << 28, stdio: ['ignore', 'pipe', 'ignore'] });

function openChangesOn(files) {
  try {
    const own = read('git', 'branch', '--show-current').trim();
    const open = JSON.parse(read(process.env.GH_CMD || 'gh', 'pr', 'list', '--state', 'open', '--limit', '100', '--json', 'number,title,headRefName,files'));
    return open.filter((c) => c.headRefName !== own && c.files.some((f) => files.includes(f.path)));
  } catch {
    return null;
  }
}

function part(page, title) {
  const lines = page.split('\n');
  const at = lines.findIndex((l) => /^#{1,6} /.test(l) && l.replace(/^#+ /, '').trim().toLowerCase() === title.toLowerCase());
  if (at < 0) return '';
  const deep = lines[at].indexOf(' ');
  const end = lines.findIndex((l, i) => i > at && /^#{1,6} /.test(l) && l.indexOf(' ') <= deep);
  return lines.slice(at + 1, end < 0 ? undefined : end).join('\n').trim();
}

function chiefsWord(o, found, before) {
  const raised = before?.raisedTo ?? 0;
  const floor = Math.max(found.level, raised);
  const level = o.level ? Number(o.level) : floor;
  if (![1, 2, 3].includes(level)) throw new Wrong('--level needs 1, 2 or 3');
  if (level < floor && !o.because?.trim()) throw new Wrong(`${raised > found.level ? 'somebody set' : 'the program says'} level ${floor}; to go lower, say why with --because`);
  const byHand = level === found.level ? undefined : level;
  const raisedTo = level > found.level ? level : level < floor ? undefined : raised || undefined;
  return { ...found, level, programSaid: found.level, raisedTo, why: `${found.why}${byHand ? `; set to ${level} by hand` : ''}${o.because ? `: ${o.because.trim()}` : ''}` };
}

function missingOf(o, level, extra) {
  if (level === 1) return { missing: [], page: '', reading: '' };
  const page = o.page ? readFileSync(o.page, 'utf8') : '';
  const reading = o.reading ? readFileSync(o.reading, 'utf8').trim() : '';
  const missing = [...extra, ...PARTS, RESTS].filter((t) => !part(page, t)).map((t) => `the part "${t}" of the plan`);
  const claims = part(page, RESTS).split('\n').filter((l) => l.trim());
  for (const l of claims) if (!/\b(seen|read): *\S/i.test(l)) missing.push(`under "${RESTS}", look it up or try it, then write "seen: <what>" or "read: <place>": ${l.trim()}`);
  const open = openChangesOn(o.files);
  if (!open) console.log('GitHub gave no list of the open changes: look yourself whether one touches the same files.');
  for (const c of open ?? []) {
    if (!part(page, STOPS).match(/#\d+/g)?.includes(`#${c.number}`)) missing.push(`under "${STOPS}": the open change #${c.number} (${c.title}) touches the same files; who goes first?`);
  }
  if (!reading || !o.reader) missing.push('the answer of another model that read the plan once (--reading <file> --reader <model>)');
  return { missing, page, reading };
}

const stillOpen = (kind, inWords) => (kind ? onlyWhen.filter((q) => (q.only ?? kind) === kind && !inWords?.[q.name]) : []);
const needed = (list) => list.map((q) => `- --${q.name} "...": ${q.words}${q.help && ` (${q.help})`}`).join('\n');

function raisedBy(answers) {
  return questions.filter((q) => answers[q.name] === q.alarm && q.does.startsWith('level')).map((q) => [Number(q.does.slice(5)), q.words]);
}

function start() {
  const o = options(['lines', ...[...questions, ...onlyWhen].map((q) => q.name), 'check', 'today', 'docs', 'level', 'because', 'page', 'reading', 'reader']);
  if (!o.files.length) throw new Wrong('name the files you will change');
  const here = read('git', 'rev-parse', '--show-prefix').trim();
  o.files = o.files.map((f) => posix.join(here, f));
  if (!/^\d+$/.test(o.lines ?? '')) throw new Wrong('--lines needs a rough number of new lines');
  const given = questions.map((q) => [q, answerTo(q, o)]);
  const answers = Object.fromEntries(given.map(([q, a]) => [q.name, a.word]));
  const grounds = Object.fromEntries(given.map(([q, a]) => [q.name, a.ground]));
  const shown = {
    check: said(o, 'check', 'how one sees, from end to end, that it does what the ticket asks'),
    today: said(o, 'today', 'what that check shows now, before the change'),
    docs: said(o, 'docs', 'the page for users that changes with it, or half a sentence why none does'),
  };
  const before = readRecord();
  const inWords = { ...before?.inWords, ...Object.fromEntries(onlyWhen.filter((q) => o[q.name]?.trim()).map((q) => [q.name, o[q.name].trim()])) };
  const open = stillOpen(newPartNamed(o.files), inWords);
  if (open.length) throw new Wrong(`this ticket adds a part of its own, so answer these too, in words:\n${needed(open)}`);
  const alarms = (does) => questions.filter((q) => q.does === does && answers[q.name] === q.alarm);
  const stops = alarms('stop');
  const guessed = questions.filter((q) => GUESS.test(grounds[q.name]) && !stops.includes(q));
  if (stops.length || guessed.length) {
    for (const q of stops) console.error(`Do not build yet: "${q.words}" is answered with "${q.alarm}".`);
    for (const q of guessed) console.error(`Do not build yet: the answer to "${q.words}" is a guess.`);
    console.error('Settle that first: read the code, or try the smallest version that runs in a scratch folder. Then run this again.');
    return NEEDS_PLAN;
  }
  const found = chiefsWord(o, workLevel({ files: o.files.map((f) => [f, 0]), lines: Number(o.lines), raised: raisedBy(answers), limits }), before);
  const { missing, page, reading } = missingOf(o, found.level, [...(alarms('try').length ? [TRIED] : []), ...(answers['same-time'] === 'yes' ? [MODEL] : [])]);
  const record = { ticket, level: found.level, programSaid: found.programSaid, raisedTo: found.raisedTo, why: found.why, lines: Number(o.lines), answers, grounds, inWords, ...shown, reader: o.reader };
  mkdirSync(dir, { recursive: true });
  console.log(`Level ${found.level}: ${found.why}.`);
  const asked = clearance(o.files, read('git', 'rev-parse', '--show-toplevel').trim());
  if (asked.length) console.log(`Before the upload this change will need:\n${asked.map((c) => `- ${c.what} (${c.why}): ${c.doNow}`).join('\n')}`);
  if (missing.length) {
    console.error(`Do not build yet. Missing:\n${missing.map((m) => `- ${m}`).join('\n')}\nWrite the plan as a file with these headings, at most a page, and run this again with --page.`);
    save({ ...record, missing });
    return NEEDS_PLAN;
  }
  const plan = page ? `\n${page.trim()}\n\n## Read once by ${o.reader}\n\n${reading}\n` : '';
  writeFileSync(out, `Level ${found.level}: ${found.why}.\n\nThe check: ${shown.check}\nToday it shows: ${shown.today}\nDocs: ${shown.docs}\n${questions.map((q) => `${q.words} ${q.answers.includes('assumed') ? '' : `${answers[q.name]}, `}${grounds[q.name]}\n`).join('')}${onlyWhen.filter((q) => inWords[q.name]).map((q) => `${q.words} ${inWords[q.name]}\n`).join('')}${plan}`);
  save({ ...record, missing: ['the note on the ticket'] });
  return 0;
}

function written() {
  const { missing, ...record } = readRecord();
  save(record);
  console.log('Go on and build.');
  return 0;
}

function check() {
  const o = options(['base']);
  const record = readRecord();
  let files;
  let open;
  try {
    files = diffFiles(o.base ?? 'origin/HEAD');
    open = stillOpen(newPartIn(o.base ?? 'origin/HEAD'), record?.inWords);
  } catch {
    throw new Wrong(`git does not know ${o.base ?? 'origin/HEAD'} here; name the main branch with --base`);
  }
  const real = workLevel({ files, raised: raisedBy(record?.answers ?? {}), limits });
  console.log(`The change is level ${real.level}: ${real.why}.`);
  if (open.length) {
    console.error(`The finished change adds a part of its own. Run "himmelctl minerva start" once more with:\n${needed(open)}`);
    return NEEDS_PLAN;
  }
  if (record && !record.missing && real.level <= Math.max(record.level, record.programSaid)) return 0;
  if (!record && real.level === 1) return 0;
  console.error(`${record ? `It was planned as level ${record.level}` : 'No plan is on record'}. Write the plan now with "himmelctl minerva start" and give it to the reviewers with the change.`);
  return NEEDS_PLAN;
}

function started() {
  const record = readRecord();
  if (record && !record.missing) return 0;
  console.error(`${ticket} has ${record ? `level ${record.level} and no finished plan` : 'no level'} yet. Before the first line of code: himmelctl minerva start ${ticket} ... (himmelctl minerva alone explains it).`);
  return NEEDS_PLAN;
}

function ask() {
  const list = questions.map((q) => `  --${q.name} "${q.answers.includes('assumed') ? '<seen or read>: <place>' : `${q.answers.join('|')}, <seen or read>: <place>`}"\n      ${q.words}${q.help ? `\n      (${q.help})` : ''}`);
  console.log(`The questions. Each answer says what it rests on: a file with its line, a command and what it showed, a page. A guess does not start; look it up or try it first:\n${list.join('\n')}`);
  if (onlyWhen.length) console.log(`Asked only when it fits, answered in words (a program decides it from the new files):\n${needed(onlyWhen)}`);
  return 0;
}

function show() {
  console.log(JSON.stringify(readRecord()));
  return 0;
}

try {
  for (const w of wrongQuestions) console.error(`minerva: HIMMEL_MINERVA_QUESTIONS: ${w}. It is left out.`);
  for (const w of wrongLines) console.error(`minerva: HIMMEL_MINERVA_LINES: ${w}. The numbers Himmel starts with count.`);
  process.exitCode = { ask, start, written, check, started, show }[verb]();
} catch (e) {
  console.error(`minerva: ${e.message}`);
  process.exitCode = e instanceof Wrong ? 2 : 1;
}
