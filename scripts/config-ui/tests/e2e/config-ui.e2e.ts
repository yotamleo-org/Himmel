// the manual checklist for the config UI (PR 1841, bundles), automated.
// Items 1-7 are the checklist; the last test is the safety contract.
import { test, expect, type Page } from "@playwright/test";
import { execFileSync } from "node:child_process";
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { boot, BUNDLES, HIMMEL_ID, type BootOpts, type Harness, type Variant } from "./fixtures";
import { eachAreaShowsOnlyItsLinks, openPage, railLabels } from "./nav-helper";

let h: Harness;
test.afterEach(async () => { await h?.stop(); });

async function open(page: Page, v: Variant = {}, o: BootOpts = {}) {
  h = await boot(v, o);
  await page.goto(`${h.url}&page=health`);
  await page.locator("#inventory .bhead").first().waitFor();
}
async function openConfig(page: Page, v: Variant = {}, o: BootOpts = {}, tile?: string) {
  h = await boot(v, o);
  await page.goto(h.url);
  await page.locator("#h-configure").waitFor();
  if (tile) await page.locator(`button.tile[data-tile="${tile}"]`).click();
}
test("the address himmelctl ui prints opens Configure before the set-up and Status after it", async ({ page }) => {
  const opens = async (id: string) => {
    await page.goto(h.launch);
    await expect(page.locator(`#pages a[data-page="${id}"]`)).toHaveAttribute("aria-current", "page");
  };
  h = await boot({}, { noChief: true });
  await opens("config");
  await h.stop();
  h = await boot({}, { noChief: true, seedState: (dir) => {
    const cache = join(dir, "set-up");
    mkdirSync(cache, { recursive: true });
    writeFileSync(join(cache, "state.json"), JSON.stringify({ targets: {}, given: { [dir]: { adoptedAt: "2026-12-01T10:00:00Z" } } }));
    return { HIMMELCTL_CACHE_DIR: cache };
  } });
  await opens("status");
});
const heads = (region: string) => `#${region} .bhead`;
const titles = (page: Page, region: string) => page.locator(`${heads(region)} .bt`).allTextContents();
const head = (page: Page, title: string) => page.locator(`#inventory .bhead`, { has: page.locator(".bt", { hasText: new RegExp(`^${title}$`) }) });
const ALL = BUNDLES.map((b) => b.title);

test("Configuration shows the assigned agent, route defaults and profile permissions without private fields", async ({ page }) => {
  const canary = "private-fixture-value";
  const source = join(__dirname, "../../../lanes");
  const registry = JSON.parse(readFileSync(join(source, "plugin-profiles.json"), "utf8"));
  registry.profiles["fixture-profile"] = { env: { PRIVATE_VALUE: canary } };
  await openConfig(page, {}, { seedState(dir) {
    const target = join(dir, "no-repo", "scripts", "lanes");
    mkdirSync(target, { recursive: true });
    for (const file of ["routing-table.json", "lanes.json"]) copyFileSync(join(source, file), join(target, file));
    writeFileSync(join(target, "plugin-profiles.json"), JSON.stringify(registry));
    return { PRIVATE_VALUE: canary };
  } });
  const response = page.waitForResponse("**/api/agent-setup");
  await openPage(page, "agentsetup");
  const body = await (await response).json();
  expect(JSON.stringify(body)).not.toContain(canary);
  await expect(page.getByRole("heading", { name: "Roles & Profiles" })).toBeVisible();
  await page.locator("summary", { hasText: "Role routes" }).click();
  const audit = page.getByRole("table", { name: "Role routes" }).getByRole("row").filter({ hasText: /^audit / });
  await expect(audit).toContainText("auditor");
  const model = body.catalog.routes.find((r: any) => r.kind === "audit").model;
  expect(model).toMatch(/\S/);
  await expect(audit.getByRole("cell").nth(2)).toHaveText(model);
  await expect(audit).toContainText("medium");
  await page.locator("summary", { hasText: "Profile permissions" }).click();
  const profiles = page.getByRole("table", { name: "Profile permissions" });
  await expect(profiles.locator("tbody tr")).toHaveCount(Object.keys(registry.profiles).length);
  await expect(profiles.getByText("fixture-profile")).toBeVisible();
  await expect(profiles.getByRole("row").filter({ hasText: /^auditor/ })).toContainText("Read-only");
  expect(await page.locator("body").textContent()).not.toContain(canary);
});

test("an opened section of Agent setup stays open when the inventory arrives and the page is drawn again", async ({ page }) => {
  h = await boot();
  let release = () => {};
  const held = new Promise<void>((done) => { release = done; });
  await page.route("**/api/feed", async (route) => { await held; await route.continue(); });
  await page.goto(h.url);
  await openPage(page, "agentsetup");
  await page.locator("summary", { hasText: "Role routes" }).click();
  const routes = page.getByRole("table", { name: "Role routes" });
  await expect(routes).toBeVisible();
  await expect(page.locator("#where")).toContainText("? scope");
  release();
  await expect(page.locator("#where")).toContainText("user scope");
  await expect(routes).toBeVisible();
  await expect(page.getByRole("table", { name: "Profile permissions" })).toBeHidden();
});

