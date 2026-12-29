import { execFileSync } from 'node:child_process';
import { existsSync, readFileSync, statSync } from 'node:fs';
import { homedir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { profileFilePath } from './env-file.js';

export function handoverRoot(
  env: Record<string, string | undefined> = process.env,
  dotenvPath?: string,
): string {
  const resolved = behaviourKey('HANDOVER_DIR', env, dotenvPath);
  if (resolved) {
    if (!isDirectory(resolved)) throw new Error('handover-path: HANDOVER_DIR is set but is not a directory');
    return resolved;
  }
  return join(primaryCheckout(), 'handovers');
}

export function behaviourKey(
  key: string,
  env: Record<string, string | undefined> = process.env,
  dotenvPath?: string,
): string | undefined {
  if (env[key]) return env[key];
  const confDir = env.HIMMEL_CONFIG_DIR || join(env.HOME || homedir(), '.himmel');
  const profile = profileFilePath(confDir, env.HIMMEL_PROFILE);
  const files = [join(confDir, 'himmel.conf.local'), ...(profile ? [profile] : []), join(confDir, 'himmel.conf')];
  for (const file of files) {
    const value = readDotenvKey(file, key);
    if (value) return value;
  }
  const installFile = dotenvPath ?? join(primaryCheckout(), '.env');
  if (!dotenvPath && process.env.JIRA_TEST_NO_INSTALL_ENV) return undefined;
  return readDotenvKey(installFile, key);
}

function primaryCheckout(): string {
  const here = dirname(fileURLToPath(import.meta.url));
  const common = execFileSync('git', ['-C', here, 'rev-parse','--path-format=absolute', '--git-common-dir'], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).trim();
  return dirname(common);
}

function unquote(value: string): string {
  const first = value[0];
  return value.length >= 2 && (first === '"' || first === "'") && value.endsWith(first) ? value.slice(1, -1) : value;
}

function isDirectory(path: string): boolean {
  return existsSync(path) && statSync(path).isDirectory();
}

function readDotenvKey(path: string, key: string): string | undefined {
  if (!existsSync(path)) return undefined;
  for (const line of readFileSync(path, 'utf8').split('\n')) {
    const trimmed = line.trim();
    if (!trimmed || trimmed.startsWith('#') || !trimmed.includes('=')) continue;
    const [k, ...rest] = trimmed.split('=');
    if (k.trim() === key) return unquote(rest.join('=').trim()) || undefined;
  }
  return undefined;
}
