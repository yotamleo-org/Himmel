import { test, expect } from "@playwright/test";
import { boot, type Harness } from "./fixtures";

let h: Harness | undefined;
test.afterEach(async () => { await h?.stop(); h = undefined; });

test("the page shows the answer the reader built", async ({ page }) => {
  h = await boot();
  const answer = page.waitForResponse((r) => new URL(r.url()).pathname === "/api/tool-health");
  await page.goto(`${h.url}&page=toolhealth`);
  await page.evaluate(() => { location.hash = "#/toolhealth"; });
  expect((await answer).status()).toBe(200);
  await expect(page.locator(".th-at")).toContainText("Loaded at");
  await expect(page.locator("[data-load-error]")).toHaveCount(0);
});
