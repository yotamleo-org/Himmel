# Working in Himmel with Claude Code

Apply the user's scope. Read local instructions when working in their directory.
Use the active vault's own instructions for vault work.

## Changes and shipping

Work in a worktree. Put the ticket ID in every conventional commit and PR, and
the `Platforms tested:` and `Security reviewed:` trailers in the first commit.
Use a follow-up commit for corrections.

- Land changes via PR with ≥1 approval, never a direct push. [enforced: no-push-to-main]

Find impacted tests with `bash scripts/cr/impacted-suites.sh`.

When working from a brief, follow its named chief, lane chief or sub-chief and Writes scope.
Push and open the scoped PR after `/pr-check` when your grants allow it. Report
`READY` and wait for the chief's fresh GO for that PR and head. Follow the
lane's merge procedure. Without a brief, obtain user authorization for external
writes. Rule changes, scope changes, guard relaxations and hard floors go to
the operator. Follow standing rule 18 in `docs/handover/running-a-chief.md`.

## Claude Code sessions

If your tool list has no Grep or Glob, never call them; search through Bash with `git grep`, `rg`, `git ls-files` or `find -maxdepth`.

### Claude invocation billing
Subscription-authenticated `claude -p`/`--print`/`--bg` draws the SAME 5-hour /
weekly budget as interactive use. Unattended sites preflight with
`scripts/lib/usage-preflight.sh`, parse `--output-format json`, and declare an
explicit `--permission-mode` (never `bypassPermissions`).
Detail: `docs/internals/enforcement.md#claude-invocation-billing`.

### Subagent policy
Delegate only what is independent and sizeable; never spawn a subagent to verify your own
work (reviewing a diff you did not author is independent review). Brief every child fully:
a fresh child inherits no conversation. **Every dispatch names an explicit model**, and its effort where the
Agent tool offers one, except a `fork`, which names neither; an untyped helper's prompt opens
`ROUTE: <kind>` (decision 1618); raise *effort* before tier.
A specified edit list ending in a machine check names haiku at medium effort. Inline
implementation on a top-tier parent is the anti-pattern. [enforced: orchestrator-inline-guard]
Escalate, not top-down: an Opus parent spawns a Fable child for the one hard call, its prompt
opening `ROUTE: hard-call <authority>` and carrying `ESCALATION: <reason>`; work above your tier is returned.
A helper whose model or effort differs from its `ROUTE:` line is denied. [enforced: guard-subagent-model]
A T3 thread's first message opens `ROUTE: <kind>` and its launch names a model and its effort option per `scripts/lanes/route.mjs` (decision 1618); a launch without them is refused. [enforced: guard-t3-route]
For quota-based lane selection, see `docs/internals/lane-calibration.md`.
haiku is a leaf and never spawns. [enforced: guard-subagent-model] Single-writer (many
readers, ONE writer). Every dispatch carries a RETASK block with a fresh nonce; a revision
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
In Claude Code, issue each search alone so a hook rewrite can run. For structural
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