test("1. Inventory renders as bundles in table order", async ({ page }) => {
  await open(page);
  expect(await titles(page, "inventory")).toEqual(ALL);
});

test("2. a bundle with no fail or warn row is collapsed; one with a fail or warn row opens", async ({ page }) => {
  await open(page);
  for (const t of ALL) {
    await expect(head(page, t), t).toHaveAttribute("aria-expanded", t === "Guards & safety" ? "true" : "false");
  }
  await expect(page.locator("#inventory .row-head", { hasText: "guard-fail" })).toBeVisible();
  await expect(page.locator("#inventory .row-head", { hasText: "qmd-binary" })).toHaveCount(0);
});

test("3. each header shows its headline health and only the non-zero counts", async ({ page }) => {
  await open(page);
  const bypass = head(page, "Bypass flags");
  await expect(bypass.locator(".bc")).toHaveText("48 off");
  await expect(bypass.locator(".st")).toHaveClass(/\boff\b/);
  const guards = head(page, "Guards & safety");
  await expect(guards.locator(".bc")).toHaveText("1 fail · 1 warn · 2 ok");
  await expect(guards.locator(".st")).toHaveClass(/\bfail\b/);
  await expect(head(page, "Lanes & models").locator(".bc")).toHaveText("1 ok");
});

test("4. show only problems hides healthy rows; header counts read n of N", async ({ page }) => {
  await open(page);
  await page.getByRole("switch", { name: /show only problems/ }).click();
  expect(await titles(page, "inventory")).toEqual(["Guards & safety"]);
  await expect(head(page, "Guards & safety").locator(".bn")).toHaveText("2 of 4");
  expect(await page.locator("#inventory .row-head .id").allTextContents()).toEqual(["guard-fail", "guard-warn"]);
});

test("5. searching C45 opens Search & graph with the hit row; clearing restores the default", async ({ page }) => {
  await open(page);
  await page.locator("#q").fill("C45");
  await expect.poll(() => titles(page, "inventory")).toEqual(["Search"]);
  await expect(head(page, "Search")).toHaveAttribute("aria-expanded", "true");
  await expect(page.locator("#inventory .row-head", { hasText: "doctor:C45-e2e-hit" })).toBeVisible();
  await page.locator("#q").fill("");
  await expect.poll(() => titles(page, "inventory")).toEqual(ALL);
  await expect(head(page, "Search")).toHaveAttribute("aria-expanded", "false");
  await expect(head(page, "Guards & safety")).toHaveAttribute("aria-expanded", "true");
});

test("5b. a slow redraw after typing or clearing the search still ends on the right sections", async ({ page }) => {
  await open(page);
  await page.evaluate(() => {
    let replay = false;
    document.addEventListener("input", (e) => {
      const t = e.target as HTMLInputElement;
      if (replay || t.id !== "q") return;
      e.stopImmediatePropagation();
      const v = t.value;
      setTimeout(() => {
        const q = document.getElementById("q") as HTMLInputElement;
        q.value = v; replay = true; q.dispatchEvent(new Event("input", { bubbles: true })); replay = false;
      }, 400);
    }, true);
  });
  await page.locator("#q").fill("C45");
  await expect.poll(() => titles(page, "inventory")).toEqual(["Search"]);
  await page.locator("#q").fill("");
  await expect.poll(() => titles(page, "inventory")).toEqual(ALL);
});

test("6. Tab to a header; Enter or Space toggles it; focus stays on that header", async ({ page }) => {
  await open(page);
  const key = "inventory|search";
  const focused = () => page.evaluate(() => (document.activeElement as HTMLElement | null)?.dataset?.b ?? null);
  await page.locator("#q").focus();
  let n = 0;
  while ((await focused()) !== key) {
    if (++n > 120) throw new Error("Tab never reached the Search header");
    await page.keyboard.press("Tab");
  }
  const sh = head(page, "Search");
  await expect(sh).toHaveAttribute("aria-expanded", "false");
  await page.keyboard.press("Enter");
  await expect(sh).toHaveAttribute("aria-expanded", "true");
  expect(await focused()).toBe(key);
  await page.keyboard.press("Space");
  await expect(sh).toHaveAttribute("aria-expanded", "false");
  expect(await focused()).toBe(key);
});

test("7. Unsorted is absent with 0 unmapped rows; with one it is always open and last", async ({ page }) => {
  await open(page);
  expect(await titles(page, "inventory")).not.toContain("Unsorted");
  await h.stop();
  await open(page, { unmapped: true });
  const t = await titles(page, "inventory");
  expect(t[t.length - 1]).toBe("Unsorted");
  expect(t).toEqual([...ALL, "Unsorted"]);
  await expect(head(page, "Unsorted")).toHaveAttribute("aria-expanded", "true");
  await head(page, "Unsorted").click();
  await expect(head(page, "Unsorted")).toHaveAttribute("aria-expanded", "true");
  await expect(page.locator("#inventory .row-head", { hasText: "orphan-row" })).toBeVisible();
});

