// Promise: the Status page says what the person at this computer feels, and without a fresh sample it says nothing instead of a zero.
import { test, expect, afterEach, beforeEach } from "bun:test";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { readDesk } from "../health-sources";
import { startServer } from "../server";
import { deskLines } from "../public/status-desk.js";

class El {
  children: (El | string)[] = []; dataset: Record<string, string> = {}; className = "";
  constructor(readonly tag: string) {}
  append(...kids: (El | string)[]) { this.children.push(...kids); }
  set textContent(v: string) { this.children = [v]; }
  get textContent(): string { return this.children.map((c) => (typeof c === "string" ? c : c.textContent)).join(""); }
  all(tag: string): El[] { return this.children.flatMap((c) => (typeof c === "string" ? [] : [...(c.tag === tag ? [c] : []), ...c.all(tag)])); }
}
const page = globalThis as unknown as { document: unknown };
const realDocument = page.document;
beforeEach(() => { page.document = { createElement: (tag: string) => new El(tag) }; });
afterEach(() => { page.document = realDocument; });

const NOW = Date.parse("2027-01-08T12:00:00Z");
const sample = (x = {}) => ({ ts: "2027-01-08T11:59:10Z", startsPerS: 2300, starts: [{ name: "check-many.sh" }, { name: "git" }, { name: "check-many.sh" }], pushedOut: { name: "chat", mb: 2000, back_ms: 2300 }, ...x });
const pressure = (desk: object | null | undefined) => ({ state: "ok" as const, psi: { cpu: { some: { avg60: 12.4 } }, memory: { some: { avg60: 0 } } }, desk });
const shown = (desk: object | null | undefined) => {
  const lines = deskLines(readDesk({}, NOW, pressure(desk)));
  return lines && (lines.rows as unknown as El[])[1].all("li").map((l) => [l.dataset.tone ?? "", ...l.all("span").map((s) => s.textContent), ...l.all("small").map((s) => s.textContent)]);
};

test("a busy computer gives three lines: what programs wait for, how many start, and what comes back slowly", () => {
  expect(shown(sample())).toEqual([
    ["", "Programs waited 12% of the last minute for the processor", "For memory: 0%."],
    ["warn", "2,300 programs started per second", "1,000 or more is a lot. Most come from check-many.sh and git."],
    ["warn", "Slowest to answer: chat, about 2.3 seconds", "2,000 MB of it were moved out of fast memory."],
  ]);
});

test("a calm computer warns of nothing", () => {
  expect(shown(sample({ startsPerS: 120, starts: null, pushedOut: { name: "chat", mb: 0, back_ms: 0 } }))).toEqual([
    ["", "Programs waited 12% of the last minute for the processor", "For memory: 0%."],
    ["", "120 programs started per second", "1,000 or more is a lot."],
  ]);
});

test("the closed box names what is marked, and the mark goes with the figure shown", () => {
  const early = (x: object) => deskLines(readDesk({}, NOW, pressure(sample(x))))!.early;
  expect(early({})).toBe("2,300 programs started per second. Slowest to answer: chat, about 2.3 seconds.");
  expect(early({ startsPerS: 1035, pushedOut: null })).toBe("1,000 programs started per second.");
  expect(early({ startsPerS: 940, pushedOut: null })).toBe("");
});

test("the server answers with the last sample, and only with the token", async () => {
  const dir = mkdtempSync(join(tmpdir(), "desk-route-")), samples = join(dir, "samples.jsonl"), token = "t".repeat(64), now = Date.now();
  writeFileSync(samples, `${JSON.stringify({ ts: new Date(now).toISOString(), starts_per_s: 2300, starts: [{ name: "git" }], desktop_out: null })}\n`);
  const s = startServer({ onIdle: () => {}, port: 0, token, now: () => now, env: { PATH: process.env.PATH, CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-himmelctl.js"), HOME: dir, HANDOVER_DIR: dir, HIMMEL_CGROUP_SAMPLES: samples } });
  try {
    const ask = (headers: Record<string, string>) => fetch(`http://127.0.0.1:${s.port}/api/desk`, { headers });
    expect((await ask({})).ok).toBe(false);
    const { desk } = await (await ask({ "X-Himmel-Token": token })).json();
    if (process.platform === "linux") expect(desk).toMatchObject({ startsPerS: 2300, from: ["git"], pushedOut: null });
    else expect(desk).toBeNull();
  } finally {
    s.stop();
    rmSync(dir, { recursive: true, force: true });
  }
});

test("figures that differ only a little give the same answer, so the page is not drawn again", () => {
  const near = sample({ startsPerS: 2312, pushedOut: { name: "chat", mb: 2013, back_ms: 2315 } });
  expect(readDesk({}, NOW, pressure(near))).toEqual(readDesk({}, NOW, pressure(sample())));
});

test("no sample, or one older than five minutes, shows nothing", () => {
  for (const desk of [null, undefined, sample({ ts: "2027-01-08T11:54:00Z" })]) expect(shown(desk)).toBeNull();
});
