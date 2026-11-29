#!/usr/bin/env bash
# handover/merge-on-green.sh — sanctioned auto-merge chokepoint for armed chains.
#
# Armed/overnight chains build each ticket to a green, CR-clean PR
# and STOP: the merge action the `merge` worker runs itself hits the Opus auto-mode
# classifier ("Merge Without Review") and is denied. arm-resume does NOT relaunch
# with --dangerously-skip-permissions (that would turn off ALL guards), so the
# chain never merges.
#
# This is the narrow, self-gating merge path the operator authorizes via a
# specific standing allow-rule. Workers type the anchor's literal path,
# `bash <anchor>/scripts/handover/merge-on-green.sh`: it matches the generated
# `Bash(bash <anchor>/scripts/handover/merge-on-green.sh:*)` rule as plain text.
# The relative spelling `bash scripts/handover/merge-on-green.sh` from a
# worktree root is admitted by guard-pr-check-literal.sh when this copy equals
# the anchor's or, on a branch behind main that never touched it, its
# merge-base's, and it hands off to the anchor's own copy on a relative entry.
# The spelling that goes through the HIMMEL_REPO variable carries a shell
# expansion, so no allow rule can match it and the auto-mode classifier decides
# it run to run; guard-pr-check-literal.sh refuses that spelling in himmel
# sessions and prints the literal — never a raw
# `gh pr merge` (still classifier-blocked) and never a permission widening.
# It merges ONLY on: opt-in (ARMAUTOMERGE=1) AND a PRIVATE github repo
# — or, the ONE configured public origin, live-verified under
# branch protection with required status checks — AND the PR targets that repo's
# DEFAULT branch (repo-bound alone would still let it merge a PR against ANY base, even though
# inject-initiative.sh documents the scope as "squash-merge to PRIVATE main")
# AND check-ci.sh exit 0 (all checks green + all review threads resolved + no
# review requesting changes) AND the certified head SHA is still the PR head at
# merge time (`--match-head-commit`). Public propagation stays operator/bridge.
#
# The base-branch binding is RE-VERIFIED immediately before merging, after the
# check-ci gate: check-ci.sh watches CI to
# green and can block for minutes, and GitHub allows retargeting a PR's base
# (`gh pr edit --base`) WITHOUT moving its head SHA — so a base checked once,
# early, can go stale during that window, and `--match-head-commit` alone would
# not catch it (it only pins the HEAD). A fresh base/default-branch read that
# disagrees with the certified base fails closed, same as the first check.
#
# RESIDUAL: the re-verification and
# the `gh pr merge` are two separate API calls, so a retarget landing in the
# gap between them still slips through. That window is IRREDUCIBLE client-side
# — `gh pr merge` pins the head (`--match-head-commit`) but offers no
# `--match-base-ref`, so some network round-trip always separates the last read
# from the merge. What the re-verify above buys is the SIZE of the window:
# minutes (a check-ci CI watch) -> one round-trip. Closing the remainder needs
# enforcement at the GitHub merge boundary itself (a repository ruleset or a
# merge queue) — server-side and outside this agent-writable worktree, which is
# also what this same lever needs. Not reordering the local
# audit I/O below to shave it further: those are two local file writes against
# a network round-trip, and the MERGING record is deliberately written BEFORE
# the merge so a crash still leaves a durable trace.
#
# The PreToolUse block-unresolved-cr-merge hook fires on the AGENT's Bash call
# (this script), not on the `gh pr merge` this script spawns as a subprocess —
# by design: this wrapper IS the sanctioned gated path and embeds the same
# (stronger, because it WATCHES) predicates via check-ci.sh.
#
# Usage: merge-on-green.sh [<pr-selector>] [--dry-run] [--jira-transition] [--worker-doc PATH] [--go GOFILE]
#   selector           optional PR number / branch / url; defaults to the
#                      PR a --go file name <pr>.<head> names, else the
#                      current branch
#   --dry-run          run every gate, print the intended merge, then STOP
#                      (no merge)
#   --jira-transition  opt IN to auto-transitioning the ticket on this merge
#                      (see "Jira auto-transition is opt-in"
#                      below; default is a PARTIAL merge: the ticket status is
#                      left unchanged, and the PR body's remainder (a `Remaining:`
#                      line or the deferred lines under `## Ticket coverage`) is
#                      posted to it as a comment, never Done; a body with
#                      neither is refused, exit 26)
#   --go GOFILE        the chief's GO file, <handover root>/.locks/go/<pr>.<head>.
#                      A chief worker MUST pass it, so the merge command itself names
#                      the review it relies on; it must be the file for THIS PR at
#                      the certified head (else exit 17), and the verified evidence
#                      (file, pr, head, trust id) is printed. Any other caller may
#                      pass it, and then it is checked the same way.
#   --worker-doc PATH     the worker's brief doc (else $HIMMEL_WORKER_SESSION_DOC); its
#                      `> **Completes ticket:** yes|no` line above `## Results`
#                      (any no wins; lines below Results are ignored) binds the merge:
#                      no ignores --jira-transition with a warning, yes without
#                      the flag warns; either way a transition happens only on
#                      the flag. No line or an unreadable doc: no effect.
#   A PR found CLOSED unmerged sends its In Review ticket back to To Do too.
#
# After a CONFIRMED merge it best-effort prunes the local worktree checked out
# on the PR's head branch — plain `git worktree remove`, never
# --force; a dirty, locked, tip-moved or own-cwd tree is reported and kept, and
# an IN-USE tree (a live process holding it) is now detected up
# front and skipped rather than let git's non-atomic-on-Windows remove gut it —
# a remove that still fails part-way through is reported as `gutted`, never as
# "kept". The outcome rides the MERGED audit line as
# `prune=<outcome> branch=<outcome>` and NEVER changes the exit code.
#
# It also clears the branch's pending CR marker through the sanctioned
# chokepoint `scripts/cr/clear-review-marker.sh` — never a raw `rm`,
# so the ledger/CI gates still decide. Timing is forced: the clear runs right
# after the check-ci gate and BEFORE the merge, because after a squash merge the
# evidence the chokepoint needs is gone — GitHub's deleteBranchOnMerge removes
# the remote head branch, and clear-cr-marker's marker-endpoint binding then
# refuses (exit 16) for every merged branch. At this point the PR is open at the
# certified sha and check-ci is green, i.e. exactly the state that certifies a
# clear; and clear-cr-marker re-validates the branch tip + marker itself, so a
# push racing this window makes it refuse rather than clear something unproven.
# Best-effort for the exit code (an unclearable marker must not block a green
# merge) but LOUD: the outcome rides the MERGED audit line as
# `marker=<cleared|absent|clear-rc=N>`. It also sits BEFORE the base/privacy
# re-verification, which must stay the last thing before `gh pr merge` — so a
# gate that refuses after it (a retarget caught by 3b, a failing merge) leaves
# an already-cleared marker. That is accepted, not overlooked: the clear was
# certified on its own evidence, and the marker gates `gh pr create` for a PR
# that by then already exists; the next push re-mints it.
#
# After a confirmed merge the anchor's conflicts.py records one ledger row per conflict the PR's author resolved (the no-file-holds
# work, so every resolved conflict is reviewable), and with HIMMEL_CONSOLE_DOC set a Results bullet says so (`conflicts recorded for PR #<n> ...`, or `conflicts not recorded
# ...` when the recorder failed). The outcome rides the MERGED audit line as `conflicts=<result>` and NEVER changes the exit
# code: see record_conflicts.
#
# After a confirmed merge it also asks `release bucket-check` whether the ticket was in the current version's bucket: one read-only
# call, which can make one live Jira read of up to 5 s, cut at MERGE_BUCKET_TIMEOUT_SECS (default 30, a value can only shorten it)
# and not made at all when neither timeout nor gtimeout is on PATH. The answer rides the MERGED audit line as
# `bucket=<IN|NONE|APPROVED|OUTSIDE|DONE|unread|not-asked>` and NEVER changes the exit code. OUTSIDE and DONE also print a
# `LEAK ... Not stopped.` line on stderr, write one `bucket-leak` row to status-events.jsonl and send one line to the owning
# chief's inbox (HIMMEL_CONSOLE_NAME); unread (no usable answer) writes a row with verdict=unread and sends no inbox line.
#
# Exit codes:
#   0   merged (including a confirmed remote merge where gh itself exited
#       non-zero afterwards, and regardless of the post-merge prune outcome),
#       or --dry-run passed, or no PR — nothing to merge
#   2   a relative-entry copy that is not the anchor's handed off and was
#       refused (anchor-handoff.sh): HIMMEL_REPO unset/empty, or
#       the anchor carries no scripts/handover/merge-on-green.sh
#   10  not opted in (ARMAUTOMERGE unset/false) — refused
#   11  required tool missing (gh / git)
#   12  not a private github repo (public or undeterminable), or the PR's base
#       branch is not the repo's default branch (undeterminable counts too) —
#       refused fail-closed. Also returned by the pre-merge re-verification of
#       the same binding (see above) if the base changed after the gate.
#       Also returned when the repo is public and is NOT the
#       configured public origin, or IS the configured public origin but its
#       branch protection is unreadable or lacks required status checks —
#       at either the guard-2b check or the pre-merge re-check. Also returned,
#       with no merge and no DM, when the repo reads changed (privacy, default
#       branch or public-origin protection) while a required check that
#       restarted at the merge call was awaited.
#   13  cannot resolve the PR, its head SHA, or a well-formed metadata line
#       (six pipe-joined fields incl. the head branch), or cannot read the
#       pre-merge policy — refused
#   14  check-ci gate not green (unresolved threads / red CI / changes requested),
#       including checks still pending after 3 deadline rounds, or the PR no
#       longer OPEN at the certified head between those rounds, or a required
#       check that restarted at the merge call is still running after its wait
#       or past the wait's deadline, or the PR no longer reads OPEN at the same
#       head, base and title during that wait, or that check settled red
#       (alerted through merge_watch_alert, as check-ci's own red is)
#   15  merge failed (gh error, incl. a --match-head-commit head-moved abort, a
#       branch-delete error where the PR did NOT reach MERGED, an indeterminate
#       post-merge PR-state query, a MERGED state whose head does not match the
#       certified sha (a different commit merged concurrently — either after
#       gh's own merge call failed, or while a gh-accepted merge sat queued), a
#       MERGED state at the certified sha but a different base (a concurrent
#       retarget — same two windows), or a gh-accepted merge the PR never
#       confirmed as MERGED). Also an INDETERMINATE outcome: a gh FAILURE whose
#       PR was still OPEN through the bounded confirmation poll (a merge accepted server-side but reported as failed can still land, so
#       an unproven outcome is reported as pending-unconfirmed, never REFUSED)
#   16  audit sink not writable, or the MERGING record could not be written —
#       refused (an unauditable merge must not proceed)
#   17  policy-refused by the chief-GO gate, in four cases: (1) HIMMEL_CONSOLE_LEG
#       is truthy and the chief's GO file for this PR at the certified head is
#       missing, stale or unresolvable, or --go is absent or names a different
#       file than that GO (another PR or head, or a missing file); (2) any caller
#       passed --go and it fails the same checks; (2b) the GO is valid but a judge
#       NO-GO for the PR at or after the head stands (go-head-nogo.sh's
#       go_head_nogo), or its verdict scope or a verdict cannot be read, also read again
#       before the retry of a merge refused while a required check restarted; (3) solo mode (git config
#       himmel.mergeMode) is set to a value other than 'solo', or to 'solo' under
#       HIMMEL_CONSOLE_LEG or in the himmel clone (the PR's repo carries
#       chief-kit/go.sh, or the anchor does and its origin does not name
#       another github.com repo) — checked after check-ci, before any merge
#       call, on --dry-run too (see the solo-mode and chief-GO gates below). Before
#       this code also carried the GitHub-blocked refusals now reported as 18.
#   18  GitHub-blocked — alerted once, and the merge is retried only once, at
#       the same head, when a required check restarted at the merge call:
#       check-ci exit 5 (a required check never reported, or the required set is
#       unreadable), check-ci exit 6 (GitHub's mergeStateStatus refuses while
#       every gate is green), green checks that still leave
#       BLOCKED + REVIEW_REQUIRED, or
#       gh refusing the merge on branch policy / a required check / a ruleset
#       with no required check restarting, an unreadable check read during
#       the wait for a restarting one, or the one retry at the same head
#       being refused too.
#       Each prints one `MERGE-BLOCKED` line and sends one operator DM per
#       (repo, PR, head) via scripts/lib/merge-block-alert.sh; the audit line
#       carries `rule=`. An unsatisfiable rule needs a human admin action. A red
#       CI (check-ci 1) stays 14 — a failing required check is named in check-ci's
#       own alert; a required check that restarted at the merge call and settled
#       red also exits 14, named in this script's own `merge_watch_alert` call.
#   19  no anchor: HIMMEL_REPO is unset, empty, or does not resolve
#       to a readable scripts/check-ci.sh — refused before any gate runs. This
#       script runs from a worker's own worktree, so a missing anchor must never
#       fall back to resolving check-ci.sh (or go-gate.sh / handover-path.sh,
#       below) as its own sibling — that sibling is the branch under review.
#       Set HIMMEL_REPO to the primary himmel checkout in the launching shell.
#   20  PR title fails the conventional-commit + ticket gate,
#       checked immediately before merging (same staleness class as the
#       base-branch re-verification above — the title can be edited in the
#       GitHub UI any time up to the merge) — refused: this title would land
#       as main's commit subject verbatim on the squash merge. Also returned
#       if the title cannot be re-queried at all.
#   21  trust-path gate: the PR changes a path matching the
#       default branch's scripts/ci/ci-trust-paths.txt and carries no valid
#       trust-reviewed GO (chief-kit/go.sh --trust-reviewed) for this PR at
#       the certified head — for every caller, chief worker or not. Also when
#       the gate cannot prove the PR touches no trust path: the list unreadable,
#       empty, invalid, or missing on the anchor's own repo; the file listing
#       unreadable or short of changed_files; the head moving while listed; or,
#       for a trust-path PR, the anchor behind origin and unable to
#       fast-forward to it (an anchor that can is pulled and the gate re-runs). Checked after the
#       chief-GO gate, before any mutation, on --dry-run too.
#   22  main-red gate: the newest COMPLETED, non-cancelled run
#       of the CI workflow on the default branch cannot be established: its run list
#       cannot be read, or its full
#       --limit 50 window holds no completed non-cancelled run (a shorter list
#       with none is audited `main-red=no-completed-run` and proceeds), or a run
#       being re-run has an unreadable previous attempt. A RED main no longer
#       exits 22: the PR's own checks are green by now (exit 14
#       otherwise), so it merges and the newest completed run, if red, is
#       audited `MAIN-RED main-red-advisory ... via=advisory run=<id>
#       suites=<failed suites>` with one `MAIN-RED advisory:` line on stderr.
#       A PR that declares the fix (`Fixes-main-red: run=<id>`/`suite=<name>`
#       verified against the run, or a chief fix-GO from go.sh --fix-main-red)
#       or whose red is cap-only is audited `via=<declaration>`/`via=cap-only`
#       instead; those labels no longer gate anything. An advisory or declared-fix
#       merge (not a cap-only pass) queues one `ci.yml` re-check (MAIN-RECHECK). After the trust-path
#       gate, before any mutation, on --dry-run too.
#   23  plugin-bump recheck: the PR changes a file under
#       marketplace/plugins/ and `check-plugin-drift.sh --bump-required`, run
#       from the freshly fetched base tip's own copy against the certified PR
#       head, refuses it against the live base (a PR changed a plugin without
#       raising its version above the base's, or bumped one with no other
#       plugin change, or a release cut is not above a version already
#       landed). Also when the file list, the base or head
#       fetch, the checker blobs or the scratch repo cannot be read, a checker
#       blob is empty, the checker exits 0 without its fixed
#       success line (empty or unrelated output), or the fetched
#       head is not the certified sha. Run again before the retry of a merge
#       refused while a required check restarted. After the main-red gate, before
#       any mutation, on --dry-run too.
#   24  static re-check: the merge of the live base tip and the certified PR head
#       (built in a throwaway repo) fails a static check the gate runs (the
#       sr_run calls in the STATIC RE-CHECK GATE), so two PRs that are each
#       green alone are red together; the message names every failing check.
#       Also when the base or head fetch, the certified-head match, git merge-tree, the
#       scratch repo or a check script (missing, or over its 150 s ceiling)
#       fails, or neither timeout nor gtimeout is on PATH to enforce that
#       ceiling. A textual conflict is not refused here: it defers to the
#       behind-main path. After the plugin-bump gate, before any mutation, on
#       --dry-run too.
#   25  local-commit guard: run from a checkout on the PR's head branch whose
#       HEAD carries commits the PR head does not (`git rev-list <head>..HEAD`
#       non-empty), or whose HEAD cannot be compared with the PR head. Checked
#       right after the PR metadata read, before any gate, on --dry-run too.
#   26  partial-merge remainder: the merge is contract=no (no
#       --jira-transition, or the brief says completes-ticket: no) on a ticket-tagged
#       PR whose body has neither a `Remaining:` line nor a `<ask>: deferred -> <KEY>`
#       line under `## Ticket coverage`, or whose every remaining ask is deferred to
#       other tickets (this merge then completes the ticket), or whose `owed -> chief` line
#       names a relative repo path (code, which belongs on a `Remaining:` line), or whose body
#       cannot be read, or when the anchor's scripts/lib/pr_remainder.py is missing, prints no
#       answer or gives no chief-owed field under --units. The refusal names the missing line
#       or the path. Checked after the title gate, before the audit preflight, on --dry-run too.
#       Also reached after a refused merge call, when the body as it reads after a
#       restarted required check was awaited fails the same check (restart-gate-3d).
#   27  --go was given and no OPEN PR resolved (no PR for the target, or it is
#       CLOSED, or its state is empty or unknown): nothing was merged. A PR
#       already MERGED at the head the GO file names exits 0 ("already
#       merged"); --dry-run and a run without --go keep the clean no-op exit 0.
#
# Environment:
#   ARMAUTOMERGE           Must be truthy (1/true/on/yes) to enable at all.
#   MERGE_STATIC_RECHECK   0 turns the static re-check (exit 24) off; unset or
#                          anything else leaves it on. The one off switch.
#   MERGE_ON_GREEN_LOG     Audit-log path override. Default:
#                          "$(git rev-parse --git-dir)/merge-on-green.log".
#   HIMMEL_CONSOLE_LEG     Exported (=1) by chief-kit/headed-arm-worker.sh into
#                          every chief-spawned worker. Truthy => the merge needs
#                          <handover_root>/.locks/go/<pr>.<certified head sha>
#                          containing head=<that sha> and a verifying mac=
#                         written by the chief via
#                          chief-kit/go.sh. Unset/falsy =>
#                          no GO gate.
#   HANDOVER_DIR           Where go_resolve_root (scripts/lib/go-gate.sh)
#                          resolves that GO file; empty or the harness repo's
#                          own stub => the anchor .env's HANDOVER_DIR.
#                         Read only under HIMMEL_CONSOLE_LEG.
#   HOME                   Locates the GO key (~/.config/himmel/go-hmac.key)
#                          the mac is verified with; read only under
#                          HIMMEL_CONSOLE_LEG.
#   HIMMEL_REPO            The anchor: every script
#                          and lib this gate sources or runs resolves from
#                          $HIMMEL_REPO/scripts/..., never as a sibling of this
#                          script's own BASH_SOURCE. Required; unset/empty/
#                          unreadable refuses with exit 19 (see above). A
#                          registered chokepoint seam: set it in the launching
#                          shell, never as a per-call prefix.
#
# Jira auto-transition is opt-in per merge (--jira-transition
# above). It used to fire unconditionally on every merge and closed
# while sibling work (T1, T6) was still outstanding — one of the
# two closes had no open PR, no branch and no commit referencing the ticket
# at all, because the owed work lived only in a design doc's task list. An
# "only transition when no other PR references this ticket" heuristic
# CANNOT catch that case (there is nothing PR-shaped to check), so it cannot
# be the primary fix, only an optional secondary guard layered on top of
# opt-in. Do not "improve" this back into an open-PR check; make the caller
# ask for the transition instead. See jira_auto_transition_on_merge below.
#
# GATE INTEGRITY: `gh`, `check-ci.sh`,
# go-gate.sh and handover-path.sh are NOT environment-overridable in the
# widening sense — a contaminated/inherited launching environment must not be
# able to swap the merge gate for a permissive stand-in. `gh` is resolved off
# PATH. check-ci.sh / go-gate.sh / handover-path.sh resolve from the
# HIMMEL_REPO anchor, NEVER as a sibling of this script's own BASH_SOURCE:
# a sibling resolution would let the worktree copy of those
# files decide the merge. This closes the MALICIOUS-branch half: every
# other helper (coderabbit-available.sh, merge-block-alert.sh, worktree-inuse.sh,
# clear-review-marker.sh) is sourced or executed from the anchor too, and only
# after it resolved — nothing of this script's own tree is read, so the entry
# script is the only branch-controllable byte left. HIMMEL_REPO is a registered
# chokepoint seam (scripts/chokepoints.json), so a per-call `HIMMEL_REPO=. bash …`
# re-pointing it at the branch is denied.
# Workers are told to type the anchor's literal path,
# `bash <anchor>/scripts/handover/merge-on-green.sh`, which never runs a branch's own copy. The relative entry
# (`bash scripts/handover/merge-on-green.sh`, still pre-approved, retirement planned) now hands off to the anchor's own copy on a
# relative invocation too, the same one-hop, fail-closed pattern
# scripts/cr/anchor-handoff.sh uses for the scripts/cr/ gate writers.
# HIMMEL_REPO is the anchor the rest of the harness already trusts
# (himmel-doctor.sh, luna-upgrade-all.sh, ...), set at install time by
# setup.sh/adopt.sh, never by a branch under review; a missing or unreadable
# anchor fails CLOSED (exit 19), it never falls back to the sibling. Tests exercise the wrapper against stubs by running a COPY of the
# script tree with a stub `gh` on PATH and HIMMEL_REPO pointed at that same
# copy (or a second, distinct fixture tree to prove the anchor decides) —
# never via a caller-settable override of the gate logic itself.
set -uo pipefail
# NOT set -e: this script inspects sub-call exit codes (check-ci, gh) explicitly
# and must fail CLOSED with its own codes, never abort mid-gate.
# A relative-entry copy that is not the anchor's hands off to it
# (the same one-hop, fail-closed pattern scripts/cr/anchor-handoff.sh uses).
case "${BASH_SOURCE[0]}" in */*) _ah_d="${BASH_SOURCE[0]%/*}" ;; *) _ah_d=. ;; esac
. "$_ah_d/../cr/anchor-handoff.sh" || exit 2
# Parameter expansion, not dirname: a PATH-shadowed dirname must not pick
# what is sourced before the seam guard.
case "${BASH_SOURCE[0]}" in */*) _csg_dir="${BASH_SOURCE[0]%/*}" ;; *) _csg_dir=. ;; esac
# Refuse a chokepoint seam that differs from the session's launch env.
_csg_lib="$_csg_dir/../lib/chokepoint-seam-guard.sh"
# shellcheck source=scripts/lib/chokepoint-seam-guard.sh
# shellcheck disable=SC1091
if ! { [ -r "$_csg_lib" ] && . "$_csg_lib"; }; then
    echo "merge-on-green.sh: cannot load $_csg_lib - refusing" >&2
    exit 96
fi
chokepoint_seam_guard scripts/handover/merge-on-green.sh || exit 96
# an inherited gh-read knob must not load code or fail a read this gate makes
unset _GHR_LOAD_DOTENV GH_READ_REFUSED_FILE GH_READ_OFF GH_READ_TIMEOUT GH_READ_NO_MAIN_FALLBACK GH_READ_QUIET


GH="gh"
# Reads whose answer is the same for any caller go through the helper in its executed form, as "$GH_READ_BIN".
# GH stays the literal gh: every write, and every read whose answer depends on the caller's permission.
GH_READ_BIN="$_csg_dir/../lib/gh-read.sh"
[ -f "$GH_READ_BIN" ] || GH_READ_BIN=gh
# The ONE public repo armed auto-merge may target. Deliberately a
# fixed literal, NOT environment-overridable: the GATE INTEGRITY paragraph above
# forbids an env seam on a merge gate, and this one would be the WIDENING kind —
# a contaminated launching environment could point the lever at an arbitrary
# public repo, which is precisely what the one-named-repo relaxation exists to
# prevent. Tests exercise this shipped value through the stub `gh`'s reported
# nwo, never through an override.
#
# Not a reuse of `merge-public-on-green.sh`'s CR_PUBLIC_REPO (same default,
# different name on purpose): that lever's binding is public-PINNED — the pin
# NARROWS what a human-only, CLAUDECODE-self-refusing Telegram chokepoint may
# touch, so an ambient override there costs nothing an agent could reach. Here
# the binding WIDENS a safety boundary instead, so sharing that name or its
# overridability would smuggle a widening seam in under a narrowing one's
# reputation. docs/internals/enforcement.md already records keeping the two
# scripts separate rather than building a shared "which repo class" switch;
# this constant staying its own fixed literal is that decision holding.
HIMMEL_PUBLIC_ORIGIN_NWO="yotamleo-org/Himmel"

_mog_argv=("$@")
selector=""
DRY_RUN=0
JIRA_TRANSITION_OPT_IN=0
GO_FLAG=""
WORKER_SESSION_DOC="${HIMMEL_WORKER_SESSION_DOC:-}"
while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run) DRY_RUN=1; shift ;;
        --jira-transition) JIRA_TRANSITION_OPT_IN=1; shift ;;
        --go)
            if [ $# -lt 2 ] || [ -z "$2" ] || [ "${2#-}" != "$2" ]; then echo "merge-on-green: --go needs the path of the chief's GO file" >&2; exit 10; fi
            GO_FLAG="$2"; shift 2 ;;
        --worker-doc)
            if [ $# -lt 2 ] || [ -z "$2" ] || [ "${2#-}" != "$2" ]; then echo "merge-on-green: --worker-doc needs a path" >&2; exit 10; fi
            WORKER_SESSION_DOC="$2"; shift 2 ;;
        -h|--help)
            sed -n '2,/^set -uo pipefail/p' "${BASH_SOURCE[0]}" | sed '$d' | sed 's/^# \{0,1\}//'
            exit 0 ;;
        -*) echo "merge-on-green: unknown option: $1" >&2; exit 10 ;;
        *)
            if [ -n "$selector" ]; then
                echo "merge-on-green: only one PR selector allowed (got '$selector' and '$1')" >&2
                exit 10
            fi
            selector="$1"; shift ;;
    esac
done
if [ -z "$selector" ] && [[ "${GO_FLAG##*/}" =~ ^([1-9][0-9]*)\.[0-9a-f]{40}$ ]]; then
    selector="${BASH_REMATCH[1]}"
fi

# _truthy — the same truthiness test the worker resolver uses.
_truthy() {
    case "$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')" in
        ''|0|false|off|no) return 1 ;;
        *) return 0 ;;
    esac
}

# Resolve the audit sink: MERGE_ON_GREEN_LOG override, else the per-repo git-dir
# log. Empty (no override, no git dir) means stdout-only auditing.
_audit_sink() {
    if [ -n "${MERGE_ON_GREEN_LOG:-}" ]; then printf '%s' "$MERGE_ON_GREEN_LOG"; return; fi
    local gd; gd=$(git rev-parse --git-dir 2>/dev/null || true)
    [ -n "$gd" ] && printf '%s' "$gd/merge-on-green.log"
}

# Structured audit line to stdout (the transcript — always) AND the append log.
# A file-write failure is SURFACED and PROPAGATED as rc 1 (a silent audit gap is
# exactly what the reversible/auditable constraint forbids); the pre-merge
# audit_preflight below turns an unwritable sink into a hard refusal BEFORE any
# merge, and the MERGING call site re-checks rc to close the preflight→write race.
audit() {
    local line ts logf rc=0
    ts=$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo '?')
    line="$ts merge-on-green $*"
    echo "$line"
    logf=$(_audit_sink)
    if [ -n "$logf" ]; then
        printf '%s\n' "$line" >>"$logf" 2>/dev/null || {
            echo "merge-on-green: WARNING — could not write the audit log at $logf" >&2
            rc=1
        }
    fi
    return "$rc"
}

# Preflight the audit sink before a merge — an unauditable merge must not
# proceed (the ticket's reversible/auditable constraint). A sink that resolves
# to empty (no git dir + no override) is allowed: stdout auditing still records
# to the transcript. rc 1 = configured sink is not writable.
audit_preflight() {
    local logf; logf=$(_audit_sink)
    [ -z "$logf" ] && return 0
    ( printf '' >>"$logf" ) 2>/dev/null && return 0
    return 1
}

# Branch-protection detail for the refusal message/audit line, set by
# public_origin_merge_allowed below.
PUBLIC_ORIGIN_REASON=""
PUBLIC_ORIGIN_DETAIL=""

# The private-only boundary (guard 2b / the pre-merge re-check)
# widens to admit ONE named public repo — the configured public origin — and
# ONLY while GitHub itself is enforcing required status checks on the branch
# being merged into. That protection is the whole basis of the relaxation: on a
# private repo the blast radius of a bad armed merge is internal, on a public
# one it is not, so the lever leans on a server-side gate the agent cannot
# weaken. Fail CLOSED on every unreadable field — a 404, an empty body, a
# protection object without required_status_checks, or an empty contexts/checks
# list all refuse, never "assume protected".
#
# The protection can come from the CLASSIC endpoint, from an
# effective RULESET, or both — HIMMEL_PROTECTION_SOURCE picks which source(s)
# satisfy the gate (classic | ruleset | either | both; either is the default).
# Each source reads ONLY required status checks (+ enforce_admins for classic;
# active enforcement + no bypass actor for a ruleset). It deliberately infers
# NOTHING about reviews:
# rulesets can require approvals even when `/branches/main/protection` returns
# `required_pull_request_reviews: null`. That null is CORRECT — do not "fix"
# it or gate this helper on approvals. The pre-merge PR-policy read below
# catches BLOCKED + REVIEW_REQUIRED; GitHub still enforces rulesets at merge
# time. A refusal is reported as policy-refused, never bypassed (which is also
# why this lever never passes `--admin`).
#
# Like HIMMEL_PUBLIC_ORIGIN_NWO the mode is a FIXED LITERAL, not an env seam:
# an ambient variable must not be able to steer a merge gate, and `ruleset` /
# `either` are the widening choices. An adopter chooses by editing the line.
HIMMEL_PROTECTION_SOURCE="either"

