// Journey J3: the Configure page (it replaced Settings and Setup) with its four group tiles, and the Board follows the tracker source.
import { spawn, type ChildProcess } from "node:child_process";
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { test, expect, type Page, type Locator } from "@playwright/test";
import { boot, buildFeed, stopChild, type Harness, type TrackerKind } from "./fixtures";
import { openArea } from "./nav-helper";
import { randomBytes, scryptSync } from "node:crypto";
import { stubKeyring } from "../keyring-stub";

const OPERATOR_CLEAN = join(__dirname, "../../../himmelctl/test/fixtures/operator-proc-clean");
function sessionStub(dir: string) {
  const password = "pw-" + randomBytes(12).toString("hex"), salt = randomBytes(16).toString("hex");
  const keyring = stubKeyring(dir);
  keyring.put("HIMMEL_UI_LOGIN", JSON.stringify({ user: "operator", salt, hash: scryptSync(password, salt, 64).toString("hex") }));
  const cookie = async (base: string) => {
    const r = await fetch(`${base}/api/login`, { method: "POST", headers: { "content-type": "application/json", origin: base }, body: JSON.stringify({ user: "operator", password }) });
    return (r.headers.get("set-cookie") ?? "").split(";")[0];
  };
  return { env: keyring.env, cookie, password };
}

let h: Harness;
test.afterEach(async () => { await h?.stop(); });

const GRAPH_SEAMS = ["PATH", "KSTUB_STORE", "DBUS_SESSION_BUS_ADDRESS", "HIMMEL_POLICY_FOLLOWS_HOME", "HIMMELCTL_OPERATOR_PROC", "HIMMEL_CONFIG_AUDIT_DIR", "HIMMEL_CONFIG_AUDIT_ENV_FILE", "HIMMEL_CONFIG_ALERT_CMD", "HIMMEL_TEST_FIXTURE", "HIMMEL_API_CREDIT_CONFIG", "GRAPH_CHOICES_CRONTAB", "CADENCE_ALERT_DEDUPE_DIR"];
let graphUndo: (() => void) | null = null;
test.afterEach(() => { graphUndo?.(); graphUndo = null; });
function graphSeams() {
  const dir = mkdtempSync(join(tmpdir(), "cfgui-graph-")), kept = Object.fromEntries(GRAPH_SEAMS.map((k) => [k, process.env[k]]));
  writeFileSync(join(dir, "fixture.env"), "ANTHROPIC_API_KEY=sk-ant-api03-PLANTED\n");
  writeFileSync(join(dir, "stub.sh"), "#!/bin/sh\nexit 1\n");
  chmodSync(join(dir, "stub.sh"), 0o755);
  const login = sessionStub(dir);
  Object.assign(process.env, login.env, { HIMMEL_POLICY_FOLLOWS_HOME: "1", HIMMELCTL_OPERATOR_PROC: OPERATOR_CLEAN, HIMMEL_CONFIG_AUDIT_DIR: join(dir, "audit"),
    HIMMEL_CONFIG_AUDIT_ENV_FILE: join(dir, "fixture.env"), HIMMEL_CONFIG_ALERT_CMD: join(dir, "stub.sh"), HIMMEL_TEST_FIXTURE: "1",
    HIMMEL_API_CREDIT_CONFIG: join(dir, "no-roster.json"), GRAPH_CHOICES_CRONTAB: join(dir, "stub.sh"), CADENCE_ALERT_DEDUPE_DIR: join(dir, "dedupe") });
  graphUndo = () => {
    for (const k of GRAPH_SEAMS) { if (kept[k] === undefined) delete process.env[k]; else process.env[k] = kept[k]; }
    rmSync(dir, { recursive: true, force: true });
  };
  return login;
}
async function signIn(page: Page, login: ReturnType<typeof graphSeams>) {
  const base = new URL(h.url).origin;
  const [name, ...value] = (await login.cookie(base)).split("=");
  await page.context().addCookies([{ name, value: value.join("="), url: base }]);
}
async function graphCard(page: Page) {
  await page.locator('button.tile[data-tile="scope"]').click();
  const cat = page.locator('#tile-scope details.cat[data-cat="graph"]');
  if ((await cat.getAttribute("open")) === null) await cat.locator("> summary").click();
  return page.locator("#graph-choices");
}

