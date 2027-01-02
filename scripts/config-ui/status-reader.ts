// Joins the eight sources of the Status page: seven on this machine, and GitHub. Each source keeps its last good read, so one that fails never blanks another.
import { execFile } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync, readdirSync, readFileSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join } from "node:path";
import { mayExist } from "../state/open-readonly.mjs";
import { t3Nodes, t3StoreFile, t3TicketRuns } from "./agui/fleet";
import { gateTurns } from "./gate-turns";
import { inHandoverRoot, newestChiefDoc, readLedger, readPrs, repoSlug, type OwedItem } from "./board";
import { runningVersion } from "./roadmap";
import { pointerThere } from "../state/chief-order.mjs";
import { resolveRoot } from "../state/db.mjs";
import { readBranches, readDbFacts, readTicketRuns, type GateAnswer } from "./status-db";
import { readGithub, readMainCiRuns, readPrChecks, type GhMainCiRun } from "./status-github";
import { createHistory } from "./status-history";
import { createMirror, readPromises } from "./status-jira";
import { buildStatus, NO_VERSION, ticketMore, ticketSessions, userAnswer, type Facts } from "./status-model";
import { RUNS_SHOWN, ticketRuns } from "./status-runs";
import type { Closed, MainCi, MainCiRun, MergedPr, OperatorPart, PrChecks, RedMainItem, Src, SrcId, StatusModel, TicketMore, TicketRuns, TrackerKind } from "./status-types";
import { readWaits } from "./status-waits";
import { finishClosed, readGithubTickets, readLocalTickets, trackerKind, type Merged } from "./status-tracker";
import { jiraCopy } from "./tracker-sources";

type Env = Record<string, string | undefined>;
/** env is the server's own; senv adds the settings files to it. repo is the project's checkout, project the folder whose settings name its tracker. */
export type ReaderOpts = { env: Env; senv: () => Env; repo: string; project?: string; now: () => number; redact: (s: string) => string };
export type StatusReader = {
  read(version?: string): Promise<StatusModel>; closed(version?: string): Promise<{ tag: string; tickets: Closed[] }>;
  /** The version a page without one in its address shows; null before the first read. */
  running(): string | null;
  /** How many milliseconds the last answer was built. */
  took(): number;
  ticket(key: string): Promise<TicketMore | null>; needs(): Promise<OperatorPart | { userView: true }>;
};

const REUSE_MS = 5_000, HOUR = 3_600_000, GITHUB_MS = 60_000, PR_CHECKS_MS = 1_800_000, QUESTIONS_MS = 120_000, QUESTIONS_LIMIT_MS = 30_000, ORDER_MS = 30_000, TURNS_MS = 600_000, KEEP_MS = 60_000;
const stampOf = (paths: (string | false | null | undefined)[]) => paths.map((p) => { try { const s = p ? statSync(p, { throwIfNoEntry: false }) : undefined; return s ? [s.mtimeMs, s.size].join(":") : "-"; } catch { return "?"; } }).join("|");
const turn = () => new Promise<void>((r) => setImmediate(r));
const PRIORITY = join(import.meta.dir, "../handover/chief-kit/priority.sh");
const FLEET = join(import.meta.dir, "fleet.sh"), ASKS = join(import.meta.dir, "status-asks.ts");
const ASKS_ENV = ["PATH", "HOME", "HANDOVER_DIR", "HIMMEL_BUCKET_DIR", "HIMMEL_CHIEF_DOC", "HIMMEL_JIRA_MIRROR", "JIRA_PROJECT_KEY", "HIMMEL_CONFIG_DIR", "TICK_STATE_DIR", "TICKET_STATUS_STATE_DIR"];
/** What is owed. null rows = there is no ledger on this machine; the questions found outside it can still be there. null questions = they could not be read, or are still being read (outsideReading). */
type OwedRead = { rows: Facts["owed"]; questions: OwedItem[] | null; outsideMissing: boolean; outsideReading?: boolean; specsRead?: boolean };
type GitRead = { of: Facts["git"] & {}; recent: MergedPr[] };
type Questions = { items: OwedItem[]; missing: string[]; specs: boolean };
/** A read: its value, the time of its data, and why it is not complete. null value = the source is not on this machine. */
type Got<T> = { value: T | null; at?: string | null; reason?: string; state?: Src["state"] };

const ROOT = String.raw`(?:~|(?<![\w.:/])/(?:home|Users|root|tmp|var|run|mnt|media|srv|opt|etc|data|usr|private|Volumes))`;
const QUOTED_OPEN = new RegExp(String.raw`(?:(?<=^|[^\p{L}\d\\])|(\\+))(["'\x60])(${ROOT}/)`, "gu");
const WORD = /[\p{L}\d]/u;
const NAME = String.raw`(?:\([^()/\n"\x60;:]*\)|\[[^\[\]/\n"\x60;:]*\]|[^\s/"'\x60,;:)\]]|(?<=[\p{L}\d])'(?=[\p{L}\d]))`;
const NOT_DISK = String.raw`(?<!/Volumes/[^/\n]*)`;
const SPACE = String.raw`(?<!${NOT_DISK}\.(?:md|jsonl?|tsv|csv|sh|txt|pdf|log|html?|ya?ml|png|jpe?g|zip|docx?|xlsx?)[.!?]?)(?:[^\S\n]|,)`;
const SENTENCE = String.raw`[^/\n]*\s(?:is|are|was|were|has|have|then)\s[^/\n]*/[\w%\-]+(?![\w%\-/]|\.\w|[^\n]*(?:\S/|\(file\)))`;
const MORE = String.raw`(?!${NOT_DISK}${SENTENCE})${SPACE}(?:${SPACE}|${NAME})*(?<![\s,][(\[{<=|]*)(?=/)`;
const RELATIVE = String.raw`(?<![\w/]|https?://[\w.:%/@+~\-]*)[\w.\-]+(?:/[\w.\-]+)+\.(?:md|jsonl?|tsv|sh|txt)\b|(?<![\w/]|https?://[\w.:%/@+~\-]*)[\w.\-]+\.(?:md|jsonl)\b`;
const PATHS = new RegExp(String.raw`${ROOT}(?:/${NAME}*)+(?:${MORE}(?:/${NAME}*)+)*|${RELATIVE}`, "gu"), PATH_HERE = new RegExp(PATHS.source, "yu");

