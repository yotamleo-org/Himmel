#!/usr/bin/env bash
# launch-guard-ok-file: folder checked by launch-guard-check.sh in arm-resume.sh
# arm-resume.sh — actually create the scheduled relaunch + dedupe.
#
# Unlike scripts/handover/schedule-resume.sh (which prints the
# platform scheduler command for operator copy-paste review), this
# script:
#   1. dedupes against the CURRENT handover's HIMMEL-Resume-<name> job
#      in the OS scheduler — refuses (rc=3) or replaces with --force,
#      so we never end up with two claude sessions cron-relaunched for
#      the SAME handover (the user's stated requirement).
#      Distinct handovers each get their own slot; pass
#      --dedup-any to instead defer to ANY existing slot (the auto-arm
#      watchdog safety-arm semantics — never queue a duplicate relaunch).
#   2. directly invokes at / crontab — does NOT round-trip
#      through schedule-resume.sh's mixed prose+command stdout (the
#      v1 attempt at this script did, which silently failed because
#      bash parsed the prose lines as commands and the banner lied
#      about success)
#   3. injects a HIMMEL-Resume-<task_name> marker into the at-job
#      body so POSIX dedup actually matches (v1 grepped for a marker
#      that schedule-resume.sh never emitted)
#   4. emits a loud post-arm banner reminding operator to /exit
#   5. makes the relaunch self-cleaning: the spawned launcher deletes
#      its OWN scheduler entry as its first action (crontab entry self-removes; at auto-removes), so a
#      fired slot never lingers to block a same-handover re-arm or fire
#      twice.
#   6. checks for time collisions with other HIMMEL-* claude-launching
#      scheduled tasks: HARD-REFUSES (rc=6) on an exact-
#      minute match; WARNs (continues) within ±COLLISION_WINDOW_MINUTES
#      (default 5 min). --force bypasses both. --dedup-any arms run
#      WARN-ONLY so unattended watchdog arms never refuse.
#
# This is the *arm* half  (auto-resume on usage-cap
# detection). The *detect* half (monitoring claude-statusline / API
# rate-limit signals to auto-trigger this) is a separate wedge.
#
# Usage:
#   bash scripts/handover/arm-resume.sh \
#     --handover <path> [--time <HH:MM|smart|auto>] [--force] [--dedup-any] [--dry-run]
#
# Required:
#   --handover <path>  Resume marker file path. Must exist. Pasted into
#                      the claude relaunch prompt so the next session
#                      picks up state.
#
# Optional:
#   --time <HH:MM|smart|auto>
#                      Default: smart -- omitting --time is
#                      exactly `--time smart`. An explicit HH:MM is 24h local
#                      time (today if future, tomorrow if past), is never moved
#                      forward, and a lapsed one still refuses; auto is
#                      unchanged.
#   --force            Replace the existing same-handover HIMMEL-Resume job
#                      (always THIS handover's own job only — never a sibling
#                      chain's, even under --dedup-any).
#                      Default refuses (rc=3) — explicit opt-in only.
#                      Also bypasses the time-collision check.
#   --long-gap         Sanction a far park: an explicit HH:MM more than 60 min
#                      out (rc=9), OR --time smart resolving to a
#                      multi-hour/day quota-exhaustion park
#                      (rc=19). Default REFUSES both so a long wait is an
#                      explicit choice, not a silent default (ALWAYS-CONTINUE:
#                      an orchestrator worker arms <=30-60 min out while work
#                      remains). ARM_RESUME_SAFETY_ARM=1 is exempt from BOTH
#                      guards. The "smart/auto sentinels are exempt" wording
#                      this replaced was stale/scoped wrong: that exemption is
#                      structural and rc=9-only (that guard lives in the
#                      explicit-HH:MM branch, which smart/auto never reach) --
#                      it never covered smart's OWN rc=19 park refusal, which
#                      --long-gap is what overrides.
#   --dedup-any        Dedup against ANY HIMMEL-Resume job, not just this
#                      handover's.
#   --source-key <tag> Stable dedup identity for one SOURCE; see
#                      the --help text.
#   --limit-reset <tag> Mark a usage-limit arm and key it on this handover plus
#                      the limit's reset time: replaying a pair whose arm already
#                      fired is a no-op (rc 0), and a fourth restart inside
#                      5 minutes is refused (rc=23). --force bypasses both.
#   --dry-run          Print what would be scheduled, touch nothing.
#
# Env:
#   ARM_MAX_SLOTS           Soft cap on concurrent resume slots (default 4, 0
#                           disables). Arming past it WARNs but never blocks.
#   COLLISION_WINDOW_MINUTES Minutes around another HIMMEL-* task's fire time
#                           that trigger a WARN (default 5). An exact-minute
#                           match always refuses (rc=6) unless --force.
#   ARM_COLLISION_WINDOW    Test seam: overrides COLLISION_WINDOW_MINUTES.
#   ARM_RESUME_SAFETY_ARM   Internal signal (=1) marking an automated
#                           machine-wide SAFETY arm (auto-arm-on-cap.sh,
#                           spawn-glm cap-respawn) so the long-gap
#                           guard exempts it. NOT a public flag: set only by
#                           the in-repo automated callers in their child env.
#   ARM_NAME_TEMPLATE       Naming template for the derived session identity
#                           placeholders {ticket} {slug}
#                           {session}. Unset = the built-in ticket-first
#                           composition. See _compose_arm_name.
#   ARM_WITH_LIVE_WORKERS   Exact value 1 bypasses the live lane-worker guard
#                           with a loud warning. Use only when intentionally
#                           killing in-flight workers at session exit. Also
#                           downgrades a reconcile/census tool FAILURE (e.g. a
#                           malformed meta.json) from a hard refusal to a loud
#                           warning naming the offending path;
#                           without it, that failure exits 2 unconditionally.
#   ARM_TICKET_DUP_OK       Exact value 1 overrides the ticket-level
#                           mutex refusal (rc 13) -- arms anyway when this
#                           ticket already has another slot under a different
#                           handover. Env twin of --force for this check.
#   ARM_VAULT_CWD_OK        Exact value 1 overrides the single-writer
#                           auto-detected-cwd refusal (rc 14) -- arms anyway
#                           into a vault/state repo with no explicit
#                           --cwd/--worktree/resume_cwd:.
#   ARM_RUNNER_DIR          Test seam / override for where crontab arms
#                           (macOS, and the Linux crontab fallback) write
#                           their generated runner (+ .command) files.
#                           Default: $HOME/.claude/handover/arm-runners.
#                           Files are chmod 700; the dir is mkdir -p'd.
#   ARM_TERMINAL_APP        macOS crontab arms only: which app `open -a`
#                           launches the relaunch in (cron has no TTY, so a
#                           headless launch would be invisible). Default:
#                           inferred from TERM_PROGRAM at arm time
#                           (iTerm.app -> iTerm, Apple_Terminal -> Terminal,
#                           else Terminal). "none" opts out to a headless
#                           inline launch (the Linux crontab fallback's only
#                           mode). A bad app name WARNs and falls back to
#                           Terminal rather than refusing the arm.
#   ARM_APP_DIRS            Test seam / override for the colon-separated list
#                           of directories arm-time app resolution searches
#                           for "<ARM_TERMINAL_APP resolved name>.app" (macOS
#                           crontab arms only). Default:
#                           /Applications:/Applications/Utilities:/System/Applications:/System/Applications/Utilities:$HOME/Applications
#                           (the last entry is where an operator's own
#                           user-installed iTerm typically lives). A miss
#                           WARNs and falls back to Terminal, same as an
#                           unknown ARM_TERMINAL_APP.
#
# Exit codes:
#   0  scheduler armed (or printed under --dry-run)
#   1  usage / input error
#   2  required tool missing or env unusable (no at/crontab;
#      no platform match; dedup-check tool itself errored — fail-closed
#      rather than risk a duplicate)
#   3  dedup block — a same-handover HIMMEL-Resume job exists (or, under
#      --dedup-any, any HIMMEL-Resume job exists); pass --force to replace
#   4  scheduler invocation failed (job NOT armed; stderr above)
#   5  refused — --channels passed while the bun Telegram bridge is live
#      (a 2nd getUpdates consumer 409s + the dev-channels prompt
#      hangs an unattended relaunch). Drop --channels (the bun bridge owns
#      Telegram) or, after stopping the bridge, override with ARM_CHANNELS_OK=1.
#   6  time collision — the requested time exactly matches another HIMMEL-*
#      scheduled task. Pass --force to override, or choose a
#      different time (suggest_free_slot prints nearby free options).
#   7  refused — the handover's queue lock (scripts/handover/queue-lock.sh)
#      is currently FRESH: a session is LIVE on this queue right now
# Override with QUEUE_LOCK_TAKEOVER=1.
#   8  refused — this handover already has a PENDING arm recorded on
#      ANOTHER host in the cross-machine arms registry (the
#      win2+main double-arm shape). Override with ARM_DUP_OK=1. A record
#      stops being PENDING (and stops causing this refusal) once the arm it
#      names actually fires and the relaunched session acquires its queue
#      lock — queue-lock.sh CONSUMES (drops) it at that point;
#      this script also prunes ITS OWN host's prior records for the same
#      handover on every re-arm, so neither a fired arm nor a superseded
#      re-arm blocks a later cross-host arm forever.
#   9  long-gap refused — an explicit --time HH:MM more than 60 min out
#      without --long-gap. Pass --long-gap to sanction an
#      overnight/idle wait, or pick a nearer --time. Automated safety arms
#      (ARM_RESUME_SAFETY_ARM=1) are exempt; smart/auto sentinels are exempt
#      by design.
#   19 quota-park refused — --time smart resolved to a multi-hour/day park at
#      the next usage-window reset: refuses FAST, before
#      the worker census / queue-lock / shipped-work-preflight phases spend
#      real wall-clock discovering the same park anyway. Pass --time HH:MM to
#      arm a specific slot instead, or --long-gap to accept the park.
#      ARM_RESUME_SAFETY_ARM=1 is exempt, same as the rc 9 guard.
#   12 temp-target refused — the resolved work directory OR the handover file
#      itself lives under a TEMP/scratch root, so arming would
#      create a REAL scheduled task launching an UNATTENDED session against a
#      throwaway path. Set ARM_FIXTURE_OK=1 (or the original ARM_TEMP_CWD_OK=1)
#      when that is genuinely intended (a test harness arming its own fixture).
#      --dry-run is exempt.
#   11 shipped-work refused — the work this handover re-arms already looks
#      landed: its ticket is Done/Closed, or its branch has a
#      MERGED PR, or an OPEN+MERGEABLE one. The ERR names which check tripped.
#      Only POSITIVE evidence refuses — a missing gh/Jira CLI, no network or a
#      detached HEAD skip the probe. Pass --force or set ARM_SHIPPED_OK=1 for a
#      deliberate follow-up worker on the same ticket.
#   10 live workers refused — one or more GLM/claudex bridge rows are running
#      with a live or unprobeable pid. Unprobeable fails closed as
#      possibly alive. Wait for them or explicitly set ARM_WITH_LIVE_WORKERS=1
#      to accept that session exit may kill them.
#   13 ticket-dup refused — this ticket already has another armed resume slot
#      under a DIFFERENT handover file. The identity dedup (rc 3)
#      only catches the SAME handover armed twice; this catches two handovers
#      naming the same ticket. Pass --force or set ARM_TICKET_DUP_OK=1 for a
#      deliberate parallel worker on the same ticket.
#   18 unguarded-folder refused — the resume folder (for --worktree, the checkout
#      the worktree is cut from) would not load the himmel guard hooks (checked by
#      scripts/lib/launch-guard-check.sh at arm time, before any worktree, at job or
#      state write). Set UNGUARDED_LAUNCH_OK=1 in the launching shell to arm it
#      with one WARN. --dry-run reports the refusal and exits 0.
#   14 vault-cwd refused — no --cwd/--worktree/resume_cwd: named a work repo,
#      so the auto-detected cwd (the handover's own git toplevel) would be
#      used, and that directory is a SINGLE-WRITER repo — e.g. a
#      himmel/code handover parked in the luna vault, about to arm INSIDE the
#      vault and inherit its direct-to-main commit behavior. Set
#      'resume_cwd: <work-repo>' in the handover frontmatter, pass
#      --cwd/--worktree, or set ARM_VAULT_CWD_OK=1 if arming into the vault is
#      genuinely intended. --dry-run is exempt.
#   15 already-fired refused — the flow-run ledger holds an `armed-resume`
#      start row for THIS task name with NO matching end row, i.e. this
#      handover's arm fired and that run never recorded completion
# The scheduler reads clean because a fired arm deletes its
#      own registration, so rc 3 cannot see it; re-arming would put a SECOND
#      session on one seat. A run that COMPLETED never trips this (stable
#      handovers re-arm all day), and ARM_RESUME_SAFETY_ARM=1 is exempt. Pass
#      --force when the session is known gone (crashed before its end row).
#   16 --list-temp-arms found at least one armed entry targeting a temp/scratch
#      path. REPORT ONLY — nothing is ever deleted. 0 = clean.
#   17 split-worker refused — the handover is `<prefix>-session-N.md` and its
#      sibling `<prefix>-session-<N-1>.md` was written inside this worker window
#      AND was never itself a relaunch point (no `armed-resume` ledger row
#      names its arm identity): one worker wrote two numbered files and is arming the
#      wrong half, so the other half's state would be orphaned.
#      Fold them into ONE file and arm that; ARM_SPLIT_WORKER_OK=1 or --force opts
#      out. Safety arms (ARM_RESUME_SAFETY_ARM=1) are exempt.
#   20 fable-tier refused — --model names a Fable-family model on a
#      non-chief arm with no --fable-ok (operator ruling 30:
#      "we shouldn't arm fable unless theres a good reason"). Pass
#      --fable-ok "<reason>" to arm it anyway, or drop --model to get the
#      opus default. *-chief.md handovers are exempt (ruling 25 -- the
#      chief lane is ALWAYS Fable). rc 0-19 were already taken by this
#      script, so 20 is the first free code.
#   21 base-not-verified refused — the handover's `fence:` frontmatter key
#      (chief ruling 66) names a fence scripts/chief/base-status.sh
#      could not certify clean: it reported a PENDING/RED merged PR, OR it
#      could not run at all (missing script, gh query error, a truncated
#      merged-PR list) — a certification failure refuses exactly like a
#      certified-dirty base, never a silent unchecked proceed (CR finding
#      codex-1). Docs with no `fence:` key are unaffected. Pass
#      --provisional-base-ok to arm anyway — this WARNS loudly and prints
#      the warning text (paste it into the worker's first message per ruling
#      66) instead of refusing.
#   22 fleet-size cap refused — scripts/lib/usage-preflight.sh
#      reported SKIPPED-FLEET: the number of live workers is already at
#      or above HIMMEL_FLEET_CAP (default 4; concurrency, not bank
#      exhaustion, burned the fleet on 2026-09-07). Checked at
#      ARM time (before the scheduler entry is created), --dry-run exempt.
#      Set FLEET_CAP_OK=1 in the LAUNCHING shell to arm anyway.
#      Also 22: managed fleet control refused — the scope `resolve` failed,
#      the fleet slots could not be read, or scripts/lib/fleet-launch.sh could
#      not be loaded to build the managed runtime line.
#      Also 22: the seams of the scheduled job could not be determined —
#      chokepoints.json is missing, unreadable or has no usable entry for
#      scripts/lib/usage-preflight.sh; nothing is scheduled.
#   23 restart cap refused — a --limit-reset arm found three `armed-resume`
#      start rows for this handover's task in the flow-run ledger inside the
#      last 5 minutes (a crash loop). --force overrides. A --limit-reset
#      replay of a (handover, reset) pair whose arm already FIRED is NOT an
#      error: it exits 0 without arming (the limit-resume key). A pair whose
#      arm never fired (cancelled, reaped) re-arms.
#   25 prompt-target refused — the model is older than the version the Launch
#      preamble of docs/handover/afk-mode.md is written for, or the record of
#      target versions cannot be read. Launch the model the message names, or
#      set PROMPT_TARGET_OK=1 in the launching shell to arm it anyway.
#   26 no route — no --model was given and scripts/lanes/route.mjs gave no
#      route for the resume's kind (node missing, the router failed or
#      refused). Pass --model <name> to arm on a named model.
#   77 test-run refused — a test on the station tried to install a real crontab
#      entry or at job, or (hard removal only) to remove a superseded one
#      (scripts/lib/test-run-guard, exit 77); nothing was scheduled or removed.
#      A soft removal, run after the new arm stands, refuses with a WARN and
#      leaves the old entry in place instead of exiting. Run the suite on a
#      test VM, or put a stub crontab/at on PATH. --dry-run is exempt.
set -euo pipefail
case "${BASH_SOURCE[0]}" in */*) _csg_dir="${BASH_SOURCE[0]%/*}" ;; *) _csg_dir=. ;; esac
_csg_lib="$_csg_dir/../lib/chokepoint-seam-guard.sh"
# shellcheck source=scripts/lib/chokepoint-seam-guard.sh
# shellcheck disable=SC1091
if ! { [ -r "$_csg_lib" ] && . "$_csg_lib"; }; then
    echo "arm-resume.sh: cannot load $_csg_lib - refusing" >&2
    exit 96
fi
chokepoint_seam_guard scripts/handover/arm-resume.sh || exit 96

RESUME_TIME=""
_TIME_GIVEN=0
HANDOVER_PATH=""
FORCE=0
DRY_RUN=0
RESUME_CWD_OVERRIDE=""
CHANNELS=""
MODEL=""
EFFORT=""
PROFILE=""
FABLE_OK=""
SHIP_ONLY=0
_arm_profile_settings_flag() {
    local prof="$PROFILE" settings
    if [ -z "$prof" ]; then
        if [ -n "$HANDOVER_PATH" ] && [ -f "$HANDOVER_PATH" ]; then
            prof=$(bash "$SCRIPT_DIR/../lanes/role-profile.sh" "$HANDOVER_PATH") || prof="user"
        else
            prof="user"
        fi
    fi
    settings=$(bash "$SCRIPT_DIR/../lanes/profile-settings.sh" "$prof") || {
        echo "ERR arm-resume: plugin profile '$prof' did not resolve; refusing to arm a relaunch with the full plugin set. Fix the profile or pass --profile <name>." >&2
        exit 2
    }
    printf -- '--settings %s ' "$(printf '%q' "$settings")"
}
_bus_rebind_line() {
    local name="$SESSION_NAME" secs="${ARM_RESUME_BUS_REBIND_SECS:-15}" bus
    [ "${ARM_RESUME_UNAME:-$(uname -s)}" = Linux ] || return 0
    case "$name" in
        ''|[!A-Za-z0-9]*|*[!A-Za-z0-9._-]*) return 0 ;;
    esac
    [ -f "${XDG_STATE_HOME:-$HOME/.local/state}/himmel/bus/peers/$name.json" ] || return 0
    case "$secs" in ''|*[!0-9]*) secs=15 ;; esac
    bus="${ARM_RESUME_BUS_CLI:-$SCRIPT_DIR/../../marketplace/plugins/himmel-bus/bin/bus}"
    printf 'bash %s %s %s %s 60 %s < /dev/null > /dev/null 2>&1 &' \
        "$(printf '%q' "$SCRIPT_DIR/arm-resume-bus-rebind.sh")" "$(printf '%q' "$name")" \
        "$(printf '%q' "$bus")" "$(printf '%q' "$1")" "$secs"
}
CONTEXT_MODE=""
AUTOCOMPACT=""
TIER=""
DEDUP_ANY=0
SOURCE_KEY=""
LIMIT_RESET=""
WORKTREE_BRANCH=""
AUTOMERGE=0
NO_AUTOMERGE=0
LONG_GAP=0
LIST_TEMP_ARMS=0
SAFETY_CHILD=0
PROVISIONAL_BASE_OK=0

_epoch_hhmm() { py_armor_capture -c 'import sys,datetime; print(datetime.datetime.fromtimestamp(int(sys.argv[1])).astimezone().strftime("%H:%M"))' "$1" && printf '%s\n' "$PY_ARMOR_OUT"; }

usage() {
    cat <<'EOF'
Usage: arm-resume.sh --handover <path> [--time <HH:MM|smart|auto>] [--force] [--long-gap] [--dedup-any] [--source-key <tag>] [--limit-reset <tag>] [--dry-run] [--automerge] [--no-automerge] [--safety-child] [--model <name>] [--effort <level>] [--ship-only] [--fable-ok <reason>] [--context <1m|standard>] [--tier worker] [--provisional-base-ok]

Arms the OS scheduler to relaunch claude at the given time with a
resume prompt referencing the given handover file. Dedup-guarded
against existing HIMMEL-Resume-* jobs; pass --force to replace.

Required:
  --handover <path>    Resume marker file (must exist)

Optional:
  --time <HH:MM|smart|auto>
                       Default: smart (omitting --time is exactly --time smart).
                       24h local time, OR a sentinel resolved from the
                       claude-statusline usage cache:
                         smart — usage-aware: relaunch ASAP when the bank
                                 has headroom, else wait for the binding
                                 window's reset (scripts/handover/resume-slot.sh).
                                 Maximizes throughput — the default.
                         auto  — next 5-hour cap reset regardless of headroom
                                 (scripts/handover/cap-reset-time.sh).
                       An explicit HH:MM is never moved forward. A past HH:MM
                       rolls to tomorrow; sentinels carry their own (possibly
                       multi-day) date.
  --cwd <path>       Working directory for the relaunched claude.
                     Default: git toplevel containing the --handover
                     file. Override when the handover lives in a
                     different repo than the one claude should run
                     from (e.g. hop.sh writes the snapshot under
                     the state repo but the origin session was in himmel).
                     If the handover file's YAML frontmatter contains
                     'resume_cwd: <path>', that value is used when
                     --cwd is omitted (set this for cross-repo
                     handovers so the correct repo is used without
                     requiring an explicit --cwd every time).
  --worktree <branch>  Run the relaunch in a FRESH himmel worktree for
                     <branch> (type/slug) instead of a shared checkout —
                     for code arms that must not collide with concurrent
                     github-sync / Telegram-bridge sessions. Creates the
                     worktree at arm time and resumes there. Mutually
                     exclusive with --cwd (the worktree IS the cwd). A
                     handover 'resume_worktree: <branch>' frontmatter key
                     does the same when the flag is omitted.
  --channels <spec>  Pass --channels <spec> to the relaunched claude so
                     the spawned session opens that channel. NOT for
                     Telegram: the always-on bun bridge
                     owns the single getUpdates slot, so a --channels
                     Telegram relaunch 409s against it AND its dev-channels
                     prompt hangs an unattended launch. This script REFUSES
                     --channels (rc=5) while the bun bridge is live — drop
                     it and relaunch PLAIN (bridge reaches Telegram on its
                     own). Override only after `bun supervisor.ts --kill`
                     with ARM_CHANNELS_OK=1. Omit for a silent relaunch.
  --profile <name>   Plugin profile for the relaunched claude,
                     applied as `--settings <resolved file>`. Omitted: the
                     role is read from the handover doc (a `profile:` line,
                     else chief / worker-impl / user). Fails closed.
  --model <name>     Pass --model <name> to the relaunched claude (e.g.
                     opus, sonnet, haiku, or a full model id). Passed
                     through verbatim — no validation against a model
                     list. Omitted, the model and effort are the route
                     scripts/lanes/route.mjs gives the resume's kind: a
                     *-chief.md or *-console.md handover is kind chief, a
                     ship-only resume (--ship-only) is kind
                     ship-only-resume, a handover with a Proof leg line
                     is kind proof-run, else its Leg kind line (design or
                     build; build when it has none). With no route the
                     arm is refused (rc=26). The relaunch carries the
                     route's --effort, and its launch record the route id
                     and that effort. A *-chief.md handover may pin a
                     Fable-family model.
                     A Fable-family value (matched by
                     substring, e.g. fable, claude-fable-5) on a
                     non-chief arm is refused (rc=20) unless paired
                     with --fable-ok. Not part of the dedup identity:
                     the same handover still dedupes regardless of
                     --model.
  --effort <level>   Pass --effort <level> to the relaunched claude; one
                     of the efforts in scripts/lanes/routing-table.json.
                     It wins over the route's effort, with or without
                     --model, and is the effort the launch record keeps.
  --ship-only        The resume only ships (push, PR, CI, merge): it is
                     routed as kind ship-only-resume. Ignored on a chief.
  --fable-ok <reason>
                     Justify an explicit Fable-family --model pin on a
                     non-chief arm. Free
                     prose, but must not contain a double quote. Ignored
                     (no-op) when --model is absent or not Fable-family,
                     and unnecessary on a *-chief.md handover, which
                     is always exempt.
  --context <1m|standard>
                     Arming-time context-window choice (context mode
                     must be armed explicitly per chief/worker, never inherited from the
                     user-level model setting: a stray [1m] suffix there
                     drove ~25-35% of the weekly bank). 1m appends the
                     [1m] suffix to --model (silently a no-op on a
                     Fable-family model — the CLI strips it there) and
                     passes --autocompact auto; standard strips any
                     [1m] suffix and passes --autocompact 200000.
                     Default: 1m for chiefs, standard for
                     non-chief arms. CHIEF_CONTEXT=standard opts a
                     chief down; explicit --context overrides it. The
                     resolved mode, its source (explicit vs. default) and
                     the effective autocompact value are always echoed to
                     the arm log.
  --tier worker      Mark this as a worker arm. The resolved launch argv
                     must carry the exact --autocompact 200000 ceiling;
                     --context 1m is refused with exit 2. Omit for existing
                     chief/ordinary arm behavior.
  --provisional-base-ok
                     Arm anyway when the handover's `fence:` frontmatter
                     key names a fence scripts/chief/base-status.sh
                     could not certify clean — PENDING/RED, or the
                     certification itself failed (missing script, gh
                     query error, truncated list) — instead of
                     refusing (rc=21). WARNS loudly and
                     prints the warning text on stderr — paste it into
                     the worker's first message. No-op on a handover with
                     no `fence:` key, or when the fence checks out clean.
  --force            Replace the existing same-handover HIMMEL-Resume job;
                     also bypasses the time-collision check.
  --long-gap         Sanction a far park: an explicit --time HH:MM more than
                     60 min out (rc=9), OR --time smart resolving
                     to a quota-exhaustion park (rc=19). Default
                     REFUSES both (ALWAYS-CONTINUE: arm <=30-60 min out while
                     work remains). ARM_RESUME_SAFETY_ARM=1 is exempt from
                     both guards; smart/auto's exemption from the rc=9 guard
                     is structural (that branch never runs for them) and does
                     NOT cover smart's own rc=19 park refusal.
  --dedup-any        Dedup against ANY HIMMEL-Resume job, not just this
                     handover's: arm only if NO resume slot exists at all.
                     The safety-arm semantics the auto-arm watchdogs use so
                     a machine-wide cap can never queue duplicate relaunches.
                     Default (omitted) is per-handover dedup — N distinct
                     handovers each get their own slot.
  --source-key <tag> Stable dedup identity for one SOURCE: a
                     re-arm with the same tag matches the queued job (rc 3,
                     or --force replaces it) even if the handover path
                     differs. [A-Za-z0-9_-], 1-64 chars.
  --limit-reset <tag> Mark a usage-limit arm; keyed on this handover plus the
                     limit's reset time, so replaying a pair whose arm already
                     fired is a no-op (rc 0) and a fourth restart of the
                     handover inside 5 minutes is refused (rc=23). --force
                     bypasses both.
                     [A-Za-z0-9_.:-], 1-64 chars.
  --dry-run          Print what would be scheduled, touch nothing
  --list-temp-arms   Read-only sweep: report every armed
                     HIMMEL-Resume-* entry whose runner targets a temp/scratch
                     path, then exit (16 = hits, 0 = clean). Never deletes —
                     disable a hit instead, which is reversible. Needs neither
                     --time nor --handover.
  --automerge        Set ARMAUTOMERGE=1 AND CR_MERGE_GATE_OK=1 in the
                     relaunched session's environment (feature
                     lineage: armed auto-merge opt-in) -- this
                     explicit flag is the ONLY path that grants the merge
                     gate's own bypass. Default omits both vars UNLESS the
                     primary checkout's `.env` has ARMAUTOMERGE on
                     -- in which case only ARMAUTOMERGE=1 is set
                     -- a dotenv default never grants
                     CR_MERGE_GATE_OK=1. See --no-automerge to override the
                     dotenv default down. Mutually exclusive with
                     --no-automerge (refused, exit 2).
  --no-automerge     Force AUTOMERGE=0 regardless of the on-disk ARMAUTOMERGE
                     default -- for an arm that must park on
                     every green PR even when this station's `.env` opts
                     in station-wide. Mutually exclusive with --automerge
                     (refused, exit 2).
  --safety-child     Set AUTO_ARM_SAFETY_CHILD=1 in the relaunched session's
                     environment: that session is the child of an
                     auto-arm SAFETY escalation, so auto-arm-on-cap.sh's stale
                     path warns it once and does NOT arm again. Depth limit for
                     the self-sustaining +5h relaunch chain — the hook passes
                     this on its own stale arms; nothing else should.

Env:
  ARM_MAX_SLOTS           Soft cap on concurrent resume slots (default 4, 0
                          disables). Arming past it WARNs but never blocks.
  ARM_MIN_LEAD_SEC        Minimum seconds of lead a --time smart/auto SENTINEL
                          target must still have left when arming reaches the
                          scheduler (default 120). Below it the
                          sentinel target is pushed forward to the next whole
                          minute past the floor — arming itself can outrun a
                          4-minute ASAP slot, and a task registered at or after
                          its own fire time never fires. An explicit --time
                          HH:MM is NEVER moved: a lapsed one refuses (rc 2).
  ARM_EXPECTED_RUNTIME_SEC  Estimated own wall-clock runtime in seconds
                          (default 180). An explicit --time
                          closer than this plus ARM_MIN_LEAD_SEC prints an
                          early advisory WARN (not a refusal) at parse time,
                          before any slow phase runs.
  ARM_PROFILE             Exact value 1 prints a "PROFILE arm-resume: ..." line
                          to stderr on exit with per-phase wall-clock seconds
                          (usage-cache-slot-resolve, worker-census, shipped-
                          work-preflight, queue-lock-probe, arms-registry-
                          cross-host). Off by default
                          (zero-cost: skips the date(1) calls entirely).
  ARM_FIXTURE_OK          Exact value 1 opts in to arming a REAL scheduler
                          entry against a temp/scratch handover or work dir
                          (rc 12). For a test harness arming its
                          own fixture. ARM_TEMP_CWD_OK=1 is the original
                          spelling of the same opt-in and still works.
  COLLISION_WINDOW_MINUTES Minutes on either side of another HIMMEL-* task's
                          fire time that trigger a near-collision WARN (default
                          5). An exact-minute overlap always refuses (rc=6)
                          unless --force. Set ARM_COLLISION_WINDOW in tests.
  ARM_RESUME_DOTENV_ROOT  Directory whose `.env` the two pre-arm WARN loads
                          read INSTEAD of the primary checkout's.
                          For a test harness that must control
                          ARMAUTOMERGE / CR_REQUIRE_CROSS_MODEL /
                          CR_FLOOR_FALLBACK: those are read from a FILE, so
                          `unset`ting them in the caller's shell does not make
                          them absent. Point this at an empty dir and every key
                          is genuinely absent. UNSET (production) leaves the
                          resolution order completely unchanged.
  ARM_RESUME_SAFETY_ARM   Internal signal (=1) marking an automated
                          machine-wide SAFETY arm (auto-arm-on-cap.sh,
                          spawn-glm cap-respawn) so the long-gap
                          guard exempts it. NOT a public flag — set only by the
                          in-repo automated callers in their child env.
  ARM_NAME_TEMPLATE       Template for the derived session identity.
                          Placeholders: {ticket} (inferred key),
                          {slug} (worktree/handover name-half), {session}
                          (chain position, renders sN or empty). One template
                          drives BOTH the `claude -n` title and the scheduler
                          row's identity segment (each still sanitized for its
                          surface). Unset = the built-in ticket-first
                          composition; e.g. '{slug}' for slug-only names. A
                          template that renders empty falls back to the plain
                          HIMMEL-Resume-<path> name with no -n.
  ARM_WITH_LIVE_WORKERS   Exact value 1 bypasses the live lane-worker refusal
                          with a loud warning. The armed session exit may kill
                          those in-flight workers; wait for them by default.
                          Also downgrades a reconcile/census tool FAILURE
                          (e.g. a malformed meta.json) from a hard refusal to
                          a loud warning naming the offending path
                          -- without it, that failure exits 2
                          unconditionally.
EOF
}

. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../lib/chief-context.sh"
CHIEF_CONTEXT="${CHIEF_CONTEXT:-}"
CHIEF_WORK_DIR="${CHIEF_WORK_DIR:-}"
# shellcheck source=../lib/claude-version.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../lib/claude-version.sh"

ARGC_AT_START=$#
_arm_tier() {
    case "$1" in
        worker) printf 'worker' ;;
        *)
            echo "ERR arm-resume: --tier must be worker, got: ${1:-<empty>}" >&2
            return 1 ;;
    esac
}
while [ $# -gt 0 ]; do
    case "$1" in
        --time)        RESUME_TIME="${2:-}"; _TIME_GIVEN=1; shift 2 ;;
        --time=*)      RESUME_TIME="${1#--time=}"; _TIME_GIVEN=1; shift ;;
        --handover)    HANDOVER_PATH="${2:-}"; shift 2 ;;
        --handover=*)  HANDOVER_PATH="${1#--handover=}"; shift ;;
        --cwd)         RESUME_CWD_OVERRIDE="${2:-}"; shift 2 ;;
        --cwd=*)       RESUME_CWD_OVERRIDE="${1#--cwd=}"; shift ;;
        --worktree)    WORKTREE_BRANCH="${2:-}"; shift 2 ;;
        --worktree=*)  WORKTREE_BRANCH="${1#--worktree=}"; shift ;;
        --channels)    CHANNELS="${2:-}"; shift 2 ;;
        --channels=*)  CHANNELS="${1#--channels=}"; shift ;;
        --profile)
            if [ $# -lt 2 ] || [ -z "$2" ] || [ "${2#-}" != "$2" ]; then
                echo "ERR arm-resume: --profile requires a non-empty profile name" >&2
                exit 2
            fi
            PROFILE="$2"; shift 2 ;;
        --profile=*)   PROFILE="${1#--profile=}"; shift ;;
        --model)
            if [ $# -lt 2 ] || [ -z "$2" ] || [ "${2#-}" != "$2" ]; then
                echo "ERR arm-resume: --model requires a non-empty, non-option value" >&2
                exit 2
            fi
            case "$2" in
                *'"'*)
                    echo "ERR arm-resume: --model must not contain a double quote" >&2
                    exit 2
                    ;;
                *[![:graph:]]*)
                    echo "ERR arm-resume: --model must contain only printable, non-whitespace characters" >&2
                    exit 2
                    ;;
            esac
            MODEL="$2"; shift 2
            ;;
        --model=*)
            MODEL="${1#--model=}"
            if [ -z "$MODEL" ] || [ "${MODEL#-}" != "$MODEL" ]; then
                echo "ERR arm-resume: --model requires a non-empty, non-option value" >&2
                exit 2
            fi
            case "$MODEL" in
                *'"'*)
                    echo "ERR arm-resume: --model must not contain a double quote" >&2
                    exit 2
                    ;;
                *[![:graph:]]*)
                    echo "ERR arm-resume: --model must contain only printable, non-whitespace characters" >&2
                    exit 2
                    ;;
            esac
            shift
            ;;
        --effort)
            if [ $# -lt 2 ] || [ -z "$2" ] || [ "${2#-}" != "$2" ]; then
                echo "ERR arm-resume: --effort requires a value" >&2
                exit 2
            fi
            EFFORT="$2"; shift 2 ;;
        --effort=*)
            EFFORT="${1#--effort=}"
            if [ -z "$EFFORT" ]; then
                echo "ERR arm-resume: --effort requires a value" >&2
                exit 2
            fi
            shift ;;
        --context)
            if [ $# -lt 2 ] || [ -z "$2" ] || [ "${2#-}" != "$2" ]; then
                echo "ERR arm-resume: --context requires a non-empty, non-option value" >&2
                exit 2
            fi
            if ! chief_context_valid "$2"; then
                echo "ERR arm-resume: --context must be 1m or standard, got: $2" >&2
                exit 2
            fi
            CONTEXT_MODE="$2"; shift 2
            ;;
        --context=*)
            CONTEXT_MODE="${1#--context=}"
            if [ -z "$CONTEXT_MODE" ] || [ "${CONTEXT_MODE#-}" != "$CONTEXT_MODE" ]; then
                echo "ERR arm-resume: --context requires a non-empty, non-option value" >&2
                exit 2
            fi
            if ! chief_context_valid "$CONTEXT_MODE"; then
                echo "ERR arm-resume: --context must be 1m or standard, got: $CONTEXT_MODE" >&2
                exit 2
            fi
            shift
            ;;
        --tier)
            if [ $# -lt 2 ] || [ -z "$2" ] || [ "${2#-}" != "$2" ]; then
                echo "ERR arm-resume: --tier requires worker" >&2
                exit 2
            fi
            TIER="$(_arm_tier "$2")" || exit 2
            shift 2
            ;;
        --tier=*)
            TIER="$(_arm_tier "${1#--tier=}")" || exit 2
            shift
            ;;
        --ship-only)   SHIP_ONLY=1; shift ;;
        --ship-only=*)
            echo "ERR arm-resume: --ship-only takes no value" >&2
            exit 2 ;;
        --fable-ok)
            if [ $# -lt 2 ] || [ -z "$2" ] || [ "${2#-}" != "$2" ]; then
                echo "ERR arm-resume: --fable-ok requires a non-empty, non-option value" >&2
                exit 2
            fi
            case "$2" in
                *'"'*)
                    echo "ERR arm-resume: --fable-ok must not contain a double quote" >&2
                    exit 2
                    ;;
                *[![:print:]]*)
                    echo "ERR arm-resume: --fable-ok must be a single printable line (no newlines or control characters)" >&2
                    exit 2
                    ;;
            esac
            FABLE_OK="$2"; shift 2
            ;;
        --fable-ok=*)
            FABLE_OK="${1#--fable-ok=}"
            if [ -z "$FABLE_OK" ] || [ "${FABLE_OK#-}" != "$FABLE_OK" ]; then
                echo "ERR arm-resume: --fable-ok requires a non-empty, non-option value" >&2
                exit 2
            fi
            case "$FABLE_OK" in
                *'"'*)
                    echo "ERR arm-resume: --fable-ok must not contain a double quote" >&2
                    exit 2
                    ;;
                *[![:print:]]*)
                    echo "ERR arm-resume: --fable-ok must be a single printable line (no newlines or control characters)" >&2
                    exit 2
                    ;;
            esac
            shift
            ;;
        --force)       FORCE=1; shift ;;
        --long-gap)    LONG_GAP=1; shift ;;
        --dedup-any)   DEDUP_ANY=1; shift ;;
        --source-key)
            if [ $# -lt 2 ] || ! [[ "$2" =~ ^[A-Za-z0-9_-]{1,64}$ ]]; then
                echo "ERR arm-resume: --source-key requires a 1-64 char value of [A-Za-z0-9_-]" >&2
                exit 2
            fi
            SOURCE_KEY="$2"; shift 2
            ;;
        --limit-reset)
            if [ $# -lt 2 ] || ! [[ "$2" =~ ^[A-Za-z0-9_.:-]{1,64}$ ]]; then
                echo "ERR arm-resume: --limit-reset requires a 1-64 char value of [A-Za-z0-9_.:-]" >&2
                exit 2
            fi
            LIMIT_RESET="$2"; shift 2
            ;;
        --dry-run)     DRY_RUN=1; shift ;;
        --automerge)   AUTOMERGE=1; shift ;;
        --no-automerge) NO_AUTOMERGE=1; shift ;;
        --safety-child) SAFETY_CHILD=1; shift ;;
        --list-temp-arms) LIST_TEMP_ARMS=1; shift ;;
        --provisional-base-ok) PROVISIONAL_BASE_OK=1; shift ;;
        -h|--help)     usage; exit 0 ;;
        *)             echo "ERR arm-resume: unknown arg: $1" >&2; usage >&2; exit 1 ;;
    esac
done

if [ "$AUTOMERGE" -eq 1 ] && [ "$NO_AUTOMERGE" -eq 1 ]; then
    echo "ERR arm-resume: --automerge and --no-automerge are mutually exclusive" >&2
    exit 2
fi

if [ -n "${WORKER_SESSION_PROFILE_NO_SETTING_SOURCES:-}" ] \
    && ! { [ "${LIST_TEMP_ARMS:-0}" -eq 1 ] && [ "$ARGC_AT_START" -eq 1 ]; }; then
    echo "ERR arm-resume: refusing to arm from inside a consult (WORKER_SESSION_PROFILE_NO_SETTING_SOURCES is set): no arm-resume launch carries the consult's --setting-sources confinement; relaunch it with headed-arm-worker.sh --consult" >&2
    exit 2
fi

_arm_is_temp_path() {
    local _p="$1" _root
    [ -n "$_p" ] || return 1
    _p="${_p//\\//}"
    _p=$(printf '%s' "$_p" | tr '[:upper:]' '[:lower:]')
    case "$_p" in
        /tmp/*|/tmp|/var/tmp/*|/var/tmp|/var/folders/*|/var/folders) return 0 ;;
        */appdata/local/temp/*|*/appdata/local/temp) return 0 ;;
        */scratchpad/*|*/scratchpad) return 0 ;;
    esac
    for _root in "${TMPDIR:-}" "${TEMP:-}" "${TMP:-}"; do
        [ -n "$_root" ] || continue
        _root="${_root//\\//}"
        _root=$(printf '%s' "$_root" | tr '[:upper:]' '[:lower:]')
        _root="${_root%/}"
        case "$_p" in "$_root"|"$_root"/*) return 0 ;; esac
    done
    return 1
}

if [ "${LIST_TEMP_ARMS:-0}" -eq 1 ]; then
    _lta_hits=0
    _lta_report() {
        local _label="$1" _runner="$2" _body="$3" _p _bad=""
        while IFS= read -r _p; do
            [ -n "$_p" ] || continue
            _p="${_p#\'}"; _p="${_p%\'}"
            _p="${_p#\"}"; _p="${_p%\"}"
            _p="${_p//\\ / }"
            if _arm_is_temp_path "$_p"; then _bad="${_bad}
      target: $_p"; fi
        done <<EOF
$(printf '%s\n' "$_body" | sed -n 's/.*cd \/d "\([^"]*\)".*/\1/p')
$(printf '%s\n' "$_body" | sed -n "s/.*cd '\([^']*\)'.*/\1/p")
$(printf '%s\n' "$_body" | sed -n 's/.*cd "\([^"]*\)".*/\1/p')
$(printf '%s\n' "$_body" | sed -n 's/.*cd \([^ ;&|]*\).*/\1/p')
$(printf '%s\n' "$_body" | sed -n 's/.*"load \([^"]*\) overnight mode.*/\1/p')
$(printf '%s\n' "$_body" | sed -n "s/.*load \([^ ']*\) overnight mode.*/\1/p")
EOF
        if [ -n "$_bad" ]; then
            _lta_hits=$((_lta_hits + 1))
            echo "  TEMP-ARM  $_label${_runner:+  (runner: $_runner)}$_bad"
        fi
    }
    echo "arm-resume --list-temp-arms: armed HIMMEL-Resume-* entries targeting a temp/scratch path"
    case "${OSTYPE:-$(uname -s 2>/dev/null || echo unknown)}" in
        linux*|Linux*|darwin*|Darwin*)
            if command -v atq >/dev/null 2>&1; then
                while IFS= read -r _lta_line; do
                    [ -n "$_lta_line" ] || continue
                    _lta_id=$(printf '%s' "$_lta_line" | awk '{print $1}')
                    [ -n "$_lta_id" ] || continue
                    _lta_body=$(at -c "$_lta_id" 2>/dev/null) || continue
                    case "$_lta_body" in *HIMMEL-Resume-*) ;; *) continue ;; esac
                    _lta_report "at-job-$_lta_id" "" "$_lta_body"
                done <<EOF