# Which source(s) satisfied the widened gate, for the audit line.
PUBLIC_ORIGIN_SOURCE=""

# _protection_classic <nwo> <branch> — rc 0 = the classic endpoint shows
# enforce_admins on AND >=1 required status check. Sets PROT_CLASSIC_DETAIL.
_protection_classic() {
    local nwo="$1" branch="$2" prot admins rest n_contexts n_checks
    PROT_CLASSIC_DETAIL="unreadable"
    # shellcheck disable=SC2016  # jq program: $c is a jq variable, not shell
    prot=$("$GH" api "repos/$nwo/branches/$branch/protection" \
            --jq '((.required_status_checks.contexts // []) | if type == "array" then map(select(type == "string")) | unique else [] end) as $c | "\(.enforce_admins.enabled // false)|\($c | length)|\((.required_status_checks.checks // []) | if type == "array" then [.[] | .context? | select(type == "string")] | unique - $c | length else 0 end)"' 2>/dev/null || true)  # gh-main-ok: permission-dependent answer  # jq-alt-ok: every `//` default here is the FAIL-CLOSED answer, so swallowing false is harmless — absent, null and false all yield the value that REFUSES (enforce_admins must equal the string "true"; an empty contexts/checks list means zero required checks). has() would be weaker, not stronger: it would read a present-but-false enforce_admins as satisfied.
    [ -n "$prot" ] || return 1
    admins=${prot%%|*}
    rest=${prot#*|}
    n_contexts=${rest%%|*}
    n_checks=${rest##*|}
    case "$n_contexts" in ''|*[!0-9]*) n_contexts=0 ;; esac
    case "$n_checks" in ''|*[!0-9]*) n_checks=0 ;; esac
    PROT_CLASSIC_DETAIL="enforce_admins=$admins required_checks=$((n_contexts + n_checks))"
    [ "$admins" = "true" ] || return 1
    [ "$((n_contexts + n_checks))" -gt 0 ] || return 1
    return 0
}

# _protection_ruleset <nwo> <branch> — rc 0 = the branch's effective rules
# (rules/branches/<b>) carry >=1 required status check AND every contributing
# ruleset (rulesets/<id>) is `active` with NO bypass actor. ANY bypass actor
# refuses (RepositoryRole admin, bypass_mode pull_request or always alike): it
# can merge past the required checks, which is exactly what the gate leans on
# them not allowing. An unreadable / null / non-array field is the refusing
# answer. Sets PROT_RULESET_DETAIL.
_protection_ruleset() {
    local nwo="$1" branch="$2" rules n_checks ids id rs enf byp
    PROT_RULESET_DETAIL="unreadable"
    # shellcheck disable=SC2016  # jq program: $r is a jq variable, not shell
    rules=$("$GH" api "repos/$nwo/rules/branches/$branch" \
            --jq '(if type == "array" then . else [] end) | [.[] | select(.type == "required_status_checks")] as $r | "\([$r[] | .parameters.required_status_checks | if type == "array" then length else 0 end] | add | if . == null then 0 else . end)|\([$r[] | .ruleset_id] | unique | join(","))"' 2>/dev/null || true)  # gh-main-ok: permission-dependent answer
    [ -n "$rules" ] || return 1
    n_checks=${rules%%|*}
    ids=${rules#*|}
    case "$n_checks" in ''|*[!0-9]*) n_checks=0 ;; esac
    PROT_RULESET_DETAIL="required_checks=$n_checks ids=${ids:-none}"
    [ "$n_checks" -gt 0 ] || return 1
    case "$ids" in ''|*[!0-9,]*) return 1 ;; esac
    local IFS=,
    for id in $ids; do
        [ -n "$id" ] || return 1
        rs=$("$GH" api "repos/$nwo/rulesets/$id" \
                --jq '"\(.enforcement)|\(.bypass_actors | if type == "array" then length else -1 end)"' 2>/dev/null || true)  # gh-main-ok: permission-dependent answer
        [ -n "$rs" ] || { PROT_RULESET_DETAIL="$PROT_RULESET_DETAIL ruleset=$id:unreadable"; return 1; }
        enf=${rs%%|*}
        byp=${rs#*|}
        PROT_RULESET_DETAIL="$PROT_RULESET_DETAIL ruleset=$id:enforcement=$enf,bypass_actors=$byp"
        [ "$enf" = "active" ] || return 1
        [ "$byp" = "0" ] || return 1
    done
    return 0
}

# public_origin_merge_allowed <nwo> <default-branch> [reason-suffix]
# Sets PUBLIC_ORIGIN_REASON / _DETAIL (refusal) or PUBLIC_ORIGIN_SOURCE (allow).
public_origin_merge_allowed() {
    local nwo="$1" branch="$2" suffix="${3:-}" c_ok=0 r_ok=0
    PUBLIC_ORIGIN_DETAIL=""
    PUBLIC_ORIGIN_SOURCE=""
    if [ "$nwo" != "$HIMMEL_PUBLIC_ORIGIN_NWO" ]; then
        PUBLIC_ORIGIN_REASON="not-private${suffix}"
        return 1
    fi
    PUBLIC_ORIGIN_REASON="not-protected${suffix}"
    if [ -z "$branch" ]; then
        PUBLIC_ORIGIN_DETAIL="no-branch"
        return 1
    fi
    case "$HIMMEL_PROTECTION_SOURCE" in
        classic)
            _protection_classic "$nwo" "$branch" && c_ok=1
            PUBLIC_ORIGIN_DETAIL="classic:$PROT_CLASSIC_DETAIL" ;;
        ruleset)
            _protection_ruleset "$nwo" "$branch" && r_ok=1
            PUBLIC_ORIGIN_DETAIL="ruleset:$PROT_RULESET_DETAIL" ;;
        either)
            if _protection_classic "$nwo" "$branch"; then
                c_ok=1
                PUBLIC_ORIGIN_DETAIL="classic:$PROT_CLASSIC_DETAIL"
            else
                _protection_ruleset "$nwo" "$branch" && r_ok=1
                PUBLIC_ORIGIN_DETAIL="classic:$PROT_CLASSIC_DETAIL ruleset:$PROT_RULESET_DETAIL"
                [ "$r_ok" = "1" ] && PUBLIC_ORIGIN_DETAIL="ruleset:$PROT_RULESET_DETAIL"
            fi ;;
        both)
            _protection_classic "$nwo" "$branch" && c_ok=1
            _protection_ruleset "$nwo" "$branch" && r_ok=1
            PUBLIC_ORIGIN_DETAIL="classic:$PROT_CLASSIC_DETAIL ruleset:$PROT_RULESET_DETAIL"
            [ "$c_ok$r_ok" = "11" ] || { c_ok=0; r_ok=0; } ;;
        *)
            echo "merge-on-green: HIMMEL_PROTECTION_SOURCE='$HIMMEL_PROTECTION_SOURCE' is not one of classic|ruleset|either|both — refusing (fail closed)." >&2
            PUBLIC_ORIGIN_DETAIL="unknown-protection-source=$HIMMEL_PROTECTION_SOURCE"
            return 1 ;;
    esac
    [ "$c_ok$r_ok" != "00" ] || return 1
    if [ "$c_ok" = "1" ] && [ "$r_ok" = "1" ]; then PUBLIC_ORIGIN_SOURCE="classic+ruleset"
    elif [ "$c_ok" = "1" ]; then PUBLIC_ORIGIN_SOURCE="classic"
    else PUBLIC_ORIGIN_SOURCE="ruleset"; fi
    PUBLIC_ORIGIN_REASON=""
    return 0
}

# 1. Opt-in guard — the operator's standing authorization (launching shell only).
if ! _truthy "${ARMAUTOMERGE:-}"; then
    echo "merge-on-green: ARMAUTOMERGE not enabled — refusing (set ARMAUTOMERGE=1 in the launching shell to opt in)." >&2
    audit "REFUSED reason=not-opted-in selector=${selector:-<cwd-branch>}"
    exit 10
fi

command -v git >/dev/null 2>&1 || { echo "merge-on-green: required tool 'git' not on PATH" >&2; exit 11; }
command -v "$GH" >/dev/null 2>&1 || { echo "merge-on-green: required tool 'gh' not on PATH" >&2; exit 11; }

# Resolve the anchor. check-ci.sh (and, at the chief-GO gate
# below, go-gate.sh / handover-path.sh) must come from $HIMMEL_REPO, never
# from a sibling of THIS script's own BASH_SOURCE: this script runs from a
# worker's own worktree, so a sibling resolution lets the branch under review
# supply the bytes of its own merge gate (found live: PR #1115's branch was
# merely behind main on scripts/check-ci.sh, and its own stale copy refused
# its own green PR — the benign direction; the dangerous mirror is a branch
# whose check-ci.sh wrongly PASSES). Fails CLOSED: unset, empty, or unreadable
# all refuse with exit 19, never a fallback to the sibling. Resolved BEFORE any
# helper is sourced — see GATE INTEGRITY above.
if ! himmel_repo=$(printenv HIMMEL_REPO | grep .); then
    echo "merge-on-green: HIMMEL_REPO is unset or empty — cannot resolve the anchor for check-ci.sh. This merge gate no longer trusts its own worktree sibling: set HIMMEL_REPO to the primary himmel checkout in the launching shell." >&2
    audit "REFUSED reason=no-anchor selector=${selector:-<cwd-branch>}"
    exit 19
fi
CHECK_CI="$himmel_repo/scripts/check-ci.sh"
if [ ! -r "$CHECK_CI" ]; then
    echo "merge-on-green: HIMMEL_REPO=$himmel_repo does not resolve to a readable scripts/check-ci.sh ($CHECK_CI) — refusing. Point HIMMEL_REPO at the primary himmel checkout." >&2
    audit "REFUSED reason=no-anchor selector=${selector:-<cwd-branch>}"
    exit 19
fi

# Every helper below is sourced or executed from the anchor, and
# only AFTER it resolved: a helper sourced earlier from this script's own tree
# ran branch bytes inside the gate before any anchor check (it could export
# HIMMEL_REPO=$PWD, or define functions shadowing `bash`/`printenv`/`gh`).
# The repo's ONE CodeRabbit-availability answer (scripts/lib/coderabbit-available.sh).
# shellcheck source=scripts/lib/coderabbit-available.sh
# shellcheck disable=SC1091
. "$himmel_repo/scripts/lib/coderabbit-available.sh" 2>/dev/null || true
# The ONE operator alert when GitHub blocks the merge. If it is
# missing the fallback still prints the MERGE-BLOCKED line, so a block is never
# silent.
# shellcheck source=scripts/lib/merge-block-alert.sh
# shellcheck disable=SC1091
. "$himmel_repo/scripts/lib/merge-block-alert.sh" 2>/dev/null || merge_block_alert() { echo "MERGE-BLOCKED ${1:-?}#${2:-?} @${3:0:12}: ${*:4}" >&2; return 0; }
# block_alert <rule> — one DM per (repo, PR, head); never changes an exit code.
block_alert() { merge_block_alert "${nwo:-?}" "${pr_num:-?}" "${sha:-}" "$@"; }
# The status lib: the one ticket-key extractor, the status-event log and the
# per-key lock the status funnel also takes. Every use checks it loaded.
# shellcheck source=scripts/lib/ticket-status.sh
# shellcheck disable=SC1091
. "$himmel_repo/scripts/lib/ticket-status.sh" 2>/dev/null || true
# _status_event <key> <event> <pr> [head] — the status funnel re-derives the
# ticket's status; best-effort, never changes an exit code.
_status_event() {
    bash "$himmel_repo/scripts/handover/chief-kit/worker-jira-status.sh" "$1" --event "$2" --pr "$3" ${4:+--head "$4"} \
        ${nwo:+--repo "$nwo"} >/dev/null 2>&1 || true
}
# _focus_mark_dirty — a status the merge wrote leaves the chief's FOCUS page
# behind: mark it dirty (HIMMEL_CONSOLE_DOC) so the waiter's next tick rebuilds
# it. The mark is written here as focus-refresh.sh --mark-dirty writes it
# (dirty=<epoch> in focus-state, plus focus-state.again), so this step runs no
# focus-refresh.sh; best-effort, never changes an exit code. (The merge does run
# the anchor's bug-origin-report.py after a confirmed merge: see record_bug_origin.)
_focus_mark_dirty() {
    [ -n "${HIMMEL_CONSOLE_DOC:-}" ] || return 0
    local st; st="$(dirname "$HIMMEL_CONSOLE_DOC")/focus-state"
    { [ -f "$HIMMEL_CONSOLE_DOC" ] \
        && { grep -q '^dirty=.' "$st" \
            || { { grep -v '^dirty=' "$st"; echo "dirty=$(date +%s)"; } > "$st.tmp.$$" && mv -f "$st.tmp.$$" "$st"; }; } \
        && date +%s > "$st.again"; } 2>/dev/null || true
}

# _go_nothing_merged_exit — a run given --go (not --dry-run) that resolved no OPEN PR merged nothing, so it exits 27, never a
# silent 0. Without --go it returns and the caller keeps its clean no-op.
_go_nothing_merged_exit() {
    [ -n "$GO_FLAG" ] && [ "$DRY_RUN" -eq 0 ] || return 0
    echo "merge-on-green: --go was given but no OPEN PR resolved (selector: ${selector:-<cwd-branch>}) — nothing merged" >&2
    audit "REFUSED reason=go-no-open-pr selector=${selector:-<cwd-branch>}"
    exit 27
}

# gh helper honoring an optional selector (mirrors check-ci's pr_view shape).
gh_pr_view() {
    if [ -n "$selector" ]; then "$GH_READ_BIN" pr view "$selector" "$@"; else "$GH_READ_BIN" pr view "$@"; fi
}

# Resolve the PR (state + url + number + head SHA) in ONE query, scoped to the
# selector. The PR's OWN url yields its owner/repo — so the private-repo guard
# below checks the PR's repo, NOT cwd: a public-repo PR URL selector must not
# pass just because cwd happens to be private. gh may print a notice on
# stderr after a successful read, so only stdout is parsed; stderr is read
# only when the query fails, where "no pull requests found" is a clean no-op
# and anything else refuses.
meta=""
meta_rc=0
meta_err=$(mktemp "${TMPDIR:-/tmp}/mog-pr-meta.XXXXXX") || {
    echo "merge-on-green: could not create a scratch file for the PR query — refusing to guess. Re-run." >&2
    audit "REFUSED reason=pr-query-failed selector=${selector:-<cwd-branch>}"
    exit 13
}
meta=$(GH_READ_QUIET=1 gh_pr_view --json state,url,number,headRefOid,baseRefName,headRefName \
        --jq '"\(.state)|\(.url)|\(.number)|\(.headRefOid)|\(.baseRefName)|\(.headRefName)"' 2>"$meta_err") || meta_rc=$?
meta_diag=""
[ "$meta_rc" -eq 0 ] || meta_diag="$meta$(cat "$meta_err")"
rm -f "$meta_err"
if [ "$meta_rc" -ne 0 ]; then
    if printf '%s' "$meta_diag" | grep -qi 'no pull requests found'; then
        echo "merge-on-green: no open PR for the target — nothing to merge."
        audit "NOOP reason=no-open-pr selector=${selector:-<cwd-branch>}"
        _go_nothing_merged_exit
        exit 0
    fi
    echo "merge-on-green: could not query the PR (auth/network?): ${meta_diag:-<no output>} — refusing to guess. Re-run." >&2
    audit "REFUSED reason=pr-query-failed selector=${selector:-<cwd-branch>}"
    exit 13
fi
pr_state=${meta%%|*}; _rest=${meta#*|}
pr_url=${_rest%%|*}; _rest=${_rest#*|}
pr_num=${_rest%%|*}; _rest=${_rest#*|}
sha=${_rest%%|*}; _rest=${_rest#*|}
# headRefName is parsed LAST: git allows `|` in a branch name, so
# the trailing field absorbs any separator the head branch happens to carry
# rather than truncating it — base branches here are the repo default and never
# contain one.
pr_base=${_rest%%|*}; head_branch=${_rest#*|}
# _jira_breadcrumb <repo_root> <key> <issue_json> <text> — comment on a ticket;
# the status is the funnel's to move. Prints ok | skip=already-done |
# skip=status-unreadable | skip=comment-failed | failed. Never touches a ticket
# already Done/Closed; callers screen Epics.
_jira_breadcrumb() {
    local repo_root="$1" key="$2" issue_json="$3" text="$4" status
    status=$(printf '%s' "$issue_json" | node -e '
        try {
            const d = JSON.parse(require("fs").readFileSync(0, "utf8"));
            const s = d.fields && d.fields.status && d.fields.status.name;
            if (s) process.stdout.write(s);
        } catch {}
    ' 2>/dev/null)
    case "$status" in
        Done|Closed) echo "skip=already-done"; return 0 ;;
        '') echo "skip=status-unreadable"; return 0 ;;
    esac
    local tmp rc=0
    tmp=$(mktemp "${TMPDIR:-/tmp}/merge-on-green-jira-todo.XXXXXX") || { echo "failed"; return 0; }
    printf '%s\n' "$text" >"$tmp"
    ( cd "$repo_root" && node scripts/jira/dist/index.js comment "$key" --comment-file "$tmp" ) >/dev/null 2>&1 || rc=$?
    rm -f "$tmp"
    [ "$rc" -eq 0 ] || { echo "skip=comment-failed"; return 0; }
    echo "ok"
}

# A PR closed unmerged: leave a breadcrumb, then the status funnel re-derives
# the ticket from its open PRs and its owner. Best-effort like
# jira_auto_transition_on_merge; never fails the run.
jira_closed_pr_event() {
    local nwo="$1" pr_num="$2" title key common repo_root issue_json issue_type crumb
    title=$("$GH_READ_BIN" pr view "$pr_num" --repo "$nwo" --json title -q .title 2>/dev/null) || return 0
    declare -F ticket_key_from_title >/dev/null || return 0
    key=$(ticket_key_from_title "$title") || return 0
    common=$(git rev-parse --git-common-dir 2>/dev/null) || return 0
    repo_root=$(cd "$(dirname "$common")" 2>/dev/null && pwd) || return 0
    [ -f "$repo_root/scripts/jira/dist/index.js" ] || return 0
    issue_json=$(cd "$repo_root" && node scripts/jira/dist/index.js get "$key" --json 2>/dev/null)
    issue_type=$(printf '%s' "$issue_json" | node -e '
        try {
            const d = JSON.parse(require("fs").readFileSync(0, "utf8"));
            const t = d.fields && d.fields.issuetype && d.fields.issuetype.name;
            if (t) process.stdout.write(t);
        } catch {}
    ' 2>/dev/null)
    # Fail safe like the merge path: an Epic or an unreadable type is left alone.
    case "$issue_type" in Epic|"") return 0 ;; esac
    crumb=$(_jira_breadcrumb "$repo_root" "$key" "$issue_json" \
        "PR #$pr_num ($nwo) was closed without merging; the ticket's status is re-derived from its open PRs and its owner.")
    _status_event "$key" closed "$pr_num"
    echo "merge-on-green: PR #$pr_num closed unmerged, $key breadcrumb: $crumb; status re-derived" >&2
    return 0
}

case "$pr_state" in
    OPEN) ;;
    ''|*)
        echo "merge-on-green: PR is ${pr_state:-<unknown>} (not OPEN) — nothing to merge."
        if [ "$pr_state" = "CLOSED" ]; then
            _closed_nwo=$(printf '%s' "$pr_url" | sed -n 's|^https://[^/]*/\([^/]*/[^/]*\)/pull/.*|\1|p')
            [ -z "$_closed_nwo" ] || jira_closed_pr_event "$_closed_nwo" "$pr_num"
        fi
        audit "NOOP reason=pr-not-open state=${pr_state:-unknown} selector=${selector:-<cwd-branch>}"
        # A PR already MERGED at the head the GO file names is a repeated merge, not a failed one.
        if [ "$pr_state" = "MERGED" ] && [ -n "$GO_FLAG" ] && [ "$(basename "$GO_FLAG")" = "$pr_num.$sha" ]; then
            echo "merge-on-green: PR #$pr_num is already merged at $sha — nothing to do." >&2
            exit 0
        fi
        _go_nothing_merged_exit
        exit 0 ;;
esac
# The PR's repo comes from its OWN url — a URL selector pointing at another repo
# is gated on THAT repo, not cwd.
case "$pr_url" in
    https://github.com/*/pull/*) ;;
    *)
        echo "merge-on-green: cannot resolve the PR's repo from its URL ('${pr_url:-<empty>}') — refusing. Re-run." >&2
        audit "REFUSED reason=bad-pr-url url=${pr_url:-empty}"
        exit 13 ;;
esac
owner=$(printf '%s' "$pr_url" | sed -n 's|^https://[^/]*/\([^/]*\)/.*|\1|p')
name=$(printf '%s' "$pr_url"  | sed -n 's|^https://[^/]*/[^/]*/\([^/]*\)/.*|\1|p')
nwo="$owner/$name"
if [ -z "$owner" ] || [ -z "$name" ]; then
    echo "merge-on-green: cannot parse owner/repo from '$pr_url' — refusing." >&2
    audit "REFUSED reason=bad-pr-url url=$pr_url"
    exit 13
fi
if [ -z "$sha" ]; then
    echo "merge-on-green: cannot read the PR head SHA — cannot certify a merge target. Re-run." >&2
    audit "REFUSED reason=no-head-sha repo=$nwo"
    exit 13
fi

# The metadata line is six pipe-joined fields. Anything shorter means a field
# went missing (a gh/jq change, a truncated read) and `head_branch` silently
# collapses onto `pr_base` — which would then be handed to the post-merge
# worktree prune as a branch name. Require the shape (>=5 separators, so a `|`
# INSIDE the head branch still passes — it is parsed last) and a non-empty head
# branch. Fail closed, before any gate spends time or the merge fires.
meta_shape_ok=0
case "$meta" in *'|'*'|'*'|'*'|'*'|'*) meta_shape_ok=1 ;; esac
if [ "$meta_shape_ok" -ne 1 ] || [ -z "$head_branch" ]; then
    echo "merge-on-green: PR metadata line is malformed (expected six pipe-joined fields, got '$meta') — cannot certify a merge target. Re-run." >&2
    audit "REFUSED reason=malformed-meta repo=$nwo pr=#$pr_num"
    exit 13
fi

worktree_holding_branch() {
    local list line cur="" wt=""
    list=$(mktemp "${TMPDIR:-/tmp}/mog-worktrees.XXXXXX") || return 1
    if ! git worktree list --porcelain -z > "$list"; then rm -f "$list"; return 1; fi
    while IFS= read -r -d '' line; do
        case "$line" in
            "worktree "*) cur="${line#worktree }" ;;
            "branch refs/heads/$1") wt="$cur" ;;
        esac
    done < "$list"
    rm -f "$list"
    printf '%s' "$wt"
}

# Runs here and again right before the merge, to catch a commit made during the CI watch.
local_commit_guard() {
    local wt local_ahead ahead_n
    if ! git rev-parse --git-dir >/dev/null 2>&1; then return 0; fi
    if ! wt=$(worktree_holding_branch "$head_branch"); then
        echo "merge-on-green: cannot list this checkout's worktrees to find the one holding $head_branch — refusing. Re-run." >&2
        audit "REFUSED reason=local-commits-unreadable repo=$nwo pr=#$pr_num sha=$sha"
        exit 25
    fi
    [ -n "$wt" ] || return 0
    if ! local_ahead=$(git -C "$wt" rev-list "$sha..HEAD"); then
        echo "merge-on-green: cannot compare this checkout's HEAD with PR #$pr_num's head ${sha:0:12} (not in the local object store?) — refusing. git fetch, then re-run." >&2
        audit "REFUSED reason=local-commits-unreadable repo=$nwo pr=#$pr_num sha=$sha"
        exit 25
    fi
    if [ -n "$local_ahead" ]; then
        ahead_n=$(printf '%s\n' "$local_ahead" | wc -l | tr -d ' ')
        echo "merge-on-green: this checkout's $head_branch is $ahead_n commit(s) ahead of PR #$pr_num's head ${sha:0:12} ($(printf '%s\n' "$local_ahead" | cut -c1-12 | tr '\n' ' ')) — refusing: the merge would leave them behind. Either push them (a fresh review, then a new GO at the new head), or move them off this branch and file them on a follow-up ticket; then re-run." >&2
        audit "REFUSED reason=local-commits-not-in-pr ahead=$ahead_n repo=$nwo pr=#$pr_num sha=$sha"
        exit 25
    fi
}
local_commit_guard

# 2a. Same-repo guard — bind the merge target to the CURRENT checkout's repo.
# The standing authorization must NOT reach PRs in OTHER private
# repos the credentials can see: refuse any selector whose PR lives outside the
# repo this wrapper was invoked from. (The default no-selector path is already
# the cwd branch's PR, so this only ever refuses an explicit cross-repo selector.)
cwd_nwo=$("$GH_READ_BIN" repo view --json nameWithOwner --jq .nameWithOwner 2>/dev/null || true)
if [ -z "$cwd_nwo" ]; then
    echo "merge-on-green: cannot resolve the current checkout's repo — refusing (cannot bind the merge target)." >&2
    audit "REFUSED reason=no-cwd-repo pr=#$pr_num"
    exit 12
fi
if [ "$nwo" != "$cwd_nwo" ]; then
    echo "merge-on-green: PR repo $nwo is not the current checkout ($cwd_nwo) — refusing. This lever only merges PRs in the repo it is invoked from." >&2
    audit "REFUSED reason=cross-repo pr_repo=$nwo cwd_repo=$cwd_nwo pr=#$pr_num"
    exit 12
fi


# 2b. Private-repo guard — on the (now cwd-bound) repo, fail CLOSED. Public or
# undeterminable ⇒ refuse; public propagation stays an operator/bridge step.
# Folds the default branch into this SAME query: the
# base-branch guard below needs it too, and this avoids a second API round-trip.
# defaultBranchRef is NULLABLE (a repo can have no default branch) — coalesce
# to "" (CodeRabbit) so a null field reads as "undeterminable" below instead of
# jq's literal "null" string slipping past the -z check as a non-empty value.
#
# The boundary widens for ONE named public repo (the configured
# public origin), and only while it is live-verified under branch protection
# with required status checks — see public_origin_merge_allowed above.
repo_meta=$("$GH_READ_BIN" repo view "$nwo" --json isPrivate,defaultBranchRef \
        --jq '"\(.isPrivate)|\(.defaultBranchRef.name // "")"' 2>/dev/null || true)
