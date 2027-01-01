// Tests: scripts/config-ui/server.ts
// Promise: the Status page data carries one line when API credit is about to lapse unused, and none when it is not.
// Layer: route test.
import { test, expect, afterEach } from "bun:test";
import { execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { creditLine } from "../../lib/api-credit-state.mjs";
import { startServer } from "../server";

const TOKEN = "t".repeat(64);
const DAY = 86400;
const cleanups: (() => void)[] = [];
afterEach(() => { while (cleanups.length) cleanups.pop()!(); });

async function status(remaining: Record<string, string>, daysLeft: number, o: { unread?: string; readingAge?: number; clock?: string; automatic?: boolean; enforce?: boolean } = {}) {
  const dir = mkdtempSync(join(tmpdir(), "status-credit-"));
  const home = join(dir, "home"), root = join(dir, "root");
  mkdirSync(home); mkdirSync(root);
  const now = Date.parse(o.clock ?? "2030-06-01T12:00:00Z") / 1000;
  const config = join(dir, "config.json"), snapshot = join(dir, "snapshot.json");
  const letters = Object.keys(remaining), midnight = now - (now % DAY);
  const identity = (a: string) => ({ organization_id: `org-${a}`, cycle_id: "c" });
  writeFileSync(config, JSON.stringify({ version: 1, enforce_budget: o.enforce ?? false, ledger_path: join(dir, "ledger.json"), accounts: Object.fromEntries(
    [...letters, ...(o.unread ? [o.unread] : [])].map((a) => [a, { ...identity(a), cap_usd: "50.00", reset_at: "2099-01-01T00:00:00Z" }])) }));
  writeFileSync(snapshot, JSON.stringify({ version: 1, accounts: Object.fromEntries(letters.map((a) => [a, { ...identity(a),
    grant_usd: "50.00", remaining_usd: remaining[a], starts_at: midnight - 21 * DAY, expires_at: midnight + daysLeft * DAY, observed_at: now - (o.readingAge ?? 0) * DAY,
    reconciled_spent_usd: "0", exclusive_org: true, discrepancy: false, source: o.automatic ? "automatic-snapshot" : "operator-console-snapshot" }])) }));
  execFileSync("git", ["init", "-q", root]);
  const s = startServer({ onIdle: () => {}, port: 0, root, token: TOKEN, now: () => now * 1000, env: { PATH: process.env.PATH, CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-himmelctl.js"),
    CONFIG_UI_IDLE_MS: "60000", HOME: home, HIMMEL_API_CREDIT_CONFIG: config, HIMMEL_API_CREDIT_SNAPSHOT: snapshot } });
  cleanups.push(() => { s.stop(); rmSync(dir, { recursive: true, force: true }); });
  return (await fetch(`http://127.0.0.1:${s.port}/api/status`, { headers: { "X-Himmel-Token": TOKEN } })).json();
}

test("status route: an account about to lapse with credit unspent is named in one line, a spent one is not", async () => {
  const model = await status({ A: "0", B: "20.00" }, 9);
  expect(model.credit).toMatch(/^API credit will lapse unused: account B loses about \$[789] on \d{1,2} \w+ \(in 9 days\)\.$/);
});

test("status route: every account has its row with credit left and expiry, the spent and the unread one too, up to the last second of a day", async () => {
  for (const clock of ["2030-06-01T00:00:01Z", "2030-06-01T23:59:59Z"]) {
    const { creditAccounts } = await status({ A: "0", B: "20.00" }, 9, { unread: "C", clock });
    expect(creditAccounts).toEqual([
      { account: "A", state: "ok", remaining_usd: "0.000000", grant_usd: "50.000000", expires_on: "2030-06-10", days_left: 9, alert: false },
      { account: "B", state: "ok", remaining_usd: "20.000000", grant_usd: "50.000000", expires_on: "2030-06-10", days_left: 9, alert: true },
      { account: "C", state: "no-reading" },
    ]);
  }
});

test("status route: a stale automatic reading says that named calls are refused, only where the budget is enforced", async () => {
  const stale = { automatic: true, readingAge: 0.5 };
  expect((await status({ A: "20.00" }, 9, { ...stale, enforce: true })).creditAccounts).toEqual([{ account: "A", state: "invalid-reading", named_calls_refused: true }]);
  expect((await status({ A: "20.00" }, 9, stale)).creditAccounts).toEqual([{ account: "A", state: "invalid-reading" }]);
  expect((await status({ A: "20.00" }, 9, { ...stale, readingAge: -0.5, enforce: true })).creditAccounts).toEqual([{ account: "A", state: "invalid-reading" }]);
});

test("status route: an account with no reading is said to be unread, alone or beside one about to lapse", async () => {
  expect((await status({ A: "0" }, 9, { unread: "C" })).credit).toBe("API credit could not be read, so it is not known whether any is about to lapse.");
  expect((await status({ B: "20.00" }, 9, { unread: "C" })).credit).toMatch(/\(in 9 days\)\. Some credit could not be read\.$/);
});

test("status route: a line from an old reading says how old it is", async () => {
  expect((await status({ B: "20.00" }, 9, { readingAge: 3 })).credit).toMatch(/\(in 9 days, by a reading 3 days old\)\.$/);
});

test("status line: a loss under a dollar is not rounded up to one", () => {
  const row = { account: "B", state: "ok", alert: true, days_left: 1, expires_on: "2030-06-09", projected_unused_usd: "0.30" };
  expect(creditLine({ verdict: "PROCEED", accounts: [row] })).toBe("API credit will lapse unused: account B loses under $1 on 9 June (in 1 day).");
});

test("status route: no line when the credit is spent", async () => {
  expect((await status({ A: "0" }, 9)).credit).toBeUndefined();
});

test("status route: no line yet when the lapse is more than two weeks away", async () => {
  expect((await status({ B: "50.00" }, 40)).credit).toBeUndefined();
});

test("status line: credit that cannot be read says so instead of staying silent", () => {
  expect(creditLine({ verdict: "BANK-UNKNOWN", reason: "unreadable-state", accounts: [] })).toContain("could not be read");
});
