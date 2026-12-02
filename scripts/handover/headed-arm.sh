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
# worker_tabs=off in himmel.conf.local or himmel.conf, or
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

# Resolved from $0, NOT $HEADED_ARM_REPO -- tests point that
# override at a synthetic tmp repo with no scripts/lib of its own, and this
# script's own source location never moves with it.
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

# The chief parent defaults to Opus (default parent tier);
# Fable is the escalation target, reached only via an explicit [model].
NAME="$1"; DOC="$2"; SIGNAL="$3"; DEADLINE="$4"; LOG="$5"; MODEL="${6:-claude-opus-5-5}"
[ "$ROLE" != "signer" ] || [ -n "${6:-}" ] || MODEL="claude-sonnet-5-5"
# --context resolution (shared via scripts/lib/chief-context.sh), arming-time
# only (see the header comment above). Direct chiefs default to 1m/auto;
# non-chief wrapper profiles retain their configured mode. A positional
# choice overrides CHIEF_CONTEXT and the default. $#-ge 7 (not just
# "${7:-}" non-empty) is what distinguishes
# an explicit empty-string 7th positional from "omitted" for the log line
# below -- nothing currently passes an empty string here, but the
# distinction costs nothing and matches how arm-resume.sh tells explicit
# from default. This launcher is always chief-class (is_chief=1) --
# it has no non-chief callers, unlike arm-resume.sh's handover-name test.
# The profile is validated before any wait/claim/launch. Workers
# supply their selected profile; a direct chief arm resolves chief.
_context_profile="chief"
[ "$ROLE" != "signer" ] || _context_profile="signer"
_context_profiles="$(dirname "$0")/../lanes/plugin-profiles.mjs"
# The worker wrapper execs this renderer in the same process. An inherited marker
# belongs to a different PID, so ambient profile/resolver variables cannot opt
# a direct chief arm into 1m. This guards ambient leakage, not a hostile shell.
if [ "${HEADED_ARM_CONTEXT_PID:-}" = "$$" ]; then
    _context_profile="${HEADED_ARM_CONTEXT_PROFILE:-chief}"
    _context_profiles="${HEADED_ARM_WORKER_PROFILES:-$_context_profiles}"
fi
# The audited 400k A/B arm marker, set only by headed-arm-worker.sh.
# Same PID pairing as above, so an ambient value from another process is ignored.
_ab_autocompact=""
# The Sonnet ceiling the wrapper resolved for this launch (200000 to 850000), under
# the same pairing. The wrapper decides it once; this renderer never re-derives it
# from a model string the wrapper may since have rewritten.
_sonnet_autocompact=""
# The same for the Opus ceiling (200000 to 850000).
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
    # The source word (an env opt-in spells `explicit` too)
    # is the shared one arm-resume.sh emits, so the two paths cannot disagree.
    _headed_context_source=$(chief_context_source_label 0)
fi
if ! chief_context_valid "$CONTEXT"; then
    usage
    echo "headed-arm: context must be 1m or standard, got: $CONTEXT" >&2
    exit 2
fi
# Direct chiefs may select 1m without an env opt-in.
# Keep the existing non-chief profile guard for worker-wrapper launches.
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
# Fable-family match (shared with arm-resume.sh via chief_context_model_is_fable)
# -- only an explicit Fable [model] takes this branch now (the default MODEL
# is Opus).
_headed_model_is_fable=0
if chief_context_model_is_fable "$MODEL"; then
    _headed_model_is_fable=1
fi
# Strip any [1m] suffix the caller may have typed into MODEL directly, so
# `standard` can guarantee its absence and `1m` never doubles it.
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
        # Measured fact: the CLI silently strips [1m] for Fable-family
        # models -- never claim to have set 1m context on one.
        CONTEXT_REASON="context=1m ($_headed_context_source); model=$MODEL is Fable-family -- the CLI silently strips a [1m] suffix there, so it is NOT applied (autocompact=$AUTOCOMPACT still is)"
    elif ! chief_context_model_takes_1m_suffix "$MODEL"; then
        # Native-1M and non-Anthropic ids launch bare.
        CONTEXT_REASON="context=1m ($_headed_context_source); model=$MODEL runs 1M without a suffix -- [1m] NOT applied (autocompact=$AUTOCOMPACT still is)"
    else
        MODEL="${MODEL}[1m]"
        CONTEXT_REASON="context=1m ($_headed_context_source); model=$MODEL"
    fi
else
    CONTEXT_REASON="context=standard ($_headed_context_source); model=$MODEL"
fi
# MacOS has no konsole. The default resolves to the shim beside
# this script rather than branching the two launch blocks below - every
# existing test asserts their exact argv shape, and a shim keeps that
# contract instead of forking it per platform. KONSOLE_CMD still overrides
# on every platform, unchanged.
# HEADED_ARM_UNAME is a documented seam (see the header
# above), so the macOS-only resolution and budget below are testable on a
# Linux runner instead of silently reporting green there.
HEADED_ARM_UNAME="${HEADED_ARM_UNAME:-$(uname -s 2>/dev/null)}"
# Whether this station launches through `open -a` rather than konsole. This
# tracks the PLATFORM, not which binary won the resolution below: an explicit
# KONSOLE_CMD on a Mac is still an `open -a`-shaped launch and still needs the
# larger visibility budget (see SESSION_VISIBLE_RETRY_ITERS).
KONSOLE_IS_MACOS_SHIM=0
[ "$HEADED_ARM_UNAME" = "Darwin" ] && KONSOLE_IS_MACOS_SHIM=1
# Whether THIS run resolved the shim itself, as opposed to being handed a
# launcher. Narrower than the platform flag above on purpose: an explicit
# KONSOLE_CMD means the caller owns what the launcher does with the argv,
# so the recorder refusal below must not speak for it.
KONSOLE_IS_RESOLVED_SHIM=0
if [ -n "${KONSOLE_CMD:-}" ]; then
    KONSOLE="$KONSOLE_CMD"
elif [ "$HEADED_ARM_UNAME" = "Darwin" ]; then
    # An unchecked `cd` here collapses to the literal
    # "/konsole-macos.sh", and the refusal below then names a path that never
    # existed -- "the shim is missing" instead of "I could not resolve my own
    # directory". Fail with the real reason.
    _here="$(cd "$(dirname "$0")" 2>/dev/null && pwd)" || _here=""
    if [ -z "$_here" ]; then
        # Exit 3 already means "no konsole/CLI dep
        # on PATH" (below); this is a different failure (can't even resolve
        # this script's own directory) and needs its own code, not a collision.
        echo "headed-arm: could not resolve this script's own directory to locate the macOS konsole shim" >&2
        # 13, not 10: headed-arm-worker.sh execs into this
        # script and already owns 10-12 and 17 for its own refusals.
        exit 13
    fi
    KONSOLE="$_here/konsole-macos.sh"
    KONSOLE_IS_MACOS_SHIM=1
    KONSOLE_IS_RESOLVED_SHIM=1
else
    KONSOLE="konsole"
fi
# The shim refuses anything but plain decimal digits here, while
# the budget below reads the var through 10# arithmetic, which would take
# "200+1". Same validation on both sides, refused before anything is claimed.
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
# Konsole inherits this environment and hands it to the
# worker's claude. A leaked list would make any arm spawned from that worker prepend
# the PARENT's profile tokens (first token wins) ahead of its own.
unset HEADED_ARM_LAUNCHER_ENV
# HEADED_ARM_LAUNCHER_ENV_LINES: newline-delimited NAME=VALUE, each entry ONE argv
# element (the token list above word-splits, so a value with a space cannot ride it).
LAUNCHER_ENV_LINES=()
while IFS= read -r _l; do
    [ -n "$_l" ] && LAUNCHER_ENV_LINES+=("$_l")
done <<<"${HEADED_ARM_LAUNCHER_ENV_LINES:-}"
unset HEADED_ARM_LAUNCHER_ENV_LINES
# Validated before any claim or launch: a name that is not a shell identifier is refused.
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
# Headed-arm-worker.sh --headless sets these. HEADLESS launches the
# session in the background (no konsole) and confirms it through
# `$CLAUDE_CLI agents --json` - a background session's process comm is the
# CLI version string, not `claude`, so the pgrep census below never sees it.
HEADLESS="${HEADED_ARM_HEADLESS:-0}"
CLAUDE_CLI="${HEADED_ARM_CLAUDE_CLI:-claude}"
LAUNCH_RECORD="${HEADED_ARM_LAUNCH_RECORD:-}"
unset HEADED_ARM_HEADLESS HEADED_ARM_LAUNCH_RECORD
# The launcher registered $NAME on the bus and sets
# HEADED_ARM_BUS=1 to have the claude pid confirmed below bound to it. Read once
# and cleared, so the flag can never ride into the launched session's env.
BUS_BIND="${HEADED_ARM_BUS:-0}"
BUS_CLI="${HEADED_ARM_BUS_CLI:-$(dirname "$0")/../../marketplace/plugins/himmel-bus/bin/bus}"
# The registry lock is `flock -x` with no -w, so a stuck holder
# would hang this detached process. The bind gets this many seconds, then dies.
BUS_BIND_SECS="${HEADED_ARM_BUS_BIND_SECS:-15}"
case "$BUS_BIND_SECS" in
    ''|*[!0-9]*) BUS_BIND_SECS=15 ;;
