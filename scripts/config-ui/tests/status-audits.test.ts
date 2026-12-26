// Promise: even when the daily job stops, Status warns without exposing report text.
import { test, expect } from "bun:test";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { auditNotes } from "../status-reader";

test("station audit results expire independently of the clock that wrote them", () => {
  const dir = mkdtempSync(join(tmpdir(), "audit-notes-"));
  try {
    const now = 2000000000;
    const set = (state: string, count: number) => writeFileSync(join(dir, "dropped-work.json"),
      JSON.stringify({ state, count, complete: now, report: "private-name" }));
    const workers = join(dir, "workers");
    mkdirSync(workers);
    writeFileSync(join(workers, "dropped-work.py"), "");
    expect(auditNotes(dir, now * 1000, workers)[0].text).toContain("could not be read");
    expect(auditNotes(join(dir, "gone", "nightly"), now * 1000, workers)).toEqual([]);
    expect(auditNotes(join(dir, "nightly"), now * 1000, workers)[0]?.text).toContain("could not be read");
    set("ok", 0);
    expect(auditNotes(dir, now * 1000, workers)).toEqual([]);
    expect(auditNotes(dir, (now + 172800) * 1000, workers)[0].text).toContain("two days");
    set("found", 3);
    const notes = auditNotes(dir, now * 1000, workers);
    expect(notes[0].text).toContain("3 items");
    expect(JSON.stringify(notes)).not.toContain("private-name");
    expect(notes[0]?.text).toContain("dropped-work-all.txt");
    set("unset", 0);
    expect(auditNotes(dir, now * 1000, workers)[0]).toMatchObject({ tone: "info", text: "Dropped work — not set up" });
    set("incomplete", 0);
    expect(auditNotes(dir, now * 1000, workers)[0].text).toContain("incomplete");
  } finally { rmSync(dir, { recursive: true, force: true }); }
});
