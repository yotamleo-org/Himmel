// projects.ts — the projects behind the Health page's picker and its all-projects view.
// A project's checks come
// from its own last good doctor feed, cached under ~/.himmel/state/config-ui/feeds/<name>.json by the UI that ran in it.
// Nothing here runs a doctor: a project nobody opened yet is "not checked", never guessed.
import { execFile, execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync, mkdirSync, readdirSync, readFileSync, realpathSync, renameSync, statSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { basename, join } from "node:path";

type Env = Record<string, string | undefined>;
export type Project = { name: string; path: string };
export type Slim = { id: string; health: string; scope: string; repo?: string; bundle?: string; installed: { detail: string }; fix: { by?: string; tile?: string; remedy?: string } };
export type Summary = {
  name: string; path: string; current: boolean; checkedAt: string | null;
  counts: { project: { fail: number; warn: number }; shared: { fail: number; warn: number } }; broken: Slim[]; notes: Slim[];
};

const NAME = /^[\w.-]+$/;
const home = (env: Env) => env.HOME || homedir();
const feedsDir = (env: Env) => join(home(env), ".himmel", "state", "config-ui", "feeds");
const STATE_JS = join(import.meta.dir, "..", "himmelctl", "lib", "state.js");
const GUARD = join(import.meta.dir, "..", "lib", "launch-guard-check.sh");

const listed = new Map<string, { stamp: string; paths: string[] }>();
function givenPaths(env: Env): string[] {
  const dir = env.HIMMELCTL_CACHE_DIR || join(home(env), ".claude", "himmel");
  let stamp = "-";
  try { const s = statSync(join(dir, "state.json")); stamp = `${s.mtimeMs}:${s.size}`; } catch { }
  const hit = listed.get(dir);
  if (hit?.stamp === stamp) return hit.paths;
  try {
    const out = execFileSync("node", [STATE_JS, "list-targets", "--json"], { env: { ...process.env, ...env }, encoding: "utf8", stdio: ["ignore", "pipe", "ignore"], timeout: 10000 });
    // oldest first: a project added later never takes the name an earlier one has
    const paths = (JSON.parse(out) as { path: string; adoptedAt?: string }[]).sort((a, b) => (a.adoptedAt ?? "").localeCompare(b.adoptedAt ?? "")).map((r) => r.path);
    listed.set(dir, { stamp, paths });
    return paths;
  } catch { return []; }
}

const real = (p: string) => { try { return realpathSync(p); } catch { return p; } };
function nameFor(path: string, list: Project[]): string {
  const base = NAME.test(basename(path)) ? basename(path) : "this-project";
  if (NAME.test(basename(path)) && !list.some((p) => p.name === base)) return base;
  let name = `${base}.${createHash("sha1").update(path).digest("hex").slice(0, 6)}`;
  while (list.some((p) => p.name === name)) name += "x";
  return name;
}

export function readProjects(env: Env, currentPath: string): { current: string; list: Project[] } {
  const list: Project[] = [];
  for (const path of givenPaths(env)) list.push({ name: nameFor(path, list), path });
  const here = real(currentPath);
  const at = list.find((p) => p.path === here);
  if (at) return { current: at.name, list };
  const id = createHash("sha1").update(currentPath).digest("hex").slice(0, 6);
  let name = `${NAME.test(basename(currentPath)) ? basename(currentPath) : "this-project"}.${id}`;
  while (list.some((p) => p.name === name)) name += "x";
  list.unshift({ name, path: currentPath });
  return { current: name, list };
}

// The launch guard judges a himmel tree by its wiring alone, so the pill also asks whether that wiring can run.
function canRun(env: Env, path: string): boolean {
  if (!himmelTree(path)) return true;
  const read = (f: string) => { try { return readFileSync(f, "utf8"); } catch { return "{}"; } };
  const shared = read(join(path, ".claude", "settings.json"));
  const cfg = (env.CLAUDE_CONFIG_DIR?.trim() || join(home(env), ".claude")).replace(/^~(?=\/|$)/, () => home(env));
  const layers = [read(join(cfg, "settings.json")),shared, read(join(path, ".claude", "settings.local.json"))];
  try {
    const off = layers.map((t) => JSON.parse(t)?.disableAllHooks).filter((v) => v !== undefined).pop();
    if (off === true) return false;
    return [...shared.matchAll(/\$CLAUDE_PROJECT_DIR\/(scripts\/[\w./-]+\.(?:sh|js|mjs))/g)].every((m) => statSync(join(path, m[1]!)).size > 0);
  } catch { return false; }
}

export function isProtected(env: Env, path: string): Promise<boolean> {
  return new Promise((done) => {
    execFile("bash", [GUARD, path], { env: { ...process.env, ...env }, timeout: 20000 }, (err) => done(!err && canRun(env, path)));
  });
}

export type JiraProject = { key: string; dir: string };
const PROJECT_KEY = /^[A-Z][A-Z0-9]*$/;
export const mirrorRoot = (env: Env) => join(home(env), ".himmel", "state", "jira-mirror");

export function boardProjects(env: Env, narrow?: string[]): JiraProject[] {
  const want = (narrow ?? (env.HIMMEL_BOARD_PROJECTS ?? "").split(/[\s,]+/)).map((k) => k.trim().toUpperCase()).filter(Boolean);
  let all: JiraProject[] = [];
  try {
    all = readdirSync(mirrorRoot(env), { withFileTypes: true }).filter((e) => e.isDirectory() && PROJECT_KEY.test(e.name)).map((e) => ({ key: e.name, dir: join(mirrorRoot(env), e.name) }));
  } catch { }
  if (env.HIMMEL_JIRA_MIRROR) {
    const key = env.JIRA_PROJECT_KEY || "HIMMEL";
    all = [...all.filter((p) => p.key !== key), { key, dir: env.HIMMEL_JIRA_MIRROR }];
  }
  all.sort((a, b) => a.key.localeCompare(b.key));
  return want.length ? all.filter((p) => want.includes(p.key)) : all;
}

const cacheFile = (env: Env, name: string, checkout?: string) => join(feedsDir(env), checkout ? `at-${createHash("sha1").update(checkout).digest("hex").slice(0, 12)}.json` : `${name}.json`);
const himmelTree = (path?: string) => !!path && existsSync(join(path, "scripts", "hooks", "wire-hook-bash.mjs"));
const judges = (name: string, path: string | undefined, repo: unknown) => typeof repo !== "string" || !repo || name === repo || name.startsWith(`${repo}.`) || (repo === "himmel" && himmelTree(path));
export function saveFeed(env: Env, name: string, body: string, checkout?: string): void {
  if (!NAME.test(name)) return;
  try {
    const feed = JSON.parse(body);
    if (Array.isArray(feed.rows)) body = JSON.stringify({ ...feed, checkout, rows:feed.rows.filter((r: { repo?: unknown } | null) => !r || judges(name, checkout, r.repo)) });
  } catch { }
  try {
    mkdirSync(feedsDir(env), { recursive: true });
    const file = cacheFile(env, name, checkout), tmp = `${file}.${process.pid}.tmp`;
    writeFileSync(tmp, body);
    renameSync(tmp, file);
  } catch { }
}
export function loadFeed(env: Env, list: Project[], name: string): { body: string; at: string } | null {
  const owner = list.find((p) => p.name === name);
  if (!owner) return null;
  try {
    const keyed = cacheFile(env, name, owner.path), file = existsSync(keyed) ? keyed : cacheFile(env, name);
    const body = readFileSync(file, "utf8");
    const { rows, checkout } = JSON.parse(body);
    if (!Array.isArray(rows) || checkout !== owner.path) return null;
    return { body, at: statSync(file).mtime.toISOString() };
  } catch { return null; }
}

const count = (rows: Slim[]) => ({ fail: rows.filter((r) => r.health === "fail").length, warn: rows.filter((r) => r.health === "warn").length });
export function summarize(p: Project, current: boolean, cached: { body: string; at: string } | null): Summary {
  const zero = { fail: 0, warn: 0 };
  const base = { name: p.name, path: p.path, current };
  const unchecked: Summary = { ...base, checkedAt: null, counts: { project: zero, shared: zero }, broken: [], notes: [] };
  if (!cached) return unchecked;
  let rows: Slim[];
  try {
    const parsed = JSON.parse(cached.body).rows;
    if (!Array.isArray(parsed)) return unchecked;
    rows = parsed.filter((r) => r && typeof r === "object") as Slim[];
  } catch { return unchecked; }
  const bad = rows.filter((r) => r.health === "fail" || r.health === "warn");
  const mine = bad.filter((r) => r.scope !== "shared" && judges(p.name, p.path, r.repo)), shared = bad.filter((r) => r.scope === "shared");
  const slim = (r: Slim): Slim => ({ id: r.id, health: r.health, scope: r.scope, bundle: r.bundle, installed: { detail: r.installed?.detail ?? "" }, fix: { by: r.fix?.by, tile: r.fix?.tile, remedy: r.fix?.remedy } });
  return { ...base, checkedAt: cached.at, counts: { project: count(mine), shared: count(shared) }, broken: mine.map(slim), notes: shared.filter((r) => r.bundle === "search").map(slim) };
}
