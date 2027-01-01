// Promise: an open Status or Fleet page shows a change without a reload, counts since the server's last answer, says so when the server is silent, gone or has another key, and recovers by itself after a restart.
import { test, expect, type Page, type Route } from "@playwright/test";
import { execFileSync, spawn, type ChildProcess } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { FLEET, fleetFixture } from "../agui-fleet-fixture";
import { aguiBuilt } from "./agui-fixtures";
import { buildFeed, noMoves } from "./fixtures";

const STATUS_FIXTURE = join(__dirname, "../../../state/tests/status-fixture.mjs"), SERVER = join(__dirname, "../../server.ts");
const KEY = "a".repeat(64), OTHER_KEY = "b".repeat(64);
let dir = "", child: ChildProcess | null = null;
test.beforeEach(() => { dir = mkdtempSync(join(tmpdir(), "lost-server-e2e-")); });
test.afterEach(async () => { await stop(); rmSync(dir, { recursive: true, force: true }); });

async function stop() {
  const was = child;
  child = null;
  if (!was || was.exitCode !== null) return;
  const gone = new Promise((done) => was.once("exit", done));
  process.kill(-was.pid!, "SIGKILL");
  await gone;
}
/** The real server as the service runs it: its key stays in a file, so it is the same after a restart. */
function service(extra: Record<string, string>) {
  const home = join(dir, "home"), keyFile = join(home, ".himmel", "state", "ui-token"), feed = join(dir, "feed.json");
  mkdirSync(join(home, ".himmel", "state"), { recursive: true });
  writeFileSync(feed, JSON.stringify(buildFeed()));
  const env: Record<string, string | undefined> = {
    ...process.env, HOME: home, HIMMEL_POLICY_FOLLOWS_HOME: "1", HIMMEL_LUNA_CONFIG_PATH: join(home, ".himmel", "config.json"), HIMMEL_CONFIG_AUDIT_ENV_FILE: join(home, "fixture.env"),
    CONFIG_UI_HIMMELCTL: join(__dirname, "e2e-stub.js"), E2E_FEED: feed, STUB_ARGV: join(dir, "argv"), HIMMEL_SECRETS_KEYRING: "off", HIMMEL_PROMETHEUS_URL: "http://127.0.0.1:1", HIMMEL_FLOW_EXPORTER_PORT: "1",
    TRACKER: "jira", HANDOVER_DIR: join(dir, "handover"), ...extra,
  };
  for (const k of Object.keys(env)) if (k === "CADENCE_USAGE_LEDGER" || k === "CLAUDECODE" || k.startsWith("CLAUDE_CODE_")) delete env[k];
  let port = "0";
  return async (key = KEY) => {
    writeFileSync(keyFile, `${key}\n`, { mode: 0o600 });
    const started = child = spawn("bun", [SERVER, "--service", "--port", port], { env: env as NodeJS.ProcessEnv, stdio: ["ignore", "pipe", "pipe"], detached: true });
    port = await new Promise<string>((ok, fail) => {
      let out = "", err = "";
      started.stderr!.on("data", (d) => (err += d));
      started.stdout!.on("data", (d) => { const m = /http:\/\/127\.0\.0\.1:(\d+)/.exec(out += d); if (m) ok(m[1]); });
      started.on("exit", (c) => fail(new Error(`the server ended with ${c}: ${err}`)));
    });
    return `http://127.0.0.1:${port}`;
  };
}
/** Holds the answers of one read back until it is let go: a server that takes the question and stays silent. */
async function silence(page: Page, path: string) {
  let on = false, held: Route[] = [];
  await page.route((u) => u.pathname === path && !u.searchParams.has("part"), (route) => { if (on) held.push(route); else return route.fallback(); });
  return { begin: () => { on = true; }, held: () => held.length, end: async () => { on = false; for (const r of held.splice(0)) await r.abort(); } };
}
/** The server may keep one status answer for a minute. */
const SERVER_KEEPS_MS = 60_000;
/** Lets the page's clock run until `check` holds: the page asks by its clock, the server answers in real time. */
const until = (page: Page, check: () => Promise<void>, step = 10_000, timeout = 40_000) =>
  expect(async () => { await page.clock.runFor(step); await check(); }).toPass({ timeout });

