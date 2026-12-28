# Working in Himmel with Claude Code

Apply the user's scope. Read local instructions when working in their directory.
Vault work follows that vault's instructions.

<!-- shared-rules:start -->
## Changes and shipping

Work in a worktree. Every conventional commit and PR carries the ticket ID and
every commit a `Co-Authored-By:` model line. Put the `Platforms tested:` and
`Security reviewed:` trailers in a commit of the branch, best the first. Correct in a follow-up commit.
Small findings: fix or drop; ticket only user/safety risks.

Land changes via PR, never a direct push [enforced: no-push-to-main], after approval: the chief's signed GO or the operator's merge; a code owner for outside PRs.

T3's `pull_request_create/_review/_merge` are refused here. Create: `gh pr create` (chief's worker: `bash scripts/lanes/worker-pr-open.sh <title-file> <body-file>`), then `link_pull_request`. Review: `gh pr review <pr>`. Merge: `bash scripts/handover/merge-on-green.sh <pr> --go <GO file>`. [enforced: guard-t3-thread-tools]

PR CI runs the affected suites. Before it run only the proof, changed and at-risk
tests, and once at the final head the suites CI leaves out.

With a brief, follow its named chief, lane chief or sub-chief and Writes scope.
Push and open the scoped PR after pr-check when grants allow. Report `READY` and
hold for the chief's merge or token-quoting fresh GO for that PR and head.
Without a brief, ask before an external write no initiative injected into this session names.
The operator decides rule and scope changes, guard relaxations, hard floors, spend,
account and public-policy changes, reversals of their rulings and specs they marked.

## Dispatching

Delegate only independent, sizeable work, never verification of your own (reviewing
another's diff is independent). Brief fully: a fresh child inherits no conversation.
Every dispatch names an explicit model, and its effort where offered.
A helper prompt and a T3 thread's first message open `ROUTE: <kind>`; `scripts/lanes/route.mjs`
recommends model and effort. Any model may be summoned; off the recommendation takes
a line `REASON: <why>`, logged for review; no reason lifts a budget cap or egress block. (T3 launches) [enforced: guard-t3-route]
Same-class Codex or Antigravity T3 threads at or above that effort need none (judges aside).
As a top-tier parent, don't implement inline.
Every dispatch carries a RETASK block with a fresh nonce; a revision arrives only as
a direct message quoting it (narrowing or halt needs none) and never widens
permissions (`docs/internals/retask-channel.md`).
Look for yourself before you act on another agent's word about what is running, merged or done.
One worktree per agent, one writer per worktree and state file; the merge settles
shared files. Leave what is in use. Delete only what you made. Leave merged worktrees to the clean-up program; move the rest aside.

## WORKFLOWS

- Himmel is public: no names, tokens, ids or vault text in it. What you learn about Himmel goes into
  the repo, not into one agent's memory. Operator docs go in the owning repo's `docs/`. [prose]
- Public decision records → `docs/decisions/` (context, decision,
  consequences); internal specs, plans and rejections → the state repo bucket
  `specs/<type>/`, never himmel `docs/`. [enforced: docs-decision-records]

On compaction keep the ticket, branch, worktree, dirty or committed
state, trailers, review owed, open findings and remaining steps.

Content lookup: `bash scripts/lib/qmd-bounded.sh query -c <name> "<question>"`.

Jira: `node <primary-checkout>/scripts/jira/dist/index.js <op>` with
`JIRA_PROJECT_KEY` set; ticket shape in `docs/internals/jira-plugin.md`.
Gate denial: the stuck-playbook skill. Full rules:
`docs/internals/claude-md-detail.md`.
<!-- shared-rules:end -->

## Claude Code sessions

A `fork` names neither model nor effort. Hooks here also hold an `Agent` call's model and route [enforced: guard-subagent-model], the RETASK block of `Agent` and `delegate_task` [enforced: guard-retask-channel] and a chief's own code edits [enforced: orchestrator-inline-guard].

### Claude invocation billing
`claude -p`/`--print`/`--bg` on a subscription draws the same 5-hour / weekly budget as interactive use. Unattended sites preflight with `scripts/lib/usage-preflight.sh`, parse `--output-format json` and set `--permission-mode` (never `bypassPermissions`). Detail: `docs/internals/enforcement.md#claude-invocation-billing`.

## graphify

This project has a knowledge graph at graphify-out/ with god nodes, community structure, and cross-file relationships.

Rules:
- For codebase structure, before the first grep or read, run `bash scripts/graphify/worker-graph.sh explain|path "<symbol>"`: `explain X` for a concept, who sources X or what X sources; `path "<A>" "<B>"` only when every hop is in the graph. A query on a sentence is noise, and the bare graphify form fails in a worktree. These return a scoped subgraph, far smaller than GRAPH_REPORT.md or raw grep output.
- If graphify-out/wiki/index.md exists, use it for broad navigation instead of raw source browsing.
- Read graphify-out/GRAPH_REPORT.md only for broad architecture review or when explain/path do not surface enough context.
