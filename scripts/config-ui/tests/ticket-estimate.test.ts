// Promise: a running ticket gets one estimate from work that was finished before it, it is never changed, and the page can say how often such estimates were right.
import { afterEach, expect, test } from "bun:test";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { estimateAt, estimateFile, hitRate, leadsOf, readEstimates, readWorks, writeEstimates, type Closing, type Work } from "../ticket-estimate";
import { useFile } from "../ticket-use";

const cleanups: (() => void)[] = [];
afterEach(() => { while (cleanups.length) cleanups.pop()!(); });
function home() {
  const dir = mkdtempSync(join(tmpdir(), "ticket-estimate-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const env = { HOME: dir, HIMMEL_USAGE_STORE: join(dir, "usage") };
  mkdirSync(dirname(useFile(env)), { recursive: true });
  return env;
}
const NOW = Date.parse("2026-12-20T00:00:00.000Z");
const at = (day: number, hour = 0) => new Date(Date.UTC(2026, 11, day, hour)).toISOString();
const work = (n: number, usd: number, reached: string, closing: Closing | null, more: Partial<Work> = {}): Work =>
  ({ ticket: `ACME-${n}`, usd, hours: usd / 10, tokens: 1, unpriced: 0, silent: 0, reached, closing, ...more });
const done = (day: number, hour = 0): Closing => ({ at: at(day, hour), outcome: "done" });
const past = (count: number) => Array.from({ length: count }, (_, i) => work(i + 1, i + 1, at(1), done(2, i % 24)));

test("the estimate rests on work finished before it, and under 20 there is none", () => {
  const twenty = past(20);
  expect(estimateAt(at(5), twenty)).toEqual({ basis: 20, usd: [2, 11, 19], hours: [0.2, 1.1, 1.9] });
  expect(estimateAt(at(5), twenty.slice(1))).toBeNull();
  const later = [...twenty.slice(1), work(50, 9999, at(1), done(6))];
  expect(estimateAt(at(5), later)).toBeNull();
  expect(estimateAt(at(5), [...twenty.slice(1), work(51, 9999, at(1), { at: at(2), outcome: "dropped" })])).toBeNull();
  expect(estimateAt(at(5), [...twenty.map((w) => ({ ...w, usd: 9999 })), ...Array.from({ length: 30 }, (_, i) => work(100 + i, 5, at(1), done(3, i % 24)))])!.usd).toEqual([5, 5, 5]);
});

test("an estimate is written once and stays as it was, and the real value follows at the closing", () => {
  const env = home(), old = past(20);
  writeEstimates(env, [...old, work(90, 3, at(5), null)], NOW);
  const first = readEstimates(env).estimates.get("ACME-90")!;
  expect(first.usd).toEqual([2, 11, 19]);
  const newer = Array.from({ length: 30 }, (_, i) => work(200 + i, 500, at(1), done(4)));
  writeEstimates(env, [...old, ...newer, work(90, 12, at(5), done(7))], NOW);
  expect(readEstimates(env).estimates.get("ACME-90")).toEqual(first);
  expect(readEstimates(env).results.get("ACME-90")).toEqual({ kind: "result", ticket: "ACME-90", at: at(7), outcome: "done", usd: 12, hours: 1.2, unpriced: 0 });
  const size = readFileSync(estimateFile(env), "utf8").length;
  writeEstimates(env, [...old, ...newer, work(90, 12, at(5), done(7))], NOW);
  expect(readFileSync(estimateFile(env), "utf8").length).toBe(size);
});

test("work on a ticket that was already closed is no estimate, and a running one without enough finished tickets is counted as that", () => {
  const env = home(), old = past(20);
  expect(writeEstimates(env, [...old, work(90, 12, at(5), done(4))], NOW)).toEqual({ lines: 0, tooFew: 0 });
  expect(writeEstimates(env, [...old.slice(1), work(91, 12, at(5), null)], NOW)).toEqual({ lines: 0, tooFew: 1 });
  expect(writeEstimates(env, [...old, work(91, 12, at(5), null)], NOW)).toEqual({ lines: 1, tooFew: 0 });
});

test("the hit rate says right, below and above; dropped, reopened and unpriced work is not mixed in", () => {
  const env = home(), old = past(20);
  const all = (reopened: boolean) => [...old,
    work(90, 12, at(5), done(7)), work(91, 1, at(5), done(7)), work(92, 300, at(5), done(7)),
    work(93, 12, at(5), { at: at(7), outcome: "dropped" }), work(94, 0, at(5), done(7), { unpriced: 2, hours: 1 }),
    work(95, 12, at(5), reopened ? null : done(7))];
  writeEstimates(env, all(false), NOW);
  expect(hitRate(env, NOW).usd).toEqual({ right: 2, below: 1, above: 1, of: 4 });
  writeEstimates(env, all(true), NOW);
  expect(hitRate(env, NOW)).toEqual({ usd: { right: 1, below: 1, above: 1, of: 3 }, hours: { right: 2, below: 1, above: 1, of: 4 }, dropped: 1, days: 30 });
  expect(hitRate(env, NOW + 40 * 86_400_000).usd.of).toBe(0);
});

test("tickets finished in one merge are one piece of work under the first, unless the other stands alone elsewhere", () => {
  const lead = leadsOf(["fix(a): [ACME-1] [ACME-2] [ACME-3] both (#9)", "feat(b): [ACME-3] alone (#8)", "docs: no ticket"]);
  expect(["ACME-1", "ACME-2", "ACME-3", "ACME-4"].map(lead)).toEqual(["ACME-1", "ACME-1", "ACME-3", "ACME-4"]);
});

test("the closing comes from the Jira copy, and a refused ticket is dropped, not finished", () => {
  const env = home(), copy = join(env.HOME, ".himmel", "state", "jira-mirror", "ACME");
  mkdirSync(copy, { recursive: true });
  const ticket = (n: number, status: string, category: string, resolution: string, resolved: string) =>
    writeFileSync(join(copy, `ACME-${n}.md`), `---\nkey: "ACME-${n}"\ntype: "Task"\nstatus: "${status}"\nstatusCategory: "${category}"\nresolution: ${resolution}\nresolved: ${resolved}\n---\n\n# ACME-${n}: A ticket\n`);
  ticket(1, "Done", "Done", '"Done"', '"2026-12-03T01:00:00.000+0100"');
  ticket(2, "Won't do", "Done", '"Won\'t Do"', '"2026-12-03T01:00:00.000+0100"');
  ticket(3, "In Progress", "In Progress", "null", "null");
  const row = (n: number) => [`d|ACME-${n}|codex`, { day: "2026-12-02", ticket: `ACME-${n}`, provider: "codex", usd: 4, tokens: 1, turns: 1, unpriced: 0, silent: 0 }];
  const sums = { rows: Object.fromEntries([1, 2, 3].map(row)), blocks: { "ACME-1": [1, 2, 3] }, reached: { "ACME-1": at(2) } };
  writeFileSync(useFile(env), JSON.stringify({ until: at(3), last: { id: "", row: 0 }, late: [], named: {}, closed: sums, open: { rows: {}, blocks: {}, reached: {} } }));
  const works = new Map(readWorks(env, join(import.meta.dir, "..", "..", "..")).map((w) => [w.ticket, w]));
  expect(works.get("ACME-1")).toMatchObject({ usd: 4, hours: 0.25, reached: at(2), closing: { at: "2026-12-03T00:00:00.000Z", outcome: "done" } });
  expect(works.get("ACME-2")!.closing!.outcome).toBe("dropped");
  expect(works.get("ACME-3")!.closing).toBeNull();
});