const TILES = ["Secrets", "Review", "Tracker", "Project scope", "Remote setup"];
const SCOPE_GROUPS = ["Auto-ship steps", "Plugins", "Scheduled jobs", "Your install answers"];
const SETUP_WAIT = { timeout: 20_000 };

async function open(page: Page, tracker: TrackerKind = "jira", tile?: string) {
  h = await boot({}, { tracker });
  await page.goto(h.url);
  await page.locator("#h-configure").waitFor();
  if (tile) await page.locator(`button.tile[data-tile="${tile}"]`).click();
}

test("J3. the page is Configure: its rail entry and title, then the four tiles in order, one open at a time", async ({ page }) => {
  await open(page);
  await expect(page.locator('nav.pages a[aria-current="page"]')).toHaveText("Configure");
  await expect(page.locator("#h-configure")).toHaveText("Configure");
  await expect(page.locator(".tiles .tile .tname")).toHaveText(TILES);
  await page.locator('button.tile[data-tile="review"]').click();
  await expect(page.locator('button.tile[aria-expanded="true"]')).toHaveCount(1);
  await expect(page.locator('button.tile[data-tile="review"]')).toHaveAttribute("aria-expanded", "true");
  await expect(page.locator('button.tile[data-tile="review"]')).toBeFocused();
  await page.locator('button.tile[data-tile="review"]').click();
  await expect(page.locator('button.tile[aria-expanded="true"]')).toHaveCount(0);
});

test("J3. the Check this install strip sits under the tile row", async ({ page }) => {
  await open(page);
  await expect.poll(async () => {
    const tiles = await page.locator(".tiles").boundingBox();
    const chk = await page.locator(".chk").boundingBox();
    return tiles && chk ? chk.y - tiles.y : -1;
  }, SETUP_WAIT).toBeGreaterThan(0);
  await expect(page.locator(".chk")).toContainText("Check this install");
});

