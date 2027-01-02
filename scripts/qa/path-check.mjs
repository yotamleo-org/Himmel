// Runs small models with TLC, then drives the path of every planted fault on the real code. A check.mjs beside the code calls it; path-check.sh starts it.
import fs from 'node:fs';
import path from 'node:path';
import assert from 'node:assert/strict';
import os from 'node:os';
import { spawn } from 'node:child_process';

export const TMP = process.env.HIMMEL_TMP_ROOT;
const LET_THROUGH = 3;
const ANSWERED = /No error has been found|is violated/;

export function run(cmd, args, cwd) {
  return new Promise((done) => {
    const p = spawn(cmd, args, { cwd, stdio: ['ignore', 'pipe', 'pipe'], timeout: 300000 });
    let out = '';
    for (const s of [p.stdout, p.stderr]) s.on('data', (d) => { out += d; });
    p.on('error', (e) => done({ code: null, out: String(e) }));
    p.on('close', (code) => done({ code, out }));
  });
}

export function cfgOf(here, name, { constant, good }, value) {
  const text = fs.readFileSync(path.join(here, `${name}.cfg`), 'utf8');
  const set = `${constant} = "${good}"`;
  assert.equal(text.split(set).length, 2, `${name}.cfg must hold ${set} once`);
  return text.replace(set, `${constant} = "${value}"`);
}

const KEYWORD = /^(CONSTANTS?|INIT|NEXT|SPECIFICATION|INVARIANTS?|PROPERTY|PROPERTIES|(ACTION_)?CONSTRAINTS?|SYMMETRY|VIEW|ALIAS|POSTCONDITION|CHECK_DEADLOCK)$/;

function rulesOf(cfg) {
  const rules = [];
  let here = false;
  for (const word of cfg.replace(/\(\*[\s\S]*?\*\)|\\\*.*/g, ' ').split(/\s+/).filter(Boolean)) {
    if (KEYWORD.test(word)) here = word.startsWith('INVARIANT');
    else if (here) rules.push(word);
  }
  return rules;
}

/** The actions TLC counted, with how often each was taken. */
function taken(out) {
  const count = {};
  for (const [, action, n] of out.matchAll(/^<(\w+) line .*>: \d+:(\d+)$/gm)) count[action] = Math.max(count[action] ?? 0, Number(n));
  return count;
}

async function tlc(here, name, model, value, ...more) {
  const dir = fs.mkdtempSync(path.join(TMP, 'tlc.'));
  fs.copyFileSync(path.join(here, `${name}.tla`), path.join(dir, `${name}.tla`));
  fs.writeFileSync(path.join(dir, `${name}.cfg`), cfgOf(here, name, model, value));
  const tmp = path.join(dir, 'tmp');
  fs.mkdirSync(tmp);
  const args = [`-Djava.io.tmpdir=${tmp}`, '-XX:+UseParallelGC', '-XX:ActiveProcessorCount=2', '-Xmx768m', '-cp', process.env.TLA2TOOLS, 'tlc2.TLC', '-workers', '1', '-metadir', path.join(dir, 'states'), ...more, `${name}.tla`];
  return (await run(process.env.JAVA, args, dir)).out;
}

function trace(out) {
  return out.split(/^State \d+: </m).slice(1).map((part) => {
    const [head, ...lines] = part.split('\n');
    const text = lines.slice(0, lines.findIndex((l) => l.trim() === '')).join(' ');
    const vars = {};
    for (const one of text.split(/(?:^|\s)\/\\ (?=\w+ = )/).filter((s) => s.trim())) {
      const at = one.indexOf(' = ');
      vars[one.slice(0, at)] = JSON.parse(one.slice(at + 3).replace(/[[\]{}]/g, (c) => ({ '[': '{', ']': '}', '{': '[', '}': ']' })[c])
        .replace(/(\w+) \|->/g, '"$1":').replace(/\bTRUE\b/g, 'true').replace(/\bFALSE\b/g, 'false'));
    }
    return { action: head.match(/^\w+/)[0], vars };
  });
}

function plant(name, fault, { code, copied }, file, edits) {
  const copy = path.join(TMP, `planted-${name}-${fault}`);
  for (const part of copied) fs.cpSync(path.join(code, part), path.join(copy, part), { recursive: true });
  let text = fs.readFileSync(path.join(copy, file), 'utf8');
  for (const [from, to, times] of edits) {
    assert.equal(text.split(from).length - 1, times, `${file} no longer holds ${JSON.stringify(from)} ${times} time(s): read the model against the code again`);
    text = text.replaceAll(from, to);
  }
  fs.writeFileSync(path.join(copy, file), text);
  return copy;
}

