# Working in Himmel with Claude Code

Apply the user's scope. Read local instructions when working in their directory.
Use the active vault's own instructions for vault work.

## Changes and shipping

Work in a worktree. Put the ticket ID in every conventional commit and PR, and
the `Platforms tested:` and `Security reviewed:` trailers in the first commit.
Use a follow-up commit for corrections.

- Land changes via PR with ≥1 approval, never a direct push. [enforced: no-push-to-main]
- T3's `pull_request_create`, `pull_request_review` and `pull_request_merge` are refused here. Create: `gh pr create` (chief's worker: `bash scripts/lanes/worker-pr-open.sh <title-file> <body-file>`), then `link_pull_request`. Review: `gh pr review <pr>`. Merge: a chief runs `bash scripts/handover/merge-on-green.sh <pr> --go <GO file>`; its worker sends READY; else the operator merges. [enforced: guard-t3-thread-tools]

Find impacted tests with `bash scripts/cr/impacted-suites.sh`.

When working from a brief, follow its named chief, lane chief or sub-chief and Writes scope.
Push and open the scoped PR after `/pr-check` when your grants allow it. Report
`READY` and wait for the chief's fresh GO for that PR and head. Follow the
lane's merge procedure. Without a brief, obtain user authorization for external
writes. Rule changes, scope changes, guard relaxations and hard floors go to
the operator. Follow standing rule 18 in `docs/handover/chief-sections/dispatching-workers.md`.

## Claude Code sessions

### Claude invocation billing
Subscription-authenticated `claude -p`/`--print`/`--bg` draws the SAME 5-hour /
weekly budget as interactive use. Unattended sites preflight with
`scripts/lib/usage-preflight.sh`, parse `--output-format json`, and declare an
explicit `--permission-mode` (never `bypassPermissions`).
Detail: `docs/internals/enforcement.md#claude-invocation-billing`.
Banks: `scripts/lanes/lanes.json`, routed by `scripts/lanes/route.mjs`.

### Subagent policy
Delegate only what is independent and sizeable; never spawn a subagent to verify your own
work (reviewing a diff you did not author is independent review). Brief every child fully:
a fresh child inherits no conversation. **Every dispatch names an explicit model**, and its effort where the
Agent tool offers one, except a `fork`, which names neither. A helper prompt
opens `ROUTE: <kind>`; `scripts/lanes/route.mjs` recommends a model and effort for it (decision 2074).
Any model may summon any model, any family, any tier: a call off the recommendation carries a line
`REASON: <why>`, logged for review. A helper off its recommendation with no reason is denied. [enforced: guard-subagent-model]
A T3 thread's first message opens `ROUTE: <kind>` and its launch names a model and its effort option per `scripts/lanes/route.mjs` (decision 1618); a launch without them, or off the recommendation, passes only with a line `REASON: <why>`. [enforced: guard-t3-route]
Raising effort on one model is not a tier change. A reason never lifts a budget cap or an egress block. Inline
implementation on a top-tier parent is the anti-pattern. [enforced: orchestrator-inline-guard]
Lane choice: `docs/internals/lane-calibration.md`. One worktree per agent.
Single-writer (many readers, one writer). Every dispatch carries a RETASK block with a fresh nonce; a revision
arrives only as a direct message quoting it (a narrowing or halt needs no token), never
widens permissions (`docs/internals/retask-channel.md`).

## WORKFLOWS

Use `/handover` for handover records.

- Operator reference docs → the owning repo's `docs/`; vault stays in luna. [prose]
- Public decision records → `docs/decisions/` (context, decision,
  consequences); internal specs, plans and rejections → the state repo bucket
  `specs/<type>/`, never himmel `docs/`. [enforced: docs-decision-records]

On compaction,
carry forward the ticket, branch, worktree, dirty or committed state, first-commit
trailers, review owed, unresolved findings and remaining steps.

For content lookup, run `bash scripts/lib/qmd-bounded.sh query -c <name> "<question>"`.
Batch independent searches and reads into one response. For structural
questions, use the graph instructions below. Extract only from scratchpad copies.

For Jira, run `node <primary-checkout>/scripts/jira/dist/index.js <op>` with
`JIRA_PROJECT_KEY` set. See `docs/internals/jira-plugin.md` for ticket shape.
For a gate denial, use `himmel-ops:stuck-playbook`. See
`docs/internals/claude-md-detail.md` for the full project rules.

## graphify

This project has a knowledge graph at graphify-out/ with god nodes, community structure, and cross-file relationships.

Rules:
- For codebase structure, before the first grep or read, run `bash scripts/graphify/worker-graph.sh explain|path "<symbol>"`: `explain X` for a concept, who sources X or what X sources; `path "<A>" "<B>"` only when every hop is in the graph. A query on a sentence is noise, and the bare graphify form fails in a worktree. These return a scoped subgraph, far smaller than GRAPH_REPORT.md or raw grep output.
- If graphify-out/wiki/index.md exists, use it for broad navigation instead of raw source browsing.
- Read graphify-out/GRAPH_REPORT.md only for broad architecture review or when explain/path do not surface enough context.
