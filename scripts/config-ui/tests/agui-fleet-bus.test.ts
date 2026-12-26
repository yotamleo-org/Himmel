// GET /api/agui/fleet and /api/agui/fleet-edges — bus edges and the per-row bus counts, built from the himmel-bus collector (busEvents).
import { test, expect, afterEach } from "bun:test";
import { existsSync, mkdtempSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { startServer } from "../server";
import { fleetFixture, FLEET } from "./agui-fleet-fixture";
import { busRoot, append } from "../../../marketplace/plugins/himmel-bus/lib/store.mjs";
import { register } from "../../../marketplace/plugins/himmel-bus/lib/identity.mjs";

const STUB = join(import.meta.dir, "stub-himmelctl.js");
const TOKEN = "t".repeat(64);
const cleanups: (() => void)[] = [];
afterEach(() => { while (cleanups.length) cleanups.pop()!(); });

async function boot(seed: boolean) {
  const dir = mkdtempSync(join(realpathSync(tmpdir()), "agui-fleet-bus-"));
  const fx = fleetFixture(dir);
  const state = join(dir, "state");
  let root = "";
  if (seed) {
    root = await busRoot({ stateHome: state });
    await register(root, FLEET.console.name, { role: "chief" });
    await register(root, FLEET.worker.name, { role: "consult", chief: FLEET.console.name });
    const t = Date.now() - 60_000;
    const rec = (o: Record<string, unknown>) => ({ t, b: "x", c: 0, ...o });
    await append(root, FLEET.worker.name, rec({ i: "M1", f: FLEET.console.name, r: FLEET.worker.name, c: 1, b: "GO 1 abc", t: t + 1 }));
    await append(root, FLEET.worker.name, rec({ i: "M2", f: FLEET.console.name, r: FLEET.worker.name, b: "just words", t: t + 2 }));
    await append(root, FLEET.console.name, rec({ i: "M3", f: FLEET.worker.name, r: FLEET.console.name, b: "READY 1 abc GREEN", t: t + 3 }));
  }
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, env: { PATH: process.env.PATH, CONFIG_UI_HIMMELCTL: STUB, CONFIG_UI_IDLE_MS: "60000", ...fx.env, XDG_STATE_HOME: state } });
  cleanups.push(() => { s.stop(); rmSync(dir, { recursive: true, force: true }); });
  return { ...s, root, dir };
}
const read = async (port: number, path: string) => (await fetch(`http://127.0.0.1:${port}${path}`, { headers: { "X-Himmel-Token": TOKEN } })).json();
const fleet = async (port: number) => ({ ...(await read(port, "/api/agui/fleet")), ...(await read(port, "/api/agui/fleet-edges")) });

test("edges count each from→to pair; rows carry unacked, undelivered and unbound", async () => {
  const { port } = await boot(true);
  const b = await fleet(port);
  const edge = (from: string, to: string) => b.edges.find((e: any) => e.from === from && e.to === to);
  expect(edge(FLEET.console.name, FLEET.worker.name)).toMatchObject({ n: 2, unacked: 1, kinds: { ruling: 1, data: 1 } });
  expect(edge(FLEET.worker.name, FLEET.console.name)).toMatchObject({ n: 1, unacked: 0, kinds: { report: 1 } });
  expect(typeof edge(FLEET.console.name, FLEET.worker.name).lastAt).toBe("number");
  const by = Object.fromEntries(b.sessions.map((s: any) => [s.name, s]));
  expect(by[FLEET.worker.name].bus).toEqual({ unacked: 1, undelivered: 2, unbound: true });
  expect(by[FLEET.console.name].bus).toEqual({ unacked: 0, undelivered: 1, unbound: true });
  expect(by[FLEET.idle.name].bus).toEqual({ unacked: 0, undelivered: 0, unbound: false });
  expect(JSON.stringify(b.edges)).not.toMatch(/GO 1|just words|READY|summary/);
});

test("an ack from the recipient clears the unacked count", async () => {
  const { port, root } = await boot(true);
  writeFileSync(join(root, "ack", `${FLEET.worker.name}.jsonl`), JSON.stringify({ i: "M1", re: "Z", t: Date.now() }) + "\n");
  const b = await fleet(port);
  expect(b.edges.find((e: any) => e.from === FLEET.console.name).unacked).toBe(0);
  expect(b.sessions.find((s: any) => s.name === FLEET.worker.name).bus.unacked).toBe(0);
  expect(b.sessions.find((s: any) => s.name === FLEET.worker.name).bus.undelivered).toBe(1);
});

test("no bus store: no edges and zero counts, and nothing is created", async () => {
  const { port, dir } = await boot(false);
  const b = await fleet(port);
  expect(b.edges).toEqual([]);
  expect(b.sessions.every((s: any) => s.bus.unacked === 0 && s.bus.undelivered === 0 && s.bus.unbound === false)).toBe(true);
  expect(existsSync(join(dir, "state", "himmel"))).toBe(false);
});

test("an unanswered ruling past its expiry no longer counts as pending", async () => {
  const { port, root } = await boot(true);
  const old = Date.now() - 3 * 24 * 3600_000;
  await append(root, FLEET.idle.name, { t: old, b: "x", c: 1, i: "OLD", f: FLEET.console.name, r: FLEET.idle.name });
  const b = await fleet(port);
  expect(b.sessions.find((s: any) => s.name === FLEET.idle.name).bus).toMatchObject({ unacked: 0, undelivered: 0 });
});
