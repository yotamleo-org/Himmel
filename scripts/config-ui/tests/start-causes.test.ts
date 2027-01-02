// Promise: Fleet health always lists what starts the small programs, by cause and against a day ago, and says so when nothing was recorded.
import { test, expect, afterAll, afterEach, beforeEach } from "bun:test";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { startServer } from "../server";
import { readStartCauses } from "../start-causes";
import { deskLines } from "../public/status-desk.js";

class El {
  children: (El | string)[] = []; dataset: Record<string, string> = {}; className = ""; width = "";
  style = { setProperty: (_name: string, value: string) => { this.width = value; } };
  constructor(readonly tag: string) {}
  append(...kids: (El | string)[]) { this.children.push(...kids); }
  set textContent(v: string) { this.children = [v]; }
  get textContent(): string { return this.children.map((c) => (typeof c === "string" ? c : c.textContent)).join(""); }
  all(tag: string): El[] { return this.children.flatMap((c) => (typeof c === "string" ? [] : [...(c.tag === tag ? [c] : []), ...c.all(tag)])); }
}
const page = globalThis as unknown as { document: unknown }, realDocument = page.document;
beforeEach(() => { page.document = { createElement: (tag: string) => new El(tag) }; });
afterEach(() => { page.document = realDocument; });

const dir = mkdtempSync(join(tmpdir(), "start-causes-")), file = join(dir, "starts.jsonl");
afterAll(() => rmSync(dir, { recursive: true, force: true }));
const NOW = Date.parse("2027-01-08T12:00:00Z");
const line = (minutes: number, causes: [string, number, Record<string, number>?][], from = NOW) =>
  JSON.stringify({ time: new Date(from - minutes * 60_000).toISOString(), starts_per_s: causes.reduce((n, c) => n + c[1], 0), causes: causes.map(([cause, n, most]) => ({ cause, starts_per_s: n, share: 0, most, by: {} })) });
const read = (...lines: string[]) => { writeFileSync(file, lines.map((l) => `${l}\n`).join("")); return readStartCauses({ HIMMEL_STARTS_BY_CAUSE: file }, NOW); };
const DAY = 24 * 60;
const shown = (causes: unknown) => deskLines({ desk: null, causes } as never)!.rows as unknown as El[];
const words = (causes: unknown) => shown(causes)[1].all("li").map((l) => [l.dataset.tone ?? "", l.all("span")[0].textContent, ...l.all("small").map((s) => s.textContent)]);

test("the last hour is averaged for each cause, the largest first, against the same hour a day ago", () => {
  const got = read(
    line(DAY + 90, [["doctor", 9000]]), line(DAY + 30, [["doctor", 300], ["lints", 50]]), line(120, [["doctor", 7000]]),
    line(40, [["doctor", 100, { "doctor.sh": 90, "keys.sh": 10 }], ["lints", 150, { "lint.sh": 5 }]]), line(4, [["lints", 250, { "lint.sh": 7 }]]),
  );
  expect(got).toEqual({
    at: "2027-01-08T11:56:00.000Z", perS: 250, goal: 300,
    rows: [{ cause: "lints", perS: 200, share: 80, before: 50, most: ["lint.sh"] }, { cause: "doctor", perS: 50, share: 20, before: 300, most: ["doctor.sh", "keys.sh"] }],
  });
  expect(words(got)).toEqual([
    ["", "250 a second on average in the last hour", "The goal is under 300."],
    ["", "lints · 200 a second · 80%", "150 more than a day ago. Mostly lint.sh."],
    ["", "doctor · 50 a second · 20%", "250 fewer than a day ago. Mostly doctor.sh, keys.sh."],
  ]);
  expect(shown(got)[1].all("i").map((i) => i.width)).toEqual(["80%", "20%"]);
});

test("at the goal the total is marked, and without a record of yesterday nothing is compared", () => {
  expect(words(read(line(4, [["doctor", 300]])))).toEqual([["warn", "300 a second on average in the last hour", "The goal is under 300."], ["", "doctor · 300 a second · 100%"]]);
});

test("a small cause has no bar, and its scripts stand without the unit they ran in", () => {
  const got = read(line(4, [["doctor", 995], ["everything else", 3, { "cronie.service: feed.sh": 2, "app.scope: feed.sh": 1, "app.scope: bin.mjs": 2, "its plain commands": 1 }]]));
  expect(words(got)[2]).toEqual(["", "everything else · 3 a second · less than 1%", "Mostly feed.sh, bin.mjs, its plain commands."]);
  expect(shown(got)[1].all("i")).toHaveLength(1);
});

test("an old record is said to be old, and a computer without one shows nothing", () => {
  const old = read(line(61, [["doctor", 300]]));
  expect(old).toMatchObject({ at: "2027-01-08T10:59:00.000Z", rows: [] });
  expect(words(old)).toEqual([["warn", "Nothing was recorded in the last hour", expect.stringContaining("The last record is from 8 January")]]);
  expect(readStartCauses({ HIMMEL_STARTS_BY_CAUSE: join(dir, "none") }, NOW)).toBeNull();
  expect(read()).toBeNull();
  expect(deskLines({ desk: null, causes: null })).toBeNull();
});

test("a line that is still being written is left for the next read", () => {
  writeFileSync(file, `${line(4, [["doctor", 100]])}\n${line(1, [["lints", 900]]).slice(0, 60)}`);
  expect(readStartCauses({ HIMMEL_STARTS_BY_CAUSE: file }, NOW)!.rows.map((r) => r.cause)).toEqual(["doctor"]);
});

test("the server answers with the causes, and only with the token", async () => {
  const token = "t".repeat(64), now = Date.now();
  writeFileSync(file, `${line(4, [["doctor", 100]], now)}\n`);
  const s = startServer({ onIdle: () => {}, port: 0, token, now: () => now, env: { PATH: process.env.PATH, CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-himmelctl.js"), HOME: dir, HANDOVER_DIR: dir, HIMMEL_STARTS_BY_CAUSE: file } });
  try {
    const ask = (headers: Record<string, string>) => fetch(`http://127.0.0.1:${s.port}/api/desk`, { headers });
    expect((await ask({})).ok).toBe(false);
    expect((await (await ask({ "X-Himmel-Token": token })).json()).causes).toMatchObject({ perS: 100, rows: [{ cause: "doctor" }] });
  } finally { s.stop(); }
});