test("J3. every Project scope row shows its command, when it takes effect and a Learn more link to the docs site", async ({ page }) => {
  await open(page, "jira", "scope");
  const rows = page.locator('#tile-scope .setgroup:has(h3[id^="sg-"]) .setrow');
  await expect.poll(() => rows.count(), SETUP_WAIT).toBeGreaterThanOrEqual(5);
  for (const r of await rows.all()) {
    if ((await r.locator(".id").first().textContent())?.trim() !== "Machine settings") await expect(r.locator('button[data-act="copy"], code').first()).not.toBeEmpty();
    await expect(r.locator("pre code")).toHaveCount(0);
    for (const copy of await r.locator('button[data-act="copy"]').all()) {
      const tip = await copy.getAttribute("title");
      expect(tip).toBeTruthy();
      expect(tip).not.toBe(await copy.getAttribute("data-cmd"));
      expect(tip).not.toMatch(/[A-Z_]{4,}|\.json|\.conf|\.env|config set|~\//);
    }
    await expect(r).toContainText("takes effect: ");
    await expect(r.locator("a.learn")).toHaveAttribute("href", /^https:\/\/yotamleo-org\.github\.io\/Himmel\/[a-z/-]+$/);
    await expect(r.locator("a.learn")).toHaveAttribute("target", "_blank");
  }
  await expect(page.locator("#tile-scope .setgroup h3").filter({ hasText: /^(Plugins|Auto-ship steps|Scheduled jobs|Your install answers)$/ })).toHaveText(SCOPE_GROUPS);
});

test("J3. the Project scope categories fold, and expand on a click (proof shots with E2E_SHOTS)", async ({ page }) => {
  const shots = process.env.E2E_SHOTS;
  for (const width of [1280, 390]) {
    await page.setViewportSize({ width, height: width === 1280 ? 900 : 800 });
    await open(page, "jira", "scope");
    const cats = page.locator("#tile-scope details.cat");
    await expect(cats).toHaveCount(7, SETUP_WAIT);
    await expect.poll(() => page.evaluate(() => {
      const scope = document.querySelector("#tile-scope");
      const secrets = document.querySelector('button.tile[data-tile="secrets"] .tval')?.textContent ?? "";
      return !!scope
        && !scope.textContent?.includes("loading")
        && !!document.querySelector('button.tile[data-tile="review"] .tval')?.textContent
        && secrets.split(" · ").length >= 3
        && !!document.querySelector("#login-state");
    }), SETUP_WAIT).toBe(true);
    await page.waitForLoadState("networkidle");
    await expect(cats.first()).toHaveAttribute("open", "");
    await expect(page.locator("#tile-scope details.cat[open]")).toHaveCount(1);
    for (const scheme of ["light", "dark"] as const) {
      await page.emulateMedia({ colorScheme: scheme });
      await cats.first().locator("> summary").click();
      await expect(page.locator("#tile-scope details.cat[open]")).toHaveCount(0);
      if (shots) await page.locator("#tile-scope").screenshot({ path: `${shots}/configure-scope-${width}-${scheme}-collapsed.png` });
      await cats.first().locator("> summary").click();
      await expect(page.locator("#tile-scope details.cat[open]")).toHaveCount(1);
      if (shots) await page.locator("#tile-scope").screenshot({ path: `${shots}/configure-scope-${width}-${scheme}-expanded.png` });
    }
  }
});

test("J3. the Tracker tile's Team mode switch shows off when unset, previews a dry run, and writes tracker.teamMode", async ({ page }) => {
  await open(page, "jira", "tracker");
  const on = page.locator('button[data-action="config.tracker"][data-value="on"]');
  await expect(page.locator("#tile-tracker")).toContainText("Board · who edits this Jira project", SETUP_WAIT);
  await expect(page.locator('button[data-action="config.tracker"][data-value="off"]')).toHaveAttribute("aria-pressed", "true");
  const shots = process.env.E2E_SHOTS;
  await on.click();
  const box = page.locator("#tile-tracker .dryrun");
  await expect(box).toContainText("HIMMEL_TRACKER_TEAM_MODE=on");
  if (shots) for (const scheme of ["light", "dark"] as const) {
    await page.emulateMedia({ colorScheme: scheme });
    await page.screenshot({ path: `${shots}/configure-tracker-team-mode-${scheme}.png`, fullPage: true });
  }
  await box.locator('[data-act="run"]').click();
  await expect.poll(() => h.argv(), SETUP_WAIT).toContain("himmelctl config set tracker.teamMode on");
  await expect.poll(() => readFileSync(join(h.home, ".himmel", "himmel.conf"), "utf8"), SETUP_WAIT).toContain("HIMMEL_TRACKER_TEAM_MODE=on\n");
  await page.goto("about:blank");
  await page.goto(h.url);
  await page.locator('button.tile[data-tile="tracker"]').click();
  await expect(on).toHaveAttribute("aria-pressed", "true", SETUP_WAIT);
  await expect(page.locator('button[data-action="config.tracker"][data-value="off"]')).toHaveAttribute("aria-pressed", "false");
});

test("J3. the Tracker tile points commit rules at ~/.himmel/himmel.conf, not the shell profile", async ({ page }) => {
  await open(page, "jira", "tracker");
  const t = page.locator("#tile-tracker");
  await expect(t).toContainText("~/.himmel/himmel.conf");
  await expect(t).not.toContainText(/shell profile/i);
  await expect(t.locator(".cols .col")).toHaveCount(2);
});

test("J3. a switch on Configure still previews its dry-run first and runs nothing on cancel", async ({ page }) => {
  await open(page, "jira", "scope");
  await page.locator('#tile-scope button[data-act="plan"][data-target="pipeline"]').click();
  const plan = page.locator("#tile-scope .plan");
  await expect(plan).toContainText("dry-run · nothing has changed");
  await expect(plan.locator('button[data-act="run"]')).toBeDisabled();
  await plan.locator('button[data-act="close"]').click();
  await expect(page.locator("#tile-scope .plan")).toHaveCount(0);
  expect(h.argv().every((l) => l.endsWith("--dry-run")), h.argv().join("\n")).toBe(true);
});

for (const [tracker, shown] of [["none", true], ["local", false], ["jira", true]] as [TrackerKind, boolean][]) {
  test(`J3. with the ${tracker} tracker the rail ${shown ? "shows" : "hides"} Board`, async ({ page }) => {
    await open(page, tracker);
    const rail = page.locator("nav.pages a");
    await expect.poll(async () => (await rail.allTextContents()).includes("Board")).toBe(shown);
    const labels = await rail.allTextContents();
    expect(labels.includes("Roadmap") || labels.includes("Kanban")).toBe(false);
    const board = rail.filter({ hasText: /^Board/ });
    await expect(board).toBeVisible({ visible: false });
    await openArea(page, "status");
    await expect(board).toBeVisible({ visible: shown });
  });
}

test("J3. the Code graph card: the sentence first, a refused repo, then a save that a reload keeps (proof shots with E2E_SHOTS)", async ({ page }) => {
  const login = graphSeams();
  await open(page);
  await signIn(page, login);
  const card = await graphCard(page);
  await expect(card.locator("p.why")).toContainText("Without a graph choice", SETUP_WAIT);
  await expect(card).toContainText("no API account is set up here");
  const plain = join(h.home, "plain");
  mkdirSync(plain);
  await card.locator('[data-gc="roots"]').fill(plain);
  await card.locator('[data-act="gc-save"]').click();
  await expect(card.locator(".nodata")).toContainText("the root holds no .git entry", SETUP_WAIT);
  const repo = join(h.home, "acme");
  mkdirSync(join(repo, ".git"), { recursive: true });
  const real = realpathSync(repo);
  await card.locator('[data-gc="roots"]').fill(real);
  await card.locator('[data-gc="primary"]').selectOption("subscription");
  await card.locator('[data-act="gc-save"]').click();
  await expect(card.locator(".ro")).toContainText("saved", SETUP_WAIT);
  const stored = () => JSON.parse(readFileSync(join(h.home, ".himmel", "config.json"), "utf8")).graphify.choices;
  await expect.poll(stored, SETUP_WAIT).toEqual({ version: 1, corpora: [{ name: "acme", root: real }], primary: "subscription", fallbacks: [] });
  await page.goto("about:blank");
  await page.goto(h.url);
  const again = await graphCard(page);
  await expect(again.locator('[data-gc="roots"]')).toHaveValue(real, SETUP_WAIT);
  await expect(again.locator('[data-gc="primary"]')).toHaveValue("subscription");
  await expect(again.locator("p.why")).toContainText("daily graph job");
  const shots = process.env.E2E_SHOTS;
  if (shots) for (const scheme of ["light", "dark"] as const) {
    await page.emulateMedia({ colorScheme: scheme });
    await again.screenshot({ path: `${shots}/configure-graph-choices-${scheme}.png` });
  }
});

test("J3. on a station that publishes the himmel graph the Code graph card is read-only and names the way out", async ({ page }) => {
  graphSeams();
  h = await boot({}, { tracker: "jira" });
  mkdirSync(join(h.home, ".himmel"), { recursive: true });
  writeFileSync(join(h.home, ".himmel", "config.json"), JSON.stringify({ version: 1, graphify: { semantic_api_ok: true } }));
  await page.goto(h.url);
  await page.locator("#h-configure").waitFor();
  const card = await graphCard(page);
  await expect(card).toContainText("Read-only here", SETUP_WAIT);
  await expect(card).toContainText("--leave-publisher");
  await expect(card.locator("[data-gc]")).toHaveCount(0);
  await expect(card.locator('[data-act="gc-save"]')).toHaveCount(0);
  const shots = process.env.E2E_SHOTS;
  if (shots) for (const scheme of ["light", "dark"] as const) {
    await page.emulateMedia({ colorScheme: scheme });
    await card.screenshot({ path: `${shots}/configure-graph-choices-publisher-${scheme}.png` });
  }
});

test("J3. at 390 px no tile makes the page scroll sideways", async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 800 });
  await open(page);
  for (const t of ["secrets", "review", "tracker", "scope", "remote"]) {
    await page.locator(`button.tile[data-tile="${t}"]`).click();
    await expect(page.locator(`#tile-${t}`)).toBeVisible();
    if (t === "remote") await expect(page.locator('#tile-remote [data-remote-part], #tile-remote [role="alert"]').first()).toBeVisible(SETUP_WAIT);
    const w = await page.evaluate(() => ({ scroll: document.documentElement.scrollWidth, client: document.documentElement.clientWidth }));
    expect(w.scroll, `${t}: page ${w.scroll}px in a ${w.client}px window`).toBeLessThanOrEqual(w.client);
  }
});

