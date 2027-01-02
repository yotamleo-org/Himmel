// Promise: GET /api/keys and POST /api/keys/test: every key is listed with where it is kept and whether it works, a test asks only the key's own service, and no answer or file holds a value.
import { test, expect, beforeEach, afterEach, setDefaultTimeout } from "bun:test";
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { startServer } from "../server";
import { OPERATOR_CLEAN, sessionStub } from "./session-stub";

setDefaultTimeout(60_000);
const TOKEN = "t".repeat(64);
const BOT = `12345678:${"k".repeat(35)}`;
const SEAMS = ["HIMMELCTL_OPERATOR_PROC", "HIMMEL_LUNA_CONFIG_PATH"] as const;
let before: Record<string, string | undefined> = {};
let dir = "", home = "", results = "", t = 1_000_000_000_000;
let stop: (() => void) | null = null;
let calls: { url: string; headers: Headers }[] = [];
let answer: () => Response = () => new Response("{}");
let b: Awaited<ReturnType<typeof boot>>;

beforeEach(async () => {
  before = Object.fromEntries(SEAMS.map((k) => [k, process.env[k]]));
  dir = mkdtempSync(join(tmpdir(), "keys-"));
  home = join(dir, "home");
  results = join(home, ".himmel", "state", "config-ui", "key-tests.json");
  mkdirSync(join(home, ".himmel"), { recursive: true });
  Object.assign(process.env, { HIMMELCTL_OPERATOR_PROC: OPERATOR_CLEAN, HIMMEL_LUNA_CONFIG_PATH: join(home, ".himmel", "config.json") });
  calls = [];
  answer = () => new Response("{}");
  b = await boot();
});
afterEach(() => {
  stop?.(); stop = null;
  for (const k of SEAMS) { if (before[k] === undefined) delete process.env[k]; else process.env[k] = before[k]; }
  rmSync(dir, { recursive: true, force: true });
});

async function boot(more: Record<string, string> = {}) {
  const login = sessionStub(dir);
  const keyFetch = (async (url: string, init: RequestInit) => { calls.push({ url, headers: new Headers(init.headers) }); return answer(); }) as unknown as typeof fetch;
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, now: () => t, keyFetch, env: { CONFIG_UI_IDLE_MS: "60000", HIMMEL_CONFIG_DIR: join(home, ".himmel"), ...login.env, HOME: home, HIMMEL_SECRETS_KEYRING: "", ...more } });
  stop = () => s.stop();
  const base = `http://127.0.0.1:${s.port}`;
  while ((await fetch(`${base}/api/none`, { headers: { "x-himmel-token": TOKEN } })).status === 503) await Bun.sleep(50);
  const post = async (path: string, body: Record<string, unknown>) => {
    const r = await fetch(`${base}${path}`, { method: "POST", headers: { "x-himmel-token": TOKEN, "content-type": "application/json", origin: base }, body: JSON.stringify(body) });
    return { status: r.status, text: await r.text() };
  };
  const list = async () => { const text = await (await fetch(`${base}/api/keys`, { headers: { "x-himmel-token": TOKEN } })).text(); return { text, doc: JSON.parse(text) }; };
  return { post, list, check: async (name: string) => JSON.parse((await b.post("/api/keys/test", { name })).text), password: login.password };
}
const hold = (key: string, value: string) => writeFileSync(join(dir, "keyring.tsv"), `service=himmel key=${key} scope=user\t${value}\n`, { flag: "a" });
const row = (doc: { keys: { name: string }[] }, name: string) => doc.keys.find((k) => k.name === name) as Record<string, unknown>;

test("the list says what uses a key, where it is and what is missing, and shows no value", async () => {
  hold("OPENAI_API_KEY", "openai-value");
  hold("TELEGRAM_BRIDGE_BOT_TOKEN", BOT);
  const { text, doc } = await b.list();
  expect({ store: doc.store, storeState: doc.storeState }).toEqual({ store: "keyring", storeState: "open" });
  expect(row(doc, "OPENAI_API_KEY")).toMatchObject({ service: "OpenAI", there: true, kept: "keyring", works: "unknown", tested: null, canTest: true, canSave: true, usedBy: [{ kind: "model", id: "chat-notes", label: "Notes from your chats" }] });
  expect(row(doc, "TELEGRAM_BOT_TOKEN")).toMatchObject({ there: true, kept: "keyring", canTest: true });
  expect(row(doc, "JIRA_API_TOKEN")).toMatchObject({ there: false, kept: null, canTest: false, canSave: true });
  for (const v of ["openai-value", BOT, BOT.slice(-35)]) expect(text).not.toContain(v);
});