is_private=${repo_meta%%|*}
default_branch=${repo_meta#*|}
if [ "$is_private" != "true" ] && ! public_origin_merge_allowed "$nwo" "$default_branch"; then
    echo "merge-on-green: repo $nwo is not confirmed PRIVATE (isPrivate='${is_private:-<unknown>}') and is not the configured public origin ($HIMMEL_PUBLIC_ORIGIN_NWO) under branch protection with required status checks (${PUBLIC_ORIGIN_DETAIL:-n/a}) — refusing." >&2
    echo "merge-on-green: on a registered himmel adapter repo (himmel-adapters.json) a worker stops at READY and the chief merges with merge-fork-pr.sh." >&2
    audit "REFUSED reason=$PUBLIC_ORIGIN_REASON repo=$nwo isPrivate=${is_private:-unknown} protection=${PUBLIC_ORIGIN_DETAIL:-n/a}"
    exit 12
fi
if [ "$is_private" != "true" ]; then
    audit "PROTECTION-OK repo=$nwo source=$PUBLIC_ORIGIN_SOURCE detail=$PUBLIC_ORIGIN_DETAIL" || true
fi

# 2c. Base-branch guard — this lever was
# repo-bound but NOT base-branch-bound: it would merge ANY open PR in the
# private repo regardless of base, even though inject-initiative.sh:236
# documents the scope as "squash-merge to PRIVATE main". Fail CLOSED: an
# empty/unreadable PR base or repo default branch must refuse, never guess.
if [ -z "$pr_base" ] || [ -z "$default_branch" ]; then
    echo "merge-on-green: cannot determine the PR base branch ('${pr_base:-<empty>}') or the repo default branch ('${default_branch:-<empty>}') — refusing. Re-run." >&2
    audit "REFUSED reason=base-branch-undeterminable pr_base=${pr_base:-empty} default_branch=${default_branch:-empty} repo=$nwo pr=#$pr_num"
    exit 12
fi
if [ "$pr_base" != "$default_branch" ]; then
    echo "merge-on-green: PR #$pr_num targets '$pr_base', not the repo's default branch '$default_branch' — refusing. This lever only merges PRs against $default_branch." >&2
    audit "REFUSED reason=wrong-base-branch pr_base=$pr_base authorized_branch=$default_branch repo=$nwo pr=#$pr_num"
    exit 12
fi

# 3. Green gate — check-ci.sh exit 0 is the only pass. It watches CI to green,
# then re-verifies review state + head binding. Any other rc = not merge-safe.
# No flags passed, so each watch is bounded by CHECK_CI_MAX_WAIT — one TOTAL
# deadline, default 900s — the same as every other
# caller; that same env var tunes both. Under a saturated CI queue a GO'd PR's
# checks can still be pending at that deadline, so this script re-watches on
# check-ci's DEADLINE-PENDING verdict alone (exit 7 under
# CHECK_CI_DISTINCT_DEADLINE=1), at most CI_DEADLINE_ROUNDS rounds
# (~45 min at the default) — see the loop below.
if [ ! -f "$CHECK_CI" ]; then
    echo "merge-on-green: check-ci.sh not found at $CHECK_CI — cannot certify green. Refusing." >&2
    audit "REFUSED reason=no-check-ci repo=$nwo pr=#$pr_num"
    exit 14
fi
# The PostToolUse hooks post the one CodeRabbit trigger per head, and a host that
# runs no PostToolUse hook posts none; post it here when the ledger lacks this
# head. Best effort: the merge goes on whatever the post does.
# shellcheck source=scripts/lib/coderabbit-trigger-ledger.sh
# shellcheck disable=SC1091
if [ "$DRY_RUN" -eq 0 ] && . "$himmel_repo/scripts/lib/coderabbit-trigger-ledger.sh" 2>/dev/null \
    && ! cr_trigger_ledger_has "$nwo" "$pr_num" "$sha"; then
    # shellcheck disable=SC2329  # called by cr_trigger_post_review
    warn() { echo "merge-on-green: $*" >&2; }
    GH_CMD="$GH" cr_trigger_post_review "$sha" "$pr_num" "$nwo" 0 || true
fi

# CodeRabbit availability, for the DURABLE record. Read
# IMMEDIATELY before check-ci.sh, and deliberately not earlier: check-ci.sh runs this same probe at its own startup, so the value
# recorded here is only honest to the extent that the two reads see the same
# config. Taken back at guard 2a it sat ~45 lines and two `gh` round-trips
# ahead of the gate, and a `himmel.coderabbit` change landing in that window
# would have stamped the audit line with a configuration the gate never
# evaluated — the precise dishonesty this field exists to remove. Adjacent, the
# window is the sub-second gap before check-ci's own probe.
#
# Still after guard 2a, which is what makes the answer meaningful at all: before
# that binding proved the PR's repo IS this checkout, the local config might
# describe a different repo entirely, and a merge record naming the wrong repo's
# reviewer coverage is worse than one naming none.
#
# NOT closed, and not claimed to be: two processes reading the same config a
# moment apart can still disagree. Closing it needs check-ci.sh to hand its OWN
# resolved state back rather than each side probing — which means capturing its
# stdout, and that would end the streaming this script relies on to put the
# gate's output in front of an operator live. The narrowing is the honest trade;
# the residual is recorded here rather than papered over.
#
# This is the honesty half of the record for the UNATTENDED path. check-ci.sh
# streams to this script's stdout, so an operator watching a live run already
# sees whatever it says — but an ARMAUTOMERGE chain merges with nobody watching,
# and the audit log is the only thing anyone reads afterwards. `gate=check-ci:0`
# alone cannot distinguish "CodeRabbit reviewed this and passed" from "there is
# no CodeRabbit here", and those are very different merges to have made.
# Recorded on every state, including `armed` — a field that appears only on bad
# news is one nobody learns to look for.
CR_STATE=$(cr_app_state "$PWD" 2>/dev/null) || CR_STATE=""
CR_STATE=${CR_STATE:-unknown}

# This script runs only after the chief's GO, so a red here is
# the chief's (merge_watch_alert routes it to the chief inbox); a worker's own
# pre-GO check-ci watch never sets MERGE_WATCH_POST_GO and is not routed.
#
# (J1660 C1): the saturated-queue loop. Only exit 7 — the deadline
# passed with checks still pending and NOTHING failed — is re-watched; a red
# (1), every other exit, and green itself leave the loop on the round they
# happen, so a red never merges and is never retried. Before each re-watch the
# PR is re-read, pinned to THIS number and repo: it must still be OPEN at the
# head the GO certified ($sha), or this refuses — a stale head never merges, and
# no round is spent watching a head nobody GO'd. An unreadable re-read refuses
# too (fail closed). The cap is fixed here, not tunable: 3 rounds, each bounded
# by check-ci's own --max-wait (~45 min at the 900s default; an unbounded
# CHECK_CI_MAX_WAIT=0 never yields 7). A check-ci that predates the opt-in
# answers DEADLINE-PENDING as 2, which refuses on the first round as before.
CI_DEADLINE_ROUNDS=3
ci_round=0
while :; do
    ci_round=$((ci_round + 1))
    ci_rc=0
    if [ -n "$selector" ]; then
        CHECK_CI_DISTINCT_DEADLINE=1 MERGE_WATCH_POST_GO=1 bash "$CHECK_CI" "$selector"
    else
        CHECK_CI_DISTINCT_DEADLINE=1 MERGE_WATCH_POST_GO=1 bash "$CHECK_CI"
    fi || ci_rc=$?
    [ "$ci_rc" -eq 7 ] || break
    [ "$ci_round" -lt "$CI_DEADLINE_ROUNDS" ] || break
    round_line=$("$GH_READ_BIN" pr view "$pr_num" --repo "$nwo" --json state,headRefOid --jq '"\(.state) \(.headRefOid)"' 2>/dev/null) || round_line=""
    if [ "$round_line" != "OPEN $sha" ]; then
        echo "merge-on-green: check-ci was still pending at its deadline, and PR #$pr_num is no longer OPEN at the certified head $sha (read: '${round_line:-unreadable}') — not watching again, not merging." >&2
        audit "REFUSED reason=head-moved-during-ci-wait gate=check-ci:7 round=$ci_round now=$(printf '%s' "${round_line:-unreadable}" | tr -c 'A-Za-z0-9_.-' '_') repo=$nwo pr=#$pr_num sha=$sha"
        exit 14
    fi
    echo "merge-on-green: check-ci reached its deadline with checks still pending (round $ci_round of $CI_DEADLINE_ROUNDS); PR #$pr_num is still OPEN at $sha — watching again." >&2
done
if [ "$ci_rc" -eq 7 ]; then
    echo "merge-on-green: checks still pending after $CI_DEADLINE_ROUNDS check-ci rounds (the saturated-queue cap) — not merging. Re-run once CI has finished." >&2
    audit "REFUSED reason=gate-not-green gate=check-ci:7 rounds=$ci_round repo=$nwo pr=#$pr_num sha=$sha"
    exit 14
fi
if [ "$ci_rc" -eq 5 ]; then
    echo "merge-on-green: GitHub-blocked — check-ci reported a required check missing or the required set unreadable (exit 5) — not merging." >&2
    block_alert "a required check never reported or the required set is unreadable (check-ci exit 5)"
    audit "REFUSED reason=github-blocked phase=check-ci rule=required-check gate=check-ci:5 repo=$nwo pr=#$pr_num sha=$sha"
    exit 18
fi
if [ "$ci_rc" -eq 6 ]; then
    # (#1131 follow-up): check-ci exit 6 = every gate of ours is
    # green but GitHub's own mergeStateStatus refuses the merge (BLOCKED /
    # BEHIND / DIRTY / DRAFT). check-ci now answers this before the
    # pre-merge policy read below can, so without this branch the
    # path was unreachable and an unsatisfiable rule was retried as a silent 14.
    echo "merge-on-green: GitHub-blocked — check-ci reported GitHub's mergeStateStatus refuses the merge while every gate is green (exit 6) — not merging." >&2
    block_alert "GitHub's mergeStateStatus refuses the merge while every gate is green (check-ci exit 6)"
    audit "REFUSED reason=github-blocked phase=check-ci rule=merge-state gate=check-ci:6 repo=$nwo pr=#$pr_num sha=$sha"
    exit 18
fi
if [ "$ci_rc" -ne 0 ]; then
    echo "merge-on-green: check-ci gate did not pass (exit $ci_rc) — not merging. Address the gate, then re-run." >&2
    audit "REFUSED reason=gate-not-green gate=check-ci:$ci_rc repo=$nwo pr=#$pr_num sha=$sha"
    exit 14
fi
GATE_GREEN_EPOCH=$(date -u +%s)

# Solo mode. An adopted project with one person and no chief selects it with
# the project's own git config, `git config himmel.mergeMode solo`, read from the
# local config of the PR's repo (the same-repo guard bound it to this checkout;
# its primary checkout, never the anchor, which in an adopted project is the
# himmel clone). It relaxes no gate that can run in an adopted
# project: the green gate above, the trust path, main-red and privacy gates all
# still run; the one skip is a static re-check whose script the merge result does
# not carry, audited per check (see the static re-check gate). No GO file is asked for
# because only a chief worker or an explicit --go is ever bound to one. What it
# adds is a refusal wherever a GO is the rule — a chief worker, or the himmel
# clone (the PR's repo, or an anchor that is not another repo's harness, carries
# chief-kit/go.sh) — and an unknown value fails
# closed, so the config can never quietly stand in for a GO.
SOLO_TAG=""
solo_cfg=""
solo_set=0
pr_repo_root=""
# swallow-ok: outside a git checkout there is no PR repo config, so solo stays off.
if solo_common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null); then
    pr_repo_root=$(dirname "$solo_common")
    solo_cfg=$(git -C "$pr_repo_root" config --local --get himmel.mergeMode) && solo_set=1
fi
if [ "$solo_set" = 1 ]; then
    solo_refuse() {
        echo "merge-on-green: solo mode: $2 — not merging." >&2
        audit "REFUSED reason=policy-refused phase=$1 repo=$nwo pr=#$pr_num sha=$sha"
        exit 17
    }
    [ "$solo_cfg" = solo ] || solo_refuse solo-invalid-mode "git config himmel.mergeMode is '$solo_cfg' (only 'solo' is a mode)"
    if [ -n "${HIMMEL_CONSOLE_LEG:-}" ]; then
        # The anchor's chief_worker reads the marker, as the chief-GO gate below does.
        unset -f go_gate _go_gate_verify chief_worker go_mac go_key_file go_resolve_root _go_in_harness 2>/dev/null || true
        # shellcheck source=scripts/lib/go-gate.sh
        # shellcheck disable=SC1091
        { . "$himmel_repo/scripts/lib/go-gate.sh" 2>/dev/null && declare -F chief_worker >/dev/null 2>&1; } \
            || solo_refuse solo-chief-worker "the chief-worker marker cannot be read"
        ! chief_worker || solo_refuse solo-chief-worker "a chief worker merges only on its chief's GO"
    fi
    [ ! -e "$pr_repo_root/scripts/handover/chief-kit/go.sh" ] || solo_refuse solo-himmel-clone "the himmel clone merges only on a GO"
    # The cwd is the caller's to choose, so a checkout posing as the PR's repo
    # must not make a himmel PR solo: an anchor carrying go.sh is the himmel
    # clone of this PR unless its origin, read from its own config only,
    # positively names another github.com repo. An unreadable origin or an SSH
    # host alias proves nothing and refuses.
    if [ -e "$himmel_repo/scripts/handover/chief-kit/go.sh" ]; then
        solo_origin=$(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR git -C "$himmel_repo" config --local --get remote.origin.url) || solo_origin=""
        solo_origin=${solo_origin%/}; solo_origin=${solo_origin%.git}
        case "$solo_origin" in
            https://github.com/*) solo_origin=${solo_origin#https://github.com/} ;;
            ssh://git@github.com/*) solo_origin=${solo_origin#ssh://git@github.com/} ;;
            git@github.com:*) solo_origin=${solo_origin#git@github.com:} ;;
            *) solo_origin="" ;;
        esac
        case "$solo_origin" in */*/*|*[!A-Za-z0-9._/-]*) solo_origin="" ;; ?*/?*) ;; *) solo_origin="" ;; esac
        [ -n "$solo_origin" ] \
            && [ "$(printf '%s' "$solo_origin" | LC_ALL=C tr '[:upper:]' '[:lower:]')" != "$(printf '%s' "$nwo" | LC_ALL=C tr '[:upper:]' '[:lower:]')" ] \
            || solo_refuse solo-himmel-clone "the anchor carries chief-kit/go.sh and its origin does not name a github.com repo other than $nwo, so this is the himmel clone, which merges only on a GO"
    fi
    SOLO_TAG=" mode=solo"
fi

# Chief-GO gate. A chief-spawned worker (headed-arm-worker.sh
# exports HIMMEL_CONSOLE_LEG=1) merges ONLY on its chief's GO: a file the
# chief writes with chief-kit/go.sh under the handover root, bound to THIS
# PR and to the head sha check-ci just certified — the same $sha
# --match-head-commit pins below. The evidence is a file, never an env value
# the worker could set on its own merge line. Placed before the marker clear so a
# refused worker mutates nothing, and before the DRY_RUN branch so a dry run
# reports the refusal too. Unset marker: the go_root resolution and the GO
# file read below are both skipped whole, so an operator session's
# handover_root() failure never surfaces.
#
# Both the marker predicate (chief_worker) and the file check (go_gate) live in
# scripts/lib/go-gate.sh — shared with
# block-unresolved-cr-merge.sh's own gh-pr-merge gate and go.sh's own
# refusal, so none of the three can drift on either "is this a worker" or "what
# the GO binds". A non-worker (HIMMEL_CONSOLE_LEG unset/empty, by far the
# common case) never sources go-gate.sh at all, so a missing/broken library
# never blocks a merge this gate was never meant to bind — this outer check is
# only "is the var non-empty", not a copy of chief_worker's own five-spelling
# interpretation, so an explicitly-set falsy value (e.g. HIMMEL_CONSOLE_LEG=0)
# still sources go-gate.sh and gets the real, shared interpretation.
# Drop any go_gate/chief_worker already in scope (a PATH executable or an
# inherited `export -f` would otherwise survive the source below undetected —
# declare -F after sourcing can't tell "the file defined it" from "it was
# already callable") before sourcing, so only the file's own definitions can
# satisfy the declare -F checks that follow.
is_worker=1
nogo_scope=""
if [ -n "${HIMMEL_CONSOLE_LEG:-}" ] || [ -n "$GO_FLAG" ]; then
    unset -f go_gate _go_gate_verify chief_worker go_mac go_key_file go_resolve_root _go_in_harness 2>/dev/null || true
    # From the anchor, never this script's own worktree sibling —
    # a malicious go-gate.sh here (e.g. chief_worker() always returning false)
    # would silently skip the chief-GO requirement entirely.
    # shellcheck source=scripts/lib/go-gate.sh
    # shellcheck disable=SC1091
    if ! . "$himmel_repo/scripts/lib/go-gate.sh" 2>/dev/null || ! declare -F chief_worker >/dev/null 2>&1; then
        echo "merge-on-green: cannot load scripts/lib/go-gate.sh — refusing (the chief-worker marker check must fail closed, not silently no-op)" >&2
        audit "REFUSED reason=policy-refused phase=chief-go-lib-missing repo=$nwo pr=#$pr_num sha=$sha"
        exit 17
    fi
    chief_worker || is_worker=0
else
    is_worker=0
fi
if [ "$is_worker" -eq 1 ] || [ -n "$GO_FLAG" ]; then
    go_root=""
    # From the anchor — a malicious handover-path.sh in the
    # worktree could otherwise forge go_root onto an attacker-writable,
    # pre-planted fake GO file.
    # shellcheck source=scripts/lib/handover-path.sh
    # shellcheck disable=SC1091
    # row 1: go_resolve_root is the same resolver go.sh writes
    # through, so an empty or stub HANDOVER_DIR on either side still lands
    # both on the anchor's .env-configured root.
    if . "$himmel_repo/scripts/lib/handover-path.sh" 2>/dev/null && declare -F go_resolve_root >/dev/null 2>&1; then
        go_root=$(go_resolve_root "$himmel_repo" 2>/dev/null) || go_root=""
    fi
    go_file="${go_root:-<unresolved handover root>}/.locks/go/$pr_num.$sha"
    if ! declare -F go_gate >/dev/null 2>&1 || ! declare -F _go_gate_verify >/dev/null 2>&1 || ! declare -F go_mac >/dev/null 2>&1; then
        echo "merge-on-green: scripts/lib/go-gate.sh sourced but go_gate is not defined (truncated file?) — refusing (a chief-spawned worker's GO gate must fail closed, not silently no-op)" >&2
        audit "REFUSED reason=policy-refused phase=chief-go-symbol-missing repo=$nwo pr=#$pr_num sha=$sha"
        exit 17
    fi
    go_reason=""
    go_rc=0
    # _go_gate_verify is go_gate's body: a refusal prints its reason, a pass
    # prints the trust id from the one read it MAC-verified, so the evidence
    # line below never re-reads a file that could have changed since.
    go_reason=$(_go_gate_verify "$pr_num" "$sha" "$go_root" "$nwo") || go_rc=$?
    if [ "$go_rc" -ne 0 ]; then
        if [ -z "$go_reason" ]; then
            go_reason="go_gate for PR #$pr_num at $sha returned an unexpected exit code ($go_rc) — this is a chief-spawned worker; send READY to your chief and wait for GO"
        fi
        echo "merge-on-green: $go_reason" >&2
        audit "REFUSED reason=policy-refused phase=chief-go repo=$nwo pr=#$pr_num sha=$sha go=$go_file"
        exit 17
    fi
    # The merge command must name the GO it relies on: a chief worker always, any
    # other caller when it passed --go. Same directory (physically) and the exact
    # basename go_gate just verified, else a GO for another PR or head would pass.
    go_flag_ok=0
    if [ -n "$GO_FLAG" ]; then
        go_flag_dir=""
        go_want_dir=""
        if [ -d "$(dirname "$GO_FLAG")" ]; then
            go_flag_dir=$(cd "$(dirname "$GO_FLAG")" && pwd -P)
        fi
        if [ -d "$(dirname "$go_file")" ]; then
            go_want_dir=$(cd "$(dirname "$go_file")" && pwd -P)
        fi
        if [ -n "$go_flag_dir" ] && [ "$go_flag_dir" = "$go_want_dir" ] \
            && [ "$(basename "$GO_FLAG")" = "$(basename "$go_file")" ]; then
            go_flag_ok=1
        fi
    fi
    if [ "$go_flag_ok" -ne 1 ]; then
        if [ -n "$GO_FLAG" ]; then
            echo "merge-on-green: --go $GO_FLAG is not the GO for PR #$pr_num at $sha — pass --go $go_file" >&2
        else
            echo "merge-on-green: a chief worker's merge needs --go $go_file (the GO file for PR #$pr_num at $sha); add it so the merge command names the review it relies on" >&2
        fi
        audit "REFUSED reason=policy-refused phase=chief-go-flag repo=$nwo pr=#$pr_num sha=$sha go=$go_file flag=${GO_FLAG:-<none>}"
        exit 17
    fi
    nogo_git="${pr_repo_root:-$himmel_repo}" nogo_scope="" nogo_rc=0
    unset -f go_head_nogo 2>/dev/null || true
    # shellcheck source=scripts/lib/go-head-nogo.sh
    # shellcheck disable=SC1091
    if ! . "$himmel_repo/scripts/lib/go-head-nogo.sh" 2>/dev/null || ! declare -F go_head_nogo >/dev/null 2>&1 \
            || ! declare -F go_verdict_scope >/dev/null 2>&1 || ! declare -F _go_in_harness >/dev/null 2>&1; then
        nogo_why="cannot load go_head_nogo from the anchor's scripts/lib/go-head-nogo.sh and go-gate.sh, so a judge NO-GO at this head cannot be ruled out"
        nogo_rc=2
    elif [ -n "$pr_repo_root" ] && ! _go_in_harness "$pr_repo_root" "$himmel_repo"; then
        nogo_scope=$(go_verdict_scope "$himmel_repo" "$nwo") || nogo_scope=""
    else
        nogo_scope=$(go_verdict_scope "$himmel_repo") || nogo_scope=""
    fi
    if [ "$nogo_rc" -eq 0 ] && [ -z "$nogo_scope" ]; then
        nogo_why="the verdict scope for $nwo cannot be resolved, so a judge NO-GO at this head cannot be ruled out"
        nogo_rc=2
    fi
    [ "$nogo_rc" -ne 0 ] || nogo_why=$(go_head_nogo "$go_root/$nogo_scope/verdicts" "$pr_num" "$nogo_git" "$sha" "$nogo_scope") || nogo_rc=$?
    nogo_do="the GO does not stand over a judge NO-GO; send READY to your chief for a new judge round"
    [ "$nogo_rc" -eq 1 ] || nogo_do="the verdicts could not be read, so nothing was judged; fix that read and re-run, or send BLOCKED to your chief"
    if [ "$nogo_rc" -ne 0 ]; then
        echo "merge-on-green: PR #$pr_num at $sha: $nogo_why — $nogo_do." >&2
        audit "REFUSED reason=policy-refused phase=chief-go-nogo repo=$nwo pr=#$pr_num sha=$sha go=$go_file"
        exit 17
    fi
    go_trust="$go_reason"
    echo "merge-on-green: GO evidence: file=$go_file pr=$pr_num head=$sha trust=${go_trust:-none} mac=verified" >&2
fi

# Trust-path gate. PR CI runs
# only the suites a PR's diff selects, and every worker pushes as the owner, so a
# PR editing CI, the selector or the merge gate could narrow its own coverage
# and merge. A PR whose changed files (renames' old names included) match any
# pattern in scripts/ci/ci-trust-paths.txt merges only on a trust-reviewed GO
# (chief-kit/go.sh --trust-reviewed) for this exact PR and certified head —
# checked for EVERY caller, not only a chief worker (HIMMEL_CONSOLE_LEG is an
# env value the caller controls). A PR touching none is unaffected.
# The detection (the default-branch list, the paginated file listing, every
# fail-closed case and the anchor-behind-origin check) is trust_path_check in
# the anchor's scripts/lib/go-gate.sh, shared with
# block-unresolved-cr-merge.sh so a direct `gh pr merge` asks the same
# question. The library is loaded for EVERY caller here: without it the gate
# cannot prove a PR touches no trust path, so it refuses.
# Placed after the chief-GO gate and before the marker clear and DRY_RUN, so
# a refusal mutates nothing and a dry run reports it. Base-binding every PR to
# the manifest is out of scope here.
trust_refuse() {
    echo "merge-on-green: trust-path gate: $2 — not merging." >&2
    audit "REFUSED reason=trust-path phase=$1 repo=$nwo pr=#$pr_num sha=$sha"
    exit 21
}
unset -f go_gate _go_gate_verify go_trust_gate go_trust_id_ok trust_path_check chief_worker go_mac go_key_file go_resolve_root _go_in_harness go_fixred_gate go_fixred_file 2>/dev/null || true
# shellcheck source=scripts/lib/go-gate.sh
# shellcheck disable=SC1091
if ! . "$himmel_repo/scripts/lib/go-gate.sh" 2>/dev/null || ! declare -F trust_path_check >/dev/null 2>&1 \
        || ! declare -F go_trust_gate >/dev/null 2>&1; then
    trust_refuse go-lib "cannot load trust_path_check and go_trust_gate from the anchor's scripts/lib/go-gate.sh"
fi
trust_rc=0
trust_out=$(GH_READ_QUIET=1 GH="$GH_READ_BIN" trust_path_check "$nwo" "$pr_num" "$sha" "$default_branch" "$himmel_repo") || trust_rc=$?
# An anchor merely behind origin catches up (fast-forward only) and the whole
# gate re-runs from the fresh bytes: every helper above was sourced from the
# stale anchor, and this file itself may have just changed on disk. A moved
# HEAD is the only re-exec trigger, so the second pass cannot loop. A diverged
# anchor, a dirty tree or an unreadable origin cannot move, so it still refuses.
# A dry run mutates nothing, so it skips the catch-up and reports the refusal.
if [ "$trust_rc" -ne 0 ] && [ "${trust_out%% *}" = "anchor" ] && [ "$DRY_RUN" -eq 0 ]; then
    ff_before=$(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE git -C "$himmel_repo" rev-parse HEAD) || ff_before=""
    ff_msg=$(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE GIT_TERMINAL_PROMPT=0 \
        git -C "$himmel_repo" -c core.hooksPath=/dev/null pull -q --no-rebase --ff-only origin HEAD 2>&1) \
        || echo "merge-on-green: anchor fast-forward failed: ${ff_msg:0:300}" >&2
    ff_after=$(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE git -C "$himmel_repo" rev-parse HEAD) || ff_after=""
    if [ -n "$ff_after" ] && [ "$ff_after" != "$ff_before" ]; then
        audit "ANCHOR fast-forwarded repo=$nwo pr=#$pr_num from=${ff_before:0:12} to=${ff_after:0:12}"
        exec "$BASH" "${BASH_SOURCE[0]}" ${_mog_argv[@]+"${_mog_argv[@]}"}
    fi
fi
if [ "$trust_rc" -ne 0 ]; then
    [ -n "$trust_out" ] || trust_out="check trust_path_check exited $trust_rc with no reason"
    trust_refuse "${trust_out%% *}" "${trust_out#* }"
fi
case "$trust_out" in
    none) ;;
    not-adopted)
        audit "TRUST not-adopted repo=$nwo pr=#$pr_num sha=$sha trust=not-adopted" ;;
    "hit "?*)
        trust_hit=${trust_out#hit }
        trust_root=""
        # shellcheck source=scripts/lib/handover-path.sh
        # shellcheck disable=SC1091
        if . "$himmel_repo/scripts/lib/handover-path.sh" 2>/dev/null && declare -F go_resolve_root >/dev/null 2>&1; then
            trust_root=$(go_resolve_root "$himmel_repo" 2>/dev/null) || trust_root=""
        fi
        trust_id=$(go_trust_gate "$pr_num" "$sha" "$trust_root" "$nwo") \
            || trust_refuse go "PR #$pr_num touches trust path $trust_hit and needs a trust-reviewed GO: $trust_id"
        audit "TRUST reviewed repo=$nwo pr=#$pr_num sha=$sha path=$trust_hit trust=$trust_id" ;;
    *) trust_refuse check "trust_path_check gave an unrecognised answer" ;;
esac

