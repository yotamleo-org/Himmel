#!/usr/bin/env bash
# worktree.sh — create and prune himmel worktrees.
#
# Usage:
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/prim.sh
. "$SCRIPT_DIR/lib/prim.sh" || exit 2
# shellcheck source=lib/flock.sh
. "$SCRIPT_DIR/lib/flock.sh" || exit 2
# shellcheck source=lib/forge.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib/forge.sh"
# shellcheck source=lib/worktree-inuse.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib/worktree-inuse.sh"
# shellcheck source=lib/worktree-fresh-lock.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib/worktree-fresh-lock.sh"
# shellcheck source=lib/himmel-tmp.sh
# shellcheck disable=SC1091
[ ! -r "$SCRIPT_DIR/lib/himmel-tmp.sh" ] || . "$SCRIPT_DIR/lib/himmel-tmp.sh"

# shellcheck disable=SC2016  # literal text, no expansion intended
USAGE_TEXT='Usage: worktree.sh new <branch-name> [flags]   prune, then create the worktree
       worktree.sh prune [flags]               prune merged worktrees only
       worktree.sh pr-cache                    print origin'"'"'s PR list as a --pr-cache file
       worktree.sh resume [--check] <branch>   fetch an existing branch, recreate its worktree
       worktree.sh copies [--apply] [--min-days <n>] [--time-budget <secs>] [<scratch folder>...]
                                               remove finished clones of this repository from
                                               the scratch folder (default: himmel_tmp)
       worktree.sh scratch new <name>          make your own work folder in the scratch folder
       worktree.sh scratch done [--dry-run] <folder>
                                               remove a folder this session made with
                                               "scratch new", once nobody uses it;
                                               --dry-run only shows what would go

  branch-name          type/slug (feat/foo, chore/bar, ...). new and resume
                        need one; prune takes none.

Flags:
  --check               (resume) Write nothing: print local|origin|both|none|unknown.
  --prune-only          Prune only; skip create even if branch-name given.
  --only <path|branch>  Prune exactly ONE worktree (implies --prune-only), still
                        subject to every prune gate. Exits non-zero when the
                        target is not a prune candidate. Skips the fleet-wide
                        stray/checkpoint/marker sweeps.
  --only-allow-unmerged Only with --only: also accept a target
                        whose PR is CLOSED unmerged, or has no PR at all, when
                        the working tree is clean AND (its head is pushed to
                        origin at that branch name, OR it carries no commits
                        beyond main). The tip is saved first on
                        refs/checkpoints/<slug>-reclaim; if that write fails the
                        tree is kept. A T3 thread worktree (path contains
                        /.t3/worktrees/) is pruned only with a MERGED PR at its exact head;
                        a closed or missing PR keeps it. An OPEN PR, an unresolvable PR state
                        (gh/cache failure), or a MERGED PR whose head does not
                        match the recorded merge are still refused -- never
                        widened by this flag. Every other prune gate (in-use,
                        dirty, primary, the calling directory itself) still
                        applies; a locked target is released only on the
                        exact-head merged proof described under --apply.
  --time-budget <secs>  Stop between worktrees once the run has taken <secs>
                        (after at least one visited); a tree is never cut
                        mid-removal and unvisited trees keep their STUCK rows.
  --pr-cache <file>     With --only or a plain prune: take the PR list from <file> (written
                        by `worktree.sh pr-cache` or close-facts.sh) instead of
                        walking GitHub. Exits 2, pruning nothing, with an
                        `ERR worktree: --pr-cache: <reason>` line when the file
                        is unreadable, has no `# nwo=` header, names another
                        repo than origin, has a row for another repo, lacks a
                        matching `# complete rows=<n>` trailer, or is scoped to
                        another branch.
  --no-prune            Skip prune; only create.
  --no-install         Forward to _new-worktree.sh (skip jira install).
  --no-fetch            Forward to _new-worktree.sh (branch from the origin ref
                        already fetched; a many-worktree caller fetches once).
  --dry-run, --plan     Show plan; do nothing (prune: every removal, unlock and
                        backup ref is only printed).
  --apply               (prune) Execute the removals. This is the default; the
                        flag only states it and conflicts with --plan/--dry-run.
                        A locked tree is released only on an exact-head merged
                        PR, with no reason on the lock or a dead claude agent
                        pid in it, and never on macOS.
  --report              (prune) Also print the full accounting dump of remote
                        orphan branches, which also refreshes the remote-tracking
                        refs; off by default so the nightly prune stays fast.
  --include-landed      (prune) Tier B (GitHub only): also remove a clean tree,
                        T3 trees included, whose PR is not open and >=95% of
                        whose added lines are already on origin/main (a branch
                        adding no lines is left to the other reclaim paths),
                        after writing refs/himmel-prune-backup/<timestamp>/
                        <branch>. Those refs never expire: delete them by hand
                        once the work is confirmed gone for good.
  --max <n>             (prune) Remove at most <n> worktrees this run; the rest
                        wait for the next run (removed trees leave the list).
  --merged-idle-hours <n>
                        (prune) Keep a merged tree until it had no git activity
                        for <n> hours. Without it a merged tree goes at once.
                        With it a tree in the scratch folder (himmel_tmp) that
                        was not merged goes too, after <n> hours and never
                        before 24, when its tip is on main or pushed; its
                        branch stays.
  --pause <secs>        (prune) Wait <secs> before each tree that needs the closer
                        look, so that a long run leaves the computer to others.
  --lock-wait <secs>    (prune) Wait up to <secs> for another prune to finish
                        instead of skipping at once. Not with --only.
  --no-accounting      (prune) Only clean: the removals and the marker and
                        checkpoint sweeps, without the kept-worktree
                        accounting and the unlanded-work report.
  --accounting-only     (prune) Only print those two reports; remove nothing.
  --health              Read-only: print only alarm lines (LOST-COMMITS, STUCK,
                        SWEEP-ERROR); empty output = healthy. Exit 1 on any
                        alarm. Takes no other flag; never prunes.
  --orphans             Read-only: print an ORPHAN line per worktree that backs
                        no open PR and is not held (git worktree lock, FRESH
                        queue lock, live process, a RESUME brief naming it in
                        its resume_cwd within WORKTREE_RESUME_HOLD_DAYS (7), or
                        git activity within WORKTREE_ORPHAN_HOURS (6)), and a
                        CEILING line once the live count under .claude/worktrees
                        and the t3 worktrees reaches HIMMEL_WORKTREE_ALARM (70;
                        config.json .policy, then the env var, then 70).
                        Empty output = healthy. Exit 1 on any line. Takes no
                        other flag; never prunes.
  --verbose, -v         Stream subprocess output.
  -h, --help            This message.

Fleet prune (no --only): the parked and detached arms remove a tree only when
its tip is on origin at the same branch name or has no commits beyond main
(a detached tree: no commits beyond main), write refs/checkpoints/<slug>-reclaim
first, and act only on trees under <primary>/.claude/worktrees/, on T3 thread
worktrees (/.t3/worktrees/ in the path, or under ~/.t3/worktrees/ or
$T3CODE_HOME/worktrees/, links followed), with --merged-idle-hours also on trees
in the scratch folder. A T3 thread worktree stays while an open
T3 thread owns it, and when the T3 threads cannot be read. Without a merged PR it
goes only when a settled, archived or deleted T3 thread names it, no open PR has
its branch or commit, and it holds no new file; --only waits the idle hours for it too. An ignored review-packet.md does not
keep a tree whose PR merged at its exact head: it is first copied to
<git dir>/himmel-review-packets/. --include-landed also takes a landed T3
tree, after a backup ref. A locked tree is unlocked and removed only on that same proof;
every other lock is kept. Each kept tree prints class=<c>, and a "classes" line follows the
KEEP rows with the count the ceiling sees.

One prune at a time: a fleet prune, and the prune phase of new, holds a lock on
the repository. A second one says so and removes nothing (prune exits 0; new
goes on and creates its tree). --dry-run and --accounting-only take no lock. Each removal also locks
its own tree: a fleet prune keeps a tree another prune holds, --only waits up to
30 s for it. A host with neither lock tool nor perl takes no lock. A lock tool
that exits with anything but 0 or 1 warns once, and the run goes on without one.

Many worktrees at once: scripts/handover/chief-kit/worktrees-parallel.sh checks
every branch name first, prunes and fetches once, then creates them in parallel.

copies only lists until --apply is given. A clone goes when nothing in it changed
for <n> days (2), no program has a file of it open, no open T3 thread owns it, no open
PR has its ticket number or commit, and no other clone in these folders borrows its history. Every
commit the main repository lacks is first kept under refs/himmel-prune-backup/copies/,
and every changed, new or ignored file (build output aside) under
<scratch folder>/himmel-kept/, beside the list of what went (list.tsv). Files outside
a clone are never touched. A scratch folder, or one above it, has
tmp or scratch in its name.

This command never forces past a refusal. If it refuses, leave the worktree in place
and check the reason with its owner.'

usage_err() {
    printf '%s\n' "$USAGE_TEXT" >&2
    exit 2
}
print_help() {
    printf '%s\n' "$USAGE_TEXT"
    exit 0
}

prune_copies() {
    local primary flags=() folders=()
    while [ $# -gt 0 ]; do
        case "$1" in
            -h|--help) print_help ;;
            --apply) flags+=("$1"); shift ;;
            --min-days|--time-budget)
                case "${2:-}" in ''|*[!0-9]*) echo "ERR worktree: $1: needs a whole number" >&2; return 2 ;; esac
                flags+=("$1" "$2"); shift 2 ;;
            -*) echo "ERR worktree: copies does not know $1" >&2; return 2 ;;
            *) folders+=("$1"); shift ;;
        esac
    done
    if [ "${#folders[@]}" -eq 0 ]; then folders=("$(himmel_tmp_root)") || return 2; fi
    primary=$(git rev-parse --path-format=absolute --git-common-dir) || return 2
    python3 -I "$SCRIPT_DIR/lib/scratch-copies.py" --main "${primary%/.git}" ${flags[@]+"${flags[@]}"} "${folders[@]}"
}

SUBCMD=""
case "${1:-}" in
    copies) shift; prune_copies "$@"; exit ;;
    scratch)
        shift
        scratch_root=$(himmel_tmp_root) || { echo "ERR worktree: there is no scratch folder on a disk" >&2; exit 2; }
        exec python3 -I "$SCRIPT_DIR/lib/scratch-own.py" "$scratch_root" "$@" ;;
    new|prune|pr-cache|resume) SUBCMD="$1"; shift ;;
esac
RESUME_CHECK=0
BRANCH=""
PRUNE_ONLY=0
ONLY_TARGET=""
PR_CACHE_FILE=""
TIME_BUDGET=""
BUDGET_STOPPED=0
VISITED_KEYS=""
PR_CACHE_SCOPE_BRANCH=""
ONLY_ALLOW_UNMERGED=0
NO_PRUNE=0
NO_INSTALL=0
NO_FETCH=0
DRY_RUN=0
APPLY=0
REPORT=0
NO_ACCOUNTING=0
ACCOUNTING_ONLY=0
INCLUDE_LANDED=0
MAX_REMOVALS=""
LOCK_WAIT=""
MERGED_IDLE_HOURS=""
PAUSE_SECS=""
VERBOSE=0
HEALTH=0
ORPHANS=0
while [ $# -gt 0 ]; do
    case "$1" in
        --prune-only) PRUNE_ONLY=1; shift ;;
        --only)
            if [ $# -lt 2 ] || [ -z "$2" ]; then
                echo "ERR clean-garden: --only needs a worktree path or branch name" >&2
                usage_err
            fi
            ONLY_TARGET="$2"; PRUNE_ONLY=1; shift 2 ;;
        --only-allow-unmerged) ONLY_ALLOW_UNMERGED=1; shift ;;
        --pr-cache)
            if [ $# -lt 2 ] || [ -z "$2" ]; then
                echo "ERR worktree: --pr-cache: needs a file" >&2
                exit 2
            fi
            PR_CACHE_FILE="$2"; shift 2 ;;
        --time-budget)
            case "${2:-}" in
                ''|*[!0-9]*) echo "ERR worktree: --time-budget: needs whole seconds" >&2; exit 2 ;;
            esac
            TIME_BUDGET="$((10#$2))"; shift 2 ;;
        --no-prune)   NO_PRUNE=1; shift ;;
        --check)      RESUME_CHECK=1; shift ;;
        --no-install) NO_INSTALL=1; shift ;;
        --no-fetch)   NO_FETCH=1; shift ;;
        --dry-run|--plan)    DRY_RUN=1; shift ;;
        --apply)             APPLY=1; shift ;;
        --report)            REPORT=1; shift ;;
        --no-accounting)     NO_ACCOUNTING=1; shift ;;
        --accounting-only)   ACCOUNTING_ONLY=1; shift ;;
        --include-landed)    INCLUDE_LANDED=1; shift ;;
        --max)
            case "${2:-}" in
                ''|*[!0-9]*) echo "ERR worktree: --max: needs a whole number" >&2; exit 2 ;;
            esac
            MAX_REMOVALS="$((10#$2))"
            [ "$MAX_REMOVALS" -ge 1 ] || { echo "ERR worktree: --max: needs a number of at least 1" >&2; exit 2; }
            shift 2 ;;
        --merged-idle-hours)
            case "${2:-}" in
                ''|*[!0-9]*|??????*) echo "ERR worktree: --merged-idle-hours: needs whole hours (at most 5 digits)" >&2; exit 2 ;;
            esac
            MERGED_IDLE_HOURS="$((10#$2))"; shift 2 ;;
        --pause)
            case "${2:-}" in
                ''|*[!0-9]*|???*) echo "ERR worktree: --pause: needs whole seconds (at most 2 digits)" >&2; exit 2 ;;
            esac
            PAUSE_SECS="$((10#$2))"; shift 2 ;;
        --lock-wait)
            case "${2:-}" in
                ''|*[!0-9]*|??????????*) echo "ERR worktree: --lock-wait: needs whole seconds (at most 9 digits)" >&2; exit 2 ;;
            esac
            LOCK_WAIT="$((10#$2))"; shift 2 ;;
        --health)            HEALTH=1; shift ;;
        --orphans)           ORPHANS=1; shift ;;
        --verbose|-v)        VERBOSE=1; shift ;;
        -h|--help)    print_help ;;
        -*)           echo "Unknown flag: $1" >&2; usage_err ;;
        *)
            if [ -n "$BRANCH" ]; then
                echo "ERR clean-garden: multiple positional args ('$BRANCH', '$1')" >&2
                usage_err
            fi
            BRANCH="$1"
            shift
            ;;
    esac
done

if [ -n "$PR_CACHE_FILE" ] && [ -z "$ONLY_TARGET" ] && { [ "$ORPHANS" -eq 1 ] || [ "$HEALTH" -eq 1 ] || [ "$NO_PRUNE" -eq 1 ] || [ -n "$BRANCH" ]; }; then
    echo "ERR worktree: --pr-cache: needs --only or a plain prune" >&2
    exit 2
fi

if [ "$SUBCMD" = "pr-cache" ]; then
    if [ -n "$BRANCH" ] || [ -n "$ONLY_TARGET" ] || [ -n "$PR_CACHE_FILE" ] || [ "$HEALTH" -eq 1 ] || [ "$ORPHANS" -eq 1 ] \
        || [ "$NO_PRUNE" -eq 1 ] || [ "$DRY_RUN" -eq 1 ] || [ "$NO_INSTALL" -eq 1 ] || [ "$PRUNE_ONLY" -eq 1 ] || [ "$ONLY_ALLOW_UNMERGED" -eq 1 ]; then
        echo "ERR worktree: pr-cache takes no branch-name and no other flag but --verbose" >&2
        exit 2
    fi
elif [ "$SUBCMD" = "prune" ]; then
    if [ -n "$BRANCH" ]; then
        echo "ERR clean-garden: prune takes no branch-name (use: worktree.sh new $BRANCH)" >&2
        exit 2
    fi
    [ "$HEALTH" -eq 1 ] || [ "$ORPHANS" -eq 1 ] || PRUNE_ONLY=1
elif [ "$SUBCMD" = "new" ] && [ -z "$BRANCH" ]; then
    echo "ERR clean-garden: new needs a branch-name" >&2
    usage_err
elif [ "$SUBCMD" = "resume" ]; then
    if [ -z "$BRANCH" ]; then
        echo "ERR clean-garden: resume needs a branch-name" >&2
        usage_err
    fi
    if [ "$PRUNE_ONLY" -eq 1 ] || [ "$NO_PRUNE" -eq 1 ] || [ "$NO_FETCH" -eq 1 ] || [ "$HEALTH" -eq 1 ] || [ "$ORPHANS" -eq 1 ]; then
        echo "ERR clean-garden: resume takes only a branch-name and --check, --no-install, --dry-run, --verbose" >&2
        exit 2
    fi
    NO_PRUNE=1
elif [ -z "$SUBCMD" ] && [ -n "$BRANCH" ] && [ "$PRUNE_ONLY" -eq 0 ] && [ -z "$ONLY_TARGET" ]; then
    NO_PRUNE=1
elif [ -z "$SUBCMD" ] && [ -z "$BRANCH" ]; then
    usage_err
fi

if [ "$DRY_RUN" -eq 1 ] || [ "$ACCOUNTING_ONLY" -eq 1 ]; then
    export GIT_OPTIONAL_LOCKS=0
    export WORKTREE_INUSE_READONLY=1
fi

if [ "$RESUME_CHECK" -eq 1 ] && [ "$SUBCMD" != "resume" ]; then
    echo "ERR clean-garden: --check belongs to resume (worktree.sh resume --check <branch>)" >&2
    exit 2
fi

if { [ "$HEALTH" -eq 1 ] || [ "$ORPHANS" -eq 1 ]; } && { [ "$APPLY" -eq 1 ] || [ "$REPORT" -eq 1 ] || [ "$INCLUDE_LANDED" -eq 1 ] || [ -n "$MAX_REMOVALS" ]; }; then
    echo "ERR worktree: --health and --orphans are read-only monitors and take no prune flag" >&2
    exit 1
fi
if [ -n "$LOCK_WAIT" ] && { [ "$SUBCMD" != "prune" ] || [ -n "$ONLY_TARGET" ] || [ "$HEALTH" -eq 1 ] || [ "$ORPHANS" -eq 1 ]; }; then
    echo "ERR worktree: --lock-wait belongs to a fleet prune (worktree.sh prune ...)" >&2
    exit 2
fi
if [ -n "$PAUSE_SECS" ] && { [ "$SUBCMD" != "prune" ] || [ -n "$ONLY_TARGET" ] || [ "$HEALTH" -eq 1 ] || [ "$ORPHANS" -eq 1 ] || [ "$ACCOUNTING_ONLY" -eq 1 ]; }; then
    echo "ERR worktree: --pause belongs to a fleet prune (worktree.sh prune ...)" >&2
    exit 2
fi
if [ -n "$MERGED_IDLE_HOURS" ] && { [ "$SUBCMD" != "prune" ] || [ -n "$ONLY_TARGET" ] || [ "$HEALTH" -eq 1 ] || [ "$ORPHANS" -eq 1 ] || [ "$ACCOUNTING_ONLY" -eq 1 ]; }; then
    echo "ERR worktree: --merged-idle-hours belongs to a fleet prune (worktree.sh prune ...)" >&2
    exit 2
fi
if [ -n "$ONLY_TARGET" ] && [ -n "$MAX_REMOVALS" ]; then
    echo "ERR worktree: --max cannot be combined with --only" >&2
    exit 2
fi
if [ "$HEALTH" -eq 1 ] && { [ -n "$BRANCH" ] || [ -n "$ONLY_TARGET" ] || [ "$PRUNE_ONLY" -eq 1 ] || [ "$NO_PRUNE" -eq 1 ] || [ "$DRY_RUN" -eq 1 ] || [ "$NO_INSTALL" -eq 1 ]; }; then
    echo "ERR clean-garden: --health is a read-only monitor and takes no other flag or branch-name" >&2
    exit 1
