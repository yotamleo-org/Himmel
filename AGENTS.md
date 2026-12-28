# Working in Himmel

Follow the user's task or assigned brief within its scope. Before editing, follow local instructions
on the path to the target, then this file over global defaults. A directory's `AGENTS.md` may point to its manual.
Where only `CLAUDE.md` exists, use it for that subtree. For vault work, use the
active vault's instructions.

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

## Codex and Antigravity

- `bash scripts/cr/impacted-suites.sh` lists the affected suites. Run a shell suite
  with `bash scripts/quiet-run.sh suite -- bash <suite>`, a JS or TS suite with
  `bash scripts/cr/impacted-suites.sh --run <suite>`. Read-only checks need no
  approval. Local tests don't either, unless the facts about this computer say
  that none run here. [prose]
- Check your own change before you report it. [prose]
- For code relationships, run the `explain` or `path` command of
  `scripts/graphify/worker-graph.sh` before the first grep or read. [prose]
- With a brief you can write the named state-repo specs, plans, audits and
  records. Sessions with tracked file holds also open or update their PR through
  `scripts/lanes/worker-pr-open.sh`. [prose]
- For pr-check follow `scripts/cr/README.md`. [prose]
- If a hook names a permitted replacement, use it within scope. Otherwise stop
  on denial. Only the named chief or operator can rule on a departure from
  loaded rules. [prose]
- If no eligible route is available, report the gap. State reversible
  implementation assumptions and proceed; report the result, checks and blockers. [prose]
- GPT, or briefing GPT/Gemini: `docs/internals/prompting-by-family.md`. [prose]
