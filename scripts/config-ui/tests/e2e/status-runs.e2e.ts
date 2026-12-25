// Tests: scripts/config-ui/public/status-ticket.js
// Promise: a ticket's page shows its recorded test runs from the state database with honest proven vs not-proven verdicts, and shows none recorded when a ticket has no runs.
import { test, expect } from "@playwright/test";
import { boot, type Harness } from "./fixtures";
import { execFileSync } from "node:child_process";
import { join } from "node:path";
// @ts-ignore plain ESM modules
import { openWriter, transact } from "../../../state/db.mjs";
// @ts-ignore plain ESM fixture
import { HEAD } from "../../../state/tests/status-fixture.mjs";

const FIXTURE = join(__dirname, "../../../state/tests/status-fixture.mjs");
const SHA_B = "b".repeat(40);
const LOG_SUM = "c".repeat(64);

let h: Harness;
test.afterEach(async () => { await h?.stop(); });

test("the ticket page shows recorded test runs per ticket and says not proven when none exist", async ({ page }) => {
  const problems: string[] = [];
  const isSignIn = (url: string) => url.endsWith("/api/fleet-token");
  page.on("console", (m) => { if (m.type() === "error" && !isSignIn(m.location().url)) problems.push(`console: ${m.text()}`); });
  page.on("pageerror", (e) => problems.push(`pageerror: ${e.message}`));

  h = await boot({}, {
    seedState: (dir) => {
      const seeded = JSON.parse(execFileSync(process.execPath, [FIXTURE, dir, "populated"], { encoding: "utf8" }));
      const db = openWriter(seeded.dbPath);
      try {
        transact(db, (tx: any) => {
          const r1 = tx.append({
            kind: "row.open", subject: "r-901", actor: "import-runs", actor_role: "cron", trust: "exec", source: "row",
            source_key: "row-r-901-0-open",
            body: {
              id: "r-901", type: "run",
              data: {
                run_id: "run-clean", ticket: "PROJ-1", commit: HEAD, dirty: false, place: "vm-1",
                started: "2026-12-25T11:00:00.000Z", ended: "2026-12-25T11:02:00.000Z", rc: 0,
                suites: ["scripts/state/test-state-rows.sh"], results: { "scripts/state/test-state-rows.sh": "PASS" },
                sha256: LOG_SUM, for: "builder: clean run",
              },
            },
          });
          tx.append({
            kind: "row.set", subject: "r-901", actor: "import-runs", actor_role: "cron", trust: "exec", source: "row",
            source_key: `row-r-901-${r1.id}-green`,
            body: { id: "r-901", prev: r1.id, state: "green" },
          });
          const r2 = tx.append({
            kind: "row.open", subject: "r-902", actor: "import-runs", actor_role: "cron", trust: "exec", source: "row",
            source_key: "row-r-902-0-open",
            body: {
              id: "r-902", type: "run",
              data: {
                run_id: "run-dirty-red", ticket: "PROJ-1", commit: SHA_B, dirty: true, place: "vm-2",
                started: "2026-12-25T10:00:00.000Z", ended: "2026-12-25T10:03:00.000Z", rc: 1,
                suites: ["scripts/state/test-state-rows.sh"], results: { "scripts/state/test-state-rows.sh": "FAIL" },
                sha256: LOG_SUM, for: "builder: red trial",
              },
            },
          });
          tx.append({
            kind: "row.set", subject: "r-902", actor: "import-runs", actor_role: "cron", trust: "exec", source: "row",
            source_key: `row-r-902-${r2.id}-red`,
            body: { id: "r-902", prev: r2.id, state: "red" },
          });
        }, { rows: true });
      } finally { db.close(); }
      return seeded.env;
    },
  });

  await page.goto(`${h.url}&page=status`);
  await expect(page.locator("#w21-status")).toHaveAttribute("data-ready", "true");
  await page.evaluate(() => { location.hash = "#/status?t=PROJ-1"; });
  const pane = page.locator('[data-pane="runs"]');
  await expect(pane).toBeVisible();
  await expect(pane.locator('[data-run="run-clean"]')).toContainText("Proven green");
  await expect(pane.locator('[data-run="run-clean"]')).toContainText("1/1 passed");
  await expect(pane.locator('[data-run="run-dirty-red"]')).toContainText("Red");
  await expect(pane.locator('[data-run="run-dirty-red"]')).toContainText("uncommitted or patch");

  await page.evaluate(() => { location.hash = "#/status?t=PROJ-2"; });
  await expect(page.locator('[data-pane="runs"]')).toContainText("No test runs recorded — not proven.");
  expect(problems).toEqual([]);
});