test("safety: a toggle shows only a dry-run plan; nothing runs without the typed consent; cancel clears it", async ({ page }) => {
  await openConfig(page, {}, {}, "scope");
  await page.locator('#tile-scope button[data-act="plan"][data-target="pipeline"]').click();
  const plan = page.locator("#tile-scope .plan");
  await expect(plan).toContainText("dry-run · nothing has changed");
  await expect(plan.locator("pre")).toContainText("--dry-run");
  const confirm = plan.locator('button[data-act="run"]');
  await expect(confirm).toBeDisabled();
  await plan.locator('input[data-act="consent"]').fill("not-the-target");
  await expect(confirm).toBeDisabled();
  await plan.locator('input[data-act="consent"]').fill((await plan.locator("label b").innerText()).trim());
  await expect(confirm).toBeEnabled();
  await plan.locator('button[data-act="close"]').click();
  await expect(page.locator("#tile-scope .plan")).toHaveCount(0);
  const ran = h.argv();
  expect(ran.length).toBeGreaterThan(0);
  expect(ran.every((l) => l.endsWith("--dry-run")), ran.join("\n")).toBe(true);
  expect(h.stateFiles()).toEqual([]);
});

test("header shows describe, the 12-char commit, checkout and feed time", async ({ page }) => {
  await open(page);
  const top = page.locator("header.w21-top #top");
  await expect(top).toContainText(HIMMEL_ID.describe);
  await expect(top).toContainText(HIMMEL_ID.commit.slice(0, 12));
  await expect(top).not.toContainText(HIMMEL_ID.commit.slice(0, 13));
  await expect(top).toContainText(HIMMEL_ID.checkout);
  await expect(top).toContainText("2026-10-04 14:02");
});

test("header without feed.himmel reads version unknown, never blank", async ({ page }) => {
  await open(page, { noIdentity: true });
  await expect(page.locator("header.w21-top #top")).toContainText("version unknown (feed has no himmel identity)");
});

test("rail page links are [Status, Configure, Fleet, Health, Judges, Agent setup, Docs] past the host-read Maintainer entries; Configure is current and the hash is #/config", async ({ page }) => {
  await openConfig(page);
  await expect.poll(() => railLabels(page)).toEqual(["Status", "Configure", "Fleet", "Health", "Checks", "Judges", "Agent setup", "Docs"]);
  await expect(page.locator('nav.pages a[aria-current="page"]')).toHaveText("Configure");
  expect(await page.evaluate(() => location.hash)).toBe("#/config");
  await eachAreaShowsOnlyItsLinks(page);
});

test("at 390 px the page does not scroll horizontally", async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 800 });
  await open(page);
  expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(390);
});

const LEDGER = [
  { ts: "2026-10-05T01:00:00Z", worker: "old", verdict: "SKIPPED-BANK", five_hour: "91.0", seven_day: "77.0", age: "3", degraded: false },
  { ts: "2026-10-05T02:00:00Z", worker: "l", verdict: "PROCEED", five_hour: "22.0", seven_day: "86.0", age: "12", degraded: false },
  { ts: "2026-10-05T02:30:00Z", worker: "codex", verdict: "PROCEED", five_hour: "", seven_day: "", age: "", degraded: false },
];
const PAGE_ALERT = { labels: { alertname: "E2EPageAlert", severity: "page" }, annotations: { summary: "e2e-page-alert-summary" } };
const SECTIONS = ["Checks", "Trends"];
const SECTIONS_CALM = SECTIONS.filter((s) => s !== "Checks");

async function openHealth(page: Page, v: Variant = {}, o: BootOpts = {}) {
  await open(page, v, o);
  await openPage(page, "health");
  await page.locator("#verdict .word").waitFor();
}
const verdictWord = (page: Page) => page.locator("#verdict .word");
const openTile = (page: Page, tile: string) => page.locator(`[data-act="health-tile"][data-tile="${tile}"]`).click();

test("health: Config to Health to browser back; aria-current follows; one header on both", async ({ page }) => {
  await openConfig(page);
  await expect.poll(() => railLabels(page)).toEqual(["Status", "Configure", "Fleet", "Health", "Checks", "Judges", "Agent setup", "Docs"]);
  await openPage(page, "health");
  await expect(page.locator('nav.pages a[aria-current="page"]')).toHaveText("Health");
  expect(await page.evaluate(() => location.hash)).toBe("#/health");
  await expect(page.locator("header.w21-top #top")).toHaveCount(1);
  await expect(page.locator("header.w21-top #top")).toContainText(HIMMEL_ID.describe);
  await page.goBack();
  await expect(page.locator('nav.pages a[aria-current="page"]')).toHaveText("Fleet");
  await page.goBack();
  await expect(page.locator('nav.pages a[aria-current="page"]')).toHaveText("Configure");
  await expect(page.locator("#h-configure")).toBeVisible();
});

