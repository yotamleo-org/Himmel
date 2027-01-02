// Promise: the page is told the UI bundle or the Jira CLI is stale exactly when HEAD moved past what they were built from.
// Tests: scripts/config-ui/freshness.ts
import { test, expect, afterEach } from "bun:test";
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { spawnSync } from "node:child_process";
import { readFreshness } from "../freshness";
import { buildAguiIfMissing, startServer, stationRoot } from "../server";
import { groupAlive } from "../lock";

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

test("config_ui follows himmel-update.sh: a missing dist is not stale, a pending marker is, no jira package.json drops jira", async () => {
  const f = fixture();
  rmSync(join(f.root, "scripts/config-ui/agui-web/dist"), { recursive: true });
  expect((await readFreshness(f.root, f.env)).components.find((c) => c.id === "config_ui")!.stale).toBe(false);
  f.stampFor();
  writeFileSync(join(f.home, ".himmel/state/config-ui-rebuild-pending"), "");
  expect((await readFreshness(f.root, f.env)).components.find((c) => c.id === "config_ui")!.stale).toBe(true);
  rmSync(join(f.root, "scripts/jira/package.json"));
  expect((await readFreshness(f.root, f.env)).components.map((c) => c.id)).toEqual(["config_ui"]);
});

test("a first install asks for no rebuild: the Jira CLI was never built, and the page notes its own first build", async () => {
  const f = fixture(), web = join(f.root, "scripts/config-ui/agui-web");
  rmSync(join(f.root, "scripts/jira/dist"), { recursive: true });
  rmSync(join(web, "dist"), { recursive: true });
  const { PATH, HOME } = process.env;
  Object.assign(process.env, { HOME: f.home, PATH: stubBin(f, "bun", '[ "$1" = run ] || exit 0; mkdir -p dist; echo "<!doctype html>" > dist/index.html') });
  try { buildAguiIfMissing(() => {}, join(web, "dist"), web); } finally { Object.assign(process.env, { PATH, HOME }); }
  expect((await readFreshness(f.root, f.env)).components.map((c) => [c.id, c.stale])).toEqual([["config_ui", false], ["jira_cli", false]]);
  writeFileSync(join(f.root, "scripts/config-ui/a.ts"), "2");
  sh(f.root, "commit", "-q", "-am", "y");
  expect((await readFreshness(f.root, f.env)).components.map((c) => [c.id, c.stale])).toEqual([["config_ui", true], ["jira_cli", false]]);
});

test("no stamp: both components are stale", async () => {
  const f = fixture();
  const r = await readFreshness(f.root, f.env);
  expect(r.stale).toBe(true);
  expect(r.components.map((c) => [c.id, c.stale])).toEqual([["config_ui", true], ["jira_cli", true]]);
});

test("stamps equal HEAD: current; HEAD moves under scripts/config-ui: only the UI is stale, and clears after a rebuild stamp", async () => {
  const f = fixture(); f.stampFor();
  expect((await readFreshness(f.root, f.env)).stale).toBe(false);
  writeFileSync(join(f.root, "scripts/config-ui/a.ts"), "2");
  sh(f.root, "add", "-A"); sh(f.root, "commit", "-q", "-m", "y");
  const r = await readFreshness(f.root, f.env);
  expect(r.components.map((c) => [c.id, c.stale])).toEqual([["config_ui", true], ["jira_cli", false]]);
  f.stampFor();
  expect((await readFreshness(f.root, f.env)).stale).toBe(false);
});

test("a committed change to the Jira sources makes the Jira CLI stale", async () => {
  const f = fixture(); f.stampFor();
  writeFileSync(join(f.root, "scripts/jira/src/a.ts"), "2");
  sh(f.root, "add", "-A"); sh(f.root, "commit", "-q", "-m", "y");
  expect((await readFreshness(f.root, f.env)).components.map((c) => [c.id, c.stale])).toEqual([["config_ui", false], ["jira_cli", true]]);
});

test("an uncommitted edit does not make anything stale", async () => {
  const f = fixture(); f.stampFor();
  writeFileSync(join(f.root, "scripts/jira/src/a.ts"), "dirty");
  expect((await readFreshness(f.root, f.env)).stale).toBe(false);
});

test("not a git checkout: absent", async () => {
  expect((await readFreshness(fixture().d, { HOME: tmpdir() })).state).toBe("absent");
});

const script = (path: string, body: string) => { writeFileSync(path, "#!/usr/bin/env bash\n" + body + "\n"); chmodSync(path, 0o755); };
const stubBin = (f: ReturnType<typeof fixture>, name: string, body: string) => {
  const bin = join(f.d, "bin");
  mkdirSync(bin, { recursive: true });
  script(join(bin, name), body);
  return bin + ":" + process.env.PATH;
};

