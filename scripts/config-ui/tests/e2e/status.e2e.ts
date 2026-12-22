// The Status page in a real browser: the real config UI server reads a populated the state database (read-only) and the page shows
// the seeded tickets in the operator's UI names, switches Breakdown / Live / Waves / Workflow, toggles the three workflow modes
// and counts what needs the operator in the bell. The page must raise no console error and no uncaught error.
import { test, expect, type Page } from "@playwright/test";
import { boot, type Harness } from "./fixtures";
import { execFileSync } from "node:child_process";
import { join } from "node:path";

const FIXTURE = join(__dirname, "../../../state/tests/status-fixture.mjs");

let h: Harness;
let problems: string[] = [];
test.afterEach(async () => { await h?.stop(); });

let scratchDir = "";
type Mode = "populated" | "absent" | "multi";
async function open(page: Page, mode: Mode | boolean) {
  problems = [];
  page.on("console", (m) => { if (m.type() === "error") problems.push(`console: ${m.text()}`); });
  page.on("pageerror", (e) => problems.push(`pageerror: ${e.message}`));
  const m: Mode = mode === true ? "populated" : mode === false ? "absent" : mode;
  h = await boot({}, { seedState: (dir) => { scratchDir = dir; return JSON.parse(execFileSync(process.execPath, [FIXTURE, dir, m], { encoding: "utf8" })).env; } });
  await page.goto(`${h.url}&page=status`);
  await page.locator('[data-view]').waitFor();
}
const view = (page: Page, name: string) => page.locator(`button[data-st-view="${name}"]`).click();

test("Breakdown lists the seeded tickets in UI names, with stage counts that match the database", async ({ page }) => {
  await open(page, true);
  await expect(page.locator('[data-view="breakdown"]')).toBeVisible();
  for (const k of ["PROJ-1", "PROJ-2", "PROJ-3", "PROJ-4", "PROJ-5", "PROJ-6", "PROJ-7"]) await expect(page.locator(`tr[data-ticket="${k}"]`)).toBeVisible();
  await expect(page.locator('tr[data-ticket="PROJ-4"]')).toContainText("Waiting for the chief’s decision");
  await expect(page.locator('tr[data-ticket="PROJ-6"]')).toContainText("Waiting for another change to merge");
  await expect(page.locator('tr[data-ticket="PROJ-2"]')).toContainText("o/n#12");
  await expect(page.locator('[data-stage="todo"] .st-bar-n')).toHaveText("3");
  await expect(page.locator('[data-stage="done"] .st-bar-n')).toHaveText("1");
  await expect(page.locator('[data-group="To do"] b')).toHaveText("3");
  await expect.poll(() => page.locator('[data-stage="todo"] .st-bar-t i').evaluate((e) => (e as HTMLElement).style.width)).toBe("100%");
  expect(problems).toEqual([]);
});

test("Live, Waves and Workflow switch cleanly and show the database's items", async ({ page }) => {
  await open(page, true);
  await view(page, "live");
  await expect(page.locator('[data-view="live"]')).toBeVisible();
  await expect(page.locator('tr[data-ticket="PROJ-1"]')).toContainText("assigned agent");
  await expect(page.locator('tr[data-pr="o/n#14"]')).toBeVisible();
  await expect(page.locator('tr[data-hold="PROJ-6"]')).toContainText("review due");
  await expect(page.locator('tr[data-hold="PROJ-4"]')).toContainText("instructions only");
  await view(page, "waves");
  await expect(page.locator('[data-wave="wave-a.md"]')).toContainText("blocked by 1");
  await expect(page.locator('[data-wave="wave-a.md"] li[data-ticket="PROJ-1"]')).toBeVisible();
  await expect(page.locator('[data-panel="capacity"]')).toContainText("0 merging now");
  await view(page, "workflow");
  await expect(page.locator('[data-view="workflow"]')).toBeVisible();
  await view(page, "breakdown");
  await expect(page.locator('tr[data-ticket="PROJ-7"]')).toBeVisible();
  expect(problems).toEqual([]);
});

