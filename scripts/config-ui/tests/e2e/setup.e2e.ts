// Journeys J5, J7 and J8: the Setup page. A secret typed into it reaches the store and nowhere else, the
// project settings are written by Save only, and a setup path changes only after a dry-run is confirmed.
import { test, expect, type Page } from "@playwright/test";
import { execFileSync } from "node:child_process";
import { randomBytes, randomInt } from "node:crypto";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { boot, type Harness } from "./fixtures";
import { stubKeychain, stubKeyring } from "../keyring-stub";

test.use({ screenshot: "off", trace: "off", video: "off" });

let h: Harness;
let k: ReturnType<typeof stubKeyring>;
let kdir = "";
const savedEnv: Record<string, string | undefined> = {};
test.afterEach(async () => {
  await h?.stop();
  for (const [n, v] of Object.entries(savedEnv)) { if (v === undefined) delete process.env[n]; else process.env[n] = v; }
  if (kdir) rmSync(kdir, { recursive: true, force: true });
});

const canary = () => `${randomInt(100_000_000, 999_999_999)}:${randomBytes(27).toString("base64url").slice(0, 35)}`;
const NAME = "TELEGRAM_BOT_TOKEN";
const HELD = "TELEGRAM_BRIDGE_BOT_TOKEN";

async function open(page: Page, conf?: string, tile = "secrets") {
  kdir = mkdtempSync(join(tmpdir(), "setup-e2e-keyring-"));
  k = stubKeyring(kdir);
  for (const [n, v] of Object.entries(k.env)) { savedEnv[n] = process.env[n]; process.env[n] = v; }
  h = await boot();
  stubKeychain(h.home);
  if (conf !== undefined) { mkdirSync(join(h.home, ".himmel"), { recursive: true }); writeFileSync(join(h.home, ".himmel", "himmel.conf"), conf); }
  await page.goto(`${h.url}&page=setup`);
  await page.locator("#h-configure").waitFor();
  if (tile !== "secrets") await page.locator(`button.tile[data-tile="${tile}"]`).click();
}

const store = (): string => join(h.home, ".claude", "channels", "telegram", ".env");
const audit = (): string => { const f = join(h.home, ".himmel", "state", "config-ui", "actions.jsonl"); return existsSync(f) ? readFileSync(f, "utf8") : ""; };

async function leaks(page: Page, secret: string): Promise<string[]> {
  const found: string[] = [];
  const dom = await page.evaluate(() => ({
    html: document.documentElement.outerHTML,
    fields: [...document.querySelectorAll("input,textarea")].map((i) => (i as HTMLInputElement).value),
    local: JSON.stringify({ ...localStorage }), session: JSON.stringify({ ...sessionStorage }), cookie: document.cookie,
  }));
  if (dom.html.includes(secret)) found.push("markup");
  if (dom.fields.some((v) => v.includes(secret))) found.push("a field");
  if (dom.local.includes(secret)) found.push("localStorage");
  if (dom.session.includes(secret)) found.push("sessionStorage");
  if (dom.cookie.includes(secret)) found.push("cookie");
  if (audit().includes(secret)) found.push("audit log");
  if (h.argv().some((l) => l.includes(secret))) found.push("argv");
  return found;
}

test("J5. the page=setup hand-off lands on Configure with the Secrets tile open, and recommends the terminal", async ({ page }) => {
  await open(page);
  await expect(page.locator("nav.pages a").filter({ hasText: "Configure" })).toHaveCount(1);
  const rail = await page.locator("nav.pages a").allTextContents();
  expect(rail).toContain("Configure");
  expect(rail).not.toContain("Setup");
  await expect(page.locator('button.tile[data-tile="secrets"]')).toHaveAttribute("aria-expanded", "true");
  await expect(page.locator("#tile-secrets")).not.toContainText("0600");
  await expect(page.locator("#main")).toContainText("A secret you save here goes to this machine over a loopback connection");
  const field = page.locator(`input[data-secret="${NAME}"]`);
  await expect(field).toHaveAttribute("type", "password");
  await expect(field).toHaveAttribute("autocomplete", "new-password");
});