esac
unset HEADED_ARM_BUS HEADED_ARM_BUS_CLI HEADED_ARM_BUS_BIND_SECS
# headed-arm-worker.sh names the bus-idle-waker to start once the konsole pid is
# known. Read once and cleared, so it never rides into the launched session.
WAKER="${HEADED_ARM_WAKER:-}"
unset HEADED_ARM_WAKER
QDBUS="${HEADED_ARM_QDBUS:-qdbus6}"
unset HEADED_ARM_QDBUS
# The operator's launching-shell switch that allows a second worker on one ticket. Read once and
# cleared, so it never rides into the launched worker, whose own arms would inherit it.
ALLOW_TICKET_DUP="${HEADED_ARM_ALLOW_TICKET_DUP:-0}"
unset HEADED_ARM_ALLOW_TICKET_DUP
SESSION_PID=""
# A chief session must never inherit a
# relay marker from whatever armed it -- ROLE_ENV_UNSET is an extra `-u`
# token added to BOTH konsole launch branches' env -u list below,
# unconditional (not merely "if set"), so a HIMMEL_CONSOLE_RELAY already
# present in the arming shell's own env is cleared the same way
# CLAUDE_CODE_CHILD_SESSION etc already are.
ROLE_ENV_UNSET=""
# A chief also gets HIMMEL_CONSOLE_DOC / HIMMEL_CONSOLE_WORKDIR
# exported, which is what switches on the PreCompact snapshot hook
# (scripts/hooks/chief-precompact-snapshot.sh); every other session gets
# neither, so that hook stays a silent no-op fleet-wide. The workdir is
# dirname(SIGNAL) -- chief.sh's chain dir, 0700 and non-symlink. An array,
# not a word-split string, so a path with a space survives.
CHIEF_ENV=()
if [ "$ROLE" = "chief" ]; then
    ROLE_ENV_UNSET="-u HIMMEL_CONSOLE_RELAY"
    # a chief holds no files: a worker key inherited from the shell that armed it must not reach the chief
    unset -v HIMMEL_HOLD_KEY HIMMEL_HOLD_DOC HIMMEL_HOLD_LABEL WRITE_HOLD_OK
    # The `-u` above sits BEFORE $LAUNCHER_ENV in both konsole
    # branches, and `env -u FOO FOO=1` ends with FOO=1 -- so a
    # HIMMEL_CONSOLE_RELAY=<v> token carried in HEADED_ARM_LAUNCHER_ENV would
    # silently undo the unconditional clear. Drop that exact name here (a
    # prefix-sharing name, e.g. HIMMEL_CONSOLE_RELAY_X, is left alone). noglob
    # keeps the word-split from expanding a `*` in a token, matching the
    # unquoted use at the launch sites.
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
    # Same drop for the line channel (an element is exact, so match the whole name).
    _kept_lines=()
    for _l in ${LAUNCHER_ENV_LINES[@]+"${LAUNCHER_ENV_LINES[@]}"}; do
        case "$_l" in
            HIMMEL_CONSOLE_RELAY=*) ;;
            *) _kept_lines+=("$_l") ;;
        esac
    done
    LAUNCHER_ENV_LINES=(${_kept_lines[@]+"${_kept_lines[@]}"})
    # A relative DOC resolves against REPO (the session's --workdir, see the
    # DOC note below), but the PreCompact hook runs in whatever cwd the session
    # has by then -- export it absolute so the hook opens the file the chief
    # was actually told to load.
    case "$DOC" in
        /*) _chief_doc="$DOC" ;;
        *)  _chief_doc="$REPO/$DOC" ;;
    esac
    # HIMMEL_CONSOLE=1 is the chief marker the jira admission overrides
    # (create --chief-override, version-admit/-defer/-ready) check; workers never
    # get it (headed-arm-worker.sh scrubs it).
    CHIEF_ENV=("HIMMEL_CONSOLE_DOC=$_chief_doc" "HIMMEL_CONSOLE_WORKDIR=$(dirname -- "$SIGNAL")" "HIMMEL_CONSOLE=1")
    # chief.sh next names the chief it succeeds; the chief's worker arms read it
    # (tab_launch) to find the predecessor's live window.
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
# This argv carries --autocompact and an Opus 5.5 id, which a CLI
# below the floor rejects at parse time -- refuse here, naming the version,
# instead of arming a session that never starts.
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
# A chief arm runs under the lean `chief` plugin profile (the
# floor only, trimmed tools). A worker arm reaches here through
# worker-claude-launcher.sh, which already prepends its own --settings, so only
# --role chief adds one. Fails closed: no profile, no chief launch.
if [ "$ROLE" = "chief" ]; then
    _chief_profile_settings=$(bash "$(dirname "$0")/../lanes/profile-settings.sh" chief) || {
        echo "headed-arm.sh: the chief plugin profile did not resolve; refusing to launch a chief with the full plugin set" >&2
        exit 2
    }
    # The chief loads only the servers its profile names. Without
    # --strict-mcp-config every user-level server (graphify, ...) leaks in and its
    # tool schemas are paid on every turn. Empty output = no allowlist declared.
    _chief_profile_mcp=$(bash "$(dirname "$0")/../lanes/profile-settings.sh" chief --mcp-config) || {
        echo "headed-arm.sh: the chief MCP allowlist did not resolve; refusing to launch a chief with every user-level MCP server" >&2
        exit 2
    }
    # The chief profile drops the i-have-adhd plugin; himmel's own 1 KB chief
    # brief replaces it. A missing brief refuses, like the profile.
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
    # auto is what a headed worker runs in (defaultMode=auto in the operator's
    # user settings), declared here because an unattended launch must never
    # rely on the default (CLAUDE.md "Claude invocation billing").
    # Chief-armed worker; headed-arm-worker.sh ran the bank/fleet preflight
    LAUNCH_ARGV=("$LAUNCHER" --bg --permission-mode auto --model "$MODEL" ${_effort_args[@]+"${_effort_args[@]}"} --autocompact "$AUTOCOMPACT" -n "$NAME" "load $DOC and continue")
    # The rebuild above would drop the chief profile --settings.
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

# Headed-arm-worker.sh sets this required value. Validate the same
# argv array both launch branches consume, so a future renderer cannot drop or
# change the cost-driving pair while the wrapper still reports standard mode.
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

# $LOG is used AFTER `cd "$REPO"` below - the konsole redirect
# (`>> "$LOG"`), and every status line this script writes on every exit
# path. A RELATIVE $LOG would silently start writing somewhere else (or
# fail outright) the instant the cwd changes. The lock root has the SAME
# problem for a different reason: HEADED_ARM_LOCK_DIR is a caller-supplied
# override, and the post-launch `rm -rf "$LOCK"` cleanup (every exit path,
# see the claim site below) runs AFTER the cd too - a relative lock root
# leaves that cleanup targeting a path that no longer resolves to where the
# lock actually lives, LEAKING it: the exact failure mode this file has
# spent four rounds keeping out, arriving through a path nobody was
# looking at. Resolved to absolute HERE, before anything can cd (and
# before the wait loop, since $LOG is written there too - see the "armed:"
# line below) - `$_here` is captured via `pwd` (the builtin, which queries
# the OS directly) rather than trusted from a possibly-stale `$PWD` in the
# launching environment. A plain prefix, not a `cd`-based realpath, is
# deliberate: $LOG's FILE, and the lock root's DIRECTORY, may not exist yet
# - what has to exist is the caller's OWN cwd, already guaranteed by the
# fact this script is running at all, so prefixing needs nothing
# pre-created and is exact for a later open()/mkdir() regardless of
# whether the target exists yet. The lock root itself is resolved the same
# way at its own construction site below (see the note there) - the
# validation that follows it there applies to this RESOLVED path,
# never the pre-resolution one, so a relative override that would have
# resolved into someone else's directory is still refused.
#
# SIGNAL and DOC were considered and deliberately left alone: SIGNAL is
# only ever tested (`[ -e "$SIGNAL" ]`) inside the wait loop below, which
# runs entirely BEFORE the cd, so it is never evaluated against a changed
# cwd. DOC is passed into the CHILD's prompt, and the child is launched
# with `--workdir "$REPO"` - so a relative DOC resolves the way a caller
# who thinks in repo-relative paths would actually expect, which is the
# convention this whole system already uses elsewhere; changing that would
# be a behaviour change nobody asked for, not a fix.
_here="$(pwd)"
case "$LOG" in
    /*) : ;;
    *) LOG="$_here/$LOG" ;;
esac

# NAME becomes a directory-name component below (the claim lock) - reject a
# slash outright rather than silently nesting into an unintended path.
case "$NAME" in
    */*) echo "headed-arm: session name must not contain '/': '$NAME'" >&2; exit 2 ;;
