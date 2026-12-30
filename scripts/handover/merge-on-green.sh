#!/usr/bin/env bash
# shellcheck shell=bash extended-analysis=false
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
# A branch-protection refusal is reported as policy-refused, never bypassed: this
# lever never passes `--admin`.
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
#                      (file, pr, head, trust id) is printed. Any other caller must
#                      pass it for a himmel change and may for another; it is checked the same way.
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
#   0   merged with its owed lines spooled (including a confirmed remote merge where gh
#       itself exited non-zero afterwards, and regardless of the post-merge prune outcome),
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
#       (seven pipe-joined fields incl. the head branch), or cannot read the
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
#   17  policy-refused by the chief-GO gate, in five cases: (1) HIMMEL_CONSOLE_LEG
#       is truthy and the chief's GO file for this PR at the certified head is
#       missing, stale or unresolvable, or --go is absent or names a different
#       file than that GO (another PR or head, or a missing file); (2) any caller
#       passed --go and it fails the same checks; (2b) the GO is valid but a judge NO-GO for the PR at or after the
#       head stands (go-head-nogo.sh's go_head_nogo), or an uncovered NO-GO stands at another head of the PR
#       (go-gate.sh's go_earlier_nogo), or a NO-GO names a commit missing from the checkout, or its verdict scope or a
#       verdict cannot be read, also read again before the retry of a merge refused while a required check restarted;
#       (3) solo mode (git config himmel.mergeMode) is set to a value other than 'solo', or to 'solo' under
#       HIMMEL_CONSOLE_LEG or in the himmel clone (the PR's repo carries
#       chief-kit/go.sh, or the anchor does and its origin does not name
#       another github.com repo) — checked after check-ci, before any merge
#       call, on --dry-run too (see the solo-mode and chief-GO gates below); (4) the verified GO's contract=
#       cannot be read, is contract=no while --jira-transition is passed, or is absent (a legacy GO) from
#       2026-12-13 (MOG_LEGACY_GO_SUNSET_EPOCH; MERGE_ON_GREEN_NOW_EPOCH can only move the clock later); (5) a himmel change without --go, whoever runs this. Before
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
#   (22 is retired, decision 2531.) main-red gate: the newest COMPLETED, non-cancelled run
#       of the CI workflow on the default branch never refuses a merge. A RED
#       main: the PR's own checks are green by now (exit 14 otherwise), so it
#       merges and the run is audited `MAIN-RED main-red-advisory ...
#       via=advisory run=<id> suites=<failed suites>` with one `MAIN-RED
#       advisory:` line on stderr. A PR that declares the fix
#       (`Fixes-main-red: run=<id>`/`suite=<name>` verified against the run, or a
#       chief fix-GO from go.sh --fix-main-red) or whose red is cap-only is
#       audited `via=<declaration>`/`via=cap-only` instead; those labels gate
#       nothing. An advisory or declared-fix merge (not a cap-only pass) queues
#       one `ci.yml` re-check (MAIN-RECHECK). A state that cannot be established
#       (run list unreadable, a full --limit 50 window with no completed
#       non-cancelled run, an unreadable previous attempt of a re-run) prints the
#       same advice line and is audited `main-red=unknown`; a shorter list with no
#       completed run is audited `main-red=no-completed-run`. Read after the
#       trust-path gate, on --dry-run too.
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
#   26  partial-merge remainder: a contract=no merge (no --jira-transition, or the brief says
#       completes-ticket: no) of a ticket-tagged PR whose body has no `Remaining:` line and no
#       `<ask>: deferred -> <KEY>` line under `## Ticket coverage`, or whose every ask is deferred to
#       other tickets (this merge then completes the ticket), or whose `owed -> chief` line names a
#       relative repo path, or whose body or the anchor's pr_remainder.py answer cannot be read, or
#       an owed line the owed ledger can never record (a unit separator, or a due date that is not
#       YYYY-MM-DD), or an anchor without ts_owed_chief_steps or ts_owed_refused, or an owe spool or status log that cannot be written, or owed
#       lines whose identities cannot be computed, or a pre-merge row that did not land. Before the audit preflight, on --dry-run too (the row check follows
#       the preflight, not --dry-run); also after a refused merge call (restart-gate-3d).
#   27  --go was given and no OPEN PR resolved (none for the target, or CLOSED, or its state is empty
#       or unknown): nothing merged. MERGED at the GO head exits 0 ("already merged") unless its owed
#       lines cannot be checked or written (29); --dry-run, or a run without --go on an unmerged PR, exits 0.
#   29  merged, but an owed line the merge recorded is not in the owe spool, or a re-run could not check or write one. Re-run on this station, same state dir:
#       it writes the lines the PR body still shows; a recorded line gone from the body is added by hand (docs/handover/chief-sections/owed.md).
#   31  nothing merged and nothing judged: the merge turn or a read inside it was not to be had. Run it again.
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
case "${BASH_SOURCE[0]}" in */*) _ah_d="${BASH_SOURCE[0]%/*}" ;; *) _ah_d=. ;; esac
. "$_ah_d/../cr/anchor-handoff.sh" || exit 2
case "${BASH_SOURCE[0]}" in */*) _csg_dir="${BASH_SOURCE[0]%/*}" ;; *) _csg_dir=. ;; esac
_csg_lib="$_csg_dir/../lib/chokepoint-seam-guard.sh"
# shellcheck source=scripts/lib/chokepoint-seam-guard.sh
# shellcheck disable=SC1091
if ! { [ -r "$_csg_lib" ] && . "$_csg_lib"; }; then
    echo "merge-on-green.sh: cannot load $_csg_lib - refusing" >&2
    exit 96
fi
chokepoint_seam_guard scripts/handover/merge-on-green.sh || exit 96
unset _GHR_LOAD_DOTENV GH_READ_REFUSED_FILE GH_READ_OFF GH_READ_TIMEOUT GH_READ_NO_MAIN_FALLBACK GH_READ_QUIET