test("J5. a saved secret is set in the store and its value is nowhere else", async ({ page }) => {
  await open(page);
  const secret = canary();
  const row = page.locator(".srow", { has: page.locator(`input[data-secret="${NAME}"]`) });
  await expect(row).toContainText("not set");
  await row.locator("input").fill(secret);
  const reveal = row.locator('button[data-act="reveal"]');
  await reveal.click();
  await expect(row.locator("input")).toHaveAttribute("type", "text");
  await expect(reveal).toHaveText("hide");
  await expect(reveal).toHaveAttribute("aria-pressed", "true");
  expect(await leaks(page, secret)).toEqual(["a field"]);
  await reveal.click();
  await expect(row.locator("input")).toHaveAttribute("type", "password");
  await expect(reveal).toHaveText("show");
  await expect(reveal).toHaveAttribute("aria-pressed", "false");
  await expect(row.locator("input")).toHaveValue(secret);
  expect(await leaks(page, secret)).toEqual(["a field"]);
  await row.locator('button[type="submit"]').click();
  await expect(row).toContainText("saved");
  await expect(row.locator(".st")).toHaveText("set");
  await expect(row.locator("input")).toHaveValue("");
  expect(k.get(HELD)).toBe(secret);
  expect(existsSync(store())).toBe(false);
  expect(await leaks(page, secret)).toEqual([]);
  await page.goto("about:blank");
  await page.goto(`${h.url}&page=setup`);
  await page.locator("#h-configure").waitFor();
  await expect(row.locator(".st")).toHaveText("set");
  expect(await leaks(page, secret)).toEqual([]);
});

test("J5. the leak scan names every place a value is left", async ({ page }) => {
  await open(page);
  await page.locator(`input[data-secret="${NAME}"]`).waitFor();
  const secret = canary();
  await page.evaluate((v) => {
    localStorage.setItem("x", v); sessionStorage.setItem("x", v); document.cookie = `x=${v}`; document.body.append(v);
    (document.querySelector("input") as HTMLInputElement).value = v;
  }, secret);
  const mark = join(h.home, ".himmel", "state", "config-ui");
  mkdirSync(mark, { recursive: true });
  writeFileSync(join(mark, "actions.jsonl"), `${secret}\n`);
  writeFileSync(h.argvFile, `${secret}\n`);
  expect((await leaks(page, secret)).sort()).toEqual(["a field", "argv", "audit log", "cookie", "localStorage", "markup", "sessionStorage"]);
});

test("J5. the field is empty while the save is still in flight", async ({ page }) => {
  await open(page);
  const secret = canary();
  let release: () => void = () => {};
  const held = new Promise<void>((r) => { release = r; });
  await page.route("**/api/setup/secret", async (route) => { await held; await route.continue(); });
  const row = page.locator(".srow", { has: page.locator(`input[data-secret="${NAME}"]`) });
  await row.locator("input").fill(secret);
  await row.locator('button[type="submit"]').click();
  await expect(row.locator("input")).toHaveValue("");
  expect(await leaks(page, secret)).toEqual([]);
  release();
  await expect(row.locator(".st")).toHaveText("set");
});

test("J5. remove with text in the field removes and does not save", async ({ page }) => {
  await open(page);
  const row = page.locator(".srow", { has: page.locator(`input[data-secret="${NAME}"]`) });
  await row.locator("input").fill(canary());
  await row.locator('button[type="submit"]').click();
  await expect(row.locator(".st")).toHaveText("set");
  await row.locator("input").fill(canary());
  await row.locator('button[data-act="setup-remove"]').click();
  await expect(row).toContainText("removed");
  await expect(row.locator(".st")).toHaveText("not set");
  await expect(row.locator("input")).toHaveValue("");
  expect(k.get(HELD)).toBeNull();
  expect(existsSync(store())).toBe(false);
});

