// The Status page in a real browser, over a seeded state database and in some tests a small Jira copy. No console or uncaught error.
// STATUS_E2E=own serves the answer here and leaves out what needs the route, the bar or the other three views; STATUS_E2E=no-views
// leaves out the other three views only. Unset, nothing is left out.
import { test, expect, type Locator, type Page } from "@playwright/test";
import { boot, noMoves, type Harness } from "./fixtures";
import { execFileSync, spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { appendFileSync, mkdirSync, readFileSync, renameSync, statSync, writeFileSync } from "node:fs";
import { join } from "node:path";

const FIXTURE = join(__dirname, "../../../state/tests/status-fixture.mjs");
const { stages } = JSON.parse(readFileSync(join(__dirname, "../fixtures/status-model.json"), "utf8")).model;
const OWN = process.env.STATUS_E2E === "own", VIEWS_READY = !OWN && process.env.STATUS_E2E !== "no-views";

let h: Harness;
let problems: string[] = [];
let scratchDir = "";
let seeded: Record<string, string> = {};
let dbRoot = "";
test.afterEach(async () => { await h?.stop(); });

type Spec = { key: string; title?: string; status?: string; category?: string; version?: string; blockedBy?: string[]; step: string; prs?: [number, boolean?][]; note?: string; changed?: string; body?: string };
const DB: Spec[] = [
  { key: "PROJ-1", step: "agent/building" }, { key: "PROJ-2", step: "review/open", prs: [[12]] }, { key: "PROJ-3", step: "review/open", prs: [[13, true]] },
  { key: "PROJ-4", step: "todo/held", note: "Waiting for the chief’s decision" }, { key: "PROJ-5", step: "done/merged" },
  { key: "PROJ-6", step: "todo/waits", note: "Waiting for another change to merge" }, { key: "PROJ-7", step: "todo/ready" },
];
const JIRA: Spec[] = [
  { ...DB[0], title: "Draw the month", status: "In Progress", category: "In Progress" }, { ...DB[1], title: "Open the calendar on today", status: "In Review", category: "In Progress", body: "proof_target: microvm\n\nneeds_model_call: no" },
  { ...DB[2], title: "Move an event", status: "In Review", category: "In Progress" }, { ...DB[3], title: "Pick the colours", status: "To Do" },
  { ...DB[4], title: "Read an event file", status: "Done", category: "Done" }, { ...DB[5], title: "Send the weekly report", status: "To Do" }, { ...DB[6], title: "Keep reports for a year", status: "To Do" },
  { key: "PROJ-8", title: "Print the month", status: "In Review", category: "In Progress", blockedBy: ["PROJ-1"], step: "review/open", prs: [[15]] },
];
const AWAY: Spec = { key: "PROJ-20", title: "Share a calendar", status: "To Do", version: "v1.9.2", blockedBy: ["PROJ-7"], step: "todo/waits" };
const ASK = "Confirm that a report from last January still opens";
const READY = { kind: "step", actor: "operator", action: "next-step", next_action: "Open the report", capability: "own-account", due: "2030-01-01" };

function writeIssue(dir: string, s: Spec) {
  const day = "2026-01-05T09:00:00.000+0000";
  writeFileSync(join(dir, "mirror", `${s.key}.md`), ["---", `key: "${s.key}"`, `type: "Task"`, `status: "${s.status}"`, `statusCategory: "${s.category ?? "To Do"}"`, `priority: "Medium"`, "labels: []",
    `fixVersions: ["${s.version ?? "v1.9.1"}"]`, "parent: null", `sector: "Calendar"`, `created: "${day}"`, `updated: "${day}"`, `resolution: ${s.status === "Done" ? '"Done"' : "null"}`, "links:", "  blocks: []",
    `  blocked_by: ${JSON.stringify(s.blockedBy ?? [])}`, "  relates: []", "---", "", `# ${s.key}: ${s.title}`, "", "## Description", "", s.body ?? "x", ""].join("\n"));
}
function seedJira(dir: string): Record<string, string> {
  mkdirSync(join(dir, "mirror"), { recursive: true });
  for (const s of [...JIRA, AWAY]) writeIssue(dir, s);
  writeFileSync(join(dir, "mirror.versions.tsv"), "v1.9.1\tfalse\t\nv1.9.2\tfalse\t\n");
  writeFileSync(join(dir, "mirror", ".cursor.json"), JSON.stringify({ lastSync: new Date().toISOString() }));
  const bucket = join(dir, "handover", "state", "himmel");
  mkdirSync(bucket, { recursive: true });
  writeFileSync(join(bucket, "owed.jsonl"), [{ op: "add", id: "o-1", ...READY, key: "PROJ-7", text: ASK },{ op: "add", id: "o-2", kind: "step", actor: "chief", key: "PROJ-6", text: "Rule on the hold" }].map((r) => JSON.stringify(r) + "\n").join(""));
  return { JIRA_PROJECT_KEY: "PROJ", JIRA_BASE_URL: "https://jira.example.com", HIMMEL_BUCKET_DIR: bucket };
}

const src = (state = "ok", reason?: string) => ({ state, ...(reason ? { reason } : {}), ...(state === "ok" ? { at: new Date().toISOString() } : {}), stale: false });
const note = (kind: string, text: string, ref: string) => ({ id: kind, kind, tone: "warn", text, n: 1, refs: [ref] });
const inOrder = (page: Page) => page.getByRole("button", { name: "In order", exact: true }).click();
function answerFor(list: Spec[], mode: Mode, version: string) {
  const pr = (s: Spec) => (s.prs ?? []).map(([number, draft = false]) => ({ repo: "o/n", number, draft, step: "review/open", ci: "unknown", ticket: s.key }));
  const mine = list.filter((s) => (s.version ?? "v1.9.1") === version), n = (step: string) => mine.filter((s) => s.step === step).length, jira = mode === "jira";
  const full = mine.map((s) => ({ key: s.key, title: s.title ?? s.key, type: jira ? "Task" : "", priority: jira ? "Medium" : "", area: jira ? "Calendar" : "", labels: [], parent: null, created: jira ? "2026-01-05T09:00:00.000Z" : "", changed: s.changed ?? "",
    step: s.step, promise: 0, owed: 0, merged: [], jira: s.status ?? "", ...(s.note ? { note: s.note } : {}), blockedBy: s.blockedBy ?? [], prs: pr(s), sessions: [], openSubtasks: 0 }));
  const isOpen = (t: { step: string }) => !t.step.startsWith("done/"), done = n("done/merged"), outside = Object.fromEntries(list.filter((s) => !mine.includes(s) && s.blockedBy?.some((k) => mine.some((m) => m.key === k)))
    .map((s) => [s.key, { title: s.title, type: "Task", version: s.version ?? "v1.9.1", jira: s.status, done: false, blockedBy: s.blockedBy }]));
  const tickets = full.filter(isOpen), closed = full.filter((t) => !isOpen(t)), tag = createHash("sha256").update(JSON.stringify(closed)).digest("hex");
  const notes = mode === "absent" ? [] : [note("unowned-prs", "1 open pull request has no ticket or agent", "o/n#14"), note("expired-holds", "1 hold is past its review date", "PROJ-6"), note("chief-decision", "1 ticket waits for the chief’s decision", "PROJ-4")];
  return {
    model: {
      generatedAt: new Date().toISOString(), closedTag: tag, jiraBase: jira ? "https://jira.example.com" : null, prBase: "https://github.com/o/n",
      version: jira ? { name: version, released: false } : null, versions: jira ? ["v1.9.1", "v1.9.2", "none"].map((name) => ({ name, released: false, total: list.filter((s) => (s.version ?? "v1.9.1") === name).length, done: 0 })) : [],
      sources: { jira: jira ? src() : src("absent", "no Jira copy on this machine"), db: mode === "absent" ? src("absent", "no state database exists on this machine yet") : src(), git: src(), t3: src("absent"), workers: src(), promises: src("absent"), owed: src(jira ? "ok" : "absent") },
      stages: stages.map((s: { steps: { id: string; live: boolean }[] }) => ({ ...s, steps: s.steps.map((x) => ({ ...x, count: x.live ? n(x.id) : null })) })),
      counts: { total: mine.length, done, dropped: 0, open: tickets.length, owed: 0, openPrs: tickets.flatMap((t) => t.prs).length, elsewhere: { prs: 0, sessions: 0 } },
      promises: [], tickets, outside, loosePrs: [], notes, notReady: [], owed: { state: jira ? "ok" : "absent" },
      asks: jira ? [{ id: "o-1", key: "PROJ-7", text: ASK, due: "2030-01-01", todo: "Open the report", why: "Only your own account can do it.", covers: [], also: [] }] : [],
    },
    closed: { tag, tickets: closed },
  };
}

type Mode = "top" | "waves" | "dropped" | "pieces" | "work" | "populated" | "absent" | "multi" | "jira";
let served: Spec[] = [];
async function serve(page: Page, mode: Mode) {
  served = mode === "absent" ? [] : mode === "jira" ? [...JIRA, AWAY] : mode === "multi" ? [...DB, { key: "PROJ-8", step: "review/open", prs: [[15]] }] : [...DB];
  await page.route("**/api/status*", async (route) => {
    const q = new URL(route.request().url()).searchParams, { model, closed } = answerFor(served, mode, q.get("version") ?? "v1.9.1"), part = q.get("part");
    const known = served.find((s) => s.key === q.get("t"));
    const more = known && { key: known.key, title: known.title ?? known.key, type: "Task", jira: known.status ?? "", version: known.version ?? "v1.9.1", done: false, merged: [] };
    const body = part === "closed" ? closed : part === "ticket" ? more : part === "chain" ? null : part === "needs" ? { notes: model.notes, notReady: model.notReady, asks: model.asks, owed: model.owed } : model;
    const at = Object.fromEntries(Object.entries(model.sources).flatMap(([k, s]) => ("at" in s ? [[k, s.at]] : [])));
    const etag = `"${createHash("sha256").update(JSON.stringify({ ...model, generatedAt: "", sources: "" })).digest("hex")}"`;
    const headers = { "content-type": "application/json", etag, "x-himmel-sources-at": JSON.stringify(at) };
    if (!part && route.request().headers()["if-none-match"] === etag) return route.fulfill({ status: 304, headers });
    return route.fulfill({ status: part === "ticket" && !more ? 404 : 200, headers, body: JSON.stringify(body) });
  });
}
async function addTicket(mode: Mode) {
  const more: Spec = { key: "PROJ-9", title: "Find an event", status: "In Progress", category: "In Progress", step: "agent/building" };
  if (OWN) served = [...served, more];
  else if (mode === "jira") writeIssue(scratchDir, more);
  // @ts-ignore the fixture is plain ESM
  else (await import(FIXTURE)).addTicket(scratchDir, "PROJ-9");
}

async function open(page: Page, mode: Mode, tickets: Spec[] = [], merged: string[] = []) {
  problems = [];
  const isSignIn = (url: string) => url.endsWith("/api/fleet-token");
  page.on("console", (m) => { if (m.type() === "error" && !isSignIn(m.location().url)) problems.push(`console: ${m.text()}`); });
  page.on("pageerror", (e) => problems.push(`pageerror: ${e.message}`));
  h = await boot({}, { seedState: (dir) => {
    scratchDir = dir;
    const { env, root } = JSON.parse(execFileSync(process.execPath, [FIXTURE, dir, mode === "jira" ? "multi" : mode === "dropped" ? "pieces" : mode], { encoding: "utf8" }));
    seeded = env;
    dbRoot = root;
    if (mode !== "jira" && mode !== "dropped") return env;
    const jira = seedJira(dir);
    for (const t of tickets) writeIssue(dir, t);
    if (merged.length) {
      const repo = join(dir, "no-repo"), git = (...args: string[]) => execFileSync("git", ["-C", repo, "-c", "user.name=seed", "-c", "user.email=seed@example.com", "-c", "commit.gpgsign=false", "-c", "core.hooksPath=.none", ...args], { stdio: "ignore" });
      mkdirSync(repo, { recursive: true });
      git("init", "-q", "-b", "main");
      for (const title of merged) git("commit", "-q", "--allow-empty", "-m", title);
      git("update-ref", "refs/remotes/origin/main", "HEAD");
    }
    if (mode === "dropped") for (const [key, version] of [["PROJ-32", "v1.9.1"], ["PROJ-33", "v1.9.2"], ["PROJ-36", "v1.9.1"]]) writeIssue(dir, { key, title: `Ticket of ${key}`, status: "To Do", version, step: "todo/ready" });
    return { ...env, ...jira };
  } });
  if (OWN) await serve(page, mode);
  await noMoves(page);
  await page.goto(`${h.url}&page=status`);
  await expect(page.locator("#w21-status")).toHaveAttribute("data-ready", "true");
}
const view = (page: Page, name: string) => page.locator(`button[data-st-view="${name}"]`).click();
const address = (page: Page, q: string) => page.evaluate((x) => { location.hash = `#/status?${x}`; }, q);
const status = (page: Page) => page.locator("#w21-status");
const stage = (page: Page, id: string) => page.locator(`.w21-sh[data-stage="${id}"] b`);
const listed = (page: Page, key: string) => page.locator(`.w21-cols[data-ticket="${key}"]`);
const allTickets = (page: Page) => address(page, "promise=0&group=area:No area");
const bell = (page: Page) => page.locator("#w21-bell");
const notes = (page: Page) => page.locator(".w21-panel li.w21-note");
const openHealth = (page: Page) => page.locator("details[data-health] > summary").click();
const chiefLines = (page: Page) => page.locator("details[data-health] li.w21-note");

test("Breakdown lists the seeded tickets in UI names, with stage counts that match the database", async ({ page }) => {
  await open(page, "populated");
  await expect(status(page)).toHaveAttribute("data-view", "breakdown");
  await expect(stage(page, "todo")).toHaveText("3");
  await expect(stage(page, "agent")).toHaveText("1");
  await expect(stage(page, "review")).toHaveText("2");
  await expect(stage(page, "done")).toHaveText("1");
  await expect(stage(page, "built")).toHaveText(/^[–0]$/);
  await page.getByRole("button", { name: "Outside the promises", exact: true }).click();
  await page.getByRole("button", { name: "No area", exact: true }).click();
  for (const k of ["PROJ-1", "PROJ-2", "PROJ-3", "PROJ-4", "PROJ-5", "PROJ-6", "PROJ-7"]) await expect(listed(page, k)).toBeVisible();
  await expect(listed(page, "PROJ-4")).toContainText("Waiting for the chief’s decision");
  await expect(listed(page, "PROJ-6")).toContainText("Waiting for another change to merge");
  await expect(listed(page, "PROJ-2")).toContainText("Waiting for review");
  await expect(listed(page, "PROJ-2")).toContainText("PR #12");
  expect(await page.locator('.w21-sh[data-stage="todo"] i').evaluate((e) => (e as HTMLElement).style.width)).toBe("43%");
  expect(problems).toEqual([]);
});

if (!OWN) test("Dropped work pieces join the single ordered Now list with filters and search", async ({ page }) => {
  await open(page, "pieces");
  await inOrder(page);
  const block = page.locator('[data-block="now-list"]'), rows = block.locator("li[data-work]"), chip = (name: string) => block.getByRole("button", { name, exact: true });
  await expect(block.locator("h2")).toHaveText("Work in order 7");
  for (const name of ["All open · 7", "Runs · 3", "Waits · 2", "Has nobody · 2", "Parked / Let go · 1"]) await expect(chip(name)).toBeVisible();
  await expect(rows).toHaveCount(7);
  await chip("Has nobody · 2").click();
  await expect(rows.locator("b")).toHaveText(["Show a year at once", "Export to a phone"]);
  await chip("Waits · 2").click();
  await expect(rows).toHaveCount(2);
  await expect(block).toContainText("waits for the palette");
  await chip("Parked / Let go · 1").click();
  await expect(rows).toHaveCount(1);
  await expect(rows).toContainText("the phone does it by itself");
  await chip("All open · 7").click();
  await block.getByRole("searchbox", { name: "Find a piece of work" }).pressSequentially("event");
  await expect(rows.locator("b")).toHaveText(["Repeat an event each week", "Search the events"]);
  await expect(block.getByRole("searchbox", { name: "Find a piece of work" })).toBeFocused();
  expect(problems).toEqual([]);
});

if (!OWN) test("the Dropped work filter on Live and Breakdown keeps only that work, stays in the address and agrees with Now", async ({ page }) => {
  await open(page, "dropped");
  const block = (id: string) => page.locator(`[data-block="${id}"]`), filter = page.getByRole("button", { name: "Only dropped work · 6", exact: true });
  await view(page, "now");
  await inOrder(page);
  await expect(block("now-list").locator("h2")).toHaveText("Work in order 14");
  await expect(block("now-list")).not.toContainText("Colour by calendar");
  await view(page, "breakdown");
  await expect(filter).toHaveAttribute("aria-pressed", "false");
  await expect(stage(page, "todo")).not.toHaveText("1");
  await expect(block("dropped-none").locator("h2")).toHaveText("Dropped work: no version yet 5");
  await expect(block("dropped-gone").locator("li")).toContainText("Let go: the phone does it by itself");
  await expect(page.locator(".w21-dropped-else")).toHaveText("1 more piece of dropped work is in other versions.");
  await filter.click();
  await expect(filter).toHaveAttribute("aria-pressed", "true");
  expect(page.url()).toContain("dropped=1");
  await expect(stage(page, "todo")).toHaveText("1");
  await expect(stage(page, "review")).toHaveText("0");
  await view(page, "live");
  await expect(filter).toHaveAttribute("aria-pressed", "true");
  await expect(page.locator(".w21-live [data-ticket]")).toHaveCount(1);
  await expect(page.locator('.w21-live [data-ticket="PROJ-32"]')).toContainText("dropped before");
  await expect(page.locator('.w21-live [data-ticket="PROJ-36"]')).toHaveCount(0);
  await expect(block("dropped-none").locator("li")).toHaveCount(5);
  await page.reload();
  await expect(filter).toHaveAttribute("aria-pressed", "true");
  await filter.click();
  await expect(filter).toHaveAttribute("aria-pressed", "false");
  expect(page.url()).not.toContain("dropped=");
  expect(await page.locator(".w21-live [data-ticket]").count()).toBeGreaterThan(1);
  await address(page, "view=breakdown&step=todo/ready");
  await expect(listed(page, "PROJ-36")).toBeVisible();
  await expect(page.locator(".w21-dropped-narrowed")).toHaveText("5 pieces of dropped work without a ticket are not shown with these filters.");
  expect(problems).toEqual([]);
});

if (!OWN) test("the page opens on Now with the work rows, and the operator's list has a line to copy", async ({ page, context }) => {
  await context.grantPermissions(["clipboard-read", "clipboard-write"]);
  await open(page, "work");
  await expect(status(page)).toHaveAttribute("data-view", "now");
  await expect(page.locator('[data-now="viz"] [data-bucket="nobody"] b')).toHaveText("1");
  await page.locator('[data-now="viz"] [data-bucket="nobody"]').click();
  await expect(page.locator('[data-block="now-list"] li[data-work]')).toHaveCount(1);
  await view(page, "breakdown");
  await expect(status(page)).toHaveAttribute("data-view", "breakdown");
  await view(page, "now");
  await page.getByRole("button", { name: /^Open your list/ }).click();
  await expect(status(page)).toHaveAttribute("data-view", "needs");
  await expect(page.locator("article h3")).toHaveText(["1. Swap the account", "2. Try the new command", "3. Read the short text"]);
  await page.getByRole("button", { name: "Copy: calendar --month" }).click();
  expect(await page.evaluate(() => navigator.clipboard.readText())).toBe("calendar --month");
  await expect(page.locator("#w21-needs b")).toHaveText("2");
  expect(problems).toEqual([]);
});

const way = (page: Page) => page.locator(".w21-way");
const wayGroups = (page: Page) => way(page).locator(".w21-waygrp").evaluateAll((all) => all.map((g) => [g.getAttribute("aria-label"), ...[...g.querySelectorAll<HTMLElement>("[data-way]")].map((r) => r.dataset.way)]));

test("8621: Breakdown opens on what hangs, since when and on whom, and a ticket shows its record", async ({ page }) => {
  problems = [];
  page.on("pageerror", (e) => problems.push(`pageerror: ${e.message}`));
  h = await boot({}, { seedState: (dir) => { scratchDir = dir; return JSON.parse(execFileSync(process.execPath, [FIXTURE, dir, "way"], { encoding: "utf8" })).env; } });
  await page.goto(`${h.url}&page=status`);
  await expect(way(page).locator("h2")).toHaveText("2 pull requests hang. PR #21 has waited longest: 3 days, for the merge program. 3 more have no step recorded yet, so this page cannot say whether they hang.");
  expect(await wayGroups(page)).toEqual([["The merge program has to act: 1", "o/n#21"], ["The chief has to act: 1", "o/n#12"], ["No step recorded yet: 3", "o/n#13", "o/n#14", "o/n#22"]]);
  await expect(way(page).locator('[data-way="o/n#22"]')).toContainText("No step recorded yet");
  for (const width of [1440, 390]) {
    await page.setViewportSize({ width, height: 900 });
    await expect(way(page).locator("h2")).toBeInViewport();
    expect(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth)).toBe(true);
  }
  const lines = page.locator(".w21-record .w21-ev");
  await way(page).locator('[data-way="o/n#22"] button').click();
  await expect(page.getByRole("heading", { level: 1 })).toHaveText("PROJ-7");
  await expect(lines).toHaveCount(4);
  await expect(lines.nth(1)).toContainText("PR #22 got new commits");
  await expect(lines.nth(2)).toContainText("PR #22: Go signed");
  if (process.env.E2E_SHOTS) await page.locator(".w21-record").first().screenshot({ path: join(process.env.E2E_SHOTS, "status-record.png") });
  await page.goBack();
  await way(page).locator('[data-way="o/n#14"] button').click();
  await expect(page.getByRole("heading", { level: 1 })).toHaveText("Pull request #14");
  await expect(lines).toHaveCount(1);
  await expect(lines).toContainText("PR #14 was first seen open");
  expect(problems).toEqual([]);
});

