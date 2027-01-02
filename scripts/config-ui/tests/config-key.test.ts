// Promise: POST /api/config/key: a key is saved or removed only after the page's password, and no answer, log or file shows its value.
import { test, expect, beforeEach, afterEach } from "bun:test";
import { cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { startServer } from "../server";
import { stubKeyring } from "./keyring-stub";
import { OPERATOR_CLEAN, sessionStub } from "./session-stub";

const TOKEN = "t".repeat(64);
const NAME = "TELEGRAM_BOT_TOKEN";
const bot = (n: number) => `1234567${n}:${"k".repeat(35)}`;
let dir = "", home = "", file = "", procBefore: string | undefined;
let stop: (() => void) | null = null;
let b: Awaited<ReturnType<typeof boot>>;

beforeEach(async () => {
  procBefore = process.env.HIMMELCTL_OPERATOR_PROC;
  process.env.HIMMELCTL_OPERATOR_PROC = OPERATOR_CLEAN;
  dir = mkdtempSync(join(tmpdir(), "config-key-"));
  home = join(dir, "home");
  file = join(home, ".claude", "channels", "telegram", ".env");
  mkdirSync(dirname(file), { recursive: true });
  b = await boot();
});
afterEach(() => {
  stop?.(); stop = null;
  if (procBefore === undefined) delete process.env.HIMMELCTL_OPERATOR_PROC; else process.env.HIMMELCTL_OPERATOR_PROC = procBefore;
  rmSync(dir, { recursive: true, force: true });
});

async function boot(o: { noLogin?: boolean } = {}) {
  const login = o.noLogin ? { env: stubKeyring(dir).env, cookie: async () => "", password: "" } : sessionStub(dir);
  const state = join(home, ".himmel", "state", "config-ui");
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, env: { CONFIG_UI_IDLE_MS: "60000", HIMMEL_CONFIG_DIR: join(home, ".himmel"), ...login.env, HOME: home, HIMMEL_SECRETS_KEYRING: "" } });
  stop = () => s.stop();
  const base = `http://127.0.0.1:${s.port}`;
  const ready = () => fetch(`${base}/api/none`, { headers: { "x-himmel-token": TOKEN } });
  while ((await ready()).status === 503) await Bun.sleep(50);
  const save = async (body: Record<string, unknown>, headers: Record<string, string> = {}) => {
    const r = await fetch(`${base}/api/config/key`, { method: "POST", headers: { "x-himmel-token": TOKEN, "content-type": "application/json", origin: base, ...headers }, body: JSON.stringify(body) });
    return { status: r.status, text: await r.text() };
  };
  return { save, password: login.password, cookie: () => login.cookie(base), log: join(state, "actions.jsonl") };
}
const ring = () => readFileSync(join(dir, "keyring.tsv"), "utf8");

test("the right password saves a key into the keyring, and only that it is stored is said", async () => {
  writeFileSync(file, `${NAME}=${bot(1)}\nTELEGRAM_AUTO_ACTIONS=x\n`);
  const r = await b.save({ name: NAME, value: bot(2), password: b.password });
  expect({ status: r.status, body: JSON.parse(r.text) }).toEqual({ status: 200, body: { name: NAME, stored: true, store: "keyring", done: "replaced" } });
  expect(ring()).toContain(`key=TELEGRAM_BRIDGE_BOT_TOKEN scope=user\t${bot(2)}`);
  expect(readFileSync(file, "utf8")).toBe("TELEGRAM_AUTO_ACTIONS=x\n");
  const log = readFileSync(b.log, "utf8");
  expect(log).toContain(NAME);
  for (const s of [bot(2), b.password]) expect(log).not.toContain(s);
});

test("an agent that holds the page's token, or a tab that is logged in, saves and removes nothing without the password", async () => {
  const cookie = await b.cookie(), before = ring();
  writeFileSync(file, `${NAME}=${bot(1)}\n`);
  for (const value of [bot(2), null]) {
    expect((await b.save({ name: NAME, value })).status).toBe(401);
    expect((await b.save({ name: NAME, value, password: "guess" }, { cookie })).status).toBe(401);
  }
  expect(ring()).toBe(before);
  expect(readFileSync(file, "utf8")).toBe(`${NAME}=${bot(1)}\n`);
});

test("a server that an agent started refuses also with the password", async () => {
  const before = ring(), agent = join(dir, "agent-proc");
  cpSync(OPERATOR_CLEAN, agent, { recursive: true });
  writeFileSync(join(agent, "environ.json"), '{"CLAUDECODE":"1"}\n');
  process.env.HIMMELCTL_OPERATOR_PROC = agent;
  const r = await b.save({ name: NAME, value: bot(2), password: b.password });
  expect(r.status).toBe(403);
  expect(r.text).toContain("operator-only");
  expect(ring()).toBe(before);
});

test("the Firecrawl key is saved too, and only here", async () => {
  const r = await b.save({ name: "FIRECRAWL_API_KEY", value: "fc-made-up", password: b.password });
  expect({ status: r.status, stored: JSON.parse(r.text).stored }).toEqual({ status: 200, stored: true });
  expect(ring()).toContain("key=FIRECRAWL_API_KEY scope=user\tfc-made-up");
});

test("null removes a key", async () => {
  writeFileSync(file, `${NAME}=${bot(1)}\n`);
  const r = await b.save({ name: NAME, value: null, password: b.password });
  expect({ status: r.status, body: JSON.parse(r.text) }).toEqual({ status: 200, body: { name: NAME, stored: false, store: null, done: "removed" } });
  expect(readFileSync(file, "utf8")).not.toContain(NAME);
});

test("a wrong value, an unknown name and half a request are refused, and no value comes back", async () => {
  const password = b.password, before = ring();
  const wrong = await b.save({ name: NAME, value: "not-a-bot-token", password });
  expect(wrong.status).toBe(400);
  expect(wrong.text).not.toContain("not-a-bot-token");
  expect((await b.save({ name: "HIMMEL_UI_LOGIN", value: "x", password })).status).toBe(400);
  expect((await b.save({ name: NAME, password })).status).toBe(400);
  expect(ring()).toBe(before);
  expect(existsSync(file)).toBe(false);
});

test("without a password on this computer the page says how to set one", async () => {
  stop?.();
  b = await boot({ noLogin: true });
  const r = await b.save({ name: NAME, value: bot(2), password: "anything" });
  expect(r.status).toBe(412);
  expect(r.text).toContain("--set-login");
});
