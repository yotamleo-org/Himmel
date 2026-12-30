// Promise: part=ticket names the running agents of a ticket with the run that streams them, or since when nobody is on it.
import { test, expect, afterEach } from "bun:test";
import { mkdirSync, mkdtempSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { DatabaseSync } from "node:sqlite";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { startServer } from "../server";
import type { TicketMore } from "../status-types";
// @ts-ignore the fixture is plain ESM
import { seedSources, seedStatusDb } from "../../state/tests/status-fixture.mjs";
import { BUILD_RUN, IDLE_END, seedAgents } from "./status-agents-seed";

const TOKEN = "t".repeat(64);
const undo: (() => void)[] = [];
afterEach(() => { while (undo.length) undo.pop()!(); });

function boot(built: boolean, broken = "") {
  const dir = mkdtempSync(join(realpathSync(tmpdir()), "status-agents-"));
  undo.push(() => rmSync(dir, { recursive: true, force: true }));
  const db = seedStatusDb(dir, {}), src = seedSources(dir), dist = join(dir, "dist");
  seedAgents(src.store);
  if (broken) { const t3 = new DatabaseSync(src.store); t3.exec(broken); t3.close(); }
  mkdirSync(join(dir, "handover"));
  mkdirSync(dist);
  if (built) writeFileSync(join(dist, "embed.js"), "");
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, aguiDist: dist, env: {
    PATH: process.env.PATH, HANDOVER_DIR: join(dir, "handover"), CONFIG_UI_IDLE_MS: "60000", CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-himmelctl.js"),
    HIMMEL_SECRETS_KEYRING: "off", HIMMEL_CONFIG_DIR: join(dir, "conf"), HIMMEL_FLEET_T3_DB_TTL_MS: "0", ...db.env, ...src.env,
  } });
  undo.push(() => s.stop());
  return async (key: string) => (await (await fetch(`http://127.0.0.1:${s.port}/api/status?part=ticket&t=${key}`, { headers: { "x-himmel-token": TOKEN } })).json()) as TicketMore;
}

test("a running session comes with its run, an ended one with its end", async () => {
  const ask = boot(true);
  const running = (await ask("PROJ-11")).agents!;
  expect(running.running.map((a) => [a.threadId, a.kind, a.model, a.run])).toEqual([["t-build", "build", "model-a", BUILD_RUN]]);
  expect((await ask("PROJ-3")).agents).toEqual({ running: [], since: Date.parse(IDLE_END) });
  expect((await ask("PROJ-4")).agents).toEqual({ running: [], since: null });
});

test("without the stream bundle the answer carries no agents, so the page shows no block", async () => {
  expect((await boot(false)("PROJ-11")).agents).toBeUndefined();
});

test("run history that cannot be read is said to be unread, never empty", async () => {
  const ask = boot(true, "ALTER TABLE orchestration_v2_projection_runs DROP COLUMN completed_at");
  const agents = (await ask("PROJ-11")).agents!;
  expect([agents.unread, agents.running.map((a) => [a.threadId, a.run])]).toEqual([true, [["t-build", null]]]);
});