fi
if [ "$ORPHANS" -eq 1 ] && { [ "$HEALTH" -eq 1 ] || [ -n "$BRANCH" ] || [ -n "$ONLY_TARGET" ] || [ "$PRUNE_ONLY" -eq 1 ] || [ "$NO_PRUNE" -eq 1 ] || [ "$DRY_RUN" -eq 1 ] || [ "$NO_INSTALL" -eq 1 ]; }; then
    echo "ERR clean-garden: --orphans is a read-only monitor and takes no other flag or branch-name" >&2
    exit 1
fi
if [ "$NO_PRUNE" -eq 1 ] && [ "$PRUNE_ONLY" -eq 1 ]; then
    echo "ERR clean-garden: --no-prune and --prune-only are mutually exclusive" >&2
    exit 1
fi
if [ -n "$ONLY_TARGET" ] && { [ "$NO_PRUNE" -eq 1 ] || [ -n "$BRANCH" ]; }; then
    echo "ERR clean-garden: --only prunes one worktree; it cannot be combined with --no-prune or a create branch-name" >&2
    exit 1
fi
if [ "$APPLY" -eq 1 ] && [ "$DRY_RUN" -eq 1 ]; then
    echo "ERR worktree: --apply and --plan/--dry-run are mutually exclusive" >&2
    exit 2
fi
if { [ "$APPLY" -eq 1 ] || [ "$REPORT" -eq 1 ] || [ "$INCLUDE_LANDED" -eq 1 ] || [ -n "$MAX_REMOVALS" ]; } && [ "$SUBCMD" != "prune" ]; then
    echo "ERR worktree: --apply, --report, --include-landed and --max belong to prune (worktree.sh prune ...)" >&2
    exit 2
fi
if [ $((NO_ACCOUNTING + ACCOUNTING_ONLY)) -gt 0 ] && { [ "$SUBCMD" != "prune" ] || [ "$HEALTH" -eq 1 ] || [ "$ORPHANS" -eq 1 ]; }; then
    echo "ERR worktree: --no-accounting and --accounting-only belong to prune (worktree.sh prune ...)" >&2
    exit 2
fi
if [ "$NO_ACCOUNTING" -eq 1 ] && { [ "$ACCOUNTING_ONLY" -eq 1 ] || [ "$REPORT" -eq 1 ]; }; then
    echo "ERR worktree: --no-accounting cannot be combined with --accounting-only or --report" >&2
    exit 2
fi
if [ "$ACCOUNTING_ONLY" -eq 1 ] && { [ "$APPLY" -eq 1 ] || [ "$INCLUDE_LANDED" -eq 1 ] || [ -n "$MAX_REMOVALS" ] || [ -n "$ONLY_TARGET" ] || [ -n "$TIME_BUDGET" ] || [ "$REPORT" -eq 1 ]; }; then
    echo "ERR worktree: --accounting-only removes nothing; it takes no --report, --apply, --include-landed, --max, --only or --time-budget" >&2
    exit 2
fi
if [ "$INCLUDE_LANDED" -eq 1 ] && [ -n "$ONLY_TARGET" ]; then
    echo "ERR worktree: --include-landed is a fleet prune flag; it cannot be combined with --only" >&2
    exit 2
fi
if [ "$ONLY_ALLOW_UNMERGED" -eq 1 ] && [ -z "$ONLY_TARGET" ]; then
    echo "ERR clean-garden: --only-allow-unmerged requires --only" >&2
    exit 1
fi
if [ "$NO_PRUNE" -eq 1 ] && [ -z "$BRANCH" ]; then
    echo "ERR clean-garden: --no-prune requires a branch-name to create" >&2
    exit 1
fi

COMMON_DIR=$(git rev-parse --git-common-dir 2>/dev/null) || {
    echo "ERR clean-garden: not in a git repo" >&2; exit 1
}
PRIMARY_WORKTREE=$(cd "$(dirname "$COMMON_DIR")" && pwd -P)
COMMON_DIR_ABS=$(cd "$COMMON_DIR" && pwd)

if [ "$NO_PRUNE" -eq 0 ] && [ -z "$ONLY_TARGET" ] && [ "$HEALTH" -eq 0 ] && [ "$ORPHANS" -eq 0 ] && [ "$DRY_RUN" -eq 0 ] \
    && [ "$ACCOUNTING_ONLY" -eq 0 ] && [ "$SUBCMD" != "pr-cache" ] && command -v himmel_flock >/dev/null 2>&1; then
    exec 8>"$COMMON_DIR_ABS/himmel-worktree-prune.lock"
    fleet_wait=(-n)
    [ -z "$LOCK_WAIT" ] || fleet_wait=(-w "$LOCK_WAIT")
    lock_rc=0
    # prim-ok: the lock spans the rest of the prune; with_lock scopes to one command
    himmel_flock "${fleet_wait[@]}" 8 || lock_rc=$?
    if [ "$lock_rc" -eq 1 ]; then
        echo "clean-garden: another prune holds the lock — skipped"
        exec 8>&-
        if [ "$PRUNE_ONLY" -eq 1 ] || [ -z "$BRANCH" ]; then exit 0; fi
        NO_PRUNE=1
    elif [ "$lock_rc" -ne 0 ]; then
        echo "WARN clean-garden: the lock tool exited $lock_rc, so no lock could be taken — going on without one" >&2
        exec 8>&-
        unset -f himmel_flock
    fi
fi

log() {
    if [ "$VERBOSE" -eq 1 ]; then
        echo "$@"
    fi
}

STUCK_DIR="$(cd "$COMMON_DIR" 2>/dev/null && pwd || printf '%s' "$COMMON_DIR")/sweep-health"
STUCK_STATE="$STUCK_DIR/stuck.tsv"
STUCK_SEEN=""
ONLY_WT_KEY=""
ONLY_BR_KEY=""

note_stuck() {
    local reason
    reason=$(printf '%s' "$2" | tr '\t\r\n' '   ')
    STUCK_SEEN="${STUCK_SEEN}${1}"$'\t'"${reason}"$'\n'
}

budget_spent() {
    [ -n "$TIME_BUDGET" ] && [ "$SECONDS" -ge "$TIME_BUDGET" ] || return 1
    if [ "$BUDGET_STOPPED" -eq 0 ]; then
        BUDGET_STOPPED=1
        echo "clean-garden: time budget of ${TIME_BUDGET}s reached — stopped between worktrees; the rest wait for the next sweep"
    fi
    return 0
}

stuck_state_update() {
    local now key reason first count prior p_first p_count kept="" new_rows=""
    [ "$DRY_RUN" -eq 0 ] || return 0
    if [ "$HAVE_FORGE" -eq 0 ] || { [ "$FORGE_KIND" = "github" ] && [ "$ORIGIN_PR_CACHE_OK" -eq 0 ]; }; then
        return 0
    fi
    now=$(date +%s)
    while IFS=$'\t' read -r key reason; do
        [ -n "$key" ] || continue
        first="$now"; count=1
        if [ -f "$STUCK_STATE" ]; then
            prior=$(awk -F'\t' -v k="$key" '$1==k { print $2 "\t" $3; exit }' "$STUCK_STATE" 2>/dev/null || true)
            if [ -n "$prior" ]; then
                p_first="${prior%%$'\t'*}"; p_count="${prior#*$'\t'}"
                case "$p_first" in ''|*[!0-9]*) p_first="" ;; esac
                case "$p_count" in ''|*[!0-9]*) p_count="" ;; esac
                if [ -n "$p_first" ] && [ -n "$p_count" ]; then
                    first="$p_first"; count=$((10#$p_count + 1))
                fi
            fi
        fi
        new_rows="${new_rows}${key}"$'\t'"${first}"$'\t'"${count}"$'\t'"${reason}"$'\n'
    done <<EOF
$STUCK_SEEN
EOF
    if [ -n "$ONLY_TARGET" ] && [ -f "$STUCK_STATE" ]; then
        kept=$(awk -F'\t' -v a="$ONLY_WT_KEY" -v b="$ONLY_BR_KEY" '$1 != a && $1 != b' "$STUCK_STATE" 2>/dev/null || true)
    elif [ "$BUDGET_STOPPED" -eq 1 ] && [ -f "$STUCK_STATE" ]; then
        kept=$(awk -F'\t' -v visited="$VISITED_KEYS" 'BEGIN { n = split(visited, a, "\n"); for (i = 1; i <= n; i++) if (a[i] != "") v[a[i]] = 1 } !($1 in v)' "$STUCK_STATE" 2>/dev/null) || return 0
    fi
    if [ -z "$kept" ] && [ -z "$new_rows" ]; then
        rm -f "$STUCK_STATE" 2>/dev/null || true
        return 0
    fi
    mkdir -p "$STUCK_DIR" 2>/dev/null || return 0
    {
        [ -z "$kept" ] || printf '%s\n' "$kept"
        printf '%s' "$new_rows"
    } | atomic_write "$STUCK_STATE" 2>/dev/null || true
    return 0
}

stuck_target_exists() {
    case "$1" in
        /*) [ -d "$1" ] ;;
        *) git -C "$PRIMARY_WORKTREE" show-ref --verify --quiet "refs/heads/$1" ;;
    esac
}

stuck_ts() {
    date -u -d "@$1" +%Y-%m-%dT%H:%MZ 2>/dev/null \
        || date -u -r "$1" +%Y-%m-%dT%H:%MZ 2>/dev/null \
        || printf '%s' "$1"
}

sweep_health() {
    local script="$SCRIPT_DIR/unlanded-work.sh" out="" rc=0 err alarms=0
    local now key first count reason min_sweeps max_age
    err=$(mktemp) || exit 1
    if [ ! -f "$script" ]; then
        echo "SWEEP-ERROR (sweep) unlanded-work.sh not found next to clean-garden.sh — LOST-COMMITS check skipped"
        alarms=1
    else
        out=$(cd "$PRIMARY_WORKTREE" && bash "$script" --health 2>"$err") || rc=$?
        if [ -n "$out" ]; then printf '%s\n' "$out"; alarms=1; fi
        if [ "$rc" -gt 1 ] || { [ "$rc" -eq 1 ] && [ -z "$out" ]; }; then
            echo "SWEEP-ERROR (sweep) unlanded-work.sh --health failed (rc=$rc): $(head -1 "$err")"
            alarms=1
        fi
    fi
    rm -f "$err"

    min_sweeps="${SWEEP_STUCK_SWEEPS:-3}"
    case "$min_sweeps" in ''|*[!0-9]*) min_sweeps=3 ;; esac
    max_age="${SWEEP_STUCK_HOURS:-24}"
    case "$max_age" in ''|*[!0-9]*) max_age=24 ;; esac
    max_age=$(( 10#$max_age * 3600 ))
    if [ -f "$STUCK_STATE" ]; then
        now=$(date +%s)
        while IFS=$'\t' read -r key first count reason; do
            [ -n "$key" ] || continue
            case "$first" in ''|*[!0-9]*) continue ;; esac
            case "$count" in ''|*[!0-9]*) continue ;; esac
            if [ "$((10#$count))" -lt "$((10#$min_sweeps))" ] && [ $((now - first)) -le "$max_age" ]; then
                continue
            fi
            stuck_target_exists "$key" || continue
            printf 'STUCK %s %s since %s\n' "$key" "$reason" "$(stuck_ts "$first")"
            alarms=1
        done < "$STUCK_STATE"
    fi
    [ "$alarms" -eq 0 ]
}

if [ "$HEALTH" -eq 1 ]; then
    if sweep_health; then exit 0; else exit 1; fi
fi

forge_in_primary() { ( cd "$PRIMARY_WORKTREE" && "$@" ); }

HAVE_FORGE=0
FORGE_KIND=""
FORGE_NWO=""
if [ -n "$PR_CACHE_FILE" ]; then
    HAVE_FORGE=1
    FORGE_KIND=github
elif FORGE_KIND=$(forge_in_primary forge_detect 2>/dev/null) && forge_in_primary forge_auth_status 2>/dev/null; then
    HAVE_FORGE=1
    FORGE_NWO=$(forge_in_primary forge_repo_nwo 2>/dev/null || true)
    if [ -n "$FORGE_NWO" ]; then
        log "clean-garden: $FORGE_KIND CLI available (repo: $FORGE_NWO)"
    else
        log "clean-garden: $FORGE_KIND CLI available but repo lookup failed"
    fi
else
    log "clean-garden: forge CLI unavailable — PR accounting unknown; worktrees are kept"
fi

ORIGIN_NWO="$FORGE_NWO"
ORIGIN_PR_CACHE=""
ORIGIN_PR_CACHE_OK=0

fetch_github_pr_cache() {
    local nwo="$1" state="${2:-all}"
    [ "$ORPHANS" -eq 0 ] || state="open"
    forge_in_primary _gh api --paginate "repos/$nwo/pulls?state=$state&per_page=100" \
        --jq '.[] | [.base.repo.full_name, .head.ref, (if .state == "open" then "open" elif .merged_at != null then "merged" else "closed" end), .head.sha] | @tsv'
}

if [ "$SUBCMD" = "pr-cache" ]; then
    if [ "$HAVE_FORGE" -ne 1 ] || [ "$FORGE_KIND" != "github" ] || [ -z "$FORGE_NWO" ]; then
        echo "ERR worktree: pr-cache: no GitHub repo name for origin (forge unavailable or gh repo view failed)" >&2
        exit 1
    fi
    pc_rows=$(fetch_github_pr_cache "$FORGE_NWO" 2>/dev/null) || {
        echo "ERR worktree: pr-cache: the PR list walk failed" >&2
        exit 1
    }
    printf '# nwo=%s\n# scope=all\n' "$FORGE_NWO"
    [ -z "$pc_rows" ] || printf '%s\n' "$pc_rows"
    printf '# complete rows=%s\n' "$(printf '%s' "$pc_rows" | grep -c . || true)"
    exit 0
fi

origin_url_nwo() {
    local url path
    url=$(git -C "$PRIMARY_WORKTREE" remote get-url "$1" 2>/dev/null) || return 1
    case "$url" in
        https://github.com/*|http://github.com/*) path="${url#*github.com/}" ;;
        git@github.com:*) path="${url#git@github.com:}" ;;
        ssh://git@github.com/*) path="${url#ssh://git@github.com/}" ;;
        *) return 1 ;;
    esac
    path="${path%.git}"
    path="${path%/}"
    case "$path" in
        */*) printf '%s\n' "$path" ;;
        *) return 1 ;;
    esac
}

pr_cache_count_unusable() {
    case "$1" in ''|*[!0-9]*|??????????*) return 0 ;; *) return 1 ;; esac
}

pr_cache_refuse() {
    echo "ERR worktree: --pr-cache: $1" >&2
    exit 2
}

load_pr_cache_file() {
    local f="$PR_CACHE_FILE" snap hdr origin scope last n m rows bad
    { [ -f "$f" ] && [ -r "$f" ]; } || pr_cache_refuse "cannot read $f"
    snap=$(cat "$f") || pr_cache_refuse "cannot read $f"
    hdr=$(awk '/^# nwo=/ && !d { sub(/^# nwo=/, ""); print; d = 1 }' <<<"$snap")
    [ -n "$hdr" ] || pr_cache_refuse "no nwo header"
    origin=$(origin_url_nwo origin) || pr_cache_refuse "origin is not a GitHub remote"
    if [ "$(printf '%s' "$hdr" | tr '[:upper:]' '[:lower:]')" != "$(printf '%s' "$origin" | tr '[:upper:]' '[:lower:]')" ]; then
        pr_cache_refuse "nwo $hdr is not origin $origin"
    fi
    rows=$(grep -v -e '^#' -e '^$' <<<"$snap" || true)
    bad=$(H="$hdr" awk -F'\t' '/^#/ || !NF { next } !d && $1 != ENVIRON["H"] { print $1; d = 1 }' <<<"$snap")
    [ -z "$bad" ] || pr_cache_refuse "row repo $bad is not header $hdr"
    bad=$(awk -F'\t' '/^#/ || !NF { next } !d && (NF != 4 || ($3 != "open" && $3 != "merged" && $3 != "closed") || length($4) != 40 || $4 ~ /[^0-9a-f]/) { print; d = 1 }' <<<"$snap")
    [ -z "$bad" ] || pr_cache_refuse "malformed row: $bad"
    last=$(awk 'NF { l = $0 } END { print l }' <<<"$snap")
    case "$last" in
        "# complete rows="*) n="${last#\# complete rows=}" ;;
        *) pr_cache_refuse "no complete trailer" ;;
    esac
    pr_cache_count_unusable "$n" && pr_cache_refuse "no complete trailer"
    m=$(grep -c . <<<"$rows" || true)
    [ "$((10#$n))" -eq "$m" ] || pr_cache_refuse "trailer rows=$n but $m rows"
    scope=$(awk '/^# scope=/ && !d { sub(/^# scope=/, ""); print; d = 1 }' <<<"$snap")
    case "$scope" in
        all) ;;
        "branch "?*)
            [ -n "$ONLY_TARGET" ] || pr_cache_refuse "needs --only"
            PR_CACHE_SCOPE_BRANCH="${scope#branch }" ;;
        *) pr_cache_refuse "no usable scope header" ;;
    esac
    ORIGIN_NWO="$hdr"
    ORIGIN_PR_CACHE="$rows"
    ORIGIN_PR_CACHE_OK=1
}

if [ -n "$PR_CACHE_FILE" ]; then
    load_pr_cache_file
elif [ "$NO_PRUNE" -eq 0 ] && [ "$HAVE_FORGE" -eq 1 ] && [ "$FORGE_KIND" = "github" ]; then
    if [ -n "$ORIGIN_NWO" ]; then
        if ORIGIN_PR_CACHE=$(fetch_github_pr_cache "$ORIGIN_NWO" 2>/dev/null); then
            ORIGIN_PR_CACHE_OK=1
        else
            echo "WARN clean-garden: GitHub PR cache failed for origin — accounting will keep uncertain work" >&2
        fi
    else
        echo "WARN clean-garden: could not determine origin's GitHub repo (gh repo view failed; the remote URL's spelling is not trusted) — PR accounting degraded to unknown for origin, worktrees are kept" >&2
    fi
fi

resolve_pr_state() {
    local remote="$1" branch="$2" tip="$3"
    local cache cache_ok nwo row_branch row_state row_sha
    local saw_closed=0 saw_merged=0 exact_merged=0
    PR_STATE="unknown"
    PR_HEAD_MATCH=0

    case "$remote" in
        origin)
            cache="$ORIGIN_PR_CACHE"
            cache_ok="$ORIGIN_PR_CACHE_OK"
            nwo="$ORIGIN_NWO"
            ;;
        *) return 0 ;;
    esac
    [ "$cache_ok" -eq 1 ] || return 0

    PR_STATE="none"
    cache=$(printf '%s\n' "$cache" | NWO="$nwo" BR="$branch" awk -F'\t' \
        'tolower($1) == tolower(ENVIRON["NWO"]) && $2 == ENVIRON["BR"]')
    while IFS=$'\t' read -r _ row_branch row_state row_sha; do
        [ -n "$row_branch" ] || continue
        case "$row_state" in
            open)
                PR_STATE="open"
                return 0
                ;;
            merged)
                saw_merged=1
                [ "$row_sha" = "$tip" ] && exact_merged=1
                ;;
            closed)
                saw_closed=1
                ;;
        esac
    done <<EOF
$cache
EOF
    if [ "$saw_merged" -eq 1 ]; then
        PR_STATE="merged"
        PR_HEAD_MATCH="$exact_merged"
    elif [ "$saw_closed" -eq 1 ]; then
        PR_STATE="closed"
    fi
}

