// Runs the two models with TLC, then drives the path of every planted fault on the real code. Started by check.sh.
import fs from 'node:fs';
import path from 'node:path';
import assert from 'node:assert/strict';
import os from 'node:os';
import { spawn } from 'node:child_process';
import { fileURLToPath, pathToFileURL } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const TMP = process.env.HIMMEL_TMP_ROOT;
const BASE = Date.parse('2026-12-01T00:00:00Z');
const CLAIM_MS = 20 * 60 * 1000;
const LET_THROUGH = 3;
const ANSWERED = /No error has been found|is violated/;
const HELD = '      if (held) refuse(`held by ${cur.owner} until ${cur.claim_until}`);\n';

const MODELS = {
  WorkList: { constant: 'Fault', good: 'none', file: 'db.mjs', drive: driveList, faults: {
    claim: ['HolderKeeps', [`${HELD}      change('row.claim'`, "      change('row.claim'", 1]],
    release: ['HolderKeeps', [`${HELD}      change('row.set', 'open')`, "      change('row.set', 'open')", 1]],
    answer: ['HolderKeeps', [`${HELD}      if (!data.answer)`, '      if (!data.answer)', 1], [`${HELD}      change('row.set', 'answered'`, "      change('row.set', 'answered'", 1]],
    again: ['FirstAnswerStays', ['        refuse(`already ${cur.state} by ${old.answered_by}`);\n', '', 1]],
    version: ['NamedVersion', ['if (prev !== undefined && prev !== cur.event_id) refuse', 'if (false) refuse', 1]],
    forever: ['ComesFree', [' && Date.parse(cur.claim_until) > Date.parse(now())', '', 1]],
  } },
  DbStateIngest: { constant: 'Guard', good: 'window', file: 'ingest.mjs', drive: driveIngest, faults: {
    none: ['NoStaleIngest', ['newest.lo <= win.hi', 'false', 1], ['win && e.lo <= win.hi', 'false', 1], ['e.lo > repoWin.hi', 'true', 2]],
    lo: ['NoStaleIngest', ['SELECT hi FROM scope_obs', 'SELECT lo AS hi FROM scope_obs', 3]],
    ge: ['NoStaleIngest', ['.lo <= win.hi', '.lo < win.hi', 2], ['e.lo > repoWin.hi', 'e.lo >= repoWin.hi', 2]],
  } },
};

if (process.argv[2] === 'drive') {
  const [name, state, file] = process.argv.slice(3);
  process.exit(await MODELS[name].drive(state, JSON.parse(fs.readFileSync(file, 'utf8'))) ? 0 : LET_THROUGH);
}

const jobs = Object.keys(MODELS).flatMap((name) => [keeps(name), ...Object.keys(MODELS[name].faults).map((fault) => breaks(name, fault))]);
jobs.push(chart);
let bad = 0;
let unchecked = 0;
await Promise.all(Array.from({ length: Math.max(1, Math.min(4, os.availableParallelism() - 1)) }, async () => {
  for (let job = jobs.shift(); job; job = jobs.shift()) {
    const lines = [];
    await job((ok, text, detail) => {
      if (!ok) bad++;
      lines.push(`${ok ? 'ok' : 'FAIL'} - ${text}`, ...(ok ? [] : [detail]));
      return ok;
    }, lines);
    console.log(lines.join('\n'));
  }
}));
process.exit(bad ? 1 : unchecked ? 3 : 0);

function noAnswer(lines, text, out) {
  unchecked++;
  lines.push(`NO ANSWER - ${text}`, out.slice(-4000));
}

function keeps(name) {
  return async (say, lines) => {
    const out = await tlc(name, MODELS[name].good);
    if (!ANSWERED.test(out)) return noAnswer(lines, `${name}: TLC ended without a result`, out);
    say(/No error has been found/.test(out), `${name}: the model of the code as it is keeps every rule (${out.match(/\d+ distinct states found/g)?.at(-1) ?? 'no count'})`, out.slice(-4000));
  };
}

function breaks(name, fault) {
  return async (say, lines) => {
    const { file: source, faults: { [fault]: [rule, ...edits] } } = MODELS[name];
    const out = await tlc(name, fault);
    if (!ANSWERED.test(out)) return noAnswer(lines, `${name}, fault "${fault}": TLC ended without a result`, out);
    if (!say(out.includes(`Invariant ${rule} is violated`), `${name}, fault "${fault}": the model breaks ${rule}`, out.slice(-4000))) return;
    const steps = trace(out);
    lines.push(`     path: ${steps.slice(1).map((s) => s.action).join(', ')}`);
    const file = path.join(TMP, `${name}-${fault}.json`);
    fs.writeFileSync(file, JSON.stringify(steps));
    const real = await drive(name, path.dirname(HERE), file);
    say(real.code === 0, `${name}, fault "${fault}": the real code stops that path`, real.out);
    let copy;
    try { copy = plant(name, fault, source, edits); } catch (e) {
      if (e.code !== 'ERR_ASSERTION') throw e;
      unchecked++;
      lines.push(`OLD - ${name}, fault "${fault}": ${e.message}`);
      return;
    }
    const planted = await drive(name, copy, file);
    say(planted.code === LET_THROUGH, `${name}, fault "${fault}": planted in the real code, it lets the path through`, planted.out);
  };
}

