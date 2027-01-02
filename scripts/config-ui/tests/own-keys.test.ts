// Promise: a key under a name of the user's own is saved only with the page's password, stands in the list without its value, reaches a script that asks for it by name, and no name of Himmel's own is taken.
import { test, expect, beforeEach, afterEach, setDefaultTimeout } from "bun:test";
import { execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { startServer } from "../server";
import { OPERATOR_CLEAN, sessionStub } from "./session-stub";

setDefaultTimeout(60_000);
const PAGE = "t".repeat(64);
const TOOL = join(import.meta.dir, "../../lib/himmel-secrets");
const SEAMS = ["HIMMELCTL_OPERATOR_PROC", "HIMMEL_LUNA_CONFIG_PATH"] as const;
let before: Record<string, string | undefined> = {};
let dir = "", password = "", base = "";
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
  const login = sessionStub(dir);
  password = login.password;
  env = { CONFIG_UI_IDLE_MS: "60000", HIMMEL_CONFIG_DIR: join(home, ".himmel"), ...login.env, HOME: home, HIMMEL_SECRETS_KEYRING: "" };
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

const save = async (name: string, value: unknown, pass = password) => {
  const r = await fetch(`${base}/api/config/key`, { method: "POST", headers: { "x-himmel-token": PAGE, "content-type": "application/json", origin: base }, body: JSON.stringify({ name, value, password: pass }) });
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
  expect(await own()).toMatchObject([{ name: "SHOP_STATS_KEY", custom: true, there: true, kept: "keyring", usedBy: [], canTest: false, canSave: true, works: "unknown" }]);
  const said = execFileSync("bash", [TOOL, "exec", "--keys", "SHOP_STATS_KEY", "--", "bash", "-c", "echo $SHOP_STATS_KEY"], { cwd: dir, env: { ...process.env, ...env }, encoding: "utf8" });
  expect(said.trim()).toBe("shop-value-2");
  expect((await save("SHOP_STATS_KEY", null)).body.done).toBe("removed");
  expect(await own()).toEqual([]);
});

test("a name that Himmel uses, or that does not read like a key, is refused", async () => {
  const start = ring();
  for (const name of ["HIMMEL_UI_LOGIN", "HIMMELCTL_SUDO_PASSWORD", "HIMMEL_OTHER_TOKEN", "TELEGRAM_BRIDGE_BOT_TOKEN", "XAI_API_KEY", "ANTHROPIC_AUTH_TOKEN", "GH_TOKEN", "NPM_TOKEN", "SLACK_BOT_TOKEN", "BOAT_API_KEY", "HA_TOKEN", "LQ_API_KEY", "SOCKET_DEV_API_KEY", "CLOUDSDK_AUTH_ACCESS_TOKEN", "QMD_OPENAI_API_KEY", "JIRA_PROJECT_KEY", "NODE_OPTIONS", "PATH", "ARMAUTOMERGE", "shop_key", "SHOP_KEY=1", ""]) {
    expect([name, (await save(name, "shop-value")).status]).toEqual([name, 400]);
  }
  expect((await save("SHOP_STATS_KEY", "two words")).status).toBe(400);
  expect(ring()).toBe(start);
});
