// The bar is the same with every tracker, and an old address of the Board opens Status.
import { test, expect } from "@playwright/test";
import { boot, type Harness, type TrackerKind } from "./fixtures";
import { eachAreaShowsOnlyItsLinks, railLabels } from "./nav-helper";

let h: Harness;
test.afterEach(async () => { await h?.stop(); });

for (const tracker of ["jira", "local", "github", "none"] as TrackerKind[]) {
  test(`with the ${tracker} tracker the bar names no Board, and the old Kanban address opens the Breakdown of Status`, async ({ page }) => {
    h = await boot({}, { tracker });
    await page.goto(h.url);
    await expect.poll(() => railLabels(page)).toEqual(["Status", "Configure", "Fleet", "Health", "Checks", "Judges", "Agent setup", "Docs"]);
    await eachAreaShowsOnlyItsLinks(page);
    await page.goto("about:blank");
    await page.goto(`${h.url}&page=kanban`);
    await expect(page.locator("#w21-status")).toHaveAttribute("data-view", "breakdown");
    await expect(page).toHaveURL(/#\/status\?(?:v=[^&]+&)?view=breakdown$/);
  });
}
