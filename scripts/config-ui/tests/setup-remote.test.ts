// Promise: the Remote setup route stops returning only the named part fields, so a token or id could reach the page
import { test, expect, afterEach } from "bun:test";
import { randomBytes } from "node:crypto";
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { startServer } from "../server";
// @ts-ignore plain browser ES module, no types
import { renderConfigure } from "../public/setup.js";
// @ts-ignore plain browser ES module, no types
import { TILES } from "../public/nav.js";

const STUB = join(import.meta.dir, "stub-himmelctl.js");
const REPO = join(import.meta.dir, "..", "..", "..");
const REAL_SCRIPT = join(REPO, "scripts", "remote-setup", "remote-setup.sh");
const TOKEN = "t".repeat(64);
const cleanups: (() => void)[] = [];
afterEach(() => { while (cleanups.length) cleanups.pop()!(); });

const hex = (n: number) => randomBytes(n).toString("hex");
const botToken = () => `${Math.floor(1e9 + Math.random() * 9e9)}:CNRY${hex(16).slice(0, 31)}`;
const STUB_SCRIPT = `#!/bin/sh
printf '%s\\n' "$*" >> "$STUB_ARGV"
[ -z "\${STUB_SLEEP:-}" ] || sleep "$STUB_SLEEP"
printf '%s\\n' "$STUB_JSON"
printf 'stderr %s\\n' "\${STUB_LEAK:-none}" >&2
exit "\${STUB_RC:-3}"
`;

const part = (n: number, name: string, state: string, detail: string, command: string | null, guide = `docs/setup/remote-setup.md#part-${n}`) => ({ part: n, name, state, detail, command, guide });
const THREE = {
  parts: [
    part(1, "Main bot", "not set", "not set up yet", "bash scripts/remote-setup/remote-setup.sh bot"),
    part(2, "Away launches", "off", "do part 1 first", null, "docs/internals/bypass-launch-route.md"),
    part(3, "Sudo bot", "off", "do part 1 first", null, "docs/internals/afk-sudo.md"),
  ],
  ok: false,
};
const FOUR = { parts: [...THREE.parts, part(4, "Bot to bot", "partial", "paired with no peer yet", "bash scripts/remote-setup/remote-setup.sh peer")], ok: false };

function boot(json: unknown, extra: Record<string, string> = {}, opts: { remoteTimeoutMs?: number; readOnly?: boolean; root?: string; script?: string } = {}) {
  const dir = mkdtempSync(join(tmpdir(), "setup-remote-"));
  const home = join(dir, "home"), root = opts.root ?? join(dir, "root"), project = join(dir, "project");
  for (const d of [home, project]) mkdirSync(d);
  if (!opts.root) mkdirSync(root);
  const script = join(dir, "remote-setup.sh");
  writeFileSync(script, STUB_SCRIPT);
  chmodSync(script, 0o755);
  const argvFile = join(dir, "argv");
  writeFileSync(argvFile, "");
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, root, projectRoot: project, readOnly: opts.readOnly, remoteTimeoutMs: opts.remoteTimeoutMs,
    env: { PATH: process.env.PATH, CONFIG_UI_HIMMELCTL: STUB, CONFIG_UI_IDLE_MS: "60000", HOME: home, HIMMEL_SECRETS_KEYRING: "off",
      CONFIG_UI_REMOTE_SETUP: opts.script ?? script, STUB_ARGV: argvFile, STUB_JSON: typeof json === "string" ? json : JSON.stringify(json), ...extra },
  });
  cleanups.push(() => { s.stop(); rmSync(dir, { recursive: true, force: true }); });
  const base = `http://127.0.0.1:${s.port}`;
  const headers = { "content-type": "application/json", origin: base, "x-himmel-token": TOKEN };
  const get = (p: string) => fetch(base + p, { headers });
  return { base, home, root, argvFile, headers, get };
}

const body = async (b: ReturnType<typeof boot>) => { const r = await b.get("/api/setup/remote"); return { status: r.status, text: await r.text() }; };

