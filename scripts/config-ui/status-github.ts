// What GitHub says about each open pull request: its checks, whether it conflicts, and the names that tell its ticket. Read-only.
import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import type { PrChecks } from "./status-types";

type Env = Record<string, string | undefined>;
type Check = { name?: string; context?: string; workflowName?: string; status?: string; conclusion?: string; state?: string; startedAt?: string; completedAt?: string };
/** ci "none" = GitHub was read and the pull request has no checks. */
export type GhPr = { ci: "green" | "running" | "red" | "none"; conflict: boolean; branch: string; title: string; bot: boolean; draft: boolean; head?: string; state?: string; merged?: boolean; createdAt?: string; updatedAt?: string; ciSince?: string; awaitingApproval?: true; autoMerge?: true; closes?: number[] };
export type GhRead = { prs: Map<number, GhPr> } | { absent: string };
export type GhMainCiRun = { id: number; workflow: string; status: string; conclusion: string | null; at: string | null; headSha: string; event: string };
export type GhMainCiRead = { runs: GhMainCiRun[] } | { absent: string };

const FIELDS = "number,headRefName,headRefOid,title,isDraft,isCrossRepository,author,mergeable,statusCheckRollup,reviewDecision,autoMergeRequest,state,createdAt,updatedAt";
const RUN_FIELDS = "databaseId,status,conclusion,createdAt,headSha,event";
const LIMIT = 200, RUN_LIMIT = 20, PR_RUN_LIMIT = 500, TIMEOUT_MS = 15_000, NOT_LOGGED_IN = 4;
const GH_READ = fileURLToPath(new URL("../lib/gh-read.sh", import.meta.url));
const RED = new Set(["FAILURE", "ERROR", "TIMED_OUT", "STARTUP_FAILURE", "ACTION_REQUIRED", "CANCELLED", "STALE"]), GREEN = new Set(["SUCCESS", "NEUTRAL", "SKIPPED"]);
const FAILED = new Set(["FAILURE", "TIMED_OUT", "STARTUP_FAILURE"]);
const APPROVAL_CHECK = /(?:^|\/)codeowner-review-gate$/;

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
  return [...newest.entries()].map(([id, x]) => ({ id, word: x.word, started: x.started, ended: x.ended }));
}

export function awaitingApprovalOf(checks: Check[], ci: GhPr["ci"], reviewDecision?: string | null, outsideOrBot = false): boolean {
  if (reviewDecision === "APPROVED" || reviewDecision === "CHANGES_REQUESTED") return false;
  const reviewRequired = reviewDecision === "REVIEW_REQUIRED";
  if (ci === "green") return reviewRequired;
  if (ci !== "red") return false;
  if (!reviewRequired && !outsideOrBot) return false;
  const newest = newestChecks(checks);
  const red = newest.filter((x) => RED.has(x.word));
  if (!red.length || !red.every((x) => APPROVAL_CHECK.test(x.id) && x.word === "FAILURE")) return false;
  return newest.filter((x) => !APPROVAL_CHECK.test(x.id)).every((x) => GREEN.has(x.word));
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
  const rows = JSON.parse(text) as { number: number; headRefName?: string; headRefOid?: string; title?: string; isDraft?: boolean; isCrossRepository?: boolean; author?: { login?: string; is_bot?: boolean } | null; mergeable?: string; statusCheckRollup?: Check[] | null; reviewDecision?: string | null; autoMergeRequest?: unknown; closingIssuesReferences?: { number: number }[] | null; state?: string; createdAt?: string; updatedAt?: string }[];
  if (rows.some((p) => !Number.isSafeInteger(p.number) || p.number < 1)) throw new Error("Missing pull request number");
  const prs = new Map<number, GhPr>(rows.map((p) => {
    const checks = p.statusCheckRollup ?? [], ci = ciOf(checks), ciSince = ciSinceOf(checks, ci);
    const outsideOrBot = Boolean(p.author?.is_bot || p.isCrossRepository);
    return [p.number, {
      ci, conflict: p.mergeable === "CONFLICTING", branch: p.headRefName ?? "", title: p.title ?? "", bot: !!p.author?.is_bot, draft: !!p.isDraft,
      ...(p.headRefOid ? { head: p.headRefOid } : {}),
      ...(p.state ? { state: p.state } : {}),
      ...(p.state === "MERGED" ? { merged: true } : {}),
      ...(p.createdAt ? { createdAt: p.createdAt } : {}),
      ...(p.updatedAt ? { updatedAt: p.updatedAt } : {}),
      ...(ciSince ? { ciSince } : {}),
      ...(awaitingApprovalOf(checks, ci, p.reviewDecision, outsideOrBot) ? { awaitingApproval: true as const } : {}),
      ...(p.autoMergeRequest ? { autoMerge: true as const } : {}),
      ...(p.closingIssuesReferences?.length ? { closes: p.closingIssuesReferences.map((i) => i.number) } : {}),
    }];
  }));
  return { prs, length: rows.length };
}

export function parsePrs(text: string): Map<number, GhPr> {
  return pageOf(text).prs;
}