test("Workflow toggles Whole chain, Main line and By short step, each with live counts", async ({ page }) => {
  await open(page, true);
  await view(page, "workflow");
  await expect(page.locator('ol.st-chain[data-mode="chain"] > li')).toHaveCount(6);
  await expect(page.locator('li[data-step="todo/chief"]')).toContainText("Waiting for the chief’s decision");
  await expect(page.locator('li[data-step="todo/chief"] b')).toHaveText("1");
  await page.locator('button[data-st-mode="main"]').click();
  await expect(page.locator('ol.st-chain[data-mode="main"] > li')).toHaveCount(5);
  await expect(page.locator('[data-stage="built"]')).toHaveCount(0);
  await expect(page.locator('[data-stage="review"] .st-node-n')).toHaveText("2");
  await page.locator('button[data-st-mode="step"]').click();
  await expect(page.locator('tr[data-step="todo/waits"]')).toContainText("PROJ-6");
  await expect(page.locator('tr[data-step="review/draft"] .n')).toHaveText("1");
  await page.locator('button[data-st-mode="chain"]').click();
  await expect(page.locator('ol.st-chain[data-mode="chain"]')).toBeVisible();
  expect(problems).toEqual([]);
});

test("the bell and the rail badge count the unowned pull request, the overdue hold and the chief's decision", async ({ page }) => {
  await open(page, true);
  await expect(page.locator("[data-bell-count]")).toHaveText("3");
  await expect(page.locator("[data-needs-badge]")).toHaveText("3");
  await page.locator("button[data-st-bell]").click();
  await expect(page.locator('[data-panel="needs"] li')).toHaveCount(3);
  await expect(page.locator('[data-need="unowned-pr"]')).toContainText("o/n#14");
  await expect(page.locator('[data-need="expired-hold"]')).toContainText("PROJ-6");
  await expect(page.locator('[data-need="chief-decision"]')).toContainText("PROJ-4");
  await page.locator("button[data-st-bell]").click();
  await expect(page.locator('[data-panel="needs"]')).toHaveCount(0);
  expect(problems).toEqual([]);
});

test("with no state database the page says so, shows no ticket and raises no error", async ({ page }) => {
  await open(page, false);
  await expect(page.locator("[data-source]")).toHaveAttribute("data-source", "absent");
  await expect(page.locator("[data-source]")).toContainText("no state database exists on this machine yet");
  await expect(page.locator("tr[data-ticket]")).toHaveCount(0);
  await expect(page.locator("[data-bell-count]")).toHaveText("0");
  await view(page, "workflow");
  await expect(page.locator('ol.st-chain > li')).toHaveCount(6);
  expect(problems).toEqual([]);
});

test("two active queue documents: sibling wave sections, one bell count per pull request, clean tables and live refresh", async ({ page }) => {
  await open(page, "multi");
  await expect(page.locator("[data-bell-count]")).toHaveText("3");
  await page.locator("button[data-st-bell]").click();
  await expect(page.locator('[data-need="unowned-pr"]')).toHaveCount(1);
  await page.locator("button[data-st-bell]").click();
  await view(page, "waves");
  await expect(page.locator("[data-wave]")).toHaveCount(2);
  await expect(page.locator("[data-wave] [data-wave]")).toHaveCount(0);
  await expect(page.locator('[data-wave="wave-b.md"] li[data-ticket="PROJ-8"]')).toBeVisible();
  await expect(page.locator('[data-panel="capacity"]').locator("xpath=ancestor::section[@data-wave]")).toHaveCount(0);
  await view(page, "breakdown");
  const th = page.locator('table[aria-label="Tickets"] th').first();
  expect(await th.evaluate((e) => getComputedStyle(e).borderBottomWidth)).toBe("1px");
  expect(await page.locator('tr[data-ticket="PROJ-8"] td.mono').evaluate((e) => getComputedStyle(e).whiteSpace)).toBe("nowrap");
  await page.setViewportSize({ width: 390, height: 800 });
  const key = page.locator('tr[data-ticket="PROJ-8"] td.mono');
  expect(await key.evaluate((e) => { const r = document.createRange(); r.selectNodeContents(e); return r.getClientRects().length; })).toBe(1);
  await page.setViewportSize({ width: 1280, height: 800 });
  await expect(page.locator('tr[data-ticket="PROJ-9"]')).toHaveCount(0);
  // @ts-ignore the fixture is plain ESM
  (await import(FIXTURE)).addTicket(scratchDir, "PROJ-9");
  await expect(page.locator('tr[data-ticket="PROJ-9"]')).toBeVisible({ timeout: 20_000 });
  expect(problems).toEqual([]);
});

