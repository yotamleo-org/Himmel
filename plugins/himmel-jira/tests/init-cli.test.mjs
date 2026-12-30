import { describe, it, expect, beforeEach } from 'vitest';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const __dirname = fileURLToPath(new URL('.', import.meta.url));
const initCli = resolve(__dirname, '..', 'lib', 'init-cli.mjs');

let emptyEnv;

beforeEach(() => {
  const dir = mkdtempSync(join(tmpdir(), 'himmel-initcli-'));
  emptyEnv = join(dir, '.env');
  writeFileSync(emptyEnv, '# no jira keys\n');
});

function discover(extraArgs, envOverrides) {
  const env = { ...process.env, JIRA_PROJECT_KEY: '', JIRA_PROJECTS: '', HIMMEL_CONFIG_DIR: join(emptyEnv, '..'), ...envOverrides };
  return spawnSync(process.execPath, [initCli, '--discover', '--env-path', emptyEnv, ...extraArgs], {
    encoding: 'utf8',
    env,
  });
}

describe('init-cli --discover project resolution (portability)', () => {
  it('exits 2 with a hint when no project is configured (no HIMMEL default)', () => {
    const r = discover([], {});
    expect(r.status).toBe(2);
    expect(r.stderr).toContain('no project configured');
    expect(r.stderr).toContain('JIRA_PROJECT_KEY');
    expect(r.stderr).not.toContain('HIMMEL');
  });
});

describe('init-cli --discover with a value still missing', () => {
  it('names the missing value and exits non-zero instead of printing OK', () => {
    const r = discover([], {
      HIMMEL_SECRETS_KEYRING: 'off', CREDENTIALS_DIRECTORY: '', HOME: join(emptyEnv, '..'),
      JIRA_PROJECT_KEY: 'DEMO', JIRA_EMAIL: 'someone@example.invalid', JIRA_BASE_URL: 'http://127.0.0.1:9', JIRA_API_TOKEN: '',
    });
    expect(r.status).toBe(1);
    expect(r.stderr).toContain('JIRA_API_TOKEN');
    expect(r.stdout).toBe('');
  });
});

const KEYRING_STUB = resolve(__dirname, '..', '..', '..', 'scripts', 'lib', 'fixtures', 'keyring-stub.sh');
function stubbedRun(args, items = {}, locked = false, conf = '', opts = {}) {
  const dir = mkdtempSync(join(tmpdir(), 'himmel-initcli-kr-'));
  if (conf) { mkdirSync(join(dir, 'conf')); writeFileSync(join(dir, 'conf', 'himmel.conf'), conf); }
  expect(spawnSync('bash', ['-c', 'TMP="$1"; . "$2"', '_', dir, KEYRING_STUB], { encoding: 'utf8' }).status).toBe(0);
  const store = join(dir, 'keyring.tsv');
  writeFileSync(store, Object.entries(items).map(([k, v]) => `service=himmel key=${k} scope=user\t${v}\n`).join(''));
  const envFile = join(dir, '.env');
  const env = { ...process.env, PATH: `${join(dir, 'kbin')}:${process.env.PATH}`, KSTUB_STORE: store, KSTUB_LOG: join(dir, 'keyring.log'),
    KSTUB_LOCKED: String(locked), DBUS_SESSION_BUS_ADDRESS: `unix:path=${join(dir, 'stub-bus')}`, HIMMEL_CONFIG_DIR: join(dir, 'conf') };
  for (const k of ['JIRA_EMAIL', 'JIRA_API_TOKEN', 'JIRA_BASE_URL', 'JIRA_PROJECT_KEY', 'JIRA_PROJECTS', 'CREDENTIALS_DIRECTORY', 'HIMMEL_SECRETS_KEYRING']) delete env[k];
  const spy = join(dir, 'spy.log');
  if (opts.spy) {
    const sbin = join(dir, 'sbin');
    mkdirSync(sbin);
    const needle = join(dir, 'needle');
    writeFileSync(needle, opts.spy);
    writeFileSync(join(sbin, 'secret-tool'),
      `#!/usr/bin/env bash\n{ printf 'ARGV %s\\n' "$*"; if env | grep -qF -f ${JSON.stringify(needle)}; then echo ENV-LEAK; else echo ENV-CLEAN; fi; } >>${JSON.stringify(spy)}\nexec ${JSON.stringify(join(dir, 'kbin', 'secret-tool'))} "$@"\n`, { mode: 0o755 });
    env.PATH = `${sbin}:${env.PATH}`;
  }
  const r = spawnSync(process.execPath, [initCli, ...args, '--env-path', envFile], { encoding: 'utf8', env, input: opts.input });
  return { r, store, envFile, spy, log: join(dir, 'keyring.log') };
}

