// live-test-guard.ts — the live-test guard; imports env-file.ts only, never client.ts, so client.ts can call it without a cycle.
import { spawnSync } from 'node:child_process';
import { appendFileSync, mkdirSync, readFileSync, readlinkSync } from 'node:fs';
import { homedir } from 'node:os';
import { basename, dirname, isAbsolute, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { readEnvFile, sameJiraBase, stationJiraBaseUrl, underTest } from './env-file.js';

const PROJECT_KEY = /^[A-Z][A-Z0-9]+$/;
const OWN_KEYS = /^([A-Z][A-Z0-9]+-[0-9]+)(,[A-Z][A-Z0-9]+-[0-9]+)*$/;

/** The marker value's grammar: `none`, or a comma list of ticket keys. null = malformed. */
export function parseOwnKeys(value: string): string[] | null {
  if (value === 'none') return [];
  return OWN_KEYS.test(value) ? value.split(',') : null;
}

/** The layers himmelctl/lib/behaviour-config.js reads for the Setup page: local, station profile, conf; the profile name never from the process env. */
function stationFiles(configDir: string, keys: string[]): NodeJS.ProcessEnv {
  const wanted = new Set(keys);
  const env: NodeJS.ProcessEnv = {};
  const local = join(configDir, 'himmel.conf.local');
  const conf = join(configDir, 'himmel.conf');
  readEnvFile(local, wanted, env);
  const name: NodeJS.ProcessEnv = {};
  readEnvFile(local, new Set(['HIMMEL_PROFILE']), name);
  const profile = name.HIMMEL_PROFILE;
  if (profile && !profile.startsWith('.') && /^[A-Za-z0-9._-]+$/.test(profile)) {
    const link = readLink(conf);
    if (link) readEnvFile(join(dirname(resolve(configDir, link)), 'profiles', `${profile}.conf`), wanted, env);
  }
  readEnvFile(conf, wanted, env);
  return env;
}

/** JIRA_TEST_PROJECT (or `candidate`), valid only when it is a project key and not a work project. */
export function resolveTestProject(configDir: string, candidate?: string): { testProject: string | null; problem: string | null } {
  const station = stationFiles(configDir, ['JIRA_TEST_PROJECT', 'JIRA_PROJECTS', 'JIRA_PROJECT_KEY']);
  const key = candidate ?? station.JIRA_TEST_PROJECT;
  if (!key) return { testProject: null, problem: 'no JIRA_TEST_PROJECT is set in himmel.conf or himmel.conf.local' };
  if (!PROJECT_KEY.test(key)) return { testProject: null, problem: `${key} is not a Jira project key (^[A-Z][A-Z0-9]+$)` };
  const work = (station.JIRA_PROJECTS ?? '').split(',').map((k) => k.trim());
  if (work.includes(key)) return { testProject: null, problem: `${key} is a work project (JIRA_PROJECTS)` };
  if (station.JIRA_PROJECT_KEY === key) return { testProject: null, problem: `${key} is a work project (the station JIRA_PROJECT_KEY)` };
  return { testProject: key, problem: null };
}

const readLink = (path: string): string => {
  try {
    return readlinkSync(path);
  } catch {
    return '';
  }
};

/** `_csg_is_claude`'s three rules (scripts/lib/chokepoint-seam-guard.sh): plain, native versioned, npm. */
export function isClaudeProc(procRoot: string, pid: number): boolean {
  const exe = readLink(join(procRoot, String(pid), 'exe'));
  if (basename(exe) === 'claude' || exe.includes('/claude/versions/')) return true;
  let argv: string[] = [];
  try {
    argv = readFileSync(join(procRoot, String(pid), 'cmdline'), 'utf8').split('\0');
  } catch {
    return false;
  }
  const [a0 = '', a1 = ''] = argv;
  if (a0 && basename(a0) === 'claude') return true;
  return basename(a0) === 'node' && /\/@anthropic-ai\/claude-code\/cli\.m?js$/.test(a1);
}

const homeDirOf = (env: NodeJS.ProcessEnv): string | null => (env.HOME ? join(env.HOME, '.himmel') : null);
const dirOf = (env: NodeJS.ProcessEnv): string | null => env.HIMMEL_CONFIG_DIR || homeDirOf(env);
const recordDirs = (env: NodeJS.ProcessEnv): Set<string> =>
  new Set([homeDirOf(env), dirOf(env)].filter((d): d is string => !!d && isAbsolute(d)));

function parentOf(procRoot: string, pid: number): number | 'gone' | 'malformed' {
  let status: string;
  try {
    status = readFileSync(join(procRoot, String(pid), 'status'), 'utf8');
  } catch (e) {
    const code = (e as NodeJS.ErrnoException).code;
    return code === 'ENOENT' || code === 'ESRCH' ? 'gone' : 'malformed';
  }
  const m = /^PPid:\s*(\d+)\s*$/m.exec(status);
  return m ? Number(m[1]) : 'malformed';
}

function environOf(procRoot: string, pid: number): NodeJS.ProcessEnv | null {
  try {
    const env: NodeJS.ProcessEnv = {};
    for (const kv of readFileSync(join(procRoot, String(pid), 'environ'), 'utf8').split('\0')) {
      const i = kv.indexOf('=');
      if (i > 0) env[kv.slice(0, i)] = kv.slice(i + 1);
    }
    return env;
  } catch {
    return null;
  }
}

const SESSION_ID = /^[A-Za-z0-9][A-Za-z0-9:%_.-]*$/;
const validSessionId = (id: string | undefined): id is string =>
  !!id && id.length <= 240 && !id.includes('..') && SESSION_ID.test(id);

const rawSessionIds = (env: NodeJS.ProcessEnv): string[] =>
  [env.CLAUDE_CODE_SESSION_ID, env.CODEX_THREAD_ID, env.T3_THREAD_ID].filter((id): id is string => !!id);

const sessionIds = (env: NodeJS.ProcessEnv): string[] => rawSessionIds(env).filter(validSessionId);

type SessionMark = { own: string; configDir: string };

function sessionMarks(ids: Iterable<string>, dir: string): SessionMark[] | null {
  const marks: SessionMark[] = [];
  for (const id of ids) {
    try {
      for (const line of readFileSync(join(dir, 'state', 'live-test', id), 'utf8').split('\n')) {
        if (!line) continue;
        const tab = line.indexOf('\t');
        const rawDir = tab === -1 ? dir : (line.slice(tab + 1) || dir);
        if (!isAbsolute(rawDir)) return null;
        marks.push({ own: tab === -1 ? line : line.slice(0, tab), configDir: resolve(rawDir) });
      }
    } catch (e) {
      if ((e as NodeJS.ErrnoException).code !== 'ENOENT') return null;
    }
  }
  return marks;
}

function ownSessionId(env: NodeJS.ProcessEnv, procRoot: string, pid: number): string | null {
  const raw = rawSessionIds(env);
  if (raw.some((id) => !validSessionId(id))) return null;
  const ids = [...new Set(raw.reverse())];
  if (ids.length <= 1 || underTest(env)) return ids[0] ?? null;
  const farthest = new Map(ids.map((id) => [id, 0]));
  let step = 0;
  let next = parentOf(procRoot, pid);
  while (typeof next === 'number' && next > 0) {
    const anc = next;
    next = parentOf(procRoot, anc);
    if (next === 'gone') break;
    step += 1;
    const theirs = environOf(procRoot, anc);
    if (!theirs) continue;
    for (const id of sessionIds(theirs)) {
      if (farthest.has(id)) farthest.set(id, step);
    }
  }
  let best = ids[0];
  let bestDepth = farthest.get(best) ?? 0;
  for (const id of ids.slice(1)) {
    const depth = farthest.get(id) ?? 0;
    if (depth < bestDepth) {
      best = id;
      bestDepth = depth;
    }
  }
  return best;
}

function ancestorEnvDirsAgree(env: NodeJS.ProcessEnv, procRoot: string, pid: number, expected: string): boolean {
  if (underTest(env)) return true;
  let next = parentOf(procRoot, pid);
  while (typeof next === 'number' && next > 0) {
    const anc = next;
    next = parentOf(procRoot, anc);
    if (next === 'gone') break;
    if (!isClaudeProc(procRoot, anc)) continue;
    const theirs = environOf(procRoot, anc);
    if (!theirs) return false;
    if (!theirs.HIMMEL_JIRA_LIVE_TEST) continue;
    const d = dirOf(theirs);
    if (!d || !isAbsolute(d) || resolve(d) !== expected) return false;
  }
  return next !== 'malformed';
}

/** Append this session's mark; every mark is intersected with the others, so a later one can only narrow. */
export function markSession(value: string, opts: { env?: NodeJS.ProcessEnv; procRoot?: string; pid?: number } = {}): void {
  const own = value.startsWith('own=') ? value.slice(4) : '';
  if (parseOwnKeys(own) === null) throw new Error(`jira: live test mark refused: ${value} is not own=<KEY>[,<KEY>] or own=none.`);
  const env = opts.env ?? process.env;
  const procRoot = opts.procRoot ?? '/proc';
  const pid = opts.pid ?? process.pid;
  const id = ownSessionId(env, procRoot, pid);
  const existing = liveTestContext({ env, procRoot, pid });
  const anchored = liveTestContext({ env: { ...env, HIMMEL_JIRA_LIVE_TEST: '', HIMMEL_CONFIG_DIR: '' }, procRoot, pid }).set;
  const target = existing.set ? existing.configDir : dirOf(env);
  const home = homeDirOf(env);
  if (!id || !target || !isAbsolute(target) || (!anchored && (!home || !isAbsolute(home)))) {
    throw new Error('jira: live test mark refused: no session id or config dir is known, so nothing may be written. Report it and stop.');
  }
  const markedDir = resolve(target);
  const dirs = new Set([...recordDirs(env), markedDir]);
  if (!ancestorEnvDirsAgree(env, procRoot, pid, markedDir)) {
    throw new Error('jira: live test mark refused: marked claude ancestors disagree on config dir, so nothing may be written. Report it and stop.');
  }
  if (/[\r\n\t]/.test(markedDir)) {
    throw new Error('jira: live test mark refused: config dir holds a tab or newline, so nothing may be written. Report it and stop.');
  }
  for (const dir of dirs) {
    mkdirSync(join(dir, 'state', 'live-test'), { recursive: true });
    appendFileSync(join(dir, 'state', 'live-test', id), `${own}\t${markedDir}\n`);
  }
}

/**
 * Is this process a live test? The marker is the union of the own env, the session's record
 * (`jira live-test --mark`; session ids from every ancestor, config dirs from claude ancestors and those with a session id) and every claude ancestor's exec-time environ; the own keys are the intersection of every value present (`none` or a malformed
 * value adds the empty set). The config dir is the outermost marked ancestor's, else the first recorded mark's, else the own env's.
 * A malformed or unreadable status or an unreadable claude environ is marked with no keys and no config dir; a
 * vanished ancestor ends the walk. Under the vitest harness (underTest(env)) the walk is skipped.
 */
export function liveTestContext(opts: { procRoot?: string; env?: NodeJS.ProcessEnv; pid?: number } = {}): {
  set: boolean; ownKeys: string[]; configDir: string | null;
} {
  const env = opts.env ?? process.env;
  const procRoot = opts.procRoot ?? '/proc';
  const values: string[] = [];
  let configDir: string | null = null;
  let failed = false;
  if (env.HIMMEL_JIRA_LIVE_TEST) {
    values.push(env.HIMMEL_JIRA_LIVE_TEST);
    configDir = dirOf(env);
  }
  const ancestorIds: string[] = [];
  const ancestorDirs: string[] = [];
  let ancestorMarked = false;
  if (!underTest(env)) {
    let next = parentOf(procRoot, opts.pid ?? process.pid);
    while (typeof next === 'number' && next > 0) {
      const pid = next;
      next = parentOf(procRoot, pid);
      if (next === 'gone') break;
      const claude = isClaudeProc(procRoot, pid);
      const theirs = environOf(procRoot, pid);
      if (!theirs) { failed ||= claude; continue; }
      const theirIds = sessionIds(theirs);
      ancestorIds.unshift(...theirIds);
      if (claude || theirIds.length > 0) ancestorDirs.unshift(...recordDirs(theirs));
      if (!claude || !theirs.HIMMEL_JIRA_LIVE_TEST) continue;
      values.push(theirs.HIMMEL_JIRA_LIVE_TEST);
      configDir = dirOf(theirs);
      ancestorMarked = true;
    }
    if (next === 'malformed') failed = true;
  }
  const ids = new Set([...ancestorIds, ...sessionIds(env)]);
  const dirs = new Set([...ancestorDirs, ...recordDirs(env)]);
  let markConfigDir: string | null = null;
  for (const d of dirs) {
    const marks = sessionMarks(ids, d);
    if (!marks) failed = true;
    else if (marks.length > 0) {
      for (const m of marks) {
        values.push(m.own);
        if (!markConfigDir) markConfigDir = m.configDir;
        else if (markConfigDir !== m.configDir) failed = true;
      }
    }
  }
  if (ancestorMarked) {
    if (markConfigDir && (!configDir || !isAbsolute(configDir) || resolve(configDir) !== markConfigDir)) failed = true;
  } else if (markConfigDir) {
    configDir = markConfigDir;
  }
  if (failed) return { set: true, ownKeys: [], configDir: null };
  if (values.length === 0) return { set: false, ownKeys: [], configDir: null };
  const sets = values.map((v) => parseOwnKeys(v) ?? []);
  return { set: true, ownKeys: sets[0].filter((k) => sets.every((s) => s.includes(k))), configDir };
}

/** The one config dir every test-project question reads: marked, the context's; else the loadEnvFile rule. */
export function testProjectConfigDir(env: NodeJS.ProcessEnv = process.env): string | null {
  const ctx = liveTestContext({ env });
  if (ctx.set) return ctx.configDir;
  return env.HIMMEL_CONFIG_DIR || join(env.HOME || homedir(), '.himmel');
}

export function isTestProject(project: string): boolean {
  const dir = testProjectConfigDir();
  return dir !== null && resolveTestProject(dir).testProject === project;
}

export type WriteTargets =
  | { kind: 'read' }
  | { kind: 'targets'; project?: { key?: string; id?: string }; issues: string[]; links?: string[]; versions?: string[] }
  | { kind: 'unknown' };

const ID_OR_KEY = '(?:[A-Z][A-Z0-9]+-[0-9]+|[0-9]+)';
const ISSUE_REF = new RegExp(`^${ID_OR_KEY}$`);
const ISSUE_ROUTE = new RegExp(`^/issue/(${ID_OR_KEY})(?:/(?:comment|transitions|assignee|watchers|worklog|attachments)(?:/[0-9]+)?)?$`);
const UNWATCH = new RegExp(`^/issue/(${ID_OR_KEY})/watchers\\?accountId=[A-Za-z0-9:%-]+$`);
const UNKNOWN: WriteTargets = { kind: 'unknown' };

const obj = (v: unknown): Record<string, unknown> => (v && typeof v === 'object' ? v as Record<string, unknown> : {});
const refOf = (v: unknown): unknown => obj(v).key ?? obj(v).id;

function bodyLinks(body: unknown): unknown[] | null {
  const fields = obj(obj(body).fields);
  const update = obj(obj(body).update);
  const sides = (link: unknown): unknown[] =>
    [obj(link).inwardIssue, obj(link).outwardIssue].filter((s) => s !== undefined).map(refOf);
  const ops = (v: unknown, op: string): unknown[] | null => {
    if (v === undefined) return [];
    if (!Array.isArray(v) || !v.every((o) => Object.keys(obj(o)).length === 1 && obj(o)[op] !== undefined)) return null;
    return v.map((o) => obj(o)[op]);
  };
  const parentSets = ops(update.parent, 'set');
  const linkAdds = ops(update.issuelinks, 'add');
  if (!parentSets || !linkAdds) return null;
  const refs: unknown[] = fields.parent !== undefined ? [refOf(fields.parent)] : [];
  refs.push(...parentSets.map(refOf));
  for (const l of Array.isArray(fields.issuelinks) ? fields.issuelinks : []) refs.push(...sides(l));
  for (const add of linkAdds) refs.push(...sides(add));
  return refs;
}

function issueRefs(refs: unknown[]): string[] | null {
  const out = refs.map((r) => (typeof r === 'number' ? String(r) : r));
  return out.every((r): r is string => typeof r === 'string' && ISSUE_REF.test(r)) ? out : null;
}

function targets(issues: unknown[], extra: Omit<Extract<WriteTargets, { kind: 'targets' }>, 'kind' | 'issues'> = {}): WriteTargets {
  const refs = issueRefs(issues);
  return refs ? { kind: 'targets', ...extra, issues: refs } : UNKNOWN;
}

function restWrite(method: string, path: string, body: unknown): WriteTargets {
  if (method === 'DELETE') {
    const unwatch = UNWATCH.exec(path);
    if (unwatch) return targets([unwatch[1]]);
  }
  if (path.includes('?')) return UNKNOWN;
  const issue = ISSUE_ROUTE.exec(path);
  const links = bodyLinks(body);
  if (issue && ['PUT', 'POST', 'DELETE'].includes(method)) return links ? targets([issue[1], ...links]) : UNKNOWN;
  if (method === 'POST' && path === '/issue') {
    const project = obj(obj(obj(body).fields).project);
    if (!links) return UNKNOWN;
    if (typeof project.key === 'string') return targets(links, { project: { key: project.key } });
    if (typeof project.id === 'string' || typeof project.id === 'number') return targets(links, { project: { id: String(project.id) } });
    return UNKNOWN;
  }
  if (method === 'POST' && path === '/issueLink') {
    const b = obj(body);
    return targets([refOf(b.inwardIssue), refOf(b.outwardIssue)]);
  }
  const link = /^\/issueLink\/([0-9]+)$/.exec(path);
  if (method === 'DELETE' && link) return { kind: 'targets', issues: [], links: [link[1]] };
  if (method === 'POST' && path === '/version') {
    const b = obj(body);
    if (typeof b.project === 'string') return { kind: 'targets', project: { key: b.project }, issues: [] };
    if (typeof b.projectId === 'string' || typeof b.projectId === 'number') return { kind: 'targets', project: { id: String(b.projectId) }, issues: [] };
    return UNKNOWN;
  }
  const version = /^\/version\/([0-9]+)(\/move)?$/.exec(path);
  if (version && (version[2] ? method === 'POST' : method === 'PUT')) return { kind: 'targets', issues: [], versions: [version[1]] };
  return UNKNOWN;
}

function agileWrite(method: string, path: string, body: unknown): WriteTargets {
  const b = obj(body);
  const named = Array.isArray(b.issues) && b.issues.length > 0 ? b.issues as unknown[] : null;
  if (!named || path.includes('?')) return UNKNOWN;
  if (method === 'PUT' && path === '/issue/rank') {
    return targets([...named, ...[b.rankBeforeIssue, b.rankAfterIssue].filter((r) => r !== undefined)]);
  }
  if (method === 'POST' && (path === '/backlog/issue' || /^\/sprint\/[0-9]+\/issue$/.test(path))) return targets(named);
  return UNKNOWN;
}

export function isJiraRead(apiBase: string, method: string, path: string): boolean {
  return method === 'GET' || (method === 'POST' && apiBase === '/rest/api/3' && path === '/search/approximate-count');
}

/**
 * Every issue or project a request writes, by the spec's route table: one anchored pattern per row, the
 * query string refused except the one unwatch shape. A route the table does not hold is `unknown`.
 */
export function writeTargets(apiBase: string, method: string, path: string, body: unknown): WriteTargets {
  if (isJiraRead(apiBase, method, path)) return { kind: 'read' };
  if (apiBase === '/rest/api/3') return restWrite(method, path, body);
  if (apiBase === '/rest/agile/1.0') return agileWrite(method, path, body);
  return UNKNOWN;
}

/** An upload URL as (apiBase, path) under `baseUrl`; null when it is not under the base (another instance). */
export function splitUploadUrl(url: string, baseUrl: string): { apiBase: string; path: string } | null {
  const base = `${baseUrl.replace(/\/+$/, '')}/`;
  if (!url.startsWith(base)) return null;
  const rest = url.slice(base.length - 1);
  for (const apiBase of ['/rest/api/3', '/wiki']) {
    if (rest.startsWith(`${apiBase}/`)) return { apiBase, path: rest.slice(apiBase.length) };
  }
  return { apiBase: '', path: rest };
}

const hostOf = (url: string): string | null => {
  try {
    return new URL(url).hostname;
  } catch {
    return null;
  }
};

/** A loopback Jira is a local stub: it cannot reach the real one. */
export function jiraIsLoopback(url: string): boolean {
  const host = hostOf(url);
  return host === 'localhost' || host === '127.0.0.1' || host === '[::1]' || host === '::1';
}

export function jiraIsUnreachable(url: string): boolean {
  return jiraIsLoopback(url) || (hostOf(url) ?? '').endsWith('.invalid');
}

const TEST_RUN_GUARD = join(dirname(fileURLToPath(import.meta.url)), '../../lib/test-run-guard');

/** Would a post to `url` be a test on the station writing the real Jira? Loopback never asks; only exit 77 refuses. */
export function testJiraPostRefused(what: string, url: string = process.env.JIRA_BASE_URL ?? ''): boolean {
  if (jiraIsLoopback(url)) return false;
  const r = spawnSync('bash', [TEST_RUN_GUARD, 'check', '--real', `jira-${what.replace(/ /g, '-')}-comment`], { stdio: ['ignore', 'inherit', 'inherit'] });
  return r.status === 77;
}

/**
 * A test on the station never posts to the real Jira, whatever its release root. `what` names the
 * command in the refusal ("release leaks", "create"). Only exit 77 refuses.
 */
export function refuseTestJiraPost(what: string): void {
  if (testJiraPostRefused(what)) throw new Error(`${what}: refused, nothing was posted`);
}

type Get = <T>(path: string) => Promise<T>;
const REFUSED = 'jira: live-test write refused:';
const NO_DIR = 'the live-test config dir could not be read from the marked claude ancestor';

async function offendingProjects(
  write: Extract<WriteTargets, { kind: 'targets' }>, test: string, ownKeys: string[], read: Get, unreadable: (what: string) => Error,
): Promise<string[]> {
  const out: string[] = [];
  let testId: string | undefined;
  const testProjectId = async (): Promise<string> => (testId ??= String((await read<{ id?: unknown }>(`/project/${test}`)).id));
  if (write.project?.key !== undefined && write.project.key !== test) out.push(write.project.key);
  if (write.project?.id !== undefined && write.project.id !== await testProjectId()) out.push(`id ${write.project.id}`);
  const issues = [...write.issues];
  for (const id of write.links ?? []) {
    const link = obj(await read<unknown>(`/issueLink/${id}`));
    const sides = issueRefs([refOf(link.inwardIssue), refOf(link.outwardIssue)]);
    if (!sides) throw unreadable(`/issueLink/${id}`);
    issues.push(...sides);
  }
  const issueScopedRoute = write.project === undefined;
  for (const ref of issues) {
    if (issueScopedRoute && ownKeys.includes(ref)) continue;
    const key = obj(obj(obj(await read<unknown>(`/issue/${ref}?fields=project`)).fields).project).key;
    if (typeof key !== 'string') throw unreadable(`/issue/${ref}?fields=project`);
    if (key !== test) out.push(key);
  }
  for (const id of write.versions ?? []) {
    const projectId = obj(await read<unknown>(`/version/${id}`)).projectId;
    if (projectId === undefined) throw unreadable(`/version/${id}`);
    if (String(projectId) !== await testProjectId()) out.push(`id ${String(projectId)}`);
  }
  return [...new Set(out)];
}

/**
 * Under the live-test marker, a write reaches the network only when every target is in the test project
 * or is an own key on an issue-scoped route. Unmarked it returns at once (no read). `baseUrl` is the
 * request's base; `get` reads `/rest/api/3<path>` without re-entering the guard. Throws the refusal.
 */
export async function liveTestGuard(apiBase: string, method: string, path: string, body: unknown, baseUrl: string, get: Get): Promise<void> {
  const ctx = liveTestContext();
  if (!ctx.set) return;
  const write = writeTargets(apiBase, method, path, body);
  if (write.kind === 'read' || jiraIsUnreachable(baseUrl)) return;
  const { testProject: test, problem } = ctx.configDir ? resolveTestProject(ctx.configDir) : { testProject: null, problem: NO_DIR };
  if (!test || !ctx.configDir) {
    throw new Error(`${REFUSED} this is a live test (HIMMEL_JIRA_LIVE_TEST) but no valid Jira test project is configured: ${problem}. ` +
      'Ask the operator to run: himmelctl config set jira.testProject <KEY>.');
  }
  const raw = stationJiraBaseUrl(ctx.configDir, { profileFromEnv: false });
  const station = raw && hostOf(raw) ? raw : null;
  if (!station || !sameJiraBase(baseUrl, station)) {
    throw new Error(`${REFUSED} this request goes to ${baseUrl}, not the station's Jira (${station ?? 'no station Jira URL is configured'}); ` +
      `a live test writes only to ${test} on the station's own instance.`);
  }
  const route = `${method} ${apiBase}${path}`;
  const routeRefusal = (why = ''): Error =>
    new Error(`${REFUSED} ${route} is not a write the live-test guard can tie to one project${why}, so it never runs under a live test (test project ${test}).`);
  if (write.kind === 'unknown') throw routeRefusal();
  const read: Get = async <T>(p: string): Promise<T> => {
    try {
      return await get<T>(p);
    } catch (e) {
      throw routeRefusal(` (the read GET /rest/api/3${p} failed: ${(e as Error).message})`);
    }
  };
  const unreadable = (p: string): Error => routeRefusal(` (the read GET /rest/api/3${p} named no project)`);
  const off = await offendingProjects(write, test, ctx.ownKeys, read, unreadable);
  if (off.length > 0) {
    throw new Error(`${REFUSED} ${route} targets project ${off.join(', ')}; a live test writes only to the test project ${test} ` +
      `(JIRA_TEST_PROJECT) or to this brief's own tickets. Use --project ${test}, or an issue in ${test}.`);
  }
}

export async function liveTestUploadGuard(url: string, baseUrl: () => string, get: Get): Promise<void> {
  if (!liveTestContext().set) return;
  const base = baseUrl();
  const split = splitUploadUrl(url, base);
  await liveTestGuard(split?.apiBase ?? '', 'POST', split?.path ?? '', undefined, split ? base : url, get);
}
