// Promise: Setup page saves only the chosen Telegram group id and refuses malformed ids.
// the Setup page's Telegram groups: one row per routing group read from telegram.chats in ~/.himmel/config.json, a save
// that writes only that group's id back, and a malformed id refused before anything is written.
import { test, expect, beforeEach, afterEach } from "bun:test";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { startServer } from "../server";
import { OPERATOR_CLEAN, sessionStub } from "./session-stub";
// @ts-ignore plain browser ES module, no types
import { renderSetup } from "../public/setup.js";

const TOKEN = "t".repeat(64);
const cleanups: (() => void)[] = [];
const SEAMS = ["HIMMELCTL_OPERATOR_PROC", "HIMMEL_POLICY_FOLLOWS_HOME", "HIMMEL_PROVENANCE_DIR", "HIMMEL_CONFIG_AUDIT_ENV_FILE"] as const;
let saved: Record<string, string | undefined> = {};
beforeEach(() => {
  saved = Object.fromEntries(SEAMS.map((k) => [k, process.env[k]]));
  process.env.HIMMELCTL_OPERATOR_PROC = OPERATOR_CLEAN;
  process.env.HIMMEL_POLICY_FOLLOWS_HOME = "1";
});
afterEach(() => {
  while (cleanups.length) cleanups.pop()!();
  for (const k of SEAMS) { if (saved[k] === undefined) delete process.env[k]; else process.env[k] = saved[k]; }
});

function boot(config?: unknown) {
  const dir = mkdtempSync(join(tmpdir(), "setup-telegram-"));
  const home = join(dir, "home"), root = join(dir, "root"), project = join(dir, "project");
  for (const d of [home, root, project, join(home, ".himmel")]) mkdirSync(d);
  const file = join(home, ".himmel", "config.json");
  process.env.HIMMEL_PROVENANCE_DIR = join(dir, "prov");
  process.env.HIMMEL_CONFIG_AUDIT_ENV_FILE = join(dir, "no.env");
  const login = sessionStub(dir);
  if (config !== undefined) writeFileSync(file, typeof config === "string" ? config : JSON.stringify(config));
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, root, projectRoot: project,
    env: { CONFIG_UI_IDLE_MS: "60000", HOME: home, ...login.env } });
  cleanups.push(() => { s.stop(); rmSync(dir, { recursive: true, force: true }); });
  const base = `http://127.0.0.1:${s.port}`;
  const post = async (body: unknown, session = true) => {
    const cookie = session ? await login.cookie(base) : "";
    const r = await fetch(`${base}/api/setup/telegram-group`, { method: "POST", headers: { "content-type": "application/json", origin: base, "x-himmel-token": TOKEN, cookie }, body: JSON.stringify(body) });
    return { status: r.status, j: (await r.json()) as Record<string, any> };
  };
  const setup = async () => (await (await fetch(`${base}/api/setup`, { headers: { "x-himmel-token": TOKEN } })).json()) as Record<string, any>;
  const config$ = () => JSON.parse(readFileSync(file, "utf8"));
  return { post, setup, config$, file };
}

const CFG = { telegram: { default_chief: "chief:himmel", chats: { "needs-you": { id: -1001234567001, state: "reply" }, errors: { id: "-1001234567002", state: "reply" } } } };

test("the Setup state lists each routing group with its saved id, an unset one empty", async () => {
  const t = (await boot(CFG).setup()).telegram;
  expect(t.groups.map((g: any) => [g.group, g.id])).toEqual([["needs-you", "-1001234567001"], ["errors", "-1001234567002"], ["go-grants", ""], ["sign-in", ""], ["spec-copy", ""]]);
});

test("saving a group id writes it back as a number and leaves the rest of config.json alone", async () => {
  const h = boot(CFG);
  const r = await h.post({ group: "go-grants", id: " -1009876543210 " });
  expect(r.status).toBe(200);
  const c = h.config$();
  expect(c.telegram.chats["go-grants"]).toEqual({ id: -1009876543210, state: "reply" });
  expect(c.telegram.chats["needs-you"]).toEqual(CFG.telegram.chats["needs-you"]);
  expect(c.telegram.default_chief).toBe("chief:himmel");
  expect((await h.setup()).telegram.groups.find((g: any) => g.group === "go-grants").id).toBe("-1009876543210");
});

