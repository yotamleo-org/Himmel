// Promise: an open Status or Fleet page shows a change without a reload, says how long ago the server answered, says so after 30 seconds of silence or when its key no longer counts, and recovers by itself.
import { test, expect, type Page, type Route } from "@playwright/test";
import { execFileSync } from "node:child_process";
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { boot, noMoves } from "./fixtures";
import { aguiBuilt, bootAgui } from "./agui-fixtures";

const FIXTURE = join(__dirname, "../../../state/tests/status-fixture.mjs");
let h: { url: string; stop: () => Promise<void> };
test.afterEach(async () => { await h?.stop(); });

/** Stands between the page and the real server: lets answers through, holds them back, or answers as a server with another key. */
async function between(page: Page, path: string) {
  let mode: "open" | "silent" | "refused" = "open", held: Route[] = [];
  await page.route((u) => u.pathname === path && !u.searchParams.has("part"), (route) => {
    if (mode === "silent") { held.push(route); return; }
    return mode === "refused" ? route.fulfill({ status: 401, body: "{}" }) : route.continue();
  });
  return {
    held: () => held.length,
    set: async (next: typeof mode) => {
      mode = next;
      for (const route of held.splice(0)) await route.abort();
    },
  };
}

test("the Status page follows the server, counts since its last answer, and recovers after silence and after a key that no longer counts", async ({ page }) => {
  let dir = "";
  await page.clock.install();
  await noMoves(page);
  h = await boot({}, { jiraCopy: true, seedState: (d) => { dir = d; return JSON.parse(execFileSync(process.execPath, [FIXTURE, d, "populated"], { encoding: "utf8" })).env; } });
  const line = page.locator(".w21-src"), server = await between(page, "/api/status");
  await page.goto(`${h.url}&page=status`);
  await expect(page.locator("#w21-status")).toHaveAttribute("data-ready", "true");
  await page.evaluate(() => { location.hash = "#/status?view=live&v=v1.9.1"; });
  await expect(line).toContainText("The server last answered less than a minute ago.");
  await expect(line).toContainText("CI records of the last hour");

  const ticket = join(dir, "jira-copy", "PROJ-5.md");
  await expect(page.locator("#w21-status")).toContainText("Import events from a file");
  writeFileSync(ticket, readFileSync(ticket, "utf8").replaceAll("Import events from a file", "Import events from a folder"));
  writeFileSync(join(dir, "jira-copy", ".cursor.json"), JSON.stringify({ lastSync: new Date().toISOString() }));
  await expect(async () => {
    await page.clock.runFor(10_000);
    await expect(page.locator("#w21-status")).toContainText("Import events from a folder", { timeout: 1_000 });
  }).toPass({ timeout: 30_000 });

  await server.set("silent");
  await page.clock.runFor(11_000);
  await expect.poll(server.held).toBe(1);
  await expect(line).not.toContainText("does not answer");
  await page.clock.runFor(21_000);
  await expect(line).toContainText("The server does not answer. This is the last good read.");
  await expect(page.locator("#w21-status")).toContainText("Import events from a folder");
  await server.set("open");
  await page.clock.runFor(11_000);
  await expect(line).not.toContainText("does not answer");

  await server.set("refused");
  await page.clock.runFor(11_000);
  await expect(line).toContainText("This link's key no longer works");
  await server.set("open");
  await page.clock.runFor(11_000);
  await expect(line).not.toContainText("no longer works");
});

test("the Fleet page counts since the server's last answer, and recovers after silence and after a key that no longer counts", async ({ page }) => {
  test.skip(!aguiBuilt(), "agui-web/dist is not built: cd scripts/config-ui/agui-web && bun install && bun run build");
  await page.clock.install();
  h = await bootAgui("", { fleet: true });
  const server = await between(page, "/api/agui/fleet"), stopped = page.locator(".fleet-stale"), rows = page.locator(".fleet .fleet-row:not(.finished)");
  await page.goto(h.url);
  await expect(rows).toHaveCount(3);
  await expect(page.locator("header.top")).toContainText(/the server answered \d+s ago/);

  await server.set("silent");
  await page.clock.runFor(6_000);
  await expect.poll(server.held).toBe(1);
  await expect(page.locator("header.top")).toContainText(/the server answered \d+s ago/);
  await page.clock.runFor(30_000);
  await expect(stopped).toContainText("The fleet view stopped: the server does not answer.");
  await expect(rows).toHaveCount(3);
  await server.set("open");
  await page.clock.runFor(31_000);
  await expect(stopped).toHaveCount(0);

  await server.set("refused");
  await page.clock.runFor(31_000);
  await expect(stopped).toContainText("This link's key no longer works");
  await server.set("open");
  await page.clock.runFor(31_000);
  await expect(stopped).toHaveCount(0);
});
