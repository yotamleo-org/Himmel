// the tracker sources the UI can read (trackerSources) and the GitHub issues source behind Roadmap and Kanban.
// gh is always a stub (GH_CMD) answering fake issues; nothing here reaches GitHub or Jira.
import { test, expect, afterEach } from "bun:test";
import { execFileSync } from "node:child_process";
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { readRoadmap } from "../roadmap";
import { renderBoard, renderKanban, renderRoadmap } from "../public/roadmap.js";
import { navLinks } from "../public/nav.js";
import { startServer } from "../server";
import { ISSUE_LIMIT, trackerSources } from "../tracker-sources";

const TOKEN = "a".repeat(64);
const cleanups: (() => void)[] = [];
afterEach(() => { while (cleanups.length) cleanups.pop()!(); });

const ISSUES = [
  { number: 11, title: "Open and unlabelled", state: "OPEN", stateReason: "", labels: [], milestone: { number: 1, title: "v1" }, updatedAt: "2026-10-01T00:00:00Z" },
  { number: 12, title: "Being worked", state: "OPEN", stateReason: "", labels: [{ name: "in-progress" }, { name: "theme-search" }], milestone: { number: 1, title: "v1" }, updatedAt: "2026-10-02T00:00:00Z" },
  { number: 13, title: "Shipped", state: "CLOSED", stateReason: "COMPLETED", labels: [], milestone: { number: 2, title: "v2" }, updatedAt: "2026-10-03T00:00:00Z" },
  { number: 14, title: "Dropped", state: "CLOSED", stateReason: "NOT_PLANNED", labels: [], milestone: null, updatedAt: "2026-10-04T00:00:00Z" },
];

