import { afterEach, beforeEach, expect, test } from "bun:test";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { readCap } from "../fleet-cap";
import { renderFleetCap } from "../public/render.js";

let dir = "";
let env: Record<string, string | undefined> = {};

beforeEach(() => {
  dir = mkdtempSync(join(tmpdir(), "wt-limits-"));
  mkdirSync(join(dir, ".himmel"), { recursive: true });
  env = { HOME: dir };
});
afterEach(() => rmSync(dir, { recursive: true, force: true }));

const policy = (p: Record<string, unknown>) => writeFileSync(join(dir, ".himmel", "config.json"), JSON.stringify({ policy: p }));
const limits = (e = env) => (readCap(join(dir, ".env"), e).body as { worktree: Record<string, { value: number; default: number; source: string }> }).worktree;

test("worktree limits: nothing set reads the code defaults", () => {
  expect(limits()).toEqual({
    ceiling: { value: 100, default: 100, source: "default" },
    alarm: { value: 70, default: 70, source: "default" },
  });
});

test("worktree limits: the config value wins over the environment", () => {
  policy({ HIMMEL_WORKTREE_CEILING: 1000, HIMMEL_WORKTREE_ALARM: "700" });
  const w = limits({ ...env, HIMMEL_WORKTREE_CEILING: "5", HIMMEL_WORKTREE_ALARM: "5" });
  expect(w.ceiling).toEqual({ value: 1000, default: 100, source: "config.json" });
  expect(w.alarm).toEqual({ value: 700, default: 70, source: "config.json" });
});

test("worktree limits: the environment applies when the config is silent, and junk falls to the default", () => {
  policy({ HIMMEL_WORKTREE_ALARM: "lots" });
  const w = limits({ ...env, HIMMEL_WORKTREE_CEILING: "250", HIMMEL_WORKTREE_ALARM: "x" });
  expect(w.ceiling).toEqual({ value: 250, default: 100, source: "env" });
  expect(w.alarm).toEqual({ value: 70, default: 70, source: "default" });
});

test("worktree limits: the fleet cap card shows both limits read-only with their sources", () => {
  const worktree = { ceiling: { value: 1000, default: 100, source: "config.json" }, alarm: { value: 70, default: 70, source: "default" } };
  const card = { cap: 4, min: 1, max: 50, default: 4, source: "default", configFile: "/h/.himmel/config.json", envFile: "/h/.env", edit: "~/.himmel/config.json .policy.HIMMEL_FLEET_CAP", worktree };
  const html: string = renderFleetCap({ data: card, error: null });
  expect(html).toContain("HIMMEL_WORKTREE_CEILING");
  expect(html).toContain("HIMMEL_WORKTREE_ALARM");
  expect(html).toContain("now: 1000 · default: 100 · set in the machine settings");
  expect(html).toContain("now: 70 · default: 70 · not set");
  expect(html).not.toMatch(/<input(?![^>]*readonly)[^>]*data-wt/);
  const plain: string = renderFleetCap({ data: card, error: null }, true);
  expect(plain).toContain("1000");
  expect(renderFleetCap({ data: { ...card, worktree: undefined }, error: null })).toContain("HIMMEL_FLEET_CAP");
});

test("worktree limits: the card carries the live count, read by the helper every launch path refuses through", () => {
  const root = join(import.meta.dir, "..", "..", "..");
  const w = (readCap(join(root, ".env"), env).body as { worktree: { live?: number } }).worktree;
  const counted = Bun.spawnSync(["bash", join(root, "scripts", "lib", "worktree-ceiling.sh"), "count", "--primary", root], { env: { ...process.env, HOME: dir }, stdout: "pipe" });
  expect(w.live).toBe(Number(counted.stdout.toString().trim()));
  const worktree = { ceiling: { value: 1000, default: 100, source: "config.json" }, alarm: { value: 70, default: 70, source: "default" }, live: 155 };
  const card = { cap: 4, min: 1, max: 50, default: 4, source: "default", configFile: "/h/.himmel/config.json", envFile: "/h/.env", edit: "x", worktree };
  expect(renderFleetCap({ data: card, error: null })).toContain("live worktrees now: 155 of 1000");
  expect(renderFleetCap({ data: card, error: null }, true)).toContain("worktrees in use now: 155 of 1000");
});
