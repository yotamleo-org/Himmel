// Promise: Live, Waves and Workflow draw one model as the design does, in a real browser and under the console's own policy.
// It opens the real Status page. With W21_HOST=1 a bare host page mounts the views instead, so the three files can be checked alone.
import { test, expect, type Locator, type Page } from "@playwright/test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { boot, type Harness } from "./fixtures";

const HOST = process.env.W21_HOST === "1";
const { model, closed, more } = JSON.parse(readFileSync(join(__dirname, "../fixtures/status-model.json"), "utf8"));

const HOST_JS = `
import { live } from "/status-live.js";
import { waves } from "/status-waves.js";
import { workflow } from "/status-workflow.js";
const get = async (path) => (await fetch(path)).json();
const model = { ...(await get("/api/status")), closed: (await get("/api/status?part=closed")).tickets, chain: await get("/chain-w21.json") };
const views = { live, waves, workflow };
let ui = { view: "live" };
const go = (patch) => { ui = { ...ui, ...patch }; draw(); };
const draw = () => {
  const host = document.querySelector("#host");
  host.dataset.ui = JSON.stringify(ui);
  if (views[ui.view]) host.replaceChildren(views[ui.view](model, ui, go));
};
for (const b of document.querySelectorAll("nav button")) b.onclick = () => go({ view: b.textContent.toLowerCase() });
draw();`;
const HOST_HTML = `<!doctype html><meta name="viewport" content="width=device-width,initial-scale=1"><title>host</title>
${["theme", "app", "status", "status-flow"].map((f) => `<link rel="stylesheet" href="/${f}.css">`).join("")}
<nav><button>Live</button><button>Waves</button><button>Workflow</button></nav><div id="host"></div><script type="module" src="/w21-host.js"></script>`;

let h: Harness, problems: string[] = [];
test.afterEach(async () => { await h?.stop(); });

async function open(page: Page, view: "Live" | "Waves" | "Workflow", data = model) {
  problems = [];
  page.on("console", (m) => { if (m.type() === "error") problems.push(`console: ${m.text()}`); });
  page.on("pageerror", (e) => problems.push(`pageerror: ${e.message}`));
  h = await boot();
  const { origin } = new URL(h.url);
  await page.route((url) => url.pathname === "/api/status", (route) => {
    const q = new URL(route.request().url()).searchParams, part = q.get("part");
    return route.fulfill({ json: part === "closed" ? closed : part === "ticket" ? more[q.get("t") ?? ""] : part === "needs" ? { notes: model.notes, notReady: model.notReady, asks: model.asks, owed: model.owed } : data });
  });
  if (HOST) {
    const policy = (await page.request.get(`${origin}/`)).headers()["content-security-policy"];
    const send = (path: string, contentType: string, body: string) => page.route(`${origin}${path}`, (route) => route.fulfill({ body, contentType, headers: { "content-security-policy": policy } }));
    await send("/w21-host", "text/html", HOST_HTML);
    await send("/w21-host.js", "application/javascript", HOST_JS);
  }
  await page.setViewportSize({ width: 1440, height: 900 });
  await page.goto(HOST ? `${origin}/w21-host` : `${h.url}&page=status`);
  await page.getByRole("button", { name: view, exact: true }).click();
}
async function box(of: Locator) {
  let seen: Awaited<ReturnType<Locator["boundingBox"]>> = null;
  await expect.poll(async () => (seen = await of.boundingBox())).not.toBeNull();
  return seen!;
}
const texts = (page: Page, selector: string) => page.locator(selector).allTextContents();

test("Live marks a long queue or an old message and distinguishes empty from unknown", async ({ page }) => {
  const now = Date.now();
  const desk = (title: string, count: number, minutes: number) => ({ title, queue: { count, oldest: count ? now - minutes * 60_000 : null } });
  await open(page, "Live", { ...model, generatedAt: new Date(now).toISOString(), desks: [
    desk("Empty", 0, 0), desk("Review", 3, 5), desk("Build", 25, 2), desk("Lead", 1, 31),
    desk("Boundary", 20, 30), { title: "Unknown", queue: null },
  ] });
  const rows = page.locator(".w21-desks li");
  await expect(rows).toHaveCount(5);
  await expect(rows.filter({ hasText: "Review" })).toContainText("3 waiting · oldest 5 min");
  await expect(rows.filter({ hasText: "Unknown" })).toContainText("not known");
  await expect(page.locator(".w21-desks .w21-warn")).toHaveText([/Build.*25 waiting/, /Lead.*31 min/]);
});