test("J5. a refused value shows the reason, writes nothing and is not echoed", async ({ page }) => {
  await open(page);
  const bad = `not-a-bot-token-${randomBytes(6).toString("hex")}`;
  const row = page.locator(".srow", { has: page.locator(`input[data-secret="${NAME}"]`) });
  await row.locator("input").fill(bad);
  await row.locator('button[type="submit"]').click();
  await expect(row).toContainText('value failed rule "telegram-token"');
  await expect(row.locator("input")).toHaveValue("");
  expect(existsSync(store())).toBe(false);
  expect(await leaks(page, bad)).toEqual([]);
});

test("J5. remove drops the secret and the row reads not set", async ({ page }) => {
  await open(page);
  const secret = canary();
  const row = page.locator(".srow", { has: page.locator(`input[data-secret="${NAME}"]`) });
  await row.locator("input").fill(secret);
  await row.locator('button[type="submit"]').click();
  await expect(row.locator(".st")).toHaveText("set");
  await row.locator('button[data-act="setup-remove"]').click();
  await expect(row).toContainText("removed");
  await expect(row.locator(".st")).toHaveText("not set");
  expect(k.get(HELD)).toBeNull();
  expect(existsSync(store())).toBe(false);
  expect(await leaks(page, secret)).toEqual([]);
});

const loginFile = (): string => join(h.home, ".himmel", "state", "ui-login");

test("J5. a created login empties the password fields and leaves the password nowhere", async ({ page }) => {
  await open(page);
  const pw = `pw-${randomBytes(12).toString("hex")}`;
  let release: () => void = () => {};
  const held = new Promise<void>((r) => { release = r; });
  await page.route("**/api/setup/account", async (route) => { await held; await route.continue(); });
  const form = page.locator("form[data-account-form]");
  await form.locator('[data-account="user"]').fill("op");
  await form.locator('[data-account="password"]').fill(pw);
  await form.locator('[data-account="confirm"]').fill(pw);
  await form.locator('button[type="submit"]').click();
  await expect(form.locator('[data-account="password"]')).toHaveValue("");
  await expect(form.locator('[data-account="confirm"]')).toHaveValue("");
  expect(await leaks(page, pw)).toEqual([]);
  release();
  await expect(page.locator("#main")).toContainText("The UI login is set for op");
  await expect(page.locator("form[data-account-form]")).toHaveCount(0);
  expect(existsSync(loginFile())).toBe(false);
  expect(k.get("HIMMEL_UI_LOGIN")).not.toBeNull();
  expect(k.get("HIMMEL_UI_LOGIN")).not.toContain(pw);
  expect(await leaks(page, pw)).toEqual([]);
});

test("J5. two different passwords send nothing and leave neither in the page", async ({ page }) => {
  await open(page);
  const a = `pw-${randomBytes(12).toString("hex")}`, b = `pw-${randomBytes(12).toString("hex")}`;
  let sent = 0;
  await page.route("**/api/setup/account", async (route) => { sent++; await route.continue(); });
  const form = page.locator("form[data-account-form]");
  await form.locator('[data-account="user"]').fill("op");
  await form.locator('[data-account="password"]').fill(a);
  await form.locator('[data-account="confirm"]').fill(b);
  await form.locator('button[type="submit"]').click();
  await expect(page.locator("#main")).toContainText("the two passwords differ");
  await expect(page.locator('[data-account="password"]')).toHaveValue("");
  await expect(page.locator('[data-account="confirm"]')).toHaveValue("");
  expect(sent).toBe(0);
  expect(existsSync(loginFile())).toBe(false);
  expect(k.get("HIMMEL_UI_LOGIN")).toBeNull();
  expect(await leaks(page, a)).toEqual([]);
  expect(await leaks(page, b)).toEqual([]);
});

