#!/usr/bin/env bash
# verify: fix
# mutate: scripts/config-ui/agui/fleet.ts::if (seam === realTail) seam = scanTail();
# tools: bun
# evidence: On Linux the server counts 72,000 tool turns in two Fleet answers, reads 180 MB of journals once, peaks below 300 MB and rests below 200 MB two seconds later (https://bun.com/docs/api/http).
# not-shown: The Status and Roadmap pages, live data and concurrent clients are outside these two requests (https://bun.com/docs).
set -u
umask 077
work="${TMPDIR:?}/fleet-tools-$$"
mkdir "$work" || exit 1
trap 'rm -rf "$work"' EXIT

cat > "$work/visit.ts" <<'TS' || exit 1
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
const { startServer } = await import(resolve("scripts/config-ui/server.ts"));
const { foldStats } = await import(resolve("scripts/config-ui/agui/fleet.ts"));
const root = process.argv[2], script = join(root, "fleet.sh"), tick = join(root, "refreshes");
const project = join(root, ".claude/projects/p"), sessions = join(root, ".claude/sessions");
for (const d of [project, sessions]) mkdirSync(d, { recursive: true });
const command = "git diff --stat -- scripts/config-ui/tests/" + "x".repeat(86);
const lines = Array.from({ length: 1200 }, (_, i) => {
  const timestamp = new Date(1700000000000 + i).toISOString(), id = "t" + i;
  const use = JSON.stringify({ type: "assistant", timestamp, message: { id: "msg" + i, role: "assistant",
    usage: { input_tokens: 2, output_tokens: 1 }, content: [{ type: "tool_use", id, name: "Bash", input: { command } }] } });
  const result = JSON.stringify({ type: "user", timestamp, message: { role: "user",
    content: [{ type: "tool_result", tool_use_id: id, content: "" }] } });
  const pad = "x".repeat(2500 - use.length - result.length - 2);
  return use + "\n" + result.replace('"content":""', '"content":"' + pad + '"') + "\n";
}).join("");
if (lines.length !== 3_000_000) throw new Error("unexpected journal size");
const rows = Array.from({ length: 60 }, (_, i) => {
  const sessionId = `1a000000-0000-4000-8000-${String(i + 1).padStart(12, "0")}`, pid = String(30000 + i);
  writeFileSync(join(sessions, pid + ".json"), JSON.stringify({ sessionId, status: "busy" }));
  writeFileSync(join(project, sessionId + ".jsonl"), lines);
  return { pid, name: "worker" + i, doc: "", model: "opus", status: "" };
});
writeFileSync(script, `#!/bin/sh\necho hit >> "$HOME/refreshes"\necho '${JSON.stringify({ census: "ok", sessions: rows })}'\n`);
const s = startServer({ port: 0, readOnly: true, fleetScript: script, fleetTtlMs: 0, fleetMaxAgeMs: 0, projectRoot: root });
try {
  for (let i = 0; i < 2; i++) {
    const before = foldStats.bytes;
    const r = await fetch(`http://127.0.0.1:${s.port}/api/agui/fleet`, { headers: { "X-Himmel-Token": s.token } });
    const body = await r.json();
    if (!r.ok || body.sessions.length !== 60 || body.sessions.some(x => x.usage?.calls !== 1200 || x.usage.input !== 2400 || x.usage.output !== 1200))
      throw new Error("incomplete Fleet answer");
    if (foldStats.bytes - before !== (i === 0 ? 180_000_000 : 0)) throw new Error("wrong journal byte count");
  }
  if (readFileSync(tick, "utf8") !== "hit\nhit\n") throw new Error("expected two censuses");
  await Bun.sleep(2000);
  const rest = process.memoryUsage().rss, peak = process.resourceUsage().maxRSS * 1024;
  if (!(peak > 0 && rest > 0)) throw new Error("missing RSS");
  console.log("Both answers include 72,000 calls. The second census read no new journal bytes.");
  console.log("Peak and resting RSS in bytes", peak, rest);
  if (peak >= 300_000_000 || rest >= 200_000_000) {
    console.log("EVIDENCE-CLAIM fails: Fleet exceeded the memory bound");
    process.exitCode = 1;
  } else console.log("EVIDENCE-CLAIM holds");
} finally { s.stop(); }
TS
export HIMMEL_SECRETS_KEYRING=off
export CONFIG_UI_ORPHAN_LOOPS="/usr/bin/true"
HOME="$work" CLAUDE_SESSIONS_PROC="$work/proc" bun "$work/visit.ts" "$work"