# MAIN-RED GATE — a merge onto a red main buries the root break
# under more merges (8 landed on an already-red main over 30 days, turning 3
# root breaks into 11 red-main merges). The PR's own rollup never sees main's
# state, so this reads main's CI directly: the newest run of the CI workflow
# on the default branch that has COMPLETED, skipping cancelled/skipped ones (a
# superseded run says nothing about main) and falling back to the next older.
# A run that is not completed but is on attempt 2+ is a RE-RUN (it keeps its
# run id): its previous attempt is read with `gh run view --attempt`, so a red
# run being re-run still counts as red; an unreadable attempt refuses with
# `main-pending`. A fresh first-attempt run in progress is skipped, as before.
# Since main CI is a cron/dispatch sweep, not a per-push run, so
# that run covers a RANGE of commits: the refusal names it (the run behind it
# in the list is the previous sweep's head).
#   - only push, schedule and workflow_dispatch runs count: `--branch main`
#     also lists pull_request runs of a fork's branch named main.
#   - newest completed run green          → proceed, nothing audited.
#   - red, and this PR is the declared fix → proceed, audited. The declaration
#     is a commit-message line in the PR: `Fixes-main-red: run=<run id>` (must
#     equal the red run), or `Fixes-main-red: suite=<name>` (<name>, 4+ chars
#     of [A-Za-z0-9._-], must be a failed JOB of that run per `gh run view
#     --log-failed` — the whole job name or its matrix base name, never a
#     fragment — or, when it ends in .sh, appear on a `##[error]` line). The
#     line is read from the commit subject or body.
#     Verified against the run, never trusted: an unrelated name is no declaration, so the merge is audited as an advisory instead. The declaration is an audit label only.
#     After the merge, main_recheck_dispatch queues one `ci.yml` run on the
#     default branch (also after a fix-GO or an advisory) and prints `MAIN-RECHECK dispatched
#     run=<id>`; a failed dispatch is a WARN, never a failed merge.
#   - red and undeclared: the failed log is classified (main_red_classify). A cap-only
#     red (every failed suite hit the runner's cap with assertions passing, in
#     suites the PR does not reach) proceeds, audited `via=cap-only`; any other
#     class proceeds as an ADVISORY, audited `via=advisory` with the
#     red run id, class and failed suites, plus a `MAIN-RED advisory:` stderr line.
#     The PR is already green (the check-ci gate), so a red PR is still refused (14).
#   - the run list unreadable → exit 22; an unreadable commit list / failed log
#     only leaves the declaration unverified, so the merge is an advisory.
#   - no completed non-cancelled run in the window at all → DECIDED: nothing
#     red was observed, so proceed and audit `main-red=no-completed-run` —
#     unless the list hit its --limit 50 cap, which proves nothing → exit 22.
#   - a chief-written FIX-GO (`go.sh --fix-main-red <run> <pr>
#     <head>`) is the second audit label, not a gate: .locks/go/fix-main-red.<pr>.<head>.<run>,
#     signed over repo, PR, head and run id (go-gate.sh's go_fixred_gate). It
#     counts only when <run> is the CURRENT red run and the head is the one
#     certified here, so a GO for an older red run, another PR or another head
#     is no declaration; read for EVERY caller, not only a chief worker.
#     Audited `via=fix-go:run=<id>`. The ordinary chief GO still applies.
# Placed after the trust-path gate and before the marker clear / DRY_RUN, so a
# refusal mutates nothing and a dry run reports it.
main_red_refuse() {
    echo "merge-on-green: main-red gate: $1 — not merging." >&2
    audit "REFUSED reason=main-red repo=$nwo pr=#$pr_num sha=$sha $2"
    exit 22
}
# main_red_classify — sorts an undeclared red run by its failed log (`gh run view
# --log-failed`): the `Failed suites:` block each shell-unit shard job prints, one
# `  <suite> (...)` line per suite. Sets mr_cls and mr_list (comma-joined suites):
#   cap-only      every failed suite hit the runner's watchdog at its cap with its
#                 assertions passing, every failed job is a shell-unit job, every
#                 shard failed only through the runner (its Failed-suites rows, then
#                 scripts/ci/home-canary.sh's `home-canary: FAIL runner exited rc=1`),
#                 no job failed in more than one step, the rollup job failed only
#                 in its shard-result step, and every job of the run that did not
#                 succeed or skip has lines in the failed log (`gh run view --json
#                 jobs` is the cross-check)
#   assertion    a failed suite exited non-zero, or hit its cap without its
#                 assertions passing
#   unclassified  the log is unreadable, names no failed suite, a failed job is not a
#                 shell-unit job or a shard that has no rows or no runner exit line
#                 (died before any suite ran, stopped on its budget), a Failed-suites
#                 line the row pattern cannot parse, or any other `home-canary: FAIL`
#                 (a honeytoken leak or read, a timeout, atime not tracked), a job that
#                 failed in more than one step, a rollup job that failed in another
#                 step, the runner's `ERROR: run budget` or `STOPPED:` line, or a job
#                 that was queued, cancelled or timed out with no failed-log lines
#                 (or a jobs list that cannot be read)
# A cap-only red passes (mr_ok=cap-only) only when none of the capped suites is
# reached by the PR's diff, per scripts/cr/impacted-suites.sh over the fetched base
# tip and PR head (private refs, deleted again); a reached suite is cap-overlap and
# a diff that cannot be computed is cap-unverified, both merge as an advisory.
main_red_classify() {
    mr_cls="" mr_list=""
    if [ "$mr_log_rc" -lt 0 ]; then
        mr_log_rc=0
        mr_log=$("$GH_READ_BIN" run view "$mr_run" --repo "$nwo" ${mr_att:+--attempt "$mr_att"} --log-failed) || mr_log_rc=$?
    fi
    if [ "$mr_log_rc" -ne 0 ]; then mr_cls=unclassified; return 0; fi
    local mr_res mr_bad
    mr_bad=$("$GH_READ_BIN" run view "$mr_run" --repo "$nwo" ${mr_att:+--attempt "$mr_att"} --json jobs \
        --jq '.jobs[] | select((.conclusion == "success" or .conclusion == "skipped") | not) | .name') || { mr_cls=unclassified; return 0; }
    mr_res=$(printf '%s\n' "$mr_log" | MR_BAD="$mr_bad" awk -F'\t' '
        BEGIN { nrj = split(ENVIRON["MR_BAD"], rjob, "\n") }
        { job = $1; msg = $0
          sub(/^[^\t]*\t[^\t]*\t/, "", msg); sub(/\r$/, "", msg); sub(/^[0-9][0-9T:.Z-]* /, "", msg)
          if (!(job in seen)) { seen[job] = 1; jobs[++nj] = job }
          if (job ~ /^shell-unit \(/ && $2 != "Every gating shell-unit shard must have passed") odd[job] = 1
          if (!(job in step1)) step1[job] = $2
          else if ($2 != step1[job]) odd[job] = 1
          if (msg ~ /^ERROR: run budget/ || msg ~ /^STOPPED:/) odd[job] = 1
          if (msg == "Failed suites:") { open[job] = 1; next }
          if (open[job]) {
              if (msg ~ /^  [^ ]+\.sh \(.*\)$/) {
                  s = msg; sub(/^  /, "", s); sub(/ \(.*$/, "", s)
                  n[job]++
                  if (index(msg, "(CAP EXCEEDED after ") == 0) k = "fail"
                  else if (msg ~ /assertions passing\)$/) k = "cap"
                  else k = "capfail"
                  if (!(s in kind)) { order[++ns] = s; kind[s] = k } else if (k != "cap") kind[s] = k
                  next
              }
              if (msg != "Disposition order for a red suite:") odd[job] = 1
              open[job] = 0
              next
          }
          if (msg ~ /^home-canary: FAIL/) {
              if (msg == "home-canary: FAIL runner exited rc=1") ran[job] = 1
              else odd[job] = 1
          } }
        END {
          if (nj == 0) { print "unclassified|"; exit }
          bad = 0; cap = 0; other = 0; list = ""
          for (i = 1; i <= ns; i++) {
              list = list (i > 1 ? "," : "") order[i]
              if (kind[order[i]] == "cap") cap++; else bad = 1
          }
          for (b = 1; b <= nrj; b++) if (rjob[b] != "" && !(rjob[b] in seen)) other = 1
          for (j = 1; j <= nj; j++) {
              if (jobs[j] !~ /^shell-unit(-shard)? \(/ || odd[jobs[j]]) other = 1
              else if (jobs[j] ~ /^shell-unit-shard \(/ && (n[jobs[j]] == 0 || !ran[jobs[j]])) other = 1
          }
          print (bad ? "assertion" : (other || !cap) ? "unclassified" : "cap-only") "|" list
        }') || { mr_cls=unclassified; return 0; }
    mr_cls=${mr_res%%|*} mr_list=${mr_res#*|}
    [ "$mr_cls" = cap-only ] || return 0
    local mr_ns="refs/himmel-mog-mr/$pr_num" mr_b="" mr_h="" mr_imp="" mr_fetch_rc=0 mr_unsure="" mr_to="" mr_over="" mr_one
    git -C "$himmel_repo" fetch --no-tags --quiet origin \
        "+refs/heads/$default_branch:$mr_ns/base" "+refs/pull/$pr_num/head:$mr_ns/head" >/dev/null || mr_fetch_rc=$?
    if [ "$mr_fetch_rc" -ne 0 ]; then
        mr_unsure=1
    else
        mr_b=$(git -C "$himmel_repo" rev-parse --verify --quiet "$mr_ns/base^{commit}") || mr_b=""
        mr_h=$(git -C "$himmel_repo" rev-parse --verify --quiet "$mr_ns/head^{commit}") || mr_h=""
        if [ -z "$mr_b" ] || [ "$mr_h" != "$sha" ] || [ ! -f "$himmel_repo/scripts/cr/impacted-suites.sh" ]; then
            mr_unsure=1
        else
            if command -v timeout >/dev/null 2>&1; then mr_to="timeout -k 10 120"
            elif command -v gtimeout >/dev/null 2>&1; then mr_to="gtimeout -k 10 120"; fi
            mr_imp=$(cd "$himmel_repo" && env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE \
                ${mr_to:+$mr_to} bash "$himmel_repo/scripts/cr/impacted-suites.sh" "$mr_b..$mr_h" --shell) || mr_unsure=1
        fi
    fi
    git -C "$himmel_repo" update-ref -d "$mr_ns/base" >/dev/null 2>&1 || true
    git -C "$himmel_repo" update-ref -d "$mr_ns/head" >/dev/null 2>&1 || true
    if [ -n "$mr_unsure" ]; then mr_cls=cap-unverified; return 0; fi
    while IFS= read -r mr_one; do
        [ -n "$mr_one" ] || continue
        case $'\n'"$mr_imp"$'\n' in *$'\n'"$mr_one"$'\n'*) mr_over="${mr_over:+$mr_over,}$mr_one" ;; esac
    done <<< "${mr_list//,/$'\n'}"
    if [ -n "$mr_over" ]; then mr_cls=cap-overlap mr_list=$mr_over; return 0; fi
    mr_ok=cap-only
}
mr_rc=0
mr_rows=$("$GH_READ_BIN" run list --repo "$nwo" --branch "$default_branch" --workflow CI --limit 50 \
    --json databaseId,conclusion,status,event,headSha,createdAt,attempt \
    --jq '.[] | "\(.databaseId)|\(.status)|\(.conclusion)|\(.event)|\(.headSha)|\(.attempt // 1)"' 2>/dev/null) || mr_rc=$?
[ "$mr_rc" -eq 0 ] || main_red_refuse "cannot read $nwo's $default_branch CI runs (gh run list exit $mr_rc), so main's state is unverified" "phase=run-list rc=$mr_rc"
mr_run="" mr_conc="" mr_head="" mr_base="" mr_att="" mr_seen=0 mr_limit=50 mr_fix=0
while IFS='|' read -r mr_id mr_status mr_c mr_ev mr_sha mr_attn; do
    [ -n "$mr_id" ] || continue
    mr_seen=$((mr_seen + 1))
    # `--branch main` also matches pull_request runs from a fork whose branch
    # is named main; only runs OF the default branch (push, cron, dispatch) count.
    case "$mr_ev" in schedule | workflow_dispatch | push) ;; *) continue ;; esac
    mr_prev=""
    if [ "$mr_status" != completed ]; then
        # A re-run keeps the run id and bumps the attempt, so a run still in
        # progress on attempt 2+ is a re-run of an attempt that already ended:
        # that attempt, not an older green run, is what main looked like.
        [ -z "$mr_run" ] || continue
        case "$mr_attn" in "" | *[!0-9]* | 0 | 1) continue ;; esac
        mr_prev=$((mr_attn - 1)) mr_prc=0
        mr_c=$("$GH_READ_BIN" run view "$mr_id" --repo "$nwo" --attempt "$mr_prev" --json conclusion --jq .conclusion) || mr_prc=$?
        [ "$mr_prc" -eq 0 ] || main_red_refuse "main-pending: CI run $mr_id is being re-run and its previous attempt $mr_prev cannot be read (gh run view exit $mr_prc), so main's state is unverified" "run=$mr_id attempt=$mr_prev phase=attempt rc=$mr_prc"
    fi
    case "$mr_c" in cancelled | skipped | null | "") continue ;; esac
    if [ -n "$mr_run" ]; then mr_base=$mr_sha; break; fi
    mr_run=$mr_id mr_conc=$mr_c mr_head=$mr_sha mr_att=$mr_prev
done <<< "$mr_rows"
if [ -z "$mr_run" ] && [ "$mr_seen" -ge "$mr_limit" ]; then
    main_red_refuse "the last $mr_seen $default_branch CI runs hold no completed non-cancelled run, so main's state is unverified" "phase=run-list seen=$mr_seen"
fi
if [ -z "$mr_run" ]; then
    audit "MAIN-RED main-red=no-completed-run repo=$nwo pr=#$pr_num sha=$sha branch=$default_branch"
elif [ "$mr_conc" != success ]; then
    mr_range="${mr_base:0:12}..${mr_head:0:12}"
    [ -n "$mr_base" ] || mr_range="(previous run outside the listed window)..${mr_head:0:12}"
    mr_what="main's latest completed CI run $mr_run is $mr_conc"
    [ -z "$mr_att" ] || mr_what="main's CI run $mr_run is being re-run and its previous attempt $mr_att ended $mr_conc"
    mr_ok="" mr_log="" mr_log_rc=-1 mr_msgs="" mr_rc=0
    # The chief's fix-GO, for the current red run only.
    mr_root=""
    if declare -F go_fixred_gate >/dev/null 2>&1 \
            && . "$himmel_repo/scripts/lib/handover-path.sh" 2>/dev/null && declare -F go_resolve_root >/dev/null 2>&1; then
        mr_root=$(go_resolve_root "$himmel_repo" 2>/dev/null) || mr_root=""
    fi
    if [ -n "$mr_root" ] && go_fixred_gate "$pr_num" "$sha" "$mr_root" "$nwo" "$mr_run" >/dev/null 2>&1; then
        mr_ok="fix-go:run=$mr_run"
    else
        mr_msgs=$("$GH_READ_BIN" pr view "$pr_num" --repo "$nwo" --json commits --jq '.commits[] | .messageHeadline, .messageBody' 2>/dev/null) || mr_rc=$?
    fi
    # An unreadable commit list only means no declaration can be
    # verified; the PR is green (the check-ci gate above), so it merges as advisory.
    mr_cread=""
    [ "$mr_rc" -eq 0 ] || { mr_msgs=""; mr_cread=" commits=unreadable"; }
    while IFS= read -r mr_line; do
        mr_line=${mr_line%$'\r'}
        case "$mr_line" in "Fixes-main-red:"*) ;; *) continue ;; esac
        mr_decl=${mr_line#Fixes-main-red:}
        mr_decl=${mr_decl#"${mr_decl%%[![:space:]]*}"}
        mr_decl=${mr_decl%%[[:space:]]*}
        case "$mr_decl" in
            run=*)
                [ "${mr_decl#run=}" = "$mr_run" ] && { mr_ok="run=$mr_run"; break; } ;;
            suite=*)
                mr_tok=${mr_decl#suite=}
                case "$mr_tok" in *[!A-Za-z0-9._-]* | "") continue ;; esac
                [ "${#mr_tok}" -ge 4 ] || continue
                if [ "$mr_log_rc" -lt 0 ]; then
                    mr_log_rc=0
                    mr_log=$("$GH_READ_BIN" run view "$mr_run" --repo "$nwo" ${mr_att:+--attempt "$mr_att"} --log-failed 2>/dev/null) || mr_log_rc=$?
                fi
                [ "$mr_log_rc" -eq 0 ] || continue # unverifiable declaration: advisory, not a refusal
                if printf '%s\n' "$mr_log" | awk -F'\t' -v t="$mr_tok" '
                        $1 == t || (index($1, t) == 1 && substr($1, length(t) + 1, 2) == " (") { f = 1 }
                        t ~ /\.sh$/ && index($0, "##[error]") && (p = index($0, t)) > 0 &&
                            (p == 1 || substr($0, p - 1, 1) !~ /[A-Za-z0-9._-]/) &&
                            substr($0, p + length(t), 1) !~ /[A-Za-z0-9._-]/ { f = 1 }
                        END { exit !f }'; then
                    mr_ok="suite=$mr_tok"; break
                fi ;;
        esac
    done <<< "$mr_msgs"
    mr_cls="" mr_list=""
    [ -n "$mr_ok" ] || main_red_classify
    if [ "$mr_ok" = cap-only ]; then
        echo "main-red: cap-only (${mr_list//,/, }) — passes: the red is runner-watchdog cap timeouts with assertions passing, in suites PR #$pr_num does not reach" >&2
        audit "MAIN-RED main-red-cap-only repo=$nwo pr=#$pr_num sha=$sha run=$mr_run conclusion=$mr_conc range=$mr_range via=cap-only suites=$mr_list${mr_att:+ attempt=$mr_att}"
    else
        [ -z "$mr_cls" ] || echo "main-red: $mr_cls (${mr_list//,/, })" >&2
        if [ -n "$mr_ok" ]; then
            audit "MAIN-RED main-red-declared repo=$nwo pr=#$pr_num sha=$sha run=$mr_run conclusion=$mr_conc range=$mr_range via=$mr_ok${mr_att:+ attempt=$mr_att}"
        else
            # The PR's own checks passed (check-ci gate above), so a red
            # main it did not cause no longer blocks it: it merges, loudly audited.
            echo "MAIN-RED advisory: $mr_what (covers $mr_range${mr_list:+; failed suites: ${mr_list//,/, }}) — PR #$pr_num's own CI is green, so main's red does not block it; a green merge onto a red main still means fix main first" >&2
            audit "MAIN-RED main-red-advisory repo=$nwo pr=#$pr_num sha=$sha run=$mr_run conclusion=$mr_conc range=$mr_range via=advisory${mr_cls:+ class=$mr_cls}${mr_list:+ suites=$mr_list}${mr_att:+ attempt=$mr_att}${mr_cread}"
        fi
        mr_fix=1
    fi
fi

MERGE_INTENT_KEY=""
_merge_not_merged_row() {
    [ -n "$MERGE_INTENT_KEY" ] || return 0
    status_event event=merge key="$MERGE_INTENT_KEY" pr="$pr_num" head="$sha" result=not-merged stage="$1" || true
}
RESTART_ACTIVE=0
RESTART_POLLS_RUN=0
RESTART_NAMES=""
_restart_row() {
    [ "$RESTART_ACTIVE" -eq 1 ] && [ -n "$MERGE_INTENT_KEY" ] || return 0
    status_event event=merge-restart key="$MERGE_INTENT_KEY" pr="$pr_num" head="$sha" result="$1" polls="$RESTART_POLLS_RUN" checks="$RESTART_NAMES" || true
}

# PLUGIN-BUMP RECHECK GATE — CI's plugin-version-bump job went
# green against whatever the base was when it ran. The recheck refuses a version below the live base tip's, unraised, or equal to it outside the
# base-tip checker's equal clause (same old version, no VERSION commit since the merge-base). The job body is PR-editable, and this is the one
# place that sees the live base, so it re-runs `check-plugin-drift.sh
# --bump-required` here: the checker comes from a freshly fetched base tip
# (never the PR checkout's copy — the same blobs the CI job copies)
# and runs in a throwaway repo whose HEAD is the PR head, which must equal the
# certified sha. Only a PR whose file list touches marketplace/plugins/ pays for
# it. Fail CLOSED (exit 23): an unreadable file list, an unfetchable base or
# head, a head that is not the certified one, or a checker blob that cannot be
# read all refuse. Fetch targets are private refs under refs/himmel-mog-bump/
# in the anchor, deleted again. Placed after the main-red gate and before the
# marker clear / DRY_RUN, so a refusal mutates nothing and a dry run reports it.
# The base-tip checker is what this gate executes, so scripts/check-plugin-drift.sh
# is in ci-trust-paths.txt (scripts/lib/vm-mode.sh is covered by ^scripts/lib/)
# and an empty or missing checker blob refuses.
bp_ns="refs/himmel-mog-bump/$pr_num"
bp_tmp=""
bp_cleanup() {
    git -C "$himmel_repo" update-ref -d "$bp_ns/base" >/dev/null 2>&1 || true
    git -C "$himmel_repo" update-ref -d "$bp_ns/head" >/dev/null 2>&1 || true
    [ -z "$bp_tmp" ] || rm -rf "$bp_tmp"
    bp_tmp=""
}
bump_refuse() {
    bp_cleanup
    echo "merge-on-green: plugin-bump gate: $1 — not merging." >&2
    audit "REFUSED reason=plugin-bump repo=$nwo pr=#$pr_num sha=$sha $2"
    _merge_not_merged_row restart-plugin-bump
    _restart_row plugin-bump-refused
    exit 23
}
_plugin_bump_gate() {
    bp_rc=0
    bp_files=$("$GH_READ_BIN" api "repos/$nwo/pulls/$pr_num/files" --paginate \
        --jq '.[] | .filename, (.previous_filename // empty)' 2>/dev/null) || bp_rc=$?
    [ "$bp_rc" -eq 0 ] || bump_refuse "cannot list PR #$pr_num's files (gh api exit $bp_rc), so it is unknown whether it changes a plugin" "phase=files rc=$bp_rc"
    # Match in-shell, never `| grep -q` / `| grep -m1` under pipefail: an early
    # exit SIGPIPEs the producer and a large list would read as "no plugin file".
    # The files endpoint stops at 3000 entries even paginated, so a list that
    # long may be truncated: run the check (it diffs the real range itself).
    bp_hit=""
    case $'\n'"$bp_files" in
        *$'\n'marketplace/plugins/*) bp_hit=1 ;;
    esac
    bp_nlines=$(printf '%s\n' "$bp_files" | wc -l | tr -d ' ')
    if [ -n "$bp_hit" ] || [ "${bp_nlines:-0}" -ge 3000 ]; then
        # prim-ok: private scratch the gate removes itself; the gate sources only its own anchor libs, so prim.sh would add four globals to a trust path
        bp_tmp=$(mktemp -d "${TMPDIR:-/tmp}/mog-bump.XXXXXX" 2>/dev/null) || bp_tmp=""
        { [ -n "$bp_tmp" ] && [ -d "$bp_tmp" ]; } || bump_refuse "cannot create a scratch directory for the recheck" "phase=scratch"
        bp_fetch_rc=0
        git -C "$himmel_repo" fetch --no-tags --quiet origin \
            "+refs/heads/$default_branch:$bp_ns/base" "+refs/pull/$pr_num/head:$bp_ns/head" >/dev/null 2>"$bp_tmp/fetch.err" || bp_fetch_rc=$?
        [ "$bp_fetch_rc" -eq 0 ] || bump_refuse "cannot fetch $default_branch and PR #$pr_num's head from the anchor's origin (exit $bp_fetch_rc)" "phase=fetch rc=$bp_fetch_rc"
        bp_base=$(git -C "$himmel_repo" rev-parse --verify --quiet "$bp_ns/base^{commit}" 2>/dev/null) || bp_base=""
        bp_head=$(git -C "$himmel_repo" rev-parse --verify --quiet "$bp_ns/head^{commit}" 2>/dev/null) || bp_head=""
        { [ -n "$bp_base" ] && [ -n "$bp_head" ]; } || bump_refuse "the fetched base or PR head does not resolve to a commit" "phase=resolve"
        [ "$bp_head" = "$sha" ] || bump_refuse "PR #$pr_num's head on origin is ${bp_head:0:12}, not the certified ${sha:0:12}, so the recheck would not judge the head being merged" "phase=head-moved fetched=$bp_head"
        mkdir -p "$bp_tmp/checker/scripts/lib" "$bp_tmp/work" || bump_refuse "cannot lay out the scratch checker" "phase=scratch"
        for bp_blob in scripts/check-plugin-drift.sh scripts/lib/vm-mode.sh; do
            git -C "$himmel_repo" show "$bp_base:$bp_blob" > "$bp_tmp/checker/$bp_blob" 2>/dev/null \
                || bump_refuse "cannot read $bp_blob at the base tip ${bp_base:0:12}" "phase=checker-blob blob=$bp_blob"
            # An empty blob reads fine and an empty checker exits 0,
            # which would pass the gate; an empty file is no checker at all.
            [ -s "$bp_tmp/checker/$bp_blob" ] \
                || bump_refuse "$bp_blob is empty at the base tip ${bp_base:0:12}, so the recheck has no checker to run" "phase=checker-blob blob=$bp_blob empty=1"
        done
        bp_gc=$(git -C "$himmel_repo" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || bp_gc=""
        bp_ok=0
        if [ -n "$bp_gc" ] && git -C "$bp_tmp/work" init -q >/dev/null 2>&1 \
                && printf '%s\n' "$bp_gc/objects" > "$bp_tmp/work/.git/objects/info/alternates" \
                && git -C "$bp_tmp/work" update-ref refs/heads/plugin-bump-base "$bp_base" \
                && git -C "$bp_tmp/work" update-ref --no-deref HEAD "$bp_head"; then
            bp_ok=1
        fi
        [ "$bp_ok" -eq 1 ] || bump_refuse "cannot build the scratch repo for the recheck" "phase=scratch-repo"
        bp_out=""
        bp_chk_rc=0
        bp_out=$(cd "$bp_tmp/work" && env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE \
            bash "$bp_tmp/checker/scripts/check-plugin-drift.sh" --bump-required refs/heads/plugin-bump-base 2>&1) || bp_chk_rc=$?
        if [ "$bp_chk_rc" -ne 0 ]; then
            bump_refuse "PR #$pr_num fails the plugin version check against the live $default_branch tip ${bp_base:0:12}: $bp_out" "phase=check rc=$bp_chk_rc base=$bp_base"
        fi
        # Exit 0 alone is no verdict (a newline-only or shebang-only
        # blob exits 0 too). Require one of the checker's fixed success lines,
        # whole-line, in its output; empty or unrelated output fails closed. The
        # legacy "no plugin version changed outside a release cut" line stays so an
        # older base-tip checker still reads as a verdict.
        bp_pfx="check-plugin-drift --bump-required: "
        case $'\n'"$bp_out"$'\n' in
            *$'\n'"${bp_pfx}every changed plugin carries a version bump above the base"$'\n'* \
            | *$'\n'"${bp_pfx}no plugin version changed outside a release cut"$'\n'* \
            | *$'\n'"${bp_pfx}release cut: every changed plugin version is above the base"$'\n'* \
            | *$'\n'"${bp_pfx}no plugin files changed"$'\n'*) ;;
            *) bump_refuse "the base-tip checker exited 0 without its success line, so it gave no verdict on PR #$pr_num" "phase=checker-blob no-success-line=1 base=$bp_base" ;;
        esac
        bp_equal=""
        while IFS=' ' read -r bp_w1 bp_w2 bp_p bp_v bp_w5 bp_w6 bp_w7 _; do
            [ "$bp_w1 $bp_w2 $bp_w5 $bp_w6 $bp_w7" != "check-plugin-drift --bump-required: equals the base" ] \
                || bp_equal="$bp_equal${bp_equal:+,}$bp_p@$bp_v"
        done <<<"$bp_out"
        bp_cleanup
        audit "PLUGIN-BUMP ok repo=$nwo pr=#$pr_num sha=$sha base=$bp_base${bp_equal:+ equal=$bp_equal}"
    fi
}
_plugin_bump_gate

# STATIC RE-CHECK GATE — two PRs that are each green alone can be red together
# (a hook one wires and the other allowlists; a registry row one adds and the
# other's new file breaks). CI judged each against the base it saw, and main's
# sweep finds the pair only after the second merge. This is the one place that
# sees the live base, so it builds the merge of the freshly fetched base tip and
# the certified PR head in a throwaway repo (git merge-tree, the same tree the
# squash will land) and runs the static checks there. The scripts run are the
# merge result's own copies, which is what main's sweep
# runs after the merge. Fail CLOSED (exit 24, naming every failing check): an
# unfetchable base or head, a head that is not the certified one, a merge-tree
# error, a missing check script, a check that times out. A textual conflict is
# not this gate's to judge: it defers (audited, skipped) to the existing
# behind-main path, where GitHub's mergeStateStatus refuses. shell-lint is
# skipped, loudly and audited, when the shellcheck on PATH is not the version
# .pre-commit-config.yaml pins. In solo mode (an adopted project carries none of
# the harness's registries) a check whose script is absent from the merge result
# is skipped and audited per check (reason=solo-absent); a present one still runs
# and still fails closed. MERGE_STATIC_RECHECK=0 turns the gate off; nothing else
# does. The wall cost is printed on stderr and on the audit line.
# Fetch targets are private refs under refs/himmel-mog-static/ in the anchor,
# deleted again. Placed after the plugin-bump gate and before the marker clear /
# DRY_RUN, so a refusal mutates nothing and a dry run reports it.
# MERGE_STATIC_RECHECK is a registered chokepoint seam
# (scripts/chokepoints.json), so a per-call prefix is denied by the seam guard.
sr_ns="refs/himmel-mog-static/$pr_num"
sr_tmp=""
sr_cleanup() {
    git -C "$himmel_repo" update-ref -d "$sr_ns/base" >/dev/null 2>&1 || true
    git -C "$himmel_repo" update-ref -d "$sr_ns/head" >/dev/null 2>&1 || true
    [ -z "$sr_tmp" ] || rm -rf "$sr_tmp"
    sr_tmp=""
}
static_refuse() {
    sr_cleanup
    echo "merge-on-green: static re-check: $1 — not merging." >&2
    audit "REFUSED reason=static-recheck repo=$nwo pr=#$pr_num sha=$sha $2"
    exit 24
}
sr_git() { env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE git -C "$sr_tmp/work" -c core.hooksPath=/dev/null "$@"; }
sr_failed=""
# sr_run <name> <script under the merge result> [args...] — one check, run from
# the merge result's root with a per-check ceiling; a failing one is named.
sr_run() {
    local name script rc=0 link=""
    if [ "$1" = "--refuse-link" ]; then link="$2"; shift 2; fi
    name="$1" script="$2"
    shift 2
    if [ ! -e "$sr_tmp/work/$script" ] && [ ! -L "$sr_tmp/work/$script" ] && [ -n "$SOLO_TAG" ]; then
        echo "merge-on-green: static re-check: $name SKIPPED — $script is absent from the merge result (solo mode)." >&2
        audit "STATIC-RECHECK skipped check=$name reason=solo-absent repo=$nwo pr=#$pr_num sha=$sha"
        return 0
    fi
    if [ ! -f "$sr_tmp/work/$script" ]; then
        printf '%s is missing from the merge result\n' "$script" > "$sr_tmp/$name.out"
        sr_failed="${sr_failed:+$sr_failed,}$name"
        return 0
    fi
    if [ -n "$link" ] && [ -L "$sr_tmp/work/$link" ]; then
        printf '%s is a symlink in the merge result\n' "$link" > "$sr_tmp/$name.out"
        sr_failed="${sr_failed:+$sr_failed,}$name"
        return 0
    fi
    ( cd "$sr_tmp/work" && env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u CLAUDE_MD_MAX_BYTES -u BASH_ENV ${sr_timeout:+$sr_timeout} bash "$script" "$@" ) > "$sr_tmp/$name.out" 2>&1 || rc=$?
    if [ "$rc" -ne 0 ]; then
        case "$rc" in 124|137) printf 'timed out after 150s\n' >> "$sr_tmp/$name.out" ;; esac
        sr_failed="${sr_failed:+$sr_failed,}$name"
    fi
    return 0
}
# sr_other_repo — rc 0 only when the anchor's origin (its own config, never a
# global one) POSITIVELY names a github.com
# repo other than $nwo (the same test as go-gate's trust check). The recheck runs
# the harness's own registries on a merge fetched from the anchor's origin, so it
# has nothing to say about a PR on another repo; an origin that cannot prove it
# (unreadable, SSH alias, non-github host) is not "other" and the recheck runs.
sr_other_repo() {
    local url
    case "$nwo" in ''|*/*/*|*[!A-Za-z0-9._/-]*) return 1 ;; */*) ;; *) return 1 ;; esac
    url=$(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE git -C "$himmel_repo" config --local --get remote.origin.url) || return 1
    url=${url%/}; url=${url%.git}
    case "$url" in
        https://github.com/*) url=${url#https://github.com/} ;;
        ssh://git@github.com/*) url=${url#ssh://git@github.com/} ;;
        git@github.com:*) url=${url#git@github.com:} ;;
        *) return 1 ;;
    esac
    case "$url" in ''|*/*/*|*[!A-Za-z0-9._/-]*) return 1 ;; */*) ;; *) return 1 ;; esac
    [ "$(printf '%s' "$url" | LC_ALL=C tr '[:upper:]' '[:lower:]')" != "$(printf '%s' "$nwo" | LC_ALL=C tr '[:upper:]' '[:lower:]')" ]
}
if [ "${MERGE_STATIC_RECHECK:-1}" = "0" ]; then
    echo "merge-on-green: static re-check is OFF (MERGE_STATIC_RECHECK=0)." >&2
    audit "STATIC-RECHECK off repo=$nwo pr=#$pr_num sha=$sha"
elif sr_other_repo; then
    echo "merge-on-green: static re-check skipped — PR #$pr_num is on $nwo, not the anchor's repo; the harness registries do not apply." >&2
    audit "STATIC-RECHECK skipped reason=other-repo repo=$nwo pr=#$pr_num sha=$sha"