test("13493: a picked step shows its groups with their counts", async ({ page }) => {
  await open(page, "jira");
  await page.locator('button.w21-ss[data-step="review/open"]').click();
  const group = page.locator(".w21-list .w21-grp");
  await expect(group).toHaveCount(1);
  await expect(group.locator(".w21-fold b")).toHaveText("Outside the promises");
  await expect(group.locator(".w21-n")).toHaveText("3");
  await expect(group.locator(".w21-cols")).toHaveCount(3);
  expect(problems).toEqual([]);
});

test("Live, Waves and Workflow switch cleanly and show the database's items", async ({ page }) => {
  await open(page, "populated");
  await view(page, "live");
  await expect(status(page)).toHaveAttribute("data-view", "live");
  if (VIEWS_READY) {
    await expect(page.locator('.w21-live [data-ticket="PROJ-1"]').first()).toBeVisible();
    await expect(page.locator('.w21-live [data-ticket="PROJ-2"]').first()).toContainText("PR #12");
    await expect(page.locator('.w21-live [data-ticket="PROJ-5"]')).toHaveCount(0);
  }
  await view(page, "waves");
  await expect(status(page)).toHaveAttribute("data-view", "waves");
  if (VIEWS_READY) await expect(page.locator('.w21-waves [data-wave="0"]').first()).toContainText("6");
  await view(page, "workflow");
  await expect(status(page)).toHaveAttribute("data-view", "workflow");
  await view(page, "breakdown");
  await expect(stage(page, "todo")).toHaveText("3");
  expect(problems).toEqual([]);
});

