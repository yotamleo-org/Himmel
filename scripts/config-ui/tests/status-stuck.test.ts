// Promise: Status names each thread that stands still with its lead, and says so when nobody could look.
import { test, expect } from "bun:test";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import * as reading from "../status-reader";

const { createStatusReader, stuckNotes } = reading;

test("standing threads, an unreadable T3 and a stopped look each give their own line", () => {
  const dir = mkdtempSync(join(tmpdir(), "stuck-notes-"));
  try {
    const file = join(dir, "waiting-threads.json"), now = 2000000000;
    const set = (data: unknown) => writeFileSync(file, typeof data === "string" ? data : JSON.stringify(data));
    expect(stuckNotes(file, now * 1000)).toEqual([]);
    set({ complete: now, rows: [] });
    expect(stuckNotes(file, now * 1000)).toEqual([]);
    set({ complete: now, rows: [{ kind: "approval", verdict: "wake", thread: "mcp:child-11112222", lead: "mcp:lead-33334444", since: "2026-12-31T08:22:37Z", ids: ["request-55556666"] }] });
    expect(stuckNotes(file, now * 1000)[0].text).toBe("Waiting threads — …11112222 waits for an approval (…55556666) since 08:22 UTC (lead …33334444)");
    expect(stuckNotes(file, (now + 1800) * 1000)[0].text).toContain("30 minutes");
    set({ complete: now, error: true });
    expect(stuckNotes(file, now * 1000)[0].text).toContain("could not be read");
    set("not json");
    expect(stuckNotes(file, now * 1000)[0].text).toContain("report could not be read");
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("the reader puts the line on the page", async () => {
  const dir = mkdtempSync(join(tmpdir(), "stuck-page-"));
  try {
    mkdirSync(join(dir, ".himmel/state/state-feed"), { recursive: true });
    writeFileSync(join(dir, ".himmel/state/state-feed/waiting-threads.json"), JSON.stringify({ complete: 1000, error: true }));
    const env = { HOME: dir, HIMMEL_STATUS_OPERATOR_VIEW: "on", HIMMEL_JIRA_MIRROR: join(dir, "jira"), HIMMEL_STATE_DIR: join(dir, "state") };
    const reader = createStatusReader({ env, senv: () => env, repo: dir, now: () => 1_000_000, redact: (s) => s });
    expect((await reader.needs()).notes.map((n) => n.id)).toContain("stuck-threads");
  } finally { rmSync(dir, { recursive: true, force: true }); }
});