else
    sr_t0=$SECONDS
    sr_tmp=$(mktemp -d "${TMPDIR:-/tmp}/mog-static.XXXXXX") || sr_tmp="" # prim-ok: private scratch the gate removes itself
    { [ -n "$sr_tmp" ] && [ -d "$sr_tmp" ]; } || static_refuse "cannot create a scratch directory" "phase=scratch"
    sr_fetch_rc=0
    git -C "$himmel_repo" fetch --no-tags --quiet origin \
        "+refs/heads/$default_branch:$sr_ns/base" "+refs/pull/$pr_num/head:$sr_ns/head" >/dev/null 2>"$sr_tmp/fetch.err" || sr_fetch_rc=$?
    [ "$sr_fetch_rc" -eq 0 ] || static_refuse "cannot fetch $default_branch and PR #$pr_num's head from the anchor's origin (exit $sr_fetch_rc)" "phase=fetch rc=$sr_fetch_rc"
    sr_base=$(git -C "$himmel_repo" rev-parse --verify --quiet "$sr_ns/base^{commit}") || sr_base=""
    sr_head=$(git -C "$himmel_repo" rev-parse --verify --quiet "$sr_ns/head^{commit}") || sr_head=""
    { [ -n "$sr_base" ] && [ -n "$sr_head" ]; } || static_refuse "the fetched base or PR head does not resolve to a commit" "phase=resolve"
    [ "$sr_head" = "$sha" ] || static_refuse "PR #$pr_num's head on origin is ${sr_head:0:12}, not the certified ${sha:0:12}, so the recheck would not judge the head being merged" "phase=head-moved fetched=$sr_head"
    sr_gc=$(git -C "$himmel_repo" rev-parse --path-format=absolute --git-common-dir) || sr_gc=""
    sr_ok=0
    if [ -n "$sr_gc" ] && mkdir -p "$sr_tmp/work" && sr_git init -q >/dev/null 2>&1 \
            && printf '%s\n' "$sr_gc/objects" > "$sr_tmp/work/.git/objects/info/alternates"; then
        sr_ok=1
    fi
    [ "$sr_ok" -eq 1 ] || static_refuse "cannot build the scratch repo for the recheck" "phase=scratch-repo"
    sr_mt_rc=0
    sr_mt=$(sr_git merge-tree --write-tree --no-messages "$sr_base" "$sr_head" 2>"$sr_tmp/merge-tree.err") || sr_mt_rc=$?
    if [ "$sr_mt_rc" -eq 1 ]; then
        sr_secs=$((SECONDS - sr_t0))
        echo "merge-on-green: static re-check skipped — PR #$pr_num does not merge cleanly into ${sr_base:0:12}; the behind-main path decides (${sr_secs}s)." >&2
        audit "STATIC-RECHECK skipped reason=conflict repo=$nwo pr=#$pr_num sha=$sha base=$sr_base secs=$sr_secs"
        sr_cleanup
    else
        [ "$sr_mt_rc" -eq 0 ] || static_refuse "git merge-tree failed (exit $sr_mt_rc): $(head -c 300 "$sr_tmp/merge-tree.err")" "phase=merge-tree rc=$sr_mt_rc"
        sr_tree=${sr_mt%%$'\n'*}
        sr_commit=$(sr_git -c user.name=mog -c user.email=mog@example.invalid -c commit.gpgsign=false \
            commit-tree -p "$sr_base" -p "$sr_head" -m "static re-check merge" "$sr_tree" 2>/dev/null) || sr_commit=""
        [ -n "$sr_commit" ] || static_refuse "cannot commit the merge tree ${sr_tree:0:12}" "phase=commit-tree"
        sr_ok=0
        if sr_git update-ref --no-deref HEAD "$sr_commit" && sr_git checkout -q -f HEAD >/dev/null 2>&1; then
            sr_ok=1
        fi
        [ "$sr_ok" -eq 1 ] || static_refuse "cannot check out the merge result ${sr_commit:0:12}" "phase=checkout"
        if command -v timeout >/dev/null 2>&1; then
            sr_timeout="timeout -k 10 150"
        elif command -v gtimeout >/dev/null 2>&1; then
            sr_timeout="gtimeout -k 10 150"
        else
            static_refuse "neither timeout nor gtimeout is on PATH, so the 150 s per-check ceiling cannot be enforced (install coreutils, or set MERGE_STATIC_RECHECK=0)" "phase=no-timeout"
        fi
        sr_skipped=""
        sr_run test-unwired-hooks scripts/testing/test-unwired-hooks.sh
        sr_run test-ledgers-registry scripts/observability/test-ledgers-registry.sh
        sr_run check-host-file-read-sinks scripts/ci/check-host-file-read-sinks.sh --range --merge-ref
        sr_run doc-byte-budgets scripts/ci/check-doc-byte-budgets.sh
        sr_run --refuse-link CLAUDE.md claude-md-budget scripts/ci/check-claude-md-budget.sh CLAUDE.md
        # The same pin CI installs: shellcheck-py's rev from the pre-commit config,
        # compared on its first three fields against what `shellcheck --version` says.
        sr_pin=$(awk '/repo:.*shellcheck-py/ {f=1; next} f && /rev:/ {sub(/^.*rev:[ ]*v?/, ""); print; exit}' "$sr_tmp/work/.pre-commit-config.yaml") || sr_pin=""
        sr_scver=""
        ! command -v shellcheck >/dev/null 2>&1 || sr_scver=$(shellcheck --version | sed -n 2p)
        if [ -n "$sr_pin" ] && [ "$sr_scver" = "version: ${sr_pin%.*}" ]; then
            sr_run shell-lint scripts/lint/shell-lint.sh --changed "HEAD^1..HEAD" --baseline scripts/lint/shell-lint-baseline.tsv
        else
            sr_skipped="shell-lint"
            echo "merge-on-green: static re-check: shell-lint SKIPPED — shellcheck on PATH is '${sr_scver:-absent}', the pin is '${sr_pin:-unreadable}'." >&2
        fi
        sr_secs=$((SECONDS - sr_t0))
        if [ -n "$sr_failed" ]; then
            sr_detail=""
            for sr_name in ${sr_failed//,/ }; do
                sr_detail="$sr_detail"$'\n'"--- $sr_name ---"$'\n'"$(tail -n 20 "$sr_tmp/$sr_name.out" 2>/dev/null)"
            done
            echo "merge-on-green: static re-check took ${sr_secs}s." >&2
            static_refuse "the merge of PR #$pr_num into ${sr_base:0:12} fails: ${sr_failed//,/, }$sr_detail" "phase=check failed=$sr_failed base=$sr_base secs=$sr_secs"
        fi
        echo "merge-on-green: static re-check passed on the merge of PR #$pr_num into ${sr_base:0:12} in ${sr_secs}s${sr_skipped:+ (skipped: $sr_skipped)}." >&2
        audit "STATIC-RECHECK ok repo=$nwo pr=#$pr_num sha=$sha base=$sr_base secs=$sr_secs${sr_skipped:+ skipped=$sr_skipped}"
        sr_cleanup
    fi
fi

# MARKER CLEAR — a merge used to leave the branch's cr-pending
# marker behind, and because the marker lives in the SHARED git-common-dir while
# check-cr-marker-on-pr-create.sh resolves the branch from the session cwd, that
# stale marker then HARD-BLOCKED `gh pr create` on unrelated branches (19 such
# markers accumulated in this checkout by 2026-08-20).
#
# Always through clear-review-marker.sh, never a raw `rm`: the ledger
# + CI gates must still decide, and a bare `rm` is the self-declare-clean pattern
# the auto-mode classifier flags. Ordering: HERE — after the green gate, before
# the merge — not after it. Post-merge the chokepoint cannot pass at all: the
# repo's deleteBranchOnMerge deletes the remote head branch, so its marker
# endpoint binding (gate 2) refuses with exit 16 for every merged branch. This
# is also before the base re-verification below, which must stay the LAST thing
# before `gh pr merge` (clear-cr-marker can run its own check-ci, i.e. minutes).
#
# Best-effort for the exit code — a merge that passed every gate must not be
# refused because a marker could not be tidied — but the outcome is recorded on
# the MERGED audit line and any failure is printed.
MARKER_RESULT="not-attempted"
clear_cr_marker_for_branch() {
    local branch="$1"
    MARKER_RESULT="not-attempted"
    [ -n "$branch" ] || { MARKER_RESULT="no-head-branch"; return 0; }

    local common
    common=$(git rev-parse --git-common-dir 2>/dev/null) || { MARKER_RESULT="no-repo"; return 0; }
    [ -n "$common" ] || { MARKER_RESULT="no-repo"; return 0; }
    # No marker => nothing to clear. Checked here rather than left to the
    # chokepoint's own no-op so the common case does not pay for its gates
    # (which include a second check-ci watch). Reading the path is not clearing
    # it — the delete still only ever happens inside clear-review-marker.sh.
    if [ ! -f "$common/cr-pending/$branch" ]; then MARKER_RESULT="absent"; return 0; fi

    local clearer="$himmel_repo/scripts/cr/clear-review-marker.sh"
    if [ ! -f "$clearer" ]; then
        MARKER_RESULT="no-clearer"
        echo "merge-on-green: clear-review-marker.sh not found at $clearer — the CR marker for '$branch' stays pending." >&2
        return 0
    fi
    # clear-review-marker.sh refuses a branch other than the one checked out in its
    # cwd, and this script usually runs from the primary. Run it
    # from the worktree that has $branch checked out; with none, fail loud.
    # -z: `worktree list --porcelain` prints a path RAW, unquoted, so a path
    # containing the parser's own newline delimiter breaks a line-by-line
    # read. -z NUL-terminates every field instead — the one
    # byte a path can never contain.
    local line cur="" wt=""
    while IFS= read -r -d '' line; do
        case "$line" in
            "worktree "*) cur="${line#worktree }" ;;
            "branch refs/heads/$branch") wt="$cur" ;;
        esac
    done < <(git worktree list --porcelain -z 2>/dev/null)
    if [ -z "$wt" ]; then
        MARKER_RESULT="no-worktree"
        echo "merge-on-green: '$branch' is checked out in no worktree, so its CR marker in $common/cr-pending stays pending — run scripts/cr/clear-review-marker.sh '$branch' from the worktree where $branch is checked out." >&2
        return 0
    fi
    local rc=0
    (cd "$wt" && bash "$clearer" "$branch") || rc=$?
    if [ "$rc" -eq 0 ]; then
        MARKER_RESULT="cleared"
    else
        MARKER_RESULT="clear-rc=$rc"
        echo "merge-on-green: could not clear the CR marker for '$branch' (clear-cr-marker exit $rc) — it stays in $common/cr-pending and will block \`gh pr create\` for any branch resolved from a session cwd in this checkout until it is cleared." >&2
    fi
    return 0
}
# Not on --dry-run: clearing is a real mutation, and --dry-run must change
# nothing.
[ "$DRY_RUN" -eq 1 ] || clear_cr_marker_for_branch "$head_branch"

# check-ci proved green, but a ruleset can still require a review
# the automation identity cannot supply. Read the PR's effective policy, not
# classic protection's nullable review field. Keep the base/privacy re-checks
# below last, after this additional round-trip and the marker-clear work.
policy_rc=0
policy=$("$GH" pr view "$pr_num" --repo "$nwo" --json mergeStateStatus,reviewDecision \
        --jq '"\(.mergeStateStatus)|\(.reviewDecision)"' 2>/dev/null) || policy_rc=$?  # gh-main-ok: permission-dependent answer
if [ "$policy_rc" -ne 0 ] || [[ "$policy" != *'|'* ]] || [ -z "${policy%%|*}" ] || [ "${policy%%|*}" = "null" ]; then
    echo "merge-on-green: cannot read the PR's pre-merge policy — refusing to guess." >&2
    audit "REFUSED reason=policy-query-failed repo=$nwo pr=#$pr_num sha=$sha"
    exit 13
fi
if [ "$policy" = "BLOCKED|REVIEW_REQUIRED" ]; then
    echo "merge-on-green: PR #$pr_num is BLOCKED by a required review despite green checks — GitHub-blocked. Leave the PR open; an unsatisfiable review rule requires a human admin action, never an automated bypass." >&2
    block_alert "a required review is outstanding (BLOCKED + REVIEW_REQUIRED)"
    audit "REFUSED reason=policy-refused phase=premerge rule=required-review mergeStateStatus=BLOCKED reviewDecision=REVIEW_REQUIRED repo=$nwo pr=#$pr_num sha=$sha"
    exit 18
fi

# 3b. Base-branch re-verification — guard 2c
# above only proved the base binding at QUERY time, but check-ci.sh just above
# WATCHES CI and can block for minutes. GitHub allows retargeting a PR's base
# (`gh pr edit --base`) WITHOUT moving its head SHA, so the base checked at
# guard 2c can go stale during that window; `--match-head-commit` below only
# pins the HEAD, so the merge would still land the certified SHA into the newly
# selected base, defeating guard 2c entirely — the same staleness class the
# head SHA already gets `--match-head-commit` for. Re-query the base,
# default-branch AND privacy values fresh (never reuse $pr_base /
# $default_branch / $is_private captured at guard 2b/2c) right before
# merging; placed here, before the DRY_RUN branch, so the dry-run path is
# covered too — everything from here to the merge is local/fast, so this is
# effectively "immediately before merging". Same nullable-defaultBranchRef
# coalesce as guard 2b (CodeRabbit).
#
# Fold isPrivate into the SAME pre-merge
# repo view call as the default branch (no extra round-trip, mirroring guard
# 2b's combined query). The private-only boundary (guard 2b) is subject to the
# SAME CI-wait staleness window as the base binding — a repo made PUBLIC during
# the check-ci watch would otherwise merge on the stale guard-2b isPrivate.
#
# The guard-2b widening is re-verified here too, and the
# protection READ is re-done FRESH — never the guard-2b PUBLIC_ORIGIN_* result
# — because branch protection can be weakened during check-ci.sh's multi-minute
# watch exactly like isPrivate and the base can (the same staleness class the
# comment above already describes for those two).
fresh_base=$("$GH_READ_BIN" pr view "$pr_num" --repo "$nwo" --json baseRefName --jq '.baseRefName' 2>/dev/null || true)
fresh_repo_meta=$("$GH_READ_BIN" repo view "$nwo" --json isPrivate,defaultBranchRef \
        --jq '"\(.isPrivate)|\(.defaultBranchRef.name // "")"' 2>/dev/null || true)
