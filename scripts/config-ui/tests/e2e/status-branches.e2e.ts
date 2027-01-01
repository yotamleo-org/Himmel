// The list of waiting branches in a real browser, over a made-up store. E2E_SHOTS=<dir> also saves its pictures there.
import { test, expect } from "@playwright/test";
import { boot, type Harness } from "./fixtures";
import { execFileSync } from "node:child_process";
import { join } from "node:path";

const FIXTURE = join(__dirname, "../../../state/tests/branch-fixture.mjs");
let h: Harness;
test.afterEach(async () => { await h?.stop(); });

test("14521: Breakdown lists what waits, branches without an owner on top, the oldest first", async ({ page }) => {
  const problems: string[] = [];
  page.on("pageerror", (e) => problems.push(`pageerror: ${e.message}`));
  h = await boot({}, { seedState: (dir) => JSON.parse(execFileSync(process.execPath, [FIXTURE, dir], { encoding: "utf8" })).env });
  await page.setViewportSize({ width: 1440, height: 1100 });
  await page.goto(`${h.url}&page=status`);
  const list = page.getByRole("region", { name: "Which branches wait" });
  await expect(list.locator("h2")).toHaveText("10 branches wait, 8 with no owner. The longest wait is 12 days.");
  const names = () => list.locator("[data-branch]").evaluateAll((all) => all.map((r) => (r as HTMLElement).dataset.branch));
  expect((await names()).slice(0, 2)).toEqual(["docs/old-note", "feat/proj-3-repeat"]);
  const shot = async (name: string) => { if (process.env.E2E_SHOTS) await page.screenshot({ path: join(process.env.E2E_SHOTS, name), fullPage: true }); };
  await shot("status-branches-wide.png");
  await list.getByRole("button", { name: "Show all 8" }).click();
  expect((await names()).slice(-3)).toEqual(["feat/proj-11-speed", "proj-2-review", "feat/proj-1-month"]);
  await shot("status-branches-all.png");
  await page.setViewportSize({ width: 390, height: 900 });
  expect(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth)).toBe(true);
  await shot("status-branches-phone.png");
  expect(problems).toEqual([]);
});