_mog_wrap=1
{ [ -z "${MERGE_ON_GREEN_FULL_OUTPUT:-}" ] && [ -z "${_MOG_CHILD:-}" ]; } || _mog_wrap=0
for _mog_a in "$@"; do case "$_mog_a" in -h|--help) _mog_wrap=0 ;; esac; done
if [ "$_mog_wrap" = 1 ]; then
    _mog_sink="${MERGE_ON_GREEN_LOG:-}"
    if [ -z "$_mog_sink" ]; then
        _mog_gd=$(git rev-parse --git-dir 2>/dev/null || true)  # swallow-ok: no git dir only means no run log, and the gate then prints its whole transcript
        [ -z "$_mog_gd" ] || _mog_sink="$_mog_gd/merge-on-green.log"
    fi
    case "$_mog_sink" in
        '') _mog_rundir="" ;;
        */*) _mog_rundir="${_mog_sink%/*}/merge-on-green-runs" ;;
        *) _mog_rundir="merge-on-green-runs" ;;
    esac
    _mog_runlog="$_mog_rundir/run-$(date -u +%Y%m%dT%H%M%SZ)-$$.log"
    if [ -n "$_mog_rundir" ] && mkdir -p "$_mog_rundir" 2>/dev/null && : >"$_mog_runlog" 2>/dev/null; then
        _MOG_CHILD=1 "$BASH" "${BASH_SOURCE[0]}" "$@" >"$_mog_runlog" 2>&1 &
        _mog_pid=$!
        trap 'kill -TERM "$_mog_pid" 2>/dev/null' TERM INT HUP
        wait "$_mog_pid"
        _mog_rc=$?
        if kill -0 "$_mog_pid" 2>/dev/null; then
            wait "$_mog_pid"
            _mog_rc=$?
        fi
        trap - TERM INT HUP
        if [ "$_mog_rc" -eq 0 ]; then
            _mog_pat='merged PR #|GO evidence:|already merged|MAIN-RED advisory|^LEAK|DRYRUN|dry-run|nothing to merge|no PR'
            _mog_max=9
        else
            _mog_pat='^merge-on-green: |^check-ci: |MERGE-BLOCKED|REFUSED|INDETERMINATE|FAILED|failing'
            _mog_max=6
        fi
        _mog_names='FAILED|failed job|failing'
        _mog_summary() {
            local lines names
            printf 'merge-on-green: exit %s\n' "$_mog_rc"
            names=""
            [ "$_mog_rc" -eq 0 ] || names=$(grep -E "$_mog_names" "$_mog_runlog" | cut -c1-300 | head -n 6)
            [ -z "$names" ] || printf '%s\n' "$names"
            [ "$_mog_rc" -eq 0 ] && _mog_names='^$'
            lines=$(grep -E "$_mog_pat" "$_mog_runlog" | grep -v -E "$_mog_names" | cut -c1-300 | tail -n "$_mog_max")
            [ -n "$lines" ] || lines=$(tail -n 3 "$_mog_runlog" | cut -c1-300)
            [ -z "$lines" ] || printf '%s\n' "$lines"
            printf 'merge-on-green: full log: %s\n' "$_mog_runlog"
        }
        if [ "$_mog_rc" -eq 0 ]; then _mog_summary; else _mog_summary >&2; fi
        exit "$_mog_rc"
    fi
fi
unset _mog_wrap _mog_a _mog_sink _mog_gd _mog_rundir _mog_runlog


GH="gh"
GH_READ_BIN="$_csg_dir/../lib/gh-read.sh"
[ -f "$GH_READ_BIN" ] || GH_READ_BIN=gh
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
            sed -n '2,/^set -uo pipefail/p' "${BASH_SOURCE[0]}" | sed '/^# shellcheck /d' | sed '$d' | sed 's/^# \{0,1\}//'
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

_truthy() {
    case "$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')" in
        ''|0|false|off|no) return 1 ;;
        *) return 0 ;;
    esac
}

_audit_sink() {
    if [ -n "${MERGE_ON_GREEN_LOG:-}" ]; then printf '%s' "$MERGE_ON_GREEN_LOG"; return; fi
    local gd; gd=$(git rev-parse --git-dir 2>/dev/null || true)
    [ -n "$gd" ] && printf '%s' "$gd/merge-on-green.log"
}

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

audit_preflight() {
    local logf; logf=$(_audit_sink)
    [ -z "$logf" ] && return 0
    ( printf '' >>"$logf" ) 2>/dev/null && return 0
    return 1
}

PUBLIC_ORIGIN_REASON=""
PUBLIC_ORIGIN_DETAIL=""

HIMMEL_PROTECTION_SOURCE="either"

PUBLIC_ORIGIN_SOURCE=""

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

_automerge="${ARMAUTOMERGE:-}"
if [ -z "${ARMAUTOMERGE+set}" ] && _anchor=$(printenv HIMMEL_REPO | grep .) \
    && [ -r "$_anchor/scripts/lib/load-dotenv.sh" ]; then
    # shellcheck disable=SC1091
    if . "$_anchor/scripts/lib/load-dotenv.sh" 2>/dev/null && declare -F load_policy >/dev/null 2>&1 \
        && load_policy --root "$_anchor" ARMAUTOMERGE 2>/dev/null; then
        _automerge="${ARMAUTOMERGE:-}"
    fi
fi
case "$(printf '%s' "$_automerge" | tr '[:upper:]' '[:lower:]' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')" in
    1|true|on|yes) ;;
    *)
    echo "merge-on-green: ARMAUTOMERGE not enabled — refusing (set ARMAUTOMERGE=1 in the launching shell, or \"ARMAUTOMERGE\": true under \"policy\" in ~/.himmel/config.json (load_policy also reads a legacy \$HIMMEL_REPO/.env line), to opt in)." >&2
    audit "REFUSED reason=not-opted-in selector=${selector:-<cwd-branch>}"
    exit 10 ;;
esac

command -v git >/dev/null 2>&1 || { echo "merge-on-green: required tool 'git' not on PATH" >&2; exit 11; }
command -v "$GH" >/dev/null 2>&1 || { echo "merge-on-green: required tool 'gh' not on PATH" >&2; exit 11; }

if ! himmel_repo=$(printenv HIMMEL_REPO | grep .); then
    echo "merge-on-green: HIMMEL_REPO is unset or empty — cannot resolve the anchor for check-ci.sh. This merge gate no longer trusts its own worktree sibling: set HIMMEL_REPO to the primary himmel checkout in the launching shell." >&2
    audit "REFUSED reason=no-anchor selector=${selector:-<cwd-branch>}"
    exit 19
fi
_agit() { env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE GIT_TERMINAL_PROMPT=0 git -C "$himmel_repo" "$@"; }
MOG_ANCHOR_START=""
[ ! -e "$himmel_repo/.git" ] || MOG_ANCHOR_START=$(_agit rev-parse HEAD) || MOG_ANCHOR_START=""
CHECK_CI="$himmel_repo/scripts/check-ci.sh"
if [ ! -r "$CHECK_CI" ]; then
    echo "merge-on-green: HIMMEL_REPO=$himmel_repo does not resolve to a readable scripts/check-ci.sh ($CHECK_CI) — refusing. Point HIMMEL_REPO at the primary himmel checkout." >&2
    audit "REFUSED reason=no-anchor selector=${selector:-<cwd-branch>}"
    exit 19
fi

# shellcheck source=scripts/lib/coderabbit-available.sh
# shellcheck disable=SC1091
. "$himmel_repo/scripts/lib/coderabbit-available.sh" 2>/dev/null || true
# shellcheck source=scripts/lib/merge-block-alert.sh
# shellcheck disable=SC1091
. "$himmel_repo/scripts/lib/merge-block-alert.sh" 2>/dev/null || merge_block_alert() { echo "MERGE-BLOCKED ${1:-?}#${2:-?} @${3:0:12}: ${*:4}" >&2; return 0; }
block_alert() { merge_block_alert "${nwo:-?}" "${pr_num:-?}" "${sha:-}" "$@"; }
# shellcheck source=scripts/lib/ticket-status.sh
# shellcheck disable=SC1091
. "$himmel_repo/scripts/lib/ticket-status.sh" 2>/dev/null || true
# shellcheck source=scripts/lib/go-step-record.sh
# shellcheck disable=SC1091
. "$himmel_repo/scripts/lib/go-step-record.sh" 2>/dev/null || go_step_record_title() { return 0; }
# shellcheck source=scripts/lib/flock.sh
. "$_csg_dir/../lib/flock.sh" || exit 2
_status_event() {
    bash "$himmel_repo/scripts/handover/chief-kit/worker-jira-status.sh" "$1" --event "$2" --pr "$3" ${4:+--head "$4"} \
        ${nwo:+--repo "$nwo"} >/dev/null 2>&1 || true
}
MOG_TURN_PID=""
MOG_TURN_WAITED=0
_turn_later() {
    echo "merge-on-green: not merging PR #$pr_num now: $1. Nothing was judged; run it again." >&2
    audit "SKIPPED reason=$2 repo=$nwo pr=#$pr_num sha=$sha"
    if [ -n "${MERGE_INTENT_KEY:-}" ]; then
        _merge_not_merged_row restart-turn
        _restart_row turn-later
    fi
    exit 31
}
_turn_take() {
    local dir lock word="" bound="${MERGE_TURN_WAIT:-600}"
    case "$bound" in [1-9]|[1-9][0-9]|[1-5][0-9][0-9]|600) ;; *) bound=600 ;; esac
    if [ -z "${HOME:-}" ] || ! mkdir -p "$HOME/.himmel/state" 2>/dev/null; then
        echo "merge-on-green: no state directory for the merge turn (HOME) — refusing." >&2
        audit "SKIPPED reason=turn-no-state repo=$nwo pr=#$pr_num sha=$sha"
        exit 28
    fi
    lock="$HOME/.himmel/state/merge-on-green.$owner-$name.turn.lock"
    # shellcheck source=scripts/lib/prim.sh
    dir=$(. "$_csg_dir/../lib/prim.sh" && tmpdir) || _turn_later "the merge turn's pipes cannot be made" turn-pipes
    if ! mkfifo "$dir/stay" "$dir/word"; then
        rm -rf "$dir"
        _turn_later "the merge turn's pipes cannot be made" turn-pipes
    fi
    (
        trap - EXIT
        exec 7>&-
        exec <"$dir/stay" >"$dir/word" || exit 1
        exec 9>>"$lock" || { echo cannot; exit 1; }
        if himmel_flock -n 9; then echo free
        elif himmel_flock -w "$bound" 9; then echo waited
        else echo busy; exit 1
        fi
        while kill -0 "$$" 2>/dev/null; do
            ! IFS= read -r -t 1 _ || break
        done
    ) 2>/dev/null &
    MOG_TURN_PID=$!
    exec 6>"$dir/stay" 5<"$dir/word"
    rm -rf "$dir"
    IFS= read -r word <&5 || word=""
    case "$word" in
        free) MOG_TURN_WAITED=0 ;;
        waited) MOG_TURN_WAITED=1 ;;
        busy) _turn_later "another merge held the turn for ${bound}s" turn-busy ;;
        cannot)
            echo "merge-on-green: the merge turn's lock $lock cannot be opened — refusing." >&2
            audit "SKIPPED reason=turn-no-lock repo=$nwo pr=#$pr_num sha=$sha"
            exit 28 ;;
        *) _turn_later "the merge turn's holder gave no answer" turn-holder ;;
    esac
}
_turn_release() {
    [ -n "$MOG_TURN_PID" ] || return 0
    kill "$MOG_TURN_PID" 2>/dev/null
    wait "$MOG_TURN_PID" 2>/dev/null
    exec 6>&- 5<&-
    MOG_TURN_PID=""
}
_turn_held() {
    [ -z "$MOG_TURN_PID" ] || kill -0 "$MOG_TURN_PID" 2>/dev/null \
        || _turn_later "the merge turn's holder is gone" turn-holder-dead
}

MOG_CI_RAN=0
MOG_MERGED=0
MOG_ANCHOR_OWN=0
_turn_follow() {
    [ "$MOG_ANCHOR_OWN" -eq 1 ] || return 0
    local to
    local -a cmd=(git -C "$himmel_repo" -c core.hooksPath=/dev/null pull -q --no-rebase --ff-only origin HEAD)
    for to in timeout gtimeout; do command -v "$to" >/dev/null 2>&1 && { cmd=("$to" -k 5 60 "${cmd[@]}"); break; }; done
    env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE GIT_TERMINAL_PROMPT=0 \
        "${cmd[@]}" >/dev/null 2>&1 5<&- 6>&- 7>&- \
        || echo "merge-on-green: merged PR #$pr_num, but the main folder cannot be brought up to date (see why with: git -C $himmel_repo status -sb)." >&2
}
_mog_exit_work() {
    local key title
    _turn_release
    [ "$MOG_CI_RAN" -eq 1 ] && [ "$MOG_MERGED" -eq 0 ] && [ "${WORKER_SESSION_JIRA_STATUS:-1}" != 0 ] || return 0
    case "$1" in 0|29|31) return 0 ;; esac
    declare -F ticket_key_from_title >/dev/null || return 0
    title=$("$GH_READ_BIN" pr view "$pr_num" --repo "$nwo" --json title --jq .title) || return 0
    key=$(ticket_key_from_title "$title") || return 0
    [ -z "$key" ] || _status_event "$key" ci-exit "$pr_num" "$sha"
}

_focus_mark_dirty() {
    [ -n "${HIMMEL_CONSOLE_DOC:-}" ] || return 0
    local st; st="$(dirname "$HIMMEL_CONSOLE_DOC")/focus-state"
    { [ -f "$HIMMEL_CONSOLE_DOC" ] \
        && { grep -q '^dirty=.' "$st" \
            || { { grep -v '^dirty=' "$st"; echo "dirty=$(date +%s)"; } > "$st.tmp.$$" && mv -f "$st.tmp.$$" "$st"; }; } \
        && date +%s > "$st.again"; } 2>/dev/null || true
}

_go_nothing_merged_exit() {
    [ -n "$GO_FLAG" ] && [ "$DRY_RUN" -eq 0 ] || return 0
    echo "merge-on-green: --go was given but no OPEN PR resolved (selector: ${selector:-<cwd-branch>}) — nothing merged" >&2
    audit "REFUSED reason=go-no-open-pr selector=${selector:-<cwd-branch>}"
    exit 27
}

gh_pr_view() {
    if [ -n "$selector" ]; then "$GH_READ_BIN" pr view "$selector" "$@"; else "$GH_READ_BIN" pr view "$@"; fi
}

meta=""
meta_rc=0
meta_err=$(mktemp "${TMPDIR:-/tmp}/mog-pr-meta.XXXXXX") || {
    echo "merge-on-green: could not create a scratch file for the PR query — refusing to guess. Re-run." >&2
    audit "REFUSED reason=pr-query-failed selector=${selector:-<cwd-branch>}"
    exit 13
}
meta=$(GH_READ_QUIET=1 gh_pr_view --json state,url,number,headRefOid,baseRefName,isCrossRepository,headRefName \
        --jq '"\(.state)|\(.url)|\(.number)|\(.headRefOid)|\(.baseRefName)|\(.isCrossRepository)|\(.headRefName)"' 2>"$meta_err") || meta_rc=$?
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
pr_base=${_rest%%|*}; _rest=${_rest#*|}
pr_cross=${_rest%%|*}; head_branch=${_rest#*|}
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
    case "$issue_type" in Epic|"") return 0 ;; esac
    crumb=$(_jira_breadcrumb "$repo_root" "$key" "$issue_json" \
        "PR #$pr_num ($nwo) was closed without merging; the ticket's status is re-derived from its open PRs and its owner.")
    _status_event "$key" closed "$pr_num"
    echo "merge-on-green: PR #$pr_num closed unmerged, $key breadcrumb: $crumb; status re-derived" >&2
    return 0
}

_merge_log_reachable() {
    local p=${1%/*}
    while [ -n "$p" ] && [ ! -e "$p" ] && [ ! -L "$p" ]; do
        case $p in */*) p=${p%/*} ;; *) p=. ;; esac
    done
    [ -z "$p" ] || { [ -d "$p" ] && [ -x "$p" ]; }
}
_merge_premerge_rows() {
    local log
    declare -F ts_state_dir >/dev/null || return 2
    log="$(ts_state_dir)/status-events.jsonl"
    [ -e "$log" ] || [ -L "$log" ] || { _merge_log_reachable "$log"; return; }
    jq -Rrs --arg p "$1" --arg h "$2" --arg r "${3:-}" --arg other "${4:-}" --arg all "${5:-}" \
        'reduce (split("\n")[] | fromjson? | objects | select(.event == "merge" and (.pr | tostring) == $p and .head == $h)) as $e ([];
            if $e.stage == "pre-merge" then . + [$e]
            elif $e.result == "not-merged" and $all == "" then
                map(select((.key | tostring) != ($e.key | tostring)
                    or (($e.repo // "") != "" and (.repo // "") != "" and .repo != $e.repo)))
            else . end)
        | .[]
        | ((.repo // "") == "" or .repo == $r) as $here
        | if $other == "" then
            select($here) | [(.key | tostring), (.contract | tostring), (.owed_n // "" | tostring), (.remainder // "" | tostring), (if has("owed_ids") then "=" + (.owed_ids | tostring) else "" end)] | @tsv
          else
            select(($here | not) and .contract == "no" and (.owed_n // "" | tostring) != "0") | .repo | tostring
          end' "$log"
}
_merge_premerge_count() {
    local rows
    rows=$(_merge_premerge_rows "$pr_num" "$sha" "$nwo" "" all) || return 2
    printf '%s\n' "$rows" | awk -F'\t' -v k="$1" '$1 == k && $2 == "no" { n++ } END { print n + 0 }'
}
_merge_owe_ids_ok() {
    local rest="$1," id n=0
    while [ -n "$rest" ]; do
        id=${rest%%,*}
        rest=${rest#*,}
        [ "${#id}" -eq 64 ] || return 1
        case "$id" in *[!0123456789abcdef]*) return 1 ;; esac
        n=$((n + 1))
    done
    case "$2" in
        unread) [ "$n" -eq 1 ] ;;
        ''|*[!0123456789]*) return 1 ;;
        *) [ "$n" -eq "$2" ] ;;
    esac
}
_merge_owe_missing() {
    local tool="$himmel_repo/scripts/handover/chief-kit/owed-events.py" out rc=0
    _merge_owe_ids_ok "$1" "$2" || return 2
    out=$(python3 -I "$tool" spool --missing "$1" --spool "$(ts_state_dir)/owe-spool.jsonl" --repo "$3") || rc=$?
    case "$rc" in
        0) [ -z "$out" ] || return 1; printf 0 ;;
        7) [ -n "$out" ] || return 1; printf '%s\n' "$out" | grep -c . ;;
        *) return 1 ;;
    esac
}
_merge_owe_short() {
    case "$2" in ''|*[!0123456789]*) return 1 ;; esac
    [ "$1" -lt "$2" ]
}
_merge_owe_spool() {
    local lines="" rc=0 n=0 who text spool err="" mode="${4:-}" out="" trc=0 errf done_as
    local tool="$himmel_repo/scripts/handover/chief-kit/owed-events.py"
    if [ "${PARTIAL_OWED_READ:-}" = ok ]; then
        lines=$PARTIAL_OWED_LINES
    elif [ "${PARTIAL_OWED_READ:-}" = unread ]; then
        rc=1
    elif declare -F ts_owed_lines >/dev/null; then
        lines=$(printf '%s' "${partial_body//$'\r'/}" | ts_owed_lines) || rc=$?
    else
        rc=127
    fi
    if [ "$rc" -eq 0 ]; then
        [ -n "$lines" ] || { OWE_RESULT=none; return 0; }
        n=$(printf '%s\n' "$lines" | grep -c .)
    fi
    if ! declare -F ts_state_dir >/dev/null; then
        OWE_RESULT="miss:?:write"
        echo "merge-on-green: owed spool: no state dir, so the owed lines of $1 PR #$2 were not spooled: read the PR body and add a row per owed line" >&2
        declare -F status_event >/dev/null && status_event event=owe-miss key="$1" pr="$2"
        return 0
    fi
    spool="$(ts_state_dir)/owe-spool.jsonl"
    errf=$(mktemp "${TMPDIR:-${HOME:-.}}/mog-owe-err.XXXXXX") || errf=/dev/null
    if [ "$rc" -ne 0 ]; then
        out=$(python3 -I "$tool" spool ${mode:+--if-absent} --unread --spool "$spool" --key "$1" --pr "$2" --repo "$3" 2>"$errf" </dev/null) || trc=$?
        done_as=unread
        OWE_RESULT="miss:?:write"
    else
        out=$(printf '%s\n' "$lines" | python3 -I "$tool" spool ${mode:+--if-absent} --spool "$spool" --key "$1" --pr "$2" --repo "$3" 2>"$errf") || trc=$?
        done_as="spooled:${mode:+${out%%$'\n'*}}"
        [ -n "$mode" ] || done_as="spooled:$n"
        OWE_RESULT="miss:$n:write"
    fi
    err=$(cat "$errf") || err=""
    [ "$errf" = /dev/null ] || rm -f "$errf"
    if [ "$trc" -eq 0 ]; then OWE_RESULT=$done_as; return 0; fi
    if [ "$trc" -eq 6 ] && [ -n "$mode" ]; then OWE_RESULT=present; return 0; fi
    [ -z "$err" ] || printf '%s\n' "$err" >&2
    echo "merge-on-green: owed spool: the owed lines of $1 PR #$2 were not spooled to $spool ($OWE_RESULT): add a row per owed line from the PR body" >&2
    if [ "$rc" -eq 0 ]; then
        while IFS=$'\t' read -r who _ _ text; do [ -z "$who" ] || echo "merge-on-green: owed line not spooled: $1 PR #$2: $text" >&2; done <<<"$lines"
    fi
    declare -F status_event >/dev/null && status_event event=owe-miss key="$1" pr="$2"
    return 0
}
_merge_owe_exit() {
    local state_dir="<no state directory>" count
    case "$OWE_RESULT" in
        miss:*)
            count=${OWE_RESULT#miss:}
            if declare -F ts_state_dir >/dev/null; then state_dir=$(ts_state_dir); fi
            echo "merge-on-green: PR #$pr_num merged at $sha, but its ${count%%:*} owed line(s) are not in the owe spool ($state_dir/owe-spool.jsonl): re-run this same command on this station, with the same state dir ($state_dir), to write them (exit 29)." >&2
            exit 29 ;;
    esac
    exit 0
}
_merge_owe_reconcile() {
    local rnwo row other="" o full key rest contract owed_n remainder owed_ids body brc=0 rrc=0 mrc=0 refused="" bad=0 seen=0 owed_all="" owed_rc=1 who due ask text recorded=0 missing="" spool
    local tool="$himmel_repo/scripts/handover/chief-kit/owed-events.py"
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "merge-on-green: [dry-run] PR #$pr_num is merged; a re-run without --dry-run would check that its owed lines are in the owe spool. Writing nothing."
        return 0
    fi
    rnwo=$(printf '%s' "$pr_url" | sed -n 's|^https://[^/]*/\([^/]*/[^/]*\)/pull/.*|\1|p')
    row=$(_merge_premerge_rows "$pr_num" "$sha" "$rnwo") || rrc=$?
    if [ "$rrc" -eq 0 ] && [ -z "$row" ]; then other=$(_merge_premerge_rows "$pr_num" "$sha" "$rnwo" other) || rrc=$?; fi
    if [ "$rrc" -ne 0 ]; then
        echo "merge-on-green: cannot read the status log to check PR #$pr_num's owed lines; re-run (exit 29)." >&2
        audit "OWE-RECONCILE-FAILED reason=status-log-unreadable repo=$rnwo pr=#$pr_num sha=$sha"
        exit 29
    fi
    if [ -n "$other" ]; then
        while IFS= read -r o; do
            full=$("$GH_READ_BIN" api "repos/$o" --jq .full_name </dev/null) || full=""
            [ "$full" != "$o" ] || [ "$("$GH_READ_BIN" api "repos/$o/pulls/$pr_num" --jq .head.sha </dev/null)" != "$sha" ] || continue
            if [ -n "$rnwo" ] && [ "$full" = "$rnwo" ]; then
                echo "merge-on-green: PR #$pr_num at $sha was merged as $o, and the repository is now $rnwo: its owed lines were not checked. Compare the owe spool's rows of $o with the PR body and add what is missing by hand (exit 29)." >&2
                audit "OWE-RECONCILE-FAILED reason=other-repo repo=$rnwo recorded=$o pr=#$pr_num sha=$sha"
            else
                echo "merge-on-green: PR #$pr_num at $sha: a pre-merge row names $o, and the name could not be checked against ${rnwo:-<unknown>}: its owed lines were not checked. Re-run; if it stays, compare the owe spool's rows of $o with the PR body and add what is missing by hand (exit 29)." >&2
                audit "OWE-RECONCILE-FAILED reason=repo-name-unchecked repo=$rnwo recorded=$o pr=#$pr_num sha=$sha"
            fi
            exit 29
        done < <(printf '%s\n' "$other")
    fi
    [ -n "$row" ] || return 0
    row=${row##*$'\n'}
    key=${row%%$'\t'*}
    rest=${row#*$'\t'}
    contract=${rest%%$'\t'*}
    rest=${rest#*$'\t'}
    owed_n=${rest%%$'\t'*}
    rest=${rest#*$'\t'}
    remainder=${rest%%$'\t'*}
    owed_ids=${rest#*$'\t'}
    [ "$contract" = no ] || return 0
    if [ "$owed_n" = 0 ]; then
        case "$owed_ids" in =?*) ;; *) return 0 ;; esac
        audit "OWE-RECONCILE-FAILED reason=identities-malformed repo=$rnwo pr=#$pr_num sha=$sha owed_n=0"
        echo "merge-on-green: PR #$pr_num: its pre-merge row counts no owed line but holds identities, so nothing shows that every line is in the owe spool: compare the spool with the edit history of the pull request's body and add what is missing by hand (exit 29)." >&2
        exit 29
    fi
    case "$owed_ids" in =*) recorded=1; owed_ids=${owed_ids#=} ;; esac
    body=$("$GH_READ_BIN" pr view "$pr_num" --repo "$rnwo" --json body -q .body) || brc=$?
    if [ "$brc" -ne 0 ]; then
        echo "merge-on-green: cannot read PR #$pr_num's body to check its owed lines; re-run (exit 29)." >&2
        audit "OWE-RECONCILE-FAILED reason=body-unreadable repo=$rnwo pr=#$pr_num sha=$sha"
        exit 29
    fi
    partial_key=$key
    partial_body=$body
    PARTIAL_OWED_READ=unread
    PARTIAL_OWED_LINES=""
    if declare -F ts_owed_lines >/dev/null; then
        owed_rc=0
        owed_all=$(printf '%s' "${body//$'\r'/}" | ts_owed_lines) || owed_rc=$?
    fi
    if [ "$owed_rc" -eq 0 ] && [ -n "$owed_all" ]; then
        if ! declare -F ts_owed_refused >/dev/null; then
            echo "merge-on-green: cannot check PR #$pr_num's owed lines: the anchor's scripts/lib/ticket-status.sh has no ts_owed_refused; update the anchor and re-run (exit 29)." >&2
            audit "OWE-RECONCILE-FAILED reason=no-owed-check repo=$rnwo pr=#$pr_num sha=$sha"
            exit 29
        fi
        refused=$(printf '%s\n' "$owed_all" | ts_owed_refused) || refused=""
    fi
    if [ "$owed_rc" -eq 0 ]; then PARTIAL_OWED_LINES=$owed_all; fi
    if [ -n "$refused" ]; then
        bad=1
        echo "merge-on-green: PR #$pr_num: the owed ledger cannot record these owed lines now, so they are not spooled: ${refused//$'\n'/; } — fix those lines in the PR body." >&2
        PARTIAL_OWED_LINES=""
        while IFS=$'\t' read -r who due ask text; do
            [ -z "$who" ] || ! ts_owed_text_ok "$text" "$due" || PARTIAL_OWED_LINES+="$who"$'\t'"$due"$'\t'"$ask"$'\t'"$text"$'\n'
        done <<<"$owed_all"
    fi
    if [ "$owed_n" = unread ] && [ "$recorded" -eq 0 ]; then
        recorded=1
        owed_ids=$(python3 -I "$tool" spool --identities --unread --key "$key" --pr "$pr_num" </dev/null) || owed_ids=""
    fi
    if [ "$recorded" -eq 1 ] && [ "$owed_n" != unread ] && [ "$owed_rc" -ne 0 ] \
        && missing=$(_merge_owe_missing "$owed_ids" "$owed_n" "$rnwo") && [ "$missing" = 0 ]; then
        OWE_RESULT=present
        audit "OWE-RECONCILED repo=$rnwo pr=#$pr_num sha=$sha owe=$OWE_RESULT"
        echo "merge-on-green: PR #$pr_num: every owed line recorded at the merge is in the owe spool; the lines in its body cannot be read now." >&2
        return 0
    fi
    if [ "$owed_n" = unread ] || [ "$owed_rc" -ne 0 ]; then
        _merge_owe_spool "$key" "$pr_num" "$rnwo" if-absent
        audit "OWE-RECONCILED repo=$rnwo pr=#$pr_num sha=$sha owe=$OWE_RESULT"
        case "$OWE_RESULT" in miss:*) _merge_owe_exit ;; esac
    fi
    if [ "$owed_rc" -eq 0 ] && { [ "$owed_n" != unread ] || [ -n "$PARTIAL_OWED_LINES" ]; }; then
        PARTIAL_OWED_READ=ok
        _merge_owe_spool "$key" "$pr_num" "$rnwo" if-absent
        audit "OWE-RECONCILED repo=$rnwo pr=#$pr_num sha=$sha owe=$OWE_RESULT"
        case "$OWE_RESULT" in miss:*) _merge_owe_exit ;; esac
    fi
    spool="$(ts_state_dir)/owe-spool.jsonl"
    seen=$(printf '%s\n' "$owed_all" | awk '$0 != "" { n++ } END { print n + 0 }')
    if [ "$recorded" -eq 1 ]; then
        missing=$(_merge_owe_missing "$owed_ids" "$owed_n" "$rnwo") || mrc=$?
        if [ "$mrc" -eq 2 ]; then
            bad=1
            audit "OWE-RECONCILE-FAILED reason=identities-malformed repo=$rnwo pr=#$pr_num sha=$sha owed_n=$owed_n"
            echo "merge-on-green: PR #$pr_num: its pre-merge row does not hold one identity for each owed line it counted (owed_n=$owed_n), so nothing shows that every line is in the owe spool ($spool): compare the spool with the edit history of the pull request's body and add what is missing by hand (exit 29)." >&2
        elif [ "$mrc" -ne 0 ]; then
            bad=1
            audit "OWE-RECONCILE-FAILED reason=lookup-failed repo=$rnwo pr=#$pr_num sha=$sha"
            echo "merge-on-green: PR #$pr_num: the owed lines recorded at the merge could not be looked up in the owe spool ($spool); re-run (exit 29)." >&2
        elif [ "$missing" != 0 ]; then
            bad=1
            audit "OWE-RECONCILE-MISSING repo=$rnwo pr=#$pr_num sha=$sha missing=$missing owed_n=$owed_n"
            echo "merge-on-green: PR #$pr_num: $missing of the $owed_n owed line(s) recorded at the merge are not in the owe spool ($spool). The original text is in the edit history of the pull request's body: add a step for each missing line by hand (exit 29)." >&2
        fi
    elif [ "$owed_rc" -ne 0 ]; then
        bad=1
        audit "OWE-RECONCILE-FAILED reason=lines-unreadable repo=$rnwo pr=#$pr_num sha=$sha"
        echo "merge-on-green: PR #$pr_num: the owed lines in its body cannot be read now, and its pre-merge row names none, so nothing shows that every line is in the owe spool ($spool); an unread row stands in for them. Re-run (exit 29)." >&2
    elif { [ -z "$owed_n" ] && [ "$remainder" = owed ] && [ "$seen" -eq 0 ]; } || _merge_owe_short "$seen" "$owed_n"; then
        bad=1
        audit "OWE-RECONCILE-SHORT repo=$rnwo pr=#$pr_num sha=$sha seen=$seen owed_n=${owed_n:-none}"
        echo "merge-on-green: PR #$pr_num: its body now shows $seen owed line(s), but ${owed_n:-at least 1} were counted at the merge: reconcile cannot prove every original line is in the spool; inspect the spool and add any missing row by hand (exit 29)." >&2
    fi
    [ "$bad" -eq 0 ] || exit 29
    echo "merge-on-green: PR #$pr_num: owed-line check done (owe=$OWE_RESULT)." >&2
    return 0
}

_not_open_exit() {
    echo "merge-on-green: PR is ${pr_state:-<unknown>} (not OPEN) — nothing to merge."
    if [ "$pr_state" = "CLOSED" ]; then
        _closed_nwo=$(printf '%s' "$pr_url" | sed -n 's|^https://[^/]*/\([^/]*/[^/]*\)/pull/.*|\1|p')
        [ -z "$_closed_nwo" ] || jira_closed_pr_event "$_closed_nwo" "$pr_num"
    fi
    audit "NOOP reason=pr-not-open state=${pr_state:-unknown} selector=${selector:-<cwd-branch>}"
    if [ "$pr_state" = "MERGED" ] && { [ -z "$GO_FLAG" ] || [ "$(basename "$GO_FLAG")" = "$pr_num.$sha" ]; }; then
        _merge_owe_reconcile
    fi
    if [ "$pr_state" = "MERGED" ] && [ -n "$GO_FLAG" ] && [ "$(basename "$GO_FLAG")" = "$pr_num.$sha" ]; then
        echo "merge-on-green: PR #$pr_num is already merged at $sha — nothing to do." >&2
        exit 0
    fi
    _go_nothing_merged_exit
    exit 0
}
[ "$pr_state" = OPEN ] || _not_open_exit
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

meta_shape_ok=0
meta_seps=${meta//[!|]/}
if [ "${#meta_seps}" -eq 6 ]; then
    case "$pr_cross" in true|false) meta_shape_ok=1 ;; esac
fi
if [ "$meta_shape_ok" -ne 1 ] || [ -z "$head_branch" ]; then
    echo "merge-on-green: PR metadata line is malformed (expected seven pipe-joined fields, got '$meta') — cannot certify a merge target. Re-run." >&2
    audit "REFUSED reason=malformed-meta repo=$nwo pr=#$pr_num"
    exit 13
fi

if [ "$DRY_RUN" -eq 0 ]; then
    mog_lock_dir=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || mog_lock_dir="$HOME/.himmel/state"  # swallow-ok: outside a checkout the lock lives in the state dir, and a failed open refuses below
    mog_lock="$mog_lock_dir/merge-on-green.$owner-$name.$pr_num.lock"
    if ! { mkdir -p "$mog_lock_dir" && exec 7>>"$mog_lock" && himmel_flock -n 7; } 2>/dev/null; then
        mog_holder=$(head -n 1 "$mog_lock" 2>/dev/null) || mog_holder=""  # swallow-ok: only names the holder in the refusal
        echo "merge-on-green: not pressing PR #$pr_num now: another press holds it (${mog_holder:-holder unknown}), or $mog_lock cannot be opened." >&2
        audit "SKIPPED reason=press-held repo=$nwo pr=#$pr_num sha=$sha"
        exit 28
    fi
    printf 'pid %s since %s\n' "$$" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >"$mog_lock" || echo "merge-on-green: the lock holder line was not written" >&2
    lock_meta=$(GH_READ_QUIET=1 "$GH_READ_BIN" pr view "$pr_num" --repo "$nwo" --json state,url,number,headRefOid,baseRefName,isCrossRepository,headRefName \
        --jq '"\(.state)|\(.url)|\(.number)|\(.headRefOid)|\(.baseRefName)|\(.isCrossRepository)|\(.headRefName)"' 2>/dev/null) || {
        echo "merge-on-green: cannot re-read PR #$pr_num after taking its lock — refusing to guess. Re-run." >&2
        audit "REFUSED reason=pr-query-failed repo=$nwo pr=#$pr_num"
        exit 13
    }
    if [ "${lock_meta%%|*}" != OPEN ]; then
        pr_state=${lock_meta%%|*}
        _rest=${lock_meta#*|}; _rest=${_rest#*|}; _rest=${_rest#*|}
        sha=${_rest%%|*}
        _not_open_exit
    fi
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

if [ ! -f "$CHECK_CI" ]; then
    echo "merge-on-green: check-ci.sh not found at $CHECK_CI — cannot certify green. Refusing." >&2
    audit "REFUSED reason=no-check-ci repo=$nwo pr=#$pr_num"
    exit 14
fi
# shellcheck source=scripts/lib/coderabbit-trigger-ledger.sh
# shellcheck disable=SC1091
if [ "$DRY_RUN" -eq 0 ] && . "$himmel_repo/scripts/lib/coderabbit-trigger-ledger.sh" 2>/dev/null \
    && ! cr_trigger_ledger_has "$nwo" "$pr_num" "$sha"; then
    # shellcheck disable=SC2329  # called by cr_trigger_post_review
    warn() { echo "merge-on-green: $*" >&2; }
    GH_CMD="$GH" cr_trigger_post_review "$sha" "$pr_num" "$nwo" 0 || true
fi

CR_STATE=$(cr_app_state "$PWD" 2>/dev/null) || CR_STATE=""
CR_STATE=${CR_STATE:-unknown}

CI_DEADLINE_ROUNDS=3
ci_round=0
ci_rc=7
MOG_CI_RAN=1
trap '_mog_exit_work "$?"' EXIT
"$GH" pr view "$pr_num" --repo "$nwo" --json mergeStateStatus --jq .mergeStateStatus >/dev/null 2>&1 || true
if [ "${MERGE_ON_GREEN_CI_LOOK:-1}" != 0 ]; then
    ci_rc=0
    look_start=$SECONDS
    look_settle=${CHECK_CI_SETTLE:-5}
    case "$look_settle" in
        *[!0-9]*) ;;
        *) look_settle=$((10#$look_settle + 10)); [ "$look_settle" -ge 15 ] || look_settle=15 ;;
    esac
    CHECK_CI_DISTINCT_DEADLINE=1 MERGE_WATCH_POST_GO=1 WORKER_SESSION_JIRA_STATUS=0 \
        bash "$CHECK_CI" ${selector:+"$selector"} --no-wait --settle "$look_settle" || ci_rc=$?
    echo "merge-on-green: the one check-ci look took $((SECONDS - look_start))s (exit $ci_rc)" >&2
    case "$ci_rc" in
        6|64) ci_rc=7 ;;
        2) [ "$("$GH_READ_BIN" pr view "$pr_num" --repo "$nwo" --json state,headRefOid --jq '"\(.state) \(.headRefOid)"')" != "OPEN $sha" ] || ci_rc=7 ;;
    esac