$(atq 2>/dev/null)
EOF
            fi
            if command -v crontab >/dev/null 2>&1; then
                while IFS= read -r _lta_line; do
                    case "$_lta_line" in *HIMMEL-Resume-*) ;; *) continue ;; esac
                    _lta_report "crontab: ${_lta_line%% *}..." "" "$_lta_line"
                done <<EOF
$(crontab -l 2>/dev/null)
EOF
            fi
            ;;
        *)
            echo "ERR arm-resume: unsupported platform (OSTYPE=${OSTYPE:-})" >&2
            echo "    Supported: Linux, macOS" >&2
            exit 2
            ;;
    esac
    if [ "$_lta_hits" -eq 0 ]; then
        echo "  none — no armed resume entry targets a temp/scratch path"
        exit 0
    fi
    echo ""
    echo "  $_lta_hits temp-targeted arm(s). REPORT ONLY — nothing was changed."
    echo "  Disable (reversible, preserves the artifact) rather than delete:"
    echo "      at -r <job-id>   /   crontab -e               # POSIX"
    exit 16
fi

[ "$_TIME_GIVEN" -eq 1 ] || RESUME_TIME="smart"
if [ -z "$RESUME_TIME" ] || [ -z "$HANDOVER_PATH" ]; then
    echo "ERR arm-resume: --handover is required (--time defaults to smart; when passed it needs a value)" >&2
    usage >&2
    exit 1
fi

_arm_is_chief=0
case "$(basename -- "$HANDOVER_PATH" | tr '[:upper:]' '[:lower:]')" in
    *-console.md|*-chief.md) _arm_is_chief=1 ;;
esac
if [ "$_arm_is_chief" -eq 1 ]; then
    _arm_route_kind=chief
elif [ "$SHIP_ONLY" -eq 1 ]; then
    _arm_route_kind=ship-only-resume
elif [ -f "$HANDOVER_PATH" ] && grep -q '^> \*\*Proof leg:\*\*' "$HANDOVER_PATH"; then
    _arm_route_kind=proof-run
elif [ -f "$HANDOVER_PATH" ] && grep -q '^> \*\*Leg kind:\*\* design[[:space:]]*$' "$HANDOVER_PATH"; then
    _arm_route_kind=design
else
    _arm_route_kind=build
fi
if [ -n "$EFFORT" ]; then
    if ! _arm_efforts="$(jq -r '.efforts | join(" ")' "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../lanes/routing-table.json")"; then
        echo "ERR arm-resume: --effort cannot be checked: scripts/lanes/routing-table.json has no readable efforts list" >&2
        exit 2
    fi
    _arm_effort_ok=0
    for _arm_e in $_arm_efforts; do
        if [ "$_arm_e" = "$EFFORT" ]; then _arm_effort_ok=1; fi
    done
    if [ "$_arm_effort_ok" -eq 0 ]; then
        echo "ERR arm-resume: --effort must be one of: $_arm_efforts" >&2
        exit 2
    fi
fi
ROUTE_ID="" ROUTE_EFFORT="" _arm_route_model="" _arm_route_rule=""
_arm_route_json="$(node "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../lanes/route.mjs" ask --kind "$_arm_route_kind" --no-lanes 2>/dev/null)" || _arm_route_json=""  # swallow-ok: no answer is no route, which refuses an unpinned arm below
if [ -n "$_arm_route_json" ] && _arm_route_fields="$(printf '%s' "$_arm_route_json" | jq -er 'select(.refusal == null and (.route_id | type) == "string" and (.model | type) == "string" and (.effort | type) == "string") | [.route_id, .rule, .model, .effort] | join(" ")' 2>/dev/null)"; then
    read -r ROUTE_ID _arm_route_rule _arm_route_model ROUTE_EFFORT <<<"$_arm_route_fields"
fi
if [ -z "$ROUTE_ID" ] && [ -z "$MODEL" ]; then
    echo "ERR arm-resume: scripts/lanes/route.mjs gave no route for kind $_arm_route_kind, so this resume has no model. Fix the router, or pass --model <name> to arm on a named model." >&2
    exit 26
fi
_arm_route_note=""
[ -z "$ROUTE_ID" ] || _arm_route_note="route $_arm_route_rule for kind $_arm_route_kind, effort $ROUTE_EFFORT, route id $ROUTE_ID"
_arm_routed=0
if [ -z "$MODEL" ]; then
    MODEL="$_arm_route_model"
    _arm_routed=1
fi

_arm_model_is_fable=0
if [ -n "$MODEL" ] && chief_context_model_is_fable "$MODEL"; then
    _arm_model_is_fable=1
fi

MODEL_REASON=""
if [ -n "$MODEL" ] && [ "$_arm_model_is_fable" -eq 1 ] && [ "$_arm_is_chief" -eq 0 ] && [ -z "$FABLE_OK" ]; then
    echo "ERR arm-resume: --model $MODEL is Fable-family, and a non-chief arm may not pin it without a reason. Pass --fable-ok \"<reason>\" to arm it anyway, or drop --model to take the route. *-chief.md handovers are exempt: a chief arm may pin Fable." >&2
    exit 20
elif [ "$_arm_routed" -eq 1 ]; then
    MODEL_REASON="model=$MODEL (no --model given; $_arm_route_note)"
elif [ "$_arm_model_is_fable" -eq 1 ] && [ "$_arm_is_chief" -eq 1 ]; then
    MODEL_REASON="model=$MODEL (fable pinned; chief arm, exempt from --fable-ok)"
elif [ "$_arm_model_is_fable" -eq 1 ]; then
    MODEL_REASON="model=$MODEL (fable pinned; reason: $FABLE_OK)"
else
    MODEL_REASON="model=$MODEL (explicitly pinned)"
fi
if [ "$_arm_routed" -eq 0 ] && [ -n "$ROUTE_ID" ]; then
    MODEL_REASON="$MODEL_REASON; route $_arm_route_rule for kind $_arm_route_kind says $_arm_route_model at $ROUTE_EFFORT (route id $ROUTE_ID)"
fi
if [ -n "$EFFORT" ]; then
    MODEL_REASON="$MODEL_REASON; effort $EFFORT (explicit --effort, over the route's ${ROUTE_EFFORT:-none})"
    ROUTE_EFFORT="$EFFORT"
fi
echo "arm-resume: $MODEL_REASON"

if ! _pt_out="$(bash "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../lib/prompt-target.sh" check --model "$MODEL" "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../../docs/handover/afk-mode.md" 2>&1)"; then
    echo "ERR arm-resume: ${_pt_out:-prompt-target.sh gave no answer}" >&2
    exit 25
fi
[ -z "$_pt_out" ] || echo "arm-resume: $_pt_out"

if [ -z "$CONTEXT_MODE" ]; then
    chief_context_default "$_arm_is_chief" "${CHIEF_CONTEXT:-}"
    CONTEXT_MODE="$CHIEF_CONTEXT_RESOLVED_MODE"
    _arm_context_source=$(chief_context_source_label 0)