test("the bell and the rail badge count the unowned pull request, the overdue hold and the chief's decision", async ({ page }) => {
  await open(page, "populated");
  await openHealth(page);
  await expect(chiefLines(page)).toHaveCount(3);
  await expect(bell(page).locator("b")).toHaveCount(0);
  await expect(page.locator(".sh-badge")).toHaveCount(0);
  await expect(page.locator('[data-note="unowned-prs"]')).toContainText("o/n#14");
  await expect(page.locator('[data-note="expired-holds"]')).toContainText("PROJ-6");
  await expect(page.locator('[data-note="chief-decision"]')).toContainText("PROJ-4");
  expect(problems).toEqual([]);
});

if (!OWN) test("Live counts and lists every GitHub pull request once, including drafts and changes without a live ticket", async ({ page }) => {
  h = await boot({}, { jiraCopy: true, seedState: (dir) => {
    scratchDir = dir;
    return JSON.parse(execFileSync(process.execPath, [FIXTURE, dir, "populated"], { encoding: "utf8" })).env;
  } });
  const prs = ["[PROJ-2]", "[PROJ-2] [PROJ-3]", "[PROJ-1]", "[PROJ-20]", "[PROJ-999]", "no ticket"].map((title, i) => ({ number: 31 + i, title, isDraft: i === 1 }));
  writeFileSync(join(scratchDir, "gh-prs.json"), JSON.stringify(prs));
  await page.goto(`${h.url}&page=status`);
  await view(page, "live");
  const toggle = page.getByRole("button", { name: "6 open pull requests in this repository" }), box = page.getByRole("region", { name: "Open pull requests" });
  await expect(page.locator(".w21-pr-age")).toContainText(/GitHub .*read .* ago/);
  await expect(page.locator(".w21-live .w21-gb").first()).toHaveText("Tickets by stage");
  await toggle.click();
  await expect(box.locator("h2")).toHaveText(["This version · 3", "Other versions or no version · 1", "No known ticket · 2"]);
  await expect(box.locator("li")).toHaveCount(prs.length);
  await expect(box.locator("li").nth(1)).toContainText("Draft");
  await expect(box.locator("li").nth(2)).toContainText("PROJ-1");
  await expect(box.locator('a[href*="/pull/"]')).toHaveText(prs.map((p) => `PR #${p.number}`));
  for (const width of [1280, 390]) {
    await page.setViewportSize({ width, height: 900 });
    expect(await box.evaluate((e) => e.scrollWidth <= e.clientWidth)).toBe(true);
    expect(await box.evaluate((e) => e.getBoundingClientRect().left >= 0 && e.getBoundingClientRect().right <= innerWidth)).toBe(true);
    if (process.env.E2E_SHOTS) await page.screenshot({ path: join(process.env.E2E_SHOTS, `live-prs-${width}.png`) });
  }
  await toggle.click();
  await expect(box).toHaveCount(0);
});

test("failing checks, conflicts and open needs are shown as they are, and a CI that nobody knows is no zero", async ({ page }) => {
  problems = [];
  page.on("pageerror", (e) => problems.push(`pageerror: ${e.message}`));
  h = await boot({}, { jiraCopy: true, seedState: (dir) => { scratchDir = dir; return JSON.parse(execFileSync(process.execPath, [FIXTURE, dir, "populated"], { encoding: "utf8" })).env; } });
  const pr = (number: number, title: string, x = {}) => ({ number, title, headRefName: "", author: { login: "human", is_bot: false }, mergeable: "MERGEABLE", statusCheckRollup: [], ...x });
  const github = (prs: object[]) => writeFileSync(join(scratchDir, "gh-prs.json"), JSON.stringify(prs));
  github([pr(12, "feat: [PROJ-2] count", { statusCheckRollup: [{ name: "unit", status: "COMPLETED", conclusion: "FAILURE" }] }), pr(13, "feat: [PROJ-3] repeat", { mergeable: "CONFLICTING" }), pr(14, "docs: [PROJ-11] a line")]);
  const ledger = [{ id: "o1", ...READY, next_action: "Send the printed page", due: "2026-01-02", key: "PROJ-7", text:"PROJ-7 PR #41: The calendar prints on one page: owed → operator by 2026-01-02" }, { id: "o2", kind: "ruling", action: "notify", source_id: "o1", text: "PROJ-7: PROJ-7 PR #41: The calendar prints on one page: owed → operator by 2026-01-02" },
    { id: "o3", kind: "ruling", action: "notify", source_id: "o0", text: "PROJ-6: o0 waits on a mail need (operator)" }];
  writeFileSync(join(scratchDir, "bucket", "owed.jsonl"), ledger.map((r) => JSON.stringify({ op: "add", actor: "operator", ...r }) + "\n").join(""));
  const cell = (id: string) => page.locator(`.w21-ss[data-step="${id}"] b`), ready = async () => { await page.goto(`${h.url}&page=status`); await expect(status(page)).toHaveAttribute("data-ready", "true"); };
  await ready();
  for (const [id, n] of [["checks/failing", "1"], ["review/conflict", "1"], ["review/open", "1"], ["checks/running", "0"], ["checks/unknown", "0"]]) await expect(cell(id)).toHaveText(n);
  await openHealth(page);
  await expect(page.locator('[data-note="failing-checks"]')).toContainText("1 open pull request has failing checks");
  await expect(page.locator('[data-note="unowned-prs"]')).toHaveCount(0);
  await expect(page.locator("#w21-needs")).toHaveText("Needs you 1");
  await page.locator("#w21-needs").click();
  await expect(page.locator("#w21-status article[data-ask]")).toHaveCount(1);
  await expect(page.locator('#w21-status article[data-ask="o1"]')).toContainText(/^The calendar prints on one pageWhat to doSend the printed pageWhy you: Only your own account can do it\.Due 2 Jan, \d+ days latePROJ-7/);
  expect(problems).toEqual([]);

  await h.stop();
  h = await boot({}, { jiraCopy: true, seedState: (dir) => { scratchDir = dir; return JSON.parse(execFileSync(process.execPath, [FIXTURE, dir, "populated"], { encoding: "utf8" })).env; } });
  writeFileSync(join(scratchDir, "gh-stub"), "#!/bin/sh\nexit 4\n");
  await ready();
  for (const [id, n] of [["checks/failing", "–"], ["review/conflict", "–"], ["review/open", "0"], ["checks/running", "1"], ["checks/unknown", "1"]]) await expect(cell(id)).toHaveText(n);
  await expect(page.locator(".w21-sub")).toContainText("CI is not known for 1 linked pull request");
  await expect(page.locator(".w21-sub")).toContainText("Open pull request count unavailable");
  await expect(page.locator('[data-source="github"]')).toHaveText("The GitHub check results are not there: gh is not logged in to GitHub.");
});

test("13445: a slow GitHub and slow questions: the page comes first with the mark, then complete, without a reload", async ({ page }) => {
  test.setTimeout(60_000);
  problems = [];
  page.on("pageerror", (e) => problems.push(`pageerror: ${e.message}`));
  let gate = "", doc = "";
  h = await boot({}, { jiraCopy: true, seedState: (dir) => {
    scratchDir = dir;
    const env = JSON.parse(execFileSync(process.execPath, [FIXTURE, dir, "populated"], { encoding: "utf8" })).env;
    gate = join(dir, "release");
    doc = join(dir, "x-HANDOFF.md");
    mkdirSync(join(dir, "bucket"), { recursive: true });
    writeFileSync(join(dir, "bucket", "owed.jsonl"), "");
    execFileSync("mkfifo", [doc]);
    return { ...env, HIMMEL_CHIEF_DOC: doc };
  } });
  writeFileSync(join(scratchDir, "gh-stub"), `#!/bin/sh\nwhile [ ! -e '${gate}' ]; do [ -d '${scratchDir}' ] || exit 1; sleep 0.1; done\ncat '${join(scratchDir, "gh-prs.json")}'\n`, { mode: 0o755 });
  const writer = spawn("sh", ["-c", `while [ ! -e '${gate}' ]; do [ -p '${doc}' ] || exit; sleep 0.1; done; while [ -p '${doc}' ]; do printf '## Open operator items\\n' > '${doc}'; sleep 0.2; done`], { detached: true, stdio: "ignore" });
  try {
    await page.goto(`${h.url}&page=status`);
    await expect(status(page)).toHaveAttribute("data-ready", "true");
    await expect(page.locator('[data-source="github"]')).toHaveText("The GitHub check results are still being read.");
    await expect(page.locator('[data-source="questions"]')).toHaveText("The open questions are still being read.");
    await expect(stage(page, "review")).toContainText("still being read");
    await expect(stage(page, "todo")).toHaveText("5");
    await expect(page.locator(".w21-sub")).not.toContainText("CI is not known");
    await page.evaluate(() => { (window as Window & { kept?: number }).kept = 1; });
    const shots = async (name: string) => {
      const into = process.env.STATUS_SHOTS;
      if (!into) return;
      for (const scheme of ["light", "dark"] as const) {
        for (const [size, width, height] of [["desktop", 1440, 900], ["phone", 390, 844]] as const) {
          await page.emulateMedia({ colorScheme: scheme });
          await page.setViewportSize({ width, height });
          await page.screenshot({ path: join(into, `${name}-${size}-${scheme}.png`) });
        }
      }
      await page.setViewportSize({ width: 1280, height: 720 });
    };
    await shots("reading");
    writeFileSync(gate, "");
    await expect(page.locator('[data-source="github"]')).toHaveCount(0, { timeout: 20_000 });
    await expect(page.locator('[data-source="questions"]')).toHaveCount(0, { timeout: 20_000 });
    await expect(stage(page, "review")).toHaveText("1");
    await expect(stage(page, "checks")).toHaveText("1");
    expect(await page.evaluate(() => (window as Window & { kept?: number }).kept)).toBe(1);
    await shots("complete");
    expect(problems).toEqual([]);
  } finally {
    try { process.kill(-writer.pid!, "SIGKILL"); } catch { problems = []; }
  }
});