fi
while [ "$ci_rc" -eq 7 ]; do
    ci_round=$((ci_round + 1))
    ci_rc=0
    if [ -n "$selector" ]; then
        CHECK_CI_DISTINCT_DEADLINE=1 MERGE_WATCH_POST_GO=1 WORKER_SESSION_JIRA_STATUS=0 bash "$CHECK_CI" "$selector"
    else
        CHECK_CI_DISTINCT_DEADLINE=1 MERGE_WATCH_POST_GO=1 WORKER_SESSION_JIRA_STATUS=0 bash "$CHECK_CI"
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

unset -f agy_lane_role _go_agy_role_at _go_agy_role_ps _go_agy_kind _go_agy_exe _go_agy_env_has _go_agy_home_ok go_covering_go go_head_go go_earlier_nogo go_nogo_pair _go_pr_records _go_real_go_at _go_scrub _go_no_scope _go_copy _go_same 2>/dev/null || true
# shellcheck source=scripts/lib/go-gate.sh
# shellcheck disable=SC1091
if ! { [ -r "$himmel_repo/scripts/lib/go-gate.sh" ] && . "$himmel_repo/scripts/lib/go-gate.sh"; } 2>/dev/null; then
    echo "merge-on-green: cannot load scripts/lib/go-gate.sh — refusing (the Antigravity worker check must fail closed, not silently no-op)" >&2
    audit "REFUSED reason=policy-refused phase=chief-go-lib-missing repo=$nwo pr=#$pr_num sha=$sha"
    exit 17
fi
if ! declare -F agy_lane_role >/dev/null 2>&1; then
    echo "merge-on-green: scripts/lib/go-gate.sh sourced but agy_lane_role is not defined (truncated file?) — refusing (the Antigravity worker check must fail closed, not silently no-op)" >&2
    audit "REFUSED reason=policy-refused phase=chief-go-symbol-missing repo=$nwo pr=#$pr_num sha=$sha"
    exit 17
fi

for_himmel() {
    local origin
    [ ! -e "$pr_repo_root/scripts/handover/chief-kit/go.sh" ] || return 0
    [ -e "$himmel_repo/scripts/handover/chief-kit/go.sh" ] || return 1
    origin=$(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR git -C "$himmel_repo" config --local --get remote.origin.url) || origin=""
    origin=${origin%/}; origin=${origin%.git}
    case "$origin" in
        https://github.com/*) origin=${origin#https://github.com/} ;;
        ssh://git@github.com/*) origin=${origin#ssh://git@github.com/} ;;
        git@github.com:*) origin=${origin#git@github.com:} ;;
        *) origin="" ;;
    esac
    case "$origin" in */*/*|*[!A-Za-z0-9._/-]*) origin="" ;; ?*/?*) ;; *) origin="" ;; esac
    [ -z "$origin" ] || [ "$(printf '%s' "$origin" | LC_ALL=C tr '[:upper:]' '[:lower:]')" = "$(printf '%s' "$nwo" | LC_ALL=C tr '[:upper:]' '[:lower:]')" ]
}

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
    if [ -n "${HIMMEL_CONSOLE_LEG:-}" ] || [ "$(agy_lane_role)" = worker ]; then
        unset -f agy_lane_role _go_agy_role_at _go_agy_role_ps _go_agy_kind _go_agy_exe _go_agy_env_has _go_agy_home_ok go_gate _go_gate_verify chief_worker go_mac go_key_file go_resolve_root _go_in_harness go_covering_go go_head_go go_earlier_nogo go_nogo_pair _go_pr_records _go_real_go_at _go_scrub _go_no_scope _go_copy _go_same 2>/dev/null || true
        # shellcheck source=scripts/lib/go-gate.sh
        # shellcheck disable=SC1091
        { . "$himmel_repo/scripts/lib/go-gate.sh" 2>/dev/null && declare -F chief_worker >/dev/null 2>&1; } \
            || solo_refuse solo-chief-worker "the chief-worker marker cannot be read"
        ! chief_worker || solo_refuse solo-chief-worker "a chief worker merges only on its chief's GO"
    fi
    ! for_himmel || solo_refuse solo-himmel-clone "this checkout carries chief-kit/go.sh, or the anchor does and its origin does not name a github.com repo other than $nwo, so this is the himmel clone, which merges only on a GO"
    SOLO_TAG=" mode=solo"
