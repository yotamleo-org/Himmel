// Promise: a save from the page that writes the wrong project, an unlisted name or nothing at all goes red here.
// Project settings: the page reads the real `himmelctl config list` of a project and saves through `config set` there.
import { test, expect, afterEach } from "bun:test";
import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { startServer } from "../server";
import { SettingsError, readChanges, type Page } from "../settings";
// @ts-ignore plain browser ES module, no types
import { changesOf, newUi, renderSettings, undoOf } from "../public/settings.js";

const TOKEN = "t".repeat(64);
const cleanups: (() => void)[] = [];
afterEach(() => { while (cleanups.length) cleanups.pop()!(); });

function boot(origin = "https://github.com/someone/game.git", opts: Record<string, unknown> = {}) {
  const dir = mkdtempSync(join(tmpdir(), "settings-save-"));
  const home = join(dir, "home"), game = join(dir, "game");
  mkdirSync(home);
  execFileSync("git", ["init", "-q", game]);
  execFileSync("git", ["-C", game, "remote", "add", "origin", origin]);
  const env = { PATH: process.env.PATH, CONFIG_UI_IDLE_MS: "60000", HOME: home, HIMMEL_LUNA_CONFIG_PATH: join(home, ".himmel", "config.json"), HIMMEL_POLICY_FOLLOWS_HOME: "1", HIMMEL_SECRETS_KEYRING: "off" };
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, root: resolve(import.meta.dir, "../../.."), projectRoot: game, ...opts,
    env });
  cleanups.push(() => { s.stop(); rmSync(dir, { recursive: true, force: true }); });
  const base = `http://127.0.0.1:${s.port}`;
  const ask = async (init?: RequestInit) => {
    const r = await fetch(base + "/api/settings", { ...init, headers: { "x-himmel-token": TOKEN, ...(init?.headers as Record<string, string>) } });
    return { status: r.status, j: (await r.json().catch(() => ({}))) as Record<string, any> };
  };
  const save = (body: unknown, from = base) => ask({ method: "POST", headers: { "content-type": "application/json", origin: from }, body: JSON.stringify(body) });
  const conf = () => { const f = join(game, ".himmel", "project.conf"); return existsSync(f) ? readFileSync(f, "utf8") : ""; };
  const history = async () => (await (await fetch(base + "/api/settings/history", { headers: { "x-himmel-token": TOKEN } })).json()).rows as Record<string, any>[];
  return { home, game, env, base, ask, save, conf, history };
}
const row = (j: Record<string, any>, path: string) => j.rows.find((r: any) => r.path === path);

test("the settings of a project come with their words and what holds while nobody chose", async () => {
  const h = boot();
  const first = (await h.ask()).j;
  expect(row(first, "commit.tracker").page.options.map((o: any) => o.label)).toEqual(["Jira", "GitHub issues", "A local list", "No tickets"]);
  expect(row(first, "commit.conventional").choice).toBeNull();
  expect(row(first, "commit.conventional").page.default).toBe("on");
  expect(row(first, "commit.ticketIdRequired").page.default).toBe("off");
});

test("the check on commands that destroy is shown, and the page cannot switch it off", async () => {
  const h = boot();
  const r = row((await h.ask()).j, "policy.destructive_check");
  expect([r.protected, r.choice, r.page.default]).toEqual([true, null, "on"]);
  expect((await h.save({ set: { "policy.destructive_check": "off" } })).j.error).toBe("this page does not offer that setting");
  const html = renderSettings({ project: "game", projects: ["game"], rows: [r] }, newUi());
  expect(html).toContain("Refused. It is changed only in your own terminal.");
  expect(html).not.toContain('data-setting="policy.destructive_check"');
});