if (!OWN) test("14259: a view picked while a read is landing is not written over", async ({ page }) => {
  let release = () => {};
  const held = new Promise<void>((done) => { release = done; });
  await page.route("**/api/mode", async (route) => {
    await held;
    await route.continue();
  });
  await page.route("**/api/status", async (route) => {
    const response = await route.fetch();
    await page.evaluate(() => history.replaceState(null, "", "#/status?view=needs"));
    await route.fulfill({ response });
  }, { times: 1 });
  await open(page, "jira");
  expect(await page.evaluate(() => location.hash)).toContain("view=needs");
  release();
  await page.evaluate(() => dispatchEvent(new HashChangeEvent("hashchange")));
  await expect(status(page)).toHaveAttribute("data-view", "needs");
  expect(problems).toEqual([]);
});

test("with no state database and no ticket the page opens on the start view, calls nothing missing and raises no error", async ({ page }) => {
  await open(page, "absent");
  await expect(page.locator('[data-block="projects"]')).toBeVisible();
  await expect(page.locator('[data-block="next"] [data-setup="jira"]')).toBeVisible();
  await expect(page.locator(".w21-status .w21-warn")).toHaveCount(0);
  await expect(page.locator('[data-source="db"]')).toHaveCount(0);
  await view(page, "breakdown");
  await expect(page.locator("[data-ticket]")).toHaveCount(0);
  await expect(page.locator(".w21-sub")).toContainText("0 of 0 tickets");
  await expect(page.locator(".w21-none")).toContainText("No tickets here.");
  await expect(way(page)).toHaveCount(0);
  await view(page, "workflow");
  await expect(status(page)).toHaveAttribute("data-view", "workflow");
  expect(problems).toEqual([]);
});

test("two active queue documents: sibling wave sections, one bell count per pull request, clean tables and live refresh", async ({ page }) => {
  await open(page, "jira");
  await openHealth(page);
  await expect(page.locator('[data-note="unowned-prs"]')).toHaveCount(1);
  await expect(page.locator('[data-note="unowned-prs"]')).toContainText("1 open pull request");
  await view(page, "waves");
  if (VIEWS_READY) {
    for (const n of ["0", "1"]) await expect(page.locator(`[data-wave="${n}"]`).first()).toBeVisible();
    await expect(page.locator("[data-wave] [data-wave]")).toHaveCount(0);
  }
  await expect(page.locator("body")).not.toContainText(/wave-[ab]/);
  await address(page, "step=review/open,agent/building");
  await expect(listed(page, "PROJ-8")).toBeVisible();
  for (const width of [1280, 390]) {
    await page.setViewportSize({ width, height: 800 });
    const key = listed(page, "PROJ-8").getByRole("link", { name: "PROJ-8" });
    await expect.poll(() => key.evaluate((e) => { const r = document.createRange(); r.selectNodeContents(e); return r.getClientRects().length; })).toBe(1);
  }
  await expect(listed(page, "PROJ-9")).toHaveCount(0);
  await addTicket("jira");
  await expect(listed(page, "PROJ-9")).toBeVisible({ timeout: 20_000 });
  expect(problems).toEqual([]);
});

const brokenWords = (rows: Locator) => rows.evaluateAll((els) => els.flatMap((el) => {
  const cut: string[] = [], walk = document.createTreeWalker(el, NodeFilter.SHOW_TEXT);
  for (let n = walk.nextNode(); n; n = walk.nextNode()) {
    for (const m of (n.textContent ?? "").matchAll(/[\p{L}\p{N}]+/gu)) {
      const r = document.createRange();
      r.setStart(n, m.index);
      r.setEnd(n, m.index + m[0].length);
      if (new Set([...r.getClientRects()].map((x) => Math.round(x.top))).size > 1) cut.push(m[0]);
    }
  }
  return cut;
}));

test("tables never break a word mid-letter in Breakdown, Live and Workflow at 1440 and 390 px", async ({ page }) => {
  test.setTimeout(60_000);
  await open(page, "multi");
  for (const width of [1440, 390]) {
    await page.setViewportSize({ width, height: 900 });
    await allTickets(page);
    await expect(listed(page, "PROJ-8")).toBeVisible();
    expect(await brokenWords(page.locator(".w21-cols"))).toEqual([]);
    await view(page, "live");
    if (VIEWS_READY) {
      await expect(page.locator(".w21-live [data-ticket]").first()).toBeVisible();
      expect(await brokenWords(page.locator(".w21-live [data-ticket]"))).toEqual([]);
    }
    await view(page, "workflow");
    if (VIEWS_READY) {
      await expect(page.locator(".w21-workflow .w21-way-card").first()).toBeVisible();
      expect(await brokenWords(page.locator(".w21-workflow .w21-way-card"))).toEqual([]);
    }
  }
  expect(problems).toEqual([]);
});

test("a refresh keeps a table's sideways scroll and the focused button, unchanged or with a new ticket", async ({ page }) => {
  test.setTimeout(90_000);
  await open(page, "multi");
  await page.setViewportSize({ width: 390, height: 900 });
  const board = page.locator(".w21-breakdown .w21-scroll"), button = page.locator('button[data-st-view="breakdown"]');
  await expect.poll(() => board.evaluate((e) => e.scrollWidth > e.clientWidth)).toBe(true);
  await expect(page.locator("#where")).not.toContainText("? scope");
  await expect(page.locator('[data-source="github"], [data-source="questions"]')).toHaveCount(0, { timeout: 20_000 });
  await page.waitForLoadState("networkidle");
  await board.evaluate((e) => { e.scrollLeft = 100; (e as HTMLElement & { kept?: number }).kept = 1; });
  await button.focus();
  await page.waitForResponse((r) => new URL(r.url()).pathname === "/api/status" && r.status() === 304, { timeout: 20_000 });
  await page.waitForResponse((r) => new URL(r.url()).pathname === "/api/status" && r.status() === 304, { timeout: 20_000 });
  expect(await board.evaluate((e) => (e as HTMLElement & { kept?: number }).kept)).toBe(1);
  expect(await board.evaluate((e) => e.scrollLeft)).toBe(100);
  await expect(stage(page, "agent")).toHaveText("1");
  await addTicket("multi");
  await expect(stage(page, "agent")).toHaveText("2", { timeout: 20_000 });
  expect(await board.evaluate((e) => (e as HTMLElement & { kept?: number }).kept)).toBeUndefined();
  expect(await board.evaluate((e) => e.scrollLeft)).toBe(100);
  await expect(button).toBeFocused();
  expect(problems).toEqual([]);
});

test("a ticket opens from a cell, links to Jira and its pull request, and Back returns", async ({ page }) => {
  await open(page, "jira");
  await page.locator('[data-row="0"] button[data-stage="review"]').click();
  await expect(page.locator(".w21-cols")).toHaveCount(3);
  await listed(page, "PROJ-2").getByRole("button", { name: "Open the calendar on today" }).click();
  await expect(page.getByRole("heading", { level: 1 })).toHaveText("Open the calendar on today");
  await expect(status(page)).toHaveAttribute("data-view", "ticket");
  await expect(page.locator(".w21-sub").getByRole("link", { name: "PROJ-2" })).toHaveAttribute("href", "https://jira.example.com/browse/PROJ-2");
  await expect(page.locator(".w21-sub").getByRole("link", { name: "#12" })).toHaveAttribute("href", "https://github.com/o/n/pull/12");
  await expect(page.locator('.w21-lad.w21-cur [aria-current="step"]')).toHaveText("Waiting for review");
  await page.goBack();
  await expect(status(page)).toHaveAttribute("data-view", "breakdown");
  await expect(page.locator(".w21-cols")).toHaveCount(3);
  await page.goBack();
  await expect(page.locator('[data-row="0"]')).toBeVisible();
  expect(problems).toEqual([]);
});

test("a ticket page says where its proof runs", async ({ page }) => {
  await open(page, "jira");
  await page.locator('[data-row="0"] button[data-stage="review"]').click();
  await listed(page, "PROJ-2").getByRole("button", { name: "Open the calendar on today" }).click();
  await expect(page.locator(".w21-sub")).toContainText("Proof runs in: microvm · no model call");
  expect(problems).toEqual([]);
});

test("a refresh does not move the page", async ({ page }) => {
  test.setTimeout(60_000);
  let releaseFeed = () => {};
  const held = new Promise<void>((ok) => { releaseFeed = ok; });
  await page.route("**/api/feed", async (route) => { await held; await route.continue(); });
  await open(page, "jira");
  await page.setViewportSize({ width: 1280, height: 420 });
  await address(page, "step=review/open,agent/building,todo/waits,todo/held");
  await expect(listed(page, "PROJ-8")).toBeVisible();
  const find = page.getByRole("searchbox", { name: "Find a ticket" });
  await find.focus();
  await page.evaluate(() => scrollTo(0, document.body.scrollHeight));
  expect(await page.evaluate(() => scrollY)).toBeGreaterThan(200);
  const rowTop = () => page.evaluate(() => Math.round(document.querySelector('.w21-cols[data-ticket="PROJ-8"]')!.getBoundingClientRect().top)), seen = await rowTop();
  await expect(find).not.toBeInViewport();
  await status(page).evaluate((e) => { (e as HTMLElement & { kept?: number }).kept = 1; });
  releaseFeed();
  await expect.poll(() => status(page).evaluate((e) => (e as HTMLElement & { kept?: number }).kept)).toBeUndefined();
  await expect.poll(async () => Math.abs((await rowTop()) - seen)).toBeLessThanOrEqual(1);
  await expect(find).toBeFocused();
  const at = await page.evaluate(() => scrollY);
  await addTicket("jira");
  await expect(listed(page, "PROJ-9")).toHaveCount(1, { timeout: 20_000 });
  expect(await page.evaluate(() => scrollY)).toBe(at);
  await expect(find).toBeFocused();
  expect(problems).toEqual([]);
});

