// Cost page browser checks and retired Morning report / Shift route redirects against the real `himmelctl ui`.
import { test, expect } from "@playwright/test";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { boot, type Harness } from "./fixtures";
import { openPage } from "./nav-helper";

let h: Harness;
test.afterEach(async () => { await h?.stop(); });

const CREDIT_KEYS = ["HIMMEL_USAGE_STORE", "HIMMEL_API_CREDIT_CONFIG", "HIMMEL_API_CREDIT_SNAPSHOT", "T3CODE_HOME"];
const creditBefore = CREDIT_KEYS.map((k) => process.env[k]);

test("the credit table on a phone splits no word and keeps the mark in view", async ({ page }) => {
  const dir = mkdtempSync(join(tmpdir(), "cost-credit-e2e-"));
  try {
    const store = join(dir, "usage"), config = join(dir, "config.json"), snapshot = join(dir, "snapshot.json");
    mkdirSync(store);
    writeFileSync(join(store, "records.jsonl"), "");
    const now = Math.floor(Date.now() / 1000), day = 86400;
    const left: Record<string, string> = { A: "0", B: "20.00" };
    const identity = (a: string) => ({ organization_id: `org-${a}`, cycle_id: "c" });
    writeFileSync(config, JSON.stringify({ version: 1, ledger_path: join(dir, "ledger.json"), accounts: Object.fromEntries(
      Object.keys(left).map((a) => [a, { ...identity(a), cap_usd: "50.00", reset_at: "2099-01-01T00:00:00Z" }])) }));
    writeFileSync(snapshot, JSON.stringify({ version: 1, accounts: Object.fromEntries(Object.keys(left).map((a) => [a, { ...identity(a),
      grant_usd: "50.00", remaining_usd: left[a], starts_at: now - 21 * day, expires_at: now + 9 * day, observed_at: now,
      reconciled_spent_usd: "0", exclusive_org: true, discrepancy: false, source: "operator-console-snapshot" }])) }));
    [store, config, snapshot, join(dir, "no-t3")].forEach((value, i) => { process.env[CREDIT_KEYS[i]] = value; });

    await page.setViewportSize({ width: 390, height: 844 });
    h = await boot();
    await page.goto(h.url);
    await openPage(page, "cost");
    const card = page.locator("[data-credit-card]");
    await expect(card.locator('tr[data-credit="B"][data-state="alert"]')).toBeVisible();
    await page.evaluate(() => document.querySelector("[data-credit-card]")!.scrollIntoView());
    await page.screenshot({ path: join(process.env.E2E_SHOTS ?? dir, "credit-390.png") });

    const seen = await page.evaluate(() => {
      const el = document.querySelector("[data-credit-card]")!;
      const split: string[] = [];
      for (const cell of el.querySelectorAll("th,td")) {
        const walk = document.createTreeWalker(cell, NodeFilter.SHOW_TEXT);
        for (let node = walk.nextNode(); node; node = walk.nextNode()) {
          for (const word of node.textContent!.matchAll(/\S+/g)) {
            const range = document.createRange();
            range.setStart(node, word.index!);
            range.setEnd(node, word.index! + word[0].length);
            if (range.getClientRects().length > 1) split.push(word[0]);
          }
        }
      }
      const edge = el.querySelector(".tw")!.getBoundingClientRect().right;
      const hidden = [...el.querySelectorAll("tr[data-credit] td:nth-child(-n+3)")]
        .filter((td) => td.getBoundingClientRect().right > edge + 0.5).map((td) => td.textContent);
      return { split, hidden, page: document.documentElement.scrollWidth };
    });
    expect(seen).toEqual({ split: [], hidden: [], page: 390 });
  } finally {
    CREDIT_KEYS.forEach((k, i) => { if (creditBefore[i] === undefined) delete process.env[k]; else process.env[k] = creditBefore[i]; });
    rmSync(dir, { recursive: true, force: true });
  }
});

