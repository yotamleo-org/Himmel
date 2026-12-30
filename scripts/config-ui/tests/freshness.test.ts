// Promise: the page is told the UI bundle or the Jira CLI is stale exactly when HEAD moved past what they were built from.
// Tests: scripts/config-ui/freshness.ts
import { test, expect, afterEach } from "bun:test";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, watch, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { spawnSync } from "node:child_process";
import { readFreshness } from "../freshness";
import { startServer } from "../server";

const dirs: string[] = [];
afterEach(() => { while (dirs.length) rmSync(dirs.pop()!, { recursive: true, force: true }); });
const sh = (cwd: string, ...a: string[]) => spawnSync("git", ["-C", cwd, "-c", "user.email=t@t", "-c", "user.name=t", ...a], { encoding: "utf8" });

function fixture() {
  const d = mkdtempSync(join(tmpdir(), "fresh-")); dirs.push(d);
  const root = join(d, "repo"), home = join(d, "home");
  mkdirSync(join(root, "scripts/config-ui/agui-web/dist"), { recursive: true });
  mkdirSync(join(root, "scripts/jira/src"), { recursive: true });
  mkdirSync(join(root, "scripts/jira/dist"), { recursive: true });
  mkdirSync(join(home, ".himmel/state"), { recursive: true });
  writeFileSync(join(root, "scripts/config-ui/agui-web/package.json"), "{}");
  writeFileSync(join(root, "scripts/config-ui/a.ts"), "1");
  writeFileSync(join(root, "scripts/jira/package.json"), "{}");
  writeFileSync(join(root, "scripts/jira/src/a.ts"), "1");
  writeFileSync(join(root, "scripts/jira/dist/index.js"), "");
  sh(d, "init", "-q", root); sh(root, "add", "-A"); sh(root, "commit", "-q", "-m", "x");
  const env = { HOME: home };
  const stampFor = () => {
    const tree = sh(root, "rev-parse", "HEAD:scripts/config-ui").stdout.trim();
    const listing = sh(root, "ls-tree", "HEAD", "--", "scripts/jira/src", "scripts/jira/package.json", "scripts/jira/package-lock.json", "scripts/jira/tsconfig.json").stdout.trim();
    const jira = spawnSync("git", ["-C", root, "hash-object", "--stdin"], { input: listing + "\n", encoding: "utf8" }).stdout.trim();
    writeFileSync(join(home, ".himmel/state/config-ui-built-tree"), tree + "\n");
    writeFileSync(join(home, ".himmel/state/jira_cli-built-tree"), jira + "\n");
  };
  return { d, root, home, env, stampFor };
}

test("config_ui follows himmel-update.sh: a missing dist is not stale, a pending marker is, no jira package.json drops jira", () => {
  const f = fixture();
  rmSync(join(f.root, "scripts/config-ui/agui-web/dist"), { recursive: true });
  expect(readFreshness(f.root, f.env).components.find((c) => c.id === "config_ui")!.stale).toBe(false);
  f.stampFor();
  writeFileSync(join(f.home, ".himmel/state/config-ui-rebuild-pending"), "");
  expect(readFreshness(f.root, f.env).components.find((c) => c.id === "config_ui")!.stale).toBe(true);
  rmSync(join(f.root, "scripts/jira/package.json"));
  expect(readFreshness(f.root, f.env).components.map((c) => c.id)).toEqual(["config_ui"]);
});

test("no stamp: both components are stale", () => {
  const f = fixture();
  const r = readFreshness(f.root, f.env);
  expect(r.stale).toBe(true);
  expect(r.components.map((c) => [c.id, c.stale])).toEqual([["config_ui", true], ["jira_cli", true]]);
});

test("stamps equal HEAD: current; HEAD moves under scripts/config-ui: only the UI is stale, and clears after a rebuild stamp", () => {
  const f = fixture(); f.stampFor();
  expect(readFreshness(f.root, f.env).stale).toBe(false);
  writeFileSync(join(f.root, "scripts/config-ui/a.ts"), "2");
  sh(f.root, "add", "-A"); sh(f.root, "commit", "-q", "-m", "y");
  const r = readFreshness(f.root, f.env);
  expect(r.components.map((c) => [c.id, c.stale])).toEqual([["config_ui", true], ["jira_cli", false]]);
  f.stampFor();
  expect(readFreshness(f.root, f.env).stale).toBe(false);
});

test("a dirty unrelated tracked file does not make anything stale", () => {
  const f = fixture(); f.stampFor();
  writeFileSync(join(f.root, "scripts/jira/src/a.ts"), "dirty");
  expect(readFreshness(f.root, f.env).stale).toBe(false);
});

test("not a git checkout: absent", () => {
  expect(readFreshness(tmpdir(), { HOME: tmpdir() }).state).toBe("absent");
});

const TOKEN = "t".repeat(64);
function boot(f: ReturnType<typeof fixture>) {
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN,
    env: { PATH: process.env.PATH, CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-himmelctl.js"), CONFIG_UI_IDLE_MS: "60000", HOME: f.home, HANDOVER_DIR: join(f.d, "h"), HIMMEL_REPO: f.root, HIMMEL_PROMETHEUS_URL: "http://127.0.0.1:1", HIMMEL_FLOW_EXPORTER_PORT: "1" } });
  return { ...s, h: { "X-Himmel-Token": TOKEN } };
}

test("/api/health serves freshness; POST /api/rebuild-stale runs the updater with --rebuild-stale", async () => {
  const f = fixture();
  const log = join(f.d, "ran");
  writeFileSync(join(f.root, "scripts/himmel-update.sh"), `#!/usr/bin/env bash\necho "$*" > ${log}\n`);
  const s = boot(f);
  const ran = new Promise<void>((resolve) => { const w = watch(f.d, () => { if (existsSync(log) && readFileSync(log, "utf8").endsWith("\n")) { w.close(); resolve(); } }); });
  try {
    const j = await (await fetch(`http://127.0.0.1:${s.port}/api/health`, { headers: s.h })).json();
    expect(j.freshness).toMatchObject({ state: "ok", stale: true });
    expect((await fetch(`http://127.0.0.1:${s.port}/api/rebuild-stale`, { headers: s.h })).status).toBe(405);
    const url = `http://127.0.0.1:${s.port}/api/rebuild-stale`;
    expect((await fetch(url, { method: "POST", headers: s.h })).status).toBe(403);
    const r = await fetch(url, { method: "POST", headers: { ...s.h, Origin: `http://127.0.0.1:${s.port}`, "Content-Type": "application/json" }, body: "{}" });
    expect(r.status).toBe(202);
    await ran;
    expect((await Bun.file(log).text()).trim()).toBe("--rebuild-stale");
  } finally { s.stop(); }
});

test("renderHealth shows the update banner only while a component is stale", async () => {
  // @ts-ignore plain browser ES module, no types
  const { renderHealth } = await import("../public/health.js");
  const fr = (stale: boolean) => ({ state: "ok", stale, components: [{ id: "config_ui", stale, reason: "x" }] });
  const on = renderHealth(null, { freshness: fr(true) });
  expect(on).toContain('data-act="rebuild-stale"');
  expect(on).toContain("Rebuild needed for Config UI.");
  expect(renderHealth(null, { freshness: fr(false) })).not.toContain("rebuild-stale");
});