test("J4. on a 3840 px screen the panel stays a readable width and every secret input ends on one edge", async ({ page }) => {
  await page.setViewportSize({ width: 3840, height: 2160 });
  await open(page);
  for (const t of ["secrets", "review", "tracker", "scope", "remote"]) {
    await page.locator(`button.tile[data-tile="${t}"]`).click();
    await expect.poll(async () => {
      const w = (await page.locator(`#tile-${t}`).boundingBox())?.width ?? 0;
      return w > 0 && w <= 3840 * 0.45 ? "readable" : `${t} panel ${w}px`;
    }, SETUP_WAIT).toBe("readable");
  }
  await page.locator('button.tile[data-tile="secrets"]').click();
  await expect.poll(async () => {
    const edges = await page.locator("#tile-secrets form[data-setup-form] input").evaluateAll((els) => els.map((e) => Math.round(e.getBoundingClientRect().right)));
    return edges.length > 1 && new Set(edges).size === 1 ? "one edge" : `input right edges ${edges}`;
  }, SETUP_WAIT).toBe("one edge");
});

const REMOTE_PARTS = [
  { part: 1, name: "Main bot", state: "ok", detail: "the bridge answers", command: null, guide: "docs/setup/remote-setup.md#part-1" },
  { part: 2, name: "Away launches", state: "partial", detail: "the away lease ended 2026-12-01 10:00 UTC", command: "node scripts/himmelctl/bin.js bypass status", guide: "docs/internals/bypass-launch-route.md" },
  { part: 3, name: "Sudo bot", state: "off", detail: "not set up (optional)", command: "sudo bash scripts/lib/afk-sudo/install.sh", guide: "docs/internals/afk-sudo.md" },
  { part: 4, name: "Fourth part", state: "not set", detail: "do part 1 first", command: null, guide: "" },
  { part: 5, name: "Fifth part", state: "skipped", detail: "arrives in a later update", command: null, guide: "" },
  { part: 6, name: "Sixth part", state: "error", detail: "the check failed", command: "bash scripts/remote-setup/remote-setup.sh status", guide: "" },
];
const REMOTE_CHIPS = ["ready", "partly set up", "off", "not set", "later", "unreadable"];