export function parseMainCiRuns(text: string): GhMainCiRun[] {
  const rows = JSON.parse(text) as { databaseId?: number; status?: string; conclusion?: string | null; createdAt?: string; headSha?: string; event?: string }[];
  if (!Array.isArray(rows) || rows.some((r) => !Number.isSafeInteger(r.databaseId) || (r.databaseId ?? 0) < 1)) throw new Error("Missing workflow run id");
  return rows
    .filter((r) => r.event !== "pull_request" && r.event !== "pull_request_target")
    .map((r) => ({
      id: r.databaseId!,
      workflow: "ci.yml",
      status: String(r.status ?? "").toLowerCase(),
      conclusion: r.conclusion ? String(r.conclusion).toLowerCase() : null,
      at: r.createdAt || null,
      headSha: String(r.headSha ?? ""),
      event: String(r.event ?? ""),
    }))
    .sort((a, b) => b.id - a.id);
}

/**
 * What the checks did with the newest pushes to pull requests. A push failed when one of its workflows failed; one that a newer push cancelled says nothing, and a missing approval is no failure.
 * minutes is the middle of the longest workflow of each push, within what nine of ten stayed under. full: how many runs were asked for. null below ten pushes.
 */
export function parsePrChecks(text: string, full: number): PrChecks | null {
  const rows = JSON.parse(text) as { headSha?: string; status?: string; conclusion?: string | null; startedAt?: string; updatedAt?: string; workflowName?: string }[];
  const pushes = new Map<string, { words: string[]; ms: number }>();
  for (const r of rows) {
    if (!r.headSha || r.conclusion === "skipped" || APPROVAL_CHECK.test(r.workflowName ?? "")) continue;
    const p = pushes.get(r.headSha) ?? { words: [], ms: 0 };
    p.words.push(r.status === "completed" ? String(r.conclusion).toUpperCase() : "PENDING");
    p.ms = Math.max(p.ms, Date.parse(r.updatedAt ?? "") - Date.parse(r.startedAt ?? "") || 0);
    pushes.set(r.headSha, p);
  }
  if (rows.length >= full) pushes.delete(rows.at(-1)!.headSha ?? "");
  const ended = [...pushes.values()].filter((p) => !p.words.includes("PENDING"));
  const bad = ended.filter((p) => p.words.some((w) => FAILED.has(w))), good = ended.filter((p) => p.words.every((w) => GREEN.has(w)));
  const took = [...bad, ...good].map((p) => p.ms).sort((a, b) => a - b);
  if (took.length < 10) return null;
  const at = (share: number) => Math.max(1, Math.round(took[Math.ceil(took.length * share) - 1] / 60_000));
  return { pushes: took.length, failed: bad.length, minutes: at(0.5), within: at(0.9) };
}

function runList<T>(env: Env, slug: string | null, which: string[], parse: (text: string) => T): Promise<{ got: T } | { absent: string }> {
  if (!slug) return Promise.resolve({ absent: "this checkout has no GitHub repository" });
  return new Promise((done, fail) => {
    const own = env.GH_CMD;
    const args = ["run", "list", "--repo", slug, ...which];
    const run = { ...env, GH_READ_QUIET: "1", GH_READ_TIMEOUT: env.GH_READ_TIMEOUT || String(Math.max(1, Math.floor(TIMEOUT_MS / 1000) - 1)) };
    execFile(own || "bash", own ? args : [GH_READ, ...args], { env: run as NodeJS.ProcessEnv, timeout: TIMEOUT_MS, maxBuffer: 16 * 1024 * 1024 }, (err, stdout, stderr) => {
      const code = err?.code as unknown;
      if (code === "ENOENT" || (!own && code === 127)) return done({ absent: "the gh program is not on this machine" });
      if (code === NOT_LOGGED_IN) return done({ absent: "gh is not logged in to GitHub" });
      if (err) return fail(new Error(err.killed || (!own && code === 124) ? "GitHub did not answer in time" : String(stderr).trim().split("\n").pop() || "gh run list failed"));
      try {
        done({ got: parse(stdout) });
      } catch { fail(new Error("gh run list printed no JSON")); }
    });
  });
}

export async function readMainCiRuns(env: Env, slug: string | null): Promise<GhMainCiRead> {
  const res = await runList(env, slug, ["--workflow", "ci.yml", "--branch", "main", "--limit", String(RUN_LIMIT), "--json", RUN_FIELDS], parseMainCiRuns);
  return "got" in res ? { runs: res.got } : res;
}

/** Only pushes that are at least an hour old: among younger ones the quick are finished first, which would make the checks look faster than they are. */
export async function readPrChecks(env: Env, slug: string | null, now: number): Promise<PrChecks | null> {
  const before = `<=${new Date(now - 3_600_000).toISOString().slice(0, 19)}Z`;
  const which = ["--event", "pull_request", "--created", before, "--limit", String(PR_RUN_LIMIT), "--json", "headSha,status,conclusion,startedAt,updatedAt,workflowName"];
  const res = await runList(env, slug, which, (text) => parsePrChecks(text, PR_RUN_LIMIT));
  return "got" in res ? res.got : null;
}

/** issues: also ask which issues each pull request closes; an older gh does not know that field. */
export function readGithub(env: Env, slug: string | null, issues = false): Promise<GhRead> {
  if (!slug) return Promise.resolve({ absent: "this checkout has no GitHub repository" });
  return new Promise((done, fail) => {
    const deadline = Date.now() + TIMEOUT_MS;
    const own = env.GH_CMD;
    const read = (limit: number) => {
      const args = ["pr", "list", "--repo", slug, "--state", "open", "--limit", String(limit), "--json", issues ? `${FIELDS},closingIssuesReferences` : FIELDS], left = Math.max(1, deadline - Date.now());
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
