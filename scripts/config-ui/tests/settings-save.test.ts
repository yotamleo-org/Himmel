// Promise: a save from the page that writes the wrong project, an unlisted name or nothing at all goes red here.
// Project settings: the page reads the real `himmelctl config list` of a project and saves through `config set` there.
import { test, expect, afterEach } from "bun:test";
import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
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
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, root: resolve(import.meta.dir, "../../.."), projectRoot: game, ...opts,
    env: { PATH: process.env.PATH, CONFIG_UI_IDLE_MS: "60000", HOME: home, HIMMEL_LUNA_CONFIG_PATH: join(home, ".himmel", "config.json"), HIMMEL_POLICY_FOLLOWS_HOME: "1", HIMMEL_SECRETS_KEYRING: "off" } });
  cleanups.push(() => { s.stop(); rmSync(dir, { recursive: true, force: true }); });
  const base = `http://127.0.0.1:${s.port}`;
  const ask = async (init?: RequestInit) => {
    const r = await fetch(base + "/api/settings", { ...init, headers: { "x-himmel-token": TOKEN, ...(init?.headers as Record<string, string>) } });
    return { status: r.status, j: (await r.json().catch(() => ({}))) as Record<string, any> };
  };
  const save = (body: unknown, from = base) => ask({ method: "POST", headers: { "content-type": "application/json", origin: from }, body: JSON.stringify(body) });
  const conf = () => { const f = join(game, ".himmel", "project.conf"); return existsSync(f) ? readFileSync(f, "utf8") : ""; };
  return { home, game, base, ask, save, conf };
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

test("Save writes the choices into that project, not into the computer's settings", async () => {
  const h = boot();
  const r = await h.save({ set: { "commit.conventional": "off", "commit.tracker": "github" } });
  expect(r.status).toBe(200);
  expect(r.j.results).toEqual([{ path: "commit.tracker", ok: true }, { path: "commit.conventional", ok: true }]);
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
  expect(r.j.results[0]).toEqual({ path: "commit.tracker", ok: false, error: expect.stringContaining("on GitHub") });
  expect(r.j.results[1]).toEqual({ path: "commit.conventional", ok: true });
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

test("a clip source and a form of one's own are saved in the vault and taken back", async () => {
  const h = boot();
  const vault = join(h.home, "vault"), file = (name: string) => join(vault, name);
  mkdirSync(vault);
  mkdirSync(join(h.home, ".himmel"), { recursive: true });
  writeFileSync(join(h.home, ".himmel", "himmel.conf"), `LUNA_VAULT_PATH=${vault}\n`);
  const form = "---\n# {{title}}\n{{link}}";
  const r = await h.save({ set: { "clips.x": "off", "clips.form.x": form } });
  expect(r.j.results).toEqual([{ path: "clips.x", ok: true }, { path: "clips.form.x", ok: true }]);
  expect(row(r.j, "clips.form.x").choice).toBe(form);
  expect(JSON.parse(readFileSync(file(".clip-settings.json"), "utf8"))).toEqual({ sources: { x: false } });
  const back = await h.save({ set: { "clips.x": null, "clips.form.x": null } });
  expect(back.j.results.every((x: any) => x.ok)).toBe(true);
  expect(row(back.j, "clips.x").choice).toBeNull();
  expect([existsSync(file(".clip-templates/x.md")), row(back.j, "clips.form.x").page.default.includes("{{sent}}")]).toEqual([false, true]);
  for (const word of ["--json", "-h"]) expect((await h.save({ set: { "clips.form.x": word } })).status).toBe(400);
});

test("a long text has a field with lines, and the list of changes does not print it", () => {
  const lines: Page = { path: "a.d", section: "S", item: "Form", title: "Form", input: "lines" };
  const own = [{ path: "a.d", layer: "vault", protected: false, choice: "one\ntwo", page: lines }];
  const model = { project: "game", projects: ["game"], rows: own };
  expect(renderSettings(model, newUi())).toContain("one\ntwo</textarea>");
  const changed = renderSettings(model, { ...newUi(), draft: { "a.d": "one\nthree" } });
  expect(changed).toContain("<div>changed</div>");
  const himmel = [{ ...own[0], choice: null, page: { ...lines, default: "as it comes" } }];
  expect(renderSettings({ ...model, rows: himmel }, newUi())).toContain("as it comes</textarea>");
  expect(renderSettings({ ...model, rows: himmel }, { ...newUi(), draft: { "a.d": null } })).toContain("Nothing to save.");
  expect(changed.split("one\nthree").length).toBe(2);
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
  expect(undoOf(rows, [{ ...rows[1], layer: "default", choice: null }], [ok[1]])).toEqual({ "a.c": "/a" });
});

for (const [start, pick, layer, tracker, must] of [["", "local", "default", null, null], ["TRACKER=jira\nTICKET_ID_REQUIRED=0\n", "none", "project.conf", "jira", "off"]]) {
  test(`Undo of the ticket system ${pick} also brings back whether a commit must name a ticket`, async () => {
    const h = boot();
    mkdirSync(join(h.game, ".himmel"));
    writeFileSync(join(h.game, ".himmel", "project.conf"), start);
    const before = [{ path: "commit.tracker", choice: tracker, layer }, { path: "commit.ticketIdRequired", choice: must, layer }];
    const saved = (await h.save({ set: { "commit.tracker": pick } })).j;
    expect(saved.results).toEqual([{ path: "commit.tracker", ok: true }]);
    const back = (await h.save({ set: undoOf(before, saved.rows, saved.results) })).j;
    expect(back.results.every((r: any) => r.ok)).toBe(true);
    for (const was of before) expect(row(back, was.path)).toMatchObject(was);
  });
}
