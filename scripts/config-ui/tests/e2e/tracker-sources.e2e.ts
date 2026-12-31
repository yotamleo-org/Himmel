// trackerSources() per source: the rail offers the Board (it replaced Roadmap and Kanban) only when the UI can read a tracker.
// Jira only, local only (an empty store: nothing to read), GitHub only, none (listed, so both pages can say no tracker is
// configured); a direct landing on the old Kanban route (it lands on the Board) with TRACKER=none says so in plain words.
import { test, expect, type Page } from "@playwright/test";
import { boot, type Harness, type TrackerKind } from "./fixtures";
import { eachAreaShowsOnlyItsLinks, railLabels } from "./nav-helper";

let h: Harness;
test.afterEach(async () => { await h?.stop(); });

const RAIL = (tracker: TrackerKind) => tracker === "local"
  ? ["Status", "Configure", "Judges", "Morning report", "Fleet", "Health", "Agent setup", "Docs"]
  : ["Status", "Configure", "Board", "Judges", "Morning report", "Fleet", "Health", "Agent setup", "Docs"];
const TITLE_RAIL = (tracker: TrackerKind) => tracker === "local"
  ? ["Configure", "Shift", "Morning report", "Fleet", "Health", "Agent setup", "Docs"]
  : ["Configure", "Board", "Judges", "Shift", "Morning report", "Fleet", "Health", "Agent setup", "Docs"];

async function open(page: Page, tracker: TrackerKind, landing = "") {
  h = await boot({}, { tracker });
  await page.goto(landing ? `${h.url}&page=${landing}` : h.url);
  await page.locator("nav.pages").waitFor();
}

for (const tracker of ["jira", "local", "github", "none"] as TrackerKind[]) {
  const railInRegisteredTitle = TITLE_RAIL(tracker).join(", ");
  test(`rail with the ${tracker} tracker: ${railInRegisteredTitle}`, async ({ page }) => {
    await open(page, tracker);
    await expect.poll(() => railLabels(page)).toEqual(RAIL(tracker));
    await eachAreaShowsOnlyItsLinks(page);
  });
}

test("TRACKER=none: a direct landing on Kanban shows the plain-words no-tracker state, not an empty board", async ({ page }) => {
  await open(page, "none", "kanban");
  await expect(page.locator(".nodata")).toContainText("No tracker is configured (TRACKER=none)");
  await expect(page.locator(".rm-board")).toHaveCount(0);
});

test("github tracker: Kanban shows the issue cards read-only", async ({ page }) => {
  await open(page, "github", "kanban");
  await expect(page.locator(".rm-card", { hasText: "#21" })).toBeVisible();
  await expect(page.locator("#rm-lanes")).toContainText("read-only");
  await expect(page.locator(".rm-card[draggable]")).toHaveCount(0);
});
