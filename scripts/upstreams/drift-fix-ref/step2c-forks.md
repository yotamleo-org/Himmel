## 2C. Bring every fork current — the fork-rebase step

Operator decision 1145: **every drift fix brings every fork we own current.** A
fork whose sync conflicts is not parked on a ticket and not left `BEHIND` with a
note: the conflict is work, and resolving it is a **fork-rebase step** of this
run. The only fork this step leaves behind is one that carries an **operator
hold** (a `HELD` row, or a fork-branch `hold-reason`), and the report names the
hold's reason. A fork that is neither current nor held when the run ends is a
failed run, reported as such — never a "deferred" row and never a new ticket. The
one exception is the move the operator's ruling reserves for the operator: a
fork's default branch is never moved by an unattended run (outcome 1 below).

Per collected fork, one of four outcomes. **Every `resync-fork.sh` call in this
step is an audit: `<name>` mode as written, `--sync` always with `--dry-run`.** The unflagged `--sync` publishes by `gh repo sync` of the default
branch and a forced push over the himmel branch (the default branch for most
registered forks), so only an operator runs it, by hand.

1. **No carried commits** (`use-upstream`): `bash scripts/upstreams/resync-fork.sh
   --sync <owner/repo> --dry-run` says so and moves nothing. Point the pins and
   installs at upstream. A fork that is only behind with no carried commits (the
   report's `gh repo sync` action) needs its default branch fast-forwarded, which is
   the operator's word, not a hold the operator recorded: report it as `OWED to the
   operator: gh repo sync <owner/repo> --branch <branch>`, and the run summary names
   it. It is not shown as `HELD` and not counted as current.
2. **Carried commits, clean rebase**: `bash scripts/upstreams/resync-fork.sh <name>`
   (a registry `fork` block) or `bash scripts/upstreams/resync-fork.sh --sync
   <owner/repo> --dry-run` (a registered adapter fork). rc 0 means the rebase is
   clean in the scratch clone: test it, publish it and move the pin (below).
3. **Carried commits, conflict** (rc 4 `CONFLICTED`, or a non-additive delta on
   an entry whose `fork.note` does not declare it by design): do the **fork-rebase
   step** the script printed. In its scratch clone, replay the carried commits
   onto the target release and resolve every conflict in the same run: keep both
   sides' intent, regenerate lockfiles with the package manager, never take a
   whole file from one side, keep every carried commit (one commit each, none
   dropped or squashed), and check the result with `git range-diff`. Run the fork's
   own tests and the consumer suite from `/fork-resync` step 5 (qmd:
   `bash scripts/lib/test-qmd-bin.sh`). A carried commit that cannot keep its
   behaviour on the new base fails the run on that fork: name the commit and
   the conflicting upstream change, and stop on that fork.
4. **Operator hold**: nothing to do; the report line is `HELD` with the reason.

**Publishing a rebased fork** (outcomes 2 and 3), only after the fork's tests and the
consumer suite pass on the rebased tip (outcome 2 runs them too): from the scratch
clone (`<name>` mode: its `work_dir`; `--sync`: `~/.himmel/fork-resync/sync-<owner>--<repo>`), with a plain
push, no force flag and no `gh repo sync`. First prove the three refs are free (a
plain push would fast-forward an existing branch and accept an identical tag); the
read must exit 2, and any other exit stops the push:

```bash
git -C <clone> ls-remote --exit-code fork refs/heads/himmel-main-upstream-<target> refs/tags/himmel-pin/<version>-himmel.1 refs/tags/himmel-presync/<branch>-<sha12>
```

```bash
git -C <clone> push --atomic fork HEAD:refs/heads/himmel-main-upstream-<target> HEAD:refs/tags/himmel-pin/<version>-himmel.1 <old-tip>:refs/tags/himmel-presync/<branch>-<sha12>
```

That creates a NEW branch and a NEW tag at the rebased tip and keeps the old tip
reachable. If the check or the push fails, report that fork's failure with the git output and stop on it; never retry the push and never reach for a force flag. Never push over the fork's default branch or the himmel branch. Then move the pin and `synced_base` together, in the worktree of step 3,
as `/fork-resync` step 6 describes (the SHA or tag in the entry's `fork.pin_file`,
and `synced_base`); the fork's default branch moves on the operator's word. The same PR sets the fork row's `pin_branch`
in `scripts/guardrails/himmel-adapters.json` to `himmel-main-upstream-<target>`; once the fork's himmel
branch contains the pin commit, the next resync run drops it. After a pin PR that sets or changes
`pin_branch` merges, `protect-forks.sh --apply --only <fork>` under the chief's
`HIMMEL_FORK_PROTECT_RULING` is owed, and the report names it as owed to the chief.

Per-fork result, one of these, never anything else:

- `CURRENT` — the fork already contained the release.
- `REBASED in this fix` — brought current by this run (name the new tip and tag).
- `HELD` — an operator hold, with the hold's reason.
- `OWED to the operator` — only the default-branch fast-forward of outcome 1, with its command. It is not a failed run.
