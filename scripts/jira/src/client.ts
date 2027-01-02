import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { basename, dirname, join } from 'node:path';
import { resolveSecrets } from '../../lib/resolve-secrets.mjs';
import { checkJiraDestination as checkDestination } from '../src/jira-destination.mjs';
import { envFilePath, profileFilePath, readEnvFile, sameJiraBase, stationJiraBaseUrl, underTest } from './env-file.js';
import { keptKey, projectJira, siteOf, type ProjectJira } from './project-jira.js';
import { isJiraRead, jiraIsLoopback, liveTestGuard, liveTestUploadGuard, testJiraPostRefused } from './live-test-guard.js';
import { addOnly, mechanismOf, preRead, recordVersionWrite, requestedSet, setOf, versionWriteScope, type Getter, type WriteRequest } from './release/version-writes.js';
import { withLockAsync } from './release/ledger.js';
import type { Leave } from './release/leave.js';

const DOTENV_KEYS = new Set([
  'JIRA_BASE_URL', 'JIRA_EMAIL', 'JIRA_API_TOKEN', 'JIRA_PROJECT_KEY',
  'JIRA_SEVERITY_FIELD', 'JIRA_BOARD_ID', 'CONFLUENCE_EMAIL', 'CONFLUENCE_API_TOKEN',
]);

const CONFIG_KEYS = new Set(['JIRA_BASE_URL', 'JIRA_EMAIL', 'JIRA_PROJECT_KEY', 'JIRA_ALLOW_HOST', 'FLEET_ASSIGNEES']);

const PROFILE_KEYS = new Set(['JIRA_EMAIL', 'JIRA_PROJECT_KEY']);

const RESOLVED_KEYS = ['JIRA_EMAIL', 'JIRA_API_TOKEN', 'CONFLUENCE_EMAIL', 'CONFLUENCE_API_TOKEN'];

const TOKENS = ['JIRA_API_TOKEN', 'CONFLUENCE_API_TOKEN'];

let projectOwnsJira = false;
/** Why no key may be sent; empty when one may. */
let keyRefused = '';

/** Address, email and key all come from the project, and a key goes only to the host it was saved for. */
function takeProjectJira(own: ProjectJira): void {
  const env = process.env;
  const site = siteOf(own.url);
  const stray = TOKENS.filter((k) => env[k]);
  const held = resolveSecrets(own.top, TOKENS, { ...Object.fromEntries(TOKENS.map((n) => [n, ''])), CREDENTIALS_DIRECTORY: '' }, ['--project']);
  const jira = keptKey(held.JIRA_API_TOKEN);
  for (const k of TOKENS) {
    const kept = keptKey(held[k]);
    env[k] = site !== '' && kept.site === site ? kept.key : '';
  }
  env.JIRA_BASE_URL = own.url;
  env.JIRA_EMAIL = own.email;
  env.CONFLUENCE_EMAIL = env.CONFLUENCE_API_TOKEN ? own.email : '';
  env.JIRA_PROJECT_KEY ||= own.key;
  const missing = [
    ...(own.url ? [] : ['its address (JIRA_BASE_URL)']),
    ...(own.email ? [] : ['its email (JIRA_EMAIL)']),
    ...(jira.key ? [] : ['its key (JIRA_API_TOKEN; or the keyring is locked)']),
  ];
  if (stray.length > 0) {
    keyRefused = `This project names a Jira of its own, and nobody knows whether ${stray.join(' and ')} of the environment belongs to it. ` +
      'Take it out of the environment, or set JIRA_BASE_URL, JIRA_EMAIL and JIRA_API_TOKEN there together. Nothing was sent.';
  } else if (missing.length > 0) {
    keyRefused = `This project names a Jira of its own, and ${missing.join(' and ')} is missing. ` +
      'The one for the whole computer is not taken instead. Save it for this project on the keys and settings pages of Himmel. Nothing was sent.';
  } else if (!env.JIRA_API_TOKEN) {
    keyRefused = `The key of this project was saved for ${jira.site || 'no address'}, and the project names ${site || own.url} now. ` +
      'If that is right, save a key for the new address on the keys page of Himmel. Nothing was sent.';
  }
}

