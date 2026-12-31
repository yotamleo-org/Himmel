// Promise: the settings API never emits a secret value and a redacted placeholder never overwrites a stored one.
import { test, expect, afterEach } from "bun:test";
import { randomBytes } from "node:crypto";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { startServer } from "../server";
import { usePolicyHome } from "./policy-home";

const STUB = join(import.meta.dir, "stub-himmelctl.js");
const TOKEN = "t".repeat(64);
const cleanups: (() => void)[] = [];
afterEach(() => { while (cleanups.length) cleanups.pop()!(); });

const canary = () => "e2e-canary-" + randomBytes(12).toString("hex");

function boot(envExtra: Record<string, string> = {}) {
  const dir = mkdtempSync(join(tmpdir(), "setup-redaction-"));
  const home = join(dir, "home"), root = join(dir, "root"), project = join(dir, "project");
  for (const d of [home, root, project]) mkdirSync(d);
  cleanups.push(usePolicyHome(home));
  const s = startServer({ onIdle: () => {},
    port: 0, token: TOKEN, root, projectRoot: project,
    env: { PATH: process.env.PATH, CONFIG_UI_HIMMELCTL: STUB, CONFIG_UI_IDLE_MS: "60000", HOME: home,
      HIMMEL_POLICY_FOLLOWS_HOME: "1", HIMMEL_SECRETS_KEYRING: "off", ...envExtra },
  });
  cleanups.push(() => { s.stop(); rmSync(dir, { recursive: true, force: true }); });
  const base = `http://127.0.0.1:${s.port}`;
  const headers = { "content-type": "application/json", origin: base, "x-himmel-token": TOKEN };
  const get = (p: string) => fetch(base + p, { headers });
  const post = (p: string, body: unknown) => fetch(base + p, { method: "POST", headers, body: JSON.stringify(body) });
  return { root, get, post, store: join(root, ".env") };
}

test("GET /api/setup marks each stored secret { stored: true } and never carries the value", async () => {
  const b = boot();
  const v = canary();
  writeFileSync(b.store, `JIRA_API_TOKEN=${v}\n`, { mode: 0o600 });
  const text = await (await b.get("/api/setup")).text();
  expect(text).not.toContain(v);
  const rows = JSON.parse(text).secrets as { name: string; stored: unknown; status: string }[];
  const row = rows.find((r) => r.name === "JIRA_API_TOKEN")!;
  expect(row.stored).toBe(true);
  expect(rows.filter((r) => r.name !== "JIRA_API_TOKEN").every((r) => typeof r.stored === "boolean")).toBe(true);
  expect(rows.find((r) => r.name === "TELEGRAM_BOT_TOKEN")!.stored).toBe(false);
});

test("GET /api/setup carries the source each secret is served from, never the value", async () => {
  const v = canary();
  const dir = mkdtempSync(join(tmpdir(), "setup-source-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const cred = join(dir, "cred");
  mkdirSync(cred);
  writeFileSync(join(cred, "JIRA_API_TOKEN"), v, { mode: 0o600 });
  const b = boot({ CREDENTIALS_DIRECTORY: cred });
  writeFileSync(b.store, "JIRA_API_TOKEN=" + canary() + "\nJIRA_EMAIL=a@example.com\n", { mode: 0o600 });
  const text = await (await b.get("/api/setup")).text();
  expect(text).not.toContain(v);
  const rows = JSON.parse(text).secrets as { name: string; source: unknown }[];
  expect(rows.find((r) => r.name === "JIRA_API_TOKEN")!.source).toBe("keyring");
  expect(rows.find((r) => r.name === "JIRA_EMAIL")!.source).toBe("store");
  expect(rows.find((r) => r.name === "TELEGRAM_BOT_TOKEN")!.source).toBeNull();
});

test("a redacted sentinel or empty value sent back as a secret leaves the stored value untouched", async () => {
  const b = boot();
  const v = canary();
  const planted = `JIRA_API_TOKEN=${v}\n`;
  writeFileSync(b.store, planted, { mode: 0o600 });
  const sentinels: unknown[] = ["‹redacted›", "********", "••••••••", "[stored]", "", { stored: true }, null, undefined];
  for (const value of sentinels) {
    const r = await b.post("/api/setup/secret", { name: "JIRA_API_TOKEN", op: "set", value });
    expect([String(value), r.status]).toEqual([String(value), 400]);
    expect(await r.text()).not.toContain(v);
    expect(readFileSync(b.store, "utf8")).toBe(planted);
  }
});

test("a row echoed back from GET /api/setup is not a write: the stored value survives", async () => {
  const b = boot();
  const v = canary();
  const planted = `JIRA_API_TOKEN=${v}\n`;
  writeFileSync(b.store, planted, { mode: 0o600 });
  const row = (JSON.parse(await (await b.get("/api/setup")).text()).secrets as Record<string, unknown>[]).find((r) => r.name === "JIRA_API_TOKEN")!;
  const r = await b.post("/api/setup/secret", { ...row, op: "set" });
  expect(r.status).toBe(400);
  expect(readFileSync(b.store, "utf8")).toBe(planted);
});

test("a real new value still replaces the stored one", async () => {
  const b = boot();
  writeFileSync(b.store, `JIRA_API_TOKEN=${canary()}\n`, { mode: 0o600 });
  const next = canary();
  const r = await b.post("/api/setup/secret", { name: "JIRA_API_TOKEN", op: "set", value: next });
  expect(r.status).toBe(200);
  expect(await r.text()).not.toContain(next);
  expect(readFileSync(b.store, "utf8")).toBe(`JIRA_API_TOKEN=${next}\n`);
});

test("the settings GET endpoints never emit a secret held in the server environment", async () => {
  const v = canary();
  const b = boot({ JIRA_API_TOKEN: v, TELEGRAM_BOT_TOKEN: v });
  for (const p of ["/api/setup", "/api/report-settings", "/api/vm", "/api/review-gate", "/api/fleet-cap", "/api/mode"]) {
    const r = await b.get(p);
    expect([p, (await r.text()).includes(v)]).toEqual([p, false]);
  }
});

test("8922: a secret that reaches the forge error text of GET /api/setup is masked", async () => {
  const kr = "kr-only-" + "q7x2".repeat(2);
  const b = boot({ FORGE: kr });
  writeFileSync(b.store, `JIRA_API_TOKEN=${kr}\n`, { mode: 0o600 });
  const text = await (await b.get("/api/setup")).text();
  expect(JSON.parse(text).choices.forge.error).toContain("invalid FORGE=");
  expect(text).not.toContain(kr);
});

test("8922: the error text of POST /api/setup/secret is constant, so no stored value can reach it", async () => {
  const b = boot();
  const kr = "kr-only-" + "q7x2".repeat(2);
  writeFileSync(b.store, `JIRA_API_TOKEN=${kr}\n`, { mode: 0o600 });
  const r = await b.post("/api/setup/secret", { name: "JIRA_API_TOKEN", op: "set", value: kr });
  expect(await r.text()).not.toContain(kr);
  const bad = await b.post("/api/setup/secret", { name: kr, op: "set", value: kr });
  expect(bad.status).toBe(400);
  expect(await bad.text()).not.toContain(kr);
});
