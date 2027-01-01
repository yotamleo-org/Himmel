// The merged pull requests of each ticket, read from the local origin/main. Nothing here fetches.
import { execFile } from "node:child_process";
import { readdir, readFile, stat } from "node:fs/promises";
import { join } from "node:path";
import type { MergedPr } from "./status-types";

/** The main branch as it was last fetched; a project that is only on this machine has just its own. */
const MAINS = ["refs/remotes/origin/main", "refs/remotes/origin/master", "refs/heads/main", "refs/heads/master"];
type History = { of: Map<string, MergedPr[]>; recent: MergedPr[]; fetchedAt: string | null };
const RECENT = 600;

function git(repo: string, args: string[]): Promise<string | null> {
  const env = Object.fromEntries(Object.entries(process.env).filter(([k]) => !k.startsWith("GIT_")));
  return new Promise((done) => {
    execFile("git", ["-C", repo, "-c", "log.showSignature=false", ...args], { env, timeout: 20_000, maxBuffer: 64 * 1024 * 1024 }, (err, out) => done(err ? null : String(out)));
  });
}

const prOf = (line: string): MergedPr | null => {
  const [when, ...rest] = line.split("\t"), m = /^(.*?)\s*\(#(\d+)\)$/.exec(rest.join("\t")), [day, at] = when.split(" ");
  return m && { number: Number(m[2]), day, title: m[1], ...(at && { at: Number(at) * 1000 }) };
};

export const commonDir = async (repo: string) => (await git(repo, ["rev-parse", "--path-format=absolute", "--git-common-dir"]))?.trim() || null;

/** log: one line per commit, `day<TAB>subject`, newest first. No project = the keys of every project. */
export function mergedOf(log: string, project: string): Map<string, MergedPr[]> {
  const of = new Map<string, MergedPr[]>(), KEYS = new RegExp(`\\b${project || "[A-Z][A-Z0-9]*"}-\\d+\\b`, "g");
  for (const line of log.split("\n")) {
    const pr = prOf(line);
    if (!pr) continue;
    for (const key of new Set(pr.title.match(KEYS) ?? [])) {
      const list = of.get(key);
      if (!list) of.set(key, [pr]);
      else if (!list.some((p) => p.number === pr.number)) list.push(pr);
    }
  }
  return of;
}

/** The newest sign of a fetch: a clone that never fetched again has the time of the clone. */
async function fetchedAt(common: string, main: string): Promise<string | null> {
  const worktrees = await readdir(join(common, "worktrees")).catch(() => [] as string[]);
  const heads = [common, ...worktrees.map((w) => join(common, "worktrees", w))].map((d) => join(d, "FETCH_HEAD"));
  const times = await Promise.all(heads.map(async (f) => {
    try { return /\bbranch '(?:main|master)' of /.test(await readFile(f, "utf8")) ? (await stat(f)).mtimeMs : 0; } catch { return 0; }
  }));
  const last = async (ref: string) => (await readFile(join(common, "logs", ref), "utf8").catch(() => "")).trimEnd().split("\n").pop() ?? "";
  const moved = (await last(main)) || (await last("refs/remotes/origin/HEAD"));
  const at = Math.max(...times, Number(/> (\d+) [+-]\d{4}(?:\t|$)/.exec(moved)?.[1] ?? 0) * 1000);
  return at > 0 ? new Date(at).toISOString() : null;
}

export function createHistory(repo: string, project: string): { read(): Promise<History | null> } {
  let hash = "", of = new Map<string, MergedPr[]>(), recent: MergedPr[] = [], running: Promise<History | null> | null = null;
  async function read(): Promise<History | null> {
    let now = "", main = "";
    for (main of MAINS) if ((now = (await git(repo, ["rev-parse", "--verify", "--quiet", main]))?.trim() ?? "")) break;
    const common = await commonDir(repo);
    if (!now || !common) { if (hash) throw new Error("the merged history cannot be read"); return null; }
    if (now !== hash) {
      const log = await git(repo, ["log", "--date=short-local", "--format=%cd %ct%x09%s", now]);
      if (log === null) throw new Error("the merged history cannot be read");
      of = mergedOf(log, project);
      recent = log.split("\n", RECENT).map(prOf).filter((p) => p !== null);
      hash = now;
    }
    return { of, recent, fetchedAt: main.startsWith("refs/heads/") ? new Date().toISOString() : await fetchedAt(common, main) };
  }
  return { read: () => (running ??= read().finally(() => { running = null; })) };
}
