// The Morning report page: the four report/shift settings (route + Configure card), the dated-report
// read routes, the markdown parser and the page renderer. Every test points HOME, the config path and the handover
// root at a temp dir.
import { test, expect, beforeEach, afterEach } from "bun:test";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { startServer } from "../server";
import { parseReport, readReport, soFar } from "../reports";
import { renderReport, reportBar } from "../public/report.js";
import { renderReports } from "../public/render.js";
// @ts-expect-error CommonJS module without types
import { defaultConfig } from "../../himmelctl/lib/luna-config.js";

const STUB = join(import.meta.dir, "stub-himmelctl.js");
const TOKEN = "r".repeat(64);
const SAVED = ["HOME", "HIMMEL_LUNA_CONFIG_PATH", "HIMMEL_PROVENANCE_DIR"] as const;
let saved: Record<string, string | undefined> = {};
let dir = "", cfg = "", handover = "";
let stop: (() => void) | null = null;

beforeEach(() => {
  saved = Object.fromEntries(SAVED.map((k) => [k, process.env[k]]));
  dir = mkdtempSync(join(tmpdir(), "report-page-"));
  mkdirSync(join(dir, "home"));
  handover = join(dir, "handover");
  mkdirSync(handover);
  cfg = join(dir, "config.json");
  process.env.HOME = join(dir, "home");
  process.env.HIMMEL_LUNA_CONFIG_PATH = cfg;
  process.env.HIMMEL_PROVENANCE_DIR = join(dir, "prov");
});
afterEach(() => {
  stop?.(); stop = null;
  for (const k of SAVED) { if (saved[k] === undefined) delete process.env[k]; else process.env[k] = saved[k]; }
  rmSync(dir, { recursive: true, force: true });
});

function boot(extra: Record<string, string> = {}) {
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, env: { PATH: process.env.PATH, HOME: process.env.HOME, HANDOVER_DIR: handover, CONFIG_UI_HIMMELCTL: STUB, CONFIG_UI_IDLE_MS: "60000", ...extra } });
  stop = () => s.stop();
  return s.port;
}
const seed = () => { const doc = defaultConfig(); doc.luna.vaultPath = "/seeded/vault"; doc.bridge.enabled = true; writeFileSync(cfg, JSON.stringify(doc, null, 2) + "\n"); };
const url = (port: number, p: string) => `http://127.0.0.1:${port}${p}`;
const get = (port: number, p: string) => fetch(url(port, p), { headers: { "X-Himmel-Token": TOKEN } });
const post = (port: number, body: unknown) => fetch(url(port, "/api/report-settings"), { method: "POST", headers: { "X-Himmel-Token": TOKEN, "Content-Type": "application/json", Origin: `http://127.0.0.1:${port}` }, body: JSON.stringify(body) });

const GOOD = { report_day: "utc", shift_idle_min: "90", shift_cuts: ["07:30", "19:30"], shift_min_run_h: "3" };

test("the Shift page route names its next cut from the saved cut times, not the defaults", async () => {
  seed();
  const at = new Date(Date.now() - 2 * 60_000), p2 = (n: number) => String(n).padStart(2, "0");
  const name = `HIMMEL-nextleg-${at.getFullYear()}-${p2(at.getMonth() + 1)}-${p2(at.getDate())}A-roadmap-chief`;
  const docDir = join(handover, "yotamleo", "himmel"), docPath = join(docDir, `${name}.md`);
  mkdirSync(docDir, { recursive: true });
  writeFileSync(docPath, `# X — CHIEF (x)\n\n## Results\n- ${p2(at.getHours())}:${p2(at.getMinutes())} LIVE — up\n`);
  writeFileSync(join(docDir, `${name}.board.json`), JSON.stringify({ workers: [], needs_you: [] }));
  const lock = join(handover, ".locks", "queue", `yotamleo__himmel__${name}.lock`);
  mkdirSync(lock, { recursive: true });
  writeFileSync(join(lock, "owner.json"), JSON.stringify({ session: "s", handover: docPath, heartbeat: new Date().toISOString() }));
  const gh = join(dir, "gh.sh");
  writeFileSync(gh, "#!/bin/sh\necho '[]'\n", { mode: 0o755 });
  const port = boot({ SHIFTS_FILE: join(dir, "shifts.jsonl"), GH_CMD: gh });
  expect((await post(port, GOOD)).status).toBe(200);
  const v = await (await get(port, "/api/shift")).json();
  expect(v.state).toBe("open");
  expect(["07:30", "19:30"]).toContain(v.shift.nextCut.slice(11, 16));
});

