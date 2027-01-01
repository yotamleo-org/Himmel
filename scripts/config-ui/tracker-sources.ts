// tracker-sources.ts — which trackers the UI can read for Roadmap and Kanban, and the GitHub issues reader.
import { execFile, execFileSync } from "node:child_process";
import { readFileSync, readdirSync } from "node:fs";
import { homedir } from "node:os";
import { basename, join } from "node:path";
import { parseDotEnv } from "../himmelctl/lib/probes.js";
import { readConfLayers } from "./conf-layers";
import { readLocalItems } from "./local-tracker";
import { boardProjects } from "./projects";
// @ts-ignore -- plain ESM resolver shared with project-mode.sh, no type declarations
import { projectModeTracker } from "../lib/project-mode.mjs";

export type TrackerSource = "jira" | "github" | "local" | "none";
type Env = Record<string, string | undefined>;
export type GhIssue = {
  number: number; title: string; state: string; stateReason?: string | null; updatedAt?: string;
  labels?: { name: string }[]; milestone?: { number: number; title: string } | null; createdAt?: string; body?: string;
};

const GH_TIMEOUT_MS = 20_000;
export const ISSUE_LIMIT = 1000;
const ISSUE_FIELDS = "number,title,state,stateReason,labels,milestone,updatedAt,createdAt,body";

export const mergedSettings = (root: string, env: Env): Env => {
  let dotenv = "";
  try { dotenv = readFileSync(join(root, ".env"), "utf8"); } catch { }
  return { ...parseDotEnv(dotenv), ...readConfLayers(env), ...Object.fromEntries(Object.entries(env).filter(([, v]) => v !== "")) };
};

export function settingsEnv(root: string, env: Env): Env {
  const m = mergedSettings(root, env);
  return { ...env, ...Object.fromEntries(["HIMMEL_JIRA_MIRROR", "JIRA_PROJECT_KEY", "TRACKER"].filter((k) => m[k]).map((k) => [k, m[k]])) };
}

export const jiraMirrorDir = (env: Env) => env.HIMMEL_JIRA_MIRROR || join(env.HOME || homedir(), ".himmel", "state", "jira-mirror", env.JIRA_PROJECT_KEY || "HIMMEL");

/** How many of the last commits of the checkout name a ticket of each project, and which share of them that is. */
function namedIn(root: string, env: Env): (key: string) => { n: number; share: number } {
  let text = "";
  const own = Object.fromEntries(Object.entries(env).filter(([k]) => !k.startsWith("GIT_")));
  try { text = execFileSync("git", ["-C", root, "-c", "log.showSignature=false", "log", "-n", "500", "--branches", "--remotes=origin", "--format=%s %D"], { encoding: "utf8", timeout: 5000, maxBuffer: 16 * 1024 * 1024, env: own as NodeJS.ProcessEnv, stdio: ["ignore", "pipe", "ignore"] }); } catch { }
  const commits = text.split("\n").filter(Boolean);
  return (key) => { const re = new RegExp(`\\b${key}-\\d`, "i"); const n = commits.filter((c) => re.test(c)).length; return { n, share: n / (commits.length || 1) }; };
}

/** The Jira copy that belongs to the checkout, and its project. Without a project key it is the one whose tickets at least three commits of the checkout name, and at least every tenth; a mention or two of somebody else's ticket is no sign. */
export function jiraCopy(env: Env, root: string): { dir: string; project: string } | null {
  const key = env.JIRA_PROJECT_KEY, dir = env.HIMMEL_JIRA_MIRROR;
  if (dir) {
    let names: string[] = [];
    try { names = key ? [] : readdirSync(dir); } catch { }
    return { dir, project: key || names.map((n) => /^([A-Z][A-Z0-9]*)-\d+\.md$/.exec(n)?.[1]).find(Boolean) || basename(dir) };
  }
  if (key) return { dir: jiraMirrorDir(env), project: key };
  const all = boardProjects(env).filter(holdsOwnTickets);
  if (!all.length) return null;
  const times = namedIn(root, env), [best] = all.map((p) => ({ p, ...times(p.key) })).sort((a, b) => b.n - a.n);
  const own = best.n >= 3 && best.share >= 0.1 ? best.p : undefined;
  return own ? { dir: own.dir, project: own.key } : null;
}

export function trackerSetting(env: Env, root: string): string {
  const fromEnv = env.TRACKER || readConfLayers(env).TRACKER;
  if (fromEnv) return fromEnv;
  try { return execFileSync("git", ["-C", root, "config", "--get", "himmel.tracker"], { encoding: "utf8", timeout: 5000, env: env as NodeJS.ProcessEnv, stdio: ["ignore", "pipe", "ignore"] }).trim(); } catch { return ""; }
}

/** code: the exit code, or the name of the error that kept gh from starting. */
export function gh(env: Env, root: string, args: string[]): Promise<{ ok: boolean; out: string; code?: string | number | null }> {
  return new Promise((done) => {
    execFile(env.GH_CMD || "gh", args, { cwd: root, env: env as NodeJS.ProcessEnv, timeout: GH_TIMEOUT_MS, maxBuffer: 64 * 1024 * 1024 }, (err, stdout) => done({ ok: !err, out: String(stdout), code: err?.code }));
  });
}

function seamBackend(env: Env, root: string): string {
  const conf = readConfLayers(env);
  const e = { ...env, TRACKER: env.TRACKER || conf.TRACKER || "", JIRA_PROJECT_KEY: env.JIRA_PROJECT_KEY || conf.JIRA_PROJECT_KEY || "" };
  try { return projectModeTracker({ cwd: root, env: e }); } catch { return ""; }
}

export async function trackerSources(env: Env, root: string): Promise<TrackerSource[]> {
  const out: TrackerSource[] = [];
  if (trackerSetting(env, root) === "github" && (await gh(env, root, ["auth", "status"])).ok) out.push("github");
  const backend = seamBackend(env, root);
  const explicitLocal = trackerSetting(env, root) === "local";
  if (backend === "local") {
    const items = await readLocalItems(env, root);
    if (items ? items.length : explicitLocal) out.push("local");
  }
  if (backend === "none") out.push("none");
  if (explicitLocal && !out.length) return out;
  if (boardProjects(env).some(holdsOwnTickets)) out.push("jira");
  return out;
}

function holdsOwnTickets(p: { key: string; dir: string }): boolean {
  try { return readdirSync(p.dir).some((f) => f.startsWith(`${p.key}-`) && /^\d+\.md$/.test(f.slice(p.key.length + 1))); } catch { return false; }
}

const clean = (i: GhIssue): GhIssue => ({
  ...i,
  title: String(i.title ?? ""),
  labels: Array.isArray(i.labels) ? i.labels.filter((l) => l && typeof l.name === "string") : [],
  milestone: i.milestone && typeof i.milestone.number === "number" && typeof i.milestone.title === "string" ? i.milestone : null,
});

export async function readGithubIssues(env: Env, root: string): Promise<GhIssue[] | null> {
  const r = await gh(env, root, ISSUE_LIST);
  return r.ok ? issuesOf(r.out) : null;
}
export const ISSUE_LIST = ["issue", "list", "--state", "all", "--limit", String(ISSUE_LIMIT), "--json", ISSUE_FIELDS];
export function issuesOf(text: string): GhIssue[] | null {
  try {
    const j = JSON.parse(text);
    return Array.isArray(j) ? j.filter((i) => i && typeof i.number === "number" && typeof i.state === "string").map(clean) : null;
  } catch { return null; }
}
