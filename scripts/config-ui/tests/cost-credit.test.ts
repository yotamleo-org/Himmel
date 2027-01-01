// Tests: scripts/config-ui/public/cost.js
// Promise: the Cost page lists every API account with remaining credit and expiry, marks the one about to expire unspent, and says unknown when the credit cannot be read.
// Layer: route and render test.
import { test, expect, afterEach } from "bun:test";
import { execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { renderCost } from "../public/cost.js";
import { startServer } from "../server";

const TOKEN = "t".repeat(64);
const DAY = 86400;
const cleanups: (() => void)[] = [];
afterEach(() => { while (cleanups.length) cleanups.pop()!(); });

function boot(remaining: Record<string, string>) {
  const dir = mkdtempSync(join(tmpdir(), "cost-credit-"));
  const home = join(dir, "home"), root = join(dir, "root"), store = join(dir, "usage");
  mkdirSync(home); mkdirSync(root); mkdirSync(store);
  const now = Math.floor(Date.now() / 1000);
  const config = join(dir, "config.json"), snapshot = join(dir, "snapshot.json");
  const letters = Object.keys(remaining);
  const identity = (a: string) => ({ organization_id: `org-${a}`, cycle_id: "c" });
  writeFileSync(config, JSON.stringify({ version: 1, ledger_path: join(dir, "ledger.json"), accounts: Object.fromEntries(
    letters.map((a) => [a, { ...identity(a), cap_usd: "50.00", reset_at: "2099-01-01T00:00:00Z" }])) }));
  writeFileSync(snapshot, JSON.stringify({ version: 1, accounts: Object.fromEntries(letters.map((a) => [a, { ...identity(a),
    grant_usd: "50.00", remaining_usd: remaining[a], starts_at: now - 21 * DAY, expires_at: now + 9 * DAY, observed_at: now,
    reconciled_spent_usd: "0", exclusive_org: true, discrepancy: false, source: "operator-console-snapshot" }])) }));
  execFileSync("git", ["init", "-q", root]);
  const s = startServer({ onIdle: () => {}, port: 0, root, token: TOKEN, env: { PATH: process.env.PATH, CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-himmelctl.js"),
    CONFIG_UI_IDLE_MS: "60000", HOME: home, HIMMEL_USAGE_STORE: store, HIMMEL_API_CREDIT_CONFIG: config, HIMMEL_API_CREDIT_SNAPSHOT: snapshot } });
  cleanups.push(() => { s.stop(); rmSync(dir, { recursive: true, force: true }); });
  return `http://127.0.0.1:${s.port}`;
}

test("cost route: an account expiring in 9 days with 40 percent unspent is an alert row, a spent one is not", async () => {
  const base = boot({ A: "0", B: "20.00" });
  const model = await (await fetch(`${base}/api/cost`, { headers: { "X-Himmel-Token": TOKEN } })).json();
  const html = renderCost(model, { open: [] });
  expect(html).toMatch(/data-credit="B" data-state="alert"><td>B<\/td><td><span class="pill warn">/);
  expect(html).toMatch(/data-credit="A" data-state="ok"/);
  expect(html.match(/spend before it lapses/g)).toHaveLength(1);
});

test("cost page: an unreadable credit file says unknown", () => {
  const html = renderCost({ state: "nodata", phases: [], models: [], calls: 0, basis: "b", coverageNote: "c", credit: { verdict: "BANK-UNKNOWN", reason: "unreadable-state", accounts: [] } }, {});
  expect(html).toContain("unknown (unreadable-state)");
  expect(html).not.toContain("on track");
});