function resolveFromKeyring(root: string, names: string[]): void {
  const missing = names.filter((k) => !process.env[k]);
  if (missing.length === 0) return;
  for (const [k, v] of Object.entries(resolveSecrets(root, missing))) process.env[k] ||= v;
}

export function loadEnvFile(envPath: string): void {
  const confDir = process.env.HIMMEL_CONFIG_DIR || join(process.env.HOME || homedir(), '.himmel');
  const own = projectJira();
  const given = process.env;
  projectOwnsJira = !!(own && (own.url || own.email)) && !(given.JIRA_BASE_URL && given.JIRA_EMAIL && given.JIRA_API_TOKEN);
  keyRefused = '';
  if (own && projectOwnsJira) {
    takeProjectJira(own);
    for (const file of ['himmel.conf.local', 'himmel.conf']) readEnvFile(join(confDir, file), new Set(['JIRA_ALLOW_HOST', 'FLEET_ASSIGNEES']));
    readEnvFile(join(own.top, '.env'), new Set(['JIRA_PROJECT_KEY']));
    return;
  }
  const station = stationJiraBaseUrl(confDir, { profileFromEnv: true, envPath });
  const elsewhere = !!given.JIRA_BASE_URL && !!station && !sameJiraBase(given.JIRA_BASE_URL, station);
  const ownLogin = !!given.JIRA_BASE_URL && !!given.JIRA_API_TOKEN && !station;
  if (elsewhere && !given.JIRA_API_TOKEN) {
    keyRefused = `JIRA_BASE_URL of the environment names ${siteOf(given.JIRA_BASE_URL ?? '') || 'no address'}, and the saved key belongs to ${siteOf(station)}. ` +
      'Set JIRA_EMAIL and JIRA_API_TOKEN for it in the environment too, or take JIRA_BASE_URL out. Nothing was sent.';
  }
  if (station) process.env.JIRA_BASE_URL ||= station;
  if (own?.key) process.env.JIRA_PROJECT_KEY ||= own.key;
  readEnvFile(join(confDir, 'himmel.conf.local'), CONFIG_KEYS);
  const profile = profileFilePath(confDir, process.env.HIMMEL_PROFILE);
  if (profile) readEnvFile(profile, PROFILE_KEYS);
  readEnvFile(join(confDir, 'himmel.conf'), CONFIG_KEYS);
  if (own) readEnvFile(join(own.top, '.env'), new Set(['JIRA_PROJECT_KEY']));
  const forJira = (k: string): boolean => !k.startsWith('CONFLUENCE_');
  resolveFromKeyring(dirname(envPath), elsewhere || ownLogin ? RESOLVED_KEYS.filter(forJira) : RESOLVED_KEYS);
  readEnvFile(envPath, elsewhere ? new Set([...DOTENV_KEYS].filter(forJira)) : DOTENV_KEYS);
}

export function normalizeEnv(): void {
  for (const key of [
    'JIRA_BASE_URL',
    'JIRA_ALLOW_HOST',
    'JIRA_EMAIL',
    'JIRA_API_TOKEN',
    'JIRA_PROJECT_KEY',
    'JIRA_SEVERITY_FIELD',
    'JIRA_BOARD_ID',
    'CONFLUENCE_EMAIL',
    'CONFLUENCE_API_TOKEN',
  ]) {
    const raw = process.env[key];
    if (raw === undefined) continue;
    const cleaned = raw.replace(/[\s]+$/, '');
    if (cleaned !== raw) {
      process.stderr.write(
        `jira: warning: stripped trailing whitespace from ${key} ` +
          '(probably from CRLF env file - run dos2unix on the source to silence)\n',
      );
      process.env[key] = cleaned;
    }
  }
}

