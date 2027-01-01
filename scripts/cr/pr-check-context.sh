#!/usr/bin/env bash
# scripts/cr/pr-check-context.sh - the /pr-check runbook's step-0 TRUSTED
# ANCHOR entry point: resolves and prints the shared per-run context,
# decides the himmel/adopter lane from the HIMMEL_REPO anchor,
# and deliberately delegates to the reviewed branch's own copy of itself when
# that branch touches scripts/cr/.
#
# WHY this is a script and not a fence: Claude Code's worktree-isolation guard
# screens every Bash-tool command in a worktree-isolated session and refuses
# anything it cannot statically verify safe - including sourcing a
# runtime-determined path (`. "$var/lib.sh"`). A 13-shape bisection found two
# more refusal rules the old step-0 fence tripped at once: (R1) expansion of an env var the guard cannot resolve is refused EVEN
# WHEN THE VAR IS SET - `echo "$HIMMEL_REPO"` refused, `d=$(printenv
# HIMMEL_REPO); echo "$d"` accepted; (R2) a `[ ]` test on a value derived from
# command substitution is refused - `a=$(printenv X); if [ -z "$a" ]` refused,
# `if h=$(printenv X); then` (branching on exit status, not a `[ ]` test on
# the captured value) accepted. The old fence's own
# `if [ -z "$HIMMEL_REPO" ] ... elif [ "$cwd_common" -ef "$HIMMEL_REPO/.git" ]`
# lane comparison hit both. Step 0 now enters through ONE call with no
# lane-comparison branching left in the fence:
#
#   if himmel_repo=$(printenv HIMMEL_REPO | grep .); then
#       bash "$himmel_repo/scripts/cr/pr-check-context.sh"
#   else
#       echo "pr-check: HIMMEL_REPO is unset or empty ..." >&2; exit 2
#   fi
#
# The `| grep .` matches only a non-empty line, so a set-but-EMPTY
# HIMMEL_REPO fails the assignment and takes the else branch too (see the
# Usage note below) - without it, `printenv HIMMEL_REPO` on an empty var
# still exits 0, and the if-branch runs with himmel_repo="", collapsing to
# `bash "/scripts/cr/pr-check-context.sh"`: under Git Bash on Windows that is
# `C:\scripts\cr\pr-check-context.sh`, a location an ORDINARY user can create
# without admin rights, and a file planted there would run AS THE TRUSTED
# ENTRY POINT ahead of every check below. Do not remove the `| grep .`.
#
# Everything the old fence's `if`/`elif`/`else` used to decide - unset vs
# empty vs the himmel/adopter lane comparison - now happens INSIDE this
# script, against real shell variables the guard never sees (see "Anchor +
# delegation" below).
#
# Anchor + delegation. himmel's location MUST come from outside
# the repo under review (a crafted repo can carry its
# own scripts/cr/critic-panel.sh or bake any path into its own pre-push
# hook), so this script reads HIMMEL_REPO from its OWN process environment -
# never re-derived from cwd or a repo-supplied file - and refuses (exit 2) if
# it is unset OR EMPTY, naming the remedy. It then compares the cwd's
# git-common-dir against `$HIMMEL_REPO/.git` by inode (`-ef`, so a trailing
# slash / symlink / slash-style / Windows-casing difference cannot
# misclassify it):
#   - MATCH    -> anchor_lane=himmel.   himmel_dir = this cwd's own
#     `--show-toplevel` (the branch/worktree, NOT the anchor) - deliberate:
#     it is what lets a change to scripts/cr/ review ITSELF.
#   - NO MATCH -> anchor_lane=adopter. himmel_dir = the anchor, NEVER
#     anything the reviewed repo supplied.
# On the himmel lane, when NOT already the anchor itself, the branch's
# changes to the guarded paths in cr_guarded below - scripts/cr/,
# scripts/lib/, scripts/guardrails/lib.sh, scripts/check-ci.sh and
# scripts/handover/resolve-active-item.sh (the merge-base diff of COMMITTED history PLUS WORKING-TREE and
# UNTRACKED changes, scoped to those paths; the runbook's step-0 himmel-lane
# precheck runs the same diff, and its silence is necessary, not sufficient,
# for this script's "no") are classified TRI-STATE into
# `cr_diff_state`: "no" (every git call succeeded, the set is empty), "yes"
# (every git call succeeded, the set is non-empty), or "unknown" (merge-base
# could not be computed, OR any of the three git calls failed - either
# failure is treated identically: never delegate on an unknown diff). The
# exact set decided on is printed as `cr_diff_files=` below. When
# cr_diff_state=yes AND this run is not itself the
# verified delegate (the recursion guard - see "Identity handshake, not a
# boolean" below) AND the branch carries its own
# scripts/cr/pr-check-context.sh, this run appends one `delegation` row to the
# CR ledger through the ANCHOR's own ledger-append.sh, prints a stderr
# diagnostic, then re-execs the BRANCH's copy of this same script with
# PR_CHECK_ANCHOR_DELEGATED="$anchor" set (the delegating anchor's OWN path,
# not a bare `1` - see "Identity handshake, not a boolean" below). That
# disables the delegate copy's own delegation check, so it produces the
# actual context instead of re-delegating forever. The trusted anchor is what
# decides delegation happens and logs it - the branch copy never elects
# itself.
#
# THE single guarantee: himmel_dir may be left pointing
# at the BRANCH ONLY IF cr_diff_state=no (the diff touches no cr_guarded
# path and their bytes match the anchor's at step 0), OR the delegation is provably
# logged (verified_delegate=yes -
# this run IS a verified delegate a genuine anchor handed off to - OR
# ledger_written=yes - this run IS the anchor and its own ledger-append.sh
# call just succeeded). This is now enforced by ONE assertion at the very end
# of the decision, not by three separate per-branch `himmel_dir="$anchor"`
# patches: three CR findings (soft-decline on a failed ledger write, a
# spoofed/foreign recursion guard, and an unknown merge-base) were each the
# SAME defect - a branch of this decision that left himmel_dir at the branch
# when it should not have - independently patched where each was found. The
# single assertion is what now guarantees it structurally: a future branch of
# this decision that forgets to reset himmel_dir is caught there instead of
# shipping. A failed ledger write (most commonly: the anchor checkout
# predates the delegation kind, so its ledger-append.sh does not know the
# "delegation" kind yet - a genuine bootstrap defect, not just a test
# artifact, since ANY branch that both adds a new ledger kind and delegates
# hits it) no longer aborts the run - the invariant is "never delegate
# UNLOGGED", and declining to delegate satisfies that exactly. This run
# instead WARNS on stderr, does NOT delegate, and the end-of-decision
# assertion falls back to the anchor's own (trusted, conservative) code.
#
# Identity handshake, not a boolean.
# PR_CHECK_ANCHOR_DELEGATED is set to the DELEGATING ANCHOR'S OWN PATH, never
# a bare `1`. A bare boolean was unsafe: ANY pre-existing non-empty value in
# the process environment - a stray export, a leftover from an earlier run, a
# hostile launching shell - would satisfy `[ -z "$PR_CHECK_ANCHOR_DELEGATED" ]`
# just as well as a genuine handoff, and all three of these would then happen
# at once: delegation gets SUPPRESSED (so no ledger row is ever written),
# himmel_dir stays the BRANCH (so the branch's own unreviewed scripts/cr/
# executes on every later /pr-check fence), and the run still PRINTS
# delegated=yes (claiming the anchor delegated deliberately when it never ran
# at all) - the exact "logged claim vs. unlogged reality" gap the ledger
# exists to prevent.
#
# Binding the guard to the anchor's PATH alone would still let a STALE value
# verify - a value equal to $anchor left over from an
# EARLIER run in the same shell verifies at ANY LATER branch/head, not just
# the run it was minted for, reproducing the same suppressed-ledger-row /
# delegated=yes gap a bare boolean has, just narrower (stray/stale values only -
# forging the value outright grants no capability the actor does not already
# have from controlling $HIMMEL_REPO itself, so that is not the threat this
# closes). PR_CHECK_ANCHOR_DELEGATED now carries a 4-field capability,
# "$anchor|$branch|$head|$nonce", minted fresh for each delegation and bound
# to the (branch, head) it is handed off for. The nonce is also recorded in a
# file under the shared git-common-dir, BRANCH- AND HEAD-SCOPED
# ($git_dir/cr-delegation/$branch/$head, mirroring cr-prior-blocking/<branch>
# and cr-aggregate-verdicts/<branch> in write-verdicts.sh) - NOT one shared
# file: $git_dir is the SAME
# shared git-common-dir across every worktree in the checkout, and himmel
# runs concurrent /pr-check on independent branches by design
# (afk-shift), so a single unscoped file would let lane B's mint
# overwrite lane A's before lane A's delegate reads it - lane A's
# verification would then fail on the nonce (fail-safe: it never wrongly
# ACCEPTS) but, since its own recursion guard never got to fire, it
# delegates AGAIN, writing a second, spurious `delegation` ledger row for
# the same (branch, head). Branch-scoping closes that: two concurrent
# anchors touching different branches mint to different files and never
# collide. Branch alone is only HALF the reason -
# two overlapping checks on the SAME branch at DIFFERENT heads still
# collided on one slot (the identical defect, one level down), so head is
# also part of the path, not just a field inside the file. mkdir -p's the
# branch's parent directory (a
# nested branch like fix/x needs the same treatment write-verdicts.sh's own
# branch-scoped paths do) and its own write's exit status is checked - see
# the mint site below; a failed write must not delegate, same posture as a
# failed ledger-append.sh call - and the mint (both
# the nonce and the capability FILE) happens before the ledger row is ever
# appended: a failed WRITE after an already-logged row would leave a real
# `delegation` row on record for a handoff that never happened, and worse,
# ledger_written would already be yes - condition (c) of the end-of-decision
# assertion below - leaving himmel_dir at the BRANCH for a delegation that
# never occurred. Minting first means a failed write never reaches
# ledger-append.sh at all. The delegate verifies the anchor field the same
# inode-safe way as before AND that branch/head/nonce all match its own
# resolved branch/head and the file's contents, THEN CONSUMES it via
# `rm -f` (unlink), not `: >` truncation - an unlink is
# atomic (the directory entry either still names this inode or it doesn't,
# no partial-write window) - with its OWN exit status checked: an
# unconsumable capability is by definition not one-time, so a failed rm
# fails CLOSED (does not verify) rather than trusting a match it could not
# actually retire. (This does not defend against two DIFFERENT /pr-check
# processes both reading the file before either unlinks it - that needs two
# runs racing on the SAME branch at the SAME head, which the repo's
# single-writer convention rules out independently of this script.) A
# leftover from an earlier run now carries an earlier head and is rejected,
# not merely an earlier path. Legacy shape: a bare anchor PATH with no "|"
# (what an older anchor checkout still emits) is NO LONGER accepted - once
# the anchor itself carries this
# code it only ever mints the new 4-field shape, so after the upgrade window
# the only bare-path values still in circulation are exactly the
# stale/stray ones this check exists to reject; accepting them unbound and
# unconsumed would swallow this check's whole purpose. Consequence,
# deliberately accepted: an OLDER anchor handing a bare path to a NEWER
# delegate no longer verifies either - the delegate declines and (himmel
# lane, diff still touching scripts/cr/) delegates AGAIN itself, minting the
# new shape; that second hop's own delegate verifies normally. It converges
# after exactly ONE extra hop - every hop still logged, never unlogged,
# never infinite - at the cost of one extra ledger row, confined to the
# window between this landing and the primary checkout picking it up.
# Anything that does not verify: empty, "1", a stale path, a stale or
# already-consumed capability, a capability minted for a
# different branch or head - is treated as "not delegated", so the run
# proceeds through the normal delegation logic, which either delegates (and
# logs it) or soft-declines (and warns) - both safe, both logged.
# delegated=yes is printed ONLY on the verified-handshake path.
#
# Usage: pr-check-context.sh
#   No arguments - /pr-check itself takes none, ever. There is
#   no retarget: cwd selects the repo under review; HIMMEL_REPO (this
#   script's own env, re-read on every invocation including a delegated one)
#   selects the trusted anchor; the anchor/lane comparison above then picks
#   which checkout's scripts/cr/ actually runs. No fence in the runbook ever
#   cd's.
#   A set-but-EMPTY HIMMEL_REPO now hits the fence-level guard FIRST and
#   never reaches this script's own check #1 at all: the step-0 fence pipes
#   the assignment through `grep .` - `if himmel_repo=$(printenv HIMMEL_REPO
#   | grep .); then` - and `grep .` matches only a non-empty line, so an
#   empty `printenv` output fails the assignment and the fence takes its
#   else branch (the same "unset or empty" remedy message and exit 2 an
#   unset var gets), never invoking this script.
#   Before this fix the fence had no `| grep .`: `printenv HIMMEL_REPO` on a
#   set-but-empty var still printed (an empty line) and exited 0, so the old
#   `if himmel_repo=$(printenv HIMMEL_REPO); then` branch was taken with
#   `himmel_repo=""`, and `bash "$himmel_repo/scripts/cr/..."` collapsed to
#   `bash "/scripts/cr/pr-check-context.sh"` - an absolute path with no
#   leading directory. On a POSIX host with nothing at that path bash merely
#   reported "No such file or directory", rc=127 - documented at the time as
#   "fail-closed" - but under Git Bash on Windows that path resolves to
#   `C:\scripts\cr\pr-check-context.sh`, a location an ORDINARY user can
#   create without admin rights, and a file planted there would have
#   executed AS THE TRUSTED ENTRY POINT ahead of every check below. Do not
#   remove the `| grep .` from the fence.
#   This script's own check #1 below still guards every OTHER entry path (a
#   direct invocation, a test harness) the fence-level `| grep .` does not
#   gate. Remedy either way: adopt/setup wires HIMMEL_REPO into
#   settings.json `env`, or export it non-empty in the launching shell, then
#   re-run.
#
# Stdout contract - one "pr-check-context: key=value" line per datum, so the
# orchestrating session can read these back as literals in later fences (the
# prefix is grep-able and mirrors the old fence's
# "pr-check: repo=... branch=... base=... head=..." transcript line):
#   pr-check-context: himmel_dir=<absolute path to the checkout THIS run's
#     scripts/cr/ actually come from - the branch's own on the himmel lane,
#     the anchor on the adopter lane>
#   pr-check-context: repo=<absolute path to the repo under review ($PWD)>
#   pr-check-context: branch=<current branch>
#   pr-check-context: head=<full HEAD SHA>
#   pr-check-context: base=<protected default branch: main or master>
#   pr-check-context: marker=<path to the pending CR marker for this branch>
#   pr-check-context: lane=<the marker's 3rd field (full|docs-audit|...), or
#     empty when the marker does not exist yet>
#   pr-check-context: anchor_lane=<himmel|adopter, from the HIMMEL_REPO
#     git-common-dir comparison above - NOT the same field as lane= above,
#     which is the marker's own 3rd field and means something unrelated>
#   pr-check-context: no_marker_review=<yes|no - "yes" only on the adopter lane
#     with no CR marker (an adopted repo has no pre-push hook to write one):
#     the runbook reviews against origin/<base> instead of
#     stopping at "nothing to do". The default branch never gets here (exit 4)>
#   pr-check-context: delegated=<yes|no - "yes" only on the run that IS the
#     verified delegate (PR_CHECK_ANCHOR_DELEGATED carries a capability this
#     run's own (branch, head, and the one-time nonce recorded on disk) all
#     verify against, not merely "is set" - see "Identity handshake, not a
#     boolean" above): the branch copy the anchor handed off to, which then
#     produces the actual context>
#   pr-check-context: cr_diff_files=<comma-joined, sorted, deduped set this
#     run decided on for cr_diff_state - the merge-base diff of
#     committed history plus working-tree/untracked changes under the
#     cr_guarded paths; empty when cr_diff_state is
#     no or unknown>
# Nothing else is written to stdout; diagnostics go to stderr.
#
# Side effects: pre-truncates (via scripts/cr/write-verdicts.sh)
# the two branch-scoped verdict scratch files under the reviewed repo's
# shared git-common-dir - see the comments below for why. A
# delegating anchor run also appends one `delegation` row to the CR ledger
# before handing off, and does NOT itself truncate the verdict-scratch files
# - the delegate run does that when IT resolves context, exactly once.
#
# Exit codes:
#   0  context resolved and printed, and either the verdict files were
#      truncated or this run delegated cleanly to the branch copy (which
#      then exits 0 itself, having done the truncation)
#   2  HIMMEL_REPO is unset or empty (no trusted anchor); this himmel
#      checkout could not be confirmed (scripts/cr/critic-panel.sh missing
#      under the resolved HIMMEL_ROOT); $PWD is not a git work tree; or a
#      verdict-file truncation failed. NOTE: a himmel-lane checkout whose own
#      toplevel cannot be resolved via `git rev-parse --show-toplevel` is NOT
#      in this list - like an unreadable diff or a failed merge-base, it
#      degrades to the anchor (rc=0, delegated=no) rather than aborting; see
#      "Anchor + delegation" above. Likewise a failed delegation ledger write
#      is NOT in this list any more - it warns on stderr and continues to a
#      normal exit 0 (delegated=no) instead of aborting; see "Anchor +
#      delegation" above.
#   3  the current branch name contains a character outside the safe alphabet
#      [A-Za-z0-9._/+-] that could break out of a substituted-literal fence
#      downstream; nothing is printed and no side effect runs
set -uo pipefail

unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE \
    GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_PREFIX \
    GIT_CONFIG GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM GIT_CONFIG_PARAMETERS \
    GIT_CONFIG_COUNT GIT_LITERAL_PATHSPECS GIT_GLOB_PATHSPECS \
    GIT_NOGLOB_PATHSPECS GIT_ICASE_PATHSPECS GIT_REPLACE_REF_BASE
while IFS='=' read -r gcvar _; do
    unset "$gcvar"
done < <(env | grep -E '^GIT_CONFIG_(KEY|VALUE)_[0-9]+=')
export GIT_CONFIG_NOSYSTEM=1

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
HIMMEL_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

pr_mode=0 pr_num="" pr_head="" pr_branch=""
if [ "$#" -gt 0 ]; then
    if [ "$#" -ne 6 ] || [ "$1" != "--pr" ] || [ "$3" != "--head" ] || [ "$5" != "--branch" ] \
        || ! [[ "$2" =~ ^[1-9][0-9]{0,8}$ ]] || ! [[ "$4" =~ ^[0-9a-f]{40}$ ]] || [ -z "$6" ]; then
        echo "usage: pr-check-context.sh [--pr <n> --head <40-hex sha> --branch <name>]" >&2
        exit 2
    fi
    pr_mode=1 pr_num="$2" pr_head="$4" pr_branch="$6"
