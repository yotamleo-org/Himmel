import { expect, test } from "bun:test";
import { existsSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { breakerTrips, nextBackoff, nextFailCount, resolveMaxFails, formatPidfile, parsePidfile, killBridge, IMMEDIATE_MS, MAX_FAILS } from "./supervisor";
test("breaker trips after N immediate crashes; resets implied by caller", () => {
  expect(breakerTrips(3, 3)).toBe(true);
  expect(breakerTrips(2, 3)).toBe(false);
});
test("backoff grows with consecutive failures and is bounded", () => {
  expect(nextBackoff(0)).toBeLessThan(nextBackoff(3));
  expect(nextBackoff(100)).toBeLessThanOrEqual(60000);
});
test("pidfile round-trips supervisor + poller pids", () => {
  expect(parsePidfile(formatPidfile({ supervisor: 100, poller: 200 }))).toEqual({ supervisor: 100, poller: 200 });
  expect(parsePidfile(formatPidfile({ supervisor: 100, poller: null }))).toEqual({ supervisor: 100, poller: null });
});
test("parsePidfile rejects garbage / missing supervisor pid", () => {
  expect(parsePidfile("not json")).toBeNull();
  expect(parsePidfile(JSON.stringify({ poller: 5 }))).toBeNull();
  expect(parsePidfile(JSON.stringify({ supervisor: "x" }))).toBeNull();
});
test("parsePidfile rejects non-positive / non-integer pids (no process-group kill)", () => {
  expect(parsePidfile(JSON.stringify({ supervisor: -1 }))).toBeNull();
  expect(parsePidfile(JSON.stringify({ supervisor: 0 }))).toBeNull();
  expect(parsePidfile(JSON.stringify({ supervisor: 3.5 }))).toBeNull();
  expect(parsePidfile(JSON.stringify({ supervisor: 100, poller: -2 }))).toEqual({ supervisor: 100, poller: null });
});

function withBridgeRoot(fn: (root: string) => void): void {
  const prev = process.env.BRIDGE_ROOT;
  const root = mkdtempSync(join(tmpdir(), "sup-kill-"));
  process.env.BRIDGE_ROOT = root;
  try { fn(root); }
  finally {
    if (prev === undefined) delete process.env.BRIDGE_ROOT; else process.env.BRIDGE_ROOT = prev;
    rmSync(root, { recursive: true, force: true });
  }
}
const errWithCode = (code: string) => Object.assign(new Error(code), { code });

test("killBridge: non-ESRCH signal failure → rc 2 + pidfile KEPT (retry can still find the bridge)", () => {
  withBridgeRoot((root) => {
    const pidfile = join(root, "supervisor.pid");
    writeFileSync(pidfile, formatPidfile({ supervisor: 100, poller: 200 }), "utf8");
    expect(killBridge(() => { throw errWithCode("EPERM"); })).toBe(2);
    expect(existsSync(pidfile)).toBe(true);
  });
});

test("killBridge: ESRCH (already gone) → rc 0 + pidfile cleared", () => {
  withBridgeRoot((root) => {
    const pidfile = join(root, "supervisor.pid");
    writeFileSync(pidfile, formatPidfile({ supervisor: 100, poller: 200 }), "utf8");
    expect(killBridge(() => { throw errWithCode("ESRCH"); })).toBe(0);
    expect(existsSync(pidfile)).toBe(false);
  });
});

test("killBridge: supervisor kill OK, poller kill EPERM → rc 2 + pidfile KEPT", () => {
  withBridgeRoot((root) => {
    const pidfile = join(root, "supervisor.pid");
    writeFileSync(pidfile, formatPidfile({ supervisor: 100, poller: 200 }), "utf8");
    let callCount = 0;
    expect(killBridge((pid) => {
      callCount++;
      if (callCount === 2) throw errWithCode("EPERM");
    })).toBe(2);
    expect(callCount).toBe(2);
    expect(existsSync(pidfile)).toBe(true);
  });
});

test("an intentional /restart of a HEALTHY poller never walks toward the breaker", () => {
  const MAX = 5;
  let fails = 0;
  for (let i = 0; i < MAX * 4; i++) {
    fails = nextFailCount(fails, IMMEDIATE_MS * 12);
    expect(fails).toBe(0);
    expect(breakerTrips(fails, MAX)).toBe(false);
  }
  fails = 0;
  for (let i = 0; i < MAX; i++) fails = nextFailCount(fails, 10);
  expect(breakerTrips(fails, MAX)).toBe(true);
  fails = nextFailCount(fails, IMMEDIATE_MS);
  expect(fails).toBe(0);
  expect(breakerTrips(fails, MAX)).toBe(false);
});

test("resolveMaxFails rejects values that would DISABLE or hair-trigger the breaker", () => {
  for (const bad of ["", "   ", "garbage", "NaN", "1.5", "-1", "0", "1e999", "9007199254740993", "1e300"]) {
    expect(resolveMaxFails(bad)).toBe(5);
    expect(Number.isInteger(resolveMaxFails(bad))).toBe(true);
  }
  expect(resolveMaxFails("")).toBe(5);
  expect(Number.isSafeInteger(resolveMaxFails("9007199254740993"))).toBe(true);
  expect(resolveMaxFails("1")).toBe(1);
  expect(resolveMaxFails("12")).toBe(12);
  expect(breakerTrips(nextFailCount(0, IMMEDIATE_MS * 12), resolveMaxFails("0"))).toBe(false);
});