fi

GO_CONTRACT=""
MOG_LEGACY_GO_SUNSET_EPOCH=1797120000
is_worker=1
nogo_scope=""
MOG_GO_USED=0
MOG_GO_BYTES=""
if [ -n "${HIMMEL_CONSOLE_LEG:-}" ] || [ -n "$GO_FLAG" ] || [ "$(agy_lane_role)" = worker ]; then
    unset -f agy_lane_role _go_agy_role_at _go_agy_role_ps _go_agy_kind _go_agy_exe _go_agy_env_has _go_agy_home_ok go_gate _go_gate_verify chief_worker go_mac go_key_file go_resolve_root _go_in_harness go_covering_go go_head_go go_earlier_nogo go_nogo_pair _go_pr_records _go_real_go_at _go_scrub _go_no_scope _go_copy _go_same 2>/dev/null || true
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
if [ "$is_worker" -eq 0 ] && [ -z "$GO_FLAG" ] && for_himmel; then
    echo "merge-on-green: PR #$pr_num at $sha is a himmel change, and it merges only on a GO. Run go.sh --contract yes|no $pr_num $sha, then merge-on-green.sh $pr_num --go <GO file>." >&2
    audit "REFUSED reason=policy-refused phase=himmel-go repo=$nwo pr=#$pr_num sha=$sha"
    exit 17
fi
if [ "$is_worker" -eq 1 ] || [ -n "$GO_FLAG" ]; then
    go_root=""
    # shellcheck source=scripts/lib/handover-path.sh
    # shellcheck disable=SC1091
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
    MOG_GO_USED=1
    [ ! -r "$go_file" ] || MOG_GO_BYTES=$(cat "$go_file"; printf x)
    go_reason=$(_go_gate_verify "$pr_num" "$sha" "$go_root" "$nwo") || go_rc=$?
    if [ "$go_rc" -ne 0 ]; then
        if [ -z "$go_reason" ]; then
            go_reason="go_gate for PR #$pr_num at $sha returned an unexpected exit code ($go_rc) — this is a chief-spawned worker; send READY to your chief and wait for GO"
        fi
        echo "merge-on-green: $go_reason" >&2
        audit "REFUSED reason=policy-refused phase=chief-go repo=$nwo pr=#$pr_num sha=$sha go=$go_file"
        exit 17
    fi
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
    nogo_git="${pr_repo_root:-$himmel_repo}" nogo_scope="" nogo_rc=0 nogo_nwo=""
    unset -f go_head_nogo 2>/dev/null || true
    # shellcheck source=scripts/lib/go-head-nogo.sh
    # shellcheck disable=SC1091
    if ! . "$himmel_repo/scripts/lib/go-head-nogo.sh" 2>/dev/null || ! declare -F go_head_nogo >/dev/null 2>&1 \
            || ! declare -F go_earlier_nogo >/dev/null 2>&1 || ! declare -F go_nogo_pair >/dev/null 2>&1 \
            || ! declare -F go_verdict_scope >/dev/null 2>&1 || ! declare -F _go_in_harness >/dev/null 2>&1; then
        nogo_why="cannot load go_head_nogo from the anchor's scripts/lib/go-head-nogo.sh and go-gate.sh, so a judge NO-GO at this head cannot be ruled out"
        nogo_rc=2
    elif [ -n "$pr_repo_root" ] && ! _go_in_harness "$pr_repo_root" "$himmel_repo"; then
        nogo_nwo=$nwo
        nogo_scope=$(go_verdict_scope "$himmel_repo" "$nwo") || nogo_scope=""
    else
        nogo_scope=$(go_verdict_scope "$himmel_repo") || nogo_scope=""
    fi
    if [ "$nogo_rc" -eq 0 ] && [ -z "$nogo_scope" ]; then
        nogo_why="the verdict scope for $nwo cannot be resolved, so a judge NO-GO at this head cannot be ruled out"
        nogo_rc=2
    fi
    [ "$nogo_rc" -ne 0 ] || nogo_why=$(go_nogo_pair "$go_root" "$nogo_scope" "$pr_num" "$nogo_git" "$sha" "$himmel_repo" "$nogo_nwo") || nogo_rc=$?
    nogo_do="the GO does not stand over a judge NO-GO; send READY to your chief for a new judge round"
    [ "$nogo_rc" -eq 1 ] || nogo_do="the verdicts could not be read, so nothing was judged; fix that read and re-run, or send BLOCKED to your chief"
    if [ "$nogo_rc" -ne 0 ]; then
        echo "merge-on-green: PR #$pr_num at $sha: $nogo_why — $nogo_do." >&2
        audit "REFUSED reason=policy-refused phase=chief-go-nogo repo=$nwo pr=#$pr_num sha=$sha go=$go_file"
        exit 17
    fi
    go_trust="$go_reason"
    if [ -n "$go_trust" ]; then
        carry_repo=""
        [ -z "$pr_repo_root" ] || _go_in_harness "$pr_repo_root" "$himmel_repo" || carry_repo="$nwo"
        carry_base=""
        if [ -e "$go_root/$nogo_scope/verdicts/$go_trust/delta-noop-$sha.md" ]; then
            carry_base=$("$GH_READ_BIN" pr view "$pr_num" --repo "$nwo" --json baseRefOid --jq '.baseRefOid' 2>/dev/null) || carry_base=""  # swallow-ok: an unread base is refused by go_carry_gate
        fi
        if ! carry_why=$(go_carry_gate "$go_root" "$nogo_scope" "$go_trust" "$pr_num" "$sha" "$nogo_git" "$himmel_repo" "$carry_repo" "$carry_base"); then
            echo "merge-on-green: PR #$pr_num at $sha: the GO rests on a carry record that does not hold: $carry_why — ask your chief for a judge at this head and a fresh GO." >&2
            audit "REFUSED reason=policy-refused phase=chief-go-carry repo=$nwo pr=#$pr_num sha=$sha go=$go_file"
            exit 17
        fi
    fi
    if ! GO_CONTRACT=$(go_gate_contract "$pr_num" "$sha" "$go_root" "$nwo"); then
        echo "merge-on-green: PR #$pr_num at $sha: the GO file ($go_file) contract cannot be verified — the chief re-runs go.sh $pr_num $sha." >&2
        audit "REFUSED reason=policy-refused phase=chief-go-contract repo=$nwo pr=#$pr_num sha=$sha go=$go_file"
        exit 17
    fi
    case "$GO_CONTRACT" in
        legacy)
            go_now=$(date -u +%s) || go_now=""
            case "${MERGE_ON_GREEN_NOW_EPOCH:-}" in ''|*[!0-9]*) ;; *) [ -n "$go_now" ] && [ "${#MERGE_ON_GREEN_NOW_EPOCH}" -le 15 ] && [ "$MERGE_ON_GREEN_NOW_EPOCH" -gt "$go_now" ] && go_now=$MERGE_ON_GREEN_NOW_EPOCH ;; esac
            if ! [ "$go_now" -lt "$MOG_LEGACY_GO_SUNSET_EPOCH" ] 2>/dev/null; then
                echo "merge-on-green: PR #$pr_num at $sha: legacy GO without contract; re-run go.sh --contract yes|no $pr_num $sha." >&2
                audit "REFUSED reason=policy-refused phase=chief-go-legacy repo=$nwo pr=#$pr_num sha=$sha go=$go_file"
                exit 17
            fi ;;
        yes) JIRA_TRANSITION_OPT_IN=1 ;;
        no)
            if _truthy "$JIRA_TRANSITION_OPT_IN"; then
                echo "merge-on-green: PR #$pr_num at $sha: the GO is contract=no but --jira-transition says contract=yes — refusing. Drop the flag, or the chief re-runs go.sh --contract yes." >&2
                audit "REFUSED reason=policy-refused phase=chief-go-contract-flag repo=$nwo pr=#$pr_num sha=$sha go=$go_file go-contract=no flag=yes"
                exit 17
            fi ;;
    esac
    echo "merge-on-green: GO evidence: file=$go_file pr=$pr_num head=$sha trust=${go_trust:-none} contract=$GO_CONTRACT mac=verified" >&2
fi

trust_refuse() {
    echo "merge-on-green: trust-path gate: $2 — not merging." >&2
    audit "REFUSED reason=trust-path phase=$1 repo=$nwo pr=#$pr_num sha=$sha"
    exit 21
}
unset -f agy_lane_role _go_agy_role_at _go_agy_role_ps _go_agy_kind _go_agy_exe _go_agy_env_has _go_agy_home_ok go_gate _go_gate_verify go_trust_gate go_trust_id_ok trust_path_check chief_worker go_mac go_key_file go_resolve_root _go_in_harness go_fixred_gate go_fixred_file go_stop_file pr_files go_covering_go go_head_go go_earlier_nogo go_nogo_pair _go_pr_records _go_real_go_at _go_scrub _go_no_scope _go_copy _go_same 2>/dev/null || true
# shellcheck source=scripts/lib/go-gate.sh
# shellcheck disable=SC1091
if ! . "$himmel_repo/scripts/lib/go-gate.sh" 2>/dev/null || ! declare -F trust_path_check >/dev/null 2>&1 \
        || ! declare -F go_trust_gate >/dev/null 2>&1; then
    trust_refuse go-lib "cannot load trust_path_check and go_trust_gate from the anchor's scripts/lib/go-gate.sh"
fi
[ "$DRY_RUN" -eq 1 ] || _turn_take
trust_rc=0
trust_out=$(GH_READ_QUIET=1 GH="$GH_READ_BIN" trust_path_check "$nwo" "$pr_num" "$sha" "$default_branch" "$himmel_repo") || trust_rc=$?
if [ "$trust_rc" -ne 0 ] && [ "${trust_out%% *}" = "anchor" ] && [ "$DRY_RUN" -eq 0 ]; then
    ff_before=$(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE git -C "$himmel_repo" rev-parse HEAD) || ff_before=""
    ff_msg=$(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE GIT_TERMINAL_PROMPT=0 \
        git -C "$himmel_repo" -c core.hooksPath=/dev/null pull -q --no-rebase --ff-only origin HEAD 2>&1 7>&-) \
        || echo "merge-on-green: anchor fast-forward failed: ${ff_msg:0:300}" >&2
    ff_after=$(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE git -C "$himmel_repo" rev-parse HEAD) || ff_after=""
    if [ -n "$ff_after" ] && [ "$ff_after" != "$ff_before" ]; then
        audit "ANCHOR fast-forwarded repo=$nwo pr=#$pr_num from=${ff_before:0:12} to=${ff_after:0:12}"
        _turn_release
        exec 7>&-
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

_turn_after_wait() {
    local tip="" moved=0 foreign=0 url="" names list state="" i look_rc=0
    if [ -e "$himmel_repo/.git" ]; then
        foreign=1
        if url=$(_agit config --local --get remote.origin.url); then
            url=${url%/}
            url=$(printf '%s' "${url%.git}" | LC_ALL=C tr '[:upper:]' '[:lower:]')
            case "$url" in *[/:]"$(printf '%s' "$nwo" | LC_ALL=C tr '[:upper:]' '[:lower:]')") foreign=0; MOG_ANCHOR_OWN=1 ;; esac
            tip=$(_agit ls-remote origin HEAD) || tip=""
            tip=${tip%%$'\t'*}
            [[ "$tip" =~ ^[0-9a-f]{40,64}$ ]] || _turn_later "main's tip cannot be read from origin" turn-tip-unread
            [ -n "$MOG_ANCHOR_START" ] || _turn_later "the anchor's HEAD could not be read at the start" turn-start-unread
            if [ "$tip" != "$MOG_ANCHOR_START" ] && ! _agit merge-base --is-ancestor "$tip" "$MOG_ANCHOR_START" 2>/dev/null; then
                moved=1
            fi
        fi
    fi
    [ "$MOG_TURN_WAITED" -eq 1 ] || [ "$moved" -eq 1 ] || [ "$foreign" -eq 1 ] || return 0
    if [ "$moved" -eq 1 ]; then
        _agit -c core.hooksPath=/dev/null pull -q --no-rebase --ff-only origin HEAD >/dev/null 2>&1 5<&- 6>&- 7>&- \
            || _turn_later "the main folder cannot be brought up to date (see why with: git -C $himmel_repo status -sb)" turn-ff-failed
        tip=$(_agit rev-parse HEAD) || _turn_later "the anchor's new HEAD cannot be read" turn-head-unread
        names=$(_agit diff --no-renames --name-only "$MOG_ANCHOR_START" "$tip") \
            || _turn_later "what main changed cannot be read" turn-diff-failed
        if [ -n "$names" ]; then
            list=$(_agit show "$MOG_ANCHOR_START:scripts/ci/ci-trust-paths.txt" && _agit show "$tip:scripts/ci/ci-trust-paths.txt") \
                || _turn_later "the trust list cannot be read" turn-list-unread
            list=$(printf '%s\n' "$list" | grep -vE '^[[:space:]]*(#|$)')
            i=0
            grep -qE -f <(printf '%s\n' "$list") <<<"$names" || i=$?
            [ "$i" -eq 1 ] || _turn_later "a trust-listed file changed on main while this run waited" turn-gate-code-old
        fi
    fi
    for i in 1 2 3 4 5 6 7 8 9 10; do
        state=$("$GH" pr view "$pr_num" --repo "$nwo" --json mergeStateStatus --jq .mergeStateStatus) || state=""
        [ "$state" = UNKNOWN ] || break
        "${MERGE_ON_GREEN_SLEEP_CMD:-sleep}" 3
    done
    CHECK_CI_DISTINCT_DEADLINE=1 MERGE_WATCH_POST_GO=1 WORKER_SESSION_JIRA_STATUS=0 \
        bash "$CHECK_CI" ${selector:+"$selector"} --no-wait --settle 0 || look_rc=$?
    case "$look_rc" in
        0) GATE_GREEN_EPOCH=$(date -u +%s) ;;
        6|7|64) _turn_later "check-ci's last look is not settled (exit $look_rc)" turn-look-pending ;;
        2)
            state=$("$GH_READ_BIN" pr view "$pr_num" --repo "$nwo" --json state,headRefOid --jq '"\(.state) \(.headRefOid)"') \
                || _turn_later "the pull request cannot be read after check-ci's last look" turn-look-unread
            [ "$state" != "OPEN $sha" ] \
                || _turn_later "check-ci's last look could not be evaluated" turn-look-unread
            echo "merge-on-green: PR #$pr_num is no longer open at $sha — not merging." >&2
            audit "REFUSED reason=gate-not-green gate=check-ci:2 phase=turn-look repo=$nwo pr=#$pr_num sha=$sha"
            exit 14 ;;
        5)
            echo "merge-on-green: GitHub-blocked — check-ci reported a required check missing or the required set unreadable (exit 5) — not merging." >&2
            block_alert "a required check never reported or the required set is unreadable (check-ci exit 5)"
            audit "REFUSED reason=github-blocked phase=turn-look rule=required-check gate=check-ci:5 repo=$nwo pr=#$pr_num sha=$sha"
            exit 18 ;;
        *)
            echo "merge-on-green: check-ci gate did not pass (exit $look_rc) after the wait — not merging. Address the gate, then re-run." >&2
            audit "REFUSED reason=gate-not-green gate=check-ci:$look_rc phase=turn-look repo=$nwo pr=#$pr_num sha=$sha"
            exit 14 ;;
    esac
}
[ "$DRY_RUN" -eq 1 ] || _turn_after_wait

