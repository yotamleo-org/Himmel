#!/usr/bin/env node
/*
# standalone-cli: fix worker — run a reported failure twice on unpatched code before any fix
usage: qa-reproduce.mjs --ticket <KEY> --rev <rev> --expected <text> --symptom <regex> --class <class> --out <new dir> [--cwd <dir>] [--timeout <s>] [--json] -- <command...>; exit 0 reproduced (PREEXISTING), 1 NOT-REPRODUCED, 2 INCONCLUSIVE or error */
import { existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { isAbsolute, join } from 'node:path';
import { REPO, cli, commitOf, fail, git, parseFlags, runBounded, sha256, cleanEnv } from './qa-lib.mjs';
import { checkoutSide, sandbox } from './qa-replay-side.mjs';
import { CLASSES, validateBundle } from './qa-verdict.mjs';

const SLOT = '. "$1" || exit 70; shift; trap suite_sem_release EXIT; suite_sem_acquire suite "qa reproduce" || exit 75; "$@"';
const START = ': >"$1" || exit 1; shift; exec "$@"';
const ANSI = /\x1b\[[0-9;]*m/g;
const EXIT = { PREEXISTING: 0, 'NOT-REPRODUCED': 1, INCONCLUSIVE: 2 };

const quote = (a) => (/^[A-Za-z0-9_./:=@%+,-]+$/.test(a) ? a : `'${a.replaceAll("'", "'\\''")}'`);
const now = () => new Date().toISOString();

function classify({ exit, timedOut, error, output }, started, symptom, run) {
  const stop = (infra, why) => ({ outcome: 'error', exit, infra, why, lines: [] });
  if (error) return stop('replay-error', `the command did not start (${error})`);
  if (timedOut) return started ? stop('replay-timeout', 'the command ran out of time') : stop('capacity', 'the time limit passed before the command could start');
  if (!started && exit === 70) return stop('blocked', 'the suite semaphore could not be loaded');
  if (!started && exit === 75) return stop('capacity', 'no suite slot was free');
  if (!started) return stop('replay-error', `the sandbox did not start the command (exit ${exit})`);
  if (exit === 126 || exit === 127) return stop('replay-error', `the command cannot start (exit ${exit})`);
  if (exit === null || exit > 128) return stop('replay-error', `the command was killed (exit ${exit})`);
  const text = output.replace(ANSI, '').replaceAll(run, 'RUN').replaceAll('\r\n', '\n');
  const seen = symptom.exec(text);
  if (seen === null || seen.index === text.length) return { outcome: 'absent', exit, lines: [] };
  const from = text.slice(0, seen.index + seen[0].search(/[^\n]|$/)).lastIndexOf('\n') + 1;
  return { outcome: 'breach', exit, lines: [text.slice(from).split('\n', 1)[0].trim().slice(0, 200)] };
}

async function once(n, { repo, commit, cwd, command, work, out, timeoutS, symptom }) {
  const run = join(work, `run-${n}`);
  const dirs = { HOME: join(run, 'home'), TMPDIR: join(run, 'scratch'), HIMMEL_TMP_ROOT: join(run, 'himmel_tmp') };
  for (const d of Object.values(dirs)) mkdirSync(d, { recursive: true, mode: 0o700 });
  const env = cleanEnv({ ...dirs, SUITE_LOCK_WAIT: '60' });
  for (const k of ['HIMMEL_SUITE_SEMAPHORE_DIR', 'HIMMEL_SUITE_SLOTS']) if (process.env[k]) env[k] = process.env[k];
  const top = checkoutSide(repo, commit, join(run, 'repo'));
  const dir = join(top, cwd);
  const log = `run-${n}.log`;
  if (!existsSync(dir) || realpathSync(dir) !== join(realpathSync(top), cwd)) {
    writeFileSync(join(out, log), '', { mode: 0o600 });
    return { outcome: 'error', exit: null, infra: 'replay-error', why: `${cwd} is absent or a link at that commit`, lines: [], log, boxed: false };
  }
  const objects = join(git(repo, ['rev-parse', '--path-format=absolute', '--git-common-dir']), 'objects');
  const box = sandbox({ writable: [run], readable: [objects], own: dirs });
  const started = join(run, 'started');
  const wrapped = ['bash', '-c', SLOT, 'qa-reproduce', join(REPO, 'scripts/lib/suite-semaphore.sh'), ...(box ?? []), 'bash', '-c', START, 'qa-reproduce', started, ...command];
  const r = await runBounded(wrapped, { cwd: dir, env, timeoutS, log: join(out, log) });
  return { ...classify(r, existsSync(started), symptom, run), log, boxed: box !== null };
}

function decide(runs, commit) {
  const broken = runs.find((r) => r.outcome === 'error');
  if (broken) return { verdict: 'INCONCLUSIVE', infra: broken.infra, reason: broken.why };
  const seen = runs.filter((r) => r.outcome === 'breach').length;
  if (seen === 2) return { verdict: 'PREEXISTING', reason: `the symptom shows twice on unpatched ${commit.slice(0, 12)}, so a fix may start; the root cause is not diagnosed and root is only the ticket id` };
  const codes = `exit codes ${runs.map((r) => r.exit).join(' and ')}`;
  if (seen === 0 && runs.some((r) => r.exit !== 0)) return { verdict: 'INCONCLUSIVE', reason: `the command failed without the symptom (${codes}), so it may never have reached the bug; read its logs, repair the command and run this again` };
  if (seen === 0) return { verdict: 'NOT-REPRODUCED', reason: `the command finished twice on unpatched ${commit.slice(0, 12)} (${codes}) and the symptom never showed, so write no fix` };
  return { verdict: 'INCONCLUSIVE', reason: 'flaky: the symptom showed in one run of two' };
}

await cli(import.meta, async (argv) => {
  const split = argv.indexOf('--');
  if (split < 0 || split === argv.length - 1) fail('the command to run follows --');
  const command = argv.slice(split + 1);
  const o = parseFlags(argv.slice(0, split), { value: ['ticket', 'rev', 'expected', 'symptom', 'class', 'out', 'cwd', 'timeout'], bool: ['json'] });
  for (const k of ['ticket', 'rev', 'expected', 'symptom', 'class', 'out']) if (!o[k]?.trim()) fail(`--${k} is required`);
  if (!/^[A-Z][A-Z0-9]*-\d+$/.test(o.ticket)) fail('--ticket is a key such as ABC-12');
  if (!CLASSES.includes(o.class)) fail(`--class is one of ${CLASSES.join(', ')}`);
  const cwd = o.cwd ?? '';
  if (isAbsolute(cwd) || cwd.split('/').includes('..')) fail('--cwd stays inside the checkout');
  const timeoutS = Number(o.timeout ?? 600);
  if (!(timeoutS > 0 && timeoutS <= 86400)) fail('--timeout is a number of seconds');
  let symptom;
  try { symptom = new RegExp(o.symptom, 'm'); } catch { fail('--symptom is not a regular expression'); }
  const repo = git(process.cwd(), ['rev-parse', '--show-toplevel']);
  const commit = commitOf(repo, o.rev);
  try { mkdirSync(o.out, { mode: 0o700 }); } catch (e) { fail(`--out must be a new directory (${e.code})`); }
  const out = realpathSync(o.out);
  const work = realpathSync(mkdtempSync(join(tmpdir(), 'qa-reproduce-')));
  const started = now();
  const t0 = Date.now();
  const runs = [];
  try {
    for (const n of [1, 2]) {
      runs.push(await once(n, { repo, commit, cwd: cwd.replace(/\/+$/, ''), command, work, out, timeoutS, symptom }));
      if (runs.at(-1).outcome === 'error') break;
    }
  } finally { rmSync(work, { recursive: true, force: true }); }
  const d = decide(runs, commit);
  const cmd = `${cwd ? `cd ${quote(cwd)} && ` : ''}${command.map(quote).join(' ')}`;
  const bundle = {
    v: 1, kind: 'qa-verdict', run_id: `reproduce-${o.ticket.toLowerCase()}-${commit.slice(0, 12)}-${t0.toString(36)}`, ts: now(), phase: 'live', pr: null, ticket: o.ticket,
    base: commit, head: commit, level: 'Q0', trigger: { rule: 'reproduce-first' }, verdict: d.verdict, reason: d.reason, ...(d.infra ? { infra: d.infra } : {}),
    repro: { cmd, expected: o.expected, symptom: o.symptom, runs: runs.map((r) => ({ outcome: r.outcome, exit: r.exit, clean: true, log: r.log })) },
    bounds: `2 runs, each in its own clean checkout, ${timeoutS} s each, ${runs.every((r) => r.boxed) ? 'sandboxed without network' : 'NOT sandboxed'}`,
    artifacts: runs.map((r) => ({ path: r.log, sha256: sha256(readFileSync(join(out, r.log))) })),
    timing: { started, ended: now(), wall_s: (Date.now() - t0) / 1000 }, cost: { usd: 0, tokens: 0, vm_hours: null },
  };
  if (d.verdict === 'PREEXISTING') {
    Object.assign(bundle, { class: o.class, root: o.ticket.toLowerCase(), base_run: 'breach', oracle: `the expected behaviour given for ${o.ticket}` });
    bundle.repro.actual = runs[0].lines[0] || 'a blank line that matches the symptom';
  }
  const errors = validateBundle(bundle, out);
  if (errors.length > 0) fail(`no valid bundle: ${errors.join('; ')}`);
  const path = join(out, 'bundle.json');
  writeFileSync(path, `${JSON.stringify(bundle, null, 2)}\n`, { mode: 0o600 });
  if (o.json) process.stdout.write(`${JSON.stringify({ verdict: d.verdict, infra: d.infra ?? null, reason: d.reason, head: commit, bundle: path })}\n`);
  else process.stdout.write(`${d.verdict}: ${d.reason}\n${path}\n`);
  return EXIT[d.verdict];
});