function oldPartRepo(): string {
  const repo = mkdtempSync(join(tmpdir(), "cfgui-e2e-repo-"));
  mkdirSync(join(repo, "scripts/jira/src"), { recursive: true });
  writeFileSync(join(repo, "scripts/jira/package.json"), "{}\n");
  writeFileSync(join(repo, "scripts/jira/src/index.ts"), "export {};\n");
  writeFileSync(join(repo, "scripts/himmel-update.sh"), [
    "#!/usr/bin/env bash",
    "set -e",
    'cd "$(dirname "$0")/.."',
    'mkdir -p scripts/jira/dist "$HOME/.himmel/state"',
    "echo built > scripts/jira/dist/index.js",
    'stamp="$HOME/.himmel/state/jira_cli-built-tree"',
    'git ls-tree HEAD -- scripts/jira/src scripts/jira/package.json | git hash-object --stdin > "$stamp.new"',
    'mv "$stamp.new" "$stamp"',
  ].join("\n") + "\n");
  for (const args of [["init", "-q"], ["add", "."], ["-c", "user.name=e2e", "-c", "user.email=e2e@example.invalid", "commit", "-qm", "fixture"]]) execFileSync("git", ["-C", repo, ...args]);
  mkdirSync(join(repo, "scripts/jira/dist"));
  writeFileSync(join(repo, "scripts/jira/dist/index.js"), "old\n");
  return repo;
}

test("health: a built part older than the local copy offers Rebuild now", async ({ page }) => {
  const repo = oldPartRepo();
  try {
    await openHealth(page, {}, { himmelRepo: repo });
    const banner = page.getByTestId("update-banner");
    await expect(banner).toContainText("Rebuild needed for Jira CLI");
    await banner.getByRole("button", { name: "Rebuild now" }).click();
    await expect.poll(() => existsSync(join(h.home, ".himmel/state/jira_cli-built-tree"))).toBe(true);
    await page.locator('[data-act="refresh-health"]').click();
    await expect(banner).toHaveCount(0);
  } finally { rmSync(repo, { recursive: true, force: true }); }
});

test("health: reloading at #/health starts loadHealth without a page error", async ({ page }) => {
  const errors: string[] = [];
  page.on("pageerror", (e) => errors.push(e.message));
  await openHealth(page);
  await openTile(page, "usage");
  await page.reload();
  await page.locator("#verdict .word").waitFor();
  expect(errors).toEqual([]);
  await expect(page.locator("#bank")).toBeVisible();
  await expect(page.locator("#bank")).not.toContainText("loading");
});

test("health: the strip, the open Checks panel, then trends, in spec order", async ({ page }) => {
  await openHealth(page);
  expect(await page.locator("main h2").allTextContents()).toEqual([...SECTIONS, "Inventory"]);
});

test("health: fail first with one fix action; the who-fixes-it button opens the row's box", async ({ page }) => {
  await openHealth(page, { failDetail: "e2e-fail-detail" });
  const rows = page.locator("#broken .hrow.br");
  expect(await rows.locator(".id").allTextContents()).toEqual(["guard-fail", "guard-warn"]);
  await expect(rows.first()).toContainText("e2e-fail-detail");
  await rows.first().locator('[data-act="health-row"]').click();
  await expect(rows.first().locator(".who")).toBeVisible();
});

test("health: Every item checked lists the rows and the project picker is in the page bar", async ({ page }) => {
  await openHealth(page);
  await page.locator('[data-act="health-tab"][data-tab="all"]').click();
  await expect(page.locator("#tab-all")).toContainText("guard-fail");
  await expect(page.locator("#proj")).toBeVisible();
});

test("health: the verdict names its inputs; cadence jobs and search rows come from the feed", async ({ page }) => {
  await openHealth(page);
  await expect(verdictWord(page)).toHaveText("Act now");
  await expect(page.locator("#verdict")).toContainText("1 fail · 1 warn");
  await openTile(page, "jobs");
  await expect(page.locator("#broken")).toHaveCount(0);
  await expect(page.locator("#jobs")).toContainText("luna-pipeline");
  await expect(page.locator("#jobs")).toContainText("armed e2e");
  await expect(page.locator("#jobs")).toContainText("ran-e2e-evidence");
  await openTile(page, "search");
  await expect(page.locator("#search")).toContainText("qmd-binary");
  await expect(page.locator("#search")).toContainText("C45-e2e-hit");
});

test("health: bank card shows the newest row with bank numbers; I2 the ledger is never appended; the card follows the fixture", async ({ page }) => {
  await openHealth(page, {}, { ledger: LEDGER });
  await openTile(page, "usage");
  const bank = page.locator("#bank");
  await expect(bank).toContainText("Last subscription usage budget preflight");
  await expect(bank).toContainText("PROCEED");
  await expect(bank).toContainText("86.0");
  await expect(bank).toContainText("22.0");
  await expect(bank).not.toContainText("SKIPPED-BANK");
  expect(h.ledgerLines()).toBe(LEDGER.length);
  h.writeLedger([{ ...LEDGER[1], seven_day: "55.5" }]);
  await page.locator('[data-act="refresh-health"]').click();
  await expect(bank).toContainText("55.5");
  expect(h.ledgerLines()).toBe(1);
});

