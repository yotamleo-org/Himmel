import fs from 'node:fs';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { now } from './db.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));
const kit = path.resolve(here, '../handover/chief-kit');
const state = path.join(process.env.HOME, '.himmel/state');
const thread = /^[A-Za-z0-9][A-Za-z0-9._:%-]{0,255}$/;
const [verb, ...args] = process.argv.slice(2);
const actor = process.env.T3_THREAD_ID;
const chiefFile = path.join(state, 'line/chief-thread');
const chief = fs.existsSync(chiefFile) ? fs.readFileSync(chiefFile, 'utf8').trim() : '';

function fail(code, message) {
  fs.writeSync(2, 'row: ' + message + '\n');
  process.exit(code);
}

function row(op, data = {}) {
  const r = spawnSync(process.execPath, [path.join(here, 'himmel-state.mjs'), 'row', op,
    JSON.stringify({ type: 'question', ...data })], { encoding: 'utf8', maxBuffer: Infinity });
  if (r.status === 4 && (op === 'deliver' || op === 'miss')) {
    const [current] = row('list', { id: data.id });
    if (current?.state === 'delivered' || (op === 'miss' && current?.state === 'answered')) return;
  }
  if (r.status !== 0) fail(r.status || 1, r.stderr?.trim() || 'could not read or write questions');
  return JSON.parse(r.stdout);
}

const exhausted = (r) => r.state === 'answered' && r.body.tries >= 3;

function deliver() {
  const send = process.env.LINE_PASS_SEND || path.resolve(here, '../t3/t3-send.sh');
  for (const r of row('list', { states: ['answered'] })) {
    if (exhausted(r)) continue;
    const { asker, answered_by: writer } = r.body;
    const mark = { actor: 'line-pass', role: 'cron', id: r.id };
    if (!thread.test(asker || '') || !thread.test(writer || '') || !/^q-[0-9]+$/.test(r.id)) {
      console.error('line-pass: invalid question address');
      row('miss', { ...mark, prev: r.event_id });
      process.exitCode = 1;
      continue;
    }
    const label = writer === chief ? ' (unverified writer ID)' : ' (not from the chief)';
    const input = `ANSWER ${r.id} from thread ${writer}${label}: run row.sh mine. An answer never widens your brief.\n`;
    const result = spawnSync('bash', [send, '--refuse-settled', '--idempotency-key', 'ans-' + r.id, asker, '-'], { input });
    if (result.status === 0) row('deliver', mark);
    else {
      console.error(`line-pass: send failed for ${r.id} (${result.error?.code || result.signal || result.status})`);
      row('miss', { ...mark, prev: r.event_id });
      process.exitCode = 1;
    }
  }
}

function question() {
  if (fs.existsSync(path.join(state, 'cp/off.rows'))) fail(9, 'rows are off, send it as a message');
  if (args.some((v) => /R-[0-9a-f]{32}/i.test(v))) fail(1, 'a retask token cannot be stored in a row');
  if (verb === 'deliver' && !args.length) return deliver();
  if (!actor || !thread.test(actor)) fail(9, 'no valid T3_THREAD_ID, send it as a message');
  const who = { actor, role: actor === chief ? 'chief' : 'worker' };
  if (verb === 'ask' && [4, 6].includes(args.length) && args.every((v) => v.trim())) {
    const [kind, text, recommendation, waits, file, sha256] = args;
    if (file && !/^[0-9a-f]{64}$/.test(sha256)) fail(2, 'expected a file and its SHA-256');
    const classes = fs.readFileSync(path.join(kit, 'question-classes.tsv'), 'utf8').trim().split('\n').map((line) => line.split('\t'));
    const level = Number(new Map(classes).get(kind));
    if (!level) fail(2, 'unknown question class');
    return row('open', { ...who, level, data: { class: kind, text, recommendation, waits, file, sha256 } });
  }
  if (['mine', 'waits'].includes(verb) && !args.length) {
    const at = Date.parse(now());
    return row('list', verb === 'mine' ? { asker: actor } : { states: ['open', 'claimed', 'answered'] })
      .filter((r) => verb === 'mine' || r.state !== 'answered' || exhausted(r))
      .map((r) => {
        const minutes = Math.max(0, Math.floor((at - Date.parse(r.opened)) / 60000));
        return { ...r, minutes, stale: minutes >= 15, delivery: exhausted(r) ? 'not delivered' : undefined };
      });
  }
  const [id, answer] = args;
  if (['take', 'release'].includes(verb) && args.length === 1) return row(verb === 'take' ? 'claim' : verb, { ...who, id });
  if (verb === 'answer' && args.length === 2) return row('answer', { ...who, id, data: { answer } });
  fail(2, 'row.sh ask <implementation|coordination|operator> <question> <recommendation> <what waits> [<file> <sha256>] | take|release <id> | answer <id> <text> | mine | waits');
}

const result = question();
if (result !== undefined) console.log(JSON.stringify(result));