esac

# No legitimate caller (chief.sh, headed-arm-worker.sh) ever
# passes one of the usage string's own placeholder tokens - both build a
# real session name first. The likeliest way one of these reaches NAME is a
# human copy-pasting the usage line verbatim (including the angle brackets)
# while hand-testing --dry-run. Refuse loudly rather than let a --dry-run
# report look like a genuine one for args nobody meant to pass.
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
# Unchecked, a missing pgrep fails the dedup call below rc=127,
# which reads exactly like "no matching session" and silently disables
# dedup - failing OPEN into duplicate windows. This script is already
# tied to a terminal emulator (konsole, or the macOS shim), so refusing here
# is honest, not restrictive.
if ! command -v "$PGREP" >/dev/null 2>&1; then
    echo "headed-arm: no '$PGREP' on PATH - dedup needs pgrep (procps) to tell whether a session named $NAME is already running; refusing rather than risk launching a duplicate" >&2
    exit 4
fi

# A session folder that would not load the himmel guard hooks is refused before the dry-run
# report, any lock, terminal or headless child. UNGUARDED_LAUNCH_OK=1 (launching shell) launches anyway
# with one WARN; HIMMEL_LAUNCH_GUARD_WARNED=<this folder> only silences that WARN, never the check.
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
            # $LOG was absolutized above; if its directory does not exist this early, stderr alone carries the WARN.
            [ -d "$(dirname "$LOG")" ] && echo "$_lg_warn" >> "$LOG" 2>/dev/null
        fi
    else
        echo "headed-arm: refusing to launch $NAME: $_lg_phys does not load the himmel guard hooks ($_lg_reason). Launch from a himmel checkout or worktree, register the repo and wire the user guard layer (himmelctl ensure), or set UNGUARDED_LAUNCH_OK=1 in the launching shell to launch it unguarded." >&2
        exit 18
    fi
fi
# The check has used both names; the session this launches must not inherit the opt-out or the WARN marker.
unset UNGUARDED_LAUNCH_OK HIMMEL_LAUNCH_GUARD_WARNED PROMPT_TARGET_OK

# Everything above this point is pure argument resolution and
# validation (usage-arity, --role, context, the placeholder-name refusal,
# NAME/DEADLINE shape, konsole/pgrep PATH availability) - none of it writes
# to $LOG, touches the claim lock, or execs anything. Report the resolved
# argv and env here and exit, before the ONLY parts of this script that cost
# a real launch: the signal/deadline wait loop, the dedup pgrep scan, the
# claim lock, and konsole itself.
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
    if [ "$HEADLESS" = "1" ]; then
        printf 'headed-arm: headless=1 claude-cli=%s settings=%s\n' "$CLAUDE_CLI" "$WORKER_SESSION_PROFILE_SETTINGS"
    fi
    exit 0
fi

# Exit 0 writes launched or already-running. Exit 9 writes scan-indeterminate only for the three pre-spawn session scans.
# The post-launch scan, headless service checks before launch and headless census after launch leave exit 9 wordless.
# Writes to HEADED_ARM_OUTCOME_FILE are best-effort and never change the exit status.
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
}
trap _ha_exit EXIT
fleet_launch_prepare "$DOC" "$NAME" "${FLEET_LAUNCH_MANIFEST:-}" "${FLEET_LAUNCH_ATTEMPT:-}" || exit 10

echo "$(date +%F_%T) armed: name=$NAME doc=$DOC signal=$SIGNAL deadline=$DEADLINE role=${ROLE:-unsplit}" >> "$LOG"
# The header calls $DEADLINE a hard deadline, but a flat `sleep
# 30` let the loop overshoot it by up to nearly 30s before the launch even
# started - the wait loop woke on its own schedule, not the deadline's.
# Fixed to sleep for the SHORTER of 30s and the time actually remaining, so
# the loop wakes AT the deadline instead of up to 30s past it. The deadline
# check above always runs first and only falls through here when
# DEADLINE - now is at least 1 (strictly greater than 0), so the remaining
# computed below is never zero or negative and this never busy-spins; the
# signal-file check keeps running every iteration, on the same or a
# tighter cadence than before. Kept integer-valued throughout for bash 3.2.
while :; do
    if [ -e "$SIGNAL" ]; then echo "$(date +%F_%T) signal seen" >> "$LOG"; break; fi
    now="$(date +%s)"
    if [ "$now" -ge "$DEADLINE" ]; then echo "$(date +%F_%T) deadline reached" >> "$LOG"; break; fi
    # DEADLINE is validated above to be digits-only, but NOT to be free of a
    # leading zero (e.g. "0123456789" passes that check) - `$(( ))` is an
    # ARITHMETIC context, where a leading zero means octal, and an octal
    # digit outside 0-7 (e.g. the 8 or 9 in that example) is a bash
    # arithmetic error. `10#$DEADLINE` forces base-10 regardless.
    remaining=$(( 10#$DEADLINE - now ))
    [ "$remaining" -le 30 ] || remaining=30
    sleep "$remaining"
done

# ERE-escape NAME before it reaches pgrep -f, so a name carrying
# regex metacharacters (e.g. '.' or '(') matches only itself, never as a
# wildcard against an unrelated session's command line.
# The single quotes are LOAD-BEARING: this is a sed BRE/ERE pattern, and its
# $ (end-of-bracket-expression marker, not a shell variable) must reach sed
# unexpanded.
# shellcheck disable=SC2016
ere_escape() {
    printf '%s' "$1" | sed -e 's/[][\\.*^$(){}?+|]/\\&/g'
}
NAME_ERE="$(ere_escape "$NAME")"

# `pgrep -f` matches the FULL command line, and konsole's OWN
# argv literally quotes the whole claude invocation it was told to run
# (`konsole ... -e env -u ... claude --model X -n NAME "load ..."`) - the
# bracket trick above only keeps pgrep from matching ITS OWN invocation, it
# does nothing about konsole's. So the pattern below matched konsole's OWN
# process too, not just the claude process it spawns: the post-launch
# visibility poll confirmed a session the instant konsole itself appeared in
# pgrep, and the dedup layers could likewise be satisfied by a surviving
# terminal with no claude inside it at all. Same class this repo's own
# himmel-doctor.sh C29 check already guards against - a launcher whose argv
# quotes the claude command is not a claude session. Fixed by confirming
# each matched pid's own comm actually IS claude before believing the
# match, exactly like C29 does. A pid that vanishes between pgrep and the
# comm read is silently skipped (`|| continue`), never treated as an error.
# This used to fold EVERY pgrep failure into "no match"
# (`|| return 1`), but pgrep exits 1 for a genuine no-match and 2 or 3 for a
# usage or fatal scan error - a broken scan then silently read as "nothing
# running" and bypassed dedup, or a green light to launch, either way an
# indeterminate answer reported as a confirmed one. Now returns a third
# state (2) for rc>1 so every call site can refuse rather than guess.
#
# Matching a FLATTENED command line does not establish that
# `-n NAME` is actually an OPTION - `pgrep -f` matches against the whole
# argv joined by spaces, so an unrelated claude session whose PROMPT text
# happens to contain "-n <our session name> " (or whose OWN session name
# merely has ours as a PREFIX, e.g. FOO-12-x while this arm is
# FOO-12) could satisfy the pattern and suppress a launch that should
# have happened - a silently skipped successor, the exact failure class
# this whole ticket exists to eliminate. Fixed below (_argv_has_n_name) by
# reading that same pid's /proc/<pid>/cmdline - NUL-separated, so it is the
# REAL argv, not a flattened string - and requiring a POSITIONAL, EXACT
# match: an element that equals "-n" immediately followed by an element
# that equals $NAME. Prompt text and name-prefix collisions can no longer
# satisfy this. pgrep stays the cheap CANDIDATE filter (its pattern no
# longer has to be exact); the argv walk is what actually decides.
# ere_escape() above is NOT deleted for this - it is belt-and-braces rather
# than the sole guard now, but an unescaped metacharacter in $NAME could
# still make the pgrep pre-filter itself MISS a candidate pid it should
# have returned, and the positional decision below never gets a chance to
# run on a candidate pgrep never handed back.
#
# The pattern used to require a trailing space
# after $NAME_ERE, so a command line that ENDS at the name (no trailing
# prompt argument) was filtered out before the exact argv check ever saw
# it - our own launches always put a prompt after the name, but another
# arm's need not, and that candidate could then receive a genuine
# duplicate. Now that the positional argv walk above is authoritative, the
# pre-filter is made PERMISSIVE rather than precise: `(space or
# end-of-line)` after the name, via the ERE alternation `( |$)` every call
# site below uses.
# Factored out so arm-resume's bus rebind helper shares it. It
# reads the PROC and NAME globals set above, exactly as it did inline here.
# shellcheck source=argv-has-n-name.sh
. "$(cd "$(dirname "$0")" && pwd)/argv-has-n-name.sh"
# The no-/proc equivalent of _argv_has_n_name. `ps -o args=`
# is the only argv source a stock Mac offers from the shell, and it joins the
# elements with spaces, so this walks whitespace TOKENS and lets only the
# FIRST `-n` token decide: our launches put every option ahead of the prompt,
# so a "-n <NAME>" later in another session's prompt, or a name that merely
# has ours as a prefix, no longer confirms.
_flat_argv_has_n_name() { # _flat_argv_has_n_name <space-joined argv>
    local toks i=0
    # -d '' reads past newlines (a multiline argv element); rc 1 at EOF is expected.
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
# The headless census. A background session is listed by
# `agents --json` with its pid while it runs. A CLI or jq failure is the same
# third state (2) as a failed pgrep scan, and so is an answer that is not a
# JSON array (jq's error() exits 5).
headless_session_listed() {
    local out
    out="$("$CLAUDE_CLI" agents --json 2>/dev/null)" || return 2
    _HSL_OUT="$out"  # the caller reuses this instead of a second census call
    printf '%s' "$out" | jq -e --arg n "$NAME" \
        'if type == "array" then any(.[]; .name == $n and .pid != null) else error("not an array") end' >/dev/null 2>&1
    case $? in
        0) return 0 ;;
        1) return 1 ;;
        *) return 2 ;;
    esac
}

