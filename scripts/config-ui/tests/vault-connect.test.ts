// Promise: POST /api/keys/connect: a vault is connected only after the page's password, its question is asked before a key moves, and its token goes only into the keyring.
import { test, expect, beforeEach, afterEach, setDefaultTimeout } from "bun:test";
import { chmodSync, cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { FROM_VAULT, ONLY_VAULT, TO_VAULT } from "../keys";
import { startServer } from "../server";
import { OPERATOR_CLEAN, sessionStub } from "./session-stub";

setDefaultTimeout(60_000);
const PAGE = "t".repeat(64);
const SEAMS = ["HIMMELCTL_OPERATOR_PROC", "HIMMEL_LUNA_CONFIG_PATH"] as const;
let before: Record<string, string | undefined> = {};
let dir = "", home = "", ran = "";
let stop: (() => void) | null = null;
let b: Awaited<ReturnType<typeof boot>>;

beforeEach(async () => {
  before = Object.fromEntries(SEAMS.map((k) => [k, process.env[k]]));
  dir = mkdtempSync(join(tmpdir(), "vault-connect-"));
  home = join(dir, "home");
  ran = join(dir, "ran");
  mkdirSync(join(home, ".himmel"), { recursive: true });
  const conf = join(home, ".himmel", "config.json");
  writeFileSync(conf, '{"version":1,"keys":{"store":"1password"}}\n');
  Object.assign(process.env, { HIMMELCTL_OPERATOR_PROC: OPERATOR_CLEAN, HIMMEL_LUNA_CONFIG_PATH: conf });
  const tool = join(dir, "key-tool");
  writeFileSync(tool, `#!/usr/bin/env bash
echo "$*" >>"${ran}"
[ ! -e "${dir}/refuse" ] || { printf 'himmel-secrets: %s\\n' '1password says: refused ***' '1password was not reached; no key was moved' >&2; exit 2; }
echo 'These keys of this computer are not in the vault yet and are copied there: A_KEY B_KEY'
echo 'These keys have another value in the vault, which is taken; the one here is kept for 7 days: C_KEY'
echo 'These keys of the vault are not on this computer yet and are copied here: D_KEY'
[ "\${2:-}" = --yes ] || { echo 'himmel-secrets: no key was moved' >&2; exit 2; }
echo 'took C_KEY from the vault'
echo 'took D_KEY from the vault'
`);
  chmodSync(tool, 0o755);
  b = await boot(tool);
});
afterEach(() => {
  stop?.(); stop = null;
  for (const k of SEAMS) { if (before[k] === undefined) delete process.env[k]; else process.env[k] = before[k]; }
  rmSync(dir, { recursive: true, force: true });
});

async function boot(keyTool: string) {
  const login = sessionStub(dir);
  const s = startServer({ onIdle: () => {}, port: 0, token: PAGE, keyTool, env: { CONFIG_UI_IDLE_MS: "60000", HIMMEL_CONFIG_DIR: join(home, ".himmel"), ...login.env, HOME: home, HIMMEL_SECRETS_KEYRING: "", HIMMEL_POLICY_FOLLOWS_HOME: "" } });
  stop = () => s.stop();
  const base = `http://127.0.0.1:${s.port}`;
  while ((await fetch(`${base}/api/none`, { headers: { "x-himmel-token": PAGE } })).status === 503) await Bun.sleep(50);
  const post = async (path: string, body: Record<string, unknown>) => {
    const r = await fetch(`${base}${path}`, { method: "POST", headers: { "x-himmel-token": PAGE, "content-type": "application/json", origin: base }, body: JSON.stringify(body) });
    const text = await r.text();
    return { status: r.status, text, body: text.startsWith("{") ? JSON.parse(text) : {} };
  };
  return { post, password: login.password };
}
const ring = () => readFileSync(join(dir, "keyring.tsv"), "utf8");

test("the question comes back with the names, and only a yes moves keys", async () => {
  const ask = await b.post("/api/keys/connect", { password: b.password });
  expect({ status: ask.status, confirm: ask.body.confirm }).toEqual({ status: 428, confirm: { copy: ["A_KEY", "B_KEY"], replace: ["C_KEY"], fetch: ["D_KEY"] } });
  const done = await b.post("/api/keys/connect", { password: b.password, confirmed: true });
  expect({ status: done.status, body: done.body }).toEqual({ status: 200, body: { store: "1password", copied: ["A_KEY", "B_KEY"], taken: ["C_KEY", "D_KEY"] } });
  expect(readFileSync(ran, "utf8")).toBe("connect\nconnect --yes\n");
  const tool = readFileSync(join(import.meta.dir, "../../lib/himmel-secrets"), "utf8");
  for (const sentence of [TO_VAULT, FROM_VAULT, ONLY_VAULT]) expect(tool).toMatch(sentence);
});

test("without the password, or on a server that an agent started, nothing runs", async () => {
  for (const password of [undefined, "guess"]) expect((await b.post("/api/keys/connect", { password, confirmed: true })).status).toBe(401);
  const agent = join(dir, "agent-proc");
  cpSync(OPERATOR_CLEAN, agent, { recursive: true });
  writeFileSync(join(agent, "environ.json"), '{"CLAUDECODE":"1"}\n');
  process.env.HIMMELCTL_OPERATOR_PROC = agent;
  expect((await b.post("/api/keys/connect", { password: b.password, confirmed: true })).status).toBe(403);
  expect((await b.post("/api/config/key", { name: "HIMMEL_VAULT_TOKEN", value: "tok", password: b.password })).status).toBe(403);
  expect(existsSync(ran)).toBe(false);
  expect(ring()).not.toContain("HIMMEL_VAULT_TOKEN");
});

test("a vault that refuses is said in its own words", async () => {
  writeFileSync(join(dir, "refuse"), "");
  const r = await b.post("/api/keys/connect", { password: b.password, confirmed: true });
  expect({ status: r.status, error: r.body.error }).toEqual({ status: 409, error: "1password says: refused ***" });
});

test("the vault's token goes into the keyring, and with a locked keyring nowhere", async () => {
  const save = (value: unknown) => b.post("/api/config/key", { name: "HIMMEL_VAULT_TOKEN", value, password: b.password });
  expect((await save("two words")).status).toBe(400);
  writeFileSync(join(dir, "keyring.tsv.locked"), "");
  expect((await save("tok-made-up")).status).toBeGreaterThanOrEqual(400);
  expect(ring()).not.toContain("HIMMEL_VAULT_TOKEN");
  rmSync(join(dir, "keyring.tsv.locked"));
  const r = await save("tok-made-up");
  expect({ status: r.status, body: r.body }).toEqual({ status: 200, body: { name: "HIMMEL_VAULT_TOKEN", stored: true, store: "keyring", done: "saved" } });
  expect(r.text).not.toContain("tok-made-up");
  expect(ring()).toContain("key=HIMMEL_VAULT_TOKEN scope=user\ttok-made-up");
});
