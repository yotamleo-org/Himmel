#!/usr/bin/env bash
# launch-guard-ok-file: folder checked by launch-guard-check.sh in headed-arm.sh
# scripts/handover/headed-arm.sh - launch a HEADED successor session (a konsole
# window with a real TTY) when a signal file appears OR a hard deadline passes,
# whichever comes first.
#
# WHY HEADED: a worker launched through `at` has no TTY, and such a
# session exits at the first idle cross-session message - five workers were lost
# that way on 2026-09-05. A headed window survives, and the operator can watch
# the context threshold.
#
# WHY THE env -u: claude exports CLAUDE_CODE_CHILD_SESSION=1 and
# CLAUDE_PID into every process it spawns, so a session launched from inside a
# claude tool call inherits a THROWAWAY-CHILD marker: transcript saving off,
# `scripts/context-fill.sh` blind (rc=4), no armed-resume archaeology, nothing
# for the luna session-capture hook. Every chief and worker of the 2026-09-05
# night run was launched that way. The launch below clears both and forces
# persistence ON. CLAUDE_PID is a sibling: the launched session
# must not inherit the launcher's pid either. CLAUDE_CODE_SESSION_ID is a
# third clear in the same family: claude generates its OWN id and
# exports the correct one to its own tool subprocesses regardless, so this
# never affected context-fill.sh - but the launched claude PROCESS's own
# environ still carried the ARMING session's stale id until cleared, which
# is exactly the surface people inspect (/proc/<claude pid>/environ) and
# actively misled that inspection.
# CLAUDE_CODE_MESSAGING_SOCKET and _TOKEN are the messaging identity of the
# launcher, and CLAUDE_JOB_DIR is the job directory of a background launcher:
# claude watches that directory's state.json and adopts the name written
# there, so a worker launched from a background session would answer to the
# launcher's name. All three are cleared so every worker registers under its
# own -n name.
#
# Usage:
#   headed-arm.sh <session-name> <handover-doc> <signal-file> <deadline-epoch> \
#                 <log> [model] [context: 1m|standard]
# [context]: arming-time
# context-window choice, same two measured levers as
# scripts/handover/arm-resume.sh's --context (the [1m] model-id suffix,
# silently a no-op on a Fable-family model, and the actual cost-driving
# --autocompact auto|200000). Direct chiefs default to `1m` (auto),
# a chief-class exemption from the general 200000 default. A positional
# `standard` or CHIEF_CONTEXT=standard opts down to 200000. Worker-wrapper
# launches retain their profile mode and existing ceiling guard.
# Run detached, so it outlives the session that armed it:
#   setsid nohup bash scripts/handover/headed-arm.sh ... >/dev/null 2>&1 &
#
# Platform guard: POSIX bash 3.2+ plus a terminal emulator -
# konsole on Linux/KDE, and on macOS the konsole-macos.sh shim
# this defaults to there, which translates the SAME konsole argv into the
# house `open -a <App> <file>.command` launch arm-resume.sh already uses.
# macOS has no /proc, so the confirmation reads each pid's argv via ps -
# see session_confirmed() below. This marker sits ABOVE the
# exit-code table below, rather than after it: that table gains an entry
# almost every change and would otherwise keep pushing this marker toward
# (and eventually past) the first 60 lines of the file, the window
# scripts/parity/test-ws5-invariants.sh's T15 check scans for one.
#
# Exit codes: 18 the session folder does not load the himmel guard hooks (UNGUARDED_LAUNCH_OK=1 in the
# launching shell launches it anyway with a WARN); 2 usage / bad argument, or a launch refused because its Writes paths overlap a live hold; 3 no konsole on PATH; 13 could not
# resolve this script's own directory to locate the
# macOS konsole shim, a distinct failure from 3 above; 16 another live worker
# session already holds the same ticket, or another lineage's arm for that
# ticket is mid-launch and holds its ticket claim (dedup layer 1b); 4 no pgrep on
# PATH (see the pgrep availability check below); 5 the claim-lock root could
# not be created (an environment fault, never a dedup hit); 6 the claim
# retry budget was exhausted without ever confirming a running session, or a
# same-lineage arm kept the ticket claim past the session-visibility budget (an
# UNRESOLVED arm, never a dedup hit either); 7 konsole
# survived its settle but the named session never became visible to pgrep
# within the post-launch budget (UNCONFIRMED, never
# a confirmed launch either); 8 a claimed lock's "acquired" stamp could not
# be written (an unstampable lock is refused rather
# than held); 9 a pgrep scan itself failed (rc>1, a usage or fatal error,
# never a genuine no-match) at ANY of the four session_confirmed() call
# sites (an INDETERMINATE scan, refused rather than
# read as either "nothing running" or "confirmed"); 1 the launch itself
# failed - cd into REPO failed, OR the terminal pid was never confirmed
# alive by session_confirmed AND the pid itself is also gone (a dead pid
# ALONE is not sufficient, since
# konsole can hand off to an already-running instance and exit after a
# SUCCESSFUL launch); 0 armed, and either launched or correctly deduped (a
# real pgrep-confirmed running session - including one that appeared after
# this arm claimed the lock, or one confirmed despite the
# launcher's own pid having already exited - or a genuine
# successful launch this run made AND confirmed).
#
# DESIGN NOTES (the failure each guard exists to prevent):
#  - A konsole that dies immediately (no DISPLAY, a bad invocation) must not
#    be reported as a successful launch: the pid is settled briefly and
#    checked alive (`kill -0`) before the success line is written, and a dead
#    process is a loud failure.
#  - The pgrep dedup is a non-atomic check-then-launch, so two arms racing on
#    the exact same NAME could both see "no match" and open duplicate
#    windows. An atomic `mkdir` claim (this repo's convention - "claim by
#    atomic mkdir, never scan-then-create") sits between the pgrep check and
#    the launch. See the STALE-LOCK POLICY comment at the claim site for what
#    happens to a lock left by a crashed arm.
#  - $NAME reaches pgrep's -f ERE ERE-escaped, so a name carrying regex
#    metacharacters (`.`, `(`, `|`, ...) matches the literal name in both
#    directions rather than false-matching an unrelated session.
#  - $PGREP is availability-checked like $KONSOLE. A missing pgrep would fail
#    the dedup call rc=127, which reads exactly like "no matching session"
#    and silently disables dedup - failing OPEN into duplicate windows - so it
#    refuses closed with a distinct exit code.
#  - Stale-lock reclaim must be atomic: `rm -rf "$LOCK"; mkdir "$LOCK"` lets
#    two reclaimers both classify the same lock stale, and whichever finishes
#    SECOND silently removes the FIRST one's brand-new lock, so both believe
#    they hold it - the exact duplicate window the lock exists to prevent.
#    The `mv`-based steal (see steal_stale_lock below) uses rename(2), which
#    lets exactly one racer win; the other gets ENOENT and must not proceed.
#  - `mkdir -p "$LOCKDIR"`'s result is checked (exit 5): an
#    unwritable/unavailable lock root would otherwise make every `mkdir
#    "$LOCK"` fail exactly like a genuine concurrent claim, and the script
#    would log "already claimed" and exit 0, skipping a launch nobody
#    actually claimed.
#  - A contender that finds the lock held retries the claim for a couple of
#    seconds (never the stale timeout) before giving up: a lock that clears
#    with a real session running is a genuine dedup; one that clears with
#    nothing running means the holder failed and this arm takes over.
#  - Exhausting that retry budget is exit 6, never 0. A holder that crashes
#    while its lock is still FRESH (age < STALE_LOCK_SECS) cannot be stolen
#    from for 120s (extending the retry to match would be a 120s block), so a
#    contender that gives up after ~2s without ever seeing pgrep confirm a
#    session has NOT deduped against anything real - the armed successor may
#    be genuinely lost.
#  - The lock is not released the instant konsole survives its 0.3s settle:
#    during a slow terminal/claude startup another contender could claim the
#    freed lock in that window and launch a genuine duplicate. pgrep is
#    polled for the same literal-name match on a bounded budget
#    (SESSION_VISIBLE_RETRY_ITERS/SLEEP) before releasing; the lock is
#    released anyway if the budget expires (holding forever is worse).
#  - That budget expiring is exit 7, not a warning with exit 0: a konsole that
#    survives its settle but whose claude child then fails (or never appears)
#    must not be reported as a successfully armed successor when no session
#    exists. Deliberately resolved in favour of loudness: a claude process
#    appears in pgrep at exec time, long before it finishes loading, and the
#    post-launch budget is already ~5s, so a miss that long is suspicious,
#    not routine.
#  - `date +%s > "$LOCK/acquired"` is checked (stamp_or_fail_loudly). An
#    unstamped lock is read by claim_lock()'s own case statement as "not
#    stale by definition", so it could NEVER be reclaimed - a permanent wedge
#    for this session name. A failed stamp write removes the lock and exits 8
#    rather than holding an unstampable one.
#  - The lock root must not be a predictable, shared path under /tmp: another
#    local user on the same host could pre-create it (as a directory they
#    own, or a symlink) and every lock operation would then happen inside a
#    directory this process does not control. It prefers $XDG_RUNTIME_DIR
#    (per-user 0700 on systemd hosts already) and otherwise falls back to a
#    uid-qualified path under the himmel home locks folder, created 0700; the resulting
#    root - and an explicit HEADED_ARM_LOCK_DIR override, identically - is
#    then VALIDATED (not a symlink, owned by this user, not group/world-
#    writable) before anything is claimed inside it. See the validation block
#    at the claim site for the exact checks.
#  - `pgrep -f` matches the FULL command line, and konsole's OWN argv
#    literally quotes the whole claude invocation it was told to run
#    (`konsole ... -e env -u ... claude --model X -n NAME "load ..."`), so a
#    bare pattern would match konsole's OWN process, not the claude process it
#    spawns. The post-launch visibility poll would then confirm a session the
#    instant konsole itself appeared in pgrep, the exit 7 for a
#    never-confirmed launch could almost never fire, and the dedup layers
#    could be satisfied by a surviving terminal with no claude inside it.
#    Same class this repo's himmel-doctor.sh C29 check already guards against:
#    a launcher whose argv quotes the claude command is not a claude session.
#    See session_confirmed() below.
#  - pgrep is also re-checked immediately AFTER acquiring the lock, before
#    konsole is ever touched (see the recheck right after the claim retry
#    loop below). Checking only BEFORE would still allow a duplicate: a
#    contender sees no session, is descheduled, the holder launches and
#    releases, then the contender acquires the now-freed lock and launches
#    anyway.
#  - The success check must not assume the konsole process backgrounded above
#    stays alive: konsole can hand off to an ALREADY-RUNNING instance and let
#    the pid this script backgrounded exit immediately (`konsole --help`
#    lists `--separate`/`--nofork` as opt-in). On any station with a konsole
#    already open that would turn a SUCCESSFUL hand-off into `kill -0`
#    failing, read as FAILED (exit 1) on a launch that actually worked. So
#    (1) `konsole` is invoked with `--separate`, making the backgrounded pid
#    genuinely its own process, and (2) a dead pid is not treated as failure
#    ON ITS OWN - the post-launch session_confirmed() poll always runs
#    regardless of whether the pid still looks alive at the 0.3s settle
#    point, and only "never confirmed AND the pid is also gone" reaches the
#    exit-1 FAILED branch. This stays robust even against a future konsole
#    that ignores the flag.
#  - session_confirmed() distinguishes pgrep rc 1 (return 1, genuinely not
#    running) from rc > 1 (return 2, the scan itself failed): folding EVERY
#    failure into "no match" would let a broken scan silently read as
#    "nothing running" and bypass dedup. An indeterminate answer must never
#    be reported as a confirmed one; every one of its four call sites refuses
#    with exit 9. The three pre-spawn sites write scan-indeterminate.
#  - `pgrep -f` matches a FLATTENED command line, so an unrelated claude
#    session whose PROMPT happened to contain "-n <our name> ", or whose OWN
#    name merely had ours as a prefix, could satisfy the dedup pattern and
#    silently suppress a launch that should have happened. A POSITIONAL,
#    EXACT match against the real NUL-separated argv is required (see
#    _argv_has_n_name and the note above session_confirmed()) rather than
#    trusting that a flattened-string match means `-n NAME` was an option.
#  - $LOG and the lock root are both used AFTER `cd "$REPO"` - the konsole
#    redirect, every status line, and the post-launch `rm -rf "$LOCK"` cleanup
#    on every exit path. A RELATIVE $LOG would silently write somewhere else
#    (or fail outright), and a relative HEADED_ARM_LOCK_DIR override would make
#    the cleanup target a path that no longer resolves to where the lock
#    actually lives - LEAKING it and blocking every arm for that name until
#    the stale timeout. Both are resolved to absolute before anything can cd;
#    see the notes at each variable's own construction site (right after REPO
#    is set, and right after LOCKDIR is computed) for the mechanism and why
#    SIGNAL and DOC do not need the same treatment.
#  - The pgrep candidate pattern does not require a trailing space after the
#    name: a command line that ENDS at the name (no trailing prompt argument)
#    would otherwise be filtered out before the exact argv check ever saw it,
#    and could receive a genuine duplicate successor. Since the positional
#    argv walk is authoritative, the pre-filter is permissive rather than
#    precise - see the note above _argv_has_n_name.
#
# Seams (tests only): KONSOLE_CMD / PGREP_CMD pin the two external binaries by
# name so a suite can shim them on PATH; HEADED_ARM_REPO overrides the repo
# root this otherwise derives from its own location; HEADED_ARM_LOCK_DIR
# overrides the durable per-name claim-lock root (default: $XDG_RUNTIME_DIR
# if set, else a uid-qualified path under the himmel home locks folder - see the lock-root
# note above) so a suite can point it at a throwaway directory - the override
# is validated exactly like the default is, never a way around that check;
# HEADED_ARM_STALE_HOOK (a no-op by default) is invoked right after a lock
# is classified stale but before it is stolen, so a suite can
# deterministically interleave two real
# contenders at the exact race window (see the atomic steal note above);
# HEADED_ARM_PROC overrides the procfs root session_confirmed() reads each
# candidate pid's comm from (default: /proc - see the konsole-argv note
# above), so a
# suite can point a matched pid at a fixture comm without a genuinely
# running claude process. HEADED_ARM_UNAME overrides the platform read
# (default: `uname -s`) that picks konsole vs. the macOS shim below
# (documented at its own use site as "a seam,
# like PGREP_CMD and HEADED_ARM_PROC already are"), so a
# suite can exercise the macOS branch on a Linux runner instead of silently
# reporting green there.
#
# HEADED_ARM_LAUNCHER overrides the binary the konsole tab
# execs (default: claude, PATH-resolved - unchanged for every existing
# caller). HEADED_ARM_LAUNCHER_ENV is a space-separated list of extra
# NAME=VALUE tokens (same "no spaces inside a value" contract as
# codex-usage-probe.ts's CODEX_USAGE_PROBE_CMD) added to the `env` command
# ahead of the launcher, for a lane that needs its own opt-in/effort env
# (e.g. the claudex lane's CLAUDEX_LANE_OK=1). HEADED_ARM_RECORDER=1 wraps
# the launcher in `script -q -f "$LOG" -c ...` instead of execing it
# directly: konsole's own `-e` output is otherwise lost, and a launcher
# whose own child can die silently (the codex proxy path) leaves no trace
# at all - measured on the claudex pilots (no process, empty log).
# The default launcher keeps the plain exec (unchanged argv shape - every
# existing test asserts its exact form) since it has never shown this
# failure mode; only a caller that sets HEADED_ARM_RECORDER=1 pays for the
# extra tty layer.
#
# Worker tabs (on by default; "Worker tabs" in docs/handover/running-a-chief.md):
# a worker arm whose HIMMEL_CONSOLE_NAME is set opens as a tab in that
# chief's one konsole window instead of a --separate window of its own.
# worker_tabs=off in himmel.conf.local, the active profile conf or himmel.conf, or
# HIMMEL_WORKER_SESSION_TABS=0, turns it off; see
# tab_launch below. HEADED_ARM_QDBUS (default qdbus6) pins the D-Bus client
# that opens the tab, so a suite can shim it.
#
# --role: an optional
# leading `--role chief` flag, ahead of the positionals, for the chief arm
# path only. `console` clears HIMMEL_CONSOLE_RELAY from the child env (so a
# chief session never inherits a relay marker from whatever armed it) and
# stamps `role=chief` on the `armed:` log line. It is the ONLY accepted
# value: a relay is a WORKER, armed via headed-arm-worker.sh --relay,
# never through this chief-oriented launcher, so it is not a role
# here. Omitting --role keeps the unsplit behaviour byte-identical
# (`role=unsplit` on the log line, no env change).
#
# --dry-run: prints the resolved argv this would hand to
# konsole, plus the env it would apply, and exits 0 -- BEFORE the
# signal/deadline wait loop, the dedup pgrep scan, the claim lock, or konsole
# are ever touched. Every usage/argument validation below (usage-arity,
# --role, context, the placeholder-name refusal, the NAME/DEADLINE shape
# checks, and konsole/pgrep PATH availability) still runs first and can still
# exit non-zero -- --dry-run only skips the parts that actually cost a real
# launch. WHY: proving this launcher accepts a flag or a resolved argv used
# to mean a REAL billed konsole+claude launch, twice -- so it is a
# structural seam.
set -u
_HA_BRAKE_SET="${HEADED_ARM_BRAKE_OFF+1}" _HA_BRAKE_REQ="${HEADED_ARM_BRAKE_OFF-}"
unset HEADED_ARM_BRAKE_OFF