let envLoaded = false;
function ensureEnvLoaded(): void {
  if (envLoaded) return;
  envLoaded = true;
  if (!underTest()) loadEnvFile(envFilePath());
  normalizeEnv();
}
if (!underTest()) ensureEnvLoaded();

export function checkJiraDestination(raw: string, what: string): string {
  ensureEnvLoaded();
  return checkDestination(raw, what, process.env.JIRA_ALLOW_HOST);
}

export const baseUrl = (): string => {
  ensureEnvLoaded();
  const url = process.env.JIRA_BASE_URL;
  if (!url) {
    throw new Error(
      keyRefused ||
      'JIRA_BASE_URL is not set. Add it to ~/.himmel/himmel.conf (or shell environment; .env is a one-release fallback) ' +
        'and re-run. See .env.example + docs/setup/new-machine.md.',
    );
  }
  return checkJiraDestination(url, 'JIRA_BASE_URL');
};

export const projectKey = (): string => {
  ensureEnvLoaded();
  const key = process.env.JIRA_PROJECT_KEY;
  if (!key && projectOwnsJira) {
    throw new Error('JIRA_PROJECT_KEY is not set for the Jira of this project. Set it there: `himmelctl config set JIRA_PROJECT_KEY <letters> --layer project`.');
  }
  if (!key) {
    throw new Error(
      'JIRA_PROJECT_KEY is not set. Add it to ~/.himmel/himmel.conf (or shell environment) ' +
        'and re-run; `jira config` shows what is set and where it came from. See docs/setup/new-machine.md.',
    );
  }
  return key;
};

export const severityField = (): string | undefined => {
  ensureEnvLoaded();
  return process.env.JIRA_SEVERITY_FIELD || undefined;
};

export const boardId = (): string | undefined => {
  ensureEnvLoaded();
  return process.env.JIRA_BOARD_ID || undefined;
};

/** The settings and the state of the key when this project has a Jira of its own, else null. */
export function ownJira(): { url: string; email: string; key: string; root: string; tokenSet: boolean; refused: string } | null {
  ensureEnvLoaded();
  const own = projectOwnsJira ? projectJira() : null;
  return own && { url: own.url, email: own.email, key: own.key, root: own.root, tokenSet: !!process.env.JIRA_API_TOKEN, refused: keyRefused };
}

export function authHeader(): string {
  ensureEnvLoaded();
  if (keyRefused) throw new Error(keyRefused);
  const email = process.env.JIRA_EMAIL ?? '';
  const token = process.env.JIRA_API_TOKEN ?? '';
  for (const [name, value] of [['JIRA_EMAIL', email], ['JIRA_API_TOKEN', token]]) {
    if (!value) {
      throw new Error(
        `${name} is not set. The email goes in ~/.himmel/himmel.conf; the token goes in the keyring: ` +
          '`himmel-secrets put --stdin JIRA_API_TOKEN` (the value on stdin, never on argv). ' +
          '`jira config` shows whether each is set and where it came from, never the value.',
      );
    }
  }
  return `Basic ${Buffer.from(`${email}:${token}`).toString('base64')}`;
}

export function confluenceAuthHeader(): string {
  ensureEnvLoaded();
  const email = process.env.CONFLUENCE_EMAIL || process.env.JIRA_EMAIL;
  const token = process.env.CONFLUENCE_API_TOKEN;
  if (email && token && !keyRefused) {
    return `Basic ${Buffer.from(`${email}:${token}`).toString('base64')}`;
  }
  return authHeader();
}

export function assertAuthenticated(res: { status: number; headers?: Headers }): void {
  const reason = res.headers?.get('x-seraph-loginreason');
  if (reason === null || reason === undefined || reason === 'OK') return;
  throw new Error(
    `Jira did not accept the API token (HTTP ${res.status}, x-seraph-loginreason: ${reason}). ` +
      'The token is stale, revoked or not the one for this site. It lives in the keyring: ' +
      '`himmel-secrets put --stdin JIRA_API_TOKEN` (the value on stdin, never on argv). ' +
      '`jira config` shows whether the token is set and where it came from, never the value.',
  );
}