test("Save writes the choices into that project, not into the computer's settings", async () => {
  const h = boot();
  const r = await h.save({ set: { "commit.conventional": "off", "commit.tracker": "github" } });
  expect(r.status).toBe(200);
  expect(r.j.results).toMatchObject([{ path: "commit.tracker", ok: true }, { path: "commit.conventional", ok: true }]);
  expect(row(r.j, "commit.tracker").choice).toBe("github");
  expect(row(r.j, "commit.ticketIdRequired").page.default).toBe("on");
  expect(row(r.j, "commit.conventional").choice).toBe("off");
  expect(h.conf()).toContain("TRACKER=github");
  expect(h.conf()).toContain("CONVENTIONAL_COMMITS=0");
  expect(existsSync(join(h.home, ".himmel", "himmel.conf"))).toBe(false);
});

test("a choice taken back is gone from the project", async () => {
  const h = boot();
  mkdirSync(join(h.game, ".himmel"));
  writeFileSync(join(h.game, ".himmel", "project.conf"), "CONVENTIONAL_COMMITS=0\n");
  const pulls = await h.save({ set: { "commit.conventional": "pull-requests" } });
  expect(row(pulls.j, "commit.conventional").choice).toBe("pull-requests");
  const undone = await h.save({ set: { "commit.conventional": null } });
  expect(row(undone.j, "commit.conventional").choice).toBeNull();
  expect(h.conf()).not.toContain("CONVENTIONAL_COMMITS");
});

test("a project that is not on GitHub is told why it cannot choose GitHub issues", async () => {
  const h = boot("https://example.invalid/game.git");
  const github = row((await h.ask()).j, "commit.tracker").page.options.find((o: any) => o.value === "github");
  expect(github.blocked).toContain("on GitHub");
});

test("a choice that cannot be saved does not hold up the other one", async () => {
  const h = boot("https://example.invalid/game.git");
  const r = await h.save({ set: { "commit.tracker": "github", "commit.conventional": "off" } });
  expect(r.j.results[0]).toMatchObject({ path: "commit.tracker", ok: false, error: expect.stringContaining("on GitHub") });
  expect(r.j.results[1]).toMatchObject({ path: "commit.conventional", ok: true });
  expect(h.conf()).not.toContain("TRACKER");
});

test("only names and values of the list are saved, only for a known project, and not for another page", async () => {
  const h = boot();
  expect((await h.save({ set: { "policy.ARMAUTOMERGE": "true" } })).status).toBe(400);
  expect((await h.save({ set: { "commit.conventional": "off", "commit.tracker": "--json" } })).status).toBe(400);
  expect((await h.save({ set: {} })).status).toBe(400);
  expect((await h.save({ project: "../other", set: { "commit.conventional": "off" } })).status).toBe(404);
  const body = JSON.stringify({ set: { "commit.conventional": "off" } });
  for (const headers of [{ origin: "https://example.invalid", "x-himmel-token": TOKEN }, { origin: h.base }]) {
    const r = await fetch(h.base + "/api/settings", { method: "POST", headers: { "content-type": "application/json", ...headers }, body });
    expect([401, 403]).toContain(r.status);
  }
  expect(h.conf()).toBe("");
});

test("a page that runs as a service saves only after the login", async () => {
  const h = boot(undefined, { noIdle: true });
  const r = await h.save({ set: { "commit.conventional": "off" } });
  expect([401, 403]).toContain(r.status);
  expect(h.conf()).toBe("");
});

test("a save stands in the history as a change from the page, and is put back in its own project", async () => {
  const h = boot();
  await h.save({ set: { "commit.conventional": "off" } });
  const [line] = await h.history();
  expect(line).toMatchObject({ path: "commit.conventional", layer: "project", project: realpathSync(h.game), source: "page", from: null, to: "0", title: "Conventional Commits", toLabel: "Off", canPutBack: true });
  const r = await h.save({ putBack: [line.id] });
  expect(r.j.results).toEqual([{ project: null, path: line.id, ok: true }]);
  expect(h.conf()).not.toContain("CONVENTIONAL_COMMITS");
  expect((await h.history()).map((l) => [l.from, l.to])).toEqual([["0", null], [null, "0"]]);
  expect((await h.save({ putBack: ["--json"] })).status).toBe(400);
});