test("the four settings read their defaults, then save and read back, keeping every other section", async () => {
  seed();
  const port = boot();
  expect(await (await get(port, "/api/report-settings")).json()).toEqual({ report_day: "local", shift_idle_min: 60, shift_cuts: ["08:00", "20:00"], shift_min_run_h: 4 });
  const r = await post(port, GOOD);
  expect(r.status).toBe(200);
  expect(await r.json()).toEqual({ report_day: "utc", shift_idle_min: 90, shift_cuts: ["07:30", "19:30"], shift_min_run_h: 3 });
  const doc = JSON.parse(readFileSync(cfg, "utf8"));
  expect(doc.reports).toEqual({ report_day: "utc", shift_idle_min: 90, shift_cuts: ["07:30", "19:30"], shift_min_run_h: 3 });
  expect(doc.luna.vaultPath).toBe("/seeded/vault");
});

test("a setting that is not valid is named and nothing is written", async () => {
  seed();
  const port = boot();
  const before = readFileSync(cfg, "utf8");
  for (const [bad, word] of [[{ report_day: "mars" }, "report_day"], [{ shift_idle_min: "0" }, "shift_idle_min"], [{ shift_cuts: ["20:00", "08:00"] }, "shift_cuts"], [{ shift_cuts: ["8am", "20:00"] }, "shift_cuts"], [{ shift_min_run_h: "25" }, "shift_min_run_h"]] as const) {
    const r = await post(port, { ...GOOD, ...bad });
    expect(r.status).toBe(400);
    expect(((await r.json()) as { error: string }).error).toContain(word);
  }
  expect(readFileSync(cfg, "utf8")).toBe(before);
});

test("the report routes list the dated files, read one day, and answer none for a missing day", async () => {
  seed();
  writeFileSync(join(handover, "morning-report-2026-10-27.md"), "# Morning Report\n\n> The tiles, Completed and Chiefs cover Tue 27 Oct 00:00 to Wed 28 Oct 00:00.\n> Day starts: local midnight · change on Configure.\n\n## ✅ What shipped\n\n**3** PRs merged to main · **5** commits\n");
  writeFileSync(join(handover, "morning-report-2026-10-28.md"), "# Morning Report\n\n## ✅ What shipped\n\nx\n");
  writeFileSync(join(handover, "not-a-report.md"), "x");
  const port = boot();
  const list = await (await get(port, "/api/reports")).json() as { days: string[]; newest: string };
  expect(list.days).toEqual(["2026-10-28", "2026-10-27"]);
  expect(list.newest).toBe("2026-10-28");
  const one = await (await get(port, "/api/report?day=2026-10-27")).json() as { state: string; bar: string[]; sections: { title: string }[] };
  expect(one.state).toBe("ok");
  expect(one.bar).toHaveLength(2);
  expect(one.sections[0].title).toBe("✅ What shipped");
  expect(await (await get(port, "/api/report?day=2026-10-25")).json()).toEqual({ state: "none", day: "2026-10-25" });
  expect((await get(port, "/api/report?day=../../etc/passwd")).status).toBe(400);
  expect((await get(port, "/api/report?day=2026-99-99")).status).toBe(400);
  expect((await fetch(url(port, "/api/report?day=2026-10-27"))).status).toBe(401);
});

test("so far lists the shifts closed today, straight from shifts.jsonl", async () => {
  seed();
  const d = new Date(), today = `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;
  const row = { id: `${today}T08:00+00:00`, name: "night", opened: `${today}T00:30+00:00`, closed: `${today}T08:00+00:00`, why: "cut", zone: "+00:00", minutes: 450, chiefs: [{ name: "IH", bucket: "himmel", span: { start: `${today}T01:00+00:00`, end: null, approx: false }, prs: [1, 2] }], carried: [] };
  writeFileSync(join(handover, "shifts.jsonl"), JSON.stringify(row) + "\n");
  const port = boot();
  const list = await (await get(port, "/api/reports")).json() as { today: string; soFar: { shifts: { id: string; prs: number; chiefs: number }[] } };
  expect(list.today).toBe(today);
  expect(list.soFar.shifts.map((s) => [s.id, s.chiefs, s.prs])).toEqual([[row.id, 1, 2]]);
});

test("the reports list passes a stored shift name through the redactor like the other routes", async () => {
  seed();
  const d = new Date(), today = `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;
  const secret = "q7Zx".repeat(10);
  const row = { id: `${today}T08:00+00:00`, name: secret, opened: `${today}T00:30+00:00`, closed: `${today}T08:00+00:00`, why: "cut", zone: "+00:00", minutes: 450, chiefs: [], carried: [] };
  writeFileSync(join(handover, "shifts.jsonl"), JSON.stringify(row) + "\n");
  const port = boot();
  const text = await (await get(port, "/api/reports")).text();
  expect(text).not.toContain(secret);
  expect(text).toContain(row.id);
});