test("J3. the Remote setup tile shows each part's state and its next action, and a failed read says so (proof shots with E2E_SHOTS)", async ({ page }) => {
  const dir = mkdtempSync(join(tmpdir(), "cfgui-remote-")), script = join(dir, "remote-setup.sh"), shots = process.env.E2E_SHOTS;
  const answer = (body: string) => writeFileSync(script, `#!/usr/bin/env bash\n${body}\n`, { mode: 0o700 });
  const status = (parts: unknown[], rc: number) => answer(`cat <<'JSON'\n${JSON.stringify({ parts })}\nJSON\nexit ${rc}`);
  const kept = process.env.CONFIG_UI_REMOTE_SETUP;
  process.env.CONFIG_UI_REMOTE_SETUP = script;
  const tile = page.locator('button.tile[data-tile="remote"]'), again = page.locator('#tile-remote button[data-act="remote-refresh"]');
  try {
    status(REMOTE_PARTS, 3);
    await open(page, "jira", "remote");
    for (const [i, p] of REMOTE_PARTS.entries()) {
      const row = page.locator(`#tile-remote [data-remote-part="${p.part}"]`);
      await expect(row.locator(".st"), p.name).toHaveText(REMOTE_CHIPS[i], SETUP_WAIT);
      await expect(row.locator(".det code"), p.name).toHaveText(p.command ? [p.command] : []);
      await expect(row.locator(".acts button"), p.name).toHaveCount(p.command ? 1 : 0);
    }
    await expect(page.locator('#tile-remote [data-remote-part="4"] .acts')).toContainText("Finish part 1 first");
    await expect(tile.locator(".tval")).toHaveText("1 of 6 ready");
    await expect(tile).toContainText("check");
    if (shots) await page.screenshot({ path: `${shots}/remote-mixed.png`, fullPage: true });

    status(REMOTE_PARTS.slice(0, 3).map((p) => ({ ...p, state: "ok", command: null, detail: "set up" })), 0);
    await again.click();
    await expect(tile.locator(".tval")).toHaveText("3 of 3 ready", SETUP_WAIT);
    await expect(tile).not.toContainText("check");
    if (shots) await page.screenshot({ path: `${shots}/remote-ready.png`, fullPage: true });

    answer("exit 2");
    await again.click();
    await expect(page.locator('#tile-remote [role="alert"]')).toContainText("the status helper could not read this station", SETUP_WAIT);
    await expect(page.locator("#tile-remote [data-remote-part]")).toHaveCount(0);
    if (shots) await page.screenshot({ path: `${shots}/remote-unavailable.png`, fullPage: true });
  } finally {
    if (kept === undefined) delete process.env.CONFIG_UI_REMOTE_SETUP;
    else process.env.CONFIG_UI_REMOTE_SETUP = kept;
    rmSync(dir, { recursive: true, force: true });
  }
});

