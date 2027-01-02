// What the gates answered that write no answer of their own: reviewers, judges and security reviewers in their T3 threads, and how often a change that was ready to merge came back.
import { t3Results } from "./agui/fleet";
import { readPullMoves, type GateAnswer, type PullMove } from "./status-db";

type Env = Record<string, string | undefined>;

const MINUTE = 60_000, DAY = 24 * 60 * MINUTE, WEEK = 7 * DAY;
/** One slice is read without a pause, so it stays short. */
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
const pause = () => new Promise<void>((go) => { setTimeout(go, 0); });

/** Keeps what it read, so that only the first read goes through the whole week. */
export function gateTurns(opts: () => { script: string; env: Env }, now: () => number): () => Promise<GateAnswer[]> {
  const known = new Map<string, GateAnswer>();
  let read = 0;
  return async () => {
    const end = now(), from = end - WEEK, { env } = opts();
    let whole = true;
    for (let to = end, stop = Math.max(from, read - MINUTE); to > stop; to -= SLICE) {
      const got = orNone(() => t3Results(opts(), new Date(Math.max(stop, to - SLICE)).toISOString(), new Date(to).toISOString()));
      if (!got) { whole = false; break; }
      for (const r of got) {
        const gate = gateOfTitle(r.title);
        if (gate && r.result) known.set(r.id, { gate, repo: null, at: r.ended, seconds: Math.round((r.ended - r.started) / 1000), failed: foundSomething(r.result) });
      }
      await pause();
    }
    if (whole) read = end;
    for (const [id, a] of known) if (a.at < from) known.delete(id);
    return [...known.values(), ...mergeTurns(orNone(() => readPullMoves(env, new Date(from).toISOString())) ?? [])];
  };
}