else
    _arm_context_source=$(chief_context_source_label 1)
fi
CONTEXT_REASON="context=$CONTEXT_MODE ($_arm_context_source)"

_arm_model_had_suffix=0
if chief_context_has_1m_suffix "$MODEL"; then
    _arm_model_had_suffix=1
fi
MODEL="$(chief_context_strip_1m_suffix "$MODEL")"

AUTOCOMPACT="$(chief_context_autocompact "$CONTEXT_MODE")"
if [ "$CONTEXT_MODE" = "1m" ]; then
    if [ -z "$MODEL" ]; then
        CONTEXT_REASON="$CONTEXT_REASON; model unset (operator default) -- no [1m] suffix to apply here, autocompact=auto still passed"
    elif [ "$_arm_model_is_fable" -eq 1 ]; then
        CONTEXT_REASON="$CONTEXT_REASON; model=$MODEL is Fable-family -- the CLI silently strips a [1m] suffix there, so it is NOT applied (autocompact=auto still is)"
    elif ! chief_context_model_takes_1m_suffix "$MODEL"; then
        CONTEXT_REASON="$CONTEXT_REASON; model=$MODEL runs 1M without a suffix -- [1m] NOT applied (autocompact=auto still is)"
    else
        MODEL="${MODEL}[1m]"
        CONTEXT_REASON="$CONTEXT_REASON; model=$MODEL"
    fi
else
    if [ "$_arm_model_had_suffix" -eq 1 ]; then
        CONTEXT_REASON="$CONTEXT_REASON; stripped an operator-typed [1m] suffix from --model"
    fi
fi
echo "arm-resume: $CONTEXT_REASON (autocompact=$AUTOCOMPACT)"

claude_floor_gate arm-resume "$DRY_RUN" "${HEADED_ARM_CLAUDE_CLI:-claude}" || exit 2

if [ "$TIER" = "worker" ] && [ "$AUTOCOMPACT" != "200000" ]; then
    echo "ERR arm-resume: --tier worker requires resolved argv to include --autocompact 200000 (got --autocompact $AUTOCOMPACT). Re-arm with --context standard; use an ordinary/chief arm, not --tier worker, for 1m context." >&2
    exit 2
fi

_arm_require_worker_autocompact_argv() {
    [ "$TIER" = "worker" ] || return 0
    case "$1" in
        *'--autocompact 200000 '*|*'--autocompact 200000'|*"--autocompact '200000'"*|*'--autocompact "200000"'*) return 0 ;;
    esac
    echo "ERR arm-resume: --tier worker resolved argv lacks --autocompact 200000. Refusing to schedule; re-run with --context standard after fixing the launch renderer." >&2
    exit 2
}

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

_scheduler_door() {
    local rc=0 tool="$1"
    shift
    bash "$SCRIPT_DIR/../lib/test-run-guard" check --tool "$tool" "arm-resume-$tool" "$@" >&2 || rc=$?
    if [ "$rc" -eq 77 ]; then
        echo "ERR arm-resume: refused, nothing was scheduled" >&2
        exit 77
    fi
}

_scheduler_remove_door() {
    local rc=0
    bash "$SCRIPT_DIR/../lib/test-run-guard" check --tool "$1" "arm-resume-remove-$1" >&2 || rc=$?
    [ "$rc" -eq 77 ] || return 0
    if [ "$2" = soft ]; then
        echo "WARN arm-resume: refused, the superseded entry was left in place (a test on the station cannot change the real scheduler)" >&2
        return 1
    fi
    echo "ERR arm-resume: refused, nothing was removed" >&2
    exit 77
}

# shellcheck source=../lib/py-armor.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/py-armor.sh"
# shellcheck source=../lib/prim.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/prim.sh" || { echo "arm-resume: cannot load scripts/lib/prim.sh" >&2; exit 2; }
SUBAGENT_CAPS_ENV=()
q_subagent_caps=""
# shellcheck source=../lib/subagent-caps.sh
# shellcheck disable=SC1091
if { [ -r "$SCRIPT_DIR/../lib/subagent-caps.sh" ] && . "$SCRIPT_DIR/../lib/subagent-caps.sh"; }; then
    q_subagent_caps="export ${SUBAGENT_CAPS_ENV[*]}"
else
    echo "WARN arm-resume: $SCRIPT_DIR/../lib/subagent-caps.sh did not load; this relaunch carries no subagent caps" >&2
fi

# shellcheck source=../lib/macos-app-resolve.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/macos-app-resolve.sh"

ARM_PROFILE="${ARM_PROFILE:-0}"
_ARM_PROFILE_LOG=()
_ARM_PROFILE_CUR_LABEL=""
_ARM_PT0=0
_arm_phase_t0() {
    _ARM_PROFILE_CUR_LABEL=""
    _ARM_PT0=0
    [ "$ARM_PROFILE" = "1" ] || return 0
    _ARM_PROFILE_CUR_LABEL="${1:-}"
    _ARM_PT0=$(date +%s)
}
_arm_phase_done() {
    [ "$ARM_PROFILE" = "1" ] || return 0
    local _label="$1" _t0="${2:-$_ARM_PT0}"
    _ARM_PROFILE_LOG+=("$_label=$(( $(date +%s) - _t0 ))s")
    _ARM_PROFILE_CUR_LABEL=""
}
# shellcheck disable=SC2329  # Invoked indirectly by the EXIT trap below.
_arm_profile_report() {
    # shellcheck disable=SC2317  # Invoked indirectly by the EXIT trap.
    [ "$ARM_PROFILE" = "1" ] || return 0
    # shellcheck disable=SC2317  # Invoked indirectly by the EXIT trap.
    if [ -n "$_ARM_PROFILE_CUR_LABEL" ]; then
        _ARM_PROFILE_LOG+=("${_ARM_PROFILE_CUR_LABEL}=inflight")
    fi
    # shellcheck disable=SC2317  # Invoked indirectly by the EXIT trap.
    [ "${#_ARM_PROFILE_LOG[@]}" -gt 0 ] || return 0
    # shellcheck disable=SC2317  # Invoked indirectly by the EXIT trap.
    echo "PROFILE arm-resume: ${_ARM_PROFILE_LOG[*]}" >&2
}
# shellcheck disable=SC2329  # Invoked indirectly by the EXIT trap below.
_arm_fleet_release_pending() {
    # shellcheck disable=SC2317  # Invoked indirectly by the EXIT trap.
    [ -n "${_ARM_FLEET_RESERVED_LEG:-}" ] || return 0
    # shellcheck disable=SC2317  # Invoked indirectly by the EXIT trap.
    for _arm_fleet_key in "$(fleet_reservation_key "$_ARM_FLEET_RESERVED_LEG")" "$(fleet_hash_key "$_ARM_FLEET_RESERVED_LEG")"; do
        # shellcheck disable=SC2317  # Invoked indirectly by the EXIT trap.
        [ -n "$_arm_fleet_key" ] || continue
        # shellcheck disable=SC2317  # Invoked indirectly by the EXIT trap.
        _arm_fleet_resv="${_ARM_FLEET_SLOTS:?}/$_arm_fleet_key"
        # shellcheck disable=SC2317  # Invoked indirectly by the EXIT trap.
        [ "$(cat "$_arm_fleet_resv/pid" 2>/dev/null)" = "$$" ] || continue
        # shellcheck disable=SC2317  # Invoked indirectly by the EXIT trap.
        rm -rf "$_arm_fleet_resv" 2>/dev/null
    done
}
trap '_arm_fleet_release_pending; _arm_profile_report' EXIT

_arm_mktemp_or_fail() {
    local _label="$1" _t
    _t=$(mktemp "${TMPDIR:-/tmp}/arm-resume.${_label}.XXXXXX") || _t=""
    [ -n "$_t" ] && [ -f "$_t" ] || return 1
    printf '%s\n' "$_t"
}

if [ "$DRY_RUN" -eq 0 ]; then
    _arm_phase_t0 "fleet-preflight"
    _ARM_BANK_PREFLIGHT="$SCRIPT_DIR/../lib/usage-preflight.sh"
    if [ -f "$_ARM_BANK_PREFLIGHT" ]; then
        # shellcheck source=scripts/lib/fleet-reservation-key.sh
        . "$SCRIPT_DIR/../lib/fleet-reservation-key.sh" || {
            echo "ERR arm-resume: cannot source $SCRIPT_DIR/../lib/fleet-reservation-key.sh — refusing to arm without a releasable fleet reservation." >&2
            exit 22
        }
        _arm_fleet_worker="${HANDOVER_PATH:-arm-resume}"
        _arm_fleet_worker="${_arm_fleet_worker//\//-}"
        _arm_skip_refresh=1
        case "$RESUME_TIME" in
            smart) [ -n "${RESUME_SLOT_CACHE:-}" ] || _arm_skip_refresh="" ;;
            auto) _arm_skip_refresh="" ;;
        esac
        _arm_fleet_token="$(FLEET_LAUNCH_ATTEMPT='' FLEET_LAUNCH_MANIFEST='' FLEET_LAUNCH_DOC="$HANDOVER_PATH" CADENCE_USAGE_WORKER="$_arm_fleet_worker" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_CALLER_PID="$$" CADENCE_USAGE_SKIP_REFRESH="${_arm_skip_refresh:-${CADENCE_USAGE_SKIP_REFRESH:-}}" bash "$_ARM_BANK_PREFLIGHT" </dev/null)"
        if [ "$_arm_fleet_token" = SKIPPED-FLEET ]; then
            echo "ERR arm-resume: fleet-size cap reached or managed control refused (bank-preflight: SKIPPED-FLEET) — refusing to arm another worker; see the cause above." >&2
            exit 22
        fi
        _ARM_FLEET_SLOTS="${HIMMEL_FLEET_SLOTS:-${XDG_RUNTIME_DIR:-/tmp}/himmel-fleet-$(id -u)}"
        FLEET_LAUNCH_ATTEMPT='' FLEET_LAUNCH_MANIFEST='' py_armor_capture -I "$SCRIPT_DIR/../lib/fleet_runtime.py" resolve --doc "$HANDOVER_PATH" || exit 22
        _arm_fleet_scope="$PY_ARMOR_OUT"
        if [ "$(printf '%s\n' "$_arm_fleet_scope" | jq -r .managed)" = true ]; then
            _ARM_FLEET_SLOTS=$(printf '%s\n' "$_arm_fleet_scope" | jq -er .slots) || exit 22
        fi
        _ARM_FLEET_RESERVED_LEG="$_arm_fleet_worker"
    fi
    _arm_phase_done "fleet-preflight"
fi

TARGET_EPOCH=""
_ARM_START_EPOCH=$(date +%s)
_ARM_START_UTC=$(date -u +%Y-%m-%dT%H:%M:%SZ)
_ARM_SENTINEL=0
case "$RESUME_TIME" in
    smart)
        _slot_args=(--max-age "${SLOT_MAX_AGE:-3600}")
        [ -n "${RESUME_SLOT_CACHE:-}" ] && _slot_args+=(--cache "$RESUME_SLOT_CACHE")
        _arm_phase_t0 "usage-cache-slot-resolve"
        _slot_err=$(_arm_mktemp_or_fail slot-err) || {
            echo "ERR arm-resume: --time smart could not resolve a slot: mktemp failed for the stderr capture file" >&2
            exit 1
        }
        set +e
        _slot_out=$(bash "$SCRIPT_DIR/resume-slot.sh" "${_slot_args[@]}" --emit all 2>"$_slot_err")
        _slot_rc=$?
        set -e
        _arm_phase_done "usage-cache-slot-resolve" "$_ARM_PT0"
        if [ "$_slot_rc" -ne 0 ]; then
            echo "ERR arm-resume: --time smart could not resolve a slot:" >&2
            sed 's/^/    /' "$_slot_err" >&2
            rm -f "$_slot_err"
            echo "    Pass --time HH:MM manually, or open Claude Code once to refresh" >&2
            echo "    the statusline usage cache, then retry --time smart." >&2
            exit 1
        fi
        if [ -s "$_slot_err" ]; then
            sed 's/^/    /' "$_slot_err" >&2
        fi
        rm -f "$_slot_err"
        TARGET_EPOCH=$(printf '%s' "$_slot_out" | cut -f1)
        _reason=$(printf '%s' "$_slot_out" | cut -f3-)
        echo "arm-resume: --time smart -> $(_epoch_hhmm "$TARGET_EPOCH") (${_reason:-usage-aware})"
        _ARM_SENTINEL=1
        _arm_park_gap=$(( TARGET_EPOCH - $(date +%s) ))
        if [ "$_arm_park_gap" -gt 3600 ] && [ "$LONG_GAP" -eq 0 ] && [ "${ARM_RESUME_SAFETY_ARM:-}" != "1" ]; then
            _apgh=$(( _arm_park_gap / 3600 )); _apgm=$(( (_arm_park_gap % 3600) / 60 ))
            {
                echo "ERR arm-resume: --time smart would park ${_apgh}h${_apgm}m out at $(_epoch_hhmm "$TARGET_EPOCH") (${_reason:-usage-aware}) -- refusing now instead of burning minutes on the worker census first (rc=19)."
                echo "    Choices: pass --time HH:MM to arm a specific slot anyway, or --long-gap to accept this park."
            } >&2
            exit 19
        fi
        unset _arm_park_gap
        ;;
    auto)
        _arm_phase_t0 "usage-cache-slot-resolve"
        _cap_err=$(_arm_mktemp_or_fail cap-err) || {
            echo "ERR arm-resume: --time auto could not resolve cap-reset: mktemp failed for the stderr capture file" >&2
            exit 1
        }
        if ! TARGET_EPOCH=$(bash "$SCRIPT_DIR/cap-reset-time.sh" --epoch 2>"$_cap_err"); then
            _arm_phase_done "usage-cache-slot-resolve" "$_ARM_PT0"
            echo "ERR arm-resume: --time auto could not resolve cap-reset:" >&2
            sed 's/^/    /' "$_cap_err" >&2
            rm -f "$_cap_err"
            echo "    Pass --time HH:MM manually, or open Claude Code once to refresh" >&2
            echo "    the statusline usage cache, then retry --time auto." >&2
            exit 1
        fi
        rm -f "$_cap_err"
        _arm_phase_done "usage-cache-slot-resolve" "$_ARM_PT0"
        echo "arm-resume: --time auto -> $(_epoch_hhmm "$TARGET_EPOCH") (next cap reset)"
        _ARM_SENTINEL=1
        ;;
    *)
        if ! [[ "$RESUME_TIME" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]]; then
            echo "ERR arm-resume: --time must be HH:MM (24h), 'smart', or 'auto', got: $RESUME_TIME" >&2
            exit 1
        fi
        py_armor_capture -c '
import sys
from datetime import datetime, timedelta
hh, mm = (int(x) for x in sys.argv[1].split(":"))
now = datetime.now().astimezone()
cand = now.replace(hour=hh, minute=mm, second=0, microsecond=0)
rolled = 0
if cand <= now:
    cand += timedelta(days=1)
    rolled = 1
print(int(cand.timestamp()), cand.strftime("%H:%M"), cand.strftime("%m/%d/%Y"), cand.strftime("%Y%m%d%H%M"), int((cand - now).total_seconds()), rolled)
' "$RESUME_TIME" || {
            echo "ERR arm-resume: could not resolve --time $RESUME_TIME to an epoch (python3 failed/timed out)" >&2
            exit 2
        }
        read -r TARGET_EPOCH RESUME_TIME START_DATE AT_STAMP _GAP_SEC _ROLLED <<<"$PY_ARMOR_OUT"
        _SCHED_FIELDS_DERIVED=1
        _arm_expected_runtime=${ARM_EXPECTED_RUNTIME_SEC:-180}
        case "$_arm_expected_runtime" in ''|*[!0-9]*) _arm_expected_runtime=180 ;; esac
        _arm_lead_floor=${ARM_MIN_LEAD_SEC:-120}
        case "$_arm_lead_floor" in ''|*[!0-9]*) _arm_lead_floor=120 ;; esac
        if [ "${_GAP_SEC:-0}" -lt $(( 10#$_arm_expected_runtime + 10#$_arm_lead_floor )) ]; then
            echo "WARN arm-resume: --time $RESUME_TIME is only ${_GAP_SEC}s away; this script's own runtime (~${_arm_expected_runtime}s, ARM_EXPECTED_RUNTIME_SEC) plus the ${_arm_lead_floor}s lead floor (ARM_MIN_LEAD_SEC) can outrun that lead and roll the arm to tomorrow -- pick a later --time or accept the risk (a lapsed target still refuses loudly at the end)." >&2
        fi
        unset _arm_expected_runtime _arm_lead_floor
        if [ "${_ROLLED:-0}" = "1" ] && [ "${_GAP_SEC:-0}" -gt 3600 ]; then
            _rgh=$(( _GAP_SEC / 3600 )); _rgm=$(( (_GAP_SEC % 3600) / 60 ))
            echo "WARN arm-resume: --time $RESUME_TIME was already past for today -- rolled the arm to TOMORROW $RESUME_TIME ($START_DATE, ~${_rgh}h${_rgm}m out). A lapsed target silently becomes a 24h wait; if that was not intended, pick a later --time and re-arm." >&2
            unset _rgh _rgm
        fi
        if [ "${_GAP_SEC:-0}" -gt 3600 ] && [ "$LONG_GAP" -eq 0 ] && [ "${ARM_RESUME_SAFETY_ARM:-}" != "1" ]; then
            _gh=$(( _GAP_SEC / 3600 )); _gm=$(( (_GAP_SEC % 3600) / 60 ))
            {
                if [ "${_ROLLED:-0}" = "1" ]; then
                    echo "ERR arm-resume: requested time was already past for today -- rolled to tomorrow $RESUME_TIME ($START_DATE), ${_gh}h${_gm}m out."
                fi
                echo "WARN arm-resume: arming ${_gh}h${_gm}m out ($RESUME_TIME) — is the queue actually empty? ALWAYS-CONTINUE directive says arm <=30-60 min while work remains."
                echo "    Refusing without --long-gap (rc=9). A longer park is fine for an overnight/idle"
                echo "    wait but must be an explicit choice — re-run with --long-gap, or pick a nearer (still-future) --time."
            } >&2
            exit 9
        fi
        ;;
esac

_arm_dotenv_root() {
    if [ -n "${ARM_RESUME_DOTENV_ROOT:-}" ]; then
        printf '%s' "$ARM_RESUME_DOTENV_ROOT"
        return 0
    fi
    _load_dotenv_primary_for "$SCRIPT_DIR/../.."
}

AUTOMERGE_SOURCE="off (no --automerge, no dotenv opt-in)"
AUTOMERGE_GRANTS_MERGE_GATE=0
if [ "$NO_AUTOMERGE" -eq 1 ]; then
    AUTOMERGE=0
    AUTOMERGE_SOURCE="--no-automerge flag"
elif [ "$AUTOMERGE" -eq 1 ]; then
    AUTOMERGE_SOURCE="--automerge flag"
    AUTOMERGE_GRANTS_MERGE_GATE=1
elif [ -f "$SCRIPT_DIR/../lib/load-dotenv.sh" ]; then
    # shellcheck disable=SC1091
    . "$SCRIPT_DIR/../lib/load-dotenv.sh"
    unset ARMAUTOMERGE
    _arm_policy_reader=load_dotenv
    if declare -F load_policy >/dev/null 2>&1; then _arm_policy_reader=load_policy; fi
    if "$_arm_policy_reader" --root "$(_arm_dotenv_root)" ARMAUTOMERGE; then
        _ARM_DOTENV_AUTOMERGE="${ARMAUTOMERGE:-}"
        unset ARMAUTOMERGE
        case "$(printf '%s' "$_ARM_DOTENV_AUTOMERGE" | tr '[:upper:]' '[:lower:]' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')" in
            1|true|on|yes) AUTOMERGE=1; AUTOMERGE_SOURCE="dotenv default (ARMAUTOMERGE=$_ARM_DOTENV_AUTOMERGE in the policy config or .env)" ;;
        esac
    fi
fi
echo "arm-resume: automerge=$AUTOMERGE merge_gate_bypass=$AUTOMERGE_GRANTS_MERGE_GATE (source: $AUTOMERGE_SOURCE)"
if [ "$NO_AUTOMERGE" -eq 1 ]; then
    :
elif [ "$AUTOMERGE" -ne 1 ]; then
    echo "WARN arm-resume: --automerge was not passed -- the armed session will NOT set ARMAUTOMERGE=1, so merge-on-green.sh will not fire and the chain stops at every green PR instead of merging it. Pass --automerge if this arm is meant to ship through green PRs unattended." >&2
elif [ "$AUTOMERGE_SOURCE" != "--automerge flag" ]; then
    echo "WARN arm-resume: automerge is ON via $AUTOMERGE_SOURCE, not an explicit --automerge on THIS invocation -- the armed session WILL set ARMAUTOMERGE=1 (but NOT CR_MERGE_GATE_OK=1 -- that bypass is granted only by an explicit --automerge), so merge-on-green.sh WILL fire and ship through every green PR unattended. Pass --no-automerge if this arm must park on green instead." >&2
fi

if [ -f "$SCRIPT_DIR/../lib/load-dotenv.sh" ]; then
    # shellcheck disable=SC1091
    . "$SCRIPT_DIR/../lib/load-dotenv.sh"
    _arm_policy_reader=load_dotenv
    if declare -F load_policy >/dev/null 2>&1; then _arm_policy_reader=load_policy; fi
    if "$_arm_policy_reader" --root "$(_arm_dotenv_root)" CR_REQUIRE_CROSS_MODEL CR_FLOOR_FALLBACK; then
        case "$(printf '%s' "${CR_REQUIRE_CROSS_MODEL:-}" | tr '[:upper:]' '[:lower:]' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')" in
            1|true|on|yes)
                case "$(printf '%s' "${CR_FLOOR_FALLBACK:-}" | tr '[:upper:]' '[:lower:]' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')" in
                    claude-only) : ;;
                    *)
                        echo "WARN arm-resume: CR_REQUIRE_CROSS_MODEL is on and CR_FLOOR_FALLBACK is not set to the recognized value \"claude-only\" -- if every non-Claude critic exhausts mid-chain, clear-cr-marker will refuse every branch until a human resets the bank or sets CR_FLOOR_FALLBACK=claude-only, PARKING the whole armed chain instead of just the one blocked item." >&2
                        ;;
                esac
                ;;
        esac
    fi
fi

if [ "$DRY_RUN" -eq 0 ]; then
    _arm_phase_t0 "worker-census"
    _WORKER_RECONCILER="$SCRIPT_DIR/reconcile-workers.sh"
    if [ ! -f "$_WORKER_RECONCILER" ]; then
        echo "ERR arm-resume: worker reconciler missing: $_WORKER_RECONCILER — refusing because live-worker state cannot be checked" >&2
        exit 2
    fi
    _arm_worker_stderr_file() {
        local label="$1" tmp
        tmp=$(mktemp "${TMPDIR:-/tmp}/arm-resume.${label}-err.XXXXXX") || tmp=""
        if [ -z "$tmp" ] || [ ! -f "$tmp" ]; then
            echo "ERR arm-resume: mktemp failed for worker ${label} stderr; refusing because live-worker state cannot be checked" >&2
            return 1
        fi
        printf '%s\n' "$tmp"
    }
    # shellcheck disable=SC2329  # Invoked indirectly by the EXIT trap below.
    _arm_worker_stderr_cleanup() {
        # shellcheck disable=SC2317  # Invoked indirectly by the EXIT trap.
        [ -z "${_worker_reconcile_err:-}" ] || rm -f "$_worker_reconcile_err"
        # shellcheck disable=SC2317  # Invoked indirectly by the EXIT trap.
        [ -z "${_worker_census_err:-}" ] || rm -f "$_worker_census_err"
    }
    _worker_reconcile_err=$(_arm_worker_stderr_file reconcile) || exit 2
    _worker_census_err=""
    trap '_arm_worker_stderr_cleanup; _arm_fleet_release_pending; _arm_profile_report' EXIT
    _worker_census_err=$(_arm_worker_stderr_file census) || exit 2

    set +e
    bash "$_WORKER_RECONCILER" 2>"$_worker_reconcile_err"
    _worker_reconcile_rc=$?
    set -e
    if [ "$_worker_reconcile_rc" -ne 0 ]; then
        if [ "${ARM_WITH_LIVE_WORKERS:-}" = "1" ]; then
            echo "WARN arm-resume: ARM_WITH_LIVE_WORKERS=1 — worker reconciliation failed (rc=$_worker_reconcile_rc); live-worker state is uncertain but arming anyway:" >&2
            sed 's/^/    /' "$_worker_reconcile_err" >&2
        else
            echo "ERR arm-resume: worker reconciliation failed (rc=$_worker_reconcile_rc) — refusing because live-worker state is uncertain:" >&2
            sed 's/^/    /' "$_worker_reconcile_err" >&2
            echo "    Emergency override: ARM_WITH_LIVE_WORKERS=1 (accepts the uncertainty and arms anyway)." >&2
            exit 2
        fi
    else
        cat "$_worker_reconcile_err" >&2
    fi
    set +e
    _live_workers=$(bash "$_WORKER_RECONCILER" --list-live 2>"$_worker_census_err")
    _worker_list_rc=$?
    set -e
    if [ "$_worker_list_rc" -ne 0 ]; then
        if [ "${ARM_WITH_LIVE_WORKERS:-}" = "1" ]; then
            echo "WARN arm-resume: ARM_WITH_LIVE_WORKERS=1 — live-worker census failed (rc=$_worker_list_rc); live-worker state is uncertain but arming anyway:" >&2
            sed 's/^/    /' "$_worker_census_err" >&2
        else
            echo "ERR arm-resume: live-worker census failed (rc=$_worker_list_rc) — refusing to arm:" >&2
            sed 's/^/    /' "$_worker_census_err" >&2
            echo "    Emergency override: ARM_WITH_LIVE_WORKERS=1 (accepts the uncertainty and arms anyway)." >&2
            exit 2
        fi
    else
        cat "$_worker_census_err" >&2
    fi
    if [ -n "$_live_workers" ]; then
        if [ "${ARM_WITH_LIVE_WORKERS:-}" = "1" ]; then
            {
                echo "WARN arm-resume: ARM_WITH_LIVE_WORKERS=1 — arming despite live or unprobeable lane workers; exiting this session may kill them:"
                printf '    %s\n' "${_live_workers//$'\n'/$'\n    '}"
            } >&2
        else
            {
                echo "ERR arm-resume: refusing to arm while lane workers are live or unprobeable (possibly alive) (rc=10):"
                printf '    %s\n' "${_live_workers//$'\n'/$'\n    '}"
                echo "    Wait for them to finish. Emergency override: ARM_WITH_LIVE_WORKERS=1"
                echo "    (the armed session exit may kill those workers and orphan their work)."
            } >&2
            exit 10
        fi
    fi
    unset _WORKER_RECONCILER _worker_reconcile_rc _worker_list_rc _live_workers
    _arm_phase_done "worker-census" "$_ARM_PT0"