main_red_unknown() {
    mr_unknown=1
    echo "MAIN-RED advisory: $1 — PR #$pr_num's own CI is green, so this does not block it." >&2
    audit "MAIN-RED main-red=unknown repo=$nwo pr=#$pr_num sha=$sha $2"
}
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
mr_rc=0 mr_unknown=0
mr_rows=$("$GH_READ_BIN" run list --repo "$nwo" --branch "$default_branch" --workflow CI --limit 50 \
    --json databaseId,conclusion,status,event,headSha,createdAt,attempt \
    --jq '.[] | "\(.databaseId)|\(.status)|\(.conclusion)|\(.event)|\(.headSha)|\(.attempt // 1)"' 2>/dev/null) || mr_rc=$?
[ "$mr_rc" -eq 0 ] || { mr_rows=""; main_red_unknown "cannot read $nwo's $default_branch CI runs (gh run list exit $mr_rc), so main's state is unverified" "phase=run-list rc=$mr_rc"; }
mr_run="" mr_conc="" mr_head="" mr_base="" mr_att="" mr_seen=0 mr_limit=50 mr_fix=0
while IFS='|' read -r mr_id mr_status mr_c mr_ev mr_sha mr_attn; do
    [ -n "$mr_id" ] || continue
    mr_seen=$((mr_seen + 1))
    case "$mr_ev" in schedule | workflow_dispatch | push) ;; *) continue ;; esac
    mr_prev=""
    if [ "$mr_status" != completed ]; then
        [ -z "$mr_run" ] || continue
        case "$mr_attn" in "" | *[!0-9]* | 0 | 1) continue ;; esac
        mr_prev=$((mr_attn - 1)) mr_prc=0
        mr_c=$("$GH_READ_BIN" run view "$mr_id" --repo "$nwo" --attempt "$mr_prev" --json conclusion --jq .conclusion) || mr_prc=$?
        [ "$mr_prc" -eq 0 ] || { main_red_unknown "main-pending: CI run $mr_id is being re-run and its previous attempt $mr_prev cannot be read (gh run view exit $mr_prc), so main's state is unverified" "run=$mr_id attempt=$mr_prev phase=attempt rc=$mr_prc"; break; }
    fi
    case "$mr_c" in cancelled | skipped | null | "") continue ;; esac
    if [ -n "$mr_run" ]; then mr_base=$mr_sha; break; fi
    mr_run=$mr_id mr_conc=$mr_c mr_head=$mr_sha mr_att=$mr_prev
done <<< "$mr_rows"
if [ -z "$mr_run" ] && [ "$mr_unknown" -eq 0 ] && [ "$mr_seen" -ge "$mr_limit" ]; then
    main_red_unknown "the last $mr_seen $default_branch CI runs hold no completed non-cancelled run, so main's state is unverified" "phase=run-list seen=$mr_seen"
fi
if [ -z "$mr_run" ]; then
    [ "$mr_unknown" -eq 1 ] || audit "MAIN-RED main-red=no-completed-run repo=$nwo pr=#$pr_num sha=$sha branch=$default_branch"
elif [ "$mr_conc" != success ]; then
    mr_range="${mr_base:0:12}..${mr_head:0:12}"
    [ -n "$mr_base" ] || mr_range="(previous run outside the listed window)..${mr_head:0:12}"
    mr_what="main's latest completed CI run $mr_run is $mr_conc"
    [ -z "$mr_att" ] || mr_what="main's CI run $mr_run is being re-run and its previous attempt $mr_att ended $mr_conc"
    mr_ok="" mr_log="" mr_log_rc=-1 mr_msgs="" mr_rc=0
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
                [ "$mr_log_rc" -eq 0 ] || continue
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
            echo "MAIN-RED advisory: $mr_what (covers $mr_range${mr_list:+; failed suites: ${mr_list//,/, }}) — PR #$pr_num's own CI is green, so main's red does not block it; a green merge onto a red main still means fix main first" >&2
            audit "MAIN-RED main-red-advisory repo=$nwo pr=#$pr_num sha=$sha run=$mr_run conclusion=$mr_conc range=$mr_range via=advisory${mr_cls:+ class=$mr_cls}${mr_list:+ suites=$mr_list}${mr_att:+ attempt=$mr_att}${mr_cread}"
        fi
        mr_fix=1
    fi
fi

MERGE_INTENT_KEY=""
IC_ENTERED=0 IC_ISSUED=0 IC_RECEIPTED=0 IC_VERDICTS="" IC_RUN="" IC_TIP="-" IC_BOUND=300 IC_CMD_T=0 IC_RESULT="" IC_LIVE=""
_ic_receipt_once() {
    [ "$IC_ENTERED" -eq 1 ] && [ "$IC_RECEIPTED" -eq 0 ] || return 0
    local reason="${1:-exit-unreceipted}" result="${2:-}" merged="${3:-}"
    # shellcheck disable=SC2034 # read by the sourced interaction-call lib
    INTERACTION_VIA=merge-on-green INTERACTION_RUN="$IC_RUN"
    if [ -n "$result" ]; then
        IC_RECEIPTED=1
        interaction_receipt merge-on-green "$IC_RUN" "$pr_num" "$sha" "${IC_VERDICTS:--}" "$result" "$reason" "$merged" || true
    elif [ "$IC_ISSUED" -eq 0 ]; then
        IC_RECEIPTED=1
        interaction_receipt merge-on-green "$IC_RUN" "$pr_num" "$sha" - not-merged "$reason" || true
    else
        interaction_confirm "$nwo" "$pr_num" "$sha" "$pr_base" "$IC_VERDICTS" "$reason" || true
        IC_RECEIPTED=1
    fi
    return 0
}
# shellcheck disable=SC2329 # invoked via trap EXIT
_ic_exit_trap() {
    local rc=$?
    [ "$IC_ISSUED" -eq 0 ] || _ic_receipt_once exit-unreceipted
    _mog_exit_work "$rc"
    exit "$rc"
}
_ic_cmd_begin() {
    [ "$IC_ENTERED" -eq 1 ] || return 0
    IC_CMD_T=$(date +%s)
    IC_ISSUED=1
    IC_VERDICTS="${IC_VERDICTS:+$IC_VERDICTS,}uncertain@$IC_CMD_T"
}
_ic_cmd_end() {
    [ "$IC_ENTERED" -eq 1 ] || return 0
    local v
    v=$(interaction_cmd_verdict "$1" "$2")
    IC_VERDICTS="${IC_VERDICTS%uncertain@"$IC_CMD_T"}$v@$IC_CMD_T"
}
_merge_not_merged_row() {
    _ic_receipt_once "$1"
    [ -n "$MERGE_INTENT_KEY" ] || return 0
    status_event event=merge key="$MERGE_INTENT_KEY" pr="$pr_num" head="$sha" repo="$nwo" result=not-merged stage="$1" || true
}
RESTART_ACTIVE=0
RESTART_POLLS_RUN=0
RESTART_NAMES=""
_restart_row() {
    [ "$RESTART_ACTIVE" -eq 1 ] && [ -n "$MERGE_INTENT_KEY" ] || return 0
    status_event event=merge-restart key="$MERGE_INTENT_KEY" pr="$pr_num" head="$sha" result="$1" polls="$RESTART_POLLS_RUN" checks="$RESTART_NAMES" || true
}

_anchor_origin_nwo() {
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
    printf '%s' "$url" | LC_ALL=C tr '[:upper:]' '[:lower:]'
}
sr_other_repo() {
    local o
    o=$(_anchor_origin_nwo) || return 1
    [ "$o" != "$(printf '%s' "$nwo" | LC_ALL=C tr '[:upper:]' '[:lower:]')" ]
}
sr_same_repo() {
    local o
    o=$(_anchor_origin_nwo) || return 1
    [ "$o" = "$(printf '%s' "$nwo" | LC_ALL=C tr '[:upper:]' '[:lower:]')" ]
}
_recheck_head() {
    local ns="$1" errf="$2" pull="$3" fb="" br="" got fmt
    rh_audit="head_ref=pull" rh_msg="" rh_detail=""
    [ "$pull" != "$sha" ] || return 0
    if [ "$pr_cross" != false ]; then fb="cross-repo"
    elif ! sr_same_repo; then fb="other-repo"
    else
        fmt=$(git -C "$himmel_repo" check-ref-format --branch "$head_branch" 2>&1) || fmt=""
        if [ -z "$fmt" ] || [ "$fmt" != "$head_branch" ]; then fb="bad-ref-name"
        elif ! git -C "$himmel_repo" fetch --no-tags --quiet origin "+refs/heads/$head_branch:$ns/head" >/dev/null 2>"$errf"; then fb="fetch-failed"
        else
            got=$(git -C "$himmel_repo" rev-parse --verify --quiet "$ns/head^{commit}") || got=""
            [ "$got" = "$sha" ] || { fb="branch-mismatch"; br="$got"; }
        fi
    fi
    if [ -n "$fb" ]; then
        rh_msg="PR #$pr_num's head on origin is ${pull:0:12}, not the certified ${sha:0:12}, so the recheck would not judge the head being merged"
        rh_detail="phase=head-moved fetched=$pull fallback=$fb${br:+ branch=$br}"
        return 1
    fi
    rh_audit="head_ref=branch pull=$pull"
    echo "merge-on-green: $4: refs/pull/$pr_num/head is stale at ${pull:0:12}; PR #$pr_num's head ${sha:0:12} taken from refs/heads/$head_branch" >&2
    return 0
}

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
    _recheck_head "$bp_ns" "$bp_tmp/fetch-branch.err" "$bp_head" "plugin-bump gate" || bump_refuse "$rh_msg" "$rh_detail"
    bp_head=$sha
    mkdir -p "$bp_tmp/checker/scripts/lib" "$bp_tmp/work" || bump_refuse "cannot lay out the scratch checker" "phase=scratch"
    for bp_blob in scripts/check-plugin-drift.sh scripts/lib/vm-mode.sh; do
        git -C "$himmel_repo" show "$bp_base:$bp_blob" > "$bp_tmp/checker/$bp_blob" 2>/dev/null \
            || bump_refuse "cannot read $bp_blob at the base tip ${bp_base:0:12}" "phase=checker-blob blob=$bp_blob"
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
    audit "PLUGIN-BUMP ok repo=$nwo pr=#$pr_num sha=$sha base=$bp_base${bp_equal:+ equal=$bp_equal} $rh_audit"
fi
}
_plugin_bump_gate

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
    _recheck_head "$sr_ns" "$sr_tmp/fetch-branch.err" "$sr_head" "static re-check" || static_refuse "$rh_msg" "$rh_detail"
    sr_head=$sha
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
        audit "STATIC-RECHECK skipped reason=conflict repo=$nwo pr=#$pr_num sha=$sha base=$sr_base secs=$sr_secs $rh_audit"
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
        audit "STATIC-RECHECK ok repo=$nwo pr=#$pr_num sha=$sha base=$sr_base secs=$sr_secs${sr_skipped:+ skipped=$sr_skipped} $rh_audit"
        sr_cleanup
    fi
fi

_ic_refuse() {
    local why="${IC_REASON:-unknown}"
    echo "merge-on-green: the interaction gate refused PR #$pr_num ($why) at $1 — not merging." >&2
    _merge_not_merged_row interaction-refused
    _restart_row interaction-refused
    audit "REFUSED reason=interaction:$why phase=$1 repo=$nwo pr=#$pr_num sha=$sha"
    exit 30
}
_ic_bound_for() {
    local b="$1" left
    if [ "$3" -eq 1 ]; then
        left=$(( RESTART_DEADLINE_EPOCH - $(date -u +%s) - $2 ))
        [ "$left" -ge 1 ] || return 1
        [ "$left" -ge "$b" ] || b=$left
    fi
    printf '%s' "$b"
}
_ic_late_step() {
    [ "$IC_ENTERED" -eq 1 ] || return 0
    local retry="$1" pre="" rc=0 b
    [ "$retry" -eq 0 ] || pre=retry-
    if [ "$IC_TIP" != - ]; then
        b=$(_ic_bound_for 10 12 "$retry") || _restart_end_deadline
        interaction_tip_check merge-on-green "$IC_RUN" "${pre}late-tip" "$pr_num" "$sha" "$IC_TIP" "$b" || rc=$?
        [ "$rc" -ne 30 ] || _ic_refuse "${pre}late"
        [ "$rc" -ne 0 ] || return 0
        rc=0
    fi
    b=$(_ic_bound_for "$IC_BOUND" 15 "$retry") || _restart_end_deadline
    interaction_call merge-on-green "$IC_RUN" "${pre}late" "$nwo" "$pr_num" "$sha" "$pr_base" "$b" || rc=$?
    [ -z "$IC_AUDIT" ] || audit "$IC_AUDIT"
    [ "$rc" -eq 0 ] || _ic_refuse "${pre}late"
    if [ "$IC_RESULT" = pass ]; then IC_TIP=$IC_LIVE; else IC_TIP=-; fi
}
_ic_final_step() {
    [ "$IC_ENTERED" -eq 1 ] || return 0
    local retry="$1" pre="" rc=0 b
    [ "$retry" -eq 0 ] || pre=retry-
    b=$(_ic_bound_for 10 12 "$retry") || _restart_end_deadline
    interaction_tip_check merge-on-green "$IC_RUN" "${pre}final" "$pr_num" "$sha" "$IC_TIP" "$b" || rc=$?
    [ "$rc" -eq 0 ] || _ic_refuse "${pre}final"
}
ic_loaded=0
# shellcheck source=scripts/lib/interaction-call.sh
# shellcheck disable=SC1091
if [ -r "$himmel_repo/scripts/lib/interaction-call.sh" ] && . "$himmel_repo/scripts/lib/interaction-call.sh" 2>/dev/null && declare -F interaction_call >/dev/null 2>&1; then
    ic_loaded=1
fi
if [ "$ic_loaded" -eq 0 ]; then
    if [ -e "$himmel_repo/scripts/handover/chief-kit/go.sh" ] && ! sr_other_repo; then
        echo "merge-on-green: the interaction library cannot be loaded from $himmel_repo — refusing." >&2
        audit "REFUSED reason=interaction:gate-unavailable phase=early repo=$nwo pr=#$pr_num sha=$sha"
        exit 30
    fi
