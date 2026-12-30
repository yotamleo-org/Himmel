import { test, expect } from "bun:test";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { readStepTimes } from "../step-times";

test("the step times come from the file, and a missing or broken file gives none", () => {
  const dir = mkdtempSync(join(tmpdir(), "step-times-")), file = join(dir, "steps.json");
  try {
    expect(readStepTimes(file)).toBeNull();
    writeFileSync(file, "{");
    expect(readStepTimes(file)).toBeNull();
    writeFileSync(file, JSON.stringify({ written: "w", note: "n", steps: [{ name: "Merge", before: 3, now: "x", path: "/h" }, { before: 1 }] }));
    expect(readStepTimes(file)).toEqual({ written: "w", note: "n", steps: [{ name: "Merge", before: 3, now: null }] });
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
