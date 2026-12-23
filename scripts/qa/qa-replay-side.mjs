import { existsSync, mkdirSync } from 'node:fs';
import { homedir } from 'node:os';
import { isAbsolute, join, relative } from 'node:path';
import { spawnSync } from 'node:child_process';
import { REPO, blobOf, cleanEnv, diffPaths, git, runBounded } from './qa-lib.mjs';

const SLOT = '. "$1" || exit 70; shift; trap suite_sem_release EXIT; suite_sem_acquire suite "qa replay" || exit 75; "$@"';
const HEADING = /^(✖ failing tests:|FAIL\W*\d+(\s*$|\s*(failed|failures?|of)\b|\/\d))/;
const TEST_SUPPORT = /(^|[/._-])(tests?|fixtures?|testdata|mocks?|stubs?)([/._-]|$)/i;

const keyOf = (line) => line.replace(/\/[^\s:'"]+/g, 'PATH').replace(/\b\d+(\.\d+)?\s?m?s\b/g, 'TIME');
export const shared = (a, b) => a.keys.filter((k) => b.keys.includes(k));

export function sandbox({ home, writable, readable }) {
  const inHome = (p) => { const r = relative(home, p); return r !== '' && !r.startsWith('..') && !isAbsolute(r); };
  const tools = (process.env.PATH ?? '').split(':').filter((p) => p !== '' && inHome(p));
  const args = ['--ro-bind', '/', '/', '--dev', '/dev', '--proc', '/proc', '--tmpfs', '/tmp', '--tmpfs', '/run', '--tmpfs', home,
    ...[...tools, ...readable].flatMap((p) => ['--ro-bind-try', p, p]), ...writable.flatMap((p) => ['--bind', p, p]), '--unshare-net', '--unshare-pid', '--unshare-ipc', '--die-with-parent'];
  return spawnSync('bwrap', [...args, 'true'], { env: cleanEnv() }).status === 0 ? ['bwrap', ...args, '--'] : null;
}

export function classifyReplay({ exit, timedOut, error, output }, breach) {
  if (error) return { outcome: 'error', infra: 'replay-error', lines: [`did not start (${error})`] };
  if (timedOut) return { outcome: 'error', infra: 'replay-timeout', lines: ['ran out of time'] };
  if (exit === 0) return { outcome: 'pass', lines: [] };
  if (exit === 75) return { outcome: 'error', infra: 'capacity', lines: ['no suite slot was free'] };
  if (exit === null || exit > 128) return { outcome: 'error', infra: 'replay-error', lines: [`ended by a signal (exit ${exit})`] };
  const lines = [...new Set(output.split('\n').filter((l) => breach.test(l)).map((l) => l.trim().slice(0, 200)))].filter((l) => !HEADING.test(l));
  return lines.length > 0 ? { outcome: 'breach', lines, keys: lines.map(keyOf) } : { outcome: 'error', infra: 'replay-error', lines: [`exit ${exit} without a failed assertion`] };
}

export function checkoutSide(repo, commit, dir) {
  git(repo, ['clone', '--quiet', '--shared', '--no-checkout', repo, dir]);
  git(dir, ['checkout', '--quiet', '--detach', commit]);
  return dir;
}

export function replayer({ repo, base, head, work, settings }) {
  const breach = new RegExp(settings.breach);
  const sides = {};
  const cache = new Map();
  let n = 0;
  const realHome = process.env.HOME || homedir();
  const objects = join(git(repo, ['rev-parse', '--path-format=absolute', '--git-common-dir']), 'objects');
  const carried = base === null ? [] : diffPaths(repo, base, head).changes.map((c) => c.paths.at(-1)).filter((p) => TEST_SUPPORT.test(p));

  function freshEnv(run) {
    const dirs = { HOME: join(run, 'home'), TMPDIR: join(run, 'tmp') };
    for (const d of Object.values(dirs)) mkdirSync(d, { recursive: true });
    const env = cleanEnv({ ...dirs, SUITE_LOCK_WAIT: '60', npm_config_cache: join(realHome, '.npm') });
    for (const k of ['HIMMEL_SUITE_SEMAPHORE_DIR', 'HIMMEL_SUITE_SLOTS']) if (process.env[k]) env[k] = process.env[k];
    return env;
  }

  const sideDir = (name, commit) => (sides[name] ??= checkoutSide(repo, commit, join(work, name)));

  const suiteFiles = (step) => [...new Set([...step.cmd.map((a) => join(step.cwd ?? '', a)).filter((p) => /test/.test(p)), ...carried])].filter((p) => blobOf(repo, head, p) !== null);

  async function once(side, commit, step) {
    const dir = sideDir(side, commit);
    git(dir, ['clean', '-ffdxq', '-e', 'node_modules']);
    git(dir, ['checkout', '--quiet', '--force', '--detach', commit]);
    const changed = side === 'base' ? suiteFiles(step).filter((p) => blobOf(repo, base, p) !== blobOf(repo, head, p)) : [];
    if (changed.length > 0) git(dir, ['checkout', '--quiet', head, '--', ...changed]);
    const cwd = join(dir, step.cwd ?? '');
    const log = join(work, `replay-${++n}-${side}.log`);
    const run = join(work, `run-${n}`);
    const env = freshEnv(run);
    if (!existsSync(cwd)) return { outcome: 'error', infra: 'replay-error', lines: [`${step.cwd} is absent on ${side}`], log: null };
    if (step.npm && !existsSync(join(cwd, 'node_modules'))) {
      const install = await runBounded(['npm', 'ci', '--prefer-offline', '--ignore-scripts', '--no-audit', '--no-fund'], { cwd, env, timeoutS: settings.timeout_s, log });
      if (install.exit !== 0) return { outcome: 'error', infra: 'replay-error', lines: ['npm ci failed'], log };
    }
    const box = sandbox({ home: realHome, writable: [dir, run], readable: [objects] });
    const cmd = ['bash', '-c', SLOT, 'qa-replay', join(REPO, 'scripts/lib/suite-semaphore.sh'), ...(box ?? []), ...step.cmd];
    const r = await runBounded(cmd, { cwd, env, timeoutS: settings.timeout_s, log });
    return { ...classifyReplay(r, breach), exit: r.exit, wallS: r.wallS, log, boxed: box !== null };
  }

  async function step(s) {
    const cmd = `${s.cwd ? `cd ${s.cwd} && ` : ''}${s.cmd.join(' ')}`;
    const first = await once('head', head, s);
    if (first.outcome !== 'breach') return { cmd, outcome: first.outcome, infra: first.infra, lines: first.lines, runs: [first], base: null };
    const second = await once('head', head, s);
    const keys = second.outcome === 'breach' ? shared(first, second) : [];
    if (keys.length === 0) return { cmd, outcome: 'flaky', lines: first.lines, runs: [first, second], base: null };
    const other = base === null ? null : await once('base', base, s);
    if (other?.outcome === 'breach' && keys.some((k) => !other.keys.includes(k))) other.outcome = 'other-breach';
    return { cmd, outcome: 'breach', keys, lines: second.lines.filter((l) => keys.includes(keyOf(l))), runs: [first, second], base: other };
  }

  return async function replay(model) {
    const steps = [];
    for (const s of model.replay) {
      const key = JSON.stringify([s.cwd ?? '', s.cmd]);
      if (!cache.has(key)) cache.set(key, step(s));
      const r = await cache.get(key);
      steps.push(r);
      if (r.outcome !== 'pass') break;
    }
    return steps;
  };
}