fi

# shellcheck source=../lib/telemetry.sh
# shellcheck disable=SC1091,SC2015
[ -f "$SCRIPT_DIR/../lib/telemetry.sh" ] \
    && bash -n "$SCRIPT_DIR/../lib/telemetry.sh" 2>/dev/null \
    && . "$SCRIPT_DIR/../lib/telemetry.sh" 2>/dev/null || true
command -v telemetry_emit >/dev/null 2>&1 || telemetry_emit() { return 0; }

# shellcheck source=../lib/handover-path.sh
# shellcheck disable=SC1091,SC2015
[ -f "$SCRIPT_DIR/../lib/handover-path.sh" ] \
    && bash -n "$SCRIPT_DIR/../lib/handover-path.sh" 2>/dev/null \
    && . "$SCRIPT_DIR/../lib/handover-path.sh" 2>/dev/null || true
command -v handover_root >/dev/null 2>&1 || handover_root() { return 2; }
command -v _arm_cache_dir_ensure >/dev/null 2>&1 && _arm_cache_dir_ensure
command -v _arm_realpath >/dev/null 2>&1 || _arm_realpath() { printf '%s\n' "$1"; }
command -v _arm_identity_path >/dev/null 2>&1 || _arm_identity_path() { printf '%s' "$1"; }
command -v _arm_registry_identity_root >/dev/null 2>&1 || _arm_registry_identity_root() { printf '%s' "$1"; }
command -v _arm_registry_identity_path >/dev/null 2>&1 || _arm_registry_identity_path() { printf 'absolute:%s' "$1"; }
_HP_ARMS_MATCH=0
command -v _hp_arms_record_matches_path >/dev/null 2>&1 || _hp_arms_record_matches_path() {
    local _hp_raw_marker
    _HP_ARMS_MATCH=0
    _hp_json_escape "$2"; _hp_raw_marker="\"handover\":\"$_HP_ESC\""
    case "$1" in
        *"$_hp_raw_marker"*) _HP_ARMS_MATCH=1 ;;
    esac
    return 0
}

# shellcheck source=../lib/headroom-proxy.sh
# shellcheck disable=SC1091
[ -f "$SCRIPT_DIR/../lib/headroom-proxy.sh" ] \
    && bash -n "$SCRIPT_DIR/../lib/headroom-proxy.sh" 2>/dev/null \
    && . "$SCRIPT_DIR/../lib/headroom-proxy.sh" 2>/dev/null \
    || echo "WARN arm-resume: headroom-proxy lib failed to load -- .env HIMMEL_HEADROOM_PROXY fallback disabled (process env still honored)" >&2
command -v _headroom_proxy_env_file_active >/dev/null 2>&1 || _headroom_proxy_env_file_active() { return 1; }

_arm_path_hash() {
    local _h=""
    if command -v sha256sum >/dev/null 2>&1; then
        _h=$(printf '%s' "$1" | sha256sum 2>/dev/null | cut -d' ' -f1) || _h=""
    fi
    if [ -z "$_h" ] && command -v shasum >/dev/null 2>&1; then
        _h=$(printf '%s' "$1" | shasum -a 256 2>/dev/null | cut -d' ' -f1) || _h=""
    fi
    if [ -z "$_h" ]; then
        if py_armor_capture -c 'import sys,hashlib;print(hashlib.sha256(sys.argv[1].encode("utf-8")).hexdigest())' "$1" 2>/dev/null; then
            _h="$PY_ARMOR_OUT"
        fi
    fi
    _h=$(printf '%s' "$_h" | tr -cd '0-9a-f')
    printf '%s' "${_h:0:12}"
}

_arm_own_identity_match() {
    local _pfx="${1:-}"
    awk -v a="${_pfx}${TASK_NAME}" -v b="${TASK_NAME_LEGACY:+${_pfx}${TASK_NAME_LEGACY}}" \
        '$0 != "" && ($0 == a || (b != "" && $0 == b))'
}

_arm_marker_is_own_identity() {
    local _m="$1" _name
    case "$_m" in
        at-job-[0-9]*)
            at -c "${_m#at-job-}" 2>/dev/null | _arm_own_identity_match '# ' | grep -q .
            return
            ;;
        *[[:space:]]*) _name="${_m##*# }" ;;
        *)             _name="$_m" ;;
    esac
    [ "$_name" = "$TASK_NAME" ] && return 0
    [ -n "${TASK_NAME_LEGACY:-}" ] && [ "$_name" = "$TASK_NAME_LEGACY" ]
}

if [ -z "${_SCHED_FIELDS_DERIVED:-}" ]; then
    py_armor_capture -c '
import sys, datetime
dt = datetime.datetime.fromtimestamp(int(sys.argv[1])).astimezone()
print(dt.strftime("%H:%M"), dt.strftime("%m/%d/%Y"), dt.strftime("%Y%m%d%H%M"))
' "$TARGET_EPOCH" || {
        echo "ERR arm-resume: could not derive schedule fields from epoch $TARGET_EPOCH" >&2
        exit 2
    }
    read -r RESUME_TIME START_DATE AT_STAMP <<<"$PY_ARMOR_OUT"
fi
if [ -z "$RESUME_TIME" ] || [ -z "$START_DATE" ] || [ -z "$AT_STAMP" ]; then
    echo "ERR arm-resume: derived schedule fields empty (epoch=$TARGET_EPOCH) — refusing to arm" >&2
    exit 2
fi

if [ ! -f "$HANDOVER_PATH" ]; then
    echo "ERR arm-resume: --handover file not found: $HANDOVER_PATH" >&2
    exit 1
fi

case "${OSTYPE:-$(uname -s 2>/dev/null || echo unknown)}" in
    linux*|Linux*)               PLATFORM=linux ;;
    darwin*|Darwin*)             PLATFORM=macos ;;
    *)
        echo "ERR arm-resume: unsupported platform (OSTYPE=${OSTYPE:-})" >&2
        echo "    Supported: Linux, macOS" >&2
        exit 2
        ;;
esac

_cs_on=0; _cs_reason=""; _cs_bash=""; _cs_busctl=""; _cs_timeout=""; _cs_wrapper=""
if [ "${HEADED_ARM_CPUSLICE:-}" != off ] && [ "$PLATFORM" = linux ]; then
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
    _cs_find _cs_busctl "${HEADED_ARM_BUSCTL:-}" busctl || _cs_reason="no busctl"
    [ -n "$_cs_reason" ] || _cs_find _cs_timeout "${HEADED_ARM_TIMEOUT:-}" timeout || _cs_reason="no timeout"
    [ -n "$_cs_reason" ] || _cs_find _cs_bash "" bash || _cs_reason="no bash"
    _cs_wrapper="$(cd -P -- "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd -P)/fleet-slice-exec.sh" || _cs_wrapper=""  # swallow-ok: an unresolvable directory is the no-wrapper off below
    [ -n "$_cs_reason" ] || [ -r "$_cs_wrapper" ] || _cs_reason="no wrapper"
    if [ -z "$_cs_reason" ]; then
        _cs_ctl=""
        read -r _cs_ctl < "${HEADED_ARM_CGROUP_ROOT:-/sys/fs/cgroup}/user.slice/user-$UID.slice/user@$UID.service/cgroup.controllers" 2>/dev/null || :  # swallow-ok: an unreadable file is the not-delegated off below
        case " $_cs_ctl " in *" cpu "*) ;; *) _cs_reason="cpu not delegated" ;; esac
    fi
    [ -n "$_cs_reason" ] || _cs_on=1
fi

HEADROOM_PROXY_ACTIVE=0
if [ -n "${HIMMEL_HEADROOM_PROXY+x}" ]; then
    [ "$HIMMEL_HEADROOM_PROXY" = "1" ] && HEADROOM_PROXY_ACTIVE=1
elif _headroom_proxy_env_file_active "$(cd "$SCRIPT_DIR/../.." && pwd)"; then
    HEADROOM_PROXY_ACTIVE=1
fi
HEADROOM_PROXY_PORT=8787
HEADROOM_CURL=""
if [ "$HEADROOM_PROXY_ACTIVE" -eq 1 ]; then
    if ! HEADROOM_CURL=$(command -v curl 2>/dev/null) || [ -z "$HEADROOM_CURL" ]; then
        echo "WARN arm-resume: curl not on PATH -- the armed launch will fail-open to bare (proxy livez unverifiable)" >&2
        HEADROOM_PROXY_ACTIVE=0
    fi
fi
if [ "$HEADROOM_PROXY_ACTIVE" -eq 1 ] && [ -z "${HEADROOM_BIN:-}" ]; then
    HEADROOM_BIN="$HOME/.headroom-venv/bin/headroom"
fi
if [ "$HEADROOM_PROXY_ACTIVE" -eq 1 ]; then
    [ -x "$HEADROOM_BIN" ] || echo "WARN arm-resume: HEADROOM_BIN '$HEADROOM_BIN' not found/executable -- fire-time start will fail-open to bare" >&2
fi

case "$PLATFORM" in
    linux|macos)
        if ! command -v at >/dev/null 2>&1 && ! command -v crontab >/dev/null 2>&1; then
            echo "ERR arm-resume: neither 'at' nor 'crontab' on PATH" >&2
            echo "    Install 'at': Debian/Ubuntu: sudo apt install at && sudo systemctl enable --now atd" >&2
            echo "    macOS:        uses crontab — ensure crontab is available" >&2
            exit 2
        fi
        ;;
esac

_arm_bridge_marked() {
    [ "${HIMMEL_BRIDGE_SESSION:-}" = "1" ] && [ "${HIMMEL_BRIDGE_LEGACY:-}" != "1" ] && return 0
    [ -d /proc/self ] || return 1
    local pid=$$ hop=0 uid own_uid ppid env_lines
    own_uid=$(awk '/^Uid:/{print $2; exit}' "/proc/$$/status" 2>/dev/null) || return 0
    [ -n "$own_uid" ] || return 0
    while [ "$pid" -gt 1 ] && [ "$hop" -lt 64 ]; do
        uid=$(awk '/^Uid:/{print $2; exit}' "/proc/$pid/status" 2>/dev/null) || return 0
        [ -n "$uid" ] || return 0
        [ "$uid" = "$own_uid" ] || return 1
        ppid=$(awk '/^PPid:/{print $2; exit}' "/proc/$pid/status" 2>/dev/null) || return 0
        [ -n "$ppid" ] || return 0
        if env_lines=$(tr '\0' '\n' < "/proc/$pid/environ" 2>/dev/null); then
            case $'\n'"$env_lines"$'\n' in *$'\n'HIMMEL_BRIDGE_SESSION=1$'\n'*)
                case $'\n'"$env_lines"$'\n' in *$'\n'HIMMEL_BRIDGE_LEGACY=1$'\n'*) ;; *) return 0 ;; esac ;; esac
        elif ! _arm_is_host_user_manager "$pid" "$ppid"; then
            return 0
        fi
        pid=$ppid; hop=$((hop + 1))
    done
    [ "$pid" -gt 1 ] && return 0
    return 1
}

_arm_is_host_user_manager() {
    [ "$2" = 1 ] && [ "$(awk '/^NSpid:/{print NF - 1; exit}' "/proc/$1/status" 2>/dev/null)" = 1 ]
}

_pid_alive() {
    local pid="$1"
    [ -n "$pid" ] || return 1
    kill -0 "$pid" 2>/dev/null
}

bridge_poller_live() {
    case "${ARM_BRIDGE_LIVE:-}" in
        1) return 0 ;;
        0) return 1 ;;
    esac
    local pidfile="${BRIDGE_PIDFILE:-${BRIDGE_ROOT:-$HOME/.claude/handover/bridge}/supervisor.pid}"
    [ -f "$pidfile" ] || return 1
    local pids parse_rc=0
    py_armor_capture -c '
import json, sys
try:
    with open(sys.argv[1]) as fh:
        o = json.load(fh)
except Exception:
    sys.exit(0)
for k in ("supervisor", "poller"):
    v = o.get(k)
    if isinstance(v, int) and v > 0:
        print(v)
' "$pidfile" 2>/dev/null || parse_rc=$?
    pids="$PY_ARMOR_OUT"
    if [ "$parse_rc" -ne 0 ] || [ -z "$pids" ]; then
        echo "WARN arm-resume: bridge pidfile present but unreadable/empty ($pidfile);" >&2
        echo "    treating the Telegram bridge as LIVE (fail-closed). If it is genuinely" >&2
        echo "    down, override with ARM_CHANNELS_OK=1." >&2
        return 0
    fi
    local pid
    while IFS= read -r pid; do
        [ -n "$pid" ] && _pid_alive "$pid" && return 0
    done <<< "$pids"
    return 1
}

if [ -n "$CHANNELS" ] && [ -z "${ARM_CHANNELS_OK:-}" ] && bridge_poller_live; then
    {
        echo "ERR arm-resume: refusing --channels while the bun Telegram bridge is live."
        echo "    A --channels relaunch becomes a 2nd getUpdates consumer (409 Conflict)"
        echo "    AND --dangerously-load-development-channels prompts interactively, so an"
        echo "    unattended relaunch HANGS. The bun bridge already owns Telegram — relaunch"
        echo "    PLAIN (drop --channels)."
        echo "    To really arm --channels: stop the bridge first (bun supervisor.ts --kill),"
        echo "    then re-run with ARM_CHANNELS_OK=1. See docs/internals/telegram-bridge.md."
    } >&2
    exit 5
fi

_validate_key() {
    local k
    k=$(printf '%s' "$1" | tr '[:lower:]' '[:upper:]')
    if printf '%s' "$k" | grep -qE '^[A-Z][A-Z0-9]*-[0-9]+$'; then
        printf '%s' "$k"
    fi
}

_ho_ticket_strict=""
_infer_ticket_strict() {
    local _ho="$1" _raw _key _fm _fm_rc _stem
    _fm_rc=0
    _fm=$(awk -v bom="$(printf '\357\273\277')" 'NR==1 && index($0,bom)==1{$0=substr($0,length(bom)+1)} NR==1 && /^---[[:space:]]*$/{c=1; next} c==1 && /^---[[:space:]]*$/{printf "%s",b; c=2; exit} c==1{b=b $0 "\n"} END{if(c==1) exit 3}' "$_ho") || _fm_rc=$?
    if [ "$_fm_rc" -eq 3 ]; then
        echo "ERR arm-resume: unclosed YAML frontmatter in $_ho -- an opening --- with no closing ---. Refusing to arm: a truncated frontmatter ticket would silently bypass the ticket mutex. Close the frontmatter block (or remove the stray opening ---) and re-arm." >&2
        exit 1
    fi
    _raw=$(printf '%s' "$_fm" | sed -n 's/^ticket:[[:space:]]*//p' | head -1) || true
    _raw="${_raw%"${_raw##*[![:space:]]}"}"
    _raw="${_raw#\'}" ; _raw="${_raw%\'}"
    _raw="${_raw#\"}" ; _raw="${_raw%\"}"
    _key=$(_validate_key "$_raw")
    if [ -z "$_key" ]; then
        _stem=$(basename "${_ho//\\//}"); _stem="${_stem%.md}"
        if printf '%s' "$_stem" | grep -qE '^next-session-[0-9]+$'; then
            _raw=$(basename "$(dirname "${_ho//\\//}")")
            if printf '%s' "$_raw" | grep -qiE '^[A-Za-z][A-Za-z0-9]*-[0-9]+(-|$)'; then
                _raw=$(printf '%s' "$_raw" | grep -oiE '^[A-Za-z][A-Za-z0-9]*-[0-9]+') || true
            else
                _raw=""
            fi
            _key=$(_validate_key "$_raw")
        fi
    fi
    _ho_ticket_strict="$_key"
}

_infer_ticket() {
    local _ho="$1" _raw _key _stem
    _raw=$(awk '/^---[[:space:]]*$/{c++; next} c==1' "$_ho" \
        | sed -n 's/^ticket:[[:space:]]*//p' | head -1) || true
    _raw="${_raw%"${_raw##*[![:space:]]}"}"
    _raw="${_raw#\'}" ; _raw="${_raw%\'}"
    _raw="${_raw#\"}" ; _raw="${_raw%\"}"
    _key=$(_validate_key "$_raw")
    if [ -n "$_key" ]; then printf '%s' "$_key"; return 0; fi
    if [ -n "$WORKTREE_BRANCH" ]; then
        _raw=$(printf '%s\n' "${WORKTREE_BRANCH#*/}" \
            | grep -oiE '[A-Za-z][A-Za-z0-9]*-[0-9]+' | head -1) || true
        _key=$(_validate_key "$_raw")
        if [ -n "$_key" ]; then printf '%s' "$_key"; return 0; fi
    fi
    _stem=$(basename "${_ho//\\//}"); _stem="${_stem%.md}"
    if ! printf '%s' "$_stem" | grep -qE '^next-session-[0-9]+$'; then
        _raw=$(sed -n '/^# /{p;q;}' "$_ho")
        _raw=$(printf '%s\n' "$_raw" | grep -oE '[A-Z][A-Z0-9]+-[0-9]+' | head -1) || true
        _key=$(_validate_key "$_raw")
        if [ -n "$_key" ]; then printf '%s' "$_key"; return 0; fi
    fi
    if printf '%s' "$_stem" | grep -qE '^next-session-[0-9]+$'; then
        _raw=$(basename "$(dirname "${_ho//\\//}")" \
            | grep -oiE '^[A-Za-z][A-Za-z0-9]*-[0-9]+') || true
        _validate_key "$_raw"
    fi
}

_infer_session_number() {
    local _stem
    _stem=$(basename "${1//\\//}"); _stem="${_stem%.md}"
    printf '%s\n' "$_stem" | grep -oE '(^|-)next-session-[0-9]+$' | grep -oE '[0-9]+$' || true
}

_infer_slug() {
    local _p="${1//\\//}" _stem _parent
    _stem=$(basename "$_p"); _stem="${_stem%.md}"
    _stem=$(printf '%s\n' "$_stem" | sed -E 's/(^|-)next-session-[0-9]+$//')
    if [ -z "$_stem" ]; then
        _parent=$(basename "$(dirname "$_p")")
        case "$_parent" in
            handovers|.|/) : ;;
            *) _stem="$_parent" ;;
        esac
    fi
    printf '%s' "$_stem" | tr -cd 'A-Za-z0-9._-'
}

_compose_arm_name() {
    local _tkt="$1" _ho="$2" _surface="$3"
    local _name="" _slug _tok _sess _hslug _up _out
    if [ -n "$WORKTREE_BRANCH" ]; then
        _slug="${WORKTREE_BRANCH#*/}"
        _tok=$(printf '%s\n' "$_slug" | grep -oiE '^[A-Za-z][A-Za-z0-9]*-[0-9]+' | head -1) || true
        if [ -n "$_tok" ]; then
            _name="${_slug#"$_tok"}"; _name="${_name#-}"
        else
            _name="$_slug"
        fi
    fi
    _sess=$(_infer_session_number "$_ho")
    [ -n "$_sess" ] && _sess="s$_sess"
    _hslug=$(_infer_slug "$_ho")
    if [ -z "$_name" ]; then
        if [ -n "$_tkt" ]; then
            _up=$(printf '%s' "$_hslug" | tr '[:lower:]' '[:upper:]')
            case "$_up" in
                "$_tkt"-?*) _name="${_hslug:$(( ${#_tkt} + 1 ))}" ;;
            esac
        else
            _name="$_hslug"
        fi
    fi
    if [ -n "${ARM_NAME_TEMPLATE:-}" ]; then
        _out="$ARM_NAME_TEMPLATE"
        _out="${_out//\{ticket\}/$_tkt}"
        _out="${_out//\{slug\}/${_name:-$_hslug}}"
        _out="${_out//\{session\}/$_sess}"
    elif [ "$_surface" = "title" ]; then
        _out="$_tkt $_name $_sess"
    else
        _out="$_tkt-$_name-$_sess"
    fi
    if [ "$_surface" = "title" ]; then
        printf '%s' "$_out" | tr -cd 'A-Za-z0-9._ -' | tr -s '. _-' \
            | sed -E 's/^[-. _]+//; s/[-. _]+$//'
    else
        printf '%s' "$_out" | tr ' .' '-' | tr -cd '[:alnum:]_-' | tr -s '_-' \
            | sed -E 's/^[-_]+//; s/[-_]+$//'
    fi
}

RESUME_PROMPT="load $HANDOVER_PATH overnight mode. Apply the Launch preamble standing instructions in docs/handover/afk-mode.md before Phase 1."

CHIEF_PRECOMPACT_DOC=""; CHIEF_PRECOMPACT_WORKDIR=""
if [ "$_arm_is_chief" -eq 1 ]; then
    _cp_base="${CHIEF_WORK_DIR:-}"
    if [ -z "$_cp_base" ]; then
        if [ -n "${XDG_RUNTIME_DIR:-}" ]; then
            _cp_base="$XDG_RUNTIME_DIR/himmel-chief"
        else
            _cp_base="${TMPDIR:-/tmp}/himmel-chief-$(id -u)"
        fi
    fi
    CHIEF_PRECOMPACT_DOC=$(_arm_realpath "$HANDOVER_PATH")
    _cp_slug=$(printf '%s' "$(basename -- "$CHIEF_PRECOMPACT_DOC" .md)" | tr -c '[:alnum:]_-' '-')
    _cp_hash=$(_arm_path_hash "$(_arm_identity_path "$CHIEF_PRECOMPACT_DOC")")
    CHIEF_PRECOMPACT_WORKDIR="$_cp_base/precompact-$_cp_slug${_cp_hash:+-h$_cp_hash}"
fi

if [ -z "$WORKTREE_BRANCH" ]; then
    _fm_wt=$(awk '/^---[[:space:]]*$/{c++; next} c==1' "$HANDOVER_PATH" \
        | sed -n 's/^resume_worktree:[[:space:]]*//p' | head -1)
    _fm_wt="${_fm_wt%"${_fm_wt##*[![:space:]]}"}"
    _fm_wt="${_fm_wt#\'}" ; _fm_wt="${_fm_wt%\'}"
    _fm_wt="${_fm_wt#\"}" ; _fm_wt="${_fm_wt%\"}"
    WORKTREE_BRANCH="$_fm_wt"
    unset _fm_wt
fi

if [ -z "$WORKTREE_BRANCH" ] && [ "$_arm_is_chief" -eq 0 ]; then
    _iso_fm=$(awk '/^---[[:space:]]*$/{c++; next} c==1' "$HANDOVER_PATH")
    _iso_mode=$(printf '%s\n' "$_iso_fm" | sed -n 's/^resume_isolation:[[:space:]]*//p' | head -1 | tr -d "\r\"' ")
    _iso_cwd="$RESUME_CWD_OVERRIDE"
    [ -n "$_iso_cwd" ] || _iso_cwd=$(printf '%s\n' "$_iso_fm" | sed -n 's/^resume_cwd:[[:space:]]*//p' | head -1 | tr -d "\r\"'")
    _iso_tkt=$(basename "$HANDOVER_PATH" | grep -oE 'HIMMEL-[0-9]+' | head -1 || true)
    [ -n "$_iso_tkt" ] || _iso_tkt=$(printf '%s\n' "$_iso_fm" | sed -n 's/^ticket:[[:space:]]*//p' | head -1 | grep -oE 'HIMMEL-[0-9]+' | head -1 || true)
    _iso_root="${ARM_ISOLATION_ROOT:-}"
    if [ -z "$_iso_root" ]; then
        _iso_root=$(git -C "$SCRIPT_DIR" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)
        _iso_root="${_iso_root%/.git}"
        [ -n "$_iso_root" ] || _iso_root="$SCRIPT_DIR/../.."
    fi
    _iso_root=$(cd "$_iso_root" && pwd)
    _iso_primary=0
    if [ -d "$_iso_root/.git" ]; then
        if [ -z "$_iso_cwd" ]; then
            [ -n "$_iso_tkt" ] && _iso_primary=1
        elif [ -d "$_iso_cwd" ] && [ "$(_arm_realpath "$_iso_cwd")" = "$(_arm_realpath "$_iso_root")" ]; then
            _iso_primary=1
        fi
    fi
    if [ "$_iso_primary" -eq 1 ]; then
        if [ "$_iso_mode" = "primary" ]; then
            echo "WARN arm-resume: himmel code arm resolves to the primary checkout WITHOUT worktree isolation: resume_isolation: primary honoured (opt-out)" >&2
        elif [ -z "$_iso_tkt" ]; then
            echo "WARN arm-resume: himmel code arm resolves to the primary checkout WITHOUT worktree isolation: no HIMMEL ticket in the file name or ticket: frontmatter" >&2
        else
            WORKTREE_BRANCH="fix/$(printf '%s' "$_iso_tkt" | tr '[:upper:]' '[:lower:]')-arm"
            RESUME_CWD_OVERRIDE=""
            echo "arm-resume: himmel code arm ($_iso_tkt) -> default worktree isolation '$WORKTREE_BRANCH' (set 'resume_isolation: primary' to opt out)" >&2
        fi
    fi
    unset _iso_fm _iso_mode _iso_cwd _iso_tkt _iso_root _iso_primary
fi

_arm_launch_guard() {
    local _lg_dir="$1" _lg_reason _lg_rc _lg_name
    _lg_rc=0; _lg_reason="$(bash "$SCRIPT_DIR/../lib/launch-guard-check.sh" "$_lg_dir")" || _lg_rc=$?
    [ "$_lg_rc" -ne 0 ] || return 0
    case "$_lg_rc" in
        1) ;;
        2) _lg_reason="folder cannot be resolved" ;;
        *) _lg_reason="launch-guard-check failed (rc $_lg_rc)" ;;
    esac
    _lg_dir="$(cd -P -- "$_lg_dir" 2>/dev/null && pwd -P)" || _lg_dir="$1"  # swallow-ok: an unresolvable folder is named raw in the message
    _lg_name="$(_compose_arm_name "$(_infer_ticket "$HANDOVER_PATH")" "$HANDOVER_PATH" title)"
    if [ "${UNGUARDED_LAUNCH_OK:-}" = "1" ]; then
        echo "WARN unguarded launch of $_lg_name in $_lg_dir ($_lg_reason; UNGUARDED_LAUNCH_OK=1)" >&2
    elif [ "$DRY_RUN" -eq 1 ]; then
        echo "DRY arm-resume: would REFUSE to arm -- $_lg_dir does not load the himmel guard hooks ($_lg_reason); a real arm exits 18 unless UNGUARDED_LAUNCH_OK=1 is set." >&2
    else
        echo "arm-resume: refusing to launch $_lg_name: $_lg_dir does not load the himmel guard hooks ($_lg_reason). Launch from a himmel checkout or worktree, register the repo and wire the user guard layer (himmelctl ensure), or set UNGUARDED_LAUNCH_OK=1 in the launching shell to launch it unguarded." >&2
        exit 18
    fi
    return 0
}