fresh_private=${fresh_repo_meta%%|*}
fresh_default=${fresh_repo_meta#*|}
if [ -z "$fresh_base" ] || [ -z "$fresh_default" ]; then
    echo "merge-on-green: cannot re-verify the PR base branch ('${fresh_base:-<empty>}') or the repo default branch ('${fresh_default:-<empty>}') right before merging — refusing. Re-run." >&2
    audit "REFUSED reason=base-branch-undeterminable pr_base=${fresh_base:-empty} default_branch=${fresh_default:-empty} repo=$nwo pr=#$pr_num"
    exit 12
fi
if [ "$fresh_private" != "true" ] && ! public_origin_merge_allowed "$nwo" "$fresh_default" "-premerge"; then
    echo "merge-on-green: repo $nwo is no longer confirmed PRIVATE (isPrivate='${fresh_private:-<unknown>}') and is not the configured public origin ($HIMMEL_PUBLIC_ORIGIN_NWO) under branch protection with required status checks (${PUBLIC_ORIGIN_DETAIL:-n/a}) right before merging — refusing. A repo made public, or a public origin whose protection weakened, during the CI wait must not auto-merge." >&2
    audit "REFUSED reason=$PUBLIC_ORIGIN_REASON repo=$nwo isPrivate=${fresh_private:-unknown} protection=${PUBLIC_ORIGIN_DETAIL:-n/a} pr=#$pr_num"
    exit 12
fi
if [ "$fresh_private" != "true" ]; then
    audit "PROTECTION-OK-PREMERGE repo=$nwo source=$PUBLIC_ORIGIN_SOURCE detail=$PUBLIC_ORIGIN_DETAIL pr=#$pr_num" || true
fi
if [ "$fresh_base" != "$fresh_default" ] || [ "$fresh_base" != "$pr_base" ]; then
    echo "merge-on-green: PR #$pr_num base branch changed since the gate (was '$pr_base', now '$fresh_base', repo default '$fresh_default') — refusing. The base binding must hold from certification to merge." >&2
    audit "REFUSED reason=base-branch-changed pr_base_at_gate=$pr_base pr_base_now=$fresh_base default_branch_now=$fresh_default repo=$nwo pr=#$pr_num"
    exit 12
fi

# 3c. Title re-verification — the squash merge below makes the
# PR TITLE main's commit subject verbatim, but worker-pr-open.sh only checked it
# at open time; the title can still be edited in the GitHub UI any time up to
# (and during) the check-ci.sh watch above. Re-query it fresh, right before
# merging, same staleness class as fresh_base above, and refuse rather than
# land a non-conventional subject on main.
fresh_title_meta=$("$GH_READ_BIN" pr view "$pr_num" --repo "$nwo" --json title,author --jq '"\(.title)\t\(.author.login // "")"' 2>/dev/null || true)
fresh_title=${fresh_title_meta%%$'\t'*}
fresh_title_author=${fresh_title_meta#*$'\t'}
if [ -z "$fresh_title" ]; then
    echo "merge-on-green: cannot re-verify PR #$pr_num's title right before merging — refusing. Re-run." >&2
    audit "REFUSED reason=title-undeterminable repo=$nwo pr=#$pr_num"
    exit 20
fi
# Thread the PR author the
# same way the CI title-lint workflow does, so the dependabot[bot] exemption
# check-commit-msg.sh already applies at open time and in CI also applies at
# this pre-merge re-check — otherwise a ticketless Dependabot title that
# passed both earlier gates gets refused here instead.
if ! title_err=$(TICKET_ID_AUTHOR="$fresh_title_author" TICKET_ID_TRUSTED_AUTHOR="$fresh_title_author" "$himmel_repo/scripts/lib/check-pr-title.sh" "$fresh_title" 2>&1); then
    echo "merge-on-green: PR #$pr_num's title fails the conventional-commit + ticket gate — refusing (this would land as main's commit subject verbatim). $title_err" >&2
    audit "REFUSED reason=title-gate-failed title=$fresh_title repo=$nwo pr=#$pr_num"
    exit 20
fi

# _merge_contract — MERGE_ROW_CONTRACT: yes when this merge completes the ticket, else no. --jira-transition
# opts in; a brief that says `Completes ticket: no` overrides it. Shared by every merge row.
_merge_contract() {
    local brief=""
    MERGE_ROW_CONTRACT=no
    if _truthy "${JIRA_TRANSITION_OPT_IN:-}"; then MERGE_ROW_CONTRACT=yes; fi
    if [ -n "${WORKER_SESSION_DOC:-}" ] && [ -r "$WORKER_SESSION_DOC" ]; then
        brief=$(sed -nE '/^## Results/q; s/^> \*\*Completes ticket:\*\* (yes|no)[[:space:]]*$/\1/p' "$WORKER_SESSION_DOC" | sort | head -n 1)
    fi
    [ "$brief" != no ] || MERGE_ROW_CONTRACT=no
    MERGE_ROW_BRIEF="$brief"
}


# 3d. A partial (contract=no) merge must record what remains. The dispatcher, the brief generator and the
# Jira breadcrumb all read the PR body for it; a body with neither a `Remaining:` line nor a `deferred -> <KEY>` line under
# `## Ticket coverage` strands the ticket In Progress with nobody to resume it, so the merge is refused before it lands. The
# ONE reader is the anchor's `scripts/lib/pr_remainder.py` (a body on stdin, one tab-separated answer line), run from
# $himmel_repo like every other helper the gate runs, never from the branch under review: its answer decides the merge. A
# completing merge run without --jira-transition also stops here: its coverage holds only done lines, so the caller must
# choose. The refusal only adds a stop: no other gate is loosened and the PR body is data, never executed. A reader that is
# missing or answers nothing is a broken anchor, so it refuses too.
_pr_remainder_answer() { # <ticket key> <PR body> -> the reader's answer line on stdout; rc 3 when the reader is absent, else the reader's own rc
    local reader="$himmel_repo/scripts/lib/pr_remainder.py"
    [ -f "$reader" ] || return 3
    printf '%s' "${2//$'\r'/}" | python3 -I "$reader" "$1" 2>/dev/null
}
_partial_refuse() {
    _merge_not_merged_row restart-gate-3d
    _restart_row regate-refused
    exit "$1"
}
_partial_remainder_gate() {
    partial_key=""
    MERGE_ROW_REMAINDER=""; MERGE_ROW_OWED=""; MERGE_ROW_OWED_DUE=""  # a contract=no merge's rows say what the reader found
    if declare -F ticket_key_from_title >/dev/null; then partial_key=$(ticket_key_from_title "$fresh_title") || partial_key=""; fi
    if [ -n "$partial_key" ]; then
        _merge_contract
        if [ "$MERGE_ROW_CONTRACT" = no ]; then
            partial_body=""
            partial_gh_rc=0
            partial_reader_rc=0
            # swallow-ok: a failed read sets partial_gh_rc, which refuses below (exit 26), so no plausible value reaches the decision
            partial_body=$("$GH_READ_BIN" pr view "$pr_num" --repo "$nwo" --json body -q .body 2>/dev/null) || partial_gh_rc=$?
            partial_ans=""
            if [ "$partial_gh_rc" -eq 0 ]; then partial_ans=$(_pr_remainder_answer "$partial_key" "$partial_body") || partial_reader_rc=$?; fi
            # a failed read never reaches the reader, so it leaves no answer and refuses here too
            if [ "$partial_reader_rc" -ne 0 ] || [ -z "$partial_ans" ]; then
                echo "merge-on-green: cannot read PR #$pr_num's body, or the anchor's scripts/lib/pr_remainder.py gave no answer, for the remainder of partial merge $partial_key right before merging — refusing. Re-run." >&2
                audit "REFUSED reason=partial-remainder-unreadable repo=$nwo pr=#$pr_num key=$partial_key"
                _partial_refuse 26
            elif [ "${partial_ans%%$'\t'*}" = none ]; then
                echo "merge-on-green: PR #$pr_num is a partial merge of $partial_key (contract=no) but its body has no \`Remaining:\` line and no \`<ask>: deferred -> <KEY>\` line under \`## Ticket coverage\` — refusing. Add one of them to the PR body (gh pr edit $pr_num --body-file <file>)." >&2
                audit "REFUSED reason=partial-remainder-missing repo=$nwo pr=#$pr_num key=$partial_key"
                _partial_refuse 26
            elif [ "${partial_ans%%$'\t'*}" = handed-off ]; then
                partial_handed=$(printf '%s' "$partial_ans" | cut -f2)
                if [ "$MERGE_ROW_BRIEF" = no ]; then
                    echo "merge-on-green: PR #$pr_num is a partial merge of $partial_key (contract=no) but every remaining ask is deferred to $partial_handed, so this merge completes $partial_key — refusing. The brief ($WORKER_SESSION_DOC) says \`Completes ticket: no\`: the chief changes it to yes and re-issues the GO, or record what stays on $partial_key with a \`Remaining:\` line or an owed → line (gh pr edit $pr_num --body-file <file>)." >&2
                else
                    echo "merge-on-green: PR #$pr_num is a partial merge of $partial_key (contract=no) but every remaining ask is deferred to $partial_handed, so this merge completes $partial_key — refusing. Re-run with --jira-transition (this merge completes $partial_key), or record what stays on $partial_key with a \`Remaining:\` line or an owed → line (gh pr edit $pr_num --body-file <file>)." >&2
                fi
                audit "REFUSED reason=partial-remainder-handed-off repo=$nwo pr=#$pr_num key=$partial_key handed=$partial_handed"
                _partial_refuse 26
            fi
            partial_paths_rc=1
            if declare -F ts_owed_chief_steps >/dev/null; then
                partial_paths_rc=0
                partial_paths=$(printf '%s' "$partial_body" | ts_owed_chief_steps "$himmel_repo/scripts/lib/pr_remainder.py" "$partial_key") || partial_paths_rc=$?
            fi
            if [ "$partial_paths_rc" -eq 3 ]; then
                echo "merge-on-green: cannot read the owed lines of partial merge $partial_key (the anchor's scripts/lib/pr_remainder.py --units gave no chief-owed answer) — refusing. Re-run." >&2
                audit "REFUSED reason=partial-remainder-unreadable repo=$nwo pr=#$pr_num key=$partial_key"
                _partial_refuse 26
            elif [ "$partial_paths_rc" -eq 0 ]; then
                partial_paths=$(printf '%s\n' "$partial_paths" | paste -sd ';' -)
                echo "merge-on-green: PR #$pr_num has an invalid \`owed → chief\` step ($partial_paths) — refusing. Only a signature, release operator step or explicitly refused station step may owe chief. Use owed → proof for executable proof, or \`Remaining: <ask> (<paths>)\` for code (gh pr edit $pr_num --body-file <file>)." >&2
                audit "REFUSED reason=partial-owed-names-path repo=$nwo pr=#$pr_num key=$partial_key"
                _partial_refuse 26
            fi
            MERGE_ROW_REMAINDER="${partial_ans%%$'\t'*}"
            if [ "$MERGE_ROW_REMAINDER" = owed ]; then
                MERGE_ROW_OWED=$(printf '%s' "$partial_ans" | cut -f2)
                MERGE_ROW_OWED_DUE=$(printf '%s' "$partial_ans" | cut -f3)
            fi
        fi
    fi
}
_partial_remainder_gate

local_commit_guard

# Audit-sink preflight — an unauditable merge must not proceed. Runs after the
# gates (so a gate refusal short-circuits first) and before the merge/dry-run.
if ! audit_preflight; then
    logf=$(_audit_sink)
    echo "merge-on-green: audit sink '$logf' is not writable — refusing (an unauditable merge must not proceed). Set MERGE_ON_GREEN_LOG to a writable path." >&2
    audit "REFUSED reason=audit-sink-unwritable sink=$logf repo=$nwo pr=#$pr_num sha=$sha"
    exit 16
fi

# 4. Atomic merge — pinned to the certified SHA. gh aborts if the head moved
# (concurrent push) since the gate, so the only outcomes are "merge the certified
# green SHA" or "benign abort → re-run" — never a merge of an ungated SHA.
if [ "$DRY_RUN" -eq 1 ]; then
    audit "DRYRUN would-merge repo=$nwo pr=#$pr_num sha=$sha gate=check-ci:0 cr=$CR_STATE$SOLO_TAG"
    echo "merge-on-green: [dry-run] gates passed — would squash-merge PR #$pr_num @ $sha (repo $nwo). Not merging."
    exit 0
fi

_late_nogo_gate() {
    [ -n "${nogo_scope:-}" ] || return 0
    nogo_rc=0
    if ! declare -F go_head_nogo >/dev/null 2>&1; then
        nogo_why="go_head_nogo is no longer loaded, so a judge NO-GO at this head cannot be ruled out"
        nogo_rc=2
    else
        nogo_why=$(go_head_nogo "$go_root/$nogo_scope/verdicts" "$pr_num" "$nogo_git" "$sha" "$nogo_scope") || nogo_rc=$?
    fi
    nogo_do="checked again just before the merge; send READY to your chief for a new judge round"
    [ "$nogo_rc" -eq 1 ] || nogo_do="checked again just before the merge, but the verdicts could not be read, so nothing was judged; fix that read and re-run, or send BLOCKED to your chief"
    if [ "$nogo_rc" -ne 0 ]; then
        echo "merge-on-green: PR #$pr_num at $sha: $nogo_why — $nogo_do." >&2
        audit "REFUSED reason=policy-refused phase=chief-go-nogo-late repo=$nwo pr=#$pr_num sha=$sha go=$go_file"
        _merge_not_merged_row restart-nogo
        _restart_row nogo-refused
        exit 17
    fi
}
_late_nogo_gate

# Record the merge INTENT before executing (coderabbit): a crash or lost-record
# between here and the MERGED line still leaves a durable trace of what was
# attempted on which certified SHA. The write is CHECKED, not assumed: the
# preflight above proves the sink was writable a moment ago, but a sink that
# fails right here (disk full, removed underneath us) must abort the merge —
# the durable intent record is a precondition, not a courtesy.
if ! audit "MERGING repo=$nwo pr=#$pr_num sha=$sha gate=check-ci:0 cr=$CR_STATE$SOLO_TAG"; then
    echo "merge-on-green: could not record the MERGING audit record at $(_audit_sink) — refusing (an unauditable merge must not proceed)." >&2
    exit 16
fi

# The contract row goes down BEFORE the merge call, so a run killed right after GitHub
# merges still leaves the record. stage=pre-merge marks it as written before the outcome was known; a reader
# trusts it only once a later row for the same PR and head, or GitHub itself, confirms the merge (a row for a PR
# that never merged is marked result=not-merged below). Local append only: it runs after the base re-verification
# and adds no network call, and a write failure only warns (status_event), never blocks or alters the merge.
_merge_intent_row() {
    declare -F status_event >/dev/null && declare -F ticket_key_from_title >/dev/null || return 0
    MERGE_INTENT_KEY=$(ticket_key_from_title "$fresh_title") || { MERGE_INTENT_KEY=""; return 0; }
    [ -n "$MERGE_INTENT_KEY" ] || return 0
    _merge_contract
    status_event event=merge key="$MERGE_INTENT_KEY" pr="$pr_num" head="$sha" repo="$nwo" contract="$MERGE_ROW_CONTRACT" result=pending stage=pre-merge ${MERGE_ROW_REMAINDER:+remainder="$MERGE_ROW_REMAINDER"} ${MERGE_ROW_OWED:+owed="$MERGE_ROW_OWED" owed_due="$MERGE_ROW_OWED_DUE"} || true
}
_merge_intent_row

# Re-query state TOGETHER with headRefOid + baseRefName: shared by BOTH the failure-recovery path AND the success-path
# confirmation poll below. Callers decide whether an API failure means
# unconfirmed or indeterminate; do not collapse it into an empty state,
# because that would turn an unreadable result into a false conclusion.
#
# Failure-recovery use: when `gh pr merge --match-head-commit` itself FAILS,
# gh never confirmed which commit matched OR which base it landed on — a
# MERGED state read afterward could belong to a DIFFERENT commit a concurrent
# actor merged in the gap between gh's failure and this re-query (headRefOid),
# or the SAME certified sha merged after a concurrent retarget (baseRefName) —
# the exact staleness class the pre-merge guard above (3b)
# re-verifies for the primary merge attempt; the recovery path needs the same
# check on ITS OWN re-query, since --match-head-commit pins only the head,
# never the base.
#
# Success-path use: a zero `gh pr merge` exit
# means --match-head-commit confirmed $sha at ACCEPTANCE time, but under a
# merge queue that acceptance is not the merge itself — the PR can sit queued
# (see the poll comment further down), and a concurrent retarget or a
# different commit merging into the queue in that window can land a MERGED
# state that does not actually belong to the certified sha/base. The poll
# needs the SAME head/base confirmation the failure-recovery path already
# does, not just a bare `state` read.
#
# Pinned to the PR identity resolved above (#number + repo), NEVER the
# selector-less cwd-branch resolution: `gh` resolves a bare
# `pr view` from the CURRENT branch, and a post-merge checkout switch (or a
# cwd that is not the PR's worktree) would make the re-query miss — or hit a
# different PR — after the merge already landed.
pr_state_and_head_now() {
    "$GH_READ_BIN" pr view "$pr_num" --repo "$nwo" --json state,headRefOid,baseRefName --jq '"\(.state) \(.headRefOid) \(.baseRefName)"'
}

# Bounded confirmation poll over that re-query, shared by the success path and
# the failure-recovery path. A merge can be accepted server-side
# and only reflected moments later — under a merge queue, or when gh reports a
# failure for a request that actually landed (a lost/timed-out response). One
# re-query cannot tell "not merged" from "not merged YET", so both callers poll:
# OPEN (or an unreadable read) keeps waiting, MERGED or any other state stops.
# Sets POLL_STATE / POLL_HEAD / POLL_BASE and POLL_QUERY_RC (the LAST attempt's
# query status, so a persistent API failure is distinguishable from a genuine
# OPEN read — a single transient failure mid-poll just retries). Always 0.
POLL_STATE=""; POLL_HEAD=""; POLL_BASE=""; POLL_QUERY_RC=0
# Sleep seam, same shape as check-ci.sh's CHECK_CI_SLEEP_CMD: the
# only wall-clock wait in this script, so a hermetic suite injects `:` and pays
# nothing for a simulated poll. The cost was already distorting the tests — case
# 11e of test-merge-on-green.sh drives the not-MERGED branch with CLOSED rather
# than the realistic OPEN precisely because OPEN would sit out the full 30-try
# budget. One command word, no argument splitting.
MERGE_ON_GREEN_SLEEP_CMD="${MERGE_ON_GREEN_SLEEP_CMD:-sleep}"
poll_merge_state() {
    local max="$1" tries=0 line rest
    POLL_STATE=""; POLL_HEAD=""; POLL_BASE=""; POLL_QUERY_RC=0
    while [ "$tries" -lt "$max" ]; do
        line=$(pr_state_and_head_now 2>/dev/null); POLL_QUERY_RC=$?
        if [ "$POLL_QUERY_RC" -ne 0 ]; then
            POLL_STATE=""
        else
            POLL_STATE=${line%% *}
            rest=${line#* }
            POLL_HEAD=${rest%% *}
            POLL_BASE=${rest#* }
        fi
        case "$POLL_STATE" in
            MERGED) break ;;
            OPEN|'') ;;   # queued / not yet reflected, or a failed query — keep waiting
            *) break ;;   # CLOSED or unexpected — stop; the callers handle it
        esac
        tries=$((tries + 1))
        [ "$tries" -lt "$max" ] && "$MERGE_ON_GREEN_SLEEP_CMD" 2
    done
    return 0
}

# worktree_in_use / worktree_intact, shared with clean-garden.sh
# (the OTHER caller of a non-atomic-on-Windows `git worktree remove`; see the
# measured repro table and reasoning in that file's header).
# shellcheck source=scripts/lib/worktree-inuse.sh
# shellcheck disable=SC1091
. "$himmel_repo/scripts/lib/worktree-inuse.sh"

# Close the worktree lifecycle loop at the merge itself. A merged
# ticket's worktree used to outlive its PR until someone remembered to run
# `/clean`, so new-and-dead trees piled up within days of a garden sweep. This
# is the same prune `/clean` (scripts/clean-garden.sh) would do later, applied
# to exactly ONE tree — the one whose checked-out branch IS this PR's head
# branch — and it keeps clean-garden's safety rules verbatim:
#   * plain `git worktree remove`, NEVER --force: git itself refuses on
#     uncommitted or untracked work, so a dirty tree is reported and kept —
#     BUT that atomicity assumption does not hold for an IN-USE tree on
#     Windows: git-for-Windows deletes with POSIX semantics, so
#     an open handle does not stop the delete, it only stops the final rmdir —
#     after the contents and the admin entry are already gone. That is why
#     `worktree_in_use` probes BEFORE the remove, and `worktree_intact` checks
#     AFTER a failed remove, rather than trusting a bare non-zero rc to mean
#     "refused up front, unchanged";
#   * a LOCKED worktree is left alone — `git worktree lock` is the only
#     machine-readable exempt mechanism /clean honours (the 2026-08-17 garden
#     KEEP list uses it), so it must gate this path too;
#   * the local branch tip must equal the merged sha, clean-garden's
#     exact-head-match rule — commits pushed after the squash merge (the
#     loss mode) keep the tree.
# Sets PRUNE_RESULT / PRUNE_BRANCH for the MERGED audit line and ALWAYS returns
# 0: a merge that landed must never be reported as failed because a local
# directory could not be tidied up.
# Is a shell-test runner executing INSIDE this worktree right now?
#
# Two distinct populations have to be caught, and only one of them is in the
# suite lock's owner file (`$TMPDIR/himmel-shell-suite-<slug>.lock/owner`):
#
#   * the LOCK HOLDER — a run currently executing suites; and
#   * a QUEUED runner — one waiting out SUITE_LOCK_WAIT, which owns no lock and
#     has executed nothing, but whose cwd is already the worktree. That is the
#     04:50 instance on PR #2150: the tree was pruned while its runner sat in
#     the wait loop, so it started executing against paths that no longer
#     existed. Reading only the owner file would have missed it.
#
# So the oracle is the PROCESS TABLE, not the lock: any live process whose argv
# names run-shell-tests.sh or quiet-run.sh AND which is anchored to this
# worktree — by cwd, or by naming the worktree path in its own argv (a runner
# invoked by absolute path from elsewhere). Both are checked; either is enough.
#
# /proc is the only cwd oracle available here and it is Linux-only. Everywhere
# else this returns "no live run" and the existing prune path decides exactly as
# before — no worse than today, and the incident this closes is a Linux one.
# `ps` was considered and rejected: it reports argv but not cwd, so it cannot
# see the case above where the runner was launched with relative paths.
#
# Deliberately CONSERVATIVE in the same direction as worktree_in_use: a false
# positive leaves a merged tree for `/clean`, which costs nothing; a false
# negative is the 422-red artifact.
#
# Probe-then-act, not a lock — the SAME residual TOCTOU window worktree_in_use
# documents for itself, already known
# for this function too. A runner starting between this
# check and the `git worktree remove` below is not caught. That window is
# milliseconds, and it is a different event from the one this closes: every
# instance on 2026-09-05 had a runner that had been live for MINUTES or HOURS —
# in the #2150 case, queued on the suite lock — when the merge pruned under it.
# Closing the remainder needs a lock held across probe and remove, which is
# 2229's scope for both callers, not a second mechanism here.
SUITE_RUN_PID=""
SUITE_RUN_CMD=""
worktree_has_live_suite_run() {
    local path="$1"
    SUITE_RUN_PID=""
    SUITE_RUN_CMD=""
    [ -n "$path" ] || return 1
    [ -d /proc/self ] || return 1

    # argv is read ARGUMENT BY ARGUMENT, on its own NUL boundaries, rather than
    # flattened to a string and pattern-matched.
    # Placing the boundaries in that flattened form was error-prone — first the
    # trailing edge (a run inside
    # `…-prune-race-2` retained `…-prune-race`), then the leading edge
    # (`/backup<worktree>/scripts` retained the original) — which is the
    # signal that the string was the wrong instrument, not that the pattern
    # needed a fourth arm. Reading the delimiters the kernel already provides
    # makes every one of those cases a plain string comparison with nothing left
    # to bound. (`tr '\0' ' '` separates arguments, it does not concatenate
    # them.) The residual is real: an argument that CONTAINS a space is
    # indistinguishable from two arguments once flattened, and this removes that
    # too.
    local entry pid cwd arg cand argv0 runner matched argc
    for entry in /proc/[0-9]*; do
        # An unmatched glob leaves the literal pattern; the -r test below rejects
        # it. No nullglob (this is sourced into whatever shell the caller has,
        # and setting shell options here would leak).
        pid="${entry#/proc/}"
        # Never count ourselves or our own shell: merge-on-green does not run
        # suites, but a test harness driving it could carry either name in argv.
        [ "$pid" = "$$" ] && continue
        [ "$pid" = "$PPID" ] && continue
        [ -r "$entry/cmdline" ] || continue
        # Read BEFORE the argv walk, because a relative argument is only
        # meaningful against it (see the resolution inside the loop).
        # The loop is already gated on /proc/self, i.e. Linux, where readlink -f
        # is coreutils' own and always present. There is no BSD path to be
        # portable to: without /proc there is no cwd to read at all and the
        # function has already returned 1.
        # prim-ok: reads the /proc magic link's target as text, a deleted cwd included; canon_path would cd into it
        cwd=$(readlink -f "$entry/cwd" 2>/dev/null) || cwd=""  # gnu-ok: /proc-gated, Linux-only by construction
        # First pass: identify. Which runner name matched is ALL that is reported
        # below — the full argv would put a
        # stranger's command line, flags and tokens included, into an audit
        # message, and "which runner" is the only part an operator acts on; the
        # pid is printed alongside, so `ps -p <pid>` recovers the rest.
        runner=""; argv0=""; matched=0; argc=0
        while IFS= read -r -d '' arg; do
            [ "$argc" -eq 0 ] && argv0="$arg"
            argc=$((argc + 1))
            if [ -z "$runner" ]; then
                case "$arg" in
                    run-shell-tests.sh|*/run-shell-tests.sh) runner=run-shell-tests.sh ;;
                    quiet-run.sh|*/quiet-run.sh)             runner=quiet-run.sh ;;
                esac
            fi
        done < "$entry/cmdline"
        [ -n "$runner" ] || continue
        # Naming a runner is not RUNNING one:
        # `vim scripts/ci/run-shell-tests.sh` or a grep for it, opened inside the
        # worktree, carries the same token and would pin a merged tree open — and
        # someone editing that very file in that very worktree is exactly who
        # trips it. A real runner is always a shell executing a script, so argv[0]
        # has to be a shell or the runner itself. The launch wrappers the
        # overnight docs prescribe (`setsid nohup env … bash …/quiet-run.sh`) are
        # excluded by this and that is fine: the bash they exec is the process
        # whose cwd is in the tree, and it matches.
        case "$argv0" in
            bash|*/bash|sh|*/sh|run-shell-tests.sh|*/run-shell-tests.sh|quiet-run.sh|*/quiet-run.sh) ;;
            *) continue ;;
        esac
        if [ -n "$cwd" ]; then
            case "$cwd" in
                "$path"|"$path"/*)
                    SUITE_RUN_PID="$pid"; SUITE_RUN_CMD="$runner"; return 0 ;;
            esac
        fi
        # Second pass: resolve. Only a confirmed runner whose cwd did NOT match
        # gets here — typically none, at most a couple on a busy box — which is
        # what makes it affordable to CANONICALIZE each argument rather than
        # compare the raw string.
        #
        # Both rounds that found a false negative here found it in the gap
        # between "the string a caller typed" and "the directory it names".
        # A runner launched from OUTSIDE the tree naming it
        # relatively (`bash wt/scripts/ci/run-shell-tests.sh wt/scripts` from the
        # parent) is invisible to both the cwd check and a literal comparison,
        # while the scan root it walks is inside the worktree.
        # Prefixing the cwd is not enough either, because `..`, `.` and symlink
        # components still name the tree without spelling it. `readlink -m`
        # answers both — it canonicalizes without requiring the path to exist,
        # and $path is itself already the physical (cd + pwd) form, so the two
        # sides are comparable. A false negative is the one direction this
        # detector may not have; a fork per argument of an actual runner is a
        # cheap price for removing a whole class of them.
        while IFS= read -r -d '' arg; do
            case "$arg" in
                # gnu-ok: /proc-gated above, so this is Linux and coreutils
                # readlink is present; -m is what allows a not-yet-existing path.
                /*) cand=$(readlink -m "$arg" 2>/dev/null) || cand="" ;;
                *)  if [ -n "$cwd" ]; then
                        cand=$(readlink -m "$cwd/$arg" 2>/dev/null) || cand=""
                    else
                        cand=""
                    fi ;;
            esac
            # Quoted so a path containing glob metacharacters is compared
            # literally rather than matched as a pattern.
            case "$cand" in
                "") ;;
                "$path"|"$path"/*) matched=1; break ;;
            esac
        done < "$entry/cmdline"
        if [ "$matched" -eq 1 ]; then
            SUITE_RUN_PID="$pid"; SUITE_RUN_CMD="$runner"; return 0
        fi
    done
    return 1
}

PRUNE_RESULT="not-attempted"
PRUNE_BRANCH="kept"
# The one keep hint for an own-cwd-deferred worktree. Set by
# prune_merged_worktree, printed by the two MERGED paths as the last line of
# the run (stderr, like every other post-merge note).
PRUNE_KEEP_HINT=""
prune_merged_worktree() {
    local branch="$1" merged_sha="$2"
    PRUNE_RESULT="not-found"
    PRUNE_BRANCH="kept"
    PRUNE_KEEP_HINT=""
    [ -n "$branch" ] || { PRUNE_RESULT="no-head-branch"; return 0; }

    local common primary
    common=$(git rev-parse --git-common-dir 2>/dev/null) || { PRUNE_RESULT="no-repo"; return 0; }
    [ -n "$common" ] || { PRUNE_RESULT="no-repo"; return 0; }
    primary=$(cd "$(dirname "$common")" 2>/dev/null && pwd) || { PRUNE_RESULT="no-repo"; return 0; }

    # Find the worktree checked out on this PR's head branch. `locked` follows
    # `branch` inside a record, so buffer per record and decide on the blank
    # separator line.
    # -z: see the matching comment in clear_cr_marker_for_branch above
    # — a raw, unquoted path can contain the parser's own
    # delimiter, so read NUL-terminated fields instead of newline-terminated
    # lines.
    local line cur="" cur_br="" cur_lock=0 path="" locked=0
    while IFS= read -r -d '' line; do
        case "$line" in
            "worktree "*)          cur="${line#worktree }"; cur_br=""; cur_lock=0 ;;
            "branch refs/heads/"*) cur_br="${line#branch refs/heads/}" ;;
            "locked"*)             cur_lock=1 ;;
            "")
                if [ -n "$cur" ] && [ "$cur_br" = "$branch" ]; then
                    path="$cur"; locked="$cur_lock"
                fi
                cur=""; cur_br=""; cur_lock=0 ;;
        esac
    done < <(git -C "$primary" worktree list --porcelain -z 2>/dev/null; printf '\0')
    [ -n "$path" ] || return 0

    local path_norm
    path_norm=$(cd "$path" 2>/dev/null && pwd) || path_norm="$path"
    # Defensive: the primary checkout is never a prune candidate (it would be,
    # if a PR were ever opened from the branch the primary has checked out).
    if [ "$path_norm" = "$primary" ]; then PRUNE_RESULT="primary-skipped"; return 0; fi
    if [ "$locked" -eq 1 ]; then PRUNE_RESULT="locked-kept"; return 0; fi

    local tip
    tip=$(git -C "$primary" rev-parse --verify --quiet "refs/heads/$branch^{commit}" 2>/dev/null || true)
    if [ "$tip" != "$merged_sha" ]; then PRUNE_RESULT="tip-differs-kept"; return 0; fi

    # merge-on-green is normally invoked FROM the worktree it just merged.
    # Removing the caller's own cwd is not a prune, it is a broken shell: on
    # Windows the directory is locked by the parent process anyway (so the
    # remove would fail and be reported as dirty), and an armed chain's
    # remaining workers would run inside a deleted tree. Defer with the exact
    # follow-up instead.
    local here
    here=$(git rev-parse --show-toplevel 2>/dev/null || true)
    [ -n "$here" ] && here=$(cd "$here" 2>/dev/null && pwd)
    if [ -n "$here" ] && [ "$here" = "$path_norm" ]; then
        PRUNE_RESULT="own-cwd-deferred"
        PRUNE_KEEP_HINT="merge-on-green: KEPT worktree '$path_norm' — this merge ran from inside it, so it was not removed out from under the caller. Prune it from the primary checkout with: git -C '$primary' worktree remove '$path_norm' && git -C '$primary' branch -D '$branch'   (or just run: bash '$primary/scripts/clean.sh')"
        return 0
    fi

    # A live shell-suite run INSIDE the tree is its own refusal,
    # checked before the rename probe because that probe cannot see
    # this case at all: on POSIX a process's cwd blocks neither the rename nor
    # the rmdir, so the probe returns "free to remove" and the prune succeeds —
    # deleting every suite path out from under a running
    # `scripts/ci/run-shell-tests.sh`. Measured twice on 2026-09-05 (PRs #2133,
    # #2134): the runner kept going against vanished paths and rendered
    # PASS 6 / FAIL 422, of which 421 were rc=127. The runner posts its own
    # after-report, so a merged, green PR can acquire a permanent
    # 422-red record from a race that has nothing to do with its diff.
    if worktree_has_live_suite_run "$path_norm"; then
        PRUNE_RESULT="suite-running-kept"
        echo "merge-on-green: merged worktree '$path_norm' is running a shell-test suite ($SUITE_RUN_CMD, pid $SUITE_RUN_PID — 'ps -p $SUITE_RUN_PID' for its full command) — NOT pruned; the merge itself is unaffected. Run scripts/clean.sh once that run has finished." >&2
        return 0
    fi

    # In-use detection BEFORE the remove, because the remove is
    # NOT atomic. Measured on Windows (git-for-Windows deletes with POSIX
    # semantics, so open handles do NOT stop it): with a native process holding
    # a directory inside the tree, `git worktree remove` deletes the CONTENTS,
    # deregisters the admin entry, and only then fails the final rmdir — leaving
    # exactly the wreck (directory present, empty, no `.git`, no
    # `worktree list` row). The old code called that "left in place".
    if worktree_in_use "$path_norm"; then
        PRUNE_RESULT="$WORKTREE_INUSE_RESULT"
        echo "merge-on-green: merged worktree '$path_norm' could not be safely removed (likely in use by a live process) — skipped. $WORKTREE_INUSE_DETAIL Run scripts/clean.sh once nothing is running in it." >&2
        return 0
    fi

    if ! git -C "$primary" worktree remove "$path_norm" >/dev/null 2>&1; then
        # Never report a removal outcome without LOOKING. A refusal git makes up
        # front leaves the tree whole; a failure part-way through leaves a
        # gutted tree that still answers `git ls-files` with confident zeroes.
        if worktree_intact "$primary" "$path_norm"; then
            PRUNE_RESULT="dirty-kept"
            echo "merge-on-green: merged worktree '$path_norm' was not removed (uncommitted work or untracked files) — git refused the removal; the worktree is still registered with its .git link present. Run scripts/clean.sh once it is clean." >&2
        else
            PRUNE_RESULT="gutted"
            echo "merge-on-green: removal of merged worktree '$path_norm' FAILED PARTWAY — the tree may be GUTTED (its .git link and/or its 'git worktree list' entry is gone). Do NOT trust anything measured inside it: git commands there report an empty repo. Recover from the primary checkout, in order: 1) git -C '$primary' worktree prune  2) make sure '$path_norm' is empty or removed -- 'git worktree add' refuses a non-empty destination, and remnants can survive exactly this partial-remove case  3) git -C '$primary' worktree add '$path_norm' '$branch'" >&2
        fi
        return 0
    fi
    PRUNE_RESULT="removed"
    # `-d` refuses a squash-merged branch ("not fully merged"), which is every
    # branch here — so fall back to `-D`, which the tip == merged-sha check
    # above has already proven lossless: the tip is byte-for-byte the commit
    # GitHub merged. This mirrors clean-garden.sh's own post-remove branch -D.
    if git -C "$primary" branch -d "$branch" >/dev/null 2>&1 \
       || git -C "$primary" branch -D "$branch" >/dev/null 2>&1; then
        PRUNE_BRANCH="deleted"
    fi
    return 0
}

# AFTER-REPORT PENDING MARKER — a merge lands well before the
# covering scoped suite's SUMMARY necessarily reaches the PR as a comment (the
# suite can still be running, or a closed parent session never got to post
# it — the incident this ticket exists to structurally
# catch). scripts/chief/base-status.sh's live gh query is the authoritative
# PENDING/RED detector; this is a durable LOCAL trace of the same gap at
# merge time, same marker-dir shape as the cr-pending marker above, so a
# chief tick has a fallback even if this doesn't stay abreast of every
# gh-side comment race. Best-effort — the exit code never depends on it — and
# recorded on the MERGED audit line as `after-report=<result>`.
AFTER_REPORT_RESULT="not-attempted"
record_after_report_pending_marker() {
    local branch="$1" pr="$2" pr_sha="$3"
    AFTER_REPORT_RESULT="not-attempted"
    [ -n "$branch" ] || { AFTER_REPORT_RESULT="no-head-branch"; return 0; }

    local common
    common=$(git rev-parse --git-common-dir 2>/dev/null) || { AFTER_REPORT_RESULT="no-repo"; return 0; }
    [ -n "$common" ] || { AFTER_REPORT_RESULT="no-repo"; return 0; }

    # Same detection as base-status.sh: the runner's literal '== Summary =='
    # + 'PASS:' block, never prose that merely mentions test results — AND
    # bound to the certified merge SHA: without the head check, a stale report from an EARLIER
    # revision of this PR would clear the local pending marker for the sha
    # that actually merged, same staleness class base-status.sh's own
    # head-binding closes.
    # `gh --jq` takes exactly one argument (the jq program) — it has no
    # --arg passthrough the way the real jq binary does, so the SHA is
    # bound via a SEPARATE `jq --arg` pass over the raw JSON (`gh`'s own
    # --jq flag would parse a literal `--arg` as the jq program itself).
    # Bounded (GH_TIMEOUT_SECS, default 30s) so a GitHub network stall can't
    # hang the audit-marker path indefinitely;
    # skipped when `timeout` isn't on PATH rather than failing the query
    # outright.
    local _gh_view_cmd=("$GH_READ_BIN" pr view "$pr" --repo "$nwo" --comments --json comments)
    command -v timeout >/dev/null 2>&1 && _gh_view_cmd=(timeout "${GH_TIMEOUT_SECS:-30}" "${_gh_view_cmd[@]}")
    local n_summaries=""
    n_summaries=$("${_gh_view_cmd[@]}" 2>/dev/null \
        | jq -r --arg sha "$pr_sha" \
            '[.comments[]?.body | select(contains("== Summary ==") and test("PASS:") and contains("head: " + $sha))] | length' \
            2>/dev/null)
    case "$n_summaries" in
        [1-9]*)
            rm -f "$common/after-report-pending/$branch" 2>/dev/null
            AFTER_REPORT_RESULT="posted"
            return 0
            ;;
    esac

    # mkdir the branch's OWN parent dir (not just after-report-pending/
    # itself) — a slash-bearing branch name like feat/foo needs
    # after-report-pending/feat/ to exist first, same as cr-pending's own
    # marker write (check-cr-before-push.sh).
    mkdir -p "$(dirname "$common/after-report-pending/$branch")" 2>/dev/null
    if printf 'pr=%s sha=%s\n' "$pr" "$pr_sha" >"$common/after-report-pending/$branch" 2>/dev/null; then
        AFTER_REPORT_RESULT="pending"
    else
        AFTER_REPORT_RESULT="pending-unrecorded"
    fi
    return 0
}

# CR THREAD RECORDER — after a CONFIRMED merge every CodeRabbit thread on the PR
# gets its CR-ledger row (cr-thread-recorder.sh: resolved after a fix = fixed,
# resolved without one = disproved, open at merge = unaddressed). Best-effort —
# the exit code never depends on it — and recorded on the MERGED audit line as
# `cr-threads=<result>`; a failed run is re-run by hand with the same PR number.
# It runs inside the gate, so it is bounded (60 s, -k 10; MOG_CR_THREADS_SECS can
# only shorten that) and never sleeps (CR_RECORDER_MAX_WAIT=0): a timeout reads
# as `failed`, and with no timeout binary it is not run (`no-timeout`). The
# caller's gh seam, ledger and wait settings are dropped (`env -u`); the ledger
# is the anchor's, never the caller's cwd repo.
CR_THREADS_RESULT="not-attempted"
# _mog_shorten_secs <value> <bound> — the seconds a gate time bound runs for: <value> when it is 1 to 99 with no leading
# zero and below <bound>, else <bound>. A zero in any spelling (00 turns `timeout` off) and a value too long to compare
# are ignored, so a knob can only shorten a bound.
_mog_shorten_secs() {
    case "$1" in ""|*[!0-9]*|0*|???*) echo "$2"; return 0 ;; esac
    if [ "$1" -lt "$2" ]; then echo "$1"; else echo "$2"; fi
}
record_cr_threads() {
    local pr="$1" rec_to="" rec_secs="" rec_gcd=""
    CR_THREADS_RESULT="not-attempted"
    [ -f "$himmel_repo/scripts/cr/cr-thread-recorder.sh" ] || { CR_THREADS_RESULT="no-recorder"; return 0; }
    rec_secs=$(_mog_shorten_secs "${MOG_CR_THREADS_SECS:-}" 60)
    if command -v timeout >/dev/null 2>&1; then rec_to="timeout -k 10 $rec_secs"
    elif command -v gtimeout >/dev/null 2>&1; then rec_to="gtimeout -k 10 $rec_secs"
    else CR_THREADS_RESULT="no-timeout"; return 0; fi
    rec_gcd=$(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE \
        git -C "$himmel_repo" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || { CR_THREADS_RESULT="no-ledger"; return 0; }
    if env -u GH_CMD -u CR_RECORDER_SLEEP_CMD -u CR_RECORDER_GH_TOKENS -u CR_RECORDER_FLOOR \
            -u CR_RECORDER_LIST_CAP -u CR_RECORDER_REPO -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE \
            CR_LEDGER="$rec_gcd/cr-critic-scores.jsonl" CR_RECORDER_MAX_WAIT=0 \
            ${rec_to:+$rec_to} bash "$himmel_repo/scripts/cr/cr-thread-recorder.sh" "$pr" --repo "$nwo" >/dev/null 2>&1; then
        CR_THREADS_RESULT="ok"
    else
        CR_THREADS_RESULT="failed"
    fi
    return 0
}

# BUG-ORIGIN LEDGER ROW — after a CONFIRMED merge the merged PR is ingested into the bug-origin ledger, so the
# row of a fix PR carrying a `bug-origin:` line lands without anyone running ingest. The snapshot is one `gh pr view` of this
# PR (no Jira call); the ledger root is whatever bug-origin-report.py resolves as the shell tooling does (judge_accuracy.ledger_dir),
# never HANDOVER_DIR read here. The reporter runs from the anchor, never the branch's copy. Best-effort — the exit code never
# depends on it — and recorded on the MERGED audit line as `bug-origin=<result>`: wrote | kept (a row already existed) | none
# (no line to write) | unparsed (a line the reporter could not read, with a WARN) | failed (with a WARN) | no-report | no-python
# | no-timeout. Bounded (30 s for gh, 60 s for the ingest; MOG_BUG_ORIGIN_SECS, 1 to 99 with no leading zero, can only shorten both; any other value is ignored); with no timeout binary it is not run. A missed row is re-run by hand: bug-origin-report.py ingest --prs <gh pr list json>.
BUG_ORIGIN_RESULT="not-attempted"
record_bug_origin() {
    local pr="$1" report="$himmel_repo/scripts/eval/bug-origin/bug-origin-report.py" bo_to_gh="" bo_to_ing="" snap="" view="" out="" rc=0
    local bo_gh_secs=30 bo_ing_secs=60 bo_cap="${MOG_BUG_ORIGIN_SECS:-}"
    BUG_ORIGIN_RESULT="not-attempted"
    [ -f "$report" ] || { BUG_ORIGIN_RESULT="no-report"; return 0; }
    command -v python3 >/dev/null 2>&1 || { BUG_ORIGIN_RESULT="no-python"; return 0; }
    bo_gh_secs=$(_mog_shorten_secs "$bo_cap" "$bo_gh_secs")
    bo_ing_secs=$(_mog_shorten_secs "$bo_cap" "$bo_ing_secs")
    if command -v timeout >/dev/null 2>&1; then bo_to_gh="timeout -k 5 $bo_gh_secs"; bo_to_ing="timeout -k 10 $bo_ing_secs"
    elif command -v gtimeout >/dev/null 2>&1; then bo_to_gh="gtimeout -k 5 $bo_gh_secs"; bo_to_ing="gtimeout -k 10 $bo_ing_secs"
    else BUG_ORIGIN_RESULT="no-timeout"; return 0; fi
    BUG_ORIGIN_RESULT="failed"
    snap=$(mktemp "${TMPDIR:-/tmp}/mog-bug-origin.XXXXXX") || {
        echo "merge-on-green: WARN bug-origin ingest of PR #$pr skipped: no scratch file; the row is not written" >&2; return 0; }
    if view=$($bo_to_gh "$GH_READ_BIN" pr view "$pr" --repo "$nwo" --json number,title,body,mergedAt,headRefName,headRefOid,mergeCommit); then
        printf '[%s]\n' "$view" > "$snap"
        out=$($bo_to_ing python3 -I "$report" ingest --prs "$snap" 2>&1) || rc=$?
    else
        rc=$?; out="gh pr view could not read the merged PR"
    fi
    rm -f "$snap"
    if [ "$rc" -ne 0 ]; then
        echo "merge-on-green: WARN bug-origin ingest of PR #$pr failed (rc=$rc); the row is not written, run bug-origin-report.py ingest by hand: ${out//$'\n'/ }" >&2
        return 0
    fi
    case "$out" in
        *"unparsed: #"*)
            BUG_ORIGIN_RESULT="unparsed"
            echo "merge-on-green: WARN bug-origin line of PR #$pr could not be read, so no row is written; fix the line and run bug-origin-report.py ingest by hand: ${out//$'\n'/ }" >&2 ;;
        *"ingest: wrote 0, kept 0"*) BUG_ORIGIN_RESULT="none" ;;
        *"ingest: wrote 0,"*) BUG_ORIGIN_RESULT="kept" ;;
        *"ingest: wrote "*) BUG_ORIGIN_RESULT="wrote" ;;
        *) echo "merge-on-green: WARN bug-origin ingest of PR #$pr printed no result: ${out//$'\n'/ }" >&2 ;;
    esac
    return 0
}

CONFLICTS_RESULT="not-attempted"
CONFLICTS_DETAIL=""
CONFLICTS_KEY=""
_record_conflicts_run() {
    local pr="$1" script="$himmel_repo/scripts/eval/conflicts/conflicts.py" cf_to_gh="" cf_to_rec="" snap="" view="" out="" rc=0 gcd=""
    local cf_gh_secs=30 cf_rec_secs=60 cf_cap="${MOG_CONFLICTS_SECS:-}"
    CONFLICTS_RESULT="not-attempted"; CONFLICTS_DETAIL=""; CONFLICTS_KEY=""
    [ -f "$script" ] || { CONFLICTS_RESULT="no-recorder"; return 0; }
    command -v python3 >/dev/null 2>&1 || { CONFLICTS_RESULT="no-python"; return 0; }
    cf_gh_secs=$(_mog_shorten_secs "$cf_cap" "$cf_gh_secs")
    cf_rec_secs=$(_mog_shorten_secs "$cf_cap" "$cf_rec_secs")
    if command -v timeout >/dev/null 2>&1; then cf_to_gh="timeout -k 5 $cf_gh_secs"; cf_to_rec="timeout -k 10 $cf_rec_secs"
    elif command -v gtimeout >/dev/null 2>&1; then cf_to_gh="gtimeout -k 5 $cf_gh_secs"; cf_to_rec="gtimeout -k 10 $cf_rec_secs"
    else CONFLICTS_RESULT="no-timeout"; return 0; fi
    CONFLICTS_RESULT="failed"
    gcd=$(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE \
        git -C "$himmel_repo" rev-parse --path-format=absolute --git-common-dir 2>&1) || {
        echo "merge-on-green: WARN conflicts record of PR #$pr skipped: the anchor has no git dir; run conflicts.py backfill by hand" >&2; return 0; }
    gcd=${gcd##*$'\n'}
    snap=$(mktemp "${TMPDIR:-/tmp}/mog-conflicts.XXXXXX") || {
        echo "merge-on-green: WARN conflicts record of PR #$pr skipped: no scratch file; run conflicts.py backfill by hand" >&2; return 0; }
    if view=$($cf_to_gh "$GH_READ_BIN" pr view "$pr" --repo "$nwo" --json number,title,body,mergedAt,mergeCommit,headRefOid,isCrossRepository); then
        printf '%s\n' "$view" > "$snap"
        out=$(env -u HANDOVER_DIR -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE \
            ${cf_to_rec:+$cf_to_rec} python3 -I "$script" record --snapshot "$snap" --repo-dir "$gcd" --base-ref "origin/$default_branch" 2>&1) || rc=$?
        CONFLICTS_KEY=$(printf '%s' "$view" | jq -r '.title // ""' | sed -nE 's/.*\[([A-Z][A-Z0-9]*-[0-9]+)\].*/\1/p' | head -n 1)
    else
        rc=$?; out="gh pr view could not read the merged PR"
    fi
    rm -f "$snap"
    if [ "$rc" -ne 0 ]; then
        echo "merge-on-green: WARN conflicts record of PR #$pr failed (rc=$rc); the row is not written, run conflicts.py backfill by hand: ${out//$'\n'/ }" >&2
        return 0
    fi
    out=$(printf '%s\n' "$out" | tail -n 1)
    case "$out" in
        wrote:[0-9]*" "*) CONFLICTS_RESULT="${out%% *}"; CONFLICTS_DETAIL="${out#* }" ;;
        none|kept|unknown) CONFLICTS_RESULT="$out" ;;
        *) echo "merge-on-green: WARN conflicts record of PR #$pr printed no result: ${out//$'\n'/ }" >&2 ;;
    esac
    return 0
}
record_conflicts() {
    local pr="$1" bullet="" detail=""
    _record_conflicts_run "$pr"
    case "$CONFLICTS_RESULT" in
        wrote:*) detail="${CONFLICTS_DETAIL//[[:cntrl:]]/ }"
                 bullet="conflicts recorded for PR #$pr${CONFLICTS_KEY:+ ($CONFLICTS_KEY)}: ${detail:0:600}; ledger conflicts/$pr.jsonl" ;;
        none|kept) return 0 ;;
        *) bullet="conflicts not recorded for PR #$pr${CONFLICTS_KEY:+ ($CONFLICTS_KEY)}: $CONFLICTS_RESULT; the backfill can rebuild it" ;;
    esac
    if [ -n "${HIMMEL_CONSOLE_DOC:-}" ] && [ -x "$_csg_dir/chief-kit/append-results.sh" ]; then
        bash "$_csg_dir/chief-kit/append-results.sh" "$HIMMEL_CONSOLE_DOC" "$bullet" >/dev/null 2>&1 || true
    fi
    return 0
}

