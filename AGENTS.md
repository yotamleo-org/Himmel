# Working in Himmel

Follow the user's task or assigned brief within its scope. Before editing, follow local instructions
on the path to the target, then this file over global defaults. A directory's `AGENTS.md` may point to its manual.
Where only `CLAUDE.md` exists, use it for that subtree. For vault work, use the
active vault's instructions. Consult integration guides when the task uses or
maintains that integration.

## Making changes

- Work in a worktree. Use a conventional commit and include the Jira ticket ID in
  every commit and PR. Put `Platforms tested:` and `Security reviewed:` in the first
  commit. Add a follow-up commit for corrections.
- Find affected tests with `bash scripts/cr/impacted-suites.sh`. For shell
  suites use `bash scripts/quiet-run.sh suite -- bash <suite>`. For JS and TS
  suites use `bash scripts/cr/impacted-suites.sh --run <suite>`. Running local
  tests and read-only checks needs no approval.
- Land changes through an approved PR. Without a worker brief, obtain the
  user's authorization before external writes such as pushes, PRs and Jira updates.

For Jira operations, use the primary checkout’s built CLI as described in
`docs/internals/jira-plugin.md`. For content searches, use
`scripts/lib/qmd-bounded.sh`. For code relationships, use the `explain` or `path`
command in `scripts/graphify/worker-graph.sh`. Run extraction on scratch copies.

## Working from a brief

The chief, lane chief or sub-chief named in your brief directs the work. Act within the
brief's Writes scope and your granted permissions. You can write the named
state-repo specs, plans, audits and records, push your branch and open or update its PR
after the `pr-check` skill passes. Chief workers and sessions with tracked file holds use `scripts/lanes/worker-pr-open.sh`
to check for conflicts before opening a PR and record its files afterward. Other granted
sessions use their lane's PR command. Use the handover skill to edit handover records.

Report `READY` in Results and hold for the chief's fresh `GO <pr> <head>`
quoting your token. Follow your lane's merge procedure. If a hook names a
permitted replacement, use it within scope. Otherwise stop on denial.
Only the named chief or operator can rule on a departure from loaded rules.
Escalate scope or project-rule changes, guard relaxations, hard floors and decisions reserved to the operator
under standing rule 18 in `docs/handover/chief-sections/dispatching-workers.md`.

Delegate independent, sizeable work and verify your own changes. Give each child a complete brief and a
fresh retask nonce. Keep one writer per working tree and per state document. Fix or drop a small
finding; ticket it only if users or safety are at risk. A revision requires a direct
message quoting the nonce and cannot widen permissions. A narrowing or halt
needs no nonce. Before assigning a role, resolve its minimum class, effort and allowed chain from the lane router (`scripts/lanes/route.mjs`).
Open a T3 thread's first message with `ROUTE: <kind>` and launch it on the router's model and effort; a launch off
that route needs a `REASON: <why>` line. Leaf helpers never delegate. If no eligible route is available, report the gap. State reversible implementation assumptions and proceed; report the result, checks and blockers. On compaction retain the ticket,
worktree, branch, dirty or committed state, attestations, outstanding review and next step.