test("a key that is kept in the chosen vault is listed there, and a locked keyring is said", async () => {
  writeFileSync(join(home, ".himmel", "config.json"), '{"version":1,"keys":{"store":"1password"}}\n');
  hold("OPENAI_API_KEY", "openai-value");
  const open = (await b.list()).doc;
  expect([open.store, row(open, "OPENAI_API_KEY").kept]).toEqual(["1password", "1password"]);
  writeFileSync(join(dir, "keyring.tsv.locked"), "");
  const shut = (await b.list()).doc;
  expect([shut.storeState, row(shut, "OPENAI_API_KEY").there]).toEqual(["locked", null]);
});

test("a key that is only named here and lies in 1Password is listed there", async () => {
  const op = join(dir, "op");
  writeFileSync(op, "#!/bin/sh\nprintf openai-value\n");
  chmodSync(op, 0o755);
  stop?.();
  b = await boot({ HIMMEL_SECRETS_OP: "on", OP_BIN: op, OPENAI_API_KEY: "op://Himmel/openai/key" });
  expect(row((await b.list()).doc, "OPENAI_API_KEY")).toMatchObject({ there: true, kept: "1password" });
});

test("the bot's key that the environment gives is the one that is tested", async () => {
  hold("TELEGRAM_BRIDGE_BOT_TOKEN", BOT);
  stop?.();
  const given = `87654321:${"g".repeat(35)}`;
  b = await boot({ TELEGRAM_BOT_TOKEN: given });
  expect(row((await b.list()).doc, "TELEGRAM_BOT_TOKEN")).toMatchObject({ kept: "environment", canTest: true });
  expect((await b.check("TELEGRAM_BOT_TOKEN")).works).toBe("yes");
  expect(calls.map((c) => c.url)).toEqual([`https://api.telegram.org/bot${given}/getMe`]);
});

test("a test asks the key's own service once a minute, and the list remembers only the result", async () => {
  hold("OPENAI_API_KEY", "openai-value");
  expect(await b.check("OPENAI_API_KEY")).toEqual({ name: "OPENAI_API_KEY", works: "yes", why: "", tested: new Date(t).toISOString() });
  expect(calls.map((c) => [c.url, c.headers.get("authorization")])).toEqual([["https://api.openai.com/v1/models", "Bearer openai-value"]]);
  expect((await b.post("/api/keys/test", { name: "OPENAI_API_KEY" })).status).toBe(429);
  expect(calls.length).toBe(1);
  t += 60_001;
  answer = () => new Response("the key openai-value is wrong", { status: 401 });
  const no = await b.check("OPENAI_API_KEY");
  expect([no.works, no.why]).toEqual(["no", "OpenAI does not accept this key."]);
  expect(row((await b.list()).doc, "OPENAI_API_KEY")).toMatchObject({ works: "no", why: no.why, tested: no.tested });
  expect(readFileSync(results, "utf8")).not.toContain("openai-value");
});

test("a service that gives no clear answer, or cannot be reached, says neither yes nor no, and no key stands in the answer", async () => {
  hold("TELEGRAM_BRIDGE_BOT_TOKEN", BOT);
  answer = () => { throw new Error(`no route to https://api.telegram.org/bot${BOT}/getMe`); };
  const r = await b.post("/api/keys/test", { name: "TELEGRAM_BOT_TOKEN" });
  expect(JSON.parse(r.text)).toMatchObject({ works: "unknown", why: "Telegram could not be reached." });
  expect(r.text + readFileSync(results, "utf8")).not.toContain("k".repeat(35));
  hold("DEEPSEEK_API_KEY", "deepseek-value");
  answer = () => new Response("", { status: 403 });
  expect((await b.check("DEEPSEEK_API_KEY")).works).toBe("unknown");
});

test("a Firecrawl key for a server of your own is not sent to Firecrawl", async () => {
  hold("FIRECRAWL_API_KEY", "fc-value");
  stop?.();
  b = await boot({ FIRECRAWL_BASE_URL: "https://fc.example.invalid" });
  expect((await b.check("FIRECRAWL_API_KEY")).works).toBe("unknown");
  expect(calls).toEqual([]);
});

test("text that somebody wrote into the file of results is not shown", async () => {
  hold("OPENAI_API_KEY", "openai-value");
  mkdirSync(dirname(results), { recursive: true });
  const tested = new Date(t).toISOString();
  for (const entry of [{ found: "planted", tested }, { found: 7700112233, tested }, { found: "ok", tested: "planted" }, { works: "yes", why: "planted", tested }]) {
    writeFileSync(results, JSON.stringify({ OPENAI_API_KEY: entry }));
    const { text, doc } = await b.list();
    expect(text).not.toMatch(/planted|7700112233/);
    expect(row(doc, "OPENAI_API_KEY")).toMatchObject({ works: "unknown", tested: null });
  }
});

