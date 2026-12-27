// What GitHub says about each open pull request: its checks, whether it conflicts, and the names that tell its ticket. Read-only.
import { execFile } from "node:child_process";

type Env = Record<string, string | undefined>;
type Check = { name?: string; context?: string; workflowName?: string; status?: string; conclusion?: string; state?: string; startedAt?: string };
/** ci "none" = GitHub was read and the pull request has no checks. */
export type GhPr = { ci: "green" | "running" | "red" | "none"; conflict: boolean; branch: string; title: string; bot: boolean; draft: boolean };
export type GhRead = { prs: Map<number, GhPr> } | { absent: string };

const FIELDS = "number,headRefName,title,isDraft,author,mergeable,statusCheckRollup";
const LIMIT = 200, TIMEOUT_MS = 15_000, NOT_LOGGED_IN = 4;
const RED = new Set(["FAILURE", "ERROR", "TIMED_OUT", "STARTUP_FAILURE", "ACTION_REQUIRED", "CANCELLED", "STALE"]), GREEN = new Set(["SUCCESS", "NEUTRAL", "SKIPPED"]);

/** GitHub keeps the check of an earlier run beside its re-run; only the newest of a name counts. */
export function ciOf(checks: Check[]): GhPr["ci"] {
  const newest = new Map<string, { at: string; word: string }>();
  for (const c of checks) {
    const word = (c.state ?? (c.status === "COMPLETED" ? c.conclusion : "")) || "PENDING", done = RED.has(word) || GREEN.has(word);
    const id = `${c.workflowName ?? ""}/${c.name ?? c.context ?? ""}`, at = done ? c.startedAt ?? "" : "9", old = newest.get(id);
    if (!old || at >= old.at) newest.set(id, { at, word });
  }
  const words = [...newest.values()].map((x) => x.word);
  if (!words.length) return "none";
  return words.some((w) => RED.has(w)) ? "red" : words.every((w) => GREEN.has(w)) ? "green" : "running";
}

export function parsePrs(text: string): Map<number, GhPr> {
  const rows = JSON.parse(text) as { number: number; headRefName?: string; title?: string; isDraft?: boolean; author?: { login?: string; is_bot?: boolean } | null; mergeable?: string; statusCheckRollup?: Check[] | null }[];
  if (rows.some((p) => !Number.isSafeInteger(p.number) || p.number < 1)) throw new Error("Missing pull request number");
  return new Map(rows.map((p) => [p.number, {
    ci: ciOf(p.statusCheckRollup ?? []), conflict: p.mergeable === "CONFLICTING", branch: p.headRefName ?? "", title: p.title ?? "", bot: !!p.author?.is_bot, draft: !!p.isDraft,
  }]));
}

export function readGithub(env: Env, slug: string | null): Promise<GhRead> {
  if (!slug) return Promise.resolve({ absent: "this checkout has no GitHub repository" });
  return new Promise((done, fail) => {
    const read = (limit: number) => execFile(env.GH_CMD || "gh", ["pr", "list", "--repo", slug, "--state", "open", "--limit", String(limit), "--json", FIELDS], { env: env as NodeJS.ProcessEnv, timeout: TIMEOUT_MS, maxBuffer: 64 * 1024 * 1024 }, (err, stdout, stderr) => {
      if (err?.code as unknown === "ENOENT") return done({ absent: "the gh program is not on this machine" });
      if (err?.code as unknown === NOT_LOGGED_IN) return done({ absent: "gh is not logged in to GitHub" });
      if (err) return fail(new Error(err.killed ? "GitHub did not answer in time" : String(stderr).trim().split("\n").pop() || "gh pr list failed"));
      try {
        const prs = parsePrs(stdout);
        if (prs.size === limit) read(limit * 2);
        else done({ prs });
      } catch { fail(new Error("gh pr list printed no JSON")); }
    });
    read(LIMIT);
  });
}
