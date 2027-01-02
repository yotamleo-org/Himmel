#!/usr/bin/env bash
# Promise: the Status page server's answers hold what the state folder holds: its tickets, the builder on a ticket, merged pull requests, what is owed, and a named error for a state file it cannot read.
# Tests: scripts/config-ui/server.ts, scripts/config-ui/status-reader.ts, scripts/config-ui/status-model.ts, scripts/config-ui/status-history.ts
# Deterministic: a made-up home and repository, a stand-in gh, loopback only; waits on the server's own URL line with a limit, no fixed wait.
# shellcheck disable=SC2015
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../../testing/testlib-made-up-home.sh
# shellcheck disable=SC1091
. "$HERE/../../testing/testlib-made-up-home.sh"
muh_need git tar bun

muh_new status-page
muh_repo scripts/testing || { echo "  FAIL  setup: no scratch repository"; exit 1; }
printf '[]\n' >"$MUH_ROOT/prs.json"
muh_stub gh 0 "$MUH_ROOT/prs.json" || exit 1

cat >"$MUH_ROOT/check.ts" <<'TS'
import { Database } from "bun:sqlite";
import { appendFileSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";

const [phase, server] = process.argv.slice(2);
const HOME = process.env.HOME!, mirror = join(HOME, ".himmel/state/jira-mirror/MADE"), bucket = join(HOME, "handovers/someone/himmel");
let failed = 0;
const row = (name: string, ok: boolean, got?: unknown) => {
  console.log(`  ${ok ? "PASS" : "FAIL"}  ${name}${ok ? "" : `: ${JSON.stringify(got)}`}`);
  if (!ok) failed++;
};
const same = (a: unknown, b: unknown) => JSON.stringify(a) === JSON.stringify(b);

function fill() {
  mkdirSync(mirror, { recursive: true });
  const issue = (key: string, status: string, title: string, resolution = "") => writeFileSync(join(mirror, `${key}.md`),
    `---\nkey: ${key}\nstatus: "${status}"\nstatusCategory: "${status}"\nresolution: "${resolution}"\ntype: "Task"\n---\n# ${key}: ${title}\n`);
  issue("MADE-1", "To Do", "the thing being built");
  issue("MADE-2", "Done", "the thing already merged", "Done");
  issue("MADE-3", "To Do", "the thing nobody holds");

  mkdirSync(join(HOME, ".t3/userdata"), { recursive: true });
  const db = new Database(join(HOME, ".t3/userdata/statev2.sqlite"));
  db.exec(`CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, project_id TEXT, title TEXT, provider_instance_id TEXT, active_provider_thread_id TEXT, created_at TEXT, updated_at TEXT, archived_at TEXT, deleted_at TEXT, payload_json TEXT);
    CREATE TABLE orchestration_v2_projection_runs (thread_id TEXT, ordinal INTEGER, status TEXT);`);
  for (const [id, title, run] of [["thread-build", "MADE-1 builder", "running"], ["thread-quiet", "MADE-3 builder", "completed"]]) {
    db.query("INSERT INTO orchestration_v2_projection_threads VALUES (?,'p',?,'claudeAgent',NULL,'2026-01-01T00:00:00Z','2026-01-01T00:00:00Z',NULL,NULL,'{}')").run(id, title);
    db.query("INSERT INTO orchestration_v2_projection_runs VALUES (?,1,?)").run(id, run);
  }
  db.close();

  mkdirSync(bucket, { recursive: true });
  writeFileSync(join(bucket, "owed.jsonl"), JSON.stringify({ op: "add", id: "o1", kind: "step", actor: "operator", action: "next-step", next_action: "Say yes or no", capability: "your-decision", due: "2030-01-01", key: "MADE-1", text: "Decide the made-up colour" }) + "\n");
}

/** Starts the server on a free port; its first line of output is the address and the token. */
async function start() {
  const proc = Bun.spawn(["bun", server, "--read-only"], { stdout: "pipe", stderr: "inherit" });
  const reader = proc.stdout.getReader();
  let out = "";
  const limit = setTimeout(() => proc.kill(), 20_000);
  while (!out.includes("\n")) {
    const { value, done } = await reader.read();
    if (done) break;
    out += new TextDecoder().decode(value);
  }
  clearTimeout(limit);
  const m = /^http:\/\/127\.0\.0\.1:(\d+)\/.*#t=([^&\s]+)/.exec(out);
  if (!m) { proc.kill(); throw new Error(`the server did not print its address: ${out}`); }
  const get = async (path: string, token: string | null = m[2]) => {
    const res = await fetch(`http://127.0.0.1:${m[1]}${path}`, { headers: token ? { "X-Himmel-Token": token } : {}, signal: AbortSignal.timeout(20_000) });
    const text = await res.text();
    let body: any = null;
    try { body = JSON.parse(text); } catch { }
    return { status: res.status, body, text };
  };
  return { get, stop: () => proc.kill() };
}

if (phase === "full") fill();
if (phase === "mask") appendFileSync(join(bucket, "owed.jsonl"), JSON.stringify({ op: "add", id: "o2", kind: "step", actor: "operator", action: "next-step", next_action: "Read it", capability: "your-decision", due: "2030-01-02", key: "MADE-3", text: 'Read "/opt/made-up/Salary Letter" first' }) + "\n");
if (phase === "broken") appendFileSync(join(bucket, "owed.jsonl"), "{ half a line\n");
const s = await start();
try {
  const page = await s.get("/api/status"), m = page.body;
  if (page.status !== 200 || !m) { row(`${phase}: the data is answered`, false, [page.status, page.text.slice(0, 200)]); }
  else if (phase === "empty") {
    const closed = (await s.get("/api/status?part=closed")).body;
    const errors = Object.entries(m.sources).filter(([, v]: any) => v.state === "error");
    row("empty state: an empty answer", same([m.tickets, closed.tickets, m.asks, m.notReady, m.counts.total], [[], [], [], [], 0]), [m.tickets, closed.tickets, m.asks, m.notReady, m.counts.total]);
    row("empty state: no source is an error", errors.length === 0, errors);
  } else if (phase === "full") {
    const closed = (await s.get("/api/status?part=closed")).body;
    const held = readdirSync(mirror).filter((f) => f.endsWith(".md")).map((f) => {
      const text = readFileSync(join(mirror, f), "utf8");
      return [f.slice(0, -3), /^# [^:]+: (.*)$/m.exec(text)![1], /^status: "(.*)"$/m.exec(text)![1]];
    }).sort();
    const shown = [...m.tickets, ...closed.tickets].map((t: any) => [t.key, t.title, t.jira]).sort();
    row("tickets: every ticket of the folder is in the server's answers", same(shown, held), shown);
    const one = m.tickets.find((t: any) => t.key === "MADE-1"), three = m.tickets.find((t: any) => t.key === "MADE-3");
    row("builder: the ticket with a builder shows with its builder", same([one?.step, one?.sessions.map((x: any) => [x.threadId, x.kind])], ["agent/building", [["thread-build", "build"]]]), one);
    row("builder: a finished thread is not shown as one", same(three?.sessions, []), three?.sessions);
    const two = closed.tickets.find((t: any) => t.key === "MADE-2");
    row("merged: the pull request of the main branch is on its ticket", same(two?.merged, [12]), two?.merged);
    const needs = (await s.get("/api/status?part=needs")).body;
    row("owed: the operator's row of the ledger is asked", same(needs.asks.map((a: any) => [a.key, a.text, a.todo]), [["MADE-1", "Decide the made-up colour", "Say yes or no"]]), needs);
    row("owed: the ledger reads as fine", m.owed.state === "ok", m.owed);
    const bare = await s.get("/api/status", null);
    row("token: the data is refused without it", bare.status === 401, bare.status);
  } else if (phase === "mask") {
    const text = m.asks.find((a: any) => a.key === "MADE-3")?.text;
    row("path with a space: a quoted path is hidden whole", text === 'Read "(file)" first' && !page.text.includes("Letter"), text);
  } else {
    row("broken state file: the error is named", same([m.sources.owed.state, m.sources.owed.reason, m.owed.state], ["error", "1 line of the owed ledger cannot be read", "failed"]), [m.sources.owed, m.owed]);
  }
} finally {
  s.stop();
}
process.exit(failed ? 1 : 0);
TS

merged() {
    muh_run git -C "$MUH_REPO" commit -q --allow-empty -m "fix(made): [MADE-2] the thing already merged (#12)" &&
        muh_run git -C "$MUH_REPO" push -q origin main &&
        muh_run git -C "$MUH_REPO" fetch -q origin main
}

check() {
    local root
    root="$(cd "$MUH_ROOT" && pwd -P)" || return 1
    (cd "$MUH_REPO" && muh_run env HIMMEL_STATUS_OPERATOR_VIEW=on HIMMEL_SECRETS_KEYRING=off HIMMEL_TMP_ROOT="$root" HIMMEL_STATE_DB_DIR="$root/state-db" HIMMEL_REPO="$MUH_REPO" HANDOVER_DIR="$MUH_HOME/handovers" JIRA_PROJECT_KEY=MADE GH_REPO=made-up/repo \
        bun "$MUH_ROOT/check.ts" "$1" "$MUH_SRC/scripts/config-ui/server.ts")
}

rc=0
check empty || rc=1
merged || { echo "  FAIL  setup: no merged commit"; exit 1; }
check full || rc=1
check mask || rc=1
check broken || rc=1
muh_no_calls secret-tool busctl security && echo "  PASS  the key store is not asked" || { echo "  FAIL  the key store is not asked"; rc=1; }
muh_fenced && echo "  PASS  the real home is untouched" || { echo "  FAIL  the real home is untouched"; rc=1; }
exit "$rc"
