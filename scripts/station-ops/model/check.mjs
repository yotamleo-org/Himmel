// Runs the model of the merge service, then drives merge-green.sh along the bad path of each planted fault.
// Exit: 0 the program stops every path, 1 it does not, 2 no Java or checker.
import { spawnSync } from 'node:child_process';
import { chmodSync, copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const PROGRAM = join(HERE, '../merge-green.sh');
const RULES = { anynote: 'NewHandInStays', onelook: 'HoldStops' };
const WORLD = ['Push', 'Add', 'Hold'];
const VERSION = ['', '1'.repeat(40), '2'.repeat(40)];
const noteOf = (v) => `${VERSION[v]}\nreader a: none\njudge b: none\n`;
const { JAVA, TLA2TOOLS } = process.env;
if (!JAVA || !TLA2TOOLS || !existsSync(TLA2TOOLS)) {
  console.error('check.mjs: set JAVA and TLA2TOOLS');
  process.exit(2);
}
const TMP = mkdtempSync(join(tmpdir(), 'merge-model-'));
process.on('exit', () => rmSync(TMP, { recursive: true, force: true }));

function tlc(fault) {
  const dir = mkdtempSync(join(TMP, 'tlc-'));
  copyFileSync(join(HERE, 'MergeGreen.tla'), join(dir, 'MergeGreen.tla'));
  writeFileSync(join(dir, 'MergeGreen.cfg'), readFileSync(join(HERE, 'MergeGreen.cfg'), 'utf8').replace('"none"', `"${fault}"`));
  const r = spawnSync(JAVA, ['-Xmx512m', '-cp', TLA2TOOLS, 'tlc2.TLC', '-workers', '1', 'MergeGreen.tla'], { cwd: dir, encoding: 'utf8', timeout: 60_000 });
  return `${r.stdout}${r.stderr}`;
}

/** What the world does before each question of the round, read from the path: [before the start, before `pr view`, before `pr merge`]. */
function moves(out) {
  const actions = [...out.matchAll(/^State \d+: <(\w+)/gm)].map((m) => m[1]).slice(1);
  const at = (name) => (actions.includes(name) ? actions.lastIndexOf(name) : actions.length);
  const start = at('Start'), ask = at('Ask');
  const world = (from, to) => actions.slice(from, to).filter((a) => WORLD.includes(a));
  return { actions, when: [world(0, start), world(start, ask), world(ask, actions.length)] };
}

const ACT = {
  Push: 'echo 2 > "$W/github"; echo Push >> "$W/did"',
  Add: 'v=$(cat "$W/github"); cp "$W/note.$v" "$Q/.7.new" && mv "$Q/.7.new" "$Q/7"; echo Add >> "$W/did"',
  Hold: 'echo 7 >> "$Q/holds"; echo Hold >> "$W/did"',
};

function drive({ when }) {
  const W = mkdtempSync(join(TMP, 'world-'));
  const Q = join(W, 'home/.himmel/state/merge-green');
  for (const d of [join(Q, 'done'), join(Q, 'back'), join(W, 'bin'), join(W, 'repo/scripts/station-ops')]) mkdirSync(d, { recursive: true });
  writeFileSync(join(W, 'github'), '1\n');
  writeFileSync(join(Q, 'holds'), '');
  for (const v of [1, 2]) writeFileSync(join(W, `note.${v}`), noteOf(v));
  writeFileSync(join(Q, '7'), noteOf(1));
  const script = (list) => list.map((a) => ACT[a]).join('\n');
  writeFileSync(join(W, 'bin/gh'), `#!/usr/bin/env bash
case "$*" in
  "pr view "*) ${script(when[1])}
    printf 'OPEN %s MERGEABLE main \\n' "$(sed -n 1p "$W/note.$(cat "$W/github")")"
    ${script(when[2])} ;;
  "pr checks "*) echo "0 0 1 1" ;;
  *ci-trust-paths.txt*) echo '^hooks/' ;;
  *pulls/*) echo app.txt ;;
  "pr merge "*) echo "$*" >> "$W/merged" ;;
  *) exit 91 ;;
esac
`);
  chmodSync(join(W, 'bin/gh'), 0o755);
  const copy = join(W, 'repo/scripts/station-ops/merge-green.sh');
  copyFileSync(PROGRAM, copy);
  const env = { PATH: `${join(W, 'bin')}:${process.env.PATH}`, HOME: join(W, 'home'), W, Q, GIT_CONFIG_GLOBAL: '/dev/null', GIT_CONFIG_NOSYSTEM: '1' };
  const sh = (text) => spawnSync('bash', ['-c', text], { cwd: join(W, 'repo'), env, encoding: 'utf8' });
  sh(`git init -q . && git remote add origin https://github.com/o/r.git\n${script(when[0])}`);
  const r = spawnSync('bash', [copy, 'run'], { env, encoding: 'utf8', timeout: 30_000 });
  const read = (p) => (existsSync(p) ? readFileSync(p, 'utf8') : '');
  return { said: `${r.stdout}${r.stderr}`.trim(), back: read(join(Q, 'back/7')), merged: read(join(W, 'merged')), did: read(join(W, 'did')).split('\n').filter(Boolean).join() };
}

const STOPPED = {
  anynote: (real) => !real.back.startsWith(VERSION[2]),
  onelook: (real) => real.merged === '',
};

let bad = 0;
function say(ok, text, detail) {
  if (!ok) bad++;
  console.log(`${ok ? 'ok' : 'FAIL'} - ${text}${ok ? '' : `: ${detail}`}`);
  return ok;
}
const plan = tlc('none');
say(/No error has been found/.test(plan), `the plan keeps both rules (${plan.match(/\d+ distinct states found/g)?.at(-1)})`, plan.slice(-1500));
for (const [fault, rule] of Object.entries(RULES)) {
  const out = tlc(fault);
  if (!say(out.includes(`Invariant ${rule} is violated`), `without the rule "${fault}" the model breaks ${rule}`, out.slice(-1500))) continue;
  const path = moves(out);
  console.log(`     path: ${path.actions.join(', ')}`);
  const real = drive(path);
  const asked = path.when.flat().join();
  if (!say(real.did === asked, 'every step of the path was carried out', `${real.did} instead of ${asked}`)) continue;
  say(STOPPED[fault](real), `the real program stops that path (${rule})`, `it said "${real.said}"`);
}
process.exit(bad ? 1 : 0);