async function show(page: Page, row: Locator, name: string) {
  await row.waitFor();
  for (const width of [1280, 390]) {
    await page.setViewportSize({ width, height: 900 });
    for (const theme of ["light", "dark"]) {
      await page.evaluate((t) => { document.documentElement.dataset.theme = t; }, theme);
      await expect(page.locator("html")).toHaveCSS("color-scheme", theme);
      await row.evaluate((el) => el.scrollIntoView({ block: "start" }));
      expect(await row.evaluate((el) => el.getBoundingClientRect().right)).toBeLessThanOrEqual(width + 1);
      if (process.env.E2E_SHOTS) await page.screenshot({ path: join(process.env.E2E_SHOTS, `${name}-${width}-${theme}.png`), animations: "disabled" });
    }
  }
}

test("Configure shows which agents use a setting and when the preview takes effect", async ({ page }) => {
  h = await boot({}, { tracker: "jira" });
  await page.goto(h.url);
  await page.locator('button.tile[data-tile="scope"]').click();
  const scope = page.locator("#tile-scope"), plugins = scope.locator(".setrow").filter({ hasText: "Plugin set" }).first();
  await plugins.locator('button[data-target="lean"]').click();
  await expect(plugins.locator(".plan")).toContainText("dry-run · nothing has changed");
  await show(page, plugins, "plugins");
  const effect = "the next Claude Code session (Claude Code only)";
  expect.soft(await plugins.locator(":scope > .ro").first().innerText()).toContain(effect);
  expect.soft(await plugins.locator(".plan").innerText()).toContain(effect);
  await plugins.locator('[data-act="close"]').click();
  for (const id of ["source-host", "folders", "machine", "answers"]) {
    const cat = scope.locator(`[data-cat="${id}"]`);
    await cat.locator("summary").first().click();
    await show(page, cat, id);
    if (id === "source-host") await expect.soft(cat).toContainText("local git with no host", { ...SETUP_WAIT, useInnerText: true });
  }
  await page.locator('button.tile[data-tile="review"]').click();
  await show(page, page.locator("#tile-review"), "review");
  await show(page, page.locator("#sg-review"), "lanes");
  expect.soft(await page.locator("#sg-review").innerText()).toContain("MODELS AND TOOLS FOR HANDED-OUT WORK");
  expect(h.argv().every((line) => line.endsWith("--dry-run"))).toBe(true);
});