test("a git query that fails: nothing is called stale or built from HEAD, and a pending marker still counts", async () => {
  const f = fixture(); f.stampFor();
  const real = Bun.which("git");
  const env = { ...f.env, PATH: stubBin(f, "git", 'case "$3" in rev-parse|hash-object) exit 1 ;; esac; exec "' + real + '" "$@"') };
  const r = await readFreshness(f.root, env);
  expect(r.components.map((c) => [c.id, c.stale, c.reason])).toEqual([["config_ui", false, "HEAD could not be read"], ["jira_cli", false, "HEAD could not be read"]]);
  writeFileSync(join(f.home, ".himmel/state/config-ui-rebuild-pending"), "");
  expect((await readFreshness(f.root, env)).components[0].stale).toBe(true);
});

test("an inherited GIT_DIR does not redirect the reading to another repository", async () => {
  const f = fixture(); f.stampFor();
  const before = process.env.GIT_DIR;
  process.env.GIT_DIR = join(f.d, "elsewhere");
  try {
    const r = await readFreshness(f.root, { ...f.env, GIT_COMMON_DIR: join(f.d, "elsewhere") });
    expect(r.components.map((c) => [c.id, c.stale, c.reason])).toEqual([["config_ui", false, "built from HEAD"], ["jira_cli", false, "built from HEAD"]]);
  } finally {
    if (before === undefined) delete process.env.GIT_DIR;
    else process.env.GIT_DIR = before;
  }
});

