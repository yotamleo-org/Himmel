// Who may use the chief-only options of the release tool. A Claude or Codex thread in T3 is
// judged by its process tree, T3's database and chief-target.json, never by a variable of the
// call, and an Antigravity worker thread is refused. Everywhere else HIMMEL_CONSOLE=1 marks the
// chief, as before.
import { execFileSync } from 'node:child_process';
import { existsSync, readFileSync, readlinkSync } from 'node:fs';
import { basename, dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { agyRole, MAX_HOPS, passwdHome } from './fence-ancestry.js';

export interface ChiefCall {
  chief: boolean;
  /** The registered T3 thread that was proven; unset for a chief marked by the variable. */
  thread?: string;
  why: string;
}

export interface ChiefOpts {
  procRoot?: string;
  pid?: number;
  /** The home that holds .t3 and .himmel; the account's own, never $HOME. */
  home?: string;
  /** The `origin` URL of the checkout that holds this tool. */
  origin?: () => string;
  env?: Readonly<Record<string, string | undefined>>;
}

interface Hop { name: string; argv: string[] }

const read = (path: string): string => {
  try {
    return readFileSync(path, 'utf8');
  } catch {
    return '';
  }
};

function hopName(dir: string): string {
  let exe = '';
  try {
    exe = readlinkSync(join(dir, 'exe')).replace(/ \(deleted\)$/, '');
  } catch {
    // another uid's process; its comm still names it
  }
  if (exe.includes('/claude/versions/')) return 'claude';
  const comm = read(join(dir, 'comm')).trim();
  if (comm === 'claude' || comm === 'codex') return comm;
  return exe ? basename(exe) : comm;
}

/** The caller and its ancestors, nearest first; undefined when the tree cannot be read. */
function ancestry(procRoot: string, start: number): Hop[] | undefined {
  const hops: Hop[] = [];
  for (let pid = start; hops.length < MAX_HOPS; ) {
    const dir = join(procRoot, String(pid));
    const ppid = /^PPid:\s*(\d+)$/m.exec(read(join(dir, 'status')))?.[1];
    if (ppid === undefined) return undefined;
    hops.push({ name: hopName(dir), argv: read(join(dir, 'cmdline')).split('\0') });
    if (Number(ppid) === 0 || pid === 1) return hops;
    pid = Number(ppid);
  }
  return undefined;
}

const AGENTS = ['claude', 'codex', 'agy'];

/** The one session a Claude command line names, or undefined. */
function sessionOf(argv: string[]): string | undefined {
  if (argv.some((a) => a.startsWith('--fork-session'))) return undefined;
  const named = argv.flatMap((a, i) => {
    const m = /^--(?:resume|session-id)(?:=(.*))?$/.exec(a);
    return m ? [m[1] ?? argv[i + 1] ?? ''] : [];
  });
  return named.length === 1 && named[0] !== '' ? named[0] : undefined;
}

const repoOf = (url: string): string | undefined =>
  /[:/]([A-Za-z0-9._-]+\/[A-Za-z0-9._-]+?)(?:\.git)?\/?$/.exec(url.trim())?.[1].toLowerCase();

function ownOrigin(): string {
  return execFileSync('git', ['-C', dirname(fileURLToPath(import.meta.url)), 'config', '--get', 'remote.origin.url'],
    { encoding: 'utf8', timeout: 5000, env: { PATH: '/usr/bin:/bin:/usr/local/bin', HOME: passwdHome() } });
}

function threadsOf(db: string, session: string): string[] {
  // Loaded here, not imported: a runtime without node:sqlite refuses the chief instead of failing to start.
  const { DatabaseSync } = process.getBuiltinModule('node:sqlite');
  const con = new DatabaseSync(db, { readOnly: true, timeout: 2000 });
  try {
    return con.prepare(
      'SELECT DISTINCT t.thread_id AS id FROM orchestration_v2_projection_provider_threads p ' +
      'JOIN orchestration_v2_projection_threads t ON t.active_provider_thread_id = p.provider_thread_id ' +
      "WHERE json_extract(p.payload_json, '$.nativeThreadRef.nativeId') = ?",
    ).all(session).map((r) => String(r.id));
  } finally {
    con.close();
  }
}

function proveThread(hops: Hop[], opts: ChiefOpts): ChiefCall {
  const no = (why: string): ChiefCall => ({ chief: false, why: `this T3 thread is not proven to be the registered chief: ${why}` });
  const agents = hops.flatMap((h, i) => (AGENTS.includes(h.name) ? [i] : []));
  if (agents.length !== 1) return no('more than one agent process is above the command');
  const agent = hops[agents[0]];
  if (agent.name !== 'claude' || hops[agents[0] + 1]?.name !== 't3code') return no('only a Claude thread that T3 itself started can be proven');
  const session = sessionOf(agent.argv);
  if (session === undefined) return no('the Claude command line does not name exactly one session');
  const home = opts.home ?? passwdHome();
  let threads: string[];
  try {
    threads = threadsOf(join(home, '.t3', 'userdata', 'statev2.sqlite'), session);
  } catch {
    return no("T3's thread database cannot be read");
  }
  if (threads.length !== 1) return no('T3 does not give exactly one thread for this session');
  let chiefs: unknown[];
  try {
    const doc = JSON.parse(readFileSync(join(home, '.himmel', 'state', 'cp', 'chief-target.json'), 'utf8')) as { v?: unknown; chiefs?: Record<string, unknown> };
    if (doc.v !== 1 || !doc.chiefs) throw new Error('shape');
    chiefs = Object.values(doc.chiefs);
  } catch {
    return no('chief-target.json is missing or unreadable');
  }
  let repo: string | undefined;
  try {
    repo = repoOf((opts.origin ?? ownOrigin)());
  } catch {
    repo = undefined;
  }
  if (repo === undefined) return no("this checkout's repository cannot be read");
  const registered = chiefs.some((c) => {
    const e = (c ?? {}) as Record<string, unknown>;
    return e.mode === 't3' && e.state === 'active' && e.threadId === threads[0] && String(e.nwo).toLowerCase() === repo;
  });
  return registered
    ? { chief: true, thread: threads[0], why: `registered chief thread ${threads[0]}` }
    : no(`thread ${threads[0]} is not registered as an active chief of ${repo}`);
}

export function chiefCall(opts: ChiefOpts = {}): ChiefCall {
  const marked = (opts.env ?? process.env).HIMMEL_CONSOLE === '1';
  const byMarker: ChiefCall = { chief: marked, why: marked ? 'HIMMEL_CONSOLE=1' : 'HIMMEL_CONSOLE=1 is not set' };
  const procRoot = opts.procRoot ?? '/proc';
  if (!existsSync(procRoot)) return byMarker;
  const hops = ancestry(procRoot, opts.pid ?? process.pid);
  if (!hops) return { chief: false, why: 'the process tree cannot be read' };
  // T3 runs Antigravity workers too; only its chief instance keeps the variable.
  if (hops.some((h, i) => h.name === 'agy' && hops[i + 1]?.name === 't3code') && agyRole(procRoot, opts.pid ?? process.pid) === 'worker') {
    return { chief: false, why: 'an Antigravity worker thread of T3 is above the command' };
  }
  const inT3 = hops.some((h, i) => (h.name === 'claude' || h.name === 'codex') && hops[i + 1]?.name === 't3code');
  return inT3 ? proveThread(hops, opts) : byMarker;
}