test("the Status page follows the server and recovers after silence, a restart and a key that no longer counts", async ({ page }) => {
  test.setTimeout(210_000);
  const seed = (mode: string) => JSON.parse(execFileSync(process.execPath, [STATUS_FIXTURE, dir, mode], { encoding: "utf8" })).env;
  const start = service({ GH_REPO: "o/n", HIMMEL_STATUS_OPERATOR_VIEW: "on", ...seed("populated"), ...seed("sources") });
  const prs = join(dir, "gh-prs.json"), ticket = join(dir, "jira-copy", "PROJ-5.md");
  writeFileSync(prs, JSON.stringify([...JSON.parse(readFileSync(prs, "utf8")), { number: 41, title: "feat: [PROJ-5] folders", headRefName: "", author: { login: "human", is_bot: false }, mergeable: "MERGEABLE", statusCheckRollup: [] }]));
  await page.clock.install();
  await noMoves(page);
  const status = page.locator("#w21-status"), line = page.locator(".w21-src"), quiet = await silence(page, "/api/status"), base = await start();
  await page.goto(`${base}/#t=${KEY}&page=status`);
  await expect(status).toHaveAttribute("data-ready", "true");
  await page.evaluate(() => { location.hash = "#/status?view=live&v=v1.9.1"; });
  await expect(line).toContainText("The server last answered less than a minute ago.");
  await expect(line).toContainText("CI records of the last hour");
  await expect(status).toContainText("Import events from a file");
  await until(page, () => expect(status).toContainText("PR #41", { timeout: 1_000 }));

  writeFileSync(ticket, readFileSync(ticket, "utf8").replaceAll("Import events from a file", "Import events from a folder"));
  writeFileSync(join(dir, "jira-copy", ".cursor.json"), JSON.stringify({ lastSync: new Date().toISOString() }));
  await until(page, () => expect(status).toContainText("Import events from a folder", { timeout: 1_000 }), 2_000, SERVER_KEEPS_MS + 20_000);

  quiet.begin();
  await page.clock.runFor(11_000);
  await expect.poll(quiet.held).toBe(1);
  await expect(line).not.toContainText("does not answer");
  await page.clock.runFor(21_000);
  await expect(line).toContainText("The server does not answer. This is the last good read.");
  await quiet.end();
  await until(page, () => expect(line).not.toContainText("does not answer", { timeout: 1_000 }));

  await stop();
  await until(page, () => expect(line).toContainText("The server does not answer.", { timeout: 1_000 }));
  await page.clock.runFor(125_000);
  await expect(line).toContainText(/The last good answer came [2-4] minutes ago\./);
  await expect(status).toContainText("Import events from a folder");
  await start();
  await until(page, () => expect(line).toContainText("The server last answered less than a minute ago.", { timeout: 1_000 }));

  await stop();
  await start(OTHER_KEY);
  await until(page, () => expect(line).toContainText("This link's key no longer works", { timeout: 1_000 }));
  await stop();
  await start();
  await until(page, () => expect(line).not.toContainText("no longer works", { timeout: 1_000 }));
});

test("the Fleet page follows the server and recovers after silence, a restart and a key that no longer counts", async ({ page }) => {
  test.skip(!aguiBuilt(), "agui-web/dist is not built: cd scripts/config-ui/agui-web && bun install && bun run build");
  test.setTimeout(150_000);
  const fx = fleetFixture(dir), start = service(fx.env);
  await page.clock.install();
  const quiet = await silence(page, "/api/agui/fleet"), base = await start(), head = page.locator("header.top"), stopped = page.locator(".fleet-stale");
  const row = (m: { name: string }) => page.locator(`[id="fleet-${m.name}"]`);
  const age = async () => Number(/the server answered (\d+)s ago/.exec((await head.textContent()) ?? "")?.[1] ?? NaN);
  await page.goto(`${base}/agui/#t=${KEY}`);
  await expect(row(FLEET.worker)).toBeVisible();
  await expect(row(FLEET.idle)).toBeVisible();

  writeFileSync(fx.pgrep, `#!/bin/sh\nprintf '%s\\n' ${[FLEET.console, FLEET.worker, FLEET.wrapped].map((m) => m.pid).join(" ")}\n`, { mode: 0o755 });
  await until(page, () => expect(row(FLEET.idle)).toHaveCount(0, { timeout: 1_000 }), 6_000);

  quiet.begin();
  await page.clock.runFor(6_000);
  await expect.poll(quiet.held).toBe(1);
  const before = await age();
  await page.clock.runFor(10_000);
  expect(await age()).toBeGreaterThanOrEqual(before + 10);
  await expect(stopped).toHaveCount(0);
  await page.clock.runFor(20_000);
  await expect(stopped).toContainText("The fleet view stopped: the server does not answer.");
  await expect(row(FLEET.worker)).toBeVisible();
  await quiet.end();
  const back = () => expect(stopped).toHaveCount(0, { timeout: 1_000 });
  await until(page, back, 31_000);

  await stop();
  await until(page, () => expect(stopped).toBeVisible({ timeout: 1_000 }), 31_000);
  await start();
  await until(page, back, 31_000);

  await stop();
  await start(OTHER_KEY);
  await until(page, () => expect(stopped).toContainText("This link's key no longer works", { timeout: 1_000 }), 31_000);
  await stop();
  await start();
  await until(page, back, 31_000);
});
