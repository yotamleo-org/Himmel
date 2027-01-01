#!/usr/bin/env bash
# verify: feature
# mutate: scripts/config-ui/status-model.ts::if (!isOpen(bucket)) return bucket
# tools: bun
# evidence: GET /api/status of the config UI server (served by Bun, https://bun.com/docs/api/http) shows a ticket as done exactly when the Jira copy says so, also where himmel-state.db says the opposite, still takes the work step of an open ticket from the database, takes failing checks and conflicts of a pull request from GitHub, lists each open need once, calls a pull request ownerless only when no ticket, thread or bot has it, carries every field the page is typed for, and leaves every byte of the database file unchanged; the server hands out each module the page loads
# not-shown: a live answer of GitHub (a stub answers as gh, https://cli.github.com), the Status page drawn in a browser (the Playwright suite, https://playwright.dev, proves that on the station and in CI), the live station sources, and macOS
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/config-ui/status-model.ts ] || fail "no status model at this ref"
[ -f scripts/state/tests/status-fixture.mjs ] || fail "no state database fixture at this ref"
command -v bun >/dev/null 2>&1 || fail "no bun"
command -v node >/dev/null 2>&1 || fail "no node"
repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-13113.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
chmod 700 "$w"

echo "1. seed a scratch himmel-state.db and a Jira copy that disagree: PROJ-1 is live in the database and Done in Jira, PROJ-5 is wrapped in the database and To Do in Jira"
node scripts/state/tests/status-fixture.mjs "$w" >"$w/seed.json" || fail "the fixture could not seed the database"
node scripts/state/tests/status-fixture.mjs "$w" sources >"$w/sources.json" || fail "the fixture could not seed the Jira copy"
[ -f "$w/jira-copy/PROJ-1.md" ] || fail "no Jira copy fixture at this ref"
cat >"$w/gh-prs.json" <<'JSON'
[{"number":12,"headRefName":"proj-2-review","title":"feat: [PROJ-2] count","mergeable":"MERGEABLE","statusCheckRollup":[{"name":"unit","status":"COMPLETED","conclusion":"FAILURE"}]},
 {"number":13,"headRefName":"proj-3-draft","title":"feat: [PROJ-3] repeat","mergeable":"CONFLICTING","statusCheckRollup":[]},
 {"number":14,"headRefName":"stray","title":"docs: [PROJ-11] a line","mergeable":"MERGEABLE","statusCheckRollup":[]}]
JSON
cat >"$w/bucket/owed.jsonl" <<'JSON'
{"op":"add","id":"o1","kind":"step","key":"PROJ-7","actor":"operator","text":"PROJ-7 PR #41: The calendar prints on one page: owed → operator by 2026-01-02"}
{"op":"add","id":"o2","kind":"ruling","actor":"operator","action":"notify","source_id":"o1","text":"PROJ-7: PROJ-7 PR #41: The calendar prints on one page: owed → operator by 2026-01-02"}
{"op":"add","id":"o3","kind":"ruling","actor":"operator","action":"notify","source_id":"o0","text":"PROJ-6: o0 waits on a mail need (operator)"}
JSON
db="$w/db/himmel-state.db"
[ -f "$db" ] || fail "the fixture left no database"
before="$(sha256sum "$db")" && [ -n "$before" ] || fail "no checksum of the database"