function unescapedQuote(s: string, start: number, end: number, q: string): number {
  for (let i = start; i < end; i++) {
    if (s[i] !== q) continue;
    let bs = 0;
    while (s[i - 1 - bs] === "\\") bs++;
    if (bs % 2 === 0 && (q !== "'" || !WORD.test(s[i + 1] ?? ""))) return i;
  }
  return -1;
}

function maskQuoted(s: string): string {
  QUOTED_OPEN.lastIndex = 0;
  let out = "", pos = 0, m: RegExpExecArray | null;
  while ((m = QUOTED_OPEN.exec(s)) !== null) {
    const [, slashes = "", q = "", root = ""] = m;
    const escaped = slashes.length % 2 === 1, pathStart = m.index + m[0].length - root.length;
    const nl = s.indexOf("\n", pathStart), lineEnd = nl === -1 ? s.length : nl;
    PATH_HERE.lastIndex = pathStart;
    PATH_HERE.test(s);
    const close = unescapedQuote(s, PATH_HERE.lastIndex, lineEnd, q);
    if (!escaped && close === -1) continue;
    const stop = close === -1 ? lineEnd : close, next = close === -1 ? lineEnd : close + 1;
    const cut = escaped && stop - pathStart >= 2 && s[stop - 2] === "\\" && s[stop - 1] === q ? stop - 2 : stop;
    out += s.slice(pos, pathStart) + "(file)" + s.slice(cut, next);
    pos = QUOTED_OPEN.lastIndex = next;
  }
  return pos === 0 ? s : out + s.slice(pos);
}

export const noPaths = (s: string) => maskQuoted(s).replace(PATHS, "(file)");

/** A read that takes seconds, never waited for: the last answer while a new one is on its way, "reading" where there is none or only a much too old value. first: that one is waited for. */
function behind<T>(every: number, now: () => number, get: () => Promise<Got<T>>, fresh: () => void, first = false): () => Promise<Got<T>> {
  type Last = { got?: Got<T>; error?: unknown; at: number };
  let last: Last | null = null, run: Promise<Last> | null = null;
  return async () => {
    const age = last ? Math.abs(now() - last.at) : Infinity;
    if (age >= every) run ??= get().then((got) => ({ got }), (error) => ({ error })).then((r) => { run = null; last = { ...r, at: now() }; fresh(); return last; });
    const use = last && (age < 5 * every || !last.got || last.got.value === null) ? last : await Promise.race([
      ...(first ? [] : [null]),
      run!,
    ]);
    if (!use) return { value: null, state: "reading" };
    if (!use.got) throw use.error;
    return use.got;
  };
}

class Source<T> {
  private owner = 0; private good: T | null = null; private at: string | null = null; private state: Src["state"] = "absent"; private reason?: string;
  constructor(private limit: number | null, private o: ReaderOpts) {}
  async read(get: () => Got<T> | Promise<Got<T>>): Promise<T | null> {
    const owner = this.owner;
    try {
      const got = await get();
      if (owner !== this.owner) return got.value;
      if (got.state === "reading") { this.state = "reading"; this.reason = undefined; return null; }
      this.good = got.value;
      this.at = got.at === undefined ? (got.value === null ? null : new Date(this.o.now()).toISOString()) : got.at;
      this.state = got.state ?? (got.value === null ? "absent" : "ok");
      this.reason = got.reason;
    } catch (e) {
      if (owner !== this.owner) return null;
      this.state = "error";
      this.reason = noPaths(this.o.redact(String((e as Error)?.message ?? e))).slice(0, 200);
    }
    return this.good;
  }
  /** The last good answer belongs to something else now, and so does one that is still on its way. */
  forget() { this.owner++; this.good = null; this.at = null; }
  src(): Src {
    const at = this.state === "reading" ? null : this.at;
    const old = this.limit !== null && this.state !== "absent" && this.state !== "reading" && (at === null || this.o.now() - Date.parse(at) > this.limit);
    return { state: this.state, ...(this.reason ? { reason: this.reason } : {}), ...(at ? { at } : {}), stale: old };
  }
}

function newDroppedWork(kinds?: Record<string, { new: number }>): string {
  const parts: string[] = [];
  let total = 0;
  for (const kind of ["working copies", "missing work", "unowned", "stalled", "unreferenced commits"]) {
    const n = kinds?.[kind]?.new;
    if (n === undefined || !Number.isSafeInteger(n) || n < 0) return "";
    total += n;
    if (n) parts.push(n + " " + kind);
  }
  return ", " + total + " new" + (parts.length ? ": " + parts.join(", ") : "");
}

