// Promise: Status names each thread that stands still with its lead, and says so when nobody could look.
import { test, expect } from "bun:test";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { stuckNotes } from "../status-reader";

test("standing threads, an unreadable T3 and a stopped look each give their own line", () => {
  const dir = mkdtempSync(join(tmpdir(), "stuck-notes-"));
  try {
    const file = join(dir, "waiting-threads.json"), now = 2000000000;
    const set = (data: unknown) => writeFileSync(file, typeof data === "string" ? data : JSON.stringify(data));
    expect(stuckNotes(file, now * 1000)).toEqual([]);
    set({ complete: now, rows: [] });
    expect(stuckNotes(file, now * 1000)).toEqual([]);
    set({ complete: now, rows: [{ kind: "approval", verdict: "wake", thread: "mcp:child-11112222", lead: "mcp:lead-33334444", since: "2026-12-31T08:22:37Z" }] });
    expect(stuckNotes(file, now * 1000)[0].text).toBe("Waiting threads — …11112222 waits for an approval since 08:22 UTC (lead …33334444)");
    expect(stuckNotes(file, (now + 1800) * 1000)[0].text).toContain("30 minutes");
    set({ complete: now, error: true });
    expect(stuckNotes(file, now * 1000)[0].text).toContain("could not be read");
    set("not json");
    expect(stuckNotes(file, now * 1000)[0].text).toContain("report could not be read");
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
