// scripts/telegram/phi-egress-guard.test.ts
import { afterEach, beforeEach, expect, mock, test } from "bun:test";
import { mkdtempSync, writeFileSync, rmSync, mkdirSync } from "node:fs";
import * as realFs from "node:fs";

const realFsSnapshot = { ...realFs };
import { tmpdir } from "node:os";
import { join } from "node:path";
import { checkPhiEgressGuards } from "./phi-egress-guard";

let cfg: string, work: string;
beforeEach(() => {
  cfg = mkdtempSync(join(tmpdir(), "glmcfg-"));
  work = mkdtempSync(join(tmpdir(), "glmwork-"));
});
afterEach(() => { for (const d of [cfg, work]) rmSync(d, { recursive: true, force: true }); });

test("clean cwd passes", () => {
  expect(checkPhiEgressGuards(work, cfg)).toEqual({ ok: true });
});

test(".salus marker refuses", () => {
  writeFileSync(join(work, ".salus"), "");
  const r = checkPhiEgressGuards(work, cfg);
  expect(r.ok).toBe(false);
  expect((r as any).reason).toMatch(/\.salus/);
});

test(".salus-profile-only marker refuses", () => {
  writeFileSync(join(work, ".salus-profile"), "");
  const r = checkPhiEgressGuards(work, cfg);
  expect(r.ok).toBe(false);
  expect((r as any).reason).toMatch(/\.salus-profile/);
});

test("phi-roots line refuses (no override exists)", () => {
  writeFileSync(join(cfg, "phi-roots"), work + "\n");
  expect(checkPhiEgressGuards(work, cfg).ok).toBe(false);
});

test("phi-roots trailing slash still blocks descendant", () => {
  mkdirSync(join(work, "sub"));
  writeFileSync(join(cfg, "phi-roots"), work + "/\n");
  expect(checkPhiEgressGuards(join(work, "sub"), cfg).ok).toBe(false);
});

test("denylist CRLF line refuses; blank CRLF line does not over-refuse", () => {
  writeFileSync(join(cfg, "egress-denylist"), work + "\r\n\r\n");
  expect(checkPhiEgressGuards(work, cfg).ok).toBe(false);
  const other = mkdtempSync(join(tmpdir(), "glmother-"));
  expect(checkPhiEgressGuards(other, cfg).ok).toBe(true);
  rmSync(other, { recursive: true, force: true });
});

test("guard file no trailing newline still blocks final line", () => {
  writeFileSync(join(cfg, "phi-roots"), work);
  expect(checkPhiEgressGuards(work, cfg).ok).toBe(false);
});

test("guard config as DIRECTORY fails closed", () => {
  mkdirSync(join(cfg, "phi-roots"));
  const r = checkPhiEgressGuards(work, cfg);
  expect(r.ok).toBe(false);
  expect((r as any).reason).toMatch(/failing closed/);
});

test("sibling prefix does not false-positive", () => {
  writeFileSync(join(cfg, "egress-denylist"), work + "-sibling\n");
  expect(checkPhiEgressGuards(work, cfg).ok).toBe(true);
});

test("guard config read THROW fails closed (catch branch — e.g. permission-denied)", () => {
  const listFile = join(cfg, "phi-roots");
  writeFileSync(listFile, work + "\n");
  mock.module("node:fs", () => ({
    ...realFsSnapshot,
    readFileSync: (p: any, ...rest: any[]) => {
      if (typeof p === "string" && p === listFile) throw new Error("EACCES: permission denied");
      return realFsSnapshot.readFileSync(p, ...rest);
    },
  }));
  try {
    const r = checkPhiEgressGuards(work, cfg);
    expect(r.ok).toBe(false);
    expect((r as any).reason).toMatch(/failing closed/);
  } finally {
    mock.restore();
  }
});

test(".salus stat THROW fails closed, not open (#850 — e.g. permission-denied)", () => {
  const salus = join(work, ".salus");
  mock.module("node:fs", () => ({
    ...realFsSnapshot,
    statSync: (p: any, ...rest: any[]) => {
      if (typeof p === "string" && p === salus) {
        const err: NodeJS.ErrnoException = new Error("EACCES: permission denied");
        err.code = "EACCES";
        throw err;
      }
      return realFsSnapshot.statSync(p, ...rest);
    },
  }));
  try {
    const r = checkPhiEgressGuards(work, cfg);
    expect(r.ok).toBe(false);
    expect((r as any).reason).toMatch(/failing closed/);
  } finally {
    mock.restore();
  }
});