# Best-effort Jira auto-transition on merge — structural fix for
# backlog drift (a ticket left open after its work landed), rather than
# relying on the periodic reconciler to catch it later. Never fails the
# merge: every step degrades to a skip/failed result recorded on the audit
# line, not a non-zero return from this function. Reads the ticket key from
# the PR title's `[PROJ-N]` tag (conventional-commit convention enforced by
# check-commit-msg) and the target status from reconcile-config.json, so
# this and `reconcile-backlog.mjs` share one source of truth for "what
# status does a closed ticket move to" per project.
_jira_fold_request() {
    local repo_root="$1" key="$2" jcur="$3" pr_num="$4" pr_sha="$5" what="$6" out rc=0 req decls rel cur
    decls=$(cd "$repo_root" && node scripts/jira/dist/index.js release for-project "${key%%-*}" --json 2>/dev/null) || rc=$?  # swallow-ok: rc is read below
    if [ "$rc" -ne 0 ]; then
        echo "merge-on-green: WARN $key closed unplaced ($what); the declared release of ${key%%-*} could not be read (rc=$rc), so no Done-fold request was filed" >&2
        JIRA_AUTO_TRANSITION_RESULT="$JIRA_AUTO_TRANSITION_RESULT fold-request=failed"
        return 0
    fi
    rel=$(printf '%s' "$decls" | jq -r 'if type == "array" and length == 1 then (.[0].release // "") else "" end' 2>/dev/null) || rel=""  # swallow-ok: unparsed output reads as no release
    cur=$(printf '%s' "$decls" | jq -r 'if type == "array" and length == 1 then (.[0].current // "") else "" end' 2>/dev/null) || cur=""  # swallow-ok: unparsed output reads as no current
    if [ -z "$rel" ] || [ -z "$cur" ]; then
        echo "merge-on-green: WARN $key closed unplaced ($what); no single declared release names ${key%%-*} (Jira current ${jcur:-none}): place it by hand" >&2
        JIRA_AUTO_TRANSITION_RESULT="$JIRA_AUTO_TRANSITION_RESULT fold-request=none"
        return 0
    fi
    out=$(cd "$repo_root" && node scripts/jira/dist/index.js release request "$rel" --verb INTAKE --key "$key" --to "$cur" \
        --why "merged in PR #$pr_num @ ${pr_sha:0:12}: Done folds into $cur, the merge could not place it" \
        --evidence "{\"pr\":$pr_num,\"sha\":\"$pr_sha\"}" 2>&1) || rc=$?
    req=$(printf '%s\n' "$out" | sed -n 's/^REQ //p' | head -n 1)
    if [ "$rc" -eq 0 ] && [ -n "$req" ]; then
        echo "merge-on-green: WARN $key closed unplaced ($what); Done-fold request $req filed into $cur" >&2
        JIRA_AUTO_TRANSITION_RESULT="$JIRA_AUTO_TRANSITION_RESULT fold-request=$req"
    else
        echo "merge-on-green: WARN $key closed unplaced ($what); the Done-fold request into $cur was NOT filed (rc=$rc): ${out//$'\n'/ }" >&2
        JIRA_AUTO_TRANSITION_RESULT="$JIRA_AUTO_TRANSITION_RESULT fold-request=failed"
    fi
}

# _jira_intake_to_current <repo_root> <key> <issue json> <pr> <sha> — a merged ticket held in an unreleased version
# later than the current one (earliest unreleased by date, archived never) gets an INTAKE request into the current
# version, so worked tickets fold in without a hand edit. The CLI answers a key already queued with its open request,
# so one key holds at most one. The outcome rides the audit line as intake=. Best-effort, never fails the merge.
_jira_intake_to_current() {
    local repo_root="$1" key="$2" json="$3" pr_num="$4" pr_sha="$5" versions_out pick cur from out rc=0 req
    versions_out=$(cd "$repo_root" && node scripts/jira/dist/index.js versions --project "${key%%-*}" 2>/dev/null) || return 0  # swallow-ok: an unread version list files no request
    pick=$(printf '%s' "$json" | node -e '
        try {
            const d = JSON.parse(require("fs").readFileSync(0, "utf8"));
            const have = ((d.fields && d.fields.fixVersions) || []).map(v => v.name);
            const vs = process.argv[1].split("\n").filter(Boolean).map(l => l.split("\t"));
            const live = vs.filter(v => v[1] === "false" && v[3] !== "true");
            const open = new Set(live.map(v => v[0]));
            const dated = live.filter(v => v[2]).sort((a, b) => a[2] < b[2] ? -1 : a[2] > b[2] ? 1 : 0);
            const cur = dated.length ? dated[0][0] : live.length ? live[0][0] : "";
            const later = have.find(n => open.has(n) && n !== cur);
            if (cur && later && !have.includes(cur)) process.stdout.write(cur + "\t" + later);
        } catch {}
    ' "$versions_out" 2>/dev/null)
    [ -n "$pick" ] || return 0
    cur=${pick%%$'\t'*} from=${pick#*$'\t'}
    out=$(cd "$repo_root" && node scripts/jira/dist/index.js release request "$cur" --verb INTAKE --key "$key" --from "$from" --to "$cur" \
        --why "merged in PR #$pr_num @ ${pr_sha:0:12}: the ticket is worked, so it folds from $from into the current $cur" \
        --evidence "{\"pr\":$pr_num,\"sha\":\"$pr_sha\"}" 2>&1) || rc=$?
    req=$(printf '%s\n' "$out" | sed -n 's/^REQ //p' | head -n 1)
    if [ "$rc" -eq 0 ] && [ -n "$req" ]; then
        JIRA_AUTO_TRANSITION_RESULT="$JIRA_AUTO_TRANSITION_RESULT intake=$req"
    else
        echo "merge-on-green: WARN $key sits in $from, later than the current $cur; the INTAKE request was NOT filed (rc=$rc): ${out//$'\n'/ }" >&2
        JIRA_AUTO_TRANSITION_RESULT="$JIRA_AUTO_TRANSITION_RESULT intake=failed"
    fi
}

BUCKET_RESULT="not-asked"
OWE_RESULT="none"
_bucket_line() {
    local repo_root="$1" key="$2" title="$3" pr="$4" sha="$5"
    local bk_to="" bk_out="" bk_line="" bk_rc=0 bk_verdict="" bk_version="?" bk_cur="?" bk_open="?" bk_text="" bk_re bk_timed_out bk_why
    BUCKET_RESULT="unread"
    if command -v timeout >/dev/null 2>&1; then bk_to="timeout -k 10 $(_mog_shorten_secs "${MERGE_BUCKET_TIMEOUT_SECS:-}" 30)"
    elif command -v gtimeout >/dev/null 2>&1; then bk_to="gtimeout -k 10 $(_mog_shorten_secs "${MERGE_BUCKET_TIMEOUT_SECS:-}" 30)"; fi
    if [ -n "$bk_to" ]; then
        bk_out=$(cd "$repo_root" && $bk_to node "$repo_root/scripts/jira/dist/index.js" release bucket-check \
            --mirror "$HOME/.himmel/state/jira-mirror/${key%%-*}" "$key" 2>/dev/null) || bk_rc=$?
    fi
    bk_timed_out=0
    case "$bk_rc" in 124|137) bk_timed_out=1 ;; esac
    [ "$bk_timed_out" -eq 0 ] || bk_out=""
    bk_line=$(printf '%s\n' "$bk_out" | grep -m 1 -E "^(IN|NONE|APPROVED|OUTSIDE|DONE|FAILED) $key( |\$)") || bk_line=""
    bk_verdict=${bk_line%% *}
    case "$bk_verdict" in
        IN|NONE|APPROVED|OUTSIDE|DONE) BUCKET_RESULT="$bk_verdict" ;;
    esac
    if [ "$BUCKET_RESULT" = unread ]; then
        if [ -z "$bk_to" ]; then bk_why="no timeout or gtimeout binary is on PATH, so it was not run"; else bk_why="bucket-check gave no usable answer"; fi
        echo "merge-on-green: WARN $key was not checked against the bucket ($bk_why). Not stopped." >&2
        declare -F status_event >/dev/null && status_event event=bucket-leak key="$key" pr="$pr" head="$sha" verdict=unread
        return 0
    fi
    case "$BUCKET_RESULT" in
        OUTSIDE)
            bk_re="^OUTSIDE $key ([^ ]+) current=([^ ]+) open=([^ ]+)"
            if [[ "$bk_line" =~ $bk_re ]]; then bk_version=${BASH_REMATCH[1]} bk_cur=${BASH_REMATCH[2]} bk_open=${BASH_REMATCH[3]}; fi
            echo "merge-on-green: LEAK $key merged outside the bucket: in $bk_version, current $bk_cur, $bk_open open (PR #$pr). Not stopped." >&2
            [ "$bk_version" != none ] || bk_version="no version"
            bk_text="Bucket leak, not stopped: PR #$pr merged. $title. It sits in $bk_version; current is $bk_cur, $bk_open open."
            ;;
        DONE)
            echo "merge-on-green: LEAK $key merged on a ticket already Done (PR #$pr). Not stopped." >&2
            bk_text="Bucket leak, not stopped: PR #$pr merged on a ticket already Done. $title."
            ;;
        *) return 0 ;;
    esac
    declare -F status_event >/dev/null && status_event event=bucket-leak key="$key" pr="$pr" head="$sha" verdict="$BUCKET_RESULT"
    if declare -F _mba_route_chief >/dev/null; then _mba_route_chief "${nwo:-}" "$pr" "${HIMMEL_CONSOLE_NAME:-}" "$bk_text" || true; fi
    return 0
}

_jira_close_on_merge() {
    local nwo="$1" pr_num="$2" pr_sha="$3"
    JIRA_AUTO_TRANSITION_RESULT="not-attempted"

    local title
    title=$("$GH_READ_BIN" pr view "$pr_num" --repo "$nwo" --json title -q .title 2>/dev/null) \
        || { JIRA_AUTO_TRANSITION_RESULT="skip=no-title"; return 0; }

    local key=""
    if declare -F ticket_key_from_title >/dev/null; then
        key=$(ticket_key_from_title "$title") || key=""
    fi
    [ -n "$key" ] || { JIRA_AUTO_TRANSITION_RESULT="skip=no-ticket-tag"; return 0; }
    _MERGE_KEY="$key"

    local common repo_root
    common=$(git rev-parse --git-common-dir 2>/dev/null) \
        || { JIRA_AUTO_TRANSITION_RESULT="skip=no-repo-root key=$key"; return 0; }
    repo_root=$(cd "$(dirname "$common")" 2>/dev/null && pwd) \
        || { JIRA_AUTO_TRANSITION_RESULT="skip=no-repo-root key=$key"; return 0; }
    [ -f "$repo_root/scripts/jira/dist/index.js" ] \
        || { JIRA_AUTO_TRANSITION_RESULT="skip=no-jira-cli-build key=$key"; return 0; }

    _bucket_line "$repo_root" "$key" "$title" "$pr_num" "$pr_sha"

    local project="${key%-*}"
    local config_path="$repo_root/scripts/jira/reconcile-config.json"
    [ -f "$config_path" ] || { JIRA_AUTO_TRANSITION_RESULT="skip=no-config key=$key"; return 0; }
    local target_status
    target_status=$(node -e '
        try {
            const c = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
            const t = c[process.argv[2]] && c[process.argv[2]].targetStatus;
            if (t) process.stdout.write(t);
        } catch {}
    ' "$config_path" "$project" 2>/dev/null)
    [ -n "$target_status" ] || { JIRA_AUTO_TRANSITION_RESULT="skip=no-project-config key=$key project=$project"; return 0; }

    # Never touch an Epic (standing project invariant — reconcile-lib.mjs's
    # own classifyTicket enforces this for the batch reconciler; this
    # merge-time hook has no classifyTicket call in its path, so it must
    # check independently). A Story IS transitioned: a merged PR
    # that completes one must close it, and --jira-transition is already the
    # operator's per-merge opt-in. Fails safe: an unreadable/undetermined type
    # skips the transition rather than risking one on an Epic.
    local issue_type_json issue_type
    issue_type_json=$(cd "$repo_root" && node scripts/jira/dist/index.js get "$key" --json 2>/dev/null)
    issue_type=$(printf '%s' "$issue_type_json" | node -e '
        try {
            const d = JSON.parse(require("fs").readFileSync(0, "utf8"));
            const t = d.fields && d.fields.issuetype && d.fields.issuetype.name;
            if (t) process.stdout.write(t);
        } catch {}
    ' 2>/dev/null)
    case "$issue_type" in
        Epic) JIRA_AUTO_TRANSITION_RESULT="skip=never-touch-type key=$key type=$issue_type"; return 0 ;;
        "") JIRA_AUTO_TRANSITION_RESULT="skip=cannot-verify-type key=$key"; return 0 ;;
    esac

    # Opt-in per merge, not a heuristic (see the file header).
    # Without the opt-in the ticket's status is left alone, so a sliced
    # ticket is never closed by a merge that did not ask for it.
    # The brief's `Completes ticket` line binds the merge: a worker cannot widen what the
    # chief scoped. The doc is read only when the caller names it; it never adds a transition.
    local opt_in="$JIRA_TRANSITION_OPT_IN" brief_completes=""
    if [ -n "$WORKER_SESSION_DOC" ]; then
        if [ -r "$WORKER_SESSION_DOC" ]; then
            # Only the chief's region above `## Results` binds, and any `no` there wins (sort puts
            # `no` first): a worker appending its own line below Results cannot widen what the chief scoped.
            brief_completes=$(sed -nE '/^## Results/q; s/^> \*\*Completes ticket:\*\* (yes|no)[[:space:]]*$/\1/p' "$WORKER_SESSION_DOC" | sort | head -n 1)
        else
            echo "merge-on-green: cannot read worker doc '$WORKER_SESSION_DOC'; the brief's completes-ticket line is not applied" >&2
        fi
    fi
    if [ "$brief_completes" = "no" ] && _truthy "$opt_in"; then
        echo "merge-on-green: brief says completes-ticket: no; --jira-transition ignored" >&2
        opt_in=0
    elif [ "$brief_completes" = "yes" ] && ! _truthy "$opt_in"; then
        echo "merge-on-green: brief expects the ticket to close (completes-ticket: yes) but --jira-transition is missing; taking the partial path" >&2
    fi
    if _truthy "$opt_in"; then _MERGE_CONTRACT=yes; else _MERGE_CONTRACT=no; fi

    if ! _truthy "$opt_in"; then
        JIRA_AUTO_TRANSITION_RESULT="skip=partial key=$key status-unchanged"
        _jira_intake_to_current "$repo_root" "$key" "$issue_type_json" "$pr_num" "$pr_sha"
        # A bare merge leaves the ticket open: say so, so a sliced ticket's next
        # slice is dispatched instead of sitting orphaned.
        local partial="PARTIAL $key: next slice not dispatched"
        echo "merge-on-green: $partial" >&2
        if [ -n "${HIMMEL_CONSOLE_DOC:-}" ] && [ -x "$_csg_dir/chief-kit/append-results.sh" ]; then
            bash "$_csg_dir/chief-kit/append-results.sh" "$HIMMEL_CONSOLE_DOC" "$partial" >/dev/null 2>&1 || true
        fi
        # The ticket keeps whatever status it has; the PR body's `Remaining:` line
        # is posted as a comment so the next slice is findable.
        local remaining todo
        # The shared reader's text: the Remaining: line(s) and the deferred lines under ## Ticket coverage.
        local pr_body
        # swallow-ok: the merge already landed; an unreadable body makes the breadcrumb say "not recorded", it decides nothing
        pr_body=$("$GH_READ_BIN" pr view "$pr_num" --repo "$nwo" --json body -q .body 2>/dev/null)
        # swallow-ok: the merge already landed; a reader that fails makes the breadcrumb say "not recorded", it decides nothing
        remaining=$(_pr_remainder_answer "$key" "$pr_body" | awk -F'\t' 'NF > 1 { print "Remaining: " $NF }') || remaining=""
        [ -n "$remaining" ] || remaining="Remaining: not recorded in the PR body, see PR #$pr_num."
        todo=$(_jira_breadcrumb "$repo_root" "$key" "$issue_type_json" \
            "PR #$pr_num ($nwo) merged @ $pr_sha as a partial merge; the ticket is not complete.
$remaining")
        JIRA_AUTO_TRANSITION_RESULT="$JIRA_AUTO_TRANSITION_RESULT comment=$todo"
        return 0
    fi

    # The Done write holds the per-key lock the status funnel takes, so a
    # status event in flight cannot land after it and pull the ticket back.
    if declare -F ts_state_dir >/dev/null && command -v flock >/dev/null 2>&1; then
        local lockdir
        lockdir="$(ts_state_dir)/status-locks"
        mkdir -p "$lockdir" 2>/dev/null
        if exec 8>>"$lockdir/$key"; then
            # the per-key status lock, shared with the funnel
            flock -w "${TICKET_STATUS_LOCK_WAIT:-10}" 8 || { JIRA_AUTO_TRANSITION_RESULT="deferred stage=lock key=$key"; return 0; }  # prim-ok: the funnel holds this same flock
        fi
    fi

    local comment_tmp comment_rc=0
    comment_tmp=$(mktemp "${TMPDIR:-/tmp}/merge-on-green-jira-comment.XXXXXX") || { JIRA_AUTO_TRANSITION_RESULT="skip=no-tmpfile key=$key"; return 0; }
    printf 'PR #%s (%s) merged @ %s. scripts/handover/merge-on-green.sh is attempting to auto-transition this ticket to '"'"'%s'"'"'.\n' \
        "$pr_num" "$nwo" "$pr_sha" "$target_status" >"$comment_tmp"
    ( cd "$repo_root" && node scripts/jira/dist/index.js comment "$key" --comment-file "$comment_tmp" ) \
        >/dev/null 2>&1 || comment_rc=$?
    rm -f "$comment_tmp"
    # A failed comment means no evidence breadcrumb would exist on the
    # ticket — skip the transition rather than close it silently.
    [ "$comment_rc" -eq 0 ] || { JIRA_AUTO_TRANSITION_RESULT="skip=comment-failed key=$key rc=$comment_rc"; return 0; }

    local transition_out transition_rc=0
    transition_out=$(cd "$repo_root" && node scripts/jira/dist/index.js transition "$key" "$target_status" 2>&1) \
        || transition_rc=$?
    # Exit 3: the ticket closed, but the transition would not stamp a frozen version it was deferred out of.
    if [ "$transition_rc" -eq 0 ] || [ "$transition_rc" -eq 3 ]; then
        JIRA_AUTO_TRANSITION_RESULT="ok key=$key status=$target_status"
        # A closed ticket holds no future version: move it to the
        # current one (earliest unreleased by release date) when it sits in a
        # later unreleased version, and a ticket with no version gets the
        # current one. Best-effort, like the transition itself.
        # An archived version is never current: `versions` prints archived as column 4.
        local versions_out fold_to fold_json="$issue_type_json" fresh_json
        # The transition may have stamped the current version itself, so the fold reads the ticket after it.
        if [ "$transition_rc" -eq 0 ]; then
            fresh_json=$(cd "$repo_root" && node scripts/jira/dist/index.js get "$key" --json 2>/dev/null) || fresh_json=""  # swallow-ok: an unread ticket keeps the pre-transition copy
            [ -n "$fresh_json" ] && fold_json=$fresh_json
        fi
        versions_out=$(cd "$repo_root" && node scripts/jira/dist/index.js versions --project "${key%%-*}" 2>/dev/null)
        fold_to=$(printf '%s' "$fold_json" | node -e '
            try {
                const d = JSON.parse(require("fs").readFileSync(0, "utf8"));
                const have = ((d.fields && d.fields.fixVersions) || []).map(v => v.name);
                const vs = process.argv[1].split("\n").filter(Boolean).map(l => l.split("\t"));
                const open = new Set(vs.filter(v => v[1] === "false").map(v => v[0]));
                const live = vs.filter(v => v[1] === "false" && v[3] !== "true");
                const dated = live.filter(v => v[2]).sort((a, b) => a[2] < b[2] ? -1 : a[2] > b[2] ? 1 : 0);
                const cur = dated.length ? dated[0][0] : live.length ? live[0][0] : "";
                const known = d.fields && Array.isArray(d.fields.fixVersions);
                if (cur && known && (!have.length || have.some(n => open.has(n) && n !== cur))) {
                    const keep = have.filter(n => !open.has(n));
                    process.stdout.write([cur].concat(keep).join("\n"));
                }
            } catch {}
        ' "$versions_out" 2>/dev/null)
        if [ "$transition_rc" -eq 3 ]; then
            JIRA_AUTO_TRANSITION_RESULT="$JIRA_AUTO_TRANSITION_RESULT fixversion=failed"
            _jira_fold_request "$repo_root" "$key" "${fold_to%%$'\n'*}" "$pr_num" "$pr_sha" "${transition_out//$'\n'/ }"
        elif [ -n "$fold_to" ]; then
            # --fix-version replaces the whole set, so the versions the ticket
            # already holds outside the unreleased ones are re-added after it.
            local fold_cur fold_keep fold_rc=0
            fold_cur=${fold_to%%$'\n'*}
            ( cd "$repo_root" && HIMMEL_VERSION_WRITER=merge-stamp node scripts/jira/dist/index.js edit "$key" --fix-version "$fold_cur" ) >/dev/null 2>&1 || fold_rc=1
            if [ "$fold_rc" -eq 0 ] && [ "$fold_to" != "$fold_cur" ]; then
                while IFS= read -r fold_keep; do
                    [ -n "$fold_keep" ] || continue
                    # The replace already dropped it, so one retry before giving up.
                    ( cd "$repo_root" && HIMMEL_VERSION_WRITER=merge-stamp node scripts/jira/dist/index.js edit "$key" --add-fix-version "$fold_keep" ) >/dev/null 2>&1 \
                        || ( cd "$repo_root" && HIMMEL_VERSION_WRITER=merge-stamp node scripts/jira/dist/index.js edit "$key" --add-fix-version "$fold_keep" ) >/dev/null 2>&1 \
                        || fold_rc=1
                done <<< "${fold_to#*$'\n'}"
            fi
            if [ "$fold_rc" -eq 0 ]; then
                JIRA_AUTO_TRANSITION_RESULT="$JIRA_AUTO_TRANSITION_RESULT fixversion=$fold_cur"
            else
                # The replace may already have dropped held versions: name them
                # so the audit line is enough to restore them by hand.
                JIRA_AUTO_TRANSITION_RESULT="$JIRA_AUTO_TRANSITION_RESULT fixversion=failed"
                if [ "$fold_to" != "$fold_cur" ]; then
                    fold_keep=${fold_to#*$'\n'}
                    JIRA_AUTO_TRANSITION_RESULT="$JIRA_AUTO_TRANSITION_RESULT keep=${fold_keep//$'\n'/,}"
                fi
                _jira_fold_request "$repo_root" "$key" "$fold_cur" "$pr_num" "$pr_sha" "the fixVersion edit to $fold_cur failed"
            fi
        fi
        _focus_mark_dirty
    else
        JIRA_AUTO_TRANSITION_RESULT="failed key=$key status=$target_status rc=$transition_rc out=${transition_out//$'\n'/ }"
    fi
    return 0
}

# _merge_pre_row <nwo> <pr> <sha> — one status-events row (result=pending, stage=pre-jira) for the merge,
# written once gh reports it MERGED and before any Jira call, so a run killed in the Jira step still
# leaves the record that this PR merged and whether it completes the ticket. The row after the
# Jira step supersedes it. Best-effort: no key, no title or no log writes nothing. (The earlier
# stage=pre-merge row, written before the merge call, is _merge_intent_row above.)
_merge_pre_row() {
    local title key
    declare -F status_event >/dev/null && declare -F ticket_key_from_title >/dev/null || return 0
    title=$("$GH_READ_BIN" pr view "$2" --repo "$1" --json title -q .title 2>/dev/null) || return 0  # swallow-ok: an unread title writes no pre-Jira row; the row after the Jira step still records the merge
    key=$(ticket_key_from_title "$title") || return 0
    [ -n "$key" ] || return 0
    _merge_contract
    status_event event=merge key="$key" pr="$2" head="$3" contract="$MERGE_ROW_CONTRACT" result=pending stage=pre-jira ${MERGE_ROW_REMAINDER:+remainder="$MERGE_ROW_REMAINDER"} ${MERGE_ROW_OWED:+owed="$MERGE_ROW_OWED" owed_due="$MERGE_ROW_OWED_DUE"}
}

_merge_owe_spool() {
    local lines="" rc=0 n=0 who text spool err=""
    local tool="$himmel_repo/scripts/handover/chief-kit/owed-events.py"
    if declare -F ts_owed_lines >/dev/null; then
        lines=$(printf '%s' "${partial_body//$'\r'/}" | ts_owed_lines) || rc=$?
    else
        rc=127
    fi
    if [ "$rc" -eq 0 ]; then
        while IFS=$'\t' read -r who _; do [ -z "$who" ] || n=$((n + 1)); done <<<"$lines"
        [ "$n" -gt 0 ] || { OWE_RESULT=none; return 0; }
    fi
    if ! declare -F ts_state_dir >/dev/null; then
        OWE_RESULT="miss:?:write"
        echo "merge-on-green: owed spool: no state dir, so the owed lines of $1 PR #$2 were not spooled: read the PR body and add a row per owed line" >&2
        declare -F status_event >/dev/null && status_event event=owe-miss key="$1" pr="$2"
        return 0
    fi
    spool="$(ts_state_dir)/owe-spool.jsonl"
    if [ "$rc" -ne 0 ]; then
        err=$(python3 -I "$tool" spool --unread --spool "$spool" --key "$1" --pr "$2" --repo "$3" 2>&1 </dev/null) && { OWE_RESULT=unread; return 0; }
        OWE_RESULT="miss:?:write"
    else
        err=$(printf '%s\n' "$lines" | python3 -I "$tool" spool --spool "$spool" --key "$1" --pr "$2" --repo "$3" 2>&1) && { OWE_RESULT="spooled:$n"; return 0; }
        OWE_RESULT="miss:$n:write"
    fi
    [ -z "$err" ] || printf '%s\n' "$err" >&2
    echo "merge-on-green: owed spool: the owed lines of $1 PR #$2 were not spooled to $spool ($OWE_RESULT): add a row per owed line from the PR body" >&2
    if [ "$rc" -eq 0 ]; then
        while IFS=$'\t' read -r who _ _ text; do [ -z "$who" ] || echo "merge-on-green: owed line not spooled: $1 PR #$2: $text" >&2; done <<<"$lines"
    fi
    declare -F status_event >/dev/null && status_event event=owe-miss key="$1" pr="$2"
    return 0
}

# jira_auto_transition_on_merge <nwo> <pr> <sha> — the merge's Jira step, then
# one status-event row for it, written before the per-key lock is released so
# an event queued behind it reads done-pending. A merge that does not complete
# the ticket asks the status funnel to re-derive it, after the release.
jira_auto_transition_on_merge() {
    local result stage="" first
    _merge_pre_row "$@"
    _MERGE_KEY=""
    BUCKET_RESULT="not-asked"
    if _truthy "${JIRA_TRANSITION_OPT_IN:-}"; then _MERGE_CONTRACT=yes; else _MERGE_CONTRACT=no; fi
    _jira_close_on_merge "$@"
    case "$JIRA_AUTO_TRANSITION_RESULT" in
        ok*) result=moved ;;
        failed*) result=miss stage=transition ;;
        deferred*) result=deferred stage=lock ;;
        *comment=ok*|*comment=skip=already-done*) result=noop ;;
        skip=partial*) result=miss stage=comment ;;
        skip=no-title*) result=miss stage=gh ;;
        skip=no-repo-root*|skip=no-jira-cli-build*) result=miss stage=cli ;;
        skip=cannot-verify-type*) result=miss stage=get ;;
        skip=comment-failed*|skip=no-tmpfile*) result=miss stage=comment ;;
        skip=*)
            first=${JIRA_AUTO_TRANSITION_RESULT%% *}
            result=skip stage=${first#skip=} ;;
        *) exec 8>&-; return 0 ;;
    esac
    if declare -F status_event >/dev/null; then
        status_event event=merge key="$_MERGE_KEY" pr="$2" head="$3" contract="$_MERGE_CONTRACT" \
            result="$result" ${stage:+stage="$stage"} \
            ${MERGE_ROW_REMAINDER:+remainder="$MERGE_ROW_REMAINDER"} ${MERGE_ROW_OWED:+owed="$MERGE_ROW_OWED" owed_due="$MERGE_ROW_OWED_DUE"}
    fi
    exec 8>&-
    if [ "${MERGE_ROW_CONTRACT:-}" = no ] && [ -n "${partial_key:-}" ] && [ -n "${partial_body:-}" ]; then
        _merge_owe_spool "$partial_key" "$2" "$1"
    fi
    if [ "$_MERGE_CONTRACT" != yes ] && [ -n "$_MERGE_KEY" ]; then
        _status_event "$_MERGE_KEY" merge "$2" "$3"
    fi
    return 0
}

