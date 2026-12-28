// Promise: Fleet counts the last turn of every large journal while the server's peak resident memory stays below 300 MB.
import { expect, test } from "bun:test";
import { appendFileSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { stubKeyring } from "./keyring-stub";

test("the Fleet server stays under 300 MB while reading large journals and counts the last turn", () => {
  const dir = mkdtempSync(join(tmpdir(), "fleet-memory-"));
  try {
    const home = join(dir, "home"), journals = join(home, ".claude/projects/p"), sessions = join(home, ".claude/sessions");
    for (const p of [journals, sessions]) mkdirSync(p, { recursive: true });
    const row = (message: { role: string; [key: string]: unknown }) => JSON.stringify({ type: message.role, timestamp: "2026-01-01T00:00:00Z", message }) + "\n";
    const block = row({ role: "user", content: "漢".repeat(5400) }).repeat(64);
    const rows = [1, 2, 3, 4].map((n) => {
      const sessionId = `1a000000-0000-4000-8000-00000000000${n}`, pid = String(30000 + n);
      writeFileSync(join(sessions, pid + ".json"), JSON.stringify({ sessionId, status: "busy" }));
      const file = join(journals, sessionId + ".jsonl");
      for (let i = 0; i < 80; i++) appendFileSync(file, block);
      appendFileSync(file, row({ id: "last", role: "assistant", content: [], usage: { input_tokens: 2, output_tokens: 1 } }));
      return { pid, name: "worker" + n, doc: "", model: "opus", status: "" };
    });
    writeFileSync(join(home, "fleet.sh"), `#!/bin/sh\necho '${JSON.stringify({ census: "ok", sessions: rows })}'\n`);
    const ballast = Buffer.alloc(400_000_000, 1);
    const run = Bun.spawnSync([process.execPath, join(import.meta.dir, "fixtures/fleet-memory.ts")], {
      timeout: 30_000,
      env: { ...stubKeyring(dir).env, HOME: home, CLAUDE_SESSIONS_PROC: join(dir, "proc"), CONFIG_UI_ORPHAN_LOOPS: "/usr/bin/true" },
    });
    if (run.exitedDueToTimeout) throw new Error("Fleet memory fixture timed out after 30 seconds");
    if (run.exitCode !== 0) throw new Error(run.stderr.toString());
    const { calls, peak } = JSON.parse(run.stdout.toString());
    console.log(`Fleet server peak ${peak} bytes beside a parent holding ${ballast.length}`);
    expect(calls).toEqual([1, 1, 1, 1]);
    expect(peak).toBeGreaterThan(0);
    expect(peak).toBeLessThan(300_000_000);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});