if [ -n "$WORKTREE_BRANCH" ]; then
    if [ -n "$RESUME_CWD_OVERRIDE" ]; then
        echo "ERR arm-resume: --cwd and --worktree are mutually exclusive (the worktree IS the cwd)" >&2
        exit 1
    fi
    if ! printf '%s' "$WORKTREE_BRANCH" | grep -qE '^(feat|fix|chore|docs|refactor|test)/[A-Za-z0-9._-]+$'; then
        echo "ERR arm-resume: --worktree branch must be type/slug (type in feat|fix|chore|docs|refactor|test): '$WORKTREE_BRANCH'" >&2
        exit 1
    fi
    _wt_root=$(cd "$SCRIPT_DIR/../.." && pwd)
    _wt_path="$_wt_root/.claude/worktrees/${WORKTREE_BRANCH/\//+}"
    _arm_launch_guard "$_wt_root"
    [ ! -d "$_wt_path" ] || _arm_launch_guard "$_wt_path"
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "DRY arm-resume: would create worktree '$WORKTREE_BRANCH' at '$_wt_path' and resume there"
        RESUME_CWD="$_wt_path"
    else
        if [ -d "$_wt_path" ]; then
            echo "arm-resume: reusing existing worktree at '$_wt_path'"
        else
            _wt_cmd="${ARM_WORKTREE_CMD:-bash $SCRIPT_DIR/../worktree.sh}"
            # shellcheck disable=SC2086
            if ! ARM_WORKTREE_PATH="$_wt_path" $_wt_cmd "$WORKTREE_BRANCH"; then
                echo "ERR arm-resume: worktree create failed for branch '$WORKTREE_BRANCH'" >&2
                exit 4
            fi
        fi
        if [ ! -d "$_wt_path" ]; then
            echo "ERR arm-resume: expected worktree dir not found after create: '$_wt_path'" >&2
            exit 4
        fi
        RESUME_CWD=$(_arm_realpath "$_wt_path")
    fi
    unset _wt_root _wt_path
elif [ -n "$RESUME_CWD_OVERRIDE" ]; then
    if [ ! -d "$RESUME_CWD_OVERRIDE" ]; then
        echo "ERR arm-resume: --cwd path does not exist: $RESUME_CWD_OVERRIDE" >&2
        exit 1
    else
        RESUME_CWD=$(_arm_realpath "$RESUME_CWD_OVERRIDE")
    fi
else
    _fm_cwd=$(awk '/^---[[:space:]]*$/{c++; next} c==1' "$HANDOVER_PATH" \
        | sed -n 's/^resume_cwd:[[:space:]]*//p' | head -1)
    _fm_cwd="${_fm_cwd%"${_fm_cwd##*[![:space:]]}"}"
    _fm_cwd="${_fm_cwd#\'}" ; _fm_cwd="${_fm_cwd%\'}"
    _fm_cwd="${_fm_cwd#\"}" ; _fm_cwd="${_fm_cwd%\"}"
    _fm_cwd_found=0
    [ -n "$_fm_cwd" ] && _fm_cwd_found=1

    if [ -n "$_fm_cwd" ]; then
        if [ -d "$_fm_cwd" ]; then
            RESUME_CWD=$(_arm_realpath "$_fm_cwd")
        else
            echo "WARN arm-resume: handover resume_cwd: '$_fm_cwd' is not a directory — ignoring, falling back" >&2
            _fm_cwd=""
        fi
    fi

    if [ -z "$_fm_cwd" ]; then
        _handover_abs=$(_arm_realpath "$HANDOVER_PATH")
        _handover_dir=$(dirname "$_handover_abs")
        if ! RESUME_CWD=$(git -C "$_handover_dir" rev-parse --show-toplevel 2>/dev/null); then
            RESUME_CWD="$_handover_dir"
        fi
        unset _handover_abs _handover_dir
        if [ "$_fm_cwd_found" -eq 0 ]; then
            echo "WARN arm-resume: no --cwd and no 'resume_cwd:' in handover frontmatter — defaulting cwd to '$RESUME_CWD'. For cross-repo handovers (handover in one repo, work in another) set 'resume_cwd: <work-repo>' in the handover frontmatter or pass --cwd." >&2
        fi
        if [ -f "$RESUME_CWD/.single-writer" ] && [ "${ARM_VAULT_CWD_OK:-}" != "1" ]; then
            _arm_2147_fb_bucket=""
            case "$HANDOVER_PATH" in
                */handovers/*) _arm_2147_fb_rel="${HANDOVER_PATH#*/handovers/}" ;;
                handovers/*)   _arm_2147_fb_rel="${HANDOVER_PATH#handovers/}" ;;
                *)             _arm_2147_fb_rel="" ;;
            esac
            if [ -n "$_arm_2147_fb_rel" ]; then
                _arm_2147_fb_rel="${_arm_2147_fb_rel#*/}"
                _arm_2147_fb_bucket="${_arm_2147_fb_rel%%/*}"
            fi
            _arm_2147_fb_reg="${HANDOVER_REGISTRY:-$HOME/.claude/handover/registry.json}"
            _arm_2147_fb_cwd=""
            if [ -n "$_arm_2147_fb_bucket" ] && [ -f "$_arm_2147_fb_reg" ]; then
                _arm_2147_fb_cwd=$(REG="$_arm_2147_fb_reg" BUCKET="$_arm_2147_fb_bucket" node -e '
                    const fs=require("fs"), e=process.env;
                    let j; try{ j=JSON.parse(fs.readFileSync(e.REG,"utf8")); }catch(err){ process.exit(1); }
                    const repos=(j&&j.repos)||{};
                    for (const k of Object.keys(repos)) {
                        const bn = repos[k].bucket_name || k;
                        if (bn === e.BUCKET) { process.stdout.write(repos[k].path||""); process.exit(0); }
                    }
                    process.exit(1);
                ' 2>/dev/null) || _arm_2147_fb_cwd=""
            fi
            if [ -n "$_arm_2147_fb_cwd" ] && [ -d "$_arm_2147_fb_cwd" ] \
                && [ ! -f "$_arm_2147_fb_cwd/.single-writer" ]; then
                echo "WARN arm-resume: no --cwd/--worktree/resume_cwd: named a work repo and the auto-detected cwd is single-writer -- falling back to the handover registry's '$_arm_2147_fb_bucket' bucket: '$_arm_2147_fb_cwd'. Set 'resume_cwd: <work-repo>' in the handover frontmatter to avoid relying on this fallback." >&2
                RESUME_CWD=$(_arm_realpath "$_arm_2147_fb_cwd")
            elif [ "$DRY_RUN" -eq 1 ]; then
                echo "DRY arm-resume: would REFUSE to arm -- auto-detected cwd '$RESUME_CWD' is a single-writer repo with no explicit --cwd/--worktree/resume_cwd, and no registry bucket fallback resolved; a real arm exits 14 unless ARM_VAULT_CWD_OK=1 is set." >&2
            else
                {
                    echo "ERR arm-resume: refusing to arm -- the auto-detected cwd is a SINGLE-WRITER repo:"
                    echo "    $RESUME_CWD"
                    echo "No --cwd, --worktree, or 'resume_cwd:' frontmatter named a work repo, so this"
                    echo "arm would default INSIDE the vault/state repo -- picking up its direct-to-main"
                    echo "commit behavior for work that likely belongs in a different repo."
                    echo "Set 'resume_cwd: <work-repo>' in the handover frontmatter, pass --cwd/--worktree,"
                    echo "or set ARM_VAULT_CWD_OK=1 if arming INTO the vault is genuinely intended."
                } >&2
                exit 14
            fi
            unset _arm_2147_fb_bucket _arm_2147_fb_rel _arm_2147_fb_reg _arm_2147_fb_cwd
        fi
    fi
    unset _fm_cwd _fm_cwd_found
fi
[ -n "$WORKTREE_BRANCH" ] || _arm_launch_guard "$RESUME_CWD"

_fm_fence=$(awk '/^---[[:space:]]*$/{c++; next} c==1' "$HANDOVER_PATH" \
    | sed -n 's/^fence:[[:space:]]*//p' | head -1)
_fm_fence="${_fm_fence%"${_fm_fence##*[![:space:]]}"}"
_fm_fence="${_fm_fence#\'}" ; _fm_fence="${_fm_fence%\'}"
_fm_fence="${_fm_fence#\"}" ; _fm_fence="${_fm_fence%\"}"

if [ -n "$_fm_fence" ]; then
    _base_status_sh="$SCRIPT_DIR/../chief/base-status.sh"
    _base_diag=""
    if [ ! -x "$_base_status_sh" ] && [ ! -f "$_base_status_sh" ]; then
        _base_rc=127
        _base_out="base-status.sh is missing at $_base_status_sh -- cannot verify the base."
    else
        _base_rc=0
        _base_err_file=$(mktemp 2>/dev/null) || _base_err_file=""
        if [ -n "$_base_err_file" ]; then
            # shellcheck disable=SC2086
            _base_out=$(cd "$RESUME_CWD" 2>"$_base_err_file" && bash "$_base_status_sh" $_fm_fence 2>>"$_base_err_file") || _base_rc=$?
            _base_diag=$(cat "$_base_err_file" 2>/dev/null)
            rm -f "$_base_err_file"
        else
            # shellcheck disable=SC2086
            _base_out=$(cd "$RESUME_CWD" 2>&1 && bash "$_base_status_sh" $_fm_fence 2>&1) || _base_rc=$?
        fi
    fi
    [ -n "$_base_diag" ] && printf '%s\n' "$_base_diag" >&2
    if [ "$_base_rc" -ne 0 ] || [ -n "$_base_out" ]; then
        if [ "$PROVISIONAL_BASE_OK" -eq 1 ]; then
            {
                echo "WARN arm-resume: arming on a PROVISIONAL base (--provisional-base-ok) -- fence '$_fm_fence' could not be certified clean:"
                printf '%s\n' "$_base_out"
                echo "Paste this warning into the worker's first message: hold fence conclusions until the fix lands, or rebase past it if the after-report comes back red."
            } >&2
        else
            {
                echo "ERR arm-resume: refusing to arm -- fence '$_fm_fence' could not be certified clean (a worker is not armed on a fence whose merged PRs have a pending or red after-report):"
                printf '%s\n' "$_base_out"
                echo "Pass --provisional-base-ok to arm anyway (prints the same warning for the worker's first message), or wait for the after-report to land / the query to succeed."
            } >&2
            exit 21
        fi
    fi
    unset _base_status_sh _base_out _base_rc _base_diag _base_err_file
fi
unset _fm_fence

_ho_ticket=$(_infer_ticket "$HANDOVER_PATH")
_infer_ticket_strict "$HANDOVER_PATH"
_ho_ident=$(_arm_identity_path "$HANDOVER_PATH")
_path_hash=$(_arm_path_hash "$_ho_ident")
# shellcheck disable=SC1003  # `\\` in single quotes is two backslashes which tr collapses to one literal `\` — intentional
_path_readable=$(printf '%s' "$_ho_ident" | tr '/\\' '__' | tr -cd '[:alnum:]_-')
if [ "${#_path_readable}" -gt 72 ]; then
    _path_readable="${_path_readable: -72}"
fi
if [ -n "$_path_hash" ]; then
    _path_suffix="${_path_readable}-h${_path_hash}"
else
    echo "WARN arm-resume: no sha256 hasher (sha256sum/shasum/python) available -- the arm identity falls back to the sanitized path alone, so two handover paths that differ only in punctuation can still collide. Install one to restore collision-proof dedup." >&2
    _path_suffix="$_path_readable"
fi
_name_seg=$(_compose_arm_name "$_ho_ticket" "$_ho_ident" task)
if [ -n "$_name_seg" ]; then
    TASK_NAME="HIMMEL-Resume-${_name_seg}-${_path_suffix}"
else
    TASK_NAME="HIMMEL-Resume-${_path_suffix}"
fi
# shellcheck disable=SC1003  # `\\` in single quotes is two backslashes which tr collapses to one literal `\` — intentional
_path_suffix_legacy=$(printf '%s' "$HANDOVER_PATH" | tr '/\\' '__' | tr -cd '[:alnum:]_-')
_name_seg_legacy=$(_compose_arm_name "$_ho_ticket" "$HANDOVER_PATH" task)
if [ -n "$_name_seg_legacy" ]; then
    TASK_NAME_LEGACY="HIMMEL-Resume-${_name_seg_legacy}-${_path_suffix_legacy}"
else
    TASK_NAME_LEGACY="HIMMEL-Resume-${_path_suffix_legacy}"
fi
[ "$TASK_NAME_LEGACY" = "$TASK_NAME" ] && TASK_NAME_LEGACY=""
if [ -n "$SOURCE_KEY" ]; then
    if [ -n "$_ho_ticket" ]; then
        TASK_NAME="HIMMEL-Resume-${_ho_ticket}-src-${SOURCE_KEY}"
    else
        TASK_NAME="HIMMEL-Resume-src-${SOURCE_KEY}"
    fi
    TASK_NAME_LEGACY=""
fi
if [ -n "$LIMIT_RESET" ] && [ -f "$SCRIPT_DIR/../lib/flow-run-ledger-path.sh" ]; then
    # shellcheck source=../lib/flow-run-ledger-path.sh
    # shellcheck disable=SC1091
    . "$SCRIPT_DIR/../lib/flow-run-ledger-path.sh"
    _lim_ledger=$(flow_run_ledger_path 2>/dev/null) || _lim_ledger=""  # swallow-ok: no ledger path means no limit keys; the arm proceeds as before
    if [ -n "$_lim_ledger" ]; then
        _lim_keys="$(dirname "$_lim_ledger")/limit-keys.txt"
        _lim_rows=""
        if [ -f "$_lim_ledger" ]; then
            _lim_rows=$(grep -F '"flow":"armed-resume"' "$_lim_ledger" 2>/dev/null | grep -F '"ev":"start"' \
                | grep -F "\"task_name\":\"$TASK_NAME\"" | sed -n 's/.*"fired_at":"\([^"]*\)".*/\1/p') || _lim_rows=""  # swallow-ok: no readable ledger means no fire evidence; the key then reads stale and the cap is skipped (fail open)
        fi
        if [ "$FORCE" -eq 0 ]; then
            _lim_rec=$(awk -v k="$TASK_NAME:$LIMIT_RESET" '$1 == k { t = $2 } END { print t }' "$_lim_keys" 2>/dev/null) || _lim_rec=""  # swallow-ok: no key file means nothing was recorded; the arm proceeds
            if [ -n "$_lim_rec" ]; then
                while read -r _lim_at; do
                    [ -n "$_lim_at" ] || continue
                    if ! [[ "$_lim_at" < "$_lim_rec" ]]; then  # read-sink-ok: string comparison of two timestamps, no file is read
                        echo "arm-resume: limit-resume key $TASK_NAME:$LIMIT_RESET already fired ($_lim_at) -- replay is a no-op (--force re-arms)"
                        exit 0
                    fi
                done <<< "$_lim_rows"
            fi
            _lim_cutoff=$(date -u -d "@$(( $(date +%s) - 300 ))" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null \
                || date -u -r "$(( $(date +%s) - 300 ))" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null) || _lim_cutoff=""  # swallow-ok: no date form works, so the cap is skipped (fail open)
            _lim_n=0
            if [ -n "$_lim_cutoff" ]; then
                while read -r _lim_at; do
                    [ -n "$_lim_at" ] || continue
                    [[ "$_lim_at" < "$_lim_cutoff" ]] || _lim_n=$((_lim_n + 1))
                done <<< "$_lim_rows"
            fi
            if [ "$_lim_n" -ge 3 ]; then
                {
                    echo "ERR arm-resume: this handover was restarted $_lim_n times in 5 minutes -- refusing a fourth (crash loop)."
                    echo "    task:   $TASK_NAME"
                    echo "Find out why the resumed session keeps exiting. --force overrides."
                } >&2
                if [ "$DRY_RUN" -eq 0 ]; then
                    telemetry_emit handover-arm-resume restart-cap "time=$RESUME_TIME"
                fi
                exit 23
            fi
            unset _lim_rec _lim_cutoff _lim_n _lim_at
        fi
        unset _lim_rows
    fi
fi

SESSION_NAME=$(_compose_arm_name "$_ho_ticket" "$HANDOVER_PATH" title)
FLOW_RUN_NOTE=$(_infer_slug "$HANDOVER_PATH")
unset _path_suffix _name_seg _ho_ident _path_hash _path_readable _path_suffix_legacy _name_seg_legacy
[ -z "$_cs_reason" ] || echo "arm-resume: WARN CPU slice NOT applied for ${SESSION_NAME:-$TASK_NAME} ($_cs_reason) - launching unthrottled" >&2

if [ "$DRY_RUN" -eq 1 ]; then
    echo "DRY arm-resume: would pre-trust workspace '$RESUME_CWD' in ~/.claude.json"
else
    "$SCRIPT_DIR/../lib/ensure-workspace-trust.sh" "$RESUME_CWD" \
        || echo "WARN arm-resume: workspace-trust pre-seed failed for '$RESUME_CWD' (arm continues; first relaunch may prompt to trust the folder)" >&2
fi

_crontab_list() {
    local scope="${1:-all}"
    if [ "$scope" = task ]; then
        if [ -n "${TASK_NAME_LEGACY:-}" ]; then
            crontab -l 2>/dev/null \
                | grep -E "# (${TASK_NAME}|${TASK_NAME_LEGACY})$" || true
        else
            crontab -l 2>/dev/null | grep -E "# ${TASK_NAME}$" || true
        fi
    elif [ "$scope" = ticket ]; then
        [ -n "${_ho_ticket_strict:-}" ] || return 0
        crontab -l 2>/dev/null | grep -E "# HIMMEL-Resume-${_ho_ticket_strict}(-|\$)" || true
    else
        crontab -l 2>/dev/null | grep -F 'HIMMEL-Resume-' || true
    fi
}

list_existing() {
    local scope="${1:-all}"
    case "$PLATFORM" in
        linux)
            if command -v atq >/dev/null 2>&1; then
                local err_file rc atq_out
                err_file=$(mktemp -t arm-resume.err.XXXXXX)
                atq_out=$(atq 2>"$err_file")
                rc=$?
                if [ "$rc" -ne 0 ]; then
                    echo "ERR arm-resume: atq failed (rc=$rc) — atd not running?" >&2
                    cat "$err_file" >&2
                    rm -f "$err_file"
                    exit 2
                fi
                rm -f "$err_file"
                while IFS= read -r line; do
                    [ -z "$line" ] && continue
                    local job_id
                    job_id=$(printf '%s' "$line" | awk '{print $1}')
                    [ -z "$job_id" ] && continue
                    if [ "$scope" = task ]; then
                        if at -c "$job_id" 2>/dev/null \
                            | _arm_own_identity_match '# ' | grep -q .; then
                            printf 'at-job-%s\n' "$job_id"
                        fi
                    elif [ "$scope" = ticket ]; then
                        if [ -n "${_ho_ticket_strict:-}" ] && at -c "$job_id" 2>/dev/null \
                            | grep -qE "# HIMMEL-Resume-${_ho_ticket_strict}(-|\$)"; then
                            printf 'at-job-%s\n' "$job_id"
                        fi
                    else
                        if at -c "$job_id" 2>/dev/null | grep -q 'HIMMEL-Resume-'; then
                            printf 'at-job-%s\n' "$job_id"
                        fi
                    fi
                done <<< "$atq_out"
            elif command -v crontab >/dev/null 2>&1; then
                _crontab_list "$scope"
            fi
            ;;
        macos)
            _crontab_list "$scope"
            ;;
    esac
}

_crontab_delete() {
    local marker="$1" mode="${2:-hard}"
    local snap
    _scheduler_remove_door crontab "$mode" || return 1
    snap=$(mktemp -t crontab.snap.XXXXXX)
    if ! crontab -l > "$snap" 2>/dev/null; then
        rm -f "$snap"
        if [ "$mode" = soft ]; then
            echo "WARN arm-resume: the new arm is registered, but the superseded crontab entry '$marker' could NOT be removed (crontab -l failed) -- it is STILL QUEUED and will fire alongside the new one. Remove it manually: crontab -e" >&2
            return 1
        fi
        echo "ERR arm-resume: crontab -l failed; aborting before rewrite" >&2
        exit 2
    fi
    local filtered rc=0
    filtered=$(MARKER="$marker" awk '$0 == ENVIRON["MARKER"] && !d { d = 1; next } { print }' "$snap") || rc=$?
    if [ "$rc" -ne 0 ]; then
        if [ "$mode" = soft ]; then
            echo "WARN arm-resume: the new arm is registered, but the superseded crontab entry '$marker' could NOT be removed (awk rc=$rc); original saved at $snap -- it is STILL QUEUED and will fire alongside the new one. Remove it manually: crontab -e" >&2
            return 1
        fi
        echo "ERR arm-resume: crontab filter failed (awk rc=$rc); original saved at $snap" >&2
        exit 2
    fi
    if ! { [ -z "$filtered" ] || printf '%s\n' "$filtered"; } | crontab - 2>/dev/null; then
        if [ "$mode" = soft ]; then
            echo "WARN arm-resume: the new arm is registered, but the superseded crontab entry '$marker' could NOT be removed (crontab rewrite failed); original saved at $snap -- it is STILL QUEUED and will fire alongside the new one. Remove it manually: crontab -e" >&2
            return 1
        fi
        echo "ERR arm-resume: crontab rewrite failed; original saved at $snap" >&2
        exit 2
    fi
    rm -f "$snap"
    echo "arm-resume: removed crontab entry: $marker"
}

delete_existing() {
    local marker="$1" mode="${2:-hard}"
    case "$PLATFORM" in
        linux)
            if [[ "$marker" == at-job-* ]]; then
                local job_id="${marker#at-job-}"
                _scheduler_remove_door atrm "$mode" || return 1
                if atrm "$job_id" 2>/dev/null; then
                    echo "arm-resume: removed at job: $job_id"
                elif [ "$mode" = soft ]; then
                    echo "WARN arm-resume: the new arm is registered, but the superseded at job $job_id could NOT be removed -- it is STILL QUEUED and will fire alongside the new one. Remove it manually: atrm $job_id" >&2
                    return 1
                else
                    echo "ERR arm-resume: failed to atrm $job_id" >&2
                    exit 2
                fi
            else
                _crontab_delete "$marker" "$mode"
            fi
            ;;
        macos)
            _crontab_delete "$marker" "$mode"
            ;;
    esac
}

list_collision_candidates() {
    if [ -n "${ARM_COLLISION_CANDIDATES+x}" ]; then
        printf '%s' "$ARM_COLLISION_CANDIDATES"
        return 0
    fi
    case "$PLATFORM" in
        linux|macos)
            if command -v crontab >/dev/null 2>&1; then
                local crontab_out line mm hh name
                crontab_out=$(crontab -l 2>/dev/null || true)
                while IFS= read -r line; do
                    [ -z "$line" ] && continue
                    case "$line" in *HIMMEL-*) ;; *) continue ;; esac
                    name=$(printf '%s' "$line" | grep -o 'HIMMEL-[^[:space:]]*$' || true)
                    [ -z "$name" ] && continue
                    [ "$name" = "$TASK_NAME" ] && continue
                    mm=$(printf '%s' "$line" | awk '{print $1}')
                    hh=$(printf '%s' "$line" | awk '{print $2}')
                    case "$mm$hh" in *[^0-9]*) continue ;; esac
                    printf '%s\t%02d:%02d\n' "$name" "$hh" "$mm"
                done <<< "$crontab_out"
            fi
            ;;
    esac
}