# main_recheck_dispatch <nwo> <base> — after a merge that passed the main-red
# gate as the declared fix, queue one CI run on the base. ci.yml has no push
# trigger, so without this the fix is first judged by the next scheduled sweep.
# The new run is the first workflow_dispatch run above the newest one listed
# before the dispatch (no clock comparison); its id is `unknown` when that list
# cannot be read or shows no new run within the poll. A failed dispatch is a
# WARN and an audit line, never a failed merge: this always returns 0.
main_recheck_dispatch() {
    local mc_nwo="$1" mc_base="$2" mc_before="" mc_new="" mc_out mc_rc=0 mc_try=0 mc_max=5
    mc_before=$("$GH_READ_BIN" run list --repo "$mc_nwo" --branch "$mc_base" --workflow CI --event workflow_dispatch --limit 5 \
        --json databaseId --jq '[.[].databaseId] | max // 0') || mc_before=""
    case "$mc_before" in "" | *[!0-9]*) mc_before="" ;; esac
    mc_out=$("$GH" workflow run ci.yml --repo "$mc_nwo" --ref "$mc_base" 2>&1) || mc_rc=$?
    if [ "$mc_rc" -ne 0 ]; then
        echo "merge-on-green: WARN: MAIN-RECHECK dispatch failed (gh exit $mc_rc): ${mc_out:-<no output>} — the next scheduled CI run re-checks $mc_base" >&2
        audit "MAIN-RECHECK dispatch-failed repo=$mc_nwo base=$mc_base rc=$mc_rc"
        return 0
    fi
    while [ -n "$mc_before" ] && [ -z "$mc_new" ] && [ "$mc_try" -lt "$mc_max" ]; do
        mc_new=$("$GH_READ_BIN" run list --repo "$mc_nwo" --branch "$mc_base" --workflow CI --event workflow_dispatch --limit 5 \
            --json databaseId --jq "[.[].databaseId | select(. > $mc_before)] | max // empty") || mc_new=""
        case "$mc_new" in *[!0-9]*) mc_new="" ;; esac
        mc_try=$((mc_try + 1))
        [ -n "$mc_new" ] || [ "$mc_try" -ge "$mc_max" ] || "$MERGE_ON_GREEN_SLEEP_CMD" 2
    done
    audit "MAIN-RECHECK dispatched run=${mc_new:-unknown} repo=$mc_nwo base=$mc_base"
    echo "merge-on-green: MAIN-RECHECK dispatched run=${mc_new:-unknown} (ci.yml on $mc_base, to re-judge main at the fix)"
    return 0
}

RESTART_POLLS=24
RESTART_POLL_SECS=5
RESTART_SETTLE_SECS=10
RESTART_DEADLINE_SECS=150
RESTART_READ_SECS=20
RESTART_SKEW_SECS=5
RP_READ=0; RP_PENDING=0; RP_RED=0; RP_NEW=0; RP_NAMES=""; RP_RED_NAMES=""

_is_policy_refusal() {
    [[ "$1" == *"base branch policy prohibits the merge"* ]] \
        || [[ "$1" == *"equired status check"* ]] \
        || [[ "$1" == *"Repository rule violations"* ]] \
        || [[ "$1" == *"approving review is required"* ]]
}

_restart_probe() {
    local out rc=0 bucket name epoch extra bad=0 seen=0 pending=0 red=0 new=0 names="" red_names="" floor int_re='^-?[0-9]+$'
    RP_READ=0; RP_PENDING=0; RP_RED=0; RP_NEW=0; RP_NAMES=""; RP_RED_NAMES=""
    out=$(GH_READ_TIMEOUT="$RESTART_READ_SECS" "$GH_READ_BIN" pr checks "$pr_num" --repo "$nwo" --required --json name,bucket,completedAt \
        --jq '.[] | "\(.bucket)\t\(.name)\t\(if .bucket == "pending" then -1 else (.completedAt | fromdateiso8601) end)"' 2>/dev/null) || rc=$?
    [ "$rc" -eq 0 ] && [ -n "$out" ] || return 0
    floor=$((GATE_GREEN_EPOCH - RESTART_SKEW_SECS))
    while IFS=$'\t' read -r bucket name epoch extra; do
        seen=1
        case "$bucket" in pass|fail|pending|skipping|cancel) ;; *) bad=1; break ;; esac
        [[ "$epoch" =~ $int_re ]] || { bad=1; break; }
        if [ -z "$name" ] || [ -n "$extra" ]; then bad=1; break; fi
        if [ "$bucket" = pending ]; then
            [ "$epoch" = -1 ] || { bad=1; break; }
            pending=$((pending + 1))
            names="${names:+$names,}$name"
            continue
        fi
        [ "$epoch" != -1 ] || { bad=1; break; }
        case "$bucket" in fail|cancel) red=$((red + 1)); red_names="${red_names:+$red_names,}$name" ;; esac
        if [ "$epoch" -ge "$floor" ]; then
            new=$((new + 1))
            names="${names:+$names,}$name"
        fi
    done <<<"$out"
    [ "$bad" -eq 0 ] && [ "$seen" -eq 1 ] || return 0
    RP_READ=1; RP_PENDING=$pending; RP_RED=$red; RP_NEW=$new
    RP_NAMES=$(printf '%s' "$names" | tr -c 'A-Za-z0-9_.,-' '_')
    RP_RED_NAMES=$(printf '%s' "$red_names" | tr -c 'A-Za-z0-9_.,-' '_')
}

_restart_after_refusal() {
    RESTART_ACTIVE=1
    _restart_probe
    if [ "$RP_READ" -ne 1 ]; then
        audit "RESTART-PROBE result=unreadable repo=$nwo pr=#$pr_num sha=$sha"
        _restart_row unreadable
        return 0
    fi
    if [ "$RP_PENDING" -eq 0 ] && [ "$RP_NEW" -eq 0 ]; then
        audit "RESTART-PROBE result=none pending=$RP_PENDING new=$RP_NEW red=$RP_RED repo=$nwo pr=#$pr_num sha=$sha"
        _restart_row none
        return 0
    fi
    RESTART_NAMES=$RP_NAMES
    audit "RESTART-PROBE result=restart pending=$RP_PENDING new=$RP_NEW red=$RP_RED checks=$RP_NAMES repo=$nwo pr=#$pr_num sha=$sha"
    _restart_wait
}

RESTART_DEADLINE_EPOCH=0
RESTART_DEADLINE_HIT=0

_restart_set_deadline() {
    local secs=$RESTART_DEADLINE_SECS v="${MERGE_ON_GREEN_RESTART_DEADLINE_SECS:-}"
    case "$v" in
        ''|*[!0-9]*) ;;
        *) if [ "${#v}" -le 3 ] && [ "$((10#$v))" -le 149 ]; then secs=$((10#$v)); fi ;;
    esac
    RESTART_DEADLINE_EPOCH=$(( $(date -u +%s) + secs ))
}
_restart_deadline_reached() { [ "$(date -u +%s)" -ge "$RESTART_DEADLINE_EPOCH" ]; }
_restart_sleep_reaches() { [ $(( $(date -u +%s) + $1 )) -ge "$RESTART_DEADLINE_EPOCH" ]; }

_restart_end_pending() {
    echo "merge-on-green: a required check restarted at the merge call and is still running after the wait ($RP_NAMES) — not merging. Re-run once CI has finished." >&2
    _merge_not_merged_row restart-pending
    _restart_row pending
    audit "REFUSED reason=gate-not-green phase=merge-restart-wait rule=required-check-pending polls=$RESTART_POLLS_RUN checks=$RP_NAMES repo=$nwo pr=#$pr_num sha=$sha"
    exit 14
}
_restart_end_deadline() {
    echo "merge-on-green: the restart wait reached its deadline before the merge could be retried — not merging. Re-run." >&2
    _merge_not_merged_row restart-deadline
    _restart_row deadline
    audit "REFUSED reason=gate-not-green phase=merge-restart-wait rule=deadline polls=$RESTART_POLLS_RUN checks=$RESTART_NAMES repo=$nwo pr=#$pr_num sha=$sha"
    exit 14
}
_restart_end_red() {
    local why="required check(s) FAILED after restarting at the merge call: $RP_RED_NAMES"
    echo "merge-on-green: $why — not merging." >&2
    _merge_not_merged_row restart-red
    _restart_row red
    if declare -F merge_watch_alert >/dev/null; then
        MERGE_WATCH_POST_GO=1 merge_watch_alert --red "$nwo" "$pr_num" "$sha" "$why"
    else
        block_alert "$why"
    fi
    audit "REFUSED reason=gate-not-green phase=merge-restart-wait rule=required-check-failed polls=$RESTART_POLLS_RUN checks=$RP_RED_NAMES repo=$nwo pr=#$pr_num sha=$sha"
    exit 14
}

_restart_pr_changed() {
    echo "merge-on-green: PR #$pr_num changed while a restarted required check was awaited (read: '${1:-unreadable}') — not merging; the GO certified $sha." >&2
    _merge_not_merged_row restart-pr-changed
    _restart_row pr-changed
    audit "REFUSED reason=pr-changed-during-restart-wait now=$(printf '%s' "${1:-unreadable}" | tr -c 'A-Za-z0-9_.-' '_') repo=$nwo pr=#$pr_num sha=$sha"
    exit 14
}
_restart_repo_changed() {
    echo "merge-on-green: repo $nwo changed while a restarted required check was awaited — not merging." >&2
    _merge_not_merged_row restart-repo-changed
    _restart_row repo-changed
    audit "REFUSED reason=repo-changed-during-restart-wait repo=$nwo pr=#$pr_num sha=$sha"
    exit 12
}

_restart_check_pr_repo() {
    local line meta meta_rc=0
    if _restart_deadline_reached; then RESTART_DEADLINE_HIT=1; return 3; fi
    line=$(GH_READ_TIMEOUT="$RESTART_READ_SECS" "$GH_READ_BIN" pr view "$pr_num" --repo "$nwo" --json title,state,headRefOid,baseRefName \
        --jq '"\(.state)\t\(.headRefOid)\t\(.baseRefName)\t\(.title)"' 2>/dev/null) || line=""
    if [ "${line%%$'\t'*}" = MERGED ]; then
        _restart_row merged-meanwhile
        RESTART_SKIP_REFUSAL=1
        return 2
    fi
    [ "$line" = "OPEN"$'\t'"$sha"$'\t'"$pr_base"$'\t'"$fresh_title" ] || _restart_pr_changed "$line"
    if _restart_deadline_reached; then RESTART_DEADLINE_HIT=1; return 3; fi
    meta=$(GH_READ_TIMEOUT="$RESTART_READ_SECS" "$GH_READ_BIN" repo view "$nwo" --json isPrivate,defaultBranchRef \
        --jq '"\(.isPrivate)|\(.defaultBranchRef.name // "")"' 2>/dev/null) || meta_rc=$?
    [ "$meta_rc" -eq 0 ] && [ "$meta" = "$fresh_repo_meta" ] || _restart_repo_changed
    return 0
}

_restart_pre_retry() {
    local before="$MERGE_ROW_REMAINDER|$MERGE_ROW_OWED|$MERGE_ROW_OWED_DUE"
    if _restart_deadline_reached; then _restart_end_deadline; fi
    if [ "$fresh_private" != "true" ] && ! public_origin_merge_allowed "$nwo" "$fresh_default" "-restart"; then _restart_repo_changed; fi
    GH_READ_TIMEOUT="$RESTART_READ_SECS" _partial_remainder_gate
    if [ "$MERGE_ROW_REMAINDER|$MERGE_ROW_OWED|$MERGE_ROW_OWED_DUE" != "$before" ]; then _merge_intent_row; fi
    _plugin_bump_gate
}

_restart_retry() {
    local first_rc=$merge_rc
    if _restart_deadline_reached; then _restart_end_deadline; fi
    audit "MERGE-RETRY reason=required-check-restart checks=$RESTART_NAMES polls=$RESTART_POLLS_RUN gh_rc=$first_rc repo=$nwo pr=#$pr_num sha=$sha"
    merge_attempt_tag=" attempt=2"
    merge_rc=0
    merge_out=$("$GH" pr merge "$pr_num" --repo "$nwo" --squash --match-head-commit "$sha" 2>&1) || merge_rc=$?
    if [ "$merge_rc" -ne 0 ] && _is_policy_refusal "$merge_out"; then _restart_row retry-refused; else _restart_row retried; fi
}

_restart_wait() {
    local rc
    RESTART_POLLS_RUN=0
    RESTART_DEADLINE_HIT=0
    _restart_set_deadline
    while [ "$RP_READ" -eq 1 ] && [ "$RP_PENDING" -gt 0 ] && [ "$RP_RED" -eq 0 ] && [ "$RESTART_POLLS_RUN" -lt "$RESTART_POLLS" ]; do
        if _restart_deadline_reached || _restart_sleep_reaches "$RESTART_POLL_SECS"; then RESTART_DEADLINE_HIT=1; break; fi
        "$MERGE_ON_GREEN_SLEEP_CMD" "$RESTART_POLL_SECS"
        RESTART_POLLS_RUN=$((RESTART_POLLS_RUN + 1))
        rc=0
        _restart_check_pr_repo || rc=$?
        [ "$rc" -ne 2 ] || return 0
        [ "$rc" -ne 3 ] || break
        if _restart_deadline_reached; then RESTART_DEADLINE_HIT=1; break; fi
        _restart_probe
    done
    if [ "$RP_READ" -eq 1 ] && [ "$RP_RED" -eq 0 ] && [ "$RESTART_DEADLINE_HIT" -eq 0 ]; then
        if _restart_deadline_reached || _restart_sleep_reaches "$RESTART_SETTLE_SECS"; then
            RESTART_DEADLINE_HIT=1
        else
            "$MERGE_ON_GREEN_SLEEP_CMD" "$RESTART_SETTLE_SECS"
            if _restart_deadline_reached; then RESTART_DEADLINE_HIT=1; else _restart_probe; fi
        fi
    fi
    if [ "$RP_READ" -ne 1 ]; then
        _restart_row probe-unreadable
        return 0
    fi
    [ "$RP_RED" -eq 0 ] || _restart_end_red
    [ "$RP_PENDING" -eq 0 ] || _restart_end_pending
    [ "$RESTART_DEADLINE_HIT" -eq 0 ] || _restart_end_deadline
    rc=0
    _restart_check_pr_repo || rc=$?
    [ "$rc" -ne 2 ] || return 0
    [ "$rc" -ne 3 ] || _restart_end_deadline
    _restart_pre_retry
    rc=0
    _restart_check_pr_repo || rc=$?
    [ "$rc" -ne 2 ] || return 0
    [ "$rc" -ne 3 ] || _restart_end_deadline
    _late_nogo_gate
    _restart_retry
    return 0
}

# The merge is pinned to the same resolved identity. No --delete-branch:
# every branch here is worktree-held, so gh's local-branch
# delete failed on every real merge and turned a landed merge into a
# cleanup-failed record; the remote head branch is deleted by the repo's own
# deleteBranchOnMerge setting, and the local worktree + branch are pruned
# after a CONFIRMED merge by prune_merged_worktree above —
# best-effort, with `/clean` still the catch-all for whatever it defers.
merge_rc=0
merge_out=""
merge_attempt_tag=""
RESTART_SKIP_REFUSAL=0
merge_out=$("$GH" pr merge "$pr_num" --repo "$nwo" --squash --match-head-commit "$sha" 2>&1) || merge_rc=$?
if [ "$merge_rc" -ne 0 ] && _is_policy_refusal "$merge_out"; then
    _restart_after_refusal
fi
if [ "$merge_rc" -ne 0 ] && [ "$RESTART_SKIP_REFUSAL" -eq 0 ] && _is_policy_refusal "$merge_out"; then
    echo "merge-on-green: GitHub refused PR #$pr_num (gh: $merge_out). Leave the PR open; an unsatisfiable review or check rule requires a human admin action, never an automated bypass." >&2
    _merge_not_merged_row policy-refused
    block_alert "GitHub refused the merge: $(printf '%s' "$merge_out" | tr '\n' ' ' | cut -c1-200)"
    audit "REFUSED reason=policy-refused phase=merge rule=github-refusal gh_rc=$merge_rc repo=$nwo pr=#$pr_num sha=$sha$merge_attempt_tag"
    exit 18
fi
# Other non-zero gh statuses are not authoritative: gh can merge remotely and
# then fail afterwards (network blip, post-merge bookkeeping). Re-read the remote
# PR state for those errors. MERGED at the certified sha/base is success because
# the requested operation landed. An unreadable state is indeterminate — never
# reinterpret an API failure as evidence that no merge ran.
if [ "$merge_rc" -ne 0 ]; then
    # POLL, do not
    # single-shot. A gh failure at the same moment the request was accepted
    # server-side (queued behind branch protection, or a lost response) leaves
    # the PR OPEN for a while and then MERGED — one re-query would classify that
    # as REFUSED, a false negative on a merge that is still landing. A SHORTER
    # bound than the success path's: this path's common case is the
    # --match-head-commit head-moved abort, a definite non-merge that must not
    # sit here for a minute before its (safe) verdict.
    poll_merge_state 5
    post_state=$POLL_STATE
    post_head=$POLL_HEAD
    post_base=$POLL_BASE
    post_state_rc=$POLL_QUERY_RC
    if [ "$post_state" != "MERGED" ] && [ "$post_state_rc" -ne 0 ]; then
        echo "merge-on-green: gh exited $merge_rc and the PR state re-query failed (exit $post_state_rc) after polling — merge outcome is INDETERMINATE. Check the PR; do NOT retry until its state is known." >&2
        audit "INDETERMINATE reason=merge-state-query-failed gh_rc=$merge_rc state_query_rc=$post_state_rc repo=$nwo pr=#$pr_num sha=$sha"
        exit 15
    fi
    if [ "$post_state" = "MERGED" ] && [ "$post_head" != "$sha" ]; then
        # gh's own merge call FAILED, so --match-head-commit never confirmed
        # $sha — the MERGED state belongs to a commit a concurrent actor
        # merged in the gap before this re-query. Do not attribute it to $sha.
        _merge_not_merged_row head-mismatch
        echo "merge-on-green: PR is MERGED but the merged head ($post_head) does not match the certified sha ($sha) — a different commit merged concurrently; NOT crediting this run. Check the PR manually." >&2
        audit "REFUSED reason=merge-state-head-mismatch repo=$nwo pr=#$pr_num sha=$sha merged_head=$post_head gh_rc=$merge_rc"
        exit 15
    fi
    if [ "$post_state" = "MERGED" ] && [ "$post_base" != "$pr_base" ]; then
        # Same certified sha, but it landed on a DIFFERENT base than the one
        # guard 3b re-verified right before this merge attempt — a concurrent
        # retarget-then-merge (`gh pr edit --base` does not move the head).
        # --match-head-commit only pins the head, never the base, so this
        # recovery path needs its own base check exactly like guard 3b's.
        echo "merge-on-green: PR is MERGED at the certified sha but landed on base '$post_base', not the authorized '$pr_base' — a concurrent retarget-then-merge; NOT crediting this run. Check the PR manually." >&2
        audit "REFUSED reason=merge-state-base-mismatch repo=$nwo pr=#$pr_num sha=$sha authorized_base=$pr_base merged_base=$post_base gh_rc=$merge_rc"
        exit 15
    fi
    if [ "$post_state" = "MERGED" ]; then
        prune_merged_worktree "$head_branch" "$sha"
        record_after_report_pending_marker "$head_branch" "$pr_num" "$sha"
        jira_auto_transition_on_merge "$nwo" "$pr_num" "$sha"
        record_cr_threads "$pr_num"
        record_bug_origin "$pr_num"
        record_conflicts "$pr_num"
        audit "MERGED repo=$nwo pr=#$pr_num sha=$sha gate=check-ci:0 gh-exit=$merge_rc prune=$PRUNE_RESULT branch=$PRUNE_BRANCH marker=$MARKER_RESULT after-report=$AFTER_REPORT_RESULT cr=$CR_STATE jira-transition=$JIRA_AUTO_TRANSITION_RESULT cr-threads=$CR_THREADS_RESULT bug-origin=$BUG_ORIGIN_RESULT conflicts=$CONFLICTS_RESULT bucket=$BUCKET_RESULT owe=$OWE_RESULT$SOLO_TAG"
        echo "merge-on-green: merged PR #$pr_num @ $sha (repo $nwo, squash); MERGED at the certified sha/base although gh exited $merge_rc: ${merge_out:-<no output>}"
        [ "$mr_fix" -eq 0 ] || main_recheck_dispatch "$nwo" "$default_branch"
        [ -z "$PRUNE_KEEP_HINT" ] || echo "$PRUNE_KEEP_HINT" >&2
        exit 0
    fi
    if [ "$post_state" = "OPEN" ]; then
        # Still OPEN after the poll. That is NOT proof the merge was
        # refused — a request accepted server-side can sit queued past this
        # window — so report the outcome as unproven rather than claiming a
        # refusal. Same fail-closed exit; the difference is what the operator is
        # told to check. (If gh aborted on --match-head-commit, the head moved
        # since the gate and re-running the armed cycle is the fix.)
        echo "merge-on-green: gh exited $merge_rc and PR #$pr_num is still OPEN after polling — the merge outcome is INDETERMINATE (gh: ${merge_out:-<no output>}). It may have been accepted server-side and still be pending, or gh may have aborted on --match-head-commit because the head moved since the gate. Check the PR before doing anything else; do NOT retry via a different command path." >&2
        audit "INDETERMINATE reason=merge-pending-unconfirmed gh_rc=$merge_rc state=$post_state repo=$nwo pr=#$pr_num sha=$sha"
        exit 15
    fi
    merge_out="$merge_out [PR confirmed ${post_state:-<empty>}, not MERGED]"
fi
# CONFIRM the merge landed before reporting it (coderabbit): a zero rc from
# `gh pr merge` means "accepted", which under a merge queue can still be a PR
# sitting in the queue. exit 0 must mean MERGED, never merely accepted — so poll
# the remote until it reports MERGED, and refuse to claim success otherwise.
# (The cosmetic path above already confirmed MERGED; this re-query returns it
# immediately in that case.)
#
# Poll head+base too, not just state: while
# queued, --match-head-commit's acceptance-time confirmation is no longer
# proof of what actually lands — a concurrent retarget or a different commit
# merging into the queue in that window must not be credited to this run,
# exactly like the failure-recovery path above.
if [ "$merge_rc" -eq 0 ]; then
    final_state=""
    final_head=""
    final_base=""
    # Track the LAST poll attempt's query status separately from final_state:
    # a query failure must not collapse
    # into the same "OPEN/not yet reflected" bucket as a genuine read, or a
    # persistent post-acceptance API failure gets misreported as merely
    # "unconfirmed" below instead of INDETERMINATE — the same distinction the
    # failure-recovery path above already makes on ITS OWN re-query failure.
    # A single transient failure mid-poll still just retries (final_state
    # stays empty, same as an OPEN/not-yet-reflected read); only the LAST
    # attempt's status decides indeterminate-vs-unconfirmed after the loop.
    final_query_rc=0
    poll_merge_state 30
    final_state=$POLL_STATE
    final_head=$POLL_HEAD
    final_base=$POLL_BASE
    final_query_rc=$POLL_QUERY_RC
    if [ "$final_state" != "MERGED" ] && [ "$final_query_rc" -ne 0 ]; then
        echo "merge-on-green: gh accepted the merge but the post-merge state re-query failed (exit $final_query_rc) after polling — merge outcome is INDETERMINATE. Check the PR; do NOT retry until its state is known." >&2
        audit "INDETERMINATE reason=merge-state-query-failed repo=$nwo pr=#$pr_num sha=$sha"
        exit 15
    fi
    if [ "$final_state" = "MERGED" ] && [ "$final_head" != "$sha" ]; then
        # gh's own merge call ACCEPTED $sha (queue admission), but the queue's
        # actual merge landed a different head — a concurrent actor merged in
        # the gap while this run was queued. Do not attribute it to $sha.
        _merge_not_merged_row head-mismatch
        echo "merge-on-green: PR #$pr_num reached MERGED but the merged head ($final_head) does not match the certified sha ($sha) — a different commit merged concurrently while queued; NOT crediting this run. Check the PR manually." >&2
        audit "REFUSED reason=merge-state-head-mismatch repo=$nwo pr=#$pr_num sha=$sha merged_head=$final_head"
        exit 15
    fi
    if [ "$final_state" = "MERGED" ] && [ "$final_base" != "$pr_base" ]; then
        # Same certified sha, but it landed on a DIFFERENT base than guard 3b
        # re-verified right before the merge attempt — a concurrent
        # retarget-then-merge while queued (`gh pr edit --base` does not move
        # the head, so --match-head-commit alone cannot catch this).
        echo "merge-on-green: PR #$pr_num reached MERGED at the certified sha but landed on base '$final_base', not the authorized '$pr_base' — a concurrent retarget while queued; NOT crediting this run. Check the PR manually." >&2
        audit "REFUSED reason=merge-state-base-mismatch repo=$nwo pr=#$pr_num sha=$sha authorized_base=$pr_base merged_base=$final_base"
        exit 15
    fi
    if [ "$final_state" = "MERGED" ]; then
        prune_merged_worktree "$head_branch" "$sha"
        record_after_report_pending_marker "$head_branch" "$pr_num" "$sha"
        jira_auto_transition_on_merge "$nwo" "$pr_num" "$sha"
        record_cr_threads "$pr_num"
        record_bug_origin "$pr_num"
        record_conflicts "$pr_num"
        audit "MERGED repo=$nwo pr=#$pr_num sha=$sha gate=check-ci:0 prune=$PRUNE_RESULT branch=$PRUNE_BRANCH marker=$MARKER_RESULT after-report=$AFTER_REPORT_RESULT cr=$CR_STATE jira-transition=$JIRA_AUTO_TRANSITION_RESULT cr-threads=$CR_THREADS_RESULT bug-origin=$BUG_ORIGIN_RESULT conflicts=$CONFLICTS_RESULT bucket=$BUCKET_RESULT owe=$OWE_RESULT$SOLO_TAG"
        echo "merge-on-green: merged PR #$pr_num @ $sha (repo $nwo, squash). ${merge_out:-}"
        [ "$mr_fix" -eq 0 ] || main_recheck_dispatch "$nwo" "$default_branch"
        [ -z "$PRUNE_KEEP_HINT" ] || echo "$PRUNE_KEEP_HINT" >&2
        exit 0
    fi
    echo "merge-on-green: gh accepted the merge but PR #$pr_num is '${final_state:-<unreadable>}' (not MERGED) after polling — refusing to report an unconfirmed merge. Check the PR; do NOT retry via a different command path." >&2
    audit "REFUSED reason=merge-unconfirmed state=${final_state:-unreadable} repo=$nwo pr=#$pr_num sha=$sha"
    exit 15
fi

# A non-zero merge rc includes a --match-head-commit abort (head moved since the
# gate) — that is the safe path, not an error to route around. Do NOT retry via
# another command path (the classifier flags that as evasion).
# Only a re-query that read CLOSED proves the PR did not merge (any other state is unproven).
[ "${post_state:-}" != CLOSED ] || _merge_not_merged_row merge-failed
echo "merge-on-green: merge failed (gh rc=$merge_rc): ${merge_out:-<no output>}" >&2
echo "merge-on-green: if the head moved since the gate, this is the --match-head-commit safeguard — re-run the armed cycle; do NOT retry via a different command path." >&2
audit "REFUSED reason=merge-failed gh_rc=$merge_rc repo=$nwo pr=#$pr_num sha=$sha"
exit 15