function run(cmd, args, cwd) {
  return new Promise((done) => {
    const p = spawn(cmd, args, { cwd, stdio: ['ignore', 'pipe', 'pipe'], timeout: 300000 });
    let out = '';
    for (const s of [p.stdout, p.stderr]) s.on('data', (d) => { out += d; });
    p.on('error', (e) => done({ code: null, out: String(e) }));
    p.on('close', (code) => done({ code, out }));
  });
}

function cfgOf(name, value) {
  const { constant, good } = MODELS[name];
  const text = fs.readFileSync(path.join(HERE, `${name}.cfg`), 'utf8');
  const set = `${constant} = "${good}"`;
  assert.equal(text.split(set).length, 2, `${name}.cfg must hold ${set} once`);
  return text.replace(set, `${constant} = "${value}"`);
}

async function tlc(name, value) {
  const dir = fs.mkdtempSync(path.join(TMP, 'tlc.'));
  fs.copyFileSync(path.join(HERE, `${name}.tla`), path.join(dir, `${name}.tla`));
  fs.writeFileSync(path.join(dir, `${name}.cfg`), cfgOf(name, value));
  const tmp = path.join(dir, 'tmp');
  fs.mkdirSync(tmp);
  const args = [`-Djava.io.tmpdir=${tmp}`, '-XX:+UseParallelGC', '-XX:ActiveProcessorCount=2', '-Xmx768m', '-cp', process.env.TLA2TOOLS, 'tlc2.TLC', '-workers', '1', '-metadir', path.join(dir, 'states'), `${name}.tla`];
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

function drive(name, state, file) {
  return run(process.execPath, [fileURLToPath(import.meta.url), 'drive', name, state, file]);
}

function plant(name, fault, file, edits) {
  const copy = path.join(TMP, `planted-${name}-${fault}`);
  fs.cpSync(path.dirname(HERE), copy, { recursive: true });
  let text = fs.readFileSync(path.join(copy, file), 'utf8');
  for (const [from, to, times] of edits) {
    assert.equal(text.split(from).length - 1, times, `${file} no longer holds ${JSON.stringify(from)} ${times} time(s): read the model against the code again`);
    text = text.replaceAll(from, to);
  }
  fs.writeFileSync(path.join(copy, file), text);
  return copy;
}

async function chart(say, lines) {
  const dir = fs.mkdtempSync(path.join(TMP, 'chart.'));
  fs.copyFileSync(path.join(HERE, 'WorkList.tla'), path.join(dir, 'WorkList.tla'));
  fs.writeFileSync(path.join(dir, 'WorkList.cfg'), `${cfgOf('WorkList', 'none')}VIEW ChartView\n`);
  const tool = path.join(HERE, '../../../marketplace/plugins/pstack/skills/statechart/scripts/statechart');
  const { out } = await run(tool, [path.join(dir, 'WorkList.tla'), '--view', path.join(HERE, 'WorkList.view.mjs'), '--out', path.join(dir, 'out')]);
  const drawn = path.join(dir, 'out/chart.mmd');
  if (!fs.existsSync(drawn)) return noAnswer(lines, 'the statechart is not drawn', out);
  const text = fs.readFileSync(drawn, 'utf8');
  const kept = path.join(HERE, 'WorkList.mmd');
  say(fs.existsSync(kept) && fs.readFileSync(kept, 'utf8') === text, 'WorkList.mmd is the drawing of this model', `the new WorkList.mmd:\n${text}`);
}

async function world(state) {
  const root = fs.mkdtempSync(path.join(TMP, 'world.'));
  const home = path.join(root, 'home');
  fs.mkdirSync(home, { mode: 0o700 });
  process.env.HOME = home;
  process.env.HIMMEL_STATE_DB_DIR = path.join(root, 'db');
  const at = (ms) => { process.env.HIMMEL_STATE_NOW = new Date(ms).toISOString(); };
  at(BASE);
  const D = await import(pathToFileURL(path.join(state, 'db.mjs')).href);
  const R = D.resolveRoot({ create: true });
  const db = D.openWriter(R.dbPath, { create: true });
  D.migrate(db);
  D.transact(db, (tx) => tx.append({ actor: 'model', actor_role: 'system', trust: 'system', kind: 'state.enable', subject: 'state', body: { generation: 1, scopes: [] } }), { lifecycle: true });
  return { D, R, db, at };
}

async function driveList(state, steps) {
  const { D, db, at } = await world(state);
  const read = {};
  let id;
  const real = () => D.listRows(db, { id })[0];
  const write = (op, by, named, data) => {
    const out = D.writeRow(db, op, { actor: by, role: by === 'line' ? 'cron' : 'worker', id, data, ...(named ? { prev: read[by] } : {}), ...(op === 'open' ? { type: 'question', level: 1 } : {}) }, { check() {} });
    id ??= out.id;
  };
  const step = (i) => {
    const { action, vars: { row, clock, seen, last } } = steps[i];
    if (action === 'Tick') at(BASE + clock * CLAIM_MS);
    else if (action === 'Read') read[Object.keys(seen).find((r) => seen[r] !== steps[i - 1].vars.seen[r])] = real().event_id;
    else write(action.toLowerCase(), last.by, last.named, { Open: { text: 'which port?' }, Answer: { answer: `from ${last.by}` } }[action]);
    if (row.state === 'none') return;
    const r = real();
    assert.deepEqual([r.state, r.owner, r.claim_until, r.body.answer ?? null],
      [row.state, row.owner === 'none' ? null : row.owner, row.until ? new Date(BASE + row.until * CLAIM_MS).toISOString() : null, row.answer === 'none' ? null : `from ${row.answer}`],
      `after step ${i} (${action}) the real row is not the model's`);
  };
  const end = steps.length - 1;
  for (let i = 1; i < end; i++) step(i);
  const { action, vars } = steps[end];
  const before = JSON.stringify(real());
  try {
    step(end);
    if (action !== 'Tick') return false;
    write('claim', ['a', 'b'].find((a) => a !== vars.row.owner), 0);
    return true;
  } catch (e) {
    if (e.code !== 'row-conflict') throw e;
    assert.equal(JSON.stringify(real()), before, 'a refused write changed the row');
    return action !== 'Tick';
  }
}

async function driveIngest(state, steps) {
  const { D, R, db, at } = await world(state);
  const load = (f) => import(pathToFileURL(path.join(state, f)).href);
  const I = await load('ingest.mjs'), S = await load('shadow.mjs');
  const iso = new Date(BASE).toISOString();
  D.transact(db, (tx) => tx.cache("INSERT INTO cache_meta(key,value) VALUES ('epoch',?)", [iso]), { lifecycle: true });
  const ms = (tick) => BASE + tick * 60000;
  const number = { p1: 1, p2: 2 };
  const numbers = (set) => Object.keys(number).filter((p) => set[p]).map((p) => number[p]);
  const open = () => db.prepare("SELECT number FROM prs WHERE gh_state='open' ORDER BY number").all().map((r) => r.number);
  const put = (e, n) => {
    const obs = `1-${ms(e.lo)}-${n}-0000000${n}`;
    const dir = path.join(R.root, 'spool', `1-${obs}.obs`);
    const prs = numbers(e.snap);
    fs.mkdirSync(dir, { mode: 0o700 });
    const files = { owner_keys: '', cloud_keys: '', tick_unowned: '', 'queue.line': '',
      'prs.tsv': prs.map((p) => `${[p, `acme-${p}`, 'false', 'human', 'false', iso, '0', 'a'.repeat(40), iso, ''].join('\t')}\n`).join(''),
      'meta.json': JSON.stringify({ generation: 1, obs, lo: ms(e.lo), hi: ms(e.hi), boot: 'b0', mono0: e.lo * 6000, mono1: e.hi * 6000, mono2: e.hi * 6000, elapsed: 1,
        repo_id: 'o/n', repo_dir: R.root, read_ok: 1, limit: 200, rows: prs.length, grace: 15, doc: '', doc_read: 'none' }) };
    for (const [f, text] of Object.entries(files)) fs.writeFileSync(path.join(dir, f), text, { mode: 0o600 });
  };
  let n = 0, stopped;
  for (const [i, { action, vars }] of steps.entries()) {
    if (action !== 'Ingest') continue;
    const left = vars.spool.map((e) => JSON.stringify(e));
    const before = open();
    put(steps[i - 1].vars.spool.find((e) => !left.includes(JSON.stringify(e))), ++n);
    at(ms(vars.clock + 1));
    const out = I.run({ db, root: R.root, assess: S.makeAssess(db) });
    assert.equal(out.outcome, 'complete');
    stopped = out.discarded.stale === 1 && JSON.stringify(open()) === JSON.stringify(before);
    if (!stopped) assert.deepEqual(open(), numbers(vars.dbOpen), 'the real database does not show what the model shows');
    assert.ok(i === steps.length - 1 || !stopped, `the real ingester refused step ${i}, which the model takes`);
  }
  assert.notEqual(stopped, undefined, 'the path holds no Ingest step');
  return stopped;
}
