// the Fleet page is the one Chief board. Its heading and rail label read "Chief board" and its visible text
// never says "console", even with an orphan row on screen (an orphan's reason names the missing chief edge).
// Needs agui-web/dist (`cd scripts/config-ui/agui-web && bun install && bun run build`); skipped, loudly, when absent.
import { test, expect } from "@playwright/test";
import { aguiBuilt, bootAgui, type AguiHarness } from "./agui-fixtures";
import { FLEET } from "../agui-fleet-fixture";

let h: AguiHarness;
test.afterEach(async () => { await h?.stop(); });

test("with an orphan row on screen the heading and rail label read Chief board and no text says console", async ({ page }) => {
  test.skip(!aguiBuilt(), "agui-web/dist is not built: cd scripts/config-ui/agui-web && bun install && bun run build");
  h = await bootAgui("", { fleet: true });
  await page.route("**/api/agui/fleet", async (route) => {
    const response = await route.fetch();
    const body = await response.json();
    Object.assign(body.sessions.find((r: any) => r.name === FLEET.worker.name), { console: null, parent: null });
    await route.fulfill({ response, json: body });
  });
  await page.goto(h.url);
  const orphans = page.locator("#fleet-sec-orphans");
  await expect(orphans.getByRole("list", { name: "Orphan sessions" })).toContainText("no chief edge");
  await expect(page.locator("header.top .run")).toHaveText("Chief board");
  await expect(page.locator("nav.pages a[aria-current=page]")).toHaveText("Chief board");
  await expect(page.getByRole("main", { name: "Chief board" })).toBeVisible();
  const visible = await page.locator("body").innerText();
  expect(visible).not.toMatch(/console/i);
});