test("with report_day utc a close at 00:10+01:00 is the previous UTC day, and an impossible report file name is not listed", async () => {
  seed();
  writeFileSync(join(handover, "morning-report-2026-99-99.md"), "x");
  writeFileSync(join(handover, "morning-report-2026-10-27.md"), "# Morning Report\n");
  const today = new Date().toISOString().slice(0, 10);
  const row = (id: string, closed: string) => JSON.stringify({ id, name: "night", opened: closed, closed, why: "cut", zone: "+01:00", minutes: 1, chiefs: [], carried: [] });
  writeFileSync(join(handover, "shifts.jsonl"), row("a", `${today}T00:10:00+01:00`) + "\n");
  const port = boot();
  expect((await post(port, { ...GOOD, report_day: "utc" })).status).toBe(200);
  const list = await (await get(port, "/api/reports")).json() as { days: string[]; soFar: { shifts: { id: string }[] } };
  expect(list.days).toEqual(["2026-10-27"]);
  expect(list.soFar.shifts.map((s) => s.id)).toEqual([]);
});

test("report_day utc makes today the UTC date, local the station's", async () => {
  seed();
  const port = boot();
  const local = new Date(), localDay = `${local.getFullYear()}-${String(local.getMonth() + 1).padStart(2, "0")}-${String(local.getDate()).padStart(2, "0")}`;
  expect(((await (await get(port, "/api/reports")).json()) as { today: string }).today).toBe(localDay);
  expect((await post(port, { ...GOOD, report_day: "utc" })).status).toBe(200);
  expect(((await (await get(port, "/api/reports")).json()) as { today: string }).today).toBe(new Date().toISOString().slice(0, 10));
});

test("Configure shows the four settings with their values, and the save button", () => {
  const html = renderReports({ data: { report_day: "utc", shift_idle_min: 60, shift_cuts: ["08:00", "20:00"], shift_min_run_h: 4 }, error: null });
  expect(html).toContain("local midnight on the station (default)");
  expect(html).toMatch(/<input type="radio" name="report_day" data-rs="report_day" value="utc" checked>/);
  expect(html).toMatch(/data-rs="idle" value="60"/);
  expect(html).toMatch(/data-rs="cut1" value="08:00"/);
  expect(html).toMatch(/data-rs="cut2" value="20:00"/);
  expect(html).toMatch(/data-rs="minrun" value="4"/);
  expect(html).toContain('data-act="reports-save"');
  expect(html).toContain("applies from the next report on");
  expect(renderReports({ data: null, error: "boom" })).toContain("boom");
});

const GEN = [
  "# 🌅 Morning Report", "", "> The tiles, Completed and Chiefs cover Tue 27 Oct 00:00 to Wed 28 Oct 00:00. Spend per shift covers each shift over its own [opened, closed).",
  "> Day starts: local midnight on the station · change on Configure.", "> ⚠️ Jira: not available (jira unavailable)", "",
  "## ✅ What shipped", "", "**3** PRs merged to main · **5** commits · not available (jira unavailable) Done", "",
  "## ⏳ What waits on you", "", "- **2** open PR(s) to review/merge", "- **1** worker(s) awaiting your GO", "- **0** worker question(s)", "",
  "## 💸 What it spent", "", "- Claude usage of the shift (last 24h): weekly usage **+4.5** points", "",
  "## ▶️ What runs next", "", "- **2** In-Progress ticket(s) in flight.", "",
  "## 💸 Spend per shift", "", "| Shift | Span | PRs merged | Claude bank | Codex tokens |", "|---|---|---|---|---|", "| night | 20:00 to 08:00 | 2 | 41% (cadence log) | not available |", "",
].join("\n");