test("the phase cost heading and table describe Claude usage", async ({ page }) => {
  h = await boot();
  const store = join(h.home, ".himmel", "state", "usage");
  mkdirSync(store, { recursive: true });
  const row = { kind: "phase-cost", day: "2026-11-08", session: "s", parent: null, lane: "claude", class: "worker", model: "claude-sonnet-5-5",
    phase_rule: "v1", calls: 1, in: 100, out: 10, cache_read: 1000, cc_5m: 0, cc_1h: 0, mark: "derived", phase: "build", usd: 1 };
  writeFileSync(join(store, "records.jsonl"), JSON.stringify(row) + "\n");
  await page.goto(`${h.url}&page=cost`);
  const table = page.locator("table.ph");
  await table.waitFor();
  await show(page, page.locator(".card").filter({ has: table }), "cost");
  await expect(table).toHaveAccessibleName("Claude cost by phase, one day");
  await expect(page.getByRole("heading", { name: /Claude cost by phase, at list prices/ })).toBeVisible();
});

test("Hook wiring names whose hook runs are measured", async ({ page }) => {
  h = await boot();
  const logs = join(h.home, ".t3", "worktrees", "himmel", "fixture", ".claude", "logs");
  mkdirSync(logs, { recursive: true });
  const run = { ts: new Date().toISOString(), v: 1, origin: "production", event: "PreToolUse", session: "s", callId: "c", tool: "Read", invocation: "0123456789ab",
    exit: 0, elapsed: 40, members: [{ member: "block-read-secrets.sh", occurrence: 1, outcome: "allow", elapsed: 5 }], harness: "codex" };
  writeFileSync(join(logs, "hook-runs.jsonl"), JSON.stringify(run) + "\n");
  await page.goto(`${h.url}&page=toolhealth`);
  await page.evaluate(() => { location.hash = "#/toolhealth/hooks"; });
  const hooks = page.locator("#th-hooks");
  await expect(hooks).toContainText("Measured hook runs cover every agent whose hook runs are logged in this checkout, its worktrees and the T3 Code worktrees.", SETUP_WAIT);
  await show(page, hooks, "hook-wiring");
  await expect(hooks).toContainText("Which Claude Code hook is wired where");
});