const shot = async (page: Page, name: string) => { if (process.env.E2E_SHOTS) await page.screenshot({ path: `${process.env.E2E_SHOTS}/${name}.png` }); };
const fileOf = (...at: string[]) => { const f = join(...at); return existsSync(f) ? readFileSync(f, "utf8") : ""; };
/** A settings command starts a program each time; a busy machine needs longer for it. */
const seen = expect.configure({ timeout: 20_000 });
const power = (page: Page) => page.locator('[data-power="commit.conventional"]');
const does = (page: Page, act: string) => page.locator(`.w21-setup [data-do="${act}"]`).first();

const unfold = (page: Page, group: string) => page.locator(`.set-list details[data-group="${group}"]:not([open]) > summary`).click();

/** The setup page with one given project, "payments". */
async function openList(page: Page) {
  test.slow();
  h = await boot();
  const project = join(h.home, "payments");
  execFileSync("git", ["init", "-q", project]);
  mkdirSync(join(h.home, ".claude", "himmel"), { recursive: true });
  writeFileSync(join(h.home, ".claude", "himmel", "state.json"), JSON.stringify({ targets: {}, given: { [project]: {} } }));
  await page.goto(h.url);
  await page.evaluate(() => { location.hash = "#/config?tile=project"; });
  await unfold(page, "Tickets and commits");
  await page.locator('.set-list a[href*="set=commit-titles"]').click();
  await seen(page.locator("#set-name")).toBeFocused();
  return project;
}
async function pickProject(page: Page, name: string) {
  await page.locator("#set-for-t").click();
  await page.locator("#set-for-l [role=option]", { hasText: name }).click();
  await seen(page.locator("#set-for-t")).toContainText(name);
}

test("J7. Settings: a switch waits for Save, Save writes it, Undo takes it back, and the history knows both", async ({ page }) => {
  await openList(page);
  const conf = () => fileOf(h.home, ".himmel", "himmel.conf");
  await seen(power(page)).toBeChecked();
  await seen(does(page, "save")).toBeDisabled();
  await power(page).uncheck();
  await does(page, "box").click();
  await seen(page.locator("#chg")).toContainText("Commits and pull requests→Off");
  await shot(page, "changes");
  expect(h.argv().some((l) => l.includes("config set")), h.argv().join("\n")).toBe(false);
  await does(page, "save").click();
  await seen(page.locator(".keep")).toContainText("Saved");
  await seen(power(page)).not.toBeChecked();
  expect(conf()).toContain("CONVENTIONAL_COMMITS=0");
  await does(page, "undo").click();
  await seen(power(page)).toBeChecked();
  await seen(page.locator(".keep")).toHaveAttribute("data-state", "saved");
  expect(conf()).not.toContain("CONVENTIONAL_COMMITS");
  await page.locator('.set-list a[href*="set=history"]').click();
  await seen(page.locator(".hist li")).toHaveCount(2);
  await page.locator(".hist li").nth(1).locator("button").click();
  await seen(page.locator(".keep-what")).toHaveText("1 change");
  await seen(page.locator("#chg")).toContainText("Commits and pull requests→Himmel's default");
  await shot(page, "history");
});

