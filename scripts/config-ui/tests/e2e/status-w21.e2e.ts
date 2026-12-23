// Promise: the Status page keeps the sizes, fonts and colours of the w21 design, and never scrolls sideways.
// Station mode (W21_MOCKUP set) measures the design again and, with STATUS_LIVE_URL and W21_SHOTS, takes the ten picture pairs.
import { test, expect, type Page } from "@playwright/test";
import { createHash } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import { boot, type Harness } from "./fixtures";
import { measure } from "./w21-measure";

const { W21_MOCKUP, STATUS_LIVE_URL, W21_SHOTS, W21_WRITE_METRICS } = process.env;
const METRICS = join(__dirname, "../fixtures/w21-metrics.json");
const { model, closed, more } = JSON.parse(readFileSync(join(__dirname, "../fixtures/status-model.json"), "utf8"));

test.use({ trace: "off", video: "off", screenshot: "off" });
let h: Harness | undefined;
test.afterEach(async () => { await h?.stop(); h = undefined; });

async function open(page: Page) {
  h = await boot();
  await page.route((url) => url.pathname === "/api/status", (route) => {
    const q = new URL(route.request().url()).searchParams, part = q.get("part");
    return route.fulfill({ json: part === "chain" ? null : part === "closed" ? closed : part === "ticket" ? more[q.get("t") ?? ""] : part === "needs" ? { notes: model.notes, notReady: model.notReady, asks: model.asks, owed: model.owed } : model });
  });
  await page.goto(`${h.url}&page=status`);
}
const button = (page: Page, name: string) => page.locator(".seg button, .w21-seg button").filter({ hasText: new RegExp(`^${name}$`) }).first();

/** Lists each value that is off: numbers by more than 2 px, anything else by any difference. */
function off(want: unknown, got: unknown, at = "w21"): string[] {
  if (typeof want === "number" && typeof got === "number") return Math.abs(want - got) <= 2 ? [] : [`${at}: ${want} in the design, ${got} here`];
  if (want && got && typeof want === "object" && typeof got === "object") return [...new Set([...Object.keys(want), ...Object.keys(got)])].flatMap((k) => off((want as Record<string, unknown>)[k], (got as Record<string, unknown>)[k], `${at}.${k}`));
  return want === got ? [] : [`${at}: ${want} in the design, ${got} here`];
}

test("the page keeps the mock-up's sizes, fonts and step colours", async ({ page }) => {
  await open(page);
  expect(off(JSON.parse(readFileSync(METRICS, "utf8")), await measure(page))).toEqual([]);
  await button(page, "Breakdown").click();
  await page.locator(".w21-shb > i").first().waitFor({ state: "attached" });
  const steps = await page.evaluate(() => [...document.querySelectorAll(".w21-shb > i")].map((bar) => [getComputedStyle(bar).backgroundColor, getComputedStyle(bar.closest(".w21-sh")!.querySelector(".w21-sw")!).backgroundColor]));
  expect(steps.length).toBeGreaterThan(0);
  for (const [bar, mark] of steps) expect(bar, "a step's bar has the colour of its mark").toBe(mark);
});

test("no sideways scroll at 1440 and 390 px in any view", async ({ page }) => {
  await open(page);
  for (const width of [1440, 390]) {
    await page.setViewportSize({ width, height: 900 });
    for (const name of ["Breakdown", "Live", "Waves", "Workflow"]) {
      await button(page, name).click();
      await expect(button(page, name)).toHaveAttribute("aria-pressed", "true");
      const [content, room] = await page.evaluate(() => [document.documentElement.scrollWidth, document.documentElement.clientWidth]);
      expect(content, `${name} at ${width} px`).toBeLessThanOrEqual(room);
    }
  }
});

if (W21_MOCKUP) test("the design still measures what the committed numbers say", async ({ page }) => {
  await page.goto(pathToFileURL(W21_MOCKUP).href);
  const got = await measure(page);
  if (W21_WRITE_METRICS === "1") writeFileSync(METRICS, `${JSON.stringify(got, null, 2)}\n`);
  expect(got).toEqual(JSON.parse(readFileSync(METRICS, "utf8")));
});

if (W21_MOCKUP && STATUS_LIVE_URL && W21_SHOTS) test("ten pictures show the design on the left and the live page on the right", async ({ page: design, context }) => {
  test.setTimeout(180_000);
  const { origin } = new URL(STATUS_LIVE_URL), live = await context.newPage(), pair = await context.newPage();
  console.log(`live page: ${origin}`);
  await design.goto(pathToFileURL(W21_MOCKUP).href);
  await live.goto(STATUS_LIVE_URL.includes("page=") ? STATUS_LIVE_URL : `${STATUS_LIVE_URL}&page=status`).catch(() => { throw new Error(`${origin} did not open`); });
  const seen = new Set<string>();
  for (const width of [1440, 390]) {
    for (const p of [design, live]) await p.setViewportSize({ width, height: 1400 });
    await pair.setViewportSize({ width: width * 2 + 16, height: 1400 });
    for (const name of ["Breakdown", "Live", "Waves", "Workflow", "Ticket"]) {
      const shots: string[] = [];
      for (const p of [design, live]) {
        await button(p, name === "Ticket" ? "Waves" : name).click();
        if (name === "Ticket") await p.locator(".nd .ndt, .w21-nd .w21-ndt").first().click();
        if (name === "Workflow") await p.locator(".pele-node").first().waitFor();
        await p.waitForTimeout(600);
        shots.push((await p.screenshot({ animations: "disabled" })).toString("base64"));
      }
      await pair.setContent(`<style>body{margin:0;display:flex;gap:16px;background:#fff}</style>${shots.map((s) => `<img src="data:image/png;base64,${s}">`).join("")}`);
      const picture = await pair.screenshot({ path: join(W21_SHOTS, `${name.toLowerCase()}-${width}.png`) });
      seen.add(createHash("sha256").update(picture).digest("hex"));
    }
  }
  expect(seen.size).toBe(10);
});