test("resolving in the bell lowers the count on another page", async ({ page }) => {
  await open(page, "jira");
  const count = bell(page).locator("b"), needed = page.locator("#w21-needs b");
  await expect(count).toHaveText("1");
  await bell(page).click();
  await page.locator('.w21-panel li[data-ask="o-1"]').getByRole("button", { name: "Mark as seen" }).click();
  await expect(notes(page)).toHaveCount(0);
  await expect(count).toHaveCount(0);
  await bell(page).click();
  await page.evaluate(() => { location.hash = "#/health"; });
  await expect(status(page)).toHaveCount(0);
  await expect(count).toHaveCount(0);
  await page.reload();
  await expect(needed).toHaveText("1");
  await expect(count).toHaveCount(0);
  expect(problems).toEqual([]);
});

test("Needs you lists only what waits for the operator", async ({ page }) => {
  await open(page, "jira");
  await address(page, "view=needs");
  await expect(page.getByRole("heading", { level: 1 })).toHaveText("Needs you");
  const card = page.locator("#w21-status article[data-ask]");
  await expect(card).toHaveCount(1);
  await expect(card).toContainText(ASK);
  await card.getByRole("link", { name: "PROJ-7" }).click();
  await expect(page.getByRole("heading", { level: 1 })).toHaveText("Keep reports for a year");
  expect(problems).toEqual([]);
});

test("the nightly audit line shows its count under Fleet health and nothing from the report", async ({ page }) => {
  problems = [];
  page.on("pageerror", (e) => problems.push(`pageerror: ${e.message}`));
  h = await boot({}, { seedState: (dir) => {
    scratchDir = dir;
    const nightly = join(dir, "home", ".himmel", "state", "station-checks", "nightly");
    mkdirSync(nightly, { recursive: true });
    writeFileSync(join(nightly, "dropped-work.json"), JSON.stringify({ state: "found", count: 2, complete: Math.floor(Date.now() / 1000), report: "private-name" }));
    return JSON.parse(execFileSync(process.execPath, [FIXTURE, dir, "populated"], { encoding: "utf8" })).env;
  } });
  await page.goto(`${h.url}&page=status`);
  await expect(status(page)).toHaveAttribute("data-ready", "true");
  await openHealth(page);
  const line = page.locator('[data-note="audit-dropped-work"]');
  await expect(line).toContainText("Dropped work — 2 items need review");
  await expect(line).not.toContainText("private-name");
  expect(problems).toEqual([]);
});

test("Fleet health says how long both plans for rented machines last, and a broken answer is no zero", async ({ page }) => {
  problems = [];
  page.on("pageerror", (e) => problems.push(`pageerror: ${e.message}`));
  const days = (n: number) => new Date(Date.now() + n * 86_400_000).toISOString();
  const hours = (left: number | null) => JSON.stringify({ planIncluded: { vmHours: 400, vmHoursRemaining: left, periodEnd: days(15) } });
  const money = { cost: { allowanceUSD: 100, creditsUSD: 0, costUSD: 10, overageUSD: 0, remainingUSD: null, starts: { extraMonthUSD: 0 }, periodStart: days(-10), periodEnd: days(20) } };
  for (const [left, line] of [[100, /^Boat: 100 of 400 hours leftLasts until \d+ \w+ at the pace since \d+ \w+, \d+ days before it renews on \d+ \w+\.$/], [null, "Boat: what is left cannot be read just now"]] as const) {
    await h?.stop();
    h = await boot({}, { seedState: (dir) => {
      const himmel = join(dir, "home", ".himmel");
      mkdirSync(himmel, { recursive: true, mode: 0o700 });
      writeFileSync(join(himmel, "config.json"), JSON.stringify({ vm: { places: [{ kind: "boat" }, { kind: "instabox", org: "demo", repository: "https://github.com/o/n", policyDir: "/policy", atOnce: 2, startsPerDay: 20 }] } }), { mode: 0o600 });
      const cli = (name: string, answer: string) => { writeFileSync(join(dir, name), `#!/bin/sh\ncat <<'EOF'\n${answer}\nEOF\n`, { mode: 0o755 }); return join(dir, name); };
      const { env } = JSON.parse(execFileSync(process.execPath, [FIXTURE, dir, "populated"], { encoding: "utf8" }));
      return { ...env, CONFIG_UI_BOAT_CLI: cli("boat-answer", hours(left)), CONFIG_UI_INSTABOX_CLI: cli("instabox-answer", JSON.stringify(money)) };
    } });
    await page.goto(`${h.url}&page=status`);
    await expect(status(page)).toHaveAttribute("data-ready", "true");
    await openHealth(page);
    const machine = (name: string) => page.locator(`details[data-health] li[data-machine="${name}"]`);
    await expect(page.locator("details[data-health] h3")).toHaveText("Rented machines");
    await expect(machine("Boat")).toHaveText(line);
    await expect(machine("InstaBox")).toHaveText(/^InstaBox: \$90\.00 of \$100\.00 leftLasts past the renewal on \d+ \w+ at the pace since \d+ \w+\.$/);
    if (left) await expect(page.locator("details[data-health] > summary")).toContainText(/Boat runs out \d+ days before it renews\.$/);
    else await expect(page.locator("details[data-health] > summary")).not.toContainText("Boat");
  }
  expect(problems).toEqual([]);
});

test("Fleet health lists what starts the small programs, the largest cause first, with its bar", async ({ page }) => {
  problems = [];
  page.on("pageerror", (e) => problems.push(`pageerror: ${e.message}`));
  h = await boot({}, { seedState: (dir) => {
    const himmel = join(dir, "home", ".himmel"), cause = (name: string, n: number, script: string) => ({ cause: name, starts_per_s: n, share: 0, most: { [script]: n }, by: {} });
    mkdirSync(himmel, { recursive: true, mode: 0o700 });
    writeFileSync(join(himmel, "starts-by-cause.jsonl"), JSON.stringify({ time: new Date(Date.now() - 60_000).toISOString(), starts_per_s: 400, causes: [cause("doctor", 100, "doctor.sh"), cause("lints", 300, "lint.sh")] }) + "\n");
    return JSON.parse(execFileSync(process.execPath, [FIXTURE, dir, "populated"], { encoding: "utf8" })).env;
  } });
  await page.goto(`${h.url}&page=status`);
  await expect(status(page)).toHaveAttribute("data-ready", "true");
  await openHealth(page);
  const lines = page.locator('details[data-health] li[data-desk="cause"]');
  await expect(page.locator('details[data-health] li[data-desk="causes"]')).toHaveText("400 a second on average in the last hourThe goal is under 300.");
  await expect(lines).toHaveText(["lints · 300 a second · 75%Mostly lint.sh.", "doctor · 100 a second · 25%Mostly doctor.sh."]);
  const part = (i: number) => lines.nth(i).locator(".w21-gbar").evaluate((bar) => Math.round((100 * bar.firstElementChild!.getBoundingClientRect().width) / bar.getBoundingClientRect().width));
  expect([await part(0), await part(1)]).toEqual([75, 25]);
  expect(problems).toEqual([]);
});

test("13824: of one live and three dead notices Needs you shows the live one, and the list is not called incomplete", async ({ page }) => {
  await open(page, "jira");
  const row = (id: string, x: object) => JSON.stringify({ op: "add", id, ...READY, text: id, ...x }) + "\n";
  writeFileSync(join(scratchDir, "handover", "state", "himmel", "owed.jsonl"), row("live", { key: "PROJ-7", text: ASK }) + row("done", { key: "PROJ-5" })
    + row("follows", { key: undefined, source_id: "done" }) + row("nocause", { key: undefined }));
  await expect(page.locator(".w21-changed")).toHaveText(/^Last change \d\d:\d\d$/);
  await address(page, "view=needs");
  await page.reload();
  const card = page.locator("#w21-status article[data-ask]");
  await expect(card).toHaveCount(1);
  await expect(card).toContainText(ASK);
  await expect(status(page)).not.toContainText("may be incomplete");
  expect(problems).toEqual([]);
});

test("only ready items are counted, fleet problems wait under Fleet health, and a damaged ledger is never a zero", async ({ page, context }) => {
  test.setTimeout(240_000);
  problems = [];
  const other = await context.newPage(), shots = process.env.E2E_SHOTS;
  for (const p of [page, other]) p.on("pageerror", (e) => problems.push(`pageerror: ${e.message}`));
  if (shots) mkdirSync(shots, { recursive: true });
  for (const width of [1440, 390]) {
    await h?.stop();
    h = await boot({}, { jiraCopy: true, seedState: (dir) => { scratchDir = dir; return JSON.parse(execFileSync(process.execPath, [FIXTURE, dir, "populated"], { encoding: "utf8" })).env; } });
    const { origin, hash } = new URL(h.url), ledger = join(scratchDir, "bucket", "owed.jsonl");
    const row = (id: string, text: string, x: object = READY) => JSON.stringify({ op: "add", id, actor: "operator", kind: "step", key: "PROJ-7", text, ...x }) + "\n";
    const unready = row("u1", "Choose a name for the export", { key: "PROJ-6" });
    writeFileSync(join(scratchDir, "gh-prs.json"), JSON.stringify([{ number: 12, title: "feat: [PROJ-2] count", headRefName: "", author: { login: "human", is_bot: false }, mergeable: "MERGEABLE", statusCheckRollup: [{ name: "unit", status: "COMPLETED", conclusion: "FAILURE" }] }]));
    writeFileSync(ledger, unready);
    const shot = async (name: string) => { if (shots) await page.screenshot({ path: join(shots, `${name}-${width}.png`), fullPage: true, animations: "disabled" }); };
    const tabs = [[page, `${h.url}&page=status`], [other, `${origin}/agui/${hash}`]] as const;
    for (const [p, url] of tabs) {
      await p.setViewportSize({ width, height: 900 });
      await p.goto("about:blank");
      await p.goto(url);
    }
    const numbers = async (fresh: string, all: string) => {
      for (const [p] of tabs) {
        await p.reload();
        await expect(p.locator("#w21-bell b"), `bell at ${width}`).toHaveText(fresh, { timeout: 30_000 });
        await expect(p.locator("#w21-needs b"), `Needs you at ${width}`).toHaveText(all, { timeout: 30_000 });
      }
    };
    await address(page, "view=needs");
    await expect(status(page)).toContainText("Nothing needs you.");
    await shot("needs-empty");

    writeFileSync(ledger, row("s1", "Send the reply to the reader") + row("s2", "Sign the new terms", { ...READY, next_action: "Sign them in your account" }) + unready);
    await numbers("2", "2");
    await expect(page.locator("#w21-status article[data-ask]")).toHaveCount(2);
    await shot("needs-cards");

    await view(page, "breakdown");
    await expect(page.locator("details[data-health] > summary")).toContainText("You need to do nothing here.");
    await shot("health-closed");
    await openHealth(page);
    await expect(page.locator('[data-note="failing-checks"]')).toContainText("1 open pull request has failing checks");
    await expect(page.locator('[data-note="not-ready"]')).toContainText("marked for you, but");
    await shot("health-open");
    await numbers("2", "2");

    await page.locator("#w21-bell").click();
    await expect(notes(page)).toHaveCount(2);
    await shot("bell");
    await page.locator('.w21-panel li[data-ask="s1"]').getByRole("button", { name: "Mark as seen" }).click();
    await numbers("1", "2");

    appendFileSync(ledger, row("s3", "Pay the yearly bill", { ...READY, capability: "paid" }));
    await numbers("2", "3");

    writeFileSync(ledger, readFileSync(ledger, "utf8").slice(0, -20));
    await numbers("?", "?");
    await address(page, "view=needs");
    await expect(status(page)).toContainText("This list could not be read. See Fleet health");
    await expect(status(page)).not.toContainText("Nothing needs you");
    await shot("needs-failed");
  }
  expect(problems).toEqual([]);
});

