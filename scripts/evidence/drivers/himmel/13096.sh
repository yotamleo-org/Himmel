#!/usr/bin/env bash
# evidence: sourcing scripts/lib/go-step-record.sh and calling go_step_record writes the go-signed then merged GO pipeline steps for a PR head into the state db, a repeat of a step collapses, and a missing ticket or an unknown step records nothing and still exits 0; its HIMMEL_GO_STEP_OFF off-switch has a tier row, so the bypass tier check does not report it; test runs written as rows into a scratch state database reach the answer of the Status page for their own ticket, run by Bun (https://bun.com/docs/runtime), newest first and no more than ten of them with the count of all, while the overview carries none, and only a green run of a clean commit with exit code 0 and a recorded log counts as proven, and the ticket page draws the runs or says that none is recorded
# verify: feature
# tools: bun
# mutate: scripts/config-ui/status-runs.ts::const proven =
# not-shown: the owed-proof reconciliation backfill, the auto-go and owe callers and the Jira close guard, which land in a later slice (https://nodejs.org/api/sqlite.html); the live database, the import that writes the run rows, and the page drawn in a browser (the Playwright suite, https://playwright.dev, drives that)
set -uo pipefail

cd "${EVIDENCE_REPO:-.}" || exit 2
command -v bun >/dev/null 2>&1 || { echo "setup: no bun"; exit 2; }
ROOT=$(mktemp -d "${TMPDIR:?}/gostep2.XXXXXX") || exit 2 # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$ROOT"' EXIT
mkdir -p "$ROOT/home"; chmod 700 "$ROOT/home"
export HOME="$ROOT/home" HIMMEL_TMP_ROOT="$ROOT" HIMMEL_STATE_DB_DIR="$ROOT/state" HIMMEL_STATE_NOW=2026-12-01T10:00:00.000Z
unset HIMMEL_GO_STEP_OFF
HEAD40=$(printf 'b%.0s' $(seq 40))
cli() { node scripts/state/himmel-state.mjs "$@"; }
claim="go_step_record did not record the GO steps as claimed"
fail() { echo "$1"; echo "EVIDENCE-CLAIM fails: $claim"; exit 1; }

eval "$(sed -n '/^TIER_SWITCH_RE=/p;/^tier_unrowed() {/,/^}/p' scripts/station-ops/test-bypass-launchd.sh)"
unrowed=$(tier_unrowed "$PWD" "$PWD/scripts/station-ops/bypass-flag-tiers.tsv") || fail "the tier scan did not run"
case "$unrowed" in *find-failed*|*HIMMEL_GO_STEP_OFF*) fail "tier scan: $unrowed" ;; esac

[ -r scripts/lib/go-step-record.sh ] || fail "scripts/lib/go-step-record.sh is missing"
# shellcheck source=scripts/lib/go-step-record.sh
. scripts/lib/go-step-record.sh
cli enable >/dev/null || fail "enable failed"

go_step_record T-9 12 "$HEAD40" go-signed
go_step_record T-9 12 "$HEAD40" go-signed
go_step_record T-9 12 "$HEAD40" merged
rc=0; go_step_record "" 13 "$HEAD40" ready || rc=$?
rc2=0; go_step_record T-8 13 "$HEAD40" approved || rc2=$?
list=$(cli go-step list)
echo "$list"
[ "$rc" -eq 0 ] || fail "an empty ticket did not exit 0"
[ "$rc2" -eq 0 ] || fail "an unknown step did not exit 0"
[ "$(printf '%s' "$list" | jq -c '[.[] | [.ticket, .pr, .step, .steps]]')" = '[["T-9",12,"merged",["go-signed","merged"]]]' ] || fail "the state db does not hold exactly the go-signed and merged steps for T-9 PR 12"

claim="a ticket does not show its recorded test runs as claimed"
unset HIMMEL_STATE_NOW HIMMEL_STATE_DB_DIR HIMMEL_TMP_ROOT
w="$(mkdir "$ROOT/runs" && cd "$ROOT/runs" && pwd -P)" || { echo "setup: no scratch directory"; exit 2; }
cat >"$w/runs.ts" <<'TS'
import { join } from "node:path";
const [, , dir, repo] = process.argv;
const { openWriter, transact } = await import(join(repo, "scripts/state/db.mjs"));
const { HEAD, seedStatusDb } = await import(join(repo, "scripts/state/tests/status-fixture.mjs"));
const { createStatusReader } = await import(join(repo, "scripts/config-ui/status-reader.ts"));

const seeded = seedStatusDb(dir);
const good = { ticket: "PROJ-1", commit: HEAD, dirty: false, place: "vm-1", rc: 0, suites: ["a.sh"], results: { "a.sh": "PASS" }, sha256: "c".repeat(64), for: "unit" };
const runs = [
  ...Array.from({ length: 6 }, (_, i) => [`older-${i}`, "red", { ...good, rc: 1 }] as const),
  ["clean", "green", good],
  ["uncommitted", "green", { ...good, dirty: true }],
  ["no-log", "green", { ...good, sha256: "" }],
  ["exit-1", "green", { ...good, rc: 1 }],
  ["failed", "red", { ...good, rc: 1, results: { "a.sh": "FAIL" } }],
] as const;
const db = openWriter(seeded.dbPath);
try {
  transact(db, (tx: any) => runs.forEach(([run_id, state, data], i) => {
    const id = `r-${901 + i}`, row = { subject: id, actor: "import-runs", actor_role: "cron", trust: "exec", source: "row" };
    const opened = tx.append({ ...row, kind: "row.open", source_key: `row-${id}-0-open`, body: { id, type: "run", data: { ...data, run_id, started: `2026-12-25T${String(i).padStart(2, "0")}:00:00.000Z` } } });
    tx.append({ ...row, kind: "row.set", source_key: `row-${id}-${opened.id}-${state}`, body: { id, prev: opened.id, state } });
  }), { rows: true });
} finally { db.close(); }

const reader = createStatusReader({ env: seeded.env, senv: () => seeded.env, repo: seeded.env.HOME, now: () => Date.now(), redact: (x: string) => x });
for (const key of ["PROJ-1", "PROJ-2"]) {
  const t = await reader.ticket(key);
  if (!t?.runs) throw new Error(`${key} has no answer about runs`);
  const shown = t.runs.list.slice(0, 5).map((r: any) => `${r.runId} ${r.state} ${r.proven ? "proven" : "not proven"}`).join(", ");
  console.log(`${key}: ${t.runs.list.length} of ${t.runs.total}${shown ? `: ${shown}` : ""}`);
}
console.log(JSON.stringify(await reader.read()).includes("older-") ? "overview: carries runs" : "overview: no runs");
process.exit(0);
TS

echo "eleven runs of PROJ-1 in a scratch database, none of PROJ-2"
out="$(bun "$w/runs.ts" "$w" "$PWD" 2>&1)" || fail "the runs could not be read: $out"
printf '%s\n' "$out"
want="PROJ-1: 10 of 11: failed red not proven, exit-1 green not proven, no-log green not proven, uncommitted green not proven, clean green proven
PROJ-2: 0 of 0
overview: no runs"
[ "$out" = "$want" ] || fail "the ticket does not carry its runs as they were recorded"

echo "the ticket page"
page="$(bun test ./scripts/config-ui/tests/status-runs.test.ts -t "the ticket page draws" 2>&1)" || fail "the ticket page does not draw the runs: $page"
grep -q '1 pass' <<<"$page" || fail "the test of the ticket page did not run: $page"
echo "EVIDENCE-CLAIM holds"
