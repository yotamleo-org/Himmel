// Promise: the page for the vault lists only folders of the home folder, says what Save will change before the click, and Save runs only the vault command.
import { test, expect, afterEach } from "bun:test";
import { mkdirSync, mkdtempSync, realpathSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { startServer } from "../server";
import { VAULT_STEPS } from "../vault-steps";
// @ts-ignore plain browser ES module, no types
import { lunaArgs, lunaChanges, lunaChoice, lunaForAll, lunaInput, lunaItems, lunaPower, lunaWaits } from "../public/luna.js";
// @ts-ignore plain browser ES module, no types
import { lunaPage } from "../public/luna-page.js";

const TOKEN = "t".repeat(64);
const cleanups: (() => void)[] = [];
afterEach(() => { while (cleanups.length) cleanups.pop()!(); });

function boot() {
  const dir = realpathSync(mkdtempSync(join(tmpdir(), "vault-page-")));
  const home = join(dir, "home"), notes = join(home, "Documents", "Notebook");
  mkdirSync(join(notes, "Work"), { recursive: true });
  mkdirSync(join(home, ".hidden"));
  mkdirSync(join(dir, "outside"));
  symlinkSync(join(dir, "outside"), join(home, "way-out"));
  writeFileSync(join(notes, "one.md"), "one");
  writeFileSync(join(notes, "Work", "two.md"), "two");
  writeFileSync(join(notes, "picture.png"), "");
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, env: { PATH: process.env.PATH, CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-himmelctl.js"), CONFIG_UI_IDLE_MS: "60000", HOME: home } });
  cleanups.push(() => { s.stop(); rmSync(dir, { recursive: true, force: true }); });
  const signedIn: Record<string, string> = { "X-Himmel-Token": TOKEN };
  const get = (at: string, headers = signedIn, method = "GET") => fetch(`http://127.0.0.1:${s.port}/api/folders?at=${encodeURIComponent(at)}`, { headers, method });
  return { dir, home, get };
}

test("the folder chooser lists folders with their notes, one level at a time, and only in the home folder", async () => {
  const { dir, home, get } = boot();
  expect((await get("~", {})).status).toBe(401);
  expect((await get("~", undefined, "POST")).status).toBe(404);
  const top = await (await get("")).json();
  expect(top).toEqual({ at: home, up: null, folders: [{ name: "Documents", path: join(home, "Documents"), notes: 2, more: false }] });
  const next = await (await get("~/Documents")).json();
  expect(next).toEqual({ at: join(home, "Documents"), up: home, folders: [{ name: "Notebook", path: join(home, "Documents", "Notebook"), notes: 2, more: false }] });
  for (const at of [dir, "~/way-out", "~/../outside", "~/nothing-here"]) {
    const res = await get(at);
    expect(res.status).toBe(400);
    expect(Object.keys(await res.json())).toEqual(["error"]);
  }
});

test("Save turns the choices of the page into one command and refuses everything else", () => {
  const connect = VAULT_STEPS.find((s) => s.id === "vault.connect")!.argv;
  expect(connect({})).toEqual(["vault", "connect"]);
  expect(connect({ vault: "/srv/My notes", read: ["Work", "Cooking"], also: ["website"], bare: true, sessions: false, team: true, pull: true, weekly: true, search: true }))
    .toEqual(["vault", "connect", "/srv/My notes", "--read", "Work", "--read", "Cooking", "--also", "website", "--bare", "--no-sessions", "--team", "--pull", "--weekly-check", "--with-search"]);
  for (const bad of [{ vault: "--dry-run" }, { vault: "" }, { read: ["--name"] }, { read: "Work" }, { also: ["--bare"] }, { name: "a\nb" }, { team: "yes" }, { command: "rm" }]) {
    expect(connect(bad)).toHaveProperty("error");
  }
});

const HOME = "/srv/kim";
const vault = (path: string, more = {}) => ({ name: path.split("/").pop(), path, notes: 3, more: false, template: false, shared: false, made: false, taken: false, home: `${path}/Himmel`, projects: [], folders: [{ name: "Work", path: `${path}/Work`, notes: 2, more: false }, { name: "Himmel", path: `${path}/Himmel`, notes: 1, more: false }], ...more });
const page = (vaults: object[], project = "game", connected: object | null = null) => ({ project, home: HOME, connected, vaults });
type Item = { id: string; name: string; state: string; power: boolean | null; main: string; side: string; open?: boolean };
const items = (data: object, c: object): Item[] => lunaItems(data, c);
const text = (data: object, c: object, id: string) => { const i = items(data, c).find((x) => x.id === id)!; return i.main + i.side; };
const argv = (data: object, c: object) => VAULT_STEPS[0].argv(lunaArgs(data, c));
const on = (c: object) => lunaPower(c, "Vault", true);
const settled = () => new Promise((done) => setTimeout(done, 30));

test("without a vault the page suggests one, shows its structure and two projects, and has one button that switches Luna on", () => {
  const data = page([]), c = lunaChoice(data);
  expect(c.place).toBe("new");
  expect(items(data, c)[0]).toMatchObject({ name: "Vault", power: false, open: true });
  expect(text(data, c, "vault")).toContain('data-do="luna:on">Switch Luna on</button>');
  expect(text(data, c, "vault")).toContain("Nothing is made or changed before you click Save.");
  expect(items(data, c).slice(1).map((i) => i.state)).toEqual(["needs", "needs", "needs", "needs", "soon"]);
  expect(lunaWaits(data, c)).toBeNull();
  for (const folder of ["00-Inbox", "10-Projects", "30-Resources", "_Templates"]) expect(text(data, c, "vault")).toContain(folder);
  for (const one of ["game/", "website/"]) expect(text(data, on(c), "projects")).toContain(one);
  expect(argv(data, on(c))).toEqual(["vault", "connect"]);
  expect(lunaWaits(data, on(c))).toMatchObject({ title: "Luna", from: "Off", to: "~/Notes, new", ask: expect.stringContaining("New folder: ~/Notes.") });
});

test("a vault that was found is picked, its own folders are offered and Himmel's is not", () => {
  const data = page([vault(`${HOME}/Notebook`)]), c = lunaInput({ luna: "read", value: "Work", checked: true }, lunaChoice(data));
  expect(lunaChanges(data, c).map(([what, , to]: string[]) => [what, to])).toEqual([["Vault", "~/Notebook"], ["Folders agents may read", "Work"], ["Session notes", "on"]]);
  expect(text(data, c, "vault")).toContain("Only in ~/Notebook/Himmel");
  expect(text(data, c, "vault")).not.toContain('value="Himmel"');
  expect(argv(data, c)).toEqual(["vault", "connect", `${HOME}/Notebook`, "--read", "Work"]);
});

test("a second project joins the vault and reads the first one only when that is chosen", () => {
  const data = page([vault(`${HOME}/Notes`, { made: true, home: `${HOME}/Notes`, projects: ["game"] })], "website"), c = on(lunaChoice(data));
  expect(text(data, c, "vault")).not.toContain("Make a vault");
  expect(argv(data, c)).toEqual(["vault", "connect", `${HOME}/Notes`]);
  expect(argv(data, lunaInput({ luna: "also", value: "game", checked: true }, c))).toEqual(["vault", "connect", `${HOME}/Notes`, "--also", "game"]);
});

test("a folder Himmel of the user's own asks for another name, and a folder not looked at yet cannot be saved", () => {
  const data = page([vault(`${HOME}/Notebook`, { taken: true })]), c = on(lunaChoice(data));
  expect(text(data, c, "vault")).toContain('id="luna-name"');
  expect(argv(data, { ...c, name: "Agents" })).toEqual(["vault", "connect", `${HOME}/Notebook`, "--name", "Agents"]);
  expect(lunaWaits(data, { ...c, place: "folder", dir: "/srv/x" })).toBeNull();
});

test("the team sees session notes only when that is chosen, and names from the disk stay text", () => {
  const evil = "<img src=x onerror=alert(1)>";
  const data = page([vault(`${HOME}/Team`, { shared: true, pulls: true, home: `${HOME}/Notes/Himmel`, folders: [{ name: evil, path: `${HOME}/Team/x`, notes: 0, more: false }] })]), c = on(lunaChoice(data));
  expect(argv(data, c)).toEqual(["vault", "connect", `${HOME}/Team`, "--pull"]);
  expect(text(data, c, "session-notes")).toContain("~/Notes/Himmel/projects/game/sessions/");
  expect(argv(data, lunaInput({ luna: "team", value: "on" }, c))).toContain("--team");
  for (const i of items(data, c)) expect(i.main + i.side).not.toContain("<img src=x");
});

test("a vault that is only a part of a repository is never pulled", () => {
  const data = page([vault(`${HOME}/code/notes`, { shared: true, pulls: false, home: `${HOME}/Notes/Himmel` })]), c = on(lunaChoice(data));
  expect(argv(data, c)).toEqual(["vault", "connect", `${HOME}/code/notes`]);
  expect(items(data, c).map((i) => i.name)).not.toContain("Team notes");
});

test("with the weekly check the page names the folder its report lands in", () => {
  const data = page([vault(`${HOME}/Notes`, { made: true, home: `${HOME}/Notes`, projects: ["website"] })]), c = on(lunaChoice(data));
  expect(text(data, c, "vault")).toContain("Only in ~/Notes/10-Projects<");
  expect(text(data, { ...c, weekly: true }, "vault")).toContain("Only in ~/Notes<");
});

test("what is switched off keeps what was picked, and every thing that can be set shows an example", () => {
  const now = { vault: `${HOME}/Team`, folder: "", read: [], also: [], team: false, pull: true, sessions: true, weekly: false, search: false };
  const data = page([vault(`${HOME}/Team`, { shared: true, pulls: true, home: `${HOME}/Notes/Himmel` })], "game", now), c = { ...lunaChoice(data), read: ["Work"], weekly: true };
  const off = lunaPower(c, "Vault", false);
  expect(lunaChanges(data, off)).toEqual([["Vault", "~/Team", "Off"]]);
  expect(items(data, off)[0]).toMatchObject({ power: false, open: false });
  expect(lunaPower(off, "Vault", true)).toEqual(c);
  const set = items(data, c).filter((i) => i.state !== "soon");
  expect(set.map((i) => [i.name, i.power])).toEqual([["Vault", true], ["Projects", null], ["Session notes", true], ["Search", null], ["Team notes", true], ["Weekly check", true]]);
  for (const i of set) for (const part of ["show-talk", 'class="facts"', "Leaves this computer"]) expect(i.side).toContain(part);
});

test("for all projects the page leads to the vault of each one", () => {
  const [only] = lunaForAll(["game", "a&b"], (id: string, p: string) => `#${id}/${p}`);
  expect(only.main).toContain('href="#vault/game"');
  expect(only.main).toContain("a&amp;b");
});

function open(answers: { error?: string } = {}) {
  let connected: object | null = null;
  const sent: [string, unknown][] = [];
  const at = (path: string) => new URL(path, "http://x").searchParams.get("at");
  const get = async (path: string) => {
    if (path.startsWith("/api/step")) return { ok: true, j: { state: answers.error ? "failed" : "done", result: null, error: answers.error ?? null, lines: [] } };
    if (at(path) === `${HOME}/gone`) return { ok: false, j: { error: "There is no such folder." } };
    return { ok: true, j: page([vault(`${HOME}/Notebook`), ...(at(path) ? [vault(at(path)!)] : [])], "game", connected) };
  };
  const post = async (path: string, b: { args?: { vault: string } }) => {
    sent.push([path, b]);
    if (path.endsWith("/run") && !answers.error) connected = connected ? null : { vault: `${HOME}/Notebook`, folder: "", read: [], also: [], team: false, pull: false, sessions: true, weekly: false, search: false };
    return { ok: true, j: path.endsWith("/run") ? { runId: "r" } : { previewId: "p", plan: {} } };
  };
  const ui = lunaPage({ get, post, paint: () => {}, address: () => "", every: 1 });
  const put = (luna: string, value: string) => ui.change({ dataset: { luna }, value, checked: true });
  return { ui, sent, put, main: () => ui.items()[0].main + ui.items()[0].side };
}

test("Save previews and runs the step, and the page then shows what is connected", async () => {
  const { ui, sent } = open();
  await ui.load("game", ["game"]);
  expect(ui.changes()).toEqual([]);
  ui.act("on");
  expect(ui.changes()).toHaveLength(1);
  expect(await ui.save()).toBe("");
  expect(sent.map(([path]) => path)).toEqual(["/api/step/preview", "/api/step/run"]);
  expect(sent[0][1]).toMatchObject({ project: "game", step: "vault.connect", args: { vault: `${HOME}/Notebook` } });
  expect(ui.changes()).toEqual([]);
  expect(ui.items()[0].power).toBe(true);
  ui.flip("Vault", false);
  expect(await ui.save()).toBe("");
  expect(sent[2][1]).toMatchObject({ step: "vault.disconnect", args: {} });
  expect(ui.items()[0].power).toBe(false);
});

test("a step that fails says why and keeps what was picked", async () => {
  const { ui } = open({ error: "the folder is full" });
  await ui.load("game", ["game"]);
  ui.act("on");
  ui.flip("Weekly check", true);
  expect(await ui.save()).toBe("game: the folder is full");
  expect(ui.changes()[0].ask).toContain("Weekly check: on.");
});

test("Discard takes back what was picked, and Undo brings it back", async () => {
  const { ui } = open();
  await ui.load("game", ["game"]);
  ui.act("on");
  ui.discard("website");
  expect(ui.changes()).toHaveLength(1);
  ui.discard();
  expect(ui.changes()).toEqual([]);
  ui.again();
  expect(ui.changes()).toHaveLength(1);
});

test("a typed or chosen folder is looked at before it can be saved", async () => {
  const { ui, put, main } = open();
  await ui.load("game", ["game"]);
  put("place", "folder");
  put("dir", `${HOME}/gone`);
  await settled();
  expect(main()).toContain("There is no such folder.");
  expect(ui.changes()).toEqual([]);
  ui.act(`take=${HOME}/Other`);
  await settled();
  expect(main()).toContain("Only in ~/Other/Himmel");
  expect(ui.changes()).toHaveLength(1);
});

test("a pick that is not finished stays when the page is read again", async () => {
  const { ui, put, main } = open();
  await ui.load("game", ["game"]);
  const again = ui.load("game", ["game"]);
  put("place", "address");
  await again;
  expect(main()).toContain("Address, like");
  await ui.load("game", ["game"]);
  expect(main()).toContain("Address, like");
  expect(ui.changes()).toEqual([]);
});

test("a folder that was typed stays picked when Save fails", async () => {
  const { ui } = open({ error: "the folder is full" });
  await ui.load("game", ["game"]);
  ui.act(`take=${HOME}/Other`);
  await settled();
  expect(await ui.save()).toBe("game: the folder is full");
  expect(ui.changes()).toHaveLength(1);
  expect(ui.changes()[0].to).toBe("~/Other");
});

test("two projects with one folder name each keep their own pick", async () => {
  const { ui } = open();
  for (const name of ["game", "game.1a2b"]) { await ui.load(name, ["game", "game.1a2b"]); ui.act("on"); }
  expect(ui.changes().map((c: { project: string }) => c.project)).toEqual(["game", "game.1a2b"]);
  ui.discard("game.1a2b");
  expect(ui.changes().map((c: { project: string }) => c.project)).toEqual(["game"]);
});

test("a list of Obsidian that could not be read does not look like no vaults", () => {
  const none = page([]);
  expect(text(none, lunaChoice(none), "vault")).not.toContain("could not be read");
  expect(text({ ...none, unread: true }, lunaChoice(none), "vault")).toContain("Obsidian's list of vaults could not be read, so some may be missing here.");
});

test("settings that come from the vault are named, and Connect again makes them the user's own", () => {
  const now = { vault: `${HOME}/Team`, folder: "", read: [], also: [], team: true, pull: true, sessions: true, weekly: false, search: false };
  const data = (more: object) => page([vault(`${HOME}/Team`, { shared: true, pulls: true })], "game", { ...now, ...more });
  expect(text(data({}), lunaChoice(data({})), "vault")).not.toContain("come from the vault");
  const lent = data({ borrowed: true }), c = lunaChoice(lent);
  expect(text(lent, c, "vault")).toContain("These settings come from the vault, your own record is missing. Connect again to make them yours.");
  expect(lunaWaits(lent, c)).toBeNull();
  expect(lunaWaits(lent, { ...c, again: true })).toMatchObject({ to: "Settings: Yours." });
  expect(argv(lent, { ...c, again: true })).toEqual(["vault", "connect", `${HOME}/Team`, "--team", "--pull"]);
  expect(lunaChanges(lent, { ...c, again: true, place: "new" })[0][0]).toBe("Vault");
});