test("lines placed with the shift command stand in front, behind and parked", async ({ page }) => {
  await open(page, "populated");
  const shift = (...args: string[]) => execFileSync(process.execPath, [join(__dirname, "../../../state/lines.mjs"), "shift", ...args, "--by", "chief-t", "--why", "review", "--owner", "mcp:builder-1"], { env: { ...process.env, ...seeded }, encoding: "utf8" });
  shift("--front", "Read the log");
  shift("--front", "Check the page", "--tickets", "PROJ-3");
  shift("--behind", "Count the lines", "--runs", "word:operator", "--state", "Waits for the reader.");
  shift("--park", "Keep old reports", "--runs", "word:operator");
  await page.reload();
  const box = page.locator(".w21-order");
  await expect(box.locator("h2")).toHaveText(["In front", "Behind", "Parked"]);
  await expect(box.locator("li b")).toHaveText(["Check the page", "Read the log", "Count the lines", "Keep old reports"]);
  await expect(box).toContainText("Waits for the reader.");
  await expect(box.locator("li a")).toHaveText(["PROJ-3"]);
  expect(problems).toEqual([]);
});

if (!OWN) test("14220: every line says why it waits, was let go or is not known", async ({ page }) => {
  await open(page, "jira", [
    { ...JIRA[4], status: "To Do", category: "To Do" },
    { ...JIRA[6], key: "PROJ-30", title: "Send a fax", status: "Won't Do", category: "Done" },
    { ...JIRA[6], key: "PROJ-31", title: "Find an event" },
  ], ["feat(calendar): [PROJ-5] read an event file (#102)"]);
  const shift = (...args: string[]) => execFileSync(process.execPath, [join(__dirname, "../../../state/lines.mjs"), "shift", ...args, "--by", "chief-t", "--why", "review", "--owner", "mcp:builder-1"], { env: { ...process.env, ...seeded }, encoding: "utf8" });
  const shot = async (name: string) => {
    if (process.env.E2E_SHOTS) await page.locator(name.endsWith("now") ? '[data-block="now-list"]' : ".w21-order").screenshot({ path: join(process.env.E2E_SHOTS, `14220-${name}.png`) });
  };
  shift("--front", "Find an event quickly", "--tickets", "PROJ-31");
  shift("--front", "Send the month as a fax", "--tickets", "PROJ-30");
  shift("--front", "Read an event file from a phone", "--tickets", "PROJ-5");
  const box = page.locator(".w21-order"), now = (text: string) => page.locator('[data-block="now-list"] li[data-work]', { hasText: text }), line = (text: string) => box.locator("li", { hasText: text });
  const load = async (name: string) => { await page.reload(); await settled(page); await view(page, name); };
  await load("breakdown");
  await shot("lines-breakdown");
  await view(page, "now");
  await inOrder(page);
  await page.locator('[data-nf="all"]').click();
  await shot("lines-now");
  await expect(now("Read an event file from a phone").locator(".w21-tag")).toHaveText("waits for its ticket to be closed");
  await expect(now("Read an event file from a phone")).toContainText("on main");
  await expect(now("Find an event quickly").locator(".w21-tag")).toHaveText("nobody has it");
  await page.locator('[data-nf="parked"]').click();
  await shot("let-go-now");
  await expect(now("Send the month as a fax")).toContainText("Let go: closed in Jira as Won't Do");
  await view(page, "breakdown");
  await expect(line("Read an event file from a phone").locator("[data-state]")).toHaveText("merged");
  await expect(line("Send the month as a fax")).toContainText("Let go: closed in Jira as Won't Do");

  const t3 = join(scratchDir, "no-t3", "userdata");
  mkdirSync(t3, { recursive: true });
  writeFileSync(join(t3, "statev2.sqlite"), "this is no database");
  await expect(async () => {
    await load("breakdown");
    await expect(line("Find an event quickly")).toContainText("Not known: the live sessions could not be read", { timeout: 2_000 });
  }).toPass({ timeout: 40_000 });
  await shot("source-broken-breakdown");
  await view(page, "now");
  await page.locator('[data-nf="all"]').click();
  await shot("source-broken-now");
  await expect(now("Find an event quickly").locator(".w21-tag")).toHaveText("not known");
  await expect(now("Find an event quickly")).toContainText("the live sessions could not be read");
});

test("a line with a typed wait reads as waiting in the work rows", async ({ page }) => {
  await open(page, "populated");
  const run = (script: string, ...args: string[]) => execFileSync(process.execPath, [join(__dirname, "../../../state", script), ...args],
    { env: { ...process.env, ...seeded }, encoding: "utf8" });
  writeFileSync(join(scratchDir, "work-import.json"), JSON.stringify({ order: "order.md", needs: "needs.md" }));
  writeFileSync(join(scratchDir, "order.md"), "### In front\n| What | Owner |\n|---|---|\n| Read the report | desk |\n\n### Behind\n| What | Tickets |\n|---|---|\n| Read the notes | |\n");
  writeFileSync(join(scratchDir, "needs.md"), "# Now\n1. Read the log\n");
  run("import-work.mjs", scratchDir);
  run("lines.mjs", "cutover", scratchDir, "--by", "chief-t", "--owner", "desk");
  run("lines.mjs", "shift", "--front", "Print the report", "--runs", "word:operator", "--by", "chief-t", "--why", "review", "--owner", "mcp:builder-1");
  await page.reload();
  await view(page, "now");
  await inOrder(page);
  const row = (text: string) => page.locator('[data-block="now-list"] li[data-work]', { hasText: text });
  await expect(row("Print the report").locator(".w21-tag")).toContainText("waits for word from operator");
  await expect(row("Print the report")).toContainText("With mcp:builder-1");
  await expect(row("Read the report").locator(".w21-tag")).toHaveText("running");
  await expect(row("Read the report")).toContainText("With desk");
  expect(problems).toEqual([]);
});

/** A load draws the page more than once and each draw replaces every node: a picture of one box waits until the reads have ended. */
async function settled(page: Page) {
  await expect(page.locator("#w21-status")).toHaveAttribute("data-ready", "true");
  await expect(page.locator('[data-source="github"], [data-source="questions"]')).toHaveCount(0, { timeout: 20_000 });
  await page.waitForLoadState("networkidle");
}

test("the next chief sees the same ranked work after two feeds and a return to the file", async ({ page }) => {
  await open(page, "populated");
  const run = (script: string, ...args: string[]) => execFileSync(process.execPath, [join(__dirname, "../../../state", script), ...args],
    { env: { ...process.env, ...seeded }, encoding: "utf8" });
  const feed = () => run("import-work.mjs", scratchDir);
  const lines = (...args: string[]) => JSON.parse(run("lines.mjs", ...args));
  const file = join(scratchDir, "order.md");
  const original = "### In front\n| What | Owner |\n|---|---|\n| Read the log | desk |\n\n### Behind\n| What | Tickets |\n|---|---|\n| Print the month | PROJ-3, private/PROJ-9.md |\n| Read the notes | |\n";
  writeFileSync(join(scratchDir, "work-import.json"), JSON.stringify({ order: "order.md", needs: "needs.md" }));
  writeFileSync(file, original);
  const before = statSync(file).mtimeMs;
  const needs = (n: number) => writeFileSync(join(scratchDir, "needs.md"), "# Now\n1. Read report " + n + "\n");
  needs(0);
  feed();
  const [, moved] = lines("cutover", scratchDir, "--by", "chief-one", "--owner", "desk");
  run("lines.mjs", "shift", "--front", moved.id, "--by", "chief-one", "--owner", "mcp:printer", "--why", "ready for print");
  const order = lines("show");
  expect(order[0]).toMatchObject({ id: moved.id, place: "front", rank: 1, owner: "mcp:printer", why: "ready for print" });
  const box = page.locator(".w21-order");
  const check = async (first: string) => {
    await page.reload();
    await settled(page);
    await expect(box.locator("li b")).toHaveText([first, "Read the log", "Read the notes"]);
    await expect(box.locator("li a")).toHaveText(["PROJ-3"]);
    await expect(box).not.toContainText("private/PROJ-9.md");
    return box.innerText();
  };
  const initial = await check("Print the month");
  for (const n of [1, 2]) {
    needs(n);
    expect(feed()).toMatch(/, [1-9]\d* written/);
    expect(await check("Print the month")).toBe(initial);
  }
  expect(lines("show")).toEqual(order);
  if (process.env.E2E_SHOTS) await box.screenshot({ path: join(process.env.E2E_SHOTS, "order-ranked.png") });
  expect(readFileSync(file, "utf8")).toBe(original);
  expect(statSync(file).mtimeMs).toBe(before);
  expect(lines("rollback", scratchDir, "--by", "chief-two")).toEqual(order);
  expect(await check("Print the month")).toBe(initial);
  const exported = readFileSync(file, "utf8");
  writeFileSync(file, exported.replace("| 1 | Print the month", "| 9 | Print the month"));
  await page.reload();
  await settled(page);
  await expect(box).toContainText("The record of this order could not be read.");
  await expect(stage(page, "todo")).toHaveText("3");
  await expect(page.locator('[data-source="db"]')).toHaveCount(0);
  if (process.env.E2E_SHOTS) await box.screenshot({ path: join(process.env.E2E_SHOTS, "order-unread.png") });
  writeFileSync(file, exported.replace("Print the month", "Print the week"));
  await check("Print the week");
  const pointer = join(dbRoot, "chief-order.json");
  renameSync(pointer, pointer + ".saved");
  await page.reload();
  await expect(box).toContainText("The record of this order could not be read.");
  await expect(stage(page, "todo")).toHaveText("3");
  await expect(page.locator('[data-source="db"]')).toHaveCount(0);
  renameSync(pointer + ".saved", pointer);
  await check("Print the week");
  writeFileSync(file, "### In front\n| What | Owner |\n|---|---|\n| New A | desk |\n### Behind\n| What | Owner |\n|---|---|\n| New B | desk |\n");
  const response = page.waitForResponse((r) => {
    const url = new URL(r.url());
    return url.pathname === "/api/status" && !url.searchParams.has("part") && r.status() === 200;
  });
  await page.reload();
  const { work } = await (await response).json();
  expect(work.faster.map((r: { id: string }) => r.id)).toEqual(["file-front-1", "file-behind-1"]);
  await expect(box.locator("li b")).toHaveText(["New A", "New B"]);
  expect(problems).toEqual([]);
});