test("one Save holds changes for all projects and for one, and each place knows what the other says", async () => {
  const h = boot();
  const all = { project: null, path: "commit.conventional", value: "off" }, one = { project: "game", path: "commit.conventional", value: "on" };
  const name = (await h.ask()).j.current;
  const r = await h.save({ project: "*", changes: [all, { ...one, project: name }, { project: name, path: "commit.tracker", value: "local" }] });
  expect(r.j.results.map((x: any) => [x.project, x.path, x.ok])).toEqual([[null, "commit.conventional", true], [name, "commit.tracker", true], [name, "commit.conventional", true]]);
  expect(r.j).toMatchObject({ project: null, own: { [name]: expect.arrayContaining(["commit.tracker", "commit.conventional"]) } });
  expect(row(r.j, "commit.conventional").choice).toBe("off");
  expect(row(r.j, "commit.tracker").choice).toBeNull();
  expect(readFileSync(join(h.home, ".himmel", "himmel.conf"), "utf8")).toContain("CONVENTIONAL_COMMITS=0");
  expect(h.conf()).toContain("CONVENTIONAL_COMMITS=1");
  const back = (await h.save({ project: name, changes: [{ ...one, project: name, value: null }] })).j;
  expect(row(back, "commit.conventional")).toMatchObject({ choice: "off", common: "off", perProject: true, layer: "himmel.conf" });
  expect(back.own[name]).not.toContain("commit.conventional");
  writeFileSync(join(h.game, ".himmel", "project.conf.local"), "CONVENTIONAL_COMMITS=1\n");
  expect((await h.ask()).j.own[name]).toContain("commit.conventional");
});

test("a Save with one change that is not offered writes none of them", async () => {
  const h = boot();
  const fine = { project: null, path: "commit.conventional", value: "off" };
  for (const wrong of [{ ...fine, path: "policy.ARMAUTOMERGE" }, { ...fine, value: "perhaps" }, { ...fine, project: 7 }, null]) expect((await h.save({ changes: [fine, wrong] })).status).toBe(400);
  expect((await h.save({ changes: [fine, { ...fine, project: "../other" }] })).status).toBe(404);
  expect((await h.save({ changes: [] })).status).toBe(400);
  expect(existsSync(join(h.home, ".himmel", "himmel.conf"))).toBe(false);
});

test("GitHub issues for the whole computer is put back from a project on GitHub", async () => {
  const h = boot();
  for (const value of ["github", "jira"]) execFileSync("node", [resolve(import.meta.dir, "../../himmelctl/bin.js"), "config", "set", "commit.tracker", value, "--layer", "computer"], { cwd: h.game, env: h.env });
  const [line] = await h.history();
  expect(line).toMatchObject({ layer: "computer", from: "github", to: "jira" });
  expect((await h.save({ putBack: [line.id] })).j.results).toEqual([{ project: null, path: line.id, ok: true }]);
  expect(readFileSync(join(h.home, ".himmel", "himmel.conf"), "utf8")).toContain("TRACKER=github");
});

test("a folder without git has no value of its own, and a change for it is not written for all projects", async () => {
  const h = boot();
  rmSync(join(h.game, ".git"), { recursive: true });
  const now = (await h.ask()).j;
  expect(row(now, "commit.conventional").perProject).toBe(false);
  const r = await h.save({ changes: [{ project: now.current, path: "commit.conventional", value: "off" }] });
  expect([r.status, r.j.error]).toEqual([400, expect.stringContaining("for all projects")]);
  expect(existsSync(join(h.home, ".himmel", "himmel.conf"))).toBe(false);
});