export const DEFAULT_REQUEST_DEADLINE_MS = 30_000;
const MAX_REQUEST_DEADLINE_MS = 2_147_483_647;
export function requestDeadlineMs(): number {
  const n = Number(process.env.JIRA_REQUEST_TIMEOUT_MS);
  return Number.isInteger(n) && n > 0 && n <= MAX_REQUEST_DEADLINE_MS ? n : DEFAULT_REQUEST_DEADLINE_MS;
}

export const READ_RETRIES = 3;
export const RETRY_AFTER_CAP_MS = 10_000;
export const RETRY_TOTAL_CAP_MS = 20_000;
export const RETRY_BACKOFF_MS = 200;
const BUSY_STATUSES = new Set([429, 502, 503, 504]);

function retryAfterMs(res: { headers?: Headers }): number | undefined {
  const raw = res.headers?.get('retry-after')?.trim();
  if (!raw) return undefined;
  if (/^\d+(\.\d+)?$/.test(raw)) return Number(raw) * 1000;
  const at = Date.parse(raw);
  return Number.isNaN(at) ? undefined : Math.max(0, at - Date.now());
}

type CauseLike = {
  code?: unknown;
  name?: unknown;
  message?: unknown;
  cause?: unknown;
  errors?: unknown;
  hostname?: unknown;
};

const NETWORK_CODE_PHRASES: Record<string, string> = {
  ENOTFOUND: 'host not found',
  EAI_NONAME: 'host not found',
  EAI_AGAIN: 'DNS lookup failed',
  ECONNREFUSED: 'connection refused',
  ETIMEDOUT: 'connection timed out',
  UND_ERR_CONNECT_TIMEOUT: 'connection timed out',
  UND_ERR_HEADERS_TIMEOUT: 'response headers timed out',
  UND_ERR_BODY_TIMEOUT: 'response body timed out',
  ECONNRESET: 'connection reset',
  UND_ERR_SOCKET: 'connection closed unexpectedly',
  EPIPE: 'connection closed',
  EHOSTUNREACH: 'host unreachable',
  ENETUNREACH: 'network unreachable',
  CERT_HAS_EXPIRED: 'TLS certificate has expired',
  CERT_NOT_YET_VALID: 'TLS certificate is not yet valid',
  DEPTH_ZERO_SELF_SIGNED_CERT: 'TLS self-signed certificate',
  SELF_SIGNED_CERT_IN_CHAIN: 'TLS self-signed certificate',
  UNABLE_TO_VERIFY_LEAF_SIGNATURE: 'TLS certificate verification failed',
  UNABLE_TO_GET_ISSUER_CERT: 'TLS certificate verification failed',
  UNABLE_TO_GET_ISSUER_CERT_LOCALLY: 'TLS certificate verification failed',
  ERR_TLS_CERT_ALTNAME_INVALID: 'TLS certificate hostname mismatch',
  EPROTO: 'TLS handshake failed',
};

export function hostOf(raw: string | undefined): string {
  if (!raw) return 'Jira server';
  try {
    return new URL(raw).host || 'Jira server';
  } catch {
    return 'Jira server';
  }
}

function safeWhat(what: string, url: string): string {
  const space = what.indexOf(' ');
  const method = space > 0 ? what.slice(0, space) : '';
  try {
    const pathname = new URL(url).pathname;
    return method ? `${method} ${pathname}` : pathname;
  } catch {
    return what.split('?')[0] ?? what;
  }
}

function collectCauses(err: unknown): CauseLike[] {
  const nodes: CauseLike[] = [];
  const seen = new Set<unknown>();
  const stack: unknown[] = [err];
  while (stack.length > 0 && seen.size < 16) {
    const cur = stack.pop();
    if (!cur || typeof cur !== 'object' || seen.has(cur)) continue;
    seen.add(cur);
    const c = cur as CauseLike;
    nodes.push(c);
    if (Array.isArray(c.errors)) {
      for (let i = c.errors.length - 1; i >= 0; i--) stack.push(c.errors[i]);
    }
    if (c.cause !== undefined) stack.push(c.cause);
  }
  return nodes;
}