// A scratch home with an optional Jira mirror, a gh stub that logs its argv, and a Jira CLI stub that must stay unused.
function scratch(o: { mirror?: boolean; ghAuth?: boolean; issues?: unknown } = {}) {
  const d = mkdtempSync(join(tmpdir(), "tracker-sources-"));
  cleanups.push(() => rmSync(d, { recursive: true, force: true }));
  const mirror = join(d, "mirror");
  mkdirSync(mirror);
  if (o.mirror) writeFileSync(join(mirror, "HIMMEL-1.md"), '---\nkey: "HIMMEL-1"\nstatus: "To Do"\nstatusCategory: "To Do"\nlabels: []\nfixVersions: ["v1.1.3"]\nupdated: "2026-10-01T00:00:00.000+0000"\nresolution: null\n---\n\n# HIMMEL-1: x\n');
  const ghLog = join(d, "gh.log"), jiraLog = join(d, "jira.log");
  const gh = join(d, "gh");
  writeFileSync(gh, `#!/bin/sh
echo "$*" >> "${ghLog}"
case "$1 $2" in
  "auth status") exit ${o.ghAuth === false ? 1 : 0} ;;
  "issue list") cat <<'EOF'
${JSON.stringify(o.issues ?? ISSUES)}
EOF
  ;;
esac
`);
  chmodSync(gh, 0o755);
  const env = { PATH: process.env.PATH, HOME: d, HIMMEL_JIRA_MIRROR: mirror, GH_CMD: gh, CONFIG_UI_JIRA_CLI: join(import.meta.dir, "stub-jira.js"), STUB_JIRA_LOG: jiraLog,
    CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-himmelctl.js"), CONFIG_UI_IDLE_MS: "60000" } as Record<string, string>;
  return { d, env, ghCalls: () => (existsSync(ghLog) ? readFileSync(ghLog, "utf8").split("\n").filter(Boolean) : []), jiraCalls: () => existsSync(jiraLog) };
}
const serve = (env: Record<string, string>, root: string) => {
  const srv = startServer({ onIdle: () => {}, port: 0, token: TOKEN, root, env, legsScript: join(root, "no-workers.sh") });
  cleanups.push(() => srv.stop());
  const get = async (p: string) => (await fetch(`http://127.0.0.1:${srv.port}${p}`, { headers: { "X-Himmel-Token": TOKEN } })).json();
  return { srv, get };
};

test("trackerSources: empty with no tracker source configured, and no gh call is made", async () => {
  const s = scratch();
  expect(await trackerSources(s.env, s.d)).toEqual([]);
  expect(s.ghCalls()).toEqual([]);
});

test("trackerSources: himmel.tracker is read from the supplied env's HOME, not the process's", async () => {
  const s = scratch();
  writeFileSync(join(s.d, ".gitconfig"), "[himmel]\n\ttracker = github\n");
  expect(await trackerSources(s.env, s.d)).toEqual(["github"]);
});

test("trackerSources: the Jira mirror, once it holds tickets, is a source", async () => {
  expect(await trackerSources(scratch({ mirror: true }).env, "/")).toEqual(["jira"]);
});

test("trackerSources: a configured source the UI cannot read is not listed (missing mirror, an empty local store, unauthenticated gh)", async () => {
  const s = scratch();
  expect(await trackerSources({ ...s.env, HIMMEL_JIRA_MIRROR: join(s.d, "nope") }, s.d)).toEqual([]);
  expect(await trackerSources({ ...s.env, TRACKER: "local", TRACKER_STORE: join(s.d, "no-store") }, s.d)).toEqual([]);
  const unauth = scratch({ ghAuth: false });
  expect(await trackerSources({ ...unauth.env, TRACKER: "github" }, unauth.d)).toEqual([]);
  expect(unauth.ghCalls()).toEqual(["auth status"]);
});

test("trackerSources: TRACKER=local with items in the store lists local, ahead of a Jira mirror", async () => {
  const s = scratch({ mirror: true });
  const store = join(s.d, "store");
  mkdirSync(store);
  writeFileSync(join(store, "LOCAL-1.md"), '---\nid: LOCAL-1\ntitle: "x"\ntype: Task\nstatus: To Do\nfix_version:\nepic:\ncreated: 2026-10-01T00:00:00Z\nlinks:\n---\n\n## Log\n');
  expect(await trackerSources({ ...s.env, TRACKER: "local", TRACKER_STORE: store }, s.d)).toEqual(["local", "jira"]);
  expect(s.jiraCalls()).toBe(false);
});

test("TRACKER=local with a store that cannot be resolved stays local and says so; it never falls through to the Jira mirror's writable board", async () => {
  const s = scratch({ mirror: true });
  const env = { ...s.env, TRACKER: "local", HANDOVER_DIR: join(s.d, "missing-handover"), USER_SLUG: "x" };
  expect(await trackerSources(env, s.d)).toEqual(["local", "jira"]);
  const { get } = serve(env, s.d);
  const r = await get("/api/roadmap");
  expect(r.source).toBe("local");
  expect(r.reason).toContain("could not be read");
  expect(s.jiraCalls()).toBe(false);
});

test("GET /api/roadmap: an explicit local project with an empty store and a Jira mirror answers source local with no tickets, not the mirror's board", async () => {
  const s = scratch({ mirror: true });
  const store = join(s.d, "store");
  mkdirSync(store);
  const { get } = serve({ ...s.env, TRACKER: "local", TRACKER_STORE: store }, s.d);
  const r = await get("/api/roadmap");
  expect(r.source).toBe("local");
  expect(r.tickets).toEqual([]);
  expect(s.jiraCalls()).toBe(false);
});

test("trackerSources: an explicit TRACKER=local with an empty store and a Jira mirror lists nothing, not the mirror", async () => {
  const s = scratch({ mirror: true });
  const store = join(s.d, "store");
  mkdirSync(store);
  expect(await trackerSources({ ...s.env, TRACKER: "local", TRACKER_STORE: store }, s.d)).toEqual([]);
});

test("trackerSources: TRACKER=none is listed as none, so the rail keeps the Board and it can say so", async () => {
  const s = scratch();
  expect(await trackerSources({ ...s.env, TRACKER: "none" }, s.d)).toEqual(["none"]);
  const labels = navLinks({ here: "console", token: TOKEN, current: "config", sources: ["none"] }).map((l: { label: string }) => l.label);
  expect(labels).toContain("Board");
});

test("TRACKER=none: /api/roadmap and both pages show the explicit no-tracker state, not an empty board", async () => {
  const s = scratch();
  const { get } = serve({ ...s.env, TRACKER: "none" }, s.d);
  const r = await get("/api/roadmap");
  expect(r.source).toBe("none");
  expect(r.tickets).toEqual([]);
  for (const html of [renderKanban(r, { hideDone: false, writes: true }), renderRoadmap(r, { writes: true }), renderBoard(r, { writes: true }, null)]) {
    expect(html).toContain("No tracker is configured");
    expect(html).not.toContain("rm-board");
    expect(html).not.toContain("Jira mirror");
  }
  expect(s.jiraCalls()).toBe(false);
});

test("trackerSources: TRACKER=github with gh authenticated lists github", async () => {
  const s = scratch();
  expect(await trackerSources({ ...s.env, TRACKER: "github" }, s.d)).toEqual(["github"]);
});

test("trackerSources: an explicit TRACKER=github comes before a Jira mirror that also exists, and the roadmap reads the issues", async () => {
  const s = scratch({ mirror: true });
  const env = { ...s.env, TRACKER: "github" };
  expect(await trackerSources(env, s.d)).toEqual(["github", "jira"]);
  const { get } = serve(env, s.d);
  const r = await get("/api/roadmap");
  expect(r.source).toBe("github");
  expect(r.tickets.map((t: { id: string }) => t.id)).toEqual(["#11", "#12", "#13", "#14"]);
});

test("GET /api/roadmap: a full page of issues is flagged truncated, a short one is not, and malformed entries are dropped", async () => {
  const many = Array.from({ length: ISSUE_LIMIT }, (_, i) => ({ number: i + 1, title: `t${i}`, state: "OPEN", labels: [], milestone: null }));
  const full = scratch({ issues: many });
  expect((await serve({ ...full.env, TRACKER: "github" }, full.d).get("/api/roadmap")).truncated).toBe(true);
  const short = scratch({ issues: [null, { title: "no state" }, ...ISSUES] });
  const r = await serve({ ...short.env, TRACKER: "github" }, short.d).get("/api/roadmap");
  expect(r.truncated).toBe(false);
  expect(r.tickets.length).toBe(4);
});

test("POST /api/roadmap/write: a valid request is refused with 403 when GitHub is the source, and the Jira CLI is never run", async () => {
  const s = scratch();
  const { srv } = serve({ ...s.env, TRACKER: "github" }, s.d);
  const r = await fetch(`http://127.0.0.1:${srv.port}/api/roadmap/write`, {
    method: "POST", headers: { "X-Himmel-Token": TOKEN, "Content-Type": "application/json", Origin: `http://127.0.0.1:${srv.port}` },
    body: JSON.stringify({ key: "HIMMEL-1", status: "prog" }),
  });
  expect(r.status).toBe(403);
  expect((await r.json()).error).toBe("GitHub roadmap is read-only");
  expect(s.jiraCalls()).toBe(false);
});

test("an inherited-property label name is no status, and a malformed entry cannot break the board", async () => {
  const odd = { number: 31, title: "odd", state: "OPEN", labels: [{ name: "constructor" }, { name: "toString" }], milestone: null };
  const bad = { number: 32, state: "OPEN", labels: "x", milestone: { title: 3 } };
  const s = scratch({ issues: [odd, bad] });
  const r = await serve({ ...s.env, TRACKER: "github" }, s.d).get("/api/roadmap");
  expect(r.state).toBe("ok");
  expect(r.tickets.map((t: { id: string; b: string }) => [t.id, t.b])).toEqual([["#31", "todo"], ["#32", "todo"]]);
});

test("the Roadmap page says when the issue list is truncated, as the Kanban does", () => {
  const r = { ...readRoadmap({ mirrorDir: "", github: ISSUES, workers: { state: "absent" } }), sync: [], truncated: true };
  expect(renderRoadmap(r, { writes: false })).toContain("older ones are missing");
  expect(renderRoadmap({ ...r, truncated: false }, { writes: false })).not.toContain("older ones are missing");
});

test("the rail hides the Board when the sources are empty, keeps it otherwise or while unknown", () => {
  const labels = (sources?: string[]) => navLinks({ here: "console", token: TOKEN, current: "config", sources }).map((l: { label: string }) => l.label);
  expect(labels([])).toEqual(["Shift", "Morning report", "Chief board", "Health", "Tool health", "Agent setup", "Configure", "Workflow", "Cost", "Docs"]);
  expect(labels(["github"])).toContain("Board");
  expect(labels(["jira"])).toContain("Board");
  expect(labels(undefined)).toContain("Board");
});

test("GitHub issues map to the roadmap: state and labels to columns, milestone to version, theme- label to theme, #number ids", () => {
  const r = readRoadmap({ mirrorDir: "", github: ISSUES, workers: { state: "absent" } });
  expect(r.state).toBe("ok");
  expect(r.source).toBe("github");
  expect(r.versions.map((v) => v.n)).toEqual(["v1", "v2", "(no milestone)"]);
  const by = Object.fromEntries(r.tickets.map((t) => [t.k, t]));
  expect([by[11].b, by[12].b, by[13].b, by[14].b]).toEqual(["todo", "prog", "done", "wont"]);
  expect(by[12].id).toBe("#12");
  expect(r.versions[by[12].v].n).toBe("v1");
  expect(r.versions[by[14].v].n).toBe("(no milestone)");
  expect(r.themes[by[12].theme]).toBe("search");
});

test("GitHub cards render read-only, with their #number, and the page says so", () => {
  const r = { ...readRoadmap({ mirrorDir: "", github: ISSUES, workers: { state: "absent" } }), sync: [] };
  const html = renderKanban(r, { hideDone: false, writes: true });
  expect(html).toContain("#12");
  expect(html).toContain("read-only");
  expect(html).not.toContain("draggable");
  expect(html).not.toContain("HIMMEL-12");
});

test("GET /api/sources and /api/roadmap: a GitHub-issues project gets cards from gh, and no Jira CLI call is made", async () => {
  const s = scratch();
  const { srv, get } = serve({ ...s.env, TRACKER: "github" }, s.d);
  const url = `http://127.0.0.1:${srv.port}/api/sources`;
  expect((await fetch(url)).status).toBe(401);
  expect(await get("/api/sources")).toEqual({ sources: ["github"] });
  const r = await get("/api/roadmap");
  expect(r.state).toBe("ok");
  expect(r.source).toBe("github");
  expect(r.tickets.map((t: { id: string }) => t.id)).toEqual(["#11", "#12", "#13", "#14"]);
  expect(s.ghCalls().some((c) => c.startsWith("issue list"))).toBe(true);
  expect(s.jiraCalls()).toBe(false);
});

test("GET /api/roadmap: with gh unauthenticated there is no source and no board", async () => {
  const s = scratch({ ghAuth: false });
  const { get } = serve({ ...s.env, TRACKER: "github" }, s.d);
  expect(await get("/api/sources")).toEqual({ sources: [] });
  const r = await get("/api/roadmap");
  expect(r.state).toBe("absent");
  expect(r.tickets).toEqual([]);
  expect(s.ghCalls().some((c) => c.startsWith("issue list"))).toBe(false);
});

test("a project launched from another checkout keeps its own tracker: the checkout's .env neither picks the tracker nor the mirror", async () => {
  const s = scratch({ mirror: true });
  const checkout = join(s.d, "checkout"), project = join(s.d, "project"), store = join(s.d, "store");
  for (const p of [checkout, project, store]) mkdirSync(p);
  writeFileSync(join(checkout, ".env"), "TRACKER=jira\nJIRA_PROJECT_KEY=OTHER\n"); // the himmel checkout's, not this project's
  execFileSync("git", ["-C", project, "init", "-q"]);
  execFileSync("git", ["-C", project, "config", "himmel.tracker", "local"]);
  writeFileSync(join(store, "LOCAL-1.md"), '---\nid: LOCAL-1\ntitle: "x"\ntype: Task\nstatus: To Do\nfix_version:\nepic:\ncreated: 2026-10-01T00:00:00Z\nlinks:\n---\n\n## Log\n');
  const env = { ...s.env, TRACKER_STORE: store };
  const srv = startServer({ onIdle: () => {}, port: 0, token: TOKEN, root: checkout, projectRoot: project, env, legsScript: join(checkout, "no-workers.sh") });
  cleanups.push(() => srv.stop());
  const base = `http://127.0.0.1:${srv.port}`;
  const get = async (p: string) => (await fetch(base + p, { headers: { "X-Himmel-Token": TOKEN } })).json();
  expect((await get("/api/sources")).sources[0]).toBe("local");
  expect((await get("/api/roadmap")).source).toBe("local");
  const drop = await fetch(`${base}/api/roadmap/write`, { method: "POST", headers: { "content-type": "application/json", origin: base, "x-himmel-token": TOKEN }, body: JSON.stringify({ key: "HIMMEL-1", status: "rev" }) });
  expect(drop.status).toBe(403); // a local project never writes Jira
  expect(s.jiraCalls()).toBe(false);
});

test("GET /api/board: on a GitHub board or a populated local store the Jira-backed drift and chain reads are absent, whatever names their inputs", async () => {
  for (const tracker of ["github", "local"]) {
    const s = scratch({ mirror: true });
    const store = join(s.d, "store");
    mkdirSync(store);
    writeFileSync(join(store, "LOCAL-1.md"), '---\nid: LOCAL-1\ntitle: "x"\ntype: Task\nstatus: To Do\nfix_version:\nepic:\ncreated: 2026-10-01T00:00:00Z\nlinks:\n---\n\n## Log\n');
    const drift = join(s.d, "focus-drift.txt"), registry = join(s.d, "registry.json");
    writeFileSync(drift, "VERSION-DRIFT HIMMEL-1 says x | writer=release-manager | fix=jira release request v1\nsdrift=1:abc\n");
    writeFileSync(registry, JSON.stringify({ schema: "himmel.chain-registry/1", chains: [{ id: "c", goal: "g", members: ["HIMMEL-1"] }] }));
    const { get } = serve({ ...s.env, TRACKER: tracker, TRACKER_STORE: store, HIMMEL_FOCUS_DRIFT: drift, HIMMEL_CHAIN_REGISTRY: registry }, s.d);
    expect((await get("/api/sources")).sources[0]).toBe(tracker); // the active tracker really is this one
    const r = await get("/api/board");
    expect(r.drift.state).toBe("absent");
    expect(r.drift.reason).toContain("not Jira");
    expect(r.chains.state).toBe("absent");
    expect(r.chains.reason).toContain("not Jira");
  }
});

const zedTicket = '---\nkey: "ZED-1"\nstatus: "To Do"\nstatusCategory: "To Do"\nlabels: []\nfixVersions: ["v1.1.3"]\nupdated: "2026-10-01T00:00:00.000+0000"\nresolution: null\n---\n\n# ZED-1: x\n';
test("8857: JIRA_PROJECT_KEY=ZED with a ZED-1.md mirror lists jira, in an explicit mirror dir and under the mirror root", async () => {
  const s = scratch();
  writeFileSync(join(s.env.HIMMEL_JIRA_MIRROR, "ZED-1.md"), zedTicket);
  expect(await trackerSources({ ...s.env, JIRA_PROJECT_KEY: "ZED" }, "/")).toEqual(["jira"]);
  const s2 = scratch();
  mkdirSync(join(s2.d, ".himmel", "state", "jira-mirror", "ZED"), { recursive: true });
  writeFileSync(join(s2.d, ".himmel", "state", "jira-mirror", "ZED", "ZED-1.md"), zedTicket);
  const { HIMMEL_JIRA_MIRROR: _unused, ...noMirror } = s2.env;
  const { get } = serve({ ...noMirror, JIRA_PROJECT_KEY: "ZED" }, s2.d);
  expect(await get("/api/sources")).toEqual({ sources: ["jira"] });
});
