// Promise: Fleet finds the last turn of every journal among thousands of projects, reads no unchanged bytes and stays below 300 MB peak and 200 MB at rest after Status.
import { expect, test } from "bun:test";
import { appendFileSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { stubKeyring } from "./keyring-stub";

test("a cold Fleet and Status visit stays below 300 MB and settles below 200 MB", () => {
  const dir = mkdtempSync(join(tmpdir(), "fleet-memory-"));
  try {
    const home = join(dir, "home"), journals = join(home, ".claude/projects/p"), sessions = join(home, ".claude/sessions");
    const state = join(home, ".himmel/state"), jira = join(state, "jira-mirror/PROJ");
    for (const p of [journals, sessions, jira]) mkdirSync(p, { recursive: true });
    for (let i = 1; i < 4563; i++) mkdirSync(join(home, ".claude/projects", `other-project-${i}`));
    const timestamp = new Date().toISOString();
    const row = (message: { role: string; [key: string]: unknown }) => JSON.stringify({ type: message.role, timestamp, message }) + "\n";
    const block = row({ role: "user", content: "é漢".repeat(3200) }).repeat(64);
    const rows = Array.from({ length: 40 }, (_, i) => {
      const n = i + 1, sessionId = `1a000000-0000-4000-8000-${String(n).padStart(12, "0")}`, pid = String(30000 + n);
      writeFileSync(join(sessions, pid + ".json"), JSON.stringify({ sessionId, status: "busy" }));
      const file = join(journals, sessionId + ".jsonl");
      const blocks = n === 1 ? 279 : n <= 5 ? 35 : 14;
      for (let b = 0; b < blocks; b++) appendFileSync(file, block);
      appendFileSync(file, row({ id: "msg", role: "assistant", content: [{ type: "text", text: "hello" }], usage: { input_tokens: 2, output_tokens: 1 } }));
      return { pid, name: "worker" + n, doc: "", model: "opus", status: "" };
    });
    writeFileSync(join(home, "fleet.sh"), `#!/bin/sh\necho '${JSON.stringify({ census: "ok", sessions: rows })}'\n`);
    const ts = new Date(Date.now() - 86_400_000).toISOString();
    for (let i = 1; i <= 14_400; i++) {
      const key = `PROJ-${i}`;
      writeFileSync(join(jira, key + ".md"), `---\nkey: "${key}"\nstatusCategory: "Done"\nstatus: "Done"\nfixVersions: ["v1.1.3"]\nupdated: "${ts}"\n---\n# ${key}: A generated title for the status page ${i}\n${"漢".repeat(1940)}`);
    }
    writeFileSync(join(state, "status-events.jsonl"), Array.from({ length: 85_000 }, (_, i) =>
      JSON.stringify({ key: "PROJ-" + (i % 14_400), event: "pr-open", ts, pr: "#" + i, pad: "x".repeat(112) })).join("\n"));
    const run = Bun.spawnSync([process.execPath, join(import.meta.dir, "fixtures/fleet-memory.ts")], {
      timeout: 30_000,
      env: { ...stubKeyring(dir).env, HOME: home, CLAUDE_SESSIONS_PROC: join(dir, "proc"), CONFIG_UI_ORPHAN_LOOPS: "/usr/bin/true",
        CONFIG_UI_GITHUB_REPO: "acme/widgets", CONFIG_UI_GH: "/usr/bin/false", JIRA_PROJECT_KEY: "PROJ", HIMMEL_JIRA_MIRROR: jira },
    });
    if (run.exitedDueToTimeout) throw new Error("Fleet memory fixture timed out after 30 seconds");
    if (run.exitCode !== 0) throw new Error(run.stderr.toString());
    const { calls, bytes, peak, rest } = JSON.parse(run.stdout.toString());
    expect(calls).toEqual([Array(40).fill(1), Array(40).fill(1)]);
    expect(bytes).toEqual([936_292_144, 0]);
    expect(peak).toBeGreaterThan(0);
    expect(peak).toBeLessThan(300_000_000);
    expect(rest).toBeGreaterThan(0);
    expect(rest).toBeLessThan(200_000_000);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});