NON_GITHUB_PRUNE_DEGRADED_WARNED=0
WORKER_SESSION_SCRATCH_OK=1
is_branch_mergeable_for_prune() {
    local branch="$1" tip
    WORKER_SESSION_SCRATCH_OK=1
    tip=$(git -C "$PRIMARY_WORKTREE" rev-parse --verify "refs/heads/$branch^{commit}" 2>/dev/null) || return 1
    if [ "$HAVE_FORGE" -eq 1 ] && [ "$FORGE_KIND" != "github" ]; then
        if [ "$NON_GITHUB_PRUNE_DEGRADED_WARNED" -eq 0 ]; then
            echo "WARN clean-garden: $FORGE_KIND PR accounting is degraded (pr-state=unknown for kept worktrees) — prune decisions fall back to the legacy per-branch merged-PR check" >&2
            NON_GITHUB_PRUNE_DEGRADED_WARNED=1
        fi
        local count
        if ! count=$(forge_in_primary forge_pr_has_merged "$branch" 2>/dev/null); then
            echo "WARN clean-garden: forge PR query failed for $branch — treating as not-mergeable (worktree kept)" >&2
            return 1
        fi
        [ "${count:-0}" -gt 0 ]
        return
    fi
    resolve_pr_state origin "$branch" "$tip"
    if [ "$PR_STATE" = "merged" ] && [ "$PR_HEAD_MATCH" -eq 1 ]; then
        return 0
    fi
    if [ "$ONLY_ALLOW_UNMERGED" -eq 1 ]; then
        case "$PR_STATE" in
            closed|none) ;;
            *) return 1 ;;
        esac
        WORKER_SESSION_SCRATCH_OK=0
        tip_preserved "$branch" "$tip"
        return
    fi
    return 1
}

lock_reason_stale() {
    local reason="$1" pid
    [ "$(uname -s)" != "Darwin" ] || return 1
    [ -n "$reason" ] || return 0
    case "$reason" in
        "claude agent "*" (pid "[0-9]*")")
            pid="${reason##*(pid }"; pid="${pid%)}"
            case "$pid" in ''|*[!0-9]*) return 1 ;; esac
            kill -0 "$pid" 2>/dev/null && return 1
            [ ! -d "/proc/$pid" ] || return 1
            return 0 ;;
    esac
    return 1
}

tier_a_proven() {
    [ "$HAVE_FORGE" -eq 1 ] && [ "$FORGE_KIND" = "github" ] && [ "$ORIGIN_PR_CACHE_OK" -eq 1 ] || return 1
    [ "$PR_STATE" = "merged" ] && [ "$PR_HEAD_MATCH" -eq 1 ]
}

landed_enough() {
    local tip="$1" base added total=0 hit=0 f out
    [ -n "$MAIN_REF" ] || return 1
    base=$(git -C "$PRIMARY_WORKTREE" merge-base "$MAIN_REF" "$tip" 2>/dev/null) || return 1
    out=$(git -C "$PRIMARY_WORKTREE" diff --numstat "$base" "$tip" 2>/dev/null) || return 1
    case "$out" in "-"$'\t'*|*$'\n'"-"$'\t'*) return 1 ;; esac
    while IFS= read -r -d '' f; do
        out=$(
            { git -C "$PRIMARY_WORKTREE" show "$MAIN_REF:$f" 2>/dev/null; printf '\n\037\n'; git -C "$PRIMARY_WORKTREE" show "$tip:$f" 2>/dev/null; printf '\n\037\n'; git -C "$PRIMARY_WORKTREE" diff -U0 "$base" "$tip" -- "$f" 2>/dev/null; } \
            | awk '/^\037$/ { part++; next } part < 1 { free[$0]++; next } part < 2 { free[$0]--; next }
                /^\+\+\+ (b\/|\/dev\/null)/ { next }
                /^\+/ && !/^\+[[:space:][:punct:]]*$/ { t++; add[substr($0, 2)]++ }
                END { for (l in add) { n = free[l] + add[l]; if (n > add[l]) n = add[l]; if (n > 0) h += n } print t + 0, h + 0 }') || return 1
        total=$((total + ${out% *})); hit=$((hit + ${out#* }))
    done < <(git -C "$PRIMARY_WORKTREE" diff --name-only -z "$base" "$tip" 2>/dev/null)
    [ "$total" -gt 0 ] || return 1
    added=$((hit * 100 / total))
    [ "$added" -ge 95 ]
}

write_prune_backup() {
    local br="$1" tip="$2" ref="refs/himmel-prune-backup/${PRUNE_TS}/$1"
    git check-ref-format "$ref" >/dev/null 2>&1 || return 1
    git -C "$PRIMARY_WORKTREE" update-ref "$ref" "$tip" "" 2>/dev/null || return 1
    echo "SAVED clean-garden: backed up $br -> $ref; recover with: git branch <name> $ref"
}
PRUNE_TS=$(date -u +%Y%m%dT%H%M%SZ)

delete_branch_at() {
    local br="$1" tip="$2" list
    git -C "$PRIMARY_WORKTREE" update-ref --no-deref -d "refs/heads/$br" "$tip" 2>/dev/null || return 1
    if ! list=$(git -C "$PRIMARY_WORKTREE" worktree list --porcelain 2>/dev/null) || grep -qxF "branch refs/heads/$br" <<<"$list"; then
        git -C "$PRIMARY_WORKTREE" update-ref "refs/heads/$br" "$tip" "" 2>/dev/null || echo "ERR clean-garden: $br may be checked out in another worktree and could not be put back; recover with: git -C '$PRIMARY_WORKTREE' update-ref refs/heads/$br $tip" >&2
        return 1
    fi
    git -C "$PRIMARY_WORKTREE" config --local --remove-section "branch.$br" 2>/dev/null || true
}

LOCK_FILE=""
LOCK_CLAIM=""
claim_stale_lock() {
    local wt="$1" seen="$2" gd now
    gd=$(git -C "$wt" rev-parse --absolute-git-dir 2>/dev/null) || return 1
    LOCK_FILE="$gd/locked"
    LOCK_CLAIM="$gd/locked.prune-$$"
    now=$(cat "$LOCK_FILE" 2>/dev/null) && [ "$now" = "$seen" ] && lock_reason_stale "$now" || return 1
    mv "$LOCK_FILE" "$LOCK_CLAIM" 2>/dev/null || return 1
    if now=$(cat "$LOCK_CLAIM" 2>/dev/null) && [ "$now" = "$seen" ]; then return 0; fi
    restore_lock || true
    return 1
}
restore_lock() {
    ln "$LOCK_CLAIM" "$LOCK_FILE" 2>/dev/null || [ -e "$LOCK_FILE" ] || mv -n "$LOCK_CLAIM" "$LOCK_FILE" 2>/dev/null || return 1
    rm -f "$LOCK_CLAIM"
}

is_ignorable_stray() {
    local rc=0
    ignorable_artifact "$1" || rc=$?
    case "$rc" in
        0|5) return 0 ;;
        4) case "$1" in */) return 1 ;; esac; [ "$WORKER_SESSION_SCRATCH_OK" -eq 1 ] ;;
        *) return 1 ;;
    esac
}

is_ignorable_husk_entry() {
    local rc=0
    ignorable_artifact "$1" || rc=$?
    case "$rc" in
        0|3) return 0 ;;
        *) return 1 ;;
    esac
}

STRAY_LIST_HEAD=5
STRAY_DISCARD_HEAD=20
WT_LOG_DIR="${HIMMEL_WORKTREE_LOG_DIR:-}"
if [ -z "$WT_LOG_DIR" ] && wt_tmp_root="$(himmel_tmp_root 2>/dev/null)"; then
    WT_LOG_DIR="$wt_tmp_root/worktree-logs"
fi
WT_DETAIL_LOG=""
if [ -n "$WT_LOG_DIR" ] && [ "$DRY_RUN" -eq 0 ]; then
    WT_DETAIL_LOG="$WT_LOG_DIR/worktree-prune-$(date +%Y%m%dT%H%M%S)-$$.log"
fi
wt_detail_sink() {
    if [ -n "$WT_DETAIL_LOG" ] && mkdir -p "$(dirname "$WT_DETAIL_LOG")" 2>/dev/null && : >>"$WT_DETAIL_LOG" 2>/dev/null; then
        printf '%s' "$WT_DETAIL_LOG"
    else
        printf '%s' /dev/null
    fi
}

cap_list() {
    local limit="${3:-$STRAY_LIST_HEAD}"
    if [ "$2" -gt "$limit" ]; then
        printf '%s (+%d more)' "$1" "$(($2 - limit))"
    else
        printf '%s' "$1"
    fi
}

stray_ignored_verdict() {
    local wt="$1" out u head="" n=0 sink
    if ! out=$(git -C "$wt" ls-files --others --ignored --exclude-standard --directory 2>/dev/null); then
        echo "scanfail"; return 0
    fi
    if [ -z "$out" ]; then echo "clean"; return 0; fi
    out=$(ignored_entries "$wt" "$out")
    sink=$(wt_detail_sink)
    exec 7>>"$sink" || { echo "scanfail"; return 0; }
    while IFS= read -r u; do
        [ -z "$u" ] && continue
        if ! is_ignorable_ignored_stray "$u" "$WORKER_SESSION_SCRATCH_OK"; then
            n=$((n+1))
            [ "$n" -gt "$STRAY_LIST_HEAD" ] || head="${head:+$head }$u"
            printf '%s\tignored-user-data\t%s\n' "$wt" "$u" >&7
        fi
    done <<EOF
$out
EOF
    exec 7>&-
    if [ "$n" -gt 0 ]; then echo "user-data $(cap_list "$head" "$n")"; return 0; fi
    echo "disposable"; return 0
}

nongit_husk_reap_verdict() {
    local dir="$1" entry rel head="" n=0 tmpf sink
    tmpf=$(mktemp 2>/dev/null) || { echo "scanfail"; return 0; }
    if ! find "$dir" -mindepth 1 -print0 2>/dev/null >"$tmpf"; then
        rm -f "$tmpf"
        echo "scanfail"; return 0
    fi
    sink=$(wt_detail_sink)
    if ! exec 7>>"$sink"; then
        rm -f "$tmpf"
        echo "scanfail"; return 0
    fi
    while IFS= read -r -d '' entry; do
        [ -z "$entry" ] && continue
        rel="${entry#"$dir"/}"
        [ -L "$entry" ] || [ ! -d "$entry" ] || rel="$rel/"
        if ! is_ignorable_husk_entry "$rel"; then
            n=$((n+1))
            [ "$n" -gt "$STRAY_LIST_HEAD" ] || head="${head:+$head }$rel"
            printf '%s\thusk-user-data\t%s\n' "$dir" "$rel" >&7
        fi
    done <"$tmpf"
    exec 7>&-
    rm -f "$tmpf"
    if [ "$n" -gt 0 ]; then echo "user-data $(cap_list "$head" "$n")"; return 0; fi
    echo "disposable"; return 0
}

classify_worktree() {
    local wt="$1" tracked untracked u head="" n=0 shead="" sn=0 sink
    if ! tracked=$(git -C "$wt" status --porcelain --untracked-files=no 2>/dev/null); then
        echo "scanfail"; return 0
    fi
    if [ -n "$tracked" ]; then echo "tracked"; return 0; fi
    if ! untracked=$(git -C "$wt" ls-files --others --exclude-standard 2>/dev/null); then
        echo "scanfail"; return 0
    fi
    if [ -z "$untracked" ]; then echo "clean"; return 0; fi
    sink=$(wt_detail_sink)
    exec 7>>"$sink" || { echo "scanfail"; return 0; }
    while IFS= read -r u; do
        [ -z "$u" ] && continue
        if is_ignorable_stray "$u" || empty_marker "$wt" "$u" \
            || { [ "$u" = .claude/settings.local.json ] && seeded_settings_only "$wt"; } || { case "$u" in node_modules|*/node_modules) [ -L "$wt/$u" ] ;; *) false ;; esac; }; then
            sn=$((sn+1))
            [ "$sn" -gt "$STRAY_DISCARD_HEAD" ] || shead="${shead:+$shead }$u"
            printf '%s\tstray\t%s\n' "$wt" "$u" >&7
        else
            n=$((n+1))
            [ "$n" -gt "$STRAY_LIST_HEAD" ] || head="${head:+$head }$u"
            printf '%s\tforgotten\t%s\n' "$wt" "$u" >&7
        fi
    done <<EOF
$untracked
EOF
    exec 7>&-
    if [ "$n" -gt 0 ]; then echo "forgotten $(cap_list "$head" "$n")"; return 0; fi
    echo "strays $(cap_list "$shead" "$sn" "$STRAY_DISCARD_HEAD")"; return 0
}

checkpoint_worktree() {
    local wt="$1" br="$2"
    local raw slug tmp_dir tmp_index head_oid head_tree old_oid tree oid nfiles rc
    local index_tree index_oid index_parent snap_tree

    raw="$(basename "$wt")"
    slug="$(printf '%s' "$raw" | sed -E 's/[^A-Za-z0-9._-]/-/g')-autosave"

    if ! git check-ref-format "refs/checkpoints/$slug" >/dev/null 2>&1; then
        echo "WARN clean-garden: checkpoint ref 'refs/checkpoints/$slug' rejected by check-ref-format — skipping snapshot for $br ($wt)" >&2
        return 1
    fi

    if [ "$DRY_RUN" -eq 1 ]; then
        echo "DRY clean-garden: would checkpoint $wt -> refs/checkpoints/$slug"
        return 0
    fi

    head_oid=$(git -C "$wt" rev-parse --verify HEAD 2>/dev/null)
    if [ -z "$head_oid" ]; then
        echo "WARN clean-garden: could not resolve HEAD for $br ($wt) — skipping checkpoint" >&2
        return 1
    fi

    tmp_dir=$(tmpdir 2>/dev/null)
    if [ -z "$tmp_dir" ] || [ ! -d "$tmp_dir" ]; then
        echo "WARN clean-garden: could not create temp dir for checkpoint of $br — skipping" >&2
        return 1
    fi
    tmp_index="$tmp_dir/index"

    if ! GIT_INDEX_FILE="$tmp_index" git -C "$wt" read-tree "$head_oid" >/dev/null 2>&1; then
        echo "WARN clean-garden: checkpoint read-tree failed for $br ($wt) — skipping" >&2
        rm -rf "$tmp_dir"
        return 1
    fi
    if ! GIT_INDEX_FILE="$tmp_index" git -C "$wt" add -A >/dev/null 2>&1; then
        echo "WARN clean-garden: checkpoint add -A failed for $br ($wt) — skipping" >&2
        rm -rf "$tmp_dir"
        return 1
    fi
    tree=$(GIT_INDEX_FILE="$tmp_index" git -C "$wt" write-tree 2>/dev/null)
    if [ -z "$tree" ]; then
        echo "WARN clean-garden: checkpoint write-tree failed for $br ($wt) — skipping" >&2
        rm -rf "$tmp_dir"
        return 1
    fi
    rm -rf "$tmp_dir"

    head_tree=$(git -C "$wt" rev-parse --verify "${head_oid}^{tree}" 2>/dev/null)

    index_tree=$(git -C "$wt" write-tree 2>/dev/null)

    snap_tree="$tree"
    if [ "$tree" = "$head_tree" ] && [ -n "$index_tree" ] && [ "$index_tree" != "$head_tree" ]; then
        snap_tree="$index_tree"
    fi
    if [ "$snap_tree" = "$head_tree" ]; then
        return 0
    fi

    index_parent=""
    if [ -n "$index_tree" ] && [ "$index_tree" != "$snap_tree" ] && [ "$index_tree" != "$head_tree" ]; then
        index_oid=$(git -C "$wt" commit-tree "$index_tree" -p "$head_oid" -m "clean-garden autosave INDEX: $br" 2>/dev/null)
        [ -n "$index_oid" ] && index_parent="$index_oid"
    fi

    old_oid=$(git -C "$PRIMARY_WORKTREE" rev-parse --verify --quiet "refs/checkpoints/$slug" 2>/dev/null)
    set -- -p "$head_oid"
    [ -n "$old_oid" ] && set -- "$@" -p "$old_oid"
    [ -n "$index_parent" ] && set -- "$@" -p "$index_parent"
    oid=$(git -C "$wt" commit-tree "$snap_tree" "$@" -m "clean-garden autosave: $br" 2>/dev/null)
    if [ -z "$oid" ]; then
        echo "WARN clean-garden: checkpoint commit-tree failed for $br ($wt) — skipping" >&2
        return 1
    fi

    rc=0
    if [ -n "$old_oid" ]; then
        git -C "$PRIMARY_WORKTREE" update-ref "refs/checkpoints/$slug" "$oid" "$old_oid" 2>/dev/null || rc=1
    else
        git -C "$PRIMARY_WORKTREE" update-ref "refs/checkpoints/$slug" "$oid" "" 2>/dev/null || rc=1
    fi
    if [ "$rc" -ne 0 ]; then
        echo "WARN clean-garden: checkpoint update-ref failed for $br (refs/checkpoints/$slug created or moved concurrently — the other run's checkpoint stands) — skipping" >&2
        return 1
    fi

    nfiles=$(git -C "$wt" diff-tree --no-commit-id --name-only -r "$head_tree" "$snap_tree" 2>/dev/null | wc -l | tr -d ' ')
    echo "SAVED clean-garden: checkpointed $br -> refs/checkpoints/$slug ($nfiles file(s)); recover with: git worktree add --detach <recovery-path> refs/checkpoints/$slug   (inspect there, then copy what you need — do NOT 'git restore' over a live worktree)"
    return 0
}

tip_preserved() {
    local branch="$1" tip="$2" remote_sha
    [ "$(commits_not_on_main "$tip")" = "0" ] && return 0
    [ "$branch" != "-" ] || return 1
    remote_sha=$(GIT_TERMINAL_PROMPT=0 git -C "$PRIMARY_WORKTREE" ls-remote origin "refs/heads/$branch" 2>/dev/null | awk '{print $1}')
    [ -n "$remote_sha" ] && [ "$remote_sha" = "$tip" ]
}

SCRATCH_ROOT=""
if command -v himmel_tmp_root >/dev/null && SCRATCH_ROOT="$(himmel_tmp_root)" && [ -d "$SCRATCH_ROOT" ]; then
    SCRATCH_ROOT="$(cd "$SCRATCH_ROOT" && pwd -P)" || SCRATCH_ROOT=""