usage() {
    echo "usage: headed-arm.sh [--dry-run] [--role chief|signer] <session-name> <handover-doc> <signal-file> <deadline-epoch> <log> [model] [context: 1m|standard]" >&2
}

ROLE=""
DRY_RUN=0
while :; do
    case "${1:-}" in
        --dry-run) DRY_RUN=1; shift ;;
        --role)
            if [ "$#" -lt 2 ]; then
                usage
                exit 2
            fi
            ROLE="$2"
            case "$ROLE" in
                chief|signer) : ;;
                *)
                    usage
                    echo "headed-arm.sh: --role must be chief, got: $ROLE (signer is the only other role)" >&2
                    exit 2
                    ;;
            esac
            shift 2
            ;;
        *) break ;;
    esac
done

if [ "$#" -lt 5 ]; then
    usage
    exit 2
fi

. "$(cd "$(dirname "$0")" && pwd)/../lib/chief-context.sh"
CHIEF_CONTEXT="${CHIEF_CONTEXT:-}"
if [ -n "${HIMMEL_CONSOLE_LEG:-}" ]; then
    unset -v HIMMEL_API_LANE HIMMEL_API_ACCOUNT WORKER_SESSION_API_LANE WORKER_SESSION_API_ACCOUNT
fi
# shellcheck source=../lib/claude-version.sh
. "$(cd "$(dirname "$0")" && pwd)/../lib/claude-version.sh"
# shellcheck source=../lib/dedupe-path.sh
. "$(cd "$(dirname "$0")" && pwd)/../lib/dedupe-path.sh"
# shellcheck source=../lib/prim.sh
. "$(cd "$(dirname "$0")" && pwd)/../lib/prim.sh" || { echo "headed-arm: cannot load scripts/lib/prim.sh" >&2; exit 2; }
SUBAGENT_CAPS_ENV=()
_caps_lib="$(cd "$(dirname "$0")" && pwd)/../lib/subagent-caps.sh"
# shellcheck source=../lib/subagent-caps.sh
if ! { [ -r "$_caps_lib" ] && . "$_caps_lib"; }; then
    echo "WARN headed-arm: $_caps_lib did not load; this launch carries no subagent caps" >&2
fi

NAME="$1"; DOC="$2"; SIGNAL="$3"; DEADLINE="$4"; LOG="$5"; MODEL="${6:-claude-opus-5-5}"
[ "$ROLE" != "signer" ] || [ -n "${6:-}" ] || MODEL="claude-sonnet-5-5"
_context_profile="chief"
[ "$ROLE" != "signer" ] || _context_profile="signer"
_context_profiles="$(dirname "$0")/../lanes/plugin-profiles.mjs"
if [ "${HEADED_ARM_CONTEXT_PID:-}" = "$$" ]; then
    _context_profile="${HEADED_ARM_CONTEXT_PROFILE:-chief}"
    _context_profiles="${HEADED_ARM_WORKER_PROFILES:-$_context_profiles}"
fi
_ab_autocompact=""
_sonnet_autocompact=""
_opus_autocompact=""
_compact_dir=""
if [ "${HEADED_ARM_CONTEXT_PID:-}" = "$$" ]; then
    _ab_autocompact="${HEADED_ARM_AB_AUTOCOMPACT:-}"
    _sonnet_autocompact="${HEADED_ARM_SONNET_AUTOCOMPACT:-}"
    _opus_autocompact="${HEADED_ARM_OPUS_AUTOCOMPACT:-}"
    if [ -z "$ROLE" ]; then
        case ",$_context_profile," in *,worker-impl,*) _compact_dir="${HEADED_ARM_COMPACT_DIR:-}" ;; esac
    fi
fi
unset HEADED_ARM_CONTEXT_PROFILE HEADED_ARM_WORKER_PROFILES HEADED_ARM_CONTEXT_PID HEADED_ARM_AB_AUTOCOMPACT HEADED_ARM_SONNET_AUTOCOMPACT HEADED_ARM_OPUS_AUTOCOMPACT
unset HEADED_ARM_COMPACT_DIR HIMMEL_WORKER_COMPACT_DIR
[ -z "$_compact_dir" ] || export HIMMEL_WORKER_COMPACT_DIR="$_compact_dir"
if ! _context_json="$(node "$_context_profiles" "$_context_profile" --context)" \
    || ! _profile_mode="$(printf '%s' "$_context_json" | jq -er '.contextMode | select(. == "standard" or . == "1m")')" \
    || ! _profile_autocompact="$(printf '%s' "$_context_json" | jq -er '.autocompact | select(type == "number" and . >= 200000 and . <= 1000000 and floor == .)')"; then
    echo "headed-arm: profile context resolver failed; refusing launch" >&2
    exit 2
fi
if [ "$_profile_mode" = "standard" ] && [ "$_profile_autocompact" != "200000" ]; then
    echo "headed-arm: standard profile must resolve autocompact 200000" >&2
    exit 2
fi
if [ "$#" -ge 7 ]; then
    CONTEXT="$7"
    _headed_context_source=$(chief_context_source_label 1)
else
    chief_context_default 1 "${CHIEF_CONTEXT:-}"
    CONTEXT="$CHIEF_CONTEXT_RESOLVED_MODE"
    if [ "$_context_profile" != "chief" ] && [ "${CHIEF_CONTEXT:-}" != "1m" ]; then
        CONTEXT="$_profile_mode"
    fi
    _headed_context_source=$(chief_context_source_label 0)
fi
if ! chief_context_valid "$CONTEXT"; then
    usage
    echo "headed-arm: context must be 1m or standard, got: $CONTEXT" >&2
    exit 2
fi
if [ "$_context_profile" != "chief" ] && [ "$CONTEXT" = "1m" ] && [ "${CHIEF_CONTEXT:-}" != "1m" ] && [ "$_profile_mode" != "1m" ]; then
    usage
    echo "headed-arm: refusing 1m context: set CHIEF_CONTEXT=1m in the launching shell to opt in; omit [context] or pass standard for the --autocompact 200000 default." >&2
    exit 2
fi
if [ -n "$_ab_autocompact" ] && { [ "$_ab_autocompact" != "400000" ] || [ "$CONTEXT" != "standard" ] || [ "$_context_profile" = "chief" ]; }; then
    echo "headed-arm: refusing HEADED_ARM_AB_AUTOCOMPACT=$_ab_autocompact: only 400000 on a standard-context worker arm is accepted" >&2
    exit 2
fi
if [ -n "$_sonnet_autocompact" ]; then
    case "$_sonnet_autocompact" in
        *[!0-9]*) _sonnet_bad=1 ;;
        *) _sonnet_bad=0; { [ "$_sonnet_autocompact" -ge 200000 ] && [ "$_sonnet_autocompact" -le 850000 ]; } || _sonnet_bad=1 ;;
    esac
    if [ "$_sonnet_bad" = "1" ] || [ "$CONTEXT" != "standard" ] || [ "$_context_profile" = "chief" ] || [ -n "$_ab_autocompact" ]; then
        echo "headed-arm: refusing HEADED_ARM_SONNET_AUTOCOMPACT=$_sonnet_autocompact: only 200000 to 850000 on a standard-context worker arm without the A/B marker is accepted" >&2
        exit 2
    fi
fi
if [ -n "$_opus_autocompact" ]; then
    case "$_opus_autocompact" in
        *[!0-9]*) _opus_bad=1 ;;
        *) _opus_bad=0; { [ "$_opus_autocompact" -ge 200000 ] && [ "$_opus_autocompact" -le 850000 ]; } || _opus_bad=1 ;;
    esac
    if [ "$_opus_bad" = "1" ] || [ "$CONTEXT" != "standard" ] || [ "$_context_profile" = "chief" ] || [ -n "$_ab_autocompact" ] || [ -n "$_sonnet_autocompact" ]; then
        echo "headed-arm: refusing HEADED_ARM_OPUS_AUTOCOMPACT=$_opus_autocompact: only 200000 to 850000 on a standard-context worker arm without the A/B or Sonnet marker is accepted" >&2
        exit 2
    fi
fi
_headed_model_is_fable=0
if chief_context_model_is_fable "$MODEL"; then
    _headed_model_is_fable=1
fi
MODEL="$(chief_context_strip_1m_suffix "$MODEL")"
if [ "$_context_profile" != "chief" ] && [ "$CONTEXT" = "1m" ] && [ "$_profile_mode" = "1m" ] && [ "${CHIEF_CONTEXT:-}" != "1m" ]; then
    _headed_context_source="profile $_context_profile contextMode 1m"
fi
AUTOCOMPACT="$_profile_autocompact"
if [ "$CONTEXT" = "standard" ]; then
    AUTOCOMPACT="${_opus_autocompact:-${_sonnet_autocompact:-200000}}"
    [ "$_ab_autocompact" != "400000" ] || AUTOCOMPACT="400000"
elif [ "$_context_profile" = "chief" ] || [ "${CHIEF_CONTEXT:-}" = "1m" ]; then
    AUTOCOMPACT="auto"
fi
if [ "$CONTEXT" = "1m" ]; then
    if [ "$_headed_model_is_fable" -eq 1 ]; then
        CONTEXT_REASON="context=1m ($_headed_context_source); model=$MODEL is Fable-family -- the CLI silently strips a [1m] suffix there, so it is NOT applied (autocompact=$AUTOCOMPACT still is)"
    elif ! chief_context_model_takes_1m_suffix "$MODEL"; then
        CONTEXT_REASON="context=1m ($_headed_context_source); model=$MODEL runs 1M without a suffix -- [1m] NOT applied (autocompact=$AUTOCOMPACT still is)"
    else
        MODEL="${MODEL}[1m]"
        CONTEXT_REASON="context=1m ($_headed_context_source); model=$MODEL"
    fi
else
    CONTEXT_REASON="context=standard ($_headed_context_source); model=$MODEL"
fi
HEADED_ARM_UNAME="${HEADED_ARM_UNAME:-$(uname -s 2>/dev/null)}"
KONSOLE_IS_MACOS_SHIM=0
[ "$HEADED_ARM_UNAME" = "Darwin" ] && KONSOLE_IS_MACOS_SHIM=1
KONSOLE_IS_RESOLVED_SHIM=0
if [ -n "${KONSOLE_CMD:-}" ]; then
    KONSOLE="$KONSOLE_CMD"
