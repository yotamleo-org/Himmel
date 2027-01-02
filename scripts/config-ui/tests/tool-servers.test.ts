// The tool server rows of GET /api/tool-inventory: Claude Code, Codex and Antigravity from made-up files only.
// No value, argument, address, key or environment entry of those files reaches the answer or the page.
import { test, expect, afterEach } from "bun:test";
import { chmodSync, mkdirSync, mkdtempSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { startServer } from "../server";
import { codexAndAntigravity } from "../tool-servers";

const dirs: string[] = [], servers: { stop: (force?: boolean) => void }[] = [];
afterEach(() => {
  for (const d of dirs.splice(0)) rmSync(d, { recursive: true, force: true });
  for (const s of servers.splice(0)) s.stop(true);
});
const put = (file: string, text: string) => { mkdirSync(dirname(file), { recursive: true }); writeFileSync(file, text); };
const json = (file: string, v: unknown) => put(file, JSON.stringify(v));
const HELLO = JSON.stringify({ jsonrpc: "2.0", id: 1, result: {} });
const EVENTS = "event: endpoint\ndata: /messages\n\n";
const serve = (status: number, body = HELLO) => {
  const seen: Request[] = [];
  const s = Bun.serve({ hostname: "127.0.0.1", port: 0, fetch: (req) => { seen.push(req); return new Response(body, { status }); } });
  servers.push(s);
  return { url: `http://127.0.0.1:${s.port}/SECRET-PATH?key=SECRET-QUERY`, seen };
};

function station() {
  const dir = mkdtempSync(join(tmpdir(), "tool-servers-")); dirs.push(dir);
  const home = join(dir, "home"), repo = join(dir, "repo"), bin = join(home, "bin");
  put(join(bin, "there"), "#!/bin/sh\n"); chmodSync(join(bin, "there"), 0o755);
  symlinkSync("/bin/bash", join(bin, "bash"));
  const up = serve(200), locked = serve(401), broken = serve(503);
  json(join(home, ".claude.json"), { mcpServers: {
    web: { type: "http", url: up.url, headers: { Authorization: "Bearer SECRET-BEARER" } },
    locked: { url: locked.url },
    local: { command: "there", args: ["SECRET-ARG"], env: { SECRET_NAME: "SECRET-ENV" } },
    gone: { command: "/nonexistent/SECRET-CMD" },
    quiet: { url: "http://127.0.0.1:1/SECRET-QUIET" },
  }, projects: { [repo]: { disabledMcpServers: ["quiet"], hasTrustDialogAccepted: true } } });
  json(join(repo, ".mcp.json"), { mcpServers: { shared: { command: "there" }, declined: { url: up.url }, pending: { url: up.url } } });
  json(join(repo, ".claude", "settings.json"), { enabledMcpjsonServers: ["shared"], disabledMcpjsonServers: ["declined"] });
  put(join(home, ".codex", "config.toml"), [
    `[mcp_servers.web]`, `url = "${broken.url}"`, `bearer_token = "SECRET-CODEX"`,
    `[mcp_servers.parked]`, `command = "there"`, `enabled = false`,
    `[mcp_servers."codex-only"]`, `command = "there"`, `args = ["SECRET-CODEX-ARG"]`,
    `[mcp_servers."codex-only".env]`, `K = "SECRET-CODEX-ENV"`,
    `[plugins."kit@mk"]`, `enabled = true`,
    `[plugins."old@mk"]`, `enabled = false`,
    `[projects."${repo}"]`, `trust_level = "trusted"`,
  ].join("\n"));
  const cache = join(home, ".codex", "plugins", "cache", "mk");
  json(join(cache, "kit", "1.9.0", ".mcp.json"), { mcpServers: { stale: { command: "there" } } });
  json(join(cache, "kit", "1.10.0", ".mcp.json"), { "kit-srv": { command: "there", env: { K: "SECRET-PLUGIN" } } });
  json(join(cache, "old", "1.0.0", ".mcp.json"), { mcpServers: { "old-srv": { command: "there" } } });
  json(join(home, ".claude", "settings.json"), { enabledPlugins: { "bare@mk": true } });
  json(join(home, ".claude", "plugins", "installed_plugins.json"), { version: 2, plugins: { "bare@mk": [{ installPath: join(dir, "bare") }] } });
  json(join(dir, "bare", ".mcp.json"), { "bare-srv": { command: "there" } });
  put(join(repo, ".codex", "config.toml"), `[mcp_servers.repo-srv]\ncommand = "there"\n`);
  put(join(home, ".gemini", "config", "mcp_config.json"), "");
  const env: Record<string, string | undefined> = { HOME: home, HIMMEL_REPO: repo, PATH: bin };
  return { dir, home, repo, env, up, locked };
}

const rows = async (env: Record<string, string | undefined>) => {
  const { answeredInventory } = await import("../tool-inventory");
  const inv = await answeredInventory(env, 0, true);
  return { inv, row: Object.fromEntries(inv.servers.map((s) => [s.name, s])), src: Object.fromEntries(inv.sources.map((s) => [s.id, s])) };
};

test("one row per server with its agents, origin and on or off", async () => {
  const { env } = station();
  const { row, src } = await rows(env);
  expect(row.web.agents).toEqual([{ agent: "Claude Code", from: ["own settings"], on: true }, { agent: "Codex", from: ["own settings"], on: true }]);
  expect(row.shared.agents).toEqual([{ agent: "Claude Code", from: ["project"], on: true }]);
  expect(row["repo-srv"].agents).toEqual([{ agent: "Codex", from: ["project"], on: true }]);
  expect(row["kit-srv"]).toMatchObject({ agents: [{ agent: "Codex", from: ["plugin"], on: true }], call_names: ["kit-srv", "plugin_kit_kit-srv"] });
  expect(row["old-srv"].agents[0].on).toBe(false);
  expect(row.parked.agents[0].on).toBe(false);
  expect(row.declined.agents[0].on).toBe(false);
  expect(row.stale).toBeUndefined();
  expect(row.pending).toMatchObject({ agents: [{ agent: "Claude Code", from: ["project"], on: false }], answers: { state: "off", reason: "not loaded: waiting for approval" } });
  expect(row["bare-srv"]).toMatchObject({ agents: [{ agent: "Claude Code", from: ["plugin"], on: true }], call_names: ["bare-srv", "plugin_bare_bare-srv"] });
  expect(src["mcp-plugins"]).toMatchObject({ state: "ok", found: { on: 1, off: 0 } });
  expect(src["mcp-codex"]).toMatchObject({ state: "ok", found: { servers: 3 } });
  expect(src["mcp-codex-plugins"]).toMatchObject({ state: "ok", found: { on: 1, off: 1 } });
  expect(src["mcp-antigravity"]).toMatchObject({ state: "ok", reason: "none", found: { servers: 0 } });
});

test("each on server says whether it answers, and why not; a switched off one is no fault", async () => {
  const { env, up, locked } = station();
  const { row } = await rows(env);
  expect(row.web.answers).toEqual({ state: "no", reason: "Codex: server error (HTTP 503)" });
  expect(row.locked.answers).toMatchObject({ state: "yes", reason: expect.stringContaining("sign-in") });
  expect(row.local.answers).toEqual({ state: "unchecked", reason: "starts with each session; its program is installed" });
  expect(row.gone.answers).toEqual({ state: "no", reason: "its program is not found" });
  for (const name of ["quiet", "parked", "old-srv", "declined"]) expect(row[name].answers).toEqual({ state: "off", reason: "switched off" });
  expect([...up.seen, ...locked.seen].length).toBeGreaterThan(0);
  expect([...up.seen, ...locked.seen].every((r) => r.headers.get("authorization") === null && !r.url.includes("SECRET-QUERY"))).toBe(true);
});

test("a reply that is not a tool server's is no answer, and a login in the address is not sent", async () => {
  const { env, home } = station();
  const page = serve(200, "<html>"), only = serve(405, "");
  const login = page.url.replace("//", "//SECRET-USER:SECRET-PASS@");
  json(join(home, ".gemini", "antigravity", "mcp_config.json"), { mcpServers: { page: { serverUrl: login }, only: { serverUrl: only.url } } });
  const { row } = await rows(env);
  expect(row.page.answers).toEqual({ state: "no", reason: "its reply is not a tool server's (HTTP 200)" });
  expect(row.only.answers).toEqual({ state: "no", reason: "its reply is not a tool server's (HTTP 405)" });
  expect(page.seen.map((r) => r.headers.get("authorization"))).toEqual([null]);
});

test("Codex reads a project's settings only when it trusts the project, and they win over its own", async () => {
  const { env, home, repo, up } = station();
  const config = (trust: string) => put(join(home, ".codex", "config.toml"), `[mcp_servers.both]\nurl = "${up.url}"\n[projects."${repo}"]\ntrust_level = "${trust}"\n`);
  put(join(repo, ".codex", "config.toml"), `[mcp_servers.both]\nenabled = false\n[mcp_servers.mine]\nurl = "${up.url}"\n[plugins."kit@mk"]\nenabled = true\n`);
  config("trusted");
  const yes = (await rows(env)).row;
  expect(yes.both.agents.find((a) => a.agent === "Codex")).toEqual({ agent: "Codex", from: ["own settings", "project"], on: false });
  expect(yes.mine.answers.state).toBe("yes");
  expect(yes["kit-srv"].agents[0]).toEqual({ agent: "Codex", from: ["plugin"], on: true });
  config("untrusted");
  const no = (await rows(env)).row;
  expect(no.both.agents.find((a) => a.agent === "Codex")?.on).toBe(true);
  expect(no.mine.answers).toEqual({ state: "off", reason: "not loaded: Codex does not trust the project" });
  expect(no["kit-srv"]).toBeUndefined();
});

test("only a real reply to the question counts, and a stream server and a plain one are asked apart", async () => {
  const { env, home } = station();
  const half = serve(200, '{"jsonrpc":"2.0"}'), sorry = serve(200, '{"jsonrpc":"2.0","id":1,"error":{"code":1}}'), events = serve(200, EVENTS);
  json(join(home, ".gemini", "antigravity", "mcp_config.json"), { mcpServers: {
    half: { serverUrl: half.url }, sorry: { serverUrl: sorry.url }, both: { serverUrl: events.url } } });
  json(join(home, ".claude.json"), { mcpServers: { both: { type: "sse", url: events.url } } });
  const { row } = await rows(env);
  expect(row.half.answers.state).toBe("no");
  expect(row.sorry.answers).toEqual({ state: "no", reason: "it answers with an error" });
  expect(events.seen.map((r) => r.method).sort()).toEqual(["GET", "POST"]);
  expect(row.both.answers.state).toBe("no");
});

test("Claude Code loads a project's servers only when it trusts the project, and its local answer wins", async () => {
  const { env, home, repo } = station();
  json(join(home, ".claude", "settings.json"), { enableAllProjectMcpServers: true });
  json(join(home, ".claude.json"), {});
  expect((await rows(env)).row.pending.answers).toEqual({ state: "off", reason: "not loaded: Claude Code does not trust the project" });
  json(join(home, ".claude.json"), { projects: { [dirname(repo)]: { hasTrustDialogAccepted: true } } });
  expect((await rows(env)).row.pending.agents[0].on).toBe(true);
  json(join(repo, ".claude", "settings.local.json"), { enableAllProjectMcpServers: false });
  expect((await rows(env)).row.pending.answers).toEqual({ state: "off", reason: "not loaded: waiting for approval" });
});

test("a later request keeps the CLI scan of the first one", async () => {
  const { env, home } = station();
  put(join(home, "bin", "rtk"), "#!/bin/sh\necho 'rtk 9.9.9'\n"); chmodSync(join(home, "bin", "rtk"), 0o755);
  const { inv, src } = await rows(env);
  expect(src.clis).toMatchObject({ state: "ok", found: { found: 1 } });
  expect(inv.clis.find((c) => c.name === "rtk")?.version).toBe("9.9.9");
});

test("a later request follows the settings as they are, without a rescan", async () => {
  const { env, home, up } = station();
  const { answeredInventory } = await import("../tool-inventory");
  await answeredInventory(env, 0, true);
  json(join(home, ".claude.json"), { mcpServers: {} });
  const before = up.seen.length;
  const inv = await answeredInventory(env, 0);
  expect(inv.servers.find((s) => s.name === "web")?.agents.map((a) => a.agent)).toEqual(["Codex"]);
  expect(up.seen.length).toBe(before);
  expect(inv.tools.some((t) => t.kind === "mcp" && t.name === "locked")).toBe(false);
});

test("a project's plugin settings add to the user's, they do not replace them", async () => {
  const { env, home, repo } = station();
  put(join(home, ".codex", "config.toml"), `[plugins."kit@mk".mcp_servers.kit-srv]\nenabled = false\n[projects."${repo}"]\ntrust_level = "trusted"\n`);
  put(join(repo, ".codex", "config.toml"), `[plugins."kit@mk".mcp_servers.other]\nenabled = false\n`);
  expect((await rows(env)).row["kit-srv"].agents[0].on).toBe(false);
});

test("an address nothing listens on reads cannot connect", async () => {
  const { env, home } = station();
  json(join(home, ".gemini", "antigravity", "mcp_config.json"), { mcpServers: { dead: { serverUrl: "http://127.0.0.1:1/SECRET-DEAD" }, shut: { command: "there", disabled: true } } });
  const { row, src } = await rows(env);
  expect(row.dead).toMatchObject({ agents: [{ agent: "Antigravity", from: ["own settings"], on: true }], answers: { state: "no", reason: "cannot connect" } });
  expect(row.shut.answers.state).toBe("off");
  expect(src["mcp-antigravity"]).toMatchObject({ state: "ok", found: { servers: 2 } });
  expect(src["mcp-antigravity"].reason).toBeUndefined();
});

test("the notes search switched off or in maintenance is no fault", async () => {
  const { env, home } = station();
  json(join(home, ".gemini", "antigravity", "mcp_config.json"), { mcpServers: { qmd: { url: "http://127.0.0.1:1/mcp" } } });
  expect((await rows(env)).row.qmd.answers).toEqual({ state: "no", reason: "cannot connect" });
  put(join(home, ".cache", "qmd", ".maintenance.lock.marker"), "");
  expect((await rows(env)).row.qmd.answers).toEqual({ state: "off", reason: "maintenance is running" });
  put(join(home, ".himmel", "state", "qmd-daemon.off"), "");
  expect((await rows(env)).row.qmd.answers).toEqual({ state: "off", reason: "switched off for maintenance" });
});

test("a broken Codex or Antigravity file reads error, never none", async () => {
  const { env, home } = station();
  put(join(home, ".codex", "config.toml"), "[mcp_servers.x\nSECRET-BROKEN");
  put(join(home, ".gemini", "config", "mcp_config.json"), "{ SECRET-BROKEN");
  const { inv, src } = await rows(env);
  for (const id of ["mcp-codex", "mcp-antigravity"]) expect(src[id]).toMatchObject({ state: "error", found: null });
  expect(JSON.stringify(inv)).not.toMatch(/SECRET/);
});

test("no value from any of the files reaches the route's answer or the page", async () => {
  const { env, home, up } = station();
  json(join(home, ".gemini", "config", "mcp_config.json"), { mcpServers: {
    "agy-web": { serverUrl: up.url, headers: { Authorization: "Bearer SECRET-AGY" } },
    "agy-local": { command: "there", args: ["SECRET-AGY-ARG"], env: { SECRET_NAME: "SECRET-AGY-ENV" } } } });
  const token = "c".repeat(64);
  const s = startServer({ onIdle: () => {}, port: 0, token, env: { ...env, HIMMEL_SECRETS_KEYRING: "off", CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-himmelctl.js") } });
  try {
    const get = () => fetch(`http://127.0.0.1:${s.port}/api/tool-inventory`, { headers: { "X-Himmel-Token": token } });
    const res = await get();
    expect(res.status).toBe(200);
    const inventory = await res.json();
    expect(inventory.sources.find((x: any) => x.id === "clis")).toMatchObject({ state: "absent" });
    expect(inventory.servers.map((x: any) => x.name)).toEqual(expect.arrayContaining(["agy-web", "agy-local"]));
    expect(inventory.servers.length).toBeGreaterThan(8);
    const answer = JSON.stringify(inventory);
    const { renderToolHealth } = await import("../public/tool-health.js");
    const html = renderToolHealth({ data: null, inventory }, { tab: "station" }) as string;
    for (const text of [answer, html]) expect(text).not.toMatch(/SECRET|127\.0\.0\.1/);
    for (const word of ["Tool servers", "Claude Code: own settings", "Codex: plugin", "answers", "no answer", "off, no fault", "not checked", "its program is not found"]) expect(html).toContain(word);
  } finally { s.stop(); }
});

test("codexAndAntigravity covers CODEX_HOME, broken plugin manifests, duplicate Antigravity entries and absent files", () => {
  const dir = mkdtempSync(join(tmpdir(), "tool-servers-")); dirs.push(dir);
  const home = join(dir, "home"), repo = join(dir, "repo"), codexHome = join(dir, "custom-codex");
  const empty = codexAndAntigravity({ CODEX_HOME: codexHome }, home, repo);
  expect(empty.entries).toEqual([]);
  expect(empty.sources.map((s) => [s.id, s.state, s.found])).toEqual([
    ["mcp-codex", "absent", null],
    ["mcp-codex-project", "absent", null],
    ["mcp-codex-plugins", "absent", null],
    ["mcp-antigravity", "absent", null],
  ]);

  put(join(codexHome, "config.toml"), [
    `[plugins."bad-id"]`, `enabled = true`,
    `[plugins."missing@mk"]`, `enabled = true`,
    `[plugins."ok@mk"]`, `enabled = true`,
    `[plugins."broken@mk"]`, `enabled = true`,
  ].join("\n"));
  json(join(codexHome, "plugins", "cache", "mk", "ok", "1.0.0", ".mcp.json"), { mcpServers: { s1: { command: "x", enabled: false } } });
  put(join(codexHome, "plugins", "cache", "mk", "broken", "1.0.0", ".mcp.json"), "{");
  json(join(home, ".gemini", "config", "mcp_config.json"), { mcpServers: { dup: { command: "first" }, off1: { command: "x", enabled: false } } });
  json(join(home, ".gemini", "antigravity", "mcp_config.json"), { mcpServers: { dup: { command: "second" } } });

  const got = codexAndAntigravity({ CODEX_HOME: codexHome }, home, repo);
  expect(got.entries).toEqual([
    { name: "s1", agent: "Codex", from: "plugin", on: false, spec: { command: "x", enabled: false }, plugin: "ok" },
    { name: "dup", agent: "Antigravity", from: "own settings", on: true, spec: { command: "first" } },
    { name: "off1", agent: "Antigravity", from: "own settings", on: false, spec: { command: "x", enabled: false } },
  ]);
  expect(got.sources.find((s) => s.id === "mcp-codex-plugins")).toMatchObject({ state: "error", found: null });
  expect(got.sources.find((s) => s.id === "mcp-antigravity")).toMatchObject({ state: "ok", found: { servers: 2 } });
});
