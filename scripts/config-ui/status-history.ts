// The merged pull requests of each ticket, read from the local origin/main. Nothing here fetches.
import { execFile } from "node:child_process";
import { readdir, readFile, stat } from "node:fs/promises";
import { join } from "node:path";
import type { MergedPr } from "./status-types";

const MAIN = "refs/remotes/origin/main";
type History = { of: Map<string, MergedPr[]>; fetchedAt: string | null };

function git(repo: string, args: string[]): Promise<string | null> {
  const env = Object.fromEntries(Object.entries(process.env).filter(([k]) => !k.startsWith("GIT_")));
  return new Promise((done) => {
    execFile("git", ["-C", repo, ...args], { env, timeout: 20_000, maxBuffer: 64 * 1024 * 1024 }, (err, out) => done(err ? null : String(out)));
  });
}

/** log: one line per commit, `day<TAB>subject`, newest first. */
export function mergedOf(log: string, project: string): Map<string, MergedPr[]> {
  const of = new Map<string, MergedPr[]>(), KEYS = new RegExp(`\\b${project}-\\d+\\b`, "g");
  for (const line of log.split("\n")) {
    const [day, ...rest] = line.split("\t"), m = /^(.*?)\s*\(#(\d+)\)$/.exec(rest.join("\t"));
    if (!m) continue;
    const pr = { number: Number(m[2]), day, title: m[1] };
    for (const key of new Set(m[1].match(KEYS) ?? [])) {
      const list = of.get(key);
      if (!list) of.set(key, [pr]);
      else if (!list.some((p) => p.number === pr.number)) list.push(pr);
    }
  }
  return of;
}

async function fetchedAt(common: string): Promise<string | null> {
  const worktrees = await readdir(join(common, "worktrees")).catch(() => [] as string[]);
  const heads = [common, ...worktrees.map((w) => join(common, "worktrees", w))].map((d) => join(d, "FETCH_HEAD"));
  const times = await Promise.all(heads.map(async (f) => {
    try { return /\bbranch 'main' of /.test(await readFile(f, "utf8")) ? (await stat(f)).mtimeMs : 0; } catch { return 0; }
  }));
  const moved = (await readFile(join(common, "logs", MAIN), "utf8").catch(() => "")).trimEnd().split("\n").pop() ?? "";
  const at = Math.max(...times, Number(/> (\d+) [+-]\d{4}(?:\t|$)/.exec(moved)?.[1] ?? 0) * 1000);
  return at > 0 ? new Date(at).toISOString() : null;
}

export function createHistory(repo: string, project: string): { read(): Promise<History | null> } {
  let hash = "", of = new Map<string, MergedPr[]>(), running: Promise<History | null> | null = null;
  async function read(): Promise<History | null> {
    const now = (await git(repo, ["rev-parse", "--verify", "--quiet", MAIN]))?.trim();
    const common = (await git(repo, ["rev-parse", "--path-format=absolute", "--git-common-dir"]))?.trim();
    if (!now || !common) { if (hash) throw new Error("the merged history cannot be read"); return null; }
    if (now !== hash) {
      const log = await git(repo, ["log", "--format=%cs%x09%s", now]);
      if (log === null) throw new Error("the merged history cannot be read");
      of = mergedOf(log, project);
      hash = now;
    }
    return { of, fetchedAt: await fetchedAt(common) };
  }
  return { read: () => (running ??= read().finally(() => { running = null; })) };
}
