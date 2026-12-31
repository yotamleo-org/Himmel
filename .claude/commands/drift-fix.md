---
description: Bump drifted upstream pins via a PR. Use when the drift cadence reports a pin behind upstream.
argument-hint: [--dry-run]
---

The repair half of the fork-drift loop. The nightly `fork-drift` GitHub Action
only detects drift and refreshes one tracking issue; closing that
loop was always a hand-driven ticket, and those stall — one to "bump
graphify 0.9.22 -> 0.9.23" sat in To Do while the pin advanced past it twice in
unrelated PRs. This runbook is what actually closes it.

Normally fired unattended by `scripts/upstreams/drift-fix-cadence.sh` (daily,
05:00 local). Safe to run by hand — the steps are identical.

**The rule that holds for every step below.**

**Never hand-edit a pin.** `scripts/upstreams/apply-drift-bump.sh` owns the
edit. It moves the in-repo pin literal and `synced_base` together, refuses a
downgrade, and restores both files byte-identical if anything is off. Editing
either spot yourself defeats all of that.

`--dry-run` = run steps 1–4 and report; change nothing.

---

## 1. Ground the run

Work from the primary checkout (`git rev-parse --git-common-dir`'s parent), not
a worktree. Then:

```bash
git fetch origin
git status --porcelain
```

A dirty tree means someone is mid-work. **Abort** with that fact reported —
never stash, reset, or commit someone else's changes.

The `main == origin/main` confirmation happens in step 1A, **after** the catch-up
pull, not here. Asserting it before pulling would abort every night
the machine simply had not pulled yet — the ordinary case, and the exact case
step 1A exists to fix.

## 1A. Catch this machine up first

```bash
bash scripts/himmel-update.sh --skip hermes,env_migration,codex
```

`--skip` leaves three steps to a person: the Hermes pull, the `.env` key
migration and the Codex refresh, whose hooks a person has to approve.

**Why here, and why before reading drift.** There are two separate kinds of
staleness and only one of them is a `BEHIND` row:

- **repo pin vs upstream** — what the guard in step 2 reads, repaired by a PR.
- **this machine vs the repo** — invisible to the guard. For a `tag_release` /
  `mode: base` entry the guard reads `synced_base`, a literal in
  `scripts/upstreams.json` that `apply-drift-bump.sh` moves *together with* the
  in-repo pin. So the row flips to `CURRENT` the instant a bump merges, while
  the binary installed on this machine is still the old one. Last night's own
  merged bump is exactly this case.

`himmel-update.sh` is the engine for that second kind (graphify,
qmd, the marketplaces, the jira dist). Running it first means step 2
reads drift against a machine that is actually current — and its own
`--only <item>` flag is how you re-run a single step that did not land.

**Its outcome is advisory to this runbook: never abort the drift worker on a
non-zero rc.** A failed luna-template upgrade must not stop a graphify pin bump,
and a `skipped` item is not a failure at all. It produces no repo diff and
therefore never opens a PR.

A last line `==> attention: himmel update is NOT complete — skipped: …` means
this machine is not caught up: copy it into the run's report as it stands. It is
not a reason to abort.

The one failure that would matter is chain item 1, the `git pull` itself — every
argument for running this first assumes the machine actually caught up. So after
it finishes, make the confirmation step 1 deferred:

```bash
git rev-parse main origin/main
```

**They must match.** If they do not, the catch-up pull did not land (a diverged
branch, a non-ff, a dirty tree it refused) — report that and abort the run.
Everything downstream would be reasoning about a checkout that is not what
`origin/main` says it is.

`--dry-run`: use `bash scripts/himmel-update.sh --check` instead — it reports
and mutates nothing. The `main == origin/main` confirmation then only tells you
whether the machine is current, so report it rather than aborting on it.

## 2. Read the drift

```bash
bash scripts/check-plugin-drift.sh
```

Exit codes: `0` all current, `2` drift, `3` incomplete. Anything other than 2
means there is nothing to repair — say so and stop (an exit 3 proves nothing, so
never treat it as "clean").

From the output, collect every `BEHIND` line whose name is a **`tag_release` /
`mode: base`** entry in `scripts/upstreams.json`. Those are the only ones that
carry an in-repo pin this runbook can move. A `BEHIND` line reads:

```text
  graphify: BEHIND   (Graphify-Labs/graphify latest tag v0.9.28; installed 0.9.25 — upgrade)  [A]
```

→ name `graphify`, target version `v0.9.28`.

`npm:<pkg>` / `gh:<owner/repo>` BEHIND lines (the "pinned tools and packages"
section) are **not** registry entries: they are dependency bumps
(lockfile, hook rev, action, `OXLINT_VERSION=`) for a normal `chore(deps)` PR,
not for this runbook. An `OXLINT_VERSION=` bump also bumps `oxlint` in
`scripts/lint/landmines/package.json` and its `bun.lock` in the same PR, or the
test-honesty suite's pin-equality case goes red. Skip them here; a bump held
back on purpose is recorded in `scripts/upstreams/pin-holds.json` and reads
`HELD`, not `BEHIND`.

Do not read "installed 0.9.25" as a probe of the installed binary. That message
is one shared template (`"$repo latest tag $latest; installed $local_ver"`)
printed for every `tag_release` BEHIND case. For `mode: probe` (rtk)
`$local_ver` really is a live binary read; for `mode: base`
(graphify) it is the `synced_base` literal from the registry. The
installed artifact on this machine is step 1A's business, never the guard's.

Also collect every `BEHIND` line whose name is a **`tag_release` / `mode: probe`**
entry (rtk). Those have no repo pin at all — their drift is an
out-of-date binary on this machine, repaired in step A below. This is the half a
CI job could never do, and the reason the cadence runs locally.

Also collect every `BEHIND` **`mkt:<name>`** row — an installed marketplace that
has moved upstream. Repaired in step 2B. This runbook used to ignore these, and
they went unrepaired for as long as the registry has had them (issue #518).

Also collect every `BEHIND` row of the `== fork branches ==` section (its
`action=` reads `fork-rebase` or a `gh repo sync` line) and every `BEHIND`
registry entry that declares a `fork` block (qmd, graphify). Those are our forks,
brought current in step 2C of this same run.

**Ignore** the rest, and say which you ignored and why:
- `mode: checkout` entries (hermes-agent) — a checkout to pull, not a version
  bump; step 1A's hermes step is what moves it.
- `commit_head` / vendored forks — a re-sync + delta audit, not a version bump.

## 2A. Upgrade the installed vendor CLIs

Read `scripts/upstreams/drift-fix-ref/step2a-vendor-clis.md` (a path from the repository root) when this step runs, and follow it whole. It holds the `apply-tool-upgrade.sh` call, its `--unattended` and target-version rules and the exit-code table. Every rule in it holds for this runbook as if written here.


## 2B. Confirm the marketplace rows were repaired

Read `scripts/upstreams/drift-fix-ref/step2b-marketplaces.md` (a path from the repository root) when this step runs, and follow it whole. It holds how to classify each `BEHIND mkt:*` row from step 1A's output. Every rule in it holds for this runbook as if written here.


## 2C. Bring every fork current — the fork-rebase step

Read `scripts/upstreams/drift-fix-ref/step2c-forks.md` (a path from the repository root) when this step runs, and follow it whole. It holds the four per-fork outcomes, how a rebased fork is published and the per-fork result lines. Every rule in it holds for this runbook as if written here.

## 3. Branch first

If step 2 collected no `mode: base` entries and step 2C left no fork pin to move, stop
here and report — including whatever steps 2A and 2C did. **Do not create a
branch or a PR to prove the cadence fired**, and note that a probe upgrade is not
a reason to open one: it changed a binary on this machine, not a file in the
repo. A no-op night is a successful run.

Otherwise cut the worktree before touching a pin, so the edits are never made in
the primary checkout (`git status` there must stay clean — the on-main-write
guard blocks it, and step 1 already promised not to disturb anyone's work):

```bash
bash scripts/worktree.sh new --no-prune chore/drift-bump-<name>-<YYYYMMDD>
```

**Every remaining step runs from that worktree**, including the bumper and the
re-verify — `apply-drift-bump.sh` resolves its target files relative to its own
location, so invoking the worktree's copy edits the worktree's files.

## 4. Bump

Per collected entry, one call:

```bash
bash scripts/upstreams/apply-drift-bump.sh <name> <target-version> --published <the target release's published_at; rc 5 = younger than 72 h, skip it until it ages>
```

An entry with `companion_pins` (claude-code: `CLAUDE_LINUX_X64_SHA256=` beside its
`CLAUDE_VERSION=` pin) also needs `--sha256 <64-hex>`, the new release's
`platforms["linux-x64"].checksum` from its `manifest.json`; without it the bump exits 2.
The registry, the version pin and every companion move together or not at all.

Handle the exit code — do not paper over any of them:

| rc | meaning | do |
|----|---------|-----|
| 0 | bumped (prints `BUMP <name> <old> -> <new>`) | continue |
| 1 | already at that version | skip it; note the guard/registry disagreement |
| 2 | usage / registry / **downgrade refused** | **abort the whole run** and report — a refused downgrade means the guard reported a version older than the pin, which is an upstream or registry problem, not something to work around |
| 3 | SKIP — no `version_pin`, not auto-bumpable | continue with the others; a fork entry (qmd, graphify) lands here because its pin is a fork SHA, so bumping `synced_base` alone would mark the fork as rebased when it isn't. Its pin moves in step 2C with the rebased tip, never by this script |
| 4 | bump failed, both files restored | **abort** and report — the registry's `version_pin.template` no longer matches the file |
| 5 | release-age gate — `--published` missing, or the target is younger than 72 h | skip it, note the date it ages in; a later night retries it |

`--published` is the release's Releases API `published_at`; for a bare tag with
no release, use the tag's date (an annotated tag's tagger date, else its commit's committer date).

If every entry came back rc 1, rc 3 or rc 5, nothing changed: report why, remove the
worktree this run made (`git worktree remove <its path>`; never `worktree.sh prune`,
which also removes other worktrees), and stop. **Do not open an empty PR.** With `--dry-run`, add `--dry-run` to each
call and stop after this step.

## 5. Verify the bump against upstream

Re-run `bash scripts/check-plugin-drift.sh` from the worktree. **Every bumped
entry must now read `CURRENT`.** If one still reads `BEHIND`, the target version
was misread — abort and report; do not "try the next version".

## 6. Ticket

Read `scripts/upstreams/drift-fix-ref/step6-ticket.md` (a path from the repository root) when this step runs, and follow it whole. It holds the ticket search, the `create` call and the body sections it requires. Every rule in it holds for this runbook as if written here.

## 7. Commit

Commit in the worktree. The message needs the attestation trailers in the
**first** commit (a later `--amend` is HARD-blocked in auto-mode):

```text
chore(HIMMEL-<N>): bump <name> pin <old> -> <new> (fork-drift #<issue>)

<one paragraph: which upstream release, what the guard said, that
apply-drift-bump.sh applied both halves mechanically>

Platforms tested: <linux or macos, where the suites below ran>
Security reviewed: <token>
```

Both trailers are earned, not decorative — before writing them, actually run:

```bash
bash scripts/upstreams/test-apply-drift-bump.sh
bash scripts/lib/test-graphify-bin.sh      # or the bumped entry's own suite
```

If a suite fails, fix it or abort. Never write a trailer for a run you did not do.

## 8. Review gate

Run `/pr-check` and loop — fix every finding, re-run — until CR is clean. The
CR-marker hook HARD-blocks `gh pr create` until it is. Then open the PR
referencing the ticket.

## 9. Land on main

A run whose prompt says to stop at the open PR (the nightly cadence) does not
merge: report `landed: <PR url> awaiting merge` and stop.

**The repo rule is ≥1 approval before merge, and this cadence does not get an
exemption for being automated.** An unattended runbook that says "watch CI, then
merge" quietly converts a review requirement into a formality — the one place a
policy bypass is least likely to be noticed, because nobody is watching. So:
green CI is necessary, never sufficient.

Watch CI to green, then hand the merge to the tooling that respects branch
protection — never merge past it:

Armed auto-merge (`ARMAUTOMERGE=1`, `scripts/handover/merge-on-green.sh`) admits
a repo confirmed private, or the one configured public origin when a live read
shows branch protection on the base branch with both `enforce_admins` enabled
and a non-empty required-status-checks list — `origin` is that
origin, so the armed path is available here. Any other public repo, and an
unreadable or check-less protection read, still refuse (exit 12).
`merge-on-green.sh` exits 18 (GitHub-blocked) on a fresh pre-merge `BLOCKED` + `REVIEW_REQUIRED` policy read after green checks, an explicit GitHub base-branch policy / required-check / ruleset rejection at merge time, or `check-ci.sh` exit 5 (a required check never reported, or the required set is unreadable) — once, with one operator DM per (repo, PR, head) and no poll or retry, except one wait and one retry at the same head when a required check restarted at the merge call (exit 17 is the policy refusal: the chief-GO gate, or a solo-mode refusal when `himmel.mergeMode` is set); if no automation identity can satisfy the required review, the merge is a human admin action.
`scripts/handover/pr-merge.sh` (plain-first) remains the alternative.

**Never `--admin`, never a force-merge, never a branch-protection override.** If
the merge is refused for want of an approval, that is the rule working: leave
the PR open, report it as `awaiting approval` in the run summary, and stop. A
blocked merge is a successful run — the drift is captured in a reviewable PR,
which was the point. Do not retry with a stronger flag, and do not "helpfully"
self-approve.

Then `git pull` on main — the next nightly `fork-drift` run sees the pin
current and **auto-closes the tracking issue**; that is the loop closing.

---

## Report

End every run — including the no-op ones — with:

```text
drift-fix <date>
  machine:  <himmel-update chain status: n updated / n skipped / n failed>  (step 1A)
  guard:    <exit code> — <n> BEHIND (<n> pinned, <n> installed-tool, <n> marketplace)
  upgraded: <tool> <old> -> <new>      (or: none)
  markets:  <name> ...                 (or: none — and name any that FAILED)
  awaiting: <tool> <old> -> <new> — operator-triggered: bash scripts/upstreams/apply-tool-upgrade.sh <tool>
  bumped:   <name> <old> -> <new>      (or: none)
  forks:    <fork>: CURRENT | REBASED in this fix (<new tip>, <tag>) | HELD (<the hold's reason>) | OWED to the operator (<command>)   (one line per fork; OWED is not a failed run)
  skipped:  <name> (<why>) ...
  ticket:   HIMMEL-<N>                 (or: none — nothing bumped)
  landed:   <merged PR url>            (or: <where it stopped, e.g. awaiting approval>)
```

After it, one table of every public repository of ours, from `gh repo list
<owner> --visibility public --limit 1000` for both owners, none left out:

| repository | state | what happens next |
|---|---|---|

The state is `current`, `retired` (archived, or the guard says `RETIRE` / `ARCHIVE
IT`) or `held` (reason, owner, day; oldest first). A repository that is not a fork
is `current`; an `EXCLUDED` fork is `held`, with the exclusion's reason; an archived repository is `retired`, fork or not. "What happens next" names who does what, with the command where there
is one; "by hand" alone is never an entry. Archiving a repository and moving a
fork's default branch stay with the operator. A `forks` row of
`scripts/upstreams.json` for the personal account names the repository alone,
with `"owner": "personal"`. A row may carry `role` and `upstream-pr`
both optional; `upstream-pr` (`owner/repo#N`, the pull
request the fork exists for), and with `hold-reason` also `hold-owner` and
`hold-since` (`YYYY-MM-DD`).

A no-op night is a successful run. Say "no drift" and exit 0 — do not invent
work, and do not open a PR to prove the cadence fired.
