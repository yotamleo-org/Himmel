// The model of the queue lock, and how its paths are driven on the real queue-lock.sh: several real programs, each held between two steps by step.sh.
// bash scripts/qa/path-check.sh scripts/handover/queue-lock-model/check.mjs
import fs from 'node:fs';
import path from 'node:path';
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { setTimeout as sleep } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';
import { TMP, pathCheck } from '../../qa/path-check.mjs';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const LOCK = 'handover/queue-lock.sh';
const REMOVE = '_ql_with_queue_mutation bounded _ql_takeover_remove_if_unchanged "$lockdir" "$o_raw" "$o_gen" "$rtoken"';

const MODELS = {
  QueueLock: { constant: 'Fault', good: 'none', file: LOCK, drive, faults: {
    beat: ['RecordFits', ['if [ "$#" -ge 7 ] &&', 'if false &&', 1], ['if [ "$#" -ge 8 ] &&', 'if false &&', 1]],
    give: ['OnlyWhatWasRead', ['if [ "$force" -ne 1 ] && {', 'if [ "$force" -ne 1 ] && false && {', 1]],
    expire: ['OnlyWhatWasRead', ["''|release-*)", "'')", 1]],
    life: ['SignOfLife', ['if [ "$current_raw" != "$raw" ] ||', 'if', 1]],
    reap: ['SignOfLife', [REMOVE, 'rm -rf "$lockdir"', 1]],
    reaplate: ['OnlyWhatWasRead', [REMOVE, 'rm -rf "$lockdir"', 1]],
  } },
};

const NEXT_STEP_IN_FUNCTION_AT_COMMAND = {
  beater: [['write', 'queue_lock_heartbeat', '_ql_with_queue_mutation bounded _ql_write_owner']],
  giver: [
    ['claim', 'queue_lock_release', '_ql_release_remove "$lockdir" "$rel_gen"'],
    ['check', '_ql_release_remove', '[ "$force" -ne 1 ]'],
    ['remove', '_ql_release_remove', 'rm -rf "$lockdir"'],
    ['drop', '_ql_release_remove', '_ql_takeover_claim_release'],
  ],
  taker: [
    ['claim', 'queue_lock_acquire', '_ql_with_queue_mutation bounded _ql_claim_take'],
    ['check', 'queue_lock_acquire', 'v_raw='],
    ['remove', 'queue_lock_acquire', '_ql_with_queue_mutation bounded _ql_takeover_remove_if_unchanged'],
    ['publish', 'queue_lock_acquire', '_ql_publish'],
    ['drop', 'queue_lock_acquire', '_ql_takeover_claim_release'],
  ],
  plain: [],
  reaper: [
    ['claim', '_ql_sweep_one_root', '_ql_with_queue_mutation bounded _ql_claim_take'],
    ['check', '_ql_sweep_one_root', '[ "$(cat "$lockdir/owner.json"'],
    ['remove', '_ql_sweep_one_root', 'rm -rf "$lockdir"'],
    ['remove', '_ql_sweep_one_root', '_ql_with_queue_mutation bounded _ql_takeover_remove_if_unchanged'],
    ['drop', '_ql_sweep_one_root', '_ql_takeover_claim_release'],
  ],
};
const WHO = { Beat: 'beater', Give: 'giver', Take: 'taker', Plai: 'plain', Reap: 'reaper' };
const CLAIMS = { 'release-': 'give', 'reap-': 'reap', pid: 'take' };

await pathCheck({ here: HERE, code: path.resolve(HERE, '../..'), copied: ['lib', LOCK], models: MODELS });