/** Only emit known labels and counts. Reports can include private locations. */
export function auditNotes(dir: string, now: number, workers = join(import.meta.dir, "../audits")): StatusModel["notes"] {
  const notes: StatusModel["notes"] = [];
  for (const [name, title] of [["dropped-work", "Dropped work"], ["own-limits", "Public account details"], ["fleet-report", "Fleet cost"]]) {
    const file = join(dir, name + ".json");
    let text = "the last check was incomplete";
    try {
      if (!existsSync(file) && !(existsSync(dirname(dir)) && existsSync(join(workers, name + ".py")))) continue;
      const { state, count, complete, report } = JSON.parse(readFileSync(file, "utf8"));
      const age = now - complete * 1000;
      if (!Number.isSafeInteger(complete) || !complete || age < 0 || age >= 48 * HOUR) text = "no complete check in two days";
      else if (state === "unset" || (state === "ok" && count === 0)) continue;
      else if (state === "found" && Number.isSafeInteger(count) && count > 0) {
        text = count + (count === 1 ? " item needs review" : " items need review");
        if (name === "dropped-work") text += newDroppedWork(report?.kinds);
      }
      if (name === "dropped-work" && state === "found") text += "; full list in ~/.himmel/state/station-checks/nightly/dropped-work-all.txt";
    } catch { text = "the report could not be read"; }
    notes.push({ id: "audit-" + name, kind: "audit", tone: "bad", text: title + " — " + text, n: 1, refs: [] });
  }
  return notes;
}

/** Count only: a job's name can say something private. */
export function failedJobNotes(file: string): StatusModel["notes"] {
  if (!existsSync(file)) return [];
  let text = "the last check could not be read", n = 1;
  try {
    const rows = readFileSync(file, "utf8").split("\n").filter(Boolean).map((line) => line.split("\t")).filter((row) => row[3] !== "2");
    const failed = rows.filter((row) => row[1] === "failed").length;
    if (failed) { n = failed; text = failed + (failed === 1 ? " job" : " jobs") + " failed on the last run; see systemctl --user --failed"; }
    else if (!rows.some((row) => row[0] === "unreadable")) return [];
  } catch { n = 1; }
  return [{ id: "failed-jobs", kind: "audit", tone: "bad", text: "Timer jobs of this computer — " + text, n, refs: [] }];
}

const RUNNING_STATUS = new Set(["in_progress", "queued", "waiting", "pending", "requested"]);
const FAILED_CONCLUSION = new Set(["failure", "timed_out", "startup_failure"]);

function mainCiFiles(env: Env) {
  const home = env.HOME || homedir();
  const state = env.TICK_STATE_DIR || join(home, ".himmel/state");
  const checks = env.STATION_CHECK_STATE_DIR || join(home, ".himmel/state/station-checks");
  return {
    cadence: env.CI_CADENCE_STATE || join(state, "ci-cadence.cache"),
    redJson: join(env.CP_STATE_DIR || join(home, ".himmel/state/cp"), "red-main.json"),
    redTsv: join(checks, "red-main.tsv"),
    jobsTsv: join(checks, "failed-jobs.tsv"),
  };
}

