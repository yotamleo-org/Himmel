# Initiative runbook

The full text behind the `HIMMEL_INITIATIVE` / `HIMMEL_INITIATIVE_AFK`
SessionStart pointer (`scripts/hooks/inject-initiative.sh`). The
hook injects ~370 B naming the **active steps** and pointing here; this file
carries the bodies. The pointer names the two moments to open it, and an
ordinary session opens it at neither:

- **On a handover resume** — read "First — seed the tasklist" below. It has no
  step token and is not gated by `Active steps:`; it applies whenever this
  session was resumed from a handover.
- **At a natural completion point** — read the `## Steps` sections named by the
  pointer's `Active steps:` line, and ignore the rest.

Take initiative: drive the current work to done without waiting for an explicit
"ship it" each time. Fire only at a *natural completion point* (a logical chunk
of work is finished AND verified), never on every small edit, and never
mid-task.

## First — seed the tasklist

If this session was resumed from a handover (you were asked to "load
`<handover>`"), seed your native tasklist from the handover's ordered step list
BEFORE anything else, whatever heading that list uses (e.g. a "How to execute" /
numbered-steps section): call `TaskCreate` once per step, then `TaskUpdate` each
task as you start and finish it so progress stays glanceable. Keeping it updated
through the run is best-effort. If you were not resumed from a handover, skip
this.

## Steps

Steps run in this canonical order; only the tokens on the pointer's
`Active steps:` line apply to this session.

- **plan** — reserved vocabulary token. No behavior yet.

- **execute** — when a critic-hardened plan exists, hand it to execution:
  invoke `lean-skills:subagent-driven-development` (recommended) to implement it
  task-by-task. Advisory — it does not relax any rail.

- **prcheck** — run `/pr-check` and loop: fix every finding, re-run, until CR is
  clean.

- **pr** — when CR is clean, open or refresh the PR.

- **ticket** — transition the Jira ticket to the appropriate status.

- **merge** — when CR is clean and the PR is open, squash-merge to main.
  Armed auto-merge (`ARMAUTOMERGE=1`) is
  `bash <anchor>/scripts/handover/merge-on-green.sh`, with `<anchor>` the
  primary checkout's absolute path written out (the directory holding the
  `.git` that `git rev-parse --path-format=absolute --git-common-dir` prints —
  what the allow rule was built from; not `printenv HIMMEL_REPO`, which can
  name a worktree), typed as one bare command — no `$HIMMEL_REPO`, quotes, redirect or
  compound (the entry runs from the anchor, and a worker's
  settings carry that exact literal as its allow rule) — it gates on
  `check-ci.sh` green + a certified head SHA and
  merges only then. In the himmel clone it also needs `--go <GO file>` from every
  caller: without the chief's GO for the certified head, stop at the open PR and
  report it ready. It admits a NON-private repo only when that repo is the ONE
  configured public origin AND a live read shows branch protection on the base
  branch with BOTH `enforce_admins` enabled and a non-empty
  required-status-checks list; any other public repo, and a
  protection read that is missing, empty or unreadable, still refuse (exit 12).
  `origin` is that configured origin, so the armed path IS available on this
  repo. The protection read is re-done fresh immediately
  before merging, and every other gate is unchanged. Never `--admin`: the
  approval requirement lives in the ruleset and GitHub enforces it at merge
  time, so a merge refused for want of an approval is the rule working — leave
  the PR open and report it. `scripts/handover/pr-merge.sh` (plain-first)
  remains the alternative outside the himmel clone. Advisory — branch protection still applies.
  Jira close at merge: pass `--jira-transition` when this PR
  completes the cited ticket (`completes-ticket: yes`); omit the flag when the
  ticket spans further PRs (`completes-ticket: no`) — never a default. It closes
  only the first `[KEY]` of the PR title. The separate **ticket** step above
  stays for what the flag cannot serve (a multi-key PR, a ticket completed by
  something other than this merge): the flag is the merge-time close, that step
  the fallback — never both for one ticket. Same rule as
  `docs/handover/worker-preface.md` § Shipping.
  `merge-on-green.sh` exits 18 (GitHub-blocked) on a fresh pre-merge `BLOCKED` + `REVIEW_REQUIRED` policy read after green checks, an explicit GitHub base-branch policy / required-check / ruleset rejection at merge time, or `check-ci.sh` exit 5 (a required check never reported, or the required set is unreadable) — once, with one operator DM per (repo, PR, head) and no poll or retry, except one wait and one retry at the same head when a required check restarted at the merge call (exit 17 is the policy refusal: the chief-GO gate, which asks every caller for a GO file on a himmel change, or a solo-mode refusal when `himmel.mergeMode` is set); if no automation identity can satisfy the required review, the merge is a human admin action.
  A blocked gate on this branch parks it and moves to the next queue item —
  never retry-loop;
  see
  [Park protocol](../../docs/handover/afk-mode.md#park-protocol).

- **public** — RETIRED at the 2026-09-09 cutover: `origin` IS the
  public repo; a merge to `main` (the `merge` step above) is the public
  landing. Nothing to run.

- **handover** — write the handover.

## Scope and limits

- When the `merge` step is NOT on the pointer's `Active steps:` line, do NOT
  merge — merge stays an operator action. The pointer repeats this inline.
- This directive does NOT relax any safety rail. The CR-marker hook still
  HARD-blocks `gh pr create` until a clean `/pr-check`; attestation trailers
  must be in the FIRST commit; reactive `git commit --amend` and self-editing
  `.claude/settings.json` to widen rules are still HARD-vetoed. The pointer
  repeats this inline too.

## Turning it off / narrowing it

Unset the variable named in the pointer (`HIMMEL_INITIATIVE`, or
`HIMMEL_INITIATIVE_AFK` under `HIMMEL_AFK`) in the **launching**
shell and restart claude — env vars do not propagate into a running session.

**Unsetting is not always enough:** the hook also reads the himmel clone's
`.env` (non-clobbering — the process env only *wins*, it does not suppress). If
the worker came from there, unsetting the shell variable just falls back to the
`.env` value. Set it to `0` in the launching shell instead — that wins over
`.env` without touching it. Changing the `.env` entry itself is an **operator**
action: it is gitignored, secret-bearing, and outside what an agent edits.

For per-part control, set it to a comma-separated subset of: `execute`,
`prcheck`, `pr`, `ticket`, `merge`, `public`, `handover`
(e.g. `HIMMEL_INITIATIVE=prcheck,pr`).
