#!/usr/bin/env bash
# verify: fix
# mutate: scripts/config-ui/agui/fleet.ts::if (!f.lean && linesHeld(f) > Math.min(limit, REPLAY_LIMIT)) dropReplay(f);
# tools: bun
# evidence: On Linux the Bun server (https://bun.com/docs/api/http) returns the usage at the end of a generated journal larger than 330 MB through GET /api/agui/fleet and stays below 300 MB peak resident memory.
# not-shown: Idle memory, other readers, concurrent requests, a browser and the live service on a busy station are outside this single cold read (https://bun.com/docs).
set -u
umask 077
work="${TMPDIR:?}/fleet-memory-$$"
mkdir "$work" || exit 1
trap 'rm -rf "$work"' EXIT

cat > "$work/read.ts" <<'TS' || exit 1
import { appendFileSync, mkdirSync, statSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
const { startServer } = await import(resolve("scripts/config-ui/server.ts"));
const home = process.argv[2], id = "1a000000-0000-4000-8000-000000000001";
const sessions = join(home, ".claude/sessions"), project = join(home, ".claude/projects/example");
for (const dir of [sessions, project]) mkdirSync(dir, { recursive: true });
writeFileSync(join(sessions, "30001.json"), JSON.stringify({ sessionId: id, status: "busy" }));
const journal = join(project, id + ".jsonl"), script = join(home, "fleet.sh");
const row = { pid: "30001", name: "worker", doc: "", status: "", model: "opus" };
writeFileSync(script, `#!/bin/sh\necho '${JSON.stringify({ census: "ok", sessions: [row] })}'\n`);
const line = (message: object) => JSON.stringify({ timestamp: "2026-01-01T00:00:00Z", type: "assistant", message }) + "\n";
const block = line({ role: "assistant", content: [{ type: "text", text: "x".repeat(65536) }] }).repeat(16);
for (let i = 0; i < 320; i++) appendFileSync(journal, block);
appendFileSync(journal, line({ id: "last", role: "assistant", content: [], usage: { input_tokens: 17, output_tokens: 3 } }));
if (statSync(journal).size <= 330_000_000) throw new Error("short fixture");

const env = { PATH: process.env.PATH, HOME: home, HIMMEL_SECRETS_KEYRING: "off",
  CLAUDE_SESSIONS_PROC: join(home, "proc"), CONFIG_UI_ORPHAN_LOOPS: "/usr/bin/true" };
const s = startServer({ port: 0, readOnly: true, fleetScript: script, env });
try {
  const res = await fetch(`http://127.0.0.1:${s.port}/api/agui/fleet`, { headers: { "X-Himmel-Token": s.token } });
  const { sessions: rows } = await res.json();
  const usage = rows[0]?.usage;
  if (!res.ok || rows.length !== 1 || usage?.calls !== 1 || usage.input !== 17 || usage.output !== 3)
    throw new Error("missing final usage");
  console.log("The Fleet answer includes the last turn of a journal larger than 330 MB.");
  const peak = process.resourceUsage().maxRSS * 1024;
  if (!(peak > 0)) throw new Error("peak RSS unavailable");
  if (peak >= 300_000_000) {
    console.log("EVIDENCE-CLAIM fails: server peak reached 300 MB");
    process.exitCode = 1;
  } else {
    console.log("Server peak below 300 MB.");
    console.log("EVIDENCE-CLAIM holds");
  }
} finally { s.stop(); }
TS
HOME="$work" bun "$work/read.ts" "$work"