_minutes_from_midnight() {
    local t="$1" hh mm
    t="${t%$'\r'}"
    hh="${t%:*}"; mm="${t#*:}"
    hh="${hh#0}"; hh="${hh:-0}"
    mm="${mm#0}"; mm="${mm:-0}"
    printf '%d' $(( hh * 60 + mm ))
}

suggest_free_slot() {
    local req_hhmm="$1" candidates="$2"
    local window="${ARM_COLLISION_WINDOW:-${COLLISION_WINDOW_MINUTES:-5}}"
    case "$window" in ''|*[!0-9]*) window=5 ;; esac
    local req_min
    req_min=$(_minutes_from_midnight "$req_hhmm")

    local cand_mins=""
    while IFS=$'\t' read -r _cname chhmm; do
        [ -z "$chhmm" ] && continue
        cand_mins="$cand_mins $(_minutes_from_midnight "$chhmm")"
    done <<< "$candidates"

    _is_free() {
        local m="$1" cm diff
        for cm in $cand_mins; do
            diff=$(( m - cm ))
            [ "$diff" -lt 0 ] && diff=$(( -diff ))
            [ "$diff" -gt 720 ] && diff=$(( 1440 - diff ))
            [ "$diff" -le "$window" ] && return 1
        done
        return 0
    }

    local slots="" step
    for step in 1 2 3 4 5 6 7 8 9 10 11 12; do
        local try_plus try_minus
        try_plus=$(( (req_min + step * (window + 1)) % 1440 ))
        try_minus=$(( (req_min - step * (window + 1) + 1440) % 1440 ))
        if _is_free "$try_plus"; then
            local hh mm
            hh=$(( try_plus / 60 )); mm=$(( try_plus % 60 ))
            local s
            s=$(printf '%02d:%02d' "$hh" "$mm")
            case "$slots" in *"$s"*) ;; *) slots="${slots:+$slots or }$s" ;; esac
        fi
        if _is_free "$try_minus" && [ "$try_minus" -ne "$try_plus" ]; then
            local hh2 mm2
            hh2=$(( try_minus / 60 )); mm2=$(( try_minus % 60 ))
            local s2
            s2=$(printf '%02d:%02d' "$hh2" "$mm2")
            case "$slots" in *"$s2"*) ;; *) slots="${slots:+$slots or }$s2" ;; esac
        fi
        local count=0
        case "$slots" in *" or "*) count=2 ;; *) [ -n "$slots" ] && count=1 ;; esac
        [ "$count" -ge 2 ] && break
    done

    if [ -n "$slots" ]; then
        echo "    Suggested free slots: $slots"
        echo "    Re-run: bash scripts/handover/arm-resume.sh --time <HH:MM> --handover <path>"
    fi
    echo "    Or pass --force to arm at $req_hhmm anyway."
}

check_collision() {
    local window="${ARM_COLLISION_WINDOW:-${COLLISION_WINDOW_MINUTES:-5}}"
    case "$window" in ''|*[!0-9]*) window=5 ;; esac
    local candidates
    candidates=$(list_collision_candidates)
    [ -z "$candidates" ] && return 0

    local req_min
    req_min=$(_minutes_from_midnight "$RESUME_TIME")

    local exact_hits="" near_hits=""
    while IFS=$'\t' read -r cname chhmm; do
        [ -z "$cname" ] || [ -z "$chhmm" ] && continue
        local cm diff
        cm=$(_minutes_from_midnight "$chhmm")
        diff=$(( req_min - cm ))
        [ "$diff" -lt 0 ] && diff=$(( -diff ))
        [ "$diff" -gt 720 ] && diff=$(( 1440 - diff ))
        if [ "$diff" -eq 0 ]; then
            exact_hits="${exact_hits:+$exact_hits, }$cname ($chhmm)"
        elif [ "$diff" -le "$window" ]; then
            near_hits="${near_hits:+$near_hits, }$cname ($chhmm, ${diff}min away)"
        fi
    done <<< "$candidates"

    if [ -n "$exact_hits" ]; then
        if [ "$FORCE" -eq 1 ]; then
            echo "WARN arm-resume: --force: ignoring exact time collision at $RESUME_TIME with: $exact_hits" >&2
        elif [ "$DEDUP_ANY" -eq 1 ]; then
            echo "WARN arm-resume: exact time collision at $RESUME_TIME with: $exact_hits (continuing — --dedup-any watchdog path; pass --force to suppress)" >&2
        else
            {
                echo "ERR arm-resume: time collision — $RESUME_TIME exactly matches another HIMMEL-* task:"
                echo "    $exact_hits"
                echo "Two concurrent claude sessions would launch at $RESUME_TIME, risking hung harvests,"
                echo "doubled API spend, and ~/.claude.json write races."
                suggest_free_slot "$RESUME_TIME" "$candidates"
            } >&2
            return 6
        fi
    fi

    if [ -n "$near_hits" ]; then
        echo "WARN arm-resume: near time collision (within ${window}min of $RESUME_TIME): $near_hits — two claude sessions may overlap. Pass --force to suppress." >&2
    fi

    return 0
}

DEDUP_SCOPE=task
[ "$DEDUP_ANY" -eq 1 ] && DEDUP_SCOPE=all
existing=$(list_existing "$DEDUP_SCOPE")
ARM_REPLACE_MARKERS=""
if [ -n "$existing" ]; then
    if [ "$FORCE" -eq 1 ]; then
        _force_reap_list=$(list_existing task)
        if [ -n "$_force_reap_list" ]; then
            echo "arm-resume: --force set; replacing THIS handover's own job(s) AFTER the new one is registered:" >&2
            while IFS= read -r marker; do
                [ -z "$marker" ] && continue
                echo "  $marker" >&2
                if [ "$DRY_RUN" -eq 0 ]; then
                    ARM_REPLACE_MARKERS="${ARM_REPLACE_MARKERS}${marker}"$'\n'
                else
                    echo "DRY arm-resume: would delete $marker (after the new job is registered)"
                fi
            done <<< "$_force_reap_list"
        elif [ "$DEDUP_SCOPE" = all ]; then
            echo "arm-resume: --force set; no job of THIS handover to replace — leaving other chains' resume job(s) untouched." >&2
        fi
    else
        {
            if [ "$DEDUP_SCOPE" = task ]; then
                echo "ERR arm-resume: a resume job for THIS handover is already scheduled:"
            else
                echo "ERR arm-resume: a HIMMEL-Resume-* job is already scheduled:"
            fi
            while IFS= read -r marker; do
                [ -z "$marker" ] && continue
                echo "    $marker"
            done <<< "$existing"
            echo ""
            if [ "$DEDUP_SCOPE" = task ]; then
                echo "Dedup safeguard — never want two claude sessions cron-relaunched"
                echo "for the SAME handover. A DIFFERENT handover normally"
                echo "arms concurrently with no flag at all. To replace, use --force."
                echo "The match is on the DERIVED task name, which is"
                echo "the CANONICAL handover path plus a hash of it — so a different"
                echo "spelling of this same file matches (as it should), and two distinct"
                echo "paths no longer collide just because punctuation was stripped."
                echo "Inspect:"
            else
                echo "--dedup-any safety-arm semantics — defer to whatever resume slot is"
                echo "already queued, whichever handover it points at. To arm this handover"
                echo "alongside it, drop --dedup-any. Adding --force replaces only THIS"
                echo "handover's own job(s) — sibling chains' arms are never"
                echo "touched by a force replace. That deletion is"
                echo "TRANSACTIONAL: it happens only AFTER the new job is registered and"
                echo "verified, so a later refusal or failure leaves the existing slot(s)"
                echo "untouched rather than wiping them with no replacement. Inspect:"
            fi
            case "$PLATFORM" in
                *)       echo "    atq && at -c <job-id>   (or: crontab -l)" ;;
            esac
        } >&2
        if [ "$DRY_RUN" -eq 0 ]; then
            telemetry_emit handover-arm-resume dedup-block "time=$RESUME_TIME"
        fi
        exit 3
    fi
fi

if [ "$FORCE" -eq 0 ] && [ -n "${TASK_NAME:-}" ] \
   && [ "${ARM_RESUME_SAFETY_ARM:-}" != "1" ] \
   && [ -f "$SCRIPT_DIR/../lib/flow-run-ledger-path.sh" ]; then
    # shellcheck source=../lib/flow-run-ledger-path.sh
    # shellcheck disable=SC1091
    . "$SCRIPT_DIR/../lib/flow-run-ledger-path.sh"
    _arm_fr_ledger=$(flow_run_ledger_path 2>/dev/null) || _arm_fr_ledger=""
    if [ -n "$_arm_fr_ledger" ] && [ -f "$_arm_fr_ledger" ]; then
        _arm_fired_row=$(grep -F '"flow":"armed-resume"' "$_arm_fr_ledger" 2>/dev/null \
            | grep -F '"ev":"start"' \
            | grep -F "\"task_name\":\"$TASK_NAME\"" \
            | tail -1) || _arm_fired_row=""
        _arm_fired_run=$(printf '%s' "$_arm_fired_row" | sed -n 's/.*"run_id":"\([^"]*\)".*/\1/p')
        _arm_fired_end=""
        if [ -n "$_arm_fired_run" ]; then
            _arm_fired_end=$(grep -F "\"run_id\":\"$_arm_fired_run\"" "$_arm_fr_ledger" 2>/dev/null \
                | grep -F '"ev":"end"' | tail -1) || _arm_fired_end=""
        fi
        if [ -n "$_arm_fired_row" ] && [ -z "$_arm_fired_end" ]; then
            {
                echo "ERR arm-resume: this handover's arm ALREADY FIRED and that run has NOT ended -- refusing to re-arm."
                echo "    task:   $TASK_NAME"
                echo "    fired:  $(printf '%s' "$_arm_fired_row" | sed -n 's/.*"fired_at":"\([^"]*\)".*/\1/p')"
                echo "    run:    ${_arm_fired_run:-<unparseable>}  (no end row in the flow-run ledger)"
                echo ""
                echo "The scheduler reads CLEAN because a fired arm deletes its own"
                echo "registration -- absence there is not evidence it never ran. The"
                echo "flow-run ledger recorded the fire and no completion, so a session"
                echo "may still hold this seat; arming again would put a SECOND one on"
                echo "it (single-writer violation)."
                echo ""
                echo "Normally the resumed session writes the NEXT handover and arms THAT"
                echo "(new session number -> new task name -> no refusal), and a run that"
                echo "COMPLETED never reaches this check at all. If that session is gone"
                echo "(crashed before writing its end row), re-run with --force."
                echo "Ledger: $_arm_fr_ledger"
            } >&2
            if [ "$DRY_RUN" -eq 0 ]; then
                telemetry_emit handover-arm-resume fired-block "time=$RESUME_TIME"
            fi
            exit 15
        fi
    fi
    unset _arm_fr_ledger _arm_fired_row _arm_fired_run _arm_fired_end
fi

_arm_split_ok="${ARM_SPLIT_WORKER_OK:-}"
if [ "$_arm_split_ok" != "1" ] && [ "$FORCE" -eq 0 ] \
   && [ "${ARM_RESUME_SAFETY_ARM:-}" != "1" ]; then
    _sl_base=$(basename "$HANDOVER_PATH")
    _sl_n=""; _sl_raw=""
    case "$_sl_base" in
        *-session-[0-9]*.md)
            _sl_raw="${_sl_base##*-session-}"; _sl_raw="${_sl_raw%.md}"
            case "$_sl_raw" in ''|*[!0-9]*) _sl_raw="" ;; esac
            [ -n "$_sl_raw" ] && _sl_n=$((10#$_sl_raw))
            ;;
    esac
    if [ -n "$_sl_n" ] && [ "$_sl_n" -ge 2 ]; then
        _sl_prev=$((_sl_n - 1))
        _sl_dir=$(dirname "$HANDOVER_PATH")
        _sl_prefix="${_sl_base%-session-*}"
        _sl_sib="$_sl_dir/$_sl_prefix-session-$_sl_prev.md"
        if [ ! -f "$_sl_sib" ]; then
            _sl_pad=$(printf '%s/%s-session-%0*d.md' "$_sl_dir" "$_sl_prefix" "${#_sl_raw}" "$_sl_prev")
            [ -f "$_sl_pad" ] && _sl_sib="$_sl_pad"
        fi
        if [ ! -f "$_sl_sib" ] && [ "$_sl_prev" -eq 1 ]; then
            _sl_sib="$_sl_dir/$_sl_prefix-session.md"
        fi
        if [ -f "$_sl_sib" ]; then
            _sl_window="${ARM_SPLIT_WORKER_WINDOW_SEC:-3600}"
            case "$_sl_window" in ''|*[!0-9]*) _sl_window=3600 ;; esac
            _sl_mtime=$(py_armor_mtime "$_sl_sib")
            case "$_sl_mtime" in ''|*[!0-9]*) _sl_mtime="" ;; esac
            _sl_age=""
            [ -n "$_sl_mtime" ] && _sl_age=$(( $(date +%s) - _sl_mtime ))
            if [ -n "$_sl_age" ] && [ "$_sl_age" -ge 0 ] && [ "$_sl_age" -le "$_sl_window" ]; then
                _sl_launched=1
                _sl_hash=$(_arm_path_hash "$(_arm_identity_path "$_sl_sib")")
                if [ -n "$_sl_hash" ] && [ -f "$SCRIPT_DIR/../lib/flow-run-ledger-path.sh" ]; then
                    # shellcheck source=../lib/flow-run-ledger-path.sh
                    # shellcheck disable=SC1091
                    . "$SCRIPT_DIR/../lib/flow-run-ledger-path.sh"
                    _sl_ledger=$(flow_run_ledger_path 2>/dev/null) || _sl_ledger=""
                    if [ -n "$_sl_ledger" ] && [ -f "$_sl_ledger" ]; then
                        _sl_launched=0
                        if grep -F '"flow":"armed-resume"' "$_sl_ledger" 2>/dev/null \
                            | grep -E "\"task_name\":\"HIMMEL-Resume-[^\"]*-h${_sl_hash}\"" >/dev/null 2>&1; then
                            _sl_launched=1
                        fi
                    fi
                fi
                if [ "$_sl_launched" -eq 0 ]; then
                    {
                        echo "ERR arm-resume: refusing to arm -- this looks like a SPLIT WORKER."
                        echo "    arming:  $_sl_base"
                        echo "    sibling: $(basename "$_sl_sib") (written ${_sl_age}s ago; nothing was ever relaunched from it)"
                        echo "One worker writes ONE numbered handover file: recovery/state first, then the"
                        echo "ordered task list. Two files for one worker inflate the worker sequence AND orphan"
                        echo "the half the relaunch does not load -- the resumed session then redoes work"
                        echo "and repeats errors it was never told about."
                        echo "Fix: fold the two files into ONE (keep the sibling's state, append these"
                        echo "orders) and arm that file. If the sibling really is a previous worker's file"
                        echo "that simply never armed, set ARM_SPLIT_WORKER_OK=1 (or pass --force)."
                    } >&2
                    if [ "$DRY_RUN" -eq 0 ]; then
                        telemetry_emit handover-arm-resume split-worker-block "file=$_sl_base"
                    fi
                    exit 17
                fi
            fi
        fi
    fi
    unset _sl_base _sl_n _sl_raw _sl_prev _sl_dir _sl_prefix _sl_sib _sl_pad _sl_window _sl_mtime _sl_age _sl_launched _sl_ledger _sl_hash
fi

if [ -n "${_ho_ticket_strict:-}" ]; then
    _ticket_hits=""
    while IFS= read -r _tmarker; do
        [ -z "$_tmarker" ] && continue
        if _arm_marker_is_own_identity "$_tmarker"; then continue; fi
        _ticket_hits="${_ticket_hits:+$_ticket_hits
}    $_tmarker"
    done <<< "$(list_existing ticket)"
    if [ -n "$_ticket_hits" ]; then
        if [ "$FORCE" -eq 1 ] || [ "${ARM_TICKET_DUP_OK:-}" = "1" ]; then
            {
                echo "WARN arm-resume: ticket $_ho_ticket_strict already has another armed resume slot under a DIFFERENT handover -- arming anyway:"
                printf '%s\n' "$_ticket_hits"
            } >&2
        else
            {
                echo "ERR arm-resume: refusing to arm -- ticket $_ho_ticket_strict already has another armed resume slot under a DIFFERENT handover:"
                printf '%s\n' "$_ticket_hits"
                echo "Arming the same ticket twice from two handover files risks two concurrent"
                echo "sessions racing the same work. If this is a deliberate second worker (e.g. a"
                echo "parallel sub-task on the same ticket), pass --force or set ARM_TICKET_DUP_OK=1."
            } >&2
            exit 13
        fi
    fi
    unset _ticket_hits _tmarker
fi

if [ "$DEDUP_ANY" -eq 0 ]; then
    _max_slots="${ARM_MAX_SLOTS:-4}"
    case "$_max_slots" in ''|*[!0-9]*) _max_slots=4 ;; esac
    if [ "$_max_slots" -gt 0 ]; then
        _all_list=$(list_existing all)
        _same_list=$(list_existing task)
        _all_count=0
        while IFS= read -r _l; do
            [ -n "$_l" ] && _all_count=$((_all_count + 1))
        done <<< "$_all_list"
        _same_count=0
        while IFS= read -r _l; do
            [ -n "$_l" ] && _same_count=$((_same_count + 1))
        done <<< "$_same_list"
        _predicted=$((_all_count - _same_count + 1))
        if [ "$_predicted" -gt "$_max_slots" ]; then
            echo "WARN arm-resume: arming this slot brings the total to $_predicted concurrent resume slots (soft cap ARM_MAX_SLOTS=$_max_slots). Each fired slot is another concurrent claude process + API spend. Proceeding anyway — raise ARM_MAX_SLOTS or prune stale jobs to silence this." >&2
        fi
    fi
fi

_arm_registry_foreign_hits() {
    local _reg="$1" _ho="$2" _key="$3" _root="$4" _this_host="$5"
    local _this_esc _hits="" _line _rhost _rfire _rtask
    _hp_json_escape "$_this_host"; _this_esc="$_HP_ESC"
    [ -f "$_reg" ] || { printf '%s' ""; return 0; }
    while IFS= read -r _line || [ -n "$_line" ]; do
        [ -z "$_line" ] && continue
        case "$_line" in
            *'"fired":"true"'*) continue ;;
        esac
        _hp_arms_record_matches_path "$_line" "$_ho" "$_key" "$_root"
        [ "$_HP_ARMS_MATCH" -eq 1 ] || continue
        _hp_json_field "$_line" host; _rhost="$_HP_FIELD"
        [ -z "$_rhost" ] && continue
        [ "$_rhost" = "$_this_esc" ] && continue
        _hp_json_field "$_line" fire-at;   _rfire="$_HP_FIELD"
        _hp_json_field "$_line" task-name; _rtask="$_HP_FIELD"
        _hits="${_hits:+$_hits; }host=$_rhost fire-at=$_rfire task=$_rtask"
    done < "$_reg"
    printf '%s' "$_hits"
}

_ARM_REGISTRY_MUTEX_TOKEN=""
_arm_registry_mutex_acquire() {
    local _reg="$1" _lockd _tries=0 _m _now _tok
    _lockd="$_reg.lock"
    while :; do
        # prim-ok: an owner-branded lease that outlives the call and is reclaimed when stale; with_lock fails closed on a dead owner
        if mkdir "$_lockd" 2>/dev/null; then
            _tok="pid$$-r$RANDOM"
            if ( set -C; printf '%s' "$_tok" > "$_lockd/owner" ) 2>/dev/null; then
                _ARM_REGISTRY_MUTEX_TOKEN="$_tok"
                return 0
            fi
        fi
        if [ $(( _tries % 10 )) -eq 0 ]; then
            _m=$(py_armor_mtime "$_lockd") || _m=""
            _now=$(date -u +%s 2>/dev/null) || _now=""
            if [ -n "$_m" ] && [ -n "$_now" ] && [ $(( _now - _m )) -ge 60 ]; then
                rm -rf "$_lockd" 2>/dev/null
            fi
        fi
        _tries=$((_tries + 1))
        if [ "$_tries" -ge 40 ]; then
            return 1
        fi
        sleep 0.1
    done
}

_arm_registry_mutex_release() {
    local _reg="$1" _tok="$2" _cur=""
    _cur=$(cat "$_reg.lock/owner" 2>/dev/null) || _cur=""
    if [ "$_cur" != "$_tok" ]; then
        echo "WARN arm-resume: the arms-registry mutex ($_reg.lock) was reclaimed by another writer mid-rewrite (owner token mismatch: now '${_cur:-none}') -- leaving their lock in place; this rewrite was discarded" >&2
        return 1
    fi
    rm -f "$_reg.lock/owner" 2>/dev/null
    rmdir "$_reg.lock" 2>/dev/null
    return 0
}

_ARM_REGISTRY_REPLACE_ERR=""
_arm_registry_replace_and_append() {
    local _reg="$1" _host="$2" _ho="$3" _key="$4" _root="$5" _new="$6"
    local _tmp="$_reg.tmp.$$" _tok _cur _line _l_host _host_esc _rc=0 _werr=""
    _ARM_REGISTRY_REPLACE_ERR=""
    if ! _arm_registry_mutex_acquire "$_reg"; then
        echo "WARN arm-resume: could not lock the arms registry ($_reg.lock) -- skipping the registry rewrite for this arm (a mutex stuck from a crashed writer self-expires after 60s)" >&2
        return 1
    fi
    _tok="$_ARM_REGISTRY_MUTEX_TOKEN"
    _hp_json_escape "$_host"; _host_esc="$_HP_ESC"
    if _werr=$( { : > "$_tmp"; } 2>&1 ); then
        if [ -f "$_reg" ]; then
            while IFS= read -r _line || [ -n "$_line" ]; do
                [ -z "$_line" ] && continue
                case "$_line" in
                    *'"fired":"true"'*) continue ;;
                esac
                _hp_json_field "$_line" host; _l_host="$_HP_FIELD"
                if [ "$_l_host" = "$_host_esc" ]; then
                    _hp_arms_record_matches_path "$_line" "$_ho" "$_key" "$_root"
                    if [ "$_HP_ARMS_MATCH" -eq 1 ]; then
                        continue
                    fi
                fi
                printf '%s\n' "$_line" >> "$_tmp" || { _rc=1; break; }
            done < "$_reg"
        fi
        if [ "$_rc" -eq 0 ]; then
            printf '%s\n' "$_new" >> "$_tmp" || _rc=1
        fi
        if [ "$_rc" -eq 0 ]; then
            _cur=$(cat "$_reg.lock/owner" 2>/dev/null) || _cur=""
            if [ "$_cur" = "$_tok" ]; then
                _werr=$(atomic_write "$_reg" < "$_tmp" 2>&1) || _rc=1
            else
                _rc=1
            fi
        fi
    else
        _rc=1
    fi
    rm -f "$_tmp" 2>/dev/null
    if [ "$_rc" -ne 0 ]; then
        [ -n "$_werr" ] && _ARM_REGISTRY_REPLACE_ERR="${_werr%%$'\n'*}"
    fi
    _arm_registry_mutex_release "$_reg" "$_tok" || true
    return "$_rc"
}

_arm_hostname() {
    local _h=""
    _h=$(hostname 2>/dev/null) || _h=""
    [ -z "$_h" ] && _h="${COMPUTERNAME:-${HOSTNAME:-unknown-host}}"
    printf '%s' "$_h"
}

if [ "${ARM_TEMP_CWD_OK:-}" != "1" ] && [ "${ARM_FIXTURE_OK:-}" != "1" ] && [ "${DRY_RUN:-0}" -ne 1 ]; then
    _arm_temp_what=""
    if _arm_is_temp_path "${RESUME_CWD:-}"; then
        _arm_temp_what="target work directory: $RESUME_CWD"
    fi
    if _arm_is_temp_path "${HANDOVER_PATH:-}"; then
        _arm_temp_what="${_arm_temp_what:+$_arm_temp_what
    }handover file: $HANDOVER_PATH"
    fi
    if [ -n "$_arm_temp_what" ]; then
        {
            echo "ERR arm-resume: refusing to arm -- a fixture target is under a TEMP/scratch path:"
            echo "    $_arm_temp_what"
            echo "This creates a REAL scheduled task that will launch an UNATTENDED session"
            echo "against a throwaway directory, and nothing confines that session to it."
            echo "The 2026-07 incident armed exactly this shape from a hand-run repro."
            echo "If you mean it (a test harness arming its own fixture), set ARM_FIXTURE_OK=1"
            echo "(ARM_TEMP_CWD_OK=1 is the original spelling and still works)."
        } >&2
        exit 12
    fi
    unset _arm_temp_what
fi

_ARM_SHIPPED_REASONS=""
_arm_shipped_note() {
    _ARM_SHIPPED_REASONS="${_ARM_SHIPPED_REASONS}${_ARM_SHIPPED_REASONS:+
}    - $1"
}

_arm_branch_for_preflight() {
    local _b=""
    if [ -n "${WORKTREE_BRANCH:-}" ]; then printf '%s' "$WORKTREE_BRANCH"; return 0; fi
    [ -n "${RESUME_CWD:-}" ] && [ -d "${RESUME_CWD:-}" ] || return 0
    _b=$(git -C "$RESUME_CWD" symbolic-ref --quiet --short HEAD 2>/dev/null) || _b=""
    printf '%s' "$_b"
}

