// What the gates answered that write no answer of their own: reviewers, judges and security reviewers in their T3 threads, and how often a change that was ready to merge came back.
import { Worker, isMainThread, parentPort, workerData } from "node:worker_threads";
import { t3Results } from "./agui/fleet";
import { readPullMoves, type GateAnswer, type PullMove } from "./status-db";

type Env = Record<string, string | undefined>;

const MINUTE = 60_000, DAY = 24 * 60 * MINUTE, WEEK = 7 * DAY;
/** So much of the store is held in memory at once. */
const SLICE = 30 * MINUTE;
const GATE_OF: [RegExp, string][] = [
  [/^(?:guard(?:ed)?|security)[- ]?(?:read|review|look|question|judge)/i, "security"],
  [/^judge\b/i, "judge"],
  [/^(?:re-?)?(?:read|reader|code review|review|reviewer)\b/i, "review"],
];

/** The gate a thread stands for, by the first words of its title; a name in front of them, "builder-1: judge of #7" or "b1-77-reader", does not count. */
export const gateOfTitle = (title: string): string | null => {
  const own = title.trim().replace(/^[\w.-]*\d(?:[\w.-]*: +|-)/, "");
  return GATE_OF.find(([words]) => words.test(own))?.[1] ?? null;
};

/** Whether a reviewer found something. They end with "reader: none" or "judge: 2 findings", or begin a line with "none"; what is left over holds no change. */
export function foundSomething(result: string): boolean {
  const text = result.replace(/[*_`#>]/g, ""), last = [...text.matchAll(/\b(?:reader|judge): *(none|\d+(?= finding)|findings?)\b/gi)].at(-1);
  if (last) return !/^(?:none|0)$/i.test(last[1]);
  return !text.split("\n").some((line) => /(?:^[-\s]*|[:—–] *)(?:none\b(?! of)|no findings?\b)/i.test(line));
}

/** One answer for each time a change was ready: merged, or back at its author because of a conflict with main, a new version or a red check. One that is closed without a merge counts as neither. */
export function mergeTurns(moves: PullMove[]): GateAnswer[] {
  const ready = new Map<string, { at: number; head: string | null }>(), done = new Set<string>(), out: GateAnswer[] = [];
  for (const m of moves) {
    if (done.has(m.id)) continue;
    const at = Date.parse(m.ts), was = ready.get(m.id), say = (rest: Pick<GateAnswer, "failed" | "seconds" | "cause">) => { ready.delete(m.id); out.push({ gate: "merge", repo: m.repo, at, ...rest }); };
    if (m.state === "merged") { done.add(m.id); say({ failed: false, seconds: was ? Math.round(((Date.parse(m.merged ?? "") || at) - was.at) / 1000) : null }); continue; }
    if (m.state === "closed" || m.state === "gone") { done.add(m.id); continue; }
    const cause = m.conflict === "yes" ? "conflict" : was && m.head !== was.head ? "version" : m.checks === "failed" ? "red" : undefined;
    if (was && cause) say({ failed: true, seconds: null, cause });
    if (m.checks === "passed" && m.conflict !== "yes" && !ready.has(m.id)) ready.set(m.id, { at, head: m.head });
  }
  return out.map((a) => (a.seconds !== null && a.seconds < 0 ? { ...a, seconds: 0 } : a));
}

/** A machine without this source, or one that cannot be read: nothing from it, and the other source counts all the same. */
const orNone = <T>(get: () => T[] | null): T[] | null => { try { return get(); } catch { return null; } };
type Opts = { script: string; env: Env };
type Kept = [id: string, answer: GateAnswer];

/** What the gates answered between two times; null: the store cannot be read. */
function answersIn(opts: Opts, from: number, end: number): Kept[] | null {
  const out: Kept[] = [];
  for (let to = end; to > from; to -= SLICE) {
    const got = orNone(() => t3Results(opts, new Date(Math.max(from, to - SLICE)).toISOString(), new Date(to).toISOString()));
    if (!got) return null;
    for (const r of got) {
      const gate = gateOfTitle(r.title);
      if (gate && r.result) out.push([r.id, { gate, repo: null, at: r.ended, seconds: Math.round((r.ended - r.started) / 1000), failed: foundSomething(r.result) }]);
    }
  }
  return out;
}

/** In a thread of its own: a week of answers lies cold on the disk, and the page's own thread would answer nobody while it waits for it. */
const answersApart = ({ script, env }: Opts, from: number, end: number) => new Promise<Kept[] | null>((done) => {
  const opts = { script, env: { T3CODE_HOME: env.T3CODE_HOME, HOME: env.HOME, T3_SEND_PROJECT: env.T3_SEND_PROJECT } };
  const w = new Worker(new URL(import.meta.url), { workerData: { gateAnswers: { opts, from, end } } });
  w.once("message", done);
  w.once("error", () => done(null));
  w.once("exit", () => done(null));
});

/** Keeps what it read, so that only the first read goes through the whole week. */
export function gateTurns(opts: () => Opts, now: () => number, read = answersApart): () => Promise<GateAnswer[]> {
  const known = new Map<string, GateAnswer>();
  let until = 0;
  return async () => {
    const end = now(), from = end - WEEK, { env } = opts();
    const got = await read(opts(), Math.max(from, until - MINUTE), end);
    if (got) {
      until = end;
      for (const [id, a] of got) known.set(id, a);
    }
    for (const [id, a] of known) if (a.at < from) known.delete(id);
    return [...known.values(), ...mergeTurns(orNone(() => readPullMoves(env, new Date(from).toISOString())) ?? [])];
  };
}

if (!isMainThread && workerData?.gateAnswers) {
  const { opts, from, end } = workerData.gateAnswers;
  parentPort!.postMessage(answersIn(opts, from, end));
}