test("8621: picking a status on Breakdown shows the groups and their counts", async ({ page }) => {
  await open(page, "jira");
  await page.locator('.w21-sh[data-stage="todo"] button.w21-shb').click();
  const promiseGroup = page.locator('.w21-grp[data-group="0"]');
  await expect(promiseGroup.locator(".w21-fold b")).toHaveText("Outside the promises");
  await expect(promiseGroup.locator(".w21-fold .w21-n")).toHaveText("3");
  await expect(promiseGroup.locator(".w21-cols")).toHaveCount(3);
  await page.getByRole("button", { name: "Priority", exact: true }).click();
  await page.locator('.w21-sh[data-stage="todo"] button.w21-shb').click();
  const prioGroup = page.locator('.w21-grp[data-group="Medium"]');
  await expect(prioGroup.locator(".w21-fold b")).toHaveText("Medium");
  await expect(prioGroup.locator(".w21-fold .w21-n")).toHaveText("3");
  await expect(prioGroup.locator(".w21-cols")).toHaveCount(3);
  await prioGroup.locator(".w21-fold").click();
  await expect(prioGroup.locator(".w21-cols")).toHaveCount(0);
  expect(problems).toEqual([]);
});

test("a reload keeps the version, and a ticket of another version gets its short page", async ({ page }) => {
  await open(page, "jira");
  await expect.poll(() => page.evaluate(() => location.hash)).toContain("v=v1.9.1");
  await address(page, "v=v1.9.1&t=PROJ-7");
  await page.locator('[data-list="outside"] [data-ticket="PROJ-20"]').click();
  await expect(page.getByRole("heading", { level: 1 })).toHaveText("Share a calendar");
  await expect(status(page)).toContainText("This ticket is in v1.9.2, not in v1.9.1.");
  await page.getByRole("button", { name: "Open in v1.9.2" }).click();
  await expect(page.locator(".w21-ladder")).toBeVisible();
  await page.reload();
  await expect(page.locator(".w21-ladder")).toBeVisible();
  await expect(page.getByRole("heading", { level: 1 })).toHaveText("Share a calendar");
  expect(await page.evaluate(() => location.hash)).toContain("v=v1.9.2");
  expect(problems).toEqual([]);
});

test("the ticket page shows recorded test runs per ticket and says not proven when none exist", async ({ page }) => {
  const problems: string[] = [];
  const { openWriter, transact } = await import(join(__dirname, "../../../state/db.mjs"));
  const HEAD = "a".repeat(40), SHA_B = "b".repeat(40), LOG_SUM = "c".repeat(64);
  const isSignIn = (url: string) => url.endsWith("/api/fleet-token");
  page.on("console", (m) => { if (m.type() === "error" && !isSignIn(m.location().url)) problems.push(`console: ${m.text()}`); });
  page.on("pageerror", (e) => problems.push(`pageerror: ${e.message}`));

  await noMoves(page);
  h = await boot({}, {
    seedState: (dir) => {
      const seeded = JSON.parse(execFileSync(process.execPath, [FIXTURE, dir, "populated"], { encoding: "utf8" }));
      const db = openWriter(seeded.dbPath);
      try {
        transact(db, (tx: any) => {
          const r1 = tx.append({
            kind: "row.open", subject: "r-901", actor: "import-runs", actor_role: "cron", trust: "exec", source: "row",
            source_key: "row-r-901-0-open",
            body: {
              id: "r-901", type: "run",
              data: {
                run_id: "run-clean", ticket: "PROJ-1", commit: HEAD, dirty: false, place: "vm-1",
                started: "2026-12-25T11:00:00.000Z", ended: "2026-12-25T11:02:00.000Z", rc: 0,
                suites: ["scripts/state/test-state-rows.sh"], results: { "scripts/state/test-state-rows.sh": "PASS" },
                sha256: LOG_SUM, for: "builder: clean run",
              },
            },
          });
          tx.append({
            kind: "row.set", subject: "r-901", actor: "import-runs", actor_role: "cron", trust: "exec", source: "row",
            source_key: `row-r-901-${r1.id}-green`,
            body: { id: "r-901", prev: r1.id, state: "green" },
          });
          const r2 = tx.append({
            kind: "row.open", subject: "r-902", actor: "import-runs", actor_role: "cron", trust: "exec", source: "row",
            source_key: "row-r-902-0-open",
            body: {
              id: "r-902", type: "run",
              data: {
                run_id: "run-dirty-red", ticket: "PROJ-1", commit: SHA_B, dirty: true, place: "vm-2",
                started: "2026-12-25T10:00:00.000Z", ended: "2026-12-25T10:03:00.000Z", rc: 1,
                suites: ["scripts/state/test-state-rows.sh"], results: { "scripts/state/test-state-rows.sh": "FAIL" },
                sha256: LOG_SUM, for: "builder: red trial",
              },
            },
          });
          tx.append({
            kind: "row.set", subject: "r-902", actor: "import-runs", actor_role: "cron", trust: "exec", source: "row",
            source_key: `row-r-902-${r2.id}-red`,
            body: { id: "r-902", prev: r2.id, state: "red" },
          });
        }, { rows: true });
      } finally { db.close(); }
      return seeded.env;
    },
  });

  await page.goto(`${h.url}&page=status`);
  await expect(page.locator("#w21-status")).toHaveAttribute("data-ready", "true");
  await page.evaluate(() => { location.hash = "#/status?t=PROJ-1"; });
  const pane = page.locator('[data-pane="runs"]');
  await expect(pane).toBeVisible();
  await expect(pane.locator('[data-run="run-clean"]')).toContainText("Proven green");
  await expect(pane.locator('[data-run="run-clean"]')).toContainText("1/1 passed");
  await expect(pane.locator('[data-run="run-dirty-red"]')).toContainText("Red");
  await expect(pane.locator('[data-run="run-dirty-red"]')).toContainText("uncommitted or patch");

  await page.evaluate(() => { location.hash = "#/status?t=PROJ-2"; });
  await expect(page.locator('[data-pane="runs"]')).toContainText("No test runs recorded — not proven.");
  expect(problems).toEqual([]);
});

const placePick = (page: Page) => page.getByRole("combobox", { name: "Place", exact: true });
async function cardsKeepTheirShape(page: Page, width: number) {
  await page.setViewportSize({ width, height: 900 });
  const seen = await page.evaluate(() => {
    const sizes = new Set<string>(), bad: string[] = [];
    for (const area of document.querySelectorAll(".w21-dag,.w21-flat")) {
      const all = [...area.querySelectorAll<HTMLElement>(".w21-nd,.w21-fan")].map((e) => ({ e, r: e.getBoundingClientRect() }));
      for (const { e, r } of all) {
        if (e.matches(".w21-nd")) sizes.add(`${r.width}x${r.height}`);
        if (e.scrollHeight > e.clientHeight + 1 || e.scrollWidth > e.clientWidth + 1) bad.push(`${e.dataset.ticket} spills`);
        for (const { e: other, r: b } of all) if (e !== other && r.left < b.right && b.left < r.right && r.top < b.bottom && b.top < r.bottom) bad.push(`${e.dataset.ticket} lies over ${other.dataset.ticket}`);
      }
    }
    return { sizes: [...sizes], bad, sideways: document.documentElement.scrollWidth - innerWidth };
  });
  expect(seen, `at ${width} px`).toEqual({ sizes: ["224x86"], bad: [], sideways: 0 });
}

if (!OWN) test("74 front lines wrap, keep their numbers and fit with all 108 lines in Breakdown", async ({ page }) => {
  const active = [1, 3, 5, 7, 9, 12, 74];
  const lines = Array.from({ length: 108 }, (_, i) => ({
    title: `Calendar for school ${i + 1}`, note: "Check the month on a phone and print two weeks together.", now: active.includes(i + 1),
    place: i < 74 ? "front" : i < 91 ? "behind" : "parked", state: "in review", keys: [],
  }));
  await page.route("**/api/status", async (route) => {
    const response = await route.fetch();
    if (response.status() === 304) return route.fulfill({ response });
    const json = await response.json();
    if (!json.top) return route.fulfill({ response });
    json.top.front = lines.slice(0, 74);
    json.top.parked = lines.slice(91).map((r) => r.title);
    json.order.rows = lines;
    await route.fulfill({ response, json });
  });
  await page.emulateMedia({ colorScheme: "dark" });
  await open(page, "top");
  await settled(page);
  await inOrder(page);
  const list = page.locator('[data-block="now-list"]');
  await list.getByRole("button", { name: "In front", exact: true }).click();
  await expect(list.locator('li[data-section="front"]')).toHaveCount(74);
  for (const width of [390, 2000]) {
    await page.setViewportSize({ width, height: 1150 });
    await list.evaluate((e) => e.scrollIntoView());
    await page.screenshot({ path: join(__dirname, `../../test-results/front-${width}.png`) });
  }
  await list.getByRole("button", { name: "All", exact: true }).click();
  await list.getByRole("button", { name: "Parked / Let go · 17", exact: true }).click();
  await expect(list.locator('li[data-bucket="parked"]')).toHaveCount(17);
  await list.locator('[data-nf="all"]').click();
  const fits = async (area: Locator) => {
    for (const width of [390, 900, 2000]) {
      await page.setViewportSize({ width, height: 900 });
      const bad = await area.locator("li, li b, li p").evaluateAll((els) => els.filter((e) => e.scrollWidth > e.clientWidth + 1 || e.getBoundingClientRect().right > innerWidth + 1).map((e) => e.textContent));
      expect(bad, `at ${width} px`).toEqual([]);
      expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBe(width);
    }
  };
  await fits(list);
  await view(page, "breakdown");
  const order = page.locator(".w21-order");
  await expect(order.locator("li")).toHaveCount(108);
  await expect(order.locator("h2")).toHaveText(["In front", "Behind", "Parked"]);
  await fits(order);
  expect(problems).toEqual([]);
});