test("health: refresh re-probes the doctor feed inside the server's 15 min cache and the verdict follows", async ({ page }) => {
  await openHealth(page, { clean: true });
  await expect(verdictWord(page)).toHaveText("All clear");
  h.writeFeed({});
  await page.locator('[data-act="refresh-health"]').click();
  await expect(verdictWord(page)).toHaveText("Act now");
});

test("health: coming back to the page brings the report's age up to date, though the report is the same", async ({ page }) => {
  await openHealth(page, { clean: true, generatedAt: new Date().toISOString() });
  await expect(page.locator("#verdict")).toContainText("checked just now");
  await page.clock.setFixedTime(Date.now() + 12 * 60_000);
  await page.evaluate(() => document.dispatchEvent(new Event("visibilitychange")));
  await expect(page.locator("#verdict")).toContainText("checked 12 min ago");
});

test("health: refresh re-reads the Fleet census, so a chief row follows a chief starting or stopping", async ({ page }) => {
  await openHealth(page, { clean: true });
  let reads = 0;
  page.on("request", (r) => { if (new URL(r.url()).pathname === "/api/agui/fleet") reads++; });
  await page.locator('[data-act="refresh-health"]').click();
  await expect.poll(() => reads).toBeGreaterThan(0);
});

test("health: with the feed pending the verdict is No data and the bank still renders (D2)", async ({ page }) => {
  h = await boot({}, { ledger: LEDGER, handover: { bullet: "- 03:00 LIVE — x" }, feedDelayMs: 5000 });
  await page.goto(h.url);
  await page.evaluate(() => { location.hash = "#/health?tile=usage"; });
  await expect(verdictWord(page)).toHaveText("No data");
  await expect(page.locator("#bank")).toContainText("86.0");
  await expect(verdictWord(page)).toHaveText("Act now", { timeout: 20_000 });
});

test("health: returning to Configure before the feed lands paints Configure at once, not Health content", async ({ page }) => {
  h = await boot({}, { ledger: LEDGER, handover: { bullet: "- 03:00 LIVE — x" }, feedDelayMs: 5000 });
  await page.goto(h.url);
  await page.evaluate(() => { location.hash = "#/health"; });
  await expect(verdictWord(page)).toHaveText("No data");
  await openPage(page, "config");
  await expect(page.locator('nav.pages a[aria-current="page"]')).toHaveText("Configure");
  await expect(page.locator("main #verdict")).toHaveCount(0);
  await expect(page.locator("#h-configure")).toBeVisible();
  await expect(page.locator("#status")).toHaveCount(0);
});

test("probe progress bar: while the report runs, Health names the step, n of N, over a progress bar", async ({ page }) => {
  h = await boot({}, { feedDelayMs: 6000 });
  await page.goto(`${h.url}&page=health`);
  await expect(page.locator("#status progress")).toBeVisible();
  await expect(page.locator("#status")).toHaveText(/probing (install items|doctor checks|pipeline cadence|plugin profile) \(\d of 4\)/);
  await expect(page.locator("#status progress")).toHaveAttribute("max", "4");
  await expect(page.locator("#status")).toHaveText(/\((?:[2-4]) of 4\)/, { timeout: 6_000 });
  await expect(page.locator("#inventory .bhead").first()).toBeVisible({ timeout: 20_000 });
  await expect(page.locator("#status")).toHaveCount(0);
});

test("background loading: the report loads while the operator is on another page; Health then has it at once", async ({ page }) => {
  h = await boot({}, { feedDelayMs: 4000 });
  await page.goto(h.url.replace("/#", "/agui/#"));
  await page.waitForTimeout(5000);
  const config = await page.context().newPage();
  await config.goto(`${h.url}&page=health`);
  await expect(config.locator("#inventory .bhead").first()).toBeVisible({ timeout: 1500 });
  await config.close();
});

test("health: a firing page alert makes the verdict Act now and shows its summary", async ({ page }) => {
  await openHealth(page, { clean: true }, { prom: { alerts: [PAGE_ALERT] } });
  await expect(verdictWord(page)).toHaveText("Act now");
  await expect(page.locator("#verdict")).toContainText("alerts: 1 firing");
  await expect(page.locator("#broken .alert")).toContainText("E2EPageAlert");
  await expect(page.locator("#broken .alert")).toContainText("e2e-page-alert-summary");
});

const healthDotOf = (page: Page) => page.locator("nav.pages a", { hasText: "Health" }).locator(".st-dot");

test("health: the rail's Health dot is fail, ok and warn with the verdict (Act now, All clear, Needs a look)", async ({ page }) => {
  await openHealth(page);
  await expect(verdictWord(page)).toHaveText("Act now");
  await expect(healthDotOf(page)).toHaveClass(/\bfail\b/);
  await h.stop();
  await openHealth(page, { clean: true });
  await expect(verdictWord(page)).toHaveText("All clear");
  await expect(healthDotOf(page)).toHaveClass(/\bok\b/);
  await h.stop();
  await openHealth(page, { clean: true }, { prom: { alerts: [{ labels: { alertname: "E2EWarnAlert", severity: "warning" }, annotations: { summary: "e2e-warn-alert" } }] } });
  await expect(verdictWord(page)).toHaveText("Needs a look");
  await expect(healthDotOf(page)).toHaveClass(/\bwarn\b/);
});