test("remote_tile_renders_exit3_json: an unset station answers with every part, and the helper was asked only for the JSON status", async () => {
  const b = boot(THREE);
  const r = await body(b);
  expect(r.status).toBe(200);
  const j = JSON.parse(r.text);
  expect(j.parts.map((p: { part: number }) => p.part)).toEqual([1, 2, 3]);
  expect(j.parts[0]).toEqual(THREE.parts[0]);
  expect(j.ok).toBe(false);
  expect(readFileSync(b.argvFile, "utf8").trim()).toBe("status --json");
});

test("the tile shows however many parts the helper reports: a fourth row is drawn like the others", async () => {
  const b = boot(FOUR);
  const j = JSON.parse((await body(b)).text);
  expect(j.parts).toHaveLength(4);
  const html: string = renderConfigure(null, { tile: "remote", setup: null, state: {}, msgs: {}, verify: null, remote: j });
  expect([...html.matchAll(/data-remote-part="(\d+)"/g)].map((m) => m[1])).toEqual(["1", "2", "3", "4"]);
});

test("remote_tile_one_degraded: a partly set up part is partial and keeps its next command", async () => {
  const b = boot({ parts: [part(1, "Main bot", "ok", "@main reachable", null), part(2, "Away launches", "partial", "the away lease ended 2026-12-01 00:00 UTC", "node scripts/himmelctl/bin.js bypass status"), part(3, "Sudo bot", "off", "not set up (optional)", 'sudo bash scripts/lib/afk-sudo/install.sh --user "$USER"')], ok: false });
  const j = JSON.parse((await body(b)).text);
  expect(j.parts.map((p: { state: string }) => p.state)).toEqual(["ok", "partial", "off"]);
  expect(j.parts[1].command).toBe("node scripts/himmelctl/bin.js bypass status");
  expect(j.ok).toBe(false);
});

test("an all-ok and all-off station is ok", async () => {
  const b = boot({ parts: [part(1, "Main bot", "ok", "ok", null), part(2, "Away launches", "off", "not set up (optional)", "x"), part(3, "Sudo bot", "skipped", "arrives in a later update", null)], ok: true }, { STUB_RC: "0" });
  expect(JSON.parse((await body(b)).text).ok).toBe(true);
});

test("remote_tile_unavailable_on_exit2_or_timeout: a failed, slow or unreadable helper is named by kind and shows no part", async () => {
  const exit2 = await body(boot("usage: remote-setup.sh", { STUB_RC: "2" }));
  expect(exit2.status).toBe(200);
  expect(JSON.parse(exit2.text)).toEqual({ unavailable: { kind: "exit" } });
  const parse = await body(boot("not json at all", { STUB_RC: "0" }));
  expect(JSON.parse(parse.text)).toEqual({ unavailable: { kind: "parse" } });
  const shape = await body(boot({ parts: [{ part: 1, name: "Main bot", state: "mystery", detail: "x", command: null, guide: "" }] }, { STUB_RC: "0" }));
  expect(JSON.parse(shape.text)).toEqual({ unavailable: { kind: "parse" } });
  const slow = await body(boot(THREE, { STUB_SLEEP: "5" }, { remoteTimeoutMs: 300 }));
  expect(JSON.parse(slow.text)).toEqual({ unavailable: { kind: "timeout" } });
  const gone = await body(boot(THREE, {}, { script: "/nonexistent/remote-setup.sh" }));
  expect(JSON.parse(gone.text)).toEqual({ unavailable: { kind: "exit" } });
});

test("only the named fields of a part are passed on, and a part's text is clipped", async () => {
  const b = boot({ parts: [{ ...part(1, "Main bot", "ok", "x".repeat(900), null), extra: "keep-out", token: "keep-out-too" }], ok: true }, { STUB_RC: "0" });
  const j = JSON.parse((await body(b)).text);
  expect(Object.keys(j.parts[0]).sort()).toEqual(["command", "detail", "guide", "name", "part", "state"]);
  expect(j.parts[0].detail.length).toBeLessThanOrEqual(300);
});