if (!OWN) test("front line notes show plain state and priority labels and Parked filters cleanly across refreshes", async ({ page }) => {
  const frontLines = [
    { title: "Import events from a phone", note: "BEING BUILT: Highest, for users. Two pull requests are in review right now.", place: "front", keys: [] },
    { title: "Draw the month faster", note: "MERGING: High, for users. Final check runs before it lands on main.", place: "front", keys: [] },
    { title: "Pick the phone theme", note: "WAITS FOR YOU: Medium, needs your pick between the two phone layouts.", place: "front", keys: [] },
    { title: "Export a whole semester", note: "NEXT: Low, queued once the active build finishes.", place: "front", keys: [] },
    { title: "Check the printed page", note: "Two of three kinds of event file work. The third is being tested.", place: "front", keys: [] },
  ];
  const parkedLines = [
    "Team calendar", "Print two weeks together", "Holiday colours", "Offline archive", "Shared birthday list",
    "Lunar calendar", "Address labels", "Fax summary", "Yearly wall poster",
  ];
  let refreshed = false;
  await page.route("**/api/status", async (route) => {
    const headers = { ...route.request().headers() };
    delete headers["if-none-match"];
    const response = await route.fetch({ headers });
    const json = await response.json();
    if (!json.top) return route.fulfill({ response });
    json.top.heading = refreshed ? "Get the calendar onto everybody's phone (refreshed)" : "Get the calendar onto everybody's phone";
    json.top.front = frontLines;
    json.top.parked = parkedLines;
    json.order = { title: "The order of work", rows: [...frontLines, ...parkedLines.map((title) => ({ title, place: "parked", keys: [] }))] };
    if (json.work) {
      json.work.faster = frontLines.map((l, i) => ({
        id: `ord-${i}`, text: l.title, state: "running", who: "chief-desk", next: "", waits: "", wakes: "",
        place: i + 1, rank: 0, busy: false, prs: [], ref: `ord-${i}`, named: [], after: [], tags: [], key: null, version: null, since: null,
      }));
    }
    await route.fulfill({ response, json });
  });
  await page.emulateMedia({ colorScheme: "dark" });
  await open(page, "top");
  await settled(page);
  await inOrder(page);
  const list = page.locator('[data-block="now-list"]'), rows = list.locator('li[data-section="front"]');
  await expect(rows).toHaveCount(5);
  await expect(rows.nth(0).locator(".w21-tag")).toHaveText("being built");
  await expect(rows.nth(0).locator(".w21-prio")).toHaveText("Highest");
  await expect(rows.nth(0).locator(".w21-now-note")).toHaveText("for users. Two pull requests are in review right now.");
  await expect(rows.nth(1).locator(".w21-tag")).toHaveText("merging");
  await expect(rows.nth(1).locator(".w21-prio")).toHaveText("High");
  await expect(rows.nth(2).locator(".w21-tag")).toHaveText("waits for you");
  await expect(rows.nth(2).locator(".w21-prio")).toHaveText("Medium");
  await expect(rows.nth(3).locator(".w21-tag")).toHaveText("next");
  await expect(rows.nth(3).locator(".w21-prio")).toHaveText("Low");
  await expect(rows.nth(4).locator(".w21-now-note")).toHaveText(frontLines[4].note);

  await list.getByRole("button", { name: "Parked / Let go · 9", exact: true }).click();
  await expect(list.locator('li[data-bucket="parked"] b')).toHaveText(parkedLines);

  refreshed = true;
  const refresh = page.waitForResponse((r) => new URL(r.url()).pathname === "/api/status" && !r.url().includes("part="));
  await page.evaluate(() => document.dispatchEvent(new Event("visibilitychange")));
  await refresh;
  await expect(status(page).locator("h1")).toHaveText("Get the calendar onto everybody's phone (refreshed)");
  await expect(list.locator('li[data-bucket="parked"] b')).toHaveText(parkedLines);

  for (const width of [390, 900, 2000]) {
    await page.setViewportSize({ width, height: 900 });
    const bad = await page.locator(".w21-now").locator("li, li b, li p, .w21-tag, .w21-prio").evaluateAll((els) =>
      els.filter((e) => e.scrollWidth > e.clientWidth + 1 || e.getBoundingClientRect().right > innerWidth + 1).map((e) => e.textContent));
    expect(bad, `at ${width} px`).toEqual([]);
    expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBe(width);
  }
  expect(problems).toEqual([]);
});

if (!OWN) test("Now in order has the top drawing, Needs you, named holds, and single ordered list on desktop and phone", async ({ page }) => {
  await open(page, "top");
  await expect(status(page).locator("h1")).toHaveText("Get the calendar onto everybody's phone");
  await expect(status(page)).toContainText("Where we're heading");
  await expect(status(page)).toContainText(/The order last changed at \d\d:\d\d: “phones first”\./);
  await expect(page.locator('[data-now="viz"]')).toBeVisible();
  await expect(page.locator('[data-now="you"]')).toContainText("2 things wait for you now. First: Swap the account.1 more can wait.");
  await expect(page.locator('[data-now="holds"]')).toHaveCount(0);
  await expect(page.locator(".w21-phases h2").first()).toContainText("Stuck");
  await inOrder(page);
  await expect(page.locator('[data-now="holds"]')).toBeVisible();
  await expect(page.locator('[data-block="now-list"] li[data-section="front"] b')).toHaveText(["Import events from a phone", "Draw the month faster", "Mail the weekly report", "Share a month"]);
  await expect(page.locator('[data-block="now-list"] li[data-section="behind"] b')).toHaveText(["Add a dark colour set", "Translate the menu"]);
  for (const width of [1440, 700, 390]) {
    await page.setViewportSize({ width, height: 900 });
    const sideways = await page.evaluate(() => document.documentElement.scrollWidth - innerWidth);
    expect(sideways, `at ${width} px`).toBe(0);
    if (width <= 720) {
      const cols = await page.locator('[data-block="now-list"] li[data-work]').first().evaluate((e) => getComputedStyle(e).gridTemplateColumns.trim().split(/\s+/).length);
      expect(cols, `single column at ${width} px`).toBe(1);
    }
    if (width !== 700) await page.screenshot({ path: join(__dirname, `../../test-results/status-now-top-${width}.png`), fullPage: true });
  }
  await page.locator('[data-now="you"]').getByRole("button", { name: /^Open your list/ }).click();
  await expect(status(page).locator("h1")).toHaveText("Needs you");
  expect(problems).toEqual([]);
});

if (!OWN) test("Live draws the rows of the list as tracks between the tickets, and one place filter changes the total", async ({ page }) => {
  await open(page, "work");
  await view(page, "live");
  await expect(status(page)).toContainText("rows of open work");
  await expect(status(page)).toContainText(/% *done · \d+ of \d+ tickets/);
  await expect(page.locator(".w21-live [data-block]")).toHaveCount(0);
  await expect(page.locator('.w21-rowg[data-ticket="L4"]')).toContainText("L4 · Place 5 · builder-3");
  await expect(page.locator('.w21-rowg[data-ticket="PROJ-1"]')).toHaveCount(1);
  await placePick(page).selectOption("5");
  await expect(status(page)).toContainText("rows of open work in place 5");
  await expect(status(page)).not.toContainText("done ·");
  await expect(page.locator(".w21-rowg")).toHaveCount(2);
  await expect(page.locator('[data-band="queue"] .w21-n')).toHaveText("2");
  await page.screenshot({ path: join(__dirname, "../../test-results/status-live-place-5.png"), fullPage: true });
  await page.getByRole("button", { name: "Reset filters" }).click();
  await expect(page.locator('.w21-rowg[data-ticket="PROJ-1"]')).toHaveCount(1);
  expect(problems).toEqual([]);
});

if (!OWN) test("Waves holds every row of the made-up list in main's cards, with the same total as Live and Now", async ({ page }) => {
  await open(page, "waves");
  await view(page, "waves");
  const cap = page.locator(".w21-cap").first(), card = (key: string) => page.locator(`.w21-nd[data-ticket="${key}"]`);
  await expect(cap).toContainText("11 rows of open work and 6 tickets on no row in 4 waves");
  await expect(cap).toContainText("1 loop");
  await expect(card("L7")).toContainText("PR #14", { timeout: 30_000 });
  const perWave = (await page.locator("[data-wave] span").allInnerTexts()).map(Number);
  expect(perWave).toEqual([11, 3, 2, 1]);
  await expect(page.locator(".w21-waves")).toContainText("not found, so it holds nothing: L99");
  await expect(card("L6")).toContainText("Waits for a person: Ann");
  await expect(card("L7")).toContainText("Waits for a test run");
  await expect(card("PROJ-11")).toContainText("2 rows");
  expect(await page.locator(".w21-nd").evaluateAll((all) => all.map((e) => (e as HTMLElement).dataset.ticket).sort())).toEqual(
    ["L10", "L11", "L2", "L3", "L4", "L5", "L6", "L7", "L9", "PROJ-1", "PROJ-11", "PROJ-2", "PROJ-3", "PROJ-4", "PROJ-6", "PROJ-7"]);
  await page.screenshot({ path: join(__dirname, "../../test-results/status-waves-list.png"), fullPage: true });
  for (const width of [1440, 390]) await cardsKeepTheirShape(page, width);
  await placePick(page).selectOption("5");
  await expect(cap).toContainText("3 rows of open work in");
  await view(page, "live");
  await expect(status(page)).toContainText("rows of open work in place 5");
  await placePick(page).selectOption("");
  const bands = (await page.locator("[data-band] .w21-n").allInnerTexts()).map((x) => Number(x) || 0), rest = (await page.locator(".w21-rest button").allInnerTexts()).map((x) => Number.parseInt(x, 10));
  expect([...bands, ...rest].reduce((a, b) => a + b, 0)).toBe(perWave.reduce((a, b) => a + b, 0));
  await view(page, "now");
  await expect(page.locator('[data-now="viz"] [data-bucket="runs"] b')).toHaveText("3");
  await expect(page.locator('[data-now="viz"] [data-bucket="waits"] b')).toHaveText("8");
  await expect(page.locator('[data-now="viz"] [data-bucket="nobody"] b')).toHaveText("1");
  await inOrder(page);
  await expect(page.locator('[data-block="now-list"] h2')).toHaveText("Work in order 12");
  expect(problems).toEqual([]);
});

test("the ticket page counts a pass only for a suite the run asked for", async ({ page }) => {
  const { openWriter, transact } = await import(join(__dirname, "../../../state/db.mjs"));
  const asked = ["scripts/state/test-state-rows.sh", "scripts/state/test-state-lines.sh"];

  h = await boot({}, {
    seedState: (dir) => {
      const seeded = JSON.parse(execFileSync(process.execPath, [FIXTURE, dir, "populated"], { encoding: "utf8" }));
      const db = openWriter(seeded.dbPath);
      try {
        transact(db, (tx: any) => {
          tx.append({
            kind: "row.open", subject: "r-903", actor: "import-runs", actor_role: "cron", trust: "exec", source: "row",
            source_key: "row-r-903-0-open",
            body: {
              id: "r-903", type: "run",
              data: {
                run_id: "run-unasked", ticket: "PROJ-1", commit: "a".repeat(40), dirty: false, place: "vm-1",
                started: "2026-12-25T11:00:00.000Z", ended: "2026-12-25T11:02:00.000Z", rc: 0,
                suites: asked, results: { [asked[0]]: "PASS", "scripts/state/test-state-db.sh": "PASS" },
                sha256: "c".repeat(64), for: "builder: one asked suite has no result",
              },
            },
          });
        }, { rows: true });
      } finally { db.close(); }
      return seeded.env;
    },
  });

  await page.goto(`${h.url}&page=status`);
  await expect(page.locator("#w21-status")).toHaveAttribute("data-ready", "true");
  await page.evaluate(() => { location.hash = "#/status?t=PROJ-1"; });
  await expect(page.locator('[data-run="run-unasked"]')).toContainText("1/2 passed");
});
