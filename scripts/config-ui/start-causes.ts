// What starts the small programs on this computer, by cause: the last hour on average, and the same hour a day ago. A recorder writes a line every three minutes; this only reads the end of its file.
import { closeSync, fstatSync, openSync, readSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

const HOUR = 3_600_000, DAY = 24 * HOUR;
/** A day and an hour of lines, each up to 4 KB. */
const TAIL = 2 * 1024 * 1024;
/** What the normal fleet should stay under. */
const GOAL = 300, SCRIPTS = 3;

type Line = { starts_per_s: number; causes: { cause: string; starts_per_s: number; most?: Record<string, number> }[] };
export type StartCauses = { at: string; perS: number; goal: number; rows: { cause: string; perS: number; share: number; before: number | null; most: string[] }[] };

const near = (n: number) => Number(n.toPrecision(2));
const sum = (l: number[]) => l.reduce((a, b) => a + b, 0);

function tailOf(file: string): string[] {
  const fd = openSync(file, "r");
  try {
    const { size } = fstatSync(fd), from = Math.max(0, size - TAIL), buf = Buffer.alloc(size - from);
    const got = readSync(fd, buf, 0, buf.length, from), lines = buf.toString("utf8", 0, got).split("\n");
    /** The first may be cut by the start of the read, the last by a writer at work. */
    return lines.slice(from ? 1 : 0, -1);
  } finally { closeSync(fd); }
}

/** Starts a second for each cause, on average over the lines; a cause that a line does not name had none then. A script may stand behind the unit it ran in, "cronie.service: feed.sh". */
function average(lines: Line[]): Map<string, { perS: number; most: Map<string, number> }> {
  const of = new Map<string, { perS: number; most: Map<string, number> }>();
  for (const { causes } of lines) for (const c of causes) {
    const was = of.get(c.cause) ?? { perS: 0, most: new Map<string, number>() };
    was.perS += c.starts_per_s / lines.length;
    for (const [name, n] of Object.entries(c.most ?? {})) {
      const script = name.slice(name.lastIndexOf(" ") + 1);
      was.most.set(script, (was.most.get(script) ?? 0) + n);
    }
    of.set(c.cause, was);
  }
  return of;
}

/** null: nothing records it on this computer. Without a line in the last hour there are no rows, only when the last one came. */
export function readStartCauses(env: Record<string, string | undefined>, now: number): StartCauses | null {
  let text: string[];
  try { text = tailOf(env.HIMMEL_STARTS_BY_CAUSE || join(env.HOME || homedir(), ".himmel", "starts-by-cause.jsonl")); } catch { return null; }
  const hour: Line[] = [], before: Line[] = [];
  let at = "";
  for (const line of text) {
    const time = /^\{"time":\s*"([^"]+)"/.exec(line)?.[1] ?? "", age = now - Date.parse(time);
    if (!Number.isFinite(age)) continue;
    at = time;
    const into = age < HOUR ? hour : age >= DAY && age < DAY + HOUR ? before : null;
    if (into) into.push(JSON.parse(line));
  }
  if (!at) return null;
  const today = average(hour), yesterday = average(before), all = sum([...today.values()].map((c) => c.perS));
  const rows = [...today].sort(([, a], [, b]) => b.perS - a.perS).map(([cause, c]) => ({
    cause, perS: near(c.perS), share: all ? Math.round((100 * c.perS) / all) : 0, before: before.length ? near(yesterday.get(cause)?.perS ?? 0) : null,
    most: [...c.most].sort(([, a], [, b]) => b - a).slice(0, SCRIPTS).map(([name]) => name),
  }));
  return { at: new Date(at).toISOString(), perS: near(all), goal: GOAL, rows };
}