const drive = (name, code, file) => run(process.execPath, [process.argv[1], 'drive', name, code, file]);

function keeps({ here, models }, name) {
  return async ({ say, noAnswer }) => {
    const { faults, good } = models[name];
    const rules = rulesOf(cfgOf(here, name, models[name], good));
    const idle = rules.filter((r) => !Object.values(faults).some(([rule]) => rule === r));
    say(rules.length > 0 && idle.length === 0, `${name}: every rule has a planted fault that breaks it`, `without one: ${idle.join(' ') || 'the model has no rule'}`);
    const out = await tlc(here, name, models[name], good, '-coverage', '1');
    if (!ANSWERED.test(out)) return noAnswer(`${name}: TLC ended without a result`, out);
    if (!say(/No error has been found/.test(out), `${name}: the model of the code as it is keeps every rule (${out.match(/\d+ distinct states found/g)?.at(-1) ?? 'no count'})`, out.slice(-4000))) return;
    const steps = Object.entries(taken(out));
    if (steps.length === 0) return noAnswer(`${name}: TLC did not count the steps`, out);
    const dead = steps.filter(([, n]) => n === 0).map(([action]) => action);
    say(dead.length === 0, `${name}: every step of the model happens`, `never: ${dead.join(' ')}`);
  };
}

function breaks(set, name, fault) {
  return async ({ say, note, old, noAnswer }) => {
    const model = set.models[name];
    const [rule, ...edits] = model.faults[fault];
    const out = await tlc(set.here, name, model, fault);
    if (!ANSWERED.test(out)) return noAnswer(`${name}, fault "${fault}": TLC ended without a result`, out);
    if (!say(out.includes(`Invariant ${rule} is violated`), `${name}, fault "${fault}": the model breaks ${rule}`, out.slice(-4000))) return;
    const steps = trace(out);
    note(`     path: ${steps.slice(1).map((s) => s.action).join(', ')}`);
    const file = path.join(TMP, `${name}-${fault}.json`);
    fs.writeFileSync(file, JSON.stringify(steps));
    const real = await drive(name, set.code, file);
    say(real.code === 0, `${name}, fault "${fault}": the real code stops that path`, real.out);
    let copy;
    try { copy = plant(name, fault, set, model.file, edits); } catch (e) {
      if (e.code !== 'ERR_ASSERTION') throw e;
      return old(`OLD - ${name}, fault "${fault}": ${e.message}`);
    }
    const planted = await drive(name, copy, file);
    if (![0, LET_THROUGH].includes(planted.code)) return noAnswer(`${name}, fault "${fault}": the planted copy did not run to the end of the path`, planted.out);
    say(planted.code === LET_THROUGH, `${name}, fault "${fault}": planted in the real code, it lets the path through`, planted.out);
  };
}

/** here: the folder of the models. code: the folder of the real code, copied: what a planted copy needs of it. A model's drive(code, steps) answers true when the code stopped the last step. */
export async function pathCheck({ here, code, copied, models, more = [] }) {
  if (process.argv[2] === 'drive') {
    const [name, from, file] = process.argv.slice(3);
    process.exit(await models[name].drive(from, JSON.parse(fs.readFileSync(file, 'utf8'))) ? 0 : LET_THROUGH);
  }
  const set = { here, code, copied, models };
  const jobs = Object.keys(models).flatMap((name) => [keeps(set, name), ...Object.keys(models[name].faults).map((fault) => breaks(set, name, fault))]);
  jobs.push(...more);
  let bad = 0;
  let unchecked = 0;
  let moved = 0;
  await Promise.all(Array.from({ length: Math.max(1, Math.min(4, os.availableParallelism() - 1)) }, async () => {
    for (let job = jobs.shift(); job; job = jobs.shift()) {
      const lines = [];
      await job({
        say(ok, text, detail) {
          if (!ok) bad++;
          lines.push(`${ok ? 'ok' : 'FAIL'} - ${text}`, ...(ok ? [] : [detail]));
          return ok;
        },
        note: (text) => lines.push(text),
        old(text) { moved++; lines.push(text); },
        noAnswer(text, out) { unchecked++; lines.push(`NO ANSWER - ${text}`, out.slice(-4000)); },
      });
      console.log(lines.join('\n'));
    }
  }));
  process.exit(bad ? 1 : moved ? 4 : unchecked ? 3 : 0);
}
