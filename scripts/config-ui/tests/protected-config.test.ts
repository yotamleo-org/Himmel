// Promise: POST /api/config/protected: a protected setting is saved only after the page's password, one at a time, and only when nobody changed it meanwhile.
import { test, expect, beforeEach, afterEach, setDefaultTimeout } from "bun:test";
import { cpSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { sections } from "../../himmelctl/lib/luna-config.js";
import { startServer } from "../server";
import { stubKeyring } from "./keyring-stub";
import { OPERATOR_CLEAN, sessionStub } from "./session-stub";

setDefaultTimeout(60_000);
const TOKEN = "t".repeat(64);
const PATH = "policy.limits.fleetCap";
const SEAMS = ["HOME", "HIMMEL_LUNA_CONFIG_PATH", "HIMMEL_CONFIG_DIR", "HIMMEL_PROVENANCE_DIR", "HIMMELCTL_OPERATOR_PROC", "HIMMEL_POLICY_FOLLOWS_HOME", "HIMMEL_CONFIG_AUDIT_ENV_FILE", "HIMMEL_CONFIG_AUDIT_DIR"] as const;
let saved: Record<string, string | undefined> = {};
let dir = "", cfg = "";
let stop: (() => void) | null = null;

beforeEach(() => {
  saved = Object.fromEntries(SEAMS.map((k) => [k, process.env[k]]));
  dir = mkdtempSync(join(tmpdir(), "protected-config-"));
  const conf = join(dir, "home", ".himmel");
  mkdirSync(conf, { recursive: true });
  cfg = join(conf, "config.json");
  writeFileSync(cfg, JSON.stringify({ version: 1, policy: { limits: { fleetCap: 3 }, guards: { "block-git-stash": "off" } } }) + "\n");
  Object.assign(process.env, {
    HOME: join(dir, "home"), HIMMEL_LUNA_CONFIG_PATH: cfg, HIMMEL_CONFIG_DIR: conf, HIMMEL_PROVENANCE_DIR: join(dir, "prov"), HIMMELCTL_OPERATOR_PROC: OPERATOR_CLEAN,
    HIMMEL_POLICY_FOLLOWS_HOME: "1", HIMMEL_CONFIG_AUDIT_ENV_FILE: join(dir, "no.env"), HIMMEL_CONFIG_AUDIT_DIR: join(dir, "audit"),
  });
});
afterEach(() => {
  stop?.(); stop = null;
  for (const k of SEAMS) { if (saved[k] === undefined) delete process.env[k]; else process.env[k] = saved[k]; }
  rmSync(dir, { recursive: true, force: true });
});

function boot(o: { noLogin?: boolean } = {}) {
  const login = o.noLogin ? { env: stubKeyring(dir).env, cookie: async () => "", password: "" } : sessionStub(dir);
  const seams = Object.fromEntries(SEAMS.map((k) => [k, process.env[k]]));
  let t = 1_000_000;
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, now: () => t, env: { CONFIG_UI_IDLE_MS: "60000", ...login.env, ...seams } });
  stop = () => s.stop();
  const base = `http://127.0.0.1:${s.port}`;
  const save = (body: Record<string, unknown>, headers: Record<string, string> = {}) => fetch(`${base}/api/config/protected`, {
    method: "POST", headers: { "x-himmel-token": TOKEN, "content-type": "application/json", origin: base, ...headers }, body: JSON.stringify(body),
  });
  return { save, password: login.password, cookie: () => login.cookie(base), advance: (ms: number) => { t += ms; } };
}
const doc = () => JSON.parse(readFileSync(cfg, "utf8"));
const bytes = () => readFileSync(cfg, "utf8");

test("the right password saves one setting and answers with the old and the new value", async () => {
  const b = boot();
  const r = await b.save({ path: PATH, value: 2, seen: 3, password: b.password });
  const text = await r.text();
  expect(text).not.toContain(b.password);
  expect({ status: r.status, body: JSON.parse(text) }).toEqual({ status: 200, body: { path: PATH, old: 3, new: 2 } });
  expect(doc().policy).toEqual({ limits: { fleetCap: 2 }, guards: { "block-git-stash": "off" } });
  expect((await b.save({ path: PATH, value: null, seen: 2, password: b.password })).status).toBe(200);
  expect(doc().policy.limits.fleetCap).toBeUndefined();
});