fi

anchor="${HIMMEL_REPO:-}"
if [ -z "$anchor" ]; then
    echo "pr-check-context: HIMMEL_REPO is unset or empty - cannot locate himmel from a trusted source outside the repo under review; adopt/setup wires it into settings.json env, or export it in your launching shell, then re-run" >&2
    exit 2
fi
if [ "$pr_mode" = 1 ] && { ! [ "$HIMMEL_ROOT" -ef "$anchor" ] || ! [ -d "$anchor/.git" ]; }; then
    echo "pr-check-context: --pr runs only through the anchor's copy ($anchor/scripts/cr/pr-check-context.sh) in the anchor's primary checkout, never a branch copy or a linked worktree ($SCRIPT_DIR) - nothing was reviewed" >&2
    exit 2
fi

hand_off_to_anchor() {
    if [ ! -f "$anchor/scripts/cr/pr-check-context.sh" ]; then
        echo "pr-check-context: entered through a non-anchor copy ($SCRIPT_DIR) and the anchor carries no scripts/cr/pr-check-context.sh ($anchor) - refusing to let this copy decide; fix HIMMEL_REPO, then re-run" >&2
        exit 2
    fi
    echo "pr-check-context: entered through a non-anchor copy ($SCRIPT_DIR) - handing off to the anchor's copy ($anchor/scripts/cr/pr-check-context.sh)" >&2
    exec bash "$anchor/scripts/cr/pr-check-context.sh"
}
if ! [ "$HIMMEL_ROOT" -ef "$anchor" ]; then
    guard_anchor="${PR_CHECK_ANCHOR_DELEGATED:-}"
    case "$guard_anchor" in
        *'|'*'|'*'|'*) ;;
        *) hand_off_to_anchor ;;
    esac
    guard_anchor="${guard_anchor%|*}"
    guard_anchor="${guard_anchor%|*}"
    guard_anchor="${guard_anchor%|*}"
    if ! { [ -n "$guard_anchor" ] && [ "$guard_anchor" -ef "$anchor" ]; }; then
        hand_off_to_anchor
    fi
fi

if [ ! -f "$HIMMEL_ROOT/scripts/cr/critic-panel.sh" ]; then
    echo "pr-check-context: cannot find $HIMMEL_ROOT/scripts/cr/critic-panel.sh - HIMMEL_ROOT resolved wrong, aborting" >&2
    exit 2
fi

repo="$PWD"
if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    echo "pr-check-context: $repo is not a git work tree - aborting" >&2
    exit 2
fi

