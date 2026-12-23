import { test, expect } from "@playwright/test";
import { mkdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { boot, type Harness } from "./fixtures";

let h: Harness;
test.afterEach(async () => { await h?.stop(); });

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