describe('init-cli with credentials in the keyring', () => {
  it('--check passes with the token and email only in the keyring', () => {
    const { r, envFile } = stubbedRun(['--check'], { JIRA_EMAIL: 'kr@example.invalid', JIRA_API_TOKEN: 'keyring-fixture-token' });
    expect(r.status).toBe(0);
    expect(r.stdout).toContain('needs-prompt: JIRA_BASE_URL');
    expect(r.stdout).not.toContain('JIRA_API_TOKEN');
    expect(existsSync(envFile)).toBe(false);
  });

  it('--check passes on a migrated station: the email only in himmel.conf, the token only in the keyring, an empty .env', () => {
    const { r, envFile } = stubbedRun(['--check'], { JIRA_API_TOKEN: 'keyring-fixture-token' }, false,
      'JIRA_EMAIL=conf@example.invalid\nJIRA_BASE_URL=https://fixture.invalid\n');
    expect(r.status, r.stderr).toBe(0);
    expect(r.stdout.trim()).toBe('env-ok');
    expect(existsSync(envFile)).toBe(false);
  });

  it('--discover finds the project in himmel.conf on a migrated station (empty .env) instead of exiting 2', () => {
    const { r } = stubbedRun(['--discover'], { JIRA_API_TOKEN: 'keyring-fixture-token' }, false,
      'JIRA_PROJECT_KEY=FIXT\nJIRA_EMAIL=conf@example.invalid\nJIRA_BASE_URL=https://fixture.invalid\n');
    expect(r.stderr).not.toContain('no project configured');
    expect(r.status).not.toBe(2);
  });

  it('--discover names himmel.conf in its no-project hint', () => {
    const { r } = stubbedRun(['--discover']);
    expect(r.status).toBe(2);
    expect(r.stderr).toContain('himmel.conf');
  });

  it('--write-env with the keyring unlocked stores the token there, adds no token .env line, and keeps the email in .env', () => {
    const { r, store, envFile } = stubbedRun(['--write-env', '--email', 'new@example.invalid', '--token', 'new-fixture-token', '--base-url', 'https://fixture.invalid']);
    expect(r.status, r.stderr).toBe(0);
    expect(r.stdout).not.toContain('new-fixture-token');
    expect(readFileSync(envFile, 'utf8')).toBe('JIRA_EMAIL=new@example.invalid\nJIRA_BASE_URL=https://fixture.invalid\n');
    expect(readFileSync(store, 'utf8')).toContain('service=himmel key=JIRA_API_TOKEN scope=user\tnew-fixture-token');
  });

  it('--write-env with the keyring locked writes .env exactly as before', () => {
    const { r, store, envFile } = stubbedRun(['--write-env', '--email', 'new@example.invalid', '--token', 'new-fixture-token'], {}, true);
    expect(r.status, r.stderr).toBe(0);
    expect(r.stdout.trim()).toBe('env-written');
    expect(readFileSync(envFile, 'utf8')).toBe('JIRA_EMAIL=new@example.invalid\nJIRA_API_TOKEN=new-fixture-token\n');
    expect(readFileSync(store, 'utf8')).toBe('');
  });

  const TOK = 'stdin-fixture-token-9f3a';
  const base = ['--write-env', '--email', 'new@example.invalid', '--base-url', 'https://fixture.invalid'];

  it('--token-stdin stores the token from stdin in the keyring; it is in no argv, env, stdout or stderr', () => {
    const { r, store, envFile, spy, log } = stubbedRun([...base, '--token-stdin'], {}, false, '', { input: `${TOK}\n`, spy: TOK });
    expect(r.status, r.stderr).toBe(0);
    expect(readFileSync(store, 'utf8')).toContain(`service=himmel key=JIRA_API_TOKEN scope=user\t${TOK}`);
    expect(readFileSync(envFile, 'utf8')).not.toContain(TOK);
    expect(r.stdout + r.stderr).not.toContain(TOK);
    expect(r.stderr).not.toContain('--token-stdin is preferred');
    expect(readFileSync(log, 'utf8')).not.toContain(TOK);
    const seen = readFileSync(spy, 'utf8');
    expect(seen).toContain('ARGV store');
    expect(seen).not.toContain(TOK);
    expect(seen).toContain('ENV-CLEAN');
    expect(seen).not.toContain('ENV-LEAK');
  });

  it.each([['LF', '\n'], ['CRLF', '\r\n'], ['no newline', '']])('--token-stdin stores the bare token when stdin ends with %s', (_name, tail) => {
    const { r, store } = stubbedRun([...base, '--token-stdin'], {}, false, '', { input: `${TOK}${tail}` });
    expect(r.status, r.stderr).toBe(0);
    expect(readFileSync(store, 'utf8')).toContain(`JIRA_API_TOKEN scope=user\t${TOK}\n`);
  });

  it('--token together with --token-stdin exits 2 and echoes neither value', () => {
    const { r, store } = stubbedRun([...base, '--token', 'argv-fixture-token', '--token-stdin'], {}, false, '', { input: `${TOK}\n` });
    expect(r.status).toBe(2);
    expect(r.stdout + r.stderr).not.toContain('argv-fixture-token');
    expect(r.stdout + r.stderr).not.toContain(TOK);
    expect(readFileSync(store, 'utf8')).toBe('');
  });

  it('--token-stdin with empty stdin is refused with a non-zero exit naming the problem', () => {
    const { r, store } = stubbedRun([...base, '--token-stdin'], {}, false, '', { input: '\n' });
    expect(r.status).not.toBe(0);
    expect(r.stderr).toContain('--token-stdin');
    expect(r.stderr).toContain('empty');
    expect(readFileSync(store, 'utf8')).toBe('');
  });

  it('--token still works but prints a one-line stderr notice that never echoes the token', () => {
    const { r, store } = stubbedRun([...base, '--token', 'argv-fixture-token']);
    expect(r.status, r.stderr).toBe(0);
    expect(readFileSync(store, 'utf8')).toContain('argv-fixture-token');
    expect(r.stderr.trim().split('\n')).toHaveLength(1);
    expect(r.stderr).toContain('--token-stdin is preferred');
    expect(r.stderr).not.toContain('argv-fixture-token');
    expect(r.stdout).not.toContain('argv-fixture-token');
  });
});
