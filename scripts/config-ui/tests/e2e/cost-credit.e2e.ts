// Tests: scripts/config-ui/public/cost.js, scripts/config-ui/public/app.css
// Promise: at 390 px the API credit table keeps every word whole, shows account, mark and amount left without swiping, and does not widen the page.
// Layer: browser test on the real page with made-up credit files.
import { test, expect } from "@playwright/test";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { boot, type Harness } from "./fixtures";
import { openPage } from "./nav-helper";

const KEYS = ["HIMMEL_USAGE_STORE", "HIMMEL_API_CREDIT_CONFIG", "HIMMEL_API_CREDIT_SNAPSHOT", "T3CODE_HOME"];
const before = KEYS.map((k) => process.env[k]);
let h: Harness | undefined;
let dir = "";
test.afterEach(async () => {
  await h?.stop();
  KEYS.forEach((k, i) => { if (before[i] === undefined) delete process.env[k]; else process.env[k] = before[i]; });
  rmSync(dir, { recursive: true, force: true });
});

test("the credit table on a phone splits no word and keeps the mark in view", async ({ page }) => {
  dir = mkdtempSync(join(tmpdir(), "cost-credit-e2e-"));
  const store = join(dir, "usage"), config = join(dir, "config.json"), snapshot = join(dir, "snapshot.json");
  mkdirSync(store);
  writeFileSync(join(store, "records.jsonl"), "");
  const now = Math.floor(Date.now() / 1000), day = 86400;
  const left: Record<string, string> = { A: "0", C: "80.00" };
  const identity = (a: string) => ({ organization_id: `org-${a}`, cycle_id: "c" });
  writeFileSync(config, JSON.stringify({ version: 1, ledger_path: join(dir, "ledger.json"), accounts: Object.fromEntries(
    Object.keys(left).map((a) => [a, { ...identity(a), cap_usd: "200.00", reset_at: "2099-01-01T00:00:00Z" }])) }));
  writeFileSync(snapshot, JSON.stringify({ version: 1, accounts: Object.fromEntries(Object.keys(left).map((a) => [a, { ...identity(a),
    grant_usd: "200.00", remaining_usd: left[a], starts_at: now - 21 * day, expires_at: now + 9 * day, observed_at: now }])) }));
  [store, config, snapshot, join(dir, "no-t3")].forEach((value, i) => { process.env[KEYS[i]] = value; });

  await page.setViewportSize({ width: 390, height: 844 });
  h = await boot();
  await page.goto(h.url);
  await openPage(page, "cost");
  const card = page.locator("[data-credit-card]");
  await expect(card.locator('tr[data-credit="C"][data-state="alert"]')).toBeVisible();
  await card.scrollIntoViewIfNeeded();
  await page.screenshot({ path: join(process.env.E2E_SHOTS ?? dir, "credit-390.png") });

  const seen = await card.evaluate((el) => {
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
});