const TOKEN = "t".repeat(64);
function boot(f: ReturnType<typeof fixture>, extra: { noIdle?: boolean; path?: string; startMs?: string } = {}) {
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, ...(extra.noIdle ? { noIdle: true } : {}),
    env: { PATH: extra.path ?? process.env.PATH, CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-himmelctl.js"), CONFIG_UI_IDLE_MS: "60000", CONFIG_UI_START_MS: extra.startMs, HOME: f.home, HANDOVER_DIR: join(f.d, "h"), HIMMEL_REPO: f.root, HIMMEL_PROMETHEUS_URL: "http://127.0.0.1:1", HIMMEL_FLOW_EXPORTER_PORT: "1" } });
  const base = "http://127.0.0.1:" + s.port;
  const h = { "X-Himmel-Token": TOKEN };
  const post = (path: string) => fetch(base + path, { method: "POST", headers: { ...h, Origin: base, "Content-Type": "application/json" }, body: "{}" });
  return { ...s, base, h, post };
}
const audit = (f: ReturnType<typeof fixture>) => {
  const p = join(f.home, ".himmel/state/config-ui/actions.jsonl");
  return existsSync(p) ? readFileSync(p, "utf8").trim().split("\n").map((l) => JSON.parse(l)) : [];
};
async function until(ok: () => boolean | Promise<boolean>) {
  for (const end = Date.now() + 4000; !(await ok());) {
    if (Date.now() > end) throw new Error("timed out");
    await Bun.sleep(20);
  }
}
const lockFile = (f: ReturnType<typeof fixture>, name: string) => join(f.home, ".himmel/state/config-ui", name);
const holdLock = (f: ReturnType<typeof fixture>, name: string) => {
  mkdirSync(join(f.home, ".himmel/state/config-ui"), { recursive: true });
  writeFileSync(lockFile(f, name), process.pid + " held");
};

test("/api/health serves freshness; POST /api/rebuild-stale runs the updater and records start and end", async () => {
  const f = fixture();
  const log = join(f.d, "ran");
  script(join(f.root, "scripts/himmel-update.sh"), 'echo "$*" > "' + log + '"; exit 3');
  const s = boot(f);
  try {
    const j = await (await fetch(s.base + "/api/health", { headers: s.h })).json();
    expect(j.freshness).toMatchObject({ state: "ok", stale: true });
    const url = s.base + "/api/rebuild-stale";
    expect((await fetch(url, { headers: s.h })).status).toBe(405);
    expect((await fetch(url, { method: "POST", headers: s.h })).status).toBe(403);
    const r = await s.post("/api/rebuild-stale");
    expect(r.status).toBe(202);
    expect((await r.json()).note).toContain("can put a rebuild off");
    await until(() => audit(f).length === 2);
    expect(readFileSync(log, "utf8").trim()).toBe("--rebuild-stale");
    expect(audit(f).map((a) => [a.action, a.rc, a.outcome])).toEqual([["rebuild-stale", null, undefined], ["rebuild-stale", 3, "error"]]);
  } finally { s.stop(); }
});

test("in service mode the updater runs in its own systemd scope, so restarting the UI service does not kill it", async () => {
  const f = fixture();
  const seen = join(f.d, "scope");
  const path = stubBin(f, "systemd-run", 'echo "$*" > "' + seen + '"; while [ "$1" != -- ]; do shift; done; shift; exec "$@"');
  script(join(f.root, "scripts/himmel-update.sh"), "true");
  const s = boot(f, { noIdle: true, path });
  try {
    expect((await s.post("/api/rebuild-stale")).status).toBe(202);
    await until(() => audit(f).length === 2);
    expect(readFileSync(seen, "utf8")).toStartWith("--user --scope ");
    expect(readFileSync(seen, "utf8")).toContain(lockFile(f, "rebuild.lock") + " ");
  } finally { s.stop(); }
});

test("a rebuild and a UI write refuse each other", async () => {
  const f = fixture();
  script(join(f.root, "scripts/himmel-update.sh"), "true");
  const s = boot(f);
  try {
    holdLock(f, "write.lock");
    expect((await s.post("/api/rebuild-stale")).status).toBe(409);
    for (const path of ["/api/review-gate", "/api/api-roles", "/api/vm"]) {
      expect([path, (await s.post(path)).status]).toEqual([path, 409]);
    }
    rmSync(lockFile(f, "write.lock"));
    holdLock(f, "rebuild.lock");
    const w = await s.post("/api/fleet-cap");
    expect(w.status).toBe(409);
    expect((await w.json()).error).toContain("rebuild");
    for (const path of ["/api/review-gate", "/api/api-roles", "/api/vm"]) {
      expect([path, (await s.post(path)).status]).toEqual([path, 409]);
    }
  } finally { s.stop(); }
});

test("a process the updater leaves behind does not keep the rebuild lock for good", async () => {
  const f = fixture();
  script(join(f.root, "scripts/himmel-update.sh"), "sleep 0.3 &");
  const s = boot(f);
  try {
    expect((await s.post("/api/rebuild-stale")).status).toBe(202);
    await until(() => audit(f).length === 2);
    await until(async () => (await s.post("/api/rebuild-stale")).status === 202);
    await until(() => audit(f).length === 4);
  } finally { s.stop(); }
});

test("the reading does not block the server while git runs", async () => {
  const f = fixture(); f.stampFor();
  const env = { ...f.env, PATH: stubBin(f, "git", 'sleep 0.1; exec "' + Bun.which("git") + '" "$@"') };
  let ticked = false;
  setTimeout(() => { ticked = true; }, 10);
  await readFreshness(f.root, env);
  expect(ticked).toBe(true);
});

test("POST /api/rebuild-stale refuses no token, a non-JSON body and a checkout without the updater", async () => {
  const f = fixture();
  const s = boot(f);
  try {
    const url = s.base + "/api/rebuild-stale";
    expect((await fetch(url, { method: "POST", headers: { Origin: s.base, "Content-Type": "application/json" }, body: "{}" })).status).toBe(401);
    expect((await fetch(url, { method: "POST", headers: { ...s.h, Origin: s.base }, body: "{}" })).status).toBe(415);
    expect((await s.post("/api/rebuild-stale")).status).toBe(404);
  } finally { s.stop(); }
});

test("the result is recorded by the updater's side, so it survives a restart of the server", async () => {
  const f = fixture();
  const path = stubBin(f, "systemd-run", 'while [ "$1" != -- ]; do shift; done; shift; "$@" </dev/null 2>/dev/null & exit 0');
  script(join(f.root, "scripts/himmel-update.sh"), "sleep 0.3; exit 3");
  const s = boot(f, { noIdle: true, path });
  try {
    expect((await s.post("/api/rebuild-stale")).status).toBe(202);
    await until(() => audit(f).some((a) => a.rc === 3));
    expect(audit(f).map((a) => [a.rc, a.outcome])).toEqual([[null, undefined], [3, "error"]]);
  } finally { s.stop(); }
});

test("a scope that cannot start is an error, not a started rebuild", async () => {
  const f = fixture();
  script(join(f.root, "scripts/himmel-update.sh"), "true");
  const s = boot(f, { noIdle: true, path: stubBin(f, "systemd-run", 'for a; do last=$a; done; [ "$last" = true ]') });
  try {
    expect((await s.post("/api/rebuild-stale")).status).toBe(500);
    expect(audit(f)).toEqual([]);
  } finally { s.stop(); }
});

test("the updater's side removes its own rebuild lock, so a restarted server leaves none behind", async () => {
  const f = fixture();
  script(join(f.root, "scripts/himmel-update.sh"), "true");
  const run = (held: string) => {
    holdLock(f, "rebuild.lock");
    spawnSync(process.execPath, [join(import.meta.dir, "../rebuild-run.ts"), join(f.root, "scripts/himmel-update.sh"), join(f.d, "actions.jsonl"), lockFile(f, "rebuild.lock"), held]);
    return existsSync(lockFile(f, "rebuild.lock"));
  };
  expect(run("held")).toBe(false);
  expect(run("another")).toBe(true);
});

test("a launcher that prints and fails has not started the updater", async () => {
  const f = fixture();
  script(join(f.root, "scripts/himmel-update.sh"), "true");
  const s = boot(f, { noIdle: true, path: stubBin(f, "systemd-run", "echo noise; exit 1") });
  try {
    expect((await s.post("/api/rebuild-stale")).status).toBe(500);
  } finally { s.stop(); }
});

test("a rebuild that cannot be recorded does not start", async () => {
  const f = fixture();
  const ran = join(f.d, "ran");
  script(join(f.root, "scripts/himmel-update.sh"), ': > "' + ran + '"');
  mkdirSync(join(f.home, ".himmel/state/config-ui/actions.jsonl"), { recursive: true });
  const s = boot(f);
  try {
    expect((await s.post("/api/rebuild-stale")).status).toBe(500);
    await until(() => !existsSync(lockFile(f, "rebuild.lock")));
    expect(existsSync(ran)).toBe(false);
  } finally { s.stop(); }
});

test("a launcher that is too slow is stopped, so no rebuild runs after the error", async () => {
  const f = fixture();
  const ran = join(f.d, "ran"), pid = join(f.d, "pid");
  script(join(f.root, "scripts/himmel-update.sh"), ': > "' + ran + '"');
  const s = boot(f, { noIdle: true, startMs: "300", path: stubBin(f, "systemd-run", 'echo $$ > "' + pid + '"; sleep 1; while [ "$1" != -- ]; do shift; done; shift; exec "$@"') });
  try {
    expect((await s.post("/api/rebuild-stale")).status).toBe(500);
    await until(() => !groupAlive(Number(readFileSync(pid, "utf8"))));
    expect(existsSync(ran)).toBe(false);
  } finally { s.stop(); }
});

test("an inherited GIT_DIR reaches neither the checkout lookup nor the updater", async () => {
  const f = fixture();
  const seen = join(f.d, "seen"), linked = join(f.d, "linked");
  sh(f.root, "worktree", "add", "-q", linked, "-b", "w");
  script(join(f.root, "scripts/himmel-update.sh"), 'echo "[$GIT_DIR$GIT_WORK_TREE$GIT_INDEX_FILE]" > "' + seen + '"');
  const before = process.env.GIT_DIR;
  process.env.GIT_DIR = join(f.d, "elsewhere");
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN,
    env: { PATH: process.env.PATH, GIT_DIR: join(f.d, "elsewhere"), CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-himmelctl.js"), CONFIG_UI_IDLE_MS: "60000", HOME: f.home, HANDOVER_DIR: join(f.d, "h"), HIMMEL_REPO: f.root, HIMMEL_PROMETHEUS_URL: "http://127.0.0.1:1", HIMMEL_FLOW_EXPORTER_PORT: "1" } });
  try {
    expect(stationRoot(linked)).toBe(f.root);
    const base = "http://127.0.0.1:" + s.port;
    await fetch(base + "/api/rebuild-stale", { method: "POST", headers: { "X-Himmel-Token": TOKEN, Origin: base, "Content-Type": "application/json" }, body: "{}" });
    await until(() => existsSync(seen) && readFileSync(seen, "utf8").endsWith("\n"));
    expect(readFileSync(seen, "utf8").trim()).toBe("[]");
  } finally {
    s.stop();
    if (before === undefined) delete process.env.GIT_DIR;
    else process.env.GIT_DIR = before;
  }
});

test("the rebuild button is locked in read-only mode", async () => {
  const js = readFileSync(join(import.meta.dir, "../public/app.js"), "utf8");
  expect(js.match(/const WRITE_CONTROLS = \[[\s\S]*?\n\]/)![0]).toContain('[data-act="rebuild-stale"]');
});

test("renderHealth shows the update banner only while a component is stale", async () => {
  // @ts-ignore plain browser ES module, no types
  const { renderHealth } = await import("../public/health.js");
  const fr = (stale: boolean) => ({ state: "ok", stale, components: [{ id: "config_ui", stale, reason: "x" }] });
  const on = renderHealth(null, { freshness: fr(true) });
  expect(on).toContain('data-act="rebuild-stale"');
  expect(on).toContain("Rebuild needed for Config UI.");
  expect(on).toContain("update plugins");
  expect(renderHealth(null, { freshness: fr(false) })).not.toContain("rebuild-stale");
});
