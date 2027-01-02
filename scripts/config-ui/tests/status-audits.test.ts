// Promise: even when the daily job stops, Status warns without exposing report text.
import { test, expect } from "bun:test";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { auditNotes, createStatusReader } from "../status-reader";

test("station audit results expire independently of the clock that wrote them", () => {
  const dir = mkdtempSync(join(tmpdir(), "audit-notes-"));
  try {
    const now = 2000000000;
    const set = (state: string, count: number, report: unknown = "private-name") => writeFileSync(join(dir, "dropped-work.json"),
      JSON.stringify({ state, count, complete: now, report }));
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
    const kinds = {
      "working copies": { new: 0 }, "missing work": { new: 3 }, unowned: { new: 1, first: [["private-name"]] },
      stalled: { new: 0 }, "unreferenced commits": { new: 0 }, "private-name": { new: 9 },
    };
    set("found", 7, { kinds });
    const summary = auditNotes(dir, now * 1000, workers)[0].text;
    expect(summary).toContain("7 items need review, 4 new: 3 missing work, 1 unowned");
    expect(summary).not.toContain("private-name");
    set("found", 7, { kinds: { ...kinds, "missing work": { new: 0 }, unowned: { new: 0 } } });
    expect(auditNotes(dir, now * 1000, workers)[0].text).toContain("7 items need review, 0 new");
    set("unset", 0);
    expect(auditNotes(dir, now * 1000, workers)).toEqual([]);
    set("incomplete", 0);
    expect(auditNotes(dir, now * 1000, workers)[0].text).toContain("incomplete");
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test("a failed timer job stands on the Status page as a count, without its name, and leaves when it is over", async () => {
  const dir = mkdtempSync(join(tmpdir(), "job-notes-"));
  const row = (id: string, sig: string, sent: number) => [id, sig, 1, sent, 1, 0, 1, "private-name"].join("\t") + "\n";
  try {
    const checks = join(dir, ".himmel/state/station-checks"), file = join(checks, "failed-jobs.tsv");
    mkdirSync(checks, { recursive: true });
    const env = { HOME: dir, HIMMEL_STATUS_OPERATOR_VIEW: "on", HIMMEL_JIRA_MIRROR: join(dir, "jira"), HIMMEL_STATE_DIR: join(dir, "state") };
    const line = async () => {
      const reader = createStatusReader({ env, senv: () => env, repo: dir, now: () => 1_000_000, redact: (s) => s });
      const notes = (await reader.needs()).notes;
      expect(JSON.stringify(notes)).not.toContain("private-name");
      return notes.find((n) => n.id === "failed-jobs")?.text;
    };
    expect(await line()).toBeUndefined();
    writeFileSync(file, row("private-name.service", "failed", 1) + row("over.service", "failed", 2));
    expect(await line()).toContain("1 job failed");
    writeFileSync(file, row("unreadable", "unreadable", 1));
    expect(await line()).toContain("could not be read");
    writeFileSync(file, row("unreadable", "unreadable", 2));
    expect(await line()).toBeUndefined();
  } finally { rmSync(dir, { recursive: true, force: true }); }
});