test("J7. Settings: a form typed into its field waits for Save, is written into the vault, and Discard and an empty field take it away", async ({ page }) => {
  await openList(page);
  const vault = join(h.home, "vault"), form = () => fileOf(vault, ".clip-templates", "x.md"), field = page.locator('textarea[data-setting="clips.form.x"]');
  mkdirSync(vault);
  mkdirSync(join(h.home, ".himmel"), { recursive: true });
  writeFileSync(join(h.home, ".himmel", "himmel.conf"), `LUNA_VAULT_PATH=${vault}\n`);
  await page.reload();
  await unfold(page, "Links and clips");
  await page.locator('.set-list a[href*="set=form-of-a-note"]').click();
  await seen(field).toHaveValue(/\{\{sent\}\}/);
  const himmels = await field.inputValue();
  await field.fill("");
  await field.pressSequentially("# {{title}}\n{{link}}");
  await seen(field).toBeFocused();
  await seen(page.locator(".keep-what")).toHaveText("1 change");
  expect(existsSync(join(vault, ".clip-templates", "x.md"))).toBe(false);
  await shot(page, "form");
  await does(page, "save").click();
  await seen(page.locator(".keep")).toContainText("Saved");
  expect(form()).toBe("# {{title}}\n{{link}}\n");
  await field.fill("");
  await does(page, "box").click();
  await seen(field).toHaveValue("");
  await does(page, "box").click();
  await page.locator('.set-list a[href*="set=clips"]').click();
  await seen(page.locator("#set-name")).toHaveText("Clips");
  await page.locator('.set-list a[href*="set=form-of-a-note"]').click();
  await seen(field).toHaveValue("");
  await does(page, "box").click();
  await field.fill("something else");
  await seen(page.locator(".behind")).toHaveCount(0);
  await does(page, "box").click();
  await does(page, "back:0").click();
  await seen(field).toHaveValue("# {{title}}\n{{link}}");
  await field.fill("{{nothing}}");
  await does(page, "save").click();
  await seen(page.locator(".keep [role=alert]")).toContainText("{{nothing}} is not known");
  await seen(field).toHaveValue("{{nothing}}");
  await field.fill("");
  await does(page, "save").click();
  await seen(page.locator(".keep")).toContainText("Saved");
  await seen(field).toHaveValue(himmels);
  expect(existsSync(join(vault, ".clip-templates", "x.md"))).toBe(false);
});

test("J7. Settings: a project gets a value of its own in its own file, and goes back to the one for all", async ({ page }) => {
  const project = await openList(page), own = () => fileOf(project, ".himmel", "project.conf");
  await pickProject(page, "payments");
  await seen(page.locator(".whom").first()).toHaveText("As for all projects");
  await power(page).uncheck();
  await does(page, "save").click();
  await seen(page.locator(".whom").first()).toHaveText("Only payments");
  await seen(page.locator(".keep")).toContainText("Saved");
  expect(own()).toContain("CONVENTIONAL_COMMITS=0");
  expect(fileOf(h.home, ".himmel", "himmel.conf")).not.toContain("CONVENTIONAL_COMMITS");
  await shot(page, "one-project");
  await pickProject(page, "All projects");
  await seen(page.locator(".whom").first()).toHaveText("All projects except payments");
  await seen(power(page)).toBeChecked();
  await page.locator("a.opt.thing", { hasText: "payments" }).click();
  await seen(power(page)).not.toBeChecked();
  await does(page, "same:commit.conventional").click();
  await does(page, "save").click();
  await seen(page.locator(".whom").first()).toHaveText("As for all projects");
  await seen(page.locator(".keep")).toContainText("Saved");
  expect(own()).not.toContain("CONVENTIONAL_COMMITS");
});

test("J7. Settings: who looks at another page while Save runs still learns how it ended, and a choice waits until then", async ({ page }) => {
  let go = () => {};
  const held = new Promise<void>((done) => { go = done; });
  await openList(page);
  await page.route("**/api/settings", async (route) => { await held; await route.continue(); });
  await power(page).uncheck();
  await does(page, "save").click();
  await seen(page.locator(".keep")).toContainText("Saving…");
  await seen(page.locator(".set-main")).toHaveAttribute("inert", "");
  await page.locator('.set-list a[href*="set=tickets"]').click();
  await seen(page.locator("#set-name")).toHaveText("Tickets");
  go();
  await seen(page.locator(".keep")).toContainText("Saved");
  await seen(page.locator(".set-main")).not.toHaveAttribute("inert", "");
  expect(fileOf(h.home, ".himmel", "himmel.conf")).toContain("CONVENTIONAL_COMMITS=0");
  await page.locator('.set-list a[href*="set=history"]').click();
  await seen(page.locator("#set-name")).toHaveText("History");
  await page.locator(".set-list summary").first().focus();
  await page.keyboard.press("Enter");
  const read = page.waitForResponse((r) => r.url().includes("/api/feed"));
  await page.evaluate(() => dispatchEvent(new Event("hashchange")));
  await read;
  await seen(page.locator(".set-list summary").first()).toBeFocused();
});

