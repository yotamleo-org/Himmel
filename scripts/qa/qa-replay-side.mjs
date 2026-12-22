import { existsSync, mkdirSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { REPO, blobOf, cleanEnv, git, runBounded } from './qa-lib.mjs';

const SLOT = '. "$1" || exit 70; shift; trap suite_sem_release EXIT; suite_sem_acquire suite "qa replay" || exit 75; "$@"';

export function classifyReplay({ exit, timedOut, error, output }, breach) {
  if (error) return { outcome: 'error', infra: 'replay-error', lines: [`did not start (${error})`] };
  if (timedOut) return { outcome: 'error', infra: 'replay-timeout', lines: ['ran out of time'] };
  if (exit === 0) return { outcome: 'pass', lines: [] };
  if (exit === 75) return { outcome: 'error', infra: 'capacity', lines: ['no suite slot was free'] };
  const lines = output.split('\n').filter((l) => breach.test(l)).map((l) => l.trim().slice(0, 200)).slice(0, 5);
  return lines.length > 0 ? { outcome: 'breach', lines } : { outcome: 'error', infra: 'replay-error', lines: [`exit ${exit} without a failed assertion`] };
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
  mkdirSync(join(work, 'home'), { recursive: true });
  mkdirSync(join(work, 'tmp'), { recursive: true });
  const env = cleanEnv({ HOME: join(work, 'home'), TMPDIR: join(work, 'tmp'), SUITE_LOCK_WAIT: '60', npm_config_cache: join(process.env.HOME || homedir(), '.npm') });
  for (const k of ['HIMMEL_SUITE_SEMAPHORE_DIR', 'HIMMEL_SUITE_SLOTS']) if (process.env[k]) env[k] = process.env[k];

  const sideDir = (name, commit) => (sides[name] ??= checkoutSide(repo, commit, join(work, name)));

  const suiteFiles = (step) => step.cmd.map((a) => join(step.cwd ?? '', a)).filter((p) => /test/.test(p) && blobOf(repo, head, p) !== null);

  async function once(side, commit, step) {
    const dir = sideDir(side, commit);
    git(dir, ['clean', '-fdq']);
    git(dir, ['checkout', '--quiet', '--force', '--detach', commit]);
    const changed = side === 'base' ? suiteFiles(step).filter((p) => blobOf(repo, base, p) !== blobOf(repo, head, p)) : [];
    if (changed.length > 0) git(dir, ['checkout', '--quiet', head, '--', ...changed]);
    const cwd = join(dir, step.cwd ?? '');
    const log = join(work, `replay-${++n}-${side}.log`);
    if (!existsSync(cwd)) return { outcome: 'error', infra: 'replay-error', lines: [`${step.cwd} is absent on ${side}`], log: null };
    if (step.npm && !existsSync(join(cwd, 'node_modules'))) {
      const install = await runBounded(['npm', 'ci', '--prefer-offline', '--ignore-scripts', '--no-audit', '--no-fund'], { cwd, env, timeoutS: settings.timeout_s, log });
      if (install.exit !== 0) return { outcome: 'error', infra: 'replay-error', lines: ['npm ci failed'], log };
    }
    const cmd = ['bash', '-c', SLOT, 'qa-replay', join(REPO, 'scripts/lib/suite-semaphore.sh'), ...step.cmd];
    const r = await runBounded(cmd, { cwd, env, timeoutS: settings.timeout_s, log });
    return { ...classifyReplay(r, breach), exit: r.exit, wallS: r.wallS, log };
  }

  async function step(s) {
    const cmd = `${s.cwd ? `cd ${s.cwd} && ` : ''}${s.cmd.join(' ')}`;
    const first = await once('head', head, s);
    if (first.outcome !== 'breach') return { cmd, outcome: first.outcome, infra: first.infra, lines: first.lines, runs: [first], base: null };
    const second = await once('head', head, s);
    if (second.outcome !== 'breach') return { cmd, outcome: 'flaky', lines: first.lines, runs: [first, second], base: null };
    const other = base === null ? null : await once('base', base, s);
    return { cmd, outcome: 'breach', lines: second.lines, runs: [first, second], base: other };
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