else
    case "${MERGE_INTERACTION_TIMEOUT:-}" in
        ''|*[!0-9]*) IC_BOUND=300 ;;
        *) IC_BOUND=$((10#$MERGE_INTERACTION_TIMEOUT)); { [ "$IC_BOUND" -ge 1 ] && [ "$IC_BOUND" -le 300 ]; } || IC_BOUND=300 ;;
    esac
    IC_RUN="$(date +%s).$$"
    # shellcheck disable=SC2034 # read by the sourced interaction-call lib
    INTERACTION_STATIC_BASE="${sr_base:-}"
    # shellcheck disable=SC2034 # read by the sourced interaction-call lib
    [ "$DRY_RUN" -eq 0 ] || INTERACTION_CALL_DRY=1
    ic_rc=0
    interaction_call merge-on-green "$IC_RUN" early "$nwo" "$pr_num" "$sha" "$pr_base" "$IC_BOUND" || ic_rc=$?
    [ -z "$IC_AUDIT" ] || audit "$IC_AUDIT"
    if [ "$IC_RESULT" != skip ]; then
        IC_ENTERED=1
        trap _ic_exit_trap EXIT
    fi
    if [ "$ic_rc" -ne 0 ]; then
        echo "merge-on-green: the interaction gate refused PR #$pr_num (${IC_REASON:-unknown}) at early — not merging." >&2
        audit "REFUSED reason=interaction:${IC_REASON:-unknown} phase=early repo=$nwo pr=#$pr_num sha=$sha"
        exit 30
    fi
    if [ "$IC_RESULT" = pass ]; then IC_TIP=$IC_LIVE; else IC_TIP=-; fi
fi

MARKER_RESULT="not-attempted"
clear_cr_marker_for_branch() {
    local branch="$1"
    MARKER_RESULT="not-attempted"
    [ -n "$branch" ] || { MARKER_RESULT="no-head-branch"; return 0; }

    local common
    common=$(git rev-parse --git-common-dir 2>/dev/null) || { MARKER_RESULT="no-repo"; return 0; }
    [ -n "$common" ] || { MARKER_RESULT="no-repo"; return 0; }
    if [ ! -f "$common/cr-pending/$branch" ]; then MARKER_RESULT="absent"; return 0; fi

    local clearer="$himmel_repo/scripts/cr/clear-review-marker.sh"
    if [ ! -f "$clearer" ]; then
        MARKER_RESULT="no-clearer"
        echo "merge-on-green: clear-review-marker.sh not found at $clearer — the CR marker for '$branch' stays pending." >&2
        return 0
    fi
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
[ "$DRY_RUN" -eq 1 ] || clear_cr_marker_for_branch "$head_branch"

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

fresh_title_meta=$("$GH_READ_BIN" pr view "$pr_num" --repo "$nwo" --json title,author --jq '"\(.title)\t\(.author.login // "")"' 2>/dev/null || true)
fresh_title=${fresh_title_meta%%$'\t'*}
fresh_title_author=${fresh_title_meta#*$'\t'}
if [ -z "$fresh_title" ]; then
    echo "merge-on-green: cannot re-verify PR #$pr_num's title right before merging — refusing. Re-run." >&2
    audit "REFUSED reason=title-undeterminable repo=$nwo pr=#$pr_num"
    exit 20
fi
if ! title_err=$(TICKET_ID_AUTHOR="$fresh_title_author" TICKET_ID_TRUSTED_AUTHOR="$fresh_title_author" "$himmel_repo/scripts/lib/check-pr-title.sh" "$fresh_title" 2>&1); then
    echo "merge-on-green: PR #$pr_num's title fails the conventional-commit + ticket gate — refusing (this would land as main's commit subject verbatim). $title_err" >&2
    audit "REFUSED reason=title-gate-failed title=$fresh_title repo=$nwo pr=#$pr_num"
    exit 20
fi

_merge_contract() {
    local brief=""
    MERGE_ROW_CONTRACT=no
    if _truthy "${JIRA_TRANSITION_OPT_IN:-}"; then MERGE_ROW_CONTRACT=yes; fi
    if [ -n "${WORKER_SESSION_DOC:-}" ] && [ -r "$WORKER_SESSION_DOC" ]; then
        brief=$(sed -nE '/^## Results/q; s/^> \*\*Completes ticket:\*\* (yes|no)[[:space:]]*$/\1/p' "$WORKER_SESSION_DOC" | sort | head -n 1)
    fi
    [ "$brief" != no ] || MERGE_ROW_CONTRACT=no
    case "$GO_CONTRACT" in yes|no) MERGE_ROW_CONTRACT=$GO_CONTRACT ;; esac
    MERGE_ROW_BRIEF="$brief"
}


_pr_remainder_answer() {
    local reader="$himmel_repo/scripts/lib/pr_remainder.py"
    [ -f "$reader" ] || return 3
    printf '%s' "${2//$'\r'/}" | python3 -I "$reader" "$1" 2>/dev/null
}
_partial_refuse() {
    _merge_not_merged_row restart-gate-3d
    _restart_row regate-refused
    exit "$1"
}
_partial_owed_identities() {
    local tool="$himmel_repo/scripts/handover/chief-kit/owed-events.py" out n=$3
    if [ "$n" = unread ]; then
        n=1
        out=$(python3 -I "$tool" spool --identities --unread --key "$1" --pr "$2" </dev/null) || return 1
    else
        out=$(printf '%s\n' "$4" | python3 -I "$tool" spool --identities --key "$1" --pr "$2") || return 1
    fi
    [ "$(printf '%s\n' "$out" | grep -c '')" = "$n" ] || return 1
    [ "$(printf '%s\n' "$out" | LC_ALL=C grep -Ecx '[0-9a-f]{64}')" = "$n" ] || return 1
    printf '%s' "${out//$'\n'/,}"
}
_partial_remainder_gate() {
    local tool="$himmel_repo/scripts/handover/chief-kit/owed-events.py"
    partial_key=""
    MERGE_ROW_REMAINDER=""; MERGE_ROW_OWED=""; MERGE_ROW_OWED_DUE=""; PARTIAL_OWED_LINES=""; PARTIAL_OWED_READ=""; PARTIAL_OWED_N=""; PARTIAL_OWED_IDS=""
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
            partial_paths_rc=3
            if declare -F ts_owed_chief_steps >/dev/null; then
                partial_paths_rc=0
                partial_paths=$(printf '%s' "$partial_body" | ts_owed_chief_steps "$himmel_repo/scripts/lib/pr_remainder.py" "$partial_key") || partial_paths_rc=$?
            fi
            if [ "$partial_paths_rc" -eq 3 ]; then
                if declare -F ts_owed_chief_steps >/dev/null; then
                    echo "merge-on-green: cannot read the owed lines of partial merge $partial_key (the anchor's scripts/lib/pr_remainder.py --units gave no chief-owed answer) — refusing. Re-run." >&2
                else
                    echo "merge-on-green: cannot classify the owed lines of partial merge $partial_key: the anchor's scripts/lib/ticket-status.sh has no ts_owed_chief_steps — refusing. Update the anchor." >&2
                fi
                audit "REFUSED reason=partial-remainder-unreadable repo=$nwo pr=#$pr_num key=$partial_key"
                _partial_refuse 26
            elif [ "$partial_paths_rc" -eq 0 ]; then
                partial_paths=$(printf '%s\n' "$partial_paths" | paste -sd ';' -)
                echo "merge-on-green: PR #$pr_num has an invalid \`owed → chief\` step ($partial_paths) — refusing. Only a signature, release operator step or explicitly refused station step may owe chief. Use owed → proof for executable proof, or \`Remaining: <ask> (<paths>)\` for code (gh pr edit $pr_num --body-file <file>)." >&2
                audit "REFUSED reason=partial-owed-names-path repo=$nwo pr=#$pr_num key=$partial_key"
                _partial_refuse 26
            fi
            if declare -F ts_owed_lines >/dev/null && PARTIAL_OWED_LINES=$(printf '%s' "${partial_body//$'\r'/}" | ts_owed_lines); then
                PARTIAL_OWED_READ=ok
                PARTIAL_OWED_N=$(printf '%s' "$PARTIAL_OWED_LINES" | grep -c .) || PARTIAL_OWED_N=0
                if [ -n "$PARTIAL_OWED_LINES" ]; then
                    if ! declare -F ts_owed_refused >/dev/null; then
                        echo "merge-on-green: cannot check the owed lines of partial merge $partial_key: the anchor's scripts/lib/ticket-status.sh has no ts_owed_refused — refusing. Update the anchor." >&2
                        audit "REFUSED reason=partial-remainder-unreadable repo=$nwo pr=#$pr_num key=$partial_key"
                        _partial_refuse 26
                    fi
                    if partial_refused=$(printf '%s\n' "$PARTIAL_OWED_LINES" | ts_owed_refused); then
                        partial_refused=$(printf '%s\n' "$partial_refused" | paste -sd ';' -)
                        echo "merge-on-green: PR #$pr_num has an owed line the owed ledger cannot record (a unit separator in the line, or a due date that is not YYYY-MM-DD): $partial_refused — refusing. Fix the line (gh pr edit $pr_num --body-file <file>)." >&2
                        audit "REFUSED reason=partial-owed-unrecordable repo=$nwo pr=#$pr_num key=$partial_key"
                        _partial_refuse 26
                    fi
                fi
            else
                PARTIAL_OWED_LINES=""
                PARTIAL_OWED_READ=unread
                PARTIAL_OWED_N=unread
            fi
            if [ "$PARTIAL_OWED_READ" = unread ] || [ -n "$PARTIAL_OWED_LINES" ]; then
                partial_spool_dir=""
                declare -F ts_state_dir >/dev/null && partial_spool_dir=$(ts_state_dir)
                partial_file="${partial_spool_dir:-<no state directory>}/owe-spool.jsonl"
                if [ -n "$partial_spool_dir" ] \
                    && ! python3 -I "$tool" spool --probe --spool "$partial_file" --status-log "$partial_spool_dir/status-events.jsonl" >/dev/null 2>&1; then
                    partial_spool_dir=""
                fi
                if [ -z "$partial_spool_dir" ]; then
                    echo "merge-on-green: PR #$pr_num has owed lines, but $partial_file or its status log cannot be written right now (held lock or no permission) — refusing before the merge. Re-run once it can be written." >&2
                    audit "REFUSED reason=partial-owed-unspoolable repo=$nwo pr=#$pr_num key=$partial_key"
                    _partial_refuse 26
                fi
                if ! PARTIAL_OWED_IDS=$(_partial_owed_identities "$partial_key" "$pr_num" "$PARTIAL_OWED_N" "$PARTIAL_OWED_LINES"); then
                    echo "merge-on-green: PR #$pr_num: the identities of the owed lines could not be computed (the anchor's scripts/handover/chief-kit/owed-events.py spool --identities gave no usable answer) — refusing before the merge. Repair the anchor and re-run." >&2
                    audit "REFUSED reason=partial-remainder-identities repo=$nwo pr=#$pr_num key=$partial_key"
                    _partial_refuse 26
                fi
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

if ! audit_preflight; then
    logf=$(_audit_sink)
    echo "merge-on-green: audit sink '$logf' is not writable — refusing (an unauditable merge must not proceed). Set MERGE_ON_GREEN_LOG to a writable path." >&2
    audit "REFUSED reason=audit-sink-unwritable sink=$logf repo=$nwo pr=#$pr_num sha=$sha"
    exit 16
fi

if [ "$DRY_RUN" -eq 1 ]; then
    audit "DRYRUN would-merge repo=$nwo pr=#$pr_num sha=$sha gate=check-ci:0 cr=$CR_STATE$SOLO_TAG"
    echo "merge-on-green: [dry-run] gates passed — would squash-merge PR #$pr_num @ $sha (repo $nwo). Not merging."
    if declare -F go_stop_file >/dev/null 2>&1 && dry_stop=$(go_stop_file merge "pr-$pr_num"); then
        echo "merge-on-green: [dry-run] the stop-file check holds ($dry_stop) — a real run would exit 28." >&2
    fi
    exit 0
fi

_late_nogo_gate() {
    [ -n "${nogo_scope:-}" ] || return 0
    nogo_rc=0
    if ! declare -F go_head_nogo >/dev/null 2>&1 || ! declare -F go_earlier_nogo >/dev/null 2>&1 \
            || ! declare -F go_nogo_pair >/dev/null 2>&1; then
        nogo_why="go_head_nogo, go_earlier_nogo or go_nogo_pair is no longer loaded, so a judge NO-GO at this head cannot be ruled out"
        nogo_rc=2
    else
        nogo_why=$(go_nogo_pair "$go_root" "$nogo_scope" "$pr_num" "$nogo_git" "$sha" "$himmel_repo" "$nogo_nwo") || nogo_rc=$?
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
_late_stop_gate() {
    local am="" stop="" why="" reason=""
    am=$("$GH_READ_BIN" pr view "$pr_num" --repo "$nwo" --json autoMergeRequest --jq 'if .autoMergeRequest == null then "off" else "armed" end' 2>/dev/null) || am=""  # swallow-ok: an empty answer refuses below
    case "$am" in
        off) ;;
        armed) reason=auto-merge-armed; why="GitHub auto-merge is armed on it" ;;
        *) reason=auto-merge-unreadable; why="whether GitHub auto-merge is armed cannot be read" ;;
    esac
    if [ -z "$reason" ]; then
        if ! declare -F go_stop_file >/dev/null 2>&1; then
            reason="stop-unreadable"; why="go_stop_file is not loaded, so a stop file cannot be ruled out"
        elif stop=$(go_stop_file merge "pr-$pr_num"); then
            case "$stop" in
                */off.*) reason=${stop##*/}; why="the stop file $stop exists" ;;
                *) reason="stop-unreadable"; why="$stop" ;;
            esac
        fi
    fi
    [ -n "$reason" ] || return 0
    echo "merge-on-green: not pressing PR #$pr_num now: $why." >&2
    audit "SKIPPED reason=$reason repo=$nwo pr=#$pr_num sha=$sha"
    _merge_not_merged_row restart-stop
    _restart_row stop-refused
    exit 28
}
_late_go_hold_gate() {
    local docs doc why="" rc now=""
    _turn_held
    [ "$MOG_GO_USED" -eq 1 ] || return 0
    [ ! -r "$go_file" ] || now=$(cat "$go_file"; printf x)
    if [ "$now" != "$MOG_GO_BYTES" ] \
            || ! why=$(_go_gate_verify "$pr_num" "$sha" "$go_root" "$nwo"); then
        echo "merge-on-green: PR #$pr_num at $sha: the GO file ($go_file) changed or no longer verifies — not merging. ${why}" >&2
        audit "REFUSED reason=policy-refused phase=chief-go-late repo=$nwo pr=#$pr_num sha=$sha go=$go_file"
        _merge_not_merged_row restart-go
        _restart_row go-refused
        exit 17
    fi
    if ! declare -F _go_pr_hold >/dev/null || ! declare -F go_chief_docs >/dev/null; then
        _turn_later "the anchor's go-gate.sh cannot read the holds" holds-unread
    fi
    docs=$(go_chief_docs "$nwo") || _turn_later "the register of chiefs cannot be read, so the merge-hold: lines are unknown" holds-unread
    [ -n "$docs" ] || echo "merge-on-green: no chief document is registered for $nwo, so no merge-hold: line was read." >&2
    while IFS= read -r doc; do
        rc=0
        why=$(GH="$GH_READ_BIN" _go_pr_hold --keyless-ok "$nwo" "$pr_num" "$himmel_repo" ${doc:+"$doc"}) || rc=$?
        [ "$rc" -ne 1 ] || continue
        case "$rc:$why" in
            0:*" carries the label "*|"0:the chief doc's Live state holds "*)
                echo "merge-on-green: PR #$pr_num is on hold: $why${doc:+, in $doc} — not merging." >&2
                audit "REFUSED reason=policy-refused phase=merge-hold repo=$nwo pr=#$pr_num sha=$sha"
                _merge_not_merged_row restart-hold
                _restart_row hold-refused
                exit 17 ;;
            *) _turn_later "the holds cannot be read: ${why:-go_pr_hold exit $rc}" holds-unread ;;
        esac
    done <<<"$docs"
}

_ic_late_step 0
_late_nogo_gate
_late_go_hold_gate
_late_stop_gate

if ! audit "MERGING repo=$nwo pr=#$pr_num sha=$sha gate=check-ci:0 cr=$CR_STATE$SOLO_TAG"; then
    echo "merge-on-green: could not record the MERGING audit record at $(_audit_sink) — refusing (an unauditable merge must not proceed)." >&2
    exit 16
fi

_merge_intent_refuse() {
    echo "merge-on-green: PR #$pr_num has owed lines, but its pre-merge row did not land in $(declare -F ts_state_dir >/dev/null && ts_state_dir || echo '<no state directory>')/status-events.jsonl ($1) — refusing before the merge. Re-run once it can be written." >&2
    audit "REFUSED reason=partial-owed-unspoolable repo=$nwo pr=#$pr_num sha=$sha phase=pre-merge-row"
    _partial_refuse 26
}
_merge_intent_row() {
    local need=0 before=0 after=0 owed_n="" owed_ids=""
    _merge_contract
    if [ "$MERGE_ROW_CONTRACT" = no ] && [ -n "$PARTIAL_OWED_READ" ]; then
        owed_n=$PARTIAL_OWED_N
        owed_ids=$PARTIAL_OWED_IDS
        [ "$owed_n" = 0 ] || need=1
    fi
    if ! { declare -F status_event >/dev/null && declare -F ticket_key_from_title >/dev/null; }; then
        [ "$need" -eq 0 ] || _merge_intent_refuse "the anchor's scripts/lib/ticket-status.sh has no status_event"
        return 0
    fi
    MERGE_INTENT_KEY=$(ticket_key_from_title "$fresh_title") || { MERGE_INTENT_KEY=""; return 0; }
    [ -n "$MERGE_INTENT_KEY" ] || return 0
    if [ "$need" -eq 1 ]; then before=$(_merge_premerge_count "$MERGE_INTENT_KEY") || _merge_intent_refuse "the status log cannot be read"; fi
    status_event event=merge key="$MERGE_INTENT_KEY" pr="$pr_num" head="$sha" repo="$nwo" contract="$MERGE_ROW_CONTRACT" result=pending stage=pre-merge ${MERGE_ROW_REMAINDER:+remainder="$MERGE_ROW_REMAINDER"} ${MERGE_ROW_OWED:+owed="$MERGE_ROW_OWED" owed_due="$MERGE_ROW_OWED_DUE"} ${owed_n:+owed_n="$owed_n"} ${owed_ids:+owed_ids="$owed_ids"} || true
    if [ "$need" -eq 1 ]; then
        after=$(_merge_premerge_count "$MERGE_INTENT_KEY") || _merge_intent_refuse "the status log cannot be read"
        [ "$after" -eq $((before + 1)) ] || _merge_intent_refuse "the row was not appended"
    fi
}
_merge_intent_row

