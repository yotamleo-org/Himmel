// Promise: Configure and its preview agree on scope, and Cost and Hook wiring say which agent they measure.
import { test, expect, type Page, type Locator } from "@playwright/test";
import { mkdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { boot, type Harness } from "./fixtures";

let h: Harness;
test.afterEach(async () => { await h?.stop(); });

async function show(page: Page, row: Locator, name: string) {
  await row.waitFor();
  for (const width of [1280, 390]) {
    await page.setViewportSize({ width, height: 900 });
    for (const theme of ["light", "dark"]) {
      await page.evaluate((t) => {
        if (t === "light") document.documentElement.dataset.theme = t;
        else delete document.documentElement.dataset.theme;
      }, theme);
      await row.evaluate((el) => el.scrollIntoView({ block: "start" }));
      expect(await row.evaluate((el) => el.getBoundingClientRect().right)).toBeLessThanOrEqual(width + 1);
      if (process.env.E2E_SHOTS) await page.screenshot({ path: join(process.env.E2E_SHOTS, `${name}-${width}-${theme}.png`), animations: "disabled" });
    }
  }
}

test("Configure shows which agents use a setting and when the preview takes effect", async ({ page }) => {
  h = await boot({}, { tracker: "jira" });
  await page.goto(h.url);
  await page.locator('button.tile[data-tile="scope"]').click();
  const scope = page.locator("#tile-scope"), plugins = scope.locator(".setrow").filter({ hasText: "Plugin set" }).first();
  await plugins.locator('button[data-target="lean"]').click();
  await expect(plugins.locator(".plan")).toContainText("dry-run");
  await show(page, plugins, "plugins");
  const effect = "the next Claude Code session (Claude Code only)";
  expect.soft(await plugins.locator(":scope > .ro").first().innerText()).toContain(effect);
  expect.soft(await plugins.locator(".plan").innerText()).toContain(effect);
  await plugins.locator('[data-act="close"]').click();
  for (const id of ["source-host", "folders", "machine", "answers"]) {
    const cat = scope.locator(`[data-cat="${id}"]`);
    await cat.locator("summary").first().click();
    await show(page, cat, id);
    if (id === "source-host") expect.soft(await cat.innerText()).toContain("local git with no host");
  }
  await page.locator('button.tile[data-tile="review"]').click();
  await show(page, page.locator("#tile-review"), "review");
  await show(page, page.locator("#sg-review"), "lanes");
  expect.soft(await page.locator("#sg-review").innerText()).toContain("MODELS AND TOOLS FOR HANDED-OUT WORK");
  expect(h.argv().every((line) => line.endsWith("--dry-run"))).toBe(true);
});

test("the phase cost heading and table describe Claude usage", async ({ page }) => {
  h = await boot();
  const store = join(h.home, ".himmel", "state", "usage");
  mkdirSync(store, { recursive: true });
  const row = { kind: "phase-cost", day: "2026-11-08", session: "s", parent: null, lane: "claude", class: "worker", model: "claude-sonnet-5-5",
    phase_rule: "v1", calls: 1, in: 100, out: 10, cache_read: 1000, cc_5m: 0, cc_1h: 0, mark: "derived", phase: "build", usd: 1 };
  writeFileSync(join(store, "records.jsonl"), JSON.stringify(row) + "\n");
  await page.goto(`${h.url}&page=cost`);
  const table = page.locator("table.ph");
  await table.waitFor();
  await show(page, page.locator(".card").filter({ has: table }), "cost");
  await expect(table).toHaveAccessibleName("Claude cost by phase, one day");
  await expect(page.getByRole("heading", { name: /Claude cost by phase, at list prices/ })).toBeVisible();
});

test("Hook wiring names the agent that records the runs", async ({ page }) => {
  h = await boot();
  await page.goto(`${h.url}&page=toolhealth`);
  await page.evaluate(() => { location.hash = "#/toolhealth/hooks"; });
  const hooks = page.locator("#th-hooks");
  await show(page, hooks, "hook-wiring");
  await expect(hooks).toContainText("Which Claude Code hook is wired where");
});