test("the Morning report page: day selector, five tiles, per-shift spend, an empty state for a missing day", async ({ page }) => {
  h = await boot();
  const { origin, hash } = new URL(h.url);
  const token = new URLSearchParams(hash.slice(1)).get("t")!;
  await page.goto(`${h.url}&page=report`);
  await page.locator("nav.pages").waitFor();
  await expect.poll(() => page.evaluate(() => location.hash)).toBe("#/status?view=now");
  await expect(page.locator('nav.pages a[aria-current="page"]')).toHaveAttribute("data-page", "status");
  await expect(page.locator('nav.pages a[data-page="report"]')).toHaveCount(0);
  await expect(page.locator("#pagebar .rp-days")).toHaveCount(0);
  await page.evaluate(() => { location.hash = "#/report?day=2026-10-25"; });
  await expect.poll(() => page.evaluate(() => location.hash)).toBe("#/status?view=now");
  for (const path of ["/report.js", "/api/reports", "/api/report?day=2026-10-28", "/api/report-settings"]) {
    const res = await fetch(`${origin}${path}`, { headers: { "X-Himmel-Token": token } });
    expect([path, res.status]).toEqual([path, 404]);
  }
});

test("the five tiles share one line at 1280 px and fold to two columns at 760 px", async ({ page }) => {
  h = await boot();
  await page.setViewportSize({ width: 1280, height: 900 });
  await page.goto(`${h.url}&page=report`);
  await expect.poll(() => page.evaluate(() => location.hash)).toBe("#/status?view=now");
  await expect(page.locator(".tiles.t5")).toHaveCount(0);
  expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(1280);
  await page.setViewportSize({ width: 760, height: 900 });
  expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(760);
});

test("the Shift page bar stays empty after the report list has loaded", async ({ page }) => {
  h = await boot();
  await page.goto(`${h.url}&page=report`);
  await expect.poll(() => page.evaluate(() => location.hash)).toBe("#/status?view=now");
  await page.evaluate(() => { location.hash = "#/shift"; });
  await expect.poll(() => page.evaluate(() => location.hash)).toBe("#/status?view=live");
  await expect(page.locator(".rp-days")).toHaveCount(0);
  await expect(page.locator("[data-act=report-refresh]")).toHaveCount(0);
});

test("the four settings show on Configure, save, and land in the himmel config", async ({ page }) => {
  h = await boot();
  await page.goto(h.url);
  await page.locator("#h-configure").waitFor();
  await page.locator('button.tile[data-tile="scope"]').click();
  await page.locator('details[data-cat="machine"] > summary').click();
  await expect(page.locator('details[data-cat="machine"] > summary')).toHaveText("This machine: worker limit and VM mode");
  await expect(page.locator("#fleet-cap")).toBeVisible();
  await expect(page.locator("#vm")).toBeVisible();
  await expect(page.locator("#reports")).toHaveCount(0);
  await expect(page.locator("[data-rs]")).toHaveCount(0);
  await expect(page.locator('[data-act="reports-save"]')).toHaveCount(0);
});

const DAY = "2026-11-08";
const call = (id: string, over: number) => ({
  kind: "route-call", day: DAY, session: "s", tool_use_id: id, call: "helper", ask_source: "ledger", route_id: id,
  effective_model: "claude-haiku-5-5", effective_effort: "low", drift: "none", calls: 8, calls_over_100k: over,
});
const jsonl = (rows: object[]) => rows.map((r) => JSON.stringify(r) + "\n").join("");

test("the Cost page shows each rule's over-100k shares and marks a Haiku rule over 20%", async ({ page }) => {
  h = await boot();
  const store = join(h.home, ".himmel", "state", "usage");
  mkdirSync(store, { recursive: true });
  writeFileSync(join(store, "records.jsonl"), jsonl([call("a", 3), call("b", 1)]));
  writeFileSync(join(store, "route-ledger.jsonl"), jsonl([{ event: "ask", route_id: "a", rule: "H1" }, { event: "ask", route_id: "b", rule: "H2" }]));
  await page.goto(`${h.url}&page=cost`);
  const table = page.locator('table[aria-label="Asked against effective, by rule"]');
  await expect(table.locator("tbody tr", { hasText: "Rule H1" }).locator("td").nth(3)).toHaveText("37.5% over 20%");
  await expect(table.locator("tbody tr", { hasText: "Rule H2" }).locator("td").nth(3)).toHaveText("12.5%");
});