function targetHost(raw: string | undefined, nodes: CauseLike[]): string {
  for (const c of nodes) {
    if (typeof c.hostname === 'string' && /^[A-Za-z0-9._:-]{1,253}$/.test(c.hostname)) return c.hostname;
  }
  return hostOf(raw);
}

function describeNetworkCause(nodes: CauseLike[]): string {
  const codes: string[] = [];
  const names: string[] = [];
  const messages: string[] = [];
  for (const c of nodes) {
    if (typeof c.code === 'string' && c.code) codes.push(c.code);
    if (typeof c.name === 'string' && c.name) names.push(c.name);
    if (typeof c.message === 'string' && c.message) messages.push(c.message);
  }
  for (const code of codes) {
    if (code in NETWORK_CODE_PHRASES) return NETWORK_CODE_PHRASES[code];
    if (code.startsWith('ERR_SSL_') || code.startsWith('ERR_TLS_') || code.includes('CERT_')) return 'TLS handshake failed';
  }
  if (names.includes('TimeoutError') || codes.includes('ABORT_ERR')) return 'request timed out';
  const joined = messages.filter((m) => m !== 'fetch failed').join(' ');
  if (/ECONNREFUSED|connection refused/i.test(joined)) return 'connection refused';
  if (/ENOTFOUND|EAI_NONAME|getaddrinfo/i.test(joined)) return 'host not found';
  if (/ETIMEDOUT|timed out|timeout/i.test(joined)) return 'connection timed out';
  if (/ECONNRESET|socket hang up|other side closed/i.test(joined)) return 'connection reset';
  if (/terminated/i.test(joined)) return 'connection closed unexpectedly';
  if (/EHOSTUNREACH/i.test(joined)) return 'host unreachable';
  if (/ENETUNREACH/i.test(joined)) return 'network unreachable';
  if (/\bbad port\b/i.test(joined)) return 'blocked port';
  if (/\b(tls|ssl|certificate|self[- ]signed|wrong version number|handshake)\b/i.test(joined)) return 'TLS handshake failed';
  const safeCode = codes.find((code) => /^[A-Z0-9_]{2,40}$/.test(code));
  return safeCode ? `network error (${safeCode})` : 'network error';
}

export function formatNetworkError(url: string | undefined, err: unknown): string {
  const nodes = collectCauses(err);
  return `cannot reach ${targetHost(url, nodes)}: ${describeNetworkCause(nodes)}`;
}

async function fetchWithDeadline(
  what: string,
  url: string,
  init: RequestInit,
  isRead: boolean,
  bytes = false,
  caller?: AbortSignal,
): Promise<{ res: Response; body: string | Buffer }> {
  const ms = requestDeadlineMs();
  const label = safeWhat(what, url);
  const stopped = () => new Error(`Jira request aborted by its caller: ${label}`);
  let waited = 0;
  for (let attempt = 0; ; attempt++) {
    if (caller?.aborted) throw stopped();
    let res: Response;
    let body: string | Buffer;
    const deadline = AbortSignal.timeout(ms);
    const signal = caller ? AbortSignal.any([deadline, caller]) : deadline;
    try {
      res = await fetch(url, { ...init, signal });
      body = bytes ? Buffer.from(await res.arrayBuffer()) : await res.text();
    } catch (err) {
      if (caller?.aborted) throw stopped();
      if (!signal.aborted) throw new Error(formatNetworkError(url, err), { cause: err });
      throw new Error(
        `cannot reach ${hostOf(url)}: request timed out after ${ms} ms (${label})` +
          (isRead ? '' : '. The request may have been applied: check Jira before repeating it.'),
        { cause: err },
      );
    }
    if (!isRead || attempt >= READ_RETRIES || !BUSY_STATUSES.has(res.status)) return { res, body };
    const wait = retryAfterMs(res) ?? RETRY_BACKOFF_MS * 2 ** attempt;
    if (wait > RETRY_AFTER_CAP_MS || waited + wait > RETRY_TOTAL_CAP_MS) return { res, body };
    waited += wait;
    await new Promise<void>((ok) => {
      const timer = setTimeout(done, wait);
      function done() { clearTimeout(timer); caller?.removeEventListener('abort', done); ok(); }
      caller?.addEventListener('abort', done, { once: true });
    });
    if (caller?.aborted) throw stopped();
  }
}

