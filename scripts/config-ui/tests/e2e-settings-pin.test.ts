// Promise: the server each e2e fixture boots saves settings only inside the fixture's scratch home, whatever the caller's environment names.
import { afterAll, beforeAll, expect, test } from "bun:test";
import { mkdirSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { bootAgui } from "./e2e/agui-fixtures";
import { boot } from "./e2e/fixtures";

const PRELOAD = resolve(__dirname, "../../evidence/fixtures/fake-account-home.cjs");
const KEYS = ["NODE_OPTIONS", "FAKE_ACCOUNT_HOME", "PROBE_OUT", "HIMMEL_LUNA_CONFIG_PATH", "HIMMEL_POLICY_FOLLOWS_HOME"] as const;
const saved = Object.fromEntries(KEYS.map((k) => [k, process.env[k]]));
let dir = "", account = "", inheritedConfig = "", probe = "";

beforeAll(() => {
  dir = mkdtempSync(join(tmpdir(), "cfgui-pin-"));
  account = join(dir, "account");
  inheritedConfig = join(account, ".himmel", "config.json");
  probe = join(dir, "probe.json");
  mkdirSync(join(account, ".himmel"), { recursive: true });
  delete process.env.HIMMEL_POLICY_FOLLOWS_HOME;
  Object.assign(process.env, {
    NODE_OPTIONS: `--require=${PRELOAD}`, FAKE_ACCOUNT_HOME: account, PROBE_OUT: probe,
    HIMMEL_LUNA_CONFIG_PATH: inheritedConfig,
  });
});

afterAll(() => {
  for (const k of KEYS) {
    if (saved[k] === undefined) delete process.env[k];
    else process.env[k] = saved[k];
  }
  rmSync(dir, { recursive: true, force: true });
});

const seen = () => JSON.parse(readFileSync(probe, "utf8")) as { config: string; policy: string };

test("control: the fake account home is what an unpinned node resolves", () => {
  const r = Bun.spawnSync(["node", "-e", "process.stdout.write(require('node:os').userInfo().homedir)"], { env: process.env });
  expect(r.stdout.toString()).toBe(account);
});

test.serial("boot() pins both settings lookups to its scratch home", async () => {
  rmSync(probe, { force: true });
  const h = await boot();
  try {
    const want = join(h.home, ".himmel", "config.json");
    expect(seen()).toEqual({ config: want, policy: want });
  } finally {
    await h.stop();
  }
});

test.serial("bootAgui() pins both settings lookups to its scratch home", async () => {
  rmSync(probe, { force: true });
  const h = await bootAgui();
  try {
    const { config, policy } = seen();
    expect(policy).toBe(config);
    expect(config).not.toBe(inheritedConfig);
    expect(config).toContain("agui-e2e-");
  } finally {
    await h.stop();
  }
});