elif [ "$HEADED_ARM_UNAME" = "Darwin" ]; then
    _here="$(cd "$(dirname "$0")" 2>/dev/null && pwd)" || _here=""
    if [ -z "$_here" ]; then
        echo "headed-arm: could not resolve this script's own directory to locate the macOS konsole shim" >&2
        exit 13
    fi
    KONSOLE="$_here/konsole-macos.sh"
    KONSOLE_IS_MACOS_SHIM=1
    KONSOLE_IS_RESOLVED_SHIM=1
else
    KONSOLE="konsole"
fi
if [ "$KONSOLE_IS_MACOS_SHIM" = "1" ]; then
    case "${KONSOLE_MACOS_STARTUP_TICKS:-200}" in
        ''|*[!0-9]*)
            echo "headed-arm: KONSOLE_MACOS_STARTUP_TICKS must be a plain decimal integer, got '${KONSOLE_MACOS_STARTUP_TICKS:-}'" >&2
            exit 2
            ;;
    esac
fi
PGREP="${PGREP_CMD:-pgrep}"
PROC="${HEADED_ARM_PROC:-/proc}"
REPO="${HEADED_ARM_REPO:-$(cd "$(dirname "$0")/../.." && pwd)}"
INIT="execute,prcheck,pr,ticket,merge,public,handover"
LAUNCHER="${HEADED_ARM_LAUNCHER:-claude}"
LAUNCHER_ENV="${HEADED_ARM_LAUNCHER_ENV:-}"
unset HEADED_ARM_LAUNCHER_ENV
LAUNCHER_ENV_LINES=()
while IFS= read -r _l; do
    [ -n "$_l" ] && LAUNCHER_ENV_LINES+=("$_l")
done <<<"${HEADED_ARM_LAUNCHER_ENV_LINES:-}"
unset HEADED_ARM_LAUNCHER_ENV_LINES
for _l in ${LAUNCHER_ENV_LINES[@]+"${LAUNCHER_ENV_LINES[@]}"}; do
    case "$_l" in
        *=*) _n="${_l%%=*}" ;;
        *)   _n="" ;;
    esac
    case "$_n" in
        ''|[!_ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz]*|*[!_ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789]*)
            echo "headed-arm: HEADED_ARM_LAUNCHER_ENV_LINES line is not NAME=VALUE: $_l" >&2
            exit 2 ;;
    esac
done
RECORDER="${HEADED_ARM_RECORDER:-0}"
REQUIRED_AUTOCOMPACT="${HEADED_ARM_REQUIRED_AUTOCOMPACT:-}"
unset HEADED_ARM_REQUIRED_AUTOCOMPACT
HEADLESS="${HEADED_ARM_HEADLESS:-0}"
CLAUDE_CLI="${HEADED_ARM_CLAUDE_CLI:-claude}"
LAUNCH_RECORD="${HEADED_ARM_LAUNCH_RECORD:-}"
unset HEADED_ARM_HEADLESS HEADED_ARM_LAUNCH_RECORD
BUS_BIND="${HEADED_ARM_BUS:-0}"
BUS_CLI="${HEADED_ARM_BUS_CLI:-$(dirname "$0")/../../marketplace/plugins/himmel-bus/bin/bus}"
BUS_BIND_SECS="${HEADED_ARM_BUS_BIND_SECS:-15}"
case "$BUS_BIND_SECS" in
    ''|*[!0-9]*) BUS_BIND_SECS=15 ;;
esac
unset HEADED_ARM_BUS HEADED_ARM_BUS_CLI HEADED_ARM_BUS_BIND_SECS
WAKER="${HEADED_ARM_WAKER:-}"
unset HEADED_ARM_WAKER
QDBUS="${HEADED_ARM_QDBUS:-qdbus6}"
unset HEADED_ARM_QDBUS
ALLOW_TICKET_DUP="${HEADED_ARM_ALLOW_TICKET_DUP:-0}"
unset HEADED_ARM_ALLOW_TICKET_DUP
SESSION_PID=""
ROLE_ENV_UNSET=""
CHIEF_ENV=()
if [ "$ROLE" = "chief" ]; then
    ROLE_ENV_UNSET="-u HIMMEL_CONSOLE_RELAY"
    unset -v HIMMEL_HOLD_KEY HIMMEL_HOLD_DOC HIMMEL_HOLD_LABEL WRITE_HOLD_OK
    _kept_env=""
    set -f
    for _tok in $LAUNCHER_ENV; do
        case "$_tok" in
            HIMMEL_CONSOLE_RELAY=*) ;;
            *) _kept_env="${_kept_env:+$_kept_env }$_tok" ;;
        esac
    done
    set +f
    LAUNCHER_ENV="$_kept_env"
    _kept_lines=()
    for _l in ${LAUNCHER_ENV_LINES[@]+"${LAUNCHER_ENV_LINES[@]}"}; do
        case "$_l" in
            HIMMEL_CONSOLE_RELAY=*) ;;
            *) _kept_lines+=("$_l") ;;
        esac
    done
    LAUNCHER_ENV_LINES=(${_kept_lines[@]+"${_kept_lines[@]}"})
    case "$DOC" in
        /*) _chief_doc="$DOC" ;;
        *)  _chief_doc="$REPO/$DOC" ;;
    esac
    CHIEF_ENV=("HIMMEL_CONSOLE_DOC=$_chief_doc" "HIMMEL_CONSOLE_WORKDIR=$(dirname -- "$SIGNAL")" "HIMMEL_CONSOLE=1")
    case "${HIMMEL_CHIEF_PREDECESSOR:-}" in
        ''|*[!A-Za-z0-9._-]*) ;;
        *) CHIEF_ENV+=("HIMMEL_CHIEF_PREDECESSOR=$HIMMEL_CHIEF_PREDECESSOR") ;;
    esac
fi
SIGNER_ENV=()
if [ "$ROLE" = "signer" ]; then
    SIGNER_SCRUB=(HIMMEL_CONSOLE_LEG HIMMEL_RELEASE_MANAGER HIMMEL_BRIDGE_SESSION HIMMEL_CONSOLE HIMMEL_CONSOLE_DOC HIMMEL_CONSOLE_WORKDIR HIMMEL_CHIEF_PREDECESSOR HIMMEL_CONSOLE_RELAY HIMMEL_CONSOLE_NAME)
    for _n in "${SIGNER_SCRUB[@]}"; do ROLE_ENV_UNSET="${ROLE_ENV_UNSET:+$ROLE_ENV_UNSET }-u $_n"; done
    unset -v HIMMEL_HOLD_KEY HIMMEL_HOLD_DOC HIMMEL_HOLD_LABEL WRITE_HOLD_OK "${SIGNER_SCRUB[@]}"

    if [ "${LAUNCHER##*/}" != "claude" ]; then
        echo "headed-arm.sh: --role signer needs the native claude launcher, got: $LAUNCHER" >&2
        exit 2
    fi
    if [ "$HEADLESS" = "1" ]; then
        echo "headed-arm.sh: --role signer is a headed session; refusing a headless launch" >&2
        exit 2
    fi
    case "$DOC" in
        /*) _signer_doc="$DOC" ;;
        *)  _signer_doc="$REPO/$DOC" ;;
    esac
    [ -r "$_signer_doc" ] || { echo "headed-arm.sh: signer doc $_signer_doc is not readable" >&2; exit 2; }
    for _h in key release spec plan spec-return plan-return lock-token; do
        _v=""
        _hit=0
        while IFS= read -r _line; do
            case "$_line" in
                "sign-$_h:"*)
                    _v="${_line#"sign-$_h:"}"
                    _v="${_v#"${_v%%[![:space:]]*}"}"
                    _v="${_v%"${_v##*[![:space:]]}"}"
                    _hit=1
                    break
                    ;;
            esac
        done < <(head -n 30 "$_signer_doc")
        if [ "$_hit" != 1 ] || [ -z "$_v" ]; then
            echo "headed-arm.sh: signer doc $_signer_doc lacks a non-empty sign-$_h: header line in its first 30 lines" >&2
            exit 2
        fi
        [ "$_h" = "lock-token" ] && continue
        _en="${_h//-/_}"
        SIGNER_ENV+=("HIMMEL_SIGN_$(printf '%s' "$_en" | tr '[:lower:]' '[:upper:]')=$_v")
    done
    SIGNER_ENV+=("HIMMEL_SIGNER=1" "HIMMEL_SIGNER_DOC=$_signer_doc" "CLAUDE_CODE_EFFORT_LEVEL=medium" "WORKER_SESSION_JIRA_STATUS=0")
    [ -z "${JIRA_PROJECT_KEY:-}" ] || SIGNER_ENV+=("JIRA_PROJECT_KEY=$JIRA_PROJECT_KEY")
    [ -z "${HANDOVER_DIR:-}" ] || SIGNER_ENV+=("HANDOVER_DIR=$HANDOVER_DIR")
    SIGNER_DROP=("${SIGNER_SCRUB[@]}")
    for _kv in "${SIGNER_ENV[@]}"; do SIGNER_DROP+=("${_kv%%=*}"); done
    _kept_env=""
    set -f
    for _tok in $LAUNCHER_ENV; do
        _drop=0
        for _n in "${SIGNER_DROP[@]}"; do [ "${_tok%%=*}" = "$_n" ] && _drop=1; done
        [ "$_drop" = 1 ] || _kept_env="${_kept_env:+$_kept_env }$_tok"
    done
    set +f
    LAUNCHER_ENV="$_kept_env"
    _kept_lines=()
    for _l in ${LAUNCHER_ENV_LINES[@]+"${LAUNCHER_ENV_LINES[@]}"}; do
        _drop=0
        for _n in "${SIGNER_DROP[@]}"; do [ "${_l%%=*}" = "$_n" ] && _drop=1; done
        [ "$_drop" = 1 ] || _kept_lines+=("$_l")
    done
    LAUNCHER_ENV_LINES=(${_kept_lines[@]+"${_kept_lines[@]}"})

    _signer_root="${SIGNER_PLUGIN_ROOT:-}"
    if [ -z "$_signer_root" ]; then
        _installed_json="${HIMMEL_INSTALLED_PLUGINS_JSON:-$HOME/.claude/plugins/installed_plugins.json}"
        # shellcheck disable=SC2016  # $k is a jq --arg
        _signer_root="$(jq -r --arg k 'himmel-ops@himmel' '(.plugins[$k] // []) | (map(select(.scope == "user"))[0] // .[0]) | .installPath // empty' "$_installed_json" 2>/dev/null)" || _signer_root=""  # swallow-ok: an unreadable installed-plugins state means no plugin; the refusal below names it
    fi
    if [ -z "$_signer_root" ] || ! grep -v '^[[:space:]]*#' "$_signer_root/hooks/guard-rm-writes.sh" 2>/dev/null | grep -q 'HIMMEL_SIGNER' \
        || ! jq -e '[.hooks.PreToolUse[]? | .hooks[]? | .command? | strings | select(contains("guard-rm-writes.sh"))] | length > 0' "$_signer_root/hooks/hooks.json" >/dev/null 2>&1; then
        echo "headed-arm.sh: the installed himmel-ops plugin (${_signer_root:-not found}) lacks guard-rm-writes mode 3 (HIMMEL_SIGNER); run himmel-update first" >&2
        exit 2
    fi
fi
claude_floor_gate headed-arm.sh "$DRY_RUN" "$CLAUDE_CLI" || exit 2
_effort_flag="${WORKER_SESSION_EFFORT_FLAG:-}"
set -f
for _l in $LAUNCHER_ENV ${LAUNCHER_ENV_LINES[@]+"${LAUNCHER_ENV_LINES[@]}"}; do
    case "$_l" in WORKER_SESSION_EFFORT_FLAG=?*) _effort_flag="${_l#*=}" ;; esac
done
set +f
case "$ROLE" in chief) _effort_flag="" ;; esac
case "$_effort_flag" in '' | low | medium | high | xhigh | max) ;; *) _effort_flag="" ;; esac
_effort_args=()
[ -z "$_effort_flag" ] || _effort_args=(--effort "$_effort_flag")
LAUNCH_ARGV=("$LAUNCHER" --model "$MODEL" ${_effort_args[@]+"${_effort_args[@]}"} --autocompact "$AUTOCOMPACT" -n "$NAME" "load $DOC and continue")
if [ "$ROLE" = "chief" ]; then
    _chief_profile_settings=$(bash "$(dirname "$0")/../lanes/profile-settings.sh" chief) || {
        echo "headed-arm.sh: the chief plugin profile did not resolve; refusing to launch a chief with the full plugin set" >&2
        exit 2
    }
    _chief_profile_mcp=$(bash "$(dirname "$0")/../lanes/profile-settings.sh" chief --mcp-config) || {
        echo "headed-arm.sh: the chief MCP allowlist did not resolve; refusing to launch a chief with every user-level MCP server" >&2
        exit 2
    }
    _chief_brief="$(cd "$(dirname "$0")/../.." && pwd)/docs/handover/chief-adhd-brief.md"
    [ -f "$_chief_brief" ] || {
        echo "headed-arm.sh: the chief brief $_chief_brief is missing; refusing to launch a chief without it" >&2
        exit 2
    }
    _chief_profile_args=(--settings "$_chief_profile_settings" --append-system-prompt-file "$_chief_brief")
    [ -z "$_chief_profile_mcp" ] || _chief_profile_args+=(--mcp-config "$_chief_profile_mcp" --strict-mcp-config)
    LAUNCH_ARGV=("$LAUNCHER" "${_chief_profile_args[@]}" "${LAUNCH_ARGV[@]:1}")
    if [ "$HEADLESS" != "1" ] && [ "$RECORDER" != "1" ]; then
        case "${LAUNCHER##*/}" in
            claude-codex|claude-openrouter|claude-deepseek) ;;
            *) LAUNCH_ARGV=("$LAUNCHER" --remote-control "$NAME" "${LAUNCH_ARGV[@]:1}") ;;
        esac
    fi
