// Tests: scripts/config-ui/server.ts, scripts/config-ui/public/cost.js
// Promise: the web pages show no API credit, also when this machine holds a reading of an account that is about to lapse unspent.
// Layer: route and render test.
import { test, expect, afterEach } from "bun:test";
import { execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { creditExpiry } from "../../lib/api-credit-state.mjs";
import { renderCost } from "../public/cost.js";
import { startServer } from "../server";

const TOKEN = "t".repeat(64);
const DAY = 86400;
const cleanups: (() => void)[] = [];
afterEach(() => { while (cleanups.length) cleanups.pop()!(); });

function boot() {
  const dir = mkdtempSync(join(tmpdir(), "no-api-credit-"));
  const home = join(dir, "home"), root = join(dir, "root"), store = join(dir, "usage");
  for (const d of [home, root, store]) mkdirSync(d);
  const now = Math.floor(Date.now() / 1000), config = join(dir, "config.json"), snapshot = join(dir, "snapshot.json");
  const identity = { organization_id: "org-B", cycle_id: "c" };
  writeFileSync(config, JSON.stringify({ version: 1, ledger_path: join(dir, "ledger.json"), accounts: { B: { ...identity, cap_usd: "50.00", reset_at: "2099-01-01T00:00:00Z" } } }));
  writeFileSync(snapshot, JSON.stringify({ version: 1, accounts: { B: { ...identity, grant_usd: "50.00", remaining_usd: "20.00", starts_at: now - 21 * DAY, expires_at: now + 9 * DAY,
    observed_at: now, reconciled_spent_usd: "0", exclusive_org: true, discrepancy: false, source: "operator-console-snapshot" } } }));
  execFileSync("git", ["init", "-q", root]);
  const env = { PATH: process.env.PATH, CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-himmelctl.js"), CONFIG_UI_IDLE_MS: "60000", HOME: home,
    HIMMEL_USAGE_STORE: store, HIMMEL_API_CREDIT_CONFIG: config, HIMMEL_API_CREDIT_SNAPSHOT: snapshot };
  const s = startServer({ onIdle: () => {}, port: 0, root, token: TOKEN, env });
  cleanups.push(() => { s.stop(); rmSync(dir, { recursive: true, force: true }); });
  return { env, get: async (path: string) => (await fetch(`http://127.0.0.1:${s.port}${path}`, { headers: { "X-Himmel-Token": TOKEN } })).json() };
}

test("the Status and the Cost data hold no API credit beside a reading that is about to lapse", async () => {
  const { env, get } = boot();
  expect(creditExpiry(env).accounts).toMatchObject([{ account: "B", state: "ok", alert: true }]);
  const status = await get("/api/status"), cost = await get("/api/cost");
  expect(status.sources).toBeDefined();
  expect(cost.state).toBeDefined();
  expect(Object.keys(status).filter((k) => /credit/i.test(k))).toEqual([]);
  expect(Object.keys(cost).filter((k) => /credit/i.test(k))).toEqual([]);
});

test("the Cost page draws no API credit card, also from data that holds one", () => {
  const html = renderCost({ state: "nodata", phases: [], models: [], calls: 0, basis: "b", coverageNote: "c", credit: creditExpiry(boot().env) }, { open: [] });
  expect(html).not.toBe("");
  expect(html).not.toMatch(/API credit|data-credit/);
});
