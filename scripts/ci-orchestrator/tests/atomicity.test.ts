import { describe, test, expect } from "vitest";
import { execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { dirname, join } from "node:path";

const PROBE = join(dirname(fileURLToPath(import.meta.url)), "fixtures", "ci-queue", "atomicity-probe.sh");

describe("O_APPEND atomicity probe", () => {
  test("concurrent OS-level appenders produce no torn/lost lines", () => {
    const out = execFileSync("bash", [PROBE], { encoding: "utf8" }).trim();
    expect(out).toBe("PASS");
  });
});