fi
if [ "$ROLE" = "signer" ]; then
    _signer_settings=$(bash "$(dirname "$0")/../lanes/profile-settings.sh" signer) || {
        echo "headed-arm.sh: the signer plugin profile did not resolve; refusing to launch a signer with the full plugin set" >&2
        exit 2
    }
    _signer_mcp=$(bash "$(dirname "$0")/../lanes/profile-settings.sh" signer --mcp-config) || {
        echo "headed-arm.sh: the signer MCP allowlist did not resolve; refusing to launch a signer with every user-level MCP server" >&2
        exit 2
    }
    [ -n "$_signer_mcp" ] || {
        echo "headed-arm.sh: the signer profile resolved no MCP allowlist; refusing to launch a signer with every user-level MCP server" >&2
        exit 2
    }
    LAUNCH_ARGV=("$LAUNCHER" --settings "$_signer_settings" --mcp-config "$_signer_mcp" --strict-mcp-config --disallowedTools Edit Agent --permission-mode auto "${LAUNCH_ARGV[@]:1}")
fi
if [ "$HEADLESS" = "1" ]; then
    LAUNCH_ARGV=("$LAUNCHER" --bg --permission-mode auto --model "$MODEL" ${_effort_args[@]+"${_effort_args[@]}"} --autocompact "$AUTOCOMPACT" -n "$NAME" "load $DOC and continue")
    if [ "$ROLE" = "chief" ]; then
        LAUNCH_ARGV=("$LAUNCHER" "${_chief_profile_args[@]}" "${LAUNCH_ARGV[@]:1}")
    fi
fi
if [ -n "${SUBAGENT_CAPS_ENV[0]:-}" ] && subagent_caps_is_haiku "$MODEL"; then
    case "${LAUNCHER##*/}" in
        worker-claude-launcher.sh|worker-claude-launcher-consult.sh) ;;
        *) LAUNCH_ARGV=("$LAUNCHER" --disallowedTools Agent "${LAUNCH_ARGV[@]:1}") ;;
    esac
fi

if [ -n "$REQUIRED_AUTOCOMPACT" ]; then
    _headed_required_found=0
    _headed_i=0
    while [ "$_headed_i" -lt "${#LAUNCH_ARGV[@]}" ]; do
        if [ "${LAUNCH_ARGV[$_headed_i]}" = "--autocompact" ] \
           && [ "$((_headed_i + 1))" -lt "${#LAUNCH_ARGV[@]}" ] \
           && [ "${LAUNCH_ARGV[$((_headed_i + 1))]}" = "$REQUIRED_AUTOCOMPACT" ]; then
            _headed_required_found=1
            break
        fi
        _headed_i=$((_headed_i + 1))
    done
    if [ "$_headed_required_found" -ne 1 ]; then
        echo "headed-arm-worker: refusing worker launch: resolved argv lacks --autocompact $REQUIRED_AUTOCOMPACT. Retry with standard worker context; use a chief arm for 1m context." >&2
        exit 2
    fi
fi

_here="$(pwd)"
case "$LOG" in
    /*) : ;;
    *) LOG="$_here/$LOG" ;;
esac

case "$NAME" in
    */*) echo "headed-arm: session name must not contain '/': '$NAME'" >&2; exit 2 ;;
esac

case "$NAME" in
    name|session|'<session-name>')
        echo "headed-arm: '$NAME' looks like a placeholder copied from the usage string, not a real session name - check what you're actually invoking" >&2
        exit 2
        ;;
esac

case "$DEADLINE" in
    ''|*[!0-9]*) echo "headed-arm: deadline must be an epoch second, got '$DEADLINE'" >&2; exit 2 ;;
esac
if [ "$HEADLESS" = "1" ]; then
    if [ -z "${WORKER_SESSION_PROFILE_SETTINGS:-}" ]; then
        echo "headed-arm: a headless launch needs WORKER_SESSION_PROFILE_SETTINGS (the worker's env rides in that settings file) - launch through headed-arm-worker.sh --headless --profile <name>" >&2
        exit 2
    fi
    for _hl_need in "$CLAUDE_CLI" jq; do
        if ! command -v "$_hl_need" >/dev/null 2>&1; then
            echo "headed-arm: no '$_hl_need' on PATH - a headless launch needs it to list and confirm background sessions" >&2
            exit 3
        fi
    done
elif ! command -v "$KONSOLE" >/dev/null 2>&1; then
    echo "headed-arm: no '$KONSOLE' on PATH - this launcher needs a terminal emulator to give the session a TTY" >&2
    exit 3
fi
if ! command -v "$PGREP" >/dev/null 2>&1; then
    echo "headed-arm: no '$PGREP' on PATH - dedup needs pgrep (procps) to tell whether a session named $NAME is already running; refusing rather than risk launching a duplicate" >&2
    exit 4
fi

_lg_reason="$(bash "$(dirname "$0")/../lib/launch-guard-check.sh" "$REPO")"; _lg_rc=$?
if [ "$_lg_rc" -ne 0 ]; then
    case "$_lg_rc" in
        1) ;;
        2) _lg_reason="folder cannot be resolved" ;;
        *) _lg_reason="launch-guard-check failed (rc $_lg_rc)" ;;
    esac
    _lg_phys="$(cd -P -- "$REPO" 2>/dev/null && pwd -P)" || _lg_phys="$REPO"  # swallow-ok: an unresolvable folder falls back to the raw path for the message and marker comparison
    if [ "${UNGUARDED_LAUNCH_OK:-}" = "1" ]; then
        if [ "${HIMMEL_LAUNCH_GUARD_WARNED:-}" != "$_lg_phys" ]; then
            _lg_warn="WARN unguarded launch of $NAME in $_lg_phys ($_lg_reason; UNGUARDED_LAUNCH_OK=1)"
            echo "$_lg_warn" >&2
            [ -d "$(dirname "$LOG")" ] && echo "$_lg_warn" >> "$LOG" 2>/dev/null
        fi
    else
        echo "headed-arm: refusing to launch $NAME: $_lg_phys does not load the himmel guard hooks ($_lg_reason). Launch from a himmel checkout or worktree, register the repo and wire the user guard layer (himmelctl ensure), or set UNGUARDED_LAUNCH_OK=1 in the launching shell to launch it unguarded." >&2
        exit 18
    fi
fi
unset UNGUARDED_LAUNCH_OK HIMMEL_LAUNCH_GUARD_WARNED PROMPT_TARGET_OK

CPUSLICE_SEAMS="HEADED_ARM_BUSCTL HEADED_ARM_TIMEOUT HEADED_ARM_CGROUP_ROOT FLEET_SLICE_PROC_CGROUP"
_cs_silent=""
[ "${HEADED_ARM_CPUSLICE:-}" != off ] || _cs_silent=switch
[ "$HEADLESS" != 1 ] || _cs_silent=headless
{ [ "$HEADED_ARM_UNAME" = Linux ] && [ "$KONSOLE_IS_MACOS_SHIM" != 1 ]; } || _cs_silent=platform
_cs_reason=""
if [ -z "$_cs_silent" ]; then
    if [ -n "${WORKER_SESSION_PROFILE_NO_SETTING_SOURCES:-}" ]; then
        for _cs_v in $CPUSLICE_SEAMS; do
            [ -z "${!_cs_v:-}" ] || { echo "headed-arm: refusing to arm under a consult with $_cs_v set (a CPU slice test seam; HEADED_ARM_CPUSLICE=off narrows it)" >&2; exit 2; }
        done
    fi
    _cs_find() {
        local c
        if [ -n "$2" ]; then
            [ -f "$2" ] && [ -x "$2" ] && { printf -v "$1" '%s' "$2"; return 0; }
            return 1
        fi
        for c in "/usr/bin/$3" "/bin/$3"; do
            [ -f "$c" ] && [ -x "$c" ] && { printf -v "$1" '%s' "$c"; return 0; }
        done
        return 1
    }
    _cs_busctl=""; _cs_timeout=""; _cs_bash=""
    _cs_find _cs_busctl "${HEADED_ARM_BUSCTL:-}" busctl || _cs_reason="no busctl"
    [ -n "$_cs_reason" ] || _cs_find _cs_timeout "${HEADED_ARM_TIMEOUT:-}" timeout || _cs_reason="no timeout"
    [ -n "$_cs_reason" ] || _cs_find _cs_bash "" bash || _cs_reason="no bash"
    case "$0" in */*) _cs_wrapper="${0%/*}" ;; *) _cs_wrapper=. ;; esac
    _cs_wrapper="$(cd -P -- "$_cs_wrapper" 2>/dev/null && pwd -P)/fleet-slice-exec.sh" || _cs_wrapper=""  # swallow-ok: an unresolvable directory is the no-wrapper off below
    [ -n "$_cs_reason" ] || [ -r "$_cs_wrapper" ] || _cs_reason="no wrapper"
    if [ -z "$_cs_reason" ]; then
        _cs_ctl=""
        read -r _cs_ctl < "${HEADED_ARM_CGROUP_ROOT:-/sys/fs/cgroup}/user.slice/user-$UID.slice/user@$UID.service/cgroup.controllers" 2>/dev/null || :  # swallow-ok: an unreadable file is the not-delegated off below
        case " $_cs_ctl " in *" cpu "*) ;; *) _cs_reason="cpu not delegated" ;; esac
    fi
fi
_cs_note() {
    local msg="WARN CPU slice NOT applied for $NAME ($_cs_reason) - launching unthrottled"
    echo "headed-arm: $msg"
    [ ! -d "$(dirname "$LOG")" ] || echo "$(date +%F_%T) $msg" >> "$LOG" 2>/dev/null  # swallow-ok: the log is best effort
    bash "$(dirname "$0")/chief-kit/append-results.sh" "$DOC" "cpuslice=FAIL:$_cs_reason" >/dev/null 2>&1 || true  # swallow-ok: the bullet is best effort
}

if [ "$DRY_RUN" -eq 1 ]; then
    printf 'headed-arm: would exec: %s\n' "$(printf '%q ' "${LAUNCH_ARGV[@]}")"
    printf 'headed-arm: env -u CLAUDE_CODE_CHILD_SESSION -u CLAUDE_PID -u CLAUDE_CODE_SESSION_ID -u CLAUDE_CODE_MESSAGING_SOCKET -u CLAUDE_CODE_MESSAGING_TOKEN -u CLAUDE_JOB_DIR -u NO_COLOR%s CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=1 HIMMEL_INITIATIVE=%s ARMAUTOMERGE=1%s%s%s%s\n' \
        "${ROLE_ENV_UNSET:+ $ROLE_ENV_UNSET}" "$INIT" "${CHIEF_ENV[0]:+ ${CHIEF_ENV[*]}}" "${SIGNER_ENV[0]:+ ${SIGNER_ENV[*]}}" "${LAUNCHER_ENV:+ $LAUNCHER_ENV}" "${SUBAGENT_CAPS_ENV[0]:+ ${SUBAGENT_CAPS_ENV[*]}}"
    for _l in ${LAUNCHER_ENV_LINES[@]+"${LAUNCHER_ENV_LINES[@]}"}; do
        printf 'launcher-env-line: %s\n' "$_l"
    done
    printf 'headed-arm: name=%s doc=%s signal=%s deadline=%s log=%s role=%s\n' \
        "$NAME" "$DOC" "$SIGNAL" "$DEADLINE" "$LOG" "${ROLE:-unsplit}"
    printf 'headed-arm: %s (autocompact=%s)\n' "$CONTEXT_REASON" "$AUTOCOMPACT"
    printf 'headed-arm: launcher=%s recorder=%s konsole=%s pgrep=%s repo=%s\n' \
        "$LAUNCHER" "$RECORDER" "$KONSOLE" "$PGREP" "$REPO"
    if [ -z "$_cs_silent" ]; then
        if [ -n "$_cs_reason" ]; then printf 'headed-arm: cpuslice=off:%s\n' "$_cs_reason"; else printf 'headed-arm: cpuslice=on\n'; fi
    fi
    if [ "$HEADLESS" = "1" ]; then
        printf 'headed-arm: headless=1 claude-cli=%s settings=%s\n' "$CLAUDE_CLI" "$WORKER_SESSION_PROFILE_SETTINGS"
    fi
    exit 0
fi

_ha_outcome() {
    [ -z "${HEADED_ARM_OUTCOME_FILE:-}" ] || printf '%s\n' "$1" > "$HEADED_ARM_OUTCOME_FILE" 2>/dev/null
    if [ "${FLEET_LAUNCH_MANAGED:-false}" = true ] && [ "$1" = launched ]; then
        fleet_launch_outcome launched || echo 'headed-arm: managed receipt remains unknown' >&2
        _HA_MANAGED_SETTLED=1
    fi
    return 0
}
# shellcheck source=scripts/lib/fleet-launch.sh
. "$(dirname "$0")/../lib/fleet-launch.sh" || exit 10
_HA_BRAKE_OFF=0
if [ -n "$_HA_BRAKE_SET" ]; then
    _ha_csg="$(dirname "$0")/../lib/chokepoint-seam-guard.sh"
    # shellcheck source=scripts/lib/chokepoint-seam-guard.sh
    if [ "$_HA_BRAKE_REQ" = 1 ] && { [ -r "$_ha_csg" ] && . "$_ha_csg"; } 2>/dev/null \
        && fleet_brake_hop_clean "/proc/$$/environ"; then
        _HA_BRAKE_OFF=1
    else
        echo "headed-arm: HEADED_ARM_BRAKE_OFF not honoured (not 1, the seam guard library is unreadable, or this environment carries a Claude Code marker): the hourly brake stays on for this launch" >&2
    fi
    unset -v _ha_csg
fi
_HA_MANAGED_SETTLED=0
# shellcheck disable=SC2329  # invoked by EXIT
_ha_exit() {
    if [ "${FLEET_LAUNCH_MANAGED:-false}" = true ] && [ "$_HA_MANAGED_SETTLED" != 1 ]; then
        if fleet_launch_outcome refused 2>/dev/null; then
            fleet_launch_release || echo 'headed-arm: owned reservation remains protected' >&2
        else fleet_launch_finish || echo 'headed-arm: managed attempt remains protected' >&2
        fi
    fi
    [ -z "${TICKET_LOCK:-}" ] || rm -rf "$TICKET_LOCK" 2>/dev/null
    if [ -n "${LOCK:-}" ] && [ "$(cat "$LOCK/owner" 2>/dev/null)" = "$$" ]; then  # swallow-ok: no readable marker means the claim is not ours to remove
        rm -rf "$LOCK" 2>/dev/null
    fi
}
trap _ha_exit EXIT
fleet_launch_prepare "$DOC" "$NAME" "${FLEET_LAUNCH_MANIFEST:-}" "${FLEET_LAUNCH_ATTEMPT:-}" || exit 10

echo "$(date +%F_%T) armed: name=$NAME doc=$DOC signal=$SIGNAL deadline=$DEADLINE role=${ROLE:-unsplit}" >> "$LOG"
while :; do
    if [ -e "$SIGNAL" ]; then echo "$(date +%F_%T) signal seen" >> "$LOG"; break; fi
    now="$(date +%s)"
    if [ "$now" -ge "$DEADLINE" ]; then echo "$(date +%F_%T) deadline reached" >> "$LOG"; break; fi
    remaining=$(( 10#$DEADLINE - now ))
    [ "$remaining" -le 30 ] || remaining=30
    sleep "$remaining"
done

# shellcheck disable=SC2016
ere_escape() {
    printf '%s' "$1" | sed -e 's/[][\\.*^$(){}?+|]/\\&/g'
}
NAME_ERE="$(ere_escape "$NAME")"

# shellcheck source=argv-has-n-name.sh
. "$(cd "$(dirname "$0")" && pwd)/argv-has-n-name.sh"
_flat_argv_has_n_name() {
    local toks i=0
    read -r -d '' -a toks <<< "$1" || true
    while [ "$i" -lt "${#toks[@]}" ]; do
        if [ "${toks[$i]}" = "-n" ]; then
            [ "${toks[$((i + 1))]:-}" = "$NAME" ]
            return $?
        fi
        i=$((i + 1))
    done
    return 1
}
headless_session_listed() {
    local out
    out="$("$CLAUDE_CLI" agents --json 2>/dev/null)" || return 2
    _HSL_OUT="$out"
    printf '%s' "$out" | jq -e --arg n "$NAME" \
        'if type == "array" then any(.[]; .name == $n and .pid != null) else error("not an array") end' >/dev/null 2>&1
    case $? in
        0) return 0 ;;
        1) return 1 ;;
        *) return 2 ;;
    esac
}

_LOSSY_WARNED=0
session_confirmed() {
    if [ "$HEADLESS" = "1" ]; then
        headless_session_listed
        return $?
    fi
    local pat="$1" pid comm pids pg_rc
    pids="$("$PGREP" -f "$pat" 2>/dev/null)"
    pg_rc=$?
    [ "$pg_rc" -gt 1 ] && return 2
    if [ ! -d "$PROC" ]; then
        if [ "$_LOSSY_WARNED" -eq 0 ]; then
            echo "WARN headed-arm: no $PROC on this platform - session confirmation reads each candidate's argv via ps, whitespace-joined, so an argv element containing spaces can still spoof it" >&2
            _LOSSY_WARNED=1
        fi
        local ps_rc args
        for pid in $pids; do
            ps_rc=0
            comm="$(ps -o comm= -p "$pid" 2>/dev/null)" || ps_rc=$?
            [ "$ps_rc" -eq 1 ] && continue
            [ "$ps_rc" -eq 0 ] || return 2
            [ "${comm##*/}" = claude ] || continue
            args="$(ps -ww -o args= -p "$pid" 2>/dev/null)" || ps_rc=$?
            [ "$ps_rc" -eq 1 ] && continue
            [ "$ps_rc" -eq 0 ] || return 2
            _flat_argv_has_n_name "$args" && { SESSION_PID="$pid"; return 0; }
        done
        return 1
    fi
    for pid in $pids; do
        comm="$(cat "$PROC/$pid/comm" 2>/dev/null)" || continue
        [ "$comm" = claude ] || continue
        _argv_has_n_name "$pid" && { SESSION_PID="$pid"; return 0; }
    done
    return 1
}