test("the parser reads the generator's dialect: bar, degraded notes, sections, tables", () => {
  const v = parseReport(GEN, "2026-10-27");
  if (v.state !== "ok") throw new Error("not ok");
  expect(v.bar).toHaveLength(2);
  expect(v.notes).toEqual(["Jira: not available (jira unavailable)"]);
  expect(v.sections.map((s) => s.title)).toEqual(["✅ What shipped", "⏳ What waits on you", "💸 What it spent", "▶️ What runs next", "💸 Spend per shift"]);
  const t = v.sections[4].blocks.find((b) => b.t === "table");
  expect(t && t.t === "table" && t.rows[0]).toEqual(["night", "20:00 to 08:00", "2", "41% (cadence log)", "not available"]);
});

const LIST = { days: ["2026-10-28", "2026-10-27"], newest: "2026-10-28", ageHours: 5, today: "2026-10-28", soFar: { day: "2026-10-28", shifts: [] } };
const ui = { day: null, shiftHref: "#/shift" };

test("a report draws the day selector, the window bar, five tiles, the open PRs apart and a degraded banner", () => {
  const html = renderReport(LIST, parseReport(GEN, "2026-10-27"), ui);
  expect(html).not.toContain("rp-days");
  expect(reportBar(LIST, parseReport(GEN, "2026-10-27"), ui)).toContain('href="#/report?day=2026-10-27"');
  expect(html).toContain("Day starts: local midnight on the station");
  expect(html).toContain("covers each shift over its own [opened, closed)");
  expect((html.match(/<div class="tile /g) || []).length).toBe(5);
  expect(html).toMatch(/<span class="tname">Open PRs<\/span><span class="num">2<\/span>/);
  expect(html).toMatch(/<span class="tname">Waits on you<\/span><span class="num">1<\/span>/);
  expect(html).toMatch(/<section id="open-prs-1" class="p g-wait"/);
  expect(html).toContain('id="degraded"');
  expect(html).toContain('<span class="dim">not available</span>');
  expect(html).not.toContain("<script");
});

test("a day with no report says so, and today shows the so-far view instead", () => {
  const miss = renderReport(LIST, { state: "none", day: "2026-10-25" }, ui);
  expect(miss).toContain("No report was made for Sunday 25 October");
  const so = renderReport({ ...LIST, days: ["2026-10-27"], newest: "2026-10-27" }, { state: "none", day: "2026-10-28" }, ui);
  expect(so).toContain("So far today");
  expect(so).toContain("is not a report and is never saved");
  expect(reportBar({ ...LIST, days: ["2026-10-27"], newest: "2026-10-27" }, { state: "none", day: "2026-10-28" }, ui)).toContain(">so far</a>");
});

test("the page bar holds the day picker and a refresh button, empty while the list loads or on an error", () => {
  const bar = reportBar(LIST, parseReport(GEN, "2026-10-27"), ui);
  expect(bar).toContain('class="rp-days"');
  expect(bar).toContain('data-act="report-refresh"');
  expect(reportBar(null, null, ui)).toBe("");
  expect(reportBar({ error: "x" }, null, ui)).toBe("");
});

test("a newest report older than 36 hours warns that the cadence has not run", () => {
  const html = renderReport({ ...LIST, ageHours: 40 }, { state: "none", day: "2026-10-25" }, ui);
  expect(html).toContain("No report since 2026-10-28. The morning-report cadence has not run (doctor: WARN).");
  expect(renderReport(LIST, { state: "none", day: "2026-10-25" }, ui)).not.toContain("No report since");
});

const NEW_HEADINGS = GEN.replace("## 💸 Spend per shift", [
  "## ✅ Completed (3 PRs merged to main)", "", "| PR | Ticket | Summary |", "|---|---|---|", "| #1 | ACME-1 | x |", "", "### Commits (5 on Tue 27 Oct)", "", "```", "abc x", "```", "",
  "### Moved to Done on Tue 27 Oct (2)", "", "- ACME-2 y", "", "## 🧯 Failure review", "", "Digest window (its own 24 h, not the report day): a to b", "",
  "| Class | Kind | Rows | Workers | New or recurring | Route |", "|---|---|---|---|---|---|", "| tool/x | tool | 9 | 3 | new | none |", "",
  "## 💸 Spend per shift"].join("\n"));

test("the five tiles carry the one-line class t5 and no other tile content changes", () => {
  const html = renderReport(LIST, parseReport(GEN, "2026-10-27"), ui);
  expect(html).toContain('<div class="tiles t5">');
});

test("a report with the Commits and Done headings still fills all five tile figures, none a question mark", () => {
  const html = renderReport(LIST, parseReport(NEW_HEADINGS, "2026-10-27"), ui);
  const nums = [...html.matchAll(/<span class="num">([^<]*)<\/span>/g)].map((m) => m[1]);
  expect(nums).toEqual(["3", "1", "2", "4.5", "2"]);
  expect(html).not.toContain('<span class="num">?</span>');
});

test("an old report with a Backlog heading draws no Backlog tile, and the failure table gets its own style hook", () => {
  const old = NEW_HEADINGS.replace("## ▶️ What runs next", "## 📋 Backlog\n\n- **9** Backlog ticket(s)\n\n## ▶️ What runs next");
  const html = renderReport(LIST, parseReport(old, "2026-10-27"), ui);
  expect(html).not.toMatch(/<span class="tname">[^<]*Backlog/);
  expect((html.match(/<div class="tile /g) || []).length).toBe(5);
  expect(html).toMatch(/<section id="s-\d+" class="p g-carry fr"[^>]*>[\s\S]*?Failure review/);
});

const tile = (html: string, name: string) => { const m = new RegExp(`<span class="tname">${name}</span><span class="num">([^<]*)</span><span class="tval">([^<]*)</span>`).exec(html); return m ? [m[1], m[2]] : null; };
const TODAY = "2026-10-28";
const SHIFT = { id: "a", name: "night", opened: "2026-10-27T20:00+01:00", closed: "2026-10-28T08:00+01:00", why: "cut", chiefs: 2, prs: 40, shipped: 45 };
const live = (shifts: unknown[], gen = GEN, extra = {}) => renderReport({ ...LIST, soFar: { day: TODAY, shifts } }, { ...parseReport(gen, TODAY), writtenAt: "2026-10-28T07:10:00+01:00", ageMin: 965, ...extra }, ui);

test("today's report shows the PRs of the shifts closed so far, live, not the number it was written with", () => {
  expect(tile(live([SHIFT, { ...SHIFT, id: "b", shipped: 27 }]), "What shipped")).toEqual(["72", "PRs in 2 shifts closed today, live · the report said 3"]);
  expect(tile(live([]), "What shipped")).toEqual(["3", "PRs merged to main · written 07:10, 16 hours ago"]);
  expect(tile(live([{ ...SHIFT, shipped: 1 }]), "What shipped")![0]).toBe("3");
  const past = renderReport({ ...LIST, soFar: { day: TODAY, shifts: [SHIFT] } }, parseReport(GEN, "2026-10-27"), ui);
  expect(tile(past, "What shipped")).toEqual(["3", "PRs merged to main"]);
});

test("the tiles say when the report was written and how long ago", () => {
  expect(live([])).toContain('<p class="sub" id="written">Report written 07:10, 16 hours ago</p><div class="tiles t5">');
  expect(live([], GEN, { ageMin: 60 })).toContain("written 07:10, 1 hour ago");
  expect(live([], GEN, { ageMin: 5 })).toContain("written 07:10, 5 min ago");
  expect(live([], GEN, { ageMin: 30 * 60 })).toContain("written Wed 28 Oct 07:10, 30 hours ago");
  expect(live([], GEN, { ageMin: 72 * 60 })).toContain("written Wed 28 Oct 07:10, 3 days ago");
});

test("the written time is the report's own line, else the file's time", () => {
  const file = join(handover, "morning-report-2026-10-28.md");
  writeFileSync(file, "# Morning Report\n\n> Written: 2026-10-28T07:10:00+01:00\n\n## x\n");
  const now = Date.parse("2026-10-28T22:15:00Z");
  expect(readReport(handover, TODAY, now)).toMatchObject({ writtenAt: "2026-10-28T07:10:00+01:00", ageMin: 965 });
  writeFileSync(file, "# Morning Report\n\n## x\n");
  utimesSync(file, now / 1000 - 7200, now / 1000 - 7200);
  const v = readReport(handover, TODAY, now);
  if (v.state !== "ok") throw new Error("not ok");
  expect(v.ageMin).toBe(120);
});

test("so far counts every PR a shift shipped, credited to a chief or not", () => {
  const file = join(dir, "shifts.jsonl");
  const row = { id: "a", name: "night", opened: "2026-10-27T20:00+01:00", closed: "2026-10-28T08:00+01:00", why: "cut", chiefs: [{ name: "IH", prs: [1, 2] }, { name: "IJ", prs: [2] }] };
  writeFileSync(file, `${JSON.stringify({ ...row, shipped: 9 })}\n${JSON.stringify({ ...row, id: "b" })}\n`);
  expect(soFar(file, TODAY).shifts.map((s) => [s.prs, s.shipped])).toEqual([[2, 9], [2, 2]]);
});

test("the spend tile is the Cost figure and its day, with the usage points as the fallback", () => {
  const cost = (line: string) => GEN.replace("## ▶️ What runs next", `- Cost at list prices (the Cost page figure, as stored when this was written): ${line}\n\n## ▶️ What runs next`);
  expect(tile(live([], cost("**$3632.10** on 2026-10-27 · **$12.50** on 2026-10-28")), "What it spent")).toEqual(["$3,632", "at list prices, Tue 27 Oct"]);
  expect(tile(live([], cost("at least **$12.50** on 2026-10-28")), "What it spent")).toEqual(["$13+", "at list prices, Wed 28 Oct"]);
  expect(tile(live([], GEN.replace("## ▶️ What runs next", "- Cost at list prices: not available (x)\n\n## ▶️ What runs next")), "What it spent")).toEqual(["4.5", "weekly usage points"]);
});

test("Waits on you counts the owed items when no worker doc was read, and only an unread list is a question mark", () => {
  const waits = (...lines: string[]) => GEN.replace("- **1** worker(s) awaiting your GO\n- **0** worker question(s)", lines.join("\n"));
  expect(tile(live([], waits("- **4** item(s) need you")), "Waits on you")).toEqual(["4+", "4 need you"]);
  expect(tile(live([], waits("- **0** item(s) need you")), "Waits on you")).toEqual(["?", "0 need you"]);
  expect(tile(live([], waits("- at least **4** item(s) need you (not read: x)")), "Waits on you")![0]).toBe("4+");
  expect(tile(live([], waits("- Items that need you: not available (x)")), "Waits on you")![0]).toBe("?");
  const none = ["- **0** worker(s) awaiting your GO", "- **0** worker question(s)"];
  expect(tile(live([], waits("- Items that need you: not available (x)", ...none)), "Waits on you")![0]).toBe("?");
  expect(tile(live([], waits("- **2** item(s) need you", "- **1** worker(s) awaiting your GO", "- **0** worker question(s)")), "Waits on you")![0]).toBe("2+");
  expect(tile(live([], waits("- **0** item(s) need you", "- **1** worker(s) awaiting your GO", "- **0** worker question(s)")), "Waits on you")).toEqual(["1", "0 need you · 1 GO · 0 question"]);
});

test("a chief of a closed shift ends at the shift's close, and the backlog pointer leads to Status, in old reports too", () => {
  const old = GEN.replace("## 💸 Spend per shift", "## 👥 Chiefs\n\n| Chief | Span | PRs merged | Shift |\n|---|---|---|---|\n| HK | 21:00 to open | 3 | night x |\n| HZ | 21:00 to open | 3 | gone y |\n\n## 💸 Spend per shift")
    .replace("| night | 20:00 to 08:00 |", "| night x | 10-26 20:00 to 10-27 08:00 |") + "\n## TL;DR\n\n**2** in-flight · Backlog: on the Board\n";
  const html = live([], old);
  expect(html).toContain("<td>21:00 to 08:00 (open at the close)</td><td>660 min</td>");
  expect(html).toContain("<td>21:00 to open</td><td>open</td>");
  expect(html).toContain('Backlog: on <a href="#/status">Status</a>');
  expect(html).not.toContain("on the Board");
});

test("9361: a chief with no end mark is hatched on the chart, a marked one is not", () => {
  const rows = GEN.replace("## 💸 Spend per shift", "## 👥 Chiefs\n\n| Chief | Span | PRs merged | Shift |\n|---|---|---|---|\n| OLD | 21:00 to open | 1 | night x |\n| NEW | 22:00 to 08:00 (no end mark) | 1 | night x |\n| LIVE | 23:30 to 08:00 (open at the close) | 1 | night x |\n| DONE | 23:00 to 02:00 | 1 | night x |\n\n## 💸 Spend per shift")
    .replace("| night | 20:00 to 08:00 |", "| night x | 10-26 20:00 to 10-27 08:00 |");
  const html = live([], rows);
  expect(html).toMatch(/<td class="cseg fut" colspan="\d+" title="OLD: /);
  expect(html).toMatch(/<td class="cseg fut" colspan="\d+" title="NEW: /);
  expect(html).toMatch(/<td class="cseg fut" colspan="\d+" title="LIVE: /);
  expect(html).toMatch(/<td class="cseg" colspan="\d+" title="DONE: /);
});
