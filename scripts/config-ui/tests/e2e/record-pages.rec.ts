// record-pages.sh runs it.
import { test } from "@playwright/test";
import { execFileSync } from "node:child_process";
import { join } from "node:path";
import { boot } from "./fixtures";

const FIXTURE = join(__dirname, "../../../state/tests/status-fixture.mjs");
const SIZES = { wide: { width: 1280, height: 900 }, phone: { width: 390, height: 844 } };

test.use({ launchOptions: { executablePath: process.env.CHROMIUM }, colorScheme: "dark" });

test("pictures of the named pages", async ({ page }) => {
  const h = await boot({}, { jiraCopy: true, seedState: (dir) => JSON.parse(execFileSync(process.execPath, [FIXTURE, dir, "top"], { encoding: "utf8" })).env });
  try {
    await page.goto(h.url);
    for (const address of process.env.RECORD_PAGES!.split("\n")) {
      for (const [size, viewport] of Object.entries(SIZES)) {
        await page.setViewportSize(viewport);
        await page.evaluate((to) => { location.hash = `#/${to}`; }, address);
        await page.waitForLoadState("networkidle");
        await page.waitForTimeout(1_000);
        await page.screenshot({ path: join(process.env.BEFORE_AFTER_OUT!, `${address.replace(/[^A-Za-z0-9]+/g, "-")}-${size}.png`), fullPage: true });
      }
    }
  } finally {
    await h.stop();
  }
});