test("J3. saving the VM mode keeps both rented services, and a wrong vm.places entry shows its reason instead of the form",async ({ page }) => {
  await open(page);
  const file = join(h.home, ".himmel", "config.json");
  const places = [{ kind: "boat" }, { kind: "instabox", org: "acme", snapshot: "base", repository: "https://github.com/acme/demo", policyDir: "/srv/policy", atOnce: 1, startsPerDay: 1 }];
  const seed = (list: unknown[]) => {
    mkdirSync(join(h.home, ".himmel"), { recursive: true });
    const { defaultConfig } = require("../../../himmelctl/lib/luna-config.js");
    writeFileSync(file, JSON.stringify({ ...defaultConfig(), vm: { mode: "local", places: list } }) + "\n");
  };
  const stored = () => JSON.parse(readFileSync(file, "utf8")).vm;
  const card = async () => {
    await page.goto("about:blank");
    await page.goto(h.url);
    await page.locator('button.tile[data-tile="scope"]').click();
    const cat = page.locator('#tile-scope details.cat[data-cat="machine"]');
    if ((await cat.getAttribute("open")) === null) await cat.locator("> summary").click();
    return page.locator("#vm");
  };

  seed(places);
  let vm = await card();
  await vm.locator('[data-vm="mode"]').selectOption("none", SETUP_WAIT);
  await vm.locator('[data-act="vm-save"]').click();
  await expect(vm.getByRole("status")).toContainText("saved", SETUP_WAIT);
  expect(stored()).toEqual({ mode: "none", places });

  const wrong = [{ kind: "boat" }, { kind: "cloudbox" }];
  seed(wrong);
  vm = await card();
  await expect(vm).toContainText("vm.places[1].kind: must be one of", SETUP_WAIT);
  await expect(vm.locator('[data-act="vm-save"]')).toHaveCount(0);
  expect(stored()).toEqual({ mode: "local", places: wrong });
});

const SERVER = resolve(__dirname, "../../server.ts");
let child: ChildProcess | undefined;
let childDir = "";
test.afterEach(async () => { if (child) await stopChild(child, childDir); child = undefined; });

/** `server.ts --service`, the way the installed unit runs it; answers with its origin. */
async function serve(env: NodeJS.ProcessEnv, port: string): Promise<string> {
  const c = spawn("bun", [SERVER, "--service", "--port", port], { env, stdio: ["ignore", "pipe", "pipe"], detached: true });
  child = c;
  let out = "", err = "";
  c.stderr!.on("data", (d) => (err += d));
  c.stdout!.on("data", (d) => (out += d));
  await expect.poll(() => (c.exitCode === null ? out : `exited ${c.exitCode}: ${err}`), { timeout: 15_000 }).toMatch(/http:\/\/127\.0\.0\.1:\d+\//);
  return /http:\/\/127\.0\.0\.1:\d+/.exec(out)![0];
}

test("a sign-in still holds after the server restarts", async ({ page }) => {
  const dir = (childDir = mkdtempSync(join(tmpdir(), "cfgui-signin-")));
  const home = join(dir, "home"), feed = join(dir, "feed.json"), state = join(dir, "state");
  mkdirSync(home);
  mkdirSync(state);
  writeFileSync(feed, JSON.stringify(buildFeed()));
  const login = sessionStub(dir);
  const env: NodeJS.ProcessEnv = {
    ...process.env, ...login.env, HOME: home, HIMMEL_POLICY_FOLLOWS_HOME: "1", CONFIG_UI_HIMMELCTL: join(__dirname, "e2e-stub.js"),
    E2E_FEED: feed, STUB_ARGV: join(dir, "argv.log"), STUB_STATE: state, HIMMEL_PROMETHEUS_URL: "http://127.0.0.1:1", HIMMEL_FLOW_EXPORTER_PORT: "1",
  };
  for (const k of Object.keys(env)) if (k === "CLAUDECODE" || k.startsWith("CLAUDE_CODE_")) delete env[k];

  const base = await serve(env, "0");
  await page.goto(`${base}/login`);
  await page.locator('input[name="user"]').fill("operator");
  await page.locator('input[name="password"]').fill(login.password);
  await page.getByRole("button", { name: "Log in" }).click();
  const loggedIn = page.locator('#login-state [data-act="logout"]');
  await expect(loggedIn).toBeVisible({ timeout: 20_000 });

  const first = child!, gone = new Promise((r) => first.once("exit", r));
  first.kill("SIGTERM");
  await gone;
  await serve(env, new URL(base).port);
  await page.reload();
  await expect(loggedIn).toBeVisible({ timeout: 20_000 });
});
