// Promise: the page for the vault lists only folders of the home folder, and Save runs only the vault command.
import { test, expect, afterEach } from "bun:test";
import { mkdirSync, mkdtempSync, realpathSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { startServer } from "../server";
import { VAULT_STEPS } from "../vault-steps";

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
  const get = (at: string, headers: Record<string, string> = { "X-Himmel-Token": TOKEN }, method = "GET") => fetch(`http://127.0.0.1:${s.port}/api/folders?at=${encodeURIComponent(at)}`, { headers, method });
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