export const HOOK_DEADLINE_MS = 5000;

function hookGetter(auth: string): Getter {
  return async <T>(path: string): Promise<T> => {
    const targetUrl = `${baseUrl()}/rest/api/3${path}`;
    const abort = new AbortController();
    let timer: ReturnType<typeof setTimeout> | undefined;
    const deadline = new Promise<never>((_, reject) => {
      timer = setTimeout(() => { abort.abort(); reject(new Error(`cannot reach ${hostOf(targetUrl)}: version-write hook read timed out`)); }, HOOK_DEADLINE_MS);
    });
    const read = async (): Promise<T> => {
      let text: string;
      try {
        const res = await fetch(targetUrl, { method: 'GET', headers: { Authorization: auth, Accept: 'application/json' }, signal: abort.signal });
        if (!res.ok) throw new Error(`HTTP ${res.status}`);
        text = await res.text();
      } catch (err) {
        if (abort.signal.aborted || (err instanceof Error && /^HTTP \d{3}$/.test(err.message))) throw err;
        throw new Error(formatNetworkError(targetUrl, err), { cause: err });
      }
      return JSON.parse(text) as T;
    };
    try {
      return await Promise.race([read(), deadline]);
    } finally {
      clearTimeout(timer);
    }
  };
}

async function beginVersionWrite(
  apiBase: string, method: string, path: string, body: unknown, auth: string, writer: string | undefined, before?: string[],
): Promise<((response: unknown) => Promise<void>) | null> {
  try {
    if (!versionWriteScope(apiBase, method, path, body)) return null;
    const req: WriteRequest = { apiBase, method, path, body, writer, get: hookGetter(auth) };
    const pre = await preRead(req, process.env, before);
    if (!pre) return null;
    return async (response) => {
      try {
        await recordVersionWrite(req, response, pre);
      } catch {
      }
    };
  } catch {
    return null;
  }
}

let testWriteRefused: boolean | undefined;
function refuseTestWrite(what: string, url: string): void {
  if (jiraIsLoopback(url)) return;
  testWriteRefused ??= testJiraPostRefused('write', url);
  if (testWriteRefused) throw new Error(`${what}: refused, nothing was posted`);
}

export const FIX_VERSION_LOCK_WAIT_MS = 10_000;

const ownAdds = new Map<string, Set<string>>();

export const fixVersionLockDir = (key: string): string => join(homedir(), '.himmel', 'locks', 'fixversion', key);

async function underKeyLock<T>(key: string, fn: () => Promise<T>): Promise<T> {
  const dir = fixVersionLockDir(key);
  mkdirSync(dir, { recursive: true });
  const deadline = Date.now() + FIX_VERSION_LOCK_WAIT_MS;
  for (;;) {
    let entered = false;
    try {
      return await withLockAsync(dir, () => { entered = true; return fn(); }, 0);
    } catch (e) {
      if (entered || !/ is held; retry(?: \(process .*\))?$/.test((e as Error).message)) throw e;
    }
    if (Date.now() >= deadline) throw new Error(`${key}: another Fix Version write is running; retry`);
    await new Promise((ok) => setTimeout(ok, 50));
  }
}

