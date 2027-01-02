// Promise: the Status page shows each cause of an alert once, open ones first and what needs the operator on top, and what ended leaves after a day.
import { test, expect, beforeEach, afterEach } from "bun:test";
import { mkdtempSync, realpathSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { readDbFacts } from "../status-db";
import { alertsOf } from "../status-alerts";
import type { Alert } from "../status-types";
import { alertBlock, chiefAlerts } from "../public/status-alerts.js";
import { fleetHealth } from "../public/status-notes.js";
// @ts-ignore the fixture is plain ESM
import { seedStatusDb } from "../../state/tests/status-fixture.mjs";

class El {
  children: (El | string)[] = []; dataset: Record<string, string> = {}; className = ""; type = ""; href = ""; open = false; onclick?: () => void; ontoggle?: () => void;
  constructor(readonly tag: string) {}
  append(...kids: (El | string)[]) { this.children.push(...kids.filter((k) => k !== "")); }
  setAttribute() {}
  set innerHTML(_: string) { throw new Error("markup was set as HTML"); }
  set textContent(v: string) { this.children = [v]; }
  get textContent(): string { return this.children.map((c) => (typeof c === "string" ? c : c.textContent)).join(""); }
  tags(tag: string): El[] { return this.children.flatMap((c) => (typeof c === "string" ? [] : [...(c.tag === tag ? [c] : []), ...c.tags(tag)])); }
}
const page = globalThis as unknown as { document: unknown }, realDocument = page.document, dirs: string[] = [];
beforeEach(() => { page.document = { createElement: (tag: string) => new El(tag) }; });
afterEach(() => { page.document = realDocument; while (dirs.length) rmSync(dirs.pop()!, { recursive: true, force: true }); });

const NOW = Date.now(), ago = (hours: number) => new Date(NOW - hours * 3_600_000).toISOString();
const body = (worker: string, x: object = {}) => ({ worker, text: `${worker} broke`, why: "", todo: "", log: "", who: "chief", count: 1, first: ago(50), since: ago(3), over: "", ...x });
const one = (id: string, x: Partial<Alert> = {}): Alert => ({ id, worker: "job", text: "the feed failed", why: "old data", todo: "read the log", log: "/x.log", who: "chief", count: 1, first: ago(50), since: ago(3), over: "", ...x });
const draw = (alerts: Alert[], all = "") => alertBlock(alerts, { all }, () => {}, NOW) as unknown as El;

test("the open alerts and the ones that ended within a day come from the database, the operator's first", () => {
  const scratch = mkdtempSync(join(realpathSync(tmpdir()), "status-alerts-"));
  dirs.push(scratch);
  const open = (id: string, b: object) => ["row.open", id, { id, type: "alert", data: b }, ago(3)];
  const close = (id: string, hours: number) => ["row.close", id, { id, state: "done", data: { over: ago(hours) } }, ago(hours)];
  const events = [open("a-1", body("chiefs")), open("a-2", body("yours", { who: "you" })), open("a-3", body("today")), open("a-4", body("before")), close("a-3", 2), close("a-4", 30)];
  const { env } = seedStatusDb(scratch, { events });
  const seen = alertsOf(readDbFacts(env).rows, (s: string) => s).map((a) => [a.worker, !!a.over]);
  expect(seen).toEqual([["yours", false], ["chiefs", false], ["today", true]]);
});

test("a row says what, how often, since when and who has it; what ended is folded and not counted", () => {
  const el = draw([one("a", { who: "you", count: 11 }), one("b"), one("c", { over: ago(2) })]);
  expect(el.tags("h2")[0].textContent).toBe("Alerts 2");
  expect(el.tags("p")[0].textContent).toBe("1 of them needs you.");
  const [yours, chiefs, ended] = el.tags("li").map((li) => li.textContent);
  expect(yours).toStartWith("The feed failedNeeds you · job · 11 times since ");
  expect(yours).toContain("Cause: old data · Do: read the log · Log: /x.log");
  expect(yours).toEndWith("openfor 3 hours");
  expect(chiefs).toContain("The chief has it · job · 1 time since ");
  expect(ended).toEndWith("overended 2 hours ago");
  expect(el.tags("summary").at(-2)!.textContent).toBe("Over within the last day: 1");
  expect(draw([one("c", { over: ago(2) })]).tags("p")[0].textContent).toBe("Nothing is open.");
});

test("14991: with Fleet health on the page, Now shows only what needs the operator, and what the chief has is one line for each kind there", () => {
  const alerts = [one("a", { who: "you" }), one("b", { worker: "himmel-doctor", text: "C7-shipped: 498 findings" }), one("c", { worker: "himmel-doctor", text: "C8-cadence: stale" }), one("d"), one("e", { over: ago(2) })];
  const now = alertBlock(alerts, { all: "" }, () => {}, NOW, true) as unknown as El;
  expect([now.tags("h2")[0].textContent, now.tags("li").length, now.textContent.includes("C7-shipped")]).toEqual(["Alerts 1", 1, false]);
  const needs = { asks: [], notReady: [], notes: [], owed: { state: "ok" } }, box = fleetHealth(needs, null, chiefAlerts(alerts, NOW)) as unknown as El;
  const lines = box.tags("li").filter((li) => li.dataset.note);
  expect(lines.map((li) => li.tags("span")[0].textContent)).toEqual(["2 findings of the doctor", "1 alert of another check"]);
  expect(lines[0].tags("details")[0].textContent).toContain("C7-shipped: 498 findings");
  expect(box.tags("summary")[0].textContent).toContain("2 things for the chief. You need to do nothing here.");
});

test("14991: a short name in place of a text gives way to its cause, and a real text stays", () => {
  const said = (text: string, why: string) => alertsOf([{ id: "a", type: "alert", state: "open", owner: null, changed: "", body: body("scan", { text, why }) }], (s: string) => s)[0].text;
  expect([said("9 new-high-critical-ce55a968", "new or escalated security findings"), said("high-findings", "the scan found high findings"), said("high-findings", ""), said("the feed failed", "old data")])
    .toEqual(["9 new or escalated security findings", "the scan found high findings", "high-findings", "the feed failed"]);
});

test("an alert with markup in it is text", () => {
  const hostile = "<img src=x onerror=alert(1)>", el = draw([one("a", { text: hostile, worker: hostile, why: hostile, todo: hostile, log: hostile })]);
  expect(el.textContent).toContain(hostile);
  expect(el.tags("img")).toEqual([]);
});
