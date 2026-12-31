// The top of the first view: the goal and the order of work in the chief's own words, from the rows of the state database.
import type { DbRow, OrderWrite } from "./status-db";
import type { Top } from "./status-types";

const LATELY = 48 * 3_600_000;

export function topOf(rows: DbRow[], history: OrderWrite[] | null, plain: (s: string) => string, now: number): Top | null {
  const lines = rows.filter((r) => r.type === "line" && r.state !== "dropped").sort((a, b) => Number(a.body.rank) - Number(b.body.rank));
  if (!lines.length) return null;
  const log = history ?? [];
  const at = (place: string) => lines.filter((r) => r.state === place), title = (r: DbRow) => plain(String(r.body.what));
  const wasInFront = new Set(log.filter((w) => now - Date.parse(w.ts) <= LATELY).flatMap((w) => w.changes.filter((c) => c.before?.place === "front").map((c) => c.id)));
  const moved = log.findLast((w) => w.changes.some((c) => !c.before || c.before.place !== c.after.place || c.before.rank !== c.after.rank));
  const heading = rows.find((r) => r.type === "heading")?.body.text;
  return {
    heading: heading ? plain(String(heading)) : null,
    front: at("front").map((r) => ({
      title: title(r),
      ...(typeof r.body.runs === "string" && r.body.runs.startsWith("now") ? { now: true as const } : {}),
      ...(r.body.sentence ? { note: plain(String(r.body.sentence)) } : {}),
    })),
    moved: history && at("behind").filter((r) => wasInFront.has(r.id)).map(title),
    parked: at("parked").map(title),
    changed: moved ? { at: moved.ts, why: plain(moved.why) } : null,
  };
}
