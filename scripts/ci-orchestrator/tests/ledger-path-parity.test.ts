import { describe, test, expect } from "vitest";
import { execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { dirname, join } from "node:path";
import { ledgerPath } from "../src/ledger.js";

const TWIN = join(dirname(fileURLToPath(import.meta.url)), "..", "..", "lib", "ci-queue-ledger-path.sh");

function twinPath(env: Record<string, string>): string {
  return execFileSync("bash", [TWIN], { env: { ...process.env, ...env }, encoding: "utf8" }).trim();
}
const norm = (p: string) => p.replace(/\\/g, "/");

describe("ci-queue-ledger-path.sh parity with ledgerPath()", () => {
  test("override case: bash twin is byte-identical to ledgerPath()", () => {
    const env = { HIMMEL_CI_QUEUE_LEDGER: "/tmp/parity.jsonl" };
    expect(twinPath(env)).toBe(ledgerPath(env));
  });

  test("default case: bash twin resolves to $HOME/.himmel/ci-queue.jsonl", () => {
    const env = { HOME: "/home/parity", HIMMEL_CI_QUEUE_LEDGER: "" };
    expect(norm(twinPath(env))).toBe(norm(ledgerPath(env)));
  });

  test("empty HOME: ledgerPath falls back to the OS home (never a filesystem-root path)", () => {
    const p = ledgerPath({ HOME: "", HIMMEL_CI_QUEUE_LEDGER: "" });
    expect(norm(p)).not.toBe("/.himmel/ci-queue.jsonl");
    expect(p).toContain(".himmel");
  });
});