export function readMainCi(
  env: Env,
  slug: string | null,
  plain: (s: unknown) => string,
  liveRuns: GhMainCiRun[] | null = null,
  liveUnavailable = false,
): MainCi | null {
  if (liveUnavailable) return null;
  const files = mainCiFiles(env);
  const running: MainCiRun[] = [];
  const red: RedMainItem[] = [];
  let last: MainCiRun | undefined;
  let latestGreen: GhMainCiRun | undefined;
  let latestDeciding: GhMainCiRun | undefined;

  if (liveRuns !== null) {
    const ordered = [...liveRuns].sort((a, b) => b.id - a.id);
    for (const r of ordered) {
      if (RUNNING_STATUS.has(r.status)) running.push({ id: r.id, workflow: r.workflow, status: r.status, at: r.at });
    }
    const completed = ordered.filter((r) => r.status === "completed");
    latestGreen = completed.find((r) => r.conclusion === "success");
    latestDeciding = completed.find((r) => r.conclusion === "success" || (r.conclusion !== null && FAILED_CONCLUSION.has(r.conclusion)));
    const newest = completed[0] ?? ordered[0];
    if (newest) last = { id: newest.id, workflow: newest.workflow, status: newest.status, conclusion: newest.conclusion, at: newest.at };
  }

  if (last === undefined && existsSync(files.cadence)) {
    try {
      const lines = readFileSync(files.cadence, "utf8").split("\n").slice(1);
      for (const line of lines) {
        if (!line.trim()) continue;
        const [wf, status = "", concl = "-", epochStr = "0", idStr = "0"] = line.split("\t");
        if (wf !== "ci.yml" && wf !== "main-full.yml") continue;
        const epoch = Number(epochStr), id = Number(idStr) || 0;
        const at = Number.isFinite(epoch) && epoch > 0 ? new Date(epoch * 1000).toISOString() : null;
        if (liveRuns === null && wf === "ci.yml" && RUNNING_STATUS.has(status)) running.push({ id, workflow: wf, status, at });
        if (status && status !== "none" && (wf === "ci.yml" || !last)) {
          last = { id, workflow: wf, status, conclusion: concl === "-" ? null : concl, at };
        }
      }
    } catch {
      return null;
    }
  }

  const tsvRed: RedMainItem[] = [];
  let tsvExists = false;
  let tsvCleared = false;
  let tsvMtimeMs = 0;
  if (existsSync(files.redTsv)) {
    try {
      tsvExists = true;
      tsvMtimeMs = statSync(files.redTsv).mtimeMs;
      for (const line of readFileSync(files.redTsv, "utf8").split("\n")) {
        if (!line.trim()) continue;
        const cols = line.split("\t");
        if (cols[1] !== "red" || (cols[0] !== "main" && !/^run-\d+$/.test(cols[0]))) continue;
        if (cols[3] === "2") {
          tsvCleared = true;
          continue;
        }
        const m = /\bCI run (\d+)\b/.exec(cols[7] ?? "");
        const cm = /\bcommit ([0-9a-f]{7,40})\b/i.exec(cols[7] ?? "");
        tsvRed.push({
          id: cols[0],
          runId: m ? Number(m[1]) : null,
          workflow: "ci.yml",
          commit: cm ? cm[1].slice(0, 9) : "",
          checks: cols[7] ? [plain(cols[7])] : [],
        });
      }
    } catch {
      return null;
    }
  }

  let hasOpenCiEpisode = false;
  let maxOpenCiRunId = 0;
  if (existsSync(files.redJson)) {
    try {
      const redJsonMtimeMs = statSync(files.redJson).mtimeMs;
      const data = JSON.parse(readFileSync(files.redJson, "utf8")) as { v?: number; repo?: string; episodes?: { id?: string; first?: string; state?: string; guard?: number; checks?: unknown[]; runs?: { id?: number; wf?: string }[] }[] };
      if (data.v !== 1 || !Array.isArray(data.episodes)) return null;
      if (!data.repo || !slug || data.repo.toLowerCase() === slug.toLowerCase()) {
        for (const ep of data.episodes) {
          if (ep.state === "past") continue;
          const runs = Array.isArray(ep.runs) ? ep.runs : [];
          const rawChecks = Array.isArray(ep.checks) ? ep.checks.map(String) : [];
          const hasGuard = (Number(ep.guard) || 0) > 0 || rawChecks.some((c) => c === "guard-corpus-full");
          const ciRuns = runs.filter((r) => !r?.wf || r.wf === "ci.yml");
          const hasCiRun = !runs.length || ciRuns.length > 0;
          const onlyCi = !hasGuard && runs.every((r) => !r?.wf || r.wf === "ci.yml");
          const maxRunId = runs.reduce((m, r) => (Number.isSafeInteger(r?.id) && Number(r!.id) > m ? Number(r!.id) : m), 0);
          if (onlyCi && latestGreen && (!maxRunId || maxRunId <= latestGreen.id)) continue;
          if (onlyCi && (!liveRuns || liveRuns.length === 0)) {
            if (tsvCleared) continue;
            if (tsvExists && tsvRed.length === 0 && tsvMtimeMs > redJsonMtimeMs) continue;
          }
          if (hasCiRun) hasOpenCiEpisode = true;
          for (const r of ciRuns) {
            if (Number.isSafeInteger(r?.id) && Number(r!.id) > maxOpenCiRunId) maxOpenCiRunId = Number(r!.id);
          }
          const lastRun = runs.at(-1);
          red.push({
            id: String(ep.id ?? ""),
            runId: Number.isSafeInteger(lastRun?.id) ? Number(lastRun!.id) : null,
            workflow: String(lastRun?.wf ?? "ci.yml"),
            commit: String(ep.first ?? "").slice(0, 9),
            checks: rawChecks.map((c) => plain(c.replace(/^[\w./-]*\/([\w.-]+)$/, "$1"))),
          });
        }
      }
    } catch {
      return null;
    }
  }

  const activeTsv = tsvRed.filter((item) => {
    if (latestGreen && (!item.runId || item.runId <= latestGreen.id)) return false;
    if (!hasOpenCiEpisode) return true;
    return maxOpenCiRunId > 0 && item.runId !== null && item.runId > maxOpenCiRunId;
  });
  if (activeTsv.length) red.push(...activeTsv);

  if (latestDeciding && latestDeciding.conclusion && FAILED_CONCLUSION.has(latestDeciding.conclusion)) {
    const coveredByLinked = red.some((item) => item.runId === latestDeciding.id);
    const coveredByUnnumberedTsv = activeTsv.length > 0 && activeTsv.every((item) => item.runId === null);
    if (!coveredByLinked && !coveredByUnnumberedTsv) {
      red.push({
        id: `run-${latestDeciding.id}`,
        runId: latestDeciding.id,
        workflow: latestDeciding.workflow,
        commit: latestDeciding.headSha.slice(0, 9),
        checks: [plain(latestDeciding.conclusion)],
      });
    }
  }

  return { running, red, ...(last ? { last } : {}) };
}

const handInDir = (env: Env) => join(env.TICK_STATE_DIR || join(env.HOME || homedir(), ".himmel/state"), "merge-green");

/** What is handed in to be merged, and the only place that knows how: a file per pull request, named by its number, whose first line is the version. null = nothing is handed in on this machine. */
export function readHandedIn(env: Env): Map<number, string> | null {
  const dir = handInDir(env);
  try {
    return new Map(readdirSync(dir).filter((name) => /^\d+$/.test(name)).map((name) => {
      try { return [Number(name), readFileSync(join(dir, name), "utf8").split("\n")[0].trim()] as const; } catch { return [Number(name), ""] as const; }
    }));
  } catch { return null; }
}