async function leaveGuard(key: string, body: unknown, auth: string, writer: string | undefined, leave: Leave | undefined): Promise<string[] | undefined> {
  const { declsFor, leaveGate } = await import('./release/leave.js');
  const decls = declsFor(key);
  if (decls !== 'unreadable' && decls.length === 0) return undefined;
  let before: string[];
  try {
    before = await setOf(hookGetter(auth), key);
  } catch (e) {
    if (addOnly(body)) return undefined;
    throw new Error(`${key}: the Fix Version write is refused, nothing was written: the versions ${key} holds cannot be read (${(e as Error).message})`);
  }
  const verdict = leaveGate({ key, before, after: requestedSet(before, body), mechanism: mechanismOf(writer), leave, ownAdds: ownAdds.get(key) ?? new Set() }, decls);
  if (!verdict.ok) throw new Error(verdict.reason);
  return before;
}

function noteOwnAdds(key: string, before: string[] | undefined, body: unknown): void {
  if (!before) return;
  const after = requestedSet(before, body) ?? [];
  const mine = ownAdds.get(key) ?? new Set<string>();
  for (const v of before) if (!after.includes(v)) mine.delete(v);
  for (const v of after) if (!before.includes(v)) mine.add(v);
  ownAdds.set(key, mine);
}

export async function requestAt<T>(
  apiBase: string,
  method: string,
  path: string,
  body?: unknown,
  auth: string = authHeader(),
  writer?: string,
  opts: { signal?: AbortSignal; leave?: Leave } = {},
): Promise<T> {
  const base = baseUrl();
  const url = `${base}${apiBase}${path}`;
  await liveTestGuard(apiBase, method, path, body, base, hookGetter(auth));
  if (!isJiraRead(apiBase, method, path)) refuseTestWrite(`${method} ${apiBase}${path}`, url);
  const key = versionWriteScope(apiBase, method, path, body)?.key;
  const out = key
    ? await underKeyLock(key, async () => {
        const before = await leaveGuard(key, body, auth, writer, opts.leave);
        const sent = await send<T>(apiBase, method, path, body, auth, writer, opts.signal, before);
        noteOwnAdds(key, before, body);
        return sent;
      })
    : await send<T>(apiBase, method, path, body, auth, writer, opts.signal);
  if (apiBase === '/rest/api/3' && method !== 'GET') await refreshMirror(writtenKeys(method, path, body, out));
  return out;
}

const ISSUE_PATH_KEY = /^\/issue\/([A-Za-z][A-Za-z0-9_]*-\d+)(?=[/?]|$)/;

function writtenKeys(method: string, path: string, body: unknown, out: unknown): string[] {
  if (method === 'POST' && path === '/issue') {
    const key = (out as { key?: string }).key;
    return key ? [key] : [];
  }
  if (method === 'POST' && path === '/issueLink') {
    const link = body as { inwardIssue?: { key?: string }; outwardIssue?: { key?: string } };
    return [link.inwardIssue?.key, link.outwardIssue?.key].filter((k): k is string => !!k);
  }
  const key = ISSUE_PATH_KEY.exec(path)?.[1];
  return key ? [key] : [];
}

async function refreshMirror(keys: string[]): Promise<void> {
  if (keys.length === 0) return;
  try {
    const { refreshMirrorKeys } = await import('./commands/mirror.js');
    await refreshMirrorKeys(keys, request);
  } catch (err) {
    process.stderr.write(`jira mirror: ${keys.join(', ')} not refreshed (${err instanceof Error ? err.message : String(err)}); the write itself succeeded\n`);
  }
}

async function send<T>(
  apiBase: string, method: string, path: string, body: unknown, auth: string, writer: string | undefined,
  signal: AbortSignal | undefined, before?: string[],
): Promise<T> {
  const url = `${baseUrl()}${apiBase}${path}`;
  const record = await beginVersionWrite(apiBase, method, path, body, auth, writer, before);
  const { res, body: text } = await fetchWithDeadline(`${method} ${apiBase}${path}`, url, {
    method,
    headers: {
      Authorization: auth,
      'Content-Type': 'application/json',
      Accept: 'application/json',
    },
    body: body !== undefined ? JSON.stringify(body) : undefined,
  }, isJiraRead(apiBase, method, path), false, signal) as { res: Response; body: string };
  assertAuthenticated(res);
  if (!res.ok) throw new Error(`HTTP ${res.status}: ${text}`);
  const parsed = (text.trim() ? JSON.parse(text) : {}) as T;
  if (record) await record(parsed);
  return parsed;
}