pr_state_and_head_now() {
    "$GH_READ_BIN" pr view "$pr_num" --repo "$nwo" --json state,headRefOid,baseRefName --jq '"\(.state) \(.headRefOid) \(.baseRefName)"'
}

POLL_STATE=""; POLL_HEAD=""; POLL_BASE=""; POLL_QUERY_RC=0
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
            OPEN|'') ;;
            *) break ;;
        esac
        tries=$((tries + 1))
        [ "$tries" -lt "$max" ] && "$MERGE_ON_GREEN_SLEEP_CMD" 2
    done
    return 0
}

# shellcheck source=scripts/lib/worktree-inuse.sh
# shellcheck disable=SC1091
. "$himmel_repo/scripts/lib/worktree-inuse.sh"

SUITE_RUN_PID=""
SUITE_RUN_CMD=""
worktree_has_live_suite_run() {
    local path="$1"
    SUITE_RUN_PID=""
    SUITE_RUN_CMD=""
    [ -n "$path" ] || return 1
    [ -d /proc/self ] || return 1

    local entry pid cwd arg cand argv0 runner matched argc
    for entry in /proc/[0-9]*; do
        pid="${entry#/proc/}"
        [ "$pid" = "$$" ] && continue
        [ "$pid" = "$PPID" ] && continue
        [ -r "$entry/cmdline" ] || continue
        # prim-ok: reads the /proc magic link's target as text, a deleted cwd included; canon_path would cd into it
        cwd=$(readlink -f "$entry/cwd" 2>/dev/null) || cwd=""  # gnu-ok: /proc-gated, Linux-only by construction
        runner=""; argv0=""; matched=0; argc=0
        while IFS= read -r -d '' arg; do
            [ "$argc" -eq 0 ] && argv0="$arg"
            argc=$((argc + 1))
            if [ -z "$runner" ]; then
                case "$arg" in
                    run-shell-tests.sh|*/run-shell-tests.sh) runner='run-shell-tests.sh' ;;
                    quiet-run.sh|*/quiet-run.sh)             runner=quiet-run.sh ;;
                esac
            fi
        done < "$entry/cmdline"
        [ -n "$runner" ] || continue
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
        while IFS= read -r -d '' arg; do
            case "$arg" in
                # gnu-ok: /proc-gated above, so this is Linux and coreutils
                /*) cand=$(readlink -m "$arg" 2>/dev/null) || cand="" ;;
                *)  if [ -n "$cwd" ]; then
                        cand=$(readlink -m "$cwd/$arg" 2>/dev/null) || cand=""
                    else
                        cand=""
                    fi ;;
            esac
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

prune_removed_worktree_plugin_rows() {
    local dd="$himmel_repo/scripts/setup/dedupe-plugin-installs.sh" dd_to
    local dd_cmd=(bash "$dd" --prune-gone --apply)
    [ -f "$dd" ] || return 0
    for dd_to in timeout gtimeout; do command -v "$dd_to" >/dev/null 2>&1 && { dd_cmd=("$dd_to" -k 5 30 "${dd_cmd[@]}"); break; }; done
    "${dd_cmd[@]}" >/dev/null 2>&1 || true
    return 0
}

PRUNE_RESULT="not-attempted"
PRUNE_BRANCH="kept"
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
    if [ "$path_norm" = "$primary" ]; then PRUNE_RESULT="primary-skipped"; return 0; fi
    if [ "$locked" -eq 1 ]; then PRUNE_RESULT="locked-kept"; return 0; fi

    local tip
    tip=$(git -C "$primary" rev-parse --verify --quiet "refs/heads/$branch^{commit}" 2>/dev/null || true)
    if [ "$tip" != "$merged_sha" ]; then PRUNE_RESULT="tip-differs-kept"; return 0; fi

    local here
    here=$(git rev-parse --show-toplevel 2>/dev/null || true)
    [ -n "$here" ] && here=$(cd "$here" 2>/dev/null && pwd)
    if [ -n "$here" ] && [ "$here" = "$path_norm" ]; then
        PRUNE_RESULT="own-cwd-deferred"
        PRUNE_KEEP_HINT="merge-on-green: KEPT worktree '$path_norm' — this merge ran from inside it, so it was not removed out from under the caller. Its maker removes this one worktree: '$path_norm'"
        return 0
    fi

    if worktree_has_live_suite_run "$path_norm"; then
        PRUNE_RESULT="suite-running-kept"
        echo "merge-on-green: merged worktree '$path_norm' is running a shell-test suite ($SUITE_RUN_CMD, pid $SUITE_RUN_PID — 'ps -p $SUITE_RUN_PID' for its full command) — NOT pruned; the merge itself is unaffected. Once that run has finished, its maker removes this one worktree: '$path_norm'" >&2
        return 0
    fi

    if worktree_in_use "$path_norm"; then
        PRUNE_RESULT="$WORKTREE_INUSE_RESULT"
        echo "merge-on-green: merged worktree '$path_norm' could not be safely removed (likely in use by a live process) — skipped. $WORKTREE_INUSE_DETAIL Once nothing is running in it, its maker removes this one worktree: '$path_norm'" >&2
        return 0
    fi

    if worktree_keep_reason "$path_norm"; then
        PRUNE_RESULT="keep-rule-kept"
        echo "merge-on-green: merged worktree '$path_norm' was KEPT ($WORKTREE_KEEP_REASON) — NOT pruned; the merge itself is unaffected." >&2
        return 0
    fi

    if ! git -C "$primary" -c status.showUntrackedFiles=all worktree remove "$path_norm" >/dev/null 2>&1; then
        if worktree_intact "$primary" "$path_norm"; then
            PRUNE_RESULT="dirty-kept"
            echo "merge-on-green: merged worktree '$path_norm' was not removed (uncommitted work or untracked files) — git refused the removal; the worktree is still registered with its .git link present. Once it is clean, its maker removes this one worktree: '$path_norm'" >&2
        else
            PRUNE_RESULT="gutted"
            echo "merge-on-green: removal of merged worktree '$path_norm' FAILED PARTWAY — the tree may be GUTTED (its .git link and/or its 'git worktree list' entry is gone). Do NOT trust anything measured inside it: git commands there report an empty repo. Recover from the primary checkout, in order: 1) git -C '$primary' worktree prune  2) make sure '$path_norm' is empty or removed -- 'git worktree add' refuses a non-empty destination, and remnants can survive exactly this partial-remove case  3) git -C '$primary' worktree add '$path_norm' '$branch'" >&2
        fi
        return 0
    fi
    PRUNE_RESULT="removed"
    prune_removed_worktree_plugin_rows
    if git -C "$primary" branch -d "$branch" >/dev/null 2>&1 \
       || git -C "$primary" branch -D "$branch" >/dev/null 2>&1; then
        PRUNE_BRANCH="deleted"
    fi
    return 0
}

AFTER_REPORT_RESULT="not-attempted"
record_after_report_pending_marker() {
    local branch="$1" pr="$2" pr_sha="$3"
    AFTER_REPORT_RESULT="not-attempted"
    [ -n "$branch" ] || { AFTER_REPORT_RESULT="no-head-branch"; return 0; }

    local common
    common=$(git rev-parse --git-common-dir 2>/dev/null) || { AFTER_REPORT_RESULT="no-repo"; return 0; }
    [ -n "$common" ] || { AFTER_REPORT_RESULT="no-repo"; return 0; }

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

    mkdir -p "$(dirname "$common/after-report-pending/$branch")" 2>/dev/null
    if printf 'pr=%s sha=%s\n' "$pr" "$pr_sha" >"$common/after-report-pending/$branch" 2>/dev/null; then
        AFTER_REPORT_RESULT="pending"
    else
        AFTER_REPORT_RESULT="pending-unrecorded"
    fi
    return 0
}

CR_THREADS_RESULT="not-attempted"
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

name_free_waits() {
    local reader="$himmel_repo/scripts/state/merge-waits.mjs" root="" ledger
    local args=(--pr "$pr_num" --title "$fresh_title" --contract "${_MERGE_CONTRACT:-no}" --at "$merge_asked_at")
    [ -f "$reader" ] || return 0
    # shellcheck source=scripts/lib/handover-path.sh
    if . "$himmel_repo/scripts/lib/handover-path.sh" && declare -F go_resolve_root >/dev/null 2>&1; then
        root=$(go_resolve_root "$himmel_repo") || root=""
    fi
    if [ -z "$root" ]; then
        echo "merge-on-green: WARN no handover root, so the owed rows waiting for this merge were not named" >&2
    else
        for ledger in "$root"/*/*/owed.jsonl; do
            [ -f "$ledger" ] || continue
            node "$reader" "${args[@]}" --bucket "${ledger%/owed.jsonl}" \
                || echo "merge-on-green: WARN the waiting rows of $ledger could not be printed" >&2
        done
    fi
    node "$reader" "${args[@]}" --repo "$nwo" --origin "$HIMMEL_PUBLIC_ORIGIN_NWO" \
        || echo "merge-on-green: WARN the imported waits were not all read" >&2
    return 0
}

STATION_RESULT="not-attempted"
trigger_station_post_merge() {
    local pr="$1" slog="" script="$himmel_repo/scripts/handover/chief-kit/station-sync.sh" station=()
    STATION_RESULT="skip-repo"
    [ "$nwo" = "$HIMMEL_PUBLIC_ORIGIN_NWO" ] || return 0
    if [ -n "${MOG_STATION:-}" ]; then
        station=("$MOG_STATION")
    elif [ -f "$script" ]; then
        station=(bash "$script")
    else
        STATION_RESULT="skip-no-script"; return 0
    fi
    slog="${MOG_STATION_LOG:-$HOME/.himmel/state/station-sync.out}"
    mkdir -p "$(dirname "$slog")" 2>/dev/null || true  # swallow-ok: the redirect below reports an unusable log dir
    if command -v setsid >/dev/null 2>&1; then
        local scope=()
        if timeout 5 systemd-run --user --scope --quiet --collect true >/dev/null 2>&1 </dev/null; then
            scope=(systemd-run --user --scope --quiet --collect --slice=app.slice --)
        fi
        setsid ${scope[@]+"${scope[@]}"} "${station[@]}" --pr "$pr" >>"$slog" 2>&1 </dev/null 7>&- &
    else
        "${station[@]}" --pr "$pr" >>"$slog" 2>&1 </dev/null 7>&- &
    fi
    STATION_RESULT="pending"
    return 0
}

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

    local opt_in="$JIRA_TRANSITION_OPT_IN" brief_completes=""
    if [ -n "$WORKER_SESSION_DOC" ]; then
        if [ -r "$WORKER_SESSION_DOC" ]; then
            brief_completes=$(sed -nE '/^## Results/q; s/^> \*\*Completes ticket:\*\* (yes|no)[[:space:]]*$/\1/p' "$WORKER_SESSION_DOC" | sort | head -n 1)
        else
            echo "merge-on-green: cannot read worker doc '$WORKER_SESSION_DOC'; the brief's completes-ticket line is not applied" >&2
        fi
    fi
    if [ "$GO_CONTRACT" = yes ] || [ "$GO_CONTRACT" = no ]; then
        :
    elif [ "$brief_completes" = "no" ] && _truthy "$opt_in"; then
        echo "merge-on-green: brief says completes-ticket: no; --jira-transition ignored" >&2
        opt_in=0
    elif [ "$brief_completes" = "yes" ] && ! _truthy "$opt_in"; then
        echo "merge-on-green: brief expects the ticket to close (completes-ticket: yes) but --jira-transition is missing; taking the partial path" >&2
    fi
    if _truthy "$opt_in"; then _MERGE_CONTRACT=yes; else _MERGE_CONTRACT=no; fi

    if ! _truthy "$opt_in"; then
        JIRA_AUTO_TRANSITION_RESULT="skip=partial key=$key status-unchanged"
        _jira_intake_to_current "$repo_root" "$key" "$issue_type_json" "$pr_num" "$pr_sha"
        local partial="PARTIAL $key: next slice not dispatched"
        echo "merge-on-green: $partial" >&2
        if [ -n "${HIMMEL_CONSOLE_DOC:-}" ] && [ -x "$_csg_dir/chief-kit/append-results.sh" ]; then
            bash "$_csg_dir/chief-kit/append-results.sh" "$HIMMEL_CONSOLE_DOC" "$partial" >/dev/null 2>&1 || true
        fi
        local remaining todo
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

    if declare -F ts_state_dir >/dev/null && command -v himmel_flock >/dev/null 2>&1; then
        local lockdir
        lockdir="$(ts_state_dir)/status-locks"
        mkdir -p "$lockdir" 2>/dev/null
        if exec 8>>"$lockdir/$key"; then
            himmel_flock -w "${TICKET_STATUS_LOCK_WAIT:-10}" 8 || { JIRA_AUTO_TRANSITION_RESULT="deferred stage=lock key=$key"; return 0; }  # prim-ok: the funnel holds this same flock
        fi
    fi

    local comment_tmp comment_rc=0
    comment_tmp=$(mktemp "${TMPDIR:-/tmp}/merge-on-green-jira-comment.XXXXXX") || { JIRA_AUTO_TRANSITION_RESULT="skip=no-tmpfile key=$key"; return 0; }
    printf 'PR #%s (%s) merged @ %s. scripts/handover/merge-on-green.sh is attempting to auto-transition this ticket to '"'"'%s'"'"'.\n' \
        "$pr_num" "$nwo" "$pr_sha" "$target_status" >"$comment_tmp"
    ( cd "$repo_root" && node scripts/jira/dist/index.js comment "$key" --comment-file "$comment_tmp" ) \
        >/dev/null 2>&1 || comment_rc=$?
    rm -f "$comment_tmp"
    [ "$comment_rc" -eq 0 ] || { JIRA_AUTO_TRANSITION_RESULT="skip=comment-failed key=$key rc=$comment_rc"; return 0; }

    local transition_out transition_rc=0
    transition_out=$(cd "$repo_root" && node scripts/jira/dist/index.js transition "$key" "$target_status" 2>&1) \
        || transition_rc=$?
    if [ "$transition_rc" -eq 0 ] || [ "$transition_rc" -eq 3 ]; then
        JIRA_AUTO_TRANSITION_RESULT="ok key=$key status=$target_status"
        local versions_out fold_to fold_json="$issue_type_json" fresh_json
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
            local fold_cur fold_keep fold_rc=0
            fold_cur=${fold_to%%$'\n'*}
            ( cd "$repo_root" && HIMMEL_VERSION_WRITER=merge-stamp node scripts/jira/dist/index.js edit "$key" --fix-version "$fold_cur" ) >/dev/null 2>&1 || fold_rc=1
            if [ "$fold_rc" -eq 0 ] && [ "$fold_to" != "$fold_cur" ]; then
                while IFS= read -r fold_keep; do
                    [ -n "$fold_keep" ] || continue
                    ( cd "$repo_root" && HIMMEL_VERSION_WRITER=merge-stamp node scripts/jira/dist/index.js edit "$key" --add-fix-version "$fold_keep" ) >/dev/null 2>&1 \
                        || ( cd "$repo_root" && HIMMEL_VERSION_WRITER=merge-stamp node scripts/jira/dist/index.js edit "$key" --add-fix-version "$fold_keep" ) >/dev/null 2>&1 \
                        || fold_rc=1
                done <<< "${fold_to#*$'\n'}"
            fi
            if [ "$fold_rc" -eq 0 ]; then
                JIRA_AUTO_TRANSITION_RESULT="$JIRA_AUTO_TRANSITION_RESULT fixversion=$fold_cur"
            else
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