const brokenWords = (page: Page) => page.locator(".st-page .tbl td").evaluateAll((tds) => tds.filter((td) => {
  const cs = getComputedStyle(td);
  if (cs.overflowWrap !== "normal" && cs.overflowWrap !== "break-word") return true;
  if (cs.wordBreak !== "normal") return true;
  const w = td.getBoundingClientRect().width, sw = td.scrollWidth;
  return sw > w + 1;
}).map((td) => td.textContent));

test("tables never break a word mid-letter in Breakdown, Live and By short step at 1440 and 390 px", async ({ page }) => {
  test.setTimeout(60_000);
  await open(page, "multi");
  for (const width of [1440, 390]) {
    await page.setViewportSize({ width, height: 900 });
    await view(page, "breakdown");
    expect(await brokenWords(page)).toEqual([]);
    await view(page, "live");
    expect(await brokenWords(page)).toEqual([]);
    await view(page, "workflow");
    await page.locator('button[data-st-mode="step"]').click();
    expect(await brokenWords(page)).toEqual([]);
    await expect(page.locator('tr[data-step="todo/waits"] td.mono')).toBeVisible();
    expect(await page.locator('tr[data-step="agent/building"] td.mono').evaluate((e) => e.getBoundingClientRect().width)).toBeGreaterThanOrEqual(200);
  }
  expect(problems).toEqual([]);
});

test("a refresh keeps a table's sideways scroll and the focused button, unchanged or with a new ticket", async ({ page }) => {
  test.setTimeout(90_000);
  await open(page, "multi");
  await page.setViewportSize({ width: 390, height: 900 });
  await view(page, "workflow");
  await page.locator('button[data-st-mode="step"]').click();
  const tw = page.locator(".st-page .tw").first();
  expect(await tw.evaluate((e) => e.scrollWidth > e.clientWidth)).toBe(true);
  await tw.evaluate((e) => { e.scrollLeft = 100; });
  await page.locator('button[data-st-mode="step"]').focus();
  const stamp = await page.locator(".st-page .tbl").first().evaluate((e) => { (e as any).__keep = 1; return 1; });
  expect(stamp).toBe(1);
  await page.waitForTimeout(11_500); // t13b-ok: one 10 s refresh tick with an unchanged database
  expect(await page.locator(".st-page .tbl").first().evaluate((e) => (e as any).__keep)).toBe(1);
  expect(await tw.evaluate((e) => e.scrollLeft)).toBe(100);
  // @ts-ignore the fixture is plain ESM
  (await import(FIXTURE)).addTicket(scratchDir, "PROJ-9");
  await tw.evaluate((e) => { e.scrollLeft = 100; });
  await expect(page.locator('tr[data-step="agent/building"]')).toContainText("PROJ-9", { timeout: 20_000 });
  expect(await page.locator(".st-page .tw").first().evaluate((e) => e.scrollLeft)).toBe(100);
  await expect(page.locator('button[data-st-mode="step"]')).toBeFocused();
  expect(problems).toEqual([]);
});
