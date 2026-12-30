// GET/POST /api/vm — the config UI edits vm.mode and vm.remote through luna-config.js
// (validateVm before write, atomic save). Every test points the config path and HOME at a temp dir.
import { test, expect, beforeEach, afterEach } from "bun:test";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { startServer } from "../server";
import { reportsAround, countedReport } from "./reports-around";
import { OPERATOR_CLEAN, sessionStub } from "./session-stub";
// @ts-expect-error CommonJS module without types
import { defaultConfig, configPath } from "../../himmelctl/lib/luna-config.js";

const STUB = join(import.meta.dir, "stub-himmelctl.js");
const TOKEN = "t".repeat(64);
const SAVED = ["HOME", "HIMMEL_LUNA_CONFIG_PATH", "HIMMEL_PROVENANCE_DIR", "HIMMELCTL_OPERATOR_PROC", "HIMMEL_POLICY_FOLLOWS_HOME", "HIMMEL_CONFIG_AUDIT_ENV_FILE", "HIMMEL_CONFIG_AUDIT_DIR"] as const;
let saved: Record<string, string | undefined> = {};
let dir = "";
let cfg = "";
let stop: (() => void) | null = null;
let login: ReturnType<typeof sessionStub>;

beforeEach(() => {
  saved = Object.fromEntries(SAVED.map((k) => [k, process.env[k]]));
  dir = mkdtempSync(join(tmpdir(), "vm-config-"));
  const home = join(dir, "home");
  mkdirSync(home);
  cfg = join(dir, "config.json");
  process.env.HOME = home;
  process.env.HIMMEL_LUNA_CONFIG_PATH = cfg;
  process.env.HIMMEL_PROVENANCE_DIR = join(dir, "prov");
  process.env.HIMMELCTL_OPERATOR_PROC = OPERATOR_CLEAN;
  process.env.HIMMEL_POLICY_FOLLOWS_HOME = "1";
  process.env.HIMMEL_CONFIG_AUDIT_ENV_FILE = join(dir, "no.env");
  process.env.HIMMEL_CONFIG_AUDIT_DIR = join(dir, "audit");
  login = sessionStub(dir);
});
afterEach(() => {
  stop?.(); stop = null;
  for (const k of SAVED) { if (saved[k] === undefined) delete process.env[k]; else process.env[k] = saved[k]; }
  rmSync(dir, { recursive: true, force: true });
});

function boot(extra: Record<string, string | undefined> = {}) {
  expect(configPath().startsWith(tmpdir())).toBe(true);
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, env: { HOME: process.env.HOME, CONFIG_UI_HIMMELCTL: STUB, CONFIG_UI_IDLE_MS: "60000", ...login.env, ...extra } });
  stop = () => s.stop();
  return s.port;
}
const seed = (extra: Record<string, unknown> = {}) => {
  const doc = { ...defaultConfig(), ...extra };
  doc.luna.vaultPath = "/seeded/vault";
  doc.bridge.enabled = true;
  writeFileSync(cfg, JSON.stringify(doc, null, 2) + "\n");
  return doc;
};
const read = () => JSON.parse(readFileSync(cfg, "utf8"));
const get = (port: number, headers: Record<string, string> = { "X-Himmel-Token": TOKEN }) => fetch(`http://127.0.0.1:${port}/api/vm`, { headers });
const post = (port: number, body: unknown, headers: Record<string, string> = {}) => fetch(`http://127.0.0.1:${port}/api/vm`, {
  method: "POST",
  headers: { "X-Himmel-Token": TOKEN, "Content-Type": "application/json", Origin: `http://127.0.0.1:${port}`, ...headers },
  body: JSON.stringify(body),
});
const operatorPost = async (port: number, body: unknown) => post(port, body, { cookie: await login.cookie(`http://127.0.0.1:${port}`) });
const withoutVm = (d: Record<string, unknown>) => { const { vm, ...o } = d; void vm; return o; };

test("GET with no vm section answers the resolver default, local", async () => {
  seed();
  const port = boot();
  const r = await get(port);
  expect(r.status).toBe(200);
  expect(await r.json()).toEqual({ mode: "local", remote: null });
});

test("GET with no config file at all answers local and writes nothing", async () => {
  const port = boot();
  const r = await get(port);
  expect(r.status).toBe(200);
  expect((await r.json()).mode).toBe("local");
  expect(() => readFileSync(cfg)).toThrow();
});

test("POST local saves vm.mode=local and leaves every other section as it was", async () => {
  const before = seed();
  const port = boot();
  const r = await operatorPost(port, { mode: "local" });
  expect(r.status).toBe(200);
  const after = read();
  expect(after.vm).toEqual({ mode: "local" });
  expect(withoutVm(after)).toEqual(withoutVm(before));
});

test("saving the vm choice keeps vm.places and vm.pool", async () => {
  const kept = { places: [{ kind: "local-vm" }], pool: { max: 2 } };
  seed({ vm: { mode: "local", ...kept } });
  const port = boot();
  expect((await operatorPost(port, { mode: "none" })).status).toBe(200);
  expect(read().vm).toEqual({ mode: "none", ...kept });
});

test("saving a vm setting keeps vm.places", async () => {
  const places = [{ kind: "boat", never: ["unpublished"] }];
  seed({ vm: { places } });
  const port = boot();
  expect((await post(port, { mode: "none" })).status).toBe(200);
  expect(read().vm).toEqual({ mode: "none", places });
});

