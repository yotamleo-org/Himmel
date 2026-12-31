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
| a checkout of himmel itself | [the contributor walkthrough](#contributor-walkthrough-the-full-loop-in-a-himmel-checkout) | Everything, including the review gate and the attestation trailers. |

The agent loop (chief, workers, judges) is drawn out
in [the development graph](guide/dev-graph.html).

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
`/cr-learnings-refresh`, `/morning-report`, `/afk-shift`, `/stop` and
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
commands (`/worktree`, `/pr-check`, `/clean`, `/handover`); Claude runs the
git and `gh` commands shown here. They are spelled out so you can recognise
each gate when it fires, and run a step by hand when you want to.

---

## Toy change used throughout

We will add a single line to `docs/contributing.md`. It is a docs-only
change that touches no shell scripts, which keeps attestation simple; the
differences for code or script changes are called out inline.

---

## 0. Start from a ticket

Every commit subject and every PR title carries a ticket ID: the
commit-message gate refuses a subject without one while
`TICKET_ID_REQUIRED=1` (see step 4). So the loop starts in your tracker.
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
> the change and watch it pass. The review in step 6 runs every suite that
> references a file you touched (`scripts/cr/impacted-suites.sh`), so a
> change that breaks a neighbour shows up before the PR opens.

### Bypassing the main guard

Some work belongs on main: an emergency hotfix, or a personal vault or state
repo you always commit to directly. Two switches cover them, and neither is
for a feature change.

- **Per session:** `EDIT_ON_MAIN_OK=1 claude`. It must be set in the shell that
  launched Claude Code, because a per-command prefix cannot reach the hook
  process. It is session-sticky on purpose, so you cannot toggle it per edit by
  accident; restart Claude without it to turn the guard back on.
- **Per repo:** `touch "<repo>/.single-writer"`. Local and gitignored, so it is
  never committed and cannot weaken a shared clone.

---

## 4. Commit

The examples below use `PROJ-N` ticket IDs; they pass the gate when
`JIRA_PROJECT_KEY=PROJ` (or a matching `TICKET_ID_PATTERN`) is set, as in
[contributing](contributing.md).

```
git add docs/contributing.md
git commit -m "docs: [PROJ-289] toy change for daily-loop walkthrough"
```

The **commit-msg gate** (`check-commit-msg.sh`) runs and validates:

```
Pattern:  type[(scope)][!]: [PROJ-N] message
Types:    feat fix chore docs refactor test style perf ci build revert
```

If you get the format wrong you see:

```
COMMIT REJECTED: message does not match conventional commit format.

  Required:  type(scope): message
  Ticket:    required by default; TICKET_ID_REQUIRED=0 opts out

  Types: feat fix chore docs refactor test style perf ci build revert

  Examples:
    feat(auth): [#12] add JWT validation
    fix(api): PROJECT-23 correct status code on 404
    chore: [#13] update dependencies

  Got: my bad message
```

Fix the message and commit again. Once the format is valid the commit
succeeds and pre-commit runs the commit-stage hooks listed in
[`.pre-commit-config.yaml`](../.pre-commit-config.yaml) (secrets, leak
classes, stray artifacts, and shellcheck); pull-request CI runs the rest.

### Attestation trailers — when they are required

Trailers go in the **commit body** (blank line after the subject), not in
the subject line. They are required only in certain circumstances:

| Change type | Trailer required |
|---|---|
| Touches a file matched by the [sensitive-file list](../scripts/lib/attest-trailers.sh) (`attest_files`), including `scripts/**` or `**/bin/*` | `Platforms tested: <os>` |
| Touches any non-docs code (non-`*.md`/`*.txt`/`docs/`/`handovers/`) | `Security reviewed: <token>` |
| Docs-only (`*.md`, `*.txt`, `docs/**`, `handovers/**`) | _neither required_ |

Our toy change is docs-only, so it needs no trailers. For a change that DOES
require them, the full commit looks like:

```
fix(scripts): PROJ-42 correct bash exit code

Platforms tested: linux, macos
Security reviewed: manual

Co-Authored-By: Claude <noreply@anthropic.com>
```

Trailers go in the **first commit**, after you have tested and reviewed,
never in a reactive amend. If you forget, add a **new commit** that only
adds the trailer (amending is hard-blocked in auto-mode). Details:
[docs/internals/stuck-playbook.md](internals/stuck-playbook.md).

The accepted platform and security-review values are the two patterns at the
top of [`scripts/lib/attest-trailers.sh`](../scripts/lib/attest-trailers.sh)
(`ATTEST_PLATFORM_RE`, `ATTEST_SEC_TOKEN_RE`).

---

## 5. Push

```
git push -u origin docs/daily-loop
```

Several **pre-push gates** run in sequence:

| Gate | What it checks |
|---|---|
| `no-push-to-main` | Blocks pushes directly to `main`. |
| `npm-audit` / `npm-licenses` / `npm-audit-signatures` | npm dependency hygiene on changed packages. |
| `code-review-before-push` | Writes a review-owed marker (see below). |
| `platforms-tested` | Shell/script changes need `Platforms tested:` attestation. |
| `security-reviewed` | Non-docs changes need `Security reviewed:` attestation. |
| `added-unwired-check` | A file the branch adds must be wired into its suite/inventory. |
| `doc-guard-push` | An added command or skill needs its catalog entry. |
| `template-version-push` | A template content change needs a `metadata.version` bump. |
| `pr-mergeable-gate` / `no-force-push` | Branch not conflicting, no force-push. |

For our docs-only change, `platforms-tested` and `security-reviewed` skip
themselves (docs-only fast-path). The important gate is
`code-review-before-push`.

### The review-owed marker flow

On push, `check-cr-before-push.sh` writes a marker file at
`.git/cr-pending/docs/daily-loop`. It does NOT run a review;
it flags that a review is owed. You see:

```
→ code-review: docs-audit marker written for docs/daily-loop (HEAD=abc1234). Run /pr-check (docs-audit lane: one code-reviewer with the docs charter) before opening the PR — docs are never zero-CR.
```

(Our toy change edits `docs/contributing.md`, a reviewable doc, so it gets a
`docs-audit`-lane marker. A code diff would get a `full`-lane marker instead;
a handover-state-only diff gets none.) Push succeeds either way — the marker
is advisory at push time and becomes a hard block at PR creation time.

> **Docs-only path:** Reviewable docs (`docs/`, repo
> `*.md`/`*.txt`) are **never zero-CR**. The `code-review-before-push` gate
> writes a **`docs-audit` marker** for them, so `gh pr create`
> is blocked until `/pr-check` clears it. It is the same hard gate as code,
> with a lighter lane: `/pr-check` reads the marker's `docs-audit` lane and applies
> the docs charter (repo-claim accuracy — hooks/gates/flags/paths/commands vs
> the actual code — dead links, stale file/flag/ticket refs, example
> correctness, internal consistency; not prose nitpicks; `CLAUDE.md` →
> `/claude-md-audit`) inline in your session, with no reviewer agent unless
> `CR_CLAUDE_AGENTS=1` (then ONE `pr-review-toolkit:code-reviewer`). A
> cross-model critic also runs unless `CR_PROFILE=none`. It does
> not run the full lane's critic panel.
> **Handover state stays exempt:** `handovers/` diffs (and handover/* state
> commits) get NO marker: they are personal auto-committed state, not
> reviewable docs.

---

## 6. Run /pr-check

A marker was written (reviewable docs → `docs-audit` lane; code → `full`
lane), so run:

```
/pr-check
```

`/pr-check` reads the marker's lane: a `full`-lane marker runs the cross-model
critic panel and adjudicates its findings; a `docs-audit`-lane marker (our toy
docs change) applies the docs charter inline (see the callout above). Either
way the marker is cleared only through `clear-review-marker.sh`, and only when
there are no blocking findings, no unresolved review threads and every
impacted suite passed. If findings are critical, address them before
continuing.

Reviews are counted in rounds: `/pr-check` prints `round N of 3` and, after
round 3, allows one delta round scoped to what changed since; a further full
round exits 8 and goes to you, or to the chief in a fleet run (`scripts/cr/review-round.sh`).
An exit 8 with a `real-use:` line is different: the branch has not named a real use of the
change yet. Use it, write the note to the path that line names
(`~/himmel_tmp/review-packets/<branch>.md`) and run again.

While the marker exists, `gh pr create` is blocked by the
`check-cr-marker-on-pr-create` PreToolUse hook:

```
Automated review pending for docs/daily-loop (HEAD=abc1234). Run /pr-check (or /pr-review-toolkit:review-pr) first. After review passes, marker auto-clears.
```

You cannot open a PR until the marker is cleared by a passing review.

---

## 7. Open the PR

Once the marker is cleared (a marker is only ever skipped for a handover-only change):

```
gh pr create --title "docs: [PROJ-289] toy change for daily-loop walkthrough" \
  --body "Toy change per daily-loop walkthrough."
```

The `protect-main` ruleset requires a pull request, resolved review threads,
squash as the only merge method and a set of status checks. The ruleset holds
the live values (the approving-review count and the check list), so read it with
`gh api repos/:owner/:repo/rules/branches/main` rather than from this page. Wait
for CI with `scripts/check-ci.sh <pr>`, which blocks until the checks settle.

---

## 7a. Review on the pull request: CodeRabbit and the review gate

Two kinds of reviewer look at a change:

- **Critics** run inside `/pr-check` (step 6), before the PR exists: `codex`,
  the critic row of `scripts/cr/critics.json`, and one Claude critic as the
  fallback when codex is out of quota or no other critic could answer (the
  file's `claude_floor`). Their findings
  and your dispositions go to the CR ledger, stamped with the exact head.
  When no critic lane is configured, `/pr-check` reviews the diff itself:
  the claude-only floor. There is never "no review".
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

Every reviewer, a row of `scripts/cr/critics.json`, has a **mode** in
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

1. every **hard** reviewer in `scripts/cr/critics.json` passes at the head,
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
git commit -m "type: message"   # 4. commit (commit-msg gate fires)
git push -u origin <branch>     # 5. push (pre-push gates fire)
/pr-check                       # 6. if marker was written: run review
gh pr create …                  # 7. open PR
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