const big: Page = { path: "a.b", section: "S", item: "I", title: "Search?", options: [{ value: "off", label: "Off" }, { value: "local", label: "Here", ask: "Downloads about 3 GB." }] };
const folder: Page = { path: "a.c", section: "S", item: "I", title: "Folder", input: "folder" };

test("a choice with a question is saved only after the answer, a folder only as a whole path", () => {
  expect(() => readChanges({ set: { "a.b": "local" } }, "ctl", [big])).toThrow("Downloads about 3 GB.");
  expect(readChanges({ set: { "a.b": "local" }, yes: ["a.b"] }, "ctl", [big])[0].argv).toEqual(["node", "ctl", "config", "set", "a.b", "local", "--yes"]);
  expect(readChanges({ set: { "a.b": null } }, "ctl", [big])[0].argv).toEqual(["node", "ctl", "config", "reset", "a.b"]);
  expect(() => readChanges({ set: { "a.c": "Notes" } }, "ctl", [folder])).toThrow(SettingsError);
  expect(readChanges({ set: { "a.c": "/home/me/Notes" } }, "ctl", [folder])[0].value).toBe("/home/me/Notes");
});

const rows = [{ path: "a.b", layer: "default", protected: false, choice: null, page: { ...big, default: "off" } }, { path: "a.c", layer: "himmel.conf", protected: false, choice: "/a", page: folder }];

test("the page draws any setting of the list, and says what changed, what was saved and what not", () => {
  const model = { project: "game", projects: ["game"], rows };
  const ui = { ...newUi(), draft: { "a.b": "local", "a.c": "/a" } };
  expect(changesOf(rows, ui.draft).map((c: any) => c.value)).toEqual(["local"]);
  expect(renderSettings(model, ui)).toContain("1 change, not saved yet:");
  expect(renderSettings(model, newUi())).toContain("Nothing to save.");
  const titles = { "a.b": "Search", "a.c": "Folder" };
  const part = { ...newUi(), titles, results: [{ path: "a.b", ok: true }, { path: "a.c", ok: false, error: "no <b>room</b>" }] };
  expect(renderSettings(model, part)).toContain("Saved, except: Folder.");
  expect(renderSettings(model, part)).toContain("no &lt;b&gt;room&lt;/b&gt;");
  expect(renderSettings(model, { ...newUi(), titles, results: [{ path: "a.c", ok: false, error: "x" }] })).toContain("Nothing was saved.");
});

test("Undo brings back the own value, and does not write down one that came from elsewhere", () => {
  const ok = [{ path: "a.b", ok: true }, { path: "a.c", ok: true }];
  expect(undoOf(rows, [{ ...rows[0], layer: "project.conf" }, { ...rows[1], choice: "/b" }], ok)).toEqual({ "a.b": null, "a.c": "/a" });
  expect(undoOf(rows, [{ ...rows[1], layer: "project.conf", choice: "/b" }], [ok[1]])).toEqual({ "a.c": null });
});

for (const [start, pick, layer, tracker, must] of [["", "local", "default", null, null], ["TRACKER=jira\nTICKET_ID_REQUIRED=0\n", "none", "project.conf", "jira", "off"]]) {
  test(`Undo of the ticket system ${pick} also brings back whether a commit must name a ticket`, async () => {
    const h = boot();
    mkdirSync(join(h.game, ".himmel"));
    writeFileSync(join(h.game, ".himmel", "project.conf"), start);
    const before = [{ path: "commit.tracker", choice: tracker, layer }, { path: "commit.ticketIdRequired", choice: must, layer }];
    const saved = (await h.save({ set: { "commit.tracker": pick } })).j;
    expect(saved.results).toMatchObject([{ path: "commit.tracker", ok: true }]);
    const back = (await h.save({ set: undoOf(before, saved.rows, saved.results) })).j;
    expect(back.results.every((r: any) => r.ok)).toBe(true);
    for (const was of before) expect(row(back, was.path)).toMatchObject(was);
  });
}