test("remote_tile_canary_absent: a token planted in the helper's answer, its stderr, a stored file and a field never reaches an answer", async () => {
  const canary = botToken();
  const tail = canary.split(":")[1];
  const secret = "e2e-canary-" + hex(12);
  const leaky = { parts: [
    { ...part(1, "Main bot", "partial", `bridge-health: getMe with ${canary} failed`, `curl https://api.telegram.org/bot${canary}/getMe`), error: `token ${canary}`, token: canary },
    part(2, "Away launches", "partial", `TELEGRAM_BOT_TOKEN=${secret}`, null, `docs/x?t=${canary}`),
    part(3, "Sudo bot", "off", `Bearer ${secret}${secret}`, null),
  ], ok: false };
  const b = boot(leaky, { STUB_LEAK: canary, TELEGRAM_BOT_TOKEN: canary });
  mkdirSync(join(b.home, ".claude", "channels", "telegram"), { recursive: true });
  writeFileSync(join(b.home, ".claude", "channels", "telegram", ".env"), `TELEGRAM_BOT_TOKEN=${canary}\n`, { mode: 0o600 });
  writeFileSync(join(b.root, ".env"), `JIRA_API_TOKEN=${secret}\n`, { mode: 0o600 });
  const answers = [(await body(b)).text, await (await b.get("/api/setup")).text(), await (await b.get("/")).text()];
  for (const text of answers) { expect(text).not.toContain(canary); expect(text).not.toContain(tail); expect(text).not.toContain(secret); }
  const j = JSON.parse(answers[0]);
  const html: string = renderConfigure(null, { tile: "remote", setup: null, state: {}, msgs: {}, verify: null, remote: j });
  expect(html).not.toContain(canary);
  expect(html).not.toContain(tail);
  expect(html).not.toContain(secret);
  expect(JSON.stringify(j)).not.toMatch(/"token"|"error"/);
});

test("the tile is a read: GET works under --read-only, and a POST to it is refused", async () => {
  const b = boot(THREE, {}, { readOnly: true });
  expect((await b.get("/api/setup/remote")).status).toBe(200);
  const post = await fetch(b.base + "/api/setup/remote", { method: "POST", headers: b.headers, body: "{}" });
  expect([403, 405]).toContain(post.status);
  const rw = boot(THREE);
  const post2 = await fetch(rw.base + "/api/setup/remote", { method: "POST", headers: rw.headers, body: "{}" });
  expect([404, 405]).toContain(post2.status);
  const anon = await fetch(rw.base + "/api/setup/remote");
  expect(anon.status).toBeGreaterThanOrEqual(400);
});

test("the Configure page lists Remote setup as the fifth tile", () => {
  expect(TILES).toEqual(["secrets", "review", "tracker", "scope", "remote"]);
  const html: string = renderConfigure(null, { tile: null, setup: null, state: {}, msgs: {}, verify: null, remote: null });
  expect(html).toMatch(/data-tile="remote"/);
  expect(html).toContain("Remote setup");
});

const panelOf = (html: string) => html.slice(html.indexOf('<div class="cpanel"'));
const cfgRemote = (remote: unknown) => renderConfigure(null, { tile: "remote", setup: null, state: {}, msgs: {}, verify: null, remote }) as string;

test("the open tile draws one row per part with a state chip, the detail, a copy button for the next command and a guide link", () => {
  const html = panelOf(cfgRemote(THREE));
  expect(html).toContain('aria-label="Remote setup"');
  expect(html).toMatch(/data-remote-part="1"[\s\S]*Main bot[\s\S]*not set/);
  expect(html).toContain('data-act="copy"');
  expect(html).toContain('data-cmd="bash scripts/remote-setup/remote-setup.sh bot"');
  expect(html).toContain("docs/setup/remote-setup.md#part-1");
  expect(html).toMatch(/Finish part 1 first|do part 1 first/);
  expect(html).not.toMatch(/<form|<input|<select|<textarea/);
  expect(html).not.toContain('data-act="setup-');
});