fi
scratch_ready() {
    local wt="$1" br="$2" tip="$3" real idle
    [ -n "$MERGED_IDLE_HOURS" ] && [ -n "$SCRATCH_ROOT" ] && [ -n "$tip" ] || return 1
    real=$(cd "$wt" 2>/dev/null && pwd -P) || return 1
    case "$real/" in "$SCRATCH_ROOT"/*/) ;; *) return 1 ;; esac
    idle=$(wt_idle_secs "$wt")
    [ "$idle" -ge 86400 ] && [ "$idle" -ge $((MERGED_IDLE_HOURS * 3600)) ] || return 1
    [ "$(commits_not_on_main "$tip")" != "0" ] || return 0
    [ -n "$br" ] && [ "$(git -C "$PRIMARY_WORKTREE" rev-parse --verify -q "refs/remotes/origin/$br")" = "$tip" ]
}

counted_tree() {
    case "$1" in "$PRIMARY_WORKTREE"/.claude/worktrees/*) return 0 ;; esac
    return 1
}

ROOM_OK=0
ROOM_LIVE=""
ROOM_CEILING=""
read_room() {
    local out
    ROOM_OK=0
    out=$(cd "$PRIMARY_WORKTREE" && bash "$SCRIPT_DIR/_new-worktree.sh" --room 2>/dev/null) || return 0
    case "$out" in
        "ROOM live="*" ceiling="*)
            out="${out#ROOM live=}"
            ROOM_LIVE="${out%% *}"
            ROOM_CEILING="${out##*ceiling=}"
            case "$ROOM_LIVE$ROOM_CEILING" in ''|*[!0-9]*) return 0 ;; esac
            ROOM_OK=1 ;;
    esac
    return 0
}

KEPT_CLASSES=""
keep_class() {
    KEPT_CLASSES="${KEPT_CLASSES}$1"$'\t'"$2"$'\n'
}

keep_by_rule() {
    local wt="$1" label="$2"
    case "$WORKTREE_KEEP_REASON" in
        "owned by T3 thread "*|"the T3 threads "*)
            case "$T3_KEPT_PATHS" in
                *$'\n'"$wt"$'\n'*) ;;
                *) T3_KEPT_PATHS="${T3_KEPT_PATHS}${wt}"$'\n'; T3_KEPT=$((T3_KEPT+1)) ;;
            esac ;;
    esac
    case "$WORKTREE_KEEP_REASON" in
        "owned by "*) keep_class "$wt" live ;;
        "the T3 threads "*) keep_class "$wt" live; note_stuck "$wt" "$WORKTREE_KEEP_REASON" ;;
        *) keep_class "$wt" dirty; note_stuck "$wt" "$WORKTREE_KEEP_REASON" ;;
    esac
    echo "KEEP clean-garden: $label ($wt): keep-rule: $WORKTREE_KEEP_REASON" >&2
}

keep_review_packet() {
    local wt="$1" br="$2" tip="$3" dir="$COMMON_DIR_ABS/himmel-review-packets" to sum
    [ "$REVIEW_PACKET_IGNORED" -eq 1 ] && [ -e "$wt/review-packet.md" ] || return 0
    mkdir -p "$dir" 2>/dev/null && cp -p "$wt/review-packet.md" "$dir/.new-$$" 2>/dev/null || return 1
    sum=$(git hash-object --no-filters -- "$dir/.new-$$" 2>/dev/null) || return 1
    to="$dir/$(printf '%s' "$br" | sed -E 's/[^A-Za-z0-9._-]/-/g')-${tip:0:12}-${sum:0:12}.md"
    mv -f "$dir/.new-$$" "$to" 2>/dev/null && cmp -s "$wt/review-packet.md" "$to" || return 1
    echo "SAVED clean-garden: the review packet of $br -> $to"
}

checkpoint_reclaim() {
    local wt="$1" label="$2" tip="$3" slug old oid
    slug="$(printf '%s' "$(basename "$wt")" | sed -E 's/[^A-Za-z0-9._-]/-/g')-reclaim"
    if ! git check-ref-format "refs/checkpoints/$slug" >/dev/null 2>&1; then
        echo "WARN clean-garden: checkpoint ref 'refs/checkpoints/$slug' rejected by check-ref-format — keeping $label ($wt)" >&2
        return 1
    fi
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "DRY clean-garden: would checkpoint $wt -> refs/checkpoints/$slug"
        return 0
    fi
    old=$(git -C "$PRIMARY_WORKTREE" rev-parse --verify --quiet "refs/checkpoints/$slug" 2>/dev/null || true)
    set -- -p "$tip"
    [ -z "$old" ] || set -- "$@" -p "$old"
    oid=$(git -C "$PRIMARY_WORKTREE" commit-tree "${tip}^{tree}" "$@" -m "clean-garden reclaim: $label" 2>/dev/null) || oid=""
    if [ -z "$oid" ]; then
        echo "WARN clean-garden: reclaim checkpoint commit-tree failed for $label — kept ($wt)" >&2
        return 1
    fi
    if ! git -C "$PRIMARY_WORKTREE" update-ref "refs/checkpoints/$slug" "$oid" "$old" 2>/dev/null; then
        echo "WARN clean-garden: reclaim checkpoint update-ref failed for $label (refs/checkpoints/$slug moved concurrently) — kept ($wt)" >&2
        return 1
    fi
    echo "SAVED clean-garden: checkpointed $label -> refs/checkpoints/$slug; recover with: git worktree add --detach <recovery-path> refs/checkpoints/$slug"
    return 0
}

WT_PATHS=()
WT_BRANCHES=()
WT_LOCKED=()
WT_HEADS=()
WT_LOCK_REASONS=()
current_lock_reason=""
current_path=""
current_branch=""
current_locked=0
current_head=""
flush_record() {
    if [ -n "$current_path" ]; then
        WT_PATHS+=("$current_path")
        WT_BRANCHES+=("$current_branch")
        WT_LOCKED+=("$current_locked")
        WT_LOCK_REASONS+=("$current_lock_reason")
        WT_HEADS+=("$current_head")
        current_lock_reason=""
        current_path=""
        current_branch=""
        current_locked=0
        current_head=""
    fi
}
while IFS= read -r line; do
    case "$line" in
        "worktree "*)
            flush_record
            current_path="${line#worktree }"
            ;;
        "HEAD "*)
            current_head="${line#HEAD }"
            ;;
        "branch refs/heads/"*)
            current_branch="${line#branch refs/heads/}"
            ;;
        "locked"*)
            current_locked=1
            current_lock_reason="${line#locked}"
            current_lock_reason="${current_lock_reason# }"
            ;;
        "")
            flush_record
            ;;
    esac
done < <(git -C "$PRIMARY_WORKTREE" worktree list --porcelain)
flush_record

registered_worktree_path() {
    local candidate="$1" candidate_norm wt wt_norm
    candidate_norm=$(cd "$candidate" 2>/dev/null && pwd || echo "$candidate")
    for wt in "${WT_PATHS[@]}"; do
        wt_norm=$(cd "$wt" 2>/dev/null && pwd || echo "$wt")
        if [ "$candidate_norm" = "$wt_norm" ]; then
            return 0
        fi
    done
    return 1
}

human_kib() {
    awk -v kib="${1:-0}" 'BEGIN {
        bytes = kib * 1024
        split("B K M G T", unit)
        value = bytes
        idx = 1
        while (value >= 1024 && idx < 5) {
            value = value / 1024
            idx++
        }
        if (idx == 1 || value >= 10) {
            printf "%.0f%s", value, unit[idx]
        } else {
            printf "%.1f%s", value, unit[idx]
        }
    }'
}

MAIN_REF=""
if git -C "$PRIMARY_WORKTREE" rev-parse --verify --quiet refs/remotes/origin/main >/dev/null; then
    MAIN_REF="refs/remotes/origin/main"
elif git -C "$PRIMARY_WORKTREE" rev-parse --verify --quiet refs/heads/main >/dev/null; then
    MAIN_REF="refs/heads/main"
fi

last_commit_age() {
    local tip="$1" committed now elapsed
    committed=$(git -C "$PRIMARY_WORKTREE" show -s --format=%ct "$tip" 2>/dev/null) || {
        printf '?'; return 0;
    }
    now=$(date +%s)
    elapsed=$((now - committed))
    [ "$elapsed" -lt 0 ] && elapsed=0
    fmt_age "$elapsed"
}

fmt_age() {
    local elapsed="$1"
    if [ "$elapsed" -ge 86400 ]; then
        printf '%dd' "$((elapsed / 86400))"
    elif [ "$elapsed" -ge 3600 ]; then
        printf '%dh' "$((elapsed / 3600))"
    else
        printf '%dm' "$((elapsed / 60))"
    fi
}

scan_worktree_counts() {
    local wt="$1" status_line status_output
    WT_SCAN_OK=1
    WT_DIRTY_COUNT=0
    WT_UNTRACKED_COUNT=0
    if ! status_output=$(git -C "$wt" status --porcelain --untracked-files=all 2>/dev/null); then
        WT_SCAN_OK=0
        return 0
    fi
    while IFS= read -r status_line; do
        [ -n "$status_line" ] || continue
        case "$status_line" in
            "?? "*) WT_UNTRACKED_COUNT=$((WT_UNTRACKED_COUNT+1)) ;;
            *)       WT_DIRTY_COUNT=$((WT_DIRTY_COUNT+1)) ;;
        esac
    done <<EOF
$status_output
EOF
}

commits_not_on_main() {
    local tip="$1"
    if [ -z "$MAIN_REF" ]; then
        printf '?'
        return 0
    fi
    git -C "$PRIMARY_WORKTREE" rev-list --count "$MAIN_REF..$tip" 2>/dev/null || printf '?'
}

LOCAL_KEPT=0
LOCAL_UNKNOWN=0
CLASS_N_t3=0; CLASS_N_outside=0; CLASS_N_live=0; CLASS_N_dirty=0; CLASS_N_unpushed=0
CLASS_N_open_pr=0; CLASS_N_merged=0; CLASS_N_closed=0; CLASS_N_no_pr=0
bump_class() {
    case "$1" in
        t3) CLASS_N_t3=$((CLASS_N_t3+1)) ;;
        outside) CLASS_N_outside=$((CLASS_N_outside+1)) ;;
        live) CLASS_N_live=$((CLASS_N_live+1)) ;;
        dirty) CLASS_N_dirty=$((CLASS_N_dirty+1)) ;;
        unpushed) CLASS_N_unpushed=$((CLASS_N_unpushed+1)) ;;
        open-pr) CLASS_N_open_pr=$((CLASS_N_open_pr+1)) ;;
        merged) CLASS_N_merged=$((CLASS_N_merged+1)) ;;
        closed) CLASS_N_closed=$((CLASS_N_closed+1)) ;;
        *) CLASS_N_no_pr=$((CLASS_N_no_pr+1)) ;;
    esac
}
kept_class() {
    local wt="$1" branch="$2" tip="$3" locked="$4" ahead="$5" rec tracked
    if t3_tree "$wt"; then echo t3; return 0; fi
    if ! counted_tree "$wt"; then echo outside; return 0; fi
    rec=$(awk -F'\t' -v p="$wt" '$1 == p { c = $2 } END { print c }' <<<"$KEPT_CLASSES")
    if [ -n "$rec" ]; then echo "$rec"; return 0; fi
    if worktree_held "$wt" "$locked" 0; then echo live; return 0; fi
    if [ $((WT_DIRTY_COUNT + WT_UNTRACKED_COUNT)) -gt 0 ]; then echo dirty; return 0; fi
    if [ "$ahead" != "0" ] && [ "$ahead" != "?" ] && ! { [ "$PR_STATE" = "merged" ] && [ "${PR_HEAD_MATCH:-0}" = "1" ]; }; then
        if [ -z "$branch" ]; then echo unpushed; return 0; fi
        tracked=$(git -C "$PRIMARY_WORKTREE" rev-parse -q --verify "refs/remotes/origin/$branch" 2>/dev/null || true)
        if [ "$tracked" != "$tip" ]; then echo unpushed; return 0; fi
    fi
    case "$PR_STATE" in
        open) echo open-pr; return 0 ;;
        merged) echo merged; return 0 ;;
        closed) echo closed; return 0 ;;
    esac
    if [ "$ahead" = "0" ]; then echo merged; else echo no-pr; fi
}
print_classes_line() {
    local room
    read_room
    if [ "$ROOM_OK" -eq 1 ]; then
        room="$ROOM_LIVE/$ROOM_CEILING (from --room)"
    else
        room="unknown (--room failed)"
    fi
    printf 'clean-garden: classes — t3=%s outside=%s live=%s dirty=%s unpushed=%s open-pr=%s merged=%s closed=%s no-pr=%s; counted toward the ceiling: %s\n' \
        "$CLASS_N_t3" "$CLASS_N_outside" "$CLASS_N_live" "$CLASS_N_dirty" "$CLASS_N_unpushed" \
        "$CLASS_N_open_pr" "$CLASS_N_merged" "$CLASS_N_closed" "$CLASS_N_no_pr" "$room"
}
report_kept_worktree() {
    local wt="$1" branch="$2" tip="$3" locked="$4"
    local branch_label ahead age verdict why wt_norm kclass
    LOCAL_KEPT=$((LOCAL_KEPT+1))
    branch_label="$branch"
    [ -n "$branch_label" ] || branch_label="(detached:${tip:0:12})"
    ahead=$(commits_not_on_main "$tip")
    age=$(last_commit_age "$tip")
    scan_worktree_counts "$wt"
    wt_norm=$(cd "$wt" 2>/dev/null && pwd || echo "$wt")

    if [ "$WT_SCAN_OK" -eq 0 ]; then
        PR_STATE="unknown"
        verdict="UNKNOWN"
        why="working-tree scan failed"
    elif [ $((WT_DIRTY_COUNT + WT_UNTRACKED_COUNT)) -gt 0 ]; then
        if [ -n "$branch" ]; then
            resolve_pr_state origin "$branch" "$tip"
        else
            PR_STATE="none"
        fi
        verdict="PARKED-WIP"
        why="working tree is not clean"
    elif [ "$wt_norm" = "$PRIMARY_WORKTREE" ]; then
        if [ -n "$branch" ]; then
            resolve_pr_state origin "$branch" "$tip"
        else
            PR_STATE="none"
        fi
        verdict="ACTIVE"
        why="primary worktree"
    elif [ -z "$branch" ]; then
        PR_STATE="none"
        if [ "$ahead" = "0" ]; then
            verdict="SUPERSEDED"
            why="detached tip is already on main"
        else
            verdict="UNKNOWN"
            why="detached tip has commits not on main"
        fi
    else
        resolve_pr_state origin "$branch" "$tip"
        case "$PR_STATE:$PR_HEAD_MATCH:$ahead" in
            open:*)
                verdict="ACTIVE"
                why="open PR"
                ;;
            merged:1:*)
                verdict="SUPERSEDED"
                why="tip matches merged PR head"
                ;;
            merged:0:*)
                verdict="UNKNOWN"
                why="branch tip differs from merged PR head"
                ;;
            *:*:0)
                verdict="SUPERSEDED"
                why="tip is already on main"
                ;;
            closed:*)
                verdict="UNKNOWN"
                why="closed PR left commits off main"
                ;;
            none:*)
                verdict="UNKNOWN"
                why="no PR for commits off main"
                ;;
            *)
                verdict="UNKNOWN"
                why="PR state could not be resolved"
                ;;
        esac
    fi
    [ "$locked" -eq 0 ] || why="$why; worktree locked"
    [ "$verdict" != "UNKNOWN" ] || LOCAL_UNKNOWN=$((LOCAL_UNKNOWN+1))
    if [ "$wt_norm" = "$PRIMARY_WORKTREE" ]; then
        kclass=primary
    else
        kclass=$(kept_class "$wt" "$branch" "$tip" "$locked" "$ahead")
        bump_class "$kclass"
    fi
    printf 'KEEP clean-garden: branch=%s pr=%s commits-not-main=%s dirty=%s untracked=%s age=%s verdict=%s why=%s class=%s path=%s\n' \
        "$branch_label" "$PR_STATE" "$ahead" "$WT_DIRTY_COUNT" "$WT_UNTRACKED_COUNT" \
        "$age" "$verdict" "$why" "$kclass" "$wt"
}

report_kept_worktrees() {
    local wt="" branch="" tip="" locked=0 line
    while IFS= read -r line; do
        case "$line" in
            "worktree "*)
                if [ -n "$wt" ]; then
                    report_kept_worktree "$wt" "$branch" "$tip" "$locked"
                fi
                wt="${line#worktree }"
                branch=""
                tip=""
                locked=0
                ;;
            "HEAD "*)
                tip="${line#HEAD }"
                ;;
            "branch refs/heads/"*)
                branch="${line#branch refs/heads/}"
                ;;
            "locked"*)
                locked=1
                ;;
            "")
                if [ -n "$wt" ]; then
                    report_kept_worktree "$wt" "$branch" "$tip" "$locked"
                    wt=""
                fi
                ;;
        esac
    done < <(git -C "$PRIMARY_WORKTREE" worktree list --porcelain)
    if [ -n "$wt" ]; then
        report_kept_worktree "$wt" "$branch" "$tip" "$locked"
    fi
}

REMOTE_MERGED_CLEAN=0
REMOTE_TIP_DIFFERS=0
REMOTE_CLOSED_UNMERGED=0
REMOTE_NO_PR=0
REMOTE_UNKNOWN=0

REMOTE_LIVE_HEADS=""
REMOTE_LIVE_OK=0
refresh_remote_tracking() {
    local remote="$1" heads
    REMOTE_LIVE_HEADS=""
    REMOTE_LIVE_OK=0
    if ! heads=$(GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="${GIT_SSH_COMMAND:-ssh -o BatchMode=yes}" \
            git -C "$PRIMARY_WORKTREE" ls-remote --heads "$remote" 2>/dev/null); then
        echo "clean-garden: remote-tracking refresh skipped ($remote unreachable) — the remote-branch counters below may include branches the remote no longer has"
        return 0
    fi
    REMOTE_LIVE_HEADS=$(printf '%s\n' "$heads" | sed -n 's#^[0-9a-f]*[[:space:]]*refs/heads/##p')
    REMOTE_LIVE_OK=1
    [ "$DRY_RUN" -eq 1 ] && return 0
    git -C "$PRIMARY_WORKTREE" remote prune "$remote" >/dev/null 2>&1 || true
    return 0
}

remote_branch_is_live() {
    [ "$REMOTE_LIVE_OK" -eq 1 ] || return 0
    grep -qxF "$1" <<EOF
$REMOTE_LIVE_HEADS
EOF
}

report_remote_orphans() {
    local remote="$1" branch tip category
    git -C "$PRIMARY_WORKTREE" remote get-url "$remote" >/dev/null 2>&1 || return 0
    refresh_remote_tracking "$remote"
    while IFS=' ' read -r branch tip; do
        [ -n "$branch" ] || continue
        [ "$branch" != "HEAD" ] || continue
        if ! remote_branch_is_live "$branch"; then
            log "  remote-orphan skip (no longer on $remote): $branch"
            continue
        fi
        if [ -n "$MAIN_REF" ] && git -C "$PRIMARY_WORKTREE" merge-base --is-ancestor "$tip" "$MAIN_REF" 2>/dev/null; then
            continue
        fi
        resolve_pr_state "$remote" "$branch" "$tip"
        [ "$PR_STATE" != "open" ] || continue
        case "$PR_STATE:$PR_HEAD_MATCH" in
            merged:1)
                category="MERGED-CLEAN"
                REMOTE_MERGED_CLEAN=$((REMOTE_MERGED_CLEAN+1))
                ;;
            merged:0)
                category="TIP-DIFFERS"
                REMOTE_TIP_DIFFERS=$((REMOTE_TIP_DIFFERS+1))
                ;;
            closed:*)
                category="CLOSED-UNMERGED"
                REMOTE_CLOSED_UNMERGED=$((REMOTE_CLOSED_UNMERGED+1))
                ;;
            none:*)
                category="NO-PR"
                REMOTE_NO_PR=$((REMOTE_NO_PR+1))
                ;;
            *)
                category="UNKNOWN"
                REMOTE_UNKNOWN=$((REMOTE_UNKNOWN+1))
                ;;
        esac
        printf 'REMOTE clean-garden: remote=%s branch=%s pr=%s category=%s tip=%s\n' \
            "$remote" "$branch" "$PR_STATE" "$category" "${tip:0:12}"
    done < <(git -C "$PRIMARY_WORKTREE" for-each-ref \
        --format='%(refname:strip=3) %(objectname)' "refs/remotes/$remote")
}

num_or() {
    case "$1" in ''|*[!0-9]*) printf '%s' "$2" ;; *) printf '%s' "$((10#$1))" ;; esac
}
ORPHAN_SECS=$(( $(num_or "${WORKTREE_ORPHAN_HOURS:-}" 6) * 3600 ))
RESUME_HOLD_DAYS=$(num_or "${WORKTREE_RESUME_HOLD_DAYS:-}" 7)

wt_idle_secs() {
    local wt="$1" gd f m entry newest=0 now
    gd=$(git -C "$wt" rev-parse --absolute-git-dir 2>/dev/null) || gd=""
    for f in "$wt" "$gd/index" "$gd/HEAD" "$gd/logs/HEAD"; do
        m=$(stat -c %Y "$f" 2>/dev/null || stat -f %m "$f" 2>/dev/null) || continue
        case "$m" in ''|*[!0-9]*) continue ;; esac
        if [ "$f" = "$gd/logs/HEAD" ]; then
            entry=$(tail -n 1 "$f" | awk -F'\t' '{ n = split($1, a, " "); print a[n - 1] }') || entry=""
            case "$entry" in ''|*[!0-9]*) ;; *) [ "$entry" -ge "$m" ] || m="$entry" ;; esac
        fi
        [ "$m" -le "$newest" ] || newest="$m"
    done
    now=$(date +%s)
    if [ "$newest" -eq 0 ] || [ "$now" -le "$newest" ]; then echo 0; else echo $((now - newest)); fi
}

load_resume_hold_cwds() (
    # shellcheck source=handover/queue-lock.sh
    # shellcheck disable=SC1091
    . "$SCRIPT_DIR/handover/queue-lock.sh"
    _ql_roots_all | while IFS= read -r root; do
        [ -d "$root" ] || continue
        find "$root" -maxdepth 6 -type f -name '*RESUME*.md' -mtime "-$RESUME_HOLD_DAYS" \
            -not -path '*/.locks/*' -not -path '*/.git/*' 2>/dev/null
    done | sort -u | while IFS= read -r doc; do
        rcwd=$(_wfl_resume_cwd "$doc")
        [ -n "$rcwd" ] || continue
        (cd "$rcwd" 2>/dev/null && pwd -P) || printf '%s\n' "$rcwd"
    done
)
RESUME_HOLD_CWDS=""
RESUME_HOLD_LOADED=0
resume_held() {
    local wt_norm
    if [ "$RESUME_HOLD_LOADED" -eq 0 ]; then
        RESUME_HOLD_LOADED=1
        RESUME_HOLD_CWDS=$(load_resume_hold_cwds) || RESUME_HOLD_CWDS=""
    fi
    [ -n "$RESUME_HOLD_CWDS" ] || return 1
    wt_norm="$1"
    [ ! -d "$1" ] || wt_norm=$(cd "$1" && pwd -P) || wt_norm="$1"
    grep -qxF -- "$wt_norm" <<<"$RESUME_HOLD_CWDS"
}

t3_maybe_used() {
    t3_tree "$1" && { [ -n "$WORKTREE_INUSE_UNSURE" ] || worktree_file_open "$1"; }
}

WORKTREE_HOLD=""
worktree_held() {
    local wt="$1" locked="$2" check_idle="$3" idle
    WORKTREE_HOLD=""
    if [ "$locked" -eq 1 ]; then WORKTREE_HOLD="git worktree lock"; return 0; fi
    if [ "$check_idle" -eq 1 ]; then
        idle=$(wt_idle_secs "$wt")
        if [ "$idle" -lt "$ORPHAN_SECS" ]; then WORKTREE_HOLD="git activity $(fmt_age "$idle") ago"; return 0; fi
    fi
    if resume_held "$wt"; then WORKTREE_HOLD="named by a RESUME brief"; return 0; fi
    if worktree_fresh_locked "$wt"; then WORKTREE_HOLD="$WORKTREE_FRESH_LOCK_DETAIL"; return 0; fi
    if worktree_in_use "$wt"; then WORKTREE_HOLD="in use by a live process"; return 0; fi
    if t3_maybe_used "$wt"; then WORKTREE_HOLD="a program may have a file open in it"; return 0; fi
    return 1
}

TREE_LOCK_OPEN=0
tree_release() {
    [ "$TREE_LOCK_OPEN" -eq 1 ] || return 0
    exec 6>&-
    TREE_LOCK_OPEN=0
}
tree_claim() {
    local wt="$1" label="$2" dir="$COMMON_DIR_ABS/himmel-worktree-prune.d" slug list wait_args lock_rc
    tree_release
    command -v himmel_flock >/dev/null 2>&1 || return 0
    slug="$(basename "$wt" | sed -E 's/[^A-Za-z0-9._-]/-/g')-$(printf '%s' "$wt" | cksum | tr ' ' '-')"
    if ! mkdir -p "$dir" 2>/dev/null || ! exec 6>"$dir/$slug.lock"; then
        echo "WARN clean-garden: $label: its removal lock could not be opened — kept ($wt)" >&2
        note_stuck "$wt" "its removal lock could not be opened"
        SKIPPED=$((SKIPPED+1)); return 1
    fi
    TREE_LOCK_OPEN=1
    wait_args=(-n)
    [ -z "$ONLY_TARGET" ] || wait_args=(-w 30)
    lock_rc=0
    # prim-ok: the lock spans the re-check and the removal; with_lock scopes to one command
    himmel_flock "${wait_args[@]}" 6 || lock_rc=$?
    if [ "$lock_rc" -eq 1 ]; then
        keep_class "$wt" live
        echo "WARN clean-garden: $label is in use: another prune is removing this tree — kept ($wt)" >&2
        SKIPPED=$((SKIPPED+1)); return 1
    elif [ "$lock_rc" -ne 0 ]; then
        echo "WARN clean-garden: the lock tool exited $lock_rc, so no lock could be taken — going on without one" >&2
        tree_release
        unset -f himmel_flock
        return 0
    fi
    if ! list=$(git -C "$PRIMARY_WORKTREE" worktree list --porcelain 2>/dev/null); then
        echo "WARN clean-garden: $label: the worktree list could not be read — kept ($wt)" >&2
        SKIPPED=$((SKIPPED+1)); return 1
    fi
    if [ ! -d "$wt" ] || ! grep -qxF "worktree $wt" <<<"$list"; then
        if [ -n "$ONLY_TARGET" ]; then
            echo "ERR clean-garden: --only $ONLY_TARGET is not a registered worktree (it was removed while this prune was working)" >&2
        else
            log "  gone before its removal: $wt"
        fi
        SKIPPED=$((SKIPPED+1)); return 1
    fi
    if [ ! -e "$wt/.git" ]; then
        note_stuck "$wt" "removal failed partway — the tree may be gutted"
        echo "ERR clean-garden: $label is still registered but its .git link is gone: a removal FAILED PARTWAY and the tree at $wt may be GUTTED. Recover from the primary checkout: 1) git -C '$PRIMARY_WORKTREE' worktree prune  2) make sure '$wt' is empty or removed  3) add the worktree again with git -C '$PRIMARY_WORKTREE' worktree add" >&2
        FAILED=$((FAILED+1)); return 1
    fi
    return 0
}

T3_OPEN_PRS=""
T3_OPEN_PRS_READ=0
t3_read_open_prs() {
    T3_OPEN_PRS_READ=0
    t3_tree "$1" && [ "$ORIGIN_PR_CACHE_OK" -eq 1 ] || return 0
    if T3_OPEN_PRS=$(fetch_github_pr_cache "$ORIGIN_NWO" open); then T3_OPEN_PRS_READ=1; fi
}

t3_keeps_unmerged() {
    local prs="$ORIGIN_PR_CACHE" br
    [ "${3:-}" != now ] || prs="$T3_OPEN_PRS"
    t3_tree "$1" || return 1
    if ! worktree_thread_finished "$1"; then
        WORKTREE_KEEP_REASON="no finished T3 thread names it"
    elif [ "$HAVE_FORGE" -eq 0 ] || [ "$FORGE_KIND" != "github" ] || [ "$ORIGIN_PR_CACHE_OK" -eq 0 ]; then
        WORKTREE_KEEP_REASON="the open pull requests cannot be read"
    elif [ "${3:-}" = now ] && [ "$T3_OPEN_PRS_READ" -eq 0 ]; then
        WORKTREE_KEEP_REASON="the open pull requests cannot be read right before the removal"
    elif ! br=$(git -C "$1" rev-parse --symbolic-full-name HEAD); then
        WORKTREE_KEEP_REASON="its branch cannot be read"
    elif awk -F'\t' -v tip="$2" -v br="${br#refs/heads/}" '$3 == "open" && ($4 == tip || $2 == br) { found = 1 } END { exit !found }' <<<"$prs"; then
        WORKTREE_KEEP_REASON="an open pull request has its branch or its commit"
    else
        return 1
    fi
}

WORKTREE_LATE=""
WORKTREE_LATE_MARK=""
late_mark() {
    if [ -z "$WORKTREE_LATE_MARK" ]; then
        WORKTREE_LATE_MARK=$(mktemp -t worktree-late.XXXXXX) || { WORKTREE_LATE_MARK=""; return 0; }
        trap 'rm -f "$WORKTREE_LATE_MARK"' EXIT
    fi
    : > "$WORKTREE_LATE_MARK"
}
remove_unless_late() {
    local wt="$1" real aside found
    shift
    WORKTREE_LATE=""
    if [ ! -f "$WORKTREE_LATE_MARK" ]; then
        WORKTREE_LATE="no mark could be written, so a late file would not be seen"
        return 1
    fi
    real=$(cd "$wt" 2>/dev/null && pwd -P) || return 1
    aside="$real.removing-$$"
    git -C "$PRIMARY_WORKTREE" worktree move "$wt" "$aside" >/dev/null 2>&1 || return 1
    worktree_owners_forget
    if ! found=$(cd "$aside" && find . ! -type d ! -path ./.git -cnewer "$WORKTREE_LATE_MARK" 2>/dev/null); then
        WORKTREE_LATE="it could not be looked through once more"
    elif [ -n "$found" ]; then
        WORKTREE_LATE="written during the prune: ${found%%$'\n'*}"
    elif worktree_owner_keeps "$real"; then
        WORKTREE_LATE="$WORKTREE_KEEP_REASON"
    elif git -C "$PRIMARY_WORKTREE" -c status.showUntrackedFiles=all worktree remove "$@" "$aside" >/dev/null 2>&1; then
        return 0
    elif ! worktree_intact "$PRIMARY_WORKTREE" "$aside"; then
        if [ -e "$wt" ] || [ -L "$wt" ] || ! mv "$aside" "$wt"; then
            echo "WARN clean-garden: what is left of $wt stands at $aside" >&2
        fi
        return 1
    fi
    if [ -e "$wt" ] || [ -L "$wt" ] || ! git -C "$PRIMARY_WORKTREE" worktree move "$aside" "$wt" >/dev/null 2>&1; then
        WORKTREE_LATE="${WORKTREE_LATE:-git refused the removal}; the worktree now stands at $aside"
    fi
    return 1
}
keep_late() {
    echo "WARN clean-garden: $2 was not removed ($WORKTREE_LATE) — kept ($1)" >&2
    note_stuck "$1" "not removed: $WORKTREE_LATE"
    SKIPPED=$((SKIPPED+1))
}

reclaim_detached() {
    local wt="$1" head="$2" locked="$3" check_idle=1 verdict ig strays="" pin="" have
    local label="detached ${head:0:12}" remove_args=()
    late_mark
    [ -z "$ONLY_TARGET" ] || t3_tree "$wt" || check_idle=0
    if [ -z "$head" ]; then
        log "  keep detached (no HEAD recorded): $wt"
        return 0
    fi
    if worktree_held "$wt" "$locked" "$check_idle"; then
        keep_class "$wt" live
        log "  keep $label ($WORKTREE_HOLD): $wt"
        [ -z "$ONLY_TARGET" ] || echo "WARN clean-garden: $label is held ($WORKTREE_HOLD) — skipped ($wt)" >&2
        return 0
    fi
    verdict=$(classify_worktree "$wt") || verdict="scanfail"
    case "$verdict" in "strays "*) ! t3_tree "$wt" || verdict="new files: ${verdict#strays }" ;; esac
    case "$verdict" in
        clean) ;;
        "strays "*) strays="${verdict#strays }"; remove_args=(--force) ;;
        *)
            keep_class "$wt" dirty
            [ "$verdict" = "scanfail" ] || checkpoint_worktree "$wt" "$label" || true
            echo "WARN clean-garden: $label has uncommitted work ($verdict) — kept ($wt)" >&2
            note_stuck "$wt" "detached, and the worktree has uncommitted work"
            SKIPPED=$((SKIPPED+1)); return 0 ;;
    esac
    ig=$(stray_ignored_verdict "$wt") || ig="scanfail"
    case "$ig" in
        clean|disposable) ;;
        *)
            keep_class "$wt" dirty
            echo "WARN clean-garden: $label holds ignored files that may be user data ($ig) — kept ($wt)" >&2
            note_stuck "$wt" "detached, and the worktree holds ignored files that may be user data"
            SKIPPED=$((SKIPPED+1)); return 0 ;;
    esac
    if worktree_owner_keeps "$wt" || t3_keeps_unmerged "$wt" "$head"; then
        keep_by_rule "$wt" "$label"
        SKIPPED=$((SKIPPED+1)); return 0
    fi
    if ! tip_preserved - "$head"; then
        keep_class "$wt" unpushed
        log "  keep $label (commits on no remote and not on main): $wt"
        [ -z "$ONLY_TARGET" ] || echo "WARN clean-garden: $label has commits on no remote and not on main — kept ($wt)" >&2
        return 0
    fi
    if [ -z "$(git -C "$PRIMARY_WORKTREE" for-each-ref --contains "$head" --count=1 --format=x refs/heads refs/remotes refs/tags 2>/dev/null)" ]; then
        pin="refs/heads/wip/detached-${head:0:12}"
    fi
    if [ "$DRY_RUN" -eq 1 ]; then
        if t3_tree "$wt" && ! checkpoint_reclaim "$wt" "$label" "$head"; then
            SKIPPED=$((SKIPPED+1)); return 0
        fi
        echo "DRY clean-garden: would reclaim $label ($wt)${pin:+, pinning its tip to ${pin#refs/heads/}}${strays:+, discarding untracked strays: $strays}"
        PRUNED=$((PRUNED+1)); return 0
    fi
    tree_claim "$wt" "$label" || return 0
    t3_read_open_prs "$wt"
    RESUME_HOLD_LOADED=0
    FRESH_LOCK_DOCS_LOADED=0
    FRESH_LOCK_DOCS_FAILED=0
    if worktree_held "$wt" 0 0; then
        keep_class "$wt" live
        log "  keep $label ($WORKTREE_HOLD): $wt"
        [ -z "$ONLY_TARGET" ] || echo "WARN clean-garden: $label is held ($WORKTREE_HOLD) — skipped ($wt)" >&2
        return 0
    fi
    if ! superseded_ignored_ok "$wt"; then
        keep_class "$wt" dirty
        echo "WARN clean-garden: $label gained ignored files that may be user data during prune — kept ($wt)" >&2
        note_stuck "$wt" "detached, and ignored files that may be user data appeared during the prune"
        SKIPPED=$((SKIPPED+1)); return 0
    fi
    if [ -n "$pin" ] && ! git -C "$PRIMARY_WORKTREE" update-ref "$pin" "$head" "" 2>/dev/null; then
        have=$(git -C "$PRIMARY_WORKTREE" rev-parse --verify -q "$pin" 2>/dev/null || true)
        if [ "$have" != "$head" ]; then
            echo "WARN clean-garden: could not pin $label to ${pin#refs/heads/} — kept ($wt)" >&2
            note_stuck "$wt" "detached, and its tip could not be pinned to a wip ref"
            SKIPPED=$((SKIPPED+1)); return 0
        fi
    fi
    if [ -n "$strays" ]; then
        verdict=$(classify_worktree "$wt") || verdict="scanfail"
        case "$verdict" in
            "strays "*) echo "NOTE clean-garden: $label — reclaiming, discarding untracked strays: $strays ($wt)" >&2 ;;
            clean) remove_args=() ;;
            *)
                echo "WARN clean-garden: $label changed during prune ($verdict) — kept ($wt)" >&2
                note_stuck "$wt" "detached, and the worktree changed during the prune ($verdict)"
                SKIPPED=$((SKIPPED+1)); return 0 ;;
        esac
    fi
    if git -C "$wt" symbolic-ref -q HEAD >/dev/null 2>&1 || [ "$(git -C "$wt" rev-parse -q --verify HEAD 2>/dev/null)" != "$head" ]; then
        echo "WARN clean-garden: $label moved during prune — kept ($wt)" >&2
        note_stuck "$wt" "detached, and its HEAD moved during the prune"
        SKIPPED=$((SKIPPED+1)); return 0
    fi
    if ! superseded_ignored_ok "$wt"; then
        echo "WARN clean-garden: $label changed during prune (ignored files) — kept ($wt)" >&2
        note_stuck "$wt" "detached, and the worktree changed during the prune"
        SKIPPED=$((SKIPPED+1)); return 0
    fi
    worktree_owners_forget
    if worktree_owner_keeps "$wt" || t3_keeps_unmerged "$wt" "$head" now; then
        keep_by_rule "$wt" "$label"
        SKIPPED=$((SKIPPED+1)); return 0
    fi
    if ! superseded_ignored_ok "$wt"; then
        echo "WARN clean-garden: $label changed during prune (ignored files) — kept ($wt)" >&2
        note_stuck "$wt" "detached, and the worktree changed during the prune"
        SKIPPED=$((SKIPPED+1)); return 0
    fi
    if t3_tree "$wt" && ! checkpoint_reclaim "$wt" "$label" "$head"; then
        note_stuck "$wt" "detached, and its reclaim checkpoint could not be written"
        SKIPPED=$((SKIPPED+1)); return 0
    fi
    if remove_unless_late "$wt" ${remove_args[@]+"${remove_args[@]}"}; then
        echo "OK clean-garden: reclaimed $label ($wt)${pin:+; tip kept on ${pin#refs/heads/}}"
        PRUNED=$((PRUNED+1))
    elif [ -n "$WORKTREE_LATE" ]; then
        keep_late "$wt" "$label"
    elif worktree_intact "$PRIMARY_WORKTREE" "$wt"; then
        note_stuck "$wt" "detached, but git refused the worktree removal"
        echo "ERR clean-garden: failed to remove detached worktree $wt — git refused the removal; the worktree is still registered with its .git link present. Run with --verbose to investigate." >&2
        FAILED=$((FAILED+1))
    else
        note_stuck "$wt" "removal failed partway — the tree may be gutted"
        echo "ERR clean-garden: removal of detached worktree $wt FAILED PARTWAY — the tree may be GUTTED. Recover from the primary checkout: 1) git -C '$PRIMARY_WORKTREE' worktree prune  2) make sure '$wt' is empty or removed  3) git -C '$PRIMARY_WORKTREE' worktree add --detach '$wt' $head" >&2
        FAILED=$((FAILED+1))
    fi
}

load_fresh_lock_docs() (
    # shellcheck source=handover/queue-lock.sh
    # shellcheck disable=SC1091
    . "$SCRIPT_DIR/handover/queue-lock.sh" || exit 1
    roots=$(_ql_lock_roots) || exit 1
    while IFS= read -r root; do
        [ -d "$root/.locks/queue" ] || continue
        { [ -r "$root/.locks/queue" ] && [ -x "$root/.locks/queue" ]; } || exit 1
        for lockdir in "$root"/.locks/queue/*.lock; do
            [ -d "$lockdir" ] || continue
            [ -x "$lockdir" ] || exit 1
            [ -e "$lockdir/owner.json" ] || continue
            [ -r "$lockdir/owner.json" ] || exit 1
            doc=$(_ql_json_field "$lockdir/owner.json" handover)
            [ -n "$doc" ] && [ -f "$doc" ] || continue
            case "$(queue_lock_status "$doc" 2>/dev/null)" in
                *"status: FRESH"*) printf '%s\n' "$doc" ;;
            esac
        done
    done <<<"$roots"
)
FRESH_LOCK_DOCS=""
FRESH_LOCK_DOCS_LOADED=0
FRESH_LOCK_DOCS_FAILED=0
branch_in_fresh_lock_doc() {
    local pat doc rc
    if [ "$FRESH_LOCK_DOCS_LOADED" -eq 0 ]; then
        FRESH_LOCK_DOCS_LOADED=1
        FRESH_LOCK_DOCS=$(load_fresh_lock_docs) || FRESH_LOCK_DOCS_FAILED=1
    fi
    [ "$FRESH_LOCK_DOCS_FAILED" -eq 0 ] || return 0
    [ -n "$FRESH_LOCK_DOCS" ] || return 1
    # shellcheck disable=SC2016  # the sed script is a literal bracket class
    pat=$(printf '%s' "$1" | sed 's/[][\.*^$()+?{}|/]/\\&/g')
    while IFS= read -r doc; do
        rc=0
        grep -qE "(^|[^A-Za-z0-9._/-])${pat}([^A-Za-z0-9._/-]|\$)" "$doc" 2>/dev/null || rc=$?
        [ "$rc" -eq 1 ] || return 0
    done <<<"$FRESH_LOCK_DOCS"
    return 1
}

reclaim_parked() {
    local wt="$1" br="$2" locked="$3" br_tip unpushed
    [ -z "$ONLY_TARGET" ] || return 0
    [ "$HAVE_FORGE" -eq 1 ] && [ "$FORGE_KIND" = "github" ] && [ "$ORIGIN_PR_CACHE_OK" -eq 1 ] || return 0
    case "$PR_STATE" in closed|none|merged) ;; *) return 0 ;; esac
    if [ "$locked" -eq 1 ] || worktree_held "$wt" "$locked" 1; then
        keep_class "$wt" live
        log "  keep parked ${br} (${WORKTREE_HOLD:-git worktree lock}): $wt"
        return 0
    fi
    if branch_in_fresh_lock_doc "$br"; then
        keep_class "$wt" live
        log "  keep parked $br (named by a live worker doc): $wt"
        return 0
    fi
    br_tip=$(git -C "$PRIMARY_WORKTREE" rev-parse -q --verify "refs/heads/$br^{commit}" 2>/dev/null) || return 0
    [ "$(classify_worktree "$wt")" = "clean" ] || { keep_class "$wt" dirty; return 0; }
    [ "$(git -C "$wt" status --porcelain 2>/dev/null | wc -l)" -eq 0 ] || { keep_class "$wt" dirty; return 0; }
    if ! superseded_ignored_ok "$wt"; then
        keep_class "$wt" dirty
        log "  keep parked $br (ignored files that may be user data): $wt"
        return 0
    fi
    if worktree_owner_keeps "$wt" || t3_keeps_unmerged "$wt" "$br_tip"; then
        keep_by_rule "$wt" "parked $br"
        return 0
    fi
    if ! tip_preserved "$br" "$br_tip"; then
        keep_class "$wt" unpushed
        log "  keep parked $br (commits on no remote and not on main): $wt"
        return 0
    fi
    unpushed=$(git -C "$PRIMARY_WORKTREE" rev-list --count "$br_tip" --not --remotes 2>/dev/null) || unpushed="?"
    if [ "$DRY_RUN" -eq 1 ]; then
        if ! checkpoint_reclaim "$wt" "$br pr=$PR_STATE" "$br_tip"; then
            SKIPPED=$((SKIPPED+1)); return 0
        fi
        echo "DRY clean-garden: would reclaim parked $br ($wt); branch kept, $unpushed unpushed commit(s)"
        PRUNED=$((PRUNED+1)); return 0
    fi
    tree_claim "$wt" "parked $br" || return 0
    if [ "$(git -C "$wt" symbolic-ref -q HEAD 2>/dev/null)" != "refs/heads/$br" ] \
        || [ "$(git -C "$PRIMARY_WORKTREE" rev-parse -q --verify "refs/heads/$br^{commit}" 2>/dev/null)" != "$br_tip" ] \
        || [ -n "$(git -C "$wt" status --porcelain 2>/dev/null)" ] \
        || ! superseded_ignored_ok "$wt"; then
        echo "WARN clean-garden: parked $br changed during prune — kept ($wt)" >&2
        note_stuck "$wt" "parked, and the worktree changed during the prune"
        SKIPPED=$((SKIPPED+1)); return 0
    fi
    if ! checkpoint_reclaim "$wt" "$br pr=$PR_STATE" "$br_tip"; then
        note_stuck "$wt" "parked, and its reclaim checkpoint could not be written"
        SKIPPED=$((SKIPPED+1)); return 0
    fi
    t3_read_open_prs "$wt"
    RESUME_HOLD_LOADED=0
    FRESH_LOCK_DOCS_LOADED=0
    FRESH_LOCK_DOCS_FAILED=0
    if worktree_held "$wt" 0 0 || branch_in_fresh_lock_doc "$br"; then
        keep_class "$wt" live
        echo "WARN clean-garden: parked $br gained a hold during prune (${WORKTREE_HOLD:-named by a live worker doc}) — kept ($wt)" >&2
        note_stuck "$wt" "parked, and a hold appeared during the prune"
        SKIPPED=$((SKIPPED+1)); return 0
    fi
    if [ "$(git -C "$PRIMARY_WORKTREE" rev-parse -q --verify "refs/heads/$br^{commit}" 2>/dev/null)" != "$br_tip" ] \
        || [ "$(git -C "$wt" symbolic-ref -q HEAD 2>/dev/null)" != "refs/heads/$br" ]; then
        echo "WARN clean-garden: parked $br moved during prune — kept ($wt)" >&2
        note_stuck "$wt" "parked, and its branch moved during the prune"
        SKIPPED=$((SKIPPED+1)); return 0
    fi
    if ! superseded_ignored_ok "$wt"; then
        echo "WARN clean-garden: parked $br changed during prune — kept ($wt)" >&2
        note_stuck "$wt" "parked, and the worktree changed during the prune"
        SKIPPED=$((SKIPPED+1)); return 0
    fi
    worktree_owners_forget
    if worktree_owner_keeps "$wt" || t3_keeps_unmerged "$wt" "$br_tip" now; then
        keep_by_rule "$wt" "parked $br"
        SKIPPED=$((SKIPPED+1)); return 0
    fi
    if ! superseded_ignored_ok "$wt"; then
        echo "WARN clean-garden: parked $br changed during prune — kept ($wt)" >&2
        note_stuck "$wt" "parked, and the worktree changed during the prune"
        SKIPPED=$((SKIPPED+1)); return 0
    fi
    if remove_unless_late "$wt"; then
        echo "OK clean-garden: reclaimed parked $br ($wt); branch $br kept ($unpushed unpushed commit(s))"
        PRUNED=$((PRUNED+1))
    elif [ -n "$WORKTREE_LATE" ]; then
        keep_late "$wt" "parked $br"
    elif worktree_intact "$PRIMARY_WORKTREE" "$wt"; then
        note_stuck "$wt" "parked, but git refused the worktree removal"
        echo "ERR clean-garden: failed to remove parked worktree $wt — git refused the removal; the worktree is still registered with its .git link present. Run with --verbose to investigate." >&2
        FAILED=$((FAILED+1))
    else
        note_stuck "$wt" "removal failed partway — the tree may be gutted"
        echo "ERR clean-garden: removal of parked worktree $wt FAILED PARTWAY — the tree may be GUTTED. Recover from the primary checkout: 1) git -C '$PRIMARY_WORKTREE' worktree prune  2) make sure '$wt' is empty or removed  3) git -C '$PRIMARY_WORKTREE' worktree add '$wt' '$br'" >&2
        FAILED=$((FAILED+1))
    fi
}

SUPERSEDED_MIN_AGE_SECS=$(num_or "${CLEAN_SUPERSEDED_MIN_AGE_SECS:-}" 86400)

wt_head_age_secs() {
    local wt="$1" gd f m newest=0 now
    gd=$(git -C "$wt" rev-parse --absolute-git-dir 2>/dev/null) || { echo 0; return 0; }
    for f in "$gd/HEAD" "$gd/logs/HEAD"; do
        m=$(stat -c %Y "$f" 2>/dev/null || stat -f %m "$f" 2>/dev/null) || continue
        case "$m" in ''|*[!0-9]*) continue ;; esac
        [ "$m" -le "$newest" ] || newest="$m"
    done
    now=$(date +%s)
    if [ "$newest" -eq 0 ] || [ "$now" -le "$newest" ]; then echo 0; else echo $((now - newest)); fi
}

superseded_ignored_ok() {
    case "$(stray_ignored_verdict "$1")" in
        clean|disposable) return 0 ;;
    esac
    return 1
}

superseded_still_unchanged() {
    local wt="$1" br="$2" br_tip="$3" st
    [ "$(git -C "$wt" symbolic-ref -q HEAD 2>/dev/null)" = "refs/heads/$br" ] || return 1
    [ "$(git -C "$PRIMARY_WORKTREE" rev-parse -q --verify "refs/heads/$br^{commit}" 2>/dev/null)" = "$br_tip" ] || return 1
    [ "$(wt_head_age_secs "$wt")" -ge "$SUPERSEDED_MIN_AGE_SECS" ] || return 1
    st=$(git -C "$wt" status --porcelain --untracked-files=all 2>/dev/null) || return 1
    [ -z "$st" ] || return 1
    superseded_ignored_ok "$wt" || return 1
    RESUME_HOLD_LOADED=0
    FRESH_LOCK_DOCS_LOADED=0
    FRESH_LOCK_DOCS_FAILED=0
    ! worktree_held "$wt" 0 0 || return 1
    ! branch_in_fresh_lock_doc "$br"
}

reclaim_superseded() {
    local wt="$1" br="$2" br_tip age
    [ "$HAVE_FORGE" -eq 1 ] && [ "$FORGE_KIND" = "github" ] && [ "$ORIGIN_PR_CACHE_OK" -eq 1 ] || return 1
    [ "$PR_STATE" = "none" ] || return 1
    br_tip=$(git -C "$PRIMARY_WORKTREE" rev-parse -q --verify "refs/heads/$br^{commit}" 2>/dev/null) || return 1
    [ "$(commits_not_on_main "$br_tip")" = "0" ] || return 1
    [ "$(git -C "$wt" symbolic-ref -q HEAD 2>/dev/null)" = "refs/heads/$br" ] || return 1
    age=$(wt_head_age_secs "$wt")
    if [ "$age" -lt "$SUPERSEDED_MIN_AGE_SECS" ]; then
        log "  keep superseded $br (younger than ${SUPERSEDED_MIN_AGE_SECS}s): $wt"
        return 1
    fi
    if worktree_held "$wt" 0 0; then
        keep_class "$wt" live
        log "  keep superseded $br (${WORKTREE_HOLD}): $wt"
        return 1
    fi
    if branch_in_fresh_lock_doc "$br"; then
        keep_class "$wt" live
        log "  keep superseded $br (named by a live worker doc): $wt"
        return 1
    fi
    [ "$(classify_worktree "$wt")" = "clean" ] || return 1
    [ -z "$(git -C "$wt" status --porcelain --untracked-files=all 2>/dev/null)" ] || return 1
    superseded_ignored_ok "$wt" || { log "  keep superseded $br (ignored files that may be user data): $wt"; return 1; }
    if worktree_owner_keeps "$wt"; then
        keep_by_rule "$wt" "superseded $br"
        return 1
    fi
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "DRY clean-garden: would prune $br ($wt), superseded: tip already on main"
        PRUNED=$((PRUNED+1)); return 0
    fi
    tree_claim "$wt" "superseded $br" || return 0
    if ! superseded_still_unchanged "$wt" "$br" "$br_tip"; then
        echo "WARN clean-garden: superseded $br changed during prune — kept ($wt)" >&2
        note_stuck "$wt" "superseded, and the worktree changed during the prune"
        SKIPPED=$((SKIPPED+1)); return 0
    fi
    worktree_owners_forget
    if worktree_owner_keeps "$wt"; then
        keep_by_rule "$wt" "superseded $br"
        SKIPPED=$((SKIPPED+1)); return 0
    fi
    if ! superseded_ignored_ok "$wt"; then
        echo "WARN clean-garden: superseded $br changed during prune — kept ($wt)" >&2
        note_stuck "$wt" "superseded, and the worktree changed during the prune"
        SKIPPED=$((SKIPPED+1)); return 0
    fi
    if remove_unless_late "$wt"; then
        if git -C "$PRIMARY_WORKTREE" branch -d "$br" >/dev/null 2>&1; then
            echo "OK clean-garden: pruned superseded $br ($wt)"
            PRUNED=$((PRUNED+1))
        else
            echo "WARN clean-garden: superseded worktree removed but git branch -d refused $br (its tip is on main, nothing is lost) — counted as partial" >&2
            note_stuck "$br" "worktree removed but the branch delete failed"
            PARTIAL=$((PARTIAL+1))
        fi
    elif [ -n "$WORKTREE_LATE" ]; then
        keep_late "$wt" "superseded $br"
    elif worktree_intact "$PRIMARY_WORKTREE" "$wt"; then
        note_stuck "$wt" "superseded, but git refused the worktree removal"
        echo "ERR clean-garden: failed to remove superseded worktree $wt — git refused the removal; the worktree is still registered with its .git link present. Run with --verbose to investigate." >&2
        FAILED=$((FAILED+1))
    else
        note_stuck "$wt" "removal failed partway — the tree may be gutted"
        echo "ERR clean-garden: removal of superseded worktree $wt FAILED PARTWAY — the tree may be GUTTED. Recover from the primary checkout: 1) git -C '$PRIMARY_WORKTREE' worktree prune  2) make sure '$wt' is empty or removed  3) git -C '$PRIMARY_WORKTREE' worktree add '$wt' '$br'" >&2
        FAILED=$((FAILED+1))
    fi
    return 0
}

orphans_report() {
    local i wt br tip wt_norm label dirty live=0 alarms=0 ceiling alarm
    alarm=$(bash "$SCRIPT_DIR/lib/worktree-ceiling.sh" alarm)
    read_room
    if [ "$ROOM_OK" -eq 1 ]; then
        live="$ROOM_LIVE"
        ceiling="$ROOM_CEILING"
    else
        echo "SWEEP-ERROR (orphans) the worktree room could not be read — CEILING not checked"
        live=0
        ceiling=0
        alarms=1
    fi
    if [ "$HAVE_FORGE" -eq 0 ] || [ "$FORGE_KIND" != "github" ] || [ "$ORIGIN_PR_CACHE_OK" -eq 0 ]; then
        echo "SWEEP-ERROR (orphans) the open-PR list is unavailable — branch worktrees not checked"
        alarms=1
    fi
    for i in "${!WT_PATHS[@]}"; do
        wt="${WT_PATHS[$i]}"; br="${WT_BRANCHES[$i]}"; tip="${WT_HEADS[$i]}"
        wt_norm=$(cd "$wt" 2>/dev/null && pwd || echo "$wt")
        [ "$wt_norm" != "$PRIMARY_WORKTREE" ] || continue
        if [ -n "$br" ]; then
            [ "$ORIGIN_PR_CACHE_OK" -eq 1 ] || continue
            resolve_pr_state origin "$br" "$tip"
            [ "$PR_STATE" != "open" ] || continue
            label="$br"
        else
            label="detached:${tip:0:12}"
        fi
        if worktree_held "$wt" "${WT_LOCKED[$i]}" 1; then continue; fi
        scan_worktree_counts "$wt"
        dirty="?"
        [ "$WT_SCAN_OK" -eq 0 ] || dirty=$((WT_DIRTY_COUNT + WT_UNTRACKED_COUNT))
        printf 'ORPHAN %s branch=%s dirty=%s ahead=%s idle=%s\n' "$wt" "$label" "$dirty" \
            "$(commits_not_on_main "$tip")" "$(fmt_age "$(wt_idle_secs "$wt")")"
        alarms=1
    done
    if [ "$live" -ge "$alarm" ]; then
        printf 'CEILING %s/%s worktrees (alarm at %s)\n' "$live" "$ceiling" "$alarm"
        alarms=1
    fi
    [ "$alarms" -eq 0 ]
}

if [ "$ORPHANS" -eq 1 ]; then
    if orphans_report; then exit 0; else exit 1; fi
fi

CALLER_CWD=$(pwd -P)
ANCESTOR_CWDS=()
load_ancestor_cwds() {
    local pid=$$ dir
    ANCESTOR_CWDS=()
    [ -d /proc/self ] || return 0
    while [ -n "$pid" ] && [ "$pid" -gt 1 ] 2>/dev/null; do
        dir=$(readlink "/proc/$pid/cwd" 2>/dev/null) || dir=""
        ANCESTOR_CWDS+=("$dir")
        pid=$(awk '{ sub(/^.*\) /, ""); print $2 }' "/proc/$pid/stat" 2>/dev/null) || pid=""
    done
}
caller_inside() {
    local dir
    for dir in "$CALLER_CWD" ${ANCESTOR_CWDS[@]+"${ANCESTOR_CWDS[@]}"}; do
        case "$dir/" in "$1"/*) return 0 ;; esac
    done
    return 1
}
WT_AHEAD=()
WT_AHEAD_PR=()
look_ahead() {
    local i why state t3_folders
    [ -z "$ONLY_TARGET" ] && [ "$VERBOSE" -eq 0 ] && [ "$INCLUDE_LANDED" -eq 0 ] || return 0
    [ "$HAVE_FORGE" -eq 1 ] && [ "$FORGE_KIND" = "github" ] && [ "$ORIGIN_PR_CACHE_OK" -eq 1 ] || return 0
    t3_folders=("${HOME:-}/.t3/worktrees")
    [ -z "${T3CODE_HOME:-}" ] || t3_folders+=("${T3CODE_HOME%/}/worktrees")
    while IFS=$'\t' read -r i why state; do
        WT_AHEAD[i]="$why"
        WT_AHEAD_PR[i]="$state"
    done < <({
        printf '%s\n.\n' "$ORIGIN_PR_CACHE"
        for i in "${!WT_PATHS[@]}"; do
            printf '%s\t%s\t%s\t%s\t%s\n' "$i" "${WT_PATHS[$i]}" "${WT_BRANCHES[$i]}" "${WT_HEADS[$i]}" "${WT_LOCKED[$i]}"
        done
    } | python3 -I "$SCRIPT_DIR/lib/worktree-lookahead.py" "$PRIMARY_WORKTREE" "$ORIGIN_NWO" "$MAIN_REF" "$ORPHAN_SECS" "$SUPERSEDED_MIN_AGE_SECS" \
        "$MERGED_IDLE_HOURS" "$SCRATCH_ROOT" "${t3_folders[@]}")
}
kept_ahead() {
    local wt="$1" br="$2"
    case "$3" in
        outside) keep_class "$wt" outside ;;
        quiet) [ "$4" = open ] || keep_class "$wt" live ;;
        t3)
            [ "$4" = open ] || keep_class "$wt" live
            echo "KEEP clean-garden: $br ($wt): T3 worktree, PR is $4 / not merged at this head"
            SKIPPED=$((SKIPPED+1)) ;;
        fresh)
            keep_class "$wt" live
            echo "KEEP clean-garden: $br ($wt): merged, but it had git activity within $MERGED_IDLE_HOURS hours" >&2
            SKIPPED=$((SKIPPED+1)) ;;
        *) return 1 ;;
    esac
}
PRUNED=0
PARTIAL=0
SKIPPED=0
FAILED=0
T3_KEPT=0
T3_KEPT_PATHS=$'\n'
ONLY_MATCHED=0
if [ -n "$ONLY_TARGET" ]; then
    only_norm=$(cd "$ONLY_TARGET" 2>/dev/null && pwd || echo "$ONLY_TARGET")
    only_hits=0
    for i in "${!WT_PATHS[@]}"; do
        wt_norm=$(cd "${WT_PATHS[$i]}" 2>/dev/null && pwd || echo "${WT_PATHS[$i]}")
        if [ "$wt_norm" = "$only_norm" ] || [ "${WT_BRANCHES[$i]}" = "$ONLY_TARGET" ]; then
            only_hits=$((only_hits+1))
            if [ -n "$PR_CACHE_SCOPE_BRANCH" ] && [ "${WT_BRANCHES[$i]}" != "$PR_CACHE_SCOPE_BRANCH" ]; then
                pr_cache_refuse "scope branch $PR_CACHE_SCOPE_BRANCH does not cover $ONLY_TARGET"
            fi
        fi
    done
    if [ "$only_hits" -gt 1 ]; then
        echo "ERR clean-garden: --only $ONLY_TARGET matches $only_hits worktrees (by path or branch) — nothing pruned; pass the full worktree path" >&2
        exit 1
    fi
fi
if [ "$NO_PRUNE" -eq 0 ]; then
if [ "$ACCOUNTING_ONLY" -eq 0 ]; then
    log "clean-garden: prune phase — scanning ${#WT_PATHS[@]} worktrees"
    load_ancestor_cwds
    look_ahead
    for i in "${!WT_PATHS[@]}"; do
        wt="${WT_PATHS[$i]}"
        br="${WT_BRANCHES[$i]}"
        locked="${WT_LOCKED[$i]}"
        tree_release

        if [ -n "$VISITED_KEYS" ] && budget_spent; then
            break
        fi
        if [ -n "$MAX_REMOVALS" ] && [ $((PRUNED + PARTIAL)) -ge "$MAX_REMOVALS" ]; then
            echo "clean-garden: --max $MAX_REMOVALS removals reached — the rest wait for the next run"
            BUDGET_STOPPED=1
            break
        fi
        [ -n "$ONLY_TARGET" ] || [ "$wt" = "$PRIMARY_WORKTREE" ] || VISITED_KEYS="${VISITED_KEYS}${wt}"$'\n'"${br}"$'\n'
        if [ -n "${WT_AHEAD[$i]:-}" ] && ! caller_inside "$wt"; then
            kept_ahead "$wt" "$br" "${WT_AHEAD[$i]}" "${WT_AHEAD_PR[$i]}" && continue
        fi
        [ -z "$PAUSE_SECS" ] || [ "$wt" = "$PRIMARY_WORKTREE" ] || sleep "$PAUSE_SECS"

        wt_norm=$(cd "$wt" 2>/dev/null && pwd || echo "$wt")
        if [ -n "$ONLY_TARGET" ]; then
            only_norm=$(cd "$ONLY_TARGET" 2>/dev/null && pwd || echo "$ONLY_TARGET")
            if [ "$wt_norm" != "$only_norm" ] && [ "$br" != "$ONLY_TARGET" ]; then
                continue
            fi
            ONLY_MATCHED=1
            ONLY_WT_KEY="$wt"; ONLY_BR_KEY="$br"
        fi
        if [ "$wt_norm" = "$PRIMARY_WORKTREE" ]; then
            log "  skip primary: $wt"
            continue
        fi
        load_ancestor_cwds
        if caller_inside "$wt_norm"; then
            keep_class "$wt" live
            echo "KEEP clean-garden: ${br:-detached} ($wt): the caller's own working directory, or one of its parent processes, is inside it"
            SKIPPED=$((SKIPPED+1))
            continue
        fi
        REVIEW_PACKET_IGNORED=0
        if [ -z "$br" ]; then
            if [ -z "$ONLY_TARGET" ] && ! counted_tree "$wt" && ! t3_tree "$wt" && ! scratch_ready "$wt" "" "${WT_HEADS[$i]}"; then
                keep_class "$wt" outside
                log "  keep detached (outside .claude/worktrees): $wt"
                continue
            fi
            reclaim_detached "$wt" "${WT_HEADS[$i]}" "$locked"
            continue
        fi
        unlock_pending=0
        if [ "$locked" -eq 1 ]; then
            if is_branch_mergeable_for_prune "$br" && tier_a_proven && lock_reason_stale "${WT_LOCK_REASONS[$i]}"; then
                unlock_pending=1
            else
                keep_class "$wt" live
                echo "WARN clean-garden: $br is locked — skipped ($wt); unlock with: git worktree unlock $wt" >&2
                SKIPPED=$((SKIPPED+1))
                if is_branch_mergeable_for_prune "$br"; then note_stuck "$wt" "merged, but the worktree is locked"; fi
                continue
            fi
        fi

        late_mark
        br_tip=$(git -C "$PRIMARY_WORKTREE" rev-parse -q --verify "refs/heads/$br^{commit}" 2>/dev/null || true)
        tier_b=0
        mergeable=1
        if ! is_branch_mergeable_for_prune "$br"; then
            mergeable=0
            if [ "$INCLUDE_LANDED" -eq 1 ] && [ "$locked" -eq 0 ] && [ -n "$br_tip" ] \
                && [ "$FORGE_KIND" = "github" ] && [ "$ORIGIN_PR_CACHE_OK" -eq 1 ] \
                && case "$PR_STATE" in none|closed|merged) true ;; *) false ;; esac \
                && landed_enough "$br_tip"; then
                tier_b=1
            fi
        fi
        if [ "$tier_b" -eq 0 ] && [ "$mergeable" -eq 0 ]; then
            log "  keep (PR not merged): $br @ $wt"
            if t3_tree "$wt"; then
                pruned_before=$PRUNED
                reclaim_parked "$wt" "$br" "$locked"
                [ "$PRUNED" -eq "$pruned_before" ] || continue
                echo "KEEP clean-garden: $br ($wt): T3 worktree, PR is ${PR_STATE:-unknown} / not merged at this head"
                SKIPPED=$((SKIPPED+1))
                continue
            fi
            if [ -z "$ONLY_TARGET" ] && ! counted_tree "$wt"; then
                keep_class "$wt" outside
                ! scratch_ready "$wt" "$br" "$br_tip" || reclaim_parked "$wt" "$br" "$locked"
                continue
            fi
            reclaim_superseded "$wt" "$br" || reclaim_parked "$wt" "$br" "$locked"
            continue
        fi

        [ "$mergeable" -eq 0 ] || ! tier_a_proven || REVIEW_PACKET_IGNORED=1

        idle_secs=0
        [ -z "$MERGED_IDLE_HOURS" ] || idle_secs=$(wt_idle_secs "$wt")
        verdict=$(classify_worktree "$wt") || verdict="scanfail"
        case "$verdict" in
            scanfail)
                keep_class "$wt" dirty
                echo "WARN clean-garden: $br working-tree scan failed — skipped ($wt)" >&2
                note_stuck "$wt" "merged, but the working-tree scan failed"
                SKIPPED=$((SKIPPED+1)); continue ;;
            tracked)
                keep_class "$wt" dirty
                checkpoint_worktree "$wt" "$br" || true
                echo "WARN clean-garden: $br has uncommitted changes — skipped ($wt)" >&2
                note_stuck "$wt" "merged, but the worktree has uncommitted changes"
                SKIPPED=$((SKIPPED+1)); continue ;;
            "forgotten "*)
                keep_class "$wt" dirty
                checkpoint_worktree "$wt" "$br" || true
                echo "WARN clean-garden: $br has untracked files that are not known strays — skipped ($wt): ${verdict#forgotten }" >&2
                note_stuck "$wt" "merged, but the worktree has untracked files that are not known strays"
                SKIPPED=$((SKIPPED+1)); continue ;;
        esac
        strays=""
        case "$verdict" in "strays "*) strays="${verdict#strays }" ;; esac
        if [ "$tier_b" -eq 1 ] && { [ -n "$strays" ] || ! superseded_ignored_ok "$wt"; }; then
            keep_class "$wt" dirty
            echo "KEEP clean-garden: $br ($wt): landed, but it holds untracked or ignored files that a backup ref would not save" >&2
            SKIPPED=$((SKIPPED+1)); continue
        fi
        if [ "$tier_b" -eq 0 ] && t3_tree "$wt" && ! tier_a_proven; then
            keep_class "$wt" t3
            echo "KEEP clean-garden: $br ($wt): T3 worktree without an exact-head merged-PR proof" >&2
            SKIPPED=$((SKIPPED+1)); continue
        fi
        if worktree_keep_reason "$wt" || { [ "$tier_b" -eq 1 ] && t3_keeps_unmerged "$wt" "$br_tip"; }; then
            keep_by_rule "$wt" "$br"
            SKIPPED=$((SKIPPED+1)); continue
        fi
        if [ "$tier_b" -eq 1 ] && { [ "$(wt_idle_secs "$wt")" -lt "$ORPHAN_SECS" ] || resume_held "$wt" || branch_in_fresh_lock_doc "$br"; }; then
            keep_class "$wt" live
            echo "KEEP clean-garden: $br ($wt): landed, but it had git activity within WORKTREE_ORPHAN_HOURS or a RESUME brief or live worker doc names it" >&2
            SKIPPED=$((SKIPPED+1)); continue
        fi

        if [ -n "$MERGED_IDLE_HOURS" ] && [ "$tier_b" -eq 0 ] && [ "$idle_secs" -lt $((MERGED_IDLE_HOURS * 3600)) ]; then
            keep_class "$wt" live
            echo "KEEP clean-garden: $br ($wt): merged, but it had git activity within $MERGED_IDLE_HOURS hours" >&2
            SKIPPED=$((SKIPPED+1)); continue
        fi

        if worktree_fresh_locked "$wt"; then
            keep_class "$wt" live
            echo "WARN clean-garden: $br could not be safely removed ($WORKTREE_FRESH_LOCK_DETAIL) — skipped ($wt)" >&2
            [ "$DRY_RUN" -eq 1 ] || note_stuck "$wt" "merged, but its worker still holds a FRESH queue lock"
            SKIPPED=$((SKIPPED+1))
            continue
        fi

        if worktree_in_use "$wt"; then
            keep_class "$wt" live
            echo "WARN clean-garden: $br could not be safely removed (likely in use by a live process) — skipped ($wt); $WORKTREE_INUSE_DETAIL" >&2
            [ "$DRY_RUN" -eq 1 ] || note_stuck "$wt" "merged, but the worktree is in use by a live process"
            SKIPPED=$((SKIPPED+1))
            continue
        fi
        if t3_maybe_used "$wt"; then
            keep_class "$wt" t3
            echo "KEEP clean-garden: $br ($wt): T3 worktree, and a program may have a file open in it"
            SKIPPED=$((SKIPPED+1))
            continue
        fi

        if [ "$DRY_RUN" -eq 1 ]; then
            if [ "$WORKER_SESSION_SCRATCH_OK" -eq 0 ] && ! checkpoint_reclaim "$wt" "$br pr=$PR_STATE" "$br_tip"; then
                SKIPPED=$((SKIPPED+1))
                continue
            fi
            dry_note=""
            [ "$unlock_pending" -eq 0 ] || dry_note=" after unlocking it (merged PR at the exact head, no live process, no FRESH lock)"
            [ "$tier_b" -eq 0 ] || dry_note="$dry_note, first writing refs/himmel-prune-backup/$PRUNE_TS/$br (Tier B: >=95% of added lines already on main)"
            if [ -n "$strays" ]; then
                echo "DRY clean-garden: would prune $br ($wt)$dry_note, discarding untracked strays: $strays"
            else
                echo "DRY clean-garden: would prune $br ($wt)$dry_note"
            fi
            PRUNED=$((PRUNED+1))
            continue
        fi

        tree_claim "$wt" "$br" || continue

        remove_args=()
        if [ -n "$strays" ]; then
            verdict2=$(classify_worktree "$wt") || verdict2="scanfail"
            case "$verdict2" in
                "strays "*) ;;
                "clean") strays="" ;;
                *)
                    echo "WARN clean-garden: $br changed during prune ($verdict2) — skipped ($wt)" >&2
                    note_stuck "$wt" "merged, but the worktree changed during the prune ($verdict2)"
                    SKIPPED=$((SKIPPED+1)); continue ;;
            esac
            if [ -n "$strays" ]; then
                remove_args=(--force)
                echo "NOTE clean-garden: $br — pruning merged worktree, discarding untracked strays: $strays ($wt)" >&2
            fi
        fi

        [ "$tier_b" -eq 0 ] || t3_read_open_prs "$wt"
        if [ "$(git -C "$PRIMARY_WORKTREE" rev-parse -q --verify "refs/heads/$br^{commit}" 2>/dev/null)" != "$br_tip" ] \
            || [ "$(git -C "$wt" symbolic-ref -q HEAD 2>/dev/null)" != "refs/heads/$br" ]; then
            echo "WARN clean-garden: $br moved during prune — kept ($wt)" >&2
            note_stuck "$wt" "merged, but its branch moved during the prune"
            SKIPPED=$((SKIPPED+1)); continue
        fi

        if [ "$tier_b" -eq 1 ] && ! write_prune_backup "$br" "$br_tip"; then
            echo "WARN clean-garden: $br backup ref could not be written — kept ($wt)" >&2
            note_stuck "$wt" "landed, but its backup ref could not be written"
            SKIPPED=$((SKIPPED+1)); continue
        fi

        if [ "$WORKER_SESSION_SCRATCH_OK" -eq 0 ] && ! checkpoint_reclaim "$wt" "$br pr=$PR_STATE" "$br_tip"; then
            note_stuck "$wt" "unmerged, and its reclaim checkpoint could not be written"
            SKIPPED=$((SKIPPED+1)); continue
        fi

        FRESH_LOCK_DOCS_LOADED=0
        FRESH_LOCK_DOCS_FAILED=0
        if worktree_fresh_locked "$wt" || worktree_in_use "$wt" || t3_maybe_used "$wt"; then
            keep_class "$wt" live
            echo "WARN clean-garden: $br gained a hold during prune — kept ($wt)" >&2
            note_stuck "$wt" "a hold appeared during the prune"
            SKIPPED=$((SKIPPED+1)); continue
        fi
        if { [ "$tier_b" -eq 1 ] || t3_tree "$wt" || [ "$unlock_pending" -eq 1 ]; } && ! superseded_ignored_ok "$wt"; then
            keep_class "$wt" dirty
            echo "WARN clean-garden: $br gained ignored files that may be user data during prune — kept ($wt)" >&2
            note_stuck "$wt" "ignored files that may be user data appeared during the prune"
            SKIPPED=$((SKIPPED+1)); continue
        fi

        if [ "$WORKER_SESSION_SCRATCH_OK" -eq 0 ]; then
            if [ "$(git -C "$PRIMARY_WORKTREE" rev-parse -q --verify "refs/heads/$br^{commit}" 2>/dev/null)" != "$br_tip" ] \
                || [ "$(git -C "$wt" symbolic-ref -q HEAD 2>/dev/null)" != "refs/heads/$br" ]; then
                echo "WARN clean-garden: $br moved during prune — kept ($wt)" >&2
                note_stuck "$wt" "unmerged, and its branch moved during the prune"
                SKIPPED=$((SKIPPED+1)); continue
            fi
        fi

        if [ "$unlock_pending" -eq 1 ]; then
            if ! claim_stale_lock "$wt" "${WT_LOCK_REASONS[$i]}"; then
                keep_class "$wt" live
                echo "WARN clean-garden: $br lock changed during the prune — kept ($wt)" >&2
                note_stuck "$wt" "merged, but its lock changed during the prune"
                SKIPPED=$((SKIPPED+1)); continue
            fi
            echo "NOTE clean-garden: $br — released stale lock (merged PR at the exact head, no live process, no FRESH lock) ($wt)" >&2
        fi
        worktree_owners_forget
        if worktree_keep_reason "$wt" || { [ "$tier_b" -eq 1 ] && t3_keeps_unmerged "$wt" "$br_tip" now; }; then
            [ "$unlock_pending" -eq 0 ] || restore_lock \
                || echo "WARN clean-garden: $br could not be re-locked ($wt); lock it again by hand" >&2
            keep_by_rule "$wt" "$br"
            SKIPPED=$((SKIPPED+1)); continue
        fi
        if ! keep_review_packet "$wt" "$br" "$br_tip"; then
            [ "$unlock_pending" -eq 0 ] || restore_lock \
                || echo "WARN clean-garden: $br could not be re-locked ($wt); lock it again by hand" >&2
            keep_class "$wt" dirty
            echo "WARN clean-garden: the review packet of $br could not be copied away — kept ($wt)" >&2
            note_stuck "$wt" "merged, but its review-packet.md could not be copied away"
            SKIPPED=$((SKIPPED+1)); continue
        fi
        if remove_unless_late "$wt" ${remove_args[@]+"${remove_args[@]}"}; then
            if delete_branch_at "$br" "$br_tip"; then
                echo "OK clean-garden: pruned $br ($wt)"
                PRUNED=$((PRUNED+1))
            else
                echo "WARN clean-garden: worktree removed but branch delete failed for $br (still there if it gained a commit during the prune) — counted as partial" >&2
                note_stuck "$br" "worktree removed but the branch delete failed"
                PARTIAL=$((PARTIAL+1))
            fi
            cr_marker="${COMMON_DIR}/cr-pending/${br}"
            if [ -f "$cr_marker" ]; then
                rm -f "$cr_marker"
                log "  deleted cr-pending marker for $br"
            fi
        elif [ -n "$WORKTREE_LATE" ]; then
            [ "$unlock_pending" -eq 0 ] || restore_lock \
                || echo "WARN clean-garden: $br could not be re-locked ($wt); lock it again by hand" >&2
            keep_late "$wt" "$br"
        else
            if worktree_intact "$PRIMARY_WORKTREE" "$wt"; then
                [ "$unlock_pending" -eq 0 ] || restore_lock \
                    || echo "WARN clean-garden: $br could not be re-locked after a failed removal ($wt); lock it again by hand" >&2
                note_stuck "$wt" "merged, but git refused the worktree removal"
                echo "ERR clean-garden: failed to remove worktree $wt (re-dirtied? locked?) — git refused the removal; the worktree is still registered with its .git link present. Run with --verbose to investigate." >&2
            else
                note_stuck "$wt" "removal failed partway — the tree may be gutted"
                echo "ERR clean-garden: removal of worktree $wt FAILED PARTWAY — the tree may be GUTTED (its .git link and/or its 'git worktree list' entry is gone). Do NOT trust anything measured inside it: git commands there report an empty repo. Recover from the primary checkout, in order: 1) git -C '$PRIMARY_WORKTREE' worktree prune  2) make sure '$wt' is empty or removed -- 'git worktree add' refuses a non-empty destination, and remnants can survive exactly this partial-remove case  3) git -C '$PRIMARY_WORKTREE' worktree add '$wt' '$br'" >&2
            fi
            FAILED=$((FAILED+1))
        fi
    done
    REVIEW_PACKET_IGNORED=0
    tree_release
    WORKER_SESSION_SCRATCH_OK=1
    echo "clean-garden: prune summary — $PRUNED pruned, $PARTIAL partial, $SKIPPED skipped, $FAILED failed"
    echo "clean-garden: kept for T3 threads: $T3_KEPT; worktrees removed: $((PRUNED + PARTIAL))"
    dedupe_scratch=0
    dedupe_tmp="${TMPDIR:-}"
    [ ! -d "$dedupe_tmp" ] || dedupe_tmp=$(cd "$dedupe_tmp" && pwd -P) || dedupe_tmp="$TMPDIR"
    dedupe_tmp="${dedupe_tmp%/}"
    case "$PRIMARY_WORKTREE:$COMMON_DIR_ABS" in */himmel_tmp/*) dedupe_scratch=1 ;; esac
    if [ -n "$dedupe_tmp" ]; then
        case "$PRIMARY_WORKTREE" in "$dedupe_tmp"/*) dedupe_scratch=1 ;; esac
    fi
    if [ "$DRY_RUN" -eq 0 ] && [ -f "$SCRIPT_DIR/setup/dedupe-plugin-installs.sh" ] \
        && { [ -n "${HIMMEL_INSTALLED_PLUGINS_JSON:-}" ] || [ "$dedupe_scratch" -eq 0 ]; }; then
        bash "$SCRIPT_DIR/setup/dedupe-plugin-installs.sh" --prune-gone --apply >/dev/null 2>&1 || true
    fi
    [ ! -s "$WT_DETAIL_LOG" ] || echo "clean-garden: full file lists: $WT_DETAIL_LOG"

    if [ -n "$ONLY_TARGET" ]; then
        stuck_state_update || true
        if [ "$ONLY_MATCHED" -eq 0 ]; then
            echo "ERR clean-garden: --only $ONLY_TARGET is not a registered worktree (match by path or branch; see git worktree list)" >&2
            exit 1
        fi
        if [ "$PRUNED" -ne 1 ] || [ "$PARTIAL" -ne 0 ] || [ "$FAILED" -ne 0 ]; then
            if [ "$ONLY_ALLOW_UNMERGED" -eq 1 ]; then
                echo "ERR clean-garden: --only $ONLY_TARGET was not cleanly pruned — not a prune candidate, or the removal was partial (reason above; --only-allow-unmerged still needs an open-PR-free branch that is either clean-and-pushed to origin or has no commits beyond main, no uncommitted work, no live process inside)" >&2
            else
                echo "ERR clean-garden: --only $ONLY_TARGET was not cleanly pruned — not a prune candidate, or the removal was partial (reason above; a candidate needs a merged PR whose head is the branch tip, or no PR with its tip already on main for over CLEAN_SUPERSEDED_MIN_AGE_SECS; and no uncommitted work, no live process inside)" >&2
            fi
            exit 1
        fi
        exit 0
    fi

    STRAY_HOME="$PRIMARY_WORKTREE/.claude/worktrees"
    STRAY_QUARANTINE_DIR="$(cd "$COMMON_DIR" 2>/dev/null && pwd || printf '%s' "$COMMON_DIR")/stray-quarantine"
    if [ -d "$STRAY_HOME" ] && ! budget_spent; then
        STRAY_FOUND=0
        STRAY_SWEPT=0
        STRAY_FAILED=0
        STRAY_REFUSED=0
        STRAY_RECLAIMED_KIB=0
        while IFS= read -r -d '' stray_dir; do
            [ -n "$stray_dir" ] || continue
            budget_spent && break
            VISITED_KEYS="${VISITED_KEYS}${stray_dir}"$'\n'
            stray_norm=$(cd "$stray_dir" 2>/dev/null && pwd || echo "$stray_dir")
            if [ "$stray_norm" = "$PRIMARY_WORKTREE" ]; then
                log "  stray-sweep skip primary-looking path: $stray_dir"
                continue
            fi
            if registered_worktree_path "$stray_dir"; then
                log "  stray-sweep keep registered worktree: $stray_dir"
                continue
            fi
            if [ -n "$(find "$stray_dir" -mmin -1440 -print -quit 2>/dev/null)" ]; then
                log "  stray-sweep skip fresh husk: $stray_dir"
                continue
            fi

            STRAY_FOUND=$((STRAY_FOUND+1))

            if stray_git_marker=$(find "$stray_dir" -maxdepth 1 -name .git 2>/dev/null); then  # gnu-ok: -maxdepth is also POSIX-supported by BSD find
                if [ -z "$stray_git_marker" ]; then
                    verdict="nonworktree"
                else
                    verdict=$(classify_worktree "$stray_dir") || verdict="scanfail"
                fi
            else
                verdict="probefail"
            fi
            case "$verdict" in
                nonworktree)
                    log "  stray-sweep plain leftover directory (no .git): $stray_dir"
                    ;;
                tracked|"forgotten "*)
                    checkpoint_worktree "$stray_dir" "(husk) $(basename "$stray_dir")" || true
                    echo "WARN clean-garden: stray husk has uncommitted work ($verdict) — refusing to sweep $stray_dir" >&2
                    note_stuck "$stray_dir" "stray husk refused: it has uncommitted work"
                    STRAY_REFUSED=$((STRAY_REFUSED+1))
                    continue
                    ;;
                probefail)
                    echo "WARN clean-garden: stray husk's .git presence check could not be completed (unknown whether it is a worktree) — refusing to sweep $stray_dir (inspect by hand, then rm -rf it yourself once satisfied)" >&2
                    note_stuck "$stray_dir" "stray husk refused: its .git presence check failed"
                    STRAY_REFUSED=$((STRAY_REFUSED+1))
                    continue
                    ;;
                scanfail)
                    echo "WARN clean-garden: stray husk looks like a broken/orphaned worktree whose contents git could not inspect — refusing to sweep $stray_dir (inspect by hand, then rm -rf it yourself once satisfied)" >&2
                    note_stuck "$stray_dir" "stray husk refused: git could not inspect its contents"
                    STRAY_REFUSED=$((STRAY_REFUSED+1))
                    continue
                    ;;
                clean|"strays "*)
                    : ;;
                *)
                    echo "WARN clean-garden: stray husk got an unrecognized classify verdict ('$verdict') — refusing to sweep $stray_dir (fail-closed; teach this case statement the new verdict)" >&2
                    note_stuck "$stray_dir" "stray husk refused: unrecognized classify verdict ($verdict)"
                    STRAY_REFUSED=$((STRAY_REFUSED+1))
                    continue
                    ;;
            esac
            if [ -n "$stray_git_marker" ]; then
                ignored_verdict=$(stray_ignored_verdict "$stray_dir") || ignored_verdict="scanfail"
                case "$ignored_verdict" in
                    clean|disposable) : ;;
                    scanfail)
                        echo "WARN clean-garden: stray husk's ignored-content scan could not be completed — refusing to sweep $stray_dir (inspect by hand, then rm -rf it yourself once satisfied)" >&2
                        note_stuck "$stray_dir" "stray husk refused: ignored-content scan failed"
                        STRAY_REFUSED=$((STRAY_REFUSED+1))
                        continue
                        ;;
                    "user-data "*)
                        checkpoint_worktree "$stray_dir" "(husk) $(basename "$stray_dir")" || true
                        echo "WARN clean-garden: stray husk has ignored user data (${ignored_verdict#user-data }) — refusing to sweep $stray_dir" >&2
                        note_stuck "$stray_dir" "stray husk refused: ignored user data present"
                        STRAY_REFUSED=$((STRAY_REFUSED+1))
                        continue
                        ;;
                esac
            fi

            stray_kib=$(du -sk "$stray_dir" 2>/dev/null | awk 'NR==1{ print $1 }') || stray_kib=0
            stray_kib=${stray_kib:-0}

            if [ "$DRY_RUN" -eq 1 ]; then
                echo "DRY clean-garden: would sweep stray husk $stray_dir"
                STRAY_SWEPT=$((STRAY_SWEPT+1))
                STRAY_RECLAIMED_KIB=$((STRAY_RECLAIMED_KIB+stray_kib))
                continue
            fi
            if ! mkdir -p "$STRAY_QUARANTINE_DIR" 2>/dev/null; then
                echo "WARN clean-garden: could not create quarantine dir $STRAY_QUARANTINE_DIR — refusing to sweep $stray_dir" >&2
                note_stuck "$stray_dir" "stray husk refused: quarantine dir unavailable"
                STRAY_REFUSED=$((STRAY_REFUSED+1))
                continue
            fi
            stray_q_dest="$STRAY_QUARANTINE_DIR/$(basename "$stray_dir").$(date +%s).$$"
            if mv "$stray_dir" "$stray_q_dest" 2>/dev/null; then
                if ! date +%s > "$stray_q_dest.himmel-quarantined-at" 2>/dev/null; then
                    echo "WARN clean-garden: failed to write quarantine timestamp for $stray_q_dest — it may not be reaped automatically (if the sidecar is absent it never will be; inspect by hand, then add the sidecar or rm -rf it yourself once satisfied)" >&2
                fi
                echo "clean-garden: quarantined stray husk $stray_dir -> $stray_q_dest (restore: mv '$stray_q_dest' '$stray_dir')"
                log "  quarantined stray husk: $stray_dir -> $stray_q_dest"
                STRAY_SWEPT=$((STRAY_SWEPT+1))
                STRAY_RECLAIMED_KIB=$((STRAY_RECLAIMED_KIB+stray_kib))
            else
                echo "WARN clean-garden: failed to quarantine stray husk $stray_dir" >&2
                note_stuck "$stray_dir" "stray husk sweep failed (quarantine move did not complete)"
                STRAY_FAILED=$((STRAY_FAILED+1))
            fi
        done < <(find "$STRAY_HOME" -mindepth 1 -maxdepth 1 -type d -print0 2>/dev/null)
        if [ "$STRAY_FOUND" -gt 0 ]; then
            STRAY_SIZE=$(human_kib "$STRAY_RECLAIMED_KIB")
            echo "clean-garden: stray-sweep — $STRAY_SWEPT swept, $STRAY_FAILED failed, $STRAY_REFUSED refused ($STRAY_SIZE reclaimed)"
        fi
    fi

    if [ -d "$STRAY_QUARANTINE_DIR" ] && ! budget_spent; then
        QUAR_REAPED=0
        while IFS= read -r -d '' quar_dir; do
            [ -n "$quar_dir" ] || continue
            budget_spent && break
            VISITED_KEYS="${VISITED_KEYS}${quar_dir}"$'\n'
            quar_sidecar="$quar_dir.himmel-quarantined-at"
            if [ ! -f "$quar_sidecar" ]; then
                continue
            fi
            if quar_age_out=$(find "$quar_sidecar" -mmin -1440 -print 2>/dev/null); then
                if [ -n "$quar_age_out" ]; then
                    continue
                fi
            else
                continue
            fi
            if quar_git_marker=$(find "$quar_dir" -maxdepth 1 -name .git 2>/dev/null); then  # gnu-ok: -maxdepth is also POSIX-supported by BSD find
                if [ -n "$quar_git_marker" ]; then
                    quar_verdict=$(classify_worktree "$quar_dir") || quar_verdict="scanfail"
                    case "$quar_verdict" in
                        clean|"strays "*)
                            quar_ig=$(stray_ignored_verdict "$quar_dir") || quar_ig="scanfail"
                            case "$quar_ig" in
                                clean|disposable) : ;;
                                *) continue ;;
                            esac
                            ;;
                        *) continue ;;
                    esac
                else
                    quar_nongit=$(nongit_husk_reap_verdict "$quar_dir") || quar_nongit="scanfail"
                    case "$quar_nongit" in
                        disposable) : ;;
                        scanfail)
                            echo "WARN clean-garden: quarantined no-.git husk's content scan could not be completed — refusing to reap, keeping in quarantine $quar_dir (inspect by hand, then rm -rf it yourself once satisfied)" >&2
                            note_stuck "$quar_dir" "quarantined no-.git husk refused: content scan failed"
                            continue
                            ;;
                        "user-data "*)
                            echo "WARN clean-garden: quarantined no-.git husk has content that is not a known disposable class (${quar_nongit#user-data }) — refusing to reap, keeping in quarantine $quar_dir" >&2
                            note_stuck "$quar_dir" "quarantined no-.git husk refused: real content present"
                            continue
                            ;;
                    esac
                fi
            else
                continue
            fi
            if quar_newer_out=$(find "$quar_dir" -newer "$quar_sidecar" -print 2>/dev/null); then
                if [ -n "$quar_newer_out" ]; then
                    continue
                fi
            else
                continue
            fi
            if [ "$DRY_RUN" -eq 1 ]; then
                echo "DRY clean-garden: would delete quarantined stray husk $quar_dir"
                continue
            fi
            if rm -rf "$quar_dir" 2>/dev/null; then
                rm -f "$quar_sidecar" 2>/dev/null || true
                log "  reaped quarantined stray husk: $quar_dir"
                QUAR_REAPED=$((QUAR_REAPED+1))
            else
                echo "WARN clean-garden: failed to delete quarantined stray husk $quar_dir" >&2
            fi
        done < <(find "$STRAY_QUARANTINE_DIR" -mindepth 1 -maxdepth 1 -type d -print0 2>/dev/null)
        if [ "$QUAR_REAPED" -gt 0 ]; then
            echo "clean-garden: stray-quarantine — $QUAR_REAPED reaped"
        fi
    fi

    stuck_state_update || true

    CR_DIR="${COMMON_DIR}/cr-pending"
    if [ -d "$CR_DIR" ]; then
        CR_SWEPT=0
        CR_KEPT=0
        CR_NOTED=0
        while IFS= read -r marker_file; do
            marker_branch="${marker_file#"${CR_DIR}"/}"
            if git -C "$PRIMARY_WORKTREE" rev-parse --verify --quiet \
                    "refs/heads/${marker_branch}" >/dev/null 2>&1; then
                log "  cr-pending keep (branch exists): $marker_branch"
                CR_KEPT=$((CR_KEPT+1))
                continue
            fi
            if [ "$HAVE_FORGE" -eq 1 ]; then
                open_pr=""
                if ! open_pr=$(forge_in_primary forge_pr_find_open "$marker_branch" 2>/dev/null); then
                    echo "WARN clean-garden: forge query failed for $marker_branch — keeping marker (PR state unknown)" >&2
                    CR_NOTED=$((CR_NOTED+1))
                    continue
                fi
                if [ -n "$open_pr" ]; then
                    echo "NOTE clean-garden: cr-pending marker kept for $marker_branch (open PR exists — review still needed)" >&2
                    CR_NOTED=$((CR_NOTED+1))
                    continue
                fi
            fi
            if [ "$DRY_RUN" -eq 1 ]; then
                echo "DRY clean-garden: would sweep stale cr-pending marker for $marker_branch"
                CR_SWEPT=$((CR_SWEPT+1))
            else
                rm -f "$marker_file"
                log "  swept stale cr-pending marker: $marker_branch"
                CR_SWEPT=$((CR_SWEPT+1))
            fi
        done < <(find "$CR_DIR" -type f 2>/dev/null | sort)
        echo "clean-garden: cr-pending sweep — $CR_SWEPT swept, $CR_KEPT kept (branch exists), $CR_NOTED kept (open PR)"
    fi
fi

if [ "$NO_ACCOUNTING" -eq 0 ]; then
    echo "clean-garden: full accounting — kept worktrees"
    report_kept_worktrees
    print_classes_line
    if [ "$REPORT" -eq 1 ]; then
        echo "clean-garden: full accounting — remote orphans"
        report_remote_orphans origin
        echo "clean-garden: accounting summary — $LOCAL_KEPT kept worktrees; remote branches: $REMOTE_MERGED_CLEAN MERGED-CLEAN, $REMOTE_TIP_DIFFERS TIP-DIFFERS, $REMOTE_CLOSED_UNMERGED CLOSED-UNMERGED, $REMOTE_NO_PR NO-PR"
        ACCOUNTING_UNKNOWN=$((LOCAL_UNKNOWN + REMOTE_UNKNOWN))
        if [ "$ACCOUNTING_UNKNOWN" -gt 0 ] || [ "$REMOTE_TIP_DIFFERS" -gt 0 ] || [ "$REMOTE_NO_PR" -gt 0 ]; then
            echo "ALERT clean-garden: attention required — $ACCOUNTING_UNKNOWN UNKNOWN, $REMOTE_TIP_DIFFERS TIP-DIFFERS, $REMOTE_NO_PR NO-PR (the last two count remote branches, not worktrees)"
        fi
    else
        echo "clean-garden: remote-orphan accounting skipped (pass --report for the full dump)"
        if [ "$LOCAL_UNKNOWN" -gt 0 ]; then
            echo "ALERT clean-garden: attention required — $LOCAL_UNKNOWN UNKNOWN kept worktrees"
        fi
    fi

    report_unlanded_work() {
        local script="$PRIMARY_WORKTREE/scripts/unlanded-work.sh"
        [ -f "$script" ] || return 0
        echo "clean-garden: full accounting — unlanded local work (never a PR)"
        local stderr_tmp; stderr_tmp="$(mktemp)" || exit 1
        local tsv; tsv="$(cd "$PRIMARY_WORKTREE" && bash "$script" --tsv 2>"$stderr_tmp")"
        local scan_stderr; scan_stderr="$(cat "$stderr_tmp" 2>/dev/null)"; rm -f "$stderr_tmp"
        if [ -z "$tsv" ] && [ -n "$scan_stderr" ]; then
            echo "  scan unavailable: $(printf '%s' "$scan_stderr" | head -1)"
            return 0
        fi
        local n_landed n_stale n_unlanded
        n_landed="$(printf '%s\n' "$tsv" | awk -F'\t' '$1=="LANDED-ELSEWHERE"' | grep -c . || true)"
        n_stale="$(printf '%s\n' "$tsv" | awk -F'\t' '$1=="STALE"' | grep -c . || true)"
        n_unlanded="$(printf '%s\n' "$tsv" | awk -F'\t' '$1=="UNLANDED-LIVE"' | grep -c . || true)"
        echo "  LANDED-ELSEWHERE=${n_landed:-0} (safe to drop)  STALE=${n_stale:-0} (review before dropping)  UNLANDED-LIVE=${n_unlanded:-0} (never opened as a PR)"
        if [ "${n_landed:-0}" -gt 0 ]; then
            local drop_cmds drop_log=""
            drop_cmds="$(printf '%s\n' "$tsv" | awk -F'\t' '$1=="LANDED-ELSEWHERE"' | while IFS="$(printf '\t')" read -r _ branch _ _ _ _ wt; do
                [ -n "$branch" ] || continue
                if [ -n "$wt" ]; then
                    printf 'git -C %q status --short --ignored --untracked-files=all\n' "$wt"
                    printf '# Save any files you need. Run cleanup from the parent checkout. Stop on failure.\n'
                    printf '# Refused because the branch was never pushed? Push it, then run cleanup again.\n'
                    printf '# bash scripts/clean.sh --only %q --only-allow-unmerged\n' "$wt"
                else
                    printf 'git branch -D %q\n' "$branch"
                fi
            done)"
            if [ "$(wt_detail_sink)" != /dev/null ]; then
                drop_log="${WT_DETAIL_LOG%.log}-drop-commands.sh"
                printf '%s\n' "$drop_cmds" >"$drop_log" 2>/dev/null || drop_log=""
            fi
            echo "  LANDED-ELSEWHERE drop commands ($n_landed branches, first $STRAY_LIST_HEAD below${drop_log:+; full list: $drop_log}):"
            printf '%s\n' "$drop_cmds" | awk -v n="$STRAY_LIST_HEAD" 'done { next } { print "    " $0 } /^(git branch|# bash scripts\/clean\.sh )/ { if (++c >= n) done = 1 }'
        fi
        if [ "${n_stale:-0}" -gt 0 ]; then
            echo "  STALE: no ready-to-run destructive command here on purpose — a STALE branch may carry never-landed work that merely no longer applies against main; review by hand (bash scripts/unlanded-work.sh --class STALE)."
        fi
    }
    report_unlanded_work
fi
fi

CHECKPOINT_TTL_DAYS="${CHECKPOINT_TTL_DAYS:-14}"
case "$CHECKPOINT_TTL_DAYS" in
    ''|*[!0-9]*)
        echo "WARN clean-garden: CHECKPOINT_TTL_DAYS=\"$CHECKPOINT_TTL_DAYS\" is not a non-negative decimal — using 14" >&2
        CHECKPOINT_TTL_DAYS=14
        ;;
esac
prune_checkpoint_refs() {
    local cutoff now ref ts oid pruned=0 kept=0
    now=$(date +%s)
    cutoff=$(( now - 10#$CHECKPOINT_TTL_DAYS * 86400 ))
    while IFS="$(printf '\t')" read -r ref ts oid; do
        if [ -z "$ref" ] || [ -z "$ts" ] || [ -z "$oid" ]; then continue; fi
        if [ "$ts" -ge "$cutoff" ]; then
            kept=$((kept + 1)); continue
        fi
        if [ "$DRY_RUN" -eq 1 ]; then
            echo "DRY clean-garden: would delete $ref (checkpoint older than ${CHECKPOINT_TTL_DAYS}d)"
            pruned=$((pruned + 1))
        elif git -C "$PRIMARY_WORKTREE" update-ref -d "$ref" "$oid" 2>/dev/null; then
            [ "$VERBOSE" -eq 1 ] && echo "clean-garden: deleted $ref (older than ${CHECKPOINT_TTL_DAYS}d)"
            pruned=$((pruned + 1))
        else
            echo "WARN clean-garden: could not delete stale checkpoint $ref (moved or failed — left in place)" >&2
        fi
    done < <(git -C "$PRIMARY_WORKTREE" for-each-ref \
                --format="%(refname)$(printf '\t')%(committerdate:unix)$(printf '\t')%(objectname)" \
                refs/checkpoints/ 2>/dev/null)
    if [ "$pruned" -gt 0 ] || [ "$kept" -gt 0 ]; then
        echo "clean-garden: checkpoints — $pruned pruned (>${CHECKPOINT_TTL_DAYS}d), $kept kept"
    fi
}

if [ "$NO_PRUNE" -eq 0 ] && [ "$ACCOUNTING_ONLY" -eq 0 ]; then
    prune_checkpoint_refs
fi

if [ "$PRUNE_ONLY" -eq 1 ] || [ -z "$BRANCH" ]; then
    exit 0
fi

exec 8>&-

NW_ARGS=("$BRANCH")
[ "$SUBCMD" = "resume" ] && NW_ARGS+=("--resume")
[ "$RESUME_CHECK" -eq 1 ] && NW_ARGS+=("--check")
[ "$NO_INSTALL" -eq 1 ] && NW_ARGS+=("--no-install")
[ "$NO_FETCH" -eq 1 ] && NW_ARGS+=("--no-fetch")
[ "$VERBOSE" -eq 1 ] && NW_ARGS+=("--verbose")

if [ "$DRY_RUN" -eq 1 ]; then
    echo "DRY clean-garden: would run scripts/_new-worktree.sh ${NW_ARGS[*]}"
    exit 0
fi

exec bash "$PRIMARY_WORKTREE/scripts/_new-worktree.sh" "${NW_ARGS[@]}"
