// The Incoming queue on the real Fleet page: `himmelctl ui --agui` over the fleet fixture, whose chief doc has a board file of its
// own. Each test writes a `himmel.board/1` queue next to that doc and reads the rendered DOM: rows in file order with the full
// queue as the denominator, `no priority`, the 50-row cap, unknown/unavailable with no rows, and a failed poll with no stale rows.
import { test, expect } from "@playwright/test";
import { mkdirSync, mkdtempSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { FLEET } from "../agui-fleet-fixture";
import { aguiBuilt, bootAgui, boardFixture, type AguiHarness } from "./agui-fixtures";

const POLL_BUDGET = 7_000;

const NON_MONOTONIC_QUEUE = {
  version: "v9", total: 12, doc: "chief-alpha", pline: "59e73a8a", state: "ok", reason: "", incoming_total: 4,
  incoming: [
    { n: 7, key: "ACME-300", priority: "Low", title: "z first <alpha> & <b>literal</b>" },
    { n: 2, key: "ACME-101", priority: "Highest", title: "a second" },
    { n: 9, key: "ACME-205", priority: "", title: "m third" },
    { n: 4, key: "ACME-150", priority: "High", title: "b fourth" },
  ],
};
const UNKNOWN = { version: "v9", total: 12, doc: "chief-alpha", pline: "59e73a8a", state: "unknown", reason: "", incoming_total: 0, incoming: [] };
const UNAVAILABLE = { version: "", total: 0, doc: "", pline: "", state: "unavailable", reason: "snapshot-stale", incoming_total: 0, incoming: [] };

let h: AguiHarness;
let root: string;
let tmpWas: string | undefined;
test.beforeEach(() => {
  tmpWas = process.env.TMPDIR;
  const base = process.env.TMPDIR || join(homedir(), "himmel_tmp");
  mkdirSync(base, { recursive: true });
  root = mkdtempSync(join(base, "board-incoming-"));
  process.env.TMPDIR = root;
});
test.afterEach(async () => {
  await h?.stop();
  if (tmpWas === undefined) delete process.env.TMPDIR; else process.env.TMPDIR = tmpWas;
  rmSync(root, { recursive: true, force: true });
});

const boardFile = () => join(root, readdirSync(root).find((d) => d.startsWith("agui-e2e-"))!, "handover", "yotam", "himmel", `${FLEET.console.name}.board.json`);
const seed = (queue: object) => writeFileSync(boardFile(), JSON.stringify({ ...boardFixture(), queue }));
const boot = async (queue: object) => {
  expect(aguiBuilt(), "agui-web/dist is not built: cd scripts/config-ui/agui-web && bun install && bun run build").toBe(true);
  h = await bootAgui("", { fleet: true });
  seed(queue);
};
const rows = (page: import("@playwright/test").Page) => page.locator(".bd-incoming .bd-incoming-row");
const isBoardForConsole = (u: URL) => u.pathname === "/api/agui/board" && u.searchParams.get("console") === FLEET.console.name;

test("the Fleet page lists incoming tickets in file order after Finished, with the queue total and `no priority`", async ({ page }) => {
  test.setTimeout(30_000);
  await boot(NON_MONOTONIC_QUEUE);
  await page.goto(h.url);
  await expect(rows(page)).toHaveCount(4, { timeout: POLL_BUDGET });
  await expect(page.locator('.bd-tabs button[aria-current="page"]')).toHaveText("Fleet");
  await expect(page.locator(".bd-incoming summary")).toHaveText("Incoming, in queue order — v9, 12 numbered (Epics and Sub-tasks unnumbered), order of chief-alpha");
  await expect(rows(page)).toHaveText([
    "#7 of 12 · ACME-300 · Low · z first <alpha> & <b>literal</b>",
    "#2 of 12 · ACME-101 · Highest · a second",
    "#9 of 12 · ACME-205 · no priority · m third",
    "#4 of 12 · ACME-150 · High · b fourth",
  ]);
  await expect(page.locator(".bd-incoming b, .bd-incoming alpha")).toHaveCount(0);
  await expect(page.locator(".bd-incoming input, .bd-incoming button, .bd-incoming select, .bd-incoming textarea, .bd-incoming form, .bd-incoming a")).toHaveCount(0);
  const order = await page.evaluate(() => {
    const at = (s: string) => document.querySelector(s)!;
    const incoming = at(".bd-incoming");
    return [at("#fleet-sec-running"), at("#fleet-sec-finished")].map((el) => !!(el.compareDocumentPosition(incoming) & Node.DOCUMENT_POSITION_FOLLOWING));
  });
  expect(order).toEqual([true, true]);
  await page.locator(".bd-tabs button", { hasText: "Trends" }).click();
  await expect(page.locator(".bd-incoming")).toHaveCount(0);
  await page.locator(".bd-tabs button", { hasText: "Fleet" }).click();
  await expect(rows(page)).toHaveCount(4);
  await page.getByRole("searchbox").fill("no-such-session-anywhere");
  await expect(page.locator(".fleet .fleet-row:not(.finished)")).toHaveCount(0);
  await expect(rows(page)).toHaveCount(4);
});

test("sixty incoming show fifty rows, numbered against the whole queue, then the tracker tail", async ({ page }) => {
  test.setTimeout(30_000);
  const incoming = Array.from({ length: 50 }, (_, i) => ({ n: i + 1, key: `A-${i + 1}`, priority: "High", title: "t" }));
  await boot({ version: "v1", total: 70, doc: "chief-alpha", pline: "", state: "ok", reason: "", incoming_total: 60, incoming });
  await page.goto(h.url);
  await expect(rows(page)).toHaveCount(50, { timeout: POLL_BUDGET });
  await expect(rows(page).first()).toHaveText(/^#1 of 70 · /);
  await expect(page.locator(".bd-incoming-more")).toHaveText("+10 more incoming: the full order is on the tracker page");
});

test("unknown and unavailable show their message and no rows, as the board changes on the open page", async ({ page }) => {
  test.setTimeout(45_000);
  await boot(NON_MONOTONIC_QUEUE);
  await page.goto(h.url);
  await expect(rows(page)).toHaveCount(4, { timeout: POLL_BUDGET });
  seed(UNKNOWN);
  await expect(page.locator(".bd-incoming .bd-nod")).toHaveText("incoming unknown: a worker or open-PR read failed", { timeout: POLL_BUDGET });
  await expect(rows(page)).toHaveCount(0);
  seed(UNAVAILABLE);
  await expect(page.locator(".bd-incoming .bd-nod")).toHaveText("queue unavailable — snapshot-stale", { timeout: POLL_BUDGET });
  await expect(rows(page)).toHaveCount(0);
});

test("a failed board poll hides the stale rows with the error, and the rows return on the next good poll with no page load", async ({ page }) => {
  test.setTimeout(45_000);
  await boot(NON_MONOTONIC_QUEUE);
  let navigations = 0;
  page.on("framenavigated", (f) => { if (f === page.mainFrame()) navigations++; });
  await page.goto(h.url);
  await expect(rows(page)).toHaveCount(4, { timeout: POLL_BUDGET });

  let intercepted = 0;
  const failed503 = page.waitForResponse((r) => isBoardForConsole(new URL(r.url())) && r.status() === 503, { timeout: POLL_BUDGET });
  await page.route(isBoardForConsole, (route) => { intercepted++; return route.fulfill({ status: 503, contentType: "application/json", body: "{}" }); });
  await failed503;
  await expect.poll(() => intercepted, { timeout: POLL_BUDGET }).toBeGreaterThanOrEqual(1);
  await expect(rows(page)).toHaveCount(0, { timeout: POLL_BUDGET });
  await expect(page.locator(".bd-incoming .bd-nod")).toHaveText("queue unavailable — the board answered 503", { timeout: POLL_BUDGET });

  const recovered200 = page.waitForResponse((r) => isBoardForConsole(new URL(r.url())) && r.status() === 200, { timeout: POLL_BUDGET });
  await page.unroute(isBoardForConsole);
  await recovered200;
  await expect(rows(page)).toHaveCount(4, { timeout: POLL_BUDGET });
  await expect(rows(page).first()).toHaveText(/^#7 of 12 · ACME-300/);
  expect(navigations).toBe(1);
});