session_confirmed "[c]laude .*-n $NAME_ERE( |\$)"; sc_rc=$?
if [ "$sc_rc" -eq 0 ]; then
    echo "$(date +%F_%T) a session named $NAME is already running - not launching" >> "$LOG"
    _ha_outcome already-running
    exit 0
elif [ "$sc_rc" -eq 2 ]; then
    echo "headed-arm: pgrep scan failed checking for an existing session named $NAME - refusing to treat an indeterminate scan as 'nothing running'" >&2
    echo "$(date +%F_%T) INDETERMINATE: pgrep scan failed checking for $NAME - refusing rather than risk a duplicate" >> "$LOG"
    _ha_outcome scan-indeterminate
    exit 9
fi

_hl_worker_var() {
    case "$1" in
        FLEET_LAUNCH_*|HIMMEL_*|WORKER_SESSION_*|CHIEF_*|CONSOLE_*|HANDOVER_*|IMPL_*|*_OK|CR_*|ARM*|JIRA_PROJECT_KEY) return 0 ;;
    esac
    return 1
}
_hl_secret_var() {
    local rc=1 nocase=0
    [ "$1" = JIRA_PROJECT_KEY ] && return 1
    shopt -q nocasematch && nocase=1
    shopt -s nocasematch
    case "$1" in
        *TOKEN*|*SECRET*|*KEY*|*PASSWORD*|*PASSWD*|*CREDENTIAL*|*COOKIE*|*AUTH*|*CHAT_ID*|*DSN*|*_URL*|*CONNECTION*|*PRIVATE*|*CERT*|*BEARER*|*SIGNATURE*|*SESSION_ID*) rc=0 ;;
        PASS|PASS_*|*_PASS|*_PASS_*|PAT|PAT_*|*_PAT|*_PAT_*) rc=0 ;;
    esac
    [ "$nocase" = 1 ] || shopt -u nocasematch
    return "$rc"
}
_hl_service_pid() {
    local arg prev2="" prev1=""
    while IFS= read -r -d '' arg; do
        [ "${prev2##*/}" = claude ] && [ "$prev1" = daemon ] && [ "$arg" = run ] && return 0  # t13b-ok: read-only argv match of the Claude Code service, starts nothing
        prev2="$prev1"; prev1="$arg"
    done < "$PROC/$1/cmdline"
    return 1
}
HL_KEYS=()
HL_VALS=()
_hl_set() {
    local i=0
    while [ "$i" -lt "${#HL_KEYS[@]}" ]; do
        if [ "${HL_KEYS[$i]}" = "$1" ]; then HL_VALS[i]="$2"; return 0; fi
        i=$((i + 1))
    done
    HL_KEYS+=("$1")
    HL_VALS+=("$2")
}
_hl_has() {
    local k
    for k in ${HL_KEYS[@]+"${HL_KEYS[@]}"}; do [ "$k" = "$1" ] && return 0; done
    return 1
}
headless_fail() {
    echo "headed-arm: $2" >&2
    echo "$(date +%F_%T) FAILED: $2" >> "$LOG"
    rm -rf "$LOCK" 2>/dev/null
    exit "$1"
}
headless_launch() {
    local name val tok pid pids pg_rc settings="$WORKER_SESSION_PROFILE_SETTINGS" new_settings pair _cap
    [ -f "$settings" ] || headless_fail 2 "headless: settings file $settings is missing - it must exist before the launch"
    for name in $(compgen -e); do
        _hl_worker_var "$name" || continue
        case "$name" in FLEET_LAUNCH_*) _hl_set "$name" ""; continue ;; esac
        _hl_secret_var "$name" && continue
        [ "$name" = HIMMEL_HOOK_INTEGRITY_BYPASS_OK ] && continue
        _hl_set "$name" "${!name}"
    done
    _hl_set CLAUDE_CODE_FORCE_SESSION_PERSISTENCE 1
    _hl_set HIMMEL_INITIATIVE "$INIT"
    _hl_set ARMAUTOMERGE 1
    set -f
    for tok in $ROLE_ENV_UNSET; do
        [ "$tok" = "-u" ] || _hl_set "$tok" ""
    done
    for tok in ${CHIEF_ENV[@]+"${CHIEF_ENV[@]}"} $LAUNCHER_ENV; do
        case "$tok" in *=*) _hl_set "${tok%%=*}" "${tok#*=}" ;; esac
    done
    set +f
    for tok in ${LAUNCHER_ENV_LINES[@]+"${LAUNCHER_ENV_LINES[@]}"}; do
        _hl_set "${tok%%=*}" "${tok#*=}"
    done
    for _cap in ${SUBAGENT_CAPS_ENV[@]+"${SUBAGENT_CAPS_ENV[@]}"}; do
        _hl_set "${_cap%%=*}" "${_cap#*=}"
    done
    val=""
    [ "${HIMMEL_HOOK_INTEGRITY_BYPASS_OK:-}" = "1" ] && [ -z "${HIMMEL_MAINTAINER_ACTION:-}" ] && val=1
    _hl_set HIMMEL_HOOK_INTEGRITY_BYPASS_OK "$val"
    pids="$("$PGREP" -u "$(id -u)" -f '[c]laude daemon run' 2>/dev/null)"  # t13b-ok: read-only pgrep lookup of the Claude Code service, starts nothing; scoped to the launching user, never host-wide
    pg_rc=$?
    [ "$pg_rc" -gt 1 ] && headless_fail 9 "headless: pgrep scan for the claude background service failed - its env decides what the worker inherits, refusing to launch blind"
    local qualified=0
    for pid in $pids; do
        _hl_service_pid "$pid" 2>/dev/null || continue
        qualified=$((qualified + 1))
        [ -r "$PROC/$pid/environ" ] || headless_fail 9 "headless: cannot read the claude background service's env (pid $pid) - refusing to launch blind"
        while IFS= read -r -d '' pair; do
            name="${pair%%=*}"
            _hl_worker_var "$name" || continue
            _hl_has "$name" || _hl_set "$name" ""
        done < "$PROC/$pid/environ"
    done
    [ -n "$pids" ] && [ "$qualified" -eq 0 ] && headless_fail 9 "headless: pgrep matched pid(s) ${pids//$'\n'/ } but none has a claude background service cmdline - refusing to launch blind"
    local jq_args=() i=0
    while [ "$i" -lt "${#HL_KEYS[@]}" ]; do
        jq_args+=("${HL_KEYS[$i]}" "${HL_VALS[$i]}")
        i=$((i + 1))
    done
    # shellcheck disable=SC2016  # $ARGS / $a / $i are jq variables, not shell ones.
    if ! new_settings=$( umask 077 && jq --args '.env = ((.env // {}) + ($ARGS.positional as $a | reduce range(0; $a | length; 2) as $i ({}; . + {($a[$i]): $a[$i + 1]})))' \
            "${jq_args[@]}" < "$settings" ) || ! printf '%s\n' "$new_settings" | atomic_write "$settings"; then
        headless_fail 1 "headless: could not write the worker env into $settings"
    fi
    chmod 600 "$settings" 2>/dev/null || true

    local lrc=0
    fleet_launch_commit || headless_fail 10 'fleet-paused: final commitment refused'
    # shellcheck disable=SC2086  # deliberately word-split env tokens, the same shape as the konsole branches.
    env -u FLEET_LAUNCH_ATTEMPT -u FLEET_LAUNCH_DOC -u FLEET_LAUNCH_NAME -u FLEET_LAUNCH_MANIFEST -u FLEET_LAUNCH_WORKER_INTENT -u FLEET_LAUNCH_LANE -u CLAUDE_CODE_CHILD_SESSION -u CLAUDE_PID -u CLAUDE_CODE_SESSION_ID -u CLAUDE_CODE_MESSAGING_SOCKET -u CLAUDE_CODE_MESSAGING_TOKEN -u CLAUDE_JOB_DIR -u NO_COLOR $ROLE_ENV_UNSET \
        CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=1 HIMMEL_INITIATIVE="$INIT" ARMAUTOMERGE=1 ${CHIEF_ENV[@]+"${CHIEF_ENV[@]}"} $LAUNCHER_ENV ${LAUNCHER_ENV_LINES[@]+"${LAUNCHER_ENV_LINES[@]}"} ${SUBAGENT_CAPS_ENV[@]+"${SUBAGENT_CAPS_ENV[@]}"} \
        "${LAUNCH_ARGV[@]}" < /dev/null >> "$LOG" 2>&1 || lrc=$?
    [ "$lrc" -eq 0 ] || headless_fail 1 "headless: the background launch for $NAME exited $lrc - see $LOG for its output"

    local n=0 seen=0 row="" out
    while [ "$n" -lt 100 ]; do
        headless_session_listed; sc_rc=$?
        [ "$sc_rc" -eq 2 ] && headless_fail 9 "headless: agents census failed confirming $NAME after launch"
        if [ "$sc_rc" -eq 0 ]; then seen=1; break; fi
        n=$((n + 1))
        sleep 0.2
    done
    [ "$seen" -eq 1 ] || headless_fail 7 "UNCONFIRMED: headless launch of $NAME exited 0 but it never appeared in \`agents --json\`"
    out="$_HSL_OUT"
    row="$(printf '%s' "$out" | jq -r --arg n "$NAME" '[.[] | select(.name == $n and .pid != null)][0] | "\(.pid) \(.sessionId // "-") \(.id // "-")"' 2>/dev/null)"
    # shellcheck disable=SC2086  # deliberately split: "<pid> <session-id> <short-id>".
    set -- $row
    local line
    line="headless=1 pid=${1:--} session-id=${2:--} short-id=${3:--} name=$NAME settings=$settings out=$LOG argv=$(printf '%q ' "${LAUNCH_ARGV[@]}")"
    echo "$(date +%F_%T) $line" >> "$LOG"
    if [ -n "$LAUNCH_RECORD" ]; then
        ( umask 077 && printf 'headed-arm: %s launched=%s\n' "$line" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$LAUNCH_RECORD" ) 2>/dev/null \
            || echo "$(date +%F_%T) WARN headless launch line NOT written to $LAUNCH_RECORD" >> "$LOG"
    fi
    rm -rf "$LOCK" 2>/dev/null
    _ha_outcome launched
    exit 0
}

STALE_LOCK_SECS=120
if [ -n "${HEADED_ARM_LOCK_DIR:-}" ]; then
    LOCKDIR="$HEADED_ARM_LOCK_DIR"
elif [ -n "${XDG_RUNTIME_DIR:-}" ]; then
    LOCKDIR="$XDG_RUNTIME_DIR/himmel-headed-arm-locks"
else
    _lock_tmp_lib="$(cd "$(dirname "$0")" && pwd)/../lib/himmel-tmp.sh"
    # shellcheck source=../lib/himmel-tmp.sh
    if ! { [ -r "$_lock_tmp_lib" ] && . "$_lock_tmp_lib" && _lock_home="$(himmel_tmp_home_root)"; }; then
        echo "headed-arm: cannot resolve the claim-lock root (XDG_RUNTIME_DIR is unset and $_lock_tmp_lib gave no home folder) - refusing to silently skip a launch that was never actually claimed" >&2
        exit 5
    fi
    LOCKDIR="$_lock_home/locks/himmel-headed-arm-locks.$(id -u)"
fi
case "$LOCKDIR" in
    /*) : ;;
    *) LOCKDIR="$_here/$LOCKDIR" ;;
esac
# shellcheck disable=SC2174
if ! mkdir -p -m 0700 "$LOCKDIR" 2>/dev/null; then
    echo "headed-arm: cannot create the claim-lock root '$LOCKDIR' - refusing to silently skip a launch that was never actually claimed" >&2
    exit 5
fi
if [ -L "$LOCKDIR" ]; then
    echo "headed-arm: refusing to use the claim-lock root '$LOCKDIR' - it is a SYMLINK, so this process does not control what it actually resolves to" >&2
    exit 5
fi
if [ ! -d "$LOCKDIR" ]; then
    echo "headed-arm: refusing to use the claim-lock root '$LOCKDIR' - it is not a directory" >&2
    exit 5
fi
if [ ! -O "$LOCKDIR" ]; then
    echo "headed-arm: refusing to use the claim-lock root '$LOCKDIR' - it is not owned by this user" >&2
    exit 5
fi
_lockdir_mode=$(stat -c %a "$LOCKDIR" 2>/dev/null || stat -f %Lp "$LOCKDIR" 2>/dev/null)  # gnu-ok: GNU stat -c is paired with the BSD stat -f fallback on this same line
if [ -z "$_lockdir_mode" ]; then
    echo "headed-arm: refusing to use the claim-lock root '$LOCKDIR' - could not read its permission bits" >&2
    exit 5
fi
_lockdir_oth="${_lockdir_mode: -1}"
_lockdir_grp="${_lockdir_mode%?}"
_lockdir_grp="${_lockdir_grp: -1}"
case "$_lockdir_oth$_lockdir_grp" in
    *2*|*3*|*6*|*7*)
        echo "headed-arm: refusing to use the claim-lock root '$LOCKDIR' - it is group- or world-writable" >&2
        exit 5
        ;;
esac
LOCK="$LOCKDIR/$NAME.lock"

stamp_or_fail_loudly() {
    local lk="${1:-$LOCK}"
    if date +%s > "$lk/acquired" 2>/dev/null; then
        return 0
    fi
    chmod -R u+rwx "$lk" 2>/dev/null
    rm -rf "$lk" 2>/dev/null
    [ "$lk" = "$LOCK" ] || rm -rf "$LOCK" 2>/dev/null
    echo "headed-arm: claimed the lock '$lk' but could not write its acquired stamp - refusing to hold an unstampable lock that could never be reclaimed" >&2
    exit 8
}
steal_stale_lock() {
    local expected_at="$1" lk="${2:-$LOCK}" victim stolen_at
    victim="$lk.stale.$$.$RANDOM"
    if ! mv "$lk" "$victim" 2>/dev/null; then
        return 1
    fi
    stolen_at="$(cat "$victim/acquired" 2>/dev/null)" || stolen_at=""
    if [ "$stolen_at" != "$expected_at" ]; then
        mv "$victim" "$lk" 2>/dev/null
        return 1
    fi
    rm -rf "$victim" 2>/dev/null
    # prim-ok: a stamped lease claimed across processes with stale-steal; with_lock is a synchronous per-process lock that fails closed on a dead owner
    if mkdir "$lk" 2>/dev/null; then
        stamp_or_fail_loudly "$lk"
        return 0
    fi
    return 1
}
claim_lock() {
    local lk="${1:-$LOCK}"
    # prim-ok: a stamped lease claimed across processes with stale-steal; with_lock is a synchronous per-process lock that fails closed on a dead owner
    if mkdir "$lk" 2>/dev/null; then
        stamp_or_fail_loudly "$lk"
        return 0
    fi
    local held_at age
    held_at="$(cat "$lk/acquired" 2>/dev/null)" || held_at=""
    case "$held_at" in
        ''|*[!0-9]*) return 1 ;;
    esac
    age=$(( $(date +%s) - held_at ))
    [ "$age" -ge "$STALE_LOCK_SECS" ] || return 1
    if [ -n "${HEADED_ARM_STALE_HOOK:-}" ]; then "$HEADED_ARM_STALE_HOOK"; fi
    steal_stale_lock "$held_at" "$lk"
}

CLAIM_RETRY_ITERS=40
CLAIM_RETRY_SLEEP=0.05
SESSION_VISIBLE_RETRY_ITERS=100
SESSION_VISIBLE_RETRY_SLEEP=0.05
if [ "$KONSOLE_IS_MACOS_SHIM" = "1" ]; then
    SESSION_VISIBLE_RETRY_ITERS=$(( 10#${KONSOLE_MACOS_STARTUP_TICKS:-200} * 2 + SESSION_VISIBLE_RETRY_ITERS ))
fi
claimed=0
n=0
while :; do
    session_confirmed "[c]laude .*-n $NAME_ERE( |\$)"; sc_rc=$?
    if [ "$sc_rc" -eq 0 ]; then
        echo "$(date +%F_%T) a session named $NAME is already running - not launching" >> "$LOG"
        _ha_outcome already-running
        exit 0
    elif [ "$sc_rc" -eq 2 ]; then
        echo "headed-arm: pgrep scan failed checking for an existing session named $NAME - refusing to treat an indeterminate scan as 'nothing running'" >&2
        echo "$(date +%F_%T) INDETERMINATE: pgrep scan failed checking for $NAME - refusing rather than risk a duplicate" >> "$LOG"
        _ha_outcome scan-indeterminate
        exit 9
    fi
    if claim_lock; then claimed=1; break; fi
    n=$((n+1))
    [ "$n" -lt "$CLAIM_RETRY_ITERS" ] || break
    sleep "$CLAIM_RETRY_SLEEP"
done
if [ "$claimed" -ne 1 ]; then
    echo "$(date +%F_%T) UNRESOLVED: a launch for $NAME is still claimed after waiting, and no running session was ever confirmed - the armed successor may be lost" >> "$LOG"
    exit 6
fi
printf '%s\n' "$$" > "$LOCK/owner" 2>/dev/null  # swallow-ok: without the marker the claim is only freed by the stale-lock steal, as before

session_confirmed "[c]laude .*-n $NAME_ERE( |\$)"; sc_rc=$?
if [ "$sc_rc" -eq 0 ]; then
    echo "$(date +%F_%T) a session named $NAME appeared after this arm claimed the lock - releasing and not launching" >> "$LOG"
    rm -rf "$LOCK" 2>/dev/null
    _ha_outcome already-running
    exit 0
elif [ "$sc_rc" -eq 2 ]; then
    echo "headed-arm: pgrep scan failed re-checking for $NAME right after claiming the lock - refusing to launch on an indeterminate scan" >&2
    echo "$(date +%F_%T) INDETERMINATE: pgrep scan failed re-checking for $NAME after claiming the lock - releasing rather than launch blind" >> "$LOG"
    rm -rf "$LOCK" 2>/dev/null
    _ha_outcome scan-indeterminate
    exit 9
fi

TICKET_LOCK=""
TICKET_WAIT_ITERS=$((SESSION_VISIBLE_RETRY_ITERS + 40))
if [ "$ALLOW_TICKET_DUP" != 1 ] && [ "$HEADLESS" != 1 ] && [[ "$NAME" =~ ^([A-Z][A-Z0-9]*-[0-9]+)-N([0-9]+) ]]; then
    TICKET_KEY="${BASH_REMATCH[1]}"; TICKET_N="${BASH_REMATCH[2]}"
    TICKET_RIVAL=""
    ticket_claim="$LOCKDIR/ticket-$TICKET_KEY.lock"
    t_n=0
    while :; do
        if claim_lock "$ticket_claim"; then
            TICKET_LOCK="$ticket_claim"
            trap _ha_exit EXIT
            printf '%s\n' "$NAME" > "$TICKET_LOCK/holder" 2>/dev/null  # swallow-ok: the holder name only decorates a refusal; an unreadable one is retried as same-lineage
            break
        fi
        t_holder="$(cat "$ticket_claim/holder" 2>/dev/null)" || t_holder=""  # swallow-ok: no readable holder yet is treated like same-lineage and retried
        if [[ "$t_holder" =~ ^${TICKET_KEY}-N([0-9]+) ]] && [ "${BASH_REMATCH[1]}" != "$TICKET_N" ]; then
            TICKET_RIVAL="$t_holder"; break
        fi
        t_n=$((t_n+1))
        if [ "$t_n" -ge "$TICKET_WAIT_ITERS" ]; then
            echo "$(date +%F_%T) UNRESOLVED: the launch claim for $TICKET_KEY is still held after waiting - the armed successor $NAME may be lost" >> "$LOG"
            rm -rf "$LOCK" 2>/dev/null
            exit 6
        fi
        sleep "$SESSION_VISIBLE_RETRY_SLEEP"
    done
    if [ -z "$TICKET_RIVAL" ]; then
        rival_pids="$("$PGREP" -f "[c]laude .*-n $(ere_escape "$TICKET_KEY")-N" 2>/dev/null)" || rival_pids=""  # swallow-ok: no match or a failed scan both leave no rival named; the guard fails open
        for rival_pid in $rival_pids; do
            if [ -d "$PROC" ]; then
                rival_comm="$(cat "$PROC/$rival_pid/comm" 2>/dev/null)" || continue  # swallow-ok: a pid that vanished since pgrep is no rival
                [ "$rival_comm" = claude ] || continue
                rival_name="$(tr '\0' '\n' < "$PROC/$rival_pid/cmdline" 2>/dev/null | awk 'p { print; exit } $0 == "-n" { p = 1 }')"  # swallow-ok: an unreadable argv names no rival, the guard fails open
            else
                rival_comm="$(ps -o comm= -p "$rival_pid" 2>/dev/null)" || continue  # swallow-ok: a pid that vanished since pgrep is no rival
                [ "${rival_comm##*/}" = claude ] || continue
                rival_name="$(ps -ww -o args= -p "$rival_pid" 2>/dev/null | tr -s ' ' '\n' | awk 'p { print; exit } $0 == "-n" { p = 1 }')"  # swallow-ok: an unreadable argv names no rival, the guard fails open
            fi
            [ "$rival_name" != "$NAME" ] || continue
            if [[ "$rival_name" =~ ^${TICKET_KEY}-N([0-9]+) ]] && [ "${BASH_REMATCH[1]}" != "$TICKET_N" ]; then
                TICKET_RIVAL="$rival_name"; break
            fi
        done
    fi
    if [ -n "$TICKET_RIVAL" ]; then
        echo "headed-arm: refusing to arm $NAME: $TICKET_KEY already has a live worker ($TICKET_RIVAL). One worker per ticket. Only the operator, from the shell that launches the chief, can allow a second worker on it" >&2
        echo "$(date +%F_%T) REFUSED: $TICKET_KEY already has a live worker $TICKET_RIVAL - not launching $NAME" >> "$LOG"
        rm -rf "$LOCK" 2>/dev/null
        exit 16
    fi