const STUCK: Record<string, string> = {
  "lost-run": "lost a background run", "cut-off": "was cut off", "past-limit": "has a background run over its limit",
  approval: "waits for an approval", person: "waits for a person",
};

/** The threads the state feed last found standing still; no file means that nothing looks on this machine. */
export function stuckNotes(file: string, now: number): StatusModel["notes"] {
  if (!existsSync(file)) return [];
  const note = (text: string, n = 1): StatusModel["notes"] => [{ id: "stuck-threads", kind: "audit", tone: "bad", text: "Waiting threads — " + text, n, refs: [] }];
  try {
    const { complete, rows, error } = JSON.parse(readFileSync(file, "utf8"));
    if (!Number.isSafeInteger(complete) || now - complete * 1000 >= HOUR / 2) return note("no look in the last 30 minutes");
    if (error) return note("T3's state could not be read");
    if (!rows.length) return [];
    const short = (id: string) => "…" + id.slice(-8);
    const threads = (rows as { kind: string; thread: string; lead: string | null; since: string; ids?: string[] }[]).filter((r, i, all) => all.findIndex((o) => o.thread === r.thread) === i);
    const each = threads.slice(0, 10).map((r) =>
      `${short(r.thread)} ${STUCK[r.kind] ?? "stands still"}${r.ids?.length ? " (" + short(r.ids[0]) + ")" : ""} since ${r.since.slice(11, 16)} UTC (${r.lead ? "lead " + short(r.lead) : "no lead"})`);
    return note(each.join("; ") + (threads.length > 10 ? `; and ${threads.length - 10} more` : ""), threads.length);
  } catch { return note("the report could not be read"); }
}

export const operatorViewOn = (env: Env): boolean => env.HIMMEL_STATUS_OPERATOR_VIEW?.trim().toLowerCase() === "on";

/** The version a page without one in its address shows. */
const runningOf = (j: Facts["jira"]): string | null => (j ? j.current ?? NO_VERSION : null);

