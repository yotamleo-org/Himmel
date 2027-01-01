// The top bar keeps the page links in three areas and hides the links of the closed ones, so a test opens the area first.
// Works on both documents, / and /agui/. The colour helpers read tokens.css, so no test repeats a colour value.
import { expect, type Page } from "@playwright/test";
import { readFileSync } from "node:fs";
import { join } from "node:path";

/** The page links in order, without the count a link may carry and without the pages that need a local layer. */
export const railLabels = async (page: Page) => (await page.locator("nav.pages a").evaluateAll((as) =>
  as.map((a) => [...a.childNodes].filter((n) => !(n instanceof Element && n.matches(".sh-badge"))).map((n) => n.textContent).join(""))))
  .filter((l) => !["Tool health", "Cost"].includes(l));

const link = (page: Page, id: string) => page.locator(`#pages a[data-page="${id}"]`);

export async function openArea(page: Page, area: string) {
  await page.locator(`#pages [data-open-area="${area}"]`).click();
  await expect(page.locator(`#pages [data-open-area="${area}"]`)).toHaveAttribute("aria-current", "true");
}

export async function openPage(page: Page, id: string) {
  const area = await link(page, id).getAttribute("data-area");
  // The only page of an area has no link of its own: the area button opens it.
  if (area && await page.locator(`#pages a[data-area="${area}"]`).count() === 1) return openArea(page, area);
  if (area && await page.locator(`#pages [data-open-area="${area}"]`).getAttribute("aria-current") !== "true") await openArea(page, area);
  await link(page, id).click();
}

export const AREAS = ["status", "configuration", "telemetry"];

export async function pagesByArea(page: Page): Promise<Record<string, string[]>> {
  const all = await page.locator("#pages a[data-area]").evaluateAll((as) => as.map((a) => [a.getAttribute("data-area")!, a.getAttribute("data-page")!]));
  return Object.fromEntries(AREAS.map((area) => [area, all.filter(([a]) => a === area).map(([, id]) => id)]));
}

export async function eachAreaShowsOnlyItsLinks(page: Page) {
  for (const area of AREAS) {
    await openArea(page, area);
    await expect(async () => {
      const mine = (await pagesByArea(page))[area];
      expect(mine.length, `${area} holds a page`).toBeGreaterThan(0);
      expect(await page.locator("#pages a[data-area]:visible").evaluateAll((as) => as.map((a) => a.getAttribute("data-page")))).toEqual(mine.length > 1 ? mine : []);
    }).toPass({ timeout: 10_000 });
  }
}

const TOKENS = readFileSync(join(__dirname, "../../public/tokens.css"), "utf8");

export function tokenValue(name: string): string {
  const m = new RegExp(`(?:^|[\\s;{])${name}:\\s*(#[0-9a-fA-F]+);`).exec(TOKENS);
  if (!m) throw new Error(`tokens.css has no colour ${name}`);
  return m[1].toLowerCase();
}

export const computedToken = (page: Page, name: string) =>
  page.evaluate((n) => getComputedStyle(document.documentElement).getPropertyValue(n).trim().toLowerCase(), name);
