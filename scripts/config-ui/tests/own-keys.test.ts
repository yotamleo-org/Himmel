// Promise: a key under a name of the user's own, for the computer or for one project, is saved only with the page's password, stands in the list without its value, reaches a script that asks for it by name, and no name of Himmel's own is taken.
import { test, expect, beforeEach, afterEach, setDefaultTimeout } from "bun:test";
import { execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, realpathSync, renameSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { startServer } from "../server";
import { OPERATOR_CLEAN, sessionStub } from "./session-stub";

setDefaultTimeout(60_000);
const PAGE = "t".repeat(64);
const TOOL = join(import.meta.dir, "../../lib/himmel-secrets");
const SEAMS = ["HIMMELCTL_OPERATOR_PROC", "HIMMEL_LUNA_CONFIG_PATH"] as const;
let before: Record<string, string | undefined> = {};
let dir = "", password = "", base = "", shop = "", blog = "";
let env: Record<string, string> = {};
let stop: (() => void) | null = null;

async function keyringRead() {
  const ask = () => fetch(`${base}/api/none`, { headers: { "x-himmel-token": PAGE } });
  while ((await ask()).status === 503) await Bun.sleep(50);
}

beforeEach(async () => {
  before = Object.fromEntries(SEAMS.map((k) => [k, process.env[k]]));
  dir = mkdtempSync(join(tmpdir(), "own-keys-"));
  const home = join(dir, "home");
  mkdirSync(join(home, ".himmel"), { recursive: true });
  Object.assign(process.env, { HIMMELCTL_OPERATOR_PROC: OPERATOR_CLEAN, HIMMEL_LUNA_CONFIG_PATH: join(home, ".himmel", "config.json") });
  [shop, blog] = ["shop", "blog"].map((name) => join(realpathSync(dir), name));
  for (const path of [shop, blog]) execFileSync("git", ["init", "-q", path]);
  const cache = join(dir, "cache");
  mkdirSync(cache);
  writeFileSync(join(cache, "state.json"), JSON.stringify({ targets: {}, given: Object.fromEntries([shop, blog].map((path) => [path, { adoptedAt: "2027-01-01T00:00:00Z" }])) }));
  const login = sessionStub(dir);
  password = login.password;
  env = { HIMMELCTL_CACHE_DIR: cache, CONFIG_UI_IDLE_MS: "60000", HIMMEL_CONFIG_DIR: join(home, ".himmel"), ...login.env, HOME: home, HIMMEL_SECRETS_KEYRING: "" };
  const s = startServer({ onIdle: () => {}, port: 0, token: PAGE, env });
  stop = () => s.stop();
  base = `http://127.0.0.1:${s.port}`;
  await keyringRead();
});
afterEach(() => {
  stop?.(); stop = null;
  for (const k of SEAMS) { if (before[k] === undefined) delete process.env[k]; else process.env[k] = before[k]; }
  rmSync(dir, { recursive: true, force: true });
});

const save = async (name: string, value: unknown, pass = password, project?: string | null, folder?: string, site?: string) => {
  const r = await fetch(`${base}/api/config/key`, { method: "POST", headers: { "x-himmel-token": PAGE, "content-type": "application/json", origin: base }, body: JSON.stringify({ name, value, password: pass, project, folder, site }) });
  const text = await r.text();
  return { status: r.status, text, body: JSON.parse(text) };
};
/** Without the old values that the key tool keeps for 7 days. */
const ring = () => readFileSync(join(dir, "keyring.tsv"), "utf8").split("\n").filter((l) => !l.startsWith("service=himmel-previous ")).join("\n");
const own = async () => {
  const text = await (await fetch(`${base}/api/keys`, { headers: { "x-himmel-token": PAGE } })).text();
  expect(text).not.toContain("shop-value");
  return (JSON.parse(text).keys as { name: string; custom?: boolean }[]).filter((k) => k.custom);
};

test("a key of the user's own is saved, listed, replaced, handed to a script by its name, and removed", async () => {
  expect((await save("SHOP_STATS_KEY", "shop-value", "guess")).status).toBe(401);
  expect(await own()).toEqual([]);
  const first = await save("SHOP_STATS_KEY", "shop-value-1");
  expect({ status: first.status, body: first.body }).toEqual({ status: 200, body: { name: "SHOP_STATS_KEY", stored: true, store: "keyring", done: "saved" } });
  expect((await save("SHOP_STATS_KEY", "shop-value-2")).body.done).toBe("replaced");
  expect(await own()).toMatchObject([{ name: "SHOP_STATS_KEY", custom: true, project: null, perProject: true, there: true, kept: "keyring", usedBy: [], canTest: false, canSave: true, works: "unknown" }]);
  const said = execFileSync("bash", [TOOL, "exec", "--keys", "SHOP_STATS_KEY", "--", "bash", "-c", "echo $SHOP_STATS_KEY"], { cwd: dir, env: { ...process.env, ...env }, encoding: "utf8" });
  expect(said.trim()).toBe("shop-value-2");
  expect((await save("SHOP_STATS_KEY", null)).body.done).toBe("removed");
  expect(await own()).toEqual([]);
});

test("a key of one project goes before the one for all, and no other project gets it", async () => {
  const given = (cwd: string) => execFileSync("bash", [TOOL, "exec", "--keys", "SHOP_STATS_KEY", "--", "bash", "-c", "echo ${SHOP_STATS_KEY-none}"], { cwd, env: { ...process.env, ...env }, encoding: "utf8" }).trim();
  const first = await save("SHOP_STATS_KEY", "shop-value-own", password, "shop");
  expect({ status: first.status, body: first.body }).toEqual({ status: 200, body: { name: "SHOP_STATS_KEY", project: "shop", stored: true, store: "keyring", done: "saved" } });
  expect([given(shop), given(blog)]).toEqual(["shop-value-own", "none"]);
  await save("SHOP_STATS_KEY", "shop-value-all", password, null);
  expect([given(shop), given(blog)]).toEqual(["shop-value-own", "shop-value-all"]);
  const counts = async (project: string) => {
    const doc = await (await fetch(`${base}/api/keys?project=${project}`, { headers: { "x-himmel-token": PAGE } })).json();
    return doc.keys.filter((k: { custom?: boolean }) => k.custom).map((k: { name: string; project: string | null; forAll: boolean }) => [k.name, k.project, k.forAll]);
  };
  expect(await counts("shop")).toEqual([["SHOP_STATS_KEY", "shop", true]]);
  expect(await counts("blog")).toEqual([["SHOP_STATS_KEY", null, true]]);
  expect((await save("SHOP_STATS_KEY", null, password, "shop")).body.done).toBe("removed");
  expect(given(shop)).toBe("shop-value-all");
  const start = ring();
  for (const [name, project] of [["SHOP_STATS_KEY", "nowhere"], ["SHOP_STATS_KEY", shop], ["OPENAI_API_KEY", "shop"], ["HIMMEL_VAULT_TOKEN", "shop"]]) expect([name, (await save(name, "shop-value", password, project)).status]).toEqual([name, 400]);
  expect((await save("SHOP_STATS_KEY", "shop-value", "guess", "shop")).status).toBe(401);
  renameSync(shop, `${shop}-old`);
  symlinkSync(blog, shop);
  expect((await save("SHOP_STATS_KEY", "shop-value", password, "shop")).status).toBe(409);
  rmSync(shop);
  mkdirSync(shop);
  writeFileSync(join(shop, ".git"), `gitdir: ${join(blog, ".git")}\n`);
  expect((await save("SHOP_STATS_KEY", "shop-value", password, "shop")).status).toBe(409);
  expect((await fetch(`${base}/api/keys?project=shop`, { headers: { "x-himmel-token": PAGE } })).status).toBe(409);
  expect(ring()).toBe(start);
});

test("the Jira key of a project is kept for the address the project names, and a new address does not get it", async () => {
  const jira = async () => {
    const text = await (await fetch(`${base}/api/keys?project=shop`, { headers: { "x-himmel-token": PAGE } })).text();
    expect(text).not.toContain("shop-value");
    return JSON.parse(text).keys.find((k: { name: string }) => k.name === "JIRA_API_TOKEN");
  };
  const keep = (site?: string) => save("JIRA_API_TOKEN", "shop-value", password, "shop", undefined, site);
  expect(await jira()).toMatchObject({ project: null, perProject: true, there: false, site: null });
  expect((await keep("shop.atlassian.net")).status).toBe(409);
  const conf = join(shop, ".himmel", "project.conf");
  mkdirSync(join(shop, ".himmel"));
  writeFileSync(conf, "JIRA_EMAIL=me@example.invalid\n");
  expect(await jira()).toMatchObject({ project: "shop", there: false, kept: null, site: null });
  writeFileSync(conf, "JIRA_BASE_URL=https://shop.atlassian.net\nJIRA_EMAIL=me@example.invalid\n");
  expect(await jira()).toMatchObject({ project: "shop", there: false, kept: null, site: "shop.atlassian.net" });
  for (const site of [undefined, "other.atlassian.net"]) expect((await keep(site)).status).toBe(409);
  expect(ring()).not.toContain("shop-value");
  expect((await keep("shop.atlassian.net")).body).toMatchObject({ project: "shop", site: "shop.atlassian.net", done: "saved" });
  expect(ring()).toContain(`key=JIRA_API_TOKEN project=${shop}\tshop.atlassian.net shop-value`);
  expect(await jira()).toMatchObject({ project: "shop", there: true, kept: "keyring", works: "unknown" });
  writeFileSync(conf, "JIRA_BASE_URL=https://other.atlassian.net\nJIRA_EMAIL=me@example.invalid\n");
  expect(await jira()).toMatchObject({ there: true, works: "no", site: "other.atlassian.net" });
  expect((await save("JIRA_API_TOKEN", null, password, "shop")).body.done).toBe("removed");
  expect(ring()).not.toContain("JIRA_API_TOKEN");
});

test("the key of a project whose folder moved is shown as lost, and can be removed", async () => {
  const lost = async () => {
    const text = await (await fetch(`${base}/api/keys`, { headers: { "x-himmel-token": PAGE } })).text();
    expect(text).not.toContain("shop-value");
    return JSON.parse(text).lost;
  };
  await save("SHOP_STATS_KEY", "shop-value-all");
  const start = ring();
  await save("SHOP_STATS_KEY", "shop-value-own", password, "shop");
  expect(await lost()).toEqual([]);
  expect((await save("SHOP_STATS_KEY", null, password, undefined, shop)).status).toBe(400);
  renameSync(join(shop, ".git", "HEAD"), join(dir, "HEAD"));
  expect(await lost()).toEqual([]);
  renameSync(shop, `${shop}-moved`);
  expect(await lost()).toEqual([{ name: "SHOP_STATS_KEY", folder: shop }]);
  for (const [value, folder] of [["shop-value", shop], [null, blog]]) expect((await save("SHOP_STATS_KEY", value, password, undefined, folder!)).status).toBe(400);
  expect((await save("SHOP_STATS_KEY", null, "guess", undefined, shop)).status).toBe(401);
  expect((await save("SHOP_STATS_KEY", null, password, undefined, shop)).body).toMatchObject({ folder: shop, stored: false, done: "removed" });
  expect([await lost(), ring()]).toEqual([[], start]);
});

test("a name that Himmel uses, or that does not read like a key, is refused", async () => {
  const start = ring();
  for (const name of ["HIMMEL_UI_LOGIN", "HIMMELCTL_SUDO_PASSWORD", "HIMMEL_OTHER_TOKEN", "TELEGRAM_BRIDGE_BOT_TOKEN", "XAI_API_KEY", "ANTHROPIC_AUTH_TOKEN", "GH_TOKEN", "NPM_TOKEN", "SLACK_BOT_TOKEN", "BOAT_API_KEY", "HA_TOKEN", "LQ_API_KEY", "SOCKET_DEV_API_KEY", "CLOUDSDK_AUTH_ACCESS_TOKEN", "QMD_OPENAI_API_KEY", "JIRA_PROJECT_KEY", "NODE_OPTIONS", "PATH", "ARMAUTOMERGE", "shop_key", "SHOP_KEY=1", ""]) {
    expect([name, (await save(name, "shop-value")).status]).toEqual([name, 400]);
  }
  expect((await save("SHOP_STATS_KEY", "two words")).status).toBe(400);
  expect(ring()).toBe(start);
});