test("the Atlassian key goes to atlassian.net only, whatever address is set", async () => {
  hold("JIRA_API_TOKEN", "jira-value");
  const conf = join(home, ".himmel", "himmel.conf");
  for (const url of ["https://atlassian.net.example.invalid", "https://jira.example.invalid", "http://team.atlassian.net"]) {
    writeFileSync(conf, `JIRA_BASE_URL=${url}\nJIRA_EMAIL=me@example.invalid\n`);
    t += 60_001;
    expect((await b.check("JIRA_API_TOKEN")).works).toBe("unknown");
  }
  expect(calls).toEqual([]);
  writeFileSync(conf, "JIRA_BASE_URL=https://team.atlassian.net\nJIRA_EMAIL=me@example.invalid\n");
  t += 60_001;
  expect((await b.check("JIRA_API_TOKEN")).works).toBe("yes");
  hold("CONFLUENCE_API_TOKEN", "pages-value");
  expect(row((await b.list()).doc, "CONFLUENCE_API_TOKEN")).toMatchObject({ there: true, canTest: true, canSave: false });
  expect((await b.check("CONFLUENCE_API_TOKEN")).works).toBe("yes");
  expect(calls.map((c) => c.url)).toEqual(["https://team.atlassian.net/rest/api/3/myself", "https://team.atlassian.net/wiki/rest/api/user/current"]);
});

test("a model's key is saved only with the password, and the old test result goes", async () => {
  hold("OPENROUTER_API_KEY", "old-value");
  await b.check("OPENROUTER_API_KEY");
  const change = { name: "OPENROUTER_API_KEY", value: "new-value" };
  expect((await b.post("/api/setup/secret", { ...change, op: "set" })).status).toBe(400);
  expect((await b.post("/api/config/key", change)).status).toBe(401);
  const r = await b.post("/api/config/key", { ...change, password: b.password });
  expect({ status: r.status, body: JSON.parse(r.text) }).toEqual({ status: 200, body: { name: change.name, stored: true, store: "keyring", done: "replaced" } });
  expect(row((await b.list()).doc, change.name)).toMatchObject({ there: true, works: "unknown", tested: null });
});

test("the result goes as well when the setup page saves the key, or when the key is changed during the test", async () => {
  mkdirSync(dirname(results), { recursive: true });
  writeFileSync(results, JSON.stringify({ JIRA_API_TOKEN: { found: "ok", tested: new Date(t).toISOString() } }));
  hold("JIRA_API_TOKEN", "old-value");
  expect(row((await b.list()).doc, "JIRA_API_TOKEN")).toMatchObject({ works: "yes" });
  expect((await b.post("/api/setup/secret", { name: "JIRA_API_TOKEN", op: "set", value: "new-value" })).status).toBe(200);
  expect(row((await b.list()).doc, "JIRA_API_TOKEN")).toMatchObject({ there: true, works: "unknown", tested: null });
  hold("OPENROUTER_API_KEY", "old-value");
  answer = () => b.post("/api/config/key", { name: "OPENROUTER_API_KEY", value: "new-value", password: b.password }).then(() => new Response("{}")) as unknown as Response;
  expect((await b.post("/api/keys/test", { name: "OPENROUTER_API_KEY" })).status).toBe(409);
  expect(row((await b.list()).doc, "OPENROUTER_API_KEY")).toMatchObject({ there: true, works: "unknown", tested: null });
});

test("a line that only waits for its key is no key, and a broken settings file does not take the list away", async () => {
  const file = join(home, ".claude", "channels", "telegram", ".env");
  mkdirSync(dirname(file), { recursive: true });
  writeFileSync(file, "TELEGRAM_BOT_TOKEN=<your token>\n");
  for (const settings of ["{", '{"version":1,"keys":{"store":5}}']) {
    writeFileSync(join(home, ".himmel", "config.json"), settings);
    const { doc } = await b.list();
    expect(doc.store).toBe("keyring");
    expect(row(doc, "TELEGRAM_BOT_TOKEN")).toMatchObject({ there: false, kept: null });
  }
});

test("a key in an old file is not tested, and a name that is not in the list is refused", async () => {
  const file = join(home, ".claude", "channels", "telegram", ".env");
  mkdirSync(dirname(file), { recursive: true });
  writeFileSync(file, `TELEGRAM_BOT_TOKEN=${BOT}\n`);
  expect(row((await b.list()).doc, "TELEGRAM_BOT_TOKEN")).toMatchObject({ there: true, kept: "file", canTest: false });
  for (const name of ["HIMMELCTL_SUDO_PASSWORD", "HIMMEL_VAULT_TOKEN", "GOOGLE_HEALTH_REFRESH_TOKEN", 5]) expect((await b.post("/api/keys/test", { name })).status).toBe(400);
  expect(calls).toEqual([]);
});
