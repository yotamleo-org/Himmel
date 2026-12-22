#!/usr/bin/env bash
# verify: feature
# mutate: scripts/config-ui/status-db.ts::if (t.state === "wrapped"
# tools: bun
# evidence: GET /api/status of the config UI server (served by Bun, https://bun.com/docs/api/http) reads a populated himmel-state.db read-only and answers the exact stage counts, a ticket in the operator's UI name and the Needs you count the database holds, and the database file is byte-identical afterwards
# not-shown: the Status page drawn in a browser (the Playwright suite, https://playwright.dev, proves that on the station and in CI), the live station database, and macOS
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/config-ui/status-db.ts ] || fail "no status reader at this ref"
[ -f scripts/state/tests/status-fixture.mjs ] || fail "no state database fixture at this ref"
command -v bun >/dev/null 2>&1 || fail "no bun"
command -v node >/dev/null 2>&1 || fail "no node"
repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-13113.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
chmod 700 "$w"

echo "1. seed a scratch himmel-state.db with seven tickets, three pull requests, two holds and one queue document"
node scripts/state/tests/status-fixture.mjs "$w" >"$w/seed.json" || fail "the fixture could not seed the database"
db="$w/db/himmel-state.db"
[ -f "$db" ] || fail "the fixture left no database"
before="$(sha256sum "$db")" && [ -n "$before" ] || fail "no checksum of the database"

cat >"$w/check.ts" <<'TS'
import { readFileSync } from "node:fs";
import { join } from "node:path";
const [, , seedFile, repo] = process.argv;
const E = process["env"];
Object.assign(E, JSON.parse(readFileSync(seedFile, "utf8"))["env"]);
const { startServer } = await import(join(repo, "scripts/config-ui/server.ts"));
const token = "e".repeat(64);
const root = join(E["HIMMEL_TMP_ROOT"]!, "root");
await Bun.write(join(root, ".keep"), "");
const s = startServer({ onIdle: () => {}, port: 0, token, env: { PATH: E.PATH, HOME: E.HOME, HANDOVER_DIR: root, CONFIG_UI_IDLE_MS: "60000" } });
const url = `http://127.0.0.1:${s.port}/api/status`;
let bad = "";
const check = (name: string, got: unknown, want: unknown) => {
  const ok = JSON.stringify(got) === JSON.stringify(want);
  console.log(`   ${ok ? "ok  " : "FAIL"} ${name}: ${JSON.stringify(got)}`);
  if (!ok) bad += ` ${name}`;
};
try {
  check("no token", (await fetch(url)).status, 401);
  const j: any = await (await fetch(url, { headers: { "X-Himmel-Token": token } })).json();
  check("source", j.source.state, "ok");
  check("tickets", j.counts.total, 7);
  check("stages", Object.fromEntries(j.breakdown.stages.map((x: any) => [x.id, x.count])), { todo: 3, agent: 1, built: 0, review: 2, go: 0, done: 1 });
  check("PROJ-4 step", j.tickets.find((t: any) => t.key === "PROJ-4")?.stepLabel, "Waiting for the chief’s decision");
  check("Needs you", j.needs.items.map((i: any) => i.kind).sort(), ["chief-decision", "expired-hold", "unowned-pr"]);
  const { renderStatus } = await import(join(repo, "scripts/config-ui/public/status.js"));
  const html: string = renderStatus(j, { view: "breakdown", mode: "chain", bell: false });
  check("page row for PROJ-4", /data-ticket="PROJ-4".*?Waiting for the chief’s decision/.test(html), true);
} finally {
  s.stop();
}
process.exit(bad ? 1 : 0);
TS

echo "2. GET /api/status through the real server"
out="$(bun "$w/check.ts" "$w/seed.json" "$repo" 2>&1)"
rc=$?
printf '%s\n' "$out"
echo "   exit $rc"
[ "$rc" -eq 0 ] || fail "the endpoint did not answer what the database holds"

echo "3. the database file after the reads"
after="$(sha256sum "$db")" && [ -n "$after" ] || fail "no checksum of the database after the reads"
[ "$before" = "$after" ] || fail "the database changed while the page read it"
echo "   no change"
echo "EVIDENCE-CLAIM holds"