test("Live fills three bands in order and names who is working", async ({ page }) => {
  await open(page, "Live");
  const rows = page.locator(".w21-live [data-band], .w21-live .w21-rowg");
  await expect(rows.first()).toBeVisible();
  expect(await rows.evaluateAll((all) => all.map((e) => (e as HTMLElement).dataset.band ?? (e as HTMLElement).dataset.ticket))).toEqual([
    "now", "PROJ-9", "PROJ-8", "PROJ-2", "queue", "PROJ-12", "PROJ-10", "PROJ-11", "next", "PROJ-3", "PROJ-4", "PROJ-6", "PROJ-7",
  ]);
  for (const [key, kind] of [["PROJ-8", "building"], ["PROJ-9", "reviewing"], ["PROJ-2", "designing"]]) await expect(page.locator(`.w21-rowg[data-ticket="${key}"] .w21-on`)).toContainText(kind);
  await expect(page.locator(".w21-elsewhere")).toHaveText("3 pull requests and 2 sessions on other versions or on none.");
  const pill = (key: string) => box(page.locator(`.w21-rowg[data-ticket="${key}"] .w21-pill`)), head = await box(page.locator(".w21-sh").filter({ hasText: "In review" }));
  const at = await pill("PROJ-9");
  expect(at.x).toBeGreaterThanOrEqual(head.x - 1);
  expect(at.x + at.width).toBeLessThanOrEqual(head.x + head.width + 1);

  await page.getByRole("button", { name: "Look inside In CI" }).click();
  await expect(page.locator(".w21-zh")).toHaveText(["1CI running", "1CI failing", "0CI not known", "0Pull request held back"]);
  await page.locator('.w21-zh[data-col="checks/running"]').press("ArrowRight");
  await expect(page.locator(".w21-zh")).toHaveText(["1CI failing", "1CI running", "0CI not known", "0Pull request held back"]);
  const [from, to] = [await box(page.locator(".w21-zh").nth(1)), await box(page.locator(".w21-zh").nth(0))];
  await page.mouse.move(from.x + 20, from.y + 10);
  await page.mouse.down();
  await page.mouse.move(to.x + 20, to.y + 10, { steps: 5 });
  await page.mouse.up();
  await expect(page.locator(".w21-zh")).toHaveText(["1CI running", "1CI failing", "0CI not known", "0Pull request held back"]);
  await page.locator('.w21-zh[data-col="checks/failing"]').click();
  await expect(page.locator(".w21-rowg")).toHaveCount(1);
  await expect(page.locator('.w21-rowg[data-ticket="PROJ-11"]')).toContainText("Failing in CI: #122");
  await page.getByRole("button", { name: "← Whole workflow" }).click();
  await expect(page.locator(".w21-rowg")).toHaveCount(10);
  expect(problems).toEqual([]);
});

test("Waves lays open tickets out by their blockers from wave 0", async ({ page }) => {
  await open(page, "Waves");
  await expect(page.locator(".w21-wb")).toHaveCount(4);
  expect(await texts(page, ".w21-wb > span")).toEqual(["8", "2", "1", "1"]);
  const card = (key: string) => page.locator(`.w21-nd[data-ticket="${key}"]`), left = async (key: string) => (await box(card(key))).x;
  const row = await Promise.all(["PROJ-12", "PROJ-8", "PROJ-9", "PROJ-5"].map(left));
  expect([row[1] - row[0], row[2] - row[1], row[3] - row[2]].map(Math.round)).toEqual([296, 296, 296]);
  const { width, height } = await box(card("PROJ-8"));
  expect([width, height]).toEqual([224, 86]);
  await expect(card("PROJ-101")).toContainText("Other version · v0.9.2");
  await expect(card("PROJ-101")).toHaveCSS("border-top-style", "dashed");
  await expect(card("PROJ-7")).toHaveCount(0);
  await expect(page.locator(".w21-cap")).toContainText("1 loop");
  await expect(page.locator(".w21-edge.w21-loop")).toHaveCount(1);
  await card("PROJ-9").hover();
  await expect(page.locator(".w21-nd.w21-hot")).toHaveCount(3);
  await expect(page.locator(".w21-edge").first()).toHaveCSS("fill", "none");
  expect(problems).toEqual([]);
});