looks_like_absolute_path() {
    case "$1" in
        /*|[A-Za-z]:[/\\]*) return 0 ;;
        *) return 1 ;;
    esac
}
raw_common=$(git rev-parse --git-common-dir 2>/dev/null)
cwd_common=""
if looks_like_absolute_path "$raw_common"; then
    cwd_common="$raw_common"
elif [ -n "$raw_common" ]; then
    cwd_common=$(CDPATH='' cd -P -- "./$raw_common" 2>/dev/null && pwd -P)
fi
if looks_like_absolute_path "$cwd_common" && [ "$cwd_common" -ef "$anchor/.git" ]; then
    anchor_lane=himmel
    if himmel_dir=$(git rev-parse --show-toplevel); then
        himmel_dir_is_anchor=no
        if [ "$himmel_dir" -ef "$anchor" ]; then
            himmel_dir_is_anchor=yes
        fi
    else
        echo "pr-check-context: could not resolve this checkout's toplevel via git rev-parse --show-toplevel - falling back to the anchor ($anchor); this branch's own scripts/cr/ was NOT self-reviewed this run" >&2
        himmel_dir="$anchor"
        himmel_dir_is_anchor=yes
    fi
else
    if ! looks_like_absolute_path "$cwd_common"; then
        echo "pr-check-context: could not resolve an absolute git-common-dir for $repo (raw value '$raw_common') - falling to the adopter lane" >&2
    fi
    anchor_lane=adopter
    himmel_dir="$anchor"
    himmel_dir_is_anchor=yes
fi

if [ "$pr_mode" = 1 ]; then
    himmel_dir="$anchor"
    himmel_dir_is_anchor=yes
    branch="$pr_branch"
else
    branch=$(git branch --show-current)
fi
case "$branch" in
    *[!A-Za-z0-9._/+-]*)
        offending=$(printf '%s' "$branch" | tr -d 'A-Za-z0-9._/+-')
        echo "pr-check-context: branch name '$branch' contains character(s) outside the safe alphabet [A-Za-z0-9._/+-] ('$offending') that could break out of a substituted-literal /pr-check fence - rename the branch and re-run" >&2
        exit 3
        ;;
esac
if [ "$pr_mode" = 1 ]; then
    # swallow-ok: an unresolvable PR ref is refused on the next line (exit 2)
    head=$(git rev-parse --verify --quiet "refs/himmel/outside/$pr_num^{commit}" 2>/dev/null) || head=""
    if [ "$head" != "$pr_head" ]; then
        echo "pr-check-context: refs/himmel/outside/$pr_num is not at $pr_head (it is at '${head:-nothing}') - fetch the PR head first, nothing was reviewed" >&2
        exit 2
    fi
    if ! git check-ref-format --branch "$pr_branch" >/dev/null 2>&1; then
        echo "pr-check-context: --branch is not a valid branch name (git check-ref-format --branch refuses it) - nothing was reviewed" >&2
        exit 2
    fi
    # shellcheck source=../lib/outside-contributors.sh
    # shellcheck disable=SC1091
    . "$anchor/scripts/lib/outside-contributors.sh" || { echo "pr-check-context: cannot load $anchor/scripts/lib/outside-contributors.sh - nothing was reviewed" >&2; exit 2; }
    # shellcheck source=../lib/timeout-bin.sh
    # shellcheck disable=SC1091
    . "$anchor/scripts/lib/timeout-bin.sh" 2>/dev/null || _TIMEOUT_BIN=""
    if [ -z "${_TIMEOUT_BIN:-}" ]; then
        echo "pr-check-context: no GNU timeout on PATH, so the forge read cannot be bounded - nothing was reviewed" >&2
        exit 2
    fi
    pr_col=0
    outside_branch_collides "$pr_branch" || pr_col=$?
    if [ "$pr_col" -eq 0 ]; then
        echo "pr-check-context: --branch collides with a local branch (names compared without case), and the verdict files key on that name - nothing was reviewed" >&2
        exit 2
    fi
    if [ "$pr_col" -ne 1 ]; then
        echo "pr-check-context: cannot list the local branches to check --branch for a collision - nothing was reviewed" >&2
        exit 2
    fi
    pr_gh=(gh)
    [ ! -f "$anchor/scripts/lib/gh-read.sh" ] || pr_gh=(bash "$anchor/scripts/lib/gh-read.sh")
    # swallow-ok: an unreadable or empty answer is refused by the check on the same line (exit 2)
    if ! pr_forge="$("$_TIMEOUT_BIN" -k 5 20 "${pr_gh[@]}" pr view "$pr_num" --json headRefName --jq .headRefName 2>/dev/null)" || [ -z "$pr_forge" ]; then
        echo "pr-check-context: cannot read PR #$pr_num's headRefName from the forge - nothing was reviewed" >&2
        exit 2
    fi
    if [ "$pr_forge" != "$pr_branch" ]; then
        echo "pr-check-context: --branch '$pr_branch' is not PR #$pr_num's headRefName - nothing was reviewed" >&2
        exit 2
    fi
else
    head=$(git rev-parse HEAD)
fi
git_dir=$(git rev-parse --git-common-dir)
marker="$git_dir/cr-pending/$branch"

guard_val="${PR_CHECK_ANCHOR_DELEGATED:-}"
verified_delegate=no
cap_file="$git_dir/cr-delegation/$branch/$head"
if [ -n "$guard_val" ]; then
    case "$guard_val" in
    *'|'*)
        g_nonce="${guard_val##*|}"
        g_rest="${guard_val%|*}"
        g_head="${g_rest##*|}"
        g_rest="${g_rest%|*}"
        g_branch="${g_rest##*|}"
        g_anchor="${g_rest%|*}"
        anchor_ok=no
        if [ -d "$g_anchor" ] && [ -d "$anchor" ]; then
            ! [ "$g_anchor" -ef "$anchor" ] || anchor_ok=yes
        elif [ "$g_anchor" = "$anchor" ]; then
            anchor_ok=yes
        fi
        if [ "$anchor_ok" = yes ] && [ "$g_branch" = "$branch" ] \
           && [ "$g_head" = "$head" ] && [ -f "$cap_file" ]; then
            cap_line=$(cat "$cap_file" 2>/dev/null) || cap_line=""
            cf_nonce="${cap_line##*|}"
            cf_rest="${cap_line%|*}"
            cf_head="${cf_rest##*|}"
            cf_branch="${cf_rest%|*}"
            if [ -n "$cf_nonce" ] && [ "$cf_nonce" = "$g_nonce" ] \
               && [ "$cf_branch" = "$branch" ] && [ "$cf_head" = "$head" ]; then
                if rm "$cap_file" 2>/dev/null; then
                    verified_delegate=yes
                fi
            fi
        fi
        ;;
    *)
        ;;
    esac
fi

if ! [ "$HIMMEL_ROOT" -ef "$anchor" ] && [ "$verified_delegate" = no ]; then
    if [ -n "${PR_CHECK_ANCHOR_HANDED_OFF:-}" ]; then
        echo "pr-check-context: the anchor ($anchor) delegated to this copy ($SCRIPT_DIR) again with a capability it cannot verify - refusing rather than hand off in a loop" >&2
        exit 2
    fi
    export PR_CHECK_ANCHOR_HANDED_OFF=1
    hand_off_to_anchor
fi

step0_head_loaded=no
if [ "$pr_mode" = 0 ]; then
    # shellcheck source=scripts/cr/pr-check-step0-head.sh
    # shellcheck disable=SC1091
    if . "$SCRIPT_DIR/pr-check-step0-head.sh" 2>/dev/null; then
        step0_head_loaded=yes
        if [ -n "$branch" ] && ! step0_left="$(step0_head_clear "$branch")"; then
            echo "pr-check-context: WARNING - could not clear the step 0 head record: $step0_left is still there; remove it" >&2
        fi
    else
        echo "pr-check-context: WARNING - cannot load $SCRIPT_DIR/pr-check-step0-head.sh, so no step 0 head record was cleared or written; this checkout is incomplete and its panel-first-pass.sh cannot run either - update it" >&2
    fi
fi

# shellcheck source=../guardrails/lib.sh
# shellcheck disable=SC1091
if ! . "$HIMMEL_ROOT/scripts/guardrails/lib.sh" 2>/dev/null; then
    echo "pr-check-context: cannot source guardrails/lib.sh - aborting" >&2
    exit 2
fi
base=$(default_branch "$repo")
[ -n "$base" ] || base=main

if [ -z "$branch" ]; then
    echo "pr-check-context: HEAD is detached - refusing to certify a detached checkout; check out the worker's own worktree branch and re-run" >&2
    exit 4
fi
if [ "$branch" = "$base" ]; then
    echo "pr-check-context: resolved branch '$branch' is the default branch - refusing to run /pr-check from the primary checkout on $base; run it from the worker's own worktree branch instead" >&2
    exit 4
fi

base_ref="refs/remotes/origin/$base"
if ! git rev-parse --verify -q "$base_ref" >/dev/null 2>&1; then
    base_ref="refs/heads/$base"
fi

gitd() { git --no-replace-objects -c core.fsmonitor=false -c core.untrackedCache=false "$@"; }
cr_guarded="scripts/cr scripts/lib scripts/api-lane scripts/ledger scripts/peer-bridge/untaint.sh scripts/guardrails/lib.sh scripts/guardrails/phi-egress-lib.sh scripts/check-ci.sh scripts/ci/check-pr-body-local.sh scripts/handover/resolve-active-item.sh
scripts/ci/home-canary.sh scripts/ci/run-shell-tests.sh scripts/ci/live-witness.sh scripts/ci/suite-ledger.sh scripts/ci/impacted-selection.sh scripts/handover/fleet-slice-exec.sh scripts/verify/llm-health-budget.mjs scripts/lanes/model-price.mjs scripts/lanes/lib/model-prices.tsv
scripts/eval/cr-ledger/cr_ledger_eval.py scripts/eval/lib/eval_runs.py
scripts/handover/cr-scores.sh scripts/handover/cr-tune.sh scripts/handover/coderabbit-count.mjs scripts/handover/standards-cadence.sh scripts/handover/known-findings.sh scripts/handover/known-findings.json scripts/handover/critics.json scripts/handover/perspectives/evidence-claim.md scripts/handover/perspectives/outside-security.md scripts/handover/install-cr-gate.sh scripts/handover/set-impl-family.sh scripts/handover/blast-scope.cjs scripts/handover/critic-pair.cjs scripts/handover/single-family.sh scripts/handover/claude-floor.mjs
scripts/handover/resolve-active-item-report.sh scripts/handover/chief-kit/cr-disposition.sh
scripts/handover/append-cr-findings.sh scripts/handover/append-cr-bugs.sh scripts/handover/bug.sh
scripts/handover/merge-on-green.sh scripts/handover/take-back.sh scripts/handover/queue-lock.sh
scripts/lanes/lib/claude-sessions.sh scripts/telegram/chief-census.sh
scripts/hooks/check-commit-msg.sh scripts/hooks/block-fork-sync-pr.sh scripts/hooks/lib/hook-jq.sh scripts/hooks/hook-integrity.js scripts/hooks/hook-integrity-lock.sh scripts/hooks/lib/harness-tool-translate.js scripts/hooks/record-hook-integrity.sh scripts/hooks/run-hook-with-bash.js scripts/lanes/cloud-route.mjs scripts/lanes/git-clean.mjs scripts/lanes/route.mjs scripts/models/model-data.mjs scripts/models/supported-models.json
scripts/clean-garden.sh scripts/worktree.sh scripts/clean.sh scripts/_new-worktree.sh scripts/unlanded-work.sh scripts/setup/dedupe-plugin-installs.sh
scripts/observability/session-run-hook.ts scripts/observability/session-run-ledger.ts
scripts/hermes/invoke.sh scripts/hermes/egress-gate.sh scripts/codex/dispatch-codex-exec.sh scripts/codex/codex-arg-filter.sh scripts/codex/companion-liveness.sh scripts/codex/reap-mcp-fleet.sh
scripts/guardrails/egress-matrix-eval.mjs scripts/guardrails/egress-matrix.json scripts/guardrails/phi-list-paths.cjs
scripts/state/alerts.mjs scripts/state/db.mjs scripts/state/himmel-state.mjs scripts/state/ingest.mjs scripts/state/ledger.mjs scripts/state/open-readonly.mjs scripts/state/reducers.mjs scripts/state/shadow.mjs scripts/state/tree-rows.mjs scripts/state/way-steps.mjs
scripts/statusline/usage-cache-producer.sh scripts/skill-index/build-skill-index.sh scripts/skill-index/ensure-skill-index.sh
scripts/handover/chief-kit/priority.sh scripts/handover/chief-kit/fill_order.py
scripts/t3/thread-list.sh scripts/t3/thread-slots.sh scripts/t3/chief-send.sh scripts/t3/t3-send.sh scripts/hooks/t3-maintainer-lib.sh
scripts/lanes/usage-status.ts scripts/lanes/bank-status-core.mjs scripts/lanes/funded-max-pct.mjs scripts/lanes/openrouter-cost.sh
scripts/lanes/resolve.mjs scripts/lanes/check.mjs scripts/lanes/probe.mjs scripts/lanes/set-lane-override.mjs scripts/lanes/profile-managed.cjs scripts/himmelctl/lib/config-keys.json
scripts/observability/quota-sources.ts
scripts/telegram/alibaba-probe-once.ts scripts/telegram/quota-gauge.ts scripts/telegram/quota-gauge-alibaba.ts
scripts/telegram/chief-route.ts scripts/telegram/live-chief.ts scripts/telegram/key-brief.ts scripts/telegram/bus.ts scripts/telegram/poller.ts
scripts/telegram/lockdown.ts scripts/telegram/peer-notify-route.ts
scripts/telegram/chief-heartbeat-watch.ts
scripts/telegram/router.ts scripts/telegram/auto-action.ts scripts/telegram/telegram-api.ts scripts/telegram/session-status.ts
scripts/telegram/log-timestamp.ts scripts/telegram/gate.ts scripts/telegram/afk-sudo-route.ts scripts/telegram/run.ts scripts/telegram/routes.ts scripts/telegram/reply-chat.ts scripts/telegram/profiles.ts scripts/telegram/profiles.json
scripts/jira/src/release/pinned.ts scripts/jira/src/release/verbatim.ts scripts/jira/src/release/fence-ancestry.ts scripts/jira/src/release/chief-thread.ts scripts/jira/src/env-file.ts scripts/jira/src/handover-root.ts scripts/jira/src/release/paths.ts scripts/jira/src/release/process-mark.ts scripts/jira/src/release/sign-lint.ts scripts/jira/src/release/engine-core.ts scripts/jira/src/release/signer.ts scripts/jira/src/release/spec-sign.ts
scripts/jira/src/release/admits.ts scripts/jira/src/release/core.ts scripts/jira/src/release/filing-rules.ts scripts/jira/src/release/judge-input.ts scripts/jira/src/release/ledger.ts scripts/jira/src/release/lines.ts scripts/jira/src/release/operator-acts.ts scripts/jira/src/release/operator-work.ts scripts/jira/src/release/pin-seal.ts scripts/jira/src/release/reducer.ts scripts/jira/src/release/types.ts scripts/jira/src/release/version-writes.ts
scripts/jira/src/commands/admissions-ledger.ts scripts/jira/src/live-test-guard.ts scripts/jira/src/mirror-cursor.ts
scripts/jira/src/release/pinned.js scripts/jira/src/release/verbatim.js scripts/jira/src/release/fence-ancestry.js scripts/jira/src/release/chief-thread.js scripts/jira/src/env-file.js scripts/jira/src/handover-root.js scripts/jira/src/release/paths.js scripts/jira/src/release/process-mark.js scripts/jira/src/release/sign-lint.js scripts/jira/src/release/engine-core.js scripts/jira/src/release/signer.js
scripts/jira/src/release/spec-sign.js scripts/jira/src/release/admits.js scripts/jira/src/release/core.js scripts/jira/src/release/filing-rules.js scripts/jira/src/release/judge-input.js scripts/jira/src/release/ledger.js scripts/jira/src/release/lines.js scripts/jira/src/release/operator-acts.js scripts/jira/src/release/operator-work.js
scripts/jira/src/release/pin-seal.js scripts/jira/src/release/reducer.js scripts/jira/src/release/types.js scripts/jira/src/release/version-writes.js scripts/jira/src/commands/admissions-ledger.js scripts/jira/src/live-test-guard.js scripts/jira/src/mirror-cursor.js
scripts/telegram/triage.ts scripts/telegram/transcribe.ts
scripts/telegram/huge-diff-guard.ts
scripts/telegram/lane-args.ts scripts/telegram/phi-egress-guard.ts scripts/telegram/round-guard.ts
scripts/telegram/config-restore-route.ts scripts/telegram/config-restore.py
scripts/lanes/plugin-profiles.mjs scripts/lanes/plugin-profiles.json scripts/lanes/balance-machines.mjs scripts/lanes/role-requires.mjs scripts/lanes/skill-cost.mjs scripts/lanes/skill-listing.mjs scripts/lanes/profile-settings.sh scripts/lanes/gc-launch-profiles.sh scripts/lanes/worker-pr-open.sh scripts/lanes/worker-burn.sh scripts/lanes/lib/burn-weights.sh
scripts/handover/chief-kit/worker-jira-status.sh scripts/handover/chief-kit/holds.py scripts/handover/chief-kit/size-override.sh
scripts/handover/chief-kit/chain-push-check.sh scripts/handover/chief-kit/delta-class.sh
marketplace/plugins/himmel-ops/scripts/humanizer-facts.py
scripts/handover/chief-kit/append-results.sh scripts/handover/chief-kit/worker-doc-lock.sh scripts/handover/chief-kit/owe.sh scripts/handover/chief-kit/owed-events.py
scripts/handover/chief-kit/bucket-gitleaks.sh scripts/handover/chief-kit/vault-status.sh
scripts/handover/chief-kit/close-facts.sh scripts/handover/chief-kit/proof_wake.py
scripts/handover/suite-coverage.sh
scripts/luna/cadence-alert.sh scripts/luna/vault-stall-alert.sh scripts/luna/qmd-embed-model.sh scripts/luna/qmd-reindex.sh
scripts/qmd/qmd-jina-gate.mjs scripts/qmd/vocab-expand.py scripts/station-ops/reap-orphan-scopes.sh
scripts/evidence/required.sh scripts/evidence/verify.py"
cr_pathspecs=(':(top)scripts/cr/' ':(top)scripts/lib/' ':(top)scripts/api-lane/' ':(top)scripts/ledger/' ':(top)scripts/peer-bridge/untaint.sh' ':(top)scripts/guardrails/lib.sh' ':(top)scripts/guardrails/phi-egress-lib.sh' ':(top)scripts/check-ci.sh'
    ':(top)scripts/ci/check-pr-body-local.sh'
    ':(top)scripts/ci/home-canary.sh' ':(top)scripts/ci/run-shell-tests.sh' ':(top)scripts/ci/live-witness.sh' ':(top)scripts/ci/suite-ledger.sh' ':(top)scripts/ci/impacted-selection.sh' ':(top)scripts/handover/fleet-slice-exec.sh' ':(top)scripts/verify/llm-health-budget.mjs' ':(top)scripts/lanes/model-price.mjs' ':(top)scripts/lanes/lib/model-prices.tsv'
    ':(top)scripts/handover/resolve-active-item.sh'
    ':(top)scripts/handover/resolve-active-item-report.sh' ':(top)scripts/handover/chief-kit/cr-disposition.sh'
    ':(top)scripts/handover/append-cr-findings.sh' ':(top)scripts/handover/append-cr-bugs.sh' ':(top)scripts/handover/bug.sh'
    ':(top)scripts/handover/merge-on-green.sh' ':(top)scripts/handover/take-back.sh' ':(top)scripts/handover/queue-lock.sh'
    ':(top)scripts/lanes/lib/claude-sessions.sh' ':(top)scripts/telegram/chief-census.sh'
    ':(top)scripts/hooks/check-commit-msg.sh' ':(top)scripts/hooks/block-fork-sync-pr.sh' ':(top)scripts/hooks/lib/hook-jq.sh' ':(top)scripts/hooks/hook-integrity.js' ':(top)scripts/hooks/hook-integrity-lock.sh' ':(top)scripts/hooks/lib/harness-tool-translate.js' ':(top)scripts/hooks/record-hook-integrity.sh' ':(top)scripts/hooks/run-hook-with-bash.js' ':(top)scripts/lanes/cloud-route.mjs' ':(top)scripts/lanes/git-clean.mjs' ':(top)scripts/lanes/route.mjs' ':(top)scripts/models/model-data.mjs' ':(top)scripts/models/supported-models.json'
    ':(top)scripts/clean-garden.sh' ':(top)scripts/worktree.sh' ':(top)scripts/clean.sh' ':(top)scripts/_new-worktree.sh' ':(top)scripts/unlanded-work.sh' ':(top)scripts/setup/dedupe-plugin-installs.sh'
    ':(top)scripts/observability/session-run-hook.ts' ':(top)scripts/observability/session-run-ledger.ts'
    ':(top)scripts/hermes/invoke.sh' ':(top)scripts/hermes/egress-gate.sh' ':(top)scripts/codex/dispatch-codex-exec.sh' ':(top)scripts/codex/codex-arg-filter.sh' ':(top)scripts/codex/companion-liveness.sh' ':(top)scripts/codex/reap-mcp-fleet.sh'
    ':(top)scripts/guardrails/egress-matrix-eval.mjs' ':(top)scripts/guardrails/egress-matrix.json' ':(top)scripts/guardrails/phi-list-paths.cjs'
    ':(top)scripts/state/alerts.mjs' ':(top)scripts/state/db.mjs' ':(top)scripts/state/himmel-state.mjs' ':(top)scripts/state/ingest.mjs' ':(top)scripts/state/ledger.mjs' ':(top)scripts/state/open-readonly.mjs' ':(top)scripts/state/reducers.mjs' ':(top)scripts/state/shadow.mjs' ':(top)scripts/state/tree-rows.mjs' ':(top)scripts/state/way-steps.mjs'
    ':(top)scripts/statusline/usage-cache-producer.sh'
    ':(top)scripts/skill-index/build-skill-index.sh' ':(top)scripts/skill-index/ensure-skill-index.sh'
    ':(top)scripts/handover/chief-kit/priority.sh' ':(top)scripts/handover/chief-kit/fill_order.py'
    ':(top)scripts/t3/thread-list.sh' ':(top)scripts/t3/thread-slots.sh' ':(top)scripts/t3/chief-send.sh' ':(top)scripts/t3/t3-send.sh' ':(top)scripts/hooks/t3-maintainer-lib.sh'
    ':(top)scripts/lanes/usage-status.ts' ':(top)scripts/lanes/bank-status-core.mjs' ':(top)scripts/lanes/funded-max-pct.mjs' ':(top)scripts/lanes/openrouter-cost.sh'
    ':(top)scripts/lanes/resolve.mjs' ':(top)scripts/lanes/check.mjs' ':(top)scripts/lanes/probe.mjs'
    ':(top)scripts/lanes/set-lane-override.mjs' ':(top)scripts/lanes/profile-managed.cjs' ':(top)scripts/himmelctl/lib/config-keys.json'
    ':(top)scripts/observability/quota-sources.ts'
    ':(top)scripts/telegram/alibaba-probe-once.ts' ':(top)scripts/telegram/quota-gauge.ts'
    ':(top)scripts/telegram/quota-gauge-alibaba.ts'
    ':(top)scripts/telegram/chief-route.ts' ':(top)scripts/telegram/live-chief.ts' ':(top)scripts/telegram/key-brief.ts' ':(top)scripts/telegram/bus.ts'
    ':(top)scripts/telegram/chief-heartbeat-watch.ts'
    ':(top)scripts/telegram/poller.ts' ':(top)scripts/telegram/router.ts'
    ':(top)scripts/telegram/lockdown.ts' ':(top)scripts/telegram/peer-notify-route.ts'
    ':(top)scripts/telegram/auto-action.ts' ':(top)scripts/telegram/telegram-api.ts'
    ':(top)scripts/telegram/session-status.ts'
    ':(top)scripts/telegram/log-timestamp.ts' ':(top)scripts/telegram/gate.ts' ':(top)scripts/telegram/afk-sudo-route.ts'
    ':(top)scripts/telegram/run.ts' ':(top)scripts/telegram/triage.ts' ':(top)scripts/telegram/routes.ts' ':(top)scripts/telegram/reply-chat.ts' ':(top)scripts/telegram/profiles.ts' ':(top)scripts/telegram/profiles.json'
    ':(top)scripts/jira/src/release/pinned.ts'
    ':(top)scripts/jira/src/release/verbatim.ts'
    ':(top)scripts/jira/src/release/fence-ancestry.ts'
    ':(top)scripts/jira/src/release/chief-thread.ts'
    ':(top)scripts/jira/src/env-file.ts'
    ':(top)scripts/jira/src/handover-root.ts'
    ':(top)scripts/jira/src/release/paths.ts' ':(top)scripts/jira/src/release/process-mark.ts'
    ':(top)scripts/jira/src/release/sign-lint.ts'
    ':(top)scripts/jira/src/release/engine-core.ts'
    ':(top)scripts/jira/src/release/signer.ts'
    ':(top)scripts/jira/src/release/spec-sign.ts'
    ':(top)scripts/jira/src/release/admits.ts' ':(top)scripts/jira/src/release/core.ts' ':(top)scripts/jira/src/release/filing-rules.ts'
    ':(top)scripts/jira/src/release/judge-input.ts' ':(top)scripts/jira/src/release/ledger.ts' ':(top)scripts/jira/src/release/lines.ts'
    ':(top)scripts/jira/src/release/operator-acts.ts' ':(top)scripts/jira/src/release/operator-work.ts' ':(top)scripts/jira/src/release/pin-seal.ts'
    ':(top)scripts/jira/src/release/reducer.ts' ':(top)scripts/jira/src/release/types.ts' ':(top)scripts/jira/src/release/version-writes.ts'
    ':(top)scripts/jira/src/commands/admissions-ledger.ts' ':(top)scripts/jira/src/live-test-guard.ts' ':(top)scripts/jira/src/mirror-cursor.ts'
    ':(top)scripts/jira/src/release/pinned.js' ':(top)scripts/jira/src/release/verbatim.js' ':(top)scripts/jira/src/release/fence-ancestry.js' ':(top)scripts/jira/src/release/chief-thread.js'
    ':(top)scripts/jira/src/env-file.js' ':(top)scripts/jira/src/handover-root.js' ':(top)scripts/jira/src/release/paths.js' ':(top)scripts/jira/src/release/process-mark.js'
    ':(top)scripts/jira/src/release/sign-lint.js' ':(top)scripts/jira/src/release/engine-core.js' ':(top)scripts/jira/src/release/signer.js'
    ':(top)scripts/jira/src/release/spec-sign.js' ':(top)scripts/jira/src/release/admits.js' ':(top)scripts/jira/src/release/core.js'
    ':(top)scripts/jira/src/release/filing-rules.js' ':(top)scripts/jira/src/release/judge-input.js' ':(top)scripts/jira/src/release/ledger.js'
    ':(top)scripts/jira/src/release/lines.js' ':(top)scripts/jira/src/release/operator-acts.js' ':(top)scripts/jira/src/release/operator-work.js'
    ':(top)scripts/jira/src/release/pin-seal.js' ':(top)scripts/jira/src/release/reducer.js' ':(top)scripts/jira/src/release/types.js'
    ':(top)scripts/jira/src/release/version-writes.js' ':(top)scripts/jira/src/commands/admissions-ledger.js' ':(top)scripts/jira/src/live-test-guard.js'
    ':(top)scripts/jira/src/mirror-cursor.js'
    ':(top)scripts/telegram/transcribe.ts'
    ':(top)scripts/telegram/huge-diff-guard.ts' ':(top)scripts/telegram/lane-args.ts'
    ':(top)scripts/telegram/phi-egress-guard.ts' ':(top)scripts/telegram/round-guard.ts'
    ':(top)scripts/telegram/config-restore-route.ts' ':(top)scripts/telegram/config-restore.py'
    ':(top)scripts/lanes/plugin-profiles.mjs' ':(top)scripts/lanes/plugin-profiles.json' ':(top)scripts/lanes/balance-machines.mjs' ':(top)scripts/lanes/role-requires.mjs' ':(top)scripts/lanes/skill-cost.mjs' ':(top)scripts/lanes/skill-listing.mjs' ':(top)scripts/lanes/profile-settings.sh' ':(top)scripts/lanes/gc-launch-profiles.sh'
    ':(top)scripts/lanes/worker-pr-open.sh' ':(top)scripts/lanes/worker-burn.sh' ':(top)scripts/lanes/lib/burn-weights.sh'
    ':(top)scripts/handover/chief-kit/worker-jira-status.sh' ':(top)scripts/handover/chief-kit/holds.py' ':(top)scripts/handover/chief-kit/size-override.sh'
    ':(top)scripts/handover/chief-kit/chain-push-check.sh' ':(top)scripts/handover/chief-kit/delta-class.sh'
    ':(top)marketplace/plugins/himmel-ops/scripts/humanizer-facts.py'
    ':(top)scripts/handover/chief-kit/append-results.sh' ':(top)scripts/handover/chief-kit/worker-doc-lock.sh' ':(top)scripts/handover/chief-kit/owe.sh' ':(top)scripts/handover/chief-kit/owed-events.py'
    ':(top)scripts/handover/chief-kit/bucket-gitleaks.sh' ':(top)scripts/handover/chief-kit/vault-status.sh'
    ':(top)scripts/handover/chief-kit/close-facts.sh' ':(top)scripts/handover/chief-kit/proof_wake.py'
    ':(top)scripts/handover/suite-coverage.sh'
    ':(top)scripts/luna/cadence-alert.sh' ':(top)scripts/luna/vault-stall-alert.sh' ':(top)scripts/luna/qmd-embed-model.sh' ':(top)scripts/luna/qmd-reindex.sh'
    ':(top)scripts/qmd/qmd-jina-gate.mjs' ':(top)scripts/qmd/vocab-expand.py' ':(top)scripts/station-ops/reap-orphan-scopes.sh'
    ':(top)scripts/evidence/required.sh' ':(top)scripts/evidence/verify.py'
    ':(top)scripts/eval/cr-ledger/cr_ledger_eval.py' ':(top)scripts/eval/lib/eval_runs.py'
    ':(top)scripts/handover/cr-scores.sh' ':(top)scripts/handover/cr-tune.sh' ':(top)scripts/handover/coderabbit-count.mjs' ':(top)scripts/handover/standards-cadence.sh' ':(top)scripts/handover/known-findings.sh' ':(top)scripts/handover/known-findings.json' ':(top)scripts/handover/critics.json' ':(top)scripts/handover/perspectives/evidence-claim.md' ':(top)scripts/handover/perspectives/outside-security.md' ':(top)scripts/handover/install-cr-gate.sh' ':(top)scripts/handover/set-impl-family.sh' ':(top)scripts/handover/blast-scope.cjs' ':(top)scripts/handover/critic-pair.cjs' ':(top)scripts/handover/single-family.sh' ':(top)scripts/handover/claude-floor.mjs'
    ':(top,exclude,glob)scripts/**/__pycache__/**')
cr_manifest() {
    local root=$1 odd files execs oids modes p d present=()
    for p in $cr_guarded; do
        d=$p
        while d=$(dirname "$d") && [ "$d" != . ]; do
            if [ -L "$root/$d" ]; then echo ODD; return 0; fi
        done
    done
    for p in $cr_guarded; do
        if [ -e "$root/$p" ] || [ -L "$root/$p" ]; then present+=("$p"); fi
    done
    [ "${#present[@]}" -gt 0 ] || return 1
    odd=$(cd "$root" && find "${present[@]}" -type d -name __pycache__ -prune -o \( \( ! -type d ! -type f \) -o -name '*[[:cntrl:]]*' \) -print 2>/dev/null) || return 1
    [ -z "$odd" ] || { echo ODD; return 0; }
    files=$(cd "$root" && find "${present[@]}" -type d -name __pycache__ -prune -o -type f -print 2>/dev/null) || return 1
    [ -n "$files" ] || return 1
    execs=$(cd "$root" && find "${present[@]}" -type d -name __pycache__ -prune -o -type f -perm -100 -print 2>/dev/null) || return 1
    oids=$(printf '%s\n' "$files" \
        | git --no-replace-objects -C "$root" -c core.fsmonitor=false hash-object --no-filters --stdin-paths 2>/dev/null) || return 1
    modes=$(awk 'NR == FNR { x[$0] = 1; next } { print (($0 in x) ? "100755" : "100644") }' \
        <(printf '%s\n' "$execs") <(printf '%s\n' "$files")) || return 1
    [ "$(printf '%s\n' "$files" | wc -l)" = "$(printf '%s\n' "$oids" | wc -l)" ] || return 1
    paste -d' ' <(printf '%s\n' "$modes") <(printf '%s\n' "$oids") <(printf '%s\n' "$files") | LC_ALL=C sort
}
delegated=no
cr_diff_state=unknown
cr_diff_files=
ledger_written=no
if [ "$anchor_lane" = "himmel" ] && [ "$himmel_dir_is_anchor" = no ]; then
    if mb=$(gitd merge-base HEAD "$base_ref" 2>/dev/null); then
        if committed_files=$(gitd diff --name-only "$mb"..HEAD -- "${cr_pathspecs[@]}" 2>/dev/null); then
            if worktree_files=$(gitd diff --name-only HEAD -- "${cr_pathspecs[@]}" 2>/dev/null); then
                if untracked_files=$(gitd ls-files --others --full-name -- "${cr_pathspecs[@]}" 2>/dev/null); then
                    if cr_diff_files=$(printf '%s\n%s\n%s\n' "$committed_files" "$worktree_files" "$untracked_files" | awk 'length' | sort -u); then
                        if [ -n "$cr_diff_files" ]; then
                            cr_diff_state=yes
                        else
                            cr_diff_state=no
                        fi
                    else
                        cr_diff_files=
                        echo "pr-check-context: could not normalize the guarded diff set ($cr_guarded) - cr_diff_state=unknown (never delegate on an unknown diff)" >&2
                    fi
                else
                    echo "pr-check-context: could not compute git ls-files --others -- $cr_guarded - cr_diff_state=unknown (never delegate on an unknown diff)" >&2
                fi
            else
                echo "pr-check-context: could not compute git diff --name-only HEAD -- $cr_guarded - cr_diff_state=unknown (never delegate on an unknown diff)" >&2
            fi
        else
            echo "pr-check-context: could not compute git diff --name-only $mb..HEAD -- $cr_guarded - cr_diff_state=unknown (never delegate on an unknown diff)" >&2
        fi
    else
        echo "pr-check-context: could not compute merge-base HEAD..$base_ref - cr_diff_state=unknown (never delegate on an unknown diff)" >&2
    fi

    if [ "$cr_diff_state" = no ]; then
        if ! branch_manifest=$(cr_manifest "$himmel_dir") || ! anchor_manifest=$(cr_manifest "$anchor"); then
            echo "pr-check-context: could not hash the guarded paths ($cr_guarded) in the branch ($himmel_dir) or the anchor ($anchor) - cr_diff_state=unknown (never delegate on an unknown diff)" >&2
            cr_diff_state=unknown
        elif [ "$branch_manifest" = ODD ] || [ "$anchor_manifest" = ODD ]; then
            echo "pr-check-context: a symlink, non-regular file or control-character name sits under the guarded paths ($cr_guarded) in the branch ($himmel_dir) or the anchor ($anchor) - cr_diff_state=unknown (never delegate on an unknown diff)" >&2
            cr_diff_state=unknown
        elif [ "$branch_manifest" != "$anchor_manifest" ]; then
            byte_files=$(LC_ALL=C comm -3 <(printf '%s\n' "$anchor_manifest") <(printf '%s\n' "$branch_manifest") \
                | awk '{ sub(/^\t/, ""); sub(/^[^ ]* [^ ]* /, ""); print }' | LC_ALL=C sort -u | tr '\n' ' ')
            echo "pr-check-context: git reports no change under the guarded paths ($cr_guarded), but the branch's bytes ($himmel_dir) differ from the anchor's ($anchor): $byte_files- cr_diff_state=unknown (never delegate on an unknown diff; the anchor's copy runs)" >&2
            cr_diff_state=unknown
        fi
    fi

    if [ "$cr_diff_state" = yes ] \
       && [ "$verified_delegate" = no ] \
       && [ -f "$himmel_dir/scripts/cr/pr-check-context.sh" ]; then
        cap_nonce=$(openssl rand -hex 16 2>/dev/null) || cap_nonce=""
        if [ -z "$cap_nonce" ]; then
            cap_nonce=$(head -c16 /dev/urandom 2>/dev/null | od -An -tx1 | tr -d ' \n') || cap_nonce=""
        fi
        [ -n "$cap_nonce" ] || cap_nonce="$RANDOM$RANDOM$$-$head"
        if mkdir -p "$(dirname "$cap_file")" 2>/dev/null \
           && printf '%s|%s|%s\n' "$branch" "$head" "$cap_nonce" > "$cap_file"; then
            if bash "$anchor/scripts/cr/ledger-append.sh" delegation \
                    --branch "$branch" --head "$head" \
                    --reason "diff touches scripts/cr/ - branch self-review required" \
                    --detail "anchor=$anchor delegate=$himmel_dir"; then
                ledger_written=yes
                echo "pr-check-context: delegating to the branch's own scripts/cr/pr-check-context.sh - this diff (head=$head) touches scripts/cr/, so branch self-review takes over. anchor=$anchor delegate=$himmel_dir" >&2
                PR_CHECK_ANCHOR_DELEGATED="$anchor|$branch|$head|$cap_nonce" exec bash "$himmel_dir/scripts/cr/pr-check-context.sh"
            fi
            rm -f "$cap_file"
            echo "pr-check-context: WARNING - could not log the delegation through the anchor's ledger-append.sh ($anchor/scripts/cr/ledger-append.sh), most likely because it does not support the 'delegation' kind, meaning the anchor checkout is OLDER than this branch; remedy: upgrade the primary checkout so it can review this branch's own scripts/cr/ changes." >&2
        else
            echo "pr-check-context: WARNING - could not write the delegation capability file ($cap_file) - declining to delegate rather than log a delegation whose handoff capability was never written." >&2
        fi
    fi
fi
[ "$verified_delegate" = no ] || delegated=yes

if [ "$himmel_dir_is_anchor" = no ] \
   && [ "$cr_diff_state" != no ] \
   && [ "$verified_delegate" != yes ] \
   && [ "$ledger_written" != yes ]; then
    echo "pr-check-context: WARNING - refusing to leave himmel_dir at the branch's own scripts/cr/ ($himmel_dir) unlogged: cr_diff_state=$cr_diff_state, verified_delegate=$verified_delegate, ledger_written=$ledger_written - none of the conditions that permit branch self-review hold; forcing himmel_dir back to the anchor ($anchor). This branch's own scripts/cr/ was NOT self-reviewed this run." >&2
    himmel_dir="$anchor"
fi

if ! printf '' | bash "$HIMMEL_ROOT/scripts/cr/write-verdicts.sh" prior-blocking --branch "$branch"; then
    echo "pr-check-context: failed to truncate cr-prior-blocking/$branch - aborting" >&2
    exit 2
fi
if ! printf '' | bash "$HIMMEL_ROOT/scripts/cr/write-verdicts.sh" aggregate --branch "$branch"; then
    echo "pr-check-context: failed to truncate cr-aggregate-verdicts/$branch - aborting" >&2
    exit 2
fi

lane=""
if [ -f "$marker" ]; then
    lane=$(awk -F' [|] ' '{print $3; exit}' "$marker" 2>/dev/null)
fi

no_marker_review=no
if { [ "$anchor_lane" = adopter ] && [ ! -f "$marker" ]; } || [ "$pr_mode" = 1 ]; then
    no_marker_review=yes
fi

if [ "$step0_head_loaded" = yes ] && ! step0_head_write "$branch" "$head"; then
    echo "pr-check-context: WARNING - could not write the step 0 head record ($(step0_head_path "$branch")); pass --head $head to panel-first-pass.sh" >&2
fi

printf 'pr-check-context: repo=%s\n' "$repo"
printf 'pr-check-context: branch=%s\n' "$branch"
printf 'pr-check-context: himmel_dir=%s\n' "$himmel_dir"
printf 'pr-check-context: head=%s\n' "$head"
printf 'pr-check-context: base=%s\n' "$base"
printf 'pr-check-context: marker=%s\n' "$marker"
printf 'pr-check-context: lane=%s\n' "$lane"
printf 'pr-check-context: anchor_lane=%s\n' "$anchor_lane"
printf 'pr-check-context: no_marker_review=%s\n' "$no_marker_review"
printf 'pr-check-context: delegated=%s\n' "$delegated"
cr_diff_files_csv=$(printf '%s\n' "$cr_diff_files" | grep -v '^$' | tr '\n' ',' | sed 's/,$//')
printf 'pr-check-context: cr_diff_files=%s\n' "$cr_diff_files_csv"

behind_tip=HEAD
[ "$pr_mode" != 1 ] || behind_tip="$head"
behind_base=$(gitd rev-list --count "$behind_tip..$base_ref" 2>/dev/null) || behind_base=unknown
main_ahead=unknown
if gitd rev-parse --verify -q "refs/remotes/origin/$base" >/dev/null 2>&1 \
   && gitd rev-parse --verify -q "refs/heads/$base" >/dev/null 2>&1; then
    main_ahead=$(gitd rev-list --count "refs/remotes/origin/$base..refs/heads/$base" 2>/dev/null) || main_ahead=unknown
fi
printf 'pr-check-context: behind_base=%s\n' "$behind_base"
printf 'pr-check-context: main_ahead=%s\n' "$main_ahead"

exit 0
