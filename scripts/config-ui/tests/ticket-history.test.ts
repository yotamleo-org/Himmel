// GET /api/status?part=history&t=<KEY>: the stage moves of one ticket, read through the Jira CLI (a stub here, nothing reaches Jira).
// Promise: a ticket's stage history is never shown as empty when it could not be read, and it is read for that ticket's own project only.
import { afterEach, expect, test } from "bun:test";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { startServer } from "../server";
import { jiraBin } from "../ticket-history";

const TOKEN = "t".repeat(64);
const undo: (() => void)[] = [];
afterEach(() => { while (undo.length) undo.pop()!(); });
function scratch() {
  const dir = mkdtempSync(join(tmpdir(), "ticket-history-"));
  undo.push(() => rmSync(dir, { recursive: true, force: true }));
  return dir;
}

function boot(extra: Record<string, string> = {}, copies = ["SHOP"]) {
  const dir = scratch(), home = join(dir, "home"), own = join(dir, "checkout"), log = join(dir, "jira.log");
  mkdirSync(own);
  for (const k of copies) mkdirSync(join(home, ".himmel", "state", "jira-mirror", k), { recursive: true });
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, root: own,
    env: { PATH: process.env.PATH, HOME: home, CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-himmelctl.js"), CONFIG_UI_JIRA_CLI: join(import.meta.dir, "stub-jira.js"), CONFIG_UI_IDLE_MS: "60000",
      JIRA_PROJECT_KEY: "SHOP", STUB_JIRA_LOG: log, ...extra } });
  undo.push(() => s.stop());
  return {
    get: (query: string, o: { token?: string; method?: string } = {}) => fetch(`http://127.0.0.1:${s.port}/api/status?part=history${query}`, { method: o.method ?? "GET", headers: { "x-himmel-token": o.token ?? TOKEN } }),
    calls: () => (existsSync(log) ? readFileSync(log, "utf8").split("\n").filter(Boolean).map((l) => JSON.parse(l)) : []) as { argv: string[]; project: string | null }[],
  };
}

test("the stage moves of a ticket come back oldest first, and no other change is among them", async () => {
  const b = boot(), r = await b.get("&t=SHOP-2");
  expect([r.status, await r.json()]).toEqual([200, { key: "SHOP-2", events: [
    { at: "2026-10-27T09:00:00.000+00:00", who: "Bot", from: "To Do", to: "In Progress" },
    { at: "2026-10-28T08:00:00.000+00:00", who: "Bot", from: "In Progress", to: "In Review" },
  ] }]);
  expect(b.calls()).toEqual([{ argv: ["history", "SHOP-2", "--json"], project: "SHOP" }]);
});

test("a ticket of another copied project is read as that project", async () => {
  const b = boot({}, ["SHOP", "ALPHA"]);
  expect((await b.get("&t=ALPHA-12")).status).toBe(200);
  expect(b.calls()).toEqual([{ argv: ["history", "ALPHA-12", "--json"], project: "ALPHA" }]);
});

test("a key of the wrong shape or of a project without a copy is refused and starts nothing", async () => {
  const b = boot();
  for (const q of ["", "&t=", "&t=SHOP", "&t=shop-2", "&t=SHOP-2%20--x", "&t=SHOP-2;ls", "&t=--json", "&t=OTHER-5"]) expect([q, (await b.get(q)).status]).toEqual([q, 400]);
  expect(b.calls()).toEqual([]);
});

test("a project whose tickets are not in Jira has no such history", async () => {
  const b = boot({ TRACKER: "github" });
  expect((await b.get("&t=SHOP-2")).status).toBe(403);
  expect(b.calls()).toEqual([]);
});

test("a failed read is an error, never an empty history, and a ticket that never moved has an empty one", async () => {
  const failing: Record<string, string>[] = [{ STUB_JIRA_FAIL: "1" }, ...["not json", "[{}]", '[{"created":"t"}]', '[{"created":"t","items":[null]}]', "[1]"].map((raw) => ({ STUB_JIRA_RAW: raw }))];
  for (const extra of failing) {
    const r = await boot(extra).get("&t=SHOP-2");
    expect([extra, r.status, await r.json()]).toEqual([extra, 502, { error: "history unavailable" }]);
  }
  expect(await (await boot({ STUB_JIRA_RAW: "[]" }).get("&t=SHOP-2")).json()).toEqual({ key: "SHOP-2", events: [] });
});

test("it needs the token and only reads", async () => {
  const b = boot();
  expect((await b.get("&t=SHOP-2", { token: "no" })).status).toBe(401);
  expect((await b.get("&t=SHOP-2", { method: "POST" })).status).toBe(405);
  expect(b.calls()).toEqual([]);
});

test("the first checkout with a built Jira command is used", () => {
  const dir = scratch(), at = (name: string) => join(dir, name, "scripts", "jira", "dist", "index.js");
  mkdirSync(dirname(at("main")), { recursive: true });
  writeFileSync(at("main"), "");
  expect(jiraBin({}, [join(dir, "copy"), join(dir, "main")])).toBe(at("main"));
  expect(jiraBin({}, [join(dir, "copy")])).toBe(at("copy"));
});