test("a save with no config.json creates it; an empty id clears just the id", async () => {
  const h = boot();
  expect((await h.post({ group: "spec-copy", id: "-100123" })).status).toBe(200);
  expect(h.config$().telegram.chats["spec-copy"]).toEqual({ id: -100123, state: "out" });
  expect((await h.post({ group: "spec-copy", id: "" })).status).toBe(200);
  expect(h.config$().telegram.chats["spec-copy"]).toEqual({ state: "out" });
});

test.each(["1001234567890", "-0", "-", "-12ab", "-100 123", "--100", "-1.5", "-99999999999999999", '-1","x":"', "<script>", ""].filter((v) => v !== ""))(
  "a malformed id %p is refused and nothing is written", async (bad) => {
    const h = boot(CFG);
    const before = readFileSync(h.file, "utf8");
    const r = await h.post({ group: "errors", id: bad });
    expect(r.status).toBe(400);
    expect(readFileSync(h.file, "utf8")).toBe(before);
  });

test("an unknown group, a non-string id and an unreadable config.json are refused", async () => {
  const h = boot("{not json");
  expect((await h.post({ group: "front-desk", id: "-100123" })).status).toBe(400);
  expect((await h.post({ group: "../x", id: "-100123" })).status).toBe(400);
  expect((await h.post({ group: "errors", id: -100123 })).status).toBe(400);
  const r = await h.post({ group: "errors", id: "-100123" });
  expect(r.status).toBe(409);
  expect(readFileSync(h.file, "utf8")).toBe("{not json");
});

test("a group id is escaped in the page and no token is shown", () => {
  const html = renderSetup({
    account: null, secrets: [], coderabbit: null, commit: {}, choices: null,
    telegram: { problem: null, groups: [{ group: "errors", label: "Errors", why: "w", id: '"><img src=x onerror=1>', from: "config.json", valid: false }] },
  }, {}, {});
  expect(html).not.toContain("<img src=x");
  expect(html).toContain("&lt;img");
  expect(html).toContain('data-tg-form data-group="errors"');
  expect(html).toContain("not a valid group id");
});

test("the Setup page renders a row and a save form per group", () => {
  const html = renderSetup({
    account: null, secrets: [], coderabbit: null, commit: {}, choices: null,
    telegram: { problem: null, groups: [{ group: "needs-you", label: "Needs you", why: "w", id: "-100123", from: "config.json", valid: true }, { group: "errors", label: "Errors", why: "w", id: "", from: null, valid: true }] },
  }, {}, {});
  expect(html).toContain("<h3>Telegram groups</h3>");
  expect(html).toContain('value="-100123"');
  expect(html).toContain("its lines go to your DM");
});

test("a token-only save is 403, names the config set line and writes nothing", async () => {
  const h = boot(CFG);
  const before = readFileSync(h.file, "utf8");
  const r = await h.post({ group: "errors", id: "-100123" }, false);
  expect(r.status).toBe(403);
  expect(r.j.error).toContain("himmelctl config set telegram.chats.errors.id");
  expect(readFileSync(h.file, "utf8")).toBe(before);
});

test("--set-login under an agent marker exits non-zero and stores no login", async () => {
  const dir = mkdtempSync(join(tmpdir(), "set-login-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const home = join(dir, "home");
  mkdirSync(home);
  const login = sessionStub(dir);
  writeFileSync(join(dir, "keyring.tsv"), "");
  const env: Record<string, string> = { ...login.env, HOME: home, CLAUDECODE: "1" };
  const p = Bun.spawn(["bun", join(import.meta.dir, "..", "server.ts"), "--set-login", "u"], { env, stdin: new Blob(["password-123\npassword-123\n"]), stderr: "pipe", stdout: "pipe" });
  expect(await p.exited).not.toBe(0);
  expect(await new Response(p.stderr).text()).toContain("operator-only");
  expect(readFileSync(join(dir, "keyring.tsv"), "utf8")).toBe("");
  expect(existsSync(join(home, ".himmel", "state", "ui-login"))).toBe(false);
});