_LOSSY_WARNED=0
session_confirmed() { # session_confirmed <pgrep-ere-pattern> - returns
                       # 0 confirmed, 1 genuinely not running, 2 the SCAN
                       # ITSELF failed (indeterminate, never "not running")
    if [ "$HEADLESS" = "1" ]; then
        headless_session_listed
        return $?
    fi
    local pat="$1" pid comm pids pg_rc
    pids="$("$PGREP" -f "$pat" 2>/dev/null)"
    pg_rc=$?
    [ "$pg_rc" -gt 1 ] && return 2
    # Where $PROC is absent (macOS) the /proc walk below would
    # answer "not running" forever (every `cat` fails, every pid is skipped,
    # dedup fails OPEN into duplicate windows and every launch lands
    # UNCONFIRMED/rc 7). So each candidate is read through `ps` instead: comm
    # Per pid, then that pid's own argv, decided by
    # _flat_argv_has_n_name rather than by pgrep's flattened match, which let
    # ANY claude whose prompt carried "-n <NAME>" suppress the arm - the
    # same class. `ps -o args=` is still space-joined.
    if [ ! -d "$PROC" ]; then
        if [ "$_LOSSY_WARNED" -eq 0 ]; then
            echo "WARN headed-arm: no $PROC on this platform - session confirmation reads each candidate's argv via ps, whitespace-joined, so an argv element containing spaces can still spoof it" >&2
            _LOSSY_WARNED=1
        fi
        # ps rc 1 = that pid vanished since pgrep saw it (skip it); any other
        # failure (a missing or broken ps) means the scan itself failed, so
        # it is indeterminate (2), never "not running".
        local ps_rc args
        for pid in $pids; do
            ps_rc=0
            comm="$(ps -o comm= -p "$pid" 2>/dev/null)" || ps_rc=$?
            [ "$ps_rc" -eq 1 ] && continue
            [ "$ps_rc" -eq 0 ] || return 2
            [ "${comm##*/}" = claude ] || continue
            # This pid's OWN argv decides, as on /proc - never
            # pgrep's flattened match (same rc policy as the comm read).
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

# Dedup layer 1: an already-running claude session (launched by an earlier,
# unrelated arm). The bracket in the pattern keeps the pgrep from matching
# its own command line.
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

# Dedup layer 1b (one worker per TICKET, across chiefs) runs after the name claim below, under a ticket-scoped claim.

# Dedup layer 2: the check above is a non-atomic check-then-launch
# - two arms racing on the exact same NAME could both see "no match" here
# and both proceed to launch. Claim atomically with `mkdir` (fails if the
# directory already exists - this repo's convention for exactly this
# problem: "claim by atomic mkdir AND RETRY, never scan-then-create") before
# doing anything else.
#
# STALE-LOCK POLICY (deliberate choice): this script only ever holds the
# lock for the few seconds between this claim and the post-launch aliveness
# check below - the long wait for the signal/deadline happens BEFORE this
# point, never while holding the lock. So a lock older than STALE_LOCK_SECS
# was left by an arm that crashed or was killed mid-launch, not a live one,
# and is safe to reclaim; a lock that could NEVER go stale would mean one
# crashed arm permanently blocks every future arm for that session name,
# which is worse than the rare duplicate window this guards against. The
# lock is also removed on EVERY exit path below (launched or failed) so a
# healthy run never depends on the staleness timeout at all - the timeout
# only matters for a lock a crashed process actually left behind. The
# acquire timestamp is a file WRITTEN into the lock (not the directory's own
# mtime, which a stray `touch` or a slow/foreign filesystem could disturb),
# mirroring the acquired-stamp idiom scripts/graphify/refresh-graph-map.sh
# already uses for its own mkdir promote lock.
# A background session gets the env of the claude daemon (the
# process the first background launch spawned, from whatever shell ran it),
# not ours. Measured: a session launched with FOO=second read FOO=first, the
# daemon spawner's value. The one per-session channel is the settings file's
# `env` block, which reaches every tool and hook subprocess. So the worker's
# env is written there. Every worker var in our own env is mirrored; the vars a
# headed launch passes through konsole's env are set explicitly; every
# worker-shaped var the daemon carries that the worker should not have is set to
# "", which every gate reading these vars treats as unset. Values of
# secret-named vars are never copied into the file.
_hl_worker_var() {
    case "$1" in
        FLEET_LAUNCH_*|HIMMEL_*|WORKER_SESSION_*|CHIEF_*|CONSOLE_*|HANDOVER_*|IMPL_*|*_OK|CR_*|ARM*|JIRA_PROJECT_KEY) return 0 ;;
    esac
    return 1
}
# The name shapes of scripts/hooks/stop-queue.mjs SECRET_NAME_SHAPES, matched
# case-insensitively the same way, plus PASS and PAT as whole name tokens:
# `HIMMEL_*` would otherwise mirror HIMMEL_MQTT_PASS and HIMMEL_GITHUB_PAT.
# BYPASS is not a PASS token, so the *_BYPASS_OK gates still pass through.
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
# The background service is qualified on its cmdline (an argv entry whose
# basename is `claude`, then `daemon run`), not on its comm, which for a bg
# process can be the CLI version string.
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
_hl_set() { # _hl_set <name> <value> - last write wins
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
headless_fail() { # headless_fail <rc> <message>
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
    # The role's `env -u` removals, applied before the explicit env exactly as
    # the konsole branches order them.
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
    # Only a launcher the operator started with the bypass hands it on; a
    # daemon spawned from a bypass shell never does.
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
    # jq's output is held in a variable so a jq failure never reaches atomic_write (an empty publish).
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
    out="$_HSL_OUT"  # the census that CONFIRMED the session, not a second lookup
    row="$(printf '%s' "$out" | jq -r --arg n "$NAME" '[.[] | select(.name == $n and .pid != null)][0] | "\(.pid) \(.sessionId // "-") \(.id // "-")"' 2>/dev/null)"
    # shellcheck disable=SC2086  # deliberately split: "<pid> <session-id> <short-id>".
    set -- $row
    # The line the fleet UI and the chief read. out= is where the launch
    # call's own output went; the session's screen is `claude logs <short-id>`.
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
# The lock root used to default to a PREDICTABLE, SHARED path
# under /tmp. On a multi-user host another local user could pre-create that
# exact path - as a directory they own, or a symlink elsewhere - before
# this script ever ran; `mkdir -p` on an ALREADY-EXISTING path succeeds
# regardless of who owns it, so every lock operation would then happen
# inside a directory this process does not control: pre-creating every
# $NAME.lock denies arms indefinitely, or the directory's contents reveal
# which sessions are being armed. This script ships in the repo for
# adopters, so "our station is single-user" is not the threat model to
# design against.
#
# Fixed: prefer $XDG_RUNTIME_DIR (already a per-user 0700 directory on
# systemd hosts - exactly the property wanted) when it is set; otherwise
# fall back to a uid-qualified path under the himmel home locks folder, created 0700.
# HEADED_ARM_LOCK_DIR stays an explicit override, but the SAME validation
# below applies to it too, so a test seam cannot become the one
# unvalidated path.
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
# Resolved to absolute the SAME way $LOG was above ($_here
# prefix, no `cd`) and for the same reason - the post-launch `rm -rf
# "$LOCK"` cleanup below runs AFTER `cd "$REPO"`, so a relative
# HEADED_ARM_LOCK_DIR override would leave that cleanup targeting a path
# that no longer resolves to where the lock actually lives, leaking it.
# Done BEFORE `mkdir -p` and every validation check that follows, so those
# checks - and every reader of $LOCKDIR from here on - see only the
# resolved path; a relative override that would have resolved into
# someone else's directory is still caught by that validation, not
# silently exempted by resolving late.
case "$LOCKDIR" in
    /*) : ;;
    *) LOCKDIR="$_here/$LOCKDIR" ;;
esac
# An unwritable/unavailable lock root used to be swallowed here,
# so every subsequent `mkdir "$LOCK"` failed the same way a genuine
# concurrent claim would, and the script logged "already claimed" and
# exited 0 -- an ENVIRONMENT FAULT read as a successful dedup, silently
# skipping a launch that was never actually claimed by anyone. The two
# outcomes must never share an exit code or a log message.
# `-m` only applying to the deepest dir on a multi-level create (SC2174 in
# the shellcheck linter, suppressed below) is fine here on purpose: an
# unconditional chmod after this call would "launder" a pre-existing
# group/world-writable (or symlinked) LOCKDIR left by another local user
# BEFORE the lock-root validation below ever inspects it, defeating that
# exact check. `mkdir -p` is a documented no-op on a path that already
# exists, so a hostile pre-created root survives untouched into the
# validation, which is what actually has to catch it.
# shellcheck disable=SC2174
if ! mkdir -p -m 0700 "$LOCKDIR" 2>/dev/null; then
    echo "headed-arm: cannot create the claim-lock root '$LOCKDIR' - refusing to silently skip a launch that was never actually claimed" >&2
    exit 5
fi
# VALIDATE the root rather than trusting it, regardless of
# where it came from - mkdir -p is a no-op on a path that already exists,
# so a pre-created directory (or symlink) from another user survives the
# mkdir above untouched. `-L` is checked before `-d`, since a symlink TO a
# directory this process happens to own would otherwise pass a plain `-d`
# test while still not being a path this process actually controls the
# resolution of. `-O` (bash/ksh test extension) and `-L` are plain test
# operators - no `stat` call, so no GNU/BSD portability split to worry
# about. Any failure reuses the existing loud lock-root exit (5): silently
# continuing into a directory this process does not control is exactly the
# outcome to prevent.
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
# No bash test operator covers permission BITS, so this is the same
# GNU->BSD `stat` ladder scripts/hooks/qmd-staleness-notice.sh's
# _qmd_not_shared_writable uses. A permission-testing `find` invocation
# piped into `grep -q` was tried here first, but that shape trips two
# known-findings.sh classes at once: a GNU-leaning find flag, and this
# script's `set -o pipefail` turning a SUCCESSFUL match into a
# pipeline-status failure (grep exits the instant it matches, the producer
# then SIGPIPEs writing the rest) -- so a bare `if <that> | grep
# -q .` here would read backwards. An unreadable mode counts as untrusted
# (fail closed, same as every other check in this block).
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

# Stale-lock reclamation used to be a non-atomic
# `rm -rf "$LOCK"; mkdir "$LOCK"` pair. Two reclaimers can both classify the
# SAME lock stale (both read the same old "acquired" stamp); if A completes
# its rm+mkdir before B starts, B's OWN unconditional rm then removes A's
# BRAND NEW lock and B's mkdir succeeds too - both believe they hold it,
# which is exactly the duplicate window this whole lock exists to prevent.
#
# `mv` alone is NOT enough (verified empirically with a deterministic
# barrier harness - see the PR/scratchpad evidence log): rename(2) IS
# atomic between two RACING renames of the exact same source, but nothing
# stops a LATER steal from renaming away a lock that a WINNING racer has
# already, legitimately, freshly recreated a few microseconds earlier -
# steal_stale_lock() has no way to tell "the stale lock I decided to steal"
# from "whatever happens to be at this path right now" unless it checks.
# Fixed with mv-then-VERIFY: after the mv, compare the stolen directory's
# OWN "acquired" stamp against the exact stale value THIS call observed
# before stealing; a mismatch means we stole someone else's fresh, live
# claim by mistake, so we put it back (best-effort) and back off instead of
# recreating over it. This is optimistic-concurrency-style compare-and-swap,
# not just a bare atomic move.
#
# HEADED_ARM_STALE_HOOK is a TEST-ONLY seam (default a no-op): a suite can
# point it at a script that pauses right after staleness is confirmed but
# before the steal, to deterministically interleave two real contenders at
# the exact race window instead of guessing at timing.
# A claimed lock whose "acquired" stamp fails to write is left
# UNSTAMPED. claim_lock()'s own case statement below reads a missing or
# unreadable stamp as "not stale by definition" - so an unstamped lock can
# NEVER be reclaimed, permanently blocking every future arm for this
# session name. That is exactly the wedge the stale-lock policy exists to
# avoid, reached through its own bookkeeping. If the stamp write fails, do
# not proceed holding an unstampable lock: remove it and fail loudly with
# a distinct exit instead of silently wedging every future arm.
#
# The three helpers below take an optional lock path (default: the session-name
# $LOCK) so the ticket-scoped claim uses the same mkdir claim and
# stale rule, not a second lock scheme.
stamp_or_fail_loudly() { # stamp_or_fail_loudly [lock path]
    local lk="${1:-$LOCK}"
    if date +%s > "$lk/acquired" 2>/dev/null; then
        return 0
    fi
    # The failed stamp write usually means $lk was mkdir'd mode
    # 000 (umask 0777); BSD/macOS `rm -rf` cannot remove such a directory
    # (EACCES), so restore owner access to the lock this claim created first.
    chmod -R u+rwx "$lk" 2>/dev/null
    rm -rf "$lk" 2>/dev/null
    # A ticket claim is taken while the name claim is held: do not leave that one behind.
    [ "$lk" = "$LOCK" ] || rm -rf "$LOCK" 2>/dev/null
    echo "headed-arm: claimed the lock '$lk' but could not write its acquired stamp - refusing to hold an unstampable lock that could never be reclaimed" >&2
    exit 8
}
steal_stale_lock() { # steal_stale_lock <expected-acquired-stamp> [lock path]
    local expected_at="$1" lk="${2:-$LOCK}" victim stolen_at
    victim="$lk.stale.$$.$RANDOM"
    if ! mv "$lk" "$victim" 2>/dev/null; then
        # Someone else already stole (or the owner released) it first -
        # this attempt lost the race; not an error, just not ours.
        return 1
    fi
    stolen_at="$(cat "$victim/acquired" 2>/dev/null)" || stolen_at=""
    if [ "$stolen_at" != "$expected_at" ]; then
        # We stole the WRONG thing: a fresh, legitimate claim someone else
        # made after we read the stale stamp but before our mv landed. Put
        # it back so the real holder is not clobbered; if the restore
        # itself loses a race (rare), leave the orphaned $victim rather
        # than risk a second bad steal - never claim in this branch either
        # way.
        mv "$victim" "$lk" 2>/dev/null
        return 1
    fi
    rm -rf "$victim" 2>/dev/null
    # prim-ok: a stamped lease claimed across processes with stale-steal; with_lock is a synchronous per-process lock that fails closed on a dead owner
    if mkdir "$lk" 2>/dev/null; then
        stamp_or_fail_loudly "$lk"
        return 0
    fi
    # Another claimant (a fresh arm, or another reclaimer) grabbed the now-
    # empty path in the instant between our mv and our mkdir - lost this
    # race too, not an error.
    return 1
}
claim_lock() { # claim_lock [lock path]
    local lk="${1:-$LOCK}"
    # prim-ok: a stamped lease claimed across processes with stale-steal; with_lock is a synchronous per-process lock that fails closed on a dead owner
    if mkdir "$lk" 2>/dev/null; then
        stamp_or_fail_loudly "$lk"
        return 0
    fi
    local held_at age
    held_at="$(cat "$lk/acquired" 2>/dev/null)" || held_at=""
    case "$held_at" in
        # No readable stamp yet: either a fresh claim (the stamp write above
        # races the mkdir by a hair) or a crash between mkdir and the stamp
        # write - either way, not stale by definition, so not ours to take.
        ''|*[!0-9]*) return 1 ;;
    esac
    age=$(( $(date +%s) - held_at ))
    [ "$age" -ge "$STALE_LOCK_SECS" ] || return 1
    if [ -n "${HEADED_ARM_STALE_HOOK:-}" ]; then "$HEADED_ARM_STALE_HOOK"; fi
    steal_stale_lock "$held_at" "$lk"
}

# A contender that found the lock held used to exit 0 IMMEDIATELY,
# without ever finding out what the holder did - "claim by atomic mkdir AND
# RETRY, never scan-then-create" (this repo's convention) means retrying,
# not giving up on the first no. The lock is only ever held for the
# fraction of a second between a claim and the aliveness check below, so a
# bounded retry of a couple of seconds (never the STALE_LOCK_SECS timeout)
# is enough to observe the holder's actual outcome: if the lock clears and
# pgrep now shows a session running, that is a genuine dedup (exit 0); if
# it clears and no session is running, the holder failed and THIS arm takes
# over the launch. Only real, sustained contention (never resolved within
# the retry budget) falls through to the deferred exit.
#
# ORDER MATTERS: pgrep is checked BEFORE every claim attempt, not just
# after the retries run out. A lock clearing because the holder's launch
# SUCCEEDED must win over this arm racing to grab the now-free lock and
# launching a duplicate - checking pgrep only once, after the whole loop,
# would let a claim attempt slip in on the very iteration the lock frees up
# but before this arm ever looks at pgrep again.
CLAIM_RETRY_ITERS=40
CLAIM_RETRY_SLEEP=0.05
# Named budget for the post-launch pgrep-visibility poll below
# (kept next to the claim-retry constants, same shape).
SESSION_VISIBLE_RETRY_ITERS=100
SESSION_VISIBLE_RETRY_SLEEP=0.05
# The 5s budget above was sized for
# konsole, where the window and the claude exec are effectively instantaneous.
# The macOS shim is NOT: `open -a` has to bring the app up first, measured at
# ~16s for a first-ever (cold) iTerm start and ~1s warm. Left at 5s, a cold
# arm gives up, RELEASES THE LOCK (see the rm -rf "$LOCK" below) and exits 7
# UNCONFIRMED at t=5s -- and then the window opens at t=16s and a real,
# untracked session runs anyway, so the next arm on the same NAME launches a
# genuine duplicate. That is the exact failure the post-launch visibility
# poll and its exit 7 exist to prevent, reached through a budget mismatch instead of a race.
#
# Both budgets are now derived from the SAME env var the shim itself reads
# (KONSOLE_MACOS_STARTUP_TICKS, 0.1s per tick), so they cannot drift apart:
# cover the shim's whole startup budget, THEN still allow the original 5s for
# claude to become visible once the window is actually up. Every macOS launch
# pays this, including one with an explicit KONSOLE_CMD (still an `open -a`-
# shaped launch - see KONSOLE_IS_MACOS_SHIM above); konsole keeps today's 5s.
#
# 10# is load-bearing, not decoration: the shim reads the same var in a `[ ]`
# test, which is always decimal, while THIS is an arithmetic context, where a
# leading zero is octal. Unnormalised, KONSOLE_MACOS_STARTUP_TICKS=0200 makes
# this budget 128 ticks while the shim still waits 200 -- the exact drift the
# shared var exists to prevent -- and 08/09 abort the arm outright with
# "value too great for base".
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
# Exhausting the retry budget used to exit 0, sharing its exit
# code with the genuine-dedup branch above. A holder that crashes while its
# lock is still FRESH (age < STALE_LOCK_SECS) cannot be stolen from for
# 120s - not extended here, a 120s block would be worse - so a contender
# that gives up after ~2s without ever seeing pgrep confirm a running
# session has NOT deduped against anything real: the armed successor may be
# genuinely lost, and reporting that as exit 0 success is exactly the class
# of bug already fixed for an unwritable lock root. An
# indeterminate outcome must not share an exit code with a confirmed one.
if [ "$claimed" -ne 1 ]; then
    echo "$(date +%F_%T) UNRESOLVED: a launch for $NAME is still claimed after waiting, and no running session was ever confirmed - the armed successor may be lost" >> "$LOG"
    exit 6
fi

# Pgrep was only ever checked BEFORE acquiring the lock. A
# contender can see "no session" there, get descheduled, and by the time it
# actually acquires the lock - freed by the ORIGINAL holder's own
# successful launch and release - a genuine session now exists; launching
# at that point would create a real duplicate, exactly the race this lock
# exists to close. Re-check immediately after acquiring, before konsole is
# ever touched: if a session now exists, release the lock this arm just
# took and defer to it instead of launching a duplicate.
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

# Dedup layer 1b: one worker per TICKET, across chiefs. Layer 1 dedups by session name only, so two
# chiefs on one chain could each arm a worker (different N numbers) on the same ticket. A worker name is
# <KEY>-N<digits>[letter]-...: refuse while another live claude session carries the same <KEY>-N prefix with different
# digits (workers b/c of one N are one lineage and still launch). HEADED_ARM_ALLOW_TICKET_DUP=1 in the launching shell
# allows a deliberate second worker. Fails OPEN when the scan itself fails (a workflow guard, not a security fence).
#
# The scan below is a check-then-launch, so it runs under an atomic ticket-scoped claim
# ($LOCKDIR/ticket-<KEY>.lock: the name claim's mkdir, stamp and stale rule). The claim is held from before the scan
# until the post-launch poll below ends (the launched session is then visible to pgrep, or the budget is spent),
# where it is released together with the name claim, so a second arm either finds the claim held or, once it is
# released, finds the first session in its own scan. It is not held through the bus bind that follows.
# A held claim whose holder is another lineage refuses at once (exit 16, the 8436 message); a holder of the SAME N
# (workers b/c of one N) is waited out for the session-visibility budget plus a margin for the launch itself, then
# the arm gives up as exit 6 like an exhausted name claim. A different ticket key is a different claim. An EXIT trap
# releases it on every exit path before the poll ends.
TICKET_LOCK=""
# the holder keeps the claim through its launch (settle plus the visibility poll), so wait that budget plus 2s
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
        echo "headed-arm: refusing to arm $NAME: $TICKET_KEY already has a live worker session ($TICKET_RIVAL). One worker per ticket. Only the operator, from the shell that launches the chief, can allow a second worker on it" >&2
        echo "$(date +%F_%T) REFUSED: $TICKET_KEY already has a live worker session $TICKET_RIVAL - not launching $NAME" >> "$LOG"
        rm -rf "$LOCK" 2>/dev/null
        exit 16
    fi
fi

# Single-writer barrier: seed this worker's exact file holds, past the duplicate-name refusal (exit 6) and
# the ticket-rival refusal (exit 16), so a refused launch leaves no row and a headless launch seeds under its name claim
# alone. Only a worker launch carries HIMMEL_HOLD_KEY (headed-arm-worker.sh sets it); a chief, a judge, a consult, a
# release manager or a relay carries none, and --dry-run exited above. A RESUME doc first re-points its key's rows to
# the new doc and label. Only holds.py exit 1 with a `holds:`
# line on stderr is a refusal (exit 2; the EXIT trap drops the ticket claim); any other outcome warns and launches,
# because a seed fault must never stop a launch (a SyntaxError in holds.py also exits 1, with no `holds:` line).
# WRITE_HOLD_OK=1 (exactly 1) in the launching shell turns a refusal into a warning. repoint and seed share one 60 s deadline,
# under the 120 s claim window (STALE_LOCK_SECS).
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
            # the runnable grant line names the primary checkout's holds.py by absolute path: a trust path carries no bare holds.py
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
                *)  # the line is pasted and run: the primary path, the repo and the file are shell-quoted
                    printf -v _holds_q_holds '%q' "$_holds_primary/scripts/handover/chief-kit/holds.py"
                    printf -v _holds_q_repo '%q' "$REPO"
                    printf -v _holds_q_path '%q' "${_holds_path:-PATH}"
                    _holds_cmd="python3 -I $_holds_q_holds grant --key $HIMMEL_HOLD_KEY --repo $_holds_q_repo"
                    # who may grant it (holds.py grant-route): a trust path needs the chief's own locked doc, a settings or CI path the operator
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
            # the chief reads neither this stderr (a generated launcher keeps it in launch.out, a hand launch sends it to /dev/null) nor
            # the exit code: the log and a BLOCKED bullet on the brief carry the holder and the grant line, and tick surfaces the bullet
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
# A headless launch never reaches konsole; headless_launch exits.
if [ "$HEADLESS" = "1" ]; then
    headless_launch
fi
# Env -u cleared CLAUDE_CODE_CHILD_SESSION and
# CLAUDE_PID but NOT CLAUDE_CODE_SESSION_ID, so the launched claude PROCESS
# inherited the ARMING session's id in its own environ. claude generates
# its own session id and exports the CORRECT one to ITS OWN tool
# subprocesses, so context-fill.sh and anything reading its own env are
# unaffected - what was polluted is the claude process's environ itself,
# exactly the surface this ticket taught people to inspect
# (/proc/<claude pid>/environ), so a stale id there actively misled that
# diagnostic and is how one chief came to see another's session id.
# `--separate` (equivalently `--nofork`) forces konsole to run
# in its own process rather than handing this invocation off to an
# ALREADY-RUNNING konsole instance and letting the pid backgrounded below
# exit immediately - opt-in behaviour verified on this machine
# (`konsole --help` lists it). Without it, the pid this script owns is not
# necessarily the window that got created, so the aliveness check right
# below means nothing on a station that already has a konsole open.
# The recorder branch below runs
# `script -q -a -f "$LOG" -c "$LAUNCH_CMD"`, which is util-linux syntax. BSD
# script (macOS) has neither -f nor -c ("illegal option -- f"; it takes the
# file positionally and the command as trailing argv), so on a Mac the branch
# dies in milliseconds. That is not a rare seam: chief-kit/headed-arm-worker.sh
# exports HEADED_ARM_RECORDER=1 unconditionally for --lane claudex. Refuse
# with the real reason instead of letting the lane fail as a mystery FAILED.
# Gated on KONSOLE_IS_RESOLVED_SHIM, not the platform: with an explicit
# KONSOLE_CMD the `script` argv is handed to a launcher of the caller's
# choosing and may never be executed by BSD script at all (every existing
# --lane claudex case passes a recording stub), so refusing there would
# break a launch that works.
# The lock is already CLAIMED by this point, and the EXIT trap releases only
# the ticket claim - every other refusal past the claim releases this name
# claim by hand (the two session_confirmed branches, the ticket refusal and
# the `cd "$REPO"` guard just above all do).
# Without the release here the refusal holds $LOCK for STALE_LOCK_SECS, so
# the re-arm that follows it -- and on a Mac --lane claudex refuses EVERY
# time, so there always is one -- dies in the claim-retry loop as exit 6
# "the armed successor may be lost" instead of reporting this real reason.
if [ "$RECORDER" = "1" ] && [ "$KONSOLE_IS_RESOLVED_SHIM" = "1" ]; then
    echo "headed-arm: HEADED_ARM_RECORDER=1 is not supported on macOS - the recorder uses util-linux 'script -f/-c' syntax that BSD script rejects, so the --lane claudex tty recorder cannot run here" >&2
    rm -rf "$LOCK" 2>/dev/null
    exit 2
fi
# Claude Code prepends each enabled plugin's bin/ dir onto PATH
# at process startup without checking for an existing copy, so handing this
# inherited (already-duplicated) PATH straight to the nested claude lets the
# duplication compound across every himmel-driven relaunch. Dedupe it here,
# order-preserving, so the child always starts from a clean baseline.
DEDUPED_PATH="$(dedupe_path "$PATH")"

if [ "$RECORDER" = "1" ]; then
    # Give the launcher a real tty via `script` rather than
    # execing it straight under konsole -e (see the RECORDER seam doc
    # above). $LAUNCH_CMD is a single shell-quoted argv string built with
    # bash's own %q, which `script -c` hands to the shell named by ITS OWN
    # $SHELL (or /bin/sh if unset) - NOT necessarily bash (a zsh launching shell would otherwise leak into script's
    # environment and interpret bash's %q quoting under zsh's own rules).
    # BASH_BIN below is passed through `env` as SHELL=... so `script -c`
    # always interprets $LAUNCH_CMD with the same shell that quoted it,
    # regardless of the launching shell. $LAUNCHER itself is NOT
    # force-wrapped in `bash` - the default/non-recorder
    # branch below execs it directly via its own shebang, and forcing
    # `bash "$LAUNCHER"` here only for the recorder path broke a non-bash-script
    # HEADED_ARM_WORKER_CLAUDEX_BIN override (e.g. a compiled binary or a python
    # entrypoint) that works fine under plain exec.
    BASH_BIN="$(command -v bash || echo /bin/bash)"
    LAUNCH_CMD=$(printf '%q ' "${LAUNCH_ARGV[@]}")
    # shellcheck disable=SC2206  # LAUNCHER_ENV is a deliberately
    # word-split list of NAME=VALUE tokens (HEADED_ARM_LAUNCHER_ENV's
    # documented contract above), never a single value.
    # ROLE_ENV_UNSET is either empty or the
    # single literal token pair "-u HIMMEL_CONSOLE_RELAY" --
    # deliberately unquoted, same word-split contract as LAUNCHER_ENV above.
    # script -a -f appends the terminal transcript to $LOG; the outer
    # >> "$LOG" on the konsole launch below separately captures konsole's own
    # launch stdout/stderr (spawn errors before script even starts) into the
    # same file. -a is load-bearing: without it, `script -f` TRUNCATES $LOG on
    # open, discarding whatever the outer >> already wrote there.
    TERM_ARGV=(env -u FLEET_LAUNCH_ATTEMPT -u FLEET_LAUNCH_DOC -u FLEET_LAUNCH_NAME -u FLEET_LAUNCH_MANIFEST -u FLEET_LAUNCH_WORKER_INTENT -u FLEET_LAUNCH_LANE -u CLAUDE_CODE_CHILD_SESSION -u CLAUDE_PID -u CLAUDE_CODE_SESSION_ID -u CLAUDE_CODE_MESSAGING_SOCKET -u CLAUDE_CODE_MESSAGING_TOKEN -u CLAUDE_JOB_DIR -u NO_COLOR $ROLE_ENV_UNSET
        CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=1 HIMMEL_INITIATIVE="$INIT" ARMAUTOMERGE=1 ${CHIEF_ENV[@]+"${CHIEF_ENV[@]}"} ${SIGNER_ENV[@]+"${SIGNER_ENV[@]}"} SHELL="$BASH_BIN" $LAUNCHER_ENV ${LAUNCHER_ENV_LINES[@]+"${LAUNCHER_ENV_LINES[@]}"} ${SUBAGENT_CAPS_ENV[@]+"${SUBAGENT_CAPS_ENV[@]}"} PATH="$DEDUPED_PATH"
        script -q -a -f "$LOG" -c "$LAUNCH_CMD")
else
    # shellcheck disable=SC2206  # LAUNCHER_ENV and ROLE_ENV_UNSET
    # word-split, same contract as the recorder branch above.
    TERM_ARGV=(env -u FLEET_LAUNCH_ATTEMPT -u FLEET_LAUNCH_DOC -u FLEET_LAUNCH_NAME -u FLEET_LAUNCH_MANIFEST -u FLEET_LAUNCH_WORKER_INTENT -u FLEET_LAUNCH_LANE -u CLAUDE_CODE_CHILD_SESSION -u CLAUDE_PID -u CLAUDE_CODE_SESSION_ID -u CLAUDE_CODE_MESSAGING_SOCKET -u CLAUDE_CODE_MESSAGING_TOKEN -u CLAUDE_JOB_DIR -u NO_COLOR $ROLE_ENV_UNSET
        CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=1 HIMMEL_INITIATIVE="$INIT" ARMAUTOMERGE=1 ${CHIEF_ENV[@]+"${CHIEF_ENV[@]}"} ${SIGNER_ENV[@]+"${SIGNER_ENV[@]}"} $LAUNCHER_ENV ${LAUNCHER_ENV_LINES[@]+"${LAUNCHER_ENV_LINES[@]}"} ${SUBAGENT_CAPS_ENV[@]+"${SUBAGENT_CAPS_ENV[@]}"} PATH="$DEDUPED_PATH"
        "${LAUNCH_ARGV[@]}")
fi

# tab_launch - unless worker tabs are off: open this worker as a new tab in its
# chief's host window (a konsole D-Bus newSession) instead of a
# --separate window of its own, and point KPID at that window. The tab's
# process is the worker itself (runCommand execs it over the tab's shell),
# so closing a worker - close-wrapped-worker TERMs its claude pid - closes only
# its tab, and a crashed worker leaves only its own tab dead.
# The tab's shell inherits the WINDOW's environment (the launch that opened it), not
# this arm's, so the tab runs a one-shot script that rebuilds this arm's env
# with `env -i`, keeping only the tab's own terminal variables. That script
# holds this env (secrets included) for the second it takes the tab to start:
# it is written 0600 inside this arm's claim lock (under the validated 0700
# lock root), deletes itself first thing, and goes with the lock either way.
TAB_SESSION=""
TAB_WINDOW_FILE=""
TAB_RECORD=0
# tab_predecessor_name <chief name> - print the name of the chief this one
# succeeded: the previous letter of its -nextleg-<date><LETTERS> part (FY -> FX,
# AA -> Z), same date and suffix. Returns 1 when the name has no such part or
# the letter is A (the first of the day has no predecessor).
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
# tab_live_window <chief name> - print the pid recorded for that chief's tab
# window when it is a live host window. Returns 1 for no record or any other pid.
tab_live_window() {
    local w
    w="$(cat "$LOCKDIR/tabs-$1.window" 2>/dev/null)"  # swallow-ok: no readable record means no window to adopt
    tab_host_window "$w" || return 1
    printf '%s\n' "$w"
}
# tab_chain_window <chief name> - print the newest live konsole window recorded
# by any chief of the same chain (same name apart from the date and letters),
# newest record first, at most 30 records. Returns 1 when there is none.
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
tab_launch() {
    local wpid sid tab_sh kv pred record=1 adopt_record=0 f
    for f in "${HIMMEL_CONFIG_DIR:-$HOME/.himmel}/himmel.conf.local" "${HIMMEL_CONFIG_DIR:-$HOME/.himmel}/himmel.conf"; do
        case "$(sed -n 's/^worker_tabs=//p' "$f" 2>/dev/null | head -n 1)" in off) return 1 ;; '') ;; *) break ;; esac  # swallow-ok: an unreadable config holds no off key
    done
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
    # The leading space keeps the line out of the tab shell's history.
    if ! "$QDBUS" "org.kde.konsole-$wpid" "/Sessions/$sid" runCommand " exec bash $tab_sh" >> "$LOG" 2>&1; then
        # The tab exists and the typed line may still have been delivered: a second window under this attempt could start a
        # second worker. Keep the tab as this launch's window; the post-launch poll below confirms a worker or reports the
        # launch unconfirmed (exit 7), which a managed attempt records as unknown and never retries blindly.
        echo "$(date +%F_%T) WARN: tab launch for $NAME is ambiguous (runCommand on /Sessions/$sid failed after the tab opened) - not opening a second window" >> "$LOG"
    fi
    TAB_RECORD=$adopt_record
    KPID="$wpid"
    TAB_SESSION="$sid"
}

_ha_commit=()
[ "$_HA_BRAKE_OFF" != 1 ] || _ha_commit=(--brake-off)
fleet_launch_commit ${_ha_commit[@]+"${_ha_commit[@]}"} || { echo 'headed-arm: fleet-paused: final commitment refused' >&2; exit 10; }
if ! tab_launch; then
    "$KONSOLE" --separate --workdir "$REPO" -p "tabtitle=$NAME" -e "${TERM_ARGV[@]}" >> "$LOG" 2>&1 &
    KPID=$!
fi

# The arm log ($LOG) lives on tmpfs under /run/user and is gone
# at the next reboot, and it is the only place a chief's launch context was
# recorded - so the context attribution was unrecoverable for every
# chief before the last boot. Write the mode durably, at launch (retention
# on a timer would still lose whatever was written since its last copy), as a
# row in the launch record dir (btrfs, already the cost cohort's
# source, already removed by uninstall): one more line format in the same
# per-session file, keyed `headed-arm:` so it cannot read as a worker's
# `headed-arm-worker:` profile line. Chief arms only - a worker's own record is
# headed-arm-worker.sh's, and it is always `standard`. Best-effort like that
# one: a record that cannot be written is noted in $LOG, never stops the
# launch (the reader then says `unknown`, never a proxy). The row itself comes
# from chief_context_write_record (scripts/lib/chief-context.sh), the same
# function arm-resume.sh calls, so the two arming paths write one
# shape.
if [ "$ROLE" = "chief" ]; then
    if ! chief_context_write_record "$NAME" "$CONTEXT" "$_headed_context_source" "$AUTOCOMPACT"; then
        echo "$(date +%F_%T) WARN context record NOT written under ${CHIEF_CONTEXT_RECORD_DIR:-<no cache dir>} (this chief's launch context is unrecoverable after a reboot)" >> "$LOG"
    fi
fi

# Settle briefly, then note whether the process still looks alive
# - see the header CR-fixes note.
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
    # Same stdout-report-not-error reasoning as arm-resume.sh's
    # context line -- report the resolved mode next to the launch record it
    # governs, not just at usage-error time.
    echo "$(date +%F_%T) $CONTEXT_REASON (autocompact=$AUTOCOMPACT)" >> "$LOG"
    # Record the reconciled budget next to the
    # launch it governs, same stdout-report-not-error reasoning as the context
    # line above. An UNCONFIRMED on a Mac is then readable against the budget
    # that actually applied, instead of the 5s konsole default one might assume.
    if [ "$KONSOLE_IS_MACOS_SHIM" = "1" ]; then
        echo "$(date +%F_%T) macOS launch: session-visibility budget $SESSION_VISIBLE_RETRY_ITERS iters x ${SESSION_VISIBLE_RETRY_SLEEP}s (covers the launcher startup budget of ${KONSOLE_MACOS_STARTUP_TICKS:-200} ticks, then the standard post-launch allowance)" >> "$LOG"
    fi
fi
# Even with --separate above, a dead pid at this point is not
# treated as failure ON ITS OWN anymore - `kill -0` failing used to
# short-circuit straight to FAILED (exit 1), which misread a SUCCESSFUL hand-off as a failed launch
# on any station where a hand-off (or a future konsole ignoring the flag)
# let this pid exit after a launch that actually SUCCEEDED. The
# session_confirmed() poll below now ALWAYS runs regardless of $sv_alive;
# only "never confirmed AND the pid is also gone" reaches exit 1 below.
#
# The lock used to be released the instant konsole survived the
# 0.3s settle, before the named claude process was actually visible to
# pgrep. During a slow terminal/claude startup, another contender could
# claim the freed lock in that window and launch a genuine duplicate.
# Poll for the SAME literal-name match the dedup layers use, on a bounded
# budget; release regardless once the budget expires (holding the lock
# forever is worse than a rare missed duplicate window), but log a slow
# start plainly so it is visible rather than silent.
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
# The budget expiring used to log a WARNING and still exit 0
# -- the SAME code as "launched and confirmed". A konsole that survives
# its 0.3s settle but whose claude child then fails (or never appears)
# was reported as a successfully armed successor when no session
# exists: the same class this file has now fixed twice (exit 5 for an
# unwritable lock root, exit 6 for an exhausted claim retry). An
# outcome we could not CONFIRM must not share an exit code with one we
# did. The lock is still released either way -- holding it forever is
# worse -- but a confirmed launch and an unconfirmed one are DIFFERENT
# outcomes now.
#
# RESOLVED IN FAVOUR OF LOUDNESS, deliberately: a genuinely slow
# terminal/claude startup now also reports failure, and that is
# accepted - a claude process appears in pgrep at exec time, long
# before it finishes loading, and the budget above is already ~5s
# (SESSION_VISIBLE_RETRY_ITERS * SLEEP). A 5s miss on a process that
# should already be exec'd is genuinely suspicious, not routine, so
# treating it as confirmed-failure is the correct default, not an
# overreaction.
# The ticket claim goes with the name claim: the bus bind and the waker below can
# outlast a sibling's wait, and the session is already visible to its scan.
rm -rf "$LOCK" 2>/dev/null
if [ -n "$TICKET_LOCK" ]; then rm -rf "$TICKET_LOCK" 2>/dev/null; TICKET_LOCK=""; fi
if [ "$sv_indeterminate" -eq 1 ]; then
    echo "headed-arm: pgrep scan failed confirming the post-launch session for $NAME - refusing to report an indeterminate scan as either success or failure" >&2
    echo "$(date +%F_%T) INDETERMINATE: pgrep scan failed confirming $NAME after launch" >> "$LOG"
    exit 9
fi
if [ "$sv_seen" -eq 1 ]; then
    # Bind the confirmed claude pid to the name the launcher
    # registered. Best-effort: a failed bind leaves the session unbound (bus
    # send refused) and never changes the launch result.
    if [ "$BUS_BIND" = "1" ] && [ -n "$SESSION_PID" ]; then
        # Background + poll, not `timeout`: portable to bash 3.2 / macOS, and
        # the output goes to a file so no pipe is held open by a stuck child.
        bus_tmp="$(mktemp "${TMPDIR:-/tmp}/headed-arm-bus.XXXXXX" 2>/dev/null)" || bus_tmp=/dev/null
        "$BUS_CLI" bind "$NAME" "$SESSION_PID" >"$bus_tmp" 2>&1 &
        bus_pid=$!
        bus_n=0
        bus_timed_out=0
        while kill -0 "$bus_pid" 2>/dev/null; do
            if [ "$bus_n" -ge "$BUS_BIND_SECS" ]; then
                kill "$bus_pid" 2>/dev/null
                bus_timed_out=1
                # SIGTERM can be ignored or deferred: one second of grace,
                # then SIGKILL, so the `wait` below can never block.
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
    # A tab-mode worker shares its window, so it is tracked by its own pid:
    # the window outlives it.
    waker_pid="$KPID"
    if [ -n "$TAB_WINDOW_FILE" ] && [ -n "$SESSION_PID" ]; then
        waker_pid="$SESSION_PID"
        echo "$(date +%F_%T) tab session pid=$SESSION_PID for $NAME" >> "$LOG"
    fi
    # One waker per headed worker, detached from this script and the worker (own
    # session, no stdio held), bound to this konsole: it stops itself once the
    # window's pid (a tab's worker pid) is gone. Best-effort like the bind above.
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
# Only reached once session_confirmed has ALSO never found a
# real claude process within the whole post-launch budget - see the note
# above the poll. A dead pid alone is no longer sufficient on its own.
if [ "$sv_alive" -eq 1 ]; then
    echo "$(date +%F_%T) UNCONFIRMED: konsole (pid $KPID) survived its settle, but $NAME never became visible to pgrep within the post-launch budget - no session was ever confirmed for $NAME" >> "$LOG"
    exit 7
fi
echo "$(date +%F_%T) FAILED: konsole (pid $KPID) exited immediately for $NAME - see $LOG for its output" >> "$LOG"
exit 1