_merge_pre_row() {
    local title key
    declare -F status_event >/dev/null && declare -F ticket_key_from_title >/dev/null || return 0
    title=$("$GH_READ_BIN" pr view "$2" --repo "$1" --json title -q .title 2>/dev/null) || return 0  # swallow-ok: an unread title writes no pre-Jira row; the row after the Jira step still records the merge
    key=$(ticket_key_from_title "$title") || return 0
    [ -n "$key" ] || return 0
    _merge_contract
    status_event event=merge key="$key" pr="$2" head="$3" contract="$MERGE_ROW_CONTRACT" result=pending stage=pre-jira \
        "${@:4}" ${MERGE_ROW_REMAINDER:+remainder="$MERGE_ROW_REMAINDER"} ${MERGE_ROW_OWED:+owed="$MERGE_ROW_OWED" owed_due="$MERGE_ROW_OWED_DUE"}
}

_done_check() {
    local script="$himmel_repo/scripts/handover/done-check.sh" log="${HOME:-}/.himmel/state/done-check.out" check=()
    [ "$nwo" = "$HIMMEL_PUBLIC_ORIGIN_NWO" ] || return 0
    if [ -n "${MOG_DONE_CHECK:-}" ]; then
        check=("$MOG_DONE_CHECK")
    elif [ -f "$script" ]; then
        check=(bash "$script")
    else
        echo "merge-on-green: check not done: the done check of $1 PR #$2 could not be started" >&2
        return 0
    fi
    mkdir -p "${log%/*}" 2>/dev/null || true  # swallow-ok: the redirect below reports an unusable log dir
    if command -v setsid >/dev/null 2>&1; then
        local scope=()
        if timeout 5 systemd-run --user --scope --quiet --collect true >/dev/null 2>&1 </dev/null; then
            scope=(systemd-run --user --scope --quiet --collect --slice=app.slice --)
        fi
        setsid ${scope[@]+"${scope[@]}"} "${check[@]}" "$1" "$2" >>"$log" 2>&1 </dev/null 7>&- 8>&- &
    else
        "${check[@]}" "$1" "$2" >>"$log" 2>&1 </dev/null 7>&- 8>&- &
    fi
    return 0
}

jira_auto_transition_on_merge() {
    local result stage="" first repo remaining_text
    repo=$(printf '%s' "$1" | LC_ALL=C tr '[:upper:]' '[:lower:]')
    local post_fields=("repo=$repo")
    if [ -n "$MERGE_ROW_REMAINDER" ]; then
        remaining_text=$(printf '%s' "${partial_ans##*$'\t'}" | python3 -I -c \
            'import sys; sys.stdout.buffer.write(" ".join(sys.stdin.buffer.read().decode("utf-8", "replace").split())[:500].encode("utf-8"))') || remaining_text=""
        [ -z "$remaining_text" ] || post_fields+=("remaining_text=$remaining_text")
    fi
    _merge_pre_row "$@" "${post_fields[@]}"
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
            result="$result" ${stage:+stage="$stage"} "${post_fields[@]}" \
            ${MERGE_ROW_REMAINDER:+remainder="$MERGE_ROW_REMAINDER"} ${MERGE_ROW_OWED:+owed="$MERGE_ROW_OWED" owed_due="$MERGE_ROW_OWED_DUE"}
    fi
    exec 8>&-
    [ "$result" != moved ] || _done_check "$_MERGE_KEY" "$2"
    if [ "${MERGE_ROW_CONTRACT:-}" = no ] && [ -n "${partial_key:-}" ] && [ -n "${partial_body:-}" ]; then
        _merge_owe_spool "$partial_key" "$2" "$1"
    fi
    if [ "$_MERGE_CONTRACT" != yes ] && [ -n "$_MERGE_KEY" ]; then
        _status_event "$_MERGE_KEY" merge "$2" "$3"
    fi
    return 0
}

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
        --jq '.[] | "\(.bucket)\t\(.name)\t\(if .bucket == "pending" then -1 else (if .completedAt == "0001-01-01T00:00:00Z" then -62135596800 else (.completedAt | fromdateiso8601) end) end)"' 2>/dev/null) || rc=$?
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
    local before="$MERGE_ROW_REMAINDER|$MERGE_ROW_OWED|$MERGE_ROW_OWED_DUE|$PARTIAL_OWED_READ|$PARTIAL_OWED_LINES"
    if _restart_deadline_reached; then _restart_end_deadline; fi
    if [ "$fresh_private" != "true" ] && ! public_origin_merge_allowed "$nwo" "$fresh_default" "-restart"; then _restart_repo_changed; fi
    GH_READ_TIMEOUT="$RESTART_READ_SECS" _partial_remainder_gate
    if [ "$MERGE_ROW_REMAINDER|$MERGE_ROW_OWED|$MERGE_ROW_OWED_DUE|$PARTIAL_OWED_READ|$PARTIAL_OWED_LINES" != "$before" ]; then _merge_intent_row; fi
    GH_READ_TIMEOUT="$RESTART_READ_SECS" _plugin_bump_gate
}

_restart_retry() {
    local first_rc=$merge_rc
    if _restart_deadline_reached; then _restart_end_deadline; fi
    audit "MERGE-RETRY reason=required-check-restart checks=$RESTART_NAMES polls=$RESTART_POLLS_RUN gh_rc=$first_rc repo=$nwo pr=#$pr_num sha=$sha"
    _ic_final_step 1
    if [ "$IC_ENTERED" -eq 1 ] && _restart_deadline_reached; then _restart_end_deadline; fi
    merge_attempt_tag=" attempt=2"
    merge_rc=0
    merge_asked_at=$(date '+%Y-%m-%d %H:%M')
    _turn_held
    _ic_cmd_begin
    merge_out=$(_merge_call) || merge_rc=$?
    _ic_cmd_end "$merge_rc" "$merge_out"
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
    _ic_late_step 1
    _late_nogo_gate
    _late_go_hold_gate
    _late_stop_gate
    _restart_retry
    return 0
}

_merge_call() {
    "$GH" pr merge "$pr_num" --repo "$nwo" --squash --match-head-commit "$sha" 2>&1
}
merge_rc=0
merge_out=""
merge_attempt_tag=""
RESTART_SKIP_REFUSAL=0
merge_asked_at=$(date '+%Y-%m-%d %H:%M')
_ic_final_step 0
_turn_held
_ic_cmd_begin
merge_out=$(_merge_call) || merge_rc=$?
_ic_cmd_end "$merge_rc" "$merge_out"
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
if [ "$merge_rc" -ne 0 ]; then
    poll_merge_state 5
    post_state=$POLL_STATE
    post_head=$POLL_HEAD
    post_base=$POLL_BASE
    post_state_rc=$POLL_QUERY_RC
    if [ "$post_state" != "MERGED" ] && [ "$post_state_rc" -ne 0 ]; then
        _ic_receipt_once merge-state-query-failed unconfirmed
        echo "merge-on-green: gh exited $merge_rc and the PR state re-query failed (exit $post_state_rc) after polling — merge outcome is INDETERMINATE. Check the PR; do NOT retry until its state is known." >&2
        audit "INDETERMINATE reason=merge-state-query-failed gh_rc=$merge_rc state_query_rc=$post_state_rc repo=$nwo pr=#$pr_num sha=$sha"
        exit 15
    fi
    if [ "$post_state" = "MERGED" ] && [ "$post_head" != "$sha" ]; then
        _ic_receipt_once head-mismatch not-merged "$post_head"
        _merge_not_merged_row head-mismatch
        echo "merge-on-green: PR is MERGED but the merged head ($post_head) does not match the certified sha ($sha) — a different commit merged concurrently; NOT crediting this run. Check the PR manually." >&2
        audit "REFUSED reason=merge-state-head-mismatch repo=$nwo pr=#$pr_num sha=$sha merged_head=$post_head gh_rc=$merge_rc"
        exit 15
    fi
    if [ "$post_state" = "MERGED" ] && [ "$post_base" != "$pr_base" ]; then
        _ic_receipt_once base-mismatch not-merged "$post_head"
        echo "merge-on-green: PR is MERGED at the certified sha but landed on base '$post_base', not the authorized '$pr_base' — a concurrent retarget-then-merge; NOT crediting this run. Check the PR manually." >&2
        audit "REFUSED reason=merge-state-base-mismatch repo=$nwo pr=#$pr_num sha=$sha authorized_base=$pr_base merged_base=$post_base gh_rc=$merge_rc"
        exit 15
    fi
    if [ "$post_state" = "MERGED" ]; then
        MOG_MERGED=1
        _turn_follow
        _turn_release
        _ic_receipt_once merged merged "$post_head"
        prune_merged_worktree "$head_branch" "$sha"
        record_after_report_pending_marker "$head_branch" "$pr_num" "$sha"
        go_step_record_title "$fresh_title" "$pr_num" "$sha" merged
        jira_auto_transition_on_merge "$nwo" "$pr_num" "$sha"
        record_cr_threads "$pr_num"
        record_bug_origin "$pr_num"
        record_conflicts "$pr_num"
        trigger_station_post_merge "$pr_num"
        audit "MERGED repo=$nwo pr=#$pr_num sha=$sha gate=check-ci:0 gh-exit=$merge_rc prune=$PRUNE_RESULT branch=$PRUNE_BRANCH marker=$MARKER_RESULT after-report=$AFTER_REPORT_RESULT cr=$CR_STATE jira-transition=$JIRA_AUTO_TRANSITION_RESULT cr-threads=$CR_THREADS_RESULT bug-origin=$BUG_ORIGIN_RESULT conflicts=$CONFLICTS_RESULT bucket=$BUCKET_RESULT owe=$OWE_RESULT station=$STATION_RESULT$SOLO_TAG"
        echo "merge-on-green: merged PR #$pr_num @ $sha (repo $nwo, squash); MERGED at the certified sha/base although gh exited $merge_rc: ${merge_out:-<no output>}"
        name_free_waits
        [ "$mr_fix" -eq 0 ] || main_recheck_dispatch "$nwo" "$default_branch"
        [ -z "$PRUNE_KEEP_HINT" ] || echo "$PRUNE_KEEP_HINT" >&2
        _merge_owe_exit
    fi
    if [ "$post_state" = "OPEN" ]; then
        case ",$IC_VERDICTS," in *,uncertain@*) _ic_receipt_once merge-pending-unconfirmed unconfirmed ;; *) _ic_receipt_once merge-pending-unconfirmed not-merged ;; esac
        echo "merge-on-green: gh exited $merge_rc and PR #$pr_num is still OPEN after polling — the merge outcome is INDETERMINATE (gh: ${merge_out:-<no output>}). It may have been accepted server-side and still be pending, or gh may have aborted on --match-head-commit because the head moved since the gate. Check the PR before doing anything else; do NOT retry via a different command path." >&2
        audit "INDETERMINATE reason=merge-pending-unconfirmed gh_rc=$merge_rc state=$post_state repo=$nwo pr=#$pr_num sha=$sha"
        exit 15
    fi
    merge_out="$merge_out [PR confirmed ${post_state:-<empty>}, not MERGED]"
fi
if [ "$merge_rc" -eq 0 ]; then
    final_state=""
    final_head=""
    final_base=""
    final_query_rc=0
    poll_merge_state 30
    final_state=$POLL_STATE
    final_head=$POLL_HEAD
    final_base=$POLL_BASE
    final_query_rc=$POLL_QUERY_RC
    if [ "$final_state" != "MERGED" ] && [ "$final_query_rc" -ne 0 ]; then
        _ic_receipt_once merge-state-query-failed unconfirmed
        echo "merge-on-green: gh accepted the merge but the post-merge state re-query failed (exit $final_query_rc) after polling — merge outcome is INDETERMINATE. Check the PR; do NOT retry until its state is known." >&2
        audit "INDETERMINATE reason=merge-state-query-failed repo=$nwo pr=#$pr_num sha=$sha"
        exit 15
    fi
    if [ "$final_state" = "MERGED" ] && [ "$final_head" != "$sha" ]; then
        _ic_receipt_once head-mismatch not-merged "$final_head"
        _merge_not_merged_row head-mismatch
        echo "merge-on-green: PR #$pr_num reached MERGED but the merged head ($final_head) does not match the certified sha ($sha) — a different commit merged concurrently while queued; NOT crediting this run. Check the PR manually." >&2
        audit "REFUSED reason=merge-state-head-mismatch repo=$nwo pr=#$pr_num sha=$sha merged_head=$final_head"
        exit 15
    fi
    if [ "$final_state" = "MERGED" ] && [ "$final_base" != "$pr_base" ]; then
        _ic_receipt_once base-mismatch not-merged "$final_head"
        echo "merge-on-green: PR #$pr_num reached MERGED at the certified sha but landed on base '$final_base', not the authorized '$pr_base' — a concurrent retarget while queued; NOT crediting this run. Check the PR manually." >&2
        audit "REFUSED reason=merge-state-base-mismatch repo=$nwo pr=#$pr_num sha=$sha authorized_base=$pr_base merged_base=$final_base"
        exit 15
    fi
    if [ "$final_state" = "MERGED" ]; then
        MOG_MERGED=1
        _turn_follow
        _turn_release
        _ic_receipt_once merged merged "$final_head"
        prune_merged_worktree "$head_branch" "$sha"
        record_after_report_pending_marker "$head_branch" "$pr_num" "$sha"
        go_step_record_title "$fresh_title" "$pr_num" "$sha" merged
        jira_auto_transition_on_merge "$nwo" "$pr_num" "$sha"
        record_cr_threads "$pr_num"
        record_bug_origin "$pr_num"
        record_conflicts "$pr_num"
        trigger_station_post_merge "$pr_num"
        audit "MERGED repo=$nwo pr=#$pr_num sha=$sha gate=check-ci:0 prune=$PRUNE_RESULT branch=$PRUNE_BRANCH marker=$MARKER_RESULT after-report=$AFTER_REPORT_RESULT cr=$CR_STATE jira-transition=$JIRA_AUTO_TRANSITION_RESULT cr-threads=$CR_THREADS_RESULT bug-origin=$BUG_ORIGIN_RESULT conflicts=$CONFLICTS_RESULT bucket=$BUCKET_RESULT owe=$OWE_RESULT station=$STATION_RESULT$SOLO_TAG"
        echo "merge-on-green: merged PR #$pr_num @ $sha (repo $nwo, squash). ${merge_out:-}"
        name_free_waits
        [ "$mr_fix" -eq 0 ] || main_recheck_dispatch "$nwo" "$default_branch"
        [ -z "$PRUNE_KEEP_HINT" ] || echo "$PRUNE_KEEP_HINT" >&2
        _merge_owe_exit
    fi
    if [ "$final_state" = CLOSED ]; then _ic_receipt_once merge-unconfirmed not-merged; else _ic_receipt_once merge-unconfirmed unconfirmed; fi
    echo "merge-on-green: gh accepted the merge but PR #$pr_num is '${final_state:-<unreadable>}' (not MERGED) after polling — refusing to report an unconfirmed merge. Check the PR; do NOT retry via a different command path." >&2
    audit "REFUSED reason=merge-unconfirmed state=${final_state:-unreadable} repo=$nwo pr=#$pr_num sha=$sha"
    exit 15
fi

if [ "${post_state:-}" = CLOSED ]; then _ic_receipt_once merge-failed not-merged; else _ic_receipt_once merge-failed unconfirmed; fi
[ "${post_state:-}" != CLOSED ] || _merge_not_merged_row merge-failed
echo "merge-on-green: merge failed (gh rc=$merge_rc): ${merge_out:-<no output>}" >&2
echo "merge-on-green: if the head moved since the gate, this is the --match-head-commit safeguard — re-run the armed cycle; do NOT retry via a different command path." >&2
audit "REFUSED reason=merge-failed gh_rc=$merge_rc repo=$nwo pr=#$pr_num sha=$sha"
exit 15
