#!/usr/bin/env bash
# evidence: The model of the Status page, run by Bun (https://bun.com/docs/runtime), lists the rows of the recorded order of work in the record's order, each with the state the page can know, "waits" only for a ticket with an open blocker or a hold, and no state word for a ticket with no sign either way
# not-shown: the record read from disk, the page drawn in a browser (the Playwright suite, https://playwright.dev, and the status suites prove those), and the live station sources
# verify: feature
# tools: bun
# mutate: scripts/config-ui/status-model.ts::order: order ?? null,
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
command -v bun >/dev/null || fail "bun is not installed"

js="$(cat <<'JS'
const { buildStatus } = await import(process.env.MODEL);
const issue = (sn, cat, res, blockedBy = []) => ({ k: 0, p: "PROJ", sn, cat, res, fv: [], labels: [], sector: "", upd: "", title: sn, blockedBy, type: "Task", priority: "", parent: null, created: "" });
const issues = new Map([["PROJ-1", issue("Done", "Done", "Done")], ["PROJ-2", issue("To Do", "To Do", "", ["PROJ-3"])], ["PROJ-3", issue("To Do", "To Do", "")], ["PROJ-4", issue("To Do", "To Do", "")]]);
const rows = [["Third thing", ["PROJ-3"]], ["Blocked thing", ["PROJ-2"]], ["Held thing", ["PROJ-4"]],["Finished thing", ["PROJ-1"]]].map(([title, keys]) => ({ title, keys }));
const src = { state: "ok" };
const { model } = buildStatus({ jira: { issues, versions: [], current: null }, db: { prs: [], queue: [], holds: [{ ticket: "PROJ-4", kind: "operator" }], tickets: [], openSubtasks: new Map(), partial: new Set() },
  git: null, t3: [], workers: null, promises: null, owed: null, github: null, order: { title: "Order", rows }, slug: null,
  sources: Object.fromEntries(["jira", "db", "git", "t3", "workers", "promises", "owed", "github"].map((k) => [k, src])) }, null, 0);
for (const r of model.order?.rows ?? []) console.log(`${r.title}: ${r.state ?? "no word"}`);
JS
)"
got="$(MODEL="$PWD/scripts/config-ui/status-model.ts" bun -e "$js")" || fail "the model could not be run"
echo "${got:-no order of work}"
[ "$got" = "Third thing: no word
Blocked thing: waits
Held thing: waits
Finished thing: merged" ] || fail "the order of work is not the record's rows with the states the page can know"
echo "EVIDENCE-CLAIM holds"
