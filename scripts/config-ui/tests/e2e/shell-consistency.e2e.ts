// Every UI page keeps one top bar and one identity header, and a Fleet chief page links back to Fleet.
import { test, expect, type Page } from "@playwright/test";
import { execFileSync } from "node:child_process";
import { mkdirSync, readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { aguiBuilt, bootAgui, type AguiHarness } from "./agui-fixtures";
import { buildFeed, HIMMEL_ID } from "./fixtures";
import { AREAS, openArea, openPage, pagesByArea } from "./nav-helper";

let h: AguiHarness;
test.afterEach(async () => {
  await h?.stop();
  delete process.env.E2E_FEED_DELAY_MS;
});

type Shell = { pages: { page: string | null; text: string; external: boolean }[]; current: string | null; rail: Box; pagesBox: Box };
type Box = { x: number; y: number; width: number; height: number };

const readShell = (page: Page): Promise<Shell> => page.evaluate(() => {
  const box = (el: Element | null): Box => { const r = el!.getBoundingClientRect(); return { x: r.x, y: r.y + scrollY, width: r.width, height: r.height }; };
  const links = [...document.querySelectorAll("header.w21-top nav.pages a")];
  return {
    pages: links.map((a) => ({ page: a.getAttribute("data-page"), text: [...a.childNodes].filter((n) => n.nodeType === 3).map((n) => n.textContent).join("").trim(), external: a.getAttribute("target") === "_blank" })),
    current: links.find((a) => a.getAttribute("aria-current") === "page")?.getAttribute("data-page") ?? null,
    rail: box(document.querySelector("header.w21-top")), pagesBox: box(document.querySelector("header.w21-top .w21-links")),
  };
});

test("Shift, Morning report, Fleet, a chief page and Health draw one rail and one identity header, and the chief page links back", async ({ page }) => {
  expect(aguiBuilt(), "agui-web/dist is not built: cd scripts/config-ui/agui-web && bun install && bun run build").toBe(true);
  h = await bootAgui("", { fleet: true });
  const { origin, hash } = new URL(h.url);
  const token = new URLSearchParams(hash.slice(1)).get("t")!;
  const shot = async (name: string) => { const d = process.env.E2E_SHOTS; if (d) { mkdirSync(d, { recursive: true }); await page.screenshot({ path: join(d, `shell-${name}.png`), fullPage: true, animations: "disabled" }); } };

  const seen: Record<string, Shell> = {};
  const identity = async (name: string, current: string) => {
    await expect(page.locator("header.w21-top nav.pages a[aria-current=page]"), `${name}: the rail marks ${current}`).toHaveAttribute("data-page", current);
    await expect(page.locator("header.w21-top #top .ver"), `${name}: the version line`).toHaveText(`himmel ${HIMMEL_ID.version} · ${HIMMEL_ID.describe}`);
    await expect(page.locator("header.w21-top #top summary"), `${name}: Build details`).toHaveText("Build details");
    await expect(page.locator("header.w21-top #where"), `${name}: the scope line`).toHaveText(`${new URL(origin).host} · user scope`);
    seen[name] = await readShell(page);
    await shot(name);
  };

  await page.goto(`${origin}/#t=${token}&page=shift`);
  await identity("status", "status");
  await page.goto("about:blank");
  await page.goto(`${origin}/#t=${token}&page=report`);
  await identity("report-redirect", "status");
  await openPage(page, "fleet");
  await expect(page.locator("main.fleet")).toBeVisible();
  await identity("fleet", "fleet");
  await page.locator("a.chief-page").first().click();
  await expect(page).toHaveURL(/console=/);
  const back = page.getByRole("link", { name: /back to fleet/i });
  await expect(back, "a chief page has a back control").toBeVisible();
  await identity("chief", "fleet");
  await back.click();
  await expect(page).not.toHaveURL(/console=/);
  await expect(page.locator("main.fleet")).toBeVisible();
  await page.goBack();
  await expect(page).toHaveURL(/console=/);
  await page.goBack();
  await expect(page).not.toHaveURL(/console=/);
  await page.goForward();
  await expect(page).toHaveURL(/console=/);

  await openPage(page, "health");
  await identity("health", "health");

  const first = seen.status;
  for (const name of ["report-redirect", "fleet", "chief", "health"]) {
    const s = seen[name];
    expect(s.pages, `${name}: the rail entries`).toEqual(first.pages);
    expect(s.rail, `${name}: the rail box`).toEqual(first.rail);
    expect(s.pagesBox, `${name}: the page list position`).toEqual(first.pagesBox);
  }
});

const aguiOnly = async (feed: object | null) => {
  h = await bootAgui("", { fleet: true, feed });
  return h.url;
};
const RAIL = ["fleet", "health", "docs"];

test("a failed report still draws the AG-UI rail and an identity header with no data", async ({ page }) => {
  expect(aguiBuilt(), "agui-web/dist is not built").toBe(true);
  process.env.E2E_FEED_DELAY_MS = "1500";
  let feedAsks = 0;
  page.on("request", (r) => { if (new URL(r.url()).pathname === "/api/feed") feedAsks++; });
  await page.goto(await aguiOnly(null));
  await expect(page.locator("header.w21-top #top .ver")).toHaveText("version unknown (feed has no himmel identity)", { timeout: 20_000 });
  await expect(page.locator("header.w21-top #where")).toHaveText(`${new URL(h.url).host} · ? scope`);
  expect((await readShell(page)).pages.map((p) => p.page)).toEqual(expect.arrayContaining(RAIL));
  const asks = feedAsks;
  await page.waitForTimeout(3_000);
  expect(feedAsks, "the page stops asking once the report failed").toBe(asks);
});

test("a report with no himmel identity still draws the AG-UI rail, the unknown-version header and the scope line", async ({ page }) => {
  expect(aguiBuilt(), "agui-web/dist is not built").toBe(true);
  await page.goto(await aguiOnly(buildFeed({ noIdentity: true })));
  await expect(page.locator("header.w21-top #top .ver")).toHaveText("version unknown (feed has no himmel identity)");
  await expect(page.locator("header.w21-top #where")).toHaveText(`${new URL(h.url).host} · user scope`);
  expect((await readShell(page)).pages.map((p) => p.page)).toEqual(expect.arrayContaining(RAIL));
});

const STUB = join(__dirname, "e2e-stub.js");
const probes = () => execFileSync("ps", ["-eo", "args"], { encoding: "utf8", maxBuffer: 2 ** 26 }).split("\n").filter((l) => /^node\b/.test(l) && l.includes(`${STUB} report`)).length;

test("the config chief and the AG-UI page opened together share one report probe, and a reload inside the cache starts none", async ({ page, context }) => {
  expect(aguiBuilt(), "agui-web/dist is not built").toBe(true);
  process.env.E2E_FEED_DELAY_MS = "3000";
  const agui = await aguiOnly(buildFeed());
  const { origin, hash } = new URL(agui);
  const token = new URLSearchParams(hash.slice(1)).get("t")!;
  const ver = `himmel ${HIMMEL_ID.version} · ${HIMMEL_ID.describe}`;
  let peak = 0;
  const sampler = setInterval(() => { peak = Math.max(peak, probes()); }, 100); // t13b-ok: a test sampler, cleared in the finally below
  try {
    const other = await context.newPage();
    await Promise.all([page.goto(`${origin}/#t=${token}&page=config`), other.goto(agui)]);
    await expect(other.locator("header.w21-top #top .ver")).toHaveText(ver, { timeout: 20_000 });
    await expect(page.locator("header.w21-top #top .ver")).toHaveText(ver, { timeout: 20_000 });
    expect(peak, "the held report was seen running, once").toBe(1);
    peak = 0;
    await other.reload();
    await expect(other.locator("header.w21-top #top .ver")).toHaveText(ver);
    await other.waitForTimeout(1_500);
    expect(peak, "a reload inside the cache starts no probe").toBe(0);
  } finally { clearInterval(sampler); }
});

const bootBoth = async () => {
  expect(aguiBuilt(), "agui-web/dist is not built").toBe(true);
  h = await bootAgui("", { fleet: true });
  const { origin, hash } = new URL(h.url);
  return { console: `${origin}/${hash}&page=health`, agui: h.url };
};

test("three areas hold every page, and each opens its first one", async ({ page }) => {
  const at = await bootBoth();
  for (const url of [at.console, at.agui]) {
    await page.goto("about:blank");
    await page.goto(url);
    await expect(page.locator("#pages [data-open-area]")).toHaveText(["Status", "Configuration", "Telemetry"]);
    for (const id of ["status", "fleet"]) await expect(page.locator(`#pages a[data-page="${id}"]`)).toHaveCount(1);
    const pages = await pagesByArea(page);
    expect(pages.status).toEqual(["status"]);
    expect(pages.configuration).toEqual(["config", "checks", "agentsetup"]);
    expect(pages.telemetry).toEqual(expect.arrayContaining(["fleet", "health", "judges"]));
    const every = await page.locator("#pages a[data-page]").evaluateAll((as) => as.map((a) => a.getAttribute("data-page")));
    expect(Object.values(pages).flat().sort()).toEqual(every.filter((id) => id !== "docs").sort());
    for (const area of AREAS) {
      await openArea(page, area);
      await expect(page.locator("#pages a[aria-current=page]")).toHaveAttribute("data-page", pages[area][0]);
    }
  }
});

const ready = (id: string) => ({ id, key: "ACME-1", text: `ask ${id}`, due: "2030-01-01", todo: "Send the message", why: "Only your own account can do it.", covers: [], also: [] });
const answer = (...ids: string[]) => ({ asks: ids.map(ready), notReady: [], notes: [], owed: { state: "ok" } });
async function serveNeeds(page: Page, ids: string[]) {
  const served = { ids, reads: 0 };
  await page.context().route((u) => u.pathname === "/api/status" && u.searchParams.get("part") === "needs", (route) => {
    served.reads++;
    return route.fulfill({ json: answer(...served.ids) });
  });
  return served;
}
const bell = (page: Page) => page.locator("#w21-bell b");

for (const at of ["console", "agui"] as const) {
  test(`the bell on another page follows a change without a reload (${at === "console" ? "/" : "/agui/"})`, async ({ page }) => {
    const urls = await bootBoth();
    const served = await serveNeeds(page, ["a", "b"]);
    await page.clock.install();
    let loads = 0;
    page.on("load", () => { loads++; });
    await page.goto(urls[at]);
    await expect(bell(page)).toHaveText("2");
    await expect(page.locator("#w21-needs b")).toHaveText("2");
    const reads = served.reads;
    served.ids = ["a", "b", "c"];
    await page.clock.runFor(59_000);
    expect(served.reads, "no read before the minute is over").toBe(reads);
    await expect(bell(page)).toHaveText("2");
    await page.clock.runFor(2_000);
    await expect(bell(page)).toHaveText("3");
    expect(served.reads).toBe(reads + 1);
    expect(loads, "the page was loaded once").toBe(1);
  });
}

test("the bell shows the same count on / and /agui/", async ({ page, context }) => {
  const urls = await bootBoth();
  await serveNeeds(page, ["a", "b", "c"]);
  const other = await context.newPage();
  await Promise.all([page.goto(urls.console), other.goto(urls.agui)]);
  await expect(bell(page)).toHaveText("3");
  await expect(bell(other)).toHaveText("3");
  await expect(other.locator("#w21-needs b")).toHaveText("3");
});

test("an answer for the old token never reaches the bar of the new one", async ({ page }) => {
  const { agui } = await bootBoth();
  const old = new URLSearchParams(new URL(agui).hash.slice(1)).get("t")!, fresh = "f".repeat(64);
  await page.addInitScript(() => {
    const json = Response.prototype.json;
    Response.prototype.json = async function () {
      const body = await json.call(this);
      if (body?.asks?.length === 3)setTimeout(() => { document.documentElement.dataset.lateRead = "yes"; });
      return body;
    };
  });
  let release = () => {}, asked = 0;
  const held = new Promise<void>((done) => { release = done; });
  await page.route((u) => u.pathname === "/api/status" && u.searchParams.get("part") === "needs", async (route) => {
    const late = route.request().headers()["x-himmel-token"] === old;
    if (late) { asked++; await held; }
    await route.fulfill({ json: late ? answer("a", "b", "c") : answer("a") });
  });
  await page.goto(agui);
  await expect.poll(() => asked, "the old token's request is on its way").toBeGreaterThan(0);
  await page.evaluate((t) => { location.hash = `t=${t}`; }, fresh);
  await expect(bell(page)).toHaveText("1");
  release();
  await expect(page.locator("html")).toHaveAttribute("data-late-read", "yes");
  await expect(bell(page)).toHaveText("1");
  await expect(page.locator("#w21-needs")).toHaveAttribute("href", "/#/status?view=needs");
});

test("the AG-UI page shows the logo before it has a token", async ({ page }) => {
  const { agui } = await bootBoth();
  await page.goto(agui.split("#")[0]);
  await expect(page.locator(".w21-hint")).toBeVisible();
  for (const id of ["emblem", "wordmark"]) {
    await expect(page.locator(`#w21-icons symbol#${id}`)).toHaveCount(1);
    await expect(page.locator(`header.w21-top .brand use[href="#${id}"]`)).toHaveCount(1);
  }
});

test("the built AG-UI page loads its fonts with no policy violation", async ({ page }) => {
  await page.addInitScript(() => {
    const w = window as unknown as { __csp: string[] };
    w.__csp = [];
    document.addEventListener("securitypolicyviolation", (e) => w.__csp.push(`${e.violatedDirective} ${e.blockedURI}`));
  });
  const { agui } = await bootBoth();
  await page.goto(agui);
  await expect(page.locator("header.w21-top #top .ver")).toHaveText(`himmel ${HIMMEL_ID.version} · ${HIMMEL_ID.describe}`);
  await expect.poll(() => page.evaluate(() => [...document.fonts].filter((f) => f.status === "loaded").map((f) => f.family.replace(/"/g, "")))).toEqual(expect.arrayContaining(["Familjen Grotesk", "Himmel Mono"]));
  expect(await page.evaluate(() => (window as unknown as { __csp: string[] }).__csp)).toEqual([]);
  const dist = join(__dirname, "../../agui-web/dist");
  const linked = [...readFileSync(join(dist, "index.html"), "utf8").matchAll(/href="[^"]*?([\w.-]+\.css)"/g)].map((m) => m[1]);
  expect(linked.length, "the built page links a style sheet").toBeGreaterThan(0);
  const sheets = readdirSync(dist, { recursive: true, encoding: "utf8" }).filter((f) => linked.some((name) => f.endsWith(name)));
  expect(sheets).toHaveLength(linked.length);
  for (const sheet of sheets) {
    const css = readFileSync(join(dist, sheet), "utf8");
    expect(css, sheet).toContain("/fonts/");
    expect(css, sheet).not.toMatch(/url\(\s*["']?data:/i);
  }
});

test("the bar stands on the lines of the page, and a second row is there only for an area with more than one page", async ({ page }) => {
  h = await bootAgui("", { fleet: true });
  const home = h.url.replace("/agui/", "/").replace(/&.*$/, "");
  const left = (selector: string) => page.locator(selector).first().evaluate((el) => { const r = document.createRange(); r.selectNodeContents(el); return Math.round(r.getBoundingClientRect().left); });
  for (const [width, edge, second] of [[1440, 32, 384], [1920, 48, 496]]) {
    await page.setViewportSize({ width, height: 900 });
    await page.goto("about:blank");
    await page.goto(`${home}&page=status`);
    await expect(page.locator("#w21-status")).toHaveAttribute("data-ready", "true");
    await expect.poll(() => left("#w21-status h1"), `${width}: the page begins at the edge`).toBe(edge);
    await expect.poll(() => left(".w21-area"), `${width}: the areas begin at the second column`).toBe(second);
    await expect(page.locator(".w21-links"), `${width}: Status has one page`).toBeHidden();
    await openPage(page, "health");
    await expect(page.locator(".w21-links"), `${width}: Telemetry has more`).toBeVisible();
    await expect.poll(() => left("main h1:visible"), `${width}: Health begins at the edge too`).toBe(edge);
    expect(await page.evaluate(() => document.documentElement.scrollWidth - innerWidth)).toBe(0);
    await openPage(page, "fleet");
    for (const part of ["header.top:not(.w21-top)", "main.fleet"]) await expect.poll(() => left(part), `${width}: Fleet, ${part} begins at the edge too`).toBe(edge);
  }
});
