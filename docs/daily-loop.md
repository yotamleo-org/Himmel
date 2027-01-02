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
| your own repo, with himmel installed by `himmelctl install` or `adopt.sh` | [the adopter route](#adopter-route-your-own-repo), seven short steps | The worktree scripts, the `commit-msg` and `pre-push` git hooks, the edit-on-main guard and the merge gate. Few of the slash commands (which ones: [commands-catalog.md](commands-catalog.md#which-commands-reach-an-adopted-repo)). |
| a checkout of himmel itself | [the contributor walkthrough](#contributor-walkthrough-the-full-loop-in-a-himmel-checkout) | The four pre-commit hooks, a reader and a judge before the PR opens, PR CI, and GitHub merges. |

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
   not a fault ([the message](#1-work-in-a-worktree-not-on-main)).
   Claude runs `bash scripts/worktree.sh new feat/<slug>`, which prints the
   worktree path; the script does not move a running session, so restart
   `claude` inside that path.
2. **Edit and commit** in the worktree. The `commit-msg` hook wants a
   conventional subject, `type: message`, and, once you chose a ticket system, a
   ticket reference: your Jira key with a number, or `#<number>` for the local
   list. `TICKET_ID_REQUIRED=0` or `TICKET_ID_PATTERN` changes that ([how](setup/install.md#adapting-himmel-to-a-repo-that-is-not-himmel)).
3. **Push** with `git push -u origin <branch>`. The `pre-push` hook refuses a
   push to the default branch and a force-push.
4. **Open the PR** with `gh pr create`, or in the GitHub web UI.
5. **Wait for CI** with `bash scripts/check-ci.sh <pr>`. Exit 0 means every
   check is green and no review thread is unresolved.
6. **Merge** with `gh pr merge <pr> --squash --match-head-commit <full commit>`,
   where the commit is the newest one on the pull request:
   `gh pr view <pr> --json headRefOid --jq .headRefOid` prints it. The installed
   merge gate refuses a merge that does not name it. It also refuses while CI is red
   or pending, while a review comment is open, and when the PR changes one of the
   files that guard your project
   ([every check it makes](guide/how-a-change-ships.html)). The first adoption PR is merged by you outside Claude
   ([install.md](setup/install.md#what-you-are-opting-into)).
7. **Prune** with `bash scripts/clean.sh`, which removes worktrees whose PR merged.

Slash commands in an adopted repo: `/cr-scores`, `/cr-tune`,
`/cr-learnings-refresh`, `/afk-shift`, `/stop` and
`/handover-resume` (copied in by the install), and the commands of the
`himmel-ops` plugin (`/chief`, `/himmel-doctor` and the rest). `/handover` and
`/handover-setup` need the `handover` plugin ([how to add it](setup/install.md)).
`/worktree`, `/clean` and `/check-ci` are not among them; steps 1, 5 and 7 above are their scripts. The bare
`/pr-check` is not there either, but the `himmel-ops` plugin carries a
`himmel-ops:pr-check` skill: a reader and a judge look at your branch before you
open the PR. You start it yourself; nothing refuses a PR that had no review.

---

## Contributor walkthrough: the full loop in a himmel checkout

This walks one complete loop, a toy change from worktree creation
to handover, and explains every check you will meet along the way.
By the end you will have run the real workflow on a real branch.

This is the solo loop. Day to day you mostly type the goal and the slash
commands (`/worktree`, `/clean`, `/handover`); Claude runs the
git and `gh` commands shown here. They are spelled out so you can recognise
each step, and run one by hand when you want to.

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

## 1. Work in a worktree, not on main

One change, one branch, one worktree, so the primary checkout stays on a
known-good main. In a himmel checkout this is a rule
([AGENTS.md](../AGENTS.md)): no guard stops an edit on main there, and GitHub
refuses the push to it.

In your own project a guard does stop it. When Claude tries to edit a file
while the repo root is on `main`, the edit never happens and Claude sees:

```
⛔ block-edit-on-main: refusing to edit `docs/contributing.md` — its repo is on main/master.
(file: /abs/path/docs/contributing.md — repo: /abs/path)

Feature work must go in a worktree per CLAUDE.md. To start one:

    bash scripts/worktree.sh feat/<scope>   # create the worktree
    cd .claude/worktrees/feat+<scope>   # switch in the existing shell
```

The full message goes on to list the bypasses
([below](#bypassing-the-main-guard)). It comes from a **PreToolUse hook**
(`scripts/hooks/block-edit-on-main.sh`) that the install adds to your project.
The next step does exactly what the message says.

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
this session target the worktree path, not the primary checkout.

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

> **Code changes start with a failing test.** For a bug fix or a feature,
> write the test that shows the problem first and watch it fail, then make
> the change and watch it pass. The pull request runs every suite that
> belongs to a file you touched (`scripts/ci/pick-tests.sh`), so a
> change that breaks a neighbour shows up there.

### Bypassing the main guard

This is for your own project, where the guard of step 1 runs. Some work
belongs on main: an emergency hotfix, or a personal vault or state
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

Use a conventional commit message, with a ticket reference if you chose a ticket system (see
[contributing](contributing.md)):

```
git add docs/contributing.md
git commit -m "docs: [PROJ-289] toy change for daily-loop walkthrough"
```

In this repository, `git commit` runs the four pre-commit hooks in
[`.pre-commit-config.yaml`](../.pre-commit-config.yaml) (`gitleaks`,
`artifact-leakage`, `leak-classes`, and `recorded-sessions`). (An adopted project
without its own `.pre-commit-config.yaml` gets plain git hooks from
`himmelctl install`, including a local conventional-commit check.) When you
open the pull request, `.github/workflows/pr.yml` runs the secret, leak, and
security scans, the changed-file lints in `scripts/ci/lint-changed.sh`, the
generated catalog checks, and the affected test suites.

Every commit body ends with a `Co-Authored-By:` line naming the model (see
[AGENTS.md](../AGENTS.md)).

---

## 5. Check and show the change works

Run the proof and the tests of the piece you touched once, on a machine where
tests may run. Then show end to end that the change works — a before-and-after
recording where it fits, or another matching check with the reason. Without
this proof the change does not move on to the reader and judge (`AGENTS.md`).

---

## 6. Independent reader and judge

Before pushing, start two read-only sub-agents of your own, side by side
(`AGENTS.md`):

- A **reader**, of another model family where there is one, reads the diff
  (`.claude/agents/reader.md`).
- A **judge** checks whether the change does what the ticket asks and whether
  the proof shows it (`.claude/agents/judge.md`).

Each answers with a short list of findings or `none`. Fix any findings, check
again, and let only the one who found it look, and only at the fix, before
pushing. A fix that adds a file or touches a file its finding did not name goes
to both once more.

---

## 7. Push and open the PR

Once both reader and judge return clean:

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

## 7a. Review comments on the pull request

The review itself is step 6 and is over before the pull request opens. On the
pull request **CodeRabbit**, a GitHub App, can add its own look: it posts review
threads. Settle each one: fix it in a commit, or reply with why it is fixed
elsewhere, moved to a ticket, or wrong, and resolve the thread. An open thread
holds the merge. A missing answer holds it only when you set `review.coderabbit`
to `wait` ([the choices](setup/new-machine.md#coderabbit-optional-per-clone)).

In your own project the merge gate reads each reviewer's **mode** as well:
`hard`, `best-effort` or `advisory`. What each one holds, and how you change it
for one machine: [Reviewer modes](configuration.md#reviewer-modes).

---

## 8. Merge

In a himmel checkout GitHub merges. Turn it on once, right after the pull
request is open:

```
gh pr merge --squash --auto
```

GitHub squash-merges into main when the required checks are green and every
review thread is resolved. A change from outside or from a robot account also
waits for the operator's approval. Nobody signs anything, and a chief's workers
use the same road.

In your own project Claude runs
`gh pr merge <pr> --squash --match-head-commit <full commit>` and the merge gate
looks at the pull request first. It refuses a merge that does not name the newest
commit of the pull request. It refuses while CI is not green or a review comment
is open, and it refuses a change to the files that guard your project: that one
you merge yourself, at your Git host or in your own terminal. A missing `/pr-check`
of the last commit is only a note, unless your own settings
([reviewer modes](configuration.md#reviewer-modes)) ask for that review. If a chief started
the session, the gate also asks for the chief's go-ahead. Every check in order:
[How a change ships](guide/how-a-change-ships.html).

The worktree is now stale.

---

## 8a. Close the ticket

A merge does not close the ticket by itself. If the PR finishes the ticket,
move it to Done and note the PR number and merge commit on it; if work
remains, leave it open. The `ticket` step in `HIMMEL_INITIATIVE` does it for
you.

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
[install.md](setup/install.md#minimal-config).

Full handover internals:
[docs/internals/handover-system.md](internals/handover-system.md).

---

## Summary — the full sequence

```
# find or file the ticket       # 0. start from a ticket
/worktree docs/<slug>           # 2. create worktree (1 is why)
# edit files                    # 3. make the change
git add …                       # (stage the change)
git commit -m "type: message"   # 4. commit (four pre-commit hooks run)
# run proof and end-to-end check # 5. verify before review
# start reader and judge        # 6. reader and judge side by side
git push -u origin <branch>     # 7. push and open PR (gh pr create)
# resolve CodeRabbit threads    # 7a. review comments on the PR
gh pr merge --squash --auto     # 8. GitHub merges when its checks are green
# move the ticket               # 8a. close the ticket
/clean                          # 9. prune merged worktree
/handover                       # 10. snapshot session state
```

---

## Hook and gate reference

The checks this walkthrough meets are each explained at their step.
The live inventory is the `PreToolUse` arrays of `.claude/settings.json`, the
commit-stage gate ids in `.pre-commit-config.yaml`, and pull-request CI.

Full enforcement detail: [docs/internals/enforcement.md](internals/enforcement.md).
Recovery when stuck: [docs/internals/stuck-playbook.md](internals/stuck-playbook.md).
