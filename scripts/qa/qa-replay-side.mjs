import { cpSync, existsSync, lstatSync, mkdirSync, realpathSync, rmSync } from 'node:fs';
import { homedir } from 'node:os';
import { dirname, isAbsolute, join, relative } from 'node:path';
import { spawnSync } from 'node:child_process';
import { REPO, blobOf, cleanEnv, diffPaths, fail, git, runBounded } from './qa-lib.mjs';
import { SELF as PROXY, serveProxy } from './qa-install-proxy.mjs';

const SLOT = '. "$1" || exit 70; shift; trap suite_sem_release EXIT; suite_sem_acquire suite "qa replay" || exit 75; "$@"';
const HEADING = /^(✖ failing tests:|FAIL\W*\d+(\s*$|\s*(failed|failures?|of)\b|\/\d))/;
const TEST_SUPPORT = /(^|[/._-])(tests?(lib)?|fixtures?|testdata|mocks?|stubs?|assert(ions?)?)([/._-]|$)/i;
const SYSTEM = ['/usr', '/bin', '/sbin', '/lib', '/lib64', '/etc', '/opt', '/nix'];
const ANSI = /\x1b\[[0-9;]*m/g;
const RANDOM_NAME = /(RUN\/scratch\/[^/\s:'"]*)(\.[A-Za-z0-9]{6,}|[_-](?=[A-Za-z0-9]*[A-Z]|[a-z]+[0-9]|[0-9]+[a-z])[A-Za-z0-9]{6,})(?=[/\s:'"]|$)/g;

const keyOf = (line) => line.replace(RANDOM_NAME, '$1*').replace(/\b\d+(\.\d+)?\s?m?s\b/g, 'TIME');
export const isConfirmed = (step) => step.outcome === 'breach' && step.base?.outcome === 'pass';
export const shared = (a, b) => a.keys.filter((k) => b.keys.includes(k));

/** Where a boxed run finds its scratch folder: a disk folder of its own, never the machine's. */
export const SCRATCH = '/tmp';

export function sandbox({ writable, readable, own = null }) {
  const home = homedir();
  const within = (p, dir) => { const r = relative(dir, p); return !r.startsWith('..') && !isAbsolute(r); };
  const tools = (process.env.PATH ?? '').split(':').filter((p) => isAbsolute(p) && !within(home, p) && (within(p, home) || !SYSTEM.some((d) => within(p, d))));
  // npm is a link out of its bin folder, to the package beside it. Only that package is shown: a plain file in ~/bin would lead to the whole home.
  const npm = tools.map((p) => join(p, 'npm')).filter((p) => existsSync(p)).map((p) => dirname(dirname(realpathSync(p)))).filter((p) => p.endsWith('/node_modules/npm'));
  const see = (paths) => paths.flatMap((p) => ['--ro-bind-try', p, p]);
  const args = [...see(SYSTEM), '--dev', '/dev', '--proc', '/proc', '--tmpfs', '/run', ...(own ? ['--bind', own.TMPDIR, SCRATCH, '--bind', own.HOME, home] : ['--tmpfs', home]),
    ...see([...tools, ...npm, ...readable]),
    ...writable.flatMap((p) => ['--bind', p, p]), ...(own ? ['--setenv', 'HOME', home, '--setenv', 'TMPDIR', SCRATCH] : []), '--unshare-net', '--unshare-pid', '--unshare-ipc', '--die-with-parent'];
  return spawnSync('bwrap', [...args, 'true'], { env: cleanEnv() }).status === 0 ? ['bwrap', ...args, '--'] : null;
}

export function classifyReplay({ exit, timedOut, error, logLimitHit, output }, breach, run = null) {
  if (error) return { outcome: 'error', infra: 'replay-error', lines: [`did not start (${error})`] };
  if (logLimitHit) return { outcome: 'error', infra: 'replay-error', lines: ['hit the log limit'] };
  if (timedOut) return { outcome: 'error', infra: 'replay-timeout', lines: ['ran out of time'] };
  if (exit === 0) return { outcome: 'pass', lines: [] };
  if (exit === 75) return { outcome: 'error', infra: 'capacity', lines: ['no suite slot was free'] };
  if (exit === null || exit > 128) return { outcome: 'error', infra: 'replay-error', lines: [`ended by a signal (exit ${exit})`] };
  const text = output.replace(ANSI, '').replaceAll(run ?? '\0', 'RUN').replaceAll(`${SCRATCH}/`, 'RUN/scratch/');
  const lines = [...new Set(text.split('\n').filter((l) => breach.test(l)).map((l) => l.trim().slice(0, 200)))].filter((l) => !HEADING.test(l));
  return lines.length > 0 ? { outcome: 'breach', lines, keys: lines.map(keyOf) } : { outcome: 'error', infra: 'replay-error', lines: [`exit ${exit} without a failed assertion`] };
}

function withoutLogin(url) {
  if (!url.includes('://')) return url.replace(/^([^/@:]+):[^/]*@/, '$1@');
  if (!URL.canParse(url)) return '';
  return Object.assign(new URL(url), { username: '', password: '', search: '', hash: '' }).href;
}

export function checkoutSide(repo, commit, dir) {
  git(repo, ['clone', '--quiet', '--shared', '--no-checkout', repo, dir]);
  const from = withoutLogin(git(repo, ['config', '--local', '--default', '', '--get', 'remote.origin.url']));
  if (from) git(dir, ['remote', 'set-url', '--', 'origin', from]);
  git(dir, ['remote', 'set-url', '--push', 'origin', 'no-push-from-a-replay']);
  git(dir, ['checkout', '--quiet', '--detach', commit]);
  return dir;
}

const isPlainDir = (top, rel) => realpathSync(join(top, rel)) === join(realpathSync(top), rel);

export function replayer({ repo, base, head, work, settings, upstream, until = Infinity, requireBox = false }) {
  const mustBox = (box) => (box === null && requireBox ? fail('the box of a suite cannot be made: nothing of the change was started') : box);
  const left = () => Math.min(settings.timeout_s, Math.floor((until - Date.now()) / 1000));
  const noTime = { outcome: 'error', infra: 'replay-timeout', lines: ['the time budget ran out'], log: null };
  const breach = new RegExp(settings.breach);
  const installs = new Map();
  const cache = new Map();
  let n = 0;
  const objects = join(git(repo, ['rev-parse', '--path-format=absolute', '--git-common-dir']), 'objects');
  const support = base === null ? [] : diffPaths(repo, base, head).changes.flatMap((c) => c.paths).filter((p) => TEST_SUPPORT.test(p));

  function freshEnv(run) {
    const dirs = { HOME: join(run, 'home'), TMPDIR: join(run, 'scratch'), HIMMEL_TMP_ROOT: join(run, 'himmel_tmp') };
    for (const d of Object.values(dirs)) mkdirSync(d, { recursive: true, mode: 0o700 });
    const env = cleanEnv({ ...dirs, SUITE_LOCK_WAIT: '60' });
    for (const k of ['HIMMEL_SUITE_SEMAPHORE_DIR', 'HIMMEL_SUITE_SLOTS']) if (process.env[k]) env[k] = process.env[k];
    return env;
  }

  function headTests(dir, step) {
    const named = step.cmd.map((a) => join(step.cwd ?? '', a)).filter((p) => /test/.test(p));
    for (const p of new Set([...named, ...support])) {
      if (blobOf(repo, head, p) !== null) git(dir, ['checkout', '--quiet', head, '--', `:(literal)${p}`]);
      else if (support.includes(p)) git(dir, ['rm', '--quiet', '--force', '--ignore-unmatch', '--', `:(literal)${p}`]);
    }
  }

  async function install(side, commit, step) {
    const run = join(work, `install-${side}-${installs.size}`);
    const env = { ...freshEnv(run), npm_config_cache: join(run, 'npm-cache'), npm_config_userconfig: join(run, 'no-user-npmrc'), npm_config_globalconfig: join(run, 'no-global-npmrc'), npm_config_allow_git: 'none' };
    const top = checkoutSide(repo, commit, join(run, 'repo'));
    if (side === 'base') headTests(top, step);
    const dir = join(top, step.cwd ?? '');
    const log = join(work, `npm-${side}-${installs.size}.log`);
    if (!isPlainDir(top, step.cwd ?? '')) return { ok: false, log: null };
    rmSync(join(dir, '.npmrc'), { recursive: true, force: true });
    rmSync(join(dir, 'node_modules'), { recursive: true, force: true });
    const box = mustBox(sandbox({ writable: [run], readable: [process.execPath, PROXY] }));
    const npm = ['npm', 'ci', '--prefix', dir, '--ignore-scripts', '--no-audit', '--no-fund'];
    const proxy = box === null ? null : await serveProxy(run, upstream);
    let r;
    try {
      const cmd = proxy === null ? npm : [...box, process.execPath, PROXY, 'forward', proxy.socket, ...npm];
      r = await runBounded(cmd, { cwd: dir, env, timeoutS: Math.max(1, left()), log });
    } finally { proxy?.close(); }
    return { ok: r.exit === 0, timedOut: r.timedOut, top, modules: join(dir, 'node_modules'), log, boxed: box !== null };
  }

  async function once(side, commit, step) {
    if (left() <= 0) return noTime;
    const run = join(work, `run-${++n}`);
    const log = join(work, `replay-${n}-${side}.log`);
    const env = freshEnv(run);
    const dir = checkoutSide(repo, commit, join(run, 'repo'));
    if (side === 'base') headTests(dir, step);
    const cwd = join(dir, step.cwd ?? '');
    if (!existsSync(cwd)) return { outcome: 'error', infra: 'replay-error', lines: [`${step.cwd} is absent on ${side}`], log: null };
    if (!isPlainDir(dir, step.cwd ?? '')) return { outcome: 'error', infra: 'replay-error', lines: [`${step.cwd} is a link on ${side}`], log: null };
    let boxed = true;
    if (step.npm) {
      const key = `${side} ${step.cwd}`;
      if (!installs.has(key)) installs.set(key, await install(side, commit, step));
      const got = installs.get(key);
      boxed = got.boxed;
      if (!got.ok) return { outcome: 'error', infra: got.timedOut ? 'replay-timeout' : 'replay-error', lines: [got.timedOut ? 'npm ci ran out of time' : 'npm ci failed'], log: got.log };
      const modules = lstatSync(got.modules, { throwIfNoEntry: false });
      if (modules && !(modules.isDirectory() && isPlainDir(got.top, join(step.cwd ?? '', 'node_modules')))) return { outcome: 'error', infra: 'replay-error', lines: ['node_modules is not a plain directory after the install'], log: got.log };
      rmSync(join(cwd, 'node_modules'), { recursive: true, force: true });
      if (existsSync(got.modules)) cpSync(got.modules, join(cwd, 'node_modules'), { recursive: true, verbatimSymlinks: true });
    }
    if (left() <= 0) return noTime;
    const box = mustBox(sandbox({ writable: [run], readable: [objects], own: env }));
    const cmd = ['bash', '-c', SLOT, 'qa-replay', join(REPO, 'scripts/lib/suite-semaphore.sh'), ...(box ?? []), ...step.cmd];
    const r = await runBounded(cmd, { cwd, env, timeoutS: left(), log });
    return { ...classifyReplay(r, breach, run), exit: r.exit, wallS: r.wallS, log, boxed: boxed && box !== null };
  }

  async function step(s) {
    const cmd = `${s.cwd ? `cd ${s.cwd} && ` : ''}${s.cmd.join(' ')}`;
    const first = await once('head', head, s);
    if (first.outcome !== 'breach') return { cmd, outcome: first.outcome, infra: first.infra, lines: first.lines, runs: [first], base: null };
    const second = await once('head', head, s);
    if (second.outcome === 'error') return { cmd, outcome: 'error', infra: second.infra, lines: [`broke once, then ${second.lines[0]}`], runs: [first, second], base: null };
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
      if (isConfirmed(r)) break;
    }
    return steps;
  };
}