test("an agent that holds the page's token, or a tab that is logged in, saves nothing without the password", async () => {
  const b = boot(), before = bytes(), cookie = await b.cookie();
  expect(cookie).toContain("himmel_session=");
  const change = { path: PATH, value: 2, seen: 3 };
  expect((await b.save(change)).status).toBe(401);
  expect((await b.save(change, { cookie })).status).toBe(401);
  for (const password of ["", "guess", 5]) expect((await b.save({ ...change, password })).status).toBe(401);
  const shut = await b.save({ ...change, password: b.password });
  expect(shut.status).toBe(429);
  expect(Number(shut.headers.get("retry-after"))).toBeGreaterThan(0);
  expect(bytes()).toBe(before);
  b.advance(15 * 60 * 1000 + 1);
  expect((await b.save({ ...change, password: b.password })).status).toBe(200);
});

test("a server that an agent started refuses also with the password", async () => {
  const b = boot(), before = bytes(), agent = join(dir, "agent-proc");
  cpSync(OPERATOR_CLEAN, agent, { recursive: true });
  writeFileSync(join(agent, "environ.json"), '{"CLAUDECODE":"1"}\n');
  process.env.HIMMELCTL_OPERATOR_PROC = agent;
  const r = await b.save({ path: PATH, value: 2, seen: 3, password: b.password });
  expect(r.status).toBe(403);
  expect((await r.json()).error).toContain("operator-only");
  expect(bytes()).toBe(before);
});

test("a setting that asks for a yes is explained first, also through the section above it", async () => {
  const b = boot(), before = bytes(), password = b.password, list = sections(), kept = [...list];
  const asks = [PATH, "telegram.project"].map((path) => ({ path, protected: true, confirm: true, explanation: `what ${path} opens` }));
  list.splice(0, list.length, ...asks, ...kept.filter((s: { path: string }) => s.path !== "telegram.project"));
  try {
    const one = { path: PATH, value: 2, seen: 3, password }, above = { path: "telegram", value: { project: "/work/shop" }, seen: null, password };
    for (const [change, path] of [[one, PATH], [above, "telegram.project"]] as const) {
      for (const more of [{}, { confirmed: "yes" }]) {
        const r = await b.save({ ...change, ...more });
        expect({ status: r.status, confirm: (await r.json()).confirm }).toEqual({ status: 428, confirm: [{ path, explanation: `what ${path} opens` }] });
      }
    }
    expect(bytes()).toBe(before);
    expect((await b.save({ ...one, confirmed: true })).status).toBe(200);
    expect((await b.save({ ...above, confirmed: true })).status).toBe(200);
    expect([doc().policy.limits.fleetCap, doc().telegram.project]).toEqual([2, "/work/shop"]);
    expect((await b.save({ path: PATH, value: null, seen: 2, password })).status).toBe(200);
  } finally { list.splice(0, list.length, ...kept); }
});

test("a setting that was changed meanwhile is not overwritten", async () => {
  const b = boot();
  writeFileSync(cfg, JSON.stringify({ version: 1, policy: { limits: { fleetCap: 4 } } }) + "\n");
  const before = bytes(), r = await b.save({ path: PATH, value: 2, seen: 3, password: b.password });
  expect(r.status).toBe(409);
  expect((await r.json()).old).toBe(4);
  expect(bytes()).toBe(before);
});

test("a wrong value, a setting that is not protected, a whole group and half a request are refused", async () => {
  const b = boot(), before = bytes(), password = b.password;
  expect((await b.save({ path: PATH, value: "many", seen: 3, password })).status).toBe(422);
  expect((await b.save({ path: "CR_PROFILE", value: "none", seen: null, password })).status).toBe(422);
  expect((await b.save({ path: "policy", value: {}, seen: null, password })).status).toBe(422);
  expect((await b.save({ path: "policy.limits", value: {}, seen: { fleetCap: 3 }, password })).status).toBe(422);
  expect((await b.save({ path: PATH, value: 2, password })).status).toBe(400);
  expect(bytes()).toBe(before);
});

test("without a password on this computer the page says how to set one", async () => {
  const b = boot({ noLogin: true }), r = await b.save({ path: PATH, value: 2, seen: 3, password: "anything" });
  expect(r.status).toBe(412);
  expect((await r.json()).error).toContain("--set-login");
});