test("health: every source absent leaves No data cards that name the source; verdict says alerts not checked (I3, I6)", async ({ page }) => {
  await openHealth(page, { clean: true });
  await expect(verdictWord(page)).toHaveText("All clear");
  await expect(page.locator("#verdict")).toContainText("alerts not checked");
  expect(await page.locator("main h2").allTextContents()).toEqual([...SECTIONS_CALM, "Inventory"]);
  await openTile(page, "usage");
  await expect(page.locator("#bank .nodata")).toContainText("usage-preflight ledger");
  await expect(page.locator("#usage")).toContainText("open Fleet");
  await expect(page.locator("#verdict .nodata")).toContainText("monitoring tier not running");
});

test("health: at 390 px the page does not scroll horizontally", async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 800 });
  await openHealth(page, {}, { ledger: LEDGER, handover: { bullet: "- 03:00 LIVE — x" }, prom: { alerts: [PAGE_ALERT] } });
  expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(390);
});

const TK = "HIMMEL-";
const PAPERS = [
  { id: "made-up-1", repo: "demo", pr: 412, branch: "feat/acme-412-export-a-calendar-with-a-very-long-branch-name-that-has-to-wrap", verdict: "NO-GO", cause: "defect", model: "made-up-large-model", writtenAt: "2026-10-01T12:00:00Z",
    points: [{ kind: "why", text: "the export drops every event that repeats, so a weekly meeting shows once", state: "open" },
      { kind: "repair", text: "expand repeats before writing, in src/export/calendar-file-writer.ts", state: "open" },
      { kind: "place", text: "src/export/calendar-file-writer-with-a-path-long-enough-to-break.ts:118", state: "open" }] },
  { id: "t3:made-up#1", repo: "himmel", pr: null, branch: TK + "77", verdict: "NO-GO", cause: null, model: "made-up-large-model", writtenAt: "2026-10-01T10:30:00Z", points: [] },
  { id: "made-up-3", repo: "demo", pr: 409, branch: "fix/acme-409-ci-timeout", verdict: "NO-GO", cause: "ci", model: "made-up-small-model", writtenAt: "2026-09-30T17:00:00Z",
    points: [{ kind: "why", text: "the nightly job failed before the check finished", state: "open" }] },
  { id: "made-up-4", repo: "demo", pr: 407, branch: "feat/acme-407-guard-rule", verdict: "NO-GO", cause: "authority", model: "made-up-large-model", writtenAt: "2026-09-29T15:00:00Z",
    points: [{ kind: "owed", text: "operator ruling on the scope change", state: "open" }] },
  { id: "made-up-5", repo: "demo", pr: 405, branch: "fix/acme-405-thin-proof", verdict: "NO-GO", cause: "thin-question", model: "made-up-small-model", writtenAt: "2026-09-28T11:00:00Z",
    points: [{ kind: "why", text: "the proof log was missing", state: "open" }] },
  { id: "made-up-6", repo: "demo", pr: 401, branch: "fix/acme-401-older-no", verdict: "NO-GO", cause: "defect", model: "made-up-large-model", writtenAt: "2026-09-26T09:00:00Z",
    points: [{ kind: "why", text: "older no answer hidden behind more", state: "open" }] },
  { id: "made-up-7", repo: "demo", pr: 399, branch: "fix/acme-399-oldest-no", verdict: "NO-GO", cause: "outside-code", model: "made-up-small-model", writtenAt: "2026-09-24T08:00:00Z",
    points: [] },
  { id: "made-up-2", repo: "demo", pr: 411, branch: "fix/acme-411-colours", verdict: "GO", cause: null, model: "made-up-large-model", writtenAt: "2026-10-01T11:00:00Z",
    points: [{ kind: "leftover", text: "ACME-12 the second colour list", state: "filed" }] },
  { id: "t3:made-up#2", repo: "himmel", pr: 410, branch: TK + "78", verdict: "GO", cause: null, model: "made-up-large-model", writtenAt: "2026-09-30T19:00:00Z", points: [] },
  { id: "made-up-8", repo: "demo", pr: 408, branch: "feat/acme-408-charts", verdict: "GO", cause: null, model: "made-up-small-model", writtenAt: "2026-09-30T14:00:00Z", points: [] },
  { id: "made-up-9", repo: "demo", pr: 406, branch: "fix/acme-406-retry", verdict: "GO", cause: null, model: "made-up-large-model", writtenAt: "2026-09-29T12:00:00Z", points: [] },
  { id: "made-up-10", repo: "demo", pr: 404, branch: "feat/acme-404-cache", verdict: "GO", cause: null, model: "made-up-large-model", writtenAt: "2026-09-28T08:00:00Z", points: [] },
  { id: "made-up-11", repo: "demo", pr: 402, branch: "fix/acme-402-older-yes", verdict: "GO", cause: null, model: "made-up-small-model", writtenAt: "2026-09-25T16:00:00Z", points: [] },
];
const NUMBERS = { go: 310, nogo: 90,
  weeks: [{ from: "2026-09-28", go: 41, nogo: 9 }, { from: "2026-09-21", go: 66, nogo: 24 }, { from: "2026-09-14", go: 52, nogo: 18 }, { from: "2026-09-07", go: 38, nogo: 17 }, { from: "2026-08-31", go: 59, nogo: 12 }, { from: "2026-08-24", go: 54, nogo: 10 }],
  reasons: [{ cause: null, nogo: 52, flipped: 3 }, { cause: "defect", nogo: 27, flipped: 0 }, { cause: "thin-question", nogo: 7, flipped: 4 }, { cause: "ci", nogo: 4, flipped: 2 }],
  models: [{ model: "made-up-large-model", go: 250, nogo: 60 }, { model: "made-up-small-model", go: 40, nogo: 25 }, { model: null, go: 20, nogo: 5 }] };