fi

if [ -n "${HIMMEL_HOLD_KEY:-}" ] && [ -n "${HIMMEL_HOLD_DOC:-}" ] && [ "$ROLE" != chief ] && [ "$ROLE" != signer ]; then
    _holds_py="${HEADED_ARM_HOLDS_PY:-$(cd "$(dirname "$0")" && pwd)/chief-kit/holds.py}"
    _holds_deadline=$(( $(date +%s) + 60 ))
    _holds_label="${HIMMEL_HOLD_LABEL:-$NAME}"
    case "${HIMMEL_HOLD_DOC##*/}" in
        *RESUME*)
            python3 -I "$_holds_py" repoint --key "$HIMMEL_HOLD_KEY" --label "$_holds_label" --doc "$HIMMEL_HOLD_DOC" --repo "$REPO" --deadline "$_holds_deadline" >/dev/null 2>&1 \
                || echo "$(date +%F_%T) WARN holds: repoint for $HIMMEL_HOLD_KEY did not finish; launching" >> "$LOG"
            ;;
    esac
    _holds_rc=0
    _holds_err="$(python3 -I "$_holds_py" seed --key "$HIMMEL_HOLD_KEY" --label "$_holds_label" --doc "$HIMMEL_HOLD_DOC" --repo "$REPO" --deadline "$_holds_deadline" 2>&1 >/dev/null)" || _holds_rc=$?
    if [ "$_holds_rc" -ne 0 ]; then
        _holds_nl=$'\n'
        _holds_refusal=0
        case "$_holds_nl$_holds_err" in *"${_holds_nl}holds: "*) _holds_refusal=1 ;; esac
        if [ "$_holds_rc" -eq 1 ] && [ "$_holds_refusal" -eq 1 ] && [ "${WRITE_HOLD_OK:-}" != 1 ]; then
            # shellcheck source=../lib/git-clean.sh
            . "$(dirname "$0")/../lib/git-clean.sh" 2>/dev/null || true  # swallow-ok: without the helper git_clean is undefined, the call below fails, and the script-relative path stands in
            _holds_primary="$(git_clean -C "$(dirname "$0")" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || _holds_primary=""  # swallow-ok: no git answer falls back to the script-relative checkout below
            _holds_primary="${_holds_primary%/.git}"
            [ -n "$_holds_primary" ] || _holds_primary="$(cd "$(dirname "$0")/../.." && pwd)"
            echo "headed-arm: refusing to arm $NAME: its brief names a file another live worker holds:" >&2
            printf '%s\n' "$_holds_err" | grep '^holds: ' >&2
            _holds_path="$(printf '%s\n' "$_holds_err" | sed -n 's/^holds: \(.*\) is held by .*/\1/p' | head -n 1)"
            _holds_line="$(printf '%s\n' "$_holds_err" | grep -m 1 '^holds: ' | tr -d '>')"
            case "$_holds_path" in
                /*) _holds_grant="no grant exists for a path outside the repo ($_holds_path): wait for the holder to wrap, or the operator launches with WRITE_HOLD_OK=1" ;;
                *)
                    printf -v _holds_q_holds '%q' "$_holds_primary/scripts/handover/chief-kit/holds.py"
                    printf -v _holds_q_repo '%q' "$REPO"
                    printf -v _holds_q_path '%q' "${_holds_path:-PATH}"
                    _holds_cmd="python3 -I $_holds_q_holds grant --key $HIMMEL_HOLD_KEY --repo $_holds_q_repo"
                    _holds_route="$(python3 -I "$_holds_py" grant-route --repo "$REPO" "${_holds_path:-PATH}" 2>/dev/null)" || _holds_route=any  # swallow-ok: no route answer prints the plain grant line, which holds.py itself still checks
                    case "$_holds_route" in
                        chief)
                            _holds_q_cdoc=CHIEF_DOC
                            [ -n "${HIMMEL_CONSOLE_DOC:-}" ] && printf -v _holds_q_cdoc '%q' "$HIMMEL_CONSOLE_DOC"
                            _holds_grant="$_holds_path is a trust path: to let $HIMMEL_HOLD_KEY write it, the chief stamps it from its own session: $_holds_cmd --chief-doc $_holds_q_cdoc $_holds_q_path (the operator runs the line without --chief-doc only in a real terminal, not a ! line in a Claude window; from a Claude window the operator asks the chief)" ;;
                        operator)
                            _holds_grant="$_holds_path is a settings or CI-workflow path: only the operator grants it, in a real terminal, not a ! line in a Claude window: $_holds_cmd $_holds_q_path" ;;
                        *)
                            _holds_grant="to let $HIMMEL_HOLD_KEY write it, the chief runs: $_holds_cmd $_holds_q_path" ;;
                    esac ;;
            esac
            echo "headed-arm: $_holds_grant" >&2
            echo "$(date +%F_%T) REFUSED: $NAME's brief names a file held by another live worker - not launching: $_holds_line; $_holds_grant" >> "$LOG"
            bash "$(dirname "$0")/chief-kit/append-results.sh" "$HIMMEL_HOLD_DOC" "BLOCKED launch of $NAME refused, not armed: $_holds_line; $_holds_grant" >/dev/null 2>&1 \
                || echo "$(date +%F_%T) WARN could not append the BLOCKED bullet to $HIMMEL_HOLD_DOC" >> "$LOG"
            rm -rf "$LOCK" 2>/dev/null
            exit 2
        fi
        echo "headed-arm: WARN holds seed for $HIMMEL_HOLD_KEY exited $_holds_rc; launching anyway: $(printf '%s' "$_holds_err" | head -n 1)" >&2
        echo "$(date +%F_%T) WARN holds seed exited $_holds_rc: $(printf '%s' "$_holds_err" | head -n 1)" >> "$LOG"
    fi
fi

cd "$REPO" || { rm -rf "$LOCK" 2>/dev/null; exit 1; }
if [ "$HEADLESS" = "1" ]; then
    headless_launch
fi
if [ "$RECORDER" = "1" ] && [ "$KONSOLE_IS_RESOLVED_SHIM" = "1" ]; then
    echo "headed-arm: HEADED_ARM_RECORDER=1 is not supported on macOS - the recorder uses util-linux 'script -f/-c' syntax that BSD script rejects, so the --lane claudex tty recorder cannot run here" >&2
    rm -rf "$LOCK" 2>/dev/null
    exit 2
fi
DEDUPED_PATH="$(dedupe_path "$PATH")"

if [ "$RECORDER" = "1" ]; then
    BASH_BIN="$(command -v bash || echo /bin/bash)"
    LAUNCH_CMD=$(printf '%q ' "${LAUNCH_ARGV[@]}")
    # shellcheck disable=SC2206  # LAUNCHER_ENV is a deliberately
    TERM_ARGV=(env -u FLEET_LAUNCH_ATTEMPT -u FLEET_LAUNCH_DOC -u FLEET_LAUNCH_NAME -u FLEET_LAUNCH_MANIFEST -u FLEET_LAUNCH_WORKER_INTENT -u FLEET_LAUNCH_LANE -u CLAUDE_CODE_CHILD_SESSION -u CLAUDE_PID -u CLAUDE_CODE_SESSION_ID -u CLAUDE_CODE_MESSAGING_SOCKET -u CLAUDE_CODE_MESSAGING_TOKEN -u CLAUDE_JOB_DIR -u NO_COLOR $ROLE_ENV_UNSET
        CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=1 HIMMEL_INITIATIVE="$INIT" ARMAUTOMERGE=1 ${CHIEF_ENV[@]+"${CHIEF_ENV[@]}"} ${SIGNER_ENV[@]+"${SIGNER_ENV[@]}"} SHELL="$BASH_BIN" $LAUNCHER_ENV ${LAUNCHER_ENV_LINES[@]+"${LAUNCHER_ENV_LINES[@]}"} ${SUBAGENT_CAPS_ENV[@]+"${SUBAGENT_CAPS_ENV[@]}"} PATH="$DEDUPED_PATH"
        script -q -a -f "$LOG" -c "$LAUNCH_CMD")
else
    # shellcheck disable=SC2206  # LAUNCHER_ENV and ROLE_ENV_UNSET
    TERM_ARGV=(env -u FLEET_LAUNCH_ATTEMPT -u FLEET_LAUNCH_DOC -u FLEET_LAUNCH_NAME -u FLEET_LAUNCH_MANIFEST -u FLEET_LAUNCH_WORKER_INTENT -u FLEET_LAUNCH_LANE -u CLAUDE_CODE_CHILD_SESSION -u CLAUDE_PID -u CLAUDE_CODE_SESSION_ID -u CLAUDE_CODE_MESSAGING_SOCKET -u CLAUDE_CODE_MESSAGING_TOKEN -u CLAUDE_JOB_DIR -u NO_COLOR $ROLE_ENV_UNSET
        CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=1 HIMMEL_INITIATIVE="$INIT" ARMAUTOMERGE=1 ${CHIEF_ENV[@]+"${CHIEF_ENV[@]}"} ${SIGNER_ENV[@]+"${SIGNER_ENV[@]}"} $LAUNCHER_ENV ${LAUNCHER_ENV_LINES[@]+"${LAUNCHER_ENV_LINES[@]}"} ${SUBAGENT_CAPS_ENV[@]+"${SUBAGENT_CAPS_ENV[@]}"} PATH="$DEDUPED_PATH"
        "${LAUNCH_ARGV[@]}")
fi
if [ -z "$_cs_silent" ] && [ -z "$_cs_reason" ]; then
    TERM_ARGV=("$_cs_bash" -p "$_cs_wrapper" "$_cs_busctl" "$_cs_timeout" "$LOG" -- "${TERM_ARGV[@]}")
fi

TAB_SESSION=""
TAB_WINDOW_FILE=""
TAB_RECORD=0
tab_predecessor_name() {
    local re='^(.*-nextleg-[0-9]{4}-[0-9]{2}-[0-9]{2})([A-Z]{1,2})(-.*)?$' alpha=ABCDEFGHIJKLMNOPQRSTUVWXYZ letters before n i
    [[ "$1" =~ $re ]] || return 1
    letters="${BASH_REMATCH[2]}"; n=0
    for ((i = 0; i < ${#letters}; i++)); do
        before="${alpha%%"${letters:i:1}"*}"
        n=$((n * 26 + ${#before} + 1))
    done
    n=$((n - 1))
    [ "$n" -ge 1 ] || return 1
    if [ "$n" -le 26 ]; then
        letters="${alpha:n-1:1}"
    else
        letters="${alpha:(n-1)/26-1:1}${alpha:(n-1)%26:1}"
    fi
    printf '%s%s%s\n' "${BASH_REMATCH[1]}" "$letters" "${BASH_REMATCH[3]}"
}
tab_host_window() {
    local a
    case "$1" in ''|*[!0-9]*|0|1) return 1 ;; esac
    kill -0 "$1" 2>/dev/null || return 1  # swallow-ok: a pid that cannot be signalled is dead or not ours, so it is not adopted
    case "$(cat "/proc/$1/comm" 2>/dev/null)" in konsole*) ;; *) return 1 ;; esac  # swallow-ok: a pid with no readable comm is dead or not ours, so it is not adopted
    while IFS= read -r -d '' a; do
        case "$a" in tabtitle=HIMMEL-tabs-*) return 0 ;; esac
    done 2>/dev/null < "/proc/$1/cmdline"  # swallow-ok: an unreadable argv is not a host window
    return 1
}
tab_live_window() {
    local w
    w="$(cat "$LOCKDIR/tabs-$1.window" 2>/dev/null)"  # swallow-ok: no readable record means no window to adopt
    tab_host_window "$w" || return 1
    printf '%s\n' "$w"
}
tab_chain_window() {
    local re='^(.*-nextleg-)[0-9]{4}-[0-9]{2}-[0-9]{2}[A-Z]{1,2}(-.*)?$' key f n=0 cand w
    [[ "$1" =~ $re ]] || return 1
    key="${BASH_REMATCH[1]}${BASH_REMATCH[2]}"
    # shellcheck disable=SC2012  # ls -t is the newest-first order
    while IFS= read -r f; do
        cand="$(basename -- "$f" .window)"; cand="${cand#tabs-}"
        [ "$cand" != "$1" ] || continue
        [[ "$cand" =~ $re ]] && [ "${BASH_REMATCH[1]}${BASH_REMATCH[2]}" = "$key" ] || continue
        n=$((n + 1)); [ "$n" -le 30 ] || return 1
        w="$(tab_live_window "$cand")" && { printf '%s\n' "$w"; return 0; }
    done < <(ls -1t -- "$LOCKDIR"/tabs-*.window 2>/dev/null)
    return 1
}
TAB_HOST=""
tab_open_host() {
    local hl="$LOCKDIR/tabs-$HIMMEL_CONSOLE_NAME.host.lock" crc=0 n=0 h end own
    local hold="${HEADED_ARM_TAB_HOST_HOLD:-60}" polls="${HEADED_ARM_TAB_HOST_POLLS:-40}"
    local psleep="${HEADED_ARM_TAB_HOST_POLL_SLEEP:-0.25}" wait_s="${HEADED_ARM_TAB_HOST_WAIT:-15}"
    TAB_HOST=""
    if [ -n "${HEADED_ARM_TAB_HOST_CLAIM_HOOK:-}" ]; then "$HEADED_ARM_TAB_HOST_CLAIM_HOOK"; fi
    ( LOCK="$hl" claim_lock "$hl" ) || crc=$?
    if [ "$crc" = 1 ]; then
        end=$((SECONDS + wait_s))
        while [ "$SECONDS" -lt "$end" ]; do
            if h="$(tab_live_window "$HIMMEL_CONSOLE_NAME")"; then TAB_HOST="$h"; return 0; fi
            sleep "$psleep"
        done
        echo "$(date +%F_%T) WARN: tab host for $HIMMEL_CONSOLE_NAME busy - opening its own window" >> "$LOG"
        return 1
    elif [ "$crc" != 0 ]; then
        echo "$(date +%F_%T) WARN: tab host claim for $HIMMEL_CONSOLE_NAME failed (rc $crc) - opening its own window" >> "$LOG"
        return 1
    fi
    if h="$(tab_live_window "$HIMMEL_CONSOLE_NAME")"; then
        rm -rf "$hl"
        TAB_HOST="$h"; return 0
    fi
    own="$(cat "$hl/acquired" 2>/dev/null)" || own=""  # swallow-ok: an unreadable stamp matches no later read, so the claim is treated as lost
    "$KONSOLE" --separate --workdir "$REPO" -p "tabtitle=HIMMEL-tabs-$HIMMEL_CONSOLE_NAME" -e sleep "$hold" >> "$LOG" 2>&1 &
    h=$!
    until "$QDBUS" "org.kde.konsole-$h" > /dev/null 2>&1; do  # swallow-ok: the poll only asks whether the window is up yet; a window that never answers is logged below
        n=$((n + 1))
        if [ "$n" -ge "$polls" ]; then
            [ -z "$own" ] || [ "$(cat "$hl/acquired" 2>/dev/null)" != "$own" ] || rm -rf "$hl"  # swallow-ok: a claim with no readable stamp is not ours to remove
            echo "$(date +%F_%T) WARN: tab host window for $HIMMEL_CONSOLE_NAME did not come up - opening its own window" >> "$LOG"
            return 1
        fi
        sleep "$psleep"
    done
    if [ -z "$own" ] || [ "$(cat "$hl/acquired" 2>/dev/null)" != "$own" ]; then  # swallow-ok: a claim with no readable stamp is not ours
        echo "$(date +%F_%T) WARN: tab host claim for $HIMMEL_CONSOLE_NAME was taken over - host window pid=$h not recorded" >> "$LOG"
    else
        if ! ( umask 077; printf '%s\n' "$h" > "$TAB_WINDOW_FILE.$$" && mv -f "$TAB_WINDOW_FILE.$$" "$TAB_WINDOW_FILE" ) 2>>"$LOG"; then
            rm -f "$TAB_WINDOW_FILE.$$"
            echo "$(date +%F_%T) WARN: tab host window for $HIMMEL_CONSOLE_NAME not recorded - its next worker opens another host" >> "$LOG"
        fi
        rm -rf "$hl"
    fi
    echo "$(date +%F_%T) tab host window pid=$h opened for $HIMMEL_CONSOLE_NAME" >> "$LOG"
    TAB_HOST="$h"
}
tab_conf_off() {
    local lib
    lib="$(cd "$(dirname "$0")" && pwd)/../lib/load-dotenv.sh"
    [ -r "$lib" ] || return 1
    (
        # shellcheck source=../lib/load-dotenv.sh
        . "$lib" || exit 1
        for f in "$(_himmel_config_dir)/himmel.conf.local" "$(_himmel_profile_conf)" "$(_himmel_config_dir)/himmel.conf"; do
            [ -f "$f" ] || continue
            v="$(_load_dotenv_trim "$(_load_dotenv_extract "$f" worker_tabs | head -n 1 | sed 's/^worker_tabs=//')")"
            case "$v" in off) exit 0 ;; '') ;; *) exit 1 ;; esac
        done
        exit 1
    )
}
tab_launch() {
    local wpid sid tab_sh kv pred record=1 adopt_record=0
    tab_conf_off && return 1
    case "${HIMMEL_WORKER_SESSION_TABS:-}" in 0) return 1 ;; join) record=0 ;; esac
    [ "$ROLE" != "chief" ] && [ "$ROLE" != "signer" ] && [ "$KONSOLE_IS_MACOS_SHIM" != "1" ] || return 1
    case "${HIMMEL_CONSOLE_NAME:-}" in ''|*[!A-Za-z0-9._-]*) return 1 ;; esac
    TAB_WINDOW_FILE="$LOCKDIR/tabs-$HIMMEL_CONSOLE_NAME.window"
    wpid="$(tab_live_window "$HIMMEL_CONSOLE_NAME")" || wpid=""
    if [ -z "$wpid" ]; then
        case "${HIMMEL_CHIEF_PREDECESSOR:-}" in
            ''|*[!A-Za-z0-9._-]*) ;;
            *) wpid="$(tab_live_window "$HIMMEL_CHIEF_PREDECESSOR")" || wpid="" ;;
        esac
        if [ -z "$wpid" ] && pred="$(tab_predecessor_name "$HIMMEL_CONSOLE_NAME")"; then
            wpid="$(tab_live_window "$pred")" || wpid=""
        fi
        [ -n "$wpid" ] || wpid="$(tab_chain_window "$HIMMEL_CONSOLE_NAME")" || wpid=""
        if [ -n "$wpid" ]; then
            adopt_record=$record
        else
            [ "$record" = 1 ] || return 1
            tab_open_host || return 1
            wpid="$TAB_HOST"
        fi
    fi
    tab_sh="$LOCK/tab.sh"
    case "$tab_sh" in
        *[!A-Za-z0-9._/+-]*)
            echo "$(date +%F_%T) WARN: tab launch for $NAME failed (lock path $tab_sh cannot be typed into a tab) - opening its own window" >> "$LOG"
            return 1 ;;
    esac
    (
        umask 077
        # shellcheck disable=SC2016  # the $ lines are expanded by the tab's bash, not here
        {
            printf '#!/usr/bin/env bash\nrm -f "$0"\nkeep=()\n'
            printf 'for v in TERM COLORTERM COLORFGBG WINDOWID SHELL_SESSION_ID KONSOLE_DBUS_SERVICE KONSOLE_DBUS_SESSION KONSOLE_DBUS_WINDOW KONSOLE_PROFILE_NAME KONSOLE_VERSION; do [ -n "${!v+x}" ] && keep+=("$v=${!v}"); done\n'
            printf 'cd %q || exit 1\nexec env -i' "$REPO"
            while IFS= read -r -d '' kv; do printf ' %q' "$kv"; done < <(env -0)
            printf ' ${keep[@]+"${keep[@]}"}'
            printf ' %q' "${TERM_ARGV[@]}"
            printf '\n'
        } > "$tab_sh"
    ) || { rm -f "$tab_sh"; echo "$(date +%F_%T) WARN: tab launch for $NAME failed (could not write $tab_sh) - opening its own window" >> "$LOG"; return 1; }
    sid="$("$QDBUS" "org.kde.konsole-$wpid" /Windows/1 newSession 2>>"$LOG")" || sid=""
    case "$sid" in
        ''|*[!0-9]*)
            rm -f "$tab_sh"
            echo "$(date +%F_%T) WARN: tab launch for $NAME failed (newSession on org.kde.konsole-$wpid: ${sid:-no session}) - opening its own window" >> "$LOG"
            return 1 ;;
    esac
    "$QDBUS" "org.kde.konsole-$wpid" "/Sessions/$sid" setTabTitleFormat 0 "$NAME" >> "$LOG" 2>&1
    "$QDBUS" "org.kde.konsole-$wpid" "/Sessions/$sid" setTabTitleFormat 1 "$NAME" >> "$LOG" 2>&1
    if ! "$QDBUS" "org.kde.konsole-$wpid" "/Sessions/$sid" runCommand " exec bash $tab_sh" >> "$LOG" 2>&1; then
        echo "$(date +%F_%T) WARN: tab launch for $NAME is ambiguous (runCommand on /Sessions/$sid failed after the tab opened) - not opening a second window" >> "$LOG"
    fi
    TAB_RECORD=$adopt_record
    KPID="$wpid"
    TAB_SESSION="$sid"
}

_ha_commit=()
[ "$_HA_BRAKE_OFF" != 1 ] || _ha_commit=(--brake-off)
fleet_launch_commit ${_ha_commit[@]+"${_ha_commit[@]}"} || { echo 'headed-arm: fleet-paused: final commitment refused' >&2; exit 10; }
[ -z "$_cs_reason" ] || _cs_note
if ! tab_launch; then
    "$KONSOLE" --separate --workdir "$REPO" -p "tabtitle=$NAME" -e "${TERM_ARGV[@]}" >> "$LOG" 2>&1 &
    KPID=$!
fi

if [ "$ROLE" = "chief" ]; then
    if ! chief_context_write_record "$NAME" "$CONTEXT" "$_headed_context_source" "$AUTOCOMPACT"; then
        echo "$(date +%F_%T) WARN context record NOT written under ${CHIEF_CONTEXT_RECORD_DIR:-<no cache dir>} (this chief's launch context is unrecoverable after a reboot)" >> "$LOG"
    fi
fi

sleep 0.3
sv_alive=0
if kill -0 "$KPID" 2>/dev/null; then
    sv_alive=1
    echo "$(date +%F_%T) konsole launched pid=$KPID for $NAME${TAB_SESSION:+ tab=/Sessions/$TAB_SESSION}" >> "$LOG"
    if [ "$TAB_RECORD" = "1" ]; then
        if ! ( umask 077; printf '%s\n' "$KPID" > "$TAB_WINDOW_FILE.$$" && mv -f "$TAB_WINDOW_FILE.$$" "$TAB_WINDOW_FILE" ) 2>>"$LOG"; then
            rm -f "$TAB_WINDOW_FILE.$$"
            echo "$(date +%F_%T) WARN: tab window for $HIMMEL_CONSOLE_NAME not recorded - its next worker opens a window of its own" >> "$LOG"
        fi
    fi
    echo "$(date +%F_%T) $CONTEXT_REASON (autocompact=$AUTOCOMPACT)" >> "$LOG"
    if [ "$KONSOLE_IS_MACOS_SHIM" = "1" ]; then
        echo "$(date +%F_%T) macOS launch: session-visibility budget $SESSION_VISIBLE_RETRY_ITERS iters x ${SESSION_VISIBLE_RETRY_SLEEP}s (covers the launcher startup budget of ${KONSOLE_MACOS_STARTUP_TICKS:-200} ticks, then the standard post-launch allowance)" >> "$LOG"
    fi
fi
sv_n=0
sv_seen=0
sv_indeterminate=0
while :; do
    session_confirmed "[c]laude .*-n $NAME_ERE( |\$)"; sc_rc=$?
    if [ "$sc_rc" -eq 0 ]; then sv_seen=1; break; fi
    if [ "$sc_rc" -eq 2 ]; then sv_indeterminate=1; break; fi
    sv_n=$((sv_n+1))
    [ "$sv_n" -lt "$SESSION_VISIBLE_RETRY_ITERS" ] || break
    sleep "$SESSION_VISIBLE_RETRY_SLEEP"
done
rm -rf "$LOCK" 2>/dev/null
if [ -n "$TICKET_LOCK" ]; then rm -rf "$TICKET_LOCK" 2>/dev/null; TICKET_LOCK=""; fi
if [ "$sv_indeterminate" -eq 1 ]; then
    echo "headed-arm: pgrep scan failed confirming the post-launch session for $NAME - refusing to report an indeterminate scan as either success or failure" >&2
    echo "$(date +%F_%T) INDETERMINATE: pgrep scan failed confirming $NAME after launch" >> "$LOG"
    exit 9
fi
if [ "$sv_seen" -eq 1 ]; then
    if [ "$BUS_BIND" = "1" ] && [ -n "$SESSION_PID" ]; then
        bus_tmp="$(mktemp "${TMPDIR:-/tmp}/headed-arm-bus.XXXXXX" 2>/dev/null)" || bus_tmp=/dev/null
        "$BUS_CLI" bind "$NAME" "$SESSION_PID" >"$bus_tmp" 2>&1 &
        bus_pid=$!
        bus_n=0
        bus_timed_out=0
        while kill -0 "$bus_pid" 2>/dev/null; do
            if [ "$bus_n" -ge "$BUS_BIND_SECS" ]; then
                kill "$bus_pid" 2>/dev/null
                bus_timed_out=1
                sleep 1
                kill -0 "$bus_pid" 2>/dev/null && kill -9 "$bus_pid" 2>/dev/null
                break
            fi
            sleep 1
            bus_n=$((bus_n + 1))
        done
        bus_rc=0
        wait "$bus_pid" 2>/dev/null || bus_rc=$?
        if [ "$bus_timed_out" -eq 1 ] || [ "$bus_rc" -ne 0 ]; then
            bus_out="$(cat "$bus_tmp" 2>/dev/null)"
            [ "$bus_timed_out" -eq 1 ] && bus_out="timed out after ${BUS_BIND_SECS}s: $bus_out"
            echo "$(date +%F_%T) WARN: bus bind of $NAME to pid $SESSION_PID failed - session stays unbound: $bus_out" >> "$LOG"
        else
            echo "$(date +%F_%T) bus: bound $NAME to pid $SESSION_PID" >> "$LOG"
        fi
        [ "$bus_tmp" = /dev/null ] || rm -f "$bus_tmp"
    fi
    waker_pid="$KPID"
    if [ -n "$TAB_WINDOW_FILE" ] && [ -n "$SESSION_PID" ]; then
        waker_pid="$SESSION_PID"
        echo "$(date +%F_%T) tab session pid=$SESSION_PID for $NAME" >> "$LOG"
    fi
    if [ -n "$WAKER" ] && [ "$sv_alive" -eq 1 ] && [ "$KONSOLE_IS_MACOS_SHIM" != "1" ] && [ -f "$WAKER" ]; then
        if command -v setsid >/dev/null 2>&1; then
            _compact_args=()
            _waker_launch=(bash "$WAKER")
            if [[ $_compact_dir == /* && $DOC == /* ]] && [ -d "$_compact_dir" ] &&
                _compact_repo="$(cd -P -- "$REPO" && pwd -P)"; then
                _compact_args=(--compact-dir "$_compact_dir" --compact-doc "$DOC" --compact-worktree "$_compact_repo")
                _waker_launch=(env)
                for _entry in "${TERM_ARGV[@]}"; do
                    case "$_entry" in HOME=*|CLAUDE_CONFIG_DIR=*|HANDOVER_DIR=*) _waker_launch+=("$_entry") ;; esac
                done
                _waker_launch+=(bash "$WAKER")
            fi
            setsid "${_waker_launch[@]}" --name "$NAME" --service "org.kde.konsole-$KPID" --session "/Sessions/${TAB_SESSION:-1}" --pid "$waker_pid" \
                ${_compact_args[@]+"${_compact_args[@]}"} \
                >> "$LOG" 2>&1 < /dev/null &
        else
            echo "$(date +%F_%T) WARN: no setsid, bus-idle-waker not started for $NAME" >> "$LOG"
        fi
    fi
    _ha_outcome launched
    exit 0
fi
[ "$BUS_BIND" = "1" ] && echo "$(date +%F_%T) WARN: bus bind of $NAME skipped - no session confirmed, it stays unbound" >> "$LOG"
if [ "$sv_alive" -eq 1 ]; then
    echo "$(date +%F_%T) UNCONFIRMED: konsole (pid $KPID) survived its settle, but $NAME never became visible to pgrep within the post-launch budget - no session was ever confirmed for $NAME" >> "$LOG"
    exit 7
fi
echo "$(date +%F_%T) FAILED: konsole (pid $KPID) exited immediately for $NAME - see $LOG for its output" >> "$LOG"
exit 1
