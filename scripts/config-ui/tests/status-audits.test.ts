// Promise: even when the daily job stops, Status warns without exposing report text.
import { test, expect } from "bun:test";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { auditNotes } from "../status-reader";

test("station audit results expire independently of the clock that wrote them", () => {
  const dir = mkdtempSync(join(tmpdir(), "audit-notes-"));
  try {
    const now = 2000000000;
    const set = (state: string, count: number) => writeFileSync(join(dir, "dropped-work.json"),
      JSON.stringify({ state, count, complete: now, report: "private-name" }));
    set("ok", 0);
    expect(auditNotes(dir, now * 1000)).toEqual([]);
    expect(auditNotes(dir, (now + 172800) * 1000)[0].text).toContain("two days");
    set("found", 3);
    const notes = auditNotes(dir, now * 1000);
    expect(notes[0].text).toContain("3 items");
    expect(JSON.stringify(notes)).not.toContain("private-name");
    set("incomplete", 0);
    expect(auditNotes(dir, now * 1000)[0].text).toContain("incomplete");
  } finally { rmSync(dir, { recursive: true, force: true }); }
});
