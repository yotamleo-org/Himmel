// What GitHub says about each open pull request: its checks, whether it conflicts, and the names that tell its ticket. Read-only.
import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";

type Env = Record<string, string | undefined>;
type Check = { name?: string; context?: string; workflowName?: string; status?: string; conclusion?: string; state?: string; startedAt?: string; completedAt?: string };
/** ci "none" = GitHub was read and the pull request has no checks. */
export type GhPr = { ci: "green" | "running" | "red" | "none"; conflict: boolean; branch: string; title: string; bot: boolean; draft: boolean; head?: string; state?: string; merged?: boolean; createdAt?: string; updatedAt?: string; ciSince?: string };
export type GhRead = { prs: Map<number, GhPr> } | { absent: string };

const FIELDS = "number,headRefName,headRefOid,title,isDraft,author,mergeable,statusCheckRollup,state,createdAt,updatedAt";
const LIMIT = 200, TIMEOUT_MS = 15_000, NOT_LOGGED_IN = 4;
const GH_READ = fileURLToPath(new URL("../lib/gh-read.sh", import.meta.url));
const RED = new Set(["FAILURE", "ERROR", "TIMED_OUT", "STARTUP_FAILURE", "ACTION_REQUIRED", "CANCELLED", "STALE"]), GREEN = new Set(["SUCCESS", "NEUTRAL", "SKIPPED"]);

/** GitHub keeps the check of an earlier run beside its re-run; only the newest of a name counts. */
export function ciOf(checks: Check[]): GhPr["ci"] {
  const words = newestChecks(checks).map((x) => x.word);
  if (!words.length) return "none";
  return words.some((w) => RED.has(w)) ? "red" : words.every((w) => GREEN.has(w)) ? "green" : "running";
}

function newestChecks(checks: Check[]) {
  const newest = new Map<string, { at: string; word: string; started: string; ended: string }>();
  for (const c of checks) {
    const word = (c.state ?? (c.status === "COMPLETED" ? c.conclusion : "")) || "PENDING", done = RED.has(word) || GREEN.has(word);
    const id = `${c.workflowName ?? ""}/${c.name ?? c.context ?? ""}`, at = done ? c.startedAt ?? "" : "9", old = newest.get(id);
    if (!old || at >= old.at) newest.set(id, { at, word, started: c.startedAt ?? "", ended: c.completedAt ?? c.startedAt ?? "" });
  }
  return [...newest.values()];
}

function ciSinceOf(checks: Check[], ci: GhPr["ci"]): string | undefined {
  const list = newestChecks(checks);
  const pick = (items: string[], latest: boolean) => items.filter(Boolean).sort()[latest ? items.filter(Boolean).length - 1 : 0];
  if (ci === "red") return pick(list.filter((x) => RED.has(x.word)).map((x) => x.ended), true);
  if (ci === "green") return pick(list.filter((x) => GREEN.has(x.word)).map((x) => x.ended), true);
  if (ci === "running") return pick(list.filter((x) => !RED.has(x.word) && !GREEN.has(x.word)).map((x) => x.started), false);
  return undefined;
}

function pageOf(text: string) {
  const rows = JSON.parse(text) as { number: number; headRefName?: string; headRefOid?: string; title?: string; isDraft?: boolean; author?: { login?: string; is_bot?: boolean } | null; mergeable?: string; statusCheckRollup?: Check[] | null; state?: string; createdAt?: string; updatedAt?: string }[];
  if (rows.some((p) => !Number.isSafeInteger(p.number) || p.number < 1)) throw new Error("Missing pull request number");
  const prs = new Map<number, GhPr>(rows.map((p) => {
    const checks = p.statusCheckRollup ?? [], ci = ciOf(checks), ciSince = ciSinceOf(checks, ci);
    return [p.number, {
      ci, conflict: p.mergeable === "CONFLICTING", branch: p.headRefName ?? "", title: p.title ?? "", bot: !!p.author?.is_bot, draft: !!p.isDraft,
      ...(p.headRefOid ? { head: p.headRefOid } : {}),
      ...(p.state ? { state: p.state } : {}),
      ...(p.state === "MERGED" ? { merged: true } : {}),
      ...(p.createdAt ? { createdAt: p.createdAt } : {}),
      ...(p.updatedAt ? { updatedAt: p.updatedAt } : {}),
      ...(ciSince ? { ciSince } : {}),
    }];
  }));
  return { prs, length: rows.length };
}

export function parsePrs(text: string): Map<number, GhPr> {
  return pageOf(text).prs;
}

export function readGithub(env: Env, slug: string | null): Promise<GhRead> {
  if (!slug) return Promise.resolve({ absent: "this checkout has no GitHub repository" });
  return new Promise((done, fail) => {
    const deadline = Date.now() + TIMEOUT_MS;
    const own = env.GH_CMD;
    const read = (limit: number) => {
      const args = ["pr", "list", "--repo", slug, "--state", "open", "--limit", String(limit), "--json", FIELDS], left = Math.max(1, deadline - Date.now());
      const run = { ...env, GH_READ_QUIET: "1", GH_READ_TIMEOUT: env.GH_READ_TIMEOUT || String(Math.max(1, Math.floor(left / 1000) - 1)) };
      execFile(own || "bash", own ? args : [GH_READ, ...args], { env: run as NodeJS.ProcessEnv, timeout: left, maxBuffer: 64 * 1024 * 1024 }, (err, stdout, stderr) => {
        const code = err?.code as unknown;
        if (code === "ENOENT" || (!own && code === 127)) return done({ absent: "the gh program is not on this machine" });
        if (code === NOT_LOGGED_IN) return done({ absent: "gh is not logged in to GitHub" });
        if (err) return fail(new Error(err.killed || (!own && code === 124) ? "GitHub did not answer in time" : String(stderr).trim().split("\n").pop() || "gh pr list failed"));
        try {
          const { prs, length } = pageOf(stdout);
          if (length < limit) done({ prs });
          else if (Date.now() >= deadline) fail(new Error("GitHub did not answer in time"));
          else read(limit * 2);
        } catch { fail(new Error("gh pr list printed no JSON")); }
      });
    };
    read(LIMIT);
  });
}
