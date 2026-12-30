// GET /api/projects and GET /api/feed?project= — the Health page's picker and all-projects view.
// Nothing runs a doctor: each project answers from its own cached feed, or "not checked".
import { test, expect, afterEach } from "bun:test";
import { cpSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { startServer, projectFlags } from "../server";
import { isProtected, loadFeed, readProjects, saveFeed } from "../projects";
import { stubKeychain, stubKeyring } from "./keyring-stub";
const KP = "HIMMEL";

const STUB = join(import.meta.dir, "stub-himmelctl.js");
const TOKEN = "t".repeat(64);
const cleanups: (() => void)[] = [];
afterEach(() => { while (cleanups.length) cleanups.pop()!(); });

const row = (id: string, health: string, scope: string, fix: object = { by: "chief" }) => ({ id, source: "doctor", health, scope, installed: { detail: `d-${id}` }, fix });
const shared = row("doctor:C12-gh-auth", "fail", "shared", { by: "operator", remedy: "gh auth login" });

function give(home: string, paths: string[]) {
  mkdirSync(join(home, ".claude", "himmel"), { recursive: true });
  writeFileSync(join(home, ".claude", "himmel", "state.json"), JSON.stringify({ targets: {}, given: Object.fromEntries(paths.map((p) => [p, {}])) }));
}

const put = (dir: string, name: string, rows: unknown) => saveFeed({ HOME: join(dir, "home") }, name, JSON.stringify({ checkout: join(dir, name), rows }), join(dir, name));

function boot(extraEnv: Record<string, string> = {}) {
  const dir = mkdtempSync(join(tmpdir(), "projects-route-"));
  const home = join(dir, "home"), root = join(dir, "root"), here = join(dir, "himmel");
  for (const d of [home, root, here]) mkdirSync(d, { recursive: true });
  mkdirSync(join(home, ".claude", "handover"), { recursive: true });
  writeFileSync(join(home, ".claude", "handover", "registry.json"), JSON.stringify({ repos: { unlisted: { path: join(dir, "unlisted") } } }));
  give(home, [here, join(dir, "luna"), join(dir, "salus")]);
  put(dir, "himmel", [shared, row("mine", "warn", "project"), row("fine", "ok", "project")]);
  put(dir, "luna", [shared, row("lunabad", "fail", "project", { by: "configure", tile: "tracker" })]);
  stubKeychain(home);
  const s = startServer({ onIdle: () => {},
    port: 0, token: TOKEN, projectRoot: here,
    env: { PATH: process.env.PATH, CONFIG_UI_HIMMELCTL: STUB, CONFIG_UI_IDLE_MS: "60000", HANDOVER_DIR: root, HIMMEL_PROMETHEUS_URL: "http://127.0.0.1:1", HIMMEL_FLOW_EXPORTER_PORT: "1", ...extraEnv, HOME: home },
  });
  cleanups.push(() => { s.stop(); rmSync(dir, { recursive: true, force: true }); });
  return Object.assign(s, { dir });
}
const get = (port: number, path: string, headers: Record<string, string> = { "X-Himmel-Token": TOKEN }) => fetch(`http://127.0.0.1:${port}${path}`, { headers });

test("the list is the given scopes, each with a protected verdict; an unlisted registry repo is not shown", async () => {
  const { port } = boot();
  const j = await (await get(port, "/api/projects")).json();
  expect(j.projects.map((p: { name: string }) => p.name).sort()).toEqual(["himmel", "luna", "salus"]);
  expect(j.projects.map((p: { protected: boolean }) => p.protected)).toEqual([false, false, false]);
});

test("no token is 401", async () => {
  const { port } = boot();
  expect((await get(port, "/api/projects", {})).status).toBe(401);
});

test("a shared failure sits in each cache but is counted in no project's own verdict", async () => {
  const { port } = boot();
  const j = await (await get(port, "/api/projects")).json();
  expect(j.current).toBe("himmel");
  const by = Object.fromEntries(j.projects.map((p: { name: string }) => [p.name, p]));
  expect(by.himmel.counts).toEqual({ project: { fail: 0, warn: 1 }, shared: { fail: 1, warn: 0 } });
  expect(by.luna.counts).toEqual({ project: { fail: 1, warn: 0 }, shared: { fail: 1, warn: 0 } });
  expect(by.himmel.broken.map((r: { id: string }) => r.id)).toEqual(["mine"]);
  expect(by.luna.broken[0].fix).toMatchObject({ by: "configure", tile: "tracker" });
  expect(by.himmel.current).toBe(true);
});

test("a project nobody ran a check in is not checked, never guessed", async () => {
  const { port } = boot();
  const salus = (await (await get(port, "/api/projects")).json()).projects.find((p: { name: string }) => p.name === "salus");
  expect(salus.checkedAt).toBeNull();
  expect(salus.counts.project).toEqual({ fail: 0, warn: 0 });
});

test("a malformed cache marks that project not checked and never fails the list", async () => {
  const { port, dir } = boot();
  put(dir, "luna", {});
  put(dir, "salus", [null, 3, row("ok", "warn", "project")]);
  const res = await get(port, "/api/projects");
  expect(res.status).toBe(200);
  const by = Object.fromEntries((await res.json()).projects.map((p: { name: string }) => [p.name, p]));
  expect(by.luna.checkedAt).toBeNull();
  expect(by.salus.counts.project).toEqual({ fail: 0, warn: 1 });
  const opened = await get(port, "/api/feed?project=luna");
  expect(opened.status).toBe(404);
  expect(await opened.json()).toMatchObject({ state: "not-checked" });
});

test("an unlisted checkout named like a given project gets its own name and cache", () => {
  const dir = mkdtempSync(join(tmpdir(), "projects-name-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  give(dir, ["/elsewhere/himmel"]);
  const env = { PATH: process.env.PATH, HOME: dir };
  const a = readProjects(env, "/work/himmel"), b = readProjects(env, "/other/himmel");
  expect(a.current).toMatch(/^himmel\.[0-9a-f]{6}$/);
  expect(b.current).not.toBe(a.current);
  expect(a.list.map((p) => p.name)).toContain("himmel");
  expect(a.list.length).toBe(2);
});

test("/api/feed?project= answers another project from its cache, else not-checked; names never reach the filesystem unchecked", async () => {
  const { port } = boot();
  const luna = await get(port, "/api/feed?project=luna");
  expect(luna.status).toBe(200);
  expect((await luna.json()).rows.map((r: { id: string }) => r.id)).toContain("lunabad");
  const salus = await get(port, "/api/feed?project=salus");
  expect(salus.status).toBe(404);
  expect(await salus.json()).toMatchObject({ state: "not-checked" });
  expect((await get(port, "/api/feed?project=" + encodeURIComponent("../../../etc/passwd"))).status).toBe(404);
});

test("a cached feed saved before a value was stored is masked when it is served", async () => {
  const kdir = mkdtempSync(join(tmpdir(), "projects-kr-"));
  cleanups.push(() => rmSync(kdir, { recursive: true, force: true }));
  const kr = "kr-only-" + "q7x2".repeat(2);
  const k = stubKeyring(kdir);
  k.put("FIRECRAWL_API_KEY", kr);
  const { port, dir } = boot({ ...k.env, HIMMEL_SECRETS_KEYRING: "", FIRECRAWL_API_KEY: "" });
  put(dir, "luna", [{ ...row("lunabad", "fail", "project"), installed: { detail: `d ${kr}` } }]);
  const text = await (await get(port, "/api/feed?project=luna")).text();
  expect(text).toContain("lunabad");
  expect(text).not.toContain(kr);
});

test("the keyring mode switch's value is not a redaction literal", async () => {
  const { port, dir } = boot({ HIMMEL_SECRETS_KEYRING: "off" });
  put(dir, "luna", [{ ...row("flag", "ok", "project"), installed: { detail: "48 off" } }]);
  const text = await (await get(port, "/api/feed?project=luna")).text();
  expect(text).toContain("48 off");
});

test("/api/projects masks a cached feed's detail and remedy with the keyring's secrets", async () => {
  const kdir = mkdtempSync(join(tmpdir(), "projects-kr-"));
  cleanups.push(() => rmSync(kdir, { recursive: true, force: true }));
  const kr = "kr-only-" + "q7x2".repeat(2);
  const k = stubKeyring(kdir);
  k.put("FIRECRAWL_API_KEY", kr);
  const { port, dir } = boot({ ...k.env, HIMMEL_SECRETS_KEYRING: "", FIRECRAWL_API_KEY: "" });
  put(dir, "luna", [{ ...row("lunabad", "fail", "project"), installed: { detail: `d ${kr}` }, fix: { by: "operator", remedy: `run ${kr}` } }]);
  const text = await (await get(port, "/api/projects")).text();
  expect(text).toContain("lunabad");
  expect(text).not.toContain(kr);
});

test("8922: a 40-character project name is shown whole in /api/projects, its feed link answers, and its broken detail is still masked", async () => {
  const kr = "kr-only-" + "q7x2".repeat(2);
  const long = "projectAlpha7Beta9Gamma3Delta1Omega5xyza";
  expect(long.length).toBe(40);
  const { port, dir } = boot({ HIMMEL_SECRETS_KEYRING: "off", FIRECRAWL_API_KEY: kr });
  const st = join(dir, "home", ".claude", "himmel", "state.json");
  give(join(dir, "home"), [...Object.keys(JSON.parse(readFileSync(st, "utf8")).given), join(dir, long)]);
  put(dir, long, [{ ...row("longbad", "fail", "project"), installed: { detail: `d ${kr}` } }]);
  const j = await (await get(port, "/api/projects")).json();
  const p = j.projects.find((x: { name: string }) => x.name === long);
  expect(p).toBeDefined();
  expect(p.checkedAt).not.toBeNull();
  expect(p.broken.map((r: { id: string }) => r.id)).toEqual(["longbad"]);
  expect(JSON.stringify(p)).not.toContain(kr);
  const feed = await get(port, "/api/feed?project=" + encodeURIComponent(long));
  expect(feed.status).toBe(200);
  expect((await feed.json()).rows.map((r: { id: string }) => r.id)).toContain("longbad");
});

test("5494: the --project flag is read repeated and as --project=KEY, and a launch with none narrows nothing", () => {
  expect(projectFlags(["bun", "server.ts", "--project", "SALUS", "--port", "0", "--project=HIMMEL"])).toEqual(["SALUS", "HIMMEL"]);
  expect(projectFlags(["bun", "server.ts", "--port", "0"])).toEqual([]);
  expect(projectFlags(["bun", "server.ts", "--project"])).toEqual([]);
});

test("5494 launch place: from an adopter repo cwd naming its own JIRA_PROJECT_KEY, /api/roadmap still lists every mirrored project", async () => {
  const dir = mkdtempSync(join(tmpdir(), "board-launch-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const home = join(dir, "home"), adopter = join(dir, "adopter");
  mkdirSync(home); mkdirSync(adopter);
  writeFileSync(join(adopter, ".env"), "JIRA_PROJECT_KEY=ABC\n");
  const root = join(home, ".himmel", "state", "jira-mirror");
  for (const key of ["HIMMEL", "ABC"]) {
    mkdirSync(join(root, key), { recursive: true });
    writeFileSync(join(root, key, `${key}-1.md`), ["---", `key: "${key}-1"`, `status: "To Do"`, `statusCategory: "To Do"`, `labels: []`, `fixVersions: ["v1.1.2"]`, "---", "", `# ${key}-1: t`, ""].join("\n"));
    writeFileSync(join(root, `${key}.versions.tsv`), "v1.1.2\tfalse\t\n");
  }
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, root: adopter, projectRoot: adopter, legsScript: join(dir, "none.sh"),
    env: { PATH: process.env.PATH, HOME: home, CONFIG_UI_HIMMELCTL: STUB, CONFIG_UI_IDLE_MS: "60000" } });
  cleanups.push(() => s.stop());
  const r = await (await get(s.port, "/api/roadmap")).json();
  expect(r.projects).toEqual(["ABC", "HIMMEL"]);
  expect(r.tickets.map((t: { id: string }) => t.id)).toEqual(["ABC-1", `${KP}-1`]);
  expect((await (await get(s.port, "/api/sources")).json()).sources).toEqual(["jira"]);
});

test("a same-name project never reads the feed another checkout saved", () => {
  const dir = mkdtempSync(join(tmpdir(), "projects-owner-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const env = { HOME: dir };
  mkdirSync(join(dir, ".himmel", "state", "config-ui", "feeds"), { recursive: true });
  writeFileSync(join(dir, ".himmel", "state", "config-ui", "feeds", "luna.json"), JSON.stringify({ rows: [] }));
  expect(loadFeed(env, [{ name: "luna", path: "/any/luna" }], "luna")).toBeNull();
  writeFileSync(join(dir, ".himmel", "state", "config-ui", "feeds", "salus.json"), JSON.stringify({ checkout: "/old/salus", rows: [] }));
  expect(loadFeed(env, [{ name: "salus", path: "/old/salus" }], "salus")).not.toBeNull();
  saveFeed(env, "himmel", JSON.stringify({ rows: [] }), "/gone/himmel");
  expect(loadFeed(env, [{ name: "himmel", path: "/gone/himmel" }], "himmel")).not.toBeNull();
  expect(loadFeed(env, [{ name: "himmel", path: "/kept/himmel" }], "himmel")).toBeNull();
});

test("a checkout keeps its cached report when its name changes", () => {
  const dir = mkdtempSync(join(tmpdir(), "projects-rename-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const env = { HOME: dir }, path = join(dir, "two", "app");
  saveFeed(env, "app.ab12cd", JSON.stringify({ rows: [] }), path);
  expect(loadFeed(env, [{ name: "app", path }], "app")).not.toBeNull();
});

test("a himmel checkout with its hooks disabled or a hook script gone is not protected", async () => {
  const dir = mkdtempSync(join(tmpdir(), "projects-off-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const repo = join(import.meta.dir, "..", "..", ".."), tree = join(dir, "tree");
  for (const d of ["scripts/hooks", "scripts/lib", "scripts/himmel", "scripts/observability", ".claude/settings.json"]) cpSync(join(repo, d), join(tree, d), { recursive: true });
  for (const args of [["init", "-q", "-b", "main"], ["add", "-A"], ["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "-m", "init"]]) execFileSync("git", ["-C", tree, ...args]);
  const env = { HOME: dir, HIMMEL_REPO: repo, CLAUDE_CONFIG_DIR: join(dir, "cfg"), PATH: process.env.PATH };
  expect(await isProtected(env, tree)).toBe(true);
  const local = join(tree, ".claude", "settings.local.json");
  writeFileSync(local, JSON.stringify({ disableAllHooks: true }));
  expect(await isProtected(env, tree)).toBe(false);
  rmSync(local);
  mkdirSync(join(dir, "tilde"), { recursive: true });
  writeFileSync(join(dir, "tilde", "settings.json"), JSON.stringify({ disableAllHooks: true }));
  expect(await isProtected({ ...env, CLAUDE_CONFIG_DIR: "~/tilde" }, tree)).toBe(false);
  rmSync(join(tree, "scripts", "hooks", "block-read-secrets.sh"));
  expect(await isProtected(env, tree)).toBe(false);
}, 30000);

test("a project added later does not take an earlier one's name", () => {
  const dir = mkdtempSync(join(tmpdir(), "projects-names-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const first = join(dir, "z", "app"), later = join(dir, "a", "app");
  mkdirSync(join(dir, ".claude", "himmel"), { recursive: true });
  writeFileSync(join(dir, ".claude", "himmel", "state.json"), JSON.stringify({ targets: {}, given: { [first]: { adoptedAt: "2026-01-01T00:00:00Z" }, [later]: { adoptedAt: "2026-02-01T00:00:00Z" } } }));
  const { list } = readProjects({ HOME: dir, PATH: process.env.PATH }, first);
  expect(list.find((p) => p.name === "app")?.path).toBe(first);
});

test("a himmel checkout under another folder name keeps the himmel-only findings", () => {
  const dir = mkdtempSync(join(tmpdir(), "projects-tree-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const env = { HOME: dir }, tree = join(dir, "Himmel-copy"), other = join(dir, "other");
  for (const d of [join(tree, "scripts", "hooks"), other]) mkdirSync(d, { recursive: true });
  writeFileSync(join(tree, "scripts", "hooks", "wire-hook-bash.mjs"), "");
  const body = JSON.stringify({ rows: [{ ...row("doctor:C33-x", "fail", "project"), repo: "himmel" }] });
  for (const [name, path, kept] of [["Himmel-copy", tree, 1], ["other", other, 0]] as const) {
    saveFeed(env, name, body, path);
    expect(JSON.parse(loadFeed(env, [{ name, path }], name)!.body).rows.length).toBe(kept);
  }
});
