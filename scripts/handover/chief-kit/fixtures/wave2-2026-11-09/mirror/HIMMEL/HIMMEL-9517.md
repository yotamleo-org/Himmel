---
key: "HIMMEL-9517"
type: "Task"
status: "To Do"
statusCategory: "To Do"
priority: "Medium"
labels: ["operator-directed","phase:design"]
fixVersions: ["v1.1.3"]
parent: "HIMMEL-6212"
created: "2026-11-07T05:40:50.769+0100"
updated: "2026-11-14T11:15:22.341+0100"
resolution: "Done"
resolved: "2026-11-11T02:58:25.985+0100"
sector: "Knowledge & steering"
links:
  blocks: []
  blocked_by: []
  relates: ["relates to HIMMEL-9727","relates to HIMMEL-9745","relates to HIMMEL-9781","relates to HIMMEL-9799","relates to HIMMEL-9824"]
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-9517.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
---

# HIMMEL-9517: Knowledge & steering: search refreshes after a merge, priced and proven by a staleness eval

## Description

Impact
After a merge nothing refreshes search or the graph: qmd waits for 05:00, code structure for the next hour and graph descriptions for 13:20, so workers can read stale answers. Nobody can say what that staleness costs or what each refresh costs, and the graph users receive from upstream can lag as well.
What
qmd and the code-structure graph refresh incrementally after a merge. An eval measures what stale retrieval costs, and a cost report prices each refresh, so the paid description pass runs on evidence. The vault's retrieval route is decided from the same evidence.
Why
Operator 11-07, decisions 774 and 775: "we should have a qmd/graphify after merge, but its incermental", "qmd/graph has nothing without good evals", "we must check our costs here", "we push the graph to upstream for the users", and whether luna is better with AST or with qmd plus rerank only.
Plan
1. Cost report: time, tokens and account for each of qmd reindex, embed, code-structure graph, graph descriptions and publish, from their logs over 14 days. Name which account or subscription each one draws.
2. Refresh qmd and the code-structure graph after a merge, debounced, bounded and under load limits.
3. Eval: add a staleness arm (index behind main against current) and record whether a route was really called, on himmel and luna questions.
4. Vault: compare qmd plus rerank, AST and both on luna questions; rule from the numbers.
5. Publish: how far the upstream graph users fetch lags main, and whether it should follow the merge refresh.
DoD
- The cost table is on this ticket and on HIMMEL-9264's page data map.
- A merge refreshes qmd and code structure within a stated bound; a test covers the debounce and a failed refresh.
- The staleness arm gives a number with its interval.
- A written vault ruling with its numbers, for the operator.
- Upstream graph lag is measured, with a stated target.
Proof
Slice 1: the cost table pasted on this ticket with each row's source log named. Later slices: test output for the debounce and a failed refresh, the staleness number with its interval, and the measured upstream graph lag.
Agent detail
Refresh surfaces: scripts/handover/chief-kit/station-sync.sh, worker-event.sh, scripts/luna/qmd-reindex.sh, scripts/graphify/graph-cadence.sh, refresh-graph-map.sh. Eval: specs/audits/HIMMEL-9264-eval-where-we-stand-2026-11-05.md, epic HIMMEL-6212, census tickets HIMMEL-9311 to 9313. Paid or subscription-drawing runs need a sized OK first; no auto API use beyond the graph pass (decisions 525, 740). The 11-07 hand run of graph descriptions went through claude-cli, not account C: explain that. Eval and critic work syncs with HIMMEL-9032 first. Split into slices at the plan.

## Comments

### Yotam Leopold — 2026-11-07T05:41:23.989+0100

[release-ruling R-v1.1.3-3126] RULING R-v1.1.3-3126 Q-v1.1.3-3227 INTAKE HIMMEL-9517 add backlog→v1.1.3 ADMIT current sector=Knowledge & steering — receipt: Operator ruling: HIMMEL-9517 is added from backlog to v1.1.3 under O-v1.1.3-0321 (decision 775), whose keys, op and versions cover this request exactly. This newer, key-specific record takes the ticket past the older O-v1.1.3-0067 stop for this key only. It is a Medium task in To Do with no fixVersion. The placement rests on that record alone, as the evidence is empty. This ruling places the ticket only and does not rule on the record's open question of AST or qmd plus rerank for the vault, or on the handling of the graph users receive from upstream. No ruling or baseline in this input is in effect for this key and version, so this supersedes nothing.
Authority: operator O-v1.1.3-0321. Audit copy; the release ledger is the record.

