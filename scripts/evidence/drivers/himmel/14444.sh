#!/usr/bin/env bash
# verify: fix
# mutate: scripts/config-ui/agui/fleet.ts::f.packed = { view: pack(view), ids: pack(f.ids) };
# tools: bun
# evidence: Fleet on Linux keeps the last event and usage and reads no unchanged bytes. Peaks stay below 300 MB for 40 sessions and 200 MB for 60 tool sessions. Both stay below 200 MB after two seconds (https://bun.com/docs/api/http).
# not-shown: Only generated sessions, Jira files and ledger events are read. The live service and concurrent clients are outside this run (https://bun.com/docs).
set -u
umask 077
work="${TMPDIR:?}/fleet-tools-$$"
mkdir "$work" || exit 1
trap 'rm -rf "$work"' EXIT

cat > "$work/visit.ts" <<'TS' || exit 1
import { appendFileSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
const home = process.env.HOME!, script = join(home, "fleet.sh");
const tools = process.argv[2] === "tools";
if (process.argv[3] === "make") {
  if (tools) {
    const project = join(home, ".claude/projects/p"), sessions = join(home, ".claude/sessions");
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
  } else {
    const journals = join(home, ".claude/projects/p"), sessions = join(home, ".claude/sessions");
    const state = join(home, "state"), jira = join(state, "jira-mirror/PROJ");
    for (const p of [journals, sessions, jira]) mkdirSync(p, { recursive: true });
    for (let i = 1; i < 4563; i++) mkdirSync(join(home, ".claude/projects", `other-project-${i}`));
    const timestamp = new Date().toISOString();
    const row = (message: { role: string; [key: string]: unknown }) => JSON.stringify({ type: message.role, timestamp, message }) + "\n";
    const block = row({ role: "user", content: "é漢".repeat(3200) }).repeat(64);
    const rows = Array.from({ length: 40 }, (_, i) => {
      const n = i + 1, sessionId = `1a000000-0000-4000-8000-${String(n).padStart(12, "0")}`, pid = String(30000 + n);
      writeFileSync(join(sessions, pid + ".json"), JSON.stringify({ sessionId, status: "busy" }));
      const file = join(journals, sessionId + ".jsonl"), subagents = join(journals, sessionId, "subagents");
      const blocks = n === 1 ? 279 : n <= 5 ? 35 : 14;
      // A recorded run may write no file above 10 MiB, so a session's journal goes on in its subagent transcripts.
      mkdirSync(subagents, { recursive: true });
      for (let b = 0; b < blocks; b++) appendFileSync(b < 9 ? file : join(subagents, `agent-${Math.floor(b / 9)}.jsonl`), block);
      appendFileSync(file, row({ id: "msg", role: "assistant", content: [{ type: "text", text: "hello" }], usage: { input_tokens: 2, output_tokens: 1 } }));
      return { pid, name: "worker" + n, doc: "", model: "opus", status: "" };
    });
    writeFileSync(join(home, "fleet.sh"), `#!/bin/sh\necho hit >> "$HOME/refreshes"\necho '${JSON.stringify({ census: "ok", sessions: rows })}'\n`);
    const ts = new Date(Date.now() - 86_400_000).toISOString();
    for (let i = 1; i <= 14_400; i++) {
      const key = `PROJ-${i}`;
      writeFileSync(join(jira, key + ".md"), `---\nkey: "${key}"\nstatusCategory: "Done"\nstatus: "Done"\nupdated: "${ts}"\n---\n# ${key}: A generated title for the status page ${i}\n${"漢".repeat(1940)}`);
    }
    writeFileSync(join(state, "status-events.jsonl"), Array.from({ length: 85_000 }, (_, i) =>
      JSON.stringify({ key: "PROJ-" + (i % 14_400), event: "pr-open", ts, pr: "#" + i, pad: "x".repeat(16) })).join("\n"));
  }
  process.exit(0);
}

const { startServer } = await import(resolve("scripts/config-ui/server.ts"));
const { foldStats } = await import(resolve("scripts/config-ui/agui/fleet.ts"));
const s = startServer({ port: 0, readOnly: true, fleetScript: script, fleetTtlMs: 0, fleetMaxAgeMs: 0, projectRoot: home,
  env: { ...process.env, JIRA_PROJECT_KEY: "PROJ" } });
try {
  const pages = tools ? [] : ["status", "status?part=needs", "status?part=closed", "status?part=chain",
    "status?part=ticket&t=PROJ-1", "shift", "phase-stats", "roadmap"];
  let expected = tools ? 180_000_000 : 936_292_144;
  for (const path of ["agui/fleet", ...pages, "agui/fleet"]) {
    const before = foldStats.bytes;
    const r = await fetch(`http://127.0.0.1:${s.port}/api/${path}`, { headers: { "X-Himmel-Token": s.token } });
    if (!r.ok) throw new Error(`${path} returned ${r.status}`);
    if (path !== "agui/fleet") { await r.text(); continue; }
    const { sessions } = await r.json(), calls = tools ? 1200 : 1;
    if (sessions.length !== (tools ? 60 : 40) ||
      sessions.some(x => x.usage?.calls !== calls || x.usage.input !== calls * 2 || x.usage.output !== calls))
      throw new Error("incomplete Fleet answer");
    if (foldStats.bytes - before !== expected) throw new Error("wrong journal byte count");
    if (sessions.some(x => tools ? x.lastEventAt !== 1700000001199 : !(x.lastEventAt > Date.now() - 3_600_000))) {
      console.log("EVIDENCE-CLAIM fails: Fleet lost the last event");
      process.exit(1);
    }
    expected = 0;
  }
  if (readFileSync(join(home, "refreshes"), "utf8") !== "hit\nhit\n") throw new Error("expected two censuses");
  await Bun.sleep(2000);
  const rest = process.memoryUsage().rss;
  const peak = Number(/^VmHWM:\s+(\d+)/m.exec(readFileSync("/proc/self/status", "utf8"))?.[1]) * 1024;
  if (!(peak > 0 && rest > 0)) throw new Error("missing RSS");
  console.log(tools ? "60 sessions, 72,000 calls" : "40 sessions and Status", "unchanged refresh read zero bytes");
  if (peak >= (tools ? 200_000_000 : 300_000_000) || rest >= 200_000_000) {
    console.log("EVIDENCE-CLAIM fails: Fleet exceeded the memory bound");
    process.exitCode = 1;
  }
} finally { s.stop(); }
TS
unset T3CODE_HOME HIMMEL_BUCKET_DIR HIMMEL_CHIEF_DOC HIMMEL_CONFIG_DIR TICK_STATE_DIR
export HIMMEL_SECRETS_KEYRING=off
export HANDOVER_DIR=""
export CONFIG_UI_ORPHAN_LOOPS="/usr/bin/true"
export CONFIG_UI_GITHUB_REPO="acme/widgets" CONFIG_UI_GH="/usr/bin/false"
export CLAUDE_SESSIONS_PROC="$work/proc"
for visit in large tools; do
    export HOME="$work/$visit"
    export TICKET_STATUS_STATE_DIR="$HOME/state" HIMMEL_JIRA_MIRROR="$HOME/state/jira-mirror/PROJ"
    bun "$work/visit.ts" "$visit" make || exit 1
    bun "$work/visit.ts" "$visit" || exit 1
done
echo "EVIDENCE-CLAIM holds"
