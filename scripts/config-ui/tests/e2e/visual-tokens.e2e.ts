// Every colour the built pages paint comes from tokens.css. The static drift test
// (design-layer.test.ts) reads the CSS text; this one reads what the browser computed on every element of every
// config-ui page, light and dark, so a colour that slips in by any route (inline style, a page module, a UA default
// left unstyled) fails here. A colour passes when it is a token value, or a mix of two token values (color-mix).
// RED control: E2E_BREAK=colour plants one off-token colour on each page, and the suite must fail.
import { test, expect, type Page } from "@playwright/test";
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { boot, type Harness } from "./fixtures";

type RGB = [number, number, number];
const TOKENS: RGB[] = [...readFileSync(join(__dirname, "../../public/tokens.css"), "utf8").matchAll(/#([0-9a-f]{6})\b/gi)]
  .map((m) => [0, 2, 4].map((i) => parseInt(m[1].slice(i, i + 2), 16)) as RGB);
const PAGES = ["shift", "health", "toolhealth", "config", "board", "workflow"];
const HEAD = "#main h1, #h-configure";
const shot = async (page: Page, name: string) => { const d = process.env.E2E_SHOTS; if (d) { mkdirSync(d, { recursive: true }); await page.screenshot({ path: join(d, `${name}.png`), fullPage: true, animations: "disabled" }); } };
const plant = (page: Page) => page.evaluate(() => document.body.style.setProperty("background-color", "#ff00aa"));
async function show(page: Page, id: string) {
  await page.evaluate((r) => { location.hash = r; }, `#/${id}`);
  await page.locator(`#pages a[aria-current="page"][href$="#/${id}"]`).waitFor();
  await page.locator(HEAD).first().waitFor();
  await page.waitForLoadState("networkidle");
}

const near = (a: number, b: number) => Math.abs(a - b) <= 2;
const isToken = (c: RGB) => TOKENS.some((t) => t.every((v, i) => near(v, c[i])));
function isMix(c: RGB) {
  for (const a of TOKENS) for (const b of TOKENS) {
    const d = a.map((v, i) => v - b[i]), dd = d.reduce((s, v) => s + v * v, 0);
    if (!dd) continue;
    const t = Math.min(1, Math.max(0, d.reduce((s, v, i) => s + v * (c[i] - b[i]), 0) / dd));
    if (c.every((v, i) => near(v, b[i] + t * d[i]))) return true;
  }
  return false;
}

async function paintedColours(page: Page) {
  return page.evaluate(() => {
    const parse = (v: string): number[] | null => {
      let m = /^rgba?\(([\d.]+),\s*([\d.]+),\s*([\d.]+)(?:,\s*([\d.]+))?\)$/.exec(v);
      if (m) return m[4] !== undefined && +m[4] === 0 ? null : [+m[1], +m[2], +m[3]];
      m = /^color\(srgb ([\d.]+) ([\d.]+) ([\d.]+)(?: \/ ([\d.]+))?\)$/.exec(v);
      if (m) return m[4] !== undefined && +m[4] === 0 ? null : [+m[1] * 255, +m[2] * 255, +m[3] * 255];
      return v === "none" || v === "transparent" ? null : [-1, -1, -1];
    };
    const where = (e: Element) => e.tagName.toLowerCase() + (e.id ? `#${e.id}` : "") + (e.classList.length ? `.${[...e.classList].join(".")}` : "");
    const out: [string, string, string, number, number, number][] = [];
    for (const e of document.querySelectorAll("body, body *")) {
      if (!(e as HTMLElement).getClientRects().length) continue;
      const s = getComputedStyle(e);
      if (s.visibility === "hidden") continue;
      const props = ["color", "background-color"];
      for (const side of ["top", "right", "bottom", "left"]) if (s.getPropertyValue(`border-${side}-style`) !== "none" && parseFloat(s.getPropertyValue(`border-${side}-width`)) > 0) props.push(`border-${side}-color`);
      if (s.outlineStyle !== "none" && parseFloat(s.outlineWidth) > 0) props.push("outline-color");
      if (e instanceof SVGElement) props.push("fill", "stroke");
      for (const p of props) {
        const v = s.getPropertyValue(p), c = parse(v);
        if (c) out.push([where(e), p, v, c[0], c[1], c[2]]);
      }
    }
    return out;
  });
}

async function offTokens(page: Page) {
  const seen = new Set<string>();
  return (await paintedColours(page)).filter(([w, p, v, r, g, b]) => {
    const key = `${w} ${p} ${v}`;
    if (seen.has(key)) return false;
    seen.add(key);
    return !isToken([r, g, b]) && !isMix([r, g, b]);
  }).map(([w, p, v]) => `${w} ${p}: ${v}`);
}

function seedRun(h: Harness) {
  const day = 86_400_000, today = Math.floor(Date.now() / day) * day;
  mkdirSync(join(h.home, ".himmel", "state"), { recursive: true });
  writeFileSync(join(h.home, ".himmel", "state", "status-events.jsonl"), [0, 1, 2].flatMap((i) => [["live", 0], ["pr-open", 20 + i * 100], ["ci-start", 225], ["merge", 300], ["wrapped", 310]]
    .map(([event, min]) => JSON.stringify({ ts: new Date(today - (i + 1) * day + 8 * 3600_000 + Number(min) * 60_000).toISOString(), event, key: `HIMMEL-${i + 1}`, pr: String(i + 1) }))).join("\n") + "\n");
}

let h: Harness;
test.afterEach(async () => { await h?.stop(); });

for (const scheme of ["light", "dark"] as const) {
  test(`every config-ui page paints only token colours (${scheme})`, async ({ browser }) => {
    h = await boot();
    seedRun(h);
    const ctx = await browser.newContext({ colorScheme: scheme, viewport: { width: 1280, height: 900 } });
    if (scheme === "light") await ctx.addInitScript(() => { localStorage.setItem("himmel-theme", "light"); });
    const page = await ctx.newPage();
    const bad: string[] = [];
    await page.goto(`${h.url}&page=${PAGES[0]}`);
    await show(page, PAGES[0]);
    if (scheme === "light") {
      await expect.poll(() => page.evaluate(() => document.documentElement.dataset.theme ?? "")).toBe("light");
      expect(await page.evaluate(() => getComputedStyle(document.body).backgroundColor)).toBe("rgb(243, 246, 248)");
    } else {
      expect(await page.evaluate(() => document.documentElement.dataset.theme ?? "")).toBe("");
      expect(await page.evaluate(() => getComputedStyle(document.body).backgroundColor)).toBe("rgb(10, 13, 18)");
    }
    for (const id of PAGES) {
      await show(page, id);
      if (id === "health") await page.locator("#trends .nodata a").waitFor();
      if (id === "toolhealth") await page.getByText("Loading recorded observations").first().waitFor({ state: "detached" });
      if (id === "board") for (const s of [".fields input[type=search]", "select.rm-theme"]) await page.locator(s).first().waitFor();
      await shot(page, `tokens-${id}-${scheme}`);
      if (process.env.E2E_BREAK === "colour") await plant(page);
      for (const o of await offTokens(page)) bad.push(`${id}: ${o}`);
    }
    await page.evaluate(() => { location.hash = "#/workflow/eval"; });
    await page.locator("nav.wf-tabs a[aria-current='page'][href$='#/workflow/eval']").waitFor();
    await page.locator("svg.wf-trend").first().waitFor();
    expect(await page.locator("rect.wf-bar").count(), "bar chart rects on the Eval tab").toBeGreaterThan(0);
    expect(await page.locator("rect.wf-bar.wf-hi").count(), "slow-tail bars on the Eval tab").toBeGreaterThan(0);
    if (process.env.E2E_BREAK === "colour") await page.evaluate(() => (document.querySelector("rect.wf-bar") as SVGElement).style.setProperty("fill", "#ff00aa"));
    for (const o of await offTokens(page)) bad.push(`workflow/eval: ${o}`);
    await ctx.close();
    if (process.env.E2E_BREAK === "colour") expect(bad, "the Eval tab scan reported the planted bar fill").toContain("workflow/eval: rect.wf-bar fill: rgb(255, 0, 170)");
    expect(bad, "colours outside tokens.css").toEqual([]);
  });
}

test("a colour planted on a chart bar is reported", async ({ page }) => {
  h = await boot();
  seedRun(h);
  await page.goto(`${h.url}&page=workflow`);
  await show(page, "workflow");
  await page.evaluate(() => { location.hash = "#/workflow/eval"; });
  await page.locator("rect.wf-bar.wf-hi").first().waitFor();
  await page.evaluate(() => (document.querySelector("rect.wf-bar") as SVGElement).style.setProperty("fill", "#ff00aa"));
  expect((await offTokens(page)).some((o) => o.startsWith("rect.wf-bar fill: rgb(255, 0, 170)"))).toBe(true);
});

test("a colour planted outside tokens.css is reported", async ({ page }) => {
  h = await boot();
  await page.goto(`${h.url}&page=health`);
  await show(page, "health");
  await plant(page);
  expect(await offTokens(page)).toContainEqual("body background-color: rgb(255, 0, 170)");
});