test("J7. Settings: a server that is not ready yet is asked again, without a reload", async ({ page }) => {
  let asked = 0;
  await page.route("**/api/settings?*", (route) => (asked++ ? route.continue() : route.fulfill({ status: 503, json: { error: "not ready yet: the keyring has not answered." } })));
  await openList(page);
  await seen(page.locator("#not-ready")).toHaveCount(0);
  expect(asked).toBeGreaterThan(1);
});

test("J7. Settings: whoever leaves with a change that is not saved is asked, and Discard writes nothing", async ({ page }) => {
  await openList(page);
  await power(page).uncheck();
  const ask = page.getByRole("alertdialog"), toStatus = page.locator('#pages [data-open-area="status"]');
  await toStatus.click();
  await seen(ask).toContainText("1 change is not saved");
  await seen(does(page, "stay")).toBeFocused();
  await shot(page, "leaving");
  await page.keyboard.press("Escape");
  await seen(ask).toHaveCount(0);
  await seen(power(page)).not.toBeChecked();
  await toStatus.click();
  await does(page, "leave-discard").click();
  await seen(page).toHaveURL(/#\/status/);
  expect(h.argv().some((l) => l.includes("config set")), h.argv().join("\n")).toBe(false);
});

test("J7. Settings: a phone shows the list or one setting, and a page drawn again closes no open list", async ({ page }) => {
  await openList(page);
  await page.locator("#set-for-t").click();
  await seen(page.locator("#set-for-l")).toBeVisible();
  const read = page.waitForResponse((r) => r.url().includes("/api/feed"));
  await page.evaluate(() => dispatchEvent(new Event("hashchange")));
  await read;
  await seen(page.locator("#set-for-l")).toBeVisible();
  await page.keyboard.press("Escape");
  await page.setViewportSize({ width: 390, height: 800 });
  expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(390);
  await seen(page.locator(".set-list")).toBeHidden();
  const box = async (at: string) => {
    const b = await page.evaluate((a) => document.querySelector(a)!.getBoundingClientRect().toJSON() as DOMRect, at);
    expect(b.width, `${at} is visible`).toBeGreaterThan(0);
    return b;
  };
  const login = await box("#login-state");
  for (const at of [".pow", ".keep"]) { const o = await box(at); expect(login.x + login.width <= o.x || o.x + o.width <= login.x || login.y + login.height <= o.y || o.y + o.height <= login.y, at).toBe(true); }
  await shot(page, "phone");
  await page.locator(".set-back").click();
  await seen(page.locator(".set-list")).toBeVisible();
  await seen(page.locator("#set-name")).toBeHidden();
  await shot(page, "phone-list");
});

const seek = async (page: Page, q: string) => { await page.locator("#find").fill(q); };
const hits = (page: Page) => page.locator(".hit");

test("J7. Settings: the search finds every thing the pages show", async ({ page }) => {
  await openList(page);
  await power(page).uncheck();
  await does(page, "save").click();
  await seen(page.locator(".keep")).toContainText("Saved");
  const shownBy = () => page.locator(".set").evaluate((set) => [...set.querySelectorAll(":is(.set-main, .set-side, .set-wide) :is(.ask h3, .opt b, label, dt, .hist b), .select > button:not(#set-for-t)")].map((el) => (el.getAttribute("aria-label") ?? el.querySelector("b")?.textContent ?? el.textContent ?? "").trim()));
  const pages = await page.locator(".set-list li a[href*='set=']").evaluateAll((all) => all.map((a) => a.getAttribute("href")!));
  expect(pages.length).toBeGreaterThan(2);
  let things = 0;
  for (const to of pages) {
    await page.evaluate((at) => { location.hash = at; }, to);
    const name = (await page.locator(`.set-list a[href="${to}"] b`).textContent())!;
    await seen(page.locator("#set-name")).toHaveText(name);
    const all = [...new Set([name, ...await shownBy()])].filter((title) => !/^(Today|Yesterday)$/.test(title));
    for (const title of all) {
      things++;
      await seek(page, title);
      await seen(page.locator(`.hit[href="${to}"] > span:first-child > b`, { hasText: title }).first(), `${name}: ${title}`).toBeAttached();
      await page.keyboard.press("Escape");
      await seen(page.locator("#set-name")).toHaveText(name);
    }
  }
  expect(things).toBeGreaterThan(pages.length * 2);
  await seek(page, "obsidian");
  await seen(hits(page).first()).toContainText("Vault");
});

test("J7. Settings: the search is used by keyboard, opens the page and marks what was found, and Esc gives the old view back", async ({ page }) => {
  await openList(page);
  await page.keyboard.press("/");
  await seen(page.locator("#find")).toBeFocused();
  await page.keyboard.type("ticket commit must");
  await seen(hits(page).first()).toContainText("Must a commit name a ticket?");
  await seen(page.locator("#find")).toBeFocused();
  expect(await page.locator("#find").inputValue()).toBe("ticket commit must");
  await seek(page, "jria");
  await seen(page.locator(".hit mark").first()).toHaveText("Jira");
  await shot(page, "find");
  await page.keyboard.press("ArrowDown");
  await seen(hits(page).first()).toBeFocused();
  await page.keyboard.press("ArrowUp");
  await page.keyboard.press("Enter");
  await seen(page.locator("#set-name")).toHaveText("Tickets");
  await seen(page.locator(".set .here")).toContainText("Jira");
  await seen(page.locator(".set .here")).toBeInViewport();
  await shot(page, "find-opened");
  await seen(page.locator(".set .here")).toHaveCount(0);
  await seek(page, "slack");
  await seen(page.locator("#set-name")).toHaveText("Nothing found");
  await seen(hits(page).first()).toBeVisible();
  await shot(page, "find-nothing");
  await page.keyboard.press("Escape");
  await seen(page.locator("#set-name")).toHaveText("Tickets");
  await page.locator('.set-list a[href*="set=history"]').click();
  await page.locator(".set-list details[open] > summary").evaluateAll((all) => all.forEach((s) => (s as HTMLElement).click()));
  await seen(page.locator(".set-list details[open]")).toHaveCount(0);
  await seek(page, "commit");
  await page.locator('[data-do^="more:"]').first().press("Enter");
  await seen(page.locator(".finds .ask li:nth-child(5) .hit")).toBeFocused();
  await page.keyboard.press("Escape");
  await seen(page.locator("#set-name")).toHaveText("History");
  await seen(page.locator(".set-list details[open]")).toHaveCount(0);
  await seen(page.locator("#find")).toHaveValue("");
});

test("J7. Settings: the search takes a regular expression only when asked, and one that never ends is stopped", async ({ page }) => {
  await openList(page);
  await seek(page, "jira(");
  await seen(hits(page).first()).toContainText("Jira");
  await page.locator("#find-pattern").click();
  await seen(page.locator("#set-name")).toHaveText("Not a full pattern yet");
  await seen(page.locator("#find")).toBeFocused();
  await seek(page, "^(tracker|conv.*commits)$");
  await seen(hits(page)).toHaveCount(2);
  await seen(page.locator(".hit code mark")).toHaveText(["TRACKER", "CONVENTIONAL_COMMITS"]);
  await shot(page, "find-pattern");
  await seek(page, "([a-z ]+)+\u00a7$");
  await seen(page.locator("#set-name")).toHaveText("This takes too long");
  const stopped = await page.evaluate(async () => {
    const at: string = "/settings-find.js", { seek: look, indexed } = await import(at);
    return new Promise((done) => look([indexed({ id: "a", name: "a", group: "" }, { title: `${"a".repeat(5_000)}!` })], "(a+)+$", (r: { odd?: string }) => done(r.odd)));
  });
  expect(stopped).toBe("long");
  await page.keyboard.press("Escape");
  await seen(page.locator("#find-pattern")).toHaveAttribute("aria-pressed", "false");
});

test("J7. Settings: the search works on a phone, from the list and from a page", async ({ page }) => {
  await openList(page);
  await page.setViewportSize({ width: 390, height: 800 });
  await page.locator(".find-go").click();
  await seen(page.locator("#find")).toBeFocused();
  await seek(page, "jira");
  await seen(hits(page).first()).toBeVisible();
  expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(390);
  await shot(page, "find-phone");
  await page.keyboard.press("Escape");
  await seen(page.locator("#set-name")).toHaveText("Commit titles");
  await seen(page.locator(".set-list")).toBeHidden();
  await page.locator(".find-go").click();
  await seen(page.locator("#find")).toBeFocused();
  await page.locator('.set-list a[href*="set=tickets"]').click();
  await page.locator(".set-back").click();
  await seen(page.locator('.set-list a[href*="set=tickets"]')).toBeFocused();
  await page.locator("#find").focus();
  const keyboard = await page.context().newCDPSession(page);
  await keyboard.send("Input.imeSetComposition", { text: "jira", selectionStart: 4, selectionEnd: 4 });
  await seen(hits(page).first()).toContainText("Jira");
  await seen(page.locator("#find")).toHaveValue("jira");
  await keyboard.send("Input.insertText", { text: "jira" });
  await seen(page.locator("#find")).toHaveValue("jira");
  await hits(page).first().click();
  await seen(page.locator("#set-name")).toHaveText("Tickets");
  await seen(page.locator(".set .here")).toBeInViewport();
});

test("J8. a handover-root change shows its dry-run first and only confirm runs it", async ({ page }) => {
  await open(page, undefined, "scope");
  await page.locator('details[data-cat="folders"] > summary').click();
  await page.locator('input[data-path="handover-root"]').fill("/srv/state/handovers");
  await page.locator('[data-path-form][data-target="handover-root"] button[type="submit"]').click();
  const plan = page.locator("#main .plan");
  await expect(plan).toContainText("config set handover.root /srv/state/handovers --dry-run");
  expect(h.argv().every((l) => l.endsWith("--dry-run")), h.argv().join("\n")).toBe(true);
  await plan.locator('button[data-act="run"]').click();
  await expect(page.locator("#main .plan")).toContainText("rc=0");
  expect(h.argv().at(-1)).toBe("himmelctl config set handover.root /srv/state/handovers");
});

test("J8. a folded block opened just before the page is drawn again stays open", async ({ page }) => {
  await open(page, undefined, "scope");
  const field = page.locator('input[data-path="luna-vault"]');
  await field.waitFor({ state: "attached" });
  await page.locator('select[data-vm="mode"]').waitFor({ state: "attached" });
  const kept = await page.evaluate(() => {
    const summary = document.querySelector<HTMLElement>('details[data-cat="folders"] > summary')!;
    summary.click();
    document.querySelector('select[data-vm="mode"]')!.dispatchEvent(new Event("change", { bubbles: true }));
    return summary.isConnected;
  });
  expect(kept, "the block was drawn again").toBe(false);
  await expect(field).toBeVisible();
});

test("J8. a refused path shows the reason and runs nothing", async ({ page }) => {
  await open(page, undefined, "scope");
  await page.locator('details[data-cat="folders"] > summary').click();
  await page.locator('input[data-path="luna-vault"]').fill("../vault");
  await page.locator('[data-path-form][data-target="luna-vault"] button[type="submit"]').click();
  await expect(page.locator("#main .plan")).toContainText("absolute path");
  expect(h.argv()).toEqual([]);
});
