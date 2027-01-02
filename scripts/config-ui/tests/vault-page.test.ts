// Promise: the page for the vault lists only folders of the home folder, says what Save will change before the click, and Save runs only the vault command.
import { test, expect, afterEach } from "bun:test";
import { mkdirSync, mkdtempSync, realpathSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { startServer } from "../server";
import { VAULT_STEPS } from "../vault-steps";
// @ts-ignore plain browser ES module, no types
import { lunaArgs, lunaChanges, lunaChoice, lunaGroup, lunaInput, lunaPower } from "../public/luna.js";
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
  expect((await get("~", undefined, "POST")).status).toBe(405);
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
const body = (data: object, c: object, id: string) => lunaGroup(data, c).items.find((i: { id: string }) => i.id === id).body as string;
const argv = (data: object, c: object) => VAULT_STEPS[0].argv(lunaArgs(data, c));

test("without a vault the page suggests one, shows its structure and two projects, and has one button that makes it", () => {
  const data = page([]), c = lunaChoice(data), items = lunaGroup(data, c).items;
  expect(c.place).toBe("new");
  expect(body(data, c, "luna")).toContain("Make the vault and switch Luna on");
  expect(body(data, c, "luna")).toContain("Nothing is made before you click.");
  expect(items.filter((i: { state: string }) => i.state !== "soon").map((i: { state: string }) => i.state)).toEqual(["off", "vault", "vault", "vault", "vault"]);
  for (const folder of ["00-Inbox", "10-Projects", "30-Resources", "_Templates"]) expect(body(data, c, "luna")).toContain(folder);
  for (const one of ["game/", "website/"]) expect(body(data, c, "luna-projects")).toContain(one);
  expect(argv(data, c)).toEqual(["vault", "connect"]);
});

test("a vault that was found is picked, its own folders are offered and Himmel's is not", () => {
  const data = page([vault(`${HOME}/Notebook`)]), c = lunaInput({ name: "luna-read", value: "Work", checked: true }, lunaChoice(data));
  expect(lunaChanges(data, c).map(([what, , to]: string[]) => [what, to])).toEqual([["Vault", "~/Notebook"], ["Folders agents may read", "Work"], ["Session notes", "on"]]);
  expect(body(data, c, "luna")).toContain("Only in ~/Notebook/Himmel");
  expect(body(data, c, "luna")).not.toContain('value="Himmel"');
  expect(argv(data, c)).toEqual(["vault", "connect", `${HOME}/Notebook`, "--read", "Work"]);
});

test("a second project joins the vault and reads the first one only when that is chosen", () => {
  const data = page([vault(`${HOME}/Notes`, { made: true, home: `${HOME}/Notes`, projects: ["game"] })], "website"), c = lunaChoice(data);
  expect(body(data, c, "luna")).not.toContain("Make a vault");
  expect(argv(data, c)).toEqual(["vault", "connect", `${HOME}/Notes`]);
  expect(argv(data, lunaInput({ name: "luna-also", value: "game", checked: true }, c))).toEqual(["vault", "connect", `${HOME}/Notes`, "--also", "game"]);
});

test("a folder Himmel of the user's own asks for another name, and a folder not looked at yet cannot be saved", () => {
  const data = page([vault(`${HOME}/Notebook`, { taken: true })]), c = lunaChoice(data);
  expect(body(data, c, "luna")).toContain('id="luna-name"');
  expect(argv(data, { ...c, name: "Agents" })).toEqual(["vault", "connect", `${HOME}/Notebook`, "--name", "Agents"]);
  expect(lunaChanges(data, { ...c, place: "folder", dir: "/srv/x" })).toEqual([]);
});

test("the team sees session notes only when that is chosen, and names from the disk stay text", () => {
  const evil = "<img src=x onerror=alert(1)>";
  const data = page([vault(`${HOME}/Team`, { shared: true, home: `${HOME}/Notes/Himmel`, folders: [{ name: evil, path: `${HOME}/Team/x`, notes: 0, more: false }] })]), c = lunaChoice(data);
  expect(argv(data, c)).toEqual(["vault", "connect", `${HOME}/Team`, "--pull"]);
  expect(body(data, c, "luna-sessions")).toContain("~/Notes/Himmel/projects/game/sessions/");
  expect(argv(data, lunaInput({ name: "luna-team", value: "on" }, c))).toContain("--team");
  for (const i of lunaGroup(data, c).items) expect(i.body).not.toContain("<img");
});

const settled = () => new Promise((done) => setTimeout(done, 30));
function open(answers: { error?: string } = {}) {
  let connected: object | null = null;
  const sent: [string, unknown][] = [], painted: string[] = [];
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
  const ui = lunaPage({ get, post, paint: () => painted.push(ui.group()?.items[0].body ?? ""), every: 1 });
  return { ui, sent, last: () => painted.at(-1)!, press: (dataset: object) => ui.click({ dataset }) };
}

test("one click on Save previews and runs the step, and the page then shows what is connected", async () => {
  const { ui, sent, last, press } = open();
  await ui.load("game");
  expect(last()).toContain("Connect Notebook and switch Luna on");
  expect(press({ luna: "save" })).toBe(true);
  expect(press({ luna: "save" })).toBe(false);
  await settled();
  expect(sent.map(([path]) => path)).toEqual(["/api/step/preview", "/api/step/run"]);
  expect(sent[0][1]).toMatchObject({ project: "game", step: "vault.connect", args: { vault: `${HOME}/Notebook` } });
  expect(last()).toContain("<b>Saved.</b>");
  expect(ui.flip("luna-search", "off")).toBe(false);
  expect(ui.flip("luna", "off")).toBe(true);
  press({ luna: "save" });
  await settled();
  expect(sent[2][1]).toMatchObject({ step: "vault.disconnect", args: {} });
  expect(last()).toContain("Luna is off for game.");
  press({ luna: "save" });
  await settled();
  expect(sent[4][1]).toMatchObject({ step: "vault.connect" });
});

test("a step that fails says why and keeps what was picked", async () => {
  const { ui, last, press } = open({ error: "the folder is full" });
  await ui.load("game");
  ui.flip("luna-check", "on");
  press({ luna: "save" });
  await settled();
  expect(last()).toContain("Nothing was saved.");
  expect(last()).toContain("the folder is full");
  ui.flip("luna-sessions", "on");
  expect(last()).toContain("Weekly check");
});

test("a typed or chosen folder is looked at before it can be saved", async () => {
  const { ui, last, press } = open();
  await ui.load("game");
  ui.change({ name: "luna-place", value: "folder" });
  ui.change({ name: "", id: "luna-dir", value: `${HOME}/gone` });
  await settled();
  expect(last()).toContain("There is no such folder.");
  expect(last()).toContain("Choose the folder first.");
  press({ lunaDir: `${HOME}/Other` });
  await settled();
  expect(last()).toContain("Only in ~/Other/Himmel");
});

test("what is switched off keeps what was picked, and every topic that can be set shows an example", () => {
  const now = { vault: `${HOME}/Team`, folder: "", read: [], also: [], team: false, pull: true, sessions: true, weekly: false, search: false };
  const data = page([vault(`${HOME}/Team`, { shared: true, home: `${HOME}/Notes/Himmel` })], "game", now), c = { ...lunaChoice(data), read: ["Work"], weekly: true };
  const off = lunaPower(data, c, "luna", false);
  expect(off.place).toBe("none");
  expect(lunaChanges(data, off)).toEqual([["Vault", "~/Team", "none"]]);
  expect(lunaPower(data, off, "luna", true)).toEqual(c);
  const items = lunaGroup(data, c).items.filter((i: { state: string }) => i.state !== "soon");
  expect(items.map((i: { name: string; power?: string }) => [i.name, i.power])).toEqual([["Vault", "on"], ["Projects", undefined], ["Session notes", "on"], ["Search", undefined], ["Team notes", "on"], ["Weekly check", "on"]]);
  for (const i of items) for (const part of ['class="eg-talk"', "What it takes", "Leaves this computer"]) expect(i.body).toContain(part);
});
