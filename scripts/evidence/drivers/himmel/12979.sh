#!/usr/bin/env bash
# evidence: a ticket moved to another Jira project (Jira answers its old key with the new one) resolves as done under its old key, also when the new key is already tracked, so the jira source reads clean and the where-are-we refresh stamps its freshness marker instead of staying stale for days
# verify: fix
# mutate: scripts/where-are-we/collect.mjs::else for (const key of unmatched) query(['list', '--jql', `key in (${key})`], [key]);
# not-shown: the live Jira answer for a moved key, mocked here (https://developer.atlassian.com/), and the live digest age across 7 days
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/where-are-we/collect.mjs ] || fail "no collector"

out="$(node --input-type=module -e '
import { mkdtempSync, writeFileSync, existsSync } from "node:fs";
import { join } from "node:path";
import { tmpdir } from "node:os";
const collector = await import(join(process.cwd(), "scripts/where-are-we/collect.mjs"));
const { fold, inFlight } = await import(join(process.cwd(), "scripts/where-are-we/lib/fold.mjs"));
const { readRecords } = await import(join(process.cwd(), "scripts/where-are-we/lib/ledger.mjs"));
const dir = mkdtempSync(join(tmpdir(), "ev-12979-"));
const ledger = join(dir, "ledger.jsonl"), marker = join(dir, ".refreshed-at");
const old = "2026-12-01T00:00:00.000Z";
writeFileSync(ledger, ["OLD-1", "OLD-31", "NEW-19"].map((key) => JSON.stringify({ ts: old, source: "jira", kind: "ticket", key, status: "in-progress" })).join("\n") + "\n");
const moved = { "OLD-31": "NEW-19" };
const readPage = (request) => {
  if (!request.jql) return { issues: [], isLast: true };
  return { issues: [...new Set(request.jql.match(/(?:OLD|NEW)-\d+/g).map((key) => moved[key] ?? key))].map((key) => key.startsWith("NEW")
    ? { key, fields: { status: { name: "Backlog", statusCategory: { key: "new" } } } }
    : { key, fields: { status: { name: "In Progress", statusCategory: { key: "indeterminate" } } } }), isLast: true };
};
collector.main(["--ledger", ledger, "--now", "2026-12-19T00:00:00.000Z", "--marker", marker], { readers: {
  readJira: (keys) => collector.readJira(keys, { readPage }), readPRs: () => [], readWorktrees: () => "",
} });
const state = fold(readRecords(ledger));
console.log("in-flight: " + inFlight(state).map((it) => it.key).join(","));
console.log("OLD-31: " + (state.items["OLD-31"]?.status ?? "absent"));
console.log("jira errors: " + state.sources.jira.error_count);
console.log("marker stamped: " + existsSync(marker));
')" || fail "collector run failed"
echo "$out"

for want in "in-flight: OLD-1,NEW-19" "OLD-31: moved-to-new-19" "jira errors: 0" "marker stamped: true"; do
    printf '%s\n' "$out" | grep -qxF "$want" || fail "expected line: $want"
done
echo "EVIDENCE-CLAIM holds"