const FAULTS = { note: "Made-up example reading, 1 October 2026, about 5 points either way", rows: [
  { kind: "The change does the wrong thing", share: "40 %", catch: "Reader (8 of 10)" },
  { kind: "A test is missing or cannot fail", share: "35 %", catch: "Builder's own proof (9 of 9)" },
  { kind: "Words claim what the code does not do", share: "25 %", catch: "Reader (5 of 6)" }] };
const stub = (dir: string) => {
  const cli = join(dir, "judges-stub.mjs");
  const data = join(dir, "judges-papers.json");
  const state = join(dir, "home", ".himmel", "state", "config-ui");
  const mirror = join(dir, "mirror");
  mkdirSync(state, { recursive: true });
  mkdirSync(mirror, { recursive: true });
  writeFileSync(join(mirror, "ACME-412.md"), [
    "---",
    'key: "ACME-412"',
    'type: "Bug"',
    'status: "In Review"',
    'statusCategory: "In Progress"',
    'priority: "High"',
    "labels: []",
    'fixVersions: ["v1.1.3"]',
    "parent: null",
    'created: "2026-09-20T09:00:00.000+0000"',
    'updated: "2026-10-01T12:00:00.000+0000"',
    "resolution: null",
    "links:",
    "  blocks: []",
    "  blocked_by: []",
    "  relates: []",
    "---",
    "",
    "# ACME-412: Export repeating calendar events",
    "",
    "## Description",
    "",
    "Repeating events should appear on every occurrence.",
    "",
  ].join("\n"));
  writeFileSync(join(mirror, ".cursor.json"), JSON.stringify({ lastSync: "2026-10-01T12:00:00Z" }));
  writeFileSync(`${mirror}.versions.tsv`, "v1.1.3\tfalse\t\n");
  writeFileSync(join(state, "judge-faults.json"), JSON.stringify(FAULTS));
  writeFileSync(data, JSON.stringify(PAPERS));
  writeFileSync(cli, [
    'import { readFileSync } from "node:fs";',
    "const [op] = process.argv.slice(2);",
    'if (op === "list") process.stdout.write(readFileSync(' + JSON.stringify(data) + ', "utf8"));',
    'else if (op === "numbers") console.log(' + JSON.stringify(JSON.stringify(NUMBERS)) + ");",
    'else process.stdout.write("# VERDICT made up\\n\\nnote: the whole paper, with one-very-long-unbroken-token-' + "x".repeat(120) + '\\n");',
  ].join("\n"));
  return { CONFIG_UI_JUDGES_CLI: cli, JIRA_BASE_URL: "https://jira.example.test" };
};