test("Workflow draws today's state chart once and opens a state's tickets or pull requests", async ({ page }) => {
  const openPullRequests = [
    { repo: "o/n", number: 7, draft: false, step: "go/green", ci: "green", ticket: null, scope: "unlinked" },
    { repo: "o/n", number: 8, draft: false, step: "checks/failing", ci: "red", ticket: "PROJ-11", scope: "here" },
    { repo: "o/n", number: 9, draft: false, step: "go/queue", ci: "green", ticket: null, scope: "unlinked" },
    { repo: "o/n", number: 10, draft: false, step: "checks/failing", ci: "red", awaitingApproval: true, ticket: null, scope: "unlinked" },
  ];
  await open(page, "Workflow", {
    ...model, prBase: "https://github.com/o/n", openPullRequests,
    reviewFindings: [{ pr: 8, repo: "o/n", ticket: "PROJ-11", cause: "proof missing" }],
    mainCi: { running: [], red: [{ id: "e1", runId: 500, workflow: "ci.yml", commit: "abcdef123", checks: ["unit"] }] },
    shipped: { minutes: 25, changes: 3 }, prChecks: { pushes: 40, failed: 10, minutes: 7, within: 12 },
  });
  await expect(page.locator(".w21-gates li")).toHaveCount(7);
  await expect(page.locator('[data-gate="checks"]')).toContainText("10 of the last 40 pushes");
  await page.getByRole("button", { name: "GitHub checks", exact: true }).click();
  await expect(page.locator('.w21-spop[data-detail="checks"]')).toBeInViewport();
  await page.getByRole("button", { name: "Code review", exact: true }).click();
  await page.getByRole("button", { name: "Judge", exact: true }).click();
  await expect(page.locator('.w21-spop[data-detail="review"]')).toBeInViewport();
  await page.getByRole("button", { name: "Close", exact: true }).click();
  await expect(page.locator(".w21-kw .pele-node")).toHaveCount(16);
  await expect(page.locator('.pele-node[data-id="ready"]')).toContainText("4 tickets");
  await expect(page.locator('.pele-node[data-id="passed"]')).toContainText("1 pull request");
  await expect(page.locator('.pele-node[data-id="queue"]')).toContainText("1 pull request");
  await expect(page.locator('.pele-node[data-id="operator"]')).toContainText("1 pull request");
  await expect(page.locator('.pele-node[data-id="red-check"]')).toContainText("1 pull request");
  await expect(page.locator('.pele-node[data-id="review"]')).toContainText("1 ticket");
  await expect(page.locator('.pele-node[data-id="finding"]')).toContainText("1 finding");
  await expect(page.locator('.pele-node[data-id="full-ci"]')).toContainText("0 runs");
  await expect(page.locator('.pele-node[data-id="red-main"]')).toContainText("1 run");
  await expect(page.locator(".w21-workflow .w21-took")).toContainText("typically 25 minutes");
  await page.locator('.pele-node[data-id="red-check"]').click();
  await expect(page.locator(".w21-spop")).toBeVisible();
  await expect(page.locator(".w21-spop")).toContainText("PR #8");
  await page.getByRole("button", { name: "Close", exact: true }).click();
  await expect(page.locator(".w21-spop")).toHaveCount(0);
  await expect(page.locator(".w21-kw .w21-st")).toHaveText([/To do/, /Building/, /Reviewing/, /Pull request/, /PR checks/, /Ready to merge/, /On main/]);
  for (const gone of ["Whole chain", "Main line", "By short step", "How built"]) await expect(page.getByRole("button", { name: gone, exact: true })).toHaveCount(0);
  await page.locator('.pele-node[data-id="build"]').click();
  await expect(page.locator(".w21-spop")).toContainText("Who does it: Worker");
  await page.getByRole("button", { name: "Close", exact: true }).click();
  await expect(page.locator(".w21-gcols")).toBeVisible();
  await page.setViewportSize({ width: 390, height: 844 });
  await expect(page.locator(".w21-gcols")).toBeHidden();
  expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(390);
  const countMetrics = await page.evaluate(() => {
    const svg = document.querySelector(".w21-kw svg") as SVGSVGElement;
    const scale = svg.getBoundingClientRect().width / svg.viewBox.baseVal.width;
    return [...svg.querySelectorAll(".pele-node")].map((n) => {
      const rect = n.querySelector("rect")!.getBoundingClientRect();
      const cnt = n.querySelector(".w21-cnt")!;
      const tb = cnt.getBoundingClientRect();
      return {
        id: (n as HTMLElement).dataset.id,
        fontPx: Number.parseFloat(getComputedStyle(cnt).fontSize) * scale,
        heightPx: tb.height,
        fits: tb.left >= rect.left - 1 && tb.right <= rect.right + 1,
      };
    });
  });
  expect(countMetrics).toHaveLength(16);
  for (const m of countMetrics) {
    expect(m.fontPx, `${m.id} rendered count font size`).toBeGreaterThanOrEqual(11);
    expect(m.heightPx, `${m.id} rendered count height`).toBeGreaterThanOrEqual(11);
    expect(m.fits, `${m.id} count fits inside node`).toBe(true);
  }
  await page.locator('.pele-node[data-id="backlog"]').click();
  await expect(page.locator(".w21-spop")).toBeInViewport();
  await expect(page.locator(".w21-spop")).toBeFocused();
  if (!HOST) {
    await page.locator('.w21-st[data-stage="go"]').click();
    await expect(page.locator(".w21-pr-row")).toHaveCount(3);
  }
  expect(problems).toEqual([]);
});
