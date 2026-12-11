// Promise: the health page reads the periodic state-store rows from the registry, and a stale, failing or unreadable store shows as a CRITICAL or WARN finding instead of reading healthy.
import { test, expect } from "bun:test";
import { mkdtempSync, mkdirSync, writeFileSync, utimesSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { readStateHealth } from "../health-sources";

const repoRoot = resolve(import.meta.dir, "..", "..", "..");
const fixture = () => {
  const w = mkdtempSync(join(tmpdir(), "state-health-src-"));
  mkdirSync(join(w, "health")); mkdirSync(join(w, "st"));
  const env = { PATH: process.env.PATH, HOME: w, HIMMEL_STATE_HEALTH_ALLOW_DIR: w, HIMMEL_STATE_HEALTH_REGISTRY: join(w, "reg.tsv"), HIMMEL_STATE_HEALTH_DIR: join(w, "health") };
  return { w, env };
};

test("a fresh store lists its row and has no finding", async () => {
  const { w, env } = fixture();
  writeFileSync(join(w, "st", "fresh.json"), "{}");
  writeFileSync(env.HIMMEL_STATE_HEALTH_REGISTRY, `fresh\tactive\t600\t3600\t${join(w, "st", "fresh.json")}\tfresh\tw\t-\to\n`);
  expect(await readStateHealth(repoRoot, env)).toMatchObject({ state: "ok", rows: [{ id: "fresh", class: "active" }], findings: [] });
});

test("a store two hours old is a CRITICAL finding", async () => {
  const { w, env } = fixture();
  const f = join(w, "st", "old.json");
  writeFileSync(f, "{}"); const old = new Date(Date.now() - 7200_000); utimesSync(f, old, old);
  writeFileSync(env.HIMMEL_STATE_HEALTH_REGISTRY, `old\tactive\t600\t3600\t${f}\told\tw\t-\to\n`);
  const s = await readStateHealth(repoRoot, env);
  expect(s.findings).toEqual([{ severity: "CRITICAL", id: "old", reason: expect.stringContaining("stale") }]);
});

test("a failed writer record is a CRITICAL finding", async () => {
  const { w, env } = fixture();
  writeFileSync(join(w, "st", "x.json"), "{}");
  writeFileSync(env.HIMMEL_STATE_HEALTH_REGISTRY, `x\tactive\t600\t3600\t${join(w, "st", "x.json")}\tx\tw\t-\to\n`);
  writeFileSync(join(w, "health", "x.json"), '{"id":"x","last_rc":124,"last_ts":1,"last_ok_ts":1,"consecutive_skips":0,"note":""}\n');
  expect((await readStateHealth(repoRoot, env)).findings).toEqual([{ severity: "CRITICAL", id: "x", reason: "last_rc=124" }]);
});

test("no registry is absent, a refused registry is an error", async () => {
  const { w, env } = fixture();
  expect(await readStateHealth(repoRoot, env)).toMatchObject({ state: "absent" });
  writeFileSync(env.HIMMEL_STATE_HEALTH_REGISTRY, "x\tactive\t600\t3600\t-\t../x\tw\t-\to\n");
  expect(await readStateHealth(repoRoot, env)).toMatchObject({ state: "error", reason: "the state-health registry could not be read" });
});

test("the shipped registry is read", async () => {
  const { w, env } = fixture();
  const s = await readStateHealth(repoRoot, { ...env, HIMMEL_STATE_HEALTH_REGISTRY: "", HIMMEL_STATE_HEALTH_DIR: join(w, "health") });
  expect(s.state).toBe("ok");
  expect((s.rows as { id: string }[]).map((r) => r.id)).toContain("station_sync");
});