test("POST remote saves ssh, numeric port and identity", async () => {
  const before = seed();
  const port = boot();
  const r = await operatorPost(port, { mode: "remote", remote: { ssh: "ops@vm.example", port: "2200", identity: "~/.ssh/id_test" } });
  expect(r.status).toBe(200);
  const after = read();
  expect(after.vm).toEqual({ mode: "remote", remote: { ssh: "ops@vm.example", port: 2200, identity: "~/.ssh/id_test" } });
  expect(withoutVm(after)).toEqual(withoutVm(before));
  expect(await (await get(port)).json()).toEqual({ mode: "remote", remote: { ssh: "ops@vm.example", port: 2200, identity: "~/.ssh/id_test" } });
});

test("POST remote with only ssh leaves port and identity to the resolver defaults", async () => {
  seed();
  const port = boot();
  expect((await operatorPost(port, { mode: "remote", remote: { ssh: "ops@vm.example", port: "", identity: "" } })).status).toBe(200);
  expect(read().vm).toEqual({ mode: "remote", remote: { ssh: "ops@vm.example" } });
});

test("POST none saves vm.mode=none and drops a previous remote", async () => {
  seed({ vm: { mode: "remote", remote: { ssh: "ops@vm.example" } } });
  const port = boot();
  expect((await operatorPost(port, { mode: "none" })).status).toBe(200);
  expect(read().vm).toEqual({ mode: "none" });
});

test("invalid input is refused with the validator message and writes nothing", async () => {
  seed();
  const port = boot();
  const bytes = readFileSync(cfg, "utf8");
  const cases: [unknown, RegExp][] = [
    [{ mode: "Local" }, /vm\.mode/],
    [{ mode: "sometimes" }, /vm\.mode/],
    [{ mode: "remote", remote: {} }, /vm\.remote\.ssh/],
    [{ mode: "remote", remote: { ssh: "-oProxyCommand=x" } }, /vm\.remote\.ssh/],
    [{ mode: "remote", remote: { ssh: "ops@vm.example", port: "70000" } }, /vm\.remote\.port/],
    [{ mode: "remote", remote: { ssh: "ops@vm.example", identity: "a b" } }, /vm\.remote\.identity/],
  ];
  for (const [body, msg] of cases) {
    const r = await operatorPost(port, body);
    expect(r.status).toBe(400);
    expect((await r.json()).error).toMatch(msg);
    expect(readFileSync(cfg, "utf8")).toBe(bytes);
  }
});

test("a malformed config file is never rewritten", async () => {
  writeFileSync(cfg, "{ not json");
  const port = boot();
  const r = await operatorPost(port, { mode: "none" });
  expect(r.status).toBe(422);
  expect(readFileSync(cfg, "utf8")).toBe("{ not json");
});

test("the write needs the token, the same origin and a JSON body", async () => {
  seed();
  const port = boot();
  expect((await post(port, { mode: "none" }, { "X-Himmel-Token": "x".repeat(64) })).status).toBe(401);
  expect((await post(port, { mode: "none" }, { Origin: "http://evil.test" })).status).toBe(403);
  expect((await post(port, { mode: "none" }, { "Content-Type": "text/plain" })).status).toBe(415);
  expect((await get(port, {})).status).toBe(401);
  expect(read().vm).toBeUndefined();
});

test("a token-only write of the remote target is 403 and writes nothing; vm.mode alone is accepted", async () => {
  seed();
  const port = boot();
  const bytes = readFileSync(cfg, "utf8");
  const refused = await post(port, { mode: "remote", remote: { ssh: "ops@vm.example" } });
  expect(refused.status).toBe(403);
  expect((await refused.json()).error).toContain("himmelctl config set vm.remote.ssh");
  expect(readFileSync(cfg, "utf8")).toBe(bytes);
  expect((await post(port, { mode: "none" })).status).toBe(200);
  expect(read().vm).toEqual({ mode: "none" });
});

test("a token-only write refuses a remote target that landed just before the write", async () => {
  const raced = { ...seed(), vm: { mode: "remote", remote: { ssh: "ops@vm.example" } } };
  const call = `
    const { writeFileSync } = require("node:fs");
    const lib = require(${JSON.stringify(join(import.meta.dir, "../../himmelctl/lib/luna-config.js"))});
    for (const name of ["save", "update"]) {
      const real = lib[name];
      lib[name] = (...args) => { writeFileSync(${JSON.stringify(cfg)}, ${JSON.stringify(JSON.stringify(raced))}); return real(...args); };
    }
    const { writeVm } = await import(${JSON.stringify(join(import.meta.dir, "../vm-config"))});
    console.log(writeVm({ mode: "local" }, { session: false }).status);`;
  const child = Bun.spawnSync([process.execPath, "-e", call], { env: { ...process.env } });
  expect(child.stdout.toString().trim()).toBe("403");
  expect(read().vm).toEqual(raced.vm);
});

test("14316: saving a vm setting invalidates the cached health report", async () => {
  seed();
  const port = boot(countedReport(dir));
  expect(await reportsAround(`http://127.0.0.1:${port}`, TOKEN, () => operatorPost(port, { mode: "none" }))).toEqual({ status: 200, reports: [1, 2] });
});