_arm_probe() {
    if command -v timeout >/dev/null 2>&1; then
        timeout "${ARM_PREFLIGHT_TIMEOUT:-5}" "$@" 2>/dev/null
    else
        "$@" 2>/dev/null
    fi
}

_arm_shipped_preflight() {
    local _ticket="$1" _branch _jira _common _status _prs _num _state _mergeable _gh_read_bin

    _jira="${ARM_JIRA_CLI:-}"
    if [ -z "$_jira" ]; then
        _common=$(git -C "$SCRIPT_DIR" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) \
            && _jira="$(dirname "$_common")/scripts/jira/dist/index.js" \
            || _jira="$SCRIPT_DIR/../jira/dist/index.js"
    fi
    if [ -n "$_ticket" ] && [ -f "$_jira" ] && command -v node >/dev/null 2>&1; then
        _status=$(_arm_probe node "$_jira" get "$_ticket" | head -1 | awk -F'\t' '{print $3}') || _status=""
        case "$_status" in
            Done|Closed|"wont do"|"wont fix")
                _arm_shipped_note "ticket $_ticket is '$_status'" ;;
        esac
    fi

    _gh_read_bin="$SCRIPT_DIR/../lib/gh-read.sh"
    [ -f "$_gh_read_bin" ] || _gh_read_bin=gh
    _branch=$(_arm_branch_for_preflight)
    if [ -n "$_branch" ] && [ -n "${RESUME_CWD:-}" ] && [ -d "${RESUME_CWD:-}" ] \
       && command -v "${GH_CMD:-$_gh_read_bin}" >/dev/null 2>&1; then
        _prs=$(cd "$RESUME_CWD" && _arm_probe "${GH_CMD:-$_gh_read_bin}" pr list --head "$_branch" --state all \
                 --json number,state,mergeable \
                 --jq '.[] | [(.number|tostring), .state, (.mergeable // "UNKNOWN")] | @tsv') || _prs=""
        while IFS=$'\t' read -r _num _state _mergeable; do
            [ -n "$_state" ] || continue
            case "$_state" in
                MERGED) _arm_shipped_note "PR #$_num for branch '$_branch' is MERGED" ;;
                OPEN)
                    [ "$_mergeable" = "MERGEABLE" ] && \
                        _arm_shipped_note "PR #$_num for branch '$_branch' is OPEN and MERGEABLE" ;;
            esac
        done <<EOF
$_prs
EOF
    fi
}

if [ "${FORCE:-0}" -eq 1 ] || [ "${ARM_SHIPPED_OK:-}" = "1" ]; then
    :
elif [ "${DRY_RUN:-0}" -eq 1 ]; then
    :
else
    _arm_phase_t0 "shipped-work-preflight"
    _arm_shipped_preflight "${_ho_ticket_strict:-}"
    _arm_phase_done "shipped-work-preflight" "$_ARM_PT0"
    if [ -n "$_ARM_SHIPPED_REASONS" ]; then
        {
            echo "ERR arm-resume: refusing to arm -- this work looks ALREADY SHIPPED:"
            printf '%s\n' "$_ARM_SHIPPED_REASONS"
            echo "Re-arming shipped work burns a full autonomous session and produces rework."
            echo "If this is a deliberate follow-up worker, pass --force or set ARM_SHIPPED_OK=1."
        } >&2
        exit 11
    fi
fi

_arm_root_from_handover_path() {
    local _d
    _d=$(dirname "$1" 2>/dev/null) || return 1
    while [ -n "$_d" ] && [ "$_d" != "/" ] && [ "$_d" != "." ]; do
        case "$_d" in
            */handovers)
                [ -d "$_d" ] || return 1
                ( cd "$_d" && pwd ) && return 0
                return 1
                ;;
        esac
        case "$_d" in
            */*) _d=${_d%/*} ;;
            *)   return 1 ;;
        esac
    done
    return 1
}

HIMMEL_856_HR_ROOT=""
HIMMEL_856_HR_ROOT=$(handover_root 2>/dev/null) || HIMMEL_856_HR_ROOT=""
if [ -z "$HIMMEL_856_HR_ROOT" ]; then
    HIMMEL_856_HR_ROOT=$(_arm_root_from_handover_path "$HANDOVER_PATH" 2>/dev/null) || HIMMEL_856_HR_ROOT=""
    [ -n "$HIMMEL_856_HR_ROOT" ] && \
        echo "WARN arm-resume: handover_root did not resolve from the cwd/HANDOVER_DIR -- using the root derived from the handover path instead: $HIMMEL_856_HR_ROOT" >&2
fi
if [ -z "$HIMMEL_856_HR_ROOT" ]; then
    telemetry_emit handover-arm-resume unregistered-arm "handover=$HANDOVER_PATH" "reason=handover-root-unresolved"
    echo "WARN arm-resume: could not resolve the handover root -- skipping queue-lock + arms-registry checks. This arm will NOT appear in arms.jsonl and is invisible to the census + double-arm detection; set HANDOVER_DIR or arm from inside the state repo to record it." >&2
else
    _arm_phase_t0 "queue-lock-probe"
    QUEUE_LOCK_SH="$SCRIPT_DIR/queue-lock.sh"
    if [ -f "$QUEUE_LOCK_SH" ]; then
        _ql_status_rc=0
        _ql_status_out=$(HANDOVER_DIR="$HIMMEL_856_HR_ROOT" bash "$QUEUE_LOCK_SH" status "$HANDOVER_PATH" 2>&1) || _ql_status_rc=$?
        if [ "$_ql_status_rc" -eq 11 ]; then
            if [ "${QUEUE_LOCK_TAKEOVER:-}" = "1" ]; then
                {
                    echo "WARN arm-resume: queue lock is FRESH for this handover -- arming anyway (QUEUE_LOCK_TAKEOVER=1):"
                    printf '%s\n' "$_ql_status_out" | sed 's/^/    /'
                } >&2
            else
                {
                    echo "ERR arm-resume: refusing to arm -- a session is LIVE on this handover's queue right now:"
                    printf '%s\n' "$_ql_status_out" | sed 's/^/    /'
                    echo "Two live sessions on the same queue is exactly the 2026-07-10 00:51 double-fire."
                    echo "Override with QUEUE_LOCK_TAKEOVER=1 if you are certain the holder is gone/stale."
                } >&2
                exit 7
            fi
        elif [ "$_ql_status_rc" -ne 0 ] && [ "$_ql_status_rc" -ne 12 ]; then
            echo "WARN arm-resume: queue-lock status failed (rc=$_ql_status_rc) -- proceeding WITHOUT the queue-lock check:" >&2
            printf '%s\n' "$_ql_status_out" | sed 's/^/    /' >&2
        fi
        unset _ql_status_out _ql_status_rc
    else
        echo "WARN arm-resume: queue-lock.sh not found at '$QUEUE_LOCK_SH' -- skipping the queue-lock check" >&2
    fi
    _arm_phase_done "queue-lock-probe" "$_ARM_PT0"

    _arm_phase_t0 "arms-registry-cross-host"
    HIMMEL_856_ARMS_REGISTRY="$HIMMEL_856_HR_ROOT/.locks/arms.jsonl"
    _arm_registry_root=$(_arm_registry_identity_root "$HIMMEL_856_HR_ROOT")
    _arm_registry_key=$(_arm_registry_identity_path "$HANDOVER_PATH" "$HIMMEL_856_HR_ROOT")
    if [ -f "$HIMMEL_856_ARMS_REGISTRY" ]; then
        _arm_dup_hits=$(_arm_registry_foreign_hits "$HIMMEL_856_ARMS_REGISTRY" "$HANDOVER_PATH" "$_arm_registry_key" "$_arm_registry_root" "$(_arm_hostname)")
        if [ -n "$_arm_dup_hits" ]; then
            if [ "${ARM_DUP_OK:-}" = "1" ]; then
                echo "WARN arm-resume: this handover already has a PENDING arm on another host ($_arm_dup_hits) -- arming anyway (ARM_DUP_OK=1)" >&2
            else
                {
                    echo "ERR arm-resume: refusing to arm -- this handover already has a PENDING arm recorded on another host:"
                    echo "    $_arm_dup_hits"
                    echo "This is the win2+main-both-arming shape from the 2026-07-10 00:51 incident."
                    echo "Override with ARM_DUP_OK=1 if you are certain the other host's arm is stale/cancelled."
                } >&2
                exit 8
            fi
        fi
        unset _arm_dup_hits
    fi
    _arm_phase_done "arms-registry-cross-host" "$_ARM_PT0"
fi

_collision_rc=0
check_collision || _collision_rc=$?
if [ "$_collision_rc" -eq 6 ]; then
    exit 6
fi

_arm_runtime_body() {
    local scope seams seam names="" line
    if py_armor_capture -I "$SCRIPT_DIR/../lib/fleet_runtime.py" resolve --doc "$HANDOVER_PATH"; then scope=$PY_ARMOR_OUT; else scope='{"managed":true}'; fi
    if [ "$(printf '%s\n' "$scope" | jq -r .managed)" != true ]; then
        # shellcheck source=../lib/fleet-launch.sh
        . "$SCRIPT_DIR/../lib/fleet-launch.sh" || {
            echo "ERR arm-resume: cannot source $SCRIPT_DIR/../lib/fleet-launch.sh -- refusing to arm a launch without its fire-time registration check." >&2
            exit 22
        }
        printf '%s\n' \
            "$(fleet_launch_fire_check_open "$SCRIPT_DIR/../lib/fleet_runtime.py" "$HANDOVER_PATH")" \
            "$1" \
            "else" \
            "echo 'ERR arm-resume: this launch was armed while its doc was in no fleet family, and the doc is now managed or its fleet registration cannot be read; the pause and admission rules of the family apply, so nothing was started. Re-arm it through the managed path.' >&2" \
            "(exit 24)" \
            "fi"
        return 0
    fi
    # shellcheck source=../lib/fleet-launch.sh
    . "$SCRIPT_DIR/../lib/fleet-launch.sh" || {
        echo "ERR arm-resume: cannot source $SCRIPT_DIR/../lib/fleet-launch.sh -- refusing to arm a managed launch without its runtime line." >&2
        exit 22
    }
    seams=$(_csg_registry_seams "$SCRIPT_DIR/../chokepoints.json" scripts/lib/usage-preflight.sh) || {
        echo "ERR arm-resume: the seams of the scheduled job could not be determined: $SCRIPT_DIR/../chokepoints.json is missing, unreadable or has no usable entry for scripts/lib/usage-preflight.sh -- nothing was scheduled." >&2
        exit 22
    }
    for seam in $seams; do
        case "$seam" in
            [A-Za-z_]*) ;;
            *) continue ;;
        esac
        case "$seam" in
            *[!A-Za-z0-9_]*) continue ;;
        esac
        names="$names $seam"
    done
    line=$(fleet_launch_runtime_line "$SCRIPT_DIR/../lib/fleet_runtime.py" "$HANDOVER_PATH" "${SESSION_NAME:-$TASK_NAME}" "$(printf '%s\n' "$scope" | jq -r '.manifest // ""')" "${2-}$1")
    if [ -n "$names" ]; then printf '{ unset%s; %s; }' "$names" "$line"; else printf '%s' "$line"; fi
}

_crontab_schedule() {
    local hh="${RESUME_TIME%:*}" mm="${RESUME_TIME#*:}"
    local q_prompt q_cwd q_channels="" q_name="" q_model="" q_autocompact=""
    q_prompt=$(printf '%q' "$RESUME_PROMPT")
    q_cwd=$(printf '%q' "$RESUME_CWD")
    [ -n "$CHANNELS" ] && q_channels="--channels $(printf '%q' "$CHANNELS") "
    [ -n "$SESSION_NAME" ] && q_name="-n $(printf '%q' "$SESSION_NAME") "
    [ -n "$MODEL" ] && q_model="--model $(printf '%q' "$MODEL") "
    [ -n "$q_subagent_caps" ] && subagent_caps_is_haiku "$MODEL" && q_model="${q_model}--disallowedTools Agent "
    q_autocompact="--autocompact $(printf '%q' "$AUTOCOMPACT") "
    [ -z "$ROUTE_EFFORT" ] || q_autocompact="${q_autocompact}--effort $(printf '%q' "$ROUTE_EFFORT") "
    q_autocompact="$q_autocompact$(_arm_profile_settings_flag)" || exit 2
    local claude_abs q_claude
    claude_abs=$(command -v claude 2>/dev/null) || claude_abs=""
    case "$claude_abs" in
        /*) ;;
        *)
            echo "ERR arm-resume: 'claude' not on PATH at arm time; a crontab entry running a bare 'claude' exits 127 at fire time (cron PATH=/usr/bin:/bin) and self-removes -- refusing to arm. Install claude or fix PATH, then re-arm." >&2
            exit 2 ;;
    esac
    q_claude=$(printf '%q' "$claude_abs")
    local _snap_path="$PATH" _node_bin _node_dir
    if _node_bin=$(command -v node 2>/dev/null) && [ -n "$_node_bin" ]; then
        _node_dir=$(dirname "$_node_bin")
        case ":$PATH:" in
            *":$_node_dir:"*) ;;
            *) _snap_path="$_node_dir:$PATH" ;;
        esac
    fi
    local q_path
    q_path=$(printf '%q' "$_snap_path")
    local self_clean="_scl=\$(crontab -l 2>/dev/null)
_scr=\$?
if [ \$_scr -eq 0 ]; then
    printf '%s\\n' \"\$_scl\" | grep -vE '# ${TASK_NAME}\$' | crontab -
else
    echo \"ERR arm-resume-runner: crontab -l failed (rc=\$_scr) at fire time -- refusing to self-clean or launch this tick; entry stays armed for the next one\" >&2
    exit 1
fi"
    local q_automerge=""
    if [ "$AUTOMERGE" -eq 1 ]; then
        if [ "$AUTOMERGE_GRANTS_MERGE_GATE" -eq 1 ]; then
            q_automerge="ARMAUTOMERGE=1 CR_MERGE_GATE_OK=1 "
        else
            q_automerge="ARMAUTOMERGE=1 "
        fi
    fi
    local q_fleet="" q_fleet_def=""
    if [ "$_cs_on" -eq 1 ]; then
        local q_cs_wrap q_cs_pre
        q_cs_wrap=$(printf '%q' "$_cs_wrapper")
        q_cs_pre="$(printf '%q' "$_cs_bash") -p $q_cs_wrap $(printf '%q' "$_cs_busctl") $(printf '%q' "$_cs_timeout") $(printf '%q' "${ARM_RESUME_LOG_DIR:-$HOME/.himmel/arm-resume}/$TASK_NAME.log") --"
        q_fleet="_himmel_fleet "
        q_fleet_def="_himmel_fleet() { if [ -r $q_cs_wrap ]; then $q_cs_pre \"\$@\"; else \"\$@\"; fi; }; "
    fi
    # launch-profile-ok: q_autocompact above carries --settings (_arm_profile_settings_flag)
    local tail="unset ARMAUTOMERGE CR_MERGE_GATE_OK ARM_RESUME_SAFETY_ARM CLAUDE_CODE_CHILD_SESSION CLAUDE_PID CLAUDE_CODE_SESSION_ID CLAUDE_JOB_DIR CLAUDE_CODE_MESSAGING_SOCKET CLAUDE_CODE_MESSAGING_TOKEN NO_COLOR UNGUARDED_LAUNCH_OK HIMMEL_LAUNCH_GUARD_WARNED PROMPT_TARGET_OK && ${q_subagent_caps:+$q_subagent_caps && }export CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=1 HIMMEL_ARMED_RELAUNCH=1 && ${q_automerge}${q_fleet}$q_claude ${q_name}$q_prompt $q_channels$q_model$q_autocompact"
    if [ "$HEADROOM_PROXY_ACTIVE" -eq 1 ]; then
        local q_hb q_log q_curl
        q_hb=$(printf '%q' "$HEADROOM_BIN")
        q_log=$(printf '%q' "$HOME/.headroom-proxy.log")
        q_curl=$(printf '%q' "$HEADROOM_CURL")
        tail="{ unset ARMAUTOMERGE CR_MERGE_GATE_OK ARM_RESUME_SAFETY_ARM CLAUDE_CODE_CHILD_SESSION CLAUDE_PID CLAUDE_CODE_SESSION_ID CLAUDE_JOB_DIR CLAUDE_CODE_MESSAGING_SOCKET CLAUDE_CODE_MESSAGING_TOKEN NO_COLOR UNGUARDED_LAUNCH_OK HIMMEL_LAUNCH_GUARD_WARNED PROMPT_TARGET_OK; ${q_subagent_caps:+$q_subagent_caps; }export CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=1 HIMMEL_ARMED_RELAUNCH=1; $q_curl -s -m 5 http://127.0.0.1:$HEADROOM_PROXY_PORT/livez >/dev/null 2>&1 || { $q_hb proxy --port $HEADROOM_PROXY_PORT >> $q_log 2>&1 & sleep 3; }; if $q_curl -s -m 5 http://127.0.0.1:$HEADROOM_PROXY_PORT/livez >/dev/null 2>&1; then echo \"\$(date) arm=$TASK_NAME mode=proxied\" >> $q_log; ANTHROPIC_BASE_URL=http://127.0.0.1:$HEADROOM_PROXY_PORT HEADROOM_OFFLINE=1 ${q_automerge}${q_fleet}$q_claude ${q_name}$q_prompt $q_channels$q_model$q_autocompact; else echo \"\$(date) arm=$TASK_NAME mode=bare-fallback\" >> $q_log; ${q_automerge}${q_fleet}$q_claude ${q_name}$q_prompt $q_channels$q_model$q_autocompact; fi; }"
    fi
    _arm_require_worker_autocompact_argv "$tail"
    [ -z "$q_fleet_def" ] || tail="$q_fleet_def$tail"
    tail=$(_arm_runtime_body "$tail")
    local q_flow_lib q_task q_note
    q_flow_lib=$(printf '%q' "$SCRIPT_DIR/../lib/flow-run-ledger.sh")
    q_task=$(printf '%q' "$TASK_NAME")
    q_note=$(printf '%q' "$FLOW_RUN_NOTE")
    tail="{ _flow_run_id=\$($q_flow_lib --append-start armed-resume \"\" \"\" claude \"\" $q_task \"\" \"\$\$\" 2>/dev/null) || _flow_run_id=; _flow_rc=0; $tail || _flow_rc=\$?; _flow_outcome=\$($q_flow_lib --classify \"\$_flow_rc\" \"\" 2>/dev/null) || _flow_outcome=complete; test \"\$_flow_outcome\" != \"\" || _flow_outcome=complete; test \"\$_flow_run_id\" != \"\" && $q_flow_lib --append-end armed-resume \"\$_flow_run_id\" \"\" \"\$_flow_rc\" \"\$_flow_outcome\" \"\" $q_note >/dev/null 2>&1 || true; exit \"\$_flow_rc\"; }"
    local q_safety_child="unset AUTO_ARM_SAFETY_CHILD && "
    [ "$SAFETY_CHILD" -eq 1 ] && q_safety_child="export AUTO_ARM_SAFETY_CHILD=1 && "
    q_safety_child="${q_safety_child}unset HIMMEL_CONSOLE_DOC HIMMEL_CONSOLE_WORKDIR HIMMEL_CONSOLE && "
    if [ -n "$CHIEF_PRECOMPACT_DOC" ]; then
        local q_cp_doc q_cp_wd
        q_cp_doc=$(printf '%q' "$CHIEF_PRECOMPACT_DOC"); q_cp_doc=${q_cp_doc//%/\\%}
        q_cp_wd=$(printf '%q' "$CHIEF_PRECOMPACT_WORKDIR"); q_cp_wd=${q_cp_wd//%/\\%}
        q_safety_child="${q_safety_child}export HIMMEL_CONSOLE_DOC=$q_cp_doc HIMMEL_CONSOLE_WORKDIR=$q_cp_wd HIMMEL_CONSOLE=1 && "
    fi
    _arm_bridge_marked && q_safety_child="${q_safety_child}export HIMMEL_BRIDGE_SESSION=1 && "
    local log_dir="${ARM_RESUME_LOG_DIR:-$HOME/.himmel/arm-resume}" log_file q_log_file
    log_file="$log_dir/$TASK_NAME.log"
    q_log_file=$(printf '%q' "$log_file"); q_log_file=${q_log_file//%/\\%}
    local headless_tail="$tail < /dev/null >> $q_log_file 2>&1"
    local launch_body="cd $q_cwd && ${q_safety_child}$headless_tail"
    local headed_launch_body="cd $q_cwd && ${q_safety_child}$tail"
    local bus_rebind_line
    bus_rebind_line=$(_bus_rebind_line "$log_file")
    if [ -n "$bus_rebind_line" ]; then
        launch_body="$bus_rebind_line
$launch_body"
        headed_launch_body="$bus_rebind_line
$headed_launch_body"
    fi

    local runner_dir runner_path
    runner_dir="${ARM_RUNNER_DIR:-$HOME/.claude/handover/arm-runners}"
    runner_path="$runner_dir/$TASK_NAME.sh"

    local term_app="" command_path="" q_commandfile=""
    if [ "$PLATFORM" = macos ] && [ "${ARM_TERMINAL_APP:-}" != "none" ]; then
        term_app="$(macos_resolve_term_app arm-resume)"
        command_path="$runner_dir/$TASK_NAME.command"
        q_commandfile=$(printf '%q' "$command_path")
    fi

    local runner_body command_body=""
    if [ -n "$term_app" ]; then
        local q_term
        q_term=$(printf '%q' "$term_app")
        runner_body="#!/bin/sh
# generated by arm-resume.sh -- crontab runner for $TASK_NAME
# Headed launch: cron has no TTY, so this opens a real terminal window.
# Needs the user logged into the GUI and the Mac awake at fire time -- cron
# skips minutes missed during sleep. ARM_TERMINAL_APP=none opts out.
PATH=$q_path; export PATH
$self_clean
if ! open -a $q_term $q_commandfile; then
    echo ERR arm-resume: open -a $q_term $q_commandfile failed >&2
    exit 1
fi"
        command_body="#!/bin/sh
# generated by arm-resume.sh -- headed launch body for $TASK_NAME
PATH=$q_path; export PATH
$headed_launch_body"
    else
        runner_body="#!/bin/sh
# generated by arm-resume.sh -- crontab runner for $TASK_NAME
PATH=$q_path; export PATH
$self_clean
$launch_body"
    fi

    local q_runner
    q_runner=$(printf '%q' "$runner_path")
    q_runner=${q_runner//%/\\%}
    local entry="$mm $hh * * * /bin/sh $q_runner # $TASK_NAME"
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "DRY arm-resume: would add crontab entry:"
        echo "    $entry"
        echo "DRY arm-resume: runner ($runner_path):"
        printf '%s\n' "$runner_body" | sed 's/^/    /'
        if [ -n "$command_body" ]; then
            echo "DRY arm-resume: command file ($command_path):"
            printf '%s\n' "$command_body" | sed 's/^/    /'
        fi
        echo "DRY arm-resume: NOTE: entry self-removes on first fire (one-shot)."
        if [ -n "$term_app" ]; then
            echo "DRY arm-resume: NOTE: headed launch via 'open -a $term_app' -- needs the operator logged into the GUI with the Mac awake at fire time (cron skips minutes missed during sleep); output goes to the Terminal window, NOT $log_file (the per-arm log is written on the headless path only)."
        else
            echo "DRY arm-resume: NOTE: cron gives the job no TTY -- the entry runs headless (stdin </dev/null, output appended to $log_file)."
        fi
        return 0
    fi

    _scheduler_door crontab "$runner_dir" "$log_dir"
    mkdir -p "$runner_dir" || {
        echo "ERR arm-resume: failed to create runner dir $runner_dir" >&2
        exit 4
    }
    chmod 700 "$runner_dir" 2>/dev/null || true
    printf '%s\n' "$runner_body" > "$runner_path" || {
        echo "ERR arm-resume: failed to write runner $runner_path" >&2
        exit 4
    }
    chmod 700 "$runner_path"
    if [ -n "$command_body" ]; then
        printf '%s\n' "$command_body" > "$command_path" || {
            echo "ERR arm-resume: failed to write command file $command_path" >&2
            exit 4
        }
        chmod 700 "$command_path"
    fi
    local _stale_path
    for _stale_path in "$runner_dir"/HIMMEL-Resume-*.sh "$runner_dir"/HIMMEL-Resume-*.command; do
        [ -f "$_stale_path" ] || continue
        find "$_stale_path" -type f -mtime +7 -exec rm -f {} \; 2>/dev/null || true
    done
    if ! { mkdir -p "$log_dir" && : >> "$log_file"; }; then
        echo "ERR arm-resume: cannot create or append the arm log $log_file (the fired entry would have nowhere to write)" >&2
        exit 4
    fi
    local snap cron_err cron_rc
    snap=$(mktemp -t crontab.snap.XXXXXX)
    cron_err=$(mktemp -t crontab.err.XXXXXX)
    set +e
    LC_ALL=C crontab -l > "$snap" 2>"$cron_err"
    cron_rc=$?
    set -e
    if [ "$cron_rc" -ne 0 ]; then
        if [ "$cron_rc" -eq 1 ] && { [ ! -s "$cron_err" ] || grep -qi 'no crontab' "$cron_err"; }; then
            : > "$snap"
        else
            echo "ERR arm-resume: crontab -l failed (rc=$cron_rc) -- refusing to treat as empty crontab, aborting before rewrite:" >&2
            cat "$cron_err" >&2
            rm -f "$snap" "$cron_err"
            exit 4
        fi
    fi
    rm -f "$cron_err"
    {
        cat "$snap"
        echo "$entry"
    } | crontab - || {
        echo "ERR arm-resume: crontab rewrite failed; snapshot at $snap" >&2
        exit 4
    }
    rm -f "$snap"
    echo "arm-resume: NOTE: crontab entry self-removes on first fire (one-shot)."
    if [ -n "$term_app" ]; then
        echo "arm-resume: NOTE: headed launch via 'open -a $term_app' -- needs the operator logged into the GUI with the Mac awake at fire time (cron skips minutes missed during sleep); output goes to the Terminal window, NOT the log file (the per-arm log is written on the headless path only)."
    else
        echo "arm-resume: NOTE: cron gives the job no TTY -- it runs headless; output: $log_file"
    fi
    echo "    If it never fires, prune manually with:"
    echo "    crontab -l | grep -v 'HIMMEL-Resume' | crontab -"
}

_arm_fired_row() {
    local _fr_ledger
    [ -n "${TASK_NAME:-}" ] || return 1
    [ -f "$SCRIPT_DIR/../lib/flow-run-ledger-path.sh" ] || return 1
    # shellcheck source=../lib/flow-run-ledger-path.sh
    # shellcheck disable=SC1091
    . "$SCRIPT_DIR/../lib/flow-run-ledger-path.sh" || return 1
    _fr_ledger=$(flow_run_ledger_path 2>/dev/null) || return 1
    [ -n "$_fr_ledger" ] && [ -f "$_fr_ledger" ] || return 1
    grep -F '"flow":"armed-resume"' "$_fr_ledger" 2>/dev/null \
        | grep -F '"ev":"start"' \
        | grep -F "\"task_name\":\"$TASK_NAME\"" | tail -1
}

_arm_fired_evidence() {
    local _fe_row _fe_at _fe_try
    [ -n "${_ARM_START_UTC:-}" ] || return 1
    for _fe_try in 1 2 3 4; do
        [ "$_fe_try" -eq 1 ] || sleep 1
        _fe_row=$(_arm_fired_row) || _fe_row=""
        [ -n "$_fe_row" ] || continue
        if [ -n "${_ARM_PRIOR_FIRED_ROW:-}" ] && [ "$_fe_row" = "$_ARM_PRIOR_FIRED_ROW" ]; then
            continue
        fi
        _fe_at=$(printf '%s' "$_fe_row" | sed -n 's/.*"fired_at":"\([^"]*\)".*/\1/p')
        [ -n "$_fe_at" ] || continue
        if [[ ! "$_fe_at" < "$_ARM_START_UTC" ]]; then return 0; fi
    done
    return 1
}

