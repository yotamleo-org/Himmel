#!/usr/bin/env bash
# verify: fix
# tools: bun
# mutate: scripts/config-ui/status-model.ts::openPrs: openPullRequests?.length ?? null,
# evidence: the Status model counts and lists every open pull request once from a saved GitHub list, including two for one ticket, a draft, a finished ticket and one without a ticket
# not-shown: a live GitHub read and browser layout. The Status browser journey exercises the expandable list.
set -u
command -v bun >/dev/null 2>&1 || { echo "setup: no bun"; exit 2; }
cd "${EVIDENCE_REPO:-.}" || exit 2
bun -e '
import { buildStatus } from "./scripts/config-ui/status-model.ts";
import { parsePrs } from "./scripts/config-ui/status-github.ts";
const github = parsePrs(JSON.stringify([
  { number: 31, title: "[PROJ-1] first" },
  { number: 32, title: "[PROJ-1] second", isDraft: true },
  { number: 33, title: "[PROJ-2] finished" },
  { number: 34, title: "no ticket" },
]));
const issues = new Map(["To Do", "Done"].map((sn, i) => ["PROJ-" + (i + 1), {
  sn, cat: sn, res: sn, fv: [], labels: [], blockedBy: [], title: sn,
}]));
const sources = Object.fromEntries(["jira", "db", "git", "t3", "workers", "promises", "owed", "github"].map(id => [id, { state: "ok", stale: false }]));
const { model } = buildStatus({ jira: { issues, current: null, versions: [] }, db: null, slug: "example/repo", github, sources }, null, 0);
const rows = model.openPullRequests ?? [];
console.log("GitHub numbers", [...github.keys()].join(", "));
console.log("Status total", model.counts.openPrs);
for (const p of rows) console.log(p.number, p.ticket ?? "no ticket", p.draft ? "draft" : p.step);
if (model.counts.openPrs !== 4 || rows.map(p => p.number).join() !== "31,32,33,34" || !rows[1].draft ||
    rows.map(p => p.ticket).join() !== "PROJ-1,PROJ-1,PROJ-2,") process.exit(1);
' || { echo "EVIDENCE-CLAIM fails: Status did not show the four open pull requests"; exit 1; }
echo "EVIDENCE-CLAIM holds"