test("a part with no command shows no copy button, and the state chip tells ok from partial from off", () => {
  const html = panelOf(cfgRemote({ parts: [part(1, "Main bot", "ok", "@main reachable", null), part(2, "Away launches", "partial", "armed", "node scripts/himmelctl/bin.js bypass status"), part(3, "Sudo bot", "off", "not set up (optional)", "x y")], ok: false }));
  const rows = html.split('data-remote-part="').slice(1);
  expect(rows[0]).not.toContain('data-act="copy"');
  expect(rows[0]).toContain('class="st ok"');
  expect(rows[1]).toContain('class="st warn"');
  expect(rows[2]).toContain('class="st off"');
});

test("the tile reads loading, unavailable and its own failure in words", () => {
  expect(panelOf(cfgRemote(null))).toMatch(/loading/);
  const bad = panelOf(cfgRemote({ unavailable: { kind: "timeout" } }));
  expect(bad).toMatch(/did not answer in time/);
  expect(bad).toContain("remote-setup.sh status");
  expect(panelOf(cfgRemote({ unavailable: { kind: "exit" } }))).toMatch(/could not read/i);
  expect(panelOf(cfgRemote({ error: "setup failed (500)" }))).toContain("setup failed (500)");
});

test("part text with markup is escaped", () => {
  const html = panelOf(cfgRemote({ parts: [part(1, "<img src=x onerror=alert(1)>", "ok", "<script>x</script>", null)], ok: true }));
  expect(html).not.toContain("<img src=x");
  expect(html).not.toContain("<script>x");
  expect(html).toContain("&lt;script&gt;x");
});

test("remote_tile_integration_real_aggregator: the real helper answers the real route, and a canary in the files it reads stays out", async () => {
  const canary = botToken();
  const secret = "e2e-canary-" + hex(12);
  const dir = mkdtempSync(join(tmpdir(), "setup-remote-real-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const home = join(dir, "home");
  mkdirSync(join(home, ".claude", "channels", "telegram"), { recursive: true });
  writeFileSync(join(home, ".claude", "channels", "telegram", ".env"), `TELEGRAM_BOT_TOKEN=${canary}\n`, { mode: 0o600 });
  const bucket = join(dir, "bucket");
  mkdirSync(join(bucket, "bypass-queue"), { recursive: true });
  mkdirSync(join(home, ".himmel", "state", "bypass-service"), { recursive: true });
  writeFileSync(join(home, ".himmel", "state", "bypass-service", "config"), `bucket=${bucket}\n`);
  writeFileSync(join(bucket, "bypass-queue", ".expiry"), `expires=${Math.floor(Date.now() / 1000) + 86400}\nuntil=x\nrenew=auto\npid=999999\nnote=${secret}\n`);
  const afk = join(dir, "afk");
  mkdirSync(join(afk, "etc", "himmel"), { recursive: true });
  writeFileSync(join(afk, "etc", "himmel", "afk-sudo.json"), JSON.stringify({ enabled: true, operator_id: 4242, notice_chat_id: -5, notice_token: secret }));
  const b = boot(THREE, { HOME: home, RS_AFK_ROOT: afk }, { root: REPO, script: REAL_SCRIPT, remoteTimeoutMs: 90_000 });
  const r = await body(b);
  expect(r.status).toBe(200);
  const j = JSON.parse(r.text);
  expect(j.parts.map((p: { part: number }) => p.part)).toEqual([1, 2, 3]);
  expect(["ok", "partial", "not set", "error"]).toContain(j.parts[0].state);
  for (const p of j.parts) expect(["ok", "partial", "not set", "off", "skipped", "error"]).toContain(p.state);
  for (const text of [r.text, await (await b.get("/api/setup")).text()]) {
    expect(text).not.toContain(canary);
    expect(text).not.toContain(canary.split(":")[1]);
    expect(text).not.toContain(secret);
    expect(text).not.toContain("4242");
  }
});
