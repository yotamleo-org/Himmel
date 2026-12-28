#!/usr/bin/env bash
# verify: fix
# mutate: scripts/config-ui/shift.ts::running.push(...t3Running(
# tools: bun
# evidence: the Shift page, served by the real config UI server (Bun, https://bun.com/docs/api/http) and drawn by its own renderer, shows a merge in the shift's zone, links a ticket to Status and a PR to GitHub with no session token, lists a running T3 agent with no chief board, and draws a waiting row without its ledger id or file
# not-shown: the page in a browser, which needs Playwright (https://playwright.dev), the live T3 store of a station, and the Status ticket view that the link's ticket parameter opens
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/config-ui/shift.ts ] || fail "no Shift reader at this ref"
command -v bun >/dev/null 2>&1 || fail "no bun"
repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-13210.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
chmod 700 "$w"

cat >"$w/check.ts" <<'TS'
import { Database } from "bun:sqlite";
import { mkdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";
const [, , w, repo] = process.argv;
const { startServer } = await import(join(repo, "scripts/config-ui/server.ts"));
const { renderShift } = await import(join(repo, "scripts/config-ui/public/shift.js"));

const root = join(w, "root"), home = join(w, "home"), bucket = join(root, "user", "himmel"), store = join(home, ".t3", "userdata");
const p2 = (n: number) => String(n).padStart(2, "0"), clock = (d: Date) => `${p2(d.getHours())}:${p2(d.getMinutes())}`;
const up = new Date(Date.now() - 5 * 60_000), merged = new Date();
const chief = `PROJ-nextleg-${up.getFullYear()}-${p2(up.getMonth() + 1)}-${p2(up.getDate())}A-roadmap-chief`;
const lock = join(root, ".locks", "queue", "chief.lock");
for (const d of [bucket, store, lock]) mkdirSync(d, { recursive: true });
writeFileSync(join(bucket, `${chief}.md`), `# chief\n\n## Results\n\n- ${clock(up)} LIVE — up\n`);
writeFileSync(join(lock, "owner.json"), JSON.stringify({ session: "s", handover: join(bucket, `${chief}.md`), heartbeat: merged.toISOString() }));
const pr = "https://github.com/acme/widgets/pull/77";
writeFileSync(join(w, "prs.json"), JSON.stringify([{ number: 77, title: "fix(ui): [PROJ-7] a fix", mergedAt: merged.toISOString(), headRefName: "b", url: pr }]));
writeFileSync(join(bucket, "owed.jsonl"), `${JSON.stringify({ op: "add", id: "o41", chief: "A", kind: "step", action: "next-step", next_action: "answer the chief", capability: "your-decision", due: "2026-11-30", key: "PROJ-6", text: "please pick the release cut?", actor: "operator", at: up.toISOString() })}\n`);
writeFileSync(join(w, "gh.sh"), `#!/bin/sh\ncat "${join(w, "prs.json")}"\n`, { mode: 0o755 });

const db = new Database(join(store, "statev2.sqlite"));
db.exec(`CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, project_id TEXT, title TEXT, active_provider_thread_id TEXT, created_at TEXT, updated_at TEXT, archived_at TEXT, deleted_at TEXT, payload_json TEXT NOT NULL, provider_instance_id TEXT);
  CREATE TABLE orchestration_v2_projection_runs (run_id TEXT PRIMARY KEY, thread_id TEXT, ordinal INTEGER, status TEXT);`);
for (const [id, title, parent, status] of [["root", "Chief", null, "running"], ["a", "PROJ-8 build the page", "root", "running"], ["b", "PROJ-9 finished", "root", "completed"]]) {
  db.query("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,?,?,?,?,?,?,?,?)").run(id, "p", title, null, merged.toISOString(), merged.toISOString(), null, null, JSON.stringify({ lineage: parent ? { parentThreadId: parent } : undefined }), "claudeAgent_worker-impl");
  db.query("INSERT INTO orchestration_v2_projection_runs VALUES (?,?,?,?)").run(`${id}-r`, id, 1, status);
}
db.close();

let bad = 0;
const check = (name: string, ok: boolean) => { console.log(`   ${ok ? "ok  " : "FAIL"} ${name}`); if (!ok) bad++; };
const session = "e".repeat(64);
const s = startServer({ onIdle: () => {}, port: 0, token: session, env: { PATH: process.env.PATH, NODE_ENV: "test", TZ: process.env.TZ, HOME: home, HANDOVER_DIR: root, SHIFTS_FILE: join(w, "shifts.jsonl"), GH_CMD: join(w, "gh.sh"), CONFIG_UI_IDLE_MS: "60000" } });
try {
  const v: any = await (await fetch(`http://127.0.0.1:${s.port}/api/shift`, { headers: { "X-Himmel-Token": session } })).json();
  check("a shift is open", v.state === "open");
  check("the API returns the waiting row", v.waiting.length === 1);
  const html: string = renderShift(v, { fleet: `/agui/#t=${session}` });
  const part = (id: string) => { const at = html.indexOf(`id="${id}"`); return html.slice(at, html.indexOf("</section>", at)); };
  const shipped = part("sh-shipped"), running = part("sh-running"), waiting = part("sh-waiting");
  check("the merge time is the shift's local time, not UTC", shipped.includes(`merged ${clock(merged)}<`));
  check("the ticket link opens that ticket on Status", shipped.includes('href="#/status?t=PROJ-7"'));
  check("the PR link is the GitHub pull request", shipped.includes(`href="${pr}"`));
  check("no row link carries the session token", ![shipped, running, waiting].some((x) => x.includes(session)));
  check("Running now lists the one running agent", v.running.length === 1 && running.includes("build the page") && running.includes("Running now <b>1</b>"));
  check("the waiting row keeps its title", waiting.includes("pick the release cut?"));
  check("the waiting row shows no ledger id or file", !/o41|owed/.test(waiting));
  check("Waiting on you points to Status, Needs you", waiting.includes('href="#/status?view=needs"'));
} finally {
  s.stop();
}
process.exit(bad ? 1 : 0);
TS

echo "One live chief with no board file, one merged PR, one running and one finished T3 agent, one owed question"
TZ=Europe/Berlin bun "$w/check.ts" "$w" "$repo" 2>"$w/err"
rc=$?
echo "   exit $rc"
[ "$rc" -eq 0 ] || fail "the Shift page did not show what the shift holds"
echo "EVIDENCE-CLAIM holds"