test("the Judges page shows drawings, NO and YES columns, ticket links, and fits 390 and 1440 px dark screens", async ({ page }) => {
  await page.setViewportSize({ width: 1440, height: 1100 });
  h = await boot({}, { seedState: stub });
  await page.goto(h.url + "&page=judges");
  const wide = () => page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
  await expect(page.locator("#main article.jp").first()).toBeVisible();
  expect(await page.evaluate(() => document.documentElement.dataset.theme ?? "dark")).toBe("dark");
  if (process.env.SHOT_DIR) await page.screenshot({ path: join(process.env.SHOT_DIR, `${process.env.SHOT_PREFIX ?? "judges"}-1440.png`), fullPage: true });
  await page.setViewportSize({ width: 390, height: 844 });
  if (process.env.SHOT_DIR) await page.screenshot({ path: join(process.env.SHOT_DIR, `${process.env.SHOT_PREFIX ?? "judges"}-390.png`), fullPage: true });
  await page.setViewportSize({ width: 1440, height: 1100 });
  const noCol = page.locator('#main [data-col="no"]');
  const yesCol = page.locator('#main [data-col="yes"]');
  await expect(noCol.locator("article.jp")).toHaveCount(5);
  await expect(yesCol.locator("article.jp")).toHaveCount(5);
  const [noBox, yesBox] = await Promise.all([noCol.boundingBox(), yesCol.boundingBox()]);
  expect(noBox!.x).toBeLessThan(yesBox!.x);
  await expect(page.locator("#main table")).toHaveCount(0);
  await expect(page.locator("#main svg.jn-split")).toHaveCount(1);
  await expect(page.locator("#main svg.jn-weeks")).toHaveCount(1);
  await expect(noCol.locator("article.jp").first()).toContainText("The judge said no: something in the change has to be fixed.");
  await expect(noCol.locator("article.jp").first().locator('a[href="#/status?t=ACME-412"]')).toBeVisible();
  await expect(noCol.locator("article.jp").first().locator('a[href="https://jira.example.test/browse/ACME-412"]')).toBeVisible();
  await expect(noCol.locator("article.jp").nth(1)).toContainText(TK + "77");
  await expect(noCol.locator("article.jp").nth(1).locator(`a[href="#/status?t=${TK}77"]`)).toBeVisible();
  await expect(noCol.locator("article.jp").nth(1).locator(`a[href="https://jira.example.test/browse/${TK}77"]`)).toBeVisible();
  await expect(noCol.locator("article.jp").nth(1).locator("summary")).toHaveCount(0);
  await expect(yesCol.locator("article.jp").first()).toContainText("The judge said yes.");
  await expect(yesCol.locator("article.jp").first()).toContainText("ticket filed");
  await noCol.locator('[data-jp-more="no"]').click();
  await expect(noCol.locator("article.jp")).toHaveCount(7);
  await expect(noCol.locator('[data-jp-more="no"]')).toHaveCount(0);
  await yesCol.locator('[data-jp-more="yes"]').click();
  await expect(yesCol.locator("article.jp")).toHaveCount(6);
  expect(await wide()).toBe(0);
  await page.setViewportSize({ width: 390, height: 844 });
  const [noMob, yesMob] = await Promise.all([noCol.boundingBox(), yesCol.boundingBox()]);
  expect(noMob!.y).toBeLessThan(yesMob!.y);
  expect(Math.abs(noMob!.x - yesMob!.x)).toBeLessThan(4);
  expect(await wide()).toBe(0);
  await noCol.locator("article.jp").first().locator("summary").click();
  await expect(noCol.locator("article.jp").first().locator("pre")).toContainText("the whole paper");
  expect(await wide()).toBe(0);
  await noCol.locator("article.jp").first().locator("a[data-jp-board]").click();
  await expect.poll(() => page.evaluate(() => new URLSearchParams(location.hash.split("?")[1] ?? "").get("t"))).toBe("ACME-412");
  await expect(page.locator("#w21-status")).toHaveAttribute("data-ready", "true");
  await expect(page.locator("#w21-status")).toHaveAttribute("data-view", "ticket");
  await expect(page.locator("#w21-status h1")).toContainText("Export repeating calendar events");
  await expect(page.locator("#w21-status .w21-ticket")).toBeVisible();
  await expect(page.locator("#w21-status")).toContainText("ACME-412");
  await expect(page.locator("#w21-status")).not.toContainText("Not found");
});

test("the Judges page refreshes by itself and keeps taps across repaints", async ({ page }) => {
  test.setTimeout(45_000);
  let dataFile = "";
  h = await boot({}, { seedState: (dir) => { dataFile = join(dir, "judges-papers.json"); return stub(dir); } });
  await page.goto(h.url + "&page=judges");
  const noCol = page.locator('#main [data-col="no"]');
  await expect(noCol.locator("article.jp")).toHaveCount(5);
  await page.evaluate(() => {
    (document.querySelector('#main [data-col="no"] article.jp summary') as HTMLElement).click();
    window.dispatchEvent(new HashChangeEvent("hashchange"));
  });
  await expect(noCol.locator("article.jp").first().locator("pre")).toContainText("the whole paper");
  const opened = page.locator('details[data-paper="made-up-1"]');
  await opened.locator("summary").focus();
  await expect(opened.locator("summary")).toBeFocused();
  await page.waitForResponse((r) => new URL(r.url()).pathname === "/api/judges" && r.status() === 304, { timeout: 20_000 });
  const added = { id: "made-up-new", repo: "demo", pr: 499, branch: "fix/acme-499-live", verdict: "NO-GO", cause: "defect", model: "made-up-large-model", writtenAt: "2026-10-02T09:00:00Z", points: [{ kind: "why", text: "freshly arrived answer", state: "open" }] };
  writeFileSync(dataFile, JSON.stringify([added, ...PAPERS]));
  writeFileSync(join(h.home, ".himmel", "state", "config-ui", "judge-faults.json"), JSON.stringify({ ...FAULTS, note: `${FAULTS.note} ` }));
  await expect(noCol.locator("article.jp").first()).toContainText("demo #499", { timeout: 20_000 });
  await expect(noCol.locator("article.jp").first()).toContainText("freshly arrived answer");
  await expect(opened).toHaveAttribute("open", "");
  await expect(opened.locator("pre")).toContainText("the whole paper");
  await expect(opened.locator("summary")).toBeFocused();
});