schedule_arm() {
    case "$PLATFORM" in
        linux)
            if command -v at >/dev/null 2>&1; then
                local q_prompt q_cwd q_channels="" q_name="" q_model="" q_autocompact=""
                q_prompt=$(printf '%q' "$RESUME_PROMPT")
                q_cwd=$(printf '%q' "$RESUME_CWD")
                [ -n "$CHANNELS" ] && q_channels="--channels $(printf '%q' "$CHANNELS") "
                [ -n "$SESSION_NAME" ] && q_name="-n $(printf '%q' "$SESSION_NAME") "
                [ -n "$MODEL" ] && q_model="--model $(printf '%q' "$MODEL") "
                [ -n "$q_subagent_caps" ] && subagent_caps_is_haiku "$MODEL" && q_model="${q_model}--disallowedTools Agent "
                q_autocompact="--autocompact $(printf '%q' "$AUTOCOMPACT") "
                [ -z "$ROUTE_EFFORT" ] || q_autocompact="${q_autocompact}--effort $(printf '%q' "$ROUTE_EFFORT") "
                q_autocompact="$q_autocompact$(_arm_profile_settings_flag)" || exit 2
                local q_automerge=""
                if [ "$AUTOMERGE" -eq 1 ]; then
                    if [ "$AUTOMERGE_GRANTS_MERGE_GATE" -eq 1 ]; then
                        q_automerge="ARMAUTOMERGE=1 CR_MERGE_GATE_OK=1 "
                    else
                        q_automerge="ARMAUTOMERGE=1 "
                    fi
                fi
                # launch-profile-ok: q_autocompact above carries --settings (_arm_profile_settings_flag)
                local launch_lines="unset ARMAUTOMERGE CR_MERGE_GATE_OK ARM_RESUME_SAFETY_ARM CLAUDE_CODE_CHILD_SESSION CLAUDE_PID CLAUDE_CODE_SESSION_ID CLAUDE_JOB_DIR CLAUDE_CODE_MESSAGING_SOCKET CLAUDE_CODE_MESSAGING_TOKEN NO_COLOR UNGUARDED_LAUNCH_OK HIMMEL_LAUNCH_GUARD_WARNED PROMPT_TARGET_OK
${q_subagent_caps}
export CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=1 HIMMEL_ARMED_RELAUNCH=1
${q_automerge}claude ${q_name}$q_prompt $q_channels$q_model$q_autocompact"
                if [ "$HEADROOM_PROXY_ACTIVE" -eq 1 ]; then
                    local q_hb q_log q_curl
                    q_hb=$(printf '%q' "$HEADROOM_BIN")
                    q_log=$(printf '%q' "$HOME/.headroom-proxy.log")
                    q_curl=$(printf '%q' "$HEADROOM_CURL")
                    # launch-profile-ok: q_autocompact above carries --settings (_arm_profile_settings_flag)
                    launch_lines="unset ARMAUTOMERGE CR_MERGE_GATE_OK ARM_RESUME_SAFETY_ARM CLAUDE_CODE_CHILD_SESSION CLAUDE_PID CLAUDE_CODE_SESSION_ID CLAUDE_JOB_DIR CLAUDE_CODE_MESSAGING_SOCKET CLAUDE_CODE_MESSAGING_TOKEN NO_COLOR UNGUARDED_LAUNCH_OK HIMMEL_LAUNCH_GUARD_WARNED PROMPT_TARGET_OK
${q_subagent_caps}
export CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=1 HIMMEL_ARMED_RELAUNCH=1
$q_curl -s -m 5 http://127.0.0.1:$HEADROOM_PROXY_PORT/livez >/dev/null 2>&1 || { $q_hb proxy --port $HEADROOM_PROXY_PORT >> $q_log 2>&1 & sleep 3; }
if $q_curl -s -m 5 http://127.0.0.1:$HEADROOM_PROXY_PORT/livez >/dev/null 2>&1; then
    echo \"\$(date) arm=$TASK_NAME mode=proxied\" >> $q_log
    ANTHROPIC_BASE_URL=http://127.0.0.1:$HEADROOM_PROXY_PORT HEADROOM_OFFLINE=1 ${q_automerge}claude ${q_name}$q_prompt $q_channels$q_model$q_autocompact
else
    echo \"\$(date) arm=$TASK_NAME mode=bare-fallback\" >> $q_log
    ${q_automerge}claude ${q_name}$q_prompt $q_channels$q_model$q_autocompact
fi"
                fi
                _arm_require_worker_autocompact_argv "$launch_lines"
                local q_flow_lib q_task q_note
                q_flow_lib=$(printf '%q' "$SCRIPT_DIR/../lib/flow-run-ledger.sh")
                q_task=$(printf '%q' "$TASK_NAME")
                q_note=$(printf '%q' "$FLOW_RUN_NOTE")
                local at_safety_child="unset AUTO_ARM_SAFETY_CHILD
"
                [ "$SAFETY_CHILD" -eq 1 ] && at_safety_child="export AUTO_ARM_SAFETY_CHILD=1
"
                at_safety_child="${at_safety_child}unset HIMMEL_CONSOLE_DOC HIMMEL_CONSOLE_WORKDIR HIMMEL_CONSOLE
"
                at_safety_child="${at_safety_child}unset $(chief_context_launch_seam_env_names | tr '\n' ' ')
"
                [ -n "${HIMMEL_MAINTAINER_ACTION:-}" ] && at_safety_child="${at_safety_child}unset HIMMEL_HOOK_INTEGRITY_BYPASS_OK HIMMEL_MAINTAINER_ACTION
"
                _arm_bridge_marked && at_safety_child="${at_safety_child}export HIMMEL_BRIDGE_SESSION=1
"
                if [ -n "$CHIEF_PRECOMPACT_DOC" ]; then
                    at_safety_child="${at_safety_child}export HIMMEL_CONSOLE_DOC=$(printf '%q' "$CHIEF_PRECOMPACT_DOC") HIMMEL_CONSOLE_WORKDIR=$(printf '%q' "$CHIEF_PRECOMPACT_WORKDIR") HIMMEL_CONSOLE=1
"
                fi
                local q_pty_lib at_pty_prelude
                q_pty_lib=$(printf '%q' "$SCRIPT_DIR/../lib/pty-run.sh")
                at_pty_prelude="if [ -r $q_pty_lib ]; then
    . $q_pty_lib
    claude() { _himmel_pty_run claude \"\$@\"; }
else
    echo \"WARN arm-resume: $q_pty_lib missing -- claude launches WITHOUT a pty\" >&2
fi
"
                if [ "$_cs_on" -eq 1 ]; then
                    local q_cs_wrap q_cs_pre
                    q_cs_wrap=$(printf '%q' "$_cs_wrapper")
                    q_cs_pre="$(printf '%q' "$_cs_bash") -p $q_cs_wrap $(printf '%q' "$_cs_busctl") $(printf '%q' "$_cs_timeout") $(printf '%q' "${ARM_RESUME_LOG_DIR:-$HOME/.himmel/arm-resume}/$TASK_NAME.log") --"
                    at_pty_prelude="if [ -r $q_pty_lib ]; then
    . $q_pty_lib
    if [ -r $q_cs_wrap ]; then claude() { _himmel_pty_run $q_cs_pre claude \"\$@\"; }; else claude() { _himmel_pty_run claude \"\$@\"; }; fi
else
    echo \"WARN arm-resume: $q_pty_lib missing -- claude launches WITHOUT a pty\" >&2
    if [ -r $q_cs_wrap ]; then claude() { $q_cs_pre claude \"\$@\"; }; fi
fi
"
                fi
                launch_lines=$(_arm_runtime_body "$launch_lines" "$at_pty_prelude")
                local at_bus_line
                at_bus_line=$(_bus_rebind_line "${ARM_RESUME_LOG_DIR:-$HOME/.himmel/arm-resume}/$TASK_NAME.log")
                [ -n "$at_bus_line" ] && at_bus_line="$at_bus_line
"
                launch_lines="${at_pty_prelude}${at_safety_child}${at_bus_line}_flow_run_id=\$($q_flow_lib --append-start armed-resume \"\" \"\" claude \"\" $q_task \"\" \"\$\$\" 2>/dev/null) || _flow_run_id=
_flow_rc=0
$launch_lines || _flow_rc=\$?
_flow_outcome=\$($q_flow_lib --classify \"\$_flow_rc\" \"\" 2>/dev/null) || _flow_outcome=complete
test \"\$_flow_outcome\" != \"\" || _flow_outcome=complete
test \"\$_flow_run_id\" != \"\" && $q_flow_lib --append-end armed-resume \"\$_flow_run_id\" \"\" \"\$_flow_rc\" \"\$_flow_outcome\" \"\" $q_note >/dev/null 2>&1 || true
exit \"\$_flow_rc\""
                if [ "$DRY_RUN" -eq 1 ]; then
                    echo "DRY arm-resume: would at -t $AT_STAMP <<'CMD'"
                    echo "    # $TASK_NAME"
                    echo "    cd $q_cwd || exit 1"
                    printf '%s\n' "$launch_lines" | sed 's/^/    /'
                    echo "    CMD"
                    return 0
                fi
                _scheduler_door at
                local err_file
                err_file=$(mktemp -t arm-resume.err.XXXXXX)
                if ! at -t "$AT_STAMP" 2>"$err_file" <<CMD
# $TASK_NAME
cd $q_cwd || exit 1
$launch_lines
CMD
                then
                    echo "ERR arm-resume: at -t $AT_STAMP failed:" >&2
                    cat "$err_file" >&2
                    rm -f "$err_file"
                    exit 4
                fi
                rm -f "$err_file"
            else
                _crontab_schedule
            fi
            ;;
        macos)
            _crontab_schedule ;;
    esac
}

_ARM_MIN_LEAD=${ARM_MIN_LEAD_SEC:-120}
case "$_ARM_MIN_LEAD" in ''|*[!0-9]*) _ARM_MIN_LEAD=120 ;; esac
if [ "$_ARM_SENTINEL" -eq 1 ] && [ "$DRY_RUN" -eq 0 ]; then
    _arm_now=$(date +%s)
    if [ $((TARGET_EPOCH - _arm_now)) -lt "$_ARM_MIN_LEAD" ]; then
        _arm_old_epoch="$TARGET_EPOCH"
        TARGET_EPOCH=$(( ((_arm_now + _ARM_MIN_LEAD) / 60 + 1) * 60 ))
        if ! py_armor_capture -c '
import sys, datetime
dt = datetime.datetime.fromtimestamp(int(sys.argv[1])).astimezone()
print(dt.strftime("%H:%M"), dt.strftime("%m/%d/%Y"), dt.strftime("%Y%m%d%H%M"))
' "$TARGET_EPOCH"; then
            echo "ERR arm-resume: the $RESUME_TIME slot lapsed during arming (arm took $((_arm_now - _ARM_START_EPOCH))s) and the pushed-forward target could not be re-derived -- refusing rather than arming a task that can never fire." >&2
            exit 2
        fi
        read -r RESUME_TIME START_DATE AT_STAMP <<<"$PY_ARMOR_OUT"
        echo "WARN arm-resume: arming took $((_arm_now - _ARM_START_EPOCH))s, leaving only $((_arm_old_epoch - _arm_now))s of lead on the $(_epoch_hhmm "$_arm_old_epoch") sentinel slot -- pushed the target forward to $RESUME_TIME (min lead ${_ARM_MIN_LEAD}s). A task registered at or after its own fire time never fires." >&2
        unset _arm_old_epoch
        _arm_bump_collision_rc=0
        check_collision || _arm_bump_collision_rc=$?
        if [ "$_arm_bump_collision_rc" -eq 6 ]; then
            echo "ERR arm-resume: the pushed-forward target $RESUME_TIME collides with the task above. NOT armed -- nothing was scheduled; re-run with an explicit --time." >&2
            exit 6
        fi
        unset _arm_bump_collision_rc
    fi
    unset _arm_now
fi

_ARM_PRIOR_FIRED_ROW=$(_arm_fired_row) || _ARM_PRIOR_FIRED_ROW=""

_lim_key_time=""
if [ -n "$LIMIT_RESET" ] && [ -n "${_lim_keys:-}" ]; then
    _lim_key_time=$(date -u +%Y-%m-%dT%H:%M:%SZ) || _lim_key_time=""  # swallow-ok: no clock means no key is recorded; the arm proceeds as before
fi
_lim_record_key() {
    [ -n "$_lim_key_time" ] || return 0
    local _p
    if ! { mkdir -p "$(dirname "$_lim_keys")" && printf '%s %s\n' "$TASK_NAME:$LIMIT_RESET" "$_lim_key_time" >> "$_lim_keys"; } 2>/dev/null; then
        echo "WARN arm-resume: limit-resume key NOT recorded in $_lim_keys (a replay after this session ends would arm again)" >&2
        return 0
    fi
    if [ "$(awk 'END { print NR }' "$_lim_keys")" -gt 200 ]; then
        _p=$(date -u -d "@$(( $(date +%s) - 604800 ))" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null \
            || date -u -r "$(( $(date +%s) - 604800 ))" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null) || _p=""  # swallow-ok: no date form works, so nothing is pruned
        if [ -n "$_p" ]; then
            awk -v p="$_p" '$2 >= p' "$_lim_keys" > "$_lim_keys.tmp.$$" 2>/dev/null \
                && mv "$_lim_keys.tmp.$$" "$_lim_keys" 2>/dev/null || true  # swallow-ok: best-effort prune, the key is already recorded
        fi
    fi
}

schedule_arm

if [ "$DRY_RUN" -eq 1 ]; then
    echo "RESUME_CWD=$RESUME_CWD"
    echo "arm-resume: dry-run complete (no changes made)"
    exit 0
fi

if [ "${_ARM_CONSUMED:-0}" -ne 1 ]; then
    _arm_verify_found=$(list_existing task 2>/dev/null) || _arm_verify_found="__PROBE_FAILED__"
    _arm_verify_now=$(date +%s)
    _arm_verify_lead=$((TARGET_EPOCH - _arm_verify_now))
    if [ "$_arm_verify_found" = "__PROBE_FAILED__" ]; then
        _ARM_UNVERIFIED=1
        echo "WARN arm-resume: post-arm existence verify could not query the scheduler -- the arm stands unverified." >&2
    elif [ -z "$_arm_verify_found" ] && [ "$_arm_verify_lead" -le 0 ] && _arm_fired_evidence; then
        _ARM_CONSUMED=1
        echo "WARN arm-resume: post-arm verify found no task '$TASK_NAME' and the target time has passed (lead=${_arm_verify_lead}s), and the flow-run ledger holds this task's own armed-resume start row -- it fired and self-deleted during the arm->verify window; treating the arm as consumed, not failed." >&2
    elif [ -z "$_arm_verify_found" ] && [ "$_arm_verify_lead" -le 0 ]; then
        echo "ERR arm-resume: post-arm verify found NO scheduler entry for '$TASK_NAME' and the $RESUME_TIME target has passed (lead=${_arm_verify_lead}s; the arm itself took $((_arm_verify_now - _ARM_START_EPOCH))s) -- and the flow-run ledger holds NO armed-resume start row for this task, so nothing ever fired: the create REGISTERED NOTHING. NOT armed -- re-arm with a later --time (or --time smart, which pushes the target past the lead floor)." >&2
        exit 2
    elif [ "$_arm_verify_lead" -le 0 ] && _arm_fired_evidence; then
        _ARM_CONSUMED=1
        echo "WARN arm-resume: post-arm verify listed task '$TASK_NAME' but the $RESUME_TIME target has passed (lead=${_arm_verify_lead}s) and the flow-run ledger holds this arm's own armed-resume start row -- the listing is a snapshot from before it fired. Consumed, not expired; the task's own registration is left alone." >&2
    elif [ "$_arm_verify_lead" -le 0 ]; then
        while IFS= read -r _arm_verify_marker; do
            [ -n "$_arm_verify_marker" ] || continue
            delete_existing "$_arm_verify_marker" soft || true
        done <<< "$_arm_verify_found"
        echo "ERR arm-resume: post-arm verify -- the $RESUME_TIME target is in the PAST now that arming finished (lead=${_arm_verify_lead}s; the arm itself took $((_arm_verify_now - _ARM_START_EPOCH))s). A scheduler entry registered at or after its own fire time NEVER fires, and the past-fire guard deletes it. NOT armed -- re-arm with a later --time (or --time smart, which now pushes the target past this floor)." >&2
        exit 2
    elif [ -z "$_arm_verify_found" ]; then
        echo "ERR arm-resume: post-arm verify found NO scheduler entry for '$TASK_NAME' after a reported-successful create (the target is still ${_arm_verify_lead}s out, so it cannot have fired). Either the create silently did nothing or the past-fire guard deleted it. NOT armed -- re-arm with a later --time." >&2
        exit 2
    fi
    unset _arm_verify_found _arm_verify_marker _arm_verify_lead _arm_verify_now
fi

if [ "$_arm_is_chief" -eq 1 ] && ! chief_context_write_record "$SESSION_NAME" "$CONTEXT_MODE" "$_arm_context_source" "$AUTOCOMPACT"; then
    echo "WARN arm-resume: context record NOT written under ${CHIEF_CONTEXT_RECORD_DIR:-<no cache dir>} (this chief's launch context is unrecoverable after a reboot)" >&2
fi
if [ "$_arm_is_chief" -eq 0 ]; then
    _arm_rec_profile="${PROFILE:-$(bash "$SCRIPT_DIR/../lanes/role-profile.sh" "$HANDOVER_PATH" 2>/dev/null)}"
    bash "$SCRIPT_DIR/launch-record.sh" "$SESSION_NAME" "${_arm_rec_profile:-user}" native resume "" "${MODEL:-default}" "${ROUTE_ID:-none}" "$ROUTE_EFFORT" || true
    unset _arm_rec_profile
fi

if [ "${_ARM_CONSUMED:-0}" -eq 1 ]; then
    cat <<EOF

================================================================
  RESUME CONSUMED — NOT armed for a future fire
  Task name: $TASK_NAME   (handover: $HANDOVER_PATH)

  The $RESUME_TIME target arrived while this arm was still being
  created: the task fired and deleted its own registration inside
  the create->verify window. A relaunched claude session is
  ALREADY RUNNING (or has already run) for this handover.

  Nothing is scheduled for later. Do NOT wait for a fire — check
  for the running session first; re-arm only if there is none.
================================================================

EOF
    _lim_record_key
    exit 0
fi

if [ -n "${ARM_REPLACE_MARKERS:-}" ]; then
    _arm_reap_failed=0
    while IFS= read -r _rm; do
        [ -z "$_rm" ] && continue
        delete_existing "$_rm" soft || _arm_reap_failed=$((_arm_reap_failed + 1))
    done <<< "$ARM_REPLACE_MARKERS"
    if [ "$_arm_reap_failed" -gt 0 ]; then
        echo "WARN arm-resume: the arm is registered, but $_arm_reap_failed superseded job(s) could not be reaped (listed above). The new arm STANDS -- prune the leftovers manually so they do not fire alongside it." >&2
    fi
    unset _arm_reap_failed _rm
fi

telemetry_emit handover-arm-resume armed "time=$RESUME_TIME" "force=$FORCE" "long_gap=$LONG_GAP" "gap_sec=${_GAP_SEC:-0}"

_lim_record_key

if [ -n "${HIMMEL_856_HR_ROOT:-}" ]; then
    _arm_host=$(_arm_hostname)
    mkdir -p "$HIMMEL_856_HR_ROOT/.locks" 2>/dev/null || true
    _hp_json_escape "$_arm_host";         _arm_rec_host="$_HP_ESC"
    _hp_json_escape "$HANDOVER_PATH";      _arm_rec_ho="$_HP_ESC"
    _hp_json_escape "$_arm_registry_key"; _arm_rec_key="$_HP_ESC"
    _hp_json_escape "${_ho_ticket:-}";   _arm_rec_ticket="$_HP_ESC"
    _hp_json_escape "$AT_STAMP";         _arm_rec_fire="$_HP_ESC"
    _hp_json_escape "$TASK_NAME";        _arm_rec_task="$_HP_ESC"
    _arm_new_record=$(printf '{"host":"%s","handover":"%s","handover-key":"%s","ticket":"%s","fire-at":"%s","task-name":"%s"}' \
        "$_arm_rec_host" "$_arm_rec_ho" "$_arm_rec_key" "$_arm_rec_ticket" "$_arm_rec_fire" "$_arm_rec_task")
    unset _arm_rec_host _arm_rec_ho _arm_rec_key _arm_rec_ticket _arm_rec_fire _arm_rec_task
    if ! _arm_registry_replace_and_append "$HIMMEL_856_HR_ROOT/.locks/arms.jsonl" "$_arm_host" "$HANDOVER_PATH" "$_arm_registry_key" "$_arm_registry_root" "$_arm_new_record"; then
        echo "WARN arm-resume: failed to append the arms.jsonl registry record (the arm itself still succeeded)${_ARM_REGISTRY_REPLACE_ERR:+ (write error: $_ARM_REGISTRY_REPLACE_ERR)}" >&2
    fi
    unset _arm_new_record
    _arm_post_hits=$(_arm_registry_foreign_hits "$HIMMEL_856_HR_ROOT/.locks/arms.jsonl" "$HANDOVER_PATH" "$_arm_registry_key" "$_arm_registry_root" "$_arm_host")
    if [ -n "$_arm_post_hits" ]; then
        {
            echo "=================================================================="
            echo "  WARN arm-resume: DOUBLE-ARM DETECTED"
            echo "  This handover now has PENDING arms on MULTIPLE hosts:"
            echo "      this host:  $_arm_host"
            echo "      also armed: $_arm_post_hits"
            echo "  Cancel one of them (on the losing host, use"
            echo "  its cron/at equivalent) -- otherwise both will fire and"
            echo "  serialize only at the queue lock, wasting a session slot."
            echo "=================================================================="
        } >&2
    fi
    unset _arm_host _arm_post_hits _arm_registry_key _arm_registry_root
fi

if [ "${_ARM_UNVERIFIED:-0}" -eq 1 ]; then
    _arm_headline="RESUME ARMED (UNVERIFIED — scheduler query failed) for $RESUME_TIME on $START_DATE (handover: $HANDOVER_PATH)"
else
    _arm_headline="RESUME ARMED for $RESUME_TIME on $START_DATE (handover: $HANDOVER_PATH)"
fi
cat <<EOF

================================================================
  $_arm_headline
  Task name: $TASK_NAME
  Model: $MODEL_REASON
  Context: $CONTEXT_REASON (autocompact=$AUTOCOMPACT)

  NOTE (self-resume only): if THIS session is still working the handover
  it just armed, exit before the fire time -- the relaunch starts a NEW
  claude on that same document, and two processes on one handover can
  race (file races, doubled API spend, double-pushes from auto-commit).
  (Exiting does not change the relaunch's prompt cache: a new session's
  first turn is normally warm -- docs/internals/prompt-cache.md.)
  Arming a different handover (e.g. a chief arming a worker)? No exit
  is needed.
================================================================

EOF
exit 0