### Yotam Leopold — 2026-11-07T06:12:02.298+0100

WORKER N5901 (idle)
PRs: #5189@d34e5021a
Jira status: IN CI
last move: In Review -> IN CI

### Yotam Leopold — 2026-11-07T06:21:15.161+0100

Slice 1 cost report (read-only), 14 days 2026-10-24 to 2026-11-07, 1079 merges (about 77 per day). Full report: luna/handovers/yotamleo/himmel/specs/audits/HIMMEL-9517-refresh-cost-report-2026-11-07.md. [M] = measured, [E] = estimated, [no log] = no record.
| Step | Runs per day | Wall time | Tokens | USD | Draws | Source log | |---|---|---|---|---|---|---| | qmd reindex | 12 until 10-29, then 1 per day (76 total) [M] | healthy median 28 to 73 s; 10-30..11-07 mean 317 s; one error run 2519 s on 10-25 [M] | none | 0 | nothing billed | ~/.himmel/flow-runs.jsonl (flow qmd-reindex) | | qmd embed | same fires; most embed nothing [M] | 8892 chunks in 15m44s, 2326 in 3m18s, 187 in 33s (the 3 embeds in the kept logs) [M] | [no log] | [no log] | separate OpenRouter key (qwen3-embedding-8b); not A, B, C or the subscription | ~/.claude/qmd-cadence/qmd-reindex.log and .log.prev (last two fires only) | | Code-structure build | 24 per day (hourly) [M] | median 37 to 47 s healthy; 923 to 1164 s on 11-01..11-05, 81 to 94 s on 11-06/07 [M] | 0 | 0 | nothing billed | ~/.himmel/flow-runs.jsonl (flow graphmap-ast-himmel) | | Graph descriptions pass | 34 semantic rows: 4 to 6 per day on 10-24..10-29, none 10-30..11-04, 1 on each of 11-05 and 11-06 [M] | batch is async and untimed [no log] | in 13,293,740, out 6,882,515 [M] | $50.52 at batch price, $143.12 at list price, about $3.61 per day [M, E] | API batch, HIMMEL_API_ACCOUNT=auto (A, then B, then C) | graphify-out/semantic-runs.jsonl | | Publish | 12 per day to 11-04, then 6, 5, 1; cron is now 35 */6 [M] | healthy 42 to 52 s; 11-01..11-03 about 930 to 1090 s; 15 failed fires [M] | as above | as above; the push costs 0 | as above | luna/handovers/.graph-cadence/ledger.jsonl and ~/.himmel/flow-runs.jsonl (flow graph-publish-himmel) |
Account for the 11-07 hand run. scripts/luna/graphmap-cadence.sh:356 sets BACKEND="claude-cli", reached through ~/.claude/graphmap-cadence/graphmap-himmel.sh. scripts/graphify/refresh-graph-map.sh:246-259 refuses claude-api, so account C is unreachable on that path. It draws the claude-cli subscription (5-hour and weekly bank), logged in with the OAuth token file.
Staleness windows today (crontab): qmd up to 24 h (05:00); code structure up to 1 h (:15); descriptions and publish up to 6 h (35 */6); claude-cli refresh 13:20 local.
After a merge today: nothing refreshes an index. station-sync.sh updates the station and worker-event.sh emits the event only.
Per merge if a refresh followed each one [E]: about 1.2 changed files per merge; graph descriptions about $0.05 at batch price ($0.13 at list); about 13k tokens in and 7k out; qmd update about 25 to 60 s; qmd embed a few seconds, USD unknown; code-structure build about 40 s healthy but about 1000 s in the slow state (about 21 h per day at 77 merges). The real increase is files re-described between passes, which is unmeasured.
Three missing logs (named so a later slice can add them):
1. Account per graph batch. The $50.52 is in no api-credit ledger row; it should be a field in semantic-runs.jsonl or rows in ~/.himmel/state/api-credit/launches.jsonl. Account A is likely first and C only by inference from the 11-06 "account A credit exhausted" retries.
2. OpenRouter USD for qmd embed. Nothing on the station stores it; read it from the OpenRouter dashboard for the QMD key.
3. Subscription tokens for the claude-cli graph runs. They should be in the refresh run's own output or the claude-cli session JSONL; the graph-cadence ledger carries no token fields for them.
Also not investigated: why the hourly build and publish took about 1000 s on 11-01..11-05.
