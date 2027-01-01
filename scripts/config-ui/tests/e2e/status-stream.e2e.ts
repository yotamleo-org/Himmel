// Promise: a ticket of the Status page shows its agents, a click streams a running one, and the stream request ends with the panel.
// Needs agui-web/dist (`cd scripts/config-ui/agui-web && bun install && bun run build`).
import { test, expect, type Page, type Request } from "@playwright/test";
import { execFileSync } from "node:child_process";
import { mkdirSync,writeFileSync } from "node:fs";
import { join } from "node:path";
import { boot, noMoves, type Harness } from "./fixtures";
import { J } from "./agui-fixtures";
import { BUILD_RUN, seedAgents } from "../status-agents-seed";

const FIXTURE = join(__dirname, "../../../state/tests/status-fixture.mjs");
const SAID = "Reading the calendar code now.";

let h: Harness;
test.use({ timezoneId: "UTC" });
test.afterEach(async () => { await h?.stop(); });

async function open(page: Page, ticket: string) {
  await noMoves(page);
  h = await boot({}, { seedState: (dir) => {
    const env = (mode: string) => JSON.parse(execFileSync(process.execPath, [FIXTURE, dir, mode], { encoding: "utf8" })).env;
    const sources = JSON.parse(execFileSync(process.execPath, [FIXTURE, dir, "sources"], { encoding: "utf8" }));
    seedAgents(sources.store);
    const project = join(dir, "home", ".claude", "projects", "p");
    mkdirSync(project, { recursive: true });
    writeFileSync(join(project, `${BUILD_RUN}.jsonl`), J.prompt("Build faster loading.") + J.text(SAID));
    return { ...env("populated"), ...sources.env, HIMMEL_FLEET_T3_DB_TTL_MS: "0" };
  } });
  await page.goto(`${h.url}&page=status`);
  await expect(page.locator("#w21-status")).toHaveAttribute("data-ready", "true");
  await page.evaluate((t) => { location.hash = `#/status?t=${t}`; }, ticket);
}
const isStream = (r: Request) => new URL(r.url()).pathname === `/api/agui/${BUILD_RUN}`;
const streams = (page: Page) => {
  const open = new Set<Request>();
  page.on("request", (r) => { if (isStream(r)) open.add(r); });
  page.on("requestfinished", (r) => open.delete(r));
  page.on("requestfailed", (r) => open.delete(r));
  return open;
};
/** An aborted stream reports as failed. Call before the step that ends it. */
const ending = (page: Page) => page.waitForEvent("requestfailed", isStream);
const agent = (page: Page) => page.locator('#w21-status [data-list="agents"] button');
const panel = (page: Page) => page.locator("[data-stream]");

test("a click on the agent streams it, a redraw keeps the stream, and closing the panel ends the request", async ({ page }) => {
  const open_ = streams(page), errors: string[] = [], bundle: string[] = [];
  page.on("pageerror", (e) => errors.push(e.message));
  page.on("console", (m) => { if (m.type() === "error" && !m.location().url.endsWith("/api/fleet-token")) errors.push(m.text()); });
  page.on("request", (r) => { if (r.url().endsWith("/agui/embed.js")) bundle.push(r.url()); });
  await open(page, "PROJ-11");
  await expect(agent(page)).toContainText("Build faster loading");
  expect(bundle, "the stream bundle loads on the first click only").toEqual([]);
  await agent(page).click();
  await expect(panel(page).getByText(SAID)).toBeVisible();
  expect(open_.size).toBe(1);
  const first = [...open_];

  await page.evaluate(() => dispatchEvent(new Event("himmel-status-view")));
  await expect(panel(page).getByText(SAID)).toBeVisible();
  expect([...open_], "the same stream, not a new one per redraw").toEqual(first);

  const ended = ending(page);
  await page.getByRole("button", { name: /^← Back to/ }).click();
  await ended;
  await expect(panel(page)).toHaveCount(0);
  expect(open_.size, "the closed panel leaves no open stream request").toBe(0);
  expect(errors).toEqual([]);
});

test("a hidden tab ends the stream", async ({ page }) => {
  const open_ = streams(page);
  await open(page, "PROJ-11");
  await agent(page).click();
  await expect(panel(page).getByText(SAID)).toBeVisible();
  const ended = ending(page);
  await page.evaluate(() => {
    Object.defineProperty(document, "visibilityState", { configurable: true, get: () => "hidden" });
    document.dispatchEvent(new Event("visibilitychange"));
  });
  await ended;
  await expect(panel(page)).toHaveCount(0);
  expect(open_.size).toBe(0);
});

test("a ticket nobody is on says since when", async ({ page }) => {
  await open(page, "PROJ-3");
  await expect(page.locator('#w21-status [data-list="agents"]')).toContainText(/No agent on it since 15 Jan/);
});
