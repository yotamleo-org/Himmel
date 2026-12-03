---
key: "HIMMEL-8707"
type: "Task"
status: "To Do"
statusCategory: "To Do"
priority: "High"
labels: ["operator-directed","phase:last-step","standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-11-02T04:18:42.907+0100"
updated: "2026-11-14T11:14:51.968+0100"
resolution: "Done"
resolved: "2026-11-11T02:35:32.328+0100"
sector: "Knowledge & steering"
links:
  blocks: []
  blocked_by: []
  relates: ["relates to HIMMEL-8715","relates to HIMMEL-8797"]
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-8707.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
---

# HIMMEL-8707: Knowledge & steering: sessions actually use the code graph, and we can see it

## Description

Impact
The operator pays to build a code graph that sessions rarely use. Last week: 109 graph queries in about 96 of 1,109 sessions, against 170,962 Bash calls, MCP tool never called. Tool health shows 2 calls, so nobody could see the real number. Sessions fall back to grep and spend more tokens on structure questions.
What
Count graph use correctly, teach every worker the query forms that work, and measure use for a week before more graph build work is judged worthwhile.
Why
Operator 2026-11-02: "we must first make sure we ACTUALLY use the graph ... it should make our work simpler ... we're just making the graph but never all on it." Chief trial: a sentence given to graphify query returned noise and missed secret-store.js; graphify explain on a symbol and graphify path between two files were exact and short. One trial only. Audit: specs/audits/NV-tool-health-and-secrets-audit-2026-11-02.md.
Plan
1. In the tool-call digest, count a tool behind bash, cd, env prefixes and rtk wrappers under its own name (graphify, qmd, rtk), so the Tool health CLI counts are real.
2. Put the working forms in the worker preface: graphify explain with a symbol and graphify path with two names, for questions about structure, callers and reach, with one line on when a sentence query fails.
3. Add a read-only report: graph queries per session and per query form over a window, plus the share of sessions that searched code without one.
4. Report the numbers to the operator after 7 days, with a keep, change or stop recommendation.
DoD
- A digest row: bash -c or cd-prefixed graphify counts as graphify, RED on main, GREEN after; the same for qmd and rtk.
- The worker preface names both forms and the suite pinning preface wording passes.
- The report prints per-form counts from a fixture, and on the station prints real numbers pasted in the PR body.
- A comment on this ticket 7 days after merge holds the measured use and the recommendation.
Agent detail
Files: scripts/eval/worker-digest/worker-digest.ts (:36-42, :40), docs/handover/worker-preface.md or its sections, a new report script under scripts/eval/. Related: HIMMEL-5315 (tools prove value), 5316 (10-11 inventory: 3.1 % of leg sessions), 5317 (A/B eval, Done), 5896 (nudge), 6469 (fused retrieval), 8703. Not in scope: graph extraction, tool-health.js, the MCP server.
Proof
The CLAUDE.md lines naming bash scripts/graphify/worker-graph.sh query|explain|path instead of the bare form, shown by diff; the removal of the retrieval nudge shown by grep retrieval-nudge returning no wiring in wire-hook-bash.mjs and .claude/settings.json; the graphify MCP entry gone once its wiring is found; the report script's output over the 7-day sessions showing the graph-use rate.

## Comments

### Yotam Leopold — 2026-11-02T04:21:48.524+0100

WORKER N5661 (wrapped)
PRs: none
Jira status: In Progress
last move: IN CI -> In Progress

### Yotam Leopold — 2026-11-02T06:08:48.519+0100

Still owed on this ticket after PR 4534 (the digest heads, the preface line and the report):
- The root CLAUDE.md graphify section still tells sessions to run a bare graphify query "<question>", the form that returns noise; it should name explain and path like the worker preface now does.
- scripts/hooks/retrieval-nudge.sh line 81 and scripts/hooks/block-graphify-egress.sh line 289 still carry the bare-query wording.
- The MCP removal the tool audit (NV-tool-health-and-secrets-audit-2026-11-02) assigns to this ticket.
- The 7-day comment with the measured use and a keep, change or stop recommendation. The report to run: bash scripts/eval/worker-digest/graph-use-report.sh --days 7.
PR 4534 is completes-ticket: no, so this ticket stays open for these.

### Yotam Leopold — 2026-11-02T09:12:40.101+0100

PR #4534 (yotamleo-org/Himmel) merged @ 7a8831fe1f551d18e3f8f832290e3ea9a96876e8 as a partial merge; the ticket is not complete. Remaining: not recorded in the PR body, see PR #4534.

### Yotam Leopold — 2026-11-02T09:13:00.590+0100

PR 4534 merged (squash 87df86c3a41ba355fd30595b38c97ced8f6042fc). Digest heads, the preface line and the read-only graph-use report (graph, qmd and graph-qmd bullet tables, with answered-call columns) are on main. The ticket stays open for the 7-day comment with the measured use and a keep, change or stop recommendation; residuals are on HIMMEL-8797 and HIMMEL-8715.

### Yotam Leopold — 2026-11-03T04:22:16.949+0100

From the HIMMEL-8710 tool audit (specs/audits/HIMMEL-8710-tool-status-audit-2026-11-02.md), three small no-money graphify fixes belong here:
1. Point CLAUDE.md at the working graph command (CLAUDE.md:95,98). Bare graphify fails in a worktree with "graph file not found"; bash scripts/graphify/worker-graph.sh query|explain|path works. The same rule asks for graphify update . after changes (about 40 native and 134 claudex calls in 7 days) though an hourly cadence already does it. About 5 minutes.
2. Remove the retrieval nudge (scripts/hooks/retrieval-nudge.sh, wire-hook-bash.mjs:202, .claude/settings.json:465). 631 firings of 505 B; it fired in 711 native and 6 claudex sessions, and a graph call followed within 3 turns for only 6 of 69 native and 1 of 105 claudex calls. The audit's estimate: about 3 USD a week; scripts/hooks/CLAUDE.md says additionalContext does not produce compliance. About 20 minutes.
3. Remove the graphify MCP: 0 calls on both lanes, listed in 184 sessions. Where it is wired is unverified (the audit's read of ~/.claude.json was denied). About 2 minutes.
Also noted by the audit: worker-graph.sh:66 defaults to an 8,000 token budget on purpose (:11); claudex query p50 is 22 KB against 3.4 KB native, about 33 USD a week API-equivalent on a subscription, so not cash.

### Yotam Leopold — 2026-11-04T21:54:57.972+0100

PR #4701 (yotamleo-org/Himmel) merged @ 6c8f988cf491519d8710dab8753f5c2d34c38a62 as a partial merge; the ticket is not complete. Remaining: the 7-day measured-use comment with the keep, change or stop recommendation (ticket DoD item 4, posted by the chief around 11-09), and the quoted-echo overcount in the graph-use report: deferred → HIMMEL-8715.; Remaining: the 7-day measured-use comment with the keep, change or stop recommendation (ticket DoD item 4, posted by the chief around 11-09), and the quoted-echo overcount in the graph-use report: deferred → HIMMEL-8715.
