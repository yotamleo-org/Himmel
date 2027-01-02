// The two models of the state database, and how their paths are driven on the real code. Started by check.sh, run by scripts/qa/path-check.mjs.
import fs from 'node:fs';
import path from 'node:path';
import assert from 'node:assert/strict';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { TMP, cfgOf, pathCheck, run } from '../../qa/path-check.mjs';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const BASE = Date.parse('2026-12-01T00:00:00Z');
const CLAIM_MS = 20 * 60 * 1000;
const HELD = '      if (held) refuse(`held by ${cur.owner} until ${cur.claim_until}`);\n';

const MODELS = {
  WorkList: { constant: 'Fault', good: 'none', file: 'state/db.mjs', drive: driveList, faults: {
    claim: ['HolderKeeps', [`${HELD}      change('row.claim'`, "      change('row.claim'", 1]],
    release: ['HolderKeeps', [`${HELD}      change('row.set', 'open')`, "      change('row.set', 'open')", 1]],
    answer: ['HolderKeeps', [`${HELD}      if (!data.answer)`, '      if (!data.answer)', 1], [`${HELD}      change('row.set', 'answered'`, "      change('row.set', 'answered'", 1]],
    again: ['FirstAnswerStays', ['        refuse(`already ${cur.state} by ${old.answered_by}`);\n', '', 1]],
    version: ['NamedVersion', ['if (prev !== undefined && prev !== cur.event_id) refuse', 'if (false) refuse', 1]],
    forever: ['ComesFree', [' && Date.parse(cur.claim_until) > Date.parse(now())', '', 1]],
  } },
  DbStateIngest: { constant: 'Guard', good: 'window', file: 'state/ingest.mjs', drive: driveIngest, faults: {
    none: ['NoStaleIngest', ['newest.lo <= win.hi', 'false', 1], ['win && e.lo <= win.hi', 'false', 1], ['e.lo > repoWin.hi', 'true', 2]],
    lo: ['NoStaleIngest', ['SELECT hi FROM scope_obs', 'SELECT lo AS hi FROM scope_obs', 3]],
    ge: ['NoStaleIngest', ['.lo <= win.hi', '.lo < win.hi', 2], ['e.lo > repoWin.hi', 'e.lo >= repoWin.hi', 2]],
  } },
};

await pathCheck({ here: HERE, code: path.resolve(HERE, '../..'), copied: ['lib', 'state'], models: MODELS, more: [chart] });

async function chart({ say, noAnswer }) {
  const dir = fs.mkdtempSync(path.join(TMP, 'chart.'));
  fs.copyFileSync(path.join(HERE, 'WorkList.tla'), path.join(dir, 'WorkList.tla'));
  fs.writeFileSync(path.join(dir, 'WorkList.cfg'), `${cfgOf(HERE, 'WorkList', MODELS.WorkList, 'none')}VIEW ChartView\n`);
  const tool = path.join(HERE, '../../../marketplace/plugins/pstack/skills/statechart/scripts/statechart');
  const { out } = await run(tool, [path.join(dir, 'WorkList.tla'), '--view', path.join(HERE, 'WorkList.view.mjs'), '--out', path.join(dir, 'out')]);
  const drawn = path.join(dir, 'out/chart.mmd');
  if (!fs.existsSync(drawn)) return noAnswer('the statechart is not drawn', out);
  const text = fs.readFileSync(drawn, 'utf8');
  const kept = path.join(HERE, 'WorkList.mmd');
  say(fs.existsSync(kept) && fs.readFileSync(kept, 'utf8') === text, 'WorkList.mmd is the drawing of this model', `the new WorkList.mmd:\n${text}`);
}

async function world(scripts) {
  const root = fs.mkdtempSync(path.join(TMP, 'world.'));
  const home = path.join(root, 'home');
  fs.mkdirSync(home, { mode: 0o700 });
  process.env.HOME = home;
  process.env.HIMMEL_STATE_DB_DIR = path.join(root, 'db');
  const at = (ms) => { process.env.HIMMEL_STATE_NOW = new Date(ms).toISOString(); };
  at(BASE);
  const D = await import(pathToFileURL(path.join(scripts, 'state/db.mjs')).href);
  const R = D.resolveRoot({ create: true });
  const db = D.openWriter(R.dbPath, { create: true });
  D.migrate(db);
  D.transact(db, (tx) => tx.append({ actor: 'model', actor_role: 'system', trust: 'system', kind: 'state.enable', subject: 'state', body: { generation: 1, scopes: [] } }), { lifecycle: true });
  return { D, R, db, at };
}

async function driveList(scripts, steps) {
  const { D, db, at } = await world(scripts);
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

async function driveIngest(scripts, steps) {
  const { D, R, db, at } = await world(scripts);
  const load = (f) => import(pathToFileURL(path.join(scripts, 'state', f)).href);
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
    const files = { owner_keys: '', tick_unowned: '', 'queue.line': '',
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
