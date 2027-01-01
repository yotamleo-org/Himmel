# Daily loop walkthrough

Audience: contributor (the full PR loop of a himmel checkout), and an adopter running himmel in their own repo, who takes the short [adopter route](#adopter-route-your-own-repo).

> **Prerequisites:**
> 1. himmel installed and configured on your machine: see
>    [docs/setup/new-machine.md](setup/new-machine.md) (or
>    [docs/setup/install.md](setup/install.md) if you're
>    adopting the portable core in your own repo).
> 2. **An active Claude Code session in the repo root**: run `claude` in your
>    terminal (or use your IDE's Claude extension). Need
>    [Claude Code](https://claude.com/claude-code) first?
>    `curl -fsSL https://claude.ai/install.sh | bash` (Linux/macOS). Every hook behaviour
>    below fires *inside* a session; the steps assume you are already in one.

This page has two routes. Take the one that matches where you work.

| You work in | Take | What your repo has |
|---|---|---|
| your own repo, with himmel installed by `himmelctl install` or `adopt.sh` | [the adopter route](#adopter-route-your-own-repo), seven short steps | The worktree scripts, the `commit-msg` and `pre-push` git hooks, the edit-on-main guard and the merge gate. No review-owed marker, no attestation trailers, and few of the slash commands (which ones: [commands-catalog.md](commands-catalog.md#which-commands-reach-an-adopted-repo)). |
| a checkout of himmel itself | [the contributor walkthrough](#contributor-walkthrough-the-full-loop-in-a-himmel-checkout) | The four pre-commit hooks, PR CI, and cross-model review once its checks are green. |

The steps of a change, and what decides each, are drawn out in
[How a change ships](guide/how-a-change-ships.html).

---

## Adopter route: your own repo

The install ([setup/install.md](setup/install.md)) is committed on your
default branch, and you opened `claude` at the repo root; the edit guard fires
only inside a session, while the `commit-msg` and `pre-push` git hooks run for
every commit and push. The loop is the git you already use with a few guards
around it. You describe the change and approve the result; Claude runs the
commands below, and the guards check the steps they cover. Every command is a plain
script or git call, so you can run any of them yourself too.

1. **Cut a worktree.** An edit on the default branch is refused by the
   `block-edit-on-main` hook: that is the guard telling Claude where to work,
   not a fault (the contributor walkthrough's step 1 shows the message).
   Claude runs `bash scripts/worktree.sh new feat/<slug>`, which prints the
   worktree path; the script does not move a running session, so restart
   `claude` inside that path.
2. **Edit and commit** in the worktree. The `commit-msg` hook wants a
   conventional subject, `type: message`, and a ticket reference: `#<number>`
   unless `JIRA_PROJECT_KEY` is set. `TICKET_ID_REQUIRED=0` or `TICKET_ID_PATTERN`
   changes that ([how](setup/install.md#adapting-himmel-to-a-repo-that-is-not-himmel)).
3. **Push** with `git push -u origin <branch>`. The `pre-push` hook refuses a
   push to the default branch and a force-push.
4. **Open the PR** with `gh pr create`, or in your Git host's web UI (GitHub
   or Bitbucket).
5. **Wait for CI** with `bash scripts/check-ci.sh <pr>`. Exit 0 means every
   check is green and no review thread is unresolved.
6. **Merge** with `gh pr merge --squash`. The installed merge gate refuses
   while CI is red or pending or a reviewer finding is open ([step 8](#8-merge)
   lists the gates). The first adoption PR is merged by you outside Claude
   ([install.md](setup/install.md#what-you-are-opting-into)).
7. **Prune** with `bash scripts/clean.sh`, which removes worktrees whose PR merged.

Slash commands in an adopted repo: `/cr-scores`, `/cr-tune`,
`/cr-learnings-refresh`, `/afk-shift`, `/stop` and
`/handover-resume` (copied in by the install), and the commands of the
`himmel-ops` plugin (`/chief`, `/himmel-doctor` and the rest). `/handover` and
`/handover-setup` need the `handover` plugin ([how to add it](setup/install.md)).
`/worktree`, `/clean` and `/check-ci` are not among them; steps 1, 5 and 7 above are their scripts. The bare
`/pr-check` is not there either, but the `himmel-ops` plugin carries a
`himmel-ops:pr-check` skill that reviews your branch before you open the PR.

---

## Contributor walkthrough: the full loop in a himmel checkout

This walks one complete loop, a toy change from worktree creation
to handover, and explains every hook and gate you will hit along the way.
By the end you will have run the real workflow on a real branch.

This is the solo loop. Day to day you mostly type the goal and the slash
commands (`/worktree`, `/clean`, `/handover`); Claude runs the
git and `gh` commands shown here. They are spelled out so you can recognise
each gate when it fires, and run a step by hand when you want to.

---

## Toy change used throughout

We will add a single line to `docs/contributing.md`.

---

## 0. Start from a ticket

Every commit subject and every PR title carries a ticket ID (see
[contributing](contributing.md)). So the loop starts in your tracker.
Search for an existing ticket that covers the change and extend it before
filing a new one. This walkthrough uses `PROJ-289`.

The ticket moves with the work. With the `ticket` step in
`HIMMEL_INITIATIVE` the session moves it for you; without it, you move it.

---

## 1. First touch on main — the block-edit-on-main surprise

Before you create a worktree, try editing a file in the primary checkout
(i.e., while Claude's working directory is the repo root with `HEAD ==
main`). The edit never happens. Claude sees:

```
⛔ block-edit-on-main: refusing to edit `docs/contributing.md` — its repo is on main/master.
(file: /abs/path/docs/contributing.md — repo: /abs/path)

Feature work must go in a worktree per CLAUDE.md. To start one:

    bash scripts/worktree.sh feat/<scope>   # create the worktree
    cd .claude/worktrees/feat+<scope>   # switch in the existing shell
```

The full message goes on to list the bypasses
([below](#bypassing-the-main-guard)). It comes from a **PreToolUse hook**
(`scripts/hooks/block-edit-on-main.sh`) that fires on every
Edit/Write/MultiEdit tool call and exits 2, so Claude sees the error and the
edit is dropped. Read it as the workflow naming where to work: one change, one
branch, one worktree, so the primary checkout stays on a known-good main. The
next step does exactly what the message says.

---

## 2. Create a worktree

```
/worktree docs/daily-loop
```

`/worktree` runs `scripts/worktree.sh <branch>`, which creates
`.claude/worktrees/docs+daily-loop/` without pruning and checks out a new
branch `docs/daily-loop`. Branch names must be `type/slug`
(for example `feat/foo`, `docs/bar`).

You now have an isolated copy of the repo. Claude's file operations in
this session target the worktree path, not the primary checkout, so the
`block-edit-on-main` hook no longer fires.

To prune old merged-PR worktrees at the same time, use `/clean_garden
docs/daily-loop` (runs prune then create). To only prune
without creating a new one, use `/clean`.

---

## 3. Make the change

Edit `docs/contributing.md` inside the worktree. For this walkthrough,
add one line:

```markdown
<!-- toy change for daily-loop walkthrough -->
```

`block-edit-on-main` no longer blocks you inside a worktree, but other hooks
still watch edits: `orchestrator-inline-guard`, `shadow-ledger` and
`check-hook-file-parse` also run on Edit/Write and stay silent on a
well-formed docs change.

> **Code changes start with a failing test.** For a bug fix or a feature,
> write the test that shows the problem first and watch it fail, then make
> the change and watch it pass. The checks in step 6 run the tests that
> belong to the files you touched (`scripts/ci/pick-tests.sh`), so a
> change that breaks a neighbour shows up before the review.

### Bypassing the main guard

Some work belongs on main: an emergency hotfix, or a personal vault or state
repo you always commit to directly. Two switches cover them, and neither is
for a feature change.

- **Per session:** `EDIT_ON_MAIN_OK=1 claude`. It must be set in the shell that
  launched Claude Code, because a per-command prefix cannot reach the hook
  process. It is session-sticky on purpose, so you cannot toggle it per edit by
  accident; restart Claude without it to turn the guard back on.
- **Per repo:** a `.single-writer` file at the repo's root. Git must ignore it:
  once it is committed, the guard is off in every clone. The two commands are in
  [install](setup/install.md), at `.single-writer`.

---

## 4. Commit

Use a conventional commit message with a ticket reference (see
[contributing](contributing.md)):

```
git add docs/contributing.md
git commit -m "docs: [PROJ-289] toy change for daily-loop walkthrough"
```

In this repository, `git commit` runs the four pre-commit hooks in
[`.pre-commit-config.yaml`](../.pre-commit-config.yaml) (`gitleaks`,
`shellcheck`, `artifact-leakage`, and `leak-classes`). (An adopted project
without its own `.pre-commit-config.yaml` gets plain git hooks from
`himmelctl install`, including a local conventional-commit check.) When you
open the pull request, `.github/workflows/pr.yml` runs the secret, leak, and
security scans, the changed-file lints in `scripts/ci/lint-changed.sh`, the
generated catalog checks, and the affected test suites.

Every commit body ends with a `Co-Authored-By:` line naming the model (see
[AGENTS.md](../AGENTS.md)).

---

## 5. Check and show the change works

First run the small checks: lint with its complexity limit and the secret scan.
Repair what is red there before anything else. Then run the proof and the tests
of the piece you touched once, on a machine where
tests may run. Then show end to end that the change works — a before-and-after
recording where it fits, or another matching check with the reason. Without
this proof the change does not move on to the reader and judge (`AGENTS.md`).

---

## 6. Push and open the PR

Once the proof shows that the change works:

```
git push -u origin docs/daily-loop
gh pr create --title "docs: [PROJ-289] toy change for daily-loop walkthrough" \
  --body "Toy change per daily-loop walkthrough."
```

Branch protection on `main` blocks direct pushes, and the `protect-main`
ruleset requires a pull request, resolved review threads, squash as the only
merge method and a set of status checks. Once the PR opens,
`.github/workflows/pr.yml` runs the secret, leak, and security scans (including
`gitleaks`, lockfile integrity, and `npm audit`), the changed-file lints in
`scripts/ci/lint-changed.sh`, the generated catalog checks, and the affected
test suites. The ruleset holds the live values (the approving-review count and
the check list), so read it with
`gh api repos/:owner/:repo/rules/branches/main` rather than from this page. Wait
for CI with `scripts/check-ci.sh <pr>`, which blocks until the checks settle.

---

## 7. Independent reader and judge

Once the checks are green, start two read-only sub-agents of your own, first the
reader, then the judge (`AGENTS.md`):

- A **reader** of another model family reads the diff (`.claude/agents/reader.md`).
- A **judge** checks whether the change does what the ticket asks and whether
  the proof shows it (`.claude/agents/judge.md`).

Each answers with a short list of findings or `none`. Fix any findings, check
again, push, and let the one who found it take a short look at the fix.

---

## 7a. Review on the pull request: CodeRabbit and the review gate

Two kinds of reviewer look at a change:

- **The reader and the judge** look in step 7 (cross-model, one after the other, once
  the checks are green; for repositories using the `/pr-check` critic panel,
  `scripts/handover/critics.json` configures its reviewers and `claude_floor`
  fallback).
- **CodeRabbit** is a GitHub App. It reviews the PR after `gh pr create`,
  posts review threads and a `CodeRabbit` commit status, and is read by
  `check-ci.sh` and the merge gate through `scripts/lib/coderabbit-signal.sh`. A repo
  without the App is detected (`git config --local himmel.coderabbit`,
  `scripts/lib/coderabbit-available.sh`) and its CodeRabbit gate is a no-op.

**Today CodeRabbit is a best-effort reviewer.** A thread it posts must be
resolved before the merge: fix it in a commit, or reply with why it is fixed
elsewhere, deferred to a ticket, or wrong, and resolve the thread. A finding
outside the diff (in the review body, with no thread) needs a recorded
disposition at that head instead. But when CodeRabbit is absent, skipped or
rate-limited, `check-ci.sh` and the merge gate print a NOTE and carry on:
an unavailable CodeRabbit never makes you wait.

### Reviewer modes

Every reviewer, a row of `scripts/handover/critics.json`, has a **mode** in
config: `hard`, `best-effort` or `advisory`. The merge gate holds each one to its
mode at the PR's head. A `hard` reviewer must pass, and one that is unavailable
holds the merge. A `best-effort` reviewer holds it only on a posted, open
finding. An `advisory` reviewer's findings print a NOTE until its measured
precision reaches `advisory_precision_floor`. The full table, the reviewer states
(unavailable, absent, not selected) and the config error for a set with no hard
reviewer: [Reviewer modes](configuration.md#reviewer-modes).

**As shipped:** `codex` hard and required, `coderabbit` best-effort. Claude
has no row of its own: it steps in as the `claude_floor` critic when codex is
out of quota or no other critic could answer.

**Change a mode for one machine** in the overlay `scripts/cr/critics.local.json`
(gitignored), one row per reviewer you change:

```json
{ "panel": [
  { "slug": "coderabbit", "drop": true }
] }
```

That row drops CodeRabbit, which gives a codex-only gate. To make CodeRabbit
hard instead, give its row `"mode": "hard"`. A `required` row cannot be dropped, and a row or
a mode that cannot be read is a config error, not a silent fallback.

**On a rate limit.** A rate-limited best-effort CodeRabbit is relaxed: the head
moves on once the hard reviewers pass. If CodeRabbit posts later, its threads
still have to be resolved before the merge. A **hard** reviewer that is rate
limited or out of credit holds the head; the levers are to restore the lane, or,
if you choose, to set that reviewer to `best-effort` in the overlay for
the duration.

### CI starts every job at once

A push (or a reopened pull request) starts every CI job in one run: the cheap
checks (`plan`, `ci-quick`, `lint` and `plugin-version-bump`) and the heavy jobs
(the shell-unit shards and the bun, node, lanes-and-trust, hook-lib and
observability-and-himmelctl suites) together,
so a head goes green or red as fast as its slowest job. The first failing job
cancels the rest of the run, and the run reads failed. The cost is that heavy
runner minutes are spent before review: a head a reviewer then sends back has
already paid for them.

The review gate blocks the merge (step 8), not the start of CI.

---

## 8. Merge

Once CI is green and review threads are resolved:

```
gh pr merge --squash
```

A `PreToolUse` hook (`block-unresolved-cr-merge.sh`) refuses `gh pr merge`
until four gates pass:

1. every **hard** reviewer in `scripts/handover/critics.json` passes at the head,
   and no reviewer has an open finding: no unresolved CodeRabbit thread, no
   undisposed CodeRabbit body finding, no open critic finding. A
   **best-effort** reviewer (CodeRabbit, as shipped) that is pending, rate
   limited or absent prints a NOTE and does not block
   ([reviewer modes](configuration.md#reviewer-modes));
2. the head SHA has green overall CI (no failing or pending check or status);
3. in a chief-spawned worker, a chief GO file matches the head SHA;
4. a PR touching a CI trust path (`scripts/ci/ci-trust-paths.txt`) carries a
   trust-reviewed GO and is merged pinned to its head.

Gates 3 and 4 fail closed. Gates 1 and 2 have session bypasses set in the
launching shell (`CR_MERGE_GATE_OK=1` and `CI_MERGE_GATE_OK=1`;
`"review": "no_code_review"` or `CR_PROFILE=none` also skips gate 1), and an
API error while evaluating them fails open. A broken reviewer config (no hard
reviewer, a bad `mode`) fails gate 1 closed.

The branch is squash-merged into main. The worktree is now stale.

Chief workers do not call `gh pr merge`; they merge through
`merge-on-green.sh` on a GO file. If main's latest CI run is red, that script
still merges a PR whose own checks are green and notes the red main in its
output; it refuses when it cannot read main's latest completed run. The chief verifies each PR with `ready-check.sh` before it
writes that GO.

---

## 8a. Close the ticket

A merge does not close the ticket by itself. If the PR finishes the ticket,
move it to Done and note the PR number and merge commit on it; if work
remains, leave it open. `merge-on-green.sh --jira-transition` closes the
first `[KEY]` in the PR title at merge, only when you pass the flag, and
not when the brief document declares `> **Completes ticket:** no`;
the `ticket` step in `HIMMEL_INITIATIVE` does it for you.

---

## 9. Clean up with /clean

```
/clean
```

`/clean` runs `scripts/clean.sh`, the prune verb of `scripts/worktree.sh`. It identifies
worktrees whose branch has a merged PR and removes them. The worktree at
`.claude/worktrees/docs+daily-loop/` disappears.

---

## 10. Handover

At session end (or when switching context), snapshot your in-progress
state on a tracked item (one you opened with `/handover new-epic <name>` or
`/handover new-standalone <name>`):

```
/handover
```

`/handover` has no default: it writes into an existing item. The handover skill
writes a structured summary of what was done, what is in-flight, and what the
next session should pick up. With an inline `handovers/` folder, the note lands in
a `handover/<slug>` worktree off `main`, not in the folder you are in, and a fresh
session reads it with `/handover-resume` from that worktree, or from the main
folder once the branch merges. With `HANDOVER_DIR`, the note goes under that
folder, where `/handover-resume` reads it. `/handover-resume-armed` is a different
command: it recovers an interrupted session. `/handover repos` browses the
registry.

What an adopted project of your own gets of `/handover` is in
[getting-started.md](getting-started.md#your-first-loop).

Full handover internals:
[docs/internals/handover-system.md](internals/handover-system.md).

---

## Summary — the full sequence

```
# find or file the ticket       # 0. start from a ticket
/worktree docs/<slug>           # 2. create worktree (1 was the main-guard refusal)
# edit files                    # 3. make the change
git add …                       # (stage the change)
git commit -m "type: message"   # 4. commit (four pre-commit hooks run)
# run proof and end-to-end check # 5. verify before review
git push -u origin <branch>     # 6. push and open PR (gh pr create)
# start reader and judge        # 7. on green checks: cross-model reader, then judge
# resolve CodeRabbit threads    # 7a. review on the PR (the review gate)
# wait for CI, then merge       # 8. merge (check-ci.sh; merge gates fire)
# move the ticket               # 8a. close the ticket
/clean                          # 9. prune merged worktree
/handover                       # 10. snapshot session state
```

---

## Hook and gate reference

The hooks this walkthrough hit are each explained at the step where they fire.
The live inventory is the `PreToolUse` arrays of `.claude/settings.json`, the
commit-stage gate ids in `.pre-commit-config.yaml`, and pull-request CI.

Full enforcement detail: [docs/internals/enforcement.md](internals/enforcement.md).
Recovery when stuck: [docs/internals/stuck-playbook.md](internals/stuck-playbook.md).