export const request = <T>(method: string, path: string, body?: unknown, writer?: string, opts?: { signal?: AbortSignal; leave?: Leave }) =>
  requestAt<T>('/rest/api/3', method, path, body, undefined, writer, opts);
export const agileRequest = <T>(method: string, path: string, body?: unknown) =>
  requestAt<T>('/rest/agile/1.0', method, path, body);
export const confluenceV2 = <T>(method: string, path: string, body?: unknown) =>
  requestAt<T>('/wiki/api/v2', method, path, body, confluenceAuthHeader());
export const confluenceV1 = <T>(method: string, path: string, body?: unknown) =>
  requestAt<T>('/wiki/rest/api', method, path, body, confluenceAuthHeader());

export async function uploadMultipart(
  url: string,
  filePath: string,
  field = 'file',
  auth: string = authHeader(),
): Promise<unknown> {
  if (!existsSync(filePath)) {
    throw new Error(`attachment not found: ${filePath}`);
  }
  checkJiraDestination(url, 'the upload URL');
  await liveTestUploadGuard(url, baseUrl, hookGetter(auth));
  refuseTestWrite(`POST ${url}`, url);
  const data = readFileSync(filePath);
  const fd = new FormData();
  fd.append(field, new Blob([data]), basename(filePath));

  const { res, body: text } = await fetchWithDeadline(`POST ${url}`, url, {
    method: 'POST',
    headers: {
      Authorization: auth,
      'X-Atlassian-Token': 'no-check',
    },
    body: fd,
  }, false) as { res: Response; body: string };
  assertAuthenticated(res);
  if (!res.ok) throw new Error(`HTTP ${res.status}: ${text.slice(0, 500)}`);
  return text.trim() ? JSON.parse(text) : {};
}

export async function uploadAttachment(issueKey: string, filePath: string): Promise<unknown> {
  const out = await uploadMultipart(
    `${baseUrl()}/rest/api/3/issue/${issueKey}/attachments`,
    filePath,
  );
  await refreshMirror([issueKey]);
  return out;
}

export async function downloadTo(fullUrl: string, outPath: string, auth: string = authHeader()): Promise<number> {
  checkJiraDestination(fullUrl, 'the download URL');
  const { res, body } = await fetchWithDeadline(`GET ${fullUrl}`, fullUrl, { headers: { Authorization: auth } }, true, true);
  const buf = body as Buffer;
  assertAuthenticated(res);
  if (!res.ok) throw new Error(`HTTP ${res.status}: ${buf.toString('utf8', 0, 500)}`);
  writeFileSync(outPath, buf);
  return buf.length;
}

export const myself = (req: typeof request = request): Promise<{ accountId: string }> =>
  req<{ accountId: string }>('GET', '/myself');

export function fleetAssignees(): string[] {
  ensureEnvLoaded();
  return (process.env.FLEET_ASSIGNEES ?? '').split(',').map((s) => s.trim()).filter(Boolean);
}

export async function resolveAccountId(emailOrId: string): Promise<string> {
  if (!emailOrId.includes('@')) return emailOrId;
  const users = await request<Array<{ accountId: string }>>(
    'GET',
    `/user/search?query=${encodeURIComponent(emailOrId)}`,
  );
  if (!users.length) throw new Error(`no Jira user found for "${emailOrId}"`);
  return users[0].accountId;
}

export async function resolveSpaceId(spaceKey: string): Promise<string> {
  const r = await confluenceV2<{ results: Array<{ id: string }> }>(
    'GET',
    `/spaces?keys=${encodeURIComponent(spaceKey)}`,
  );
  if (!r.results?.length) throw new Error(`no Confluence space with key "${spaceKey}"`);
  return r.results[0].id;
}