export function createStatusReader(o: ReaderOpts): StatusReader {
  let shared: { what: string; key: string; at: number; until: number; out: Promise<ReturnType<typeof buildStatus>> } | null = null;
  let running: string | null = null, took = 0;
  const jira = new Source<Facts["jira"] & {}>(HOUR, o), db = new Source<Facts["db"] & {}>(HOUR, o), git = new Source<GitRead>(24 * HOUR, o);
  const t3 = new Source<Facts["t3"] & {}>(null, o), workers = new Source<Facts["workers"] & {}>(null, o), owed = new Source<OwedRead>(null, o), github = new Source<Facts["github"] & {}>(HOUR, o);
  const promises = new Map<string, Source<Facts["promises"] & {}>>();
  const kept = new Map<string, { at: number; value: unknown }>();
  const reuse = <T>(key: string, get: () => T): T => {
    const hit = kept.get(key), t = o.now();
    if (hit && Math.abs(t - hit.at) < REUSE_MS) return hit.value as T;
    const value = get();
    kept.set(key, { at: t, value });
    if (value instanceof Promise) value.catch(() => kept.delete(key));
    return value;
  };
  const project = o.project ?? o.repo;
  const settings = () => reuse("settings", () => { const env = o.senv(); const copy = jiraCopy(env, project); return { env, slug: repoSlug(env, o.repo) ?? null, copy, named: trackerKind(env, project, !!copy) }; });
  const forOperator = () => operatorViewOn(settings().env);
  const notShown = { value: null, reason: "only the operator's view shows it" };
  let ticketsFrom = "";
  let mirror: { id: string; read: ReturnType<typeof createMirror>["read"] } | null = null;
  let history: { id: string; read: ReturnType<typeof createHistory>["read"] } | null = null;
  const bucketWith = (env: Env, name: string): string | null => {
    const file = env.HIMMEL_BUCKET_DIR ? join(env.HIMMEL_BUCKET_DIR, name) : inHandoverRoot(env, name);
    return file && existsSync(file) ? file.slice(0, -name.length) : null;
  };

  const unreadFiles = (bad: number, where: string) => (bad ? { reason: `${bad} ${bad === 1 ? "file" : "files"} of the ${where} could not be read` } : {});
  async function readJira(): Promise<Got<Facts["jira"] & {}>> {
    const { copy } = settings();
    if (!copy) return { value: null, reason: "there is no local Jira copy on this machine" };
    const { dir, project } = copy, id = `${dir}\0${project}`;
    if (mirror?.id !== id) mirror = { id, read: createMirror(dir, project, o.redact).read };
    const { issues, lastSync, bad } = await reuse(`jira\0${id}`, mirror.read);
    if (!issues.size && bad) throw new Error("no ticket of the local Jira copy could be read");
    if (!issues.size) return { value: null, reason: "there is no local Jira copy on this machine" };
    finishClosed(issues);
    const { current, list } = runningVersion(dir, project, issues.values());
    return { value: { issues, versions: list, current }, at: lastSync, ...unreadFiles(bad, "copy") };
  }
  type Tracked = { kind: TrackerKind; got: Got<Facts["jira"] & {}>; merged?: Merged };
  async function readTickets(env: Env, slug: string | null, named: TrackerKind | null): Promise<Tracked> {
    const none: Tracked = { kind: "none", got: { value: null, reason: "no tracker is set up for this project" } };
    if (named === "none") return none;
    if (named === "jira") return { kind: "jira", got: await readJira() };
    if (named !== "github") {
      const value = await reuse("local", () => readLocalTickets(env, project, o.redact));
      if (value || named === "local") return { kind: "local", got: value ? { value: value.tickets, ...unreadFiles(value.bad, "list") } : { value: null, reason: "the ticket list is empty" } };
    }
    if (!slug) return none;
    const { value, reason, at } = await readIssues(slug);
    if (!value) return named ? { kind: "github", got: { value, reason } } : none;
    return named || value.tickets.issues.size ? { kind: "github", got: { value: value.tickets, at }, merged: value.merged } : none;
  }
  async function readGit(): Promise<Got<GitRead>> {
    const { named, copy } = settings(), project = (named === "jira" && copy?.project) || "", id = `${o.repo}\0${project}`;
    if (history?.id !== id) history = { id, read: createHistory(o.repo, project).read };
    const h = await history.read();
    return h ? { value: h, at: h.fetchedAt } : { value: null, reason: "there is no fetched main branch to read" };
  }
  let orderFile: string | undefined;
  function readDb(about?: string): Got<Facts["db"] & {}> {
    try {
      orderFile = undefined;
      const facts = readDbFacts(o.env, (file) => { orderFile = file; }, about);
      return { value: facts, at: facts.lastIngest, ...(facts.enabled ? {} : { state: "disabled" as const, reason: "the state database is switched off, so this is the last recorded data" }) };
    } catch (e) {
      if ((e as { code?: string }).code === "bad-call" && /no database/.test(String((e as Error).message))) return { value: null, reason: "there is no state database on this machine yet" };
      throw e;
    }
  }
  const t3Opts = () => ({ script: FLEET, env: { T3_SEND_PROJECT: o.repo, ...o.env } });
  function agentsOf(f: Facts, key: string): TicketMore["agents"] {
    if (!f.t3) return undefined;
    const sessions = ticketSessions(f, key);
    let t: ReturnType<typeof t3TicketRuns>;
    try { t = t3TicketRuns(t3Opts(), key, sessions.map((s) => s.threadId)); } catch { t = null; }
    return { running: sessions.map((s) => ({ ...s, run: t?.runs.get(s.threadId) ?? null })), since: t?.since ?? null, ...(t ? {} : { unread: true as const }) };
  }
  function readT3(): Got<Facts["t3"] & {}> {
    const store = t3StoreFile(o.env);
    if (!store || !mayExist(store)) return { value: null, reason: "there is no T3 session store on this machine" };
    const nodes = t3Nodes(t3Opts(), o.redact);
    if (!nodes) throw new Error("the T3 session store cannot be read");
    return { value: nodes };
  }
  function readWorkers(env: Env): Got<Facts["workers"] & {}> {
    const r = reuse("workers", () => readPrs(env));
    const fresh = r.state === "ok" ? Object.fromEntries(Object.entries(r.prs).filter(([key]) => o.now() - Date.parse(r.seen[key]) <= HOUR)) : {};
    return r.state === "ok" ? { value: fresh, ...(r.unread.length ? { reason: `${r.unread.length} worker records could not be read` } : {}) } : { value: null, reason: "there are no worker records on this machine" };
  }
  const plain = (s: unknown) => noPaths(o.redact(String(s)));
  const unshare = () => { shared = null; };
  const allTurns = gateTurns(() => t3Opts(), o.now), readTurns = behind<GateAnswer[]>(TURNS_MS, o.now, async () => ({ value: await allTurns() }), unshare);
  const readQuestions = behind<Questions>(QUESTIONS_MS, o.now, () => new Promise((done, fail) => {
    const { env } = settings();
    execFile(process.execPath, [ASKS], { env: Object.fromEntries(ASKS_ENV.map((k) => [k, env[k]])) as NodeJS.ProcessEnv, timeout: QUESTIONS_LIMIT_MS, maxBuffer: 16 * 1024 * 1024 }, (err, out) => {
      if (err) return fail(err);
      try {
        const { items, missing, specs } = JSON.parse(out) as Questions;
        done({ value: { missing, specs, items: items.map((i) => ({ ...i, title: plain(i.title), ctx: plain(i.ctx) })) } });
      } catch (e) { fail(e); }
    });
  }), unshare);
  /** What GitHub said about one repository is never shown for another. */
  function ofRepo<T>(get: (slug: string | null) => Promise<Got<T>>, first = false, every = GITHUB_MS): (slug: string | null) => Promise<Got<T>> {
    let of: string | null | undefined, read: () => Promise<Got<T>>;
    return (slug) => {
      if (of !== slug) { of = slug; read = behind(every, o.now, () => get(slug), unshare, first); }
      return read();
    };
  }
  const readIssues = ofRepo<{ tickets: Facts["jira"] & {}; merged: Merged }>(async (slug) => {
    const { env } = settings();
    if (!slug) return { value: null, reason: "this project has no GitHub repository" };
    const got = await readGithubTickets(env, project, slug, o.redact);
    return "absent" in got ? { value: null, reason: got.absent } : { value: got, at: new Date(o.now()).toISOString() };
  }, true);
  const readHub = ofRepo<Facts["github"] & {}>(async (slug) => {
    const { env, named } = settings();
    const res = await readGithub(env, slug, named === "github" || named === null);
    const at = new Date(o.now()).toISOString();
    if (!("prs" in res)) return { value: null, reason: res.absent };
    return { value: res.prs, at };
  });
  const readMainRuns = ofRepo<GhMainCiRun[]>(async (slug) => {
    const { env } = settings();
    const res = await readMainCiRuns(env, slug);
    if (!("runs" in res)) return { value: null, state: "absent" };
    return { value: res.runs, state: "ok" };
  });
  const readChecks = ofRepo<PrChecks>(async (slug) => ({ value: await readPrChecks(settings().env, slug, o.now()) }), false, PR_CHECKS_MS);
  const readOrder = behind<Facts["order"] & {}>(ORDER_MS, o.now, () => new Promise((done) => {
    const { env } = settings();
    execFile("bash", [PRIORITY, "export-json"], { env: env as NodeJS.ProcessEnv, timeout: QUESTIONS_LIMIT_MS, maxBuffer: 16 * 1024 * 1024 }, (err, out) => {
      try {
        if (err) throw err;
        const { overlay } = JSON.parse(out) as { overlay: { title: string; buckets: { title: string; waves: string[][] }[] } | null };
        done({ value: overlay && { title: plain(overlay.title), rows: overlay.buckets.map((b) => ({ title: plain(b.title), keys: b.waves.flat() })) } });
      } catch { done({ value: { title: "The order of work", rows: [], unread: true } }); }
    });
  }), unshare);
  async function readOutside(): Promise<Pick<OwedRead, "questions" | "outsideMissing" | "outsideReading" | "specsRead">> {
    try {
      const got = await readQuestions();
      if (got.state === "reading") return { questions: null, outsideMissing: false, outsideReading: true, specsRead: false };
      const { items, missing, specs } = got.value!;
      return { questions: items, outsideMissing: missing.length > 0, specsRead: specs };
    } catch { return { questions: null, outsideMissing: true, specsRead: false }; }
  }
  async function readOwed(env: Env): Promise<Got<OwedRead>> {
    const bucket = bucketWith(env, "owed.jsonl");
    if (!bucket) {
      const outside = env.HIMMEL_BUCKET_DIR || newestChiefDoc(env) ? { rows: null, ...await readOutside() } : null;
      return { value: outside, at: null, state: "absent", reason: "there is no owed ledger on this machine" };
    }
    const { rows, damaged } = readLedger(bucket);
    if (damaged) throw new Error(`${damaged} ${damaged === 1 ? "line" : "lines"} of the owed ledger cannot be read`);
    return { at: statSync(join(bucket, "owed.jsonl")).mtime.toISOString(), value: { ...await readOutside(), rows: rows.map((r) => ({
      ...r, id: noPaths(o.redact(r.id)), text: noPaths(o.redact(String(r.text ?? r.id))), ...shownStep(r.next_action),
    })) } };
  }
  function shownStep(step: unknown) {
    if (typeof step !== "string") return { mark: undefined };
    const safe = o.redact(step), shown = noPaths(safe);
    return { next_action: shown, mark: shown === safe ? undefined : createHash("sha256").update(safe).digest("hex").slice(0, 16) };
  }
  function readPromised(env: Env, version: string): Got<Facts["promises"] & {}> {
    const name = `specs/versions/${version}-promise.tsv`, bucket = /^[\w.-]+$/.test(version) ? bucketWith(env, name) : null;
    const read = bucket && readPromises(bucket, version);
    return bucket && read ? { at: statSync(join(bucket, name)).mtime.toISOString(), value: { of: read.of, list: read.list.map((p) => ({ ...p, part: o.redact(p.part), text: o.redact(p.text) })) } } : { value: null, reason: "this version has no promise file on this machine" };
  }

  async function facts(asked?: string, about?: string): Promise<{ f: Facts; version: string | null; reading: boolean }> {
    const { env, slug, named, copy } = settings(), operator = forOperator(), from = JSON.stringify([slug, named, copy]);
    if (from !== ticketsFrom) for (const source of [jira, github]) source.forget();
    ticketsFrom = from;
    let kind: TrackerKind = named ?? "none", tied: Merged | undefined;
    const [j, g, h, l, mr, pc] = await Promise.all([
      jira.read(async () => {
        const t = await readTickets(env, slug, named);
        kind = t.kind;
        tied = t.merged;
        return t.got;
      }),
      git.read(readGit),
      github.read(() => (slug ? readHub(slug) : { value: null, reason: "this project has no GitHub repository" })),
      owed.read(() => (operator ? readOwed(env) : notShown)),
      readMainRuns(slug).catch(() => ({ value: null, state: "error" as const })),
      readChecks(slug).catch(() => ({ value: null })),
    ]);
    const early = { jira: jira.src(), git: git.src(), github: github.src(), owed: owed.src() };
    let d = await db.read(() => readDb(about));
    const unavailable = d?.orderUnread || (pointerThere(o.env) && (db.src().state !== "ok" || !d?.rows.some((r) => r.type === "line")));
    if (unavailable && d) d = { ...d, rows: d.rows.filter((r) => r.type !== "line" && r.body.src !== "list:order" && !String(r.body.src).startsWith("order:")) };
    const lined = unavailable || d?.rows.some((r) => r.type === "line");
    const ordered: Got<Facts["order"]> = unavailable ? { value: { title: "The order of work", rows: [], unread: true } }
      : lined ? { value: null } : await readOrder(), order = ordered.value;
    await turn();
    const s = await t3.read(readT3);
    await turn();
    const w = await workers.read(() => readWorkers(env));
    await turn();
    const waits = operator ? await reuse("waits", async () => readWaits(env)) : undefined;
    running = runningOf(j);
    const version = j ? asked ?? running : null;
    let promised = promises.get(version ?? "");
    if (!promised) promised = new Source<Facts["promises"] & {}>(null, o);
    const p = await promised.read(() => (operator ? readPromised(env, version ?? "") : notShown));
    if (version === null || version === NO_VERSION || j!.versions.some((v) => v.n === version)) promises.set(version ?? "", promised);
    const sources: Record<SrcId, Src> = { ...early, db: db.src(), t3: t3.src(), workers: workers.src(), promises: promised.src() };
    const mainUnavailable = mr.state === "reading" || mr.state === "error";
    const mainCi = readMainCi(env, slug, plain, mr.value, mainUnavailable);
    return { f: { userView: !operator, branches: reuse("branches", () => readBranches(o.env)), jira: j, tracker: kind, db: d, git: tied ? new Map([...(g?.of ?? []), ...tied]) : g?.of ?? null, recent: g?.recent, mainCi, prChecks: pc.value, redact: o.redact, plain, t3: s, workers: w, promises: p, owed: l?.rows ?? null, questions: l?.questions, outsideMissing: l?.outsideMissing, outsideReading: l?.outsideReading, specsRead: l?.specsRead, waits, github: h, handedIn: readHandedIn(env), order, sources, slug, turns: await readTurns().then((t) => t.value, () => null) }, version, reading: ordered.state === "reading" || !!l?.outsideReading || Object.values(sources).some((x) => x.state === "reading") };
  }
  const runsOf = (key: string): TicketRuns | null => {
    try {
      const { rows, total } = readTicketRuns(o.env, key, RUNS_SHOWN);
      return ticketRuns(rows, total, plain);
    } catch {
      return null;
    }
  };
  function stamps(): string {
    const { env, copy } = settings(), mirrorDir = copy?.dir, bucket = bucketWith(env, "owed.jsonl"), t3File = t3StoreFile(o.env);
    let dbFile: string | null = null;
    try { dbFile = resolveRoot({ env: o.env }).dbPath; } catch { dbFile = null; }
    const ciFiles = mainCiFiles(env);
    return stampOf([mirrorDir, mirrorDir && join(mirrorDir, ".cursor.json"), bucket && join(bucket, "owed.jsonl"), dbFile, dbFile && dbFile + "-wal", dbFile && join(dbFile, "../chief-order.json"), orderFile, t3File, t3File && t3File + "-wal",
      join(env.TICKET_STATUS_STATE_DIR || join(env.HOME || homedir(), ".himmel/state"), "workers"), ciFiles.cadence, ciFiles.redJson, ciFiles.redTsv, ciFiles.jobsTsv, handInDir(env), join(env.HOME || homedir(), ".himmel/state/state-feed/waiting-threads.json")]);
  }
  const build = (asked?: string) => {
    const { slug, named, copy } = settings(), operator = forOperator(), what = JSON.stringify([asked ?? null, slug, named, copy, operator]), key = what + stamps(), from = o.now();
    if (shared && shared.what === what && Math.abs(o.now() - shared.at) < KEEP_MS && (shared.key === key || from < shared.until)) return shared.out;
    const drop = () => { if (shared === run) shared = null; };
    /** until: who asks while it is being built, or within ten times as long again when that took a second or more, gets this one. */
    const run = { what, key, at: o.now(), until: Infinity, out: facts(asked).then(({ f, version, reading }) => {
      if (reading) drop();
      const result = buildStatus(f, version, o.now());
      result.model.notes.unshift(...stuckNotes(join(o.env.HOME || homedir(), ".himmel/state/state-feed/waiting-threads.json"), o.now()));
      result.model.notes.unshift(...failedJobNotes(mainCiFiles(settings().env).jobsTsv), ...auditNotes(join(o.env.HOME || homedir(), ".himmel/state/station-checks/nightly"), o.now()));
      return operator ? result : { ...result, model: userAnswer(result.model) as StatusModel };
    }) };
    run.out.then(() => { const now = o.now(); took = now - from; run.until = now - from < 1_000 ? now : now + 10 * (now - from); }, drop);
    return (shared = run).out;
  };
  return {
    read: async (version) => (await build(version)).model,
    running: () => running,
    took: () => took,
    closed: async (version) => (await build(version)).closed,
    ticket: async (key) => {
      const { f } = await facts(undefined, key), more = ticketMore(f, key);
      for (const l of more?.record?.lines ?? []) { l.what = plain(l.what); l.who &&= plain(l.who); }
      return more && { ...more, runs: runsOf(key), agents: agentsOf(f, key) };
    },
    needs: async () => {
      if (!forOperator()) return { userView: true };
      const { asks, notReady, notes, owed, work } = (await build()).model;
      if (!work?.lists.needs || !owed.reading?.includes("questions")) return { asks, notReady, notes, owed };
      const { reading, ...rest } = owed, kept = reading.filter((p) => p !== "questions");
      return { asks, notReady, notes, owed: kept.length ? { ...rest, reading: kept } : rest };
    },
  };
}