function queue(code) {
  const root = fs.mkdtempSync(path.join(TMP, 'queue.'));
  const at = (...p) => path.join(root, ...p);
  for (const d of ['home', 'run', 'state/himmel']) fs.mkdirSync(at(d), { recursive: true, mode: 0o700 });
  const doc = at('state/himmel', `job-${path.basename(root).slice(6)}.md`);
  fs.writeFileSync(doc, '# a job\n');
  const env = { PATH: process.env.PATH, HOME: at('home'), XDG_RUNTIME_DIR: at('run'), HANDOVER_DIR: at('state'), QUEUE_LOCK_TTL_SECONDS: '0' };
  const script = path.join(code, LOCK);
  const deadHolder = spawnSync('bash', [script, 'acquire', doc], { env, encoding: 'utf8' });
  assert.equal(deadHolder.status, 0, deadHolder.stdout + deadHolder.stderr);
  const locks = at('state/.locks/queue');
  const lock = path.join(locks, fs.readdirSync(locks).find((f) => f.endsWith('.lock')));
  const read = (f) => (fs.existsSync(f) ? fs.readFileSync(f, 'utf8') : '');
  const names = { '': 0, [read(path.join(lock, 'owner'))]: 1, b: 2, c: 3 };
  const real = () => {
    const record = read(path.join(lock, 'owner.json'));
    const claim = read(`${lock}.claim/owner`);
    return { gen: names[read(path.join(lock, 'owner'))], rec: names[record && JSON.parse(record).session], record, claim: CLAIMS[Object.keys(CLAIMS).find((k) => claim.startsWith(k))] ?? 'none' };
  };
  const holder = Object.keys(names).find((k) => names[k] === 1);
  const args = { beater: ['heartbeat', doc, holder], giver: ['release', doc, holder], taker: ['acquire', doc, 'b'], plain: ['acquire', doc, 'c'], reaper: ['status', '--sweep', '--reap-dead', at('state')] };
  return { at, env, script, lock, real, args };
}

function program(who, { at, env, script, args }) {
  const dir = at(who);
  fs.mkdirSync(dir);
  fs.writeFileSync(path.join(dir, 'stops'), NEXT_STEP_IN_FUNCTION_AT_COMMAND[who].map((s) => `${s.join('\t')}\n`).join(''));
  const p = spawn('bash', [path.join(HERE, 'step.sh'), dir, script, ...args[who]], { env, stdio: ['ignore', 'pipe', 'pipe'] });
  let out = '', ended = false, n = 0;
  for (const s of [p.stdout, p.stderr]) s.on('data', (d) => { out += d; });
  p.on('close', () => { ended = true; });
  return {
    /** Lets it go on to its next stop and says which one that is, or "end". */
    async next() {
      if (n > 0) fs.writeFileSync(path.join(dir, `go.${n}`), '');
      n++;
      for (let i = 0; i < 3000; i++) {
        if (fs.existsSync(path.join(dir, `at.${n}`))) return fs.readFileSync(path.join(dir, `at.${n}`), 'utf8');
        if (ended) return 'end';
        await sleep(20);
      }
      throw new Error(`${who} came to no stop within a minute: ${out}`);
    },
    said: () => out,
    kill: () => p.kill('SIGKILL'),
  };
}

async function drive(code, steps) {
  const q = queue(code);
  const programs = {};
  try {
    for (let i = 1; i < steps.length; i++) {
      const { action, vars } = steps[i];
      const before = q.real();
      if (action === 'Age') {
        const old = Date.now() / 1000 - 300;
        fs.utimesSync(`${q.lock}.claim`, old, old);
        continue;
      }
      const who = WHO[action.slice(0, 4)];
      if (action === 'BeatWrite') await sleep(1100);
      programs[who] ??= program(who, q);
      const where = await programs[who].next();
      const now = q.real();
      const model = { where: vars[who].pc, gen: vars.lock.gen, rec: vars.lock.rec, claim: vars.claim.by, beat: vars.lock.beat !== steps[i - 1].vars.lock.beat && vars.lock.gen === steps[i - 1].vars.lock.gen };
      const shown = { where, gen: now.gen, rec: now.rec, claim: now.claim, beat: now.record !== before.record && now.gen === before.gen };
      if (JSON.stringify(shown) === JSON.stringify(model)) continue;
      console.log(`step ${i} (${action}): model ${JSON.stringify(model)}, real ${JSON.stringify(shown)}\n${programs[who].said()}`);
      assert.deepEqual([now.gen, now.record], [before.gen, before.record], 'the real program left the path and changed the lock');
      return true;
    }
    return false;
  } finally { for (const p of Object.values(programs)) p.kill(); }
}