cat >"$w/check.ts" <<'TS'
import { readFileSync } from "node:fs";
import { join } from "node:path";
const [, , dir, repo] = process.argv;
const seed = (name: string) => JSON.parse(readFileSync(join(dir, name), "utf8"))["env"];
const { startServer } = await import(join(repo, "scripts/config-ui/server.ts"));
const token = "e".repeat(64);
const root = join(dir, "root");
await Bun.write(join(root, ".keep"), "");
const { PATH } = process["env"];
const s = startServer({ onIdle: () => {}, port: 0, token, env: { PATH, NODE_ENV: "test", HANDOVER_DIR: root, CONFIG_UI_IDLE_MS: "60000", HIMMEL_STATUS_OPERATOR_VIEW: "on", ...seed("seed.json"), ...seed("sources.json") } });
const site = `http://127.0.0.1:${s.port}/`, url = `${site}api/status`;
const headers = { "X-Himmel-Token": token };
let bad = "";
const check = (name: string, got: unknown, want: unknown) => {
  const ok = JSON.stringify(got) === JSON.stringify(want);
  console.log(`   ${ok ? "ok  " : "FAIL"} ${name}: ${JSON.stringify(got)}`);
  if (!ok) bad += ` ${name}`;
};
try {
  check("no token", (await fetch(url)).status, 401);
  check("no token for the start view", (await fetch(`${url}?part=start`)).status, 401);
  const get = async (query: string) => {
    let m = await (await fetch(url + query, { headers })).json() as any;
    for (let i = 0; i < 300 && m.owed?.reading; i++) { await Bun.sleep(50); m = await (await fetch(url + query, { headers })).json(); }
    return m;
  };
  const open = await get(""), closed = await get("?part=closed");
  const step = (list: any[], key: string) => list.find((t: any) => t.key === key)?.step ?? null;
  check("sources", [open.sources?.jira?.state, open.sources?.db?.state], ["ok", "ok"]);
  check("PROJ-1, live in the database and Done in Jira", [step(open.tickets, "PROJ-1"), step(closed.tickets, "PROJ-1")], [null, "done/merged"]);
  check("PROJ-5, wrapped in the database and To Do in Jira", [step(open.tickets, "PROJ-5"), step(closed.tickets, "PROJ-5")], ["todo/part", null]);
  check("PROJ-8, dropped in Jira", step(closed.tickets, "PROJ-8"), "done/dropped");
  check("PROJ-2, a failing check on GitHub and a worker record that still says running", step(open.tickets, "PROJ-2"), "checks/failing");
  check("PROJ-3, a pull request that conflicts", step(open.tickets, "PROJ-3"), "review/conflict");
  check("needs that are ready, with none for a row that names no next step", open.asks.map((a: any) => a.key), []);
  check("Fleet health, from an open row, its receipt and the receipt of a closed row", open.notReady.map((a: any) => [a.key, a.text]), [["PROJ-7", "The calendar prints on one page"]]);
  check("ownerless pull requests, with #14 naming PROJ-11 in its title alone", open.notes.filter((n: any) => n.id === "unowned-prs"), []);
  check("counts", [open.counts.total, open.counts.done, open.counts.open, open.counts.dropped], [9, 1, 8, 1]);
  let typed = /export type StatusModel = \{([\s\S]*?)\n\};/.exec(readFileSync(join(repo, "scripts/config-ui/status-types.ts"), "utf8"))![1];
  while (/\{[^{}]*\}/.test(typed)) typed = typed.replace(/\{[^{}]*\}/g, "");
  check("fields the type names and the answer lacks", [...typed.matchAll(/(\w+):/g)].map((m) => m[1]).filter((f) => !(f in open)), []);
  const files = ["app.js"], refused: string[] = [];
  for (const f of files) {
    const r = await fetch(site + f, { headers });
    if (!r.ok) { refused.push(f); continue; }
    for (const m of (await r.text()).matchAll(/(?:from|import)\s*\(?\s*"\.?\/([\w-]+\.js)"/g)) if (!files.includes(m[1])) files.push(m[1]);
  }
  check("Status modules reached from app.js", files.filter((f) => f.startsWith("status")).map((f) => f.slice(0, -3)).sort(),
    ["status", "status-alerts", "status-breakdown", "status-dropped", "status-flow-list", "status-gates", "status-items", "status-live", "status-notes", "status-now", "status-page", "status-phases", "status-start", "status-ticket", "status-waves", "status-workflow"]);
  check("modules refused", refused, []);
} finally {
  s.stop();
}
process.exit(bad ? 1 : 0);
TS

echo "2. GET /api/status and the modules of the page through the real server"
out="$(bun "$w/check.ts" "$w" "$repo" 2>&1)"
rc=$?
printf '%s\n' "$out"
echo "   exit $rc"
[ "$rc" -eq 0 ] || fail "a check above does not hold"

echo "3. the database file after the reads"
after="$(sha256sum "$db")" && [ -n "$after" ] || fail "no checksum of the database after the reads"
[ "$before" = "$after" ] || fail "the database changed while the page read it"
echo "   no change"
echo "EVIDENCE-CLAIM holds"
