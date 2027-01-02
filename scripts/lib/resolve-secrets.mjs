// resolve-secrets.mjs — the TypeScript/JavaScript door to scripts/lib/himmel-secrets.
import { execFile, execFileSync } from 'node:child_process';
import { existsSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const RESOLVER = join(dirname(fileURLToPath(import.meta.url)), 'himmel-secrets');
const TIMEOUT_MS = 10000;
export const timeoutMs = (env) => {
  const n = Number(env?.HIMMEL_SECRETS_TIMEOUT_MS);
  return Number.isInteger(n) && n > 0 && n <= 2147483647 ? n : TIMEOUT_MS;
};

export function testKeyringOff(env, childOnly) {
  const e = { ...(childOnly ? {} : process.env), ...(env || {}) };
  return (process.env.NODE_ENV === 'test' || e.NODE_ENV === 'test') && !e.KSTUB_STORE;
}

function childEnv(env) {
  const e = { ...process.env, ...(env || {}) };
  if (testKeyringOff(env)) e.HIMMEL_SECRETS_KEYRING = 'off';
  return e;
}

function run(args, input, env) {
  if (!existsSync(RESOLVER)) return { status: 2, stdout: '' };
  try {
    const stdout = execFileSync('bash', [RESOLVER, ...args], {
      encoding: 'utf8', input, stdio: [input === undefined ? 'ignore' : 'pipe', 'pipe', 'ignore'], timeout: TIMEOUT_MS,
      env: childEnv(env),
    });
    return { status: 0, stdout: String(stdout ?? '') };
  } catch (e) {
    return { status: typeof e?.status === 'number' ? e.status : 2, stdout: String(e?.stdout ?? '') };
  }
}

function runAsync(args, env) {
  if (!existsSync(RESOLVER)) return Promise.resolve({ status: 2, stdout: '' });
  return new Promise((resolve) => {
    try {
      execFile('bash', [RESOLVER, ...args], { encoding: 'utf8', timeout: timeoutMs(env), env: childEnv(env), stdio: ['ignore', 'pipe', 'ignore'] }, (e, stdout) => {
        resolve({ status: e ? (typeof e.code === 'number' ? e.code : 2) : 0, stdout: String(stdout ?? '') });
      });
    } catch { resolve({ status: 2, stdout: '' }); }
  });
}

function parseServed(stdout, names, end = '\n') {
  const out = {};
  for (const line of stdout.split(end)) {
    const i = line.indexOf('=');
    if (i < 1) continue;
    const name = line.slice(0, i);
    if (names.includes(name)) out[name] = line.slice(i + 1);
  }
  return out;
}

const getArgs = (root, names) => ['get', '--root', root, '--no-dotenv', ...names];

/** @returns {Record<string, string>} the names the resolver serves; a name nobody holds is absent. */
export function resolveSecrets(root, names, env, flags = []) {
  if (names.length === 0) return {};
  return parseServed(run(getArgs(root, [...flags, ...names]), undefined, env).stdout, names);
}

/** resolveSecrets off the event loop: a wedged Secret Service holds the promise, never the process. Never rejects; a timeout or failure gives what was served so far and calls onFail (exit 1 only says no name is held; exit 3, asked for here, that a value could not be read, exit 4 that the key store is locked or its check failed). */
export async function resolveSecretsAsync(root, names, env, onFail, flags = []) {
  if (names.length === 0) return {};
  const { status, stdout } = await runAsync(getArgs(root, ['--tell-unanswered', '--null', ...flags, ...names]), env);
  if (status !== 0 && status !== 1) onFail?.(status);
  return parseServed(stdout, names, '\0');
}

/** One key of the Telegram bridge from the keyring, '' when it holds none or TELEGRAM_ENV names a file. */
export function bridgeKey(name, env) {
  return parseServed(run(['get', '--bridge', '--no-dotenv', name], undefined, env).stdout, [name])[name] ?? '';
}

export async function bridgeKeysAsync(names, env, onFail) {
  const { status, stdout } = await runAsync(['get', '--bridge', '--no-dotenv', '--tell-unanswered', '--null', ...names], env);
  if (status !== 0 && status !== 1) onFail?.(status);
  return parseServed(stdout, names, '\0');
}

/** True when `himmel-secrets status` reports `keyring: unlocked`. */
export function keyringUnlocked(root, env) {
  const { stdout } = run(['status', '--root', root], undefined, env);
  return /^keyring: unlocked$/m.test(stdout);
}

export function keyringLocked(root, env) {
  return /^keyring: locked$/m.test(run(['keyring-state', '--root', root], undefined, env).stdout);
}

export async function keyringState(root, env) {
  const { stdout } = await runAsync(['keyring-state', '--root', root], env);
  return /^keyring: (\S+)$/m.exec(stdout)?.[1] ?? '';
}

/** Where each name is kept, never its value: the keyring's state, and per name env, credentials, keyring, keyring-project, dotenv or unset. */
export async function keyLayers(root, names, env) {
  const { stdout } = await runAsync(['status', '--root', root, ...names], env);
  const { keyring: state = '', ...layers } = Object.fromEntries([...stdout.matchAll(/^(\w+): (\S+)$/gm)].map(([, name, layer]) => [name, layer]));
  return { state, layers };
}

/** The names, never the values, of every key in the keyring, or with --project in flags of every key that belongs to the project at root, with --kept-for <folder> of every key kept for that folder, whatever stands there now; none while it is locked. onFail as in resolveSecretsAsync. */
export async function keyringNames(root, env, onFail, flags = []) {
  const { status, stdout } = await runAsync(['status', '--root', root, ...flags], env);
  if (status !== 0 || stdout.includes('listing failed')) onFail?.(status);
  return [...stdout.matchAll(/^keyring item: (\w+)$/gm)].map(([, name]) => name);
}

/** The folders of the projects that have a key of their own in the keyring. */
export async function keyringProjects(env, onFail) {
  const { status, stdout } = await runAsync(['projects'], env);
  if (status !== 0) onFail?.(status);
  return stdout.split('\n').filter(Boolean);
}

/** Store one value in the keyring through `put --stdin`; true on success. Call only when unlocked. */
export function putSecret(root, name, value, env, flags = []) {
  return run(['put', '--root', root, ...flags, '--stdin', name], value, env).status === 0;
}

export function removeSecret(root, name, env, flags = []) {
  return run(['put', '--root', root, ...flags, '--remove', name], undefined, env).status === 0;
}
